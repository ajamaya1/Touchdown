# The page of digital signage: four counters and a line for each computer, and nothing that the server was not asked for. What the server answers is tested with the relay (Metrics, Tv). Run with PowerShell 7.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"
$node = (Get-Command node -ErrorAction SilentlyContinue).Source
$html = [IO.File]::ReadAllText("$root\LiveView\Wall\index.html"); $code = [regex]::Match($html, '(?s)<script>/\*td-shared-js\*/(.*)</script>').Groups[1].Value; $draw = [IO.File]::ReadAllText("$root\LiveView\Shared\sign.js"); $style = [IO.File]::ReadAllText("$root\LiveView\Shared\sign.css")
$plain = (@($draw, $code | ForEach-Object { [regex]::Match($_, '(?s)// <wall>.*?// </wall>').Value }) -join "`n") + "`nconst sign = { read, noPeople };"          # sign.js draws what a display shows, for the board and for the previews
$words = [regex]::Match([IO.File]::ReadAllText("$root\LiveView\Shared\td.js"), '(?s)// <status>.*?// </status>').Value          # the real words and colors
function Invoke-Page { param([string]$Ask) $said = @("const td = (() => { const el = () => null;`n$words`nconst plural = (n, w) => n + ' ' + w + (n === 1 ? '' : 's');`nreturn { plural, STATUS, STAGES, TABS, statusOf, kindOfRun, tabOf, fiveOf }; })();`n$plain`n$Ask" | & $node -); Assert-Equal $LASTEXITCODE 0 "$said"; $said -join "`n" }

