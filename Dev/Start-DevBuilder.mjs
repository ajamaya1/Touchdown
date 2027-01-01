// A pretend live app for trying Live, Metrics, the Configurator and digital signage on this PC. Everything is made up and kept in memory.
// Listens on 127.0.0.1 only. It does not check who you are and does not check a checklist the way the real one does.
//
//   node Dev/Start-DevBuilder.mjs [port] [viewer]       then open http://127.0.0.1:8797/cases, a list of everything to try
//
// Pages: /live, /metrics, /builder (Configurator), /wall and /parts (every shared part). The shared styles and script are pasted in the way the server does it.
// Add these to the address of a page, one or more at a time. They stay until something else is picked:
//   ?case=normal    a computer in every status, and everything starts over
//   ?case=one | many | failed | empty     one computer, 40 computers, one that did not finish with its whole log, or none
//   ?case=loading | error                 the answer never comes, or is an error (HTTP 503)
//   ?case=out | viewer | nobody           the sign-in has ended, a viewer, or somebody who is not on the list
//   ?case=first                           no checklist is online yet
//   ?as=admin | viewer | nobody | out     who you are from now on. "out" means the sign-in has ended
//   ?next=400 | 401 | 403 | 409 | 503     what the next POST answers, once. 409 also publishes something from "someone else" first
//   ?start=fresh | builtin | none | new   start over: with a published checklist, only the built-in one, none online yet, or the very first day with the starter checklist
//   ?alerts=some | more | before | empty | old | notready | full | down     the alert places: a few, one with the daily summary from before, none, only from before this page, no vault, 20 of them, or an error
//   ?apps=normal | many | none | slow | permission | busy | reading | down | lost     the apps in Intune: a few of every kind, 190, none, late, not allowed, asked to wait, somebody else still gets the list, no answer, or no answer after the list
// Nothing is ever sent to Teams or Slack. A pasted link is checked, then only the word "saved" is kept.
import http from 'node:http';
import { readFileSync, existsSync } from 'node:fs';
import { appsAnswer } from './sample-apps.mjs';
import { createHash } from 'node:crypto';
import { tvAnswer } from './dev-tvs.mjs';          // /tv and /wall-tvs
import { wallBoard } from './wall-data.mjs';          // /wall?board= calm | few | fifty | many | failing | long | empty

const root = new URL('../', import.meta.url), port = Number(process.argv.find(a => /^\d+$/.test(a))) || 8797;
const at = 'http://127.0.0.1:' + port, id = n => `00000000-0000-4000-8000-${String(n).padStart(12, '0')}`;
const PEOPLE = { admin: 'priya.shah@contoso.example', viewer: 'dana.ortiz@contoso.example', nobody: 'sam.rivera@contoso.example' };
const PAGE = { 'Content-Security-Policy': "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'", 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'same-origin' };          // the same rules as Get-TdPageHeader
const BUILDER = { ...PAGE, 'Content-Security-Policy': PAGE['Content-Security-Policy'] + '; img-src data: blob:' };          // and what the builder gets on top

let intune = 'normal', sites = [], RELEASE = readFileSync(new URL('VERSION', root), 'utf8').trim(), since = Date.now(), which = 'normal', as = process.argv.includes('viewer') ? 'viewer' : 'admin', next = 0, now, history, access, alerts, links, tested, trouble;
const tag = o => '"' + createHash('sha256').update(JSON.stringify(o)).digest('hex').slice(0, 16) + '"';
function builtIn() {
  const c = JSON.parse(readFileSync(new URL('touchdown.json', root), 'utf8'));
  Object.assign(c.brand, { company: 'Contoso', ticketUrl: 'https://help.contoso.example' }); c.accept.linkUrl = 'https://intranet.contoso.example/policy'; c.relayUrl = 'https://relay.contoso.example';
  // Things the page does not show. They have to come back exactly like this.
  c.messages = { failed: { title: '{user} needs help', body: '{device}: {error}' } }; c.startTasks = ['Contoso Printers']; c.intuneNames = { [id(77)]: 'Printer script' };
  return c;
}
const SAMPLES = JSON.parse(readFileSync(new URL('Dev/sample-alerts.json', root), 'utf8')), KINDS = ['started', 'provisioned', 'continued', 'completed', 'overdue', 'failed', 'accepted', 'declined', 'quiet'];          // made by the real Get-TdMessage from a made-up run
function places(kind = 'some') {
  const place = (id, name, kind, types, more) => ({ id, name, kind, types, details: true, hide: [], ...(kind === 'teams' ? { mention: [] } : {}), ...more });
  alerts = { places: [place('teams-it-alerts', 'IT alerts', 'teams', [...KINDS], { mention: ['alex.kim@contoso.example'] }), place('slack-hr', 'HR <b>policy</b>', 'slack', ['accepted', 'declined'], { details: false }), place('email-morning', 'Morning email', 'email', ['overdue', 'failed', 'quiet', 'daily'], { from: 'touchdown@contoso.example', to: ['it@contoso.example', 'helpdesk@contoso.example'], report: { every: 'week', day: 1, hour: 7, format: 'xlsx', leaveOut: ['policy'] } })] };
  if (kind === 'more') alerts.places.push(place('email-manager', 'For the manager', 'email', ['daily'], { from: 'touchdown@contoso.example', to: ['morgan.diaz@contoso.example'], report: { every: 'month', day: 1, hour: 8, format: 'pdf', leaveOut: ['person', 'policy'] } }));
  if (kind === 'before') { delete alerts.places[2].report; alerts.places[2].types = ['daily']; }
  if (kind === 'full') alerts.places = Array.from({ length: 20 }, (_, n) => place('teams-' + (n + 1), 'Channel ' + (n + 1), n % 2 ? 'slack' : 'teams', n % 3 ? KINDS : ['overdue', 'failed']));
  if (kind === 'empty' || kind === 'old') alerts = null;
  links = new Map((alerts?.places || []).filter(p => p.kind !== 'email').map(p => [p.id, 'saved'])); tested = []; trouble = ['old', 'notready', 'down'].includes(kind) ? kind : '';
}
function fresh(kind = 'fresh') {
  places();
  const c = builtIn(); history = []; now = null;
  access = { people: [{ name: PEOPLE.admin, id: id(1), kind: 'user', role: 'admin' }, { name: 'marcus.webb@contoso.example', id: id(2), kind: 'user', role: 'admin' }, { name: PEOPLE.viewer, id: id(3), kind: 'user', role: 'viewer' }, { name: 'Help desk', id: id(50), kind: 'group', role: 'viewer' }] };
  if (kind === 'new') { const s = JSON.parse(readFileSync(new URL('touchdown.starter.json', root), 'utf8')); s.relayUrl = c.relayUrl; now = { checklist: s, builtIn: true, first: true }; places('empty'); return; }
  if (kind === 'none' || kind === 'builtin') { now = { checklist: c, builtIn: true, first: true }; return; }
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
  for (const k of Object.keys(p)) if (!['id', 'name', 'kind', 'types', 'details', 'hide', ...(p.kind === 'teams' ? ['mention'] : p.kind === 'email' ? ['from', 'to', 'report'] : [])].includes(k)) out.push(`'${k}' is not a known setting.`);
  if (!['teams', 'slack', 'email'].includes(p.kind) || (was && was.kind !== p.kind)) out.push('The kind of place cannot be this.'); else if (p.kind === 'email' && !was) { const used = alerts?.places.find(x => x.kind === 'email')?.from; if (used && used !== p.from) out.push(`Touchdown sends from ${used} already, and it can only use one mailbox.`); }
  if (typeof p.name !== 'string' || !p.name.trim() || p.name.length > 60) out.push('The name has to be 1 to 60 characters.');
  if (!Array.isArray(p.types) || !p.types.length || p.types.some(x => ![...KINDS, ...(p.kind === 'email' ? ['daily'] : [])].includes(x))) out.push('Pick at least one alert.');
  if (typeof p.details !== 'boolean' || !Array.isArray(p.hide) || p.hide.some(x => !['applications', 'afterSignIn', 'scripts', 'security', 'policy', 'timing', 'computer'].includes(x))) out.push('What the message shows is not written the right way.');
  if (p.kind === 'teams' && !list(p.mention ?? [], 10)) out.push('The people to alert have to be at most 10 email addresses.');
  if (p.kind === 'email' && (!list(p.to, 20) || !p.to.length)) out.push('Email needs 1 to 20 addresses.'); if (p.kind === 'email' && was && p.from !== was.from) out.push('The mailbox cannot be changed here.');
  return out;
}
const alertsTag = () => alerts ? tag(alerts) : '';

