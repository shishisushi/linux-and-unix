(function () {
  "use strict";
  var year = document.getElementById("year");
  if (year) year.textContent = String(new Date().getFullYear());

  var path = location.pathname.replace(/\/+$/, "") || "/";
  var links = document.querySelectorAll(".site-nav a");
  for (var i = 0; i < links.length; i++) {
    var href = links[i].getAttribute("href").replace(/\/+$/, "") || "/";
    if (href === path || (href !== "/" && path.indexOf(href) === 0)) {
      links[i].setAttribute("aria-current", "page");
      break;
    }
  }
})();
