(function () {
  var cap = window.Capacitor;
  var platform =
    cap && typeof cap.getPlatform === "function" ? cap.getPlatform() : "web";
  var isNative =
    cap && typeof cap.isNativePlatform === "function"
      ? cap.isNativePlatform()
      : false;

  document.getElementById("platform").textContent = platform;
  document.getElementById("native").textContent = isNative ? "yes" : "no";
  document.getElementById("viewport").textContent =
    window.innerWidth + " x " + window.innerHeight;

  var count = 0;
  var countEl = document.getElementById("count");
  document.getElementById("counter-btn").addEventListener("click", function () {
    count += 1;
    countEl.textContent = String(count);
  });
})();