// ---- a page with the shared parts in its two marks, the way New-TdPageAnswer does it. A page that is not converted yet is sent as it is, and the console says so.
const told = new Set(), file = path => readFileSync(new URL(path, root), 'utf8');
function pageText(path) {
  const text = file(path), marks = ['css', 'js'].map(k => text.split(`/*td-shared-${k}*/`).length - 1);
  if (marks[0] === 1 && marks[1] === 1) return text.replace(/\/\*td-(shared|sign)-(css|js)\*\//g, (_, of, k) => file(`LiveView/Shared/${of === 'sign' ? 'sign' : 'td'}.${k}`));
  if (marks[0] || marks[1]) throw new Error(`${path} needs each mark exactly once. It has td-shared-css ${marks[0]} times and td-shared-js ${marks[1]} times.`);
  if (!told.has(path)) { told.add(path); console.log(path + ' does not use the shared parts yet. It is sent as it is.'); }
  return text;
}
const PAGES = { '/live': 'LiveView/Page/index.html', '/metrics': 'LiveView/Metrics/index.html', '/builder': 'LiveView/Builder/index.html', '/wall': 'LiveView/Wall/index.html', '/parts': 'Dev/design/parts.html' };
const CASES = { normal: 'A computer in every status', one: 'One computer', many: '40 computers', failed: 'One that did not finish, with its whole log', empty: 'Nothing yet', loading: 'Loading, for ever', getting: 'The list is still being made, for 25 seconds', stuck: 'The list is never ready', error: 'An error from the server', out: 'Signed out', viewer: 'A viewer', nobody: 'Somebody who is not on the list', first: 'No checklist online yet', new: 'The very first day, with nothing set up' };
function pick(name) {
  if (!Object.hasOwn(CASES, name)) return; since = Date.now();
  as = ['out', 'viewer', 'nobody'].includes(name) ? name : 'admin'; which = ['out', 'viewer', 'nobody', 'first', 'new'].includes(name) ? 'normal' : name; next = 0; fresh(name === 'first' ? 'none' : name === 'new' ? 'new' : 'fresh'); if (name === 'empty') places('empty');
}
const caseList = () => `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Things to try - Touchdown</title><style>/*td-shared-css*/</style></head><body><main class="page"><div class="head"><div><h1>Things to try</h1><p class="soft">Everything here is made up. What you pick stays until you pick something else.</p></div></div><div class="wrapx"><table class="rows"><tbody>${Object.entries(CASES).map(([k, t]) => `<tr><td class="name"><b>${t}</b><small>?case=${k}</small></td>${[['live', 'Live'], ['metrics', 'Metrics'], ['builder', 'Configurator'], ['wall', 'Digital signage']].map(([p, n]) => `<td><a href="${p}?case=${k}">${n}</a></td>`).join('')}</tr>`).join('')}</tbody></table></div><div class="foot"><span>Also: <a href="parts">every shared part</a> and <a href="parts?wall">the parts of digital signage</a></span></div></main></body></html>`.replace('/*td-shared-css*/', () => file('LiveView/Shared/td.css'));
// ---- setups in the shape of /live/data. state is what the computer last said, status is the word for it.
const ago = m => new Date(Date.now() - m * 60000).toISOString().slice(0, 19) + 'Z', APPS = ['Company Portal', 'Microsoft 365 Apps', 'Microsoft Teams', 'Zscaler Client Connector', 'OneDrive', 'Windows Hello'];
const MODELS = [['Dell Inc.', 'Latitude 5450', 'Laptop'], ['LENOVO', 'ThinkPad T14 Gen 5', 'Laptop'], ['HP', 'EliteDesk 800 G9', 'Desktop'], ['HP', 'EliteBook 840 G11', 'Laptop']], SITES = ['Austin', 'Lyon', 'Chicago', ''], WHO = ['jordan.lee', 'alex.kim', 'casey.moore', 'sam.rivera', 'morgan.diaz', 'taylor.nguyen', 'robin.haas'];
const IME = ' (Log: C:\\ProgramData\\Microsoft\\IntuneManagementExtension\\Logs\\AppWorkload.log)';
const LOG = [
  [58, 'setup', 'setup'], [57, 'info', 'setup', 'Computer: Dell Inc. Latitude 5450, 16 GB memory, 512 GB disk.'], [57, 'info', 'setup', 'Windows: 11 Pro 24H2, build 26100.2605.'], [56, 'info', 'setup', 'The computer is joined to Microsoft Entra ID.'], [56, 'info', 'setup', 'Intune Management Extension is running, version 1.101.109.0.'], [55, 'info', 'setup', 'Company Portal is installing.' + IME], [52, 'info', 'setup', 'Company Portal finished installing.' + IME],
  [51, 'info', 'setup', 'Microsoft 365 Apps is downloading: 40% of 2,310 MB at 22 MB/s.' + IME], [44, 'info', 'setup', 'Microsoft 365 Apps finished installing.' + IME], [44, 'info', 'setup', 'Microsoft Teams is installing.' + IME], [43, 'info', 'setup', 'Microsoft Teams finished installing.' + IME], [43, 'info', 'setup', "Script 'Map printers' started." + IME], [43, 'info', 'setup', "Script 'Map printers' finished: Failed." + IME],
  [43, 'info', 'setup', "Health script 'Updates check': found a problem."], [42, 'info', 'setup', 'Health: processor 34%, memory 61% used, 212 GB disk free, network 84.0 Mbps down and 21.5 Mbps up, busiest program msiexec.'], [41, 'info', 'setup', 'Zscaler Client Connector is installing.' + IME],
  [38, 'info', 'setup', 'Zscaler Client Connector FAILED to install. The installer ended with code 1603. (Log: C:\\ProgramData\\Microsoft\\IntuneManagementExtension\\Logs\\AppWorkload.log)'], [36, 'info', 'setup', 'The computer restarted at 10:41. (Log: Event Viewer System, event 12)'], [30, 'started', 'desktop'], [29, 'info', 'desktop', 'The window is on screen.'], [29, 'info', 'desktop', 'Do not disturb is off.'],
  [28, 'info', 'desktop', 'Touchdown opened Company Portal for the person. It is open and loaded.'], [28, 'info', 'desktop', 'Touchdown had a problem with the online checklist. It carries on. The relay gave no answer.'],
  [28, 'info', 'desktop', 'A made-up <b>line</b> with <img src=x onerror=alert(1)>, to see that it is shown as text.'], [25, 'check', 'desktop', '', 'i4', 'ok'], [12, 'check', 'desktop', '', 'i3', 'late'], [5, 'failed', 'desktop', 'Zscaler Client Connector did not install.'],
].map(([m, type, phase, detail = '', itemId = '', status = ''], i) => ({ seq: i + 1, timeUtc: ago(m), type, phase, itemId, status, detail, ...more(ago(m), detail) }));
// What the log itself said, for a few made-up lines. The first lines have nothing of it, like those of an older Touchdown.
function more(at, detail) {
  const got = s => new Date(Date.parse(at) + s * 1000).toISOString(), ime = 'C:\\ProgramData\\Microsoft\\IntuneManagementExtension\\Logs\\AppWorkload.log';
  if (/^Zscaler.*FAILED/.test(detail)) return { gotUtc: got(.4), raw: { log: ime, level: 'Error', text: '<![LOG[[Win32App] Made-up app Zscaler Client Connector, exit code 1603.\r\nlpExitCode 1603 is not in the list of codes that mean success.]LOG]!><time="09:24:20.1234567" date="12-31-2026" component="AppWorkload" context="" type="3" thread="12" file="">' } };
  if (/restarted at/.test(detail)) return { gotUtc: got(312), raw: { log: 'System', provider: 'Microsoft-Windows-Kernel-General', id: 12, level: 'Information', record: 4821, utc: new Date(Date.parse(at) - 1400).toISOString(), text: 'The operating system started at system time 2026-12-31T10:41:07Z.\n\nBoot type: 0x0\nFast startup: off' } };
  if (/<b>line/.test(detail)) return { gotUtc: got(1.2), raw: { log: 'Application', provider: 'Made-up <i>source</i>', id: 0, level: 'Warning', record: 77, text: '<img src=x onerror=alert(1)> is only text. ' + 'C:\\A\\very\\long\\path\\without\\a\\space'.repeat(6) } };
  return /^(The window is|Do not disturb)/.test(detail) ? { gotUtc: got(2.5) } : {};
}
const HOW = {          // what each case looks like: state, stage, percent, apps done, minutes since the last report, and more
  progress: ['setup', 'Apps', 31, 2, 0], desktop: ['active', 'Checklist', 72, 5, 0], policy: ['completed', 'Policy', 81, 6, 1], ready: ['setup', 'Desktop', 56, 4, 95], paused: ['paused', 'Checklist', 72, 5, 120], late: ['overdue', 'Checklist', 68, 3, 1],
  quiet: ['active', 'Checklist', 70, 4, 47], declined: ['completed', 'Policy', 81, 6, 30], failed: ['failed', 'Checklist', 70, 3, 5], red: ['setup', 'Apps', 28, 1, 2], finished: ['completed', 'Finished', 100, 6, 0], replaced: ['active', 'Checklist', 66, 2, 4000],
};
const hows = new Map();
function setup(n, how, more = {}) {
  const [state, stage, stagePercent, got, seen] = HOW[how], [manufacturer, model, deviceType] = MODELS[n % 4], start = more.start ?? 20 + n * 7, status = { desktop: 'progress', policy: 'progress', declined: 'progress', red: 'failed' }[how] || how, over = ['finished', 'failed', 'red'].includes(how), end = Math.max(1, start - 44 - n % 20), last = how === 'finished' ? end : Math.min(seen, start), nobody = state === 'setup';
  const wrong = how === 'failed' ? [{ name: 'Zscaler Client Connector', what: 'failed', why: 'The installer ended with code 1603.' }] : how === 'late' ? [{ name: 'Zscaler Client Connector', what: 'late', why: '', sinceUtc: ago(96) }] : [];
  const doing = { progress: [{ name: 'Microsoft Teams', what: 'installing', sinceUtc: ago(2) }, { name: 'Zscaler Client Connector', what: 'downloading', percent: 40, sinceUtc: ago(1) }], desktop: [{ name: 'Windows Hello', what: 'waiting' }], late: [{ name: 'OneDrive', what: 'waiting' }] }[how] || [];
  const r = { runId: id(1000 + n), deviceId: id(5000 + n), device: (deviceType === 'Desktop' ? 'DT-' : 'LT-') + (400000 + n * 31337).toString(36).toUpperCase() + 'K' + n, serial: 'SN' + (70000 + n * 913), user: nobody ? '' : WHO[n % 7] + '@contoso.example', state, status, stage, stagePercent, startedAt: ago(start), endedAt: over ? ago(last) : '', replacedBy: how === 'replaced' ? id(1000) : '', preProvisioned: how === 'ready',
    startedUtc: ago(start), firstSeenUtc: ago(start), lastSeenUtc: ago(last), finishedUtc: how === 'finished' ? ago(last) : '', lastSeq: 9, newsSeq: 9, osBuild: '26100.2605', fromSetup: true, account: nobody ? '' : 'done', closed: how === 'finished', decision: null,
    checks: APPS.map((name, i) => ({ id: 'i' + i, name, required: i < 4, setup: i < 4, status: i < got || (how === 'failed' && i === 4) ? 'ok' : how === 'late' && i === got ? 'late' : 'waiting' })), about: { manufacturer, model, deviceType, windows: '11 Pro 24H2', build: '26100.2605', groupTag: SITES[n % 4] ? SITES[n % 4] + '-STD' : '', touchdownVersion: '1.1.7', email: nobody ? '' : WHO[n % 7] + '@contoso.example' },
    now: { ...(over || how === 'ready' ? {} : { net: { down: 12 + n * 9 % 90, peak: 190 } }), scripts: how === 'failed' ? { done: 0, total: 1 } : { done: Math.min(2, got), total: 2 }, doing, more: 0, wrong }, ...(SITES[n % 4] ? { site: SITES[n % 4] } : {}), imagedAt: 'Austin, Texas' };
  if (how === 'finished' || how === 'declined') r.decision = { type: how === 'declined' ? 'declined' : 'accepted', timeUtc: ago(last), timesDeclined: how === 'declined' ? 1 : 0, recordId: as === 'admin' ? 'TD-202612-' + String(n).padStart(20, '0') : '' };
  if (how === 'finished' && n % 2) r.problems = true;          // finished with something still wrong
  const made = { ...r, ...more.extra }; hows.set(made.runId, how); return made;
}
// A whole log that fits what the row says, for the computer somebody opens. Each line: how many minutes after the start, then the same as in LOG.
const APPLOG = 'C:\\ProgramData\\Microsoft\\IntuneManagementExtension\\Logs\\AppWorkload.log', EV = (log, n) => ` (Log: Event Viewer ${log}, event ${n})`, SPEED = { 'Company Portal': [1, '48.2'], 'Microsoft 365 Apps': [9, '2,310'], 'Microsoft Teams': [2, '310'], 'Zscaler Client Connector': [3, '96.5'] };
function story(r, how) {
  const lines = [], add = (m, detail, type = 'info', itemId = '', status = '', raw) => lines.push([m, detail, type, itemId, status, raw]), log = text => ({ log: APPLOG, level: 'Information', text }), a = r.about, desk = r.state !== 'setup', all = (Date.now() - Date.parse(r.startedAt)) / 60000;
  add(0, '', 'setup'); add(.2, `Computer: ${a.manufacturer} ${a.model}, 16 GB memory, 512 GB disk.`); add(.3, `Windows: ${a.windows}, build ${a.build}.`); add(.6, 'Setup screen, device setup: started.' + EV('Microsoft-Windows-Shell-Core/Operational', 62407), 'info', '', '', { log: 'Microsoft-Windows-Shell-Core/Operational', provider: 'Microsoft-Windows-Shell-Core', id: 62407, level: 'Information', record: 2210, text: 'CloudExperienceHost Web App Event 2. Name: Made-up event, Value: started.' });
  add(1.5, 'The computer is joined to Microsoft Entra ID.' + EV('Microsoft-Windows-User Device Registration/Admin', 306)); add(2, "Script 'Set time zone' started." + IME); add(2.1, "Script 'Set time zone' finished: Success." + IME); let at = 3;
  for (const c of r.checks.filter(c => c.setup)) {
    const [min, size] = SPEED[c.name] || [2, '20']; if (c.status !== 'ok') break;
    add(at, `${c.name} has downloaded (${size} MB).` + IME); add(at + .1, c.name + ' is installing.' + IME, 'info', '', '', log(`[Win32App] Made-up line: install of ${c.name} begins.`));
    if (c.name === 'Microsoft 365 Apps' && how === 'progress') { add(at + 2, c.name + ' FAILED to install. Another installation was already in progress, code 1618.' + IME, 'info', '', '', { ...log('[Win32App] Made-up line: lpExitCode 1618. Another installation is already in progress.\r\nRetry 1 of 3 is scheduled in 300 seconds.'), level: 'Error' }); add(at + 4, c.name + ' is being tried again (try 2).' + IME); add(at + 4.1, c.name + ' is installing.' + IME); }
    add(at + min, c.name + ' finished installing.' + IME, 'info', '', '', log(`[Win32App] Made-up line: ${c.name} is detected, exit code 0.`)); at += min + .4;
  }
  if (how === 'progress') { add(all - 2, 'Microsoft Teams is installing.' + IME); add(all - 1, 'Zscaler Client Connector is downloading: 40% of 96.5 MB at 12.4 MB/s.' + IME); }
  add(at - 2, "Script 'Map printers' started." + IME); add(at - 1.6, "Script 'Map printers' finished: Success." + IME); add(at - .5, 'Health: processor 34%, memory 61% used, 212 GB disk free, network 84.0 Mbps down and 21.5 Mbps up, busiest program msiexec.');
  if (how === 'late') add(at, 'Zscaler Client Connector is installing.' + IME);
  if (desk) {
    at += 1; add(at, '', 'started'); add(at + .1, 'The window is on screen.'); add(at + 2, '', 'check', 'i4', 'ok'); if (r.checks[5].status === 'ok') add(at + 3, '', 'check', 'i5', 'ok');
    if (r.state === 'completed') { add(at + 3.1, '', 'completed'); const to = t => (Date.parse(t) - Date.parse(r.startedAt)) / 60000; add(at + 4, '', 'policy'); if (r.decision) add(to(r.decision.timeUtc), '', r.decision.type); if (how === 'finished') add(to(r.endedAt) + .01, '', 'done'); }
  }
  const from = Date.parse(r.startedAt), iso = m => new Date(from + m * 60000).toISOString().slice(0, 19) + 'Z', began = lines.find(l => l[2] === 'started'); lines.sort((a, b) => a[0] - b[0]);
  r.log = lines.map(([m, detail, type, itemId, status, raw], i) => ({ seq: i + 1, timeUtc: iso(m), type, phase: began && m >= began[0] ? 'desktop' : 'setup', itemId, status, detail, ...(raw ? { raw, gotUtc: new Date(from + m * 60000 + 1400).toISOString() } : {}) })); r.logTotal = r.lastSeq = r.newsSeq = r.log.length;
}
// When each stage began, read from the log the way the relay keeps it. What the log does not say is left out.
function stageTimes(r) {
  const at = f => (r.log.find(f) || {}).timeUtc, text = re => e => re.test(e.detail), out = { 'Device setup': at(e => e.type === 'setup') || at(text(/device setup: started/)), Apps: at(text(/ is (installing|downloading)/)), Desktop: r.preparedAt || [...r.log].reverse().find(e => / finished installing\./.test(e.detail))?.timeUtc, Checklist: at(e => e.type === 'started'), Policy: at(e => e.type === 'completed') };
  return Object.fromEntries(Object.entries(out).filter(x => x[1] && Date.parse(x[1]) >= Date.parse(r.startedAt)));
}
// Pre-provisioning as Windows itself tells it: waits for Reseal, resealed, worked out by Touchdown, and failed.
const SHELL = ' (Log: Event Viewer Microsoft-Windows-Shell-Core/Operational, event 62407)', RED = 'device setup failed at the apps, 1 of 4 installed, after 7 min 56 s';
const preLog = (start, ...more) => [[start, 'Pre-provisioning started.' + SHELL, 'win:pre:started'], [start - 3, 'Setup screen, device setup: started.' + SHELL], [start - 7, '', '', 'setup'], [start - 8, 'Company Portal is installing.' + IME], [start - 12, 'Company Portal finished installing.' + IME], ...more].filter((l, i, all) => !all.some(x => x[2] === 'win:pre:unread') || !/Shell-Core/.test(l[1]))          // a log that cannot be read says nothing
  .map(([m, detail, itemId = '', type = 'info'], i) => ({ seq: i + 1, timeUtc: ago(m), type, phase: 'setup', itemId, status: '', detail }));
const GREEN = m => [m, 'Windows says pre-provisioning succeeded (green screen).' + SHELL, 'win:pre:done'], preRun = (n, how, start, log, extra) => setup(n, how, { start, extra: { log: preLog(start, ...log), logTotal: preLog(start, ...log).length, lastSeq: preLog(start, ...log).length, now: { doing: [], more: 0, wrong: [] }, ...extra } });
const preRuns = () => [
  preRun(30, 'ready', 62, [[49, 'Microsoft 365 Apps is installing.' + IME], [42, 'Microsoft 365 Apps finished installing.' + IME], [32, 'Microsoft Teams is installing.' + IME], [30, 'Microsoft Teams finished installing.' + IME], [29, 'Zscaler Client Connector is installing.' + IME], [27, 'Zscaler Client Connector finished installing.' + IME], [40, 'The computer went into standby. (Log: Event Viewer System, event 506)'], [33, 'The computer woke up from standby after about 7 minutes. (Log: Event Viewer System, event 507)'], [31, 'The log where Windows writes about this no longer had its oldest events when it was read: installs by Windows Installer. Something can be missing here.'],
    [26, "Autopilot wrote an error (HRESULT 0x80180014). This can also come in a setup that goes well. (Log: Event Viewer, time estimated)"], [21, "All apps on the checklist are installed. Nobody has signed in yet. (Log: Touchdown's own checklist, not Windows)"], GREEN(20), [20, 'Windows measured 41 min 32 s for pre-provisioning.' + SHELL, 'win:pre:took']], { preBy: 'windows', preparedAt: ago(20) }),
  preRun(31, 'ready', 150, [GREEN(108), [104, 'Reseal was pressed.' + SHELL.replace('62407', '62406'), 'win:pre:resealed']], { preBy: 'windows', preparedAt: ago(108), resealedAt: ago(104) }),
  preRun(32, 'ready', 75, [[74, 'The log where Windows writes about pre-provisioning could NOT be read.', 'win:pre:unread'], [34, 'All 4 of 4 apps are installed. Device setup is done.']], { preBy: 'touchdown', preparedAt: ago(34) }),
  preRun(33, 'red', 68, [[5, 'Windows says pre-provisioning FAILED (red screen): ' + RED + '.' + SHELL, 'win:pre:failed']], { preFailed: RED, endedAt: ago(5) })];
function liveRuns(log) {
  const list = which === 'empty' ? [] : which === 'one' ? [setup(1, 'progress')] : which === 'failed' ? [setup(3, 'failed', { start: 60 })]
    : which === 'many' ? Array.from({ length: 40 }, (_, n) => setup(n, ['progress', 'desktop', 'policy', 'progress', 'ready', 'paused', 'desktop', 'progress', 'late', 'finished'][n % 10], { start: 15 + n * 5 }))
      : [...runs(), ...['progress', 'desktop', 'policy', 'ready', 'paused', 'late', 'quiet', 'declined', 'failed', 'finished', 'replaced', 'finished', 'finished'].map((how, i) => setup(i, how, { start: { ready: 140, paused: 190, late: 134, quiet: 90, failed: 60, finished: 300 + i * 200, replaced: 5000 }[how] })), ...preRuns()];
  if (log) for (const r of list) if (r.runId === log) { const how = hows.get(r.runId); if (!r.log) { if (!how || ['failed', 'quiet', 'paused', 'replaced'].includes(how)) { r.log = LOG; r.logTotal = 214; } else story(r, how); } r.stageTimes = stageTimes(r); }
  return list;
}
const trouble2 = () => which === 'failed' ? { history: 0, notify: 2, droppedAlerts: 0, lastReportUtc: ago(5), refused: 3, refusedWhy: 'The certificate was not made by a trusted authority.', caExpiresUtc: ago(-20 * 1440), checkedUtc: ago(5) } : { history: 0, notify: 0, droppedAlerts: 0, lastReportUtc: which === 'empty' ? '' : ago(1), refused: 0, refusedWhy: '', caExpiresUtc: ago(-400 * 1440), checkedUtc: ago(4) };
// ---- the shape of /metrics/data
function metrics(days) {
  const base = { days, today: new Date().toISOString().slice(0, 10), policy: true, replaced: 0, stages: ['Device setup', 'Apps', 'Account setup', 'Desktop', 'Checklist', 'Policy'], sites: [], makers: [], models: [], apps: [], issues: [], setups: [] }; if (which === 'empty') return base;
  const all = which === 'one' || which === 'failed' ? 1 : which === 'many' ? 40 : { 1: 9, 7: 60 }[days] || 140;
  return { ...base, replaced: all > 1 ? 3 : 0, sites: ['Austin', 'Lyon', 'Chicago'], makers: ['Dell', 'Lenovo', 'HP'], models: ['Latitude 5450', 'ThinkPad T14 Gen 5', 'EliteDesk 800 G9', 'EliteBook 840 G11'], apps: APPS, issues: ['Zscaler Client Connector did not install', 'Microsoft 365 Apps took too long', "Script 'Map printers' failed", 'No contact', 'A <b>made-up</b> problem, shown as text'],
    ...(days <= 7 && all > 1 ? { before: { all: 52, finished: 48, minutes: 58, average: 63.4, fine: 44, sites: { 0: { all: 30, finished: 28, minutes: 55, average: 60, fine: 25 }, 1: { all: 22, finished: 20, minutes: 61, average: 66, fine: 19 } } } } : {}),
    setups: Array.from({ length: all }, (_, n) => { const bad = n % 9 === 0; return { day: days === 1 ? 0 : (n * 5) % days, done: which === 'failed' || n % 17 === 16 ? 0 : 1, problems: bad && n % 2 && which !== 'failed' ? 1 : 0, site: n % 7 === 6 ? -1 : n % 3, maker: [0, 1, 2, 2][n % 4], model: n % 4, min: 30 + (n * 37) % 70, down: 20 + (n * 13) % 180, up: 5 + (n * 7) % 40, stages: [8 + n % 6, 18 + n % 25, n % 4 ? null : 6, 4 + n % 3, 5 + n % 4, 2 + n % 9], answer: n % 11 === 1 ? 'd' : n % 13 === 1 ? 'n' : 'a', issues: bad ? [n % 5] : [], apps: APPS.map((_, i) => [i, 1 + (n * (i + 3)) % (i === 1 ? 30 : 8), bad && i === 3 ? 1 : 0]) }; }) };
}
// ---- the names of sites, and the totals of a TV from before the lines for each computer. /wall-data is in wall-data.mjs
let board = 'calm';
function wallTotals() {
  const site = (name, inProgress, needsAttention, finishedToday) => ({ name, inProgress, needsAttention, finishedToday }), names = ['Started', 'Device setup', 'Apps', 'Account setup', 'Desktop', 'Checklist', 'Policy', 'Finished'];
  const sites = which === 'empty' ? [] : which === 'one' ? [site('Other', 1, 0, 0)] : which === 'failed' ? [site('Other', 0, 1, 0)] : [site('Austin', 9, 2, 7), site('Chicago', 6, 0, 4), site('Lyon', 4, 1, 3), ...(which === 'many' ? Array.from({ length: 20 }, (_, i) => site('Site ' + (i + 1), i % 5, i % 7 === 0 ? 1 : 0, i % 4)) : []), site('Other', 1, 0, 1)];
  const sum = k => sites.reduce((a, s) => a + s[k], 0), go = sum('inProgress'), parts = [0, .3, .4, 0, .05, .15, .1, 0].map(p => Math.floor(p * go)); parts[2] += go - parts.reduce((a, b) => a + b, 0);
  return { inProgress: go, needsAttention: sum('needsAttention'), finishedToday: sum('finishedToday'), preProvisioned: sites.length > 1 ? 3 : 0, typicalMinutes: sites.length > 1 ? 47 : null, typicalFrom: sites.length > 1 ? 31 : 0, stages: names.map((name, i) => ({ name, count: parts[i] })), sites };
}
function runs() {
  const names = ['Company Portal', 'OneDrive', 'Microsoft 365 Apps', 'Microsoft Teams'];
  const run = (n, device, user, state, done, more) => ({ runId: id(100 + n), device, serial: 'SN' + n, user, osBuild: '26100.1', state, startedUtc: ago(40 + n), lastSeenUtc: ago(state === 'completed' ? 9 : 0), finishedUtc: state === 'completed' ? ago(9) : '', lastSeq: 3, newsSeq: 3, logTotal: 1, about: {}, deviceId: id(300 + n), firstSeenUtc: ago(40 + n), status: state === 'completed' ? 'finished' : 'progress', stage: state === 'completed' ? 'Finished' : 'Apps', stagePercent: state === 'completed' ? 100 : 40, startedAt: ago(40 + n), endedAt: state === 'completed' ? ago(9) : '', replacedBy: '', decision: null, closed: false, checks: names.map((name, i) => ({ id: 'i' + i, name, required: true, setup: i > 1, status: i < done ? 'ok' : 'waiting' })), log: [{ seq: 1, timeUtc: ago(30), type: 'info', phase: 'desktop', itemId: '', status: '', detail: 'The window is on screen.' }], ...more });
  const answer = (type, n) => ({ closed: true, decision: { type, timeUtc: ago(9), timesDeclined: type === 'declined' ? 1 : 0, recordId: as === 'admin' ? 'TD-202612-' + String(n).padStart(20, '0') : '' } });
  const no = [{ seq: 1, timeUtc: ago(30), type: 'info', phase: 'desktop', itemId: '', status: '', detail: 'The window is on screen.' }, { seq: 2, timeUtc: ago(9), type: 'declined', phase: 'desktop', itemId: '', status: '', detail: as === 'admin' ? 'I want to ask my manager first.' : '' }];
  return [run(1, 'LT-4F7K2M3', 'jordan.lee@contoso.example', 'active', 2, { site: 'AUS', imagedAt: 'Austin, Texas' }), run(2, 'LT-7BD40R2', 'alex.kim@contoso.example', 'completed', 4, { ...answer('accepted', 2), site: 'Lyon, France', imagedAt: 'Lyon, France' }), run(3, 'LT-9QX1C77', 'casey.moore@contoso.example', 'completed', 4, { ...answer('declined', 3), closed: false, status: 'progress', stage: 'Policy', stagePercent: 81, endedAt: '', log: no, logTotal: 2 })];
}

const server = http.createServer(async (q, r) => {
  const url = new URL(q.url, at), path = url.pathname, me = { name: PEOPLE[as], role: as }, can = as === 'admin' || as === 'viewer';
  const send = (code, body, type = 'application/json; charset=utf-8', head = {}) => { r.writeHead(code, { 'Content-Type': type, 'Cache-Control': 'no-store', ...head }); r.end(typeof body === 'string' ? body : JSON.stringify(body)); };
  const plain = (code, text) => send(code, text, 'text/plain; charset=utf-8');
  try {
    if (q.headers.host !== `127.0.0.1:${port}` && q.headers.host !== `localhost:${port}`) return plain(403, 'Only from this computer.');
    if (q.method === 'GET' && path === '/cases') return send(200, caseList(), 'text/html; charset=utf-8', PAGE);
    if (/^\/(live\/data|live\/older|metrics\/data|wall-data|tv-data)$/.test(path) && as !== 'out' && (path !== '/tv-data' || q.headers.cookie) && (which === 'stuck' || (which === 'getting' && Date.now() - since < 25000))) return send(503, { message: 'Could not read this.', waiting: true });
    if (['/wall', '/tv'].includes(path) && url.searchParams.has('board')) board = url.searchParams.get('board');
    if (await tvAnswer(q, url, { send, role: as, totals: wallTotals, board: o => wallBoard(board, o), page: f => send(200, pageText(f), 'text/html; charset=utf-8', PAGE) })) return;
    if (q.method === 'GET' && path === '/settings') { r.writeHead(302, { Location: '/builder' + url.search, 'Cache-Control': 'no-store' }); return r.end(); }
  if (q.method === 'GET' && ['/', '/board', '/live/'].includes(path)) { r.writeHead(302, { Location: '/live' + url.search, 'Cache-Control': 'no-store' }); return r.end(); }          // where the live page was before
    if (path === '/live' && q.headers['sec-fetch-dest'] === 'empty') return send(401, { message: 'This page is from before an update. Refresh it.' });          // a page from before asks here for its data
    if (q.method === 'GET' && Object.hasOwn(PAGES, path)) {
      const p = url.searchParams; if (p.has('case')) pick(p.get('case')); if (p.has('start')) fresh(p.get('start')); if (['admin', 'viewer', 'nobody', 'out'].includes(p.get('as'))) as = p.get('as'); if (p.has('alerts')) places(p.get('alerts')); if (p.has('apps')) intune = p.get('apps'); if (p.has('sites')) sites = p.get('sites') ? p.get('sites').split(',') : []; if (p.has('next')) next = Number(p.get('next')) || 0;
      if (path === '/builder' && as === 'viewer') { r.writeHead(302, { Location: '/live' }); return r.end(); }
      if (as === 'nobody' && path !== '/parts') return plain(403, 'You are not on the list of people who can open this. Ask a Touchdown admin to add you.');
      if (!existsSync(new URL(PAGES[path], root))) return plain(404, 'This page is not in this copy yet: ' + PAGES[path]);
      try { return send(200, pageText(PAGES[path]), 'text/html; charset=utf-8', path === '/builder' ? BUILDER : PAGE); } catch (e) { console.error(e.message); return plain(500, 'This page could not be shown. ' + e.message); }
    }
    if (path === '/.auth/logout') { as = 'out'; return plain(200, 'Signed out. Open /live?as=admin to come back.'); }
    if (as === 'out') { r.writeHead(302, { Location: 'https://login.contoso.example/' }); return r.end(); }          // what Azure does when the sign-in has ended
    if (!can) return send(403, { message: 'You are not on the list of people who can open this. Ask a Touchdown admin to add you.' });
    if (path === '/api/me') return send(200, me);
    if (q.method === 'GET' && which === 'loading') return;          // the answer never comes
    if (q.method === 'GET' && which === 'error') return send(503, { message: 'Try again later.' });
    if (path === '/live/data') return send(200, { serverUtc: utc(), ageMs: 0, version: RELEASE, trouble: trouble2(), runs: liveRuns(url.searchParams.get('log')) });
    if (path === '/live/older') return send(200, { serverUtc: utc(), ageMs: 0, version: RELEASE, trouble: trouble2(), runs: which === 'normal' ? [21, 22, 23].map(n => setup(n, 'finished', { start: 1440 * (n - 10) })) : [] });
    if (path === '/metrics/data' && url.searchParams.get('ready')) return send(200, { ready: true });
    if (path === '/metrics/data') return send(200, { ageMs: url.searchParams.get('new') ? 0 : 20 * 60000, ...metrics([1, 7, 30].includes(+url.searchParams.get('days')) ? +url.searchParams.get('days') : 30) });          // the last numbers first, and newer ones when the page asks again
    if (path === '/wall-data') return send(200, wallBoard(board, { site: url.searchParams.get('site') || '', people: url.searchParams.get('people') === '1' }));
    if (path.startsWith('/record/')) return as === 'admin' ? plain(200, 'A policy record would be here.') : plain(403, 'Only admins can open policy records.');
    if (!path.startsWith('/api/builder')) return plain(404, 'Nothing here.');
    if (as !== 'admin') return send(403, { message: 'Only admins can do this.' });

    if (q.method === 'GET' && path === '/api/builder') return send(200, { checklist: now.checklist, etag: etagOf(now), builtIn: !!now.builtIn, first: !!now.first, canPublish: true, message: '', linkSites: sites, versions: versions(), access, accessEtag: tag(access), me });
    if (q.method === 'GET' && path === '/api/builder/version') { const v = [...history, ...(now && !now.builtIn ? [now] : [])].find(x => nameOf(x) === url.searchParams.get('name')); return v ? send(200, { checklist: v.checklist }) : send(404, { message: 'There is no version with this name.' }); }
    if (q.method === 'GET' && path === '/api/builder/alerts') return trouble === 'down' ? send(503, { message: 'Try again later.' }) : send(200, { places: alerts?.places || [], etag: alertsTag(), samples: SAMPLES, zone: 'America/Chicago', mail: { appId: id(61), objectId: id(62), tenantId: id(63) }, ready: trouble !== 'notready', ...(trouble === 'old' && !alerts ? { old: true } : {}) });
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
    if (path === '/api/builder/apps') return send(200, await appsAnswer(intune, body));
    if (path === '/api/builder/access') {
      if (forced === 409) { access.people.push({ name: 'Desktop team', id: id(51), kind: 'group', role: 'viewer' }); return send(409, { message: 'Someone else changed this in between.' }); }
      const a = body.access; if (Array.isArray(a?.people) && a.people.length && body.etag !== tag(access)) return send(409, { message: 'Someone else changed this in between.' });
      if (!Array.isArray(a?.people) || !a.people.some(x => x.kind === 'user' && x.role === 'admin')) return send(400, { problems: ['There has to be at least one person who is an admin.'] });
      if (a.people.length > 200 || a.people.some(x => !['admin', 'viewer'].includes(x.role) || !x.name || (x.kind === 'group' && !x.id))) return send(400, { problems: ['One of the people is not written the right way.'] });
      access = { people: a.people.map(x => ({ name: x.name, id: x.id || '', kind: x.kind, role: x.role })) };          // like the real one: no number until the first sign-in
      const mine = a.people.find(x => x.name === PEOPLE.admin); if (mine?.role !== 'admin') as = mine ? 'viewer' : 'nobody';
      return send(200, { access, etag: tag(access) });
    }
    // The files are made by the real code: Dev/New-SampleReports.ps1 -To <folder>, and the folder in TD_REPORTS.
    if (path === '/api/builder/report') {
      const f = String(body.report?.format), name = `touchdown-2026-12-21-to-2026-12-27.${f}`, at = process.env.TD_REPORTS && `${process.env.TD_REPORTS}/${name}`; if (!['csv', 'xlsx', 'pdf', 'html'].includes(f)) return send(400, { problems: ['The report can be CSV, Excel, PDF or HTML.'] });
      return send(200, { name, type: 'application/octet-stream', computers: 12, data: (at && existsSync(at) ? readFileSync(at) : Buffer.from('made up')).toString('base64') });
    }
    if (path.startsWith('/api/builder/alerts')) {
      const list = alerts?.places || [], done = more => send(200, { places: alerts.places, etag: alertsTag(), ...more });
      if (path === '/api/builder/alerts/test') {
        const since = Date.now() - 3600000; tested = tested.filter(t => t.at > since); if (!list.some(p => p.id === body.id)) return send(404, { message: 'This place is not there any more.' });
        if (tested.length >= 10 || tested.some(t => t.id === body.id + (body.about || '') && t.at > Date.now() - 60000)) return send(429, { message: 'One test a minute for each place, and 10 an hour in all.' });
        tested.push({ id: body.id + (body.about || ''), at: Date.now() }); return send(202, {});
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
server.listen(port, '127.0.0.1', () => console.log(`Pretend live app: ${at}/cases (process ${process.pid})`));
