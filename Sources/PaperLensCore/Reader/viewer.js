/* PaperLens figure viewer: one picture at a time, over the paper or in a window of its own.
   reader.js supplies the figures (window.PaperLens.figures) and the drawing of captions and inline drawings. */
(function () {
  'use strict';

  const T = window.PLText;
  const $ = function (id) { return document.getElementById(id); };
  const stage = $('stage'), pic = $('pic'), cap = $('cap'), ttl = $('ttl');
  const still = window.matchMedia('(prefers-reduced-motion: reduce)');
  const TOP = 60, SHARP_AFTER = 130;

  let figures = [];      // see PaperLens.figures
  let items = [];        // every picture of every figure: { f: index in figures, i: index in the figure }
  let at = -1;
  let own = false;
  let showOriginal = false;
  let w = 0, h = 0, vector = false;           // the picture's own size
  let scale = 1, x = 0, y = 0;                // what is shown: size factor and place of the upper left corner
  let drawn = { scale: 1, x: 0, y: 0 };       // what the layout holds; the rest is a transform while something moves
  let fitted = true;
  let timer = 0, slow = 0;
  let turn = 0;                               // counts the pictures shown, so a late one is dropped
  let made = null;                            // paths of the pictures the app has made so far; null = all are there

  function post(type, extra) {
    try { window.webkit.messageHandlers.paperlens.postMessage(Object.assign({ type: type }, extra || {})); } catch (e) { /* not in the app */ }
  }

  /* ---------- icons ---------- */

  const ICONS = {
    out: '<path d="M4 9h10"/>',
    in: '<path d="M4 9h10M9 4v10"/>',
    fit: '<path d="M3 7V4.5A1.5 1.5 0 0 1 4.5 3H7M11 3h2.500A1.5 1.5 0 0 1 15 4.500V7M15 11v2.500a1.5 1.5 0 0 1-1.5 1.500H11M7 15H4.500A1.5 1.5 0 0 1 3 13.500V11"/>',
    copy: '<rect x="6.2" y="6.2" width="8.8" height="8.8" rx="2"/><path d="M11.8 6.200V5a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v4.800a2 2 0 0 0 2 2h1.2"/>',
    save: '<path d="M9 3v8M5.8 8L9 11.2 12.2 8M3.5 12.500v1A1.5 1.5 0 0 0 5 15h8a1.5 1.5 0 0 0 1.5-1.500v-1"/>',
    detach: '<rect x="2.5" y="5.5" width="9.5" height="9" rx="2"/><path d="M8 3h5.500A1.5 1.5 0 0 1 15 4.500V10"/>',
    close: '<path d="M4.5 4.500l9 9M13.5 4.500l-9 9"/>',
    prev: '<path d="M11 3.500L5.5 9l5.5 5.5"/>',
    next: '<path d="M7 3.500L12.5 9 7 14.5"/>',
    done: '<path d="M3.5 9.500l3.7 3.700L14.5 5.5"/>',
  };
  function icon(name) {
    const s = name === 'prev' || name === 'next' ? 20 : 18;
    return '<svg class="i" width="' + s + '" height="' + s + '" viewBox="0 0 18 18" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round">' + ICONS[name] + '</svg>';
  }
  Object.keys(ICONS).forEach(function (k) {
    const b = $(k);
    if (b) (b.querySelector('i') || b).innerHTML = icon(k);
  });

  // The words of the buttons (viewer.html has them in English), with their keys.
  document.querySelectorAll('[data-t]').forEach(function (b) {
    const name = T(b.dataset.t);
    b.setAttribute('aria-label', name);
    b.title = name + (b.dataset.k ? ' (' + b.dataset.k + ')' : '');
  });
  document.querySelectorAll('[data-w]').forEach(function (e) { e.textContent = T(e.dataset.w); });

  /* ---------- size and place ---------- */

  // The room between the bar and the caption, where a picture that fits stands.
  function room() {
    const side = items.length > 1 ? (window.innerWidth > 760 ? 86 : 54) : 28;
    const below = cap.hidden ? 28 : Math.min(cap.offsetHeight + 18, window.innerHeight * 0.5);
    return { l: side, t: TOP, r: Math.max(side + 60, window.innerWidth - side), b: Math.max(TOP + 60, window.innerHeight - below) };
  }

  function fitScale() {
    const r = room();
    return Math.min((r.r - r.l) / w, (r.b - r.t) / h, vector ? 6 : 2);
  }
  function limits() {
    const f = fitScale();
    return { min: Math.min(f, 1), max: vector ? Math.max(20, f * 4) : Math.max(8, f * 4) };
  }

  // A picture smaller than the room stays in its middle; a larger one can be moved until its edge is in the room.
  function settleInto(r) {
    const pw = w * scale, ph = h * scale;
    x = pw <= r.r - r.l ? (r.l + r.r - pw) / 2 : Math.min(r.l, Math.max(r.r - pw, x));
    y = ph <= r.b - r.t ? (r.t + r.b - ph) / 2 : Math.min(r.t, Math.max(r.b - ph, y));
  }
  function movable() {
    const r = room();
    return w * scale > r.r - r.l + 1 || h * scale > r.b - r.t + 1;
  }

  // how: 'now', 'live' (fingers or mouse are moving it) or 'glide' (a button was pressed)
  function draw(how) {
    clearTimeout(timer);
    if (how === 'glide' && still.matches) how = 'now';
    if (how === 'now') { sharpen(); } else {
      pic.style.transition = how === 'glide' ? 'transform .19s cubic-bezier(.2, .7, .3, 1)' : 'none';
      pic.style.transform = 'translate(' + (x - drawn.x) + 'px,' + (y - drawn.y) + 'px) scale(' + scale / drawn.scale + ')';
      timer = setTimeout(sharpen, how === 'glide' ? 210 : SHARP_AFTER);
    }
    paint(how);
  }

  // Lays the picture out at its real size, so drawings are sharp at any size.
  function sharpen() {
    drawn = { scale: scale, x: x, y: y };
    pic.style.transition = 'none';
    pic.style.transform = 'none';
    pic.style.left = x + 'px';
    pic.style.top = y + 'px';
    pic.style.width = w * scale + 'px';
    pic.style.height = h * scale + 'px';
  }

  // Everything around the picture that depends on where it is.
  function paint(how) {
    const r = room(), p = { l: x, t: y, r: x + w * scale, b: y + h * scale }, lim = limits();
    const hits = function (n) { const q = n.getBoundingClientRect(); return p.l < q.right && p.r > q.left && p.t < q.bottom && p.b > q.top; };
    $('pct').textContent = Math.round(scale * 100) + '%';
    $('out').disabled = scale <= lim.min * 1.001;
    $('in').disabled = scale >= lim.max * 0.999;
    $('fit').disabled = fitted;
    ttl.classList.toggle('on', hits(ttl));
    // The caption stands right below the picture, and goes when the picture needs its place.
    cap.style.transition = how === 'glide' ? 'transform .19s cubic-bezier(.2, .7, .3, 1), opacity .14s ease' : '';
    cap.style.transform = 'translateY(' + -Math.max(0, r.b - p.b) + 'px)';
    cap.classList.toggle('off', p.b > r.b + 2);
    stage.classList.toggle('grab', movable());
    pic.classList.toggle('pixels', !vector && scale >= 4);
    pic.classList.toggle('round', fitted);
    document.documentElement.style.setProperty('--mid', (r.t + r.b) / 2 + 'px');
  }

  function fit(how) {
    fitted = true;
    scale = fitScale();
    settleInto(room());
    draw(how || 'now');
  }

  // Changes the size and keeps the point (px, py) of the window on the same spot of the picture.
  function zoom(to, px, py, how) {
    if (!w) return;
    const lim = limits(), next = Math.min(lim.max, Math.max(lim.min, to));
    if (px == null) { const r = room(); px = (r.l + r.r) / 2; py = (r.t + r.b) / 2; }
    x = px - (px - x) * next / scale;
    y = py - (py - y) * next / scale;
    scale = next;
    fitted = Math.abs(scale - fitScale()) < 0.001;
    settleInto(room());
    draw(how);
  }
  function step(dir) { zoom(scale * (dir > 0 ? 1.4 : 1 / 1.4), null, null, 'glide'); }
  function toggle(px, py) {
    if (!fitted) { fit('glide'); return; }
    zoom(Math.max(scale * 2.2, 1), px, py, 'glide');
  }

  /* ---------- which picture ---------- */

  // A caption that is longer than its place fades out at the lower edge until it is scrolled to the end.
  function markMore() {
    const box = cap.firstElementChild;
    box.classList.toggle('more', box.scrollHeight - box.clientHeight - box.scrollTop > 4);
  }

  function caption(f) {
    const box = cap.firstElementChild;
    box.replaceChildren();
    const c = f.caption();
    cap.hidden = !c.ko && !c.en;
    if (cap.hidden) return;
    const line = document.createElement('div'), name = document.createElement('b');
    name.textContent = f.label ? f.label + '.' : '';
    line.append(name, c.ko || c.en);
    box.append(line);
    if (!c.ko || !c.en) return;
    const more = document.createElement('button');
    more.type = 'button';
    more.textContent = showOriginal ? T('Hide original') : T('Show original');
    more.addEventListener('click', function () {
      showOriginal = !showOriginal;
      caption(f);
      markMore();
      if (fitted) fit(); else paint();
    });
    line.append(more);
    if (showOriginal) {
      const en = document.createElement('div');
      en.className = 'en';
      en.lang = 'en';
      en.append(c.en);
      box.append(en);
    }
  }

  function show(n) {
    if (n < 0 || n >= items.length) return;
    at = n;
    const it = items[n], f = figures[it.f], mine = ++turn;
    ttl.querySelector('b').textContent = f.label || T('Figure');
    ttl.querySelector('span').textContent = (f.images.length > 1 ? T('%1 of %2', it.i + 1, f.images.length) + ' · ' : '')
      + (f.label ? T('%1 figures in all', figures.length) : T('figure %1 of %2', it.f + 1, figures.length));
    $('prev').hidden = $('next').hidden = items.length < 2;
    $('prev').disabled = n === 0;
    $('next').disabled = n === items.length - 1;
    caption(f);
    cap.firstElementChild.scrollTop = 0;
    markMore();
    post('shown', current());

    const image = f.images[it.i];
    const place = function (node, width, height, isVector) {
      if (mine !== turn) return;
      w = width; h = height; vector = isVector;
      pic.replaceChildren(node);
      pic.style.visibility = 'visible';
      fit();
      document.body.dataset.ready = mine;
    };
    clearTimeout(slow);
    $('wait').hidden = true;
    if (made && !made.has(image.path)) {
      // The app gets the file and calls `arrived`.
      w = 0;
      pic.style.visibility = 'hidden';
      slow = setTimeout(function () { $('wait').hidden = false; }, 250);
      post('need', current());
      return;
    }
    if (image.svg) {
      const holder = document.createElement('div');
      holder.className = 'svg pl-drawing';
      const size = image.svg(holder);
      place(holder, size.width, size.height, true);
    } else {
      const img = new Image();
      img.alt = f.label || '';
      img.draggable = false;
      img.addEventListener('load', function () { place(img, img.naturalWidth || 600, img.naturalHeight || 400, /\.(svgz?|pdf)(\?|$)/i.test(image.url)); });
      img.addEventListener('error', function () { if (mine === turn) gone(T("Couldn't open the figure file")); });
      img.src = image.url;
    }
    // The next ones are ready when they are asked for.
    [n + 1, n - 1].forEach(function (k) {
      const near = items[k] && figures[items[k].f].images[items[k].i];
      if (near && made && !made.has(near.path)) post('need', { figure: figures[items[k].f].id, path: near.path });
      else if (near && !near.svg) new Image().src = near.url;
    });
  }
  function go(dir) { show(at + dir); }

  function current() {
    const it = items[at];
    return it ? { figure: figures[it.f].id, path: figures[it.f].images[it.i].path } : {};
  }
  function captionText() {
    const box = document.createElement('div'), f = figures[items[at].f], c = f.caption();
    const plain = function (node) {
      box.replaceChildren(node);
      box.querySelectorAll('.katex').forEach(function (k) {
        const a = k.querySelector('annotation');
        k.replaceWith(document.createTextNode(a ? a.textContent : k.textContent));
      });
      return box.textContent.replace(/\s+/g, ' ').trim();
    };
    const name = f.label ? f.label + '. ' : '';
    return [c.ko, showOriginal || !c.ko ? c.en : null].filter(Boolean).map(function (n) { return name + plain(n); }).join('\n\n');
  }

  function act(what, extra) {
    if (at < 0 || !w) return;
    post(what, Object.assign(current(), extra || {}));
  }

  /* ---------- mouse, trackpad, keys ---------- */

  function onPicture(e) {
    return e.clientX >= x && e.clientX <= x + w * scale && e.clientY >= y && e.clientY <= y + h * scale;
  }

  // Mouse events, not pointer events: a menu swallows the release of the right button, and WebKit then sends no
  // pointerdown for the next click.
  let drag = null;
  stage.addEventListener('mousedown', function (e) {
    if (e.button !== 0) return;
    e.preventDefault();
    const s = window.getSelection();
    if (s) s.removeAllRanges();
    drag = { px: e.clientX, py: e.clientY, x: x, y: y, moved: false, beside: !onPicture(e) };
  });
  window.addEventListener('mousemove', function (e) {
    if (!drag) return;
    const dx = e.clientX - drag.px, dy = e.clientY - drag.py;
    if (!drag.moved && Math.hypot(dx, dy) < 4) return;
    drag.moved = true;
    if (!movable()) return;
    stage.classList.add('grabbing');
    x = drag.x + dx;
    y = drag.y + dy;
    settleInto(room());
    draw('live');
  });
  window.addEventListener('mouseup', function (e) {
    if (e.button !== 0) return;
    const d = drag;
    drag = null;
    stage.classList.remove('grabbing');
    // A click beside the picture closes the viewer, as everywhere else.
    if (d && !d.moved && d.beside && !own) post('close');
  });
  stage.addEventListener('dblclick', function (e) { if (onPicture(e)) toggle(e.clientX, e.clientY); });

  // Two fingers move a picture that is larger than its room. When it fits, a sideways swipe turns to the next one:
  // one picture per swipe, counted until the fingers (and the momentum after them) rest.
  let swipe = { sum: 0, used: false, rest: 0 };
  window.addEventListener('wheel', function (e) {
    if (cap.contains(e.target)) return;
    e.preventDefault();
    if (!w) return;
    const unit = e.deltaMode === 1 ? 16 : 1;
    if (e.ctrlKey || e.metaKey) { zoom(scale * Math.exp(-e.deltaY * unit * 0.006), e.clientX, e.clientY, 'live'); return; }
    if (movable() && !swipe.used) {
      x -= e.deltaX * unit;
      y -= e.deltaY * unit;
      settleInto(room());
      draw('live');
      return;
    }
    clearTimeout(swipe.rest);
    swipe.rest = setTimeout(function () { swipe.sum = 0; swipe.used = false; }, 170);
    if (swipe.used || Math.abs(e.deltaX) < Math.abs(e.deltaY)) return;
    swipe.sum += e.deltaX * unit;
    if (Math.abs(swipe.sum) > 60) { swipe.used = true; go(swipe.sum > 0 ? 1 : -1); }
  }, { passive: false });

  window.addEventListener('keydown', function (e) {
    const cmd = e.metaKey && !e.altKey && !e.ctrlKey, bare = !e.metaKey && !e.altKey && !e.ctrlKey;
    let used = true;
    if (e.key === 'Escape') { post(own ? 'closeWindow' : 'close'); }
    else if (bare && (e.key === 'ArrowLeft' || e.key === 'ArrowUp')) go(-1);
    else if (bare && (e.key === 'ArrowRight' || e.key === 'ArrowDown')) go(1);
    else if ((cmd || bare) && (e.key === '+' || e.key === '=')) step(1);
    else if ((cmd || bare) && e.key === '-') step(-1);
    else if ((cmd || bare) && e.key === '0') fit('glide');
    else if ((cmd || bare) && e.key === '1') zoom(1, null, null, 'glide');
    else if (cmd && e.code === 'KeyC' && !e.shiftKey) {
      // Selected words of the caption are copied by the system.
      if (String(window.getSelection())) return;
      act('copy');
    }
    else if (cmd && e.code === 'KeyS' && !e.shiftKey) act('save');
    else if (cmd && e.code === 'KeyW' && !e.shiftKey) post(own ? 'closeWindow' : 'close');
    else used = false;
    if (used) { e.preventDefault(); e.stopPropagation(); }
  }, true);

  window.addEventListener('contextmenu', function (e) {
    if (cap.contains(e.target) && String(window.getSelection())) return;
    e.preventDefault();
    if (at >= 0) act('menu', { x: e.clientX, y: e.clientY, caption: captionText() });
  });

  // The app moves the window by the empty part of the bar. Measured from the right edge, where the buttons
  // are fixed: a report made before the page has its final width still holds.
  function tellBar() { post('bar', { tools: window.innerWidth - $('tools').getBoundingClientRect().left }); }

  window.addEventListener('resize', function () {
    tellBar();
    markMore();
    if (!w || document.body.classList.contains('plate')) return;
    if (fitted) { fit(); return; }
    settleInto(room());
    draw('now');
  });

  cap.firstElementChild.addEventListener('scroll', markMore);

  function press(id, fn) {
    $(id).addEventListener('click', function () { fn(); this.blur(); });
  }
  press('out', function () { step(-1); });
  press('in', function () { step(1); });
  press('pct', function () { zoom(1, null, null, 'glide'); });
  press('fit', function () { fit('glide'); });
  press('copy', function () { act('copy'); });
  press('save', function () { act('save'); });
  press('detach', function () { act('detach', { w: w, h: h, below: cap.hidden ? 28 : cap.offsetHeight + 18 }); });
  press('close', function () { post('close'); });
  press('prev', function () { go(-1); });
  press('next', function () { go(1); });

  /* ---------- called by the app ---------- */

  function find(figure, path) {
    const mine = items.filter(function (it) { return figures[it.f].id === figure; });
    const it = mine.find(function (m) { return figures[m.f].images[m.i].path === path; }) || mine[0];
    return Math.max(0, items.indexOf(it));
  }

  // Says in place of the picture why there is none.
  function gone(text) {
    const box = document.createElement('div');
    box.className = 'gone';
    box.textContent = text;
    clearTimeout(slow);
    $('wait').hidden = true;
    w = 420; h = 180; vector = false;
    pic.replaceChildren(box);
    pic.style.visibility = 'visible';
    fit();
  }

  let copied = 0, toasted = 0;
  window.Viewer = {
    /* options: { basePath, figure, path, own, inset, plate } */
    open: function (doc, options) {
      own = !!options.own;
      document.body.classList.toggle('own', own);
      document.body.classList.toggle('plate', !!options.plate);
      document.documentElement.style.setProperty('--inset', (options.inset || 24) + 'px');
      figures = window.PaperLens.figures(doc, options.basePath);
      items = [];
      figures.forEach(function (f, k) { f.images.forEach(function (_, i) { items.push({ f: k, i: i }); }); });
      made = options.made ? new Set(options.made) : null;
      w = 0;
      pic.style.visibility = 'hidden';
      $('toast').hidden = true;
      if (items.length) show(find(options.figure, options.path));
      tellBar();
    },
    /// Lets go of the picture, so the next opening does not begin with the old one.
    clear: function () { clearTimeout(slow); $('wait').hidden = true; turn++; at = -1; w = 0; pic.style.visibility = 'hidden'; pic.replaceChildren(); },
    /// The app has made a picture that was asked for, or could not (`problem`).
    arrived: function (path, problem) {
      if (!problem && made) made.add(path);
      if (at < 0 || current().path !== path || w) return;
      if (problem) gone(problem); else show(at);
    },
    setInset: function (px) { document.documentElement.style.setProperty('--inset', px + 'px'); },
    /// New translations of captions.
    refresh: function (paragraphs) {
      if (at < 0 || !window.PaperLens.addTranslations(paragraphs)) return;
      caption(figures[items[at].f]);
      markMore();
      if (fitted) fit(); else paint();
    },
    pinch: function (factor, px, py) { if (w) zoom(scale * factor, px, py, 'live'); },
    smartZoom: function (px, py) { if (w) toggle(px, py); },
    copied: function () {
      const b = $('copy');
      b.querySelector('i').innerHTML = icon('done');
      b.querySelector('span').textContent = T('Copied');
      clearTimeout(copied);
      copied = setTimeout(function () { b.querySelector('i').innerHTML = icon('copy'); b.querySelector('span').textContent = T('Copy'); }, 1600);
    },
    toast: function (text) {
      $('toast').textContent = text;
      $('toast').hidden = false;
      clearTimeout(toasted);
      toasted = setTimeout(function () { $('toast').hidden = true; }, 3200);
    },
    /// The picture alone at its own size in the upper left corner; answers that size once it is drawn.
    plate: async function () {
      for (let i = 0; i < 400 && !w; i++) await new Promise(function (r) { setTimeout(r, 15); });
      if (!w || pic.querySelector('.gone')) return null;
      scale = 1; x = 0; y = 0; fitted = false;
      sharpen();
      pic.classList.remove('round', 'pixels');
      if (document.fonts) await document.fonts.ready;
      return [w, h];
    },
    state: function () {
      return { at: at, count: items.length, figures: figures.length, scale: scale, x: x, y: y, w: w, h: h, fitted: fitted,
        title: ttl.textContent, caption: cap.hidden ? '' : cap.textContent, captionShown: !cap.hidden && !cap.classList.contains('off') };
    },
  };
  post('viewerReady');
})();
