// The made-up TVs for Start-DevBuilder.mjs: /tv, /tv-code, /tv-data, and for an admin /wall-tvs. Kept in memory.
// /wall-tvs?tvs=none | some | off     start over without TVs, with two TVs and a code that waits, or switched off with those TVs still on the list
// The code 1234 5678 always works, so the page of a TV can be tried without making one.
import { randomBytes, randomInt } from 'node:crypto';
const utc = (min = 0) => new Date(Date.now() + min * 60000).toISOString().slice(0, 19) + 'Z', id = () => randomBytes(16).toString('hex'), ME = 'sam.rivera@contoso.example';
let tvs = [], codes = [], off = false, tries = 0;
function start(how) {
  off = how === 'off'; tries = 0; tvs = []; codes = []; if (how === 'none') return;
  tvs = [{ id: id(), name: 'Front desk', site: '', names: true, addedBy: ME, addedUtc: utc(-60 * 24 * 12), seenUtc: utc(-4), token: '' }, { id: id(), name: 'IT room', site: 'Austin', addedBy: ME, addedUtc: utc(-60 * 24 * 3), seenUtc: utc(-60 * 30), token: '' }];
  codes = [{ id: id(), name: 'Warehouse', site: 'Lyon', addedBy: ME, madeUtc: utc(-50), untilUtc: utc(60 * 23), code: '12345678' }];
}
start('some');
const view = () => ({ tvs: tvs.map(({ token, ...x }) => ({ ...x, endsUtc: new Date(Date.parse(x.addedUtc) + 365 * 864e5).toISOString().slice(0, 19) + 'Z' })), codes: codes.map(({ code, ...x }) => x) });
// True when this was a request for it. send and page come from the pretend server, role is who is signed in, totals gives what /wall-data answers.
export async function tvAnswer(q, url, { send, page, role, totals }) {
  const path = url.pathname, body = async () => { let t = ''; for await (const c of q) t += c; return JSON.parse(t || '{}'); };
  if (path === '/wall-tvs' && url.searchParams.has('tvs')) start(url.searchParams.get('tvs'));
  if (['/tv', '/tv-code', '/tv-data'].includes(path)) {
    if (off) return path === '/tv' ? send(404, 'TVs are switched off for this Touchdown.', 'text/plain; charset=utf-8') : send(404, { message: 'Off.' }), true;
    if (path === '/tv') return page('LiveView/Wall/index.html'), true;
    if (path === '/tv-code' && q.method === 'POST') {
      const { code } = await body(), hit = codes.find(c => c.code === code) || (code === '12345678' ? { id: id(), name: 'Pretend TV', site: '', addedBy: ME } : null);
      if (!hit) return send(++tries > 5 ? 429 : 403, { message: 'That code does not work.' }), true;
      const token = randomBytes(32).toString('hex'); codes = codes.filter(c => c !== hit); tvs.push({ id: hit.id, name: hit.name, site: hit.site, names: !!hit.names, addedBy: hit.addedBy, addedUtc: utc(), seenUtc: utc(), token });
      return send(200, { ok: true }, undefined, { 'Set-Cookie': `td-tv=${token}; Max-Age=7776000; Path=/; HttpOnly; SameSite=Strict` }), true;
    }
    const token = (/(?:^|;\s*)td-tv=([0-9a-f]{64})/.exec(q.headers.cookie || '') || [])[1], tv = token && tvs.find(t => t.token === token); if (!tv) return send(401, { message: 'This TV is not added.' }), true;
    tv.seenUtc = utc(); const all = totals(); if (!tv.site) return send(200, tv.names ? all : { ...all, sites: [] }), true;
    const s = all.sites.find(x => x.name === tv.site), n = k => s ? s[k] : 0; return send(200, { inProgress: n('inProgress'), needsAttention: n('needsAttention'), finishedToday: n('finishedToday'), preProvisioned: 0, typicalMinutes: null, typicalFrom: 0, stages: [], sites: s ? [s] : [], site: tv.site }), true;
  }
  if (path === '/wall-tvs') { if (role === 'admin') page('LiveView/WallTvs/index.html'); else send(302, '', 'text/plain', { Location: '/live' }); return true; }
  if (!path.startsWith('/api/wall-tvs') || role === 'out') return false;
  if (role !== 'admin') return send(403, { message: 'Only an admin can do this.' }), true;
  if (path === '/api/wall-tvs') return send(200, { ...view(), off, sites: totals().sites.map(s => s.name).filter(n => n !== 'Other'), fullUntilUtc: tries > 5 ? utc(30) : '' }), true;
  const b = await body();
  if (path.endsWith('/add')) {
    if (off) return send(404, { message: 'Off.' }), true;
    if ([...tvs, ...codes].some(x => x.name.toLowerCase() === String(b.name).toLowerCase())) return send(400, { message: 'There is a TV or a code with this name already. Remove it first if that TV never started, or choose another name.' }), true;
    const code = String(randomInt(1e8)).padStart(8, '0'); codes.push({ id: id(), name: b.name, site: b.site || '', names: !!b.names, addedBy: ME, madeUtc: utc(), untilUtc: utc(60 * (b.hours || 24)), code }); return send(200, { code, name: b.name, untilUtc: utc(60 * (b.hours || 24)), ...view() }), true;
  }
  tvs = tvs.filter(x => x.id !== b.id); codes = codes.filter(x => x.id !== b.id); send(200, view()); return true;
}