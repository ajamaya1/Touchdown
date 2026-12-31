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
    function script:Get-TdGroupTag { param($Device) }              # never the real Graph. See Sites.Tests.ps1
    function script:Get-TdUsage { param($DeviceId) }
    function script:Save-TdUsage { param($Usage) }
    function script:Add-TdQueueMessage { param($Queue, $Message) }
    function script:Get-TdLiveRow { param($Days) $script:Reads++; if ($script:ReadDown) { throw 'the table is down' }; if ($script:OnRead) { & $script:OnRead }; $script:Db.Values }
    function script:Get-TdChecklist { $script:List }
    $script:LiveSeconds = 0; $script:Reads = 0; $script:ReadDown = $false; $script:OnRead = $null; $script:List = $null      # 0: every request reads for itself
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
function Invoke-Function { param($Name, $Headers = $signedIn, $Query = @{}) $global:TdAnswer = $null; & "$root\LiveView\$Name\run.ps1" -Request ([pscustomobject]@{ Headers = $Headers; Query = $Query }) 2>$null; $global:TdAnswer }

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
Describe 'Many open pages at once' {
    & $off; $env:WEBSITE_AUTH_ENABLED = 'True'
    $set = { param([hashtable]$To) & $mod { param($t) foreach ($k in $t.Keys) { Set-Variable -Name $k -Value $t[$k] -Scope Script } } $To }; $reads = { & $mod { $script:Reads } }
    $clear = { foreach ($r in 'admin', 'viewer') { (& $mod { param($r) Get-TdLiveStore $r } $r).Data = $null }; & $set @{ Reads = 0; LiveSeconds = 60; ReadDown = $false; OnRead = $null; List = $null } }
    $id = [guid]::NewGuid().ToString(); [void](Send-Report 1 started 'PRIVATE no' $id)
    & $mod { param($k) $r = $script:Db.Values | Where-Object RowKey -eq $k; $r.State = 'completed'; $r.Decision = 'declined'; $r.DeclinedUtc = '2026-12-19T15:05:00Z'; $r.RecordId = 'TD-202612-0123456789ABCDEF0123'; $r.LogJson = $r.LogJson.Replace('"started"', '"declined"') } $id
    try {
        It 'reads the runs once for all of them, and still gives each the time of its own request' {
            & $clear; $a = Invoke-Function Live; $n = ($a.Body | ConvertFrom-Json).runs.Count; Assert-True ($n -gt 1); foreach ($i in 1..5) { Assert-Equal ((Invoke-Function Live).Body | ConvertFrom-Json).runs.Count $n }; Assert-Equal (& $reads) 1
            $was = ($a.Body | ConvertFrom-Json -DateKind String).serverUtc; Start-Sleep -Milliseconds 1100; Assert-True (((Invoke-Function Live).Body | ConvertFrom-Json -DateKind String).serverUtc -gt $was); Assert-Equal (& $reads) 1; Assert-True (((Invoke-Function Live).Body | ConvertFrom-Json).ageMs -ge 1100) 'and says how old it is'
        }
        It 'reads again after a moment, and after an error' {
            & $clear; [void](Invoke-Function Live); & $set @{ LiveSeconds = 0.2 }; Start-Sleep -Milliseconds 300; [void](Invoke-Function Live); Assert-Equal (& $reads) 2
            & $clear; & $set @{ ReadDown = $true }; Assert-Equal (Invoke-Function Live).StatusCode 503; & $set @{ ReadDown = $false }; Assert-Equal (Invoke-Function Live).StatusCode 200 'an error is not kept'
        }
        It 'never gives a viewer the answer of an admin, whoever asks first' {
            foreach ($order in @('admin', 'viewer'), @('viewer', 'admin')) {
                & $clear; $said = @{}; foreach ($r in $order + $order) { $said[$r] = & $mod { param($r) Get-TdLiveText -Role $r } $r }
                Assert-True ($said.admin -match 'TD-202612'); Assert-True ($said.viewer -notmatch 'TD-202612'); Assert-Equal (& $reads) 2 'one for each role'
            }
            Assert-Throws { & $mod { Get-TdLiveText -Role 'someone' } } '*'
        }
        It 'reads the open log for each request, shares it with nobody, and hides what is private' {
            & $clear; $q = @{ log = $id }; $a = (Invoke-Function Live $signedIn $q).Body; Assert-True ($a -notmatch 'PRIVATE|TD-202612') $a; $one = ($a | ConvertFrom-Json).runs | Where-Object runId -eq $id; Assert-Equal $one.log.Count 1
            Assert-True ((& $mod { param($i) Get-TdLiveText -Role admin -LogRunId $i } $id) -match 'PRIVATE no'); foreach ($r in 'admin', 'viewer') { Assert-True ((& $mod { param($r) Get-TdLiveText -Role $r } $r) -notmatch 'PRIVATE|"log"') $r }
            [void](Send-Report 2 info 'new line' $id); Assert-Equal @((((Invoke-Function Live $signedIn $q).Body | ConvertFrom-Json).runs | Where-Object runId -eq $id).log).Count 2 'the open one is fresh'; Assert-Equal (& $reads) 2
        }
        It 'shares it with requests that run side by side, and only one of them reads' {
            & $clear; $all = 1..6 | ForEach-Object -Parallel {
                Import-Module "$using:root\Relay\Modules\Touchdown.Relay"; $m = Get-Module Touchdown.Relay
                & $m { $script:LiveSeconds = 60; function script:Get-TdLiveRow { Start-Sleep -Milliseconds 700; $script:Here = 1; [pscustomobject]@{ PartitionKey = 'd'; RowKey = 'x'; DeviceName = 'PC'; Serial = 'S'; User = ''; State = 'active'; StartedUtc = '2026-12-19T15:00:00Z'; FinishedUtc = ''; LastSeenUtc = '2026-12-19T15:00:00Z'; LastSeq = 1; OsBuild = ''; ChecksJson = '[]' } }; function script:Get-TdTrouble { }; function script:Get-TdChecklist { }; $script:Here = 0 }
                $t = & $m { Get-TdLiveText -Role viewer }; "$(& $m { $script:Here }) $(($t | ConvertFrom-Json).runs[0].device)"
            } -ThrottleLimit 6
            Assert-Equal (($all | Sort-Object) -join ',') '0 PC,0 PC,0 PC,0 PC,0 PC,1 PC'; & $clear
        }
        It 'keeps nothing of a policy record' { Assert-True ((Get-Content "$root\LiveView\Record\run.ps1" -Raw) -notmatch 'Live'); Assert-Equal ((& $mod { (Get-Command Invoke-TdRecord).Definition + (Get-Command Get-TdRecordPage).Definition }) -match 'Get-TdLive|\$script:\w*(Kept|Cache)') $false }
        It 'tells the page when the checklist has no policy, and nothing when it cannot know' {
            foreach ($c in @(@{ accept = @{ mode = 'link' } }, $false), @(@{ items = @() }, $true), @(@{ accept = $null }, $true)) { & $clear; & $set @{ List = [pscustomobject]@{ Json = $c[0] } }; Assert-Equal ((Invoke-Function Live).Body -match '"noPolicy":true') $c[1] }
            & $clear; Assert-True ((Invoke-Function Live).Body -notmatch 'noPolicy') 'nothing uploaded'
            & $mod { $script:ListWas = ${function:script:Get-TdChecklist}; function script:Get-TdChecklist { throw 'no answer' } }; try { Assert-Equal (& $mod { Test-TdHasPolicy 3>$null }) $true } finally { & $mod { Set-Item function:script:Get-TdChecklist $script:ListWas } }
        }
    } finally { & $clear; & $set @{ LiveSeconds = 0 } }
}
Describe 'The page sorts out crossed messages' {
    $node = (Get-Command node -ErrorAction SilentlyContinue).Source
    It 'has a script a browser can read' -Skip:(-not $node) {
        $code = [regex]::Match((Get-Content "$root\LiveView\Page\index.html" -Raw), '(?s)<script>(.*)</script>').Groups[1].Value; Assert-True ($code.Length -gt 1000)
        $said = @($code | & $node --check - 2>&1); Assert-Equal $LASTEXITCODE 0 "$said"
    }
    It 'does not take an answer that was shared for a moment for newer than an instant update' -Skip:(-not $node) {
        $html = Get-Content "$root\LiveView\Page\index.html" -Raw; $line = [regex]::Match($html, 'const read = began - [^\r\n]+').Value; $code = [regex]::Match($html, '(?s)// <merge>.*?// </merge>').Value; Assert-True ([bool]$line)
        $ask = @"
$code
const told = [1000, 2000], R = seq => ({ runId: '1', startedUtc: 'x', state: 's' + seq, lastSeq: seq, newsSeq: seq }), have = [{ ...R(5), at: 2 }];
const load = (began, ageMs) => { const d = { ageMs }; $line return since + ' ' + mergeLoad(have, [R(4)], since)[0].state; };
console.log([load(2500, 0), load(2500, 600), load(2500, 2000), load(2500)].join(','));
"@
        Assert-Equal ($ask | & $node -) '2 s4,1 s5,0 s5,2 s4'
        foreach ($x in 'ready = linked = pushWorks = true; linkedAt = Date.now\(\); caughtUp = false;', 'if \(wasLinked && linked && caughtUp\)', 'gapTimer = setTimeout\(load, KEPT\)') { Assert-True ($html -match $x) $x }
    }
    It 'shows a computer that was set up again once, and the older setup as replaced' -Skip:(-not $node) {
        $html = Get-Content "$root\LiveView\Page\index.html" -Raw; $code = [regex]::Match($html, '(?s)const ended = r.*?const inTab = [^\r\n]*').Value
        $ask = @"
const QUIET_MIN = 10, now = () => Date.now();
$code
let no = 0; const R = (day, id, serial, user, more) => ({ runId: String(++no), deviceId: id, serial, user, device: 'PC', state: 'active', startedUtc: '2026-12-0' + day + 'T10:00:00Z', lastSeenUtc: new Date().toISOString(), checks: [], ...more });
const say = (...list) => { replaced = findReplaced(list); return list.map(r => groupOf(r)).join('+'); }, bad = { state: 'failed' }, setup = { fromSetup: true };
console.log([
  say(R(1, 'a', 'S1', 'pat', bad), R(2, 'b', 'S1', 'pat', setup)),
  say(R(1, 'a', 'S1', 'pat', bad), R(2, 'a', 'S1', 'sam', setup)),
  say(R(1, 'a', 'S1', 'pat', bad), R(2, 'a', 'S1', 'pat')),
  say(R(1, 'a', 'S1', 'pat', setup), R(2, 'a', 'S1', 'sam')),
  say(R(1, 'a', 'S1', 'pat', bad), R(2, 'b', 'S2', 'pat', setup)),
  say(R(1, 'a', '', 'pat', bad), R(2, 'b', '', 'pat', setup)),
  say(R(1, 'a', 'Default string', 'pat', bad), R(2, 'b', 'Default string', 'pat', setup)),
  say(R(5, 'a', 'S1', 'pat', { ...bad, firstSeenUtc: '2026-12-01T10:00:00Z' }), R(2, 'b', ' s1 ', 'pat', { firstSeenUtc: '2026-12-02T10:00:00Z' }))
].join(' ')); const three = [R(1, 'a', 'S1', 'x'), R(2, 'b', 'S1', 'x'), R(3, 'c', 'S1', 'x')]; say(...three); console.log(kind(three[0]) + ' ' + (replaced.get(three[0].runId) === three[2]) + ' ' + replaced.size);
"@
        $said = @($ask | & $node -); Assert-Equal $said[0] 'old+now old+now old+now now+now help+now help+now help+now old+now'; Assert-Equal $said[1] 'replaced true 2'
    }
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
    It 'puts every computer under one tab, and never hides one that is still being set up' -Skip:(-not $node) {
        $html = Get-Content "$root\LiveView\Page\index.html" -Raw
        Assert-True ($html -match "fetch\('live'[^\r\n]*AbortSignal\.timeout") 'a request that never ends must not stop the page'
        $code = [regex]::Match($html, '(?s)const ended = r.*?const inPeriod = [^\r\n]*').Value; Assert-True ([bool]$code)
        $ask = @"
const QUIET_MIN = 10, now = () => Date.now();
$code
const r = (state, min, status, more) => groupOf({ state, lastSeenUtc: new Date(Date.now() - min * 60000).toISOString(), checks: [{ status: status || 'ok' }], ...more });
const said = type => ({ closed: true, decision: { type } });
console.log([r('active', 1), r('setup', 1), r('paused', 60), r('paused', 1500), r('active', 30), r('setup', 30), r('active', 1, 'late'), r('overdue', 1), r('failed', 1), r('completed', 900, 'ok', said('accepted')), Object.keys(TABS).join('+')].join(' '));
const open1 = { state: 'active', lastSeenUtc: new Date().toISOString(), checks: [{ status: 'ok' }] }; console.log(Object.keys(TABS).filter(t => inTab(open1, t)).join('+'));
const ago = d => new Date(Date.now() - d * 864e5).toISOString(), P = (state, days, more) => [1, 7, 30].map(n => +inPeriod({ state, startedUtc: ago(20), lastSeenUtc: ago(days), checks: [], ...more }, n)).join(''); console.log([P('active', 0), P('paused', .9), P('failed', 3), P('completed', 9, { closed: true })].join(' '));
replaced = new Map([['9', {}]]); const gone = { runId: '9', state: 'failed', checks: [] }; console.log(Object.keys(TABS).filter(t => inTab(gone, t)).join('+') + '|' + Object.keys(TABS).filter(t => inTab(gone, t, 'pc')).join('+')); replaced = new Map();
console.log([r('completed', 1), r('completed', 30), r('completed', 900, 'ok', { closed: true }), r('completed', 1, 'ok', said('declined'))].join(' '));
"@
        $said = @($ask | & $node -); Assert-Equal $said[0] 'now now now help help help help help help done now+help+done'
        Assert-Equal $said[1] 'now'; Assert-Equal $said[2] '111 111 011 001'; Assert-Equal $said[3] '|done' 'an older setup of the same computer only shows in a search'; Assert-Equal $said[4] 'now help done help' 'apps done is not finished while the policy is open'
    }
    It 'shows the whole way, so device setup never looks like the end' -Skip:(-not $node) {
        $html = Get-Content "$root\LiveView\Page\index.html" -Raw
        $code = @('(?s)const ended = r.*?const inTab = [^\r\n]*', 'const needed = r[^\r\n]*', '(?s)// <journey>.*?// </journey>' | ForEach-Object { [regex]::Match($html, $_).Value }) -join "`n"
        $ask = @"
const QUIET_MIN = 10, now = () => Date.now();
$code
const item = (status, setup) => ({ name: 'x', required: true, setup, status }), apps = n => [0, 1, 2, 3].map(i => item(i < n ? 'ok' : 'waiting', true));
const j = (state, checks, more) => { const x = journey({ state, lastSeenUtc: new Date().toISOString(), checks, ...more }); return x.pct + '%:' + x.stages.map(s => s[0] + (s[1] && ' ' + s[1]) + (s[2] && ' ' + s[2])).join('/'); }, me = item('waiting', false), did = item('ok', false);
console.log([j('setup', [...apps(2), me]), j('setup', [...apps(4), me]), j('active', [...apps(4), me]), j('completed', [...apps(4), did]), j('completed', [...apps(4), did], { decision: { type: 'declined' } }), j('completed', [...apps(4), did], { decision: { type: 'accepted' } })].join('\n'));
console.log([j('setup', apps(4), { account: '' }), j('setup', apps(4), { account: 'running' }), j('active', apps(4), { account: 'done' }), j('active', apps(4), { account: '' }), j('active', apps(4), { fromSetup: false, account: '' }), j('overdue', [...apps(4), me])].join('\n'));
noPolicy = true; const w = more => { const x = journey({ state: 'completed', lastSeenUtc: new Date().toISOString(), checks: apps(4), ...more }); return [x.pct, x.say, x.stages.map(s => s[0]).slice(-2).join('+')].join('/'); }; console.log([w(), w({ closed: true }), w({ decision: { type: 'declined' } })].join(' | '));
"@
        $said = @($ask | & $node -)
        # The stages of a setup from before account setup was kept, so that stage is not there.
        Assert-Equal $said[0] '35%:Started ok Done/ESP ok Done/Apps now 2 of 4/Desktop/Verification/Policy/Complete'
        Assert-Equal $said[1] '50%:Started ok Done/ESP ok Done/Apps ok 4 of 4/Desktop now Waiting/Verification/Policy/Complete'
        Assert-Equal $said[2] '68%:Started ok Done/ESP ok Done/Apps ok 4 of 4/Desktop ok Done/Verification now 4 of 5/Policy/Complete'
        Assert-Equal $said[3] '78%:Started ok Done/ESP ok Done/Apps ok 4 of 4/Desktop ok Done/Verification ok Done/Policy now Waiting/Complete'
        Assert-Equal $said[4] '78%:Started ok Done/ESP ok Done/Apps ok 4 of 4/Desktop ok Done/Verification ok Done/Policy bad Declined/Complete'
        Assert-Equal $said[5] '100%:Started ok Done/ESP ok Done/Apps ok 4 of 4/Desktop ok Done/Verification ok Done/Policy ok Accepted/Complete ok Done'
        # Account setup shows only what is known: skipped is sure once the desktop is there.
        Assert-Equal $said[6] '56%:Started ok Done/ESP ok Done/Apps ok 4 of 4/Account setup skip/Desktop now Waiting/Verification/Policy/Complete'
        Assert-Equal $said[7] '43%:Started ok Done/ESP ok Done/Apps ok 4 of 4/Account setup now Running/Desktop/Verification/Policy/Complete'
        Assert-Equal $said[8] '74%:Started ok Done/ESP ok Done/Apps ok 4 of 4/Account setup ok Done/Desktop ok Done/Verification now 4 of 4/Policy/Complete'
        Assert-Equal $said[9] '74%:Started ok Done/ESP ok Done/Apps ok 4 of 4/Account setup skip Skipped/Desktop ok Done/Verification now 4 of 4/Policy/Complete'
        Assert-Equal $said[10] '65%:Started ok Done/Apps ok 4 of 4/Desktop ok Done/Verification now 4 of 4/Policy/Complete'
        Assert-Equal $said[11] '68%:Started ok Done/ESP ok Done/Apps ok 4 of 4/Desktop ok Done/Verification bad 4 of 5/Policy/Complete'
        Assert-Equal $said[12] '91/Apps and sign-ins are done. The window is not closed yet./Verification+Complete | 100/Everything is done./Verification+Complete | 78/The person said no to the policy./Policy+Complete'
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
