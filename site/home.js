(function () {
  "use strict";
  Array.prototype.forEach.call(document.querySelectorAll("[data-copy]"), function (b) {
    b.addEventListener("click", function () {
      var t = document.getElementById(b.getAttribute("data-copy"));
      if (!t || !navigator.clipboard) { return; }
      b.setAttribute("aria-live", "polite");
      navigator.clipboard.writeText(t.textContent).then(function () {
        var old = b.textContent;
        b.textContent = "Copied";
        setTimeout(function () { b.textContent = old; }, 1500);
      }).catch(function () {});
    });
  });
})();
