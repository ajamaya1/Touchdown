// What a display of digital signage shows, drawn from one answer of the server. The board and the previews of the admin page both use it, so a preview is the real thing.
// Nothing here asks the server, and nothing is kept. It needs td.js before it, and sign.css.
const sign = (() => {
const { el } = td;
// <wall> Plain functions. Tests run this part on its own.
const FIRST = ['failed', 'late', 'quiet', 'declined'], ORDER = [...FIRST, 'problems', 'progress', 'paused', 'ready', 'finished'], MOST = 8, GROW = 8;
// Finished with problems still needs somebody, so it stands with those, like on Live.
const place = c => ORDER.indexOf(c.status === 'finished' && c.problems ? 'problems' : c.status), needs = c => place(c) <= FIRST.length, over = c => place(c) === ORDER.length - 1;
const whole = v => typeof v === 'number' && Number.isFinite(v) && v > 0 ? Math.min(999999, Math.round(v)) : 0;
const plain = v => typeof v === 'string' ? v.replace(/[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202e\u2066-\u2069]/g, '').trim() : '';
// The name of a site is a group tag. An @ is a person and a comma is an approximate place: those are not shown.
const siteName = v => { const t = plain(v); return t.length > 40 || /[@,]/.test(t) ? '' : t; }, pcName = v => { const t = plain(v); return t.length > 40 || /[@,<>]/.test(t) ? '' : t; };
// The name of an app, a model or a step
const thing = v => { const t = plain(v).slice(0, 80); return /[@<>\\]/.test(t) ? '' : t; };
const utc = v => { const t = typeof v === 'string' ? Date.parse(v) : NaN; return Number.isFinite(t) ? t : 0; };
const TOTALS = ['inProgress', 'preProvisioned', 'needsAttention', 'finishedToday'], LAYOUTS = { one: 1, two: 2, four: 4, list: 2 };
const mins = m => m < 1 ? 'less than 1 min' : m < 60 ? Math.round(m) + ' min' : Math.floor(Math.round(m) / 60) + ' h ' + Math.round(m) % 60 + ' min', count = n => n.toLocaleString('en-US');
// Every widget this page knows: its heading, how it is drawn, and for bars what stands at the end. Any other word becomes the four counters.
const WIDGETS = {
  counters: { form: 'counters' }, list: { form: 'list' },
  progress: { name: 'In progress', form: 'pcs', status: 'progress', none: 'No setup is going on' }, ready: { name: 'Can be handed out', form: 'pcs', status: 'ready', none: 'Nothing is ready yet' }, attention: { name: 'Needs attention', form: 'pcs', status: 'late', none: 'Nobody has to look at anything' },
  steps: { name: 'Where setups are now', form: 'bars', none: 'No setup is going on' }, installing: { name: 'Installing now', form: 'bars', none: 'No app is being installed' }, pattern: { name: 'The same trouble', form: 'text', none: 'No trouble on more than one computer' },
  week: { name: 'The last 7 days', form: 'numbers', of: n => [['Finished', count(n.finished)], ['Without problems', n.all ? Math.round(100 * n.fine / n.all) + '%' : ''], ['Typical time', n.minutes ? mins(n.minutes) : '']] },
  days: { name: 'Finished per day', form: 'days' }, typical: { name: 'Typical time', form: 'numbers', of: n => [['', n.minutes ? mins(n.minutes) : '', n.from ? 'from ' + td.plural(n.from, 'computer') : '']] }, fine: { name: 'Without problems', form: 'numbers', of: n => [['', n.all ? Math.round(100 * n.fine / n.all) + '%' : '', `${count(n.fine)} of ${count(n.all)}`]] },
  times: { name: 'Time for each step', form: 'bars', end: r => mins(r.n) },
  failed: { name: 'Apps that failed most', form: 'bars', none: 'No app failed' }, slow: { name: 'Apps that take longest', form: 'bars', end: r => mins(r.n) }, problems: { name: 'Most common problems', form: 'bars', none: 'No problems' }, scripts: { name: 'Setup scripts', form: 'numbers', none: 'No script ran yet', of: n => [['', `${count(n.done)} of ${count(n.all)}`, 'worked']] },
  checklist: { name: 'Checklist', form: 'bars', end: r => `${count(r.n)} of ${count(r.of)}` }, policy: { name: 'Policy answers', form: 'numbers', of: n => [['Accepted', count(n.accepted)], ['Declined', count(n.declined)], ['Not answered yet', count(n.open)]] },
  sites: { name: 'Sites', form: 'bars' }, models: { name: 'Time by model', form: 'bars', end: r => mins(r.n) }, windows: { name: 'Windows versions', form: 'bars' }, prepared: { name: 'Pre-provisioning', form: 'numbers', of: n => [['Waiting for their person', count(n.waiting)], ['Failed', count(n.failed)]] },
  speed: { name: 'Network speed during setup', form: 'bars', end: r => (r.n < 10 ? Math.round(r.n * 10) / 10 : Math.round(r.n)) + ' Mbps' },
  message: { name: '', form: 'text' }
};
const PERIOD = { 1: 'last 24 hours', 7: 'last 7 days', 30: 'last 30 days' };
const pcsOf = (v, most) => Array.isArray(v) ? v.filter(c => c && Object.hasOwn(td.STATUS, c.status || '') && ORDER.includes(c.status)).map(c => ({ name: pcName(c.name) || 'No name yet', person: plain(c.person).slice(0, 60), status: c.status, problems: c.problems === true, percent: Math.min(100, whole(c.percent)), minutes: whole(c.minutes), since: utc(c.sinceUtc) })) : null;
// What needs somebody first, then in progress with the longest first, then the ones that wait for their person, then finished with the newest first.
const sorted = list => list.sort((a, b) => place(a) - place(b) || (a.status === 'progress' ? b.minutes - a.minutes : b.since - a.since) || (a.name < b.name ? -1 : 1));
const totals = d => { const n = {}; for (const k of TOTALS) n[k] = whole(d[k]); return n; }, half = v => typeof v === 'number' && Number.isFinite(v) && v > 0 ? Math.min(999999, Math.round(v * 10) / 10) : 0;
// The data of one widget: only what that widget shows.
function readSet(s, d) {
  const kind = s && typeof s.kind === 'string' && Object.hasOwn(WIDGETS, s.kind) ? s.kind : 'counters', out = { kind, site: siteName(s && s.site), list: null }, { form } = WIDGETS[kind];
  if (form === 'counters' || form === 'list') { const from = s && typeof s.inProgress === 'number' ? s : d; Object.assign(out, totals(from)); if (form === 'list') { const l = pcsOf(s.computers); out.list = l && sorted(l); } }
  else if (form === 'pcs') { const l = pcsOf(s.computers); out.count = whole(s.count); out.list = l && sorted(l); }
  else if (form === 'bars') out.rows = (Array.isArray(s.rows) ? s.rows : []).slice(0, 12).map(r => ({ name: thing(r && r.name), n: half(r && r.n), of: half(r && r.of) })).filter(r => r.name);
  else if (form === 'days') out.days = (Array.isArray(s.days) ? s.days : []).slice(-7).filter(x => x && /^\d{4}-\d\d-\d\d$/.test(x.day)).map(x => ({ day: x.day, n: whole(x.n) }));
  else if (form === 'numbers') { out.n = {}; for (const k of ['finished', 'fine', 'all', 'minutes', 'from', 'done', 'accepted', 'declined', 'open', 'waiting', 'failed']) out.n[k] = whole(s.numbers && s.numbers[k]); }
  else out.text = plain(s.text).slice(0, 200);
  if (Object.hasOwn(PERIOD, s && s.period)) out.period = s.period; if (s && s.wait === true) out.wait = true; if (s && s.few === true) out.few = true;
  return out;
}
// The answer of the server in, only the allowed fields out. null when it is not an answer of that kind.
// Without "screens" it is one list, or the counters alone when it has no computers either. What is not known becomes the counters: never nothing, and never more.
function read(d, tv) {
  if (!d || typeof d !== 'object' || typeof d.inProgress !== 'number' || typeof d.finishedToday !== 'number') return null;
  const first = readSet({ ...d, kind: 'list' }, d), out = { ...totals(d), site: siteName(d.site), ends: tv ? utc(d.accessEndsUtc) : 0, more: tv && d.more === true, list: first.list, theme: ['light', 'dark'].includes(d.theme) ? d.theme : '' };
  const sets = Array.isArray(d.sets) ? d.sets.slice(0, 40).map(s => readSet(s, d)) : [], strict = seconds => ({ seconds, layout: 'one', areas: [0] });
  out.sets = [readSet({ kind: 'counters' }, d), ...sets, first];
  out.screens = (Array.isArray(d.screens) ? d.screens.slice(0, 10) : []).map(s => {
    const at = s && Number.isInteger(s.strip) && s.strip >= 0 && s.strip < sets.length && sets[s.strip].kind === 'message' ? { strip: s.strip + 1 } : {}, seconds = Math.min(600, Math.max(10, whole(s && s.seconds))), n = s && Object.hasOwn(LAYOUTS, s.layout || '') ? LAYOUTS[s.layout] : 0; if (!n || !Array.isArray(s.areas) || s.areas.length !== n) return { ...strict(seconds), ...at };
    return { ...at, seconds, layout: s.layout, areas: s.areas.map(a => { const i = a && Number.isInteger(a.set) && a.set >= 0 && a.set < sets.length ? a.set : -1; return i >= 0 && sets[i].kind === a.kind ? i + 1 : 0; }) };
  });
  if (!out.screens.length) out.screens = [out.list ? { seconds: 0, layout: 'list', areas: [0, out.sets.length - 1] } : strict(0)];
  return out;
}
// What the lines are for: everything that is not finished, and what finished today, as many as the counter says. The server decides which day it is, not the clock of a TV.
const inList = d => { let done = d.finishedToday; return d.list.filter(c => !over(c) || done-- > 0); };
// What is on page at. What needs somebody stays on every page, up to half of the room. The rest takes turns. Only finished ones are ever left out.
function turn(list, fits, at) {
  if (list.length <= fits) return { rows: list, pages: 1, at: 0, left: 0 };
  const stay = list.slice(0, Math.min(Math.floor(fits / 2), list.filter(needs).length)), rest = list.slice(stay.length), room = fits - stay.length, must = rest.filter(c => !over(c)).length;
  const pages = Math.min(Math.ceil(rest.length / room), Math.max(MOST, Math.ceil(must / room))), here = at % pages;
  return { rows: [...stay, ...rest.slice(here * room, here * room + room)], pages, at: here, left: Math.max(0, rest.length - pages * room) };
}
// Never 100% while it still goes on.
const far = c => Math.min(99, c.percent);
// Takes the names of people out of an answer. True when there were any.
const noPeople = d => { let had = false; for (const l of d ? [d.list, ...(d.sets || []).map(s => s.list)] : []) for (const c of l || []) { if (c.person) had = true; c.person = ''; } return had; };
// </wall>

// How many pixels one rem is. Room is measured in rem, so a small copy of a display fits the same lines.
const rem = () => parseFloat(getComputedStyle(document.documentElement).fontSize) || 16;
// The same dots and words as on Live. Why it needs attention is on Live.
const counters = d => el('div', 'big', [['In progress', 'progress', d.inProgress], ['Pre-provisioned', 'ready', d.preProvisioned], ['Needs attention', 'late', d.needsAttention], ['Finished today', 'finished', d.finishedToday]].map(([name, status, n]) => el('div', '', el('span', ['is', status === 'ready' && 'ring', 's-' + td.STATUS[status].kind].filter(Boolean).join(' '), td.dot(), name), el('b', '', count(n)))));
const line = c => el('li', 'pcl', el('span', 'nm', c.name, c.person ? el('small', '', c.person) : null), td.state(c), ...(td.fiveOf(c) === 'In progress' ? [td.bar(far(c), 100, { kind: 'go' }), el('span', 'pct', far(c) + '%')] : []), c.status === 'ready' ? null : el('span', 't', td.span(c.minutes * 60000)));
const full = (icon, kind, title, text, ...more) => el('div', 'w-full' + (kind ? ' s-' + kind : ''), icon ? td.icon(icon) : null, el('b', '', title), text, more);

// The list. How many fit is measured on the page, because it depends on the screen. One wide list when all of them fit, else two beside each other. Up to 8 share the whole room.
function listOf(all, phone) {
  if (!all.length) return { node: full('', '', 'No computers right now', 'A computer shows up here a few seconds after its setup starts.'), fill: () => 1 };
  const panel = el('section', { 'aria-label': 'Computers' }), room = el('div', 'room', panel);
  return { node: room, fill(at) {
    const small = phone && innerWidth <= 760, unit = rem(), wide = room.clientWidth / unit, tall = wide < 70, slim = wide < 42, fit = high => Math.max(1, Math.floor((room.clientHeight / unit - .9) / high)), grow = !small && !slim && all.length <= GROW && fit(3.3) >= all.length, one = small || grow ? all.length : fit(tall ? 3.55 : 4.35), two = !small && !tall && all.length > one;
    const each = two ? fit(3.55) : one, t = turn(all, two ? 2 * each : one, at), left = two && t.pages === 1 ? Math.ceil(t.rows.length / 2) : each;
    panel.className = ['list', two ? 'two' : slim ? 'slim' : tall ? 'tall' : 'one', grow && 'grow', grow && all.length <= 4 && 'few', grow && all.length === 1 && 'solo', all.some(c => c.name.length > 10) && 'long'].filter(Boolean).join(' ');
    panel.replaceChildren(...[t.rows.slice(0, left), t.rows.slice(left)].filter(l => l.length).map(l => el('ul', '', l.map(line)))); return t.pages;
  } };
}

// One area with one widget. fill: when it is on the page, as much as fits. It gives how many pages there are.
function area(s, d, phone) {
  const w = WIDGETS[s.kind]; if (w.form === 'counters') return { node: counters(s), fill: () => 1, whole: true }; if (w.form === 'list') { return s.list ? { ...listOf(inList(s), phone), whole: true } : { node: counters(s), fill: () => 1, whole: true }; }
  const which = el('small'), more = [s.site && s.site !== d.site && s.site, s.period && PERIOD[s.period]].filter(Boolean).join(', '), head = w.name ? el('h2', w.status ? 's-' + td.STATUS[w.status].kind : '', w.status ? td.dot(td.STATUS[w.status].kind) : null, el('span', '', w.name), which) : null;
  const node = el('section', { class: 'area a-' + w.form, 'aria-label': w.name || 'Message' }, head), none = text => el('p', 'none', text), put = (...kids) => node.replaceChildren(...[head, ...kids].filter(Boolean)); which.textContent = more;
  if (s.wait) { put(none('These numbers are on their way')); return { node, fill: () => 1 }; }
  if (s.few) { put(none(w.none || 'Not enough computers yet')); return { node, fill: () => 1 }; }
  if (w.form === 'pcs') return { node, fill(at) {
    const unit = rem(), high = node.clientHeight / unit, low = high < 24, n = el('b', 'n', count(s.count)); node.classList.toggle('low', low); if (!s.list || !s.count) { node.classList.add('alone'); put(n, s.count ? null : none(w.none)); return 1; }
    const fits = phone && innerWidth <= 760 ? s.list.length : Math.max(1, Math.floor((high - (low ? 5.4 : 11.6)) / 3.3)), pages = Math.ceil(s.list.length / fits), here = at % pages;
    put(n, el('ul', '', s.list.slice(here * fits, here * fits + fits).map(c => el('li', '', el('span', 'nm', c.name, c.person ? el('small', '', c.person) : null), td.fiveOf(c) === 'In progress' ? [td.bar(far(c), 100, { kind: 'go' }), el('span', 'pct', far(c) + '%')] : td.state(c)))));
    which.textContent = [more, pages > 1 && `${here + 1} of ${pages}`].filter(Boolean).join(', '); return pages;
  } };
  if (w.form === 'bars') return { node, fill() {
    if (!s.rows.length) { put(none(w.none || 'Not enough computers yet')); return 1; }
    const fits = phone && innerWidth <= 760 ? 12 : Math.max(1, Math.floor((node.clientHeight / rem() - 5) / 3.4)), rows = s.rows.slice(0, fits), most = Math.max(...rows.map(r => r.of || r.n));
    put(el('ul', '', rows.map(r => el('li', '', el('span', 'nm', r.name), td.bar(r.n, r.of || most, { kind: 'go' }), el('b', '', w.end ? w.end(r) : count(r.n)))))); return 1;
  } };
  if (w.form === 'days') {
    const most = Math.max(1, ...s.days.map(x => x.n)), col = (x, i) => { const u = el('u'), b = el('i'); u.style.flexGrow = 1 - x.n / most; b.style.flexGrow = x.n / most; return el('div', x.n ? '' : 'zero', u, el('b', '', count(x.n)), b, el('span', '', i === s.days.length - 1 ? 'Today' : new Date(x.day + 'T00:00:00Z').toLocaleDateString('en-US', { weekday: 'short', timeZone: 'UTC' }))); };
    put(s.days.length ? el('div', 'w-cols', s.days.map(col)) : none('Not enough computers yet'));
  } else if (w.form === 'numbers') put(el('div', 'nums', w.of(s.n).map(([name, value, small]) => el('div', '', name ? el('span', '', name) : null, el('b', value ? '' : 'nothing', value || 'Not enough computers yet'), value && small ? el('small', '', small) : null))));
  else put(s.text ? el('p', 'text', s.text) : w.none ? none(w.none) : null);
  return { node, fill() { const nums = node.querySelector('.nums'); if (nums) nums.classList.toggle('high', nums.children.length > 1 && node.clientHeight / rem() > 24 && node.clientWidth / rem() < 42); return 1; } };
}

// Draws one screen of an answer into box, which is on the page already. at: which page of its lists. phone: the real board, which is a normal page on a phone.
// It gives how many pages there are, and the words for it when one list fills the screen.
function draw(box, d, which = 0, at = 0, phone) {
  const s = d.screens[which % d.screens.length], all = s.areas.map(i => area(d.sets[i], d, phone)), kinds = s.areas.map(i => d.sets[i].kind), only = s.layout === 'one' && all[0].node.classList.contains('big');
  box.classList.add('sign'); box.classList.toggle('only', only);
  // Without counters or a list nobody sees how many others there are.
  const rest = !kinds.some(k => ['counters', 'list', 'progress', 'message'].includes(k)) && kinds.some(k => WIDGETS[k].form === 'pcs') ? el('p', 'rest', el('b', '', count(d.inProgress)), ' still being set up, ', el('b', '', count(d.finishedToday)), ' finished today') : null;
  box.replaceChildren(...(s.layout === 'list' || s.layout === 'one' ? all.map((a, i) => { a.node.classList.add(s.layout === 'list' && !i ? 'strip' : 'rest-of'); return a.node; }) : [el('div', 'areas ' + s.layout, all.map(a => a.whole ? el('div', 'area holds', a.node) : a.node))]), ...(s.strip && d.sets[s.strip].text ? [el('p', 'words', d.sets[s.strip].text)] : []), ...(rest ? [rest] : []));
  const pages = all.map(a => a.fill(at)), lone = kinds.filter(k => k === 'list').length === 1 ? pages[kinds.indexOf('list')] : 1;
  return { pages: Math.max(...pages), where: lone > 1 ? `Page ${at % lone + 1} of ${lone}` : '' };
}
return { read, draw, full, noPeople, WIDGETS, LAYOUTS };
})();
