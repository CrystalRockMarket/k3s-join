# Publish https://k3s.kituwa.com to kituwa-cloud-1.
#
# Run from the project root on trinity, after tests/run-tests.sh passes.
# The host only serves: it gets static files, the three installers and an nginx
# vhost. Nothing here executes on the host at request time.

set -euo pipefail

# A restrictive umask on the worker used to leak into the staged tree and the
# tar stream, leaving /var/www/k3s.kituwa.com mode 0700 — which nginx answers
# with 403 for the whole site. Staging is always world-readable.
umask 022

HOST="${KITUWA_HOST:-kituwa-cloud-1}"
ROOT="/var/www/k3s.kituwa.com"
DOMAIN="k3s.kituwa.com"
CONF="k3s-kituwa.conf"

say()  { printf '\n==> %s\n' "$*"; }
ok()   { printf '  ok   %s\n' "$*"; }
die()  { printf 'error %s\n' "$*" >&2; exit 1; }

[ -f site/index.html ] || die "run this from the project root"
[ -f install.sh ] || die "install.sh is missing"

say "tests"
bash tests/run-tests.sh >/dev/null || die "tests failed; not publishing"

say "staging files"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/root"
cp -a site/. "$STAGE/root/"
cp install.sh install-macos.sh install.ps1 "$STAGE/root/"
chmod 0644 "$STAGE"/root/install*.sh "$STAGE"/root/install.ps1
# Directories and plain files must stay world-readable whatever umask built the
# source tree; nginx reads as www-data and a 0700 subdirectory is a 403 page.
find "$STAGE/root" -type d -exec chmod 0755 {} +
find "$STAGE/root" -type f -exec chmod 0644 {} +
chmod 0755 "$STAGE/root/install.sh" "$STAGE/root/install-macos.sh" \
           "$STAGE/root/claim.sh" "$STAGE/root/dl/"*.sh "$STAGE/root/dl/"*.command \
           "$STAGE/root/cli/run.sh" "$STAGE/root/cli/cluster.mjs"

say "uploading to $HOST:$ROOT"
ssh -o BatchMode=yes -o ConnectTimeout=15 "$HOST" "sudo -n mkdir -p $ROOT && sudo -n chown \$(id -u):\$(id -g) $ROOT && sudo -n chmod 0755 $ROOT"
tar -C "$STAGE/root" -czf - moonwell-release | ssh -o BatchMode=yes "$HOST" "tar -C $ROOT -xzf -"
tar -C "$STAGE/root" --exclude=./moonwell-release -czf - . | ssh -o BatchMode=yes "$HOST" "tar -C $ROOT -xzf -"
ssh -o BatchMode=yes "$HOST" "sudo -n rm -rf $ROOT/docs"
ok "files copied"

say "nginx vhost"
scp -q -o BatchMode=yes deploy/"$CONF" deploy/security-headers.conf "$HOST:/tmp/"
ssh -o BatchMode=yes "$HOST" "sudo -n install -d -m 0755 /etc/nginx/snippets && sudo -n install -m 0644 /tmp/security-headers.conf /etc/nginx/snippets/k3s-security-headers.conf"
if ! ssh -o BatchMode=yes "$HOST" "sudo -n test -d /etc/letsencrypt/live/$DOMAIN"; then
  # The real vhost points at a certificate that does not exist yet, so nginx
  # would refuse to load it. Enable an HTTP-only placeholder, get the cert,
  # then install the real vhost.
  say "no certificate yet: enabling an HTTP-only placeholder first"
  cat > "$STAGE/acme.conf" <<CONF
server {
    listen 80;
    listen [::]:80;
    server_name $DOMAIN;
    location /.well-known/acme-challenge/ { root /var/www/html; }
    location / { return 200 "issuing certificate\n"; }
}
CONF
  scp -q -o BatchMode=yes "$STAGE/acme.conf" "$HOST:/tmp/$CONF"
  ssh -o BatchMode=yes "$HOST" "sudo -n install -m 0644 /tmp/$CONF /etc/nginx/sites-available/$CONF && \
    sudo -n ln -sf /etc/nginx/sites-available/$CONF /etc/nginx/sites-enabled/$CONF && \
    sudo -n nginx -t && sudo -n systemctl reload nginx"
  say "TLS certificate"
  ssh -o BatchMode=yes "$HOST" "sudo -n certbot certonly --webroot -w /var/www/html -d $DOMAIN \
    --non-interactive --agree-tos --keep-until-expiring"
  ok "certificate issued"
  scp -q -o BatchMode=yes deploy/"$CONF" "$HOST:/tmp/$CONF"
fi
ssh -o BatchMode=yes "$HOST" "sudo -n install -m 0644 /tmp/$CONF /etc/nginx/sites-available/$CONF && \
  sudo -n ln -sf /etc/nginx/sites-available/$CONF /etc/nginx/sites-enabled/$CONF && \
  sudo -n nginx -t"
ok "vhost installed and nginx config valid"

say "reload"
ssh -o BatchMode=yes "$HOST" "sudo -n systemctl reload nginx"
ok "nginx reloaded"

say "verify"
sleep 2
for path in / /linux /mac /windows /styles.css /app.js /install.sh /install-macos.sh /install.ps1 /points/live.json /.well-known/mcp.json /robots.txt /terms/ /privacy/; do
  code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 15 "https://$DOMAIN$path" || true)"
  printf '  %-18s %s\n' "$path" "$code"
  [ "$code" = "200" ] || die "$path returned $code"
done
for path in /api/ /api/docs/ /api/index.html /mcp/ /mcp/index.html /points/ /cluster/ /join/ /verify/ /mine/ /earn/ /watchdog/; do
  code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 15 "https://$DOMAIN$path" || true)"
  printf '  %-18s %s (retired)\n' "$path" "$code"
  [ "$code" = "410" ] || die "$path returned $code, expected 410"
done
curl -fsS --max-time 15 "https://$DOMAIN/install.sh" | head -1
ok "live"
