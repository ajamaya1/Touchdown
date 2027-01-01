// The made-up TVs for Start-DevBuilder.mjs: /tv, /tv-code, /tv-data, and for an admin /wall-tvs. Kept in memory.
// /wall-tvs?tvs=none | some | many | off     start over without TVs, with three TVs and a code that waits, or switched off with those TVs still on the list
// The code 1234 5678 always works, so the page of a TV can be tried without making one.
import { randomBytes, randomInt } from 'node:crypto';
import { readFileSync } from 'node:fs';
const utc = (min = 0) => new Date(Date.now() + min * 60000).toISOString().slice(0, 19) + 'Z', id = () => randomBytes(16).toString('hex'), ME = 'sam.rivera@contoso.example';
let tvs = [], codes = [], off = false, tries = 0, screens = [], playlists = [], groups = [];
// The ready-made screens, like $script:SignTemplates in Touchdown.Signage.ps1
const TEMPLATES = [['list', 'List', 'list', ['counters', 'list']], ['numbers', 'Big numbers', 'one', ['counters']], ['site', 'Site at a glance', 'two', ['ready', 'attention']], ['week', 'The week', 'two', ['week', 'days']]].map(([ref, name, layout, kinds]) => ({ ref: 't:' + ref, name, layout, areas: kinds.map(kind => ({ kind })) }));
// The widgets are read from Touchdown.Signage.ps1, so this list and the real one never differ.
const text = readFileSync(new URL('../Relay/Modules/Touchdown.Relay/Touchdown.Signage.ps1', import.meta.url), 'utf8'), words = s => [...s.matchAll(/'([^']*)'/g)].map(m => m[1]);
const WIDGETS = [...text.matchAll(/^ {4}([a-z]+) += @\{ group = '([^']*)'; name = '([^']*)'; text = '([^']*)'; fits = ([^;]*); set = ([^;}]*)(.*)\}$/gm)].map(([, kind, group, name, text, fits, set, more]) => ({ kind, group, name, text, fits: words(fits), set: words(set), ask: /ask/.test(more), named: /named/.test(more) }));
const FITS = { one: ['whole'], two: ['half', 'half'], four: Array(4).fill('quarter'), list: ['band', 'whole'] };
// Made-up numbers for the widgets that are not made from the made-up computers
const rows = (...a) => ({ rows: a.map(([name, n, of]) => ({ name, n, ...(of ? { of } : {}) })) }), SAMPLE = {
  week: { numbers: { finished: 62, fine: 57, all: 62, minutes: 47, from: 62 } }, days: { days: [9, 14, 11, 0, 3, 17, 8].map((n, i) => ({ day: new Date(Date.now() - (6 - i) * 864e5).toISOString().slice(0, 10), n })) }, typical: { numbers: { minutes: 47, from: 62 } }, fine: { numbers: { fine: 57, all: 62 } },
  steps: rows(['Device setup', 1], ['Apps', 3], ['Account setup', 2]), installing: rows(['Microsoft 365 Apps', 3], ['Zscaler Client Connector', 2], ['Company Portal', 1]), pattern: { text: '4 computers failed at the step Apps in the last 2 hours, 3 of them in Austin.' }, times: rows(['Device setup', 6], ['Apps', 21], ['Account setup', 5], ['Desktop', 3], ['Checklist', 4]),
  failed: rows(['Microsoft 365 Apps', 4], ['Zscaler Client Connector', 2], ['Adobe Acrobat Reader', 1]), slow: rows(['Microsoft 365 Apps', 14.2], ['Visual Studio Code', 6.1], ['Zscaler Client Connector', 3.4], ['Company Portal', 1.2]), problems: rows(['Microsoft 365 Apps did not install', 4], ['OneDrive took too long', 3], ['No contact', 2], ['Running late', 1]), scripts: { numbers: { done: 58, all: 61 } },
  checklist: rows(['Microsoft 365 Apps', 60, 62], ['OneDrive', 59, 62], ['BitLocker', 62, 62]), policy: { numbers: { accepted: 51, declined: 2, open: 9 } }, sites: rows(['Austin', 24], ['Lyon', 13], ['Chicago', 9]), models: rows(['Lenovo ThinkPad T14 Gen 5', 41], ['Dell Latitude 5450', 36], ['HP EliteBook 840 G11', 33]), windows: rows(['Windows 11 Pro 25H2', 38], ['Windows 11 Pro 24H2', 8]), prepared: { numbers: { waiting: 12, failed: 1 } }, speed: rows(['Austin', 184], ['Chicago', 92], ['Lyon', 41]) };
const library = () => ({ templates: TEMPLATES, screens, playlists, groups, seconds: [10, 600], items: 10, widgets: WIDGETS, fits: FITS, periods: [1, 7, 30], rows: [3, 5], letters: 200 });
const look = x => ({ rev: 0, view: x.view ?? (['names', 'serials'].includes(x.show) ? 't:list' : 't:numbers'), label: x.label ?? (['names', 'serials'].includes(x.show) ? x.show : ''), group: '', theme: '', ...x }), refOf = x => (groups.find(g => g.id === x.group) || look(x)).view;
const screenOf = ref => TEMPLATES.find(t => t.ref === ref) || screens.find(s => 's:' + s.id === ref)?.live;
function start(how) {
  off = how === 'off'; tries = 0; tvs = []; codes = []; screens = []; playlists = []; groups = []; if (how === 'none') return;
  tvs = [{ id: id(), name: 'Front desk', site: '', names: false, show: 'totals', days: 365, endsUtc: utc(60 * 24 * 353), addedBy: ME, addedUtc: utc(-60 * 24 * 12), seenUtc: utc(-4), token: '' }, { id: id(), name: 'Help desk', site: '', names: true, show: 'names', days: 30, endsUtc: utc(60 * 24 * 2 + 200), addedBy: ME, addedUtc: utc(-60 * 24 * 28 + 200), seenUtc: utc(-2), token: '' }, { id: id(), name: 'IT room', site: 'Austin', names: true, show: 'serials', days: 365, endsUtc: utc(60 * 24 * 362), addedBy: ME, addedUtc: utc(-60 * 24 * 3), seenUtc: utc(-60 * 30), token: '' }];
  codes = [{ id: id(), name: 'Warehouse', site: 'Lyon', names: true, show: 'names', days: 7, addedBy: ME, madeUtc: utc(-50), untilUtc: utc(60 * 23), code: '12345678' }];
  if (how !== 'many') return;
  playlists = [{ id: id(), name: 'Help desk day', rev: 1, live: { items: [{ view: 't:list', seconds: 30 }, { view: 't:site', seconds: 20 }] }, draft: null }, { id: id(), name: 'Warehouse', rev: 1, live: null, draft: { items: [{ view: 't:site', seconds: 20 }] } }]; groups = [{ id: id(), name: 'Austin', rev: 1, view: 'p:' + playlists[0].id }];
  const door = { layout: 'two', areas: [{ kind: 'ready' }, { kind: 'attention' }], strip: 'New laptops are at door 4. Ask the service desk for a key.' }; screens = [{ id: id(), name: 'Warehouse door', rev: 1, live: door, draft: { ...door, areas: [{ kind: 'ready' }, { kind: 'days' }] } }, { id: id(), name: 'This week', rev: 1, live: { layout: 'four', areas: [{ kind: 'typical' }, { kind: 'failed' }, { kind: 'problems' }, { kind: 'sites' }] }, draft: null }]; playlists[1].draft.items.push({ view: 's:' + screens[1].id, seconds: 30 });
  tvs[1].group = tvs[2].group = groups[0].id; tvs[2].seenUtc = utc(-9); tvs.push({ ...tvs[1], id: id(), name: 'Loading dock', group: '', view: 's:' + screens[0].id, label: 'serials', site: 'Lyon', seenUtc: utc(-300) });
}
start('some');
// Near the end: the last tenth of the time, at most 3 days.
const soon = x => Date.parse(x.endsUtc) - Date.now() < Math.min(3, x.days / 10) * 864e5;
const view = () => ({ tvs: tvs.filter(x => Date.parse(x.endsUtc) > Date.now()).map(({ token, ...x }) => ({ ...look(x), people: !!x.people, policy: !!x.policy, soon: soon(x), alive: (m => m < 8 ? 'online' : m < 15 ? 'late' : 'offline')((Date.now() - Date.parse(x.seenUtc)) / 60000) })), codes: codes.map(({ code, ...x }) => look(x)) });
// What a TV gets, like Get-TdSignPart: the plain list or the counters as always, else what to draw and the data of each widget. drafts: the drafts of screens instead of what is live.
function part(tv, board, drafts) {
  const x = look(tv), ref = refOf(tv), list = playlists.find(p => 'p:' + p.id === ref), at = site => board({ site, names: x.names, each: !!x.label, serials: x.label === 'serials', people: !!x.people }), all = at(x.site), counts = d => Object.fromEntries(['inProgress', 'preProvisioned', 'needsAttention', 'finishedToday'].map(k => [k, d[k]])), sets = [];
  const show = (list ? list.live.items : [{ view: ref, seconds: 0 }]).map(i => { const s = (drafts && screens.find(y => 's:' + y.id === i.view)?.draft) || screenOf(i.view) || TEMPLATES[1]; return { seconds: i.seconds, layout: s.layout, strip: s.strip, areas: s.areas.map(a => { const w = WIDGETS.find(y => y.kind === a.kind); return !w || (a.kind === 'list' && !x.label) || (w.ask && !x.policy) || (w.named && !x.names && !x.site) ? { kind: 'counters' } : a; }) }; });
  if (show.length === 1 && !show[0].strip && show[0].areas.every(a => !a.site)) { if (show[0].areas.map(a => a.kind).join() === 'counters,list') return all; if (show[0].areas.every(a => a.kind === 'counters')) return { ...counts(all), site: all.site }; }
  const add = s => { const t = JSON.stringify(s), n = sets.findIndex(y => JSON.stringify(y) === t); return n < 0 ? sets.push(s) - 1 : n; };
  const set = a => {
    const { kind } = a; if (kind === 'message') return add({ kind, text: a.text || '' }); const d = a.site && !x.site ? at(a.site) : all, c = d.computers || [], w = WIDGETS.find(y => y.kind === kind), o = { kind, site: d.site, ...(w.set.includes('period') ? { period: a.period || 7 } : {}) };
    if (SAMPLE[kind]) return add({ ...o, ...SAMPLE[kind], ...(a.rows ? { rows: SAMPLE[kind].rows.slice(0, a.rows) } : {}) });
    const [n, mine] = { progress: [d.inProgress, r => ['progress', 'paused'].includes(r.status)], ready: [d.preProvisioned, r => r.status === 'ready'], attention: [d.needsAttention, r => ['failed', 'late', 'quiet'].includes(r.status) || (r.status === 'finished' && r.problems)] }[kind] || [];
    return add({ ...o, ...(mine ? { count: n } : counts(d)), ...(x.label && kind !== 'counters' ? { computers: mine ? c.filter(mine) : c } : {}) });
  };
  return { screens: show.map(({ strip, ...s }) => ({ ...s, areas: s.areas.map(a => ({ kind: a.kind, set: set(a) })), ...(strip ? { strip: add({ kind: 'message', text: strip }) } : {}) })), sets, site: all.site, ...counts(all) };
}
// One address for every change in the library, like Invoke-TdLibraryChange.
function change(b) {
  const list = { group: groups, screen: screens }[b.kind] || playlists, x = list.find(y => y.id === b.id), ref = (b.kind === 'screen' ? 's:' : 'p:') + b.id, inList = p => [p.live, p.draft].some(l => l && l.items.some(i => i.view === ref)), open = s => [...s.areas.filter(a => a.kind === 'message'), ].some(a => !a.text), no = (code, message, more) => [code, { message, ...more }], copy = v => JSON.parse(JSON.stringify(v)), all = [...tvs, ...codes];
  if (b.id && !x) return no(404, 'This is not here anymore.'); if (x && b.do !== 'clone' && b.rev !== x.rev) return no(409, `Somebody else changed "${x.name}" in between. Look at it again.`);
  if (['rename', 'clone'].includes(b.do) || (b.do === 'save' && (!x || b.kind === 'group'))) { if (!b.name || b.name.length > 40) return no(400, 'Give it a name of 1 to 40 characters.'); if (list.some(y => y.name.toLowerCase() === b.name.toLowerCase() && (b.do === 'clone' || y.id !== b.id))) return no(400, 'This name is taken already.'); }
  let at = x; if (!x || b.do === 'clone') { at = { id: id(), name: b.name, rev: 0, ...(b.kind === 'group' ? {} : { live: null, draft: null }) }; if (x) { at.live = copy(x.live); at.draft = copy(x.draft); } list.push(at); }
  if (b.do === 'save' && b.kind === 'group') Object.assign(at, { name: b.name, view: b.view }); else if (b.do === 'save' && b.kind === 'screen') at.draft = at.live && JSON.stringify(at.live) === JSON.stringify(b.screen) ? null : b.screen; else if (b.do === 'save') at.draft = at.live && JSON.stringify(at.live.items) === JSON.stringify(b.items) ? null : { items: b.items };
  if (b.do === 'publish') { if (b.kind === 'screen' ? open(at.draft) : !at.draft?.items.length) return no(400, b.kind === 'screen' ? 'Write the message first.' : 'Add a screen first.'); at.live = at.draft; at.draft = null; } if (b.do === 'discard') at.draft = null; if (b.do === 'rename') at.name = b.name;
  if (b.do === 'delete') {
    if (b.kind === 'group') { for (const t of all) if (t.group === b.id) Object.assign(t, { group: '', view: x.view, rev: (t.rev || 0) + 1 }); }
    else { const t = all.filter(y => !groups.some(g => g.id === y.group) && look(y).view === ref), g = groups.filter(y => y.view === ref), l = playlists.filter(inList); if (t.length + g.length + l.length && !b.instead) return no(409, `"${x.name}" is in use.`, { inUse: { displays: t.map(y => y.name), groups: g.map(y => y.name), playlists: l.map(y => y.name) } }); for (const y of l) { for (const k of [y.live, y.draft]) for (const i of k ? k.items : []) if (i.view === ref) i.view = b.instead; y.rev++; } for (const y of [...t, ...g]) { y.view = b.instead; y.rev = (y.rev || 0) + 1; } }
    list.splice(list.indexOf(x), 1);
  }
  at.rev++; return [200, { ...view(), library: library(), id: at.id }];
}
// True when this was a request for it. send and page come from the pretend server, role is who is signed in, totals gives what /wall-data answers.
export async function tvAnswer(q, url, { send, page, role, totals, board }) {
  const path = url.pathname, body = async () => { let t = ''; for await (const c of q) t += c; return JSON.parse(t || '{}'); };
  if (path === '/wall-tvs' && url.searchParams.has('tvs')) start(url.searchParams.get('tvs'));
  if (['/tv', '/tv-code', '/tv-data'].includes(path)) {
    if (off) return path === '/tv' ? send(404, 'TVs are switched off for this Touchdown.', 'text/plain; charset=utf-8') : send(404, { message: 'Off.' }), true;
    if (path === '/tv') return page('LiveView/Wall/index.html'), true;
    if (path === '/tv-code' && q.method === 'POST') {
      const { code } = await body(), hit = codes.find(c => c.code === code) || (code === '12345678' ? { id: id(), name: 'Pretend TV', site: '', names: true, show: 'names', days: 30, addedBy: ME } : null);
      if (!hit) return send(++tries > 5 ? 429 : 403, { message: 'That code does not work.' }), true;
      const token = randomBytes(32).toString('hex'); codes = codes.filter(c => c !== hit); tvs.push({ id: hit.id, name: hit.name, site: hit.site, names: !!hit.names, show: hit.show, ...(hit.view ? { view: hit.view, label: hit.label, group: hit.group, theme: hit.theme } : {}), days: hit.days, endsUtc: utc(hit.days * 1440), addedBy: hit.addedBy, addedUtc: utc(), seenUtc: utc(), token });
      return send(200, { ok: true }, undefined, { 'Set-Cookie': `td-tv=${token}; Max-Age=7776000; Path=/; HttpOnly; SameSite=Strict` }), true;
    }
    const token = (/(?:^|;\s*)td-tv=([0-9a-f]{64})/.exec(q.headers.cookie || '') || [])[1], tv = token && tvs.find(t => t.token === token && Date.parse(t.endsUtc) > Date.now()); if (!tv) return send(401, { message: 'This TV is not added.' }), true;
    tv.seenUtc = utc(); return send(200, { ...part(tv, board), site: tv.site, ...(tv.theme ? { theme: tv.theme } : {}), ...(soon(tv) ? { accessEndsUtc: tv.endsUtc } : {}) }), true;
  }
  if (path === '/wall-tvs') { if (role === 'admin') page('LiveView/WallTvs/index.html'); else send(302, '', 'text/plain', { Location: '/live' }); return true; }
  if (!/^\/api\/wall-(tvs|library)/.test(path) || role === 'out') return false;
  if (role !== 'admin') return send(403, { message: 'Only an admin can do this.' }), true;
  if (path === '/api/wall-tvs' && url.searchParams.get('preview') === '1') { const parts = [], no = (x, drafts) => { const t = JSON.stringify(part({ ...x, people: false }, board, drafts)), i = parts.indexOf(t); return i < 0 ? parts.push(t) - 1 : i; }; return send(200, { tvs: Object.fromEntries([...tvs, ...codes].map(x => [x.id, no(x)])), views: Object.fromEntries([...TEMPLATES.map(t => t.ref), ...screens.filter(s => s.live).map(s => 's:' + s.id), ...screens.filter(s => s.draft).map(s => 'd:' + s.id)].map(ref => [ref, no({ view: ref.replace('d:', 's:'), label: 'serials', site: '', names: true, policy: true }, ref.startsWith('d:'))])), parts: parts.map(t => JSON.parse(t)) }), true; }
  if (path === '/api/wall-tvs') return send(200, { ...view(), library: library(), off, sites: totals().sites.map(s => s.name).filter(n => n !== 'Other'), fullUntilUtc: tries > 5 ? utc(30) : '' }), true;
  const b = await body();
  if (path === '/api/wall-library') return send(...change(b)), true;
  if (path.endsWith('/change')) { const x = tvs.find(y => y.id === b.id); if (!x) return send(404, { message: 'This TV is not on the list anymore.' }), true; if ((x.rev || 0) !== b.rev) return send(409, { message: `Somebody else changed "${x.name}" in between. Look at it again.` }), true; const was = look(x); for (const k of ['name', 'site', 'names', 'theme', 'policy']) if (b[k] !== undefined) x[k] = b[k]; if (['view', 'label', 'group'].some(k => b[k] !== undefined)) { for (const k of ['view', 'label', 'group']) x[k] = b[k] ?? was[k]; x.show = x.view === 't:list' && x.label && !x.group ? x.label : 'counts'; if (!x.label) x.people = false; } x.rev = was.rev + 1; return send(200, view()), true; }
  if (path.endsWith('/add')) {
    if (off) return send(404, { message: 'Off.' }), true;
    if ([...tvs, ...codes].some(x => x.name.toLowerCase() === String(b.name).toLowerCase())) return send(400, { message: 'There is a TV or a code with this name already. Remove it first if that TV never started, or choose another name.' }), true;
    const sites = totals().sites.map(s => s.name); if (b.site && !(b.site = sites.find(s => s.toLowerCase() === String(b.site).toLowerCase()) || '')) return send(400, { message: 'No computer of the last 7 days has this group tag. Choose one from the list, or leave it empty for all sites.' }), true;
    const code = String(randomInt(1e8)).padStart(8, '0'); codes.push({ id: id(), name: b.name, site: b.site || '', names: !!b.names, show: b.show || 'counts', ...(b.view ? { view: b.view, label: b.label || '', group: b.group || '', theme: '' } : {}), days: b.days || 30, addedBy: ME, madeUtc: utc(), untilUtc: utc(60 * (b.hours || 24)), code }); return send(200, { code, name: b.name, days: b.days || 30, untilUtc: utc(60 * (b.hours || 24)), ...view() }), true;
  }
  if (path.endsWith('/extend')) { const t = tvs.find(x => x.id === b.id); if (t) { t.days = b.days; t.endsUtc = utc(b.days * 1440); } return send(200, view()), true; }
  if (path.endsWith('/people')) { const t = tvs.find(x => x.id === b.id); if (t) t.people = b.on === true; return send(200, view()), true; }
  if (path.endsWith('/test-end')) { for (const t of tvs) if (t.token) t.endsUtc = utc(b.minutes); return send(200, view()), true; }          // only here: moves the end of the TVs that are on, to see what they say
  tvs = tvs.filter(x => x.id !== b.id); codes = codes.filter(x => x.id !== b.id); send(200, view()); return true;
}