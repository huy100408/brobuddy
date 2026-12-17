// Download gate: before any <a download> link starts a download, show the Terms of Service
// and Privacy Policy (terms.md at the site root) and require the visitor to accept them.
// Pages with <div id="termsDoc"> just render the terms (terms.html).
// The dialog and the rendered terms are styled by site.css (.tg, .tg-body, .legal).
(function () {
  'use strict';
  var KEY = 'brobuddy.termsAccepted';
  var root = new URL('../', document.currentScript.src);
  // Read at use time, so the dialog follows the page's language switch.
  var TEXT = {
    vi: {
      eyebrow: 'TRƯỚC KHI TẢI XUỐNG', title: 'Điều khoản dịch vụ và Chính sách quyền riêng tư',
      check: 'Tôi đã đọc và đồng ý với Điều khoản dịch vụ và Chính sách quyền riêng tư.',
      ok: 'Đồng ý và tải xuống', cancel: 'Hủy', fail: 'Không tải được điều khoản. Hãy thử lại.'
    },
    en: {
      eyebrow: 'BEFORE YOU DOWNLOAD', title: 'Terms of Service and Privacy Policy',
      check: 'I have read and agree to the Terms of Service and Privacy Policy.',
      ok: 'Agree and download', cancel: 'Cancel', fail: 'Could not load the terms. Please try again.'
    }
  };
  function T() { return TEXT[(document.documentElement.lang || '').slice(0, 2) === 'vi' ? 'vi' : 'en']; }
  var store = {
    get: function () { try { return localStorage.getItem(KEY) || ''; } catch (e) { return ''; } },
    set: function (v) { try { localStorage.setItem(KEY, v); } catch (e) {} }
  };
  var terms = fetch(new URL('terms.md', root)).then(function (r) {
    if (!r.ok) throw new Error('terms ' + r.status);
    return r.text();
  }).then(function (md) {
    return { md: md, version: (/^Version:\s*(\S+)/.exec(md) || [])[1] || '' };
  });
  var loaded = null;
  terms.then(function (t) { loaded = t; }, function () {});

  // Small Markdown subset used by terms.md, built with DOM nodes only.
  function inline(parent, text) {
    text.split(/(\*\*[^*]+\*\*|https?:\/\/[^\s)]+)/).forEach(function (part) {
      if (!part) return;
      if (/^\*\*.+\*\*$/.test(part)) {
        var b = document.createElement('strong'); b.textContent = part.slice(2, -2); parent.appendChild(b);
      } else if (/^https?:\/\//.test(part)) {
        var url = part.replace(/[.,;]+$/, ''), a = document.createElement('a');
        a.href = url; a.textContent = url; a.rel = 'noopener';
        parent.appendChild(a); if (url !== part) parent.appendChild(document.createTextNode(part.slice(url.length)));
      } else parent.appendChild(document.createTextNode(part));
    });
  }
  function render(md, into) {
    var list = null;
    md.split(/\r?\n/).forEach(function (line) {
      var el;
      if (/^Version:/.test(line)) { el = document.createElement('p'); el.className = 'tg-ver'; el.textContent = line; }
      else if (/^# /.test(line)) { el = document.createElement('h2'); inline(el, line.slice(2)); }
      else if (/^## /.test(line)) { el = document.createElement('h3'); inline(el, line.slice(3)); }
      else if (/^- /.test(line)) {
        if (!list) { list = document.createElement('ul'); into.appendChild(list); }
        var li = document.createElement('li'); inline(li, line.slice(2)); list.appendChild(li); return;
      } else if (line.trim()) { el = document.createElement('p'); inline(el, line); }
      list = null;
      if (el) into.appendChild(el);
    });
  }

  var doc = document.getElementById('termsDoc');
  if (doc) {
    terms.then(function (t) { doc.textContent = ''; render(t.md, doc); }, function () { doc.textContent = T().fail; });
    return;
  }

  function startDownload(link) {
    var a = document.createElement('a');
    a.href = link.href; a.download = link.getAttribute('download') || '';
    document.body.appendChild(a); a.click(); a.remove();
  }

  function openGate(link) {
    var dlg = document.createElement('dialog');
    dlg.className = 'tg';
    dlg.setAttribute('aria-labelledby', 'tgTitle');
    var head = document.createElement('header'), eb = document.createElement('p'), h = document.createElement('h2');
    eb.textContent = T().eyebrow; h.id = 'tgTitle'; h.textContent = T().title;
    head.append(eb, h);
    var body = document.createElement('div'); body.className = 'tg-body'; body.tabIndex = 0; body.textContent = '…';
    var foot = document.createElement('footer'), label = document.createElement('label'), check = document.createElement('input');
    check.type = 'checkbox'; label.append(check, document.createTextNode(' ' + T().check));
    var no = document.createElement('button'), ok = document.createElement('button');
    no.type = ok.type = 'button'; no.className = 'tg-no'; ok.className = 'tg-ok';
    no.textContent = T().cancel; ok.textContent = T().ok; ok.disabled = true;
    foot.append(label, no, ok);
    dlg.append(head, body, foot);
    document.body.appendChild(dlg);

    var version = '';
    function close() { if (dlg.open) dlg.close(); dlg.remove(); link.focus(); }
    check.onchange = function () { ok.disabled = !(check.checked && version); };
    no.onclick = close;
    dlg.addEventListener('cancel', function (e) { e.preventDefault(); close(); });
    ok.onclick = function () { store.set(version); close(); startDownload(link); };
    terms.then(function (t) {
      version = t.version; body.textContent = ''; render(t.md, body);
      ok.disabled = !(check.checked && version);
    }, function () { body.textContent = T().fail; });
    dlg.showModal();
    check.focus();
  }

  document.addEventListener('click', function (e) {
    var link = e.target.closest && e.target.closest('a[download]');
    if (!link || e.defaultPrevented) return;
    if (loaded && loaded.version && store.get() === loaded.version) return; // already accepted this version
    e.preventDefault();
    openGate(link);
  }, true);
})();
