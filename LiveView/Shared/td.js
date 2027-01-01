// Touchdown shared parts. The one source for every page. The server pastes this in where a page says td-shared-js.
// Names and texts can come from computers and from other people. They only go on the page as text, never as HTML. README.md in this folder lists every function.
const td = (() => {
  'use strict';
  const SVG = 'http://www.w3.org/2000/svg';          // the name of a format, not an address: nothing is loaded from it
  // ---------------------------------------------------------------- building blocks
  // el('b', 'name', 'text') or el('a', { class: 'btn', href: 'live', onclick: f }, 'text', other elements). Empty parts are left out.
  function el(tag, cls, ...kids) {
    const e = document.createElement(tag);
    if (typeof cls === 'string') { if (cls) e.className = cls; } else for (const [k, v] of Object.entries(cls || {})) {
      if (v == null || v === false) continue;
      if (k.startsWith('on')) { if (typeof v === 'function') e[k] = v; }          // as a property, so a page that patches in place can carry it over
      else if (k === 'value' || k === 'checked') e[k] = v;
      else if (k === 'href' && !/^(blob:|https:\/\/|[./#?]|[\w-]+([/?#.]|$))/i.test(v)) continue;          // never javascript: and the like
      else e.setAttribute(k, v === true ? '' : v);
    }
    add(e, kids); return e;
  }
  const add = (e, kids) => { for (const k of kids.flat(3)) if (k != null && k !== false && k !== '') e.append(k instanceof Node ? k : String(k)); return e; };
  const kindOf = k => ['go', 'ok', 'warn', 'bad', 'info', 'idle'].includes(k) ? 's-' + k : '';
  const cx = (...names) => names.filter(Boolean).join(' ');

  // Drawn for Touchdown: 16 by 16, lines only, the color of the text around them.
  const box = (x, y, w, h, r) => `M${x + r} ${y}h${w - 2 * r}a${r} ${r} 0 0 1 ${r} ${r}v${h - 2 * r}a${r} ${r} 0 0 1 ${-r} ${r}h${2 * r - w}a${r} ${r} 0 0 1 ${-r} ${-r}v${2 * r - h}a${r} ${r} 0 0 1 ${r} ${-r}z`;
  const ring = (x, y, r) => `M${x} ${y - r}a${r} ${r} 0 1 1 0 ${2 * r}a${r} ${r} 0 1 1 0 ${-2 * r}`, O = ring(8, 8, 5.5);
  const ICONS = {
    laptop: box(3, 3.5, 10, 7, 1) + 'M1.5 12.5h13', desktop: box(2, 2.5, 12, 8, 1) + 'M6 13.5h4M8 10.5v3',
    go: 'M8 2.5a5.5 5.5 0 1 1-5.5 5.5M8 5v3l2 1.5', ok: O + 'M5.5 8.2l1.7 1.7 3.3-3.6', warn: 'M8 2.5l6 10.5H2zM8 6.5v3M8 11.2v.1', bad: O + 'M6 6l4 4M10 6l-4 4', late: O + 'M8 5v3.2l2.2 1.3',
    pause: O + 'M6.7 6v4M9.3 6v4', quiet: 'M2.5 13.5l11-11M4 10.5a5.5 5.5 0 0 1 1.5-1.2M8 8.3a5.6 5.6 0 0 1 4 2.2M2 8a8.5 8.5 0 0 1 3.2-2M8.5 5.2A8.6 8.6 0 0 1 14 8M8 13v.1', no: O + 'M5.5 8h5', swap: 'M3 6h9l-2-2M13 10H4l2 2',
    search: ring(7, 7, 4) + 'M10 10l3.5 3.5', down: 'M8 2.5v8M5 7.5l3 3 3-3M3 13.5h10', chev: 'M4 6l4 4 4-4', up: 'M4 10l4-4 4 4', rise: 'M8 13V3M4.5 6.5L8 3l3.5 3.5', fall: 'M8 3v10M4.5 9.5L8 13l3.5-3.5',
    cards: box(2.5, 2.5, 4.5, 4.5, 1) + box(9, 2.5, 4.5, 4.5, 1) + box(2.5, 9, 4.5, 4.5, 1) + box(9, 9, 4.5, 4.5, 1), list: 'M2.5 4h11M2.5 8h11M2.5 12h11',
    info: O + 'M8 7.5v3.2M8 5.2v.1', bell: 'M4 11V7.5a4 4 0 0 1 8 0V11l1 1.5H3zM6.8 14h2.4', plus: 'M8 3.5v9M3.5 8h9', mark: box(2, 2, 12, 12, 3.5) + 'M5 7.5l3 3 3-5',
  };
  function icon(name, cls) {
    const s = document.createElementNS(SVG, 'svg'), p = document.createElementNS(SVG, 'path');
    s.setAttribute('class', cx('i', cls)); s.setAttribute('viewBox', '0 0 16 16'); s.setAttribute('aria-hidden', 'true'); p.setAttribute('d', ICONS[name] || ICONS.info); s.append(p); return s;
  }

  // ---------------------------------------------------------------- motion. Small and short, and never for somebody who asked their computer for less of it.
  const EASE = 'cubic-bezier(.2,.7,.3,1)', still = () => typeof matchMedia !== 'function' || document.hidden || matchMedia('(prefers-reduced-motion: reduce)').matches;
  const move = (e, frames, ms = 180, more) => !e || !e.animate || still() ? null : e.animate(frames, { duration: ms, easing: EASE, ...more });
  // Something new comes in from a few pixels away. Only for what is really new: what stayed the same should not move.
  const arrive = (e, x = 0, y = 6, ms = 200) => move(e, [{ opacity: 0, transform: `translate(${x}px,${y}px)`, offset: 0 }], ms);
  // A number or a word that changed.
  const tick = e => move(e, [{ opacity: 0, transform: 'translateY(.25em)', offset: 0 }], 220);
  // Opens to its full height, from nothing or from the height it had.
  function unfold(e, from = 0) {
    if (!e || still()) return; e.tdFold?.cancel(); const to = e.offsetHeight; if (Math.abs(to - from) < 2) return;
    e.tdFold = move(e, [{ height: from + 'px', opacity: from ? 1 : 0, overflow: 'hidden' }, { height: to + 'px', opacity: 1, overflow: 'hidden' }], 220);
  }
  // Closes it, then calls done. false when nothing may move. Then done is not called.
  function fold(e, done) {
    if (!e || still()) return false; const from = e.offsetHeight; e.tdFold?.cancel();
    move(e, [{ height: from + 'px', opacity: 1, overflow: 'hidden' }, { height: '0px', opacity: 0, overflow: 'hidden' }], 180, { fill: 'forwards' }); setTimeout(done, 180); return true;
  }

  // ---------------------------------------------------------------- words. This is the only place on the pages that turns a status into a word, an icon and a color.
  // <status>
  const STATUS = {
    progress: { word: 'In progress', icon: 'go', kind: 'go', tab: 'now' },
    ready: { word: 'Pre-provisioned', icon: 'ok', kind: 'ok', tab: 'prep' },
    paused: { word: 'Window closed', icon: 'pause', kind: 'idle', tab: 'now' },
    late: { word: 'Running late', icon: 'late', kind: 'warn', tab: 'help' },
    quiet: { word: 'No contact', icon: 'quiet', kind: 'warn', tab: 'help' },
    declined: { word: 'Policy declined', icon: 'no', kind: 'warn', tab: 'help' },
    failed: { word: 'Setup failed', icon: 'bad', kind: 'bad', tab: 'help' },
    finished: { word: 'Ready to work', icon: 'ok', kind: 'ok', tab: 'done' },
    replaced: { word: 'Replaced', icon: 'swap', kind: 'idle', tab: '' },
  };
  const STAGES = ['Started', 'Device setup', 'Apps', 'Account setup', 'Desktop', 'Checklist', 'Policy', 'Finished'];
  const TABS = { now: 'In progress', prep: 'Pre-provisioned', help: 'Needs attention', done: 'Finished' };
  // One app or script inside a setup.
  const WORK = {
    waiting: { word: 'Waiting', icon: '', kind: '' }, downloading: { word: 'Downloading', icon: 'go', kind: 'go' }, installing: { word: 'Installing', icon: 'go', kind: 'go' },
    installed: { word: 'Installed', icon: 'ok', kind: 'ok' }, already: { word: 'Already there', icon: 'ok', kind: 'ok' }, skipped: { word: 'Not needed here', icon: 'no', kind: '' },
    late: { word: 'Running late', icon: 'late', kind: 'warn' }, failed: { word: 'Failed', icon: 'bad', kind: 'bad' }, done: { word: 'Done', icon: 'ok', kind: 'ok' },
  };
  // What a color means, in one word, for somebody who hears the page. Blue: it runs now. Green: done. Yellow: it might be a problem, or it waits for somebody. Red: failed. Grey and no color: nothing to say.
  const MEANS = { go: 'running now', ok: 'done', warn: 'warning', bad: 'failed' }, heard = (kind, before = '', after = '') => MEANS[kind] ? el('span', 'sr', before + MEANS[kind] + after) : null;
  // The status of a setup from /live/data. The relay sends the word as "status", or as "state" when that has one of the new words. '' when it sends neither, for a relay from before this.
  function statusOf(run) {
    const s = Object.hasOwn(STATUS, run.status || '') ? run.status : Object.hasOwn(STATUS, run.state || '') && !['paused', 'failed'].includes(run.state) ? run.state : '';
    // An older relay also says ready when the person is known. That is a setup in progress.
    const t = s === 'ready' && (run.preProvisioned === false || (run.preProvisioned == null && (run.user || (run.about && run.about.email)))) ? 'progress' : s;
    return t === 'progress' && run.decision && run.decision.type === 'declined' ? 'declined' : t;
  }
  // The one color of a setup: its pill, its bar, the stage it is in and the line at the left when it is open. As long as a setup goes on it is blue, also while it waits for an answer to the policy or for its window.
  const kindOfRun = run => { const s = statusOf(run) || 'progress'; return s === 'finished' && run.problems === true ? 'warn' : s === 'paused' ? 'go' : STATUS[s].kind; };
  // The five words for a setup. What exactly is going on stands under it, as the reason.
  const FIVE = { ready: 'Pre-provisioned', go: 'In progress', ok: 'Finished', warn: 'Needs attention', bad: 'Failed', idle: 'Replaced' }, fiveOf = run => FIVE[statusOf(run) === 'ready' ? 'ready' : kindOfRun(run)];
  // The counter and tab a setup is under: now, prep, help, done, or old when it was replaced. The same rule on Live and on digital signage. Finished with problems still needs somebody.
  const tabOf = run => { const s = statusOf(run) || 'progress'; return s === 'finished' && run.problems === true ? 'help' : STATUS[s].tab || 'old'; };
  // </status>

  // ---------------------------------------------------------------- times
  // <times>
  let skew = 0;                       // how far the clock of the relay is from this one, in milliseconds
  const now = () => Date.now() + skew, two = n => String(n).padStart(2, '0'), ms = t => t instanceof Date ? +t : typeof t === 'number' ? t : Date.parse(t);
  // One formatter for each kind of date text, because making one is slow
  const fmts = new Map(), fmt = o => { const k = JSON.stringify(o); let f = fmts.get(k); if (!f) fmts.set(k, f = new Intl.DateTimeFormat('en-US', o)); return f; };
  const say = (t, o) => { const d = new Date(ms(t)); return isNaN(d) ? '' : fmt(o).format(d).replace(/[\u202f\u00a0]/g, ' '); };
  const HM = { hour: 'numeric', minute: '2-digit' };
  // 12 min, 1 h 5 min, 2 d 3 h
  const span = t => { const m = Math.floor(Math.max(0, t || 0) / 60000); return m < 1 ? 'less than 1 min' : m < 60 ? m + ' min' : m < 1440 ? Math.floor(m / 60) + ' h ' + m % 60 + ' min' : Math.floor(m / 1440) + ' d ' + Math.floor(m % 1440 / 60) + ' h'; };
  // The same with seconds, for one app or script: 45 s, 2 min 10 s
  const took = t => { const s = Math.round(Math.max(0, t || 0) / 1000); return s < 60 ? s + ' s' : s < 3600 ? Math.floor(s / 60) + ' min' + (s % 60 ? ' ' + s % 60 + ' s' : '') : span(s * 1000); };
  const clock = (t, seconds) => say(t, seconds ? { ...HM, second: '2-digit' } : HM);
  // 9:18 AM today, Dec 27, 9:18 AM this year, Dec 27, 2025, 9:18 AM before that
  function when(t) {
    const d = new Date(ms(t)), n = new Date(now()); if (isNaN(d)) return ''; if (d.toDateString() === n.toDateString()) return clock(d);
    return say(d, { month: 'short', day: 'numeric', ...(d.getFullYear() === n.getFullYear() ? {} : { year: 'numeric' }), ...HM });
  }
  const stamp = t => { const d = new Date(ms(t)); return isNaN(d) ? '' : `${d.getFullYear()}-${two(d.getMonth() + 1)}-${two(d.getDate())} ${two(d.getHours())}:${two(d.getMinutes())}`; };
  const plural = (n, one, many) => Number(n).toLocaleString('en-US') + ' ' + (Number(n) === 1 ? one : many || one + 's');
  // </times>
  // <time> with the full date behind it. how: 'when', 'clock' or 'log' (with seconds)
  const time = (t, how = 'when') => { const d = new Date(ms(t)); return isNaN(d) ? el('span') : el('time', { datetime: d.toISOString(), title: say(d, { dateStyle: 'full', timeStyle: 'long' }) }, how === 'log' ? clock(d, true) : how === 'clock' ? clock(d) : when(d)); };

  // ---------------------------------------------------------------- status parts
  const pill = (status, word, kind) => { const s = STATUS[status] || STATUS.progress; return el('span', cx('pill', kindOf(kind || s.kind)), icon(!kind || kind === s.kind ? s.icon : s.kind === 'go' && kind === 'warn' ? 'late' : kind), word || s.word); };          // a clock for what waits for somebody
  // The status of a setup: a dot, one of the five words, and the reason in soft text. A ring is a computer that waits for its person.
  const state = (run, reason) => el('span', cx('is', kindOf(kindOfRun(run)), statusOf(run) === 'ready' && 'ring'), el('i', { class: 'dot', 'aria-hidden': 'true' }), el('span', '', fiveOf(run), reason ? el('small', '', reason) : null));
  const dot = kind => el('i', { class: cx('dot', kindOf(kind)), 'aria-hidden': 'true' });
  const tag = (text, kind) => el('span', cx('tag', kindOf(kind)), text);
  const mark = (kind, text, name) => el('span', cx('st', kindOf(kind)), icon(name || { go: 'go', ok: 'ok', warn: 'warn', bad: 'bad' }[kind] || 'info'), el('span', '', text));          // icon and words in the color of the status
  const workWord = (what, percent) => (WORK[what] || { word: String(what || '') }).word + (what === 'downloading' && percent != null ? ' ' + Math.round(percent) + '%' : '');
  const work = (what, percent) => { const w = WORK[what] || {}; return w.icon ? mark(w.kind, workWord(what, percent), w.icon) : el('span', 'soft', workWord(what, percent)); };
  const pct = (v, max) => max > 0 ? Math.max(0, Math.min(100, 100 * v / max)) : 0;
  // A bar. name and text are read out loud. Without a name it is decoration.
  function bar(value, max, { kind, name, text } = {}) {
    const p = pct(value, max), i = el('i'); i.style.transform = `translateX(${p ? p - 100 : -102}%)`;          // moved, not resized: that stays smooth on a phone
    return el('span', { class: cx('bar', kindOf(kind)), ...(name ? { role: 'progressbar', 'aria-label': name, 'aria-valuemin': 0, 'aria-valuemax': 100, 'aria-valuenow': Math.round(p), 'aria-valuetext': text } : { 'aria-hidden': 'true' }) }, i);
  }
  const meter = (name, text, value, max, { kind, wide, title } = {}) => el('div', { class: cx('meter', wide && 'wide'), title }, el('div', '', el('span', '', name), el('b', '', text)), bar(value, max, { kind, name, text }));
  const numberBar = (value, max, text, kind) => el('div', 'nb', bar(value, max, { kind }), el('b', '', text ?? value));
  // The stages on one line, each with its own part of the bar: [{ name, text, state: 'done' | 'on' | 'stop' | '', kind }]. Done is green, the one that runs is blue and as long as it is far, where it failed is red, and the next ones stay grey.
  // kind is another color for the one that is on: warn when it is late or waits for somebody, idle when nothing runs, none when it has not begun. value is how far the setup is, in percent. All stages are equally wide, as in the relay's percent.
  function steps(list, { value = 0, text } = {}) {
    const n = list.length, color = s => ({ done: 'ok', on: s.kind || 'go', stop: 'bad' })[s.state], far = (s, i) => s.state === 'on' ? s.kind === 'none' ? 0 : Math.max(8, Math.min(100, value * n - 100 * i)) : s.state ? 100 : 0;
    const box = el('div', 'steps', el('div', { role: 'progressbar', 'aria-label': 'Setup', 'aria-valuemin': 0, 'aria-valuemax': 100, 'aria-valuenow': Math.round(value), 'aria-valuetext': text }, list.map((s, i) => bar(far(s, i), 100, { kind: color(s) }))),
      el('ol', { 'aria-label': 'Stages' }, list.map(s => el('li', { class: cx(s.state, kindOf(color(s))) || null, 'aria-current': s.state === 'on' ? 'step' : null }, el('b', '', s.name, heard(color(s), ', ')), el('span', '', s.text || '')))));
    box.style.setProperty('--n', n); return box;
  }
  // Lines of what is happening now, or what went wrong: [{ name, text, kind, icon, why }]
  const doing = (list, label = 'Happening now', more) => el('ul', { class: 'now', 'aria-label': label }, list.map(x => el('li', kindOf(x.kind), x.icon ? icon(x.icon) : dot(x.kind), el('span', { title: x.name }, x.name), x.text ? tag(x.text, x.kind) : null, x.why ? el('span', 'why', x.why) : null)), more ? el('li', '', el('span'), more) : null);
  const kv = pairs => el('dl', 'kv', pairs.filter(p => p && p[1] != null && p[1] !== '').map(([k, v]) => el('div', '', el('dt', '', k), el('dd', '', v))));
  // heads: ['Name', ['Time', 'r'], ['Computers', 'w']]. rows: lists of texts and elements. r is right, w is wide (for a bar). stack: two lines for each row on a phone.
  function table(heads, rows, { stack = true, label } = {}) {
    const h = heads.map(x => Array.isArray(x) ? x : [x, '']);
    return el('table', { class: cx('tbl', stack && 'stack'), 'aria-label': label }, el('thead', '', el('tr', '', h.map(([t, c]) => el('th', { scope: 'col', class: c || null }, t)))),
      el('tbody', '', rows.map(r => el('tr', '', r.map((c, i) => el('td', { class: h[i][1] || null, 'data-label': h[i][0] }, c === 0 ? '0' : c))))));
  }
  const logPart = (name, right) => el('li', 'part', name, el('span', '', right));
  // kind colors the whole line: bad failed, warn it might be a problem, ok something is done. Leave it out when the line does not say so itself. Never guess. The words of the line say it too, and somebody who hears the page gets the word first.
  // note: a word under the time, like "estimated". source: a small line under the text
  const logLine = ({ time: t, about, text, kind, source, note }) => el('li', kindOf(kind), note ? el('div', 'at', time(t, 'log'), el('small', '', note)) : time(t, 'log'), el('em', '', about), el('span', '', heard(kind, '', ': '), text, source ? el('span', 'src', source) : null));

  // ---------------------------------------------------------------- controls
  // kind: main, text, danger. Two at once: 'text danger'
  const button = (text, onclick, { kind, icon: i, label, ...more } = {}) => el('button', { type: 'button', class: cx('btn', kind), 'aria-label': label, onclick, ...more }, i ? icon(i) : null, text);
  // busy(b, 'Getting the log') says what it is doing and keeps the focus. busy(b) puts the words back. A click while busy does nothing.
  function busy(b, text) {
    if (text) { if (!b.tdWas) { b.tdWas = { kids: [...b.childNodes], click: b.onclick, width: b.style.minWidth }; b.style.minWidth = b.offsetWidth + 'px'; } b.onclick = e => e.preventDefault(); b.setAttribute('aria-disabled', 'true'); b.replaceChildren(String(text)); }
    else if (b.tdWas) { b.replaceChildren(...b.tdWas.kids); b.onclick = b.tdWas.click; b.style.minWidth = b.tdWas.width; b.removeAttribute('aria-disabled'); delete b.tdWas; }
  }
  // Arrow keys, Home and End inside a row of tabs. Only the picked one is in the tab order.
  function arrows(row, choose, what = 'button') {
    row.addEventListener('keydown', e => {
      const list = [...row.querySelectorAll(what)], at = list.indexOf(e.target.closest(what)); if (at < 0 || e.ctrlKey || e.altKey || e.metaKey) return;
      const to = { ArrowRight: (at + 1) % list.length, ArrowLeft: (at - 1 + list.length) % list.length, Home: 0, End: list.length - 1 }[e.key]; if (to === undefined) return;
      e.preventDefault(); choose(list[to], to); (row.contains(list[to]) ? list[to] : row.querySelectorAll(what)[to]).focus();
    });
  }
  const inBox = c => [el('span', c.kind ? cx(kindOf(c.kind), c.id === 'prep' && 'ring') : { }, c.icon ? icon(c.icon) : null, c.name), el('b', '', c.value ?? '\u2013'), c.small ? el('small', '', c.small) : null, c.more ? el('em', '', c.trend ? icon(c.trend) : null, c.more) : null];
  // One counter as a plain box: { name, value, small, icon, kind, more, trend: 'rise' | 'fall' }
  const counter = c => el('div', 'count', inBox(c));
  // Counters that are tabs: [{ id, name, value, small, icon, kind }]. pick(id) is called on a click and with the arrow keys. .show(list, id) changes the numbers in place and keeps the focus.
  function tabs(list, picked, pick, { label = 'Which computers to show', panel } = {}) {
    const row = el('div', { class: 'tablist', role: 'tablist', 'aria-label': label }); let last = '';
    row.show = (items, id) => {
      const text = JSON.stringify([items, id]); if (text === last) return; last = text;
      items.forEach((c, i) => {
        let b = row.children[i]; if (!b) { b = el('button', { type: 'button', role: 'tab', class: 'count' }); row.append(b); }
        b.dataset.id = c.id; b.setAttribute('aria-selected', c.id === id); b.tabIndex = c.id === id ? 0 : -1; if (panel) b.setAttribute('aria-controls', panel); b.onclick = () => pick(c.id);
        // Only what is different is made again.
        const look = JSON.stringify({ ...c, value: 0 }), value = String(c.value ?? '\u2013'), was = b.tdValue; if (b.tdLook !== look) { b.replaceChildren(...inBox(c).filter(Boolean)); b.tdLook = look; } else if (was !== value) b.querySelector('b').textContent = value;
        b.tdValue = value;
      });
      while (row.children.length > items.length) row.lastChild.remove();
    };
    row.show(list, picked); arrows(row, b => pick(b.dataset.id)); return row;
  }
  // A few choices side by side: [[id, 'Name', icon]]. .show(id) marks another one.
  function seg(label, list, picked, pick) {
    const row = el('div', { class: 'seg', role: 'group', 'aria-label': label }, list.map(([id, name, i]) => el('button', { type: 'button', 'data-id': id, onclick: () => { row.show(id); pick(id); } }, i ? icon(i) : null, name)));
    row.show = id => { for (const b of row.children) b.setAttribute('aria-pressed', b.dataset.id === String(id)); }; row.show(picked); return row;
  }
  // [[value, 'Name']] . .fill(list) puts in new choices and keeps the picked one when it is still there.
  function select(label, list, picked, pick, more) {
    const s = el('select', { class: 'field', 'aria-label': label, onchange: () => pick(s.value), ...more });
    s.fill = items => { const was = s.value; s.replaceChildren(...items.map(([v, t]) => el('option', { value: String(v) }, t))); s.value = items.some(x => String(x[0]) === was) ? was : String(items[0]?.[0] ?? ''); };
    s.fill(list); if (picked != null) s.value = String(picked); return s;
  }
  const search = (label, type) => { const i = el('input', { class: 'field', type: 'search', placeholder: label, 'aria-label': label, oninput: () => type(i.value) }); return el('label', 'search', icon('search'), i); };
  // A label above a field, with help under it. .wrong('text') shows what is not right, .wrong() takes it away.
  let ids = 0;
  function field(name, input, help) {
    const h = help ? el('small', { id: 'td-h' + ++ids }, help) : null, w = el('small', { class: 'err', id: 'td-e' + ++ids, hidden: true, role: 'alert' }); input.classList.add('field');
    const f = el('label', 'f', el('span', '', name), input, w, h), by = bad => { const a = [bad && w.id, h && h.id].filter(Boolean).join(' '); if (a) input.setAttribute('aria-describedby', a); else input.removeAttribute('aria-describedby'); }; by();
    f.wrong = text => { w.textContent = text || ''; w.hidden = !text; if (text) input.setAttribute('aria-invalid', 'true'); else input.removeAttribute('aria-invalid'); by(!!text); }; return f;
  }
  const toggle = (name, on, change, help) => { const i = el('input', { type: 'checkbox', role: 'switch', class: 'sw', checked: !!on, onchange: () => change(i.checked) }); return el('label', 'line', el('span', '', el('b', '', name), help ? el('small', '', help) : null), i); };
  const check = (name, on, change, help) => { const i = el('input', { type: 'checkbox', checked: !!on, onchange: () => change(i.checked) }); return el('label', 'check', i, el('span', '', name, help ? el('small', '', help) : null)); };

  // ---------------------------------------------------------------- panels
  const panel = (title, text, ...kids) => el('section', 'panel', el('h2', '', title), text ? el('p', '', text) : null, kids);
  // One line of a list: name, small lines under it, buttons at the right.
  const line = (name, small, ...right) => el('div', 'line', el('span', '', el('b', '', name), [].concat(small || []).map(t => t instanceof Node ? t : el('small', '', t))), el('span', 'do', right));
  // The sections of a page: [['look', 'Look'], ['apps', 'Apps and steps', 6], null for a thin line]. Each has its own address (#look).
  const side = (list, picked, label = 'Sections') => el('nav', { class: 'side', 'aria-label': label }, list.map(s => s ? el('a', { href: '#' + s[0], 'aria-current': s[0] === picked ? 'page' : null }, s[1], s[2] != null ? el('span', 'tag', String(s[2])) : null) : el('hr')));

  // The box that shows words over something. Works with the mouse and with the keyboard.
  let tipBox;
  function tip(e, text) {
    const on = () => { tipBox ||= document.body.appendChild(el('div', { class: 'tip', 'aria-hidden': 'true' })); tipBox.textContent = text; tipBox.hidden = false; const r = e.getBoundingClientRect(), half = tipBox.offsetWidth / 2 + 8; tipBox.style.left = Math.max(half, Math.min(innerWidth - half, r.left + r.width / 2)) + 'px'; tipBox.style.top = Math.max(40, r.top) + 'px'; };
    const off = () => { if (tipBox) tipBox.hidden = true; }; e.onmouseenter = e.onfocus = on; e.onmouseleave = e.onblur = off; return e;
  }
  // A bar for each day: [{ label: 'Dec 18', n: 23, off: true for a weekend }]. One stop for the Tab key, then the arrow keys.
  function days(list, one = 'setup', many) {
    const most = Math.max(2, ...list.map(d => d.n)), top = most + most % 2, row = el('div', { class: 'days', role: 'group', 'aria-label': 'For each day' });
    list.forEach((d, i) => { const text = d.label + ': ' + plural(d.n, one, many), b = el('i'); b.style.height = 100 * d.n / top + '%'; row.append(tip(el('span', { class: d.off ? 'off' : null, role: 'img', 'aria-label': text, tabindex: i === list.length - 1 ? 0 : -1 }, b), text)); });
    arrows(row, b => { for (const x of row.children) x.tabIndex = x === b ? 0 : -1; }, 'span');
    return el('div', 'chart', el('div', { class: 'scale', 'aria-hidden': 'true' }, el('span', '', String(top)), el('span', '', String(top / 2)), el('span', '', '0')), row, el('div', 'axis', el('span', '', list[0]?.label), el('span', '', list.at(-1)?.label)));
  }

  // ---------------------------------------------------------------- notes, empty, loading
  // kind: bad (what happened, what to do), warn, ok, idle. bad is read out loud at once.
  const note = (kind, title, text, ...more) => el('div', { class: cx('note', kindOf(kind)), role: kind === 'bad' ? 'alert' : 'status' }, icon({ bad: 'bad', warn: 'warn', ok: 'ok' }[kind] || 'info'), el('div', '', el('b', '', title), text, more));
  const empty = (name, title, text, ...more) => el('div', 'empty', icon(name), el('b', '', title), text, more.length ? el('div', '', more) : null);
  // Gray outlines while the first answer is on its way. how: 'cards' or 'rows'
  const loading = (how = 'cards', n = how === 'rows' ? 5 : 3) => {
    const kids = Array.from({ length: n }, () => how === 'rows' ? el('div', 'ghost row', el('i'), el('i'), el('i')) : el('div', 'pc ghost', el('i'), el('i'), el('i')));
    return el('div', { class: how === 'rows' ? 'wrapx' : 'cards', 'aria-busy': 'true', role: 'status', 'aria-label': 'Loading' }, kids);
  };
  let toastBox, toastTimer;
  function toast(text) { if (!toastBox) { toastBox = el('div', { class: 'toast', role: 'status', hidden: true }); document.body.append(toastBox); } toastBox.hidden = false; toastBox.replaceChildren(icon('ok'), el('span', '', text)); clearTimeout(toastTimer); toastTimer = setTimeout(() => { toastBox.hidden = true; }, 6000); }
  // Opens a box over the page. actions: [['Keep it', 'no'], ['Remove', 'yes', 'danger']]. The first one gets the focus and is what Escape does. Gives back the picked value. The focus goes back to where it was.
  function dialog({ title, body, actions = [['Close', '']], big, ask }) {
    return new Promise(done => {
      const n = ++ids, d = el('dialog', { class: cx('dialog', big && 'big'), role: ask ? 'alertdialog' : 'dialog', 'aria-labelledby': 'td-t' + n, 'aria-describedby': ask ? 'td-b' + n : null }); let answer = actions[0][1];
      const all = actions.map(([text, value, kind]) => button(text, () => { answer = value; d.close(); }, { kind }));
      d.append(el('h2', { id: 'td-t' + n }, title), typeof body === 'string' ? el('p', { id: 'td-b' + n }, body) : el('div', { id: 'td-b' + n }, body), el('div', 'acts', all));
      d.onclose = () => { d.remove(); done(answer); }; document.body.append(d); d.showModal(); all[0].focus();
    });
  }
  // true when the person says yes. Only for what cannot be undone or reaches other people.
  const confirm = (title, text, yes, { no = 'Cancel', danger = true } = {}) => dialog({ title, body: text, ask: true, actions: [[no, false], [yes, true, danger ? 'danger' : 'main']] });

  // ---------------------------------------------------------------- talking to the server
  // Every problem becomes a sentence. kind: offline, signedout, denied, missing, conflict, refused, limit, down
  class Problem extends Error { constructor(kind, status, title, text, data) { super(title + ' ' + text); this.name = 'Problem'; this.kind = kind; this.status = status; this.title = title; this.text = text; this.data = data; } }
  // An answer as data. With body it is a POST the way the server wants it. seconds: how long to wait, because a dropped network can leave a request waiting for minutes. began: a request for the same address that is on its way already.
  async function ask(url, { body, seconds = 20, post = body !== undefined, began } = {}) {
    let r, data = null;
    try { r = await (began || fetch(url, { cache: 'no-store', redirect: 'manual', signal: AbortSignal.timeout(seconds * 1000), ...(post ? { method: 'POST', headers: { 'Content-Type': 'application/json', 'x-touchdown': '1' }, body: JSON.stringify(body ?? {}) } : {}) })); }
    catch (e) { const p = new Problem('offline', 0, 'No connection.', 'Check the network of this computer.'); if (e && e.name === 'TimeoutError') p.wait = 'time'; throw p; }
    if (r.status === 401 || r.status === 403 || r.type === 'opaqueredirect') role('');
    if (r.status === 401 || r.type === 'opaqueredirect') throw new Problem('signedout', 401, 'Your sign-in has ended.', 'Refresh the page.');
    let whole = true; try { data = await r.json(); } catch { whole = false; }
    if (r.ok && (whole || r.status === 204)) return data;
    const own = data && typeof data.message === 'string' ? data.message : '', s = r.status;
    if (s === 403) throw new Problem('denied', s, post && own ? own : 'You are no longer on the list for this page.', post && own ? '' : 'Ask a Touchdown admin.', data);
    if (s === 404) throw new Problem('missing', s, own || 'This is not here anymore.', '', data);
    if (s === 409) throw new Problem('conflict', s, own || 'Someone else changed this in between.', '', data);
    if (s === 400) throw new Problem('refused', s, own || 'This was not accepted.', '', data);
    if (s === 429) throw new Problem('limit', s, own || 'That was a lot at once.', 'Wait a minute, then try again.', data);
    const down = new Problem('down', s, r.ok ? 'The answer could not be read.' : `The relay cannot be reached (HTTP ${s}).`, '', data); if (s === 503 && (!whole || data && data.waiting === true)) down.wait = 'server'; throw down;          // the list is still being made, or the web app itself is still starting
  }
  // <patience>
  // After an update the first list takes a while to make. For 90 seconds, and for as long as the server itself says that it is still making it, that is a wait and not an error. Gives the problem to show: the wait, or p itself.
  // began: when the request went out. had: there is something on the page already. Then an answer that never came can also be a lost network, so it only counts after the server itself said to wait.
  function patience() {
    let since = 0, said = false;
    return { ok: () => { since = 0; said = false; }, look: (p, began, had) => {
      if (p.wait === 'server') said = true; else if (p.wait !== 'time' || (had && !said)) return p;
      since = p.data && p.data.waiting === true ? Date.now() : since || began; return Date.now() - since < 90000 ? getting() : p;
    } };
  }
  const getting = () => new Problem('waiting', 503, 'Getting the list ready.', 'This can take a minute after an update.');
  // </patience>
  // The note for a problem. retry: what "Try again" does. Leave it out on a page that tries again by itself.
  function trouble(p, retry) {
    if (!(p instanceof Problem)) { console.error(p); p = new Problem('page', 0, 'Something on this page went wrong.', 'Refresh the page.'); }
    if (p.kind === 'waiting') return note('idle', p.title, p.text);
    const list = p.data && Array.isArray(p.data.problems) ? el('ul', '', p.data.problems.map(x => el('li', '', String(x)))) : null, fresh = ['signedout', 'page'].includes(p.kind), again = ['offline', 'down'].includes(p.kind);
    return note('bad', p.title, again && !retry ? 'Trying again.' : p.text, list, fresh ? el('div', '', button('Refresh', () => location.reload())) : retry && p.kind !== 'denied' ? el('div', '', button('Try again', retry)) : null);
  }

  // A browser may keep a page somebody left, for the Back button. Names must not come back that way after signing out, so every page is emptied then, and Back asks the server again. Also a page that is sent with no-store: a browser can keep that one too.
  globalThis.addEventListener?.('pagehide', e => { if (e.persisted) document.body.replaceChildren(); });
  globalThis.addEventListener?.('pageshow', e => { if (e.persisted) location.reload(); });

  // ---------------------------------------------------------------- the header
  const PAGES = [['live', 'Live', 'live'], ['metrics', 'Metrics', 'metrics'], ['settings', 'Configurator', 'builder'], ['wall', 'Digital signage', 'wall']];
  let me = { name: '', role: '' };
  // The last known role of this tab, never a name. Only for the links of the next page: the server decides.
  function role(now) {
    try {
      if (now !== undefined) { if (now) sessionStorage.setItem('td.role', now); else sessionStorage.removeItem('td.role'); return now; }
      const r = sessionStorage.getItem('td.role'); return r === 'admin' || r === 'viewer' ? r : '';
    } catch { return ''; }
  }
  // Has the server make the numbers of Metrics ahead of time. false: not yet, the list of Live comes first.
  function ahead(times, after) { setTimeout(async () => { if (document.hidden) return ahead(times, 30000); try { const a = await ask('metrics/data?ready=1', { seconds: 60 }); if (a.ready === false && times > 1) ahead(times - 1, 30000); } catch { } }, after).unref?.(); }
  // Puts the header at the top of the page. Gives back who is signed in: { name, role }. The Configurator is for admins, and the server decides that again. Digital signage opens the page with all displays for an admin, and the board itself for a viewer. Until the role is known the link only keeps its room. Without an answer the role is empty. began: a request for api/me that is on its way already.
  async function header(current, began) {
    const title = (PAGES.find(p => p[0] === current) || [])[1], links = PAGES.map(([id, name, href]) => el('a', { href, 'aria-current': id === current ? 'page' : null }, name)), set = (r, wait) => { const no = r !== 'admin' && current !== 'settings'; links[2].hidden = no && !wait; links[2].classList.toggle('hold', no && !!wait); links[3].setAttribute('href', r === 'admin' ? 'wall-tvs' : 'wall'); }, who = el('span'), main = document.querySelector('main');
    if (title) document.title = title + ' - Touchdown'; if (main) { main.id ||= 'main'; main.tabIndex = -1; main.style.outline = 'none'; }
    set(role(), !role()); document.querySelector('header.top')?.remove(); document.querySelector('a.skip')?.remove();
    document.body.prepend(main ? el('a', { class: 'skip', href: '#' + main.id }, 'Skip to the content') : '', el('header', 'top', el('div', '', el('a', { class: 'mark', href: 'live' }, 'Touchdown'), el('nav', { 'aria-label': 'Pages' }, links), el('div', 'who', who, el('a', { href: '/.auth/logout', onclick: () => { role(''); } }, 'Sign out')))));
    try { const a = await ask('api/me', { began }); me = { name: String(a.name || ''), role: a.role === 'admin' || a.role === 'viewer' ? a.role : '' }; role(me.role); }
    catch (e) { if (e.kind === 'denied' || e.kind === 'signedout') me = { name: '', role: '' }; } // no longer allowed: do not keep an earlier name
    who.textContent = who.title = me.name; set(me.role || role()); if (me.role && current !== 'metrics') ahead(5, 4000); return me;
  }

  // ---------------------------------------------------------------- small helpers
  // Remembers a choice in this browser: keep('days', '7') and keep('days'). days: how long. A browser that keeps nothing is fine.
  function keep(name, value, days = 365) {
    const k = 'td.' + name; try {
      if (value !== undefined) { localStorage.setItem(k, JSON.stringify({ v: value, until: Date.now() + days * 864e5 })); return value; }
      const x = JSON.parse(localStorage.getItem(k)); return x && x.until > Date.now() ? x.v : null;
    } catch { return value ?? null; }
  }
  function save(name, text, type = 'text/plain') { const a = el('a'); a.href = URL.createObjectURL(new Blob([text], { type: type + ';charset=utf-8' })); a.download = name.replace(/[^\w.-]/g, '_'); document.body.append(a); a.click(); a.remove(); setTimeout(() => URL.revokeObjectURL(a.href), 10000); }
  // Rows as a file for Excel. A text that Excel would run as a formula gets a mark in front, also after a semicolon, a tab or a new line: in many countries Excel splits there. The full-width signs count too, because Excel can take them for the normal ones. The daily email has the same rule (ConvertTo-TdCsvCell), and Tests/csv-cells.json checks both.
  const csv = rows => '\ufeff' + rows.map(r => r.map(c => { const t = String(c ?? '').replace(/([;\t\r\n][\s"]*)(?=[=+\-@\uff1d\uff0b\uff0d\uff20])/g, "$1'"); return '"' + (/^\s*[=+\-@\uff1d\uff0b\uff0d\uff20\t\r]/.test(t) && typeof c !== 'number' ? "'" : '') + t.replace(/"/g, '""') + '"'; }).join(',')).join('\r\n') + '\r\n';
  const copy = async text => { try { await navigator.clipboard.writeText(text); return true; } catch { return false; } };

  return { el, icon, still, move, arrive, tick, unfold, fold, STATUS, STAGES, TABS, WORK, statusOf, kindOfRun, tabOf, fiveOf, state, now, setClock: serverUtc => { const t = Date.parse(serverUtc); if (t) skew = t - Date.now(); }, span, took, clock, when, stamp, time, plural,
    pill, dot, tag, mark, work, workWord, bar, meter, numberBar, steps, doing, kv, table, logPart, logLine, button, busy, arrows, counter, tabs, seg, select, search, field, toggle, check, panel, line, side, tip, days,
    note, empty, loading, toast, dialog, confirm, ask, Problem, patience, getting, trouble, header, keep, save, csv, copy };
})();
