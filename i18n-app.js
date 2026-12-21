// Translates what the logged-in app puts on the screen, once a language other than English is picked.
// The app writes English. This file swaps known English text for the chosen language, and puts the
// English back if the person switches back. Anything it doesn't know stays English.
// The translations were written by Claude, not by native speakers. Have a native speaker check them.
(function () {
  var HAVE = { pl: 1, fr: 1, es: 1, ro: 1, bg: 1, lt: 1, pt: 1 };   // languages that have an app dictionary so far
  var lang = 'en', dict = null, loading = {}, started = false;
  var SKIP = 'SCRIPT,STYLE,NOSCRIPT,TEXTAREA,INPUT,CODE';
  // Never touch what people typed: chat messages, names, notes.
  var NOTR = '[data-notr],#bubbles,.preview,#thread-name,.bubble';
  var ATTRS = ['placeholder', 'aria-label', 'title', 'alt'];
  var cache = {};

  // Called by each language file: exact English text -> translation, templates and functions.
  // Templates use {} for any text and {n} for a number, and {1}, {2} ... in the translation.
  window.suAppDict = function (code, def) {
    var entry = loading[code] || (loading[code] = { exact: {}, rules: [], sub: null });
    var add = [];
    (def.tpl || []).forEach(function (pair) {
      var src = pair[0].replace(/[.*+?^$()|[\]\\]/g, '\\$&').replace(/\{n\}/g, '(\\d+)').replace(/\{A\}/g, '([A-Z0-9][\\s\\S]*?)').replace(/\{\}/g, '([\\s\\S]+?)');
      add.push([new RegExp('^' + src + '$'), function (m) {
        var o = pair[1].replace(/\{(\d)\}/g, function (_, i) { var v = m[i]; var t = translate(v); return t !== null && t !== undefined ? t : v; });
        return o.replace(/([^.])\.\.(\s|$)/g, '$1.$2');   // "déc.." -> "déc."
      }]);
    });
    (def.fn || []).forEach(function (pair) { add.push(pair); });
    entry.rules = def.first ? add.concat(entry.rules) : entry.rules.concat(add);
    Object.keys(def.exact || {}).forEach(function (k) { entry.exact[k.trim()] = def.exact[k].trim(); });
    if (def.sub && !entry.sub) entry.sub = def.sub;
    if (lang === code) { dict = entry; cache = {}; run(document.body); }
  };

  function translate(en) {
    if (!dict) return null;
    var m = en.match(/^(\s*)([\s\S]*?)(\s*)$/);
    var core = m[2];
    if (!core) return null;
    if (cache[core] !== undefined) return cache[core] === null ? null : m[1] + cache[core] + m[3];
    var out = null;
    if (Object.prototype.hasOwnProperty.call(dict.exact, core)) out = dict.exact[core];
    else {
      for (var i = 0; i < dict.rules.length; i++) {
        var r = dict.rules[i][0].exec(core);
        if (r) { var o = dict.rules[i][1](r); if (o !== null && o !== undefined) { out = o; break; } }
      }
    }
    if (out === null && core.indexOf('\n') > -1) {
      var parts = core.split('\n'), changed = false;
      parts = parts.map(function (ln) { var t = translate(ln); if (t !== null && t !== ln) { changed = true; return t; } return ln; });
      if (changed) out = parts.join('\n');
    }
    cache[core] = out;
    return out === null ? null : m[1] + out + m[3];
  }

  window.suAppText = translate;   // so search can match the words on the screen

  function textNode(n) {
    var v = n.nodeValue;
    if (n.__t !== undefined && v === n.__t) return;     // our own text
    var p = n.parentElement;
    if (!p || p.closest(SKIP) || p.closest(NOTR)) return;
    if (p.tagName === 'OPTION' && !p.hasAttribute('value')) return;
    delete n.__t; n.__o = v;
    var out = translate(v);
    if (out !== null && out !== v) { n.__t = out; n.nodeValue = out; }
  }
  function attrs(el) {
    if (el.closest && (el.closest(NOTR) || el.closest('SCRIPT,STYLE'))) return;
    var saved = el.__a || (el.__a = {});
    ATTRS.forEach(function (a) {
      if (!el.hasAttribute(a)) return;
      var v = el.getAttribute(a);
      if (saved[a] && saved[a][1] === v) return;
      var out = translate(v);
      if (out !== null && out !== v) { saved[a] = [v, out]; el.setAttribute(a, out); }
      else delete saved[a];                              // not translated (yet): try again later
    });
  }
  function run(root) {
    if (!dict || !root) return;
    if (root.nodeType === 3) return textNode(root);
    if (root.nodeType !== 1) return;
    var w = document.createTreeWalker(root, NodeFilter.SHOW_TEXT), n;
    while ((n = w.nextNode())) textNode(n);
    if (root.hasAttribute) attrs(root);
    var els = root.querySelectorAll('[placeholder],[aria-label],[title],[alt]');
    for (var i = 0; i < els.length; i++) attrs(els[i]);
  }
  function restore() {
    var w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT), n;
    while ((n = w.nextNode())) if (n.__t !== undefined && n.nodeValue === n.__t) { n.nodeValue = n.__o; delete n.__t; }
    document.querySelectorAll('*').forEach(function (el) {
      if (!el.__a) return;
      ATTRS.forEach(function (a) { var s = el.__a[a]; if (s && el.getAttribute(a) === s[1] && s[0] !== s[1]) el.setAttribute(a, s[0]); });
      delete el.__a;
    });
  }

  var queue = [], scheduled = false;
  function flush() {
    scheduled = false;
    if (!dict) { queue = []; return; }
    var q = queue; queue = [];
    obs.disconnect();
    q.forEach(function (x) { if (x.isConnected || x.nodeType === 3 && x.parentNode) run(x); });
    watch();
  }
  var obs = new MutationObserver(function (list) {
    if (!dict) return;
    list.forEach(function (m) {
      if (m.type === 'childList') m.addedNodes.forEach(function (n) { queue.push(n); });
      else if (m.type === 'characterData') queue.push(m.target);
      else if (m.type === 'attributes') queue.push(m.target);
    });
    if (!scheduled) { scheduled = true; (window.requestAnimationFrame || setTimeout)(flush); }
  });
  function watch() { obs.observe(document.body, { childList: true, subtree: true, characterData: true, attributes: true, attributeFilter: ATTRS }); }

  function apply() {
    var code = (window.suLang && window.suLang()) || 'en';
    if (code === lang && started) return;
    lang = code; cache = {};
    if (code === 'en') { dict = null; if (started) { obs.disconnect(); restore(); } started = false; return; }
    started = true; obs.disconnect(); restore();
    if (loading[code]) { dict = loading[code]; run(document.body); watch(); return; }
    dict = null; watch();
    if (!HAVE[code]) return;
    ['', '-ag'].forEach(function (part) {
      var s = document.createElement('script');
      s.src = 'i18n-app-' + code + part + '.js?v=9';
      document.head.appendChild(s);
    });
  }
  document.addEventListener('su-lang', apply);
  window.suAppApply = apply;
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', apply); else apply();
})();
