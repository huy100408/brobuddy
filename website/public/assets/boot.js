// Runs in <head> before first paint: picks the language and the visitor's platform so the
// page never flashes the wrong text or the wrong download button.
(function () {
  'use strict';
  var d = document.documentElement;
  d.className += ' js';

  var ua = navigator.userAgent || '';
  var p = (navigator.userAgentData && navigator.userAgentData.platform) || navigator.platform || '';
  var os = 'other';
  if (/iPhone|iPad|iPod/.test(ua) || (/Mac/.test(p) && navigator.maxTouchPoints > 1)) os = 'ios';
  else if (/Android/.test(ua)) os = 'other';
  else if (/Mac/i.test(p)) os = 'mac';
  else if (/Win/i.test(p)) os = 'win';
  d.setAttribute('data-os', os);

  // Single-language pages (the guides) keep the lang they were written in.
  if (!d.hasAttribute('data-bilingual')) return;
  var q = /[?&]lang=(en|vi)\b/.exec(location.search);
  var saved = null;
  try { saved = localStorage.getItem('brobuddy.lang'); } catch (e) {}
  // Order: ?lang= wins, then a page that is explicitly Vietnamese (vi/), then the saved
  // choice, then the browser language.
  d.lang = q ? q[1]
    : d.getAttribute('data-lang-default')
    || (saved === 'en' || saved === 'vi' ? saved : /^vi\b/i.test(navigator.language || '') ? 'vi' : 'en');
})();
