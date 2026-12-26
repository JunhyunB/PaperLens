/* PaperLens reader view. Vanilla ES2020, no dependencies except KaTeX (window.katex, optional). */
(function () {
  'use strict';

  const PH_RE = /⟦([^⟧]+)⟧/g;
  const HAS_PH_RE = /⟦[^⟧]+⟧/;
  const MODES = ['translation', 'compare'];
  const THEMES = ['auto', 'light', 'dark'];

  const state = {
    doc: null,
    mode: 'translation',
    fontSize: 17,
    theme: 'auto',
    embedded: false,
    basePath: '',
    root: null,
    rows: new Map(),       // paragraphId -> { row, para, kind, prefix }
    rowList: [],           // paragraph rows in document order (for top paragraph lookup)
    open: new Set(),       // paragraph ids whose original is expanded (translation mode)
    mathCache: new Map(),
    hlGroup: null,
    hlEls: [],
    crumb: [],
    crumbEl: null,
    topId: null,
    readySent: false,
    listenersBound: false,
    scrollTimer: null,
  };

  /* ---------- bridge ---------- */

  function post(type, extra) {
    const msg = Object.assign({ type: type }, extra || {});
    try {
      const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.paperlens;
      if (h) h.postMessage(msg);
    } catch (e) { /* ignore */ }
    try { window.dispatchEvent(new CustomEvent('paperlens:' + type, { detail: msg })); } catch (e) { /* ignore */ }
  }

  /* ---------- small DOM helpers ---------- */

  function el(tag, cls, attrs) {
    const n = document.createElement(tag);
    if (cls) n.className = cls;
    if (attrs) for (const k in attrs) if (attrs[k] != null) n.setAttribute(k, attrs[k]);
    return n;
  }

  function translations() {
    const t = state.doc && state.doc.translation;
    return (t && t.paragraphs) || {};
  }

  function resolvePath(p) {
    if (!p) return p;
    if (/^[a-z][a-z0-9+.-]*:/i.test(p) || p.startsWith('/')) return p;
    const enc = p.split('/').map(function (seg) {
      try { return encodeURIComponent(decodeURIComponent(seg)); } catch (e) { return encodeURIComponent(seg); }
    }).join('/');
    return state.basePath + enc;
  }

  /* ---------- math ---------- */

  function katexHTML(tex, display) {
    if (!window.katex) return null;
    try {
      return window.katex.renderToString(tex, { displayMode: display, throwOnError: false, strict: 'ignore', output: 'htmlAndMathml' });
    } catch (e) {
      return null;
    }
  }

  function mathSpan(id) {
    const span = el('span', 'pl-math');
    const map = (state.doc && state.doc.paper && state.doc.paper.inlineMath) || {};
    const tex = map[id];
    if (tex == null) {
      span.textContent = '⟦' + id + '⟧';
      span.classList.add('pl-math-missing');
      return span;
    }
    let html = state.mathCache.get(id);
    if (html === undefined) {
      html = katexHTML(tex, false);
      state.mathCache.set(id, html);
    }
    if (html) span.innerHTML = html;
    else { span.textContent = tex; span.classList.add('pl-math-raw'); }
    return span;
  }

  function appendRich(parent, text) {
    text = text == null ? '' : String(text);
    let last = 0;
    PH_RE.lastIndex = 0;
    let m;
    while ((m = PH_RE.exec(text))) {
      if (m.index > last) parent.appendChild(document.createTextNode(text.slice(last, m.index)));
      parent.appendChild(mathSpan(m[1]));
      last = PH_RE.lastIndex;
    }
    if (last < text.length) parent.appendChild(document.createTextNode(text.slice(last)));
  }

  /* ---------- sentence groups ---------- */

  // Returns { src: Map(sourceSentenceId -> group), ko: [group per translated sentence] | null }
  function computeGroups(para, tp) {
    const pid = para.id;
    const sids = (para.sentences || []).map(function (s) { return s.id; });
    const src = new Map();
    const usable = tp && tp.status === 'done' && Array.isArray(tp.sentences) && tp.sentences.length > 0;
    if (!usable) {
      sids.forEach(function (sid, i) { src.set(sid, pid + ':u' + i); });
      return { src: src, ko: null };
    }
    if (tp.alignment === 'paragraph') {
      const g = pid + ':*';
      sids.forEach(function (sid) { src.set(sid, g); });
      return { src: src, ko: tp.sentences.map(function () { return g; }) };
    }
    // Union-find over translated sentence indices; components sharing a source sentence merge.
    const n = tp.sentences.length;
    const parent = Array.from({ length: n }, function (_, i) { return i; });
    function find(i) { while (parent[i] !== i) { parent[i] = parent[parent[i]]; i = parent[i]; } return i; }
    function union(a, b) { a = find(a); b = find(b); if (a !== b) { if (a < b) parent[b] = a; else parent[a] = b; } }
    const bySid = new Map();
    tp.sentences.forEach(function (s, k) {
      (Array.isArray(s.src) ? s.src : []).forEach(function (sid) {
        if (!bySid.has(sid)) bySid.set(sid, []);
        bySid.get(sid).push(k);
      });
    });
    bySid.forEach(function (ks) { for (let i = 1; i < ks.length; i++) union(ks[0], ks[i]); });
    const ko = tp.sentences.map(function (_, k) { return pid + ':' + find(k); });
    sids.forEach(function (sid, i) {
      const ks = bySid.get(sid);
      src.set(sid, ks && ks.length ? pid + ':' + find(ks[0]) : pid + ':u' + i);
    });
    return { src: src, ko: ko };
  }

  /* ---------- paragraph rows ---------- */

  const KIND_TAG = { title: 'h1', h1: 'h2', h2: 'h3', h3: 'h4', h4: 'h5' };

  function makePrefix(prefix) {
    if (!prefix) return null;
    const s = el('span', prefix.cls);
    s.textContent = prefix.text;
    return s;
  }

  function paraRow(para, kind, prefix) {
    const tag = KIND_TAG[kind] || 'div';
    const row = el('div', 'pl-row pl-k-' + kind);
    row.dataset.pid = para.id;
    row.id = 'pl-' + para.id;
    if (kind === 'li') row.setAttribute('role', 'listitem');
    const srcCell = el(tag, 'pl-cell pl-src', { lang: 'en' });
    const koCell = el(tag, 'pl-cell pl-ko', { lang: 'ko' });
    row.appendChild(srcCell);
    row.appendChild(koCell);
    const entry = { row: row, para: para, kind: kind, prefix: prefix, src: srcCell, ko: koCell };
    state.rows.set(para.id, entry);
    fillRow(entry);
    return row;
  }

  function appendSentences(cell, sentences, groupOf, withSid) {
    sentences.forEach(function (s, i) {
      if (i > 0) cell.appendChild(document.createTextNode(' '));
      const span = el('span', 'pl-s');
      if (withSid && s.id) span.dataset.sid = s.id;
      const g = groupOf(s, i);
      if (g) span.dataset.group = g;
      appendRich(span, s.text != null ? s.text : s.ko);
      cell.appendChild(span);
    });
  }

  function badge(text, cls) {
    const b = el('span', 'pl-badge ' + cls);
    b.textContent = text;
    return b;
  }

  function fillRow(entry) {
    const para = entry.para;
    const tp = translations()[para.id];
    const groups = computeGroups(para, tp);
    const sents = para.sentences || [];
    const row = entry.row;

    entry.src.textContent = '';
    entry.ko.textContent = '';

    // original side
    const p1 = makePrefix(entry.prefix);
    if (p1) entry.src.appendChild(p1);
    const srcText = el('span', 'pl-text');
    appendSentences(srcText, sents, function (s) { return groups.src.get(s.id); }, true);
    entry.src.appendChild(srcText);

    // translation side
    const p2 = makePrefix(entry.prefix);
    if (p2) entry.ko.appendChild(p2);
    const koText = el('span', 'pl-text');
    let st;
    if (!tp) st = 'pending';
    else if (tp.status === 'failed') st = 'failed';
    else if (groups.ko) st = 'done';
    else st = 'failed';

    if (st === 'done') {
      appendSentences(koText, tp.sentences, function (_, k) { return groups.ko[k]; }, false);
      Array.prototype.forEach.call(koText.children, function (span, k) {
        const src = tp.sentences[k] && Array.isArray(tp.sentences[k].src) ? tp.sentences[k].src : [];
        if (src.length) span.dataset.src = src.join(' ');
      });
      entry.ko.appendChild(koText);
    } else {
      koText.classList.add('pl-fallback');
      koText.setAttribute('lang', 'en');
      appendSentences(koText, sents, function () { return null; }, false);
      entry.ko.appendChild(koText);
      const status = el('span', 'pl-status');
      if (st === 'pending') {
        status.appendChild(badge('번역 중', 'pl-badge-pending'));
      } else {
        status.appendChild(badge('실패', 'pl-badge-failed'));
        const btn = el('button', 'pl-retry', { type: 'button' });
        btn.dataset.retry = para.id;
        btn.textContent = '다시 시도';
        status.appendChild(btn);
        if (tp && (tp.errorDetail || tp.error)) {
          const why = el('span', 'pl-reason');
          why.textContent = String(tp.errorDetail || tp.error);
          status.appendChild(why);
        }
      }
      entry.ko.appendChild(status);
    }

    row.classList.remove('pl-st-pending', 'pl-st-failed', 'pl-st-done', 'pl-align-paragraph');
    row.classList.add('pl-st-' + st);
    if (st === 'done' && tp.alignment === 'paragraph') row.classList.add('pl-align-paragraph');
    row.classList.toggle('pl-open', state.open.has(para.id));
    paintMarks(entry);
  }

  /* ---------- memos and questions: marks and the selection menu ---------- */

  function spanSids(span) {
    if (span.dataset.sid) return [span.dataset.sid];
    return span.dataset.src ? span.dataset.src.split(' ') : [];
  }

  // Colours the sentences of one row that a memo (yellow) or a question (blue) is attached to.
  function paintMarks(entry) {
    const spans = entry.row.querySelectorAll('.pl-s');
    spans.forEach(function (n) { n.classList.remove('pl-mark-memo', 'pl-mark-ask'); delete n.dataset.marks; });
    (state.marks || []).forEach(function (m) {
      if (m.paragraphID !== entry.para.id) return;
      const want = m.sentenceIDs || [];
      spans.forEach(function (n) {
        const ids = spanSids(n);
        const hit = want.length === 0 || ids.some(function (id) { return want.indexOf(id) >= 0; });
        if (!hit) return;
        n.classList.add('pl-mark-' + m.kind);
        if (m.kind === 'memo') n.classList.remove('pl-mark-ask');
        n.dataset.marks = (n.dataset.marks ? n.dataset.marks + ' ' : '') + m.kind + ':' + m.id;
      });
    });
  }

  function paintAllMarks() { state.rows.forEach(paintMarks); }

  function clearActive() {
    document.querySelectorAll('.pl-mark-active').forEach(function (n) { n.classList.remove('pl-mark-active'); });
  }

  /* ---------- the bookmark: a line "여기까지 읽음" between two paragraphs ---------- */

  let lineEl = null, ghostEl = null, ghostAt = -1, ghostTimer = null, showWhenSet = false;

  // The outermost block that begins with the paragraph after row i (a figure, a list, a whole section);
  // null after the last one. Equations, tables and code after a paragraph belong to it.
  function blockAfter(i) {
    const row = state.rowList[i];
    let n = state.rowList[i + 1];
    if (!n) return null;
    while (n.parentElement && !n.parentElement.contains(row)) n = n.parentElement;
    return n;
  }

  // The space between paragraph i and what follows it, in the window.
  function gapAfter(i) {
    const n = blockAfter(i);
    let prev = n ? n.previousElementSibling : state.root.lastElementChild;
    if (prev && prev === lineEl) prev = prev.previousElementSibling;
    const top = (prev || state.rowList[i]).getBoundingClientRect().bottom;
    return { top: top, bottom: n ? n.getBoundingClientRect().top : top + 40 };
  }

  // The paragraph above the space at that height, -1 when there is text. Lines are spaced widely, so a few
  // pixels of a paragraph's box still are space. The title is not a place to stop at.
  function gapAt(y) {
    const list = state.rowList;
    let lo = 0, hi = list.length - 1, at = -1;
    while (lo <= hi) {
      const mid = (lo + hi) >> 1;
      if (list[mid].getBoundingClientRect().top <= y) { at = mid; lo = mid + 1; } else hi = mid - 1;
    }
    for (const i of [at, at - 1]) {
      if (i < 1) continue;
      const g = gapAfter(i);
      if (y >= g.top - 4 && y <= g.bottom + 4) return i;
    }
    return -1;
  }

  function bookmarkIndex() {
    const entry = state.bookmark && state.rows.get(state.bookmark.id);
    return entry ? state.rowList.indexOf(entry.row) : -1;
  }

  function lineBox(cls, when) {
    const line = el('div', cls);
    const label = el('b');
    label.textContent = '여기까지 읽음';
    line.appendChild(label);
    if (when) {
      const time = el('span');
      time.textContent = when;
      line.appendChild(time);
    }
    return line;
  }

  function paintBookmark() {
    if (lineEl) lineEl.remove();
    lineEl = null;
    hideGhost();
    const i = bookmarkIndex();
    const next = i < 0 ? null : blockAfter(i);
    if (i >= 0) {
      lineEl = lineBox('pl-line', state.bookmark.when);
      lineEl.title = '누르면 지워집니다';
      if (next) next.parentElement.insertBefore(lineEl, next); else state.root.appendChild(lineEl);
    }
    // What lies before the line is fainter; the title stays.
    state.root.querySelectorAll('.pl-row').forEach(function (row) {
      const read = !!lineEl && !row.closest('.pl-header, .pl-colhead') && !!(lineEl.compareDocumentPosition(row) & Node.DOCUMENT_POSITION_PRECEDING);
      row.classList.toggle('pl-read', read);
    });
    fitLine();
  }

  // The line runs over the whole sheet, wider than the text column.
  function fitLine() { document.documentElement.style.setProperty('--pl-sheet', document.documentElement.clientWidth + 'px'); }

  function hideGhost() {
    clearTimeout(ghostTimer);
    ghostAt = -1;
    if (ghostEl) ghostEl.style.display = 'none';
    if (state.root) state.root.classList.remove('pl-at-gap');
  }

  function onMove(e) {
    const t = e.target;
    const i = e.buttons || !t.closest || t.closest('a, button, .pl-line') ? -1 : gapAt(e.clientY);
    if (i === ghostAt) return;
    hideGhost();
    if (i < 0 || i === bookmarkIndex()) return;
    ghostAt = i;
    // Not while the pointer only passes.
    ghostTimer = setTimeout(function () {
      if (!ghostEl) { ghostEl = lineBox('pl-ghost'); document.body.appendChild(ghostEl); }
      const g = gapAfter(i), box = state.root.getBoundingClientRect();
      ghostEl.style.display = 'flex';
      ghostEl.style.left = (box.left + window.scrollX + 24) + 'px';
      ghostEl.style.width = (box.width - 48) + 'px';
      ghostEl.style.top = ((g.top + Math.min(g.bottom, g.top + 40)) / 2 + window.scrollY - 11) + 'px';
      state.root.classList.add('pl-at-gap');
    }, 90);
  }

  // True when the click was for the bookmark.
  function clickedGap(e) {
    const t = e.target;
    if (dragState.moved || t.closest('a, button')) return false;
    const i = t.closest('.pl-line') ? bookmarkIndex() : gapAt(e.clientY);
    if (i < 0) return false;
    post('bookmark', { id: i === bookmarkIndex() ? null : state.rowList[i].dataset.pid });
    return true;
  }

  let menuEl = null;
  let menuPick = null;

  function hideMenu() { if (menuEl) menuEl.style.display = 'none'; menuPick = null; }

  // The selected text as a reader sees it: KaTeX renders every formula twice (MathML + HTML).
  function selectionText(range) {
    const box = document.createElement('div');
    box.appendChild(range.cloneContents());
    box.querySelectorAll('.katex').forEach(function (k) {
      const a = k.querySelector('annotation');
      k.replaceWith(document.createTextNode(a ? a.textContent : k.textContent));
    });
    box.querySelectorAll('.katex-html, .katex-mathml, .pl-status, .pl-prefix').forEach(function (n) { n.remove(); });
    return box.textContent.replace(/\s+/g, ' ').trim();
  }

  function onSelectionEnd() {
    const sel = window.getSelection();
    if (!sel || sel.isCollapsed || !sel.rangeCount) { hideMenu(); return; }
    const range = sel.getRangeAt(0);
    const startEl = range.startContainer.nodeType === 1 ? range.startContainer : range.startContainer.parentElement;
    const row = startEl && startEl.closest ? startEl.closest('.pl-row[data-pid]') : null;
    const text = selectionText(range);
    if (!row || !text) { hideMenu(); return; }
    const sids = [];
    row.querySelectorAll('.pl-s').forEach(function (n) {
      if (!range.intersectsNode(n)) return;
      spanSids(n).forEach(function (id) { if (sids.indexOf(id) < 0) sids.push(id); });
    });
    if (!sids.length) {
      // A paragraph that is not translated yet: its fallback spans stand for the source sentences in order.
      const entry = state.rows.get(row.dataset.pid);
      const cell = startEl.closest('.pl-cell');
      if (entry && cell) {
        Array.prototype.forEach.call(cell.querySelectorAll('.pl-s'), function (n, i) {
          const s = (entry.para.sentences || [])[i];
          if (s && range.intersectsNode(n) && sids.indexOf(s.id) < 0) sids.push(s.id);
        });
      }
    }
    if (!menuEl) {
      menuEl = el('div', 'pl-menu');
      [['memo', '메모'], ['ask', '질문']].forEach(function (item) {
        const b = el('button', 'pl-menu-btn pl-menu-' + item[0], { type: 'button' });
        b.textContent = item[1];
        b.addEventListener('mousedown', function (e) { e.preventDefault(); });
        b.addEventListener('click', function (e) {
          e.stopPropagation();
          if (menuPick) post('annotate', { action: item[0], id: menuPick.pid, sids: menuPick.sids, quote: menuPick.quote });
          hideMenu();
          const s = window.getSelection();
          if (s) s.removeAllRanges();
        });
        menuEl.appendChild(b);
      });
      document.body.appendChild(menuEl);
    }
    menuPick = { pid: row.dataset.pid, sids: sids, quote: text.slice(0, 2000) };
    const rects = range.getClientRects();
    const last = rects.length ? rects[rects.length - 1] : range.getBoundingClientRect();
    menuEl.style.display = 'flex';
    const w = menuEl.offsetWidth || 110;
    const x = Math.min(Math.max(8, last.right - w / 2), document.documentElement.clientWidth - w - 8);
    menuEl.style.left = (x + window.scrollX) + 'px';
    menuEl.style.top = (last.bottom + window.scrollY + 8) + 'px';
  }

  // Non-paragraph label row (e.g. "Abstract" / "초록"); both cells, no paragraph id.
  function labelRow(cls, en, ko) {
    const row = el('div', 'pl-row pl-label-row ' + cls);
    const a = el('div', 'pl-cell pl-src', { lang: 'en' });
    a.textContent = en;
    const b = el('div', 'pl-cell pl-ko', { lang: 'ko' });
    b.textContent = ko;
    row.appendChild(a);
    row.appendChild(b);
    return row;
  }

  /* ---------- non-translatable blocks ---------- */

  function equationBlock(b) {
    const wrap = el('div', 'pl-row pl-span pl-eq', { id: b.id || null });
    const gutter = el('span', 'pl-eq-gutter', { 'aria-hidden': 'true' });
    const math = el('div', 'pl-eq-math');
    const html = katexHTML(b.latex || '', true);
    if (html) math.innerHTML = html;
    else { math.textContent = b.latex || ''; math.classList.add('pl-math-raw'); }
    const num = el('span', 'pl-eq-num');
    num.textContent = b.number || '';
    wrap.appendChild(gutter);
    wrap.appendChild(math);
    wrap.appendChild(num);
    return wrap;
  }

  function codeBlock(b) {
    const wrap = el('div', 'pl-row pl-span pl-codeblock', { id: b.id || null });
    const pre = el('pre', 'pl-code', { lang: 'en' });
    const code = el('code');
    code.textContent = b.text || '';
    pre.appendChild(code);
    wrap.appendChild(pre);
    return wrap;
  }

  /// The picture of a button, or a word about it when its file is not there.
  function showImage(btn, label, again) {
    const img = el('img', null, { src: resolvePath(btn.dataset.path) + (again ? '?again=' + again : ''), alt: label, decoding: 'async', draggable: 'false' });
    img.addEventListener('error', function () {
      btn.classList.add('pl-img-missing');
      btn.dataset.label = label;
      missingText(btn);
    }, { once: true });
    btn.classList.remove('pl-img-missing');
    btn.replaceChildren(img);
  }

  function missingText(btn) {
    if (state.imagesComing) { btn.textContent = '그림을 받는 중...'; return; }
    const again = el('span', 'pl-img-again');
    again.textContent = '다시 받기';
    btn.replaceChildren('그림을 받지 못했습니다. ', again);
  }

  function figureBlock(b) {
    const fig = el('figure', 'pl-figure', { id: b.id || null });
    const imgs = el('div', 'pl-row pl-span pl-fig-imgs');
    (b.images || []).forEach(function (path, i) {
      const btn = el('button', 'pl-img-btn', { type: 'button', 'aria-label': (b.label || 'Figure') + ' 이미지 ' + (i + 1) + ' 크게 보기' });
      btn.dataset.path = path;
      btn.dataset.figure = b.id || '';
      if (b.svg && b.svg[path]) {
        // TikZ pictures: inline markup so foreignObject text and fonts render.
        const holder = el('div', 'pl-inline-svg pl-drawing');
        sanitizeInto(holder, b.svg[path]);
        btn.appendChild(holder);
        imgs.appendChild(btn);
        return;
      }
      showImage(btn, b.label || '');
      imgs.appendChild(btn);
    });
    fig.appendChild(imgs);
    fig.appendChild(captionRow(b));
    return fig;
  }

  function captionRow(b) {
    const prefix = b.label ? { cls: 'pl-label', text: b.label } : null;
    if (b.caption) return paraRow(b.caption, 'caption', prefix);
    const row = el('div', 'pl-row pl-span pl-k-caption');
    if (b.label) row.appendChild(makePrefix(prefix));
    return row;
  }

  function sanitizeInto(container, html) {
    const t = document.createElement('template');
    t.innerHTML = html || '';
    const frag = t.content;
    frag.querySelectorAll('script,style,iframe,object,embed,link,meta,form,input,textarea,select,button,frame,frameset,base').forEach(function (n) { n.remove(); });
    frag.querySelectorAll('*').forEach(function (n) {
      Array.from(n.attributes).forEach(function (a) {
        const nm = a.name.toLowerCase();
        if (nm.startsWith('on')) n.removeAttribute(a.name);
        else if ((nm === 'href' || nm === 'src' || nm === 'xlink:href' || nm === 'action') && /^\s*javascript:/i.test(a.value)) n.removeAttribute(a.name);
        else if (nm === 'id') n.removeAttribute(a.name); // avoid id collisions with reader ids
      });
      if (n.tagName === 'IMG' && n.getAttribute('src')) n.setAttribute('src', resolvePath(n.getAttribute('src')));
    });
    // inline math placeholders inside table text (if any)
    const walker = document.createTreeWalker(frag, NodeFilter.SHOW_TEXT);
    const hits = [];
    while (walker.nextNode()) if (HAS_PH_RE.test(walker.currentNode.nodeValue)) hits.push(walker.currentNode);
    hits.forEach(function (tn) {
      const span = document.createElement('span');
      appendRich(span, tn.nodeValue);
      tn.parentNode.replaceChild(span, tn);
    });
    container.appendChild(frag);
  }

  function tableBlock(b) {
    const wrap = el('div', 'pl-tableblock', { id: b.id || null });
    wrap.appendChild(captionRow(b));
    const row = el('div', 'pl-row pl-span pl-table-row');
    const scroll = el('div', 'pl-table-scroll', { tabindex: '0', role: 'region', 'aria-label': b.label || 'Table', lang: 'en' });
    sanitizeInto(scroll, b.html);
    row.appendChild(scroll);
    wrap.appendChild(row);
    return wrap;
  }

  function listBlock(b) {
    const wrap = el('div', 'pl-list' + (b.ordered ? ' pl-ol' : ' pl-ul'), { id: b.id || null, role: 'list' });
    (b.items || []).forEach(function (item, i) {
      const prefix = { cls: 'pl-marker', text: b.ordered ? (i + 1) + '.' : '•' };
      wrap.appendChild(paraRow(item, 'li', prefix));
    });
    return wrap;
  }

  function renderBlock(b) {
    switch (b && b.type) {
      case 'paragraph': return paraRow(b, 'p', null);
      case 'equation': return equationBlock(b);
      case 'figure': return figureBlock(b);
      case 'table': return tableBlock(b);
      case 'list': return listBlock(b);
      case 'code': return codeBlock(b);
      default: return null;
    }
  }

  /* ---------- document ---------- */

  function formatDate(s) {
    if (!s || typeof s !== 'string') return null;
    const m = /^(\d{4}-\d{2}-\d{2})/.exec(s);
    return m ? m[1] : null;
  }

  function paintCrumb() {
    if (!state.crumbEl) return;
    state.crumbEl.textContent = state.crumb.join('  /  ');
    state.crumbEl.hidden = !state.crumb.length;
  }

  function build() {
    const root = state.root;
    const paper = state.doc.paper || {};
    state.rows.clear();
    state.hlGroup = null;
    state.hlEls = [];
    root.textContent = '';

    root.appendChild(labelRow('pl-colhead', '원문', '번역'));

    const header = el('header', 'pl-header');
    // Where the paper is filed (app only): "folder / kind".
    state.crumbEl = el('p', 'pl-crumb');
    header.appendChild(state.crumbEl);
    paintCrumb();
    if (paper.title) header.appendChild(paraRow(paper.title, 'title', null));
    const metaRow = el('div', 'pl-row pl-span pl-meta');
    if (Array.isArray(paper.authors) && paper.authors.length) {
      const a = el('p', 'pl-authors', { lang: 'en' });
      a.textContent = paper.authors.join(', ');
      metaRow.appendChild(a);
    }
    const bits = [];
    if (paper.arxivId) bits.push('arXiv:' + paper.arxivId);
    const pub = formatDate(paper.meta && paper.meta.published);
    if (pub) bits.push(pub);
    if (bits.length) {
      const m = el('p', 'pl-pubinfo', { lang: 'en' });
      m.textContent = bits.join('  ·  ');
      metaRow.appendChild(m);
    }
    if (metaRow.childNodes.length) header.appendChild(metaRow);
    root.appendChild(header);

    if (paper.abstract) {
      const abs = el('section', 'pl-abstract', { id: 'abstract' });
      abs.appendChild(labelRow('pl-abstract-label', 'Abstract', '초록'));
      abs.appendChild(paraRow(paper.abstract, 'p', null));
      root.appendChild(abs);
    }

    (paper.sections || []).forEach(function (sec) {
      const lvl = Math.min(4, Math.max(1, sec.level | 0 || 1));
      const s = el('section', 'pl-section pl-l' + lvl, { id: sec.id || null });
      const prefix = sec.number ? { cls: 'pl-num', text: sec.number } : null;
      if (sec.heading) {
        s.appendChild(paraRow(sec.heading, 'h' + lvl, prefix));
      } else if (sec.number) {
        const r = el('div', 'pl-row pl-span pl-k-h' + lvl);
        r.appendChild(makePrefix(prefix));
        s.appendChild(r);
      }
      (sec.blocks || []).forEach(function (b) {
        const n = renderBlock(b);
        if (n) s.appendChild(n);
      });
      root.appendChild(s);
    });

    state.rowList = Array.from(root.querySelectorAll('.pl-row[data-pid]'));
  }

  /* ---------- hover ---------- */

  function clearHighlight() {
    state.hlEls.forEach(function (n) { n.classList.remove('hl'); });
    state.hlEls = [];
    state.hlGroup = null;
  }

  function setHighlight(g) {
    if (g === state.hlGroup) return;
    clearHighlight();
    if (!g) return;
    state.hlGroup = g;
    const sel = '[data-group="' + (window.CSS && CSS.escape ? CSS.escape(g) : g.replace(/"/g, '\\"')) + '"]';
    state.hlEls = Array.from(state.root.querySelectorAll(sel));
    state.hlEls.forEach(function (n) { n.classList.add('hl'); });
  }

  function onOver(e) {
    const t = e.target && e.target.closest ? e.target.closest('[data-group]') : null;
    setHighlight(t ? t.dataset.group : null);
  }

  /* ---------- clicks ---------- */

  const dragState = { x: 0, y: 0, moved: false };

  function onClick(e) {
    const t = e.target;
    if (!t || !t.closest) return;
    const retry = t.closest('button.pl-retry');
    if (retry) {
      const id = retry.dataset.retry;
      retry.disabled = true;
      retry.textContent = '요청함';
      post('retry', { id: id });
      return;
    }
    const imgBtn = t.closest('.pl-img-btn');
    if (imgBtn) {
      if (imgBtn.classList.contains('pl-img-missing')) {
        if (!state.imagesComing) post('fetchImages', {});
        return;
      }
      post('openImage', { figure: imgBtn.dataset.figure, path: imgBtn.dataset.path });
      return;
    }
    if (t.closest('a, button, .pl-table-scroll')) return;
    if (clickedGap(e)) return;
    const row = t.closest('.pl-row[data-pid]');
    if (!row) return;
    // Ignore clicks that end a drag-selection (copying text); a double-click's word selection is fine.
    if (dragState.moved) return;
    const id = row.dataset.pid;
    const marked = t.closest('.pl-s[data-marks]');
    if (marked) { post('markClick', { marks: marked.dataset.marks.split(' ') }); return; }
    const groupEl = t.closest('[data-group]');
    post('paragraphClick', { id: id, group: groupEl ? groupEl.dataset.group : null, sid: groupEl && groupEl.dataset.sid ? groupEl.dataset.sid : null });
    if (state.mode === 'translation') api.toggleOriginal(id);
  }

  /* ---------- scroll position ---------- */

  const TOP_OFFSET = 12;

  // Height of the sticky column header (wide compare mode only).
  function stickyOffset() {
    const ch = state.root && state.root.querySelector('.pl-colhead');
    if (!ch || getComputedStyle(ch).position !== 'sticky') return 0;
    return ch.getBoundingClientRect().height;
  }

  function topRow() {
    const edge = TOP_OFFSET + stickyOffset();
    const list = state.rowList;
    let lo = 0, hi = list.length - 1, ans = -1;
    while (lo <= hi) {
      const mid = (lo + hi) >> 1;
      const r = list[mid].getBoundingClientRect();
      if (r.bottom > edge) { ans = mid; hi = mid - 1; } else lo = mid + 1;
    }
    return ans >= 0 ? list[ans] : null;
  }

  function checkTop() {
    state.scrollTimer = null;
    const r = topRow();
    const id = r ? r.dataset.pid : null;
    if (id && id !== state.topId) {
      state.topId = id;
      post('topParagraph', { id: id });
    }
  }

  function onScroll() {
    hideGhost();
    if (state.scrollTimer) return;
    state.scrollTimer = setTimeout(checkTop, 150);
  }

  // Run fn() while keeping the top-most visible paragraph at the same viewport offset.
  function preserveAnchor(fn) {
    const anchor = topRow();
    const before = anchor ? anchor.getBoundingClientRect().top : 0;
    fn();
    if (anchor && anchor.isConnected && window.scrollY > 0) {
      const after = anchor.getBoundingClientRect().top;
      if (Math.abs(after - before) > 0.5) window.scrollBy(0, after - before);
    }
  }

  // Brings a node to the upper third of the window and keeps it there while the pictures of a paper that was
  // just opened come in above it. Ends as soon as the reader does anything.
  let stopAim = function () {};

  function aimAt(node) {
    stopAim();
    const place = function (behavior) {
      const y = node.getBoundingClientRect().top + window.scrollY - Math.max(80, window.innerHeight * 0.3);
      window.scrollTo({ top: Math.max(0, y), behavior: behavior });
    };
    const opened = performance.now() - state.loadedAt < 2000;
    place(opened ? 'instant' : 'smooth');
    let height = document.body.scrollHeight;
    const watch = new ResizeObserver(function () {
      if (document.body.scrollHeight === height) return;
      height = document.body.scrollHeight;
      if (node.isConnected) place('instant'); else stopAim();
    });
    watch.observe(document.body);
    const ends = ['wheel', 'mousedown', 'keydown', 'touchstart'];
    const timer = setTimeout(function () { stopAim(); }, 6000);
    stopAim = function () {
      watch.disconnect();
      clearTimeout(timer);
      ends.forEach(function (e) { window.removeEventListener(e, stopAim, true); });
      stopAim = function () {};
    };
    ends.forEach(function (e) { window.addEventListener(e, stopAim, { capture: true, passive: true }); });
  }

  /* ---------- API ---------- */

  function applyMode(mode) {
    const html = document.documentElement;
    MODES.forEach(function (m) { html.classList.toggle('pl-mode-' + m, m === mode); });
    state.mode = mode;
  }

  function applyTheme(theme) {
    const html = document.documentElement;
    if (theme === 'light' || theme === 'dark') html.setAttribute('data-theme', theme);
    else html.removeAttribute('data-theme');
    state.theme = theme;
  }

  function applyFontSize(px) {
    const n = Math.max(11, Math.min(32, Number(px) || 17));
    document.documentElement.style.setProperty('--pl-fs', n + 'px');
    state.fontSize = n;
  }

  function ensureRoot() {
    let root = document.getElementById('pl-doc');
    if (!root) {
      root = el('main', 'pl-doc', { id: 'pl-doc' });
      document.body.appendChild(root);
    }
    state.root = root;
    if (!state.listenersBound) {
      root.addEventListener('mouseover', onOver);
      root.addEventListener('mouseleave', function () { clearHighlight(); hideGhost(); });
      root.addEventListener('mousedown', function (e) { dragState.x = e.clientX; dragState.y = e.clientY; dragState.moved = false; });
      root.addEventListener('mousemove', function (e) {
        if (e.buttons === 1 && (Math.abs(e.clientX - dragState.x) > 4 || Math.abs(e.clientY - dragState.y) > 4)) dragState.moved = true;
      });
      root.addEventListener('mousemove', onMove);
      root.addEventListener('click', onClick);
      document.addEventListener('mouseup', function (e) {
        if (menuEl && menuEl.contains(e.target)) return;
        setTimeout(onSelectionEnd, 0);
      });
      document.addEventListener('mousedown', function (e) { clearActive(); if (!(menuEl && menuEl.contains(e.target))) hideMenu(); });
      window.addEventListener('scroll', onScroll, { passive: true });
      window.addEventListener('resize', function () { fitLine(); onScroll(); }, { passive: true });
      state.listenersBound = true;
    }
    return root;
  }

  const api = {
    version: '2.0.0',

    load: function (doc, options) {
      if (typeof doc === 'string') doc = JSON.parse(doc);
      if (!doc || !doc.paper) throw new Error('PaperLens.load: document.paper is required');
      const o = options || {};
      ensureRoot();
      stopAim();
      state.loadedAt = performance.now();
      const another = !state.doc || state.doc.paper.id !== doc.paper.id;
      state.doc = doc;
      if (!state.doc.translation) state.doc.translation = { targetLanguage: 'ko', paragraphs: {} };
      if (!state.doc.translation.paragraphs) state.doc.translation.paragraphs = {};
      let bp = o.basePath != null ? String(o.basePath) : '';
      if (bp && !bp.endsWith('/')) bp += '/';
      state.basePath = bp;
      state.embedded = !!o.embedded;
      state.crumb = Array.isArray(o.crumb) ? o.crumb : [];
      document.documentElement.classList.toggle('pl-embedded', state.embedded);
      state.mathCache.clear();
      state.open = new Set();
      if (doc.paper.title && doc.paper.title.id) state.open.add(doc.paper.title.id);
      applyMode(MODES.indexOf(o.mode) >= 0 ? o.mode : state.mode);
      if (o.fontSize != null) applyFontSize(o.fontSize); else applyFontSize(state.fontSize);
      applyTheme(THEMES.indexOf(o.theme) >= 0 ? o.theme : state.theme);
      const title = doc.paper.title && doc.paper.title.sentences ? doc.paper.title.sentences.map(function (s) { return s.text; }).join(' ') : '';
      document.title = title ? title.replace(PH_RE, '') : 'PaperLens';
      state.topId = null;
      state.bookmark = null;
      lineEl = null;
      build();
      if (another) window.scrollTo(0, 0);
      checkTop();
      if (!state.readySent) {
        state.readySent = true;
        post('ready');
      }
    },

    updateParagraphs: function (map) {
      if (!state.doc || !map) return;
      if (typeof map === 'string') map = JSON.parse(map);
      const paras = state.doc.translation.paragraphs;
      const hovered = state.hlGroup;
      clearHighlight();
      preserveAnchor(function () {
        Object.keys(map).forEach(function (pid) {
          const tp = map[pid];
          if (tp == null) delete paras[pid]; else paras[pid] = tp;
          const entry = state.rows.get(pid);
          if (entry) fillRow(entry);
        });
      });
      if (hovered && !(hovered.slice(0, hovered.lastIndexOf(":")) in map)) setHighlight(hovered);
    },

    setMode: function (mode) {
      if (MODES.indexOf(mode) < 0 || mode === state.mode) return;
      const anchor = topRow();
      // Where the translation column sits now, to animate from there (see pl-shift in reader.css).
      const pick = function (row) { return row && !row.classList.contains('pl-span') && !row.classList.contains('pl-k-title') ? row : null; };
      const ref = pick(anchor) || state.root.querySelector('.pl-row[data-pid]:not(.pl-span):not(.pl-k-title)');
      const ko = ref && ref.querySelector(':scope > .pl-ko');
      const before = ko ? ko.getBoundingClientRect().left : null;
      applyMode(mode);
      if (anchor) api.scrollToParagraph(anchor.dataset.pid, { flash: false, behavior: 'auto' });
      const html = document.documentElement;
      clearTimeout(state.shiftTimer);
      html.classList.remove('pl-shift');
      if (before === null) return;
      const after = ko.getBoundingClientRect().left;
      html.style.setProperty('--pl-ko-dx', (before - after) + 'px');
      if (mode === 'compare') {
        const src = ref.querySelector(':scope > .pl-src');
        // The original starts exactly under the translation column's old position.
        html.style.setProperty('--pl-src-dx', (before - (src ? src.getBoundingClientRect().left : after)) + 'px');
      }
      void html.offsetWidth; // restart the animation when modes are toggled quickly
      html.classList.add('pl-shift');
      state.shiftTimer = setTimeout(function () { html.classList.remove('pl-shift'); }, 650);
    },

    /* marks: [{ id, kind: "memo"|"ask", paragraphID, sentenceIDs }] */
    setMarks: function (marks) {
      state.marks = typeof marks === 'string' ? JSON.parse(marks) : (marks || []);
      paintAllMarks();
    },

    /* b: { id: paragraph above the line, when: "어제 23:10" } or null; go: scroll there. */
    setBookmark: function (b, go) {
      state.bookmark = b || null;
      preserveAnchor(paintBookmark);
      if (!lineEl) return;
      const y = lineEl.getBoundingClientRect().top;
      if (go || (showWhenSet && (y < stickyOffset() || y > window.innerHeight - 24))) aimAt(lineEl);
      showWhenSet = false;
    },

    // The line goes where the middle of the window is, or away when it is there already.
    bookmarkHere: function () {
      const want = window.innerHeight * 0.45, edge = stickyOffset() + 8;
      let best = -1, off = Infinity, above = 1;
      for (let i = Math.max(1, state.rowList.indexOf(topRow()) - 1); i < state.rowList.length; i++) {
        if (state.rowList[i].getBoundingClientRect().top <= want) above = i;
        const y = gapAfter(i).top;
        if (y > window.innerHeight - 24) break;
        if (y >= edge && Math.abs(y - want) < off) { best = i; off = Math.abs(y - want); }
      }
      // One paragraph fills the window: the line goes under it.
      const i = best < 0 ? above : best;
      if (!state.rowList[i]) return;
      showWhenSet = true;
      post('bookmark', { id: i === bookmarkIndex() ? null : state.rowList[i].dataset.pid });
    },

    showBookmark: function () { if (lineEl) aimAt(lineEl); },

    scrollToSentence: function (pid, sids) {
      const entry = state.rows.get(pid);
      if (!entry) return;
      const want = sids || [];
      const cell = state.mode === 'compare' || entry.row.classList.contains('pl-open') ? entry.row : entry.ko;
      const hits = Array.prototype.filter.call(cell.querySelectorAll('.pl-s'), function (n) {
        return want.length === 0 || spanSids(n).some(function (id) { return want.indexOf(id) >= 0; });
      });
      const target = hits[0] || entry.row;
      aimAt(target);
      clearActive();
      hits.forEach(function (n) { n.classList.add('pl-mark-active'); });
    },

    setCrumb: function (parts) {
      state.crumb = Array.isArray(parts) ? parts : [];
      paintCrumb();
    },

    setFontSize: function (px) {
      preserveAnchor(function () { applyFontSize(px); });
    },

    setTheme: function (theme) {
      if (THEMES.indexOf(theme) >= 0) applyTheme(theme);
    },

    scrollToParagraph: function (id, opts) {
      const o = opts || {};
      const entry = state.rows.get(id);
      const target = entry ? entry.row : document.getElementById(id);
      if (!target) return false;
      stopAim();
      const top = target.getBoundingClientRect().top + window.scrollY - stickyOffset() - (o.flash === false ? TOP_OFFSET : 24);
      window.scrollTo({ top: Math.max(0, top), behavior: o.behavior || 'auto' });
      if (o.flash !== false) {
        target.classList.remove('pl-flash');
        void target.offsetWidth;
        target.classList.add('pl-flash');
        setTimeout(function () { target.classList.remove('pl-flash'); }, 1400);
      }
      return true;
    },

    toggleOriginal: function (paragraphId, force) {
      const entry = state.rows.get(paragraphId);
      if (!entry) return false;
      const on = typeof force === 'boolean' ? force : !state.open.has(paragraphId);
      if (on) state.open.add(paragraphId); else state.open.delete(paragraphId);
      entry.row.classList.toggle('pl-open', on);
      return on;
    },

    /// Missing pictures are being downloaded (true), or that is over (false): looks for their files again.
    setImagesComing: function (on) {
      state.imagesComing = !!on;
      document.querySelectorAll('.pl-img-missing').forEach(function (btn) {
        if (on) missingText(btn); else showImage(btn, btn.dataset.label || '', Date.now());
      });
    },

    /* ---------- for viewer.js, on its own page: figures without drawing the paper ---------- */

    /// Figures with their pictures ({ path, url } of a file, or { path, svg(holder) } for an inline drawing, which
    /// answers its size) and a caption() that makes new nodes for the translation (null when there is none) and the original.
    figures: function (doc, basePath) {
      state.doc = doc;
      state.basePath = basePath && !basePath.endsWith('/') ? basePath + '/' : basePath || '';
      state.mathCache.clear();
      // The label stands before the caption by itself; captions from PDFs and web pages begin with it, too.
      const NAME = /^\s*(figure|fig\.?|그림|table|표)\s*(\d+|[a-z]\.?\d*)\s*([.:|]\s*|$)/i;
      const words = function (sentences, label) {
        const span = el('span');
        const texts = sentences.map(function (s) { return s.text != null ? s.text : s.ko; });
        if (label && texts.length) texts[0] = texts[0].replace(NAME, '');
        texts.filter(function (t) { return t.trim(); }).forEach(function (t, i) {
          if (i) span.appendChild(document.createTextNode(' '));
          appendRich(span, t);
        });
        return span;
      };
      const out = [];
      (doc.paper.sections || []).forEach(function (sec) {
        (sec.blocks || []).forEach(function (b) {
          if (b.type !== 'figure' || !(b.images || []).length) return;
          out.push({
            id: b.id,
            label: b.label || '',
            images: b.images.map(function (path) {
              const markup = b.svg && b.svg[path];
              if (!markup) return { path: path, url: resolvePath(path) };
              return { path: path, svg: function (holder) {
                sanitizeInto(holder, markup);
                const svg = holder.querySelector('svg'), box = svg.viewBox.baseVal;
                return { width: (box && box.width) || svg.width.baseVal.value, height: (box && box.height) || svg.height.baseVal.value };
              } };
            }),
            caption: function () {
              if (!b.caption) return { ko: null, en: null };
              const t = translations()[b.caption.id];
              return { ko: t && t.status === 'done' && (t.sentences || []).length ? words(t.sentences, b.label) : null, en: words(b.caption.sentences || [], b.label) };
            },
          });
        });
      });
      return out;
    },

    /// Takes over new translations; false when none of them belongs to a caption here.
    addTranslations: function (map) {
      const ids = new Set();
      state.doc.paper.sections.forEach(function (sec) { sec.blocks.forEach(function (b) { if (b.caption) ids.add(b.caption.id); }); });
      const mine = Object.keys(map).filter(function (id) { return ids.has(id); });
      mine.forEach(function (id) { translations()[id] = map[id]; });
      return mine.length > 0;
    },

    getState: function () {
      const r = topRow();
      return { mode: state.mode, topParagraphId: r ? r.dataset.pid : null, fontSize: state.fontSize, theme: state.theme };
    },
  };

  window.PaperLens = api;

  // Optional boot payload for standalone exports: window.__PAPERLENS_BOOT__ = { document, options }.
  function boot() {
    const b = window.__PAPERLENS_BOOT__;
    if (b && b.document && !state.doc) api.load(b.document, b.options || {});
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', boot);
  else boot();
})();
