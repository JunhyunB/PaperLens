// PaperLens web page mode. Injected into the ORIGINAL page (live site).
// extract(): finds translatable text units and returns their source text ("key") with inline
//            elements replaced by ⟦mN⟧ placeholders (atoms: one token, formatted spans: open/close pair).
// apply():   swaps each unit's text for the Korean translation IN PLACE, reusing the original inline
//            elements, so layout, styles, links and the site's own scripts/hover keep working.
(function () {
  if (window.__paperlens) return;

  const SKIP_TAGS = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'TEXTAREA', 'INPUT', 'SELECT', 'OPTION',
    'PRE', 'SVG', 'MATH', 'CANVAS', 'VIDEO', 'AUDIO', 'IFRAME', 'OBJECT', 'EMBED', 'HEAD']);
  const ATOM_TAGS = new Set(['CODE', 'KBD', 'SAMP', 'VAR', 'SUP', 'SUB', 'IMG', 'SVG', 'BR', 'PICTURE', 'MATH', 'INPUT',
    'SELECT', 'TEXTAREA', 'CANVAS', 'VIDEO', 'AUDIO', 'IFRAME', 'WBR', 'SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE']);
  const ATOM_SELECTOR = '.katex, .katex-display, .MathJax, mjx-container, .notranslate, [translate="no"]';
  const INLINE_TAGS = new Set(['A', 'ABBR', 'B', 'BDI', 'BDO', 'CITE', 'DFN', 'EM', 'FONT', 'I', 'MARK', 'Q', 'S', 'SMALL',
    'SPAN', 'STRONG', 'TIME', 'U', 'LABEL', 'INS', 'DEL']);
  const LABEL_TAGS = new Set(['H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'TH', 'DT', 'BUTTON', 'SUMMARY', 'LABEL', 'FIGCAPTION',
    'CAPTION', 'A', 'LEGEND']);
  const REFERENCES = /^(references|bibliography|works cited|reference list)$/i;
  const MAX_PLACEHOLDERS = 60;
  const TOKEN = /⟦m(\d+)⟧/g;

  const state = {
    translations: {},          // key -> {id, s: [{ko, src, sids}]}
    linked: false,             // side-by-side: report hover/scroll to the app, no tooltip
    suppressUntil: 0,          // ignore our own programmatic scrolls until then
    applied: new Map(),        // element -> record
    mode: 'translation',
    observer: null,
    busy: false,
    timer: null,
  };

  function tagOf(el) { return el.tagName.toUpperCase(); }

  function isAtom(el) {
    return ATOM_TAGS.has(tagOf(el)) || el.matches(ATOM_SELECTOR) || el.isContentEditable;
  }

  function isInline(el) {
    if (isAtom(el)) return true;
    const display = getComputedStyle(el).display;
    if (display === 'none' || display === '') return INLINE_TAGS.has(tagOf(el));
    return display.startsWith('inline') || display === 'ruby';
  }

  function hasText(node) {
    return /\S/.test(node.textContent || '');
  }

  // ---- unit discovery -------------------------------------------------------------------------

  function pickRoot() {
    const total = (document.body.textContent || '').length || 1;
    let best = null, bestLen = 0;
    for (const el of document.querySelectorAll('article, main, [role="main"]')) {
      const len = (el.textContent || '').length;
      if (len > bestLen) { best = el; bestLen = len; }
    }
    return best && bestLen / total >= 0.5 ? best : document.body;
  }

  function referenceRanges(root) {
    const headings = [...root.querySelectorAll('h1, h2, h3, h4, h5, h6')];
    const ranges = [];
    headings.forEach((h, i) => {
      if (!REFERENCES.test((h.textContent || '').trim())) return;
      const level = +h.tagName[1];
      const next = headings.slice(i + 1).find(x => +x.tagName[1] <= level) || null;
      ranges.push([h, next]);
    });
    return ranges;
  }

  function inRanges(el, ranges) {
    for (const [start, end] of ranges) {
      const after = start.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING;
      const before = !end || (end.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_PRECEDING);
      if (after && before && !start.contains(el)) return true;
    }
    return false;
  }

  function skipElement(el, bodyRoot) {
    const tag = tagOf(el);
    if (SKIP_TAGS.has(tag) || isAtom(el)) return true;
    if (el.id === 'paperlens-tip' || el.hasAttribute('data-pl')) return true;
    if (bodyRoot && (tag === 'NAV' || tag === 'FOOTER')) return true;
    return false;
  }

  /// Walks the tree and returns units: {el} (a whole element) or {el, run:[nodes]} (an inline run
  /// between block children of `el`).
  function findUnits(root) {
    const bodyRoot = root === document.body;
    const units = [];
    (function walk(el) {
      if (skipElement(el, bodyRoot)) return;
      const children = [...el.childNodes];
      const blockChildren = children.filter(n => n.nodeType === 1 && !isInline(n) && hasText(n));
      if (blockChildren.length === 0) {
        if (!hasText(el) || el.querySelector('[data-pl]')) return;
        // A wrapper holding exactly one formatted element: take the inner element as the unit.
        let unit = el;
        for (;;) {
          const meaningful = [...unit.childNodes].filter(n => n.nodeType === 1 || (n.nodeType === 3 && /\S/.test(n.data)));
          if (meaningful.length === 1 && meaningful[0].nodeType === 1 && !isAtom(meaningful[0]) &&
              !SKIP_TAGS.has(tagOf(meaningful[0])) && !meaningful[0].hasAttribute('data-pl')) unit = meaningful[0];
          else break;
        }
        if (!unit.hasAttribute('data-pl')) units.push({ el: unit });
        return;
      }
      let run = [];
      const flush = () => {
        if (run.some(n => (n.nodeType === 3 && /\S/.test(n.data)) || (n.nodeType === 1 && !isAtom(n) && hasText(n)))) {
          while (run.length && run[0].nodeType === 3 && !/\S/.test(run[0].data)) run.shift();
          while (run.length && run[run.length - 1].nodeType === 3 && !/\S/.test(run[run.length - 1].data)) run.pop();
          units.push({ el, run });
        }
        run = [];
      };
      for (const n of children) {
        if (n.nodeType === 3) run.push(n);
        else if (n.nodeType === 1) {
          if (n.hasAttribute('data-pl')) { flush(); continue; }
          if (!isInline(n) && hasText(n)) { flush(); walk(n); }
          else if (!SKIP_TAGS.has(tagOf(n)) || isAtom(n)) run.push(n);
        }
      }
      flush();
    })(root);
    return units;
  }

  // ---- serialization --------------------------------------------------------------------------

  /// Source text of a unit. slots[n] = {type:'atom'|'open'|'close', node}
  function serialize(unit) {
    const slots = {};
    let counter = 0;
    let tooMany = false;
    function ser(node) {
      if (node.nodeType === 3) return node.data.replace(/\s+/g, ' ');
      if (node.nodeType !== 1) return '';
      if (isAtom(node) || SKIP_TAGS.has(tagOf(node)) || !hasText(node)) {
        // Invisible leftovers (empty spans) carry nothing for the translator.
        if (!isAtom(node) && !node.childNodes.length && !node.attributes.length) return '';
        counter += 1; slots[counter] = { type: 'atom', node };
        return tagOf(node) === 'BR' ? ' ⟦m' + counter + '⟧ ' : '⟦m' + counter + '⟧';
      }
      counter += 1; const open = counter; slots[open] = { type: 'open', node };
      let inner = '';
      for (const c of node.childNodes) inner += ser(c);
      counter += 1; const close = counter; slots[close] = { type: 'close', node, open };
      slots[open].close = close;
      return '⟦m' + open + '⟧' + inner + '⟦m' + close + '⟧';
    }
    let text = '';
    const nodes = unit.run || [...unit.el.childNodes];
    for (const n of nodes) text += ser(n);
    if (counter > MAX_PLACEHOLDERS) tooMany = true;
    text = text.replace(/\s+/g, ' ').trim();
    return { text, slots, tooMany };
  }

  function plain(text) { return text.replace(TOKEN, ' ').replace(/\s+/g, ' ').trim(); }

  /// Verbatim text (code, data samples): `white-space: pre` keeps every space and never wraps.
  function codeLike(el) {
    const cs = getComputedStyle(el);
    return cs.whiteSpace === 'pre' || (/^pre/.test(cs.whiteSpace) && /mono|courier|consolas|menlo/i.test(cs.fontFamily));
  }

  function translatable(unit, text) {
    const p = plain(text);
    if (p.length < 2) return false;
    const letters = (p.match(/\p{L}/gu) || []).length;
    const latin = (p.match(/[A-Za-z]/g) || []).length;
    if (letters === 0 || latin / letters < 0.6) return false;
    const words = p.match(/[A-Za-z][A-Za-z'’-]+/g) || [];
    const labelish = !unit.run && LABEL_TAGS.has(tagOf(unit.el));
    if (labelish) { if (!words.some(w => w.length >= 3)) return false; }
    else if (words.length < 2) return false;
    if (codeLike(unit.el)) return false;
    return true;
  }

  function visible(el) {
    return !!(el.offsetParent || el.getClientRects().length);
  }

  /// Units that qualify for translation, each with its key and slots.
  function collect() {
    const root = pickRoot();
    const refs = referenceRanges(root);
    const out = [];
    for (const unit of findUnits(root)) {
      if (inRanges(unit.el, refs)) continue;
      const s = serialize(unit);
      if (!translatable(unit, s.text)) continue;
      unit.key = s.text; unit.slots = s.slots;
      // Words cut into separate elements (per-letter animation spans): the pieces cannot be
      // translated one by one, so the unit becomes plain text.
      const atoms = Object.values(s.slots).some(x => x.type === 'atom');
      if (s.tooMany && atoms) continue;
      if (s.tooMany || /\p{L}(⟦m\d+⟧)+\p{L}/u.test(s.text)) { unit.key = s.text.replace(TOKEN, '').replace(/\s+/g, ' ').trim(); unit.slots = {}; }
      out.push(unit);
    }
    return out;
  }

  function extract() {
    const seen = new Set();
    const shown = [], hidden = [];
    for (const unit of collect()) {
      if (seen.has(unit.key)) continue;
      seen.add(unit.key);
      const item = { key: unit.key, tag: unit.run ? '#run' : tagOf(unit.el) };
      (visible(unit.el) ? shown : hidden).push(item);
    }
    hidden.forEach(u => { u.hidden = true; });
    return JSON.stringify({
      url: location.href, title: document.title, lang: document.documentElement.lang || '',
      units: shown.concat(hidden),
    });
  }

  // ---- applying translations ------------------------------------------------------------------

  /// Parses "…⟦m3⟧…" into a token list and checks that pairs nest properly and every slot is used once.
  function tokenize(sentences, slots) {
    const tokens = [];
    const used = new Set();
    const stack = [];
    let ok = true;
    sentences.forEach((s, i) => {
      let last = 0;
      // Mangled tokens ("⟦ m2⟧") can never be placed: take them out instead of showing them.
      const text = s.ko.replace(/⟦(?!m\d+⟧)[^⟦⟧]{0,12}⟧/g, '');
      TOKEN.lastIndex = 0;
      let m;
      while ((m = TOKEN.exec(text))) {
        if (m.index > last) tokens.push({ t: 'text', text: text.slice(last, m.index), i });
        last = m.index + m[0].length;
        const n = +m[1], slot = slots[n];
        if (!slot || used.has(n)) { ok = false; continue; }
        used.add(n);
        if (slot.type === 'open') stack.push(n);
        else if (slot.type === 'close') { if (stack.pop() !== slot.open) ok = false; }
        tokens.push({ t: slot.type, n, i });
      }
      if (last < text.length) tokens.push({ t: 'text', text: text.slice(last), i });
      tokens.push({ t: 'gap', i });
    });
    if (stack.length || used.size !== Object.keys(slots).length) ok = false;
    return { tokens, ok };
  }

  function sentenceSpan(text, i) {
    const span = document.createElement('span');
    span.className = 'pl-s';
    span.dataset.i = String(i);
    span.textContent = text;
    return span;
  }

  function build(unit, sentences) {
    const { tokens, ok } = tokenize(sentences, unit.slots);
    const fragment = document.createDocumentFragment();
    let cursor = fragment;
    const parents = [];
    for (const tok of tokens) {
      if (tok.t === 'text') {
        if (tok.text) cursor.appendChild(sentenceSpan(tok.text, tok.i));
      } else if (tok.t === 'gap') {
        cursor.appendChild(document.createTextNode(' '));
      } else if (tok.t === 'atom') {
        cursor.appendChild(unit.slots[tok.n].node);
      } else if (ok && tok.t === 'open') {
        const node = unit.slots[tok.n].node;
        node.replaceChildren();
        cursor.appendChild(node);
        parents.push(cursor); cursor = node;
      } else if (ok && tok.t === 'close') {
        cursor = parents.pop() || fragment;
      }
      // Broken nesting: formatted spans are dropped (their text stays), atoms are still placed.
    }
    if (fragment.lastChild && fragment.lastChild.nodeType === 3) fragment.removeChild(fragment.lastChild);
    return fragment;
  }

  function sourceDisplay(text, slots) {
    return text.replace(TOKEN, (_, n) => {
      const slot = slots[+n];
      if (!slot || slot.type !== 'atom') return '';
      const node = slot.node;
      const tex = node.querySelector && node.querySelector('annotation');
      if (tex) return tex.textContent;
      if (tagOf(node) === 'BR') return ' ';
      return (node.textContent || '').trim().slice(0, 40);
    }).replace(/\s+/g, ' ').trim();
  }

  function applyUnit(unit, entry) {
    const sentences = entry.s;
    const original = { nodes: unit.run ? unit.run.slice() : [...unit.el.childNodes], inner: new Map() };
    for (const n in unit.slots) {
      const slot = unit.slots[n];
      if (slot.type === 'open') original.inner.set(slot.node, [...slot.node.childNodes]);
    }
    const sources = sentences.map(s => sourceDisplay(s.src || unit.key, unit.slots));
    let host;
    if (unit.run) {
      // Place the wrapper first: building the fragment moves the run's own elements out of the page.
      host = document.createElement('span');
      host.className = 'pl-run';
      unit.el.insertBefore(host, unit.run[0]);
      const fragment = build(unit, sentences);
      for (const n of unit.run) if (n.parentNode === unit.el) unit.el.removeChild(n);
      host.appendChild(fragment);
    } else {
      host = unit.el;
      host.replaceChildren(build(unit, sentences));
    }
    host.setAttribute('data-pl', '1');
    if (entry.id) host.setAttribute('data-pl-id', entry.id);
    const translated = [...host.childNodes];
    state.applied.set(host, { original, translated, sources, run: !!unit.run, sids: sentences.map(x => x.sids || []) });
  }

  function apply() {
    if (state.mode !== 'translation' || state.busy) return 0;
    state.busy = true;
    let count = 0;
    try {
      for (const unit of collect()) {
        const entry = state.translations[unit.key];
        if (!entry || !entry.s || !entry.s.length) continue;
        try { applyUnit(unit, entry); count += 1; } catch (e) { console.warn('paperlens apply', e); }
      }
    } finally {
      if (count) paintMarks();
      state.busy = false;
      if (state.observer) state.observer.takeRecords();
    }
    return count;
  }

  function restoreAll() {
    state.busy = true;
    try {
      for (const [host, rec] of state.applied) {
        if (!host.isConnected) continue;
        for (const [node, kids] of rec.original.inner) node.replaceChildren(...kids);
        if (rec.run) host.replaceWith(...rec.original.nodes);
        else { host.replaceChildren(...rec.original.nodes); host.removeAttribute('data-pl'); host.removeAttribute('data-pl-id'); }
      }
      state.applied.clear();
    } finally {
      state.busy = false;
      if (state.observer) state.observer.takeRecords();
    }
  }

  function setMode(mode) {
    if (mode === state.mode) return;
    state.mode = mode;
    hideTip();
    if (mode === 'original') restoreAll(); else apply();
  }

  function setTranslations(map) {
    Object.assign(state.translations, map);
    return apply();
  }

  // ---- hover: highlight the sentence, show its source ---------------------------------------------

  let tip = null, tipTimer = null, current = null;

  function ensureChrome() {
    if (state.chrome) return;
    state.chrome = true;
    const css =
      '.pl-s.pl-hl,.pl-s.pl-hl2{background:rgba(255,214,10,.30);border-radius:2px;box-shadow:0 0 0 1px rgba(255,214,10,.30)}' +
      '#paperlens-tip{position:fixed;z-index:2147483647;max-width:min(560px,70vw);padding:8px 11px;border-radius:8px;' +
      'background:rgba(28,28,30,.96);color:#f2f2f7;font:13px/1.5 -apple-system,BlinkMacSystemFont,sans-serif;' +
      'box-shadow:0 6px 24px rgba(0,0,0,.28);pointer-events:none;white-space:normal;text-align:left;' +
      'letter-spacing:normal;text-transform:none;opacity:0;transition:opacity .12s}' +
      '#paperlens-tip.on{opacity:1}' +
      '.pl-s.pl-mk-ask{background:rgba(47,111,237,.20);border-radius:2px;cursor:pointer}' +
      '.pl-s.pl-mk-memo{background:rgba(255,204,0,.38);border-radius:2px;cursor:pointer}' +
      '.pl-s.pl-mk-active{background:rgba(255,190,0,.6);box-shadow:0 0 0 2px rgba(255,190,0,.6),0 0 0 3.5px rgba(255,149,0,.9);border-radius:2px}' +
      '#paperlens-menu{position:absolute;z-index:2147483646;display:none;width:max-content;gap:2px;padding:3px;margin:0;' +
      'background:#fff;border:1px solid rgba(0,0,0,.14);border-radius:9px;box-shadow:0 6px 22px rgba(0,0,0,.2);' +
      'font:13px/1.3 -apple-system,BlinkMacSystemFont,sans-serif;letter-spacing:normal;text-transform:none}' +
      '#paperlens-menu button{all:unset;box-sizing:border-box;padding:5px 11px;border-radius:6px;cursor:pointer;' +
      'color:#1d1d1f;font:13px/1.3 -apple-system,BlinkMacSystemFont,sans-serif;white-space:nowrap}' +
      '#paperlens-menu button:hover{background:#f0f0ee}' +
      '#paperlens-menu button::before{content:"";display:inline-block;width:8px;height:8px;border-radius:2px;margin-right:6px;background:#ffcc00}' +
      '#paperlens-menu button[data-a="ask"]::before{background:#2f6fed}';
    // Pages with a strict Content-Security-Policy drop an injected <style>; a constructed sheet is not subject to it.
    try {
      const sheet = new CSSStyleSheet();
      sheet.replaceSync(css);
      document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
      return;
    } catch (e) { /* older WebKit: fall through */ }
    const style = document.createElement('style');
    style.id = 'paperlens-style';
    style.textContent = css;
    (document.head || document.documentElement).appendChild(style);
  }

  function hostOf(el) { return el.closest('[data-pl]'); }

  function group(span) {
    const host = hostOf(span);
    return host ? [...host.querySelectorAll('.pl-s')].filter(s => s.dataset.i === span.dataset.i && hostOf(s) === host) : [span];
  }

  function post(message) {
    const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.paperlens;
    if (h) h.postMessage(message);
  }

  function sentenceRef(span) {
    const host = hostOf(span);
    const rec = host && state.applied.get(host);
    if (!rec || !host.dataset.plId) return null;
    return { id: host.dataset.plId, n: sameId(host.dataset.plId).indexOf(host), sids: rec.sids[+span.dataset.i] || [] };
  }

  function hideTip() {
    clearTimeout(tipTimer);
    if (current) {
      group(current).forEach(s => s.classList.remove('pl-hl'));
      current = null;
      if (state.linked) post({ type: 'leave' });
    }
    if (tip) tip.classList.remove('on');
  }

  function showTip(span, x, y) {
    const host = hostOf(span);
    const rec = host && state.applied.get(host);
    const text = rec && rec.sources[+span.dataset.i];
    if (!text) return;
    if (!tip) {
      tip = document.createElement('div');
      tip.id = 'paperlens-tip';
      document.documentElement.appendChild(tip);
    }
    tip.textContent = text;
    tip.classList.add('on');
    const r = tip.getBoundingClientRect();
    let left = Math.min(Math.max(8, x - r.width / 2), innerWidth - r.width - 8);
    let top = y + 22;
    if (top + r.height > innerHeight - 8) top = Math.max(8, y - r.height - 14);
    tip.style.left = left + 'px';
    tip.style.top = top + 'px';
  }

  function onOver(e) {
    const span = e.target.closest && e.target.closest('.pl-s');
    if (span === current) return;
    hideTip();
    if (!span) return;
    current = span;
    group(span).forEach(s => s.classList.add('pl-hl'));
    if (state.linked) {
      const ref = sentenceRef(span);
      if (ref) post(Object.assign({ type: 'hover' }, ref));
      return;
    }
    const x = e.clientX, y = e.clientY;
    tipTimer = setTimeout(() => { if (current === span) showTip(span, x, y); }, 450);
  }

  // ---- side by side: the other pane's sentence, and scrolling together ----------------------------

  function sameId(id) {
    return [...document.querySelectorAll('[data-pl-id="' + CSS.escape(id) + '"]')];
  }

  function clearRemote() {
    document.querySelectorAll('.pl-hl2').forEach(s => s.classList.remove('pl-hl2'));
  }

  /// Spans of the sentence the other pane points at (same paragraph id, overlapping source sentences).
  function remoteSpans(msg) {
    const hosts = sameId(msg.id);
    const host = hosts[msg.n] || hosts[0];
    const rec = host && state.applied.get(host);
    if (!rec) return [];
    const want = msg.sids || [];
    return [...host.querySelectorAll('.pl-s')].filter(s => {
      if (hostOf(s) !== host) return false;
      const mine = rec.sids[+s.dataset.i] || [];
      return !want.length || !mine.length || mine.some(x => want.indexOf(x) >= 0);
    });
  }

  /// The paragraph at a fixed line of the viewport: {id, n, f (fraction of its height above the line), y}.
  function anchor() {
    const y0 = Math.min(innerHeight * 0.3, 260);
    for (let y = y0; y < innerHeight - 8; y += 48) {
      for (const fx of [0.5, 0.35, 0.65, 0.2, 0.8]) {
        const el = document.elementFromPoint(innerWidth * fx, y);
        const host = el && el.closest && el.closest('[data-pl-id]');
        if (!host) continue;
        const r = host.getBoundingClientRect();
        if (r.height < 1) continue;
        return { id: host.dataset.plId, n: sameId(host.dataset.plId).indexOf(host), f: (y - r.top) / r.height, y };
      }
    }
    return null;
  }

  function scrollInstant(top) {
    state.suppressUntil = Date.now() + 250;
    window.scrollTo({ top: Math.max(0, top), behavior: 'instant' });
  }

  /// Puts the same paragraph at the same line as in the other pane.
  function followScroll(msg) {
    const a = msg.a;
    if (a) {
      const hosts = sameId(a.id);
      const host = hosts[a.n] || hosts[0];
      const r = host && host.getBoundingClientRect();
      if (r && r.height >= 1) { scrollInstant(window.scrollY + r.top + a.f * r.height - a.y); return true; }
    }
    const max = document.documentElement.scrollHeight - innerHeight;
    scrollInstant((msg.p || 0) * max);
    return false;
  }

  function receive(msg) {
    if (!msg) return;
    if (msg.type === 'scroll') { followScroll(msg); return; }
    clearRemote();
    if (msg.type !== 'hover' && msg.type !== 'click') return;
    const spans = remoteSpans(msg);
    spans.forEach(s => s.classList.add('pl-hl2'));
    if (msg.type === 'click' && spans.length) {
      const r = spans[0].getBoundingClientRect();
      if (r.top < 80 || r.bottom > innerHeight - 40) scrollInstant(window.scrollY + r.top - innerHeight * 0.3);
    }
  }

  let scrollQueued = false;
  function onScroll() {
    if (!state.linked || scrollQueued || Date.now() < state.suppressUntil) return;
    scrollQueued = true;
    requestAnimationFrame(() => {
      scrollQueued = false;
      if (Date.now() < state.suppressUntil) return;
      const max = document.documentElement.scrollHeight - innerHeight;
      post({ type: 'scroll', a: anchor(), p: max > 0 ? window.scrollY / max : 0 });
    });
  }

  // ---- memos and questions: marks and the selection menu ---------------------------------------

  // marks: [{ id, kind: "memo"|"ask", paragraphID, indexes: [0-based source sentence numbers] }]
  function paintMarks() {
    document.querySelectorAll('.pl-mk-memo,.pl-mk-ask').forEach(s => { s.classList.remove('pl-mk-memo', 'pl-mk-ask'); delete s.dataset.marks; });
    for (const m of state.marks || []) {
      for (const span of markSpans(m.paragraphID, m.indexes)) {
        span.classList.add('pl-mk-' + m.kind);
        if (m.kind === 'memo') span.classList.remove('pl-mk-ask');
        span.dataset.marks = (span.dataset.marks ? span.dataset.marks + ' ' : '') + m.kind + ':' + m.id;
      }
    }
  }

  function markSpans(paragraphID, indexes) {
    const out = [];
    for (const host of sameId(paragraphID)) {
      const rec = state.applied.get(host);
      if (!rec) continue;
      for (const span of host.querySelectorAll('.pl-s')) {
        if (hostOf(span) !== host) continue;
        const mine = rec.sids[+span.dataset.i] || [];
        if (!indexes || !indexes.length || mine.some(i => indexes.includes(i))) out.push(span);
      }
    }
    return out;
  }

  function setMarks(marks) {
    state.marks = typeof marks === 'string' ? JSON.parse(marks) : (marks || []);
    const busy = state.busy;
    state.busy = true;
    try { paintMarks(); } finally { state.busy = busy; if (state.observer) state.observer.takeRecords(); }
  }

  function clearActive() {
    const busy = state.busy;
    state.busy = true;
    try { document.querySelectorAll('.pl-mk-active').forEach(s => s.classList.remove('pl-mk-active')); }
    finally { state.busy = busy; if (state.observer) state.observer.takeRecords(); }
  }

  function scrollToMark(paragraphID, indexes) {
    const spans = markSpans(paragraphID, indexes);
    if (!spans.length) return false;
    const r = spans[0].getBoundingClientRect();
    window.scrollTo({ top: Math.max(0, window.scrollY + r.top - innerHeight * 0.3), behavior: 'smooth' });
    clearActive();
    spans.forEach(s => s.classList.add('pl-mk-active'));
    return true;
  }

  let menu = null, pick = null;

  function hideMenu() { if (menu) menu.style.display = 'none'; pick = null; }

  function selectedText(range) {
    const box = document.createElement('div');
    box.appendChild(range.cloneContents());
    box.querySelectorAll('.katex, mjx-container, .MathJax').forEach(k => {
      const a = k.querySelector('annotation');
      k.replaceWith(document.createTextNode(a ? a.textContent : k.textContent));
    });
    box.querySelectorAll('script,style').forEach(n => n.remove());
    return box.textContent.replace(/\s+/g, ' ').trim();
  }

  function onSelectionEnd() {
    const sel = window.getSelection();
    if (!sel || sel.isCollapsed || !sel.rangeCount) { hideMenu(); return; }
    const range = sel.getRangeAt(0);
    const startEl = range.startContainer.nodeType === 1 ? range.startContainer : range.startContainer.parentElement;
    let host = startEl && startEl.closest && startEl.closest('[data-pl-id]');
    if (!host) {
      // The selection may start just outside the first translated element.
      const first = [...document.querySelectorAll('[data-pl-id]')].find(h => range.intersectsNode(h));
      host = first || null;
    }
    const rec = host && state.applied.get(host);
    const text = selectedText(range);
    if (!rec || !text) { hideMenu(); return; }
    const idx = [];
    for (const span of host.querySelectorAll('.pl-s')) {
      if (hostOf(span) !== host || !range.intersectsNode(span)) continue;
      for (const i of rec.sids[+span.dataset.i] || []) if (!idx.includes(i)) idx.push(i);
    }
    if (!menu) {
      menu = document.createElement('div');
      menu.id = 'paperlens-menu';
      menu.setAttribute('data-pl', 'ui');
      for (const [action, label] of [['memo', '메모'], ['ask', '질문']]) {
        const b = document.createElement('button');
        b.type = 'button';
        b.dataset.a = action;
        b.textContent = label;
        b.addEventListener('mousedown', e => { e.preventDefault(); e.stopPropagation(); });
        b.addEventListener('click', e => {
          e.preventDefault(); e.stopPropagation();
          if (pick) post({ type: 'annotate', action, id: pick.id, idx: pick.idx, quote: pick.quote });
          hideMenu();
          const s = window.getSelection();
          if (s) s.removeAllRanges();
        });
        menu.appendChild(b);
      }
      // Outside <body>: the page's own scripts and the translation observer do not see it.
      document.documentElement.appendChild(menu);
    }
    pick = { id: host.dataset.plId, idx: idx.sort((a, b) => a - b), quote: text.slice(0, 2000) };
    const rects = range.getClientRects();
    const last = rects.length ? rects[rects.length - 1] : range.getBoundingClientRect();
    menu.style.display = 'flex';
    const w = menu.offsetWidth || 120;
    const x = Math.min(Math.max(8, last.right - w / 2), document.documentElement.clientWidth - w - 8);
    menu.style.left = (x + window.scrollX) + 'px';
    menu.style.top = (last.bottom + window.scrollY + 8) + 'px';
  }

  function onClick(e) {
    const marked = e.target.closest && e.target.closest('.pl-s[data-marks]');
    const sel = window.getSelection();
    if (marked && (!sel || sel.isCollapsed) && !e.target.closest('a')) post({ type: 'markClick', marks: marked.dataset.marks.split(' ') });
    if (!state.linked) return;
    const span = e.target.closest && e.target.closest('.pl-s');
    const ref = span && sentenceRef(span);
    if (ref) post(Object.assign({ type: 'click' }, ref));
  }

  function setOptions(o) {
    if (o && typeof o.linked === 'boolean') {
      state.linked = o.linked;
      hideTip();
      if (!o.linked) clearRemote();
    }
  }

  // ---- lifecycle ------------------------------------------------------------------------------

  function start() {
    ensureChrome();
    document.addEventListener('mouseover', onOver, { passive: true, capture: true });
    document.addEventListener('scroll', hideTip, { passive: true, capture: true });
    document.addEventListener('wheel', hideTip, { passive: true, capture: true });
    document.addEventListener('mouseleave', hideTip, { passive: true });
    window.addEventListener('scroll', onScroll, { passive: true });
    document.addEventListener('click', onClick, { passive: true, capture: true });
    document.addEventListener('mouseup', e => { if (!(menu && menu.contains(e.target))) setTimeout(onSelectionEnd, 0); }, { passive: true, capture: true });
    document.addEventListener('mousedown', e => { clearActive(); if (!(menu && menu.contains(e.target))) hideMenu(); }, { passive: true, capture: true });
    // Sites that re-render (or load more content) get the translation applied again.
    state.observer = new MutationObserver(() => {
      if (state.busy || state.mode !== 'translation') return;
      clearTimeout(state.timer);
      state.timer = setTimeout(apply, 400);
    });
    state.observer.observe(document.body, { childList: true, subtree: true, characterData: true });
  }

  window.__paperlens = {
    extract, apply, setTranslations, setMode, setOptions, receive, anchor, setMarks, scrollToMark,
    sidsOf: (span) => { const r = sentenceRef(span); return JSON.stringify(r ? r.sids : []); },
    stats: () => JSON.stringify({ applied: state.applied.size, known: Object.keys(state.translations).length, mode: state.mode }),
  };
  start();
})();
