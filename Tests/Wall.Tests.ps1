# The page of the wall display: totals only, whatever the server answers. The totals themselves are tested with the relay. Run with PowerShell 7.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"
$node = (Get-Command node -ErrorAction SilentlyContinue).Source
$html = [IO.File]::ReadAllText("$root\LiveView\Wall\index.html"); $code = [regex]::Match($html, '(?s)<script>/\*td-shared-js\*/(.*)</script>').Groups[1].Value; $plain = [regex]::Match($code, '(?s)// <wall>.*?// </wall>').Value
function Invoke-Page { param([string]$Ask) $said = @("$plain`n$Ask" | & $node -); Assert-Equal $LASTEXITCODE 0 "$said"; $said -join "`n" }

Describe 'The page of the wall display' {
    It 'loads nothing, never writes HTML, and has both marks of the shared parts' {
        Assert-True ($html -notmatch '(?i)<script[^>]+src|<link|https?://|url\(|@import|innerHTML|outerHTML|insertAdjacentHTML|document\.write|eval\(|DOMParser|setAttribute\(.on')
        foreach ($k in 'css', 'js') { Assert-Equal ([regex]::Matches($html, "/\*td-shared-$k\*/").Count) 1 $k }
    }
    It 'has a script a browser can read' -Skip:(-not $node) { Assert-True ($plain.Length -gt 1000); $said = @([IO.File]::ReadAllText("$root\LiveView\Shared\td.js") + $code | & $node --check - 2>&1); Assert-Equal $LASTEXITCODE 0 "$said" }
    It 'asks only for the totals, every 15 seconds, and never for instant updates' {
        Assert-Equal (([regex]::Matches($code, 'td\.ask\(([^,)]+)') | ForEach-Object { $_.Groups[1].Value }) -join ' ') "'api/me' 'tv-code' TV ? 'tv-data' : 'wall-data'" 'who you are only for the button, and the code only on a TV'
        Assert-True ($code -notmatch 'WebSocket|EventSource|negotiate|\bfetch\(|XMLHttpRequest|td\.header'); Assert-True ($code -match 'let next = 15;')
    }
    It 'takes only the allowed fields, by name' -Skip:(-not $node) {
        $bad = @'
const n = { inProgress: 1, needsAttention: 0, finishedToday: 2 };
const d = { ...n, typicalMinutes: 47, typicalFrom: 9, preProvisioned: 'SECRET', device: 'SECRET', message: 'SECRET', runs: [{ device: 'SECRET' }], stages: [{ name: 'Apps', count: 3, device: 'SECRET' }, { name: 'SECRET', count: 9 }, null, 'SECRET'],
  sites: [{ name: 'Lyon', ...n, serial: 'SECRET' }, { name: ' Austin ', ...n }, { name: 'SECRET@contoso.example', ...n }, { name: 'SECRET, Texas', ...n }, { name: { a: 'SECRET' }, ...n }, { name: 'SECRET'.repeat(9), ...n }, { ...n }, { name: 'other', ...n }, 'SECRET', null, { name: 'Chicago', inProgress: 'SECRET', needsAttention: -4, finishedToday: 1e99 }] };
console.log(JSON.stringify(read(d)));
'@
        $said = Invoke-Page $bad; Assert-True ($said -notmatch 'SECRET') $said; $r = $said | ConvertFrom-Json
        Assert-Equal ($r.PSObject.Properties.Name -join ' ') 'inProgress needsAttention finishedToday prep typical from stages sites'
        Assert-Equal (($r.sites | ForEach-Object { "$($_.name) $($_.inProgress) $($_.needsAttention) $($_.finishedToday)" }) -join ';') 'Austin 1 0 2;Chicago 0 0 999999;Lyon 1 0 2;Other 6 0 12'
        Assert-Equal (($r.stages | ForEach-Object { "$($_.name) $($_.count)" }) -join ';') 'Started 0;Device setup 0;Apps 3;Account setup 0;Desktop 0;Checklist 0;Policy 0'
    }
    It 'shows no duration from fewer than 3 computers, and takes nothing that is not the answer it expects' -Skip:(-not $node) {
        Assert-Equal (Invoke-Page "const of = n => { const r = read({ inProgress: 0, finishedToday: 0, typicalMinutes: 47, typicalFrom: n }); return r.typical + ' ' + r.from; }; console.log([of(0), of(2), of(3), of('3')].join(';'));") '0 0;0 0;47 3;0 0'
        Assert-Equal (Invoke-Page "console.log([null, [], 'x', 4, {}, { message: 'x' }, { inProgress: '1', finishedToday: 1 }].map(x => String(read(x))).join());") ((@('null') * 7) -join ',')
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
    It 'is dark, and light when the address says so' { Assert-True ($html -match '<html lang="en" class="wall" data-theme="dark">'); Assert-True ($code -match "asked\.get\('theme'\) === 'light'") }
}
