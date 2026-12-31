# Instant updates (Azure SignalR). Run with PowerShell 7. Uses the pretend SignalR in Dev, never the real one.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"; . "$root\Dev\New-TestCertificate.ps1"
Set-StrictMode -Off
$oldPath = $env:PSModulePath; $env:PSModulePath = "$root\Relay\Modules;$oldPath"
Import-Module "$root\Relay\Modules\Touchdown.Relay" -Force
$pki = New-TestIntunePki; $mod = Get-Module Touchdown.Relay
& $mod {
    $script:Db = @{}
    function script:Get-TdDevice { param($DeviceId) [pscustomobject]@{ deviceName = 'LDRY-1'; serialNumber = 'SN1' } }
    function script:Get-TdRun { param($DeviceId, $RunId) $script:Db["$DeviceId$RunId"] }
    function script:Save-TdRun { param($Run) $script:Db["$($Run.PartitionKey)$($Run.RowKey)"] = $Run }
    function script:Get-TdWebhook { }
    function script:Get-TdUsage { param($DeviceId) }
    function script:Save-TdUsage { param($Usage) }
    function script:Add-TdQueueMessage { param($Queue, $Message) }
    function script:Get-TdLiveRun { param($Days, $LogRunId) ConvertTo-TdLiveRun @($script:Db.Values) $LogRunId }
    function script:Read-TdConfigBlob { param($Name) }              # no access list yet, so everyone signed in is a viewer. See Access.Tests.ps1
}
function Reset-Push { & $mod { $script:PushPausedUntil = [DateTime]::MinValue } }
function Test-Paused { & $mod { $script:PushPausedUntil -gt [DateTime]::UtcNow } }
$runId = [guid]::NewGuid().ToString()
function Send-Report {
    param($Seq, $Type = 'info', $Detail = '', $Run = $runId)
    $events = @(foreach ($n in $Seq) { @{ seq = $n; type = $Type; timeUtc = '2026-12-19T15:05:00Z'; itemId = ''; status = ''; detail = $Detail } })
    Invoke-TdIngest $pki.DeviceHeader (@{ schema = 1; runId = $Run; startedUtc = '2026-12-19T15:00:00Z'; user = 'jdoe@x.com'; items = @(@{ id = 'a'; name = 'Item A'; required = $true }); events = $events } | ConvertTo-Json -Depth 5) $pki.Ca 3>$null
}

# A stand-in for what Azure Functions gives a function, so the real run.ps1 files can be tested.
if (-not ('HttpResponseContext' -as [type])) { Add-Type 'public class HttpResponseContext { public object StatusCode {get;set;} public object Body {get;set;} public string ContentType {get;set;} public System.Collections.IDictionary Headers {get;set;} }' }
function global:Push-OutputBinding { param($Name, $Value) $global:TdAnswer = $Value }
$me = '11111111-1111-1111-1111-111111111111'
$signedIn = @{ 'x-ms-client-principal-id' = $me; 'x-ms-client-principal' = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((@{ auth_typ = 'aad'; claims = @(@{ typ = 'http://schemas.microsoft.com/identity/claims/objectidentifier'; val = $me }) } | ConvertTo-Json -Depth 4))) }
function Invoke-Function { param($Name, $Headers = $signedIn) $global:TdAnswer = $null; & "$root\LiveView\$Name\run.ps1" -Request ([pscustomobject]@{ Headers = $Headers; Query = @{} }) 2>$null; $global:TdAnswer }

$probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop()
$at = "http://localhost:$port"
$service = Start-ThreadJob -FilePath "$root\Dev\Start-DevSignalR.ps1" -ArgumentList $port, 'http://page.test'
for ($i = 0; $i -lt 100; $i++) { try { [void](Invoke-RestMethod "$at/dev/status" -TimeoutSec 1); break } catch { Start-Sleep -Milliseconds 100 } }
function Set-Service { param($Word) [void](Invoke-RestMethod -Method Post "$at/dev/$Word") }
$off = { $env:TOUCHDOWN_SIGNALR = $null; $env:IDENTITY_ENDPOINT = $null; $env:IDENTITY_HEADER = $null }
$on = { $env:TOUCHDOWN_SIGNALR = $at; $env:IDENTITY_ENDPOINT = "$at/msi"; $env:IDENTITY_HEADER = 'x'; Reset-Push }

