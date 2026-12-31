// A pretend live app for trying the builder page and the live page on this PC. Everything is made up and kept in memory.
// Listens on 127.0.0.1 only. It does not check who you are and does not check a checklist the way the real one does.
//
//   node Dev/Start-DevBuilder.mjs [port] [viewer]       then open http://127.0.0.1:8797/builder
//
// Add these to the address of /builder or /board, one or more at a time:
//   ?as=admin | viewer | nobody | out     who you are from now on. "out" means the sign-in has ended
//   ?next=400 | 401 | 403 | 409 | 503     what the next POST answers, once. 409 also publishes something from "someone else" first
//   ?start=fresh | builtin | none         start over: with a published checklist, only the built-in one, or no checklist at all
//   ?alerts=some | empty | old | notready | full | down     the alert places: a few, none, only from before this page, no vault, 20 of them, or an error
// Nothing is ever sent to Teams or Slack. A pasted link is checked, then only the word "saved" is kept.
import http from 'node:http';
import { readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';

const root = new URL('../', import.meta.url), port = Number(process.argv.find(a => /^\d+$/.test(a))) || 8797;
const at = 'http://127.0.0.1:' + port, id = n => `00000000-0000-4000-8000-${String(n).padStart(12, '0')}`;
const PEOPLE = { admin: 'priya.shah@contoso.example', viewer: 'dana.ortiz@contoso.example', nobody: 'sam.rivera@contoso.example' };
const PAGE = { 'Content-Security-Policy': "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'", 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'same-origin' };          // the same rules as Get-TdPageHeader
const BUILDER = { ...PAGE, 'Content-Security-Policy': PAGE['Content-Security-Policy'] + '; img-src data: blob:' };          // and what the builder gets on top

let as = process.argv.includes('viewer') ? 'viewer' : 'admin', next = 0, now, history, access, alerts, links, tested, trouble;
const tag = o => '"' + createHash('sha256').update(JSON.stringify(o)).digest('hex').slice(0, 16) + '"';
function builtIn() {
  const c = JSON.parse(readFileSync(new URL('touchdown.json', root), 'utf8'));
  Object.assign(c.brand, { company: 'Contoso', ticketUrl: 'https://help.contoso.example' }); c.accept.linkUrl = 'https://intranet.contoso.example/policy'; c.relayUrl = 'https://relay.contoso.example';
  // Things the page does not show. They have to come back exactly like this.
  c.messages = { failed: { title: '{user} needs help', body: '{device}: {error}' } }; c.startTasks = ['Contoso Printers']; c.intuneNames = { [id(77)]: 'Printer script' };
  return c;
}
const SAMPLES = JSON.parse(readFileSync(new URL('Dev/sample-alerts.json', root), 'utf8')), KINDS = ['started', 'completed', 'overdue', 'failed', 'accepted', 'declined'];          // made by the real Get-TdMessage from a made-up run
function places(kind = 'some') {
  const place = (id, name, kind, types, more) => ({ id, name, kind, types, details: true, hide: [], ...(kind === 'teams' ? { mention: [] } : {}), ...more });
  alerts = { places: [place('teams-it-alerts', 'IT alerts', 'teams', KINDS, { mention: ['alex.kim@contoso.example'] }), place('slack-hr', 'HR <b>policy</b>', 'slack', ['accepted', 'declined'], { details: false }), place('email-morning', 'Morning email', 'email', ['daily'], { from: 'touchdown@contoso.example', to: ['it@contoso.example', 'helpdesk@contoso.example'] })] };
  if (kind === 'full') alerts.places = Array.from({ length: 20 }, (_, n) => place('teams-' + (n + 1), 'Channel ' + (n + 1), n % 2 ? 'slack' : 'teams', n % 3 ? KINDS : ['overdue', 'failed']));
  if (kind === 'empty' || kind === 'old') alerts = null;
  links = new Map((alerts?.places || []).filter(p => p.kind !== 'email').map(p => [p.id, 'saved'])); tested = []; trouble = ['old', 'notready', 'down'].includes(kind) ? kind : '';
}
function fresh(kind = 'fresh') {
  places();
  const c = builtIn(); history = []; now = null;
  access = { people: [{ name: PEOPLE.admin, id: id(1), kind: 'user', role: 'admin' }, { name: 'marcus.webb@contoso.example', id: id(2), kind: 'user', role: 'admin' }, { name: PEOPLE.viewer, id: id(3), kind: 'user', role: 'viewer' }, { name: 'Help desk', id: id(50), kind: 'group', role: 'viewer' }] };
  if (kind === 'none') return; if (kind === 'builtin') { now = { checklist: c, builtIn: true }; return; }
  const old = structuredClone(c); old.brand.accent = '#5b3fd6'; old.brand.title = 'Welcome to Contoso'; old.items = old.items.slice(0, 5);
  history = [{ checklist: old, whenUtc: '2026-12-09T15:32:00Z', who: id(2) }]; now = { checklist: c, whenUtc: '2026-12-18T19:10:00Z', who: id(1) };
}
fresh();

const nameOf = v => `touchdown-${v.whenUtc.replace(/[-:]/g, '').replace('T', '-').slice(0, 15)}-${tag(v.checklist).slice(1, 9)}.json`, etagOf = v => v.builtIn ? '' : tag(v.checklist);
const versions = () => now && !now.builtIn ? [{ name: nameOf(now), whenUtc: now.whenUtc, who: now.who, current: true }, ...history.map(v => ({ name: nameOf(v), whenUtc: v.whenUtc, who: v.who, current: false }))].slice(0, 50) : [];
const utc = () => new Date().toISOString().slice(0, 19) + 'Z';
function publish(checklist, who) { if (!now.builtIn) history.unshift(now); now = { checklist: { ...checklist, relayUrl: now.checklist.relayUrl, version: now.checklist.version }, whenUtc: utc(), who }; }
// Only a taste of the real checks, to see how the page shows problems.
function wrong(c) {
  const out = []; if (!c?.brand || !Array.isArray(c.items)) return ['The checklist is not complete.'];
  if (!c.brand.title) out.push('brand, title: this is empty.'); if (!c.items.some(i => i.required)) out.push('items: at least one must be required.'); if (c.items.length > 30) out.push('items: 30 at most.');
  const opens = new Set(builtIn().items.flatMap(i => i.fix?.open || []));
  for (const i of c.items) for (const o of i.fix?.open || []) if (!opens.has(o) && !/^https:\/\/\S+$/.test(o)) out.push(`'${i.name}' wants to open something the built-in checklist does not open. Only https links can be added online.`);
  return out;
}
// The rule for links, the same as in the relay. It never says the link itself.
function wrongLink(kind, link) {
  let u; try { u = new URL(link); } catch { return 'The link is not a web address.'; }
  const ends = { slack: ['hooks.slack.com', 'hooks.slack-gov.com'], teams: ['.api.powerplatform.com', '.logic.azure.com', '.logic.azure.us', '.api.gov.powerplatform.microsoft.us', '.api.high.powerplatform.microsoft.us', '.api.appsplatform.us'] }[kind] || [];
  return u.protocol !== 'https:' || u.username || u.password || u.port || u.hash || link.length > 2000 || !ends.some(e => e[0] === '.' ? u.hostname.endsWith(e) : u.hostname === e) || (kind === 'slack' && !/^\/(services|workflows|triggers)\//.test(u.pathname)) ? `This is not a link from ${kind === 'slack' ? 'Slack' : 'Teams'} that Touchdown can post to.` : '';
}
function wrongPlace(p, was) {
  const out = [], list = (v, most) => Array.isArray(v) && v.length <= most && v.every(x => typeof x === 'string' && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(x)); if (!p || typeof p !== 'object') return ['The place is not complete.'];
  for (const k of Object.keys(p)) if (!['id', 'name', 'kind', 'types', 'details', 'hide', ...(p.kind === 'teams' ? ['mention'] : p.kind === 'email' ? ['from', 'to'] : [])].includes(k)) out.push(`'${k}' is not a known setting.`);
  if (!['teams', 'slack', 'email'].includes(p.kind) || (was && was.kind !== p.kind)) out.push('The kind of place cannot be this.'); else if (p.kind === 'email' && !was) out.push('Email is added with Add-TouchdownAlerts.ps1.');
  if (typeof p.name !== 'string' || !p.name.trim() || p.name.length > 60) out.push('The name has to be 1 to 60 characters.');
  if (!Array.isArray(p.types) || !p.types.length || p.types.some(x => ![...KINDS, ...(p.kind === 'email' ? ['daily'] : [])].includes(x))) out.push('Pick at least one alert.');
  if (typeof p.details !== 'boolean' || !Array.isArray(p.hide) || p.hide.some(x => !['applications', 'afterSignIn', 'scripts', 'security', 'policy', 'timing', 'computer'].includes(x))) out.push('What the message shows is not written the right way.');
  if (p.kind === 'teams' && !list(p.mention ?? [], 10)) out.push('The people to alert have to be at most 10 email addresses.');
  if (p.kind === 'email' && (!list(p.to, 20) || !p.to.length)) out.push('Email needs 1 to 20 addresses.'); if (p.kind === 'email' && was && p.from !== was.from) out.push('The mailbox cannot be changed here.');
  return out;
}
const alertsTag = () => alerts ? tag(alerts) : '';
function runs() {
  const ago = m => new Date(Date.now() - m * 60000).toISOString(), names = ['Company Portal', 'OneDrive', 'Microsoft 365 apps', 'Microsoft Teams'];
  const run = (n, device, user, state, done, more) => ({ runId: id(100 + n), device, serial: 'SN' + n, user, osBuild: '26100.1', state, startedUtc: ago(40 + n), lastSeenUtc: ago(state === 'completed' ? 9 : 0), finishedUtc: state === 'completed' ? ago(9) : '', lastSeq: 3, newsSeq: 3, logTotal: 1, about: {}, checks: names.map((name, i) => ({ id: 'i' + i, name, required: true, setup: i > 1, status: i < done ? 'ok' : 'waiting' })), log: [{ seq: 1, timeUtc: ago(30), type: 'info', phase: 'desktop', itemId: '', status: '', detail: 'The window is on screen.' }], ...more });
  const answer = (type, n) => ({ closed: true, decision: { type, timeUtc: ago(9), timesDeclined: type === 'declined' ? 1 : 0, recordId: as === 'admin' ? 'TD-202612-' + String(n).padStart(20, '0') : '' } });
  const no = [{ seq: 1, timeUtc: ago(30), type: 'info', phase: 'desktop', itemId: '', status: '', detail: 'The window is on screen.' }, { seq: 2, timeUtc: ago(9), type: 'declined', phase: 'desktop', itemId: '', status: '', detail: as === 'admin' ? 'I want to ask my manager first.' : '' }];
  return [run(1, 'LT-4F7K2M3', 'jordan.lee@contoso.example', 'active', 2, { site: 'AUS', imagedAt: 'Austin, Texas' }), run(2, 'LT-7BD40R2', 'alex.kim@contoso.example', 'completed', 4, { ...answer('accepted', 2), site: 'Lyon, France', imagedAt: 'Lyon, France' }), run(3, 'LT-9QX1C77', 'casey.moore@contoso.example', 'completed', 4, { ...answer('declined', 3), log: no, logTotal: 2 })];
}

const server = http.createServer(async (q, r) => {
  const url = new URL(q.url, at), path = url.pathname, me = { name: PEOPLE[as], role: as }, can = as === 'admin' || as === 'viewer';
  const send = (code, body, type = 'application/json; charset=utf-8', head = {}) => { r.writeHead(code, { 'Content-Type': type, 'Cache-Control': 'no-store', ...head }); r.end(typeof body === 'string' ? body : JSON.stringify(body)); };
  const plain = (code, text) => send(code, text, 'text/plain; charset=utf-8');
  try {
    if (q.headers.host !== `127.0.0.1:${port}` && q.headers.host !== `localhost:${port}`) return plain(403, 'Only from this computer.');
    if (q.method === 'GET' && (path === '/builder' || path === '/board' || path === '/')) {
      const p = url.searchParams; if (p.has('start')) fresh(p.get('start')); if (['admin', 'viewer', 'nobody', 'out'].includes(p.get('as'))) as = p.get('as'); if (p.has('alerts')) places(p.get('alerts')); if (p.has('next')) next = Number(p.get('next')) || 0;
      if (path === '/' || (path === '/builder' && as === 'viewer')) { r.writeHead(302, { Location: path === '/' ? '/builder' : '/board' }); return r.end(); }
      return send(200, readFileSync(new URL(path === '/board' ? 'LiveView/Page/index.html' : 'LiveView/Builder/index.html', root), 'utf8'), 'text/html; charset=utf-8', path === '/board' ? PAGE : BUILDER);
    }
    if (path === '/.auth/logout') { as = 'out'; return plain(200, 'Signed out. Open /builder?as=admin to come back.'); }
    if (as === 'out') { r.writeHead(302, { Location: 'https://login.contoso.example/' }); return r.end(); }          // what Azure does when the sign-in has ended
    if (!can) return send(403, { message: 'You are not on the list of people who can open this. Ask a Touchdown admin to add you.' });
    if (path === '/api/me') return send(200, me);
    if (path === '/live') return send(200, { serverUtc: new Date().toISOString(), runs: runs(), trouble: {} });
    if (path.startsWith('/record/')) return as === 'admin' ? plain(200, 'A policy record would be here.') : plain(403, 'Only admins can open policy records.');
    if (!path.startsWith('/api/builder')) return plain(404, 'Nothing here.');
    if (as !== 'admin') return send(403, { message: 'Only admins can do this.' });

    if (q.method === 'GET' && path === '/api/builder') return now ? send(200, { checklist: now.checklist, etag: etagOf(now), builtIn: !!now.builtIn, versions: versions(), access, accessEtag: tag(access), me }) : send(404, { message: 'There is no checklist online yet. Run Set-TouchdownChecklist.ps1 once.' });
    if (q.method === 'GET' && path === '/api/builder/version') { const v = [...history, ...(now && !now.builtIn ? [now] : [])].find(x => nameOf(x) === url.searchParams.get('name')); return v ? send(200, { checklist: v.checklist }) : send(404, { message: 'There is no version with this name.' }); }
    if (q.method === 'GET' && path === '/api/builder/alerts') return trouble === 'down' ? send(503, { message: 'Try again later.' }) : send(200, { places: alerts?.places || [], etag: alertsTag(), samples: SAMPLES, ready: trouble !== 'notready', ...(trouble === 'old' && !alerts ? { old: true } : {}) });
    if (q.method !== 'POST') return plain(404, 'Nothing here.');

    if (q.headers['x-touchdown'] !== '1' || !/^application\/json\b/.test(q.headers['content-type'] || '') || ![at, `http://localhost:${port}`].includes(q.headers.origin)) return send(403, { message: 'Not allowed.' });
    let text = ''; for await (const part of q) { text += part; if (text.length > 300 * 1024) return send(403, { message: 'Too big.' }); }
    const body = JSON.parse(text), forced = next; next = 0;
    if (forced === 401) { as = 'out'; r.writeHead(401); return r.end(); }
    if (forced === 403) { as = 'viewer'; return send(403, { message: 'Only admins can do this.' }); }
    if (forced === 503) return send(503, { message: 'Try again later.' });
    if (forced === 429) return send(429, { message: 'Wait a little.' });
    if (forced === 400 && path.startsWith('/api/builder/alerts')) return send(400, { problems: ['The link was not accepted.', 'A <b>made-up</b> problem, to see that it is shown as text.'] });
    if (forced === 400) return send(400, { problems: ["'Google Chrome' wants to open something the built-in checklist does not open. Only https links can be added online.", 'A <b>made-up</b> problem, to see that it is shown as text.'] });
    if (path === '/api/builder/publish') {
      if (forced === 409) { const c = structuredClone(now.checklist); c.brand.support = 'Need help? Call 555-0100.'; c.messages.started = { title: 'Changed by Marcus' }; publish(c, id(2)); }
      if (body.etag !== etagOf(now)) return send(409, { message: 'Someone else published in between.' });
      const p = wrong(body.checklist); if (p.length) return send(400, { problems: p });
      publish(body.checklist, id(1)); return send(200, { etag: tag(now.checklist), versions: versions() });
    }
    if (path === '/api/builder/access') {
      if (forced === 409) { access.people.push({ name: 'Desktop team', id: id(51), kind: 'group', role: 'viewer' }); return send(409, { message: 'Someone else changed this in between.' }); }
      const a = body.access; if (Array.isArray(a?.people) && a.people.length && body.etag !== tag(access)) return send(409, { message: 'Someone else changed this in between.' });
      if (!Array.isArray(a?.people) || !a.people.some(x => x.kind === 'user' && x.role === 'admin')) return send(400, { problems: ['There has to be at least one person who is an admin.'] });
      if (a.people.length > 200 || a.people.some(x => !['admin', 'viewer'].includes(x.role) || !x.name || (x.kind === 'group' && !x.id))) return send(400, { problems: ['One of the people is not written the right way.'] });
      access = { people: a.people.map(x => ({ name: x.name, id: x.id || '', kind: x.kind, role: x.role })) };          // like the real one: no number until the first sign-in
      const mine = a.people.find(x => x.name === PEOPLE.admin); if (mine?.role !== 'admin') as = mine ? 'viewer' : 'nobody';
      return send(200, { access, etag: tag(access) });
    }
    if (path.startsWith('/api/builder/alerts')) {
      const list = alerts?.places || [], done = more => send(200, { places: alerts.places, etag: alertsTag(), ...more });
      if (path === '/api/builder/alerts/test') {
        const since = Date.now() - 3600000; tested = tested.filter(t => t.at > since); if (!list.some(p => p.id === body.id)) return send(404, { message: 'This place is not there any more.' });
        if (tested.length >= 10 || tested.some(t => t.id === body.id && t.at > Date.now() - 60000)) return send(429, { message: 'One test a minute for each place, and 10 an hour in all.' });
        tested.push({ id: body.id, at: Date.now() }); return send(202, {});
      }
      if (forced === 409) alerts = { places: [...list.map(p => p.id === body.place?.id ? { ...p, name: 'Renamed by Marcus', hide: ['timing'] } : p), { id: 'teams-desktop-' + list.length, name: 'Desktop team', kind: 'teams', types: ['failed'], details: true, hide: [], mention: [] }] };
      if (body.etag !== alertsTag()) return send(409, { message: 'Someone else changed this in between.' });
      if (trouble === 'notready' && (body.link || path.endsWith('/remove'))) return send(503, { message: 'There is no place to keep links.' });
      if (path === '/api/builder/alerts/remove') { if (!list.some(p => p.id === body.id)) return send(404, { message: 'This place is not there any more.' }); alerts = { places: list.filter(p => p.id !== body.id) }; if (links.has(body.id)) links.set(body.id, 'removed'); return done(); }
      if (path !== '/api/builder/alerts') return plain(404, 'Nothing here.');
      const p = body.place, was = p?.id ? list.find(x => x.id === p.id) : null; if (p?.id && !was) return send(404, { message: 'This place is not there any more.' });
      const no = wrongPlace(p, was); if (p?.kind !== 'email' && (body.link || !was)) { const w = wrongLink(p?.kind, String(body.link || '')); if (w) no.push(w); } if (!was && list.length >= 20) no.push('20 places at most.'); if (no.length) return send(400, { problems: no });
      let id = was?.id; if (!id) { const first = (p.kind + '-' + p.name.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '')).slice(0, 34).replace(/-+$/, ''); let n = 1; id = first; while (list.some(x => x.id === id)) id = first + '-' + ++n; }
      if (body.link) links.set(id, 'saved'); const made = { ...p, id, name: p.name.trim() }; alerts = { places: was ? list.map(x => x.id === id ? made : x) : [...list, made] }; return done({ id });
    }
    plain(404, 'Nothing here.');
  } catch (e) { if (!r.headersSent) send(400, { problems: ['This could not be read.'] }); else r.end(); }
});
server.listen(port, '127.0.0.1', () => console.log(`Pretend live app: ${at}/builder (process ${process.pid})`));
