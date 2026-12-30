/* The questions of a paper and their answers. The app hands over the whole conversation (`Chat.show`) and, while an
   answer arrives, its text so far (`Chat.stream`). Answers are Markdown with LaTeX; their text is not trusted:
   HTML in it is shown as text, pictures are not loaded, links open in the browser. */
(function (root) {
  'use strict';

  const T = root.PLText;

  const escape = (s) => s.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));

  // MARK: Markdown

  const drawn = new Map();
  /** An answer is drawn again with every piece that arrives: its formulas are kept. */
  function formula(tex, display) {
    const key = (display ? 'D' : 'I') + tex;
    if (!drawn.has(key)) {
      if (drawn.size > 2000) drawn.clear();
      let html = null;
      try { html = root.katex.renderToString(tex, { displayMode: display, throwOnError: true, strict: 'ignore', trust: false }); } catch (e) { /* shown as written */ }
      drawn.set(key, html || '<code>' + escape(tex) + '</code>');
    }
    return drawn.get(key);
  }

  const INLINE = [
    [/^\$\$([\s\S]+?)\$\$/, true], [/^\\\[([\s\S]+?)\\\]/, true], [/^\\\(([\s\S]+?)\\\)/, false],
    // "$5, $10" are prices: no space inside the dollars, no digit after them.
    [/^\$(?!\s)((?:\\[\s\S]|[^$\\\n`])*?[^\s$\\`]|(?:\\[\s\S]|[^$\\\n`])*?\\[^\s])\$(?!\d)/, false],
  ];
  const BLOCK = [/^ {0,3}\$\$([\s\S]+?)\$\$[ \t]*(?:\n|$)/, /^ {0,3}\\\[([\s\S]+?)\\\][ \t]*(?:\n|$)/];

  const math = {
    name: 'math', level: 'inline',
    start: (src) => { const i = src.search(/\$|\\[([]/); return i < 0 ? undefined : i; },
    tokenizer(src) {
      for (const [rule, display] of INLINE) {
        const m = rule.exec(src);
        if (m) return { type: 'math', raw: m[0], tex: m[1].trim(), display };
      }
    },
    renderer: (t) => formula(t.tex, t.display),
  };
  const mathBlock = {
    name: 'mathBlock', level: 'block',
    start: (src) => { const m = /(?:^|\n) {0,3}(?:\$\$|\\\[)/.exec(src); return m ? m.index : undefined; },
    tokenizer(src) {
      for (const rule of BLOCK) {
        const m = rule.exec(src);
        if (m) return { type: 'mathBlock', raw: m[0], tex: m[1].trim() };
      }
    },
    renderer: (t) => '<div class="display">' + formula(t.tex, true) + '</div>\n',
  };
  /** "**개념(뜻)**은": by the Markdown rules the stars do not close there, as a letter follows the bracket. In Korean
      a particle always follows, so what starts with a word and ends without a space is bold. */
  const stars = (name, rule) => ({
    name, level: 'inline',
    start: (src) => { const i = src.indexOf('*'); return i < 0 ? undefined : i; },
    tokenizer(src) {
      const m = rule.exec(src);
      if (m && !/\s$/.test(m[1])) return { type: name, raw: m[0], tokens: this.lexer.inlineTokens(m[1]) };
    },
    renderer(t) { const tag = name === 'bold' ? 'strong' : 'em'; return '<' + tag + '>' + this.parser.parseInline(t.tokens) + '</' + tag + '>'; },
  });
  const bold = stars('bold', /^\*\*(?=[\p{L}\p{N}"'“‘(\[<$`\\])((?:`[^`\n]+`|\\[\s\S]|\*(?!\*)|[^\\*`])+?)\*\*(?!\*)/u);
  const slant = stars('slant', /^\*(?=[\p{L}\p{N}"'“‘(\[$`\\])((?:`[^`\n]+`|\\[\s\S]|[^\\*`\n])+?)\*(?!\*)/u);

  const ALLOWED = /^<(?:br\s*\/?|\/?su[bp])>$/i;
  const written = (t) => ALLOWED.test(t.text.trim()) ? t.text : t.block ? '<p>' + escape(t.text) + '</p>' : escape(t.text);
  const markdown = new root.marked.Marked({
    gfm: true, breaks: false, async: false,
    extensions: [mathBlock, math, bold, slant],
    // One tilde is a range ("3~5개"), not a line through the text.
    tokenizer: { del(src) { return /^~~(?=[^\s~])/.test(src) ? false : undefined; } },
    renderer: {
      html: written,
      link(t) {
        const text = this.parser.parseInline(t.tokens);
        return /^(https?:|mailto:)/i.test(t.href) ? '<a href="' + escape(t.href) + '" title="' + escape(t.href) + '">' + text + '</a>' : text;
      },
      image: (t) => escape('[' + T('Figure: %1', t.text || t.href) + ']'),
    },
  });

  function render(text) {
    try { return markdown.parse(text).replace(/<table>/g, '<div class="table"><table>').replace(/<\/table>/g, '</table></div>'); } catch (e) { return '<p>' + escape(text) + '</p>'; }
  }

  root.Chat = { render };
  if (!root.document) return;

  // MARK: The page

  const main = document.getElementById('chat');
  const tell = (type, more) => { try { root.webkit.messageHandlers.paperlens.postMessage({ type, ...more }); } catch (e) { /* in a browser */ } };
  function el(tag, cls, text) {
    const e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text != null) e.textContent = text;
    return e;
  }
  function button(text, type, id) {
    const b = el('button', 'btn', text);
    b.type = 'button';
    b.onclick = () => tell(type, { id });
    return b;
  }

  function quote(page) {
    if (page.quote == null) return el('div', 'about', T('About the whole paper'));
    const b = el('button', 'quote card'), inner = el('span');
    b.type = 'button';
    b.title = T('Show this place in the text');
    inner.append(el('b', '', page.quote));
    if (page.missing) inner.append(el('small', '', T('The page changed and this sentence could not be found')));
    b.append(inner);
    b.onclick = () => tell('quote');
    return b;
  }

  function answer(text) {
    const e = el('div', 'md');
    e.innerHTML = render(text);
    return e;
  }

  /** What was added to a question: one line each, above it. */
  function chips(m) {
    const row = el('div', 'chips');
    m.quotes.forEach((q, at) => {
      const b = el('button', q.missing ? 'chip gone' : 'chip', q.text);
      b.type = 'button';
      b.title = (q.missing ? T('The page changed and this sentence could not be found') : T('Show this place in the text')) + '\n\n' + q.text;
      b.onclick = () => tell('quote', { id: m.id, at });
      row.append(b);
    });
    return row;
  }

  function message(m) {
    if (m.user) {
      const q = el('div', 'q', m.text);
      if (!m.quotes || !m.quotes.length) return q;
      const both = el('div', 'asked');
      both.append(chips(m), q);
      return both;
    }
    const card = el('div', 'card');
    if (m.text) card.append(answer(m.text));
    if (m.error) card.append(el('div', 'error', m.error));
    if (m.signIn) card.append(button(T('Sign in'), 'signIn', m.id));
    card.append(foot(m));
    return card;
  }

  function foot(m) {
    const e = el('div', 'foot');
    e.append(el('span', 'label', m.label));
    if (m.text) {
      const save = button(m.saved ? T('Saved to notes') : T('Save as note'), 'save', m.id);
      save.disabled = m.saved;
      e.append(save);
    }
    return e;
  }

  let shown = null, pieces = new Map(), coming = null, waiting = null, wanted = null;
  const scroller = () => document.scrollingElement;
  const atEnd = () => scroller().scrollHeight - scroller().scrollTop - root.innerHeight < 60;
  const toEnd = () => { scroller().scrollTop = scroller().scrollHeight; };

  /** Scrolls to a question, now or when its conversation is shown. */
  function reveal(id) { wanted = id; find(); }
  function find() {
    if (wanted == null || !pieces.has('m' + wanted)) return;
    const node = pieces.get('m' + wanted).node;
    wanted = null;
    // When the panel is on the screen and has its width.
    requestAnimationFrame(() => { scroller().scrollTop += node.getBoundingClientRect().top - 12; });
  }

  /** What did not change stays as it is, so a selection in an older answer survives. */
  function show(page) {
    const other = !shown || shown.id !== page.id, stay = !other && atEnd();
    const asked = !other && page.messages.filter((m) => m.user).length > shown.messages.filter((m) => m.user).length;
    const next = new Map(), list = [];
    const add = (key, made, what) => {
      const old = pieces.get(key), json = JSON.stringify(what);
      const node = old && old.json === json ? old.node : made();
      next.set(key, { json, node });
      list.push(node);
    };
    add('quote', () => quote(page), [page.quote, page.missing]);
    for (const m of page.messages) {
      const { saved, ...rest } = m;
      add('m' + m.id, () => message(m), rest);
      // Kept as a memo: only the button changes.
      const node = list[list.length - 1], line = node.querySelector('.foot');
      if (line && line.saved !== saved) { const next = foot(m); next.saved = saved; line.replaceWith(next); }
    }
    if (page.hint) add('hint', () => el('div', 'hint', page.hint), page.hint);
    if (page.busy != null) {
      add('busy', () => {
        const card = el('div', 'card'), line = el('div', 'busy');
        line.setAttribute('role', 'status');
        line.append(el('i'), el('span', '', page.busy));
        card.append(el('div', 'md'), line);
        return card;
      }, [page.id, page.busy]);
      coming = next.get('busy').node.querySelector('.md');
    } else coming = null;
    pieces = next;
    // Which form a Chinese character has and where its lines break.
    if (page.lang) main.lang = page.lang;
    if (list.length !== main.children.length || list.some((n, i) => main.children[i] !== n)) main.replaceChildren(...list);
    shown = page;
    if (other) scroller().scrollTop = 0;
    if (asked || stay) toEnd();
    find();
  }

  function stream(text) {
    if (waiting == null) {
      requestAnimationFrame(() => {
        const t = waiting;
        waiting = null;
        if (!coming) return;
        const stay = atEnd();
        // A bold phrase still being written is bold already.
        const last = t.slice(t.lastIndexOf('\n') + 1);
        coming.innerHTML = render((last.match(/\*\*/g) || []).length % 2 && !/\*\*\s*$/.test(last) ? t + '**' : t);
        if (stay) toEnd();
      });
    }
    waiting = text;
  }

  document.addEventListener('click', (e) => {
    const a = e.target.closest('a');
    if (!a) return;
    e.preventDefault();
    tell('open', { url: a.getAttribute('href') });
  });

  Object.assign(root.Chat, { show, stream, reveal });
})(typeof window === 'undefined' ? globalThis : window);
