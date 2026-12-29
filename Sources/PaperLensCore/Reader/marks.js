/* Marks on exactly the words that were selected (memos and questions), and the pencil line under words that are being
   selected. Used by reader.js and webpage.js.
   Words are looked for without spaces and hyphens, so a place is found again in another view (a PDF breaks
   lines and words) and after the page was drawn anew. */
(function () {
  'use strict';

  const SKIP = /[\s\-\u00ad\u200b\u2010\u2011]/;
  const BEFORE = 24;

  function key(text) {
    let out = '';
    for (const c of String(text || '')) if (!SKIP.test(c)) out += c;
    return out;
  }

  function wordsOf(el) {
    const tex = el.querySelector && el.querySelector('annotation');
    return tex ? tex.textContent : el.textContent || '';
  }

  /// The text of a paragraph character by character. `whole(el)`: an element taken as one piece (a formula, a
  /// link of the site); `other(el)`: an element that does not belong to this paragraph.
  function flatten(root, whole, other) {
    const cells = [], at = [];       // every character; for each character of the key its cell
    let text = '';
    (function walk(node) {
      for (const n of node.childNodes) {
        if (n.nodeType === 3) {
          for (let i = 0; i < n.data.length; i++) {
            if (!SKIP.test(n.data[i])) { text += n.data[i]; at.push(cells.length); }
            cells.push({ node: n, i: i });
          }
        } else if (n.nodeType === 1) {
          if (other && other(n)) continue;
          if (!whole(n)) { walk(n); continue; }
          const words = key(wordsOf(n));
          for (let i = 0; i < words.length; i++) { text += words[i]; at.push(cells.length); }
          cells.push({ el: n });
        }
      }
    })(root);
    return { key: text, at: at, cells: cells };
  }

  /// The part of a paragraph inside a selection: { text, before }, null when there is none.
  function pick(flat, range) {
    const inside = new Map();
    const has = function (cell) {
      const n = cell.node || cell.el;
      if (!inside.has(n)) {
        let span = null;
        if (range.intersectsNode(n)) {
          if (cell.el) {
            const own = document.createRange();
            own.selectNode(n);
            // Touching its edge is not being selected.
            const some = range.compareBoundaryPoints(Range.START_TO_END, own) > 0 && range.compareBoundaryPoints(Range.END_TO_START, own) < 0;
            span = some ? [0, 1] : null;
          } else {
            span = [n === range.startContainer ? range.startOffset : 0, n === range.endContainer ? range.endOffset : n.data.length];
          }
        }
        inside.set(n, span);
      }
      const span = inside.get(n);
      return !!span && (cell.el ? true : cell.i >= span[0] && cell.i < span[1]);
    };
    let from = -1, to = -1;
    for (let k = 0; k < flat.at.length; k++) {
      if (!has(flat.cells[flat.at[k]])) continue;
      if (from < 0) from = k;
      to = k + 1;
    }
    if (from < 0) return null;
    let text = '';
    for (let c = flat.at[from]; c <= flat.at[to - 1]; c++) {
      const cell = flat.cells[c];
      text += cell.el ? wordsOf(cell.el) : cell.node.data[cell.i];
    }
    return { text: text.replace(/\s+/g, ' ').trim(), before: flat.key.slice(Math.max(0, from - BEFORE), from) };
  }

  /// Where those words are in the key: [from, to), null when they are gone. Of several places the one
  /// with the same words before it.
  function find(flat, piece) {
    const want = key(piece.text), before = key(piece.before);
    if (!want) return null;
    let best = -1, score = -1;
    for (let at = flat.key.indexOf(want); at >= 0; at = flat.key.indexOf(want, at + 1)) {
      let same = 0;
      while (same < before.length && same < at && flat.key[at - 1 - same] === before[before.length - 1 - same]) same++;
      if (same > score) { best = at; score = same; }
    }
    return best < 0 ? null : [best, best + want.length];
  }

  /// Where the words of an element are in the key: [from, to), null when it has none.
  function within(flat, el) {
    let from = -1, to = -1;
    flat.at.forEach(function (c, k) {
      const cell = flat.cells[c];
      if (!el.contains(cell.node || cell.el)) return;
      if (from < 0) from = k;
      to = k + 1;
    });
    return from < 0 ? null : [from, to];
  }

  /// Puts words into spans. items: [{ at: [from, to), kind: 'memo' | 'ask', token }]. A span carries every mark over
  /// its words: data-pl-mk = "memo", "ask" or "memo ask", data-marks = their tokens. An element taken whole gets the
  /// attributes itself. pl-mk-a, pl-mk-z: nothing is marked before, after it.
  function paint(flat, items) {
    const over = new Map();          // number of a cell -> the marks over it
    items.forEach(function (it) {
      for (let c = flat.at[it.at[0]]; c <= flat.at[it.at[1] - 1]; c++) {
        if (!over.has(c)) over.set(c, []);
        over.get(c).push(it);
      }
    });
    const runs = [];
    Array.from(over.keys()).sort(function (a, b) { return a - b; }).forEach(function (c) {
      const cell = flat.cells[c], own = over.get(c), run = runs[runs.length - 1];
      const on = run && run.node && run.node === cell.node && run.last === c - 1
        && own.length === run.own.length && own.every(function (it, i) { return it === run.own[i]; });
      if (on) { run.last = c; run.to = cell.i + 1; return; }
      runs.push({ node: cell.node, el: cell.el, from: cell.i, to: cell.i + 1, first: c, last: c, own: own });
    });
    // From the end, so that the places before stay where they are.
    runs.reverse().forEach(function (run) {
      let n = run.el;
      if (!n) {
        let words = run.node;
        if (run.to < words.data.length) words.splitText(run.to);
        if (run.from) words = words.splitText(run.from);
        n = document.createElement('span');
        n.className = 'pl-mk';
        words.replaceWith(n);
        n.appendChild(words);
      }
      n.setAttribute('data-pl-mk', ['memo', 'ask'].filter(function (k) { return run.own.some(function (it) { return it.kind === k; }); }).join(' '));
      n.setAttribute('data-marks', Array.from(new Set(run.own.map(function (it) { return it.token; }))).join(' '));
      n.classList.toggle('pl-mk-a', !over.has(run.first - 1));
      n.classList.toggle('pl-mk-z', !over.has(run.last + 1));
    });
  }

  function clear(root) {
    root.querySelectorAll('svg.pl-bands').forEach(function (n) { n.remove(); });
    root.querySelectorAll('[data-pl-mk]').forEach(function (n) {
      if (!n.classList.contains('pl-mk')) {
        n.removeAttribute('data-pl-mk');
        n.removeAttribute('data-marks');
        n.classList.remove('pl-mk-a', 'pl-mk-z');
        return;
      }
      const parent = n.parentNode;
      n.replaceWith.apply(n, Array.from(n.childNodes));
      parent.normalize();
    });
  }

  /// All marks over a node.
  function tokensAt(node) {
    const n = node && node.closest ? node.closest('[data-marks]') : null;
    return n ? n.dataset.marks.split(' ') : [];
  }

  /// The one of them a click opens: memos before questions, and with every further click the next.
  /// PaperNotes.Mark.next does the same for the PDFs.
  function next(tokens, open) {
    const order = ['memo:', 'ask:'].flatMap(function (k) { return tokens.filter(function (t) { return t.startsWith(k); }); });
    return order[(order.indexOf(open) + 1) % order.length];
  }

  /* ---------- drawing ---------- */

  const NS = 'http://www.w3.org/2000/svg';

  function svg(name, attributes) {
    const n = document.createElementNS(NS, name);
    for (const k in attributes) n.setAttribute(k, attributes[k]);
    return n;
  }

  // Always the same number for the same seed: a line keeps its shape while it is drawn again.
  function chance(seed) {
    const x = Math.sin(seed * 127.1 + 11.7) * 43758.5453;
    return x - Math.floor(x);
  }

  /// Boxes in reading order, put together line by line.
  function byLine(boxes) {
    const out = [];
    boxes.forEach(function (b) {
      const p = out[out.length - 1];
      const same = p && p.dark === b.dark && Math.min(p.b, b.b) - Math.max(p.t, b.t) > 0.5 * Math.min(p.b - p.t, b.b - b.t)
        && b.l > p.l - 3 && b.l - p.r < 2.5 * (p.b - p.t);
      if (!same) { out.push({ l: b.l, r: b.r, t: b.t, b: b.b, dark: b.dark, boxes: [b] }); return; }
      p.l = Math.min(p.l, b.l); p.r = Math.max(p.r, b.r); p.t = Math.min(p.t, b.t); p.b = Math.max(p.b, b.b);
      p.boxes.push(b);
    });
    return out;
  }

  function boxOf(r) { return { l: r.left, r: r.right, t: r.top, b: r.bottom }; }

  function wordBoxes(node, from, to) {
    const r = document.createRange();
    r.setStart(node, from);
    r.setEnd(node, to);
    return Array.from(r.getClientRects()).filter(function (q) { return q.width >= 0.5 && q.height > 2; }).map(boxOf);
  }

  /// Highlighter behind the marked words of a paragraph: on every line one even band a little wider than the words,
  /// its ends slightly slanted. Where a memo and a question share words the memo has the upper half and the question
  /// the lower one. The band lies behind the letters, so `root` has to be a stacking context (reader.css, .pl-text).
  function bands(root, open) {
    let box = root.querySelector('svg.pl-bands');
    if (box) box.textContent = '';
    else root.appendChild(box = svg('svg', { class: 'pl-bands', 'aria-hidden': 'true' }));
    const at = box.getBoundingClientRect(), style = getComputedStyle(root), em = parseFloat(style.fontSize);
    const over = em * parseFloat(style.getPropertyValue('--pl-over')), under = em * parseFloat(style.getPropertyValue('--pl-under'));
    const pieces = [];
    root.querySelectorAll('[data-pl-mk]').forEach(function (n) {
      const own = n.classList.contains('pl-mk') ? wordBoxes(n.firstChild, 0, n.firstChild.data.length) : Array.from(n.getClientRects()).map(boxOf);
      own.forEach(function (b) { b.marks = n.dataset.marks.split(' '); b.both = n.dataset.plMk === 'memo ask'; pieces.push(b); });
    });
    byLine(pieces).forEach(function (line) {
      const tall = line.boxes.reduce(function (a, b) { return b.b - b.t > a.b - a.t ? b : a; });
      const top = tall.t - over - at.top, bottom = tall.b + under - at.top, seed = Math.round(top);
      ['memo', 'ask'].forEach(function (kind, k) {
        const parts = [];
        line.boxes.forEach(function (b, i) {
          const marks = b.marks.filter(function (t) { return t.startsWith(kind + ':'); }).join(' ');
          if (!marks) return;
          const before = line.boxes[i - 1], after = line.boxes[i + 1], p = parts[parts.length - 1];
          const free = !before || b.l - before.r > 1, end = !after || after.l - b.r > 1;
          if (p && !free && p.marks === marks && p.both === b.both && p.i === i - 1) { p.r = b.r; p.end = end; p.i = i; return; }
          parts.push({ l: b.l, r: b.r, marks: marks, both: b.both, start: free, end: end, i: i });
        });
        parts.forEach(function (p, i) {
          const middle = (top + bottom) / 2, t = p.both && k ? middle : top, b = p.both && !k ? middle : bottom;
          const lean = (1.6 + 1.2 * chance(seed + i)) * (p.both ? 0.5 : 1);
          // Two bands that touch overlap by a hair, or a gap would show between them.
          const l = p.l - at.left - (p.start ? 2.5 : 0), r = p.r - at.left + (p.end ? 2.5 : 0.4);
          const path = svg('path', { class: 'pl-band-' + kind, 'data-of': p.marks,
            d: 'M' + [l + (p.start ? lean : 0), t, r, t, r - (p.end ? lean : 0), b, l, b].map(function (v) { return v.toFixed(2); }).join(' ') + 'Z' });
          path.classList.toggle('pl-on', p.marks.split(' ').indexOf(open) >= 0);
          box.appendChild(path);
        });
      });
    });
  }

  /// A pencil stroke from x0 to x1: bent a little, now thicker and now thinner, thin where it starts and ends. The shape
  /// hangs on the place on the page and not on the length, so a line that is being drawn only grows.
  function stroke(x0, x1, y, seed, width, bend) {
    const xs = [x0], up = [], down = [];
    for (let k = Math.ceil((x0 + 3) / 14); k * 14 < x1 - 3; k++) xs.push(k * 14);
    xs.push(x1);
    xs.forEach(function (x) {
      const wave = Math.sin(x / (70 + 60 * chance(seed)) + 6 * chance(seed + 5)) * bend;
      const edge = Math.max(0, Math.min(1, (x - x0 + 1) / 9, (x1 - x + 1) / 12));
      const half = width * (0.72 + 0.28 * chance(seed + Math.round(x / 14) * 1.7)) * (0.35 + 0.65 * edge) / 2;
      up.push([x, y + wave - half]);
      down.unshift([x, y + wave + half]);
    });
    const along = function (points) {
      return points.map(function (p, i) {
        if (!i) return '';
        const q = points[i - 1];
        return 'Q' + [q[0], q[1], (q[0] + p[0]) / 2, (q[1] + p[1]) / 2].map(function (v) { return v.toFixed(2); }).join(' ');
      }).join('') + 'L' + points[points.length - 1].map(function (v) { return v.toFixed(2); }).join(' ');
    };
    return 'M' + up[0].map(function (v) { return v.toFixed(2); }).join(' ') + along(up)
      + 'L' + down[0].map(function (v) { return v.toFixed(2); }).join(' ') + along(down) + 'Z';
  }

  /// The grain of paper in a line of graphite, and its rough edge.
  function grain(id) {
    const f = svg('filter', { id: id, x: '-2%', y: '-150%', width: '104%', height: '400%', 'color-interpolation-filters': 'sRGB' });
    f.append(
      svg('feTurbulence', { type: 'fractalNoise', baseFrequency: '.9 1.1', numOctaves: 2, seed: 9, result: 'paper' }),
      svg('feColorMatrix', { in: 'paper', type: 'matrix', values: '0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 -3.1 2.35', result: 'grain' }),
      svg('feTurbulence', { type: 'fractalNoise', baseFrequency: '.5 .7', numOctaves: 1, seed: 3, result: 'rough' }),
      svg('feDisplacementMap', { in: 'SourceGraphic', in2: 'rough', scale: 1.1, xChannelSelector: 'R', yChannelSelector: 'G', result: 'line' }),
      svg('feComposite', { in: 'line', in2: 'grain', operator: 'in' }));
    return f;
  }

  // Formulas are selected whole: their parts stand on many heights.
  const WHOLE = '.katex, mjx-container, .MathJax';
  const MOST = 400;                  // lines; a longer selection keeps the colour of the system

  /// Whether letters of this colour are bright, so that the ground under them is dark.
  function bright(color) {
    const n = (color.replace(/^color\(\S+/, '').match(/[\d.]+/g) || [0]).map(Number);
    if (/^rgb/.test(color)) return 0.3 * n[0] + 0.59 * n[1] + 0.11 * n[2] > 140;
    if (/^color/.test(color)) return 0.3 * n[0] + 0.59 * n[1] + 0.11 * n[2] > 0.55;
    return n[0] > (/^ok/.test(color) ? 0.65 : 60);
  }

  /// Lines of the words in a range, null when there are too many: [{ l, r, b, dark, size }] in the window. size: how high
  /// the letters are, 0 when there are only formulas.
  function selected(range) {
    const boxes = [], known = new Map();
    // What is cut off at the edge of a box that scrolls, or cannot be selected at all.
    const view = function (el) {
      if (!el || el === document.body || el === document.documentElement) return { l: -Infinity, r: Infinity, t: -Infinity, b: Infinity };
      if (known.has(el)) return known.get(el);
      const style = getComputedStyle(el), up = view(el.parentElement);
      let v = up;
      if (v && (style.overflowX !== 'visible' || style.overflowY !== 'visible') && style.display !== 'inline') {
        const r = el.getBoundingClientRect();
        v = { l: Math.max(up.l, r.left), r: Math.min(up.r, r.right), t: Math.max(up.t, r.top), b: Math.min(up.b, r.bottom) };
      }
      known.set(el, v);
      return v;
    };
    const add = function (list, el, size) {
      const style = getComputedStyle(el);
      if (style.webkitUserSelect === 'none' || style.userSelect === 'none' || style.visibility === 'hidden') return;
      const v = view(el), dark = bright(style.color);
      list.forEach(function (b) {
        const l = Math.max(b.l, v.l), r = Math.min(b.r, v.r);
        if (r - l > 0.5 && b.b > v.t + 3 && b.b < v.b + 5) boxes.push({ l: l, r: r, t: b.t, b: b.b, dark: dark, size: size ? b.b - b.t : 0 });
      });
    };
    const whole = function (el) {
      const parts = el.querySelectorAll('.base');
      add(parts.length ? Array.from(parts).map(function (n) { return boxOf(n.getBoundingClientRect()); }) : Array.from(el.getClientRects()).map(boxOf), el);
    };
    const words = function (n) {
      const from = n === range.startContainer ? range.startOffset : 0, to = n === range.endContainer ? range.endOffset : n.data.length;
      if (to > from && /\S/.test(n.data.slice(from, to))) add(wordBoxes(n, from, to), n.parentElement, true);
    };
    const top = range.commonAncestorContainer, el = top.nodeType === 1 ? top : top.parentElement, inside = el && el.closest(WHOLE);
    if (inside) whole(inside);
    else if (top.nodeType === 3) words(top);
    else {
      const walk = document.createTreeWalker(top, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, function (n) {
        if (!range.intersectsNode(n)) return NodeFilter.FILTER_REJECT;
        if (n.nodeType === 3) return NodeFilter.FILTER_ACCEPT;
        if (n.matches(WHOLE)) { whole(n); return NodeFilter.FILTER_REJECT; }
        return n.matches('script, style, noscript, template, svg, [data-pl="ui"]') ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_SKIP;
      });
      while (walk.nextNode()) {
        words(walk.currentNode);
        if (boxes.length > 4 * MOST) return null;
      }
    }
    const lines = byLine(boxes);
    lines.forEach(function (line) { line.size = Math.max.apply(null, line.boxes.map(function (b) { return b.size; })); });
    return lines.length > MOST ? null : lines;
  }

  /// A pencil line under the words that are being selected, in place of the block of colour of the system: the style
  /// sheet takes that away while <html> has no class pl-native. Fields of a form keep it, and so do words that were
  /// searched for (`found`) and very long selections.
  function pencil() {
    const root = document.documentElement;
    // One for dark letters and one for bright ones: they are mixed with the page in different ways, so that the line
    // never lies over a letter.
    const sheets = ['paperlens-pencil', 'paperlens-pencil pl-dark'].map(function (name) {
      return root.appendChild(svg('svg', { class: name, 'data-pl': 'ui', 'aria-hidden': 'true' }));
    }), box = sheets[0];
    box.appendChild(svg('defs', {})).appendChild(grain('paperlens-grain'));
    let drawn = [], asked = false, searched = false;
    const draw = function () {
      asked = false;
      const sel = window.getSelection();
      const some = sel && sel.rangeCount && !sel.isCollapsed && !searched;
      const lines = some ? selected(sel.getRangeAt(0)) : [];
      root.classList.toggle('pl-native', searched || !lines);
      const at = box.getBoundingClientRect(), old = drawn;
      drawn = (lines || []).map(function (line, i) {
        const l = line.l - at.left, r = line.r - at.left, y = line.b - at.top, sign = [l, r, y, line.size].map(Math.round).join(' ') + (line.dark ? ' dark' : '');
        const have = old[i];
        if (have && have.sign === sign) return have;
        const g = have ? have.g : svg('g', { filter: 'url(#paperlens-grain)' }), seed = Math.round(y);
        // Small letters get a finer line; 20 is the box of the text of a paper.
        const k = line.size ? Math.max(0.55, Math.min(1.2, line.size / 20)) : 1;
        if (!have) { g.append(svg('path', {}), svg('path', { opacity: 0.55 })); }
        sheets[line.dark ? 1 : 0].appendChild(g);
        g.firstChild.setAttribute('d', stroke(l - 2, r + 2, y + 0.6 * k, seed, 2.5 * k, 0.5 * k));
        g.lastChild.setAttribute('d', r - l > 24 ? stroke(l + 5, r - 6, y + 1.5 * k, seed * 2, 1.5 * k, 0.6 * k) : '');
        return { g: g, sign: sign };
      });
      // Then the ground of the sentence under the pointer steps aside.
      root.classList.toggle('pl-picking', drawn.length > 0);
      old.slice(drawn.length).forEach(function (d) { d.g.remove(); });
    };
    const ask = function () { if (!asked) { asked = true; requestAnimationFrame(draw); } };
    const again = function () { if (drawn.length) ask(); };
    document.addEventListener('selectionchange', ask);
    // Boxes that scroll inside the page; the page itself takes the lines along.
    document.addEventListener('scroll', function (e) { if (e.target !== document) again(); }, { passive: true, capture: true });
    document.addEventListener('mousedown', function () { if (searched) { searched = false; ask(); } }, { passive: true, capture: true });
    window.addEventListener('resize', again, { passive: true });
    new ResizeObserver(again).observe(document.body);
    if (document.fonts) document.fonts.addEventListener('loadingdone', again);
    return { found: function () { searched = true; root.classList.add('pl-native'); ask(); }, again: again };
  }

  window.__plMarks = { key: key, flatten: flatten, pick: pick, find: find, within: within, paint: paint, clear: clear, tokensAt: tokensAt,
    next: next, bands: bands, pencil: pencil };
})();
