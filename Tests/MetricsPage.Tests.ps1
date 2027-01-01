# The Metrics page: what it adds up, and that names from computers stay text. What the server sends is tested in Metrics.Tests.ps1. Run with PowerShell 7.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"
$node = (Get-Command node -ErrorAction SilentlyContinue).Source
$html = [IO.File]::ReadAllText("$root\LiveView\Metrics\index.html"); $code = [regex]::Match($html, '(?s)<script>/\*td-shared-js\*/(.*)</script>').Groups[1].Value; $sums = [regex]::Match($code, '(?s)// <sums>.*?// </sums>').Value
function Invoke-Page { param([string]$Ask) $said = @("$sums`n$data`n$Ask" | & $node -); Assert-Equal $LASTEXITCODE 0 "$said"; $said -join "`n" }
$data = @'
const run = more => ({ day: 0, done: 1, site: 0, maker: 0, model: 0, min: 40, down: null, up: null, stages: [10, 20], answer: 'a', issues: [], apps: [], ...more });
const d = { days: 7, today: '2026-12-30', policy: true, replaced: 0, stages: ['Device setup', 'Apps'], sites: ['Austin', 'Lyon'], makers: ['Contoso'], models: ['Book 5'], apps: ['Zoom', 'VPN'], issues: ['VPN did not install', 'Setup failed'], setups: [
  run({ min: 30, down: 100, up: 10, apps: [[0, 2, 0], [1, 9, 0]] }), run({ min: 40, down: 200, up: 20.4, stages: [12, null], apps: [[0, 4, 0], [1, null, 1]], issues: [0], answer: 'd' }), run({ min: 500, site: 1, day: 3, down: 7.5, up: 1, model: -1 }), run({ done: 0, min: null, site: -1, issues: [0, 1], answer: '', stages: [null, null] })] };
'@

