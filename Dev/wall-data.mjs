// Made-up computers for digital signage of Start-DevBuilder.mjs, in the shape Get-TdWallBoard sends: counters, the facts of the sentence, and a line for each computer.
const LONG = 7 * 864e5, CH = 'BCDFGHJKLMNPQRSTVWXZ23456789', tag = (n, k) => Array.from({ length: k }, (_, i) => CH[Math.floor(Math.abs(Math.sin(n * 12.9898 + i * 78.233)) * 43758.5453) % CH.length]).join('');
const ALL = {
  empty: () => [],
  many: () => [...ALL.failing(), ...prog(60, ['Warehouse', 'Austin', 'Lyon']), ...prep(70, ['Warehouse']), ...fin(341, ['Austin', 'Lyon', 'Chicago', 'Warehouse'])],
  long: () => ALL.fifty().map(r => ({ ...r, name: 'CONTOSO-' + r.name.slice(-7) })),
  few: () => [...prog(2, ['Austin'], [['Apps', 62, 24], ['Device setup', 18, 6]]), ...prep(1, ['Austin'])],
  calm: () => [...prog(5, ['Austin', 'Lyon', 'Austin', 'Lyon', 'Austin'], [['Apps', 41, 18], ['Checklist', 78, 34], ['Device setup', 19, 6], ['Policy', 81, 52], ['Finished', 94, 47]]), { ...prog(1, ['Austin'], [['Checklist', 70, 61]])[0], name: 'DT-5Q8RZ2K', status: 'paused' }, ...prep(2, ['Austin']), ...fin(6, ['Austin', 'Lyon'])],
  fifty: () => [bad('late', 'Apps', 44, 96, 20, 'Warehouse', 901), bad('failed', 'Apps', 31, 52, 9, 'Warehouse', 902), ...prog(50, ['Warehouse', 'Warehouse', 'Warehouse', 'Warehouse', 'Warehouse', 'Austin', 'Warehouse', 'Warehouse', 'Lyon', 'Warehouse']), ...prep(8, ['Warehouse']), ...fin(14, ['Austin', 'Lyon', 'Chicago'])],
  failing: () => [...Array.from({ length: 6 }, (_, i) => bad('failed', i % 3 ? 'Device setup' : 'Apps', i % 3 ? 22 : 38, 31 + i * 5, 8 + i * 17, i === 3 ? 'Lyon' : 'Austin', 700 + i, true)), bad('quiet', 'Account setup', 58, 140, 50, 'Chicago', 720), ...prog(7, ['Austin', 'Lyon', 'Austin', 'Chicago']), ...prep(3, ['Austin', 'Lyon']), ...fin(12, ['Austin', 'Lyon', 'Chicago'])],
};
const PEOPLE = ['jordan.lee', 'alex.kim', 'casey.moore', 'morgan.diaz', 'priya.shah', 'sam.rivera'];
const ago = min => new Date(Date.now() - min * 60000).toISOString().slice(0, 19) + 'Z';
// Before the computer has its name, the serial number is all there is.
const one = (n, site, more) => ({ name: more.stage === 'Device setup' || n % 9 === 4 ? '5CG' + tag(n, 7) : (n % 4 === 1 ? 'DT-' : 'LT-') + tag(n, 7), site, pre: false, person: ['Checklist', 'Desktop', 'Policy', 'Finished'].includes(more.stage) ? PEOPLE[n % 6] : '', ...more });
function prog(k, sites, fixed) { return Array.from({ length: k }, (_, i) => { const s = fixed ? fixed[i] : i % 11 === 10 ? ['Checklist', 76, 46] : i % 7 === 6 ? ['Desktop', 64, 41] : i % 3 === 0 ? ['Device setup', 12 + i % 9, 4 + i % 12] : ['Apps', 27 + (i * 7) % 24, 14 + (i * 5) % 29]; return one(100 + i, sites[i % sites.length], { status: 'progress', stage: s[0], percent: s[1], minutes: s[2], sinceUtc: ago(1) }); }).sort((a, b) => b.minutes - a.minutes); }
function prep(k, sites) { return Array.from({ length: k }, (_, i) => one(300 + i, sites[i % sites.length], { status: 'ready', person: '', pre: true, stage: 'Desktop', percent: 55, minutes: 38 + i * 3, sinceUtc: ago(90 + i * 40) })); }
function fin(k, sites) { return Array.from({ length: k }, (_, i) => one(500 + i, sites[i % sites.length], { status: 'finished', problems: i === 2, stage: 'Finished', percent: 100, minutes: 41 + (i * 13) % 37, sinceUtc: ago(Math.min(10000, 25 + i * i * 47)) })); }
// A short copy of Get-TdWallPattern, only for these made-up computers.
function pattern(rows) {
  for (const what of ['failed', 'quiet', 'late']) {
    const near = rows.filter(r => r.status === what && Date.now() - Date.parse(r.sinceUtc) < 72e5), by = new Map(); for (const r of near) { const k = what === 'quiet' ? '' : r.pre ? 'pre' : r.stage; by.set(k, [...(by.get(k) || []), r]); }
    const best = [...by].filter(x => x[1].length >= 3).sort((a, b) => b[1].length - a[1].length)[0]; if (!best) continue;
    const site = best[1].map(r => r.site).filter(Boolean).sort((a, b) => best[1].filter(r => r.site === b).length - best[1].filter(r => r.site === a).length)[0], n = best[1].filter(r => r.site === site).length, named = site && n >= 3 && n * 2 >= best[1].length;
    return { what, at: best[0], count: best[1].length, hours: 2, site: named ? site : '', atSite: named ? n : 0 };
  }
  return null;
}
function bad(status, stage, percent, minutes, since, site, n, pre = false) { return one(n, site, { status, stage, percent, minutes, sinceUtc: ago(since), pre }); }
// A site is named from 3 computers on, like today: a group tag that only one computer has can be a person.
const named = rows => rows.map(r => rows.filter(x => x.site === r.site).length >= 3 ? r : { ...r, site: '' });
export function wallBoard(which, { site = '', names = true, people = false, each = true, serials = false } = {}) {
  let rows = named((ALL[which] || ALL.calm)()).filter(r => Date.now() - Date.parse(r.sinceUtc) < LONG || r.status === 'ready'); if (site) rows = rows.filter(r => r.site === site);
  const is = (...s) => rows.filter(r => s.includes(r.status)), today = new Date().toDateString(), show = rows.map(r => names || site ? r : { ...r, site: '' });
  const most = list => { const m = new Map(); for (const r of list) m.set(r.site, (m.get(r.site) || 0) + 1); const t = [...m].sort((a, b) => b[1] - a[1])[0]; return t && t[0] && t[1] >= 3 && t[1] * 2 >= list.length ? { site: t[0], count: t[1] } : null; };
  return { inProgress: is('progress', 'paused').length, preProvisioned: is('ready').length, needsAttention: is('failed', 'late', 'quiet', 'declined').length + is('finished').filter(r => r.problems).length, failed: is('failed').length, finished: is('finished').filter(r => !r.problems).length, finishedToday: is('finished').filter(r => !r.problems && new Date(r.sinceUtc).toDateString() === today).length,
    most: names && !site ? most(is('progress')) : null, pattern: pattern(show), site, ...(each ? { computers: show.map(r => ({ name: serials && !/^5CG/.test(r.name) ? '5CG' + r.name.slice(-7) : r.name, site: r.site, status: r.status, pre: r.pre, stage: r.stage, percent: r.percent, minutes: r.minutes, sinceUtc: r.sinceUtc, ...(r.problems ? { problems: true } : {}), ...(people ? { person: r.person } : {}) })) } : {}) };
}
