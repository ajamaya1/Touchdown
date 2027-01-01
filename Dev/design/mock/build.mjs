// Builds the mock-ups the design was agreed on, as pages that stand alone, in Dev/design/out. They use the real LiveView/Shared/td.css. All data is made up.
//   node Dev/design/mock/all.mjs      (build.mjs builds only the live page)
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
export const here = new URL('../out/', import.meta.url); mkdirSync(here, { recursive: true });
const css = readFileSync(new URL('../../../LiveView/Shared/td.css', import.meta.url), 'utf8');
const esc = s => String(s ?? '').replace(/[&<>"]/g, c => '&#' + c.charCodeAt(0) + ';');

// ---- icons: drawn for Touchdown, 16 by 16, lines only, the color of the text around them
const P = {
  laptop: '<rect x="3" y="3.5" width="10" height="7" rx="1"/><path d="M1.5 12.5h13"/>',
  desktop: '<rect x="2" y="2.5" width="12" height="8" rx="1"/><path d="M6 13.5h4M8 10.5v3"/>',
  go: '<path d="M8 2.5a5.5 5.5 0 1 1-5.5 5.5"/><path d="M8 5v3l2 1.5"/>',
  ok: '<circle cx="8" cy="8" r="5.5"/><path d="M5.5 8.2l1.7 1.7 3.3-3.6"/>',
  warn: '<path d="M8 2.5l6 10.5H2z"/><path d="M8 6.5v3M8 11.2v.1"/>',
  bad: '<circle cx="8" cy="8" r="5.5"/><path d="M6 6l4 4M10 6l-4 4"/>',
  late: '<circle cx="8" cy="8" r="5.5"/><path d="M8 5v3.2l2.2 1.3"/>',
  pause: '<circle cx="8" cy="8" r="5.5"/><path d="M6.7 6v4M9.3 6v4"/>',
  quiet: '<path d="M2.5 13.5l11-11"/><path d="M4 10.5a5.5 5.5 0 0 1 1.5-1.2M8 8.3a5.6 5.6 0 0 1 4 2.2M2 8a8.5 8.5 0 0 1 3.2-2M8.5 5.2A8.6 8.6 0 0 1 14 8M8 13v.1"/>',
  no: '<circle cx="8" cy="8" r="5.5"/><path d="M5.5 8h5"/>',
  swap: '<path d="M3 6h9l-2-2M13 10H4l2 2"/>',
  search: '<circle cx="7" cy="7" r="4"/><path d="M10 10l3.5 3.5"/>',
  down: '<path d="M8 2.5v8M5 7.5l3 3 3-3M3 13.5h10"/>',
  chev: '<path d="M4 6l4 4 4-4"/>', up: '<path d="M4 10l4-4 4 4"/>',
  cards: '<rect x="2.5" y="2.5" width="4.5" height="4.5" rx="1"/><rect x="9" y="2.5" width="4.5" height="4.5" rx="1"/><rect x="2.5" y="9" width="4.5" height="4.5" rx="1"/><rect x="9" y="9" width="4.5" height="4.5" rx="1"/>',
  list: '<path d="M2.5 4h11M2.5 8h11M2.5 12h11"/>',
  info: '<circle cx="8" cy="8" r="5.5"/><path d="M8 7.5v3.2M8 5.2v.1"/>',
  bell: '<path d="M4 11V7.5a4 4 0 0 1 8 0V11l1 1.5H3zM6.8 14h2.4"/>',
  mark: '<rect x="2" y="2" width="12" height="12" rx="3.5"/><path d="M5 7.5l3 3 3-5"/>',
};
export const icon = (n, cls = '') => `<svg class="i ${cls}" viewBox="0 0 16 16" aria-hidden="true">${P[n]}</svg>`;

// ---- the statuses: one word, one icon, one color, everywhere
export const STATUS = {
  go: ['In progress', 'go', 's-go'], paused: ['Window closed', 'pause', 's-idle'], quiet: ['Gone quiet', 'quiet', 's-warn'], late: ['Taking too long', 'late', 's-warn'],
  failed: ['Not finished', 'bad', 's-bad'], declined: ['Policy declined', 'no', 's-warn'], done: ['Finished', 'ok', 's-ok'], replaced: ['Replaced', 'swap', 's-idle'],
};
const pill = k => { const [w, i, c] = STATUS[k]; return `<span class="pill ${c}">${icon(i)}${w}</span>`; };

export function page(title, here, body, extra = '') {
  const nav = [['Live', 'live.html'], ['Metrics', '#'], ['Settings', 'settings.html'], ['Digital signage', '#']];
  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${title} - Touchdown</title>
<style>
${css}${extra}</style>
</head>
<body>
<header class="top"><div>
  <a class="mark" href="live.html">${icon('mark')}Touchdown</a>
  <nav aria-label="Pages">${nav.map(([n, h]) => `<a href="${h}"${n === here ? ' aria-current="page"' : ''}>${n}</a>`).join('')}</nav>
  <div class="who"><span>priya.shah@contoso.example</span><a href="#">Sign out</a></div>
</div></header>
${body}
</body>
</html>
`;
}

// ---- made-up computers
const apps = (...a) => a.map(([name, tag, cls, why]) => ({ name, tag, cls, why }));
const PCS = [
  { k: 'go', name: 'LT-4F7K2M3', model: 'Dell Latitude 5450', type: 'laptop', pct: 62, stage: 'Apps', got: 5, of: 8, net: [84, 190], site: 'Austin', who: 'jordan.lee', time: '38 min', scripts: '3 of 4', began: '10:17 AM', tab: 'now',
    now: apps(['Microsoft 365 apps', 'Installing'], ['Zscaler Client Connector', 'Downloading 40%'], ['Adobe Acrobat Reader', 'Waiting']), more: '+2 more waiting' },
  { k: 'go', name: 'LT-7BD40R2', model: 'Lenovo ThinkPad T14 Gen 5', type: 'laptop', pct: 88, stage: 'Policy', got: 8, of: 8, net: [3, 212], site: 'Lyon', who: 'alex.kim', time: '51 min', scripts: '4 of 4', began: '10:04 AM', tab: 'now',
    now: apps(['Computer use policy', 'Waiting for an answer']) },
  { k: 'go', name: 'DT-2C81XQ9', model: 'HP EliteDesk 800 G9', type: 'desktop', pct: 24, stage: 'Device setup', got: 1, of: 8, net: [46, 61], site: 'Chicago', who: 'Nobody signed in yet', time: '9 min', scripts: '1 of 4', began: '10:46 AM', tab: 'now',
    now: apps(['Company Portal', 'Installing'], ['Microsoft Teams', 'Waiting']), more: '+5 more waiting' },
  { k: 'go', name: 'LT-6PW08NB', model: 'Dell Latitude 7450', type: 'laptop', pct: 71, stage: 'Checklist', got: 8, of: 8, net: [18, 96], site: 'Austin', who: 'devon.clark', time: '44 min', scripts: '4 of 4', began: '10:11 AM', tab: 'now',
    now: apps(['OneDrive', 'Waiting for sign-in'], ['Windows Hello', 'Waiting']) },
  { k: 'late', name: 'LT-9QX1C77', model: 'Dell Latitude 7450', type: 'laptop', pct: 55, stage: 'Apps', got: 6, of: 8, net: [12, 140], site: 'Austin', who: 'casey.moore', time: '2 h 14 min', scripts: '4 of 4', began: '8:41 AM', tab: 'help',
    now: apps(['Microsoft 365 apps', 'Taking too long', 's-warn', 'Still installing after 96 min.'], ['OneDrive', 'Waiting']) },
  { k: 'failed', name: 'LT-3M55ZP0', model: 'Lenovo ThinkPad X1 Carbon', type: 'laptop', pct: 70, stage: 'Apps', got: 7, of: 8, site: 'Lyon', who: 'sam.rivera', time: '1 h 32 min', scripts: '3 of 4', began: '9:23 AM', tab: 'help',
    now: apps(['Zscaler Client Connector', 'Failed', 's-bad', 'The installer ended with code 1603.'], ['Script "Map printers"', 'Failed', 's-bad', 'Ended with code 1.']) },
  { k: 'quiet', name: 'LT-5H20WD4', model: 'Dell Latitude 5450', type: 'laptop', site: 'Chicago', who: 'morgan.diaz', line: 'Last heard from 47 min ago', tab: 'help' },
  { k: 'declined', name: 'LT-2JV77QX', model: 'HP EliteBook 840 G11', type: 'laptop', site: 'Lyon', who: 'robin.haas', line: 'Policy declined at 9:52 AM', tab: 'help' },
  { k: 'paused', name: 'LT-8RN63TA', model: 'HP EliteBook 840 G11', type: 'laptop', site: 'Austin', who: 'taylor.nguyen', line: 'Closed 2 h ago', tab: 'now' },
];
const cls = k => STATUS[k][2];
// In progress says nothing on a card that is under In progress, so the pill names the stage there. The state words stay where they tell something.
const state = p => p.k === 'go' ? `<span class="pill s-go">${icon('go')}${p.stage}</span>` : pill(p.k);
function card(p, open) {
  const head = sub => `<div class="pc-head">${icon(p.type, 'lg')}<div><div class="pc-name"><i class="dot ${cls(p.k)}"></i><span>${p.name}</span></div><div class="pc-sub">${sub}</div></div>${state(p)}</div>`;
  if (p.line) return `<li class="pc">${head([p.who, p.site, p.line].join(' · '))}</li>`;
  const c = p.k === 'failed' ? 's-bad' : p.k === 'late' ? 's-warn' : '';
  const meter = (label, val, pct, c2, wide, tip) => `<div class="meter${wide ? ' wide' : ''}"${tip ? ` title="${tip}"` : ''}><div><span>${label}</span><b>${val}</b></div><div class="bar ${c2}" role="progressbar" aria-label="${label}" aria-valuemin="0" aria-valuemax="100" aria-valuenow="${Math.round(pct)}" aria-valuetext="${val}"><i style="width:${pct}%"></i></div></div>`;
  const body = `<div class="meters">${meter('Setup', p.pct + '%', p.pct, c)}${meter('Apps', p.got + ' of ' + p.of, 100 * p.got / p.of, p.got === p.of ? 's-ok' : c)}${p.net ? meter('Network in use', p.net[0] + ' Mbps now · peak ' + p.net[1], 100 * p.net[0] / p.net[1], 's-info', true, 'What setup is using right now, and the most it has used. This is not a speed test.') : ''}</div>
<div class="facts"><span>${p.site}</span><span>${p.who}</span><span>Scripts ${p.scripts}</span><span class="end" title="Started ${p.began}">${p.time}</span></div>
<ul class="now" aria-label="${p.tab === 'help' ? 'What went wrong' : 'Happening now'}">${p.now.map(a => `<li class="${a.cls || ''}">${a.cls ? icon(a.cls === 's-bad' ? 'bad' : 'late') : '<i class="dot"></i>'}<span>${esc(a.name)}</span><span class="tag ${a.cls || ''}">${a.tag}</span>${a.why ? `<span class="why">${a.why}</span>` : ''}</li>`).join('')}${p.more ? `<li><span></span><button class="more" type="button">${p.more}</button></li>` : ''}</ul>`;
  return `<li class="pc${open ? ' open' : ''}">${head(p.model)}${body}${open ? detail(p) : `<div class="facts" style="margin-top:12px"><button class="more" type="button" aria-expanded="false">Open live log</button></div>`}</li>`;
}
const st = (k, text) => `<span class="st ${k === 'ok' ? 's-ok' : k === 'bad' ? 's-bad' : k === 'late' ? 's-warn' : k === 'go' ? 's-go' : ''}">${k ? icon(k) : ''}${text}</span>`;
function detail(p) {
  const steps = [['Started', 'done', 'Done'], ['Device setup', 'done', 'Done'], ['Apps', 'stop', '7 of 8, one failed'], ['Desktop', 'done', 'Done'], ['Checklist', 'on', '5 of 6'], ['Policy', '', ''], ['Finished', '', '']];
  const log = [['11:02:14 AM', 'App', st('bad', 'Zscaler Client Connector failed to install. The installer ended with code 1603.'), 'C:\\ProgramData\\Microsoft\\IntuneManagementExtension\\Logs\\AppWorkload.log'], ['11:01:52 AM', 'Script', st('bad', 'Script "Map printers" ended with code 1.')], ['10:58:07 AM', 'Person', 'OneDrive is signed in and syncing.'], ['10:51:30 AM', 'App', st('ok', 'Microsoft 365 apps finished installing.')], ['10:44:19 AM', 'Person', 'Signed in, checklist started.']];
  const log2 = [['10:41:03 AM', 'Windows', 'The computer restarted.'], ['10:33:48 AM', 'App', st('ok', 'Company Portal finished installing.')], ['9:23:10 AM', 'Setup', 'Device setup started.']];
  const line = ([t, a, x, src]) => `<li><time>${t}</time><em>${a}</em><span>${x}${src ? `<span class="src">${esc(src)}</span>` : ''}</span></li>`;
  return `<ol class="steps" style="--n:${steps.length}" aria-label="Stages">${steps.map(([n, c, t]) => `<li class="${c}"><b>${n}</b>${t || '&nbsp;'}</li>`).join('')}</ol>
<div class="detail">
  <div><h3 style="margin-bottom:12px">Computer</h3><dl class="kv">${[['Person', 'sam.rivera@contoso.example'], ['Serial number', '3M55ZP0'], ['Windows', '11 Pro 24H2, build 26100.2605'], ['Memory', '16 GB'], ['Group tag', 'LYN-STD'], ['Imaged at (approximate)', 'Lyon, France'], ['Disk free', '212 GB'], ['Restarts', '1'], ['Touchdown version', '1.1.7']].map(([k, v]) => `<div><dt>${k}</dt><dd>${v}</dd></div>`).join('')}</dl></div>
  <div><h3 style="margin-bottom:8px">Apps and scripts</h3><table class="tbl"><thead><tr><th scope="col">Name</th><th scope="col">Status</th><th scope="col" class="r">Time</th></tr></thead><tbody>
  ${[['Company Portal', 'Version 11.2.1002, 48 MB', st('ok', 'Installed'), '2 min 10 s'], ['Microsoft 365 apps', '2,310 MB', st('ok', 'Installed'), '18 min'], ['Zscaler Client Connector', '', st('bad', 'Failed, code 1603'), '4 min 2 s'], ['Script "Map printers"', '', st('bad', 'Failed, code 1'), '12 s'], ['Script "Set time zone"', '', st('ok', 'Done'), '3 s']].map(r => `<tr><td>${esc(r[0])}${r[1] ? `<div class="faint" style="font-size:12px">${r[1]}</div>` : ''}</td><td>${r[2]}</td><td class="r">${r[3]}</td></tr>`).join('')}</tbody></table>
  <button class="more" type="button" style="margin-top:8px">Show all 12</button></div>
</div>
<div class="sec"><h3>Live log <span class="soft" style="font-weight:400">· newest first</span></h3><div class="pickers"><div class="seg" role="group" aria-label="Which lines to show"><button type="button" aria-pressed="true">Everything</button><button type="button" aria-pressed="false">Key steps</button><button type="button" aria-pressed="false">Problems</button></div><button class="btn" type="button">${icon('down')}Export log</button><button class="btn text" type="button" aria-expanded="true">${icon('up')}Close</button></div></div>
<ul class="log" tabindex="0" aria-label="Live log, newest first"><li class="part">At the desktop<span>5 of 6 done</span></li>${log.map(line).join('')}<li class="part">Device setup<span>${st('ok', 'Finished')}</span></li>${log2.map(line).join('')}</ul>
<p class="faint" style="font-size:12px;margin-top:8px">Showing 8 of 214 lines. Export the log to see all of them.</p>`;
}
// The three counters are the tabs. Typical duration is a plain box.
const counts = (tab, n = [5, 4, 31]) => `<div class="counts"><div class="tablist" role="tablist" aria-label="Which computers to show">
  ${[['now', 'In progress', 'go', 's-go', 'right now'], ['help', 'Needs attention', 'warn', 's-warn', 'right now'], ['done', 'Finished', 'ok', 's-ok', 'last 7 days']].map(([k, name, ic, c, when], i) => `<button type="button" role="tab" class="count" aria-selected="${k === tab}" tabindex="${k === tab ? 0 : -1}"><span class="${n[i] || k !== 'help' ? c : ''}">${icon(ic)}${name}</span><b>${n[i]}</b><small>${when}</small></button>`).join('')}</div>
  <div class="count"><span>${icon('late')}Typical duration</span><b>47 min</b><small>last 7 days</small></div>
</div>`;
const tools = (title, view) => `<div class="tools"><h2>${title}</h2>
  <div class="pickers"><select class="field" aria-label="Site"><option>All sites</option><option>Austin</option><option>Chicago</option><option>Lyon</option></select>
  <label class="search">${icon('search')}<input class="field" type="search" placeholder="Find a person, computer or serial number" aria-label="Find a person, computer or serial number"></label>
  <div class="seg" role="group" aria-label="View"><a href="live.html" ${view === 'cards' ? 'aria-current="true"' : ''}>${icon('cards')}Cards</a><a href="live-list.html" ${view === 'list' ? 'aria-current="true"' : ''}>${icon('list')}List</a></div></div>
</div>`;
const headLive = total => `<div class="head"><div><h1>Live</h1><p class="soft">${total} computers · Austin · Chicago · Lyon</p></div><div class="pickers"><label class="soft" for="days">Show the</label><select class="field" id="days"><option>last 24 hours</option><option selected>last 7 days</option><option>last 30 days</option></select></div></div>`;
const foot = `<div class="foot"><span>Updated 10:55 AM · instant updates are on</span><div><button class="btn text" type="button">Export list</button><button class="btn text" type="button">Copy link</button><a class="btn text" href="#">Digital signage</a></div></div>`;
const wrap = (tab, body, n, total = 40) => `<main class="page">${headLive(total)}${counts(tab, n)}${body}${foot}</main>`;

const inTab = t => PCS.filter(p => p.tab === t);
writeFileSync(new URL('live.html', here), page('Live', 'Live', wrap('now', tools('In progress', 'cards') + `<ul class="cards">${inTab('now').map(p => card(p)).join('')}</ul>`)));
writeFileSync(new URL('live-attention.html', here), page('Live', 'Live', wrap('help', tools('Needs attention', 'cards') + `<div class="note s-warn" role="status">${icon('warn')}<div><b>2 alerts could not be sent</b>They are kept for 7 days. Tell whoever looks after the relay. Checked 10:50 AM.</div></div><ul class="cards">${inTab('help').map(p => card(p, p.k === 'failed')).join('')}</ul>`)));
writeFileSync(new URL('live-empty.html', here), page('Live', 'Live', wrap('help', tools('Needs attention', 'cards') + `<div class="empty">${icon('ok')}<b>Nothing needs attention</b>Computers that are taking too long, gone quiet or not finished show up here.</div>`, [5, 0, 31], 36)));
// Only what belongs under In progress: computers that are moving, and paused ones.
const calm = [PCS[0], PCS[1], PCS[2], PCS[3], PCS[0], PCS[2], PCS[8]], many = Array.from({ length: 40 }, (_, i) => { const base = calm[i % 7]; return { ...base, pct: base.pct ? Math.min(96, base.pct + (i * 7) % 11) : 0, name: base.name.slice(0, 3) + (1000 + i * 137).toString(36).toUpperCase().padStart(4, '0') + 'K' + i % 9 }; });
const row = p => `<tr><td class="state">${state(p)}</td><td class="name"><b>${p.name}</b><small>${p.model}</small></td><td class="hide">${p.who}</td><td class="hide">${p.site}</td><td class="grow">${p.pct ? `<span class="bar" role="progressbar" aria-label="Setup" aria-valuemin="0" aria-valuemax="100" aria-valuenow="${p.pct}"><i style="width:${p.pct}%"></i></span><span class="num">${p.pct}%</span>` : `<span class="soft">${p.line}</span>`}</td><td class="hide num">${p.of ? p.got + ' of ' + p.of : ''}</td><td class="hide num">${p.time || '3 h 12 min'}</td><td class="hide num">${p.began || '7:43 AM'}</td><td class="hide"><button class="btn text" type="button" aria-expanded="false" aria-label="Open ${p.name}">${icon('chev')}</button></td></tr>`;
writeFileSync(new URL('live-list.html', here), page('Live', 'Live', wrap('now', tools('In progress', 'list') + `<div class="wrapx"><table class="rows"><thead><tr>${['Stage', 'Computer', 'Person', 'Site', 'Setup', 'Apps', 'Time', 'Started', ''].map(h => `<th scope="col">${h || '<span hidden>Open</span>'}</th>`).join('')}</tr></thead><tbody>${many.map(row).join('')}</tbody></table></div>`, [40, 4, 31], 75)));
console.log('live pages built');
