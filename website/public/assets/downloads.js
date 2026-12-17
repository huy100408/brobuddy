// Release info for the download buttons. No tracking, no counters, no third-party calls:
// the only requests go to this site's own release pointers written by scripts/build_release.py:
//   latest.json {version}, latest-mac.json {dmg_sha256}, latest-windows.json {exe_sha256}
(function () {
  'use strict';
  var root = new URL('../', document.currentScript.src);   // site root, also from vi/ and guides/
  function all(sel, fn) { document.querySelectorAll(sel).forEach(fn); }
  function pointer(name, fn) {
    fetch(new URL(name, root), { cache: 'no-store' })
      .then(function (r) { return r.ok ? r.json() : null; })
      .then(function (j) { if (j) fn(j); })
      .catch(function () {});
  }
  function sha(platform, value) {
    if (!/^[0-9a-f]{64}$/i.test(value || '')) return;
    all('[data-dl-sha="' + platform + '"]', function (el) { el.textContent = value; });
    all('[data-dl-shabox="' + platform + '"]', function (el) { el.hidden = false; });
  }
  pointer('latest.json', function (j) {
    if (!j.version) return;
    all('[data-dl-version]', function (el) {
      el.textContent = String(j.version).split('-')[0];
      var box = el.closest('[data-dl-box]'); if (box) box.hidden = false;
    });
  });
  pointer('latest-mac.json', function (j) { sha('mac', j.dmg_sha256); });
  pointer('latest-windows.json', function (j) { sha('windows', j.exe_sha256); });
})();