Describe 'The page of digital signage' {
    It 'loads nothing, never writes HTML, and has both marks of the shared parts' {
        foreach ($t in $html, $draw, $style) { Assert-True ($t -notmatch '(?i)<script[^>]+src|<link|https?://|url\(|@import|innerHTML|outerHTML|insertAdjacentHTML|document\.write|eval\(|DOMParser|setAttribute\(.on') }
        foreach ($k in 'shared-css', 'shared-js', 'sign-css', 'sign-js') { Assert-Equal ([regex]::Matches($html, "/\*td-$k\*/").Count) 1 $k }; Assert-True ($html.IndexOf('/*td-sign-js*/') -gt $html.IndexOf('/*td-shared-js*/'))
        Assert-True ($draw -notmatch 'td\.(ask|keep)|localStorage|sessionStorage|fetch\(|console\.') 'drawing asks nothing and keeps nothing'
    }
    It 'has a script a browser can read' -Skip:(-not $node) { Assert-True ($plain.Length -gt 1000); $said = @([IO.File]::ReadAllText("$root\LiveView\Shared\td.js") + $draw + $code | & $node --check - 2>&1); Assert-Equal $LASTEXITCODE 0 "$said" }
    It 'asks only for its own answer, every 15 seconds, and never for instant updates' {
        Assert-Equal (([regex]::Matches($code, 'td\.ask\(([^,)]+)') | ForEach-Object { $_.Groups[1].Value }) -join ' ') "'api/me' 'tv-code' 'tv-data?ready=1' TV ? 'tv-data' : 'wall-data' + (ask.size ? '?' + ask : ''" 'who you are only for the button, and the code only on a TV'
        Assert-True ($code -notmatch 'WebSocket|EventSource|negotiate|\bfetch\(|XMLHttpRequest|td\.header'); Assert-True ($code -match 'let next = 15;')
        # People: off every time the page opens, asked for only after a click, and there is no such button on a TV.
        Assert-True ($code -match 'misses = 0, which = 0, pages = 1, timer = 0, people = false'); Assert-Equal ([regex]::Matches($code, 'people = ').Count) 2; Assert-True ($code -match "if \(people\) ask\.set\('people', '1'\)"); Assert-True ($code -match "'w-right', TV \? null : el\('div', 'w-do', who, add\)")
    }
    It 'hides the names of people at once, also without an answer, and an older answer cannot bring them back' -Skip:(-not $node) {
        $load = [regex]::Match($code, '(?s)function persons\(on\) \{.*?\n\}').Value + "`n" + [regex]::Match($code, '(?s)async function load\(\) \{.*?\n\}').Value; Assert-True ($load -match 'persons' -and $load -match 'load\(\)')
        $ask = @'
const TV = false, ahead = () => { }, SITE = '', night = Infinity, who = { setAttribute() { } }, calm = { ok() { }, look: p => p }, open = [], drawn = []; let data = null, got = 0, problem = null, misses = 0, timer = 0, people = false, asks = 0, timers = 0;
td.Problem = class extends Error { constructor(kind) { super(''); this.kind = kind; } }; td.ask = address => new Promise((yes, no) => open.push({ address, yes, no })); globalThis.setTimeout = () => ++timers; globalThis.clearTimeout = () => { };
const draw = () => drawn.push(data && data.list.map(c => c.person || '-').join()), which = 0, rest = () => new Promise(r => setImmediate(r)), answer = person => ({ inProgress: 1, finishedToday: 0, finished: 0, computers: [{ name: 'PC-0001', status: 'progress', stage: 'Apps', percent: 4, minutes: 1, person }] });
(async () => {
  persons(true); open[0].yes(answer('jordan.lee')); await rest(); console.log(open[0].address, drawn.join(' '));
  load(); persons(false); console.log('hidden', drawn.at(-1), JSON.stringify(data).includes('jordan'), open[2].address);
  open[1].yes(answer('jordan.lee')); await rest(); console.log('older answer', drawn.length, JSON.stringify(data).includes('jordan'), timers);
  open[2].no(new td.Problem('offline')); await rest(); console.log('no connection', problem.kind, drawn.at(-1), timers);
  load(); load(); open[4].yes(answer()); await rest(); open[3].no(new td.Problem('offline')); await rest(); console.log('older error', problem, misses, timers);
})();
'@
        Assert-Equal (Invoke-Page "$load`n$ask") "wall-data?people=1 jordan.lee`nhidden - false wall-data`nolder answer 2 false 1`nno connection offline - 2`nolder error null 0 3"
    }
    It 'takes the names away after 3 minutes without an answer, and not before' -Skip:(-not $node) {
        $f = [regex]::Match($code, '(?s)function forget\(\) \{.*?\n\}').Value; Assert-True ($f -match 'forget'); Assert-True ($code -match 'setInterval\(\(\) => \{ tick\(\); forget\(\); turns\(\); \}, 1000\)')
        $ask = "let data = null, got = 0, drawn = 0; const draw = () => drawn++, put = (ago, person) => { got = Date.now() - ago * 1000; data = { list: [{ name: 'PC-0001', person }, { name: 'PC-0002', person: '' }] }; forget(); return data.list[0].person + drawn; };`n$f`nforget(); console.log([put(170, 'jordan'), put(190, 'jordan'), put(900, '')].join()); data = { list: null, sets: [{ list: [{ person: 'sam' }] }, { list: null }] }; forget(); console.log(data.sets[0].list[0].person + drawn);"
        Assert-Equal (Invoke-Page $ask) "jordan0,1,1`n2" 'also in a widget'
    }
    It 'takes only the allowed fields, by name, and a person only when the server sends one' -Skip:(-not $node) {
        $bad = @'
const row = { name: 'PC-0001', site: 'Austin', status: 'progress', pre: false, stage: 'Apps', percent: 41, minutes: 18, sinceUtc: '2027-01-01T10:00:00Z' };
const d = { inProgress: 1, needsAttention: 0, failed: 0, finished: 2, finishedToday: 2, preProvisioned: 'SECRET', device: 'SECRET', message: 'SECRET', site: 'SECRET@contoso.example', most: { site: 'SECRET, Texas', count: 4 }, pattern: { what: 'SECRET', at: 'Apps', count: 4 },
  computers: [{ ...row, serial: 'SECRET', user: 'SECRET', log: ['SECRET'], person: 'PERSON' }, { ...row, name: 'SECRET@contoso.example', site: 'SECRET, Texas' }, { ...row, name: '<b>SECRET</b>', stage: 'SECRET', percent: 900, minutes: -4, sinceUtc: 'SECRET' }, { ...row, status: 'SECRET' }, { ...row, name: { a: 'SECRET' } }, { ...row, name: 'SECRET'.repeat(9), site: 'SECRET'.repeat(9) }, null, 'SECRET'] };
console.log(JSON.stringify([read(d, true), read(d, false)]));
'@
        $said = Invoke-Page $bad; Assert-True ($said -cnotmatch 'SECRET') $said; $tv, $in = $said | ConvertFrom-Json -DateKind String
        Assert-Equal ($tv.PSObject.Properties.Name -join ' ') 'inProgress preProvisioned needsAttention finishedToday site ends more list theme sets screens' 'no site of the most, and nothing for a sentence'; Assert-Equal "$($tv.list.Count) $($tv.preProvisioned)" '5 0'
        Assert-Equal ($tv.list[0].PSObject.Properties.Name -join ' ') 'name person status problems percent minutes since'; Assert-Equal (($tv.list.name | Sort-Object -Unique) -join ',') 'No name yet,PC-0001'; foreach ($l in $tv, $in) { Assert-Equal @($l.list | Where-Object person -ceq 'PERSON').Count 1; Assert-Equal @($l.list | Where-Object person -ceq '').Count 4 }
        Assert-Equal (Invoke-Page "console.log([null, [], 'x', 4, {}, { message: 'x' }, { inProgress: '1', finishedToday: 1 }].map(x => String(read(x))).join());") ((@('null') * 7) -join ',')
    }
    It 'shows only the counters when the answer has no computers, also for a TV from before the update' -Skip:(-not $node) {
        Assert-Equal (Invoke-Page "const r = read({ inProgress: 4, needsAttention: 1, finishedToday: 2, preProvisioned: 3, typicalMinutes: 47, typicalFrom: 9, stages: [], sites: [{ name: 'Austin' }] }, true); console.log([r.inProgress, r.preProvisioned, r.needsAttention, r.finishedToday, r.list].join());") '4,3,1,2,'
        Assert-Equal (Invoke-Page "const r = read({ inProgress: 4, finishedToday: 2 }, true); console.log(JSON.stringify([r.screens, r.sets[0].kind]));") '[[{"seconds":0,"layout":"one","areas":[0]}],"counters"]'
    }
    It 'puts what needs somebody first, and the longest and the newest first after that' -Skip:(-not $node) {
        Assert-Equal (Invoke-Page "const c = (name, status, minutes, since) => ({ name, status, minutes, since }); console.log(sorted([c('f1', 'finished', 5, 1), c('f2', 'finished', 5, 9), c('p1', 'progress', 5, 0), c('p2', 'progress', 50, 0), c('w', 'paused', 1, 0), c('r', 'ready', 1, 0), c('d', 'declined', 1, 0), c('q', 'quiet', 1, 0), c('l', 'late', 1, 0), c('x1', 'failed', 1, 2), c('x2', 'failed', 1, 8)]).map(x => x.name).join(' '));") 'x2 x1 l q d p2 p1 w r f2 f1'
    }
    It 'shows every computer on some page, with 50 and with 500, and only leaves out old finished ones' -Skip:(-not $node) {
        $ask = @'
const list = (bad, go, ready, done) => [...Array(bad).fill('failed'), ...Array(go).fill('progress'), ...Array(ready).fill('ready'), ...Array(done).fill('finished')].map((status, i) => ({ status, i }));
const go = (l, fits) => { const first = turn(l, fits, 0), seen = new Set(); let most = 0; for (let at = 0; at < first.pages; at++) { const t = turn(l, fits, at); most = Math.max(most, t.rows.length); for (const r of t.rows) seen.add(r.i); } const gone = l.filter(r => !seen.has(r.i)); return [first.pages, most <= fits, l.length - seen.size === first.left, gone.every(r => r.status === 'finished'), first.left].join(); };
console.log([go(list(0, 5, 2, 3), 20), go(list(2, 40, 4, 4), 20), go(list(7, 60, 73, 360), 16), go(list(200, 200, 50, 50), 16), go(list(0, 0, 0, 500), 20)].join(' '));
console.log([0, 1, 2, 9].map(at => turn(list(3, 40, 0, 0), 20, at).rows.slice(0, 3).every(r => r.status === 'failed')).join());
'@
        Assert-Equal (Invoke-Page $ask) "1,true,true,true,0 3,true,true,true,0 15,true,true,true,358 56,true,true,true,44 8,true,true,true,340`ntrue,true,true,true"
    }
    It 'keeps one that finished with problems with those that need attention: in the order, on every page, and whatever day it was' -Skip:(-not $node) {
        Assert-Equal (Invoke-Page "const c = (name, status, problems) => ({ name, status, problems }), x = read({ inProgress: 1, needsAttention: 2, finishedToday: 0, computers: [c('f', 'finished'), c('p', 'progress'), c('w', 'finished', true), c('x', 'failed')] }, true), l = inList(x); console.log(l.map(c => c.name + ' ' + td.fiveOf(c) + ' ' + td.tabOf(c)).join('|') + '|' + [0, 1].map(at => turn([l[1], ...Array(9).fill(l[2])], 4, at).rows[0].name).join());") 'x Failed help|w Needs attention help|p In progress now|w,w'
    }
    It 'shows only what finished today, as many as the counter says' -Skip:(-not $node) {
        Assert-Equal (Invoke-Page "const c = (name, status, sinceUtc) => ({ name, status, sinceUtc }), of = finishedToday => inList(read({ inProgress: 1, needsAttention: 1, finished: 3, finishedToday, computers: [c('f1', 'finished', '2026-12-30T10:00:00Z'), c('p', 'progress'), c('f3', 'finished', '2027-01-01T10:00:00Z'), c('x', 'failed'), c('f2', 'finished', '2026-12-31T10:00:00Z')] }, true)).map(x => x.name).join(' '); console.log([of(0), of(1), of(2), of(9)].join('|'));") 'x p|x p f3|x p f3 f2|x p f3 f2 f1'
    }
    It 'has no sentence, site or reason, and a bar with its percentage only while a setup goes on' {
        foreach ($x in 'sentence', 'c\.site', 'pillOf', 'td\.pill', 'd\.most') { Assert-True ("$code$draw" -notmatch $x) $x }
        Assert-True ($draw -match "td\.fiveOf\(c\) === 'In progress' \? \[td\.bar\(far\(c\), 100, [^\]]+ el\('span', 'pct', far\(c\) \+ '%'\)\] : \[\]"); Assert-True ($draw -match "c\.status === 'ready' \? null : el\('span', 't', td\.span"); Assert-True ($draw -match "'Finished today', 'finished', d\.finishedToday")
    }
    It 'says the same percentage as the bar, never 100% while it goes on, in figures that all have the same width' -Skip:(-not $node) {
        Assert-Equal (Invoke-Page "console.log([0, 68, 67.6, 99, 100, 900, -4, 'x'].map(percent => far(read({ inProgress: 1, finishedToday: 0, computers: [{ name: 'PC-0001', status: 'progress', percent }] }, true).list[0])).join());") '0,68,68,99,99,99,0,0'
        Assert-True ($style -match '\.pcl \.pct,\.pcl \.t\{text-align:right;font-variant-numeric:tabular-nums\}')
    }
    It 'gives up to 8 computers the whole room, and more than that the lines as they were' { Assert-True ($draw -match 'GROW = 8;'); Assert-True ($draw -match 'grow = !small && !slim && all\.length <= GROW && fit\(3\.3\) >= all\.length, one = small \|\| grow \? all\.length : fit') }
    It 'says since when there is no new data, and nothing when all is well' { Assert-True ($code -match 'news\.textContent = \[problem && misses > 1 && `No new data\$\{since\}`, data\.ends && ends\(data\.ends\)\]\.filter\(Boolean\)'); Assert-True ($draw -match 'lone > 1 \? `Page') }
    It 'hides the buttons until the mouse moves or a key is pressed, and the keyboard can still reach them' {
        Assert-True ($html -match '<body class="idle">'); Assert-True ($html -match '\.idle \.w-do:not\(:focus-within\)\{opacity:0;pointer-events:none\}'); Assert-True ($html -notmatch 'visibility:hidden'); Assert-True ($code -match "'keydown', e => \{ moved\(\);"); Assert-True ($code -match 'if \(mouse && mouse !== now\) moved\(\)') 'the page moves every minute, and that is not the mouse'
    }
    It 'takes the word and the color of a computer from the shared rule, and never says more about it' -Skip:(-not $node) {
        Assert-Equal (Invoke-Page "const c = (status, stage) => { const x = read({ inProgress: 1, finishedToday: 1, computers: [{ status, stage, problems: true, pre: true }] }, true).list[0]; return td.kindOfRun(x) + ' ' + td.fiveOf(x); }; console.log([c('progress', 'Apps'), c('progress', 'Policy'), c('progress', 'Finished'), c('paused', 'Apps'), c('ready', 'Desktop'), c('failed', 'Apps'), c('late', 'Apps'), c('quiet', 'Apps'), c('declined', 'Policy'), c('finished', 'Finished')].join('|'));") 'go In progress|go In progress|go In progress|go In progress|ok Pre-provisioned|bad Failed|warn Needs attention|warn Needs attention|warn Needs attention|warn Needs attention'
        Assert-True ($draw -match 'td\.state\(c\), ') 'no reason'; Assert-True ("$html$style$draw" -notmatch '#[0-9a-fA-F]{6}') 'no color of its own'
    }
    It 'draws only layouts and widgets it knows, and anything else as the four counters' -Skip:(-not $node) {
        $ask = @'
const base = { inProgress: 3, preProvisioned: 2, needsAttention: 1, finishedToday: 4 }, row = { name: 'PC-0001', status: 'ready', person: 'PERSON', serial: 'SECRET' };
const d = read({ ...base, theme: 'SECRET', screens: [{ seconds: 30, layout: 'two', areas: [{ kind: 'ready', set: 0 }, { kind: 'attention', set: 1 }] }, { seconds: 4, layout: 'SECRET', areas: [] }, { seconds: 9999, layout: 'two', areas: [{ kind: 'ready', set: 7 }, { kind: 'list', set: 0 }] }, { seconds: 20, layout: 'four', areas: [{ kind: 'ready', set: 0 }] }, null],
  sets: [{ kind: 'ready', count: 2, computers: [row], needsAttention: 9, text: 'SECRET', rows: [{ name: 'SECRET' }] }, { kind: 'SECRET', computers: [row], count: 5 }] }, true);
console.log(JSON.stringify(d.screens)); console.log(JSON.stringify(d.sets.slice(0, 3))); console.log(d.theme + '|' + (d.list === null));
const w = (kind, more) => read({ ...base, sets: [{ kind, ...more }] }, true).sets[1];
console.log(JSON.stringify([w('failed', { rows: [{ name: 'App', n: 2, why: 'SECRET' }, { name: 'sam@contoso.example', n: 1 }, { name: 'C:\\SECRET', n: 1 }, null], period: 7 }), w('message', { text: 'x'.repeat(300), html: 'SECRET' }).text.length, w('days', { days: [{ day: 'SECRET', n: 1 }, { day: '2027-01-01', n: 3 }] }).days, w('constructor').kind]));
'@
        $said = (Invoke-Page $ask) -split "`n"; Assert-True ("$said" -cnotmatch 'SECRET') "$said"; $one = '"layout":"one","areas":[0]}'
        Assert-Equal $said[0] ('[{"seconds":30,"layout":"two","areas":[1,0]},{"seconds":10,' + $one + ',{"seconds":600,"layout":"two","areas":[0,0]},{"seconds":20,' + $one + ',{"seconds":10,' + $one + ']')
        $sets = $said[1] | ConvertFrom-Json; Assert-Equal ($sets.kind -join ' ') 'counters ready counters'; Assert-Equal ($sets[1].PSObject.Properties.Name -join ' ') 'kind site list count'; Assert-Equal $sets[1].list[0].person 'PERSON'; Assert-Equal "$($sets[2].inProgress) $($sets[2].list)" '3 '; Assert-Equal $said[2] '|true'
        Assert-Equal $said[3] '[{"kind":"failed","site":"","list":null,"rows":[{"name":"App","n":2,"of":0}],"period":7},200,[{"day":"2027-01-01","n":3}],"counters"]'
    }
    It 'takes a message only as text, and says when there are too few computers' -Skip:(-not $node) {
        $ask = @'
const base = { inProgress: 3, preProvisioned: 2, needsAttention: 1, finishedToday: 4, more: true }, area = { kind: 'message', set: 0 };
const d = read({ ...base, sets: [{ kind: 'message', text: 'Door 4' }, { kind: 'policy', few: true }], screens: [{ seconds: 20, layout: 'one', areas: [area], strip: 0 }, { seconds: 20, layout: 'one', areas: [area], strip: 1 }, { seconds: 20, layout: 'nine', areas: [], strip: 0 }, { seconds: 20, layout: 'one', areas: [area], strip: 'SECRET' }] }, true);
console.log(JSON.stringify([d.screens.map(s => s.strip || 0), d.sets[1].text, d.sets[2].few, d.more, read(base, false).more]));
'@
        Assert-Equal (Invoke-Page $ask).Trim() '[[1,0,1,0],"Door 4",true,true,false]'
    }
    It 'lets screens take turns, each for its own time, and goes on with a long list when its screen comes back' -Skip:(-not $node) {
        $f = [regex]::Match($code, '(?s)function turns\(.*?\n\}').Value; Assert-True ($f -match 'turnAt')
        $ask = "let data = null, problem = null, which = 0, pages = 1, turnAt = 0, pageAt = 0, drawn = 0; const seen = [], draw = () => drawn++, at = s => { turns(1e9 + s * 1000); return which + '' + (seen[which] || 0) + drawn; };`n$f`nat(0); data = { screens: [{ seconds: 30 }, { seconds: 10 }] }; console.log([0, 29, 30, 39, 40, 69, 70].map(at).join()); problem = {}; console.log(at(900)); problem = null; data = { screens: [{ seconds: 0 }] }; which = 0; turnAt = 0; pages = 3; console.log([900, 919, 920, 940].map(at).join());"
        Assert-Equal (Invoke-Page $ask) "000,000,101,101,012,012,113`n113`n023,023,034,045"
    }
    It 'never shows a text of the server when something is wrong' {
        Assert-True ($code -notmatch 'td\.trouble|td\.note|\bproblem\.(title|text|message|data)|\bp\.(title|text|message|data)|console\.') 'the words are its own'
        foreach ($w in 'No connection', 'Sign in again to keep this display going', 'This account has no access to digital signage') { Assert-True $code.Contains($w) $w }
        Assert-True ($code -match "problem\.kind === 'denied' \|\| \(TV && \['signedout', 'missing'\]\.includes\(problem\.kind\)\)\) \{ data = null") 'numbers go when the account may not see them'; Assert-True ($code -cnotmatch 'el\([^\r\n]*\bHERE\b') 'the site in the address is not shown'
    }
    It 'loads again once a night, only after a good answer' -Skip:(-not $node) {
        Assert-Equal (Invoke-Page "const t = (d, h, m) => +new Date(2026, 11, d, h, m); console.log([nextNight(t(30, 3, 59)) === t(30, 4, 0), nextNight(t(30, 4, 0)) === t(31, 4, 0), nextNight(t(31, 22, 0)) === +new Date(2027, 0, 1, 4)].join());") 'true,true,true'
        Assert-Equal ([regex]::Matches($code, 'location\.reload\(\)').Count) 2 'the button and the night'; Assert-True ($code -match "got = Date\.now\(\); problem = null; misses = 0;\s+//[^\r\n]*\s+if \(got >= night\) \{ location\.reload\(\)")
    }
    It 'moves a little every minute and stays near the middle' -Skip:(-not $node) {
        Assert-Equal (Invoke-Page "const w = Array.from({ length: 600 }, (_, i) => stepOf(i)); console.log([w.every(([x, y]) => Math.abs(x) <= 3 && Math.abs(y) <= 3), w.every((p, i) => !i || p.join() !== w[i - 1].join()), new Set(w.map(String)).size > 12].join());") 'true,true,true'
    }
    It 'follows the screen for dark and light, and the address when it says one of them' { Assert-True ($html -match '<html lang="en" class="wall">'); Assert-True ($code -match "\['light', 'dark'\]\.includes\(asked\.get\('theme'\)\)") }
}
