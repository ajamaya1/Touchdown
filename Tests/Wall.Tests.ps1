# The page of the wall display: counters, one sentence and a line for each computer, and nothing that the server was not asked for. What the server answers is tested with the relay (Metrics, Tv). Run with PowerShell 7.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"
$node = (Get-Command node -ErrorAction SilentlyContinue).Source
$html = [IO.File]::ReadAllText("$root\LiveView\Wall\index.html"); $code = [regex]::Match($html, '(?s)<script>/\*td-shared-js\*/(.*)</script>').Groups[1].Value; $plain = [regex]::Match($code, '(?s)// <wall>.*?// </wall>').Value
$words = [regex]::Match([IO.File]::ReadAllText("$root\LiveView\Shared\td.js"), '(?s)// <status>.*?// </status>').Value          # the real words and colors
function Invoke-Page { param([string]$Ask) $said = @("const td = (() => { const el = () => null;`n$words`nreturn { STATUS, STAGES, TABS, statusOf, kindOfRun }; })();`n$plain`n$Ask" | & $node -); Assert-Equal $LASTEXITCODE 0 "$said"; $said -join "`n" }

Describe 'The page of the wall display' {
    It 'loads nothing, never writes HTML, and has both marks of the shared parts' {
        Assert-True ($html -notmatch '(?i)<script[^>]+src|<link|https?://|url\(|@import|innerHTML|outerHTML|insertAdjacentHTML|document\.write|eval\(|DOMParser|setAttribute\(.on')
        foreach ($k in 'css', 'js') { Assert-Equal ([regex]::Matches($html, "/\*td-shared-$k\*/").Count) 1 $k }
    }
    It 'has a script a browser can read' -Skip:(-not $node) { Assert-True ($plain.Length -gt 1000); $said = @([IO.File]::ReadAllText("$root\LiveView\Shared\td.js") + $code | & $node --check - 2>&1); Assert-Equal $LASTEXITCODE 0 "$said" }
    It 'asks only for its own answer, every 15 seconds, and never for instant updates' {
        Assert-Equal (([regex]::Matches($code, 'td\.ask\(([^,)]+)') | ForEach-Object { $_.Groups[1].Value }) -join ' ') "'api/me' 'tv-code' TV ? 'tv-data' : 'wall-data' + (ask.size ? '?' + ask : ''" 'who you are only for the button, and the code only on a TV'
        Assert-True ($code -notmatch 'WebSocket|EventSource|negotiate|\bfetch\(|XMLHttpRequest|td\.header'); Assert-True ($code -match 'let next = 15;')
        # People: off every time the page opens, asked for only after a click, and there is no such button on a TV.
        Assert-True ($code -match 'misses = 0, at = 0, pages = 1, timer = 0, people = false'); Assert-Equal ([regex]::Matches($code, 'people = ').Count) 2; Assert-True ($code -match "if \(people\) ask\.set\('people', '1'\)"); Assert-True ($code -match "'w-right', TV \? null : who, TV \? null : add")
    }
    It 'takes only the allowed fields, by name, and no person on a TV' -Skip:(-not $node) {
        $bad = @'
const row = { name: 'PC-0001', site: 'Austin', status: 'progress', pre: false, stage: 'Apps', percent: 41, minutes: 18, sinceUtc: '2027-01-01T10:00:00Z' };
const d = { inProgress: 1, needsAttention: 0, failed: 0, finished: 2, finishedToday: 2, preProvisioned: 'SECRET', device: 'SECRET', message: 'SECRET', site: 'SECRET@contoso.example', most: { site: 'SECRET, Texas', count: 4 }, pattern: { what: 'SECRET', at: 'Apps', count: 4 },
  computers: [{ ...row, serial: 'SECRET', user: 'SECRET', log: ['SECRET'], person: 'PERSON' }, { ...row, name: 'SECRET@contoso.example', site: 'SECRET, Texas' }, { ...row, name: '<b>SECRET</b>', stage: 'SECRET', percent: 900, minutes: -4, sinceUtc: 'SECRET' }, { ...row, status: 'SECRET' }, { ...row, name: { a: 'SECRET' } }, { ...row, name: 'SECRET'.repeat(9), site: 'SECRET'.repeat(9) }, null, 'SECRET'] };
console.log(JSON.stringify([read(d, true), read(d, false), read({ ...d, pattern: { what: 'failed', at: 'SECRET', count: 4, hours: 2, site: 'SECRET@x', atSite: 4 } }, true)]));
'@
        $said = Invoke-Page $bad; Assert-True ($said -cnotmatch 'SECRET') $said; $tv, $in, $p = $said | ConvertFrom-Json -DateKind String
        Assert-Equal ($tv.PSObject.Properties.Name -join ' ') 'inProgress preProvisioned needsAttention failed finished finishedToday site ends list most pattern'; Assert-Equal "$($tv.list.Count) $($tv.preProvisioned) $($tv.most)$($tv.pattern)" '5 0 '; Assert-Equal $p.pattern.stage ''
        Assert-Equal ($tv.list[0].PSObject.Properties.Name -join ' ') 'name site person status pre problems stage percent minutes since'; Assert-Equal (($tv.list.name | Sort-Object -Unique) -join ',') 'No name yet,PC-0001'; Assert-Equal (($tv.list.person | Select-Object -Unique) -join ',') '' 'a TV drops a person, also when one would come'; Assert-Equal @($in.list | Where-Object person -ceq 'PERSON').Count 1
        Assert-Equal (Invoke-Page "console.log([null, [], 'x', 4, {}, { message: 'x' }, { inProgress: '1', finishedToday: 1 }].map(x => String(read(x))).join());") ((@('null') * 7) -join ',')
    }
    It 'shows only the counters when the answer has no computers, also for a TV from before the update' -Skip:(-not $node) {
        Assert-Equal (Invoke-Page "const r = read({ inProgress: 4, needsAttention: 1, finishedToday: 2, preProvisioned: 3, typicalMinutes: 47, typicalFrom: 9, stages: [], sites: [{ name: 'Austin' }] }, true); console.log([r.inProgress, r.preProvisioned, r.needsAttention, r.finishedToday, r.finished, r.list, r.pattern].join());") '4,3,1,2,,,'
        Assert-True ($code -match "if \(!data\.list\) \{ page\.classList\.add\('only'\)"); Assert-True ($code -match "d\.finished === null \? box\('Finished', 'ok', 'ok', d\.finishedToday, 'today'\)")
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
    It 'has the sentence of the server in its own words' -Skip:(-not $node) {
        Assert-Equal (Invoke-Page "const p = (what, at, count, site, atSite) => sentence(read({ inProgress: 0, finished: 0, finishedToday: 0, pattern: { what, at, count, hours: 2, site, atSite } }, true).pattern); console.log([p('failed', 'pre', 6, 'Austin', 5), p('failed', 'Apps', 3, 'Lyon', 3), p('quiet', '', 1200, '', 0), p('late', 'Checklist', 4, '', 0)].join('|'));") '6 computers failed pre-provisioning in the last 2 hours, 5 of them at Austin.|3 computers failed at Apps in the last 2 hours, all of them at Lyon.|1,200 computers stopped reporting in the last 2 hours.|4 computers are taking too long at Checklist.'
    }
    It 'takes the color of a computer from the shared rule, and pre-provisioned is green' -Skip:(-not $node) {
        Assert-Equal (Invoke-Page "const c = (status, stage, more) => { const x = { status, stage, ...more }; return td.kindOfRun(x) + ' ' + pillOf(x) + ' / ' + pillOf(x, true); }; console.log([c('progress', 'Apps'), c('progress', 'Policy'), c('progress', 'Finished'), c('paused', 'Apps'), c('ready', 'Desktop', { pre: true }), c('ready', 'Desktop'), c('failed', 'Apps', { pre: true }), c('failed', 'Apps'), c('late', 'Apps'), c('quiet', 'Apps'), c('declined', 'Policy'), c('finished', 'Finished'), c('finished', 'Finished', { problems: true })].join('|'));") (@('go Apps / Apps', 'warn Policy / Policy', 'warn Window not closed yet / Not closed yet', 'idle Window closed / Window closed', 'ok Pre-provisioned / Pre-provisioned', 'ok Ready for its person / Ready', 'bad Pre-provisioning failed / Pre-prov. failed', 'bad Failed at Apps / Setup failed', 'warn Late at Apps / Running late', 'warn No contact / No contact', 'warn Policy declined / Policy declined', 'ok Ready to work / Ready to work', 'warn Finished with problems / With problems') -join '|')
        Assert-True ($code -match 'kind = td\.kindOfRun\(c\)'); Assert-True ($html -notmatch '#[0-9a-fA-F]{6}') 'no color of its own'
    }
    It 'never shows a text of the server when something is wrong' {
        Assert-True ($code -notmatch 'td\.trouble|td\.note|\bproblem\.(title|text|message|data)|\bp\.(title|text|message|data)|console\.') 'the words are its own'
        foreach ($w in 'No connection', 'Sign in again to keep this display going', 'This account has no access to the wall display') { Assert-True $code.Contains($w) $w }
        Assert-True ($code -match "problem\.kind === 'denied' \|\| \(TV && \['signedout', 'missing'\]\.includes\(problem\.kind\)\)\) \{ data = null") 'numbers go when the account may not see them'; Assert-True ($code -cnotmatch 'el\([^\r\n]*\bHERE\b') 'the site in the address is not shown'
    }
    It 'loads again once a night, only after a good answer' -Skip:(-not $node) {
        Assert-Equal (Invoke-Page "const t = (d, h, m) => +new Date(2026, 11, d, h, m); console.log([nextNight(t(30, 3, 59)) === t(30, 4, 0), nextNight(t(30, 4, 0)) === t(31, 4, 0), nextNight(t(31, 22, 0)) === +new Date(2027, 0, 1, 4)].join());") 'true,true,true'
        Assert-Equal ([regex]::Matches($code, 'location\.reload\(\)').Count) 2 'the button and the night'; Assert-True ($code -match "got = Date\.now\(\); problem = null; misses = 0;\s+//[^\r\n]*\s+if \(got >= night\) \{ location\.reload\(\)")
    }
    It 'moves a little every minute and stays near the middle' -Skip:(-not $node) {
        Assert-Equal (Invoke-Page "const w = Array.from({ length: 600 }, (_, i) => stepOf(i)); console.log([w.every(([x, y]) => Math.abs(x) <= 5 && Math.abs(y) <= 5), w.every((p, i) => !i || p.join() !== w[i - 1].join()), new Set(w.map(String)).size > 12].join());") 'true,true,true'
    }
    It 'follows the screen for dark and light, and the address when it says one of them' { Assert-True ($html -match '<html lang="en" class="wall">'); Assert-True ($code -match "\['light', 'dark'\]\.includes\(asked\.get\('theme'\)\)") }
}
