// Language switch, copy buttons and the screen-reader announcer. Text for both languages is
// already in the page (lang="en" / lang="vi"); switching only changes <html lang>.
(function () {
  'use strict';
  var d = document.documentElement, live = document.getElementById('live');
  var S = {
    copy: ['Copy', 'Sao chép'], copied: ['Copied', 'Đã sao chép'], fail: ['Press Ctrl+C', 'Nhấn Ctrl+C'],
    lang: ['Language: English', 'Ngôn ngữ: Tiếng Việt']
  };
  function vi() { return d.lang === 'vi' ? 1 : 0; }
  function say(text) { if (live) { live.textContent = ''; setTimeout(function () { live.textContent = text; }, 30); } }

  function paint() {
    var l = vi() ? 'vi' : 'en';
    document.querySelectorAll('[data-set-lang]').forEach(function (a) {
      a.setAttribute('role', 'button');
      a.setAttribute('aria-pressed', String(a.getAttribute('data-set-lang') === l));
    });
    // Attributes cannot be hidden with CSS, so they carry both strings: data-en / data-vi.
    document.querySelectorAll('[data-en][data-vi]').forEach(function (el) {
      var v = el.getAttribute('data-' + l), attr = el.getAttribute('data-attr');
      if (attr) el.setAttribute(attr, v); else el.textContent = v;
    });
    document.querySelectorAll('.copy').forEach(function (b) { if (!b._t) b.textContent = S.copy[vi()]; });
  }

  function setLang(l) {
    if (d.lang === l) return;
    d.lang = l;
    try { localStorage.setItem('brobuddy.lang', l); } catch (e) {}
    paint();
    say(S.lang[vi()]);
    document.dispatchEvent(new CustomEvent('brobuddy:lang'));
  }
  if (d.hasAttribute('data-bilingual')) {
    document.addEventListener('click', function (e) {
      var a = e.target.closest && e.target.closest('[data-set-lang]');
      if (!a) return;
      e.preventDefault();
      setLang(a.getAttribute('data-set-lang'));
    });
    document.addEventListener('keydown', function (e) {   // role=button: Space activates too
      if (e.key === ' ' && e.target.matches && e.target.matches('[data-set-lang]')) { e.preventDefault(); e.target.click(); }
    });
  }

  function copyText(text) {
    if (navigator.clipboard && navigator.clipboard.writeText) return navigator.clipboard.writeText(text);
    return new Promise(function (ok, no) {
      var ta = document.createElement('textarea');
      ta.value = text; ta.setAttribute('readonly', ''); ta.style.cssText = 'position:fixed;opacity:0';
      document.body.appendChild(ta); ta.select();
      var done = false; try { done = document.execCommand('copy'); } catch (e) {}
      ta.remove(); done ? ok() : no();
    });
  }
  document.querySelectorAll('[data-copy]').forEach(function (box) {
    var code = box.querySelector('code'), b = document.createElement('button');
    b.type = 'button'; b.className = 'copy';
    b.addEventListener('click', function () {
      function flash(k) {
        b.textContent = S[k][vi()]; say(S[k][vi()]);
        clearTimeout(b._t); b._t = setTimeout(function () { b._t = 0; b.textContent = S.copy[vi()]; }, 1600);
      }
      copyText(code.textContent).then(function () { flash('copied'); }, function () {
        getSelection().selectAllChildren(code); flash('fail');
      });
    });
    box.appendChild(b);
  });

  paint();
})();