function Connect-Page {
    param($Ticket)
    $seat = Invoke-RestMethod -Method Post ($Ticket.url.Replace('/client/?', '/client/negotiate?') + '&negotiateVersion=1') -Headers @{ Authorization = "Bearer $($Ticket.accessToken)" }
    $ws = [Net.WebSockets.ClientWebSocket]::new()
    [void]$ws.ConnectAsync("$($Ticket.url.Replace('http:', 'ws:'))&id=$($seat.connectionToken)&access_token=$($Ticket.accessToken)", [Threading.CancellationToken]::None).Wait(5000)
    Send-Raw $ws '{"protocol":"json","version":1}'; Assert-Equal (Read-Raw $ws) '{}'
    $ws
}
function Send-Raw { param($Socket, $Text) [void]$Socket.SendAsync([ArraySegment[byte]][Text.Encoding]::UTF8.GetBytes("$Text$([char]0x1e)"), 'Text', $true, [Threading.CancellationToken]::None).Wait(5000) }
function Read-Raw {
    <# The next message. The service also says '{"type":6}' every 10 seconds to keep the line open. That is not a message. #>
    param($Socket)
    do {
        $b = [byte[]]::new(65536); $r = $Socket.ReceiveAsync([ArraySegment[byte]]$b, [Threading.CancellationToken]::None); if (-not $r.Wait(5000)) { throw 'Nothing arrived.' }
        $said = [Text.Encoding]::UTF8.GetString($b, 0, $r.Result.Count).TrimEnd([char]0x1e)
    } while ($said -eq '{"type":6}')
    $said
}