Describe 'The Metrics page' {
    It 'loads nothing, never writes HTML, and has both marks of the shared parts' {
        Assert-True ($html -notmatch '(?i)<script[^>]+src|<link|https?://|url\(|@import|innerHTML|outerHTML|insertAdjacentHTML|document\.write|eval\(|DOMParser|setAttribute\(.on')
        foreach ($k in 'css', 'js') { Assert-Equal ([regex]::Matches($html, "/\*td-shared-$k\*/").Count) 1 $k }; Assert-True ($code -match "td\.header\('metrics', early\.me\)")
    }
    It 'asks for the numbers and the role before the rest of the page is there, for the period picked last time' -Skip:(-not $node) {
        $head = [regex]::Match($html, '(?s)<script id="early">(.*?)</script>'); Assert-True ($head.Success -and $head.Index -lt $html.IndexOf('<style>')) 'before the styles'
        $ask = { param($Kept) "$("const said = []; globalThis.localStorage = { getItem: () => $Kept }; globalThis.fetch = async (u, o) => { said.push(u + ' ' + o.cache); throw 1; };`n$($head.Groups[1].Value)`nconsole.log(said.join(', '));" | & $node -)" }
        $kept = { param($V, $Until = 'Date.now() + 9e5') "JSON.stringify({ v: $V, until: $Until })" }; $is = { param($n) "metrics/data?days=$n no-store, api/me no-store" }
        Assert-Equal (& $ask 'null') (& $is 7); Assert-Equal (& $ask (& $kept "'30'")) (& $is 30); Assert-Equal (& $ask (& $kept '1')) (& $is 1)
        Assert-Equal (& $ask (& $kept "'30'" '5')) (& $is 7) 'too old'; foreach ($x in "'7&all=1'", '99', 'null') { Assert-Equal (& $ask (& $kept $x)) (& $is 7) $x }; Assert-Equal (& $ask "'{'") (& $is 7)
        Assert-True ($html.Contains('String(early.days) === String(want) ? first : null; first = null;') -and $html.Contains('{ seconds: more === true ? 30 : 60, began }')) 'used once, and only for the same period'
    }
    It 'has a script a browser can read' -Skip:(-not $node) { Assert-True ($sums.Length -gt 1000); $said = @([IO.File]::ReadAllText("$root\LiveView\Shared\td.js") + $code | & $node --check - 2>&1); Assert-Equal $LASTEXITCODE 0 "$said" }
    It 'adds up the boxes, for all sites and for one' -Skip:(-not $node) {
        $box = "const b = s => [s.here.length, s.done.length, s.typical, s.time, s.timed, s.fine, s.stuck, s.longest && s.longest.name].join(' ');"
        Assert-Equal (Invoke-Page "$box console.log([b(sums(d, '')), b(sums(d, 0)), b(sums(d, -1))].join(';'));") '4 3 40 190 3 2 1 Apps;2 2 35 35 2 1 0 Apps;1 0   0 0 1 ' 'one night does not change the typical duration'
    }
    It 'adds up the panels, and says how many computers each number rests on' -Skip:(-not $node) {
        $s = Invoke-Page "console.log(JSON.stringify(sums(d, '')));" | ConvertFrom-Json
        Assert-Equal (($s.issues | ForEach-Object { "$($_.name) $($_.n)" }) -join ';') 'VPN did not install 2;Setup failed 1'; Assert-Equal (($s.stages | ForEach-Object { "$($_.name) $([Math]::Round($_.t, 1)) $($_.n)" }) -join ';') 'Device setup 10.7 3;Apps 20 2'
        Assert-Equal (($s.apps | ForEach-Object { "$($_.name) $($_.t) $($_.n) $($_.bad)" }) -join ';') 'VPN 9 1 1;Zoom 3 2 0'; Assert-Equal (($s.models | ForEach-Object { "$($_.name) $($_.t) $($_.n)" }) -join ';') 'Book 5 35 2;Unknown 500 1'
        Assert-Equal (($s.sites | ForEach-Object { "$($_.site) $($_.n)/$($_.all) $($_.t) $($_.bad)" }) -join ';') '0 2/2 35 1;1 1/1 500 0;-1 0/1  1'
        Assert-Equal (($s.days | ForEach-Object n) -join '') '00001002'; Assert-Equal (($s.week | ForEach-Object n) -join '') '0020001' 'Wednesday and Sunday'
    }
    It 'adds up the network and the policy answers' -Skip:(-not $node) {
        Assert-Equal (Invoke-Page "const t = x => [x.site, mbps(x.down), mbps(x.up), mbps(x.low), x.n].join(' '); console.log([...speeds(d.setups, true).map(t), ...speeds(d.setups, false).map(t)].join(';'));") '0 150 Mbps 15 Mbps 100 Mbps 2;1 7.5 Mbps 1 Mbps 7.5 Mbps 1; 103 Mbps 10 Mbps 7.5 Mbps 3'
        Assert-Equal (Invoke-Page "console.log(answers(d.setups, r => r.model).map(x => [x.name, x.all, x.yes, x.no, x.open].join(' ')).join(';'));") '0 2 1 1 0;-1 1 1 0 0;All 3 2 1 0'
    }
    It 'compares with the period before only when the relay sends it' -Skip:(-not $node) {
        $ask = "const c = (b, days = 7, site = '') => { const x = compare({ ...d, days, before: b }, site, sums(d, site)); return ['done', 'time', 'fine'].map(k => x[k] ? (x[k].trend || '-') + ':' + (x[k].more || '') : '').join('|'); };"
        Assert-Equal (Invoke-Page "$ask console.log(c({ all: 4, finished: 1, minutes: 45, fine: 1 }));") 'rise:2 more than the 7 days before|fall:5 min less than the 7 days before|rise:Up from 25% in the 7 days before'
        Assert-Equal (Invoke-Page "$ask console.log(c({ all: 4, finished: 3, minutes: 40, fine: 3 }, 1));") '-:The same as the 24 hours before|-:The same as the 24 hours before|fall:Down from 75% in the 24 hours before'
        Assert-Equal (Invoke-Page "$ask console.log([c(undefined), c({ all: 0 }), c({ all: 4, finished: 3, minutes: 1, fine: 1, sites: {} }, 7, 0)].join(' '));") '|| || ||'; Assert-Equal (Invoke-Page "$ask console.log(c({ all: 9, sites: { 0: { all: 2, finished: 3, minutes: null, fine: 1 } } }, 7, 0));") 'fall:1 fewer than the 7 days before|-:|-:The same as the 7 days before'
    }
    It 'manages without any setup' -Skip:(-not $node) { Assert-Equal (Invoke-Page "const s = sums({ ...d, setups: [] }, ''); console.log([s.typical, s.longest, s.issues.length, speeds([], true).length, answers([], r => r).length, mins(null), mins(0.4), mins(59.6), mins(125)].join('|'));") '||0|0|0|No data|less than 1 min|1 h 0 min|2 h 5 min' }
}
