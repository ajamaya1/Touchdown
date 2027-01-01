# Every page looks and behaves the same because the look has one source, LiveView/Shared. These checks keep it that way. Run with PowerShell 7.
# A page that is not converted yet is listed as pending. It is checked by itself as soon as one of the two marks is in it.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"
$node = (Get-Command node -ErrorAction SilentlyContinue).Source
$css = [IO.File]::ReadAllText("$root\LiveView\Shared\td.css"); $js = [IO.File]::ReadAllText("$root\LiveView\Shared\td.js"); $guide = [IO.File]::ReadAllText("$root\LiveView\Shared\README.md")
$names = @([regex]::Match($js, '(?s)\n  return \{(.*?)\};\s*\}\)\(\);').Groups[1].Value -split ',' | ForEach-Object { ($_ -split ':')[0].Trim() } | Where-Object { $_ -match '^\w+$' })
$relay = @(Get-ChildItem "$root\Relay\Modules\Touchdown.Relay" -Include *.ps1, *.psm1 -Recurse | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join "`n"

# What is wrong with a page. Nothing means fine. The Configurator draws the window and the alerts of Teams and Slack, which have colors of their own: those stand between <own-colors> and </own-colors>.
function Get-PageProblem {
    param([string]$Text, [string]$Name)
    foreach ($k in 'css', 'js') { $n = [regex]::Matches($Text, "/\*td-shared-$k\*/").Count; if ($n -ne 1) { "td-shared-$k is there $n times" } }
    if ($Text.Contains('/*td-sign-')) { foreach ($k in 'css', 'js') { $n = [regex]::Matches($Text, "/\*td-sign-$k\*/").Count; if ($n -ne 1) { "td-sign-$k is there $n times" } } }
    if ($Text -match '(?i)<link|<script[^>]+src|@import|https?://') { "loads something: $($Matches[0])" }
    if ($Text -match '(?i)\.(innerHTML|outerHTML)\b|insertAdjacentHTML|document\.write|\beval\(') { "puts HTML on the page: $($Matches[0])" }
    $own = [regex]::Matches($Text, '(?s)<own-colors>.*?</own-colors>'); if ($own.Count -and $Name -ne 'Builder') { 'only the Configurator may have colors of its own' }
    $rest = [regex]::Replace($Text, '(?s)<own-colors>.*?</own-colors>', '')
    foreach ($m in [regex]::Matches($rest, '(?i)#(?:[0-9a-f]{8}|[0-9a-f]{6})\b')) { "a color of its own: $($m.Value)" }
    foreach ($s in [regex]::Matches($rest, '(?s)<style>(.*?)</style>')) { foreach ($m in [regex]::Matches($s.Groups[1].Value, '(?i)[:,(\s]#[0-9a-f]{3,4}\b(?=[\s;,)}])|\b(?:rgba?|hsla?|oklch)\(|--(?:bg|card|raise|line|edge|field|track|ink|soft|faint|accent|on-accent|ok|warn|warn-bar|bad|info|idle|\w+-wash)\s*:')) { "a color of its own: $($m.Value.Trim())" } }
    foreach ($m in [regex]::Matches($Text, '\btd\.([A-Za-z]\w*)')) { $n = $m.Groups[1].Value; if ($n -cnotin $names -and $n -notin 'css', 'js') { "td.$n is not in td.js" } }
}

Describe 'The shared styles and script' {
    It 'load nothing and never end their own part of the page' {
        Assert-True ($css -notmatch '(?i)https?:|url\(|@import|</') 'td.css'
        Assert-Equal ([regex]::Matches($js, 'https?://').Count) 1 'only the name of the SVG format'; Assert-True ($js.Contains("'http://www.w3.org/2000/svg'"))
        Assert-True ($js -notmatch '(?i)</(style|script)|\bimport\b|XMLHttpRequest|WebSocket') 'td.js'
        foreach ($t in $css, $js) { Assert-True ($t -notmatch '/\*td-shared-') 'a mark inside would be pasted again' }
    }
    It 'put text on the page as text' { Assert-True ($js -notmatch '(?i)innerHTML|outerHTML|insertAdjacentHTML|document\.write|\beval\(|new Function|DOMParser|srcdoc|createContextualFragment') }
    It 'have a script without mistakes' -Skip:(-not $node) { $said = & $node --check "$root\LiveView\Shared\td.js" 2>&1; Assert-Equal $LASTEXITCODE 0 "$said" }
    It 'and the ones of digital signage follow the same rules' -Skip:(-not $node) {
        $sign = @{}; foreach ($k in 'css', 'js') { $sign[$k] = [IO.File]::ReadAllText("$root\LiveView\Shared\sign.$k") }
        Assert-Equal (@(Get-PageProblem "<style>/*td-shared-css*/$($sign.css)</style><script>/*td-shared-js*/$($sign.js)</script>" 'Sign') -join '; ') ''; foreach ($t in $sign.Values) { Assert-True ($t -notmatch '(?i)</(style|script)|/\*td-(shared|sign)-') }
        $said = & $node --check "$root\LiveView\Shared\sign.js" 2>&1; Assert-Equal $LASTEXITCODE 0 "$said"
        Assert-Equal @(Get-PageProblem '<style>/*td-shared-css*/ /*td-sign-css*/</style><script>/*td-shared-js*/</script>' 'Page').Count 1 'half of it'
    }
    It 'can be read in dark and in light' -Skip:(-not $node) {
        $list = & $node "$root\Dev\design\contrast.mjs" --json | ConvertFrom-Json; Assert-Equal @($list).Count 122
        foreach ($p in $list) { Assert-True ($p.ratio -ge $p.needs) "$($p.look): $($p.what) is $($p.ratio) and needs $($p.needs)" }
        # The numbers in the design, so a change in how they are worked out shows too.
        $of = { param($Look, $What) ($list | Where-Object { $_.look -eq $Look -and $_.what -eq $What }).ratio }
        Assert-Equal (& $of light 'ink on card') 17.81; Assert-Equal (& $of dark 'ink on card') 14.15; Assert-Equal (& $of light 'ok on its pill') 4.91; Assert-Equal (& $of light 'faint on a line or note in warn') 6.14; Assert-Equal (& $of dark 'field border on card') 3.72
    }
    It 'have every function in the README' { Assert-True ($names.Count -gt 50) "$($names.Count)"; foreach ($n in $names) { Assert-True ($guide -cmatch "td\.$n\b") $n } }
    It 'writes files Excel cannot run anything from, by the same list as the daily email' -Skip:(-not $node) {
        $said = ("$js`nconst list = $([IO.File]::ReadAllText("$PSScriptRoot\csv-cells.json"));`nconst bad = list.filter(([a, b]) => td.csv([[a]]) !== '\ufeff`"' + b.replaceAll('`"', '`"`"') + '`"\r\n').map(x => x[0]); console.log(list.length + ' ' + JSON.stringify(bad));") | & $node -
        Assert-Equal "$said" '26 []'
    }
    It 'is flat: nothing see-through, no lights, no blur' { Assert-True ($css -notmatch 'backdrop-filter|radial-gradient\(|body::before') }
    It 'has rounded surfaces, and never one inside another' {
        Assert-True ($css -match '(?m)^\.count,\.wrapx,\.empty,\.panel,\.pc\{border:1px solid var\(--line\);border-radius:var\(--r-card\);background:var\(--card\)\}'); Assert-True ($css -match '\.panel \.wrapx,\.panel \.empty,\.dialog \.empty\{border:0;border-radius:0;background:none\}')
        Assert-True ($css -notmatch '(?m)^\.page\{[^}]*background') 'the page is no sheet any more'
    }
    It 'has one meaning for each color, for every status of a setup' -Skip:(-not $node) {
        $said = @("$js`n" + @'
const k = (status, more) => td.kindOfRun({ status, stage: 'Apps', state: 'active', ...more });
console.log(['progress', 'ready', 'paused', 'late', 'quiet', 'declined', 'failed', 'finished', 'replaced'].map(s => s + '=' + k(s)).join(' '));
console.log([k('progress', { state: 'completed', stage: 'Policy' }), k('progress', { stage: 'Finished' }), k('finished', { problems: true }), k('finished', { problems: false }), k('progress', { decision: { type: 'declined' } }), k('progress', { stage: 'Checklist', now: { wrong: [{ name: 'a', what: 'failed' }] } }), k('')].join(' '));
console.log(Object.entries(td.WORK).map(([n, w]) => n + '=' + (w.kind || '-')).join(' '));
'@ | & $node -); Assert-Equal $said[0] 'progress=go ready=ok paused=go late=warn quiet=warn declined=warn failed=bad finished=ok replaced=idle'
        Assert-Equal $said[1] 'go go warn ok warn go go' 'a setup that waits for the policy or for its window is still in progress. Problems at the end wait for somebody. One app that failed does not make the setup red'
        Assert-Equal $said[2] 'waiting=- downloading=go installing=go installed=ok already=ok skipped=- late=warn failed=bad done=ok' 'an app that only waits has no color'
    }
    It 'colors the stages and the lines of the log, and says it in words too' -Skip:(-not $node) {
        $said = @(@'
class Node { constructor(tag) { this.tag = tag; this.kids = []; this.at = {}; this.className = ''; this.dataset = {}; this.style = { setProperty: (k, v) => { this.at[k] = v; } }; } append(...k) { this.kids.push(...k); } setAttribute(k, v) { if (k === 'class') this.className = v; else this.at[k] = v; } get text() { return this.kids.map(k => k.text ?? k).join(''); } }
globalThis.Node = Node; globalThis.document = { createElement: t => new Node(t), createElementNS: (n, t) => new Node(t) };
'@ + "`n$js`n" + @'
const s = td.steps([{ name: 'A', text: '1', state: 'done' }, { name: 'B', text: '2', state: 'stop' }, { name: 'C', text: '3', state: 'on' }, { name: 'D', text: '4', state: 'on', kind: 'warn' }, { name: 'E', text: '5', state: 'on', kind: 'idle' }, { name: 'F', text: '6', state: 'on', kind: 'none' }, { name: 'G' }], { value: 35, text: '35%' }), [bars, list] = s.kids;
console.log(list.kids.map(l => l.className + '|' + l.text).join(' + ')); console.log(bars.kids.map(b => b.className + ' ' + b.kids[0].style.transform).join(' + ')); console.log([bars.at.role, bars.at['aria-valuenow'], bars.at['aria-valuetext'], s.at['--n']].join());
console.log(['bad', 'warn', 'ok', '', undefined].map(kind => { const l = td.logLine({ time: 'x', text: 'T', kind }); return l.className + '|' + l.text; }).join(' + '));
'@ | & $node -); Assert-Equal $LASTEXITCODE 0 "$said"
        Assert-Equal $said[0] 'done s-ok|A, done1 + stop s-bad|B, failed2 + on s-go|C, running now3 + on s-warn|D, warning4 + on s-idle|E5 + on|F6 + |G'
        Assert-Equal $said[1] 'bar s-ok translateX(0%) + bar s-bad translateX(0%) + bar s-go translateX(-55%) + bar s-warn translateX(-92%) + bar s-idle translateX(-92%) + bar translateX(-102%) + bar translateX(-102%)'
        Assert-Equal $said[2] 'progressbar,35,35%,7'; Assert-Equal $said[3] 's-bad|failed: T + s-warn|warning: T + s-ok|done: T + |T + |T'
    }
    It 'open all displays for an admin and the board for a viewer, under the same tab' { Assert-True ($js -match "links\[3\]\.setAttribute\('href', r === 'admin' \? 'wall-tvs' : 'wall'\)") }
    It 'show the tabs of an admin from the start, and keep only the role for that' -Skip:(-not $node) {
        $said = @([IO.File]::ReadAllText("$root\Tests\fake-page.js") + "`n$js`n" + @'
let say = null; globalThis.fetch = async () => { await soon(5); return say(); };
const tabs = () => body.querySelector('nav').kids.map(a => a.hidden ? '-' : a.classList.contains('hold') ? '(' + a.textContent[0] + ')' : a.textContent[0]).join(''), kept = () => JSON.stringify([...shelf]);
const open = async (what, a, page = 'live') => { say = a; body.kids = []; const done = td.header(page), first = tabs(); await done; console.log([what, first, tabs(), kept()].join(' ')); }, me = role => () => reply(200, { name: 'sam@contoso.example', role });
(async () => {
  await open('first', me('admin')); await open('next', me('admin')); await open('busy', () => reply(503, {})); await open('offline', () => { throw new Error(); });
  await open('demoted', me('viewer')); await open('viewer', me('viewer')); await open('promoted', me('admin')); await open('denied', () => reply(403, {})); await open('unknown', () => reply(503, {}));
  await open('again', me('admin')); await open('signedout', () => reply(401, {})); await open('redirect', () => ({ status: 0, type: 'opaqueredirect' }));
  await open('again', me('admin')); await td.ask('live/data', { began: reply(403, {}) }).catch(() => { }); console.log('data ' + kept());
  await open('again', me('admin')); body.all().find(a => a.textContent === 'Sign out').onclick(); console.log('out ' + kept());
  shelf.set('td.role', 'owner'); await open('odd', me('viewer')); await open('itself', me('admin'), 'settings');
  keepIn(() => { throw new Error('off'); }); shelf.clear(); await open('off', me('admin')); await open('off', me('viewer'));
  console.log(body.querySelector('a.mark').kids.length + body.querySelector('a.mark').textContent); process.exit();
})();
'@ | & $node - 2>&1)
        $a = '[["td.role","admin"]]'; $v = '[["td.role","viewer"]]'; $want = "first LM(C)D LMCD $a", "next LMCD LMCD $a", "busy LMCD LMCD $a", "offline LMCD LMCD $a", "demoted LMCD LM-D $v", "viewer LM-D LM-D $v", "promoted LM-D LMCD $a", 'denied LMCD LM-D []', 'unknown LM(C)D LM-D []', "again LM(C)D LMCD $a", 'signedout LMCD LM-D []', 'redirect LM(C)D LM-D []', "again LM(C)D LMCD $a", 'data []', "again LM(C)D LMCD $a", 'out []', "odd LM(C)D LM-D $v", "itself LMCD LMCD $a", 'off LM(C)D LMCD []', 'off LM(C)D LM-D []', '1Touchdown'
        for ($i = 0; $i -lt $want.Count; $i++) { Assert-Equal "$($said[$i])" $want[$i] }; Assert-True ($css -match '\.top nav a\.hold\{visibility:hidden\}') 'not seen, not read out and not reached with the Tab key'
    }
    It 'give the times, words and problems the way the design says' -Skip:(-not $node) {
        $code = $js + @'

const out = [], min = 60000, day = 1440 * min, d = (...a) => new Date(...a), year = new Date().getFullYear();
out.push([td.span(20000), td.span(12 * min), td.span(65 * min), td.span(2 * day + 3 * 60 * min + 5 * min), td.span(-5), td.span(NaN)].join(' | '));
out.push([td.took(45000), td.took(130000), td.took(120000), td.took(59.7 * 1000), td.took(3725000)].join(' | '));
out.push([td.clock(d(2026, 11, 27, 9, 18, 32)), td.clock(d(2026, 11, 27, 9, 18, 32), true), td.stamp(d(2026, 11, 27, 9, 18)), td.when(d(year - 1, 11, 27, 9, 18)) === `Dec 27, ${year - 1}, 9:18 AM`, td.when('nonsense') === ''].join(' | '));
const t = d(); t.setHours(9, 18, 0, 0); out.push([td.when(t), td.plural(1, 'alert'), td.plural(5000, 'alert'), td.plural(2, 'person', 'people')].join(' | '));
const no = { type: 'declined' };
out.push([{ status: 'late', state: 'active' }, { state: 'quiet' }, { state: 'active' }, { state: 'failed' }, { state: 'completed', status: 'progress', decision: no }, { status: 'replaced', decision: no }, { status: 'constructor' }, {}].map(r => td.statusOf(r) || '-').join(' '));
out.push(td.csv([['=1+1', -5, 'a "b"', null]]).replace(/[\ufeff\r\n]/g, ''));
out.push(Object.entries(td.STATUS).every(([, s]) => s.word && s.icon && s.kind));
globalThis.fetch = async u => { if (u === 'off') throw new TypeError(); return u === 'in' ? { type: 'opaqueredirect', status: 0, ok: false, json: async () => { throw 0; } } : { type: 'basic', status: +u, ok: +u < 300, json: async () => ({ message: 'From the server.' }) }; };
(async () => {
  for (const [u, o] of [['off'], ['in'], ['401'], ['403'], ['403', { body: {} }], ['409', { body: {} }], ['503']]) await td.ask(u, o).then(() => out.push('no problem'), p => out.push(p.kind + ': ' + p.message.trim()));
  out.push((await td.ask('200')).message); console.log(out.join('\n'));
})();
'@
        $said = @($code | & $node -)
        Assert-Equal $said[0] 'less than 1 min | 12 min | 1 h 5 min | 2 d 3 h | less than 1 min | less than 1 min'
        Assert-Equal $said[1] '45 s | 2 min 10 s | 2 min | 1 min | 1 h 2 min'
        Assert-Equal $said[2] '9:18 AM | 9:18:32 AM | 2026-12-27 09:18 | true | true'
        Assert-Equal $said[3] '9:18 AM | 1 alert | 5,000 alerts | 2 people'
        Assert-Equal $said[4] 'late quiet - - declined replaced - -'
        Assert-Equal $said[5] '"''=1+1","-5","a ""b""",""'; Assert-Equal $said[6] 'true'
        Assert-Equal $said[7] 'offline: No connection. Check the network of this computer.'
        foreach ($i in 8, 9) { Assert-Equal $said[$i] 'signedout: Your sign-in has ended. Refresh the page.' }
        Assert-Equal $said[10] 'denied: You are no longer on the list for this page. Ask a Touchdown admin.'
        Assert-Equal $said[11] 'denied: From the server.'; Assert-Equal $said[12] 'conflict: From the server.'
        Assert-Equal $said[13] 'down: The relay cannot be reached (HTTP 503).'; Assert-Equal $said[14] 'From the server.'
    }
}

Describe 'Every page uses the shared parts' {
    It 'and this check finds what it looks for' {
        $good = "<style>/*td-shared-css*/`n.a{color:var(--ink)}</style><script>/*td-shared-js*/ td.header('live');</script>"
        Assert-Equal @(Get-PageProblem $good 'Page').Count 0 "$(Get-PageProblem $good 'Page')"
        foreach ($bad in 'td.madeUp();', 'e.innerHTML = x;', "x = '#1f6feb';", "u = 'https://x';", '/*td-shared-js*/', '/* <own-colors> #1f6feb </own-colors> */') { Assert-Equal @(Get-PageProblem $good.Replace('td.header', "$bad td.header") 'Page').Count 1 $bad }
        foreach ($bad in '--bg:red', 'color:#abc', 'color:rgb(1 2 3)') { Assert-Equal @(Get-PageProblem $good.Replace('color:var(--ink)', $bad) 'Page').Count 1 $bad }
        Assert-Equal @(Get-PageProblem $good.Replace('td.header', '/* <own-colors> #1f6feb </own-colors> */ td.header') 'Builder').Count 0
    }
    foreach ($f in Get-ChildItem "$root\LiveView\*\index.html") {
        $name = $f.Directory.Name; $text = [IO.File]::ReadAllText($f.FullName)
        if ($text -notmatch '/\*td-shared-(css|js)\*/') { It "$name is not converted yet: it still has styles of its own" -Pending { }; continue }
        It "$name has both marks once, no colors of its own, and loads nothing" { $p = @(Get-PageProblem $text $name | Select-Object -Unique); Assert-Equal ($p -join '; ') '' }
    }
    if (-not (Test-Path "$root\LiveView\Wall\index.html")) { It 'Wall is not here yet' -Pending { } }
}

Describe 'Waiting for the first list' {
    It 'is no error for 90 seconds, and an answer that never came only counts when the page is empty or the server said so' -Skip:(-not $node) {
        $part = [regex]::Match($js, '(?s)// <patience>.*?// </patience>').Value; Assert-True ($part.Length -gt 200)
        $said = @("class Problem extends Error { constructor(kind) { super(''); this.kind = kind; } }`n$part`n" + @'
let t = 1e6; Date.now = () => t; const go = (c, s, wait, had, took = 0) => { t = 1e6 + s * 1000; return c.look(Object.assign(new Problem('down'), { wait }), t - took * 1000, had).kind; };
const a = patience(); console.log([go(a, 0, 'server', true), go(a, 89, 'server', true), go(a, 91, 'server', true)].join()); a.ok(); console.log(go(a, 200, 'server', true));
const b = patience(); console.log([go(b, 20, 'time', false, 20), go(b, 88, 'time', false, 20), go(b, 91, 'time', false, 20)].join());
const c = patience(); console.log([go(c, 20, 'time', true, 20), go(c, 30, 'server', true), go(c, 50, 'time', true, 20), go(c, 51, undefined, true)].join());
// As long as the server itself says that it is still making it. After its last word there are 90 seconds again.
const say = (c, s) => { t = 1e6 + s * 1000; return c.look(Object.assign(new Problem('down'), { wait: 'server', data: { waiting: true } }), t, true).kind; }, e = patience(); console.log([say(e, 0), say(e, 100), say(e, 900), go(e, 980, 'time', true, 20), go(e, 991, 'server', true)].join());
'@ | & $node -); Assert-Equal $LASTEXITCODE 0 "$said"
        Assert-Equal ($said -join ' ') 'waiting,waiting,down waiting waiting,waiting,down down,waiting,waiting,down waiting,waiting,waiting,waiting,down'
    }
    It 'every page with a list waits' { foreach ($p in 'Page', 'Metrics', 'Wall') { $t = [IO.File]::ReadAllText("$root\LiveView\$p\index.html"); Assert-True ($t -match '(calm|patient)\.look\(') $p; Assert-True ($t -match '(calm|patient)\.ok\(\)') $p } }
}

Describe 'The same words and colors outside the pages' {
    $words = [regex]::Match($relay, '(?m)^\$script:StatusWords\s*=\s*\[ordered\]@\{([^}]*)\}'); $stages = [regex]::Match($relay, '(?m)^\$script:StageNames\s*=\s*([^#\r\n]*)')
    $titles = [regex]::Match([IO.File]::ReadAllText("$root\Relay\Modules\Touchdown.Relay\Touchdown.Messages.ps1"), '(?m)^\$script:TypeNames\s*=\s*\[ordered\]@\{([^}]*)\}').Groups[1].Value          # a status can take its word from the alerts
    $list = [regex]::Replace($words.Groups[1].Value, '\$script:TypeNames\.(\w+)', { param($m) "'" + [regex]::Match($titles, "\b$($m.Groups[1].Value)\s*=\s*'([^']+)'").Groups[1].Value + "'" })
    if (-not $words.Success) { It 'the relay has no list of status words yet' -Pending { } }
    else { It 'the status words are the ones of the relay' {
        $mine = @([regex]::Matches([regex]::Match($js, '(?s)const STATUS = \{(.*?)\n  \};').Groups[1].Value, "(\w+): \{ word: '([^']+)'") | ForEach-Object { "$($_.Groups[1].Value)=$($_.Groups[2].Value)" } | Sort-Object)
        Assert-Equal ($mine -join ', ') (@([regex]::Matches($list, "(\w+)\s*=\s*'([^']+)'") | ForEach-Object { "$($_.Groups[1].Value)=$($_.Groups[2].Value)" } | Sort-Object) -join ', ')
    } }
    if (-not $stages.Success) { It 'the relay has no list of stage names yet' -Pending { } }
    else { It 'the stage names are the ones of the relay' {
        $list = { param($t) @([regex]::Matches($t, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value }) -join ', ' }
        Assert-Equal (& $list ([regex]::Match($js, 'const STAGES = \[([^\]]*)\]').Groups[1].Value)) (& $list $stages.Groups[1].Value)
    } }
    # Emails and the policy record stand alone, so they carry the light colors as numbers. Their two greys are for plain white paper.
    $light = @([regex]::Matches($css, 'light-dark\((#[0-9a-f]{6}),') | ForEach-Object { $_.Groups[1].Value }) + '#e0e3e7', '#565e67'
    foreach ($n in 'Records', 'Messages') {
        $t = [IO.File]::ReadAllText("$root\Relay\Modules\Touchdown.Relay\Touchdown.$n.ps1"); $used = @([regex]::Matches($t, '(?i)#[0-9a-f]{6}\b') | ForEach-Object { $_.Value.ToLowerInvariant() } | Select-Object -Unique)
        if ('#17232b' -in $used) { It "Touchdown.$n.ps1 still has the colors from before" -Pending { }; continue }
        It "Touchdown.$n.ps1 has only colors of td.css" { foreach ($c in $used) { Assert-True ($c -in $light) "$c is not a light color of td.css" } }
    }
}

Describe 'The design tools' {
    It 'have no private path or name in them' {
        foreach ($f in @(Get-ChildItem "$root\Dev\design" -File -Recurse | Where-Object { $_.FullName -notmatch '[\\/]out[\\/]' }) + @(Get-Item "$root\Dev\Start-DevBuilder.mjs", "$root\LiveView\Shared\*")) { Assert-True ([IO.File]::ReadAllText($f.FullName) -notmatch '(?i)[a-z]:[\\/]+Users|AppData|scratch|onmicrosoft') $f.Name }
    }
    It 'have scripts without mistakes' -Skip:(-not $node) { foreach ($f in Get-ChildItem "$root\Dev\design" -Filter *.mjs -Recurse) { $said = & $node --check $f.FullName 2>&1; Assert-Equal $LASTEXITCODE 0 "$said" } }
    It 'serve the pages put together, for every case' -Skip:(-not $node) {
        $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop()
        $run = Start-Process $node -ArgumentList "`"$root\Dev\Start-DevBuilder.mjs`"", $port -PassThru -WindowStyle Hidden
        try {
            $at = "http://127.0.0.1:$port"; for ($i = 0; $i -lt 100; $i++) { try { [void](Invoke-WebRequest "$at/api/me" -TimeoutSec 1); break } catch { Start-Sleep -Milliseconds 100 } }
            $ask = { param($Path) Invoke-WebRequest "$at$Path" -SkipHttpErrorCheck -MaximumRedirection 0 -ErrorAction SilentlyContinue }; $data = { param($Path) (& $ask $Path).Content | ConvertFrom-Json }
            $page = & $ask '/parts'; Assert-Equal $page.StatusCode 200; Assert-True ($page.Content.Contains($css) -and $page.Content.Contains($js) -and $page.Content -notmatch 'td-shared-css\*/'); Assert-True ("$($page.Headers['Content-Security-Policy'])" -match "default-src 'none'")
            Assert-Equal @(Get-PageProblem ([IO.File]::ReadAllText("$root\Dev\design\parts.html")) 'parts').Count 0
            [void](& $ask '/live?case=normal'); $l = & $data '/live/data'; Assert-Equal ((@($l.runs.status) | Sort-Object -Unique) -join ' ') 'failed finished late paused progress quiet ready replaced'
            foreach ($k in 'status', 'stage', 'stagePercent', 'startedAt', 'endedAt', 'replacedBy') { foreach ($r in $l.runs) { Assert-True ($r.PSObject.Properties.Name -contains $k) $k } }; Assert-True $l.version; Assert-True ($l.trouble.PSObject.Properties.Name -contains 'caExpiresUtc')
            foreach ($c in @{ n = 'one'; many = 1 }, @{ n = 'many'; many = 40 }, @{ n = 'failed'; many = 1 }, @{ n = 'empty'; many = 0 }) { [void](& $ask "/live?case=$($c.n)"); Assert-Equal @((& $data '/live/data').runs).Count $c.many $c.n }
            [void](& $ask '/live?case=failed'); $id = (& $data '/live/data').runs[0].runId; Assert-True (-not (& $data '/live/data').runs[0].log); Assert-Equal @((& $data "/live/data?log=$id").runs[0].log).Count 27
            [void](& $ask '/live?case=many'); $w = (& $ask '/wall-data').Content; Assert-True ($w -notmatch 'contoso|serial|person|user|imagedAt|declin|@') 'no person'; $w = $w | ConvertFrom-Json; Assert-Equal (($w.PSObject.Properties.Name | Sort-Object) -join ' ') 'computers failed finished finishedToday inProgress most needsAttention pattern preProvisioned site' 'the fields of Get-TdWallBoard'; Assert-Equal ($w.computers[0].PSObject.Properties.Name -join ' ') 'name site status pre stage percent minutes sinceUtc'
            [void](& $ask '/live?case=error'); foreach ($p in '/live/data', '/metrics/data', '/wall-data', '/api/builder') { Assert-Equal (& $ask $p).StatusCode 503 $p }; Assert-Equal (& $ask '/api/me').StatusCode 200
            [void](& $ask '/live?case=out'); Assert-Equal (& $ask '/live/data').StatusCode 302
            [void](& $ask '/live?case=viewer'); Assert-Equal (& $data '/api/me').role 'viewer'; Assert-Equal (& $ask '/builder').StatusCode 302; Assert-Equal (& $ask '/metrics').StatusCode 200
            [void](& $ask '/live?case=first'); $b = & $data '/api/builder'; Assert-True $b.first; Assert-Equal @($b.versions).Count 0; Assert-Equal $b.etag ''; Assert-True $b.checklist.items
        } finally { Stop-Process -Id $run.Id -ErrorAction SilentlyContinue }
    }
}