try {
Describe 'Instant updates are off' {
    & $off
    It 'takes reports and shows the page exactly as before' {
        Assert-Equal (Send-Report 1).StatusCode 200; Assert-True (-not (Test-Paused))
        $env:WEBSITE_AUTH_ENABLED = 'True'
        Assert-Equal (Invoke-Function Page).Headers['Content-Security-Policy'] "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
        Assert-True ((Invoke-Function Live).Body -notmatch '"push"') 'the page must not look for SignalR'
        Assert-Equal (Invoke-Function Negotiate).StatusCode 404
    }
    It 'only accepts a real SignalR address, or this computer' {
        foreach ($bad in 'nonsense', 'http://x.service.signalr.net', 'https://evil.example', 'https://x.service.signalr.net.evil.example', 'http://localhost.evil.example') { $env:TOUCHDOWN_SIGNALR = $bad; Assert-True ($null -eq (Get-TdPushEndpoint)) $bad }
        $env:TOUCHDOWN_SIGNALR = 'https://x.service.signalr.net/'; Assert-Equal (Get-TdPushEndpoint) 'https://x.service.signalr.net'
        Assert-True ((Get-TdPageHeader)['Content-Security-Policy'].Contains("connect-src 'self' https://x.service.signalr.net wss://x.service.signalr.net;"))
        Assert-True ((Get-TdPageHeader)['Referrer-Policy'] -eq 'same-origin')      # with no-referrer Azure's sign-in refuses the ticket request
    }
}
Describe 'Who may listen' {
    & $on
    It 'gives no ticket without sign-in, or when sign-in is switched off' {
        $env:WEBSITE_AUTH_ENABLED = 'True'; Assert-Equal (Invoke-Function Negotiate @{}).StatusCode 401
        $env:WEBSITE_AUTH_ENABLED = 'False'; Assert-Equal (Invoke-Function Negotiate).StatusCode 401
        $env:WEBSITE_AUTH_ENABLED = 'True'
    }
    It 'gives a signed-in person a ticket, and never the identity token' {
        $a = Invoke-Function Negotiate; Assert-Equal $a.StatusCode 200; Assert-Equal $a.Headers['Cache-Control'] 'no-store'
        $t = $a.Body | ConvertFrom-Json; Assert-Equal $t.url "$at/client/?hub=touchdown"; Assert-True ($t.accessToken -like 'ticket-*'); Assert-True ($a.Body -notmatch 'dev-identity')
        Assert-True ((Invoke-Function Live).Body -match '"push":true')
    }
    It 'says so when SignalR is down, without details' { Set-Service down; $a = Invoke-Function Negotiate; Set-Service up; Assert-Equal $a.StatusCode 503; Assert-True ($a.Body -notmatch 'localhost') }
}
Describe 'Pushing a change' {
    & $on
    It 'sends the new state and only the new log lines, once each' {
        $page = Connect-Page (Get-TdLiveTicket)
        try {
            [void](Send-Report 2, 3); $m = (Read-Raw $page | ConvertFrom-Json).arguments[0]
            Assert-Equal $m.run.runId $runId; Assert-Equal $m.run.lastSeq 3; Assert-Equal $m.previousSeq 1; Assert-Equal ($m.log.seq -join ',') '2,3'; Assert-Equal $m.run.checks[0].name 'Item A'
            [void](Send-Report 3); [void](Send-Report @()); [void](Send-Report 4 completed)      # a repeat and a heartbeat send nothing
            $m = (Read-Raw $page | ConvertFrom-Json).arguments[0]; Assert-Equal $m.run.lastSeq 4; Assert-Equal $m.run.state 'completed'
        } finally { $page.Dispose() }
    }
    It 'sends device setup and desktop lines, with the part they belong to and the total' {
        $page = Connect-Page (Get-TdLiveTicket); $other = [guid]::NewGuid().ToString()
        try {
            [void](Send-Report 1 setup -Run $other); [void](Send-Report 2 info 'Google Chrome is installing. (Log: C:\x\AppWorkload.log)' $other); [void](Send-Report 3 started -Run $other)
            $m = @(1..3 | ForEach-Object { (Read-Raw $page | ConvertFrom-Json).arguments[0] })
            Assert-Equal (($m | ForEach-Object { "$($_.log.seq) $($_.log.phase) $($_.run.logTotal)" }) -join ',') '1 setup 1,2 setup 2,3 desktop 3'
        } finally { $page.Dispose() }
    }
    It 'asks storage for the number the page needs to tell old from new' { Assert-True ((Get-Content "$root\Relay\Modules\Touchdown.Relay\Touchdown.Relay.psm1" -Raw) -match '\$select=[\w,]*\bLastSeq,NewsSeq\b') }
    It 'never sends health lines, and does not call them missed news' {
        $page = Connect-Page (Get-TdLiveTicket); $other = [guid]::NewGuid().ToString(); $health = 'Health: processor 40%, memory 60% used, 100 GB disk free.'
        try {
            [void](Send-Report 1 setup -Run $other); [void](Send-Report 2, 3 info $health $other); [void](Send-Report 4 info 'Chrome is installing.' $other)
            $m = @(1..2 | ForEach-Object { (Read-Raw $page | ConvertFrom-Json).arguments[0] })
            Assert-Equal (($m | ForEach-Object { "$($_.previousSeq) $($_.log.seq) $($_.run.newsSeq) $($_.run.lastSeq) $($_.run.logTotal)" }) -join ',') '0 1 1 1 1,1 4 4 4 4'
            $run = & $mod { param($r) @($script:Db.Values | Where-Object RowKey -eq $r)[0] } $other; Assert-Equal @((ConvertTo-TdLiveRun $run $other).log).Count 4 'storage still has the health lines'
        } finally { $page.Dispose() }
    }
    It 'reads a row from before the news number was kept' { Assert-Equal (Get-TdNewsSeq ([pscustomobject]@{ LastSeq = 7 })) 7; Assert-Equal (Get-TdNewsSeq $null) 0 }
    It 'hangs up on a page that tries to send' {
        $page = Connect-Page (Get-TdLiveTicket)
        try { Send-Raw $page '{"type":1,"target":"run","arguments":[]}'; Assert-True ((Read-Raw $page) -match '"type":7') } finally { $page.Dispose() }
    }
    It 'fits in one Azure message for a normal checklist' {
        $items = @((Get-Content "$root\touchdown.json" -Raw | ConvertFrom-Json).items | ForEach-Object { @{ id = $_.id; name = $_.name; required = $true; status = 'ok'; timeUtc = '2026-12-19T15:05:00Z' } })
        $run = [pscustomobject]@{ RowKey = $runId; DeviceName = 'LAPTOP-1234567'; Serial = '1234-5678-9012-3456'; User = 'first.last@company.example'; State = 'active'; StartedUtc = '2026-12-19T15:00:00Z'; FinishedUtc = ''; LastSeenUtc = '2026-12-19T15:05:00Z'; LastSeq = 9; OsBuild = '26100.1'
            ChecksJson = (ConvertTo-Json @($items)); LogJson = '[{"seq":9,"timeUtc":"2026-12-19T15:05:00Z","type":"check","itemId":"teams","status":"ok","detail":""}]' }
        $size = (ConvertTo-TdLivePush $run 8 | ConvertTo-Json -Depth 8 -Compress).Length; Assert-True ($size -lt 2048) "It is $size characters. Azure counts every 2 KB."
    }
}
Describe 'SignalR trouble never hurts a report' {
    It 'saves the report when SignalR is down, then leaves it alone for a minute' {
        & $on; Set-Service down; Assert-Equal (Send-Report 5).StatusCode 200; Set-Service up; Assert-True (Test-Paused)
        Assert-Equal (& $mod { param($r) @($script:Db.Values | Where-Object RowKey -eq $r)[0].LastSeq } $runId) 5
    }
    It 'gives up quickly when SignalR never answers, and only once' {
        & $on; Set-Service slow; $w = [Diagnostics.Stopwatch]::StartNew()
        try { Assert-Equal (Send-Report 6).StatusCode 200; Assert-True ($w.Elapsed.TotalSeconds -lt 5) "took $($w.Elapsed.TotalSeconds) s"; $w.Restart(); Assert-Equal (Send-Report 7).StatusCode 200; Assert-True ($w.Elapsed.TotalSeconds -lt 1) } finally { Set-Service up }
    }
    It 'survives when the identity cannot be read' { & $on; & $mod { $script:Tokens = @{} }; $env:IDENTITY_ENDPOINT = $null; Assert-Equal (Send-Report 8).StatusCode 200 }
    It 'sends nothing when somebody else saved the status first' {
        & $on; $page = Connect-Page (Get-TdLiveTicket); $other = [guid]::NewGuid().ToString()
        & $mod { $script:Keep = ${function:Save-TdRun}; function script:Save-TdRun { throw [Data.DBConcurrencyException]::new('Another request saved the live status first.') } }
        try { Assert-Equal (Send-Report 1 -Run $other).StatusCode 503 } finally { & $mod { Set-Item function:script:Save-TdRun $script:Keep } }
        try { [void](Send-Report 1 -Run $other); $m = (Read-Raw $page | ConvertFrom-Json).arguments[0]; Assert-Equal "$($m.previousSeq) $($m.log.seq)" '0 1' 'only the saved try is sent' } finally { $page.Dispose() }
    }
    It 'asks for a retry because of the queue, never because of SignalR' {
        & $on; $other = [guid]::NewGuid().ToString(); $page = Connect-Page (Get-TdLiveTicket)
        & $mod { $script:Keep = ${function:Add-TdQueueMessage}; function script:Add-TdQueueMessage { throw 'the queue is down' } }
        try { Assert-Throws { Send-Report 1 -Run $other } '*the queue is down*'; Assert-Equal (Read-Raw $page | ConvertFrom-Json).arguments[0].run.lastSeq 1 } finally { & $mod { Set-Item function:script:Add-TdQueueMessage $script:Keep }; $page.Dispose() }
        Set-Service down; try { Assert-Equal (Send-Report 1, 2 -Run $other).StatusCode 200 } finally { Set-Service up }
    }
    It 'still fails the report when storage fails, so the device tries again' {
        & $on; & $mod { $script:Keep = ${function:Save-TdRun}; function script:Save-TdRun { throw 'storage is down' } }
        try { Assert-Throws { Send-Report 9 } '*storage is down*' } finally { & $mod { Set-Item function:script:Save-TdRun $script:Keep } }
    }
}
Describe 'The page sorts out crossed messages' {
    $node = (Get-Command node -ErrorAction SilentlyContinue).Source
    It 'ignores repeats and old news, fills gaps, and lets storage win' -Skip:(-not $node) {
        $html = Get-Content "$root\LiveView\Page\index.html" -Raw
        $code = [regex]::Match($html, '(?s)// <merge>.*?// </merge>').Value; Assert-True ([bool]$code)
        $checks = @'
const is = (a, b, why) => { if (JSON.stringify(a) !== JSON.stringify(b)) { console.log(why + ': got ' + JSON.stringify(a)); process.exit(1); } };
const R = (id, lastSeq, more) => ({ runId: id, startedUtc: '2026-01-0' + id, state: 's' + lastSeq, lastSeq, newsSeq: lastSeq, ...more });
const M = (prev, seq, id = '1') => ({ previousSeq: prev, run: R(id, seq), log: [{ seq }] });
const seqs = r => r.log.map(e => e.seq);
let have = mergeLoad([], [R('1', 2, { log: [{ seq: 1 }, { seq: 2 }] })], 0), r;
r = mergePush(have, M(2, 3), 1); is([r.runs[0].state, seqs(r.runs[0]), r.gap], ['s3', [1, 2, 3], false], 'next');
r = mergePush(r.runs, M(2, 3), 2); is([r.runs[0].state, seqs(r.runs[0]), r.gap], ['s3', [1, 2, 3], false], 'repeat');
r = mergePush(r.runs, M(4, 5), 3); is([r.runs[0].state, r.gap], ['s5', true], 'gap');
r = mergePush(r.runs, M(3, 4), 4); is([r.runs[0].state, seqs(r.runs[0]), r.gap], ['s5', [1, 2, 3, 4, 5], false], 'late');
is(mergeLoad(r.runs, [R('1', 4, { log: [{ seq: 3 }, { seq: 4 }] })], 2).map(x => [x.state, seqs(x)]), [['s5', [3, 4, 5]]], 'a slow load must not undo news');
is(mergeLoad(r.runs, [R('1', 4)], 4).map(x => [x.state, 'log' in x]), [['s4', false]], 'storage wins otherwise');
r = mergePush(r.runs, M(0, 1, '2'), 5); is([r.runs.map(x => x.runId), r.gap], [['2', '1'], false], 'new run on top');
is(mergePush(have, M(6, 7, '3'), 1).gap, true, 'unknown run part way');
is(mergeLoad(r.runs, [R('1', 5)], 4).length, 2, 'keep a run that appeared during a load'); is(mergeLoad(r.runs, [R('1', 5)], 5).length, 1, 'drop a run storage no longer has');
is(joinLog(Array.from({ length: 600 }, (_, i) => ({ seq: i + 1 })), [{ seq: 601 }]).length, 600, 'log limit');
is(mergePush([R('1', 2)], M(2, 5), 1).gap, false, 'health lines in between are not a gap');
const busy = joinLog([{ seq: 1, detail: 'Chrome finished installing.' }], Array.from({ length: 700 }, (_, i) => ({ seq: i + 2, detail: 'Health: fine' })));
is([busy.length, busy[0].seq, busy[300].seq], [301, 1, 701], 'health lines go before real news');
console.log('good');
'@
        Assert-Equal ("$code`n$checks" | & $node -) 'good'
    }
    It 'puts every computer under one tab, and all of them under Last 7 days' -Skip:(-not $node) {
        $html = Get-Content "$root\LiveView\Page\index.html" -Raw
        Assert-True ($html -match "fetch\('live'[^\r\n]*AbortSignal\.timeout") 'a request that never ends must not stop the page'
        $code = [regex]::Match($html, '(?s)const ended = r.*?const inTab = [^\r\n]*').Value; Assert-True ([bool]$code)
        $ask = @"
const QUIET_MIN = 10, now = () => Date.now();
$code
const r = (state, min, status, more) => groupOf({ state, lastSeenUtc: new Date(Date.now() - min * 60000).toISOString(), checks: [{ status: status || 'ok' }], ...more });
const said = type => ({ closed: true, decision: { type } });
console.log([r('active', 1), r('setup', 1), r('paused', 60), r('paused', 1500), r('active', 30), r('setup', 30), r('active', 1, 'late'), r('overdue', 1), r('failed', 1), r('completed', 900, 'ok', said('accepted')), Object.keys(TABS).join('+')].join(' '));
const open1 = { state: 'active', lastSeenUtc: new Date().toISOString(), checks: [{ status: 'ok' }] }; console.log(Object.keys(TABS).filter(t => inTab(open1, t)).join('+'));
console.log([r('completed', 1), r('completed', 30), r('completed', 900, 'ok', { closed: true }), r('completed', 1, 'ok', said('declined'))].join(' '));
"@
        $said = @($ask | & $node -); Assert-Equal $said[0] 'now now now help help help help help help done now+help+done+all'
        Assert-Equal $said[1] 'now+all'; Assert-Equal $said[2] 'now help done help' 'apps done is not finished while the policy is open'
    }
    It 'shows the whole way, so device setup never looks like the end' -Skip:(-not $node) {
        $html = Get-Content "$root\LiveView\Page\index.html" -Raw
        $code = @('(?s)const ended = r.*?const inTab = [^\r\n]*', 'const needed = r[^\r\n]*', '(?s)// <journey>.*?// </journey>' | ForEach-Object { [regex]::Match($html, $_).Value }) -join "`n"
        $ask = @"
const QUIET_MIN = 10, now = () => Date.now();
$code
const item = (status, setup) => ({ name: 'x', required: true, setup, status }), apps = n => [0, 1, 2, 3].map(i => item(i < n ? 'ok' : 'waiting', true));
const j = (state, checks, more) => { const x = journey({ state, lastSeenUtc: new Date().toISOString(), checks, ...more }); return x.at + ' ' + x.pct + '%:' + x.steps.map(s => s[2]).join('/'); }, me = item('waiting', false), did = item('ok', false);
console.log([j('setup', [...apps(2), me]), j('setup', [...apps(4), me]), j('active', [...apps(4), me]), j('completed', [...apps(4), did]), j('completed', [...apps(4), did], { decision: { type: 'declined' } }), j('completed', [...apps(4), did], { decision: { type: 'accepted' } })].join(' | '));
"@
        Assert-Equal ($ask | & $node -) '0 37%:2 of 4/To do/To do/To do | 1 62%:Done/Waiting/To do/To do | 2 75%:Done/Done/4 of 5/To do | 3 87%:Done/Done/Done/Waiting | 3 87%:Done/Done/Done/Declined | 4 100%:Done/Done/Done/Done'
    }
    It 'loads nothing from another site' { Assert-True ((Get-Content "$root\LiveView\Page\index.html" -Raw) -notmatch '(?i)<script[^>]+src|<link|https?://') }
}
Describe 'The Azure plan' {
    $t = Get-Content "$root\Azure\azuredeploy.json" -Raw | ConvertFrom-Json -AsHashtable -Depth 60
    $extra = @($t.resources | Where-Object { $_.condition })
    It 'adds SignalR only when asked, and starts on Free' {
        Assert-Equal $t.parameters.liveUpdates.defaultValue $false; Assert-Equal $t.parameters.liveUpdatesSku.defaultValue 'Free_F1'
        Assert-Equal $extra.Count 3; foreach ($r in $extra) { Assert-Equal $r.condition "[parameters('liveUpdates')]" }
        foreach ($r in $t.resources | Where-Object { -not $_.condition }) { Assert-True (($r | ConvertTo-Json -Depth 40) -notmatch "variables\('signalr'\)|signalrRoles") $r.type }
        Assert-True ($t.variables.signalrSettings -like "*if(parameters('liveUpdates'),*, createArray())]")
    }
    It 'has no access keys, listens only, and one narrow right per app' {
        $s = $extra | Where-Object type -eq 'Microsoft.SignalRService/signalR'; Assert-Equal $s.properties.disableLocalAuth $true; Assert-Equal $s.properties.features[0].value 'Serverless'; Assert-True ($s.properties.cors.allowedOrigins -notcontains '*')
        $rights = $t.variables.signalrRoles; Assert-Equal ($rights[0].actions -join ',') 'Microsoft.SignalRService/SignalR/hub/send/action'; Assert-True (-not ($rights[1].actions -match 'send|write|\*')); Assert-True ($rights[1].actions -contains 'Microsoft.SignalRService/SignalR/auth/accessKey/action') 'the real service refuses its own tickets with 403 without this'
    }
    It 'leaves the device certificate rule alone' { $relay = $t.resources | Where-Object { $_.type -eq 'Microsoft.Web/sites' -and $_.name -eq "[variables('relay')]" }; Assert-Equal $relay.properties.clientCertEnabled $true; Assert-Equal $relay.properties.clientCertMode 'Required' }
    It 'only uses names that exist' {
        $text = Get-Content "$root\Azure\azuredeploy.json" -Raw
        foreach ($m in [regex]::Matches($text, "(variables|parameters)\('(\w+)'\)")) { Assert-True ($t[$m.Groups[1].Value].ContainsKey($m.Groups[2].Value)) $m.Value }
        foreach ($m in [regex]::Matches($text, '"(\[[^"]*\])"')) { $x = $m.Groups[1].Value -replace "'[^']*'"; Assert-Equal ($x.Split('(').Count) ($x.Split(')').Count) $m.Value; Assert-Equal ($x.Split('[').Count) ($x.Split(']').Count) $m.Value }
    }
}
} finally {
    $service | Stop-Job -PassThru | Remove-Job -Force
    & $off; $env:WEBSITE_AUTH_ENABLED = $null; $env:PSModulePath = $oldPath
    Remove-Item function:global:Push-OutputBinding -ErrorAction SilentlyContinue; Remove-Variable TdAnswer -Scope Global -ErrorAction SilentlyContinue
}
