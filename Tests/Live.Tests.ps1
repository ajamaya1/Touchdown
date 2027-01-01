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
    function script:Get-TdRun { param($DeviceId, $RunId, [switch]$Small) if ($DeviceId -ne 'relay') { $script:Db["$DeviceId$RunId"] } }
    function script:Edit-TdRun { param($DeviceId, $RunId, $Change, $ETag) $r = $script:Db["$DeviceId$RunId"]; foreach ($k in $Change.Keys) { $r | Add-Member -NotePropertyName $k -NotePropertyValue $Change[$k] -Force } }
    function script:Save-TdRun { param($Run) if ($Run.PartitionKey -ne 'relay') { $script:Db["$($Run.PartitionKey)$($Run.RowKey)"] = $Run } }
    function script:Get-TdWebhook { }
    function script:Get-TdGroupTag { param($Device) }              # never the real Graph. See Sites.Tests.ps1
    function script:Get-TdUsage { param($DeviceId) }
    function script:Save-TdUsage { param($Usage) }
    function script:Add-TdQueueMessage { param($Queue, $Message) }
    function script:Get-TdLiveRow { param($Days, $Select) if ($Select -cne $script:ListKeys) { $script:Reads++ }; if ($script:ReadDown) { throw 'the table is down' }; if ($script:OnRead) { & $script:OnRead }; $script:Db.Values }
    function script:Get-TdWaitingRow { }          # see Metrics.Tests.ps1
    function script:Get-TdChecklist { $script:List }
    $script:LiveSeconds = 0; $script:Reads = 0; $script:ReadDown = $false; $script:OnRead = $null; $script:List = $null      # 0: every request reads for itself
    # One viewer. Without a list nobody gets in. See Access.Tests.ps1
    function script:Read-TdConfigBlob { param($Name, $Container) if ($Name -eq 'access.json') { [pscustomobject]@{ Json = @{ people = @(@{ name = 'me@x.com'; id = '11111111-1111-1111-1111-111111111111'; kind = 'user'; role = 'viewer' }) }; ETag = '"1"' } } }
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
            & $clear; [void](Invoke-Function Live); & $set @{ LiveSeconds = 0.2; LiveMaxSeconds = 0.2 }; Start-Sleep -Milliseconds 300; [void](Invoke-Function Live); Assert-Equal (& $reads) 2; & $set @{ LiveMaxSeconds = 30 }
            & $clear; & $set @{ ReadDown = $true }; $no = Invoke-Function Live; Assert-Equal $no.StatusCode 503; Assert-True ($no.Body -notmatch 'waiting') 'a real error is none to wait for'; & $set @{ ReadDown = $false }; Assert-Equal (Invoke-Function Live).StatusCode 200 'an error is not kept'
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
                & $m { $script:LiveSeconds = 60; function script:Get-TdLiveRow { Start-Sleep -Milliseconds 700; $script:Here = 1; [pscustomobject]@{ PartitionKey = 'd'; RowKey = 'x'; DeviceName = 'PC'; Serial = 'S'; User = ''; State = 'active'; StartedUtc = '2026-12-19T15:00:00Z'; FinishedUtc = ''; LastSeenUtc = '2026-12-19T15:00:00Z'; LastSeq = 1; OsBuild = ''; ChecksJson = '[]' } }; function script:Get-TdWaitingRow { }; function script:Get-TdTrouble { }; function script:Get-TdChecklist { }; $script:Here = 0 }
                $t = & $m { Get-TdLiveText -Role viewer }; "$(& $m { $script:Here }) $(($t | ConvertFrom-Json).runs[0].device)"
            } -ThrottleLimit 6
            Assert-Equal (($all | Sort-Object) -join ',') '0 PC,0 PC,0 PC,0 PC,0 PC,1 PC'; & $clear
        }
        It 'shares a list that took long to make for longer, but never more than half a minute' {
            $s = & $mod { Get-TdLiveStore viewer }; $set0 = { param($Took, $Ago) $r = [DateTime]::UtcNow.AddSeconds(-$Ago); $s.Data.FromUtc = $r.AddSeconds(-$Took); $s.Data.ReadyUtc = $r }
            & $clear; & $set @{ LiveSeconds = 2.5 }; [void](Invoke-Function Live)
            # How long it took, how long ago it was ready, and if it has to be read again.
            foreach ($c in @(0.1, 2, $false), @(0.1, 4, $true), @(2, 9, $false), @(2, 11, $true), @(40, 29, $false), @(40, 31, $true)) { & $set0 $c[0] $c[1]; & $set @{ Reads = 0 }; Assert-Equal (Invoke-Function Live).StatusCode 200; Assert-Equal (& $reads) ([int]$c[2]) "$c" }
        }
        It 'gives the last list at once while one request makes the new one, each role its own, and still checks everybody' {
            & $clear; foreach ($r in 'admin', 'viewer') { [void](& $mod { param($r) Get-TdLiveText -Role $r } $r) }
            $a = & $mod { Get-TdLiveStore admin }; $v = & $mod { Get-TdLiveStore viewer }; $age = { param($Seconds) foreach ($s in $a, $v) { $s.Data.ReadyUtc = [DateTime]::UtcNow.AddSeconds(-$Seconds); $s.Data.FromUtc = $s.Data.ReadyUtc } }
            & $set @{ Reads = 0; LiveSeconds = 2.5; WaitSeconds = 0.2 }; [void]$a.Gate.Wait(0); [void]$v.Gate.Wait(0); $a.MakingUtc = $v.MakingUtc = [DateTime]::UtcNow          # somebody is making both
            try {
                & $age 60; $w = [Diagnostics.Stopwatch]::StartNew(); $said = @{}; foreach ($r in 'admin', 'viewer') { $said[$r] = & $mod { param($r) Get-TdLiveText -Role $r } $r }; Assert-True ($w.ElapsedMilliseconds -lt 2000) 'at once'
                Assert-True ($said.admin -match 'TD-202612'); Assert-True ($said.viewer -notmatch 'TD-202612'); Assert-True (($said.viewer | ConvertFrom-Json).ageMs -ge 60000) 'and says how old it is'
                Assert-Equal (Invoke-Function Live).StatusCode 200; Assert-Equal (Invoke-Function Live @{}).StatusCode 401 'nobody gets the last list without signing in'
                $no = '22222222-2222-2222-2222-222222222222'; $other = @{ 'x-ms-client-principal-id' = $no; 'x-ms-client-principal' = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((@{ auth_typ = 'aad'; claims = @(@{ typ = 'http://schemas.microsoft.com/identity/claims/objectidentifier'; val = $no }) } | ConvertTo-Json -Depth 4))) }
                Assert-Equal (Invoke-Function Live $other).StatusCode 403 'and not without being on the list'
                # Too old, or none at all: a short wait, and then "try again". Nobody else starts the same work.
                & $age 121; Assert-Equal (Invoke-Function Live).StatusCode 503; $v.Data = $null; $no = Invoke-Function Live; Assert-Equal $no.StatusCode 503; Assert-Equal ($no.Body | ConvertFrom-Json).waiting $true 'the page waits for it'; Assert-Equal (& $reads) 0
                $v.MakingUtc = [DateTime]::UtcNow.AddSeconds(-301); Assert-Equal (Invoke-Function Live).StatusCode 200 'one that hangs does not stop the page for good'; Assert-Equal (& $reads) 1
            } finally { [void]$a.Gate.Release(); [void]$v.Gate.Release(); & $set @{ WaitSeconds = 10 } }
        }
        It 'never gives the last list for who may see what' {
            $code = "$(Get-Content "$root\Relay\Modules\Touchdown.Relay\*.ps*1" -Raw)"; $uses = @([regex]::Matches($code, 'Get-TdSharedList ([$'']\w+)').ForEach({ $_.Groups[1].Value }))
            Assert-True ($uses -ccontains '$name') 'the live list'; Assert-Equal @($uses | Where-Object { $_ -cnotin '$name', "'Wall", "'Metrics" }).Count 0 'only lists of setups, and the numbers of Metrics'; Assert-True ($code -cmatch "Get-TdShared '?Tvs") 'the list of TVs is never an old one'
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
    $node = (Get-Command node -ErrorAction SilentlyContinue).Source; $html = Get-Content "$root\LiveView\Page\index.html" -Raw; $kit = Get-Content "$root\LiveView\Shared\td.js" -Raw
    # Named parts of the page, with the shared parts in front, as text for node.
    function Get-TdPageCode([string[]]$Part) {
        $line = @{ join = '(?s)async function join\(\) \{.*?\r?\n\}'; fresh = "(?s)function fresh\(\) \{.*?\r?\n\}"; model = '(?s)function model\(r\) \{.*?\r?\n\}'; needed = '(?s)const needed = r.*?const way = r[^\r\n]*'; took = '(?s)const endOf = r.*?const long = r[^\r\n]*'; text = '(?s)const OWN = .*?function logText\(e, r\) \{.*?\r?\n\}'; about = '(?s)function about\(e\) \{.*?\r?\n\}'; split = '(?s)function splitSource\(run\) \{.*?\r?\n\}'; script = 'const SCRIPT = [^\r\n]*'; app = 'const APP = [^\r\n]*'; time = 'const byTime = [^\r\n]*'; draw = '(?s)let drawnAt = 0.*?function draw\(\)[^\r\n]*'; stop = '(?s)function stop\(p\) \{.*?\r?\n\}'; push = '(?s)function onPush\(m\) \{.*?\r?\n\}'; load = '(?s)async function load\(\) \{.*?\r?\n\}'; unlink = '(?s)function unlink\(\) \{.*?\r?\n\}' }
        $out = foreach ($p in $Part) { $rx = if ($line[$p]) { $line[$p] } else { "(?s)// <$p>.*?// </$p>" }; $m = [regex]::Match($html, $rx); Assert-True $m.Success "the page has no part $p"; $m.Value }
        $kit + "`nconst { el, STATUS } = td; let sites = false, byNumber = new Map(), noPolicy = false, records = true;`n" + ($out -join "`n") + "`n"
    }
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
    It 'shows a computer that was set up again once, and the older setup as replaced, also with an older relay' -Skip:(-not $node) {
        $ask = (Get-TdPageCode needed, older, tabs) + @'
let no = 0; const R = (day, id, serial, user, more) => ({ runId: String(++no), deviceId: id, serial, user, device: 'PC', state: 'active', startedUtc: '2026-12-0' + day + 'T10:00:00Z', lastSeenUtc: new Date().toISOString(), checks: [], ...more });
const say = (...list) => sorted(list).map(groupOf).join('+'), bad = { state: 'failed' }, setup = { fromSetup: true };
console.log([
  say(R(1, 'a', 'S1', 'pat', bad), R(2, 'b', 'S1', 'pat', setup)),
  say(R(1, 'a', 'S1', 'pat', bad), R(2, 'a', 'S1', 'sam', setup)),
  say(R(1, 'a', 'S1', 'pat', bad), R(2, 'a', 'S1', 'pat')),
  say(R(1, 'a', 'S1', 'pat', setup), R(2, 'a', 'S1', 'sam')),
  say(R(1, 'a', 'S1', 'pat', bad), R(2, 'b', 'S2', 'pat', setup)),
  say(R(1, 'a', '', 'pat', bad), R(2, 'b', '', 'pat', setup)),
  say(R(1, 'a', 'Default string', 'pat', bad), R(2, 'b', 'Default string', 'pat', setup)),
  say(R(5, 'a', 'S1', 'pat', { ...bad, firstSeenUtc: '2026-12-01T10:00:00Z' }), R(2, 'b', ' s1 ', 'pat', { firstSeenUtc: '2026-12-02T10:00:00Z' }))
].join(' ')); const three = sorted([R(1, 'a', 'S1', 'x'), R(2, 'b', 'S1', 'x'), R(3, 'c', 'S1', 'x')]); console.log(three.map(r => r.status + ':' + (r.replacedBy === three[2].runId)).join(' '));
// The relay of today says it itself: its word counts, also when the page would think otherwise.
console.log(say(R(1, 'a', 'S1', 'pat', { status: 'replaced', replacedBy: 'x' }), R(2, 'b', 'S9', 'pat', { status: 'quiet' }), R(3, 'c', 'S8', 'x', { status: 'ready', state: 'setup' })));
console.log(say(R(1, 'a', 'S1', 'pat', { status: 'quiet' }), R(2, 'b', 'S2', 'pat', bad), R(3, 'c', 'S3', 'pat')));          // half of them from the newer relay
'@
        $said = @($ask | & $node -); Assert-Equal $said[0] 'old+now old+now old+now now+now help+now help+now help+now old+now'; Assert-Equal $said[1] 'replaced:true replaced:true progress:false'; Assert-Equal $said[2] 'old+help+now'; Assert-Equal $said[3] 'help+help+now'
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
is(mergePush([{ ...have[0], stageTimes: { Apps: 'a' } }], M(2, 3), 1).runs[0].stageTimes, { Apps: 'a' }, 'an instant update has no times of the stages, so they stay');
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
    It 'shows computers as rows that open, never as boxes' {
        Assert-True ($html -notmatch "'pc'|'pc |pickView|CARDS") 'no boxes and no switch'; Assert-True ($html -match "'aria-expanded': String\(on\)"); Assert-True ($html -match 'busyLine\(r\)\]') 'a closed row says what goes on'
    }
    It 'stops the clock while a computer waits in its box, and leaves the time it was off out of the duration' -Skip:(-not $node) {
        $ask = (Get-TdPageCode needed, older, tabs, took) + @'
const t0 = Date.now(), at = h => new Date(t0 - h * 36e5).toISOString(), r = more => long({ startedAt: at(75), lastSeenUtc: at(0), checks: [], status: 'progress', ...more });
console.log([r({ preProvisioned: true, status: 'ready', preparedAt: at(74.499) }), r({ preProvisioned: false, awayMinutes: 4320 }), r({ status: 'finished', preProvisioned: false, endedAt: at(1), awayMinutes: 4320 }), r({ status: 'finished', preProvisioned: false, endedAt: at(74) }), r({ preProvisioned: true, status: 'ready', preparedAt: at(99) }), r({ preProvisioned: false, awayMinutes: 9999 })].join('|'));
'@
        Assert-Equal ($ask | & $node -) '30 min|3 h 0 min|2 h 0 min|1 h 0 min|3 d 3 h|less than 1 min'
    }
    It 'puts every computer under one tab, and never hides one that is still being set up' -Skip:(-not $node) {
        Assert-True ($html -match "td\.ask\(question\(") 'a request that never ends must not stop the page'; Assert-True ($kit -match 'AbortSignal\.timeout') 'td.ask gives up'
        $ask = (Get-TdPageCode needed, older, tabs) + @'
const T = Object.keys(td.TABS), one = x => sorted([x])[0], R = (state, min, status, more) => one({ runId: '1', state, startedUtc: new Date(Date.now() - 3e6).toISOString(), lastSeenUtc: new Date(Date.now() - min * 60000).toISOString(), checks: [{ status: status || 'ok' }], ...more }), r = (...a) => groupOf(R(...a));
const said = type => ({ closed: true, decision: { type } }), half = { checks: [{ status: 'waiting' }] };
console.log([r('active', 1), r('setup', 1), r('paused', 60), r('paused', 1500), r('active', 30), r('setup', 30, '', half), r('active', 1, 'late'), r('overdue', 1), r('failed', 1), r('completed', 900, 'ok', said('accepted')), T.join('+')].join(' '));
console.log(T.filter(t => inTab(R('active', 1), t)).join('+'));
const ago = d => new Date(Date.now() - d * 864e5).toISOString(), P = (state, days, more) => [1, 7, 30].map(n => +inPeriod(one({ runId: '1', state, startedUtc: ago(20), lastSeenUtc: ago(days), checks: [], ...more }), n)).join(''); console.log([P('active', 0), P('paused', .9), P('failed', 3), P('completed', 9, { closed: true })].join(' '));
const gone = { status: 'replaced' }; console.log(T.filter(t => inTab(gone, t)).join('+') + '|' + T.filter(t => inTab(gone, t, 'pc')).join('+'));
console.log([r('completed', 1), r('completed', 30), r('completed', 900, 'ok', { closed: true }), r('completed', 1, 'ok', said('declined'))].join(' '));
// B12: everything is installed and the computer waits for its person. That is not trouble, however long it takes.
console.log(R('setup', 600).status + ' ' + r('setup', 600) + ' | ' + R('setup', 600, '', half).status);
console.log(one({ runId: '1', status: 'progress', state: 'completed', decision: { type: 'declined' }, checks: [] }).status);
// Pre-provisioned: only while nobody is known for the computer, and the period never hides it.
const box = more => ({ runId: '1', status: 'ready', state: 'setup', startedUtc: ago(20), lastSeenUtc: ago(12), checks: [], ...more }); console.log([{}, { user: 'pat' }, { about: { email: 'pat@contoso.example' } }].map(m => groupOf(one(box(m)))).join(' ') + ' ' + inPeriod(one(box()), 1));
// The relay decides. Only a relay from before preProvisioned leaves it to the page.
console.log([{ preProvisioned: true }, { preProvisioned: false }, { preProvisioned: false, user: 'pat' }, {}].map(m => groupOf(one(box(m)))).join(' '));
'@
        $said = @($ask | & $node -); Assert-Equal $said[0] 'now prep now help help help help help help done now+prep+help+done'
        Assert-Equal $said[1] 'now'; Assert-Equal $said[2] '111 111 011 001'; Assert-Equal $said[3] '|done' 'an older setup of the same computer only shows in a search'; Assert-Equal $said[4] 'now help done help' 'apps done is not finished while the policy is open'
        Assert-Equal $said[5] 'ready prep | quiet'; Assert-Equal $said[6] 'declined'; Assert-Equal $said[7] 'prep now now true'; Assert-Equal $said[8] 'prep now now prep'
    }
    It 'says the maker of a computer once' -Skip:(-not $node) {
        $ask = (Get-TdPageCode model) + "`nconsole.log([['HP', 'HP EliteBook 840'], ['HP Inc.', 'HP EliteBook'], ['HP', 'HPE Server'], ['Dell Inc.', 'Latitude 5450'], ['LENOVO', 'ThinkPad T14'], ['HP', ''], ['', 'Book 5']].map(([manufacturer, model_]) => model({ about: { manufacturer, model: model_ } })).join('|'));"
        Assert-Equal ($ask | & $node -) 'HP EliteBook 840|HP EliteBook|HP HPE Server|Dell Latitude 5450|Lenovo ThinkPad T14|HP|Book 5'
    }
    It 'shows the whole way, so device setup never looks like the end' -Skip:(-not $node) {
        $ask = (Get-TdPageCode needed, older, tabs, journey) + @'
const item = (status, setup) => ({ name: 'x', required: true, setup, status }), apps = n => [0, 1, 2, 3].map(i => item(i < n ? 'ok' : 'waiting', true)), at = new Date().toISOString();
const J = (state, checks, more) => journey(sorted([{ runId: '1', state, startedUtc: at, lastSeenUtc: at, checks, ...more }])[0]);
const j = (...a) => { const x = J(...a); return x.percent + '%:' + x.steps.map(s => s.name + (s.state && ' ' + s.state) + (s.text && ' ' + s.text)).join('/'); }, me = item('waiting', false), did = item('ok', false);
console.log([j('setup', [...apps(2), me]), j('setup', [...apps(4), me]), j('active', [...apps(4), me]), j('completed', [...apps(4), did]), j('completed', [...apps(4), did], { decision: { type: 'declined' } }), j('completed', [...apps(4), did], { decision: { type: 'accepted' } })].join('\n'));
console.log([j('setup', apps(4), { account: '' }), j('setup', apps(4), { account: 'running' }), j('active', apps(4), { account: 'done' }), j('active', apps(4), { account: '' }), j('active', apps(4), { fromSetup: false, account: '' }), j('overdue', [...apps(4), me])].join('\n'));
noPolicy = true; const w = more => { const x = J('completed', apps(4), more); return [x.percent, x.say, x.steps.map(s => s.name).slice(-2).join('+')].join('/'); }; console.log([w(), w({ closed: true }), w({ decision: { type: 'declined' } })].join(' | ')); noPolicy = false;
// The stage and the percent of the relay win. A failed app marks Apps, not the stage the computer is in.
console.log(j('active', [...apps(3), me], { status: 'progress', stage: 'Policy', stagePercent: 81 })); console.log(j('failed', [...apps(3), did], { status: 'failed', stage: 'Checklist', stagePercent: 70, now: { wrong: [{ name: 'x', what: 'failed' }] } }));
'@
        $said = @($ask | & $node -)
        # The stages of a setup from before account setup was kept, so that stage is not there.
        Assert-Equal $said[0] '35%:Started done Done/Device setup done Done/Apps on 2 of 4/Desktop/Checklist/Policy/Finished'
        Assert-Equal $said[1] '50%:Started done Done/Device setup done Done/Apps done 4 of 4/Desktop on Waiting/Checklist/Policy/Finished'
        Assert-Equal $said[2] '68%:Started done Done/Device setup done Done/Apps done 4 of 4/Desktop done Done/Checklist on 4 of 5/Policy/Finished'
        Assert-Equal $said[3] '78%:Started done Done/Device setup done Done/Apps done 4 of 4/Desktop done Done/Checklist done Done/Policy on Waiting/Finished'
        Assert-Equal $said[4] '78%:Started done Done/Device setup done Done/Apps done 4 of 4/Desktop done Done/Checklist done Done/Policy on Declined/Finished' 'it waits for an answer, nothing failed'
        Assert-Equal $said[5] '100%:Started done Done/Device setup done Done/Apps done 4 of 4/Desktop done Done/Checklist done Done/Policy done Accepted/Finished done Done'
        # Account setup shows only what is known: skipped is sure once the desktop is there.
        Assert-Equal $said[6] '56%:Started done Done/Device setup done Done/Apps done 4 of 4/Account setup/Desktop on Waiting/Checklist/Policy/Finished'
        Assert-Equal $said[7] '43%:Started done Done/Device setup done Done/Apps done 4 of 4/Account setup on Running/Desktop/Checklist/Policy/Finished'
        Assert-Equal $said[8] '74%:Started done Done/Device setup done Done/Apps done 4 of 4/Account setup done Done/Desktop done Done/Checklist on 4 of 4/Policy/Finished'
        Assert-Equal $said[9] '74%:Started done Done/Device setup done Done/Apps done 4 of 4/Account setup Skipped/Desktop done Done/Checklist on 4 of 4/Policy/Finished'
        Assert-Equal $said[10] '65%:Started done Done/Apps done 4 of 4/Desktop done Done/Checklist on 4 of 4/Policy/Finished'
        Assert-Equal $said[11] '68%:Started done Done/Device setup done Done/Apps done 4 of 4/Desktop done Done/Checklist on 4 of 5/Policy/Finished'
        Assert-Equal $said[12] '91/Apps and sign-ins are done. The window is not closed yet./Checklist+Finished | 100/Everything is done./Checklist+Finished | 78/The person declined the policy./Policy+Finished'
        Assert-Equal $said[13] '81%:Started done Done/Device setup done Done/Apps done 3 of 4/Desktop done Done/Checklist done Done/Policy on Waiting/Finished'
        Assert-Equal $said[14] '70%:Started done Done/Device setup done Done/Apps stop 3 of 4, 1 failed/Desktop done Done/Checklist on 4 of 5/Policy/Finished'
    }
    It 'says what to do with a pre-provisioned computer, and why pre-provisioning failed' -Skip:(-not $node) {
        $ask = (Get-TdPageCode needed, older, tabs, words) + @'
const at = new Date(Date.now() - 864e5 * 5).toISOString(), c = (name, status, setup) => ({ name, status, required: true, setup }), R = more => lines({ runId: '1', state: 'setup', status: 'ready', preProvisioned: true, startedAt: at, lastSeenUtc: at, checks: [c('7-Zip', 'ok', true), c('OneDrive', 'waiting', false)], ...more }).list.map(x => x.name + '=' + x.text + (x.why ? ' (' + x.why + ')' : '')).join('|');
console.log([R({ preBy: 'windows' }), R({ preBy: 'touchdown' }), R({}), R({ preBy: 'windows', resealedAt: at }).replace(/\d+(:\d+)?/g, '0'), R({ status: 'failed', preProvisioned: false, preFailed: 'It broke.' })].join('\n'));
'@
        $said = @($ask | & $node -); Assert-Equal $said[0] 'Press Reseal=Pre-provisioning is done'; Assert-Equal $said[1] 'Press Reseal=Pre-provisioning is done, worked out by Touchdown'; Assert-Equal $said[2] 'Everything is installed=Waiting for sign-in'
        Assert-True ($said[3] -match '^Resealed on \w+ 0, (0, )?0 [AP]M=Waiting to be handed out$') $said[3]; Assert-Equal $said[4] 'Pre-provisioning=Failed (It broke.)' 'not the steps of the person'
    }
    It 'never says that device setup is done when pre-provisioning failed' -Skip:(-not $node) {
        $ask = (Get-TdPageCode needed, older, tabs, journey, forward) + @'
const r = { runId: '1', state: 'setup', status: 'failed', stage: 'Apps', stagePercent: 36, fromSetup: true, account: '', preFailed: 'It broke.', checks: [{ name: '7-Zip', status: 'ok', required: true, setup: true }] };
console.log(journey(r).say + '\n' + journey({ ...r, status: 'ready', preFailed: undefined, stage: 'Desktop' }).say);
const steps = x => journey(x).steps.map(s => [s.name, s.state, s.text].filter(Boolean).join(' ')).join('/'); console.log(steps(r)); console.log(steps({ ...r, stage: 'Device setup', stagePercent: 18 }));
console.log([{ ...r, preFailed: '', status: 'progress', stagePercent: 56 }, { ...r, preFailed: '', status: 'progress' }, r, { ...r, preFailed: '', status: 'progress', stagePercent: 30 }].map(forward).join(' '));
'@
        $said = @($ask | & $node -); Assert-Equal $said[0] 'Pre-provisioning failed. 1 of 1 apps installed.'; Assert-Equal $said[1] 'Device setup is done. Next, the person reaches the desktop.'
        Assert-Equal $said[2] 'Started done Done/Device setup done Done/Apps stop 1 of 1/Account setup/Desktop/Checklist/Policy/Finished' 'nothing after the red step'
        Assert-Equal $said[3] 'Started done Done/Device setup stop Failed/Apps/Account setup/Desktop/Checklist/Policy/Finished'
        Assert-Equal $said[4] '56 56 36 36' 'a page that was open goes back to the failed step'
    }
    It 'writes the same card with and without the new fields' -Skip:(-not $node) {
        $ask = (Get-TdPageCode needed, older, tabs, words) + @'
const at = new Date().toISOString(), c = (name, status, required = true) => ({ name, status, required, setup: true }), R = more => sorted([{ runId: '1', state: 'active', startedUtc: at, lastSeenUtc: at, checks: [], ...more }])[0];
const say = r => { const l = lines(r); return JSON.stringify(Object.values(l).flat().filter(x => x && x.name).map(x => x.name + '=' + x.text + (x.why ? ' (' + x.why + ')' : ''))); };
const two = { checks: [c('Company Portal', 'waiting'), c('7-Zip', 'waiting')] };
console.log(say(R(two))); console.log(say(R({ ...two, status: 'progress', stage: 'Apps', now: { doing: [{ name: 'Company Portal (whole computer)', what: 'downloading', percent: 40 }], wrong: [], more: 0 } })));
console.log(say(R({ state: 'failed', checks: [c('Defender', 'waiting'), c('OneDrive', 'waiting')], status: 'failed', now: { wrong: [{ name: 'Defender', what: 'failed', why: 'The installer ended with code 1603.' }] } })));
const w = (status, stage, more) => word({ status, stage, ...more }); console.log([w('progress', 'Policy'), w('progress', 'Finished'), w(td.statusOf({ status: 'ready', preProvisioned: false, user: 'Sam' }), 'Desktop'), w('late', 'Apps'), w('ready', 'Desktop'), w('failed', 'Apps', { preFailed: 'x' }), w('finished', 'Finished', { problems: true }), w('finished', 'Finished')].join('|'));
const back = m => ago(new Date(Date.now() - m * 60000).toISOString()); console.log([back(47), back(65), back(121), back(1500)].join('|'));
'@
        $said = @($ask | & $node -)
        Assert-Equal $said[0] '["Company Portal=Waiting","7-Zip=Waiting"]'; Assert-Equal $said[1] '["Company Portal (whole computer)=Downloading 40%","7-Zip=Waiting"]'
        Assert-Equal $said[2] '["Defender=Failed (The installer ended with code 1603.)","OneDrive=Not finished"]'; Assert-Equal $said[3] 'Policy|Window not closed yet|Desktop||Pre-provisioned|Pre-provisioning failed|Finished with problems|'; Assert-Equal $said[4] '47 min ago|1 h 5 min ago|2 h ago|1 d ago'
    }
    It 'does not call an installer code that means success a problem' -Skip:(-not $node) {
        $ask = (Get-TdPageCode text, script, app, time, digest) + @'
const e = (seq, detail) => ({ seq, type: 'info', timeUtc: '2026-12-19T15:0' + seq + ':00Z', detail }), run = code => ({ checks: [], log: [e(1, 'Chrome is installing.'), e(2, 'Chrome installer ended with code ' + code + '.')] });
console.log(['0', '1707', '3010', '1641', '1603', '17070'].map(c => (logText(run(c).log[1], run(c))[1] || 'fine') + '+' + digest(run(c)).apps.get('Chrome').cls).join(' '));
'@
        Assert-Equal ($ask | & $node -) 'fine+go fine+go fine+go fine+go warn+warn warn+warn'
    }
    It 'colors a log line only by what it says itself' -Skip:(-not $node) {
        $bad = 'Zoom FAILED to install.', 'Zoom FAILED to install (state 5000, error -2016345060).', 'Zoom took too long to install, so Intune stopped it.', "Script 'A' finished: Failed.", "Script 'A' ended with code 1.", 'Windows update FAILED: KB1 (0x1).', 'LAPS: Windows could NOT carry out the settings (error 0x1).', 'OneDrive did NOT work. It is closed. Trying again.',
            'Device management reported an error (HRESULT 0x1): the line of Windows.', 'Seen 3 times since 14:05 (computer time): Microsoft Entra sign-in reported an error (code 0x1).', 'Autopilot: the download of the device link failed (error, HRESULT 0x1).', 'The computer stopped without shutting down properly.'
        $warn = 'Zoom is being tried again (try 2).', 'Zoom is installed and needs a restart.', 'Zoom failed earlier. Intune will try again later.', 'Zoom installer ended with code 1603.', "Health script 'A': found a problem.", "Health script 'A': the problem is still there.", 'Intune needs a restart before it can install more apps.', 'Windows updates need a restart.', 'Nothing has moved for 15 minutes. Still waiting for: Zoom.',
            'Disk space is LOW: less than 5 GB free.', 'Secure Boot is OFF.', 'Network: NOT connected.', 'Windows Hello: setup is blocked for now (warning, code 0x1).', 'Autopilot reported a warning (HRESULT 0x1).', 'Lost the internet connection.', 'Intune could not sign in as the person yet. It keeps trying.', 'Windows Installer finished: Zoom 5.1, code 1603.'
        $ok = 'Zoom finished installing.', 'Windows App finished installing.', "Script 'A' finished: Success.", "Script 'A' ended with code 0.", "Health script 'A': fixed the problem.", "Health script 'A': all good.", 'Joining Microsoft Entra ID succeeded.', 'Setup screen, device setup: finished.', 'Windows update installed: KB1.', 'Windows Installer finished: Zoom 5.1, code 0.', 'All 4 of 4 apps are installed. Device setup is done.', 'LAPS: the password of the local administrator was saved in Microsoft Entra ID.'
        # Ordinary lines, a word of Intune that says nothing, and names that look like a verdict. null is a line that does not say, so Windows' own level may count.
        $none = 'Zoom is installing.', 'Zoom is downloading: 40% of 96.5 MB at 12.4 MB/s.', 'Zoom has downloaded (96.5 MB).', 'Zoom installer ended with code 3010.', "Script 'A' started.", "Script 'A' finished: Pending.", 'Health: processor 34%, memory 61% used, 9 GB disk free, busiest program FAILED.', 'FAILED tool NOT LOW is installing.', "Script 'Turn OFF. NOT done' started.", 'Group tag: LOW.', 'Windows update started: FAILED.',
            'Autopilot: the profile could NOT be read (error, HRESULT 0x1). This can also come in a setup that goes well.'
        $silent = 'The computer restarted at 08:00 (computer time).', 'The window is on screen.', 'Touchdown opened OneDrive for the person. It is open and loaded.', 'The computer is joined to Microsoft Entra ID.', 'Reseal was pressed.'
        $ask = (Get-TdPageCode text, script, app) + "const all = $(ConvertTo-Json @($bad, $warn, $ok, $none, $silent) -Compress); console.log(all.map(l => l.map(d => String(lineKind(d)) || '-').join()).join('\n'));"
        $said = @($ask | & $node -); $n = 0; foreach ($x in @{ l = $bad; k = 'bad' }, @{ l = $warn; k = 'warn' }, @{ l = $ok; k = 'ok' }, @{ l = $none; k = '-' }, @{ l = $silent; k = 'null' }) { $got = $said[$n++] -split ','; Assert-Equal $got.Count $x.l.Count; for ($i = 0; $i -lt $got.Count; $i++) { Assert-Equal $got[$i] $x.k $x.l[$i] } }
    }
    It 'takes the level of Windows only when the line does not say how it went, and says so on the page' -Skip:(-not $node) {
        $ask = (Get-TdPageCode text, script, app) + @'
const k = (detail, level, provider = 'P') => logText({ type: 'info', detail, raw: { level, provider } }, { checks: [] })[1] || '-', usual = 'Autopilot wrote an error (HRESULT 0x1). This can also come in a setup that goes well.';
console.log([k('Something of Windows.', 'Error'), k('Something of Windows.', 'Critical'), k('Something of Windows.', 'Warning'), k('Something of Windows.', 'Information'), k('Something of Windows.', undefined), k('Something of Intune.', 'Error', ''), k(usual, 'Error'), k('Zoom is installing.', 'Error'), k('Joining Microsoft Entra ID succeeded.', 'Warning'), k('12 settings were not accepted by Windows, in Policy.', 'Error')].join(' '));
console.log(['setup', 'started', 'resumed', 'paused', 'overdue', 'completed', 'failed', 'accepted', 'declined', 'policy', 'ticked', 'unticked', 'done', 'new'].map(type => type + '=' + (logText({ type }, { checks: [] })[1] || '-')).join(' ') + ' ' + ['ok', 'late', 'waiting', 'new'].map(status => status + '=' + (logText({ type: 'check', status }, { checks: [] })[1] || '-')).join(' '));
'@
        $said = @($ask | & $node -); Assert-Equal $said[0] 'warn warn warn - - - - - ok warn' 'never red: Windows also says error in a setup that goes well'
        Assert-Equal $said[1] 'setup=- started=- resumed=- paused=- overdue=warn completed=ok failed=bad accepted=ok declined=warn policy=- ticked=- unticked=- done=ok new=- ok=ok late=warn waiting=warn new=-'
        Assert-True ($html -match "'Windows calls this: ' \+ e\.raw\.level\.toLowerCase\(\)") 'the words say it, not only the color'
    }
    It 'shows every line of the log, without a choice that hides some' { Assert-True ($html -notmatch "Key steps|Which lines to show|Nothing here with this filter|function wanted|td\.seg\("); Assert-True ($html -match 'byTime\(r\.log\)\.reverse\(\)\.map\(line\)') }
    It 'keeps an app that failed once and then installed green, and the setup blue' -Skip:(-not $node) {
        $ask = (Get-TdPageCode text, script, app, time, digest, needed, older, tabs, journey, words, work) + @'
const at = new Date().toISOString(), c = (name, status) => ({ name, status, setup: true, required: true }), d = ['Zoom is installing.', 'Zoom FAILED to install. It broke.', 'Zoom is being tried again (try 2).', 'Zoom finished installing.'];
const r = sorted([{ runId: '1', state: 'setup', status: 'progress', stage: 'Apps', stagePercent: 30, startedAt: at, lastSeenUtc: at, checks: [c('Zoom', 'ok'), c('Teams', 'waiting')], now: { doing: [], wrong: [] }, log: d.map((detail, i) => ({ seq: i, type: 'info', timeUtc: new Date(1e12 + i * 6e4).toISOString(), detail })) }])[0];
console.log(work(r, digest(r), () => '').apps.map(a => a.name + ' ' + (a.cls || '-')).join() + ' ' + r.log.map(e => logText(e, r)[1] || '-').join() + ' ' + td.kindOfRun(r) + ' ' + journey(r).steps.map(s => (s.state || '-') + (s.kind ? ':' + s.kind : '')).join());
const s = (status, more) => journey({ ...r, status, ...more }).steps.filter(s => s.state === 'on' || s.state === 'stop').map(s => s.name + ' ' + s.state + (s.kind ? ':' + s.kind : '')).join('+');
console.log([s('late'), s('paused'), s('quiet'), s('ready', { stage: 'Desktop' }), s('progress', { state: 'completed', stage: 'Policy' }), s('failed'), s('failed', { stage: 'Checklist', now: { wrong: [{ name: 'Teams', what: 'failed' }] } })].join(' | '));
const l = { ...r, status: 'late', now: { doing: [], wrong: [{ name: 'Teams', what: 'late' }] }, log: [{ seq: 1, type: 'info', timeUtc: at, detail: 'Teams is installing.' }] }; console.log(work(l, digest(l), () => '').apps.map(a => a.name + ' ' + a.text + ' ' + a.cls).join());
'@
        $said = @($ask | & $node -); Assert-Equal $said[0] 'Zoom ok,Teams - -,bad,warn,ok go done,done,on:go,-,-,-,-'; Assert-Equal $said[1] 'Apps on:warn | Apps on:go | Apps on:warn | Desktop on:none | Policy on:go | Apps stop | Apps stop+Checklist on:idle'
        Assert-Equal $said[2] 'Teams Running late warn,Zoom Done ok'
    }
    It 'says one of five words for a setup, with the reason in a few words' -Skip:(-not $node) {
        $ask = (Get-TdPageCode needed) + [regex]::Match((Get-Content "$root\LiveView\Page\index.html" -Raw), '(?s)const rough = r =>.*?const word = r =>[^\r\n]*').Value + @'

const s = (status, more) => { const r = { status, stage: 'Apps', ...more }; return td.fiveOf(r) + ': ' + reason(r); };
console.log([s('progress'), s('progress', { stage: 'Policy' }), s('progress', { stage: 'Finished' }), s('paused'), s('ready'), s('finished'), s('finished', { problems: true }), s('late'), s('quiet'), s('declined'), s('failed'), s('failed', { preFailed: true })].join('|'));
'@
        Assert-Equal ($ask | & $node -) (@('In progress: Apps', 'In progress: Waiting for the policy', 'In progress: Window not closed yet', 'In progress: Window closed', 'Pre-provisioned: Waiting for sign-in', 'Finished: Everything is done', 'Needs attention: Not everything is done', 'Needs attention: Running late', 'Needs attention: No contact', 'Needs attention: Policy declined', 'Failed: Stopped at Apps', 'Failed: Pre-provisioning failed') -join '|')
    }
    It 'keeps the small details of a computer behind More details, closed until somebody opens them' -Skip:(-not $node) {
        $ask = @'
class Node { constructor(tag) { this.tag = tag; this.kids = []; this.at = {}; this.className = ''; this.dataset = {}; this.style = {}; } append(...k) { this.kids.push(...k); } setAttribute(k, v) { if (k === 'class') this.className = v; else this.at[k] = v; } get text() { return this.kids.map(k => k.text ?? k).join(' '); } }
globalThis.Node = Node; globalThis.document = { createElement: t => new Node(t), createElementNS: (n, t) => new Node(t) };
const keyed = (n, key) => { n.dataset.key = key; return n; };
'@ + "`n" + (Get-TdPageCode extra) + @'
const line = t => el('div', 'facts', t), say = () => { const p = extraPart('1', [line('Serial 1'), null, line('Processor 5%')]), b = p.kids[0]; return [b.tag, b.at.type, b.at['aria-expanded'], p.text].join(); };
const first = say(); extra.add('1'); console.log([first, say(), say(), extraPart('2', [line('x')]).text, extraPart('2', [null, null])].join(' | '));
'@
        Assert-Equal ($ask | & $node -) 'button,button,false,More details | button,button,true,More details Serial 1 Processor 5% | button,button,true,More details Serial 1 Processor 5% | More details | '
        Assert-True ($html -match "keyed\(el\('p', 'said', n\.say\), 'say'\), [^\r\n]*extraPart\(r\.runId, quietLines\(r, x, live\)\)") 'the sentence stays above it, always in view'; Assert-True ($html -match 'spread\.clear\(\); extra\.clear\(\);') 'nothing stays when the access ends'
    }
    It 'ends a script where the next one starts, when its result comes later' -Skip:(-not $node) {
        $ask = (Get-TdPageCode text, script, app, time, digest) + @'
const said = [[0, "Script 'A' started."], [2, "Script 'B' started."], [3, "Script 'B' ended with code 0."], [8, "Script 'A' finished: Success."], [8, "Script 'B' finished: Success."]];
const s = digest({ checks: [], log: said.map(([m, detail], i) => ({ seq: i + 1, type: 'info', timeUtc: '2026-12-19T15:0' + m + ':00Z', detail })) }).scripts;
console.log(['A', 'B'].map(n => (s.get(n).to - s.get(n).from) / 60000).join(' '));
'@
        Assert-Equal ($ask | & $node -) '2 1'
    }
    It 'does not call something a health script found a failure' -Skip:(-not $node) {
        $ask = (Get-TdPageCode text, script, app, time, digest) + @'
const run = (...said) => { const s = digest({ checks: [], log: said.map((detail, i) => ({ seq: i + 1, type: 'info', timeUtc: '2026-12-19T15:0' + i + ':00Z', detail })) }).scripts.get('A'); return s.text + '/' + s.cls; };
console.log([['found a problem'], ['found a problem', 'fixed the problem'], ['found a problem', 'the problem is still there'], ['all good']].map(l => run(...l.map(w => "Health script 'A': " + w + '.'))).join('|') + '|' + run("Script 'A' started.", "Script 'A' ended with code 1."));
'@
        Assert-Equal ($ask | & $node -) 'Found a problem/warn|Fixed a problem/ok|Not fixed/warn|All good/ok|Failed, code 1/bad'
    }
    It 'sorts and colors the lines of an old and a new Touchdown the same way' -Skip:(-not $node) {
        $pairs = @("Intune's helper is running, version 1.2.", 'Intune Management Extension is running, version 1.2.', 'Intune/'), @("Intune's helper service: running.", 'Intune Management Extension service: running.', 'Intune/'), @('Microsoft 365 apps are on the computer, version 16.0.', 'Microsoft 365 Apps are on the computer, version 16.0.', 'App/'),
            @('The computer is joined to Microsoft Entra.', 'The computer is joined to Microsoft Entra ID.', 'Computer/'), @('Joining Microsoft Entra FAILED.', 'Joining Microsoft Entra ID FAILED.', 'Computer/bad'), @('Signing in to Microsoft Entra for the computer FAILED.', 'Signing in to Microsoft Entra ID for the computer FAILED.', 'Computer/bad'),
            @('Turning off Do Not Disturb.', 'Turning off Do not disturb.', 'Person/'), @('Do Not Disturb is off.', 'Do not disturb is off.', 'Person/'), @('Do Not Disturb could NOT be turned off: x', 'Do not disturb could NOT be turned off: x', 'Person/bad'), @('Touchdown did this for them: OneDrive (try 2). It is open and loaded.', 'Touchdown opened OneDrive for the person (try 2). It is open and loaded.', 'Computer/'),
            @('Group tag: WILLOW-OFF.', 'No group tag in Intune.', 'Computer/')          # a name in capitals is not a problem
        $ask = (Get-TdPageCode text, script, app, about) + "for (const [a, b] of $(ConvertTo-Json $pairs -Compress)) console.log([a, b].map(d => { const e = { type: 'info', detail: d }; return about(e) + '/' + logText(e, { checks: [] })[1]; }).join(' '));"
        $said = @($ask | & $node -); Assert-Equal $said.Count $pairs.Count; for ($n = 0; $n -lt $pairs.Count; $n++) { Assert-Equal $said[$n] "$($pairs[$n][2]) $($pairs[$n][2])" $pairs[$n][1] }
    }
    It 'knows the lines of the new log reader by category and color, and which errors are no problem' -Skip:(-not $node) {
        $usual = 'This can also come in a setup that goes well.'
        $lines = @('The setup screen started again after the red screen.', 'Autopilot/'), @('All apps on the checklist are installed. Nobody has signed in yet.', 'App/ok'), @('The computer went into standby.', 'Windows/'), @('The computer woke up from standby after about 45 minutes.', 'Windows/'),
            @('The log where Windows writes about this no longer had its oldest events when it was read: device setup. Something can be missing here.', 'Touchdown/warn'), @('The log where Windows writes about this can be read again: device setup.', 'Touchdown/'), @('The log where Windows writes about pre-provisioning could NOT be read.', 'Windows/warn'),
            @("Autopilot: the profile could NOT be read. $usual Windows wrote: it FAILED.", 'Autopilot/'), @("Autopilot wrote an error (HRESULT 0x80180014). $usual", 'Autopilot/'), @("Seen 12 times since 14:05 (computer time): Autopilot wrote an error (HRESULT 0x80180014). $usual", 'Autopilot/'), @('Autopilot: joining FAILED.', 'Autopilot/bad'),
            @('Pre-provisioning started.', 'Autopilot/'), @('Windows says pre-provisioning FAILED (red screen): device setup failed at the apps.', 'Autopilot/bad'), @('Windows says pre-provisioning succeeded (green screen).', 'Autopilot/ok'), @('Windows measured 9 min 32 s for pre-provisioning.', 'Autopilot/'), @('Reseal was pressed.', 'Autopilot/'),
            @('Setup screen, device setup: started.', 'Autopilot/'), @('Setup screen, device setup: finished.', 'Autopilot/ok'), @('Windows update is downloading.', 'Windows/'), @('The computer restarted at 08:00 (computer time).', 'Windows/'),
            @('A setting was not accepted by Windows: ./Device/Vendor/MSFT/LAPS/Policies/Name1 (HRESULT 0x86000011).', 'Intune/warn'), @('12 settings were not accepted by Windows, in Defender, Policy (HRESULT 0x86000011). First: Name1, Name2 and more.', 'Intune/warn'), @("2 settings were not accepted by Windows, in DMClient (HRESULT 0x82AA0002). $usual First: Name1.", 'Intune/'),
            @('Seen 10 times since 14:05 (computer time): 12 settings were not accepted by Windows, in Policy (HRESULT 0x86000011). First: Name1.', 'Intune/warn')
        $ask = (Get-TdPageCode text, script, app, about) + "for (const d of $(ConvertTo-Json @($lines | ForEach-Object { $_[0] }) -Compress)) { const e = { type: 'info', detail: d }; console.log(about(e) + '/' + logText(e, { checks: [] })[1]); }"
        $said = @($ask | & $node -); Assert-Equal $said.Count $lines.Count; for ($n = 0; $n -lt $lines.Count; $n++) { Assert-Equal $said[$n] $lines[$n][1] $lines[$n][0] }
    }
    It 'takes an estimated time off the source and keeps the source' -Skip:(-not $node) {
        $ask = (Get-TdPageCode split) + @'
const r = { log: ["A. (Log: Event Viewer Microsoft-Windows-Shell-Core/Operational, event 62407, time estimated)", "B. (Log: time estimated)", "C. (Log: Touchdown's own checklist, not Windows)", "D, time estimated"].map(detail => ({ detail })) };
console.log(splitSource(r).log.map(e => [e.detail, e.source, e.guess].join('|')).join('\n'));
'@
        Assert-Equal (($ask | & $node -) -join ';') "A.|Event Viewer Microsoft-Windows-Shell-Core/Operational, event 62407|true;B.||true;C.|Touchdown's own checklist, not Windows|false;D, time estimated||"
        Assert-True ($html -match "note: e\.guess && 'estimated'") 'next to the time'; Assert-True ($html -match "e\.guess \? ' \(time estimated\)'") 'and in the file'
    }
    It 'lets the bar start again for a second pre-provisioning, and only then' -Skip:(-not $node) {
        $ask = (Get-TdPageCode forward).Replace('journey(r).percent', 'r.pct') + "const g = (pct, preparedAt, state = 'setup') => forward({ runId: 'a', pct, preparedAt, state }); console.log([g(40), g(30), g(80, 'x'), g(70, 'x'), g(20), g(15), g(60, 'y'), g(50, '', 'active')].join(' '));"
        Assert-Equal ($ask | & $node -) '40 40 80 80 20 20 60 60'
    }
    It 'shows a problem of Touchdown itself as something to look at, never as an app that failed' -Skip:(-not $node) {
        $ask = (Get-TdPageCode text, script, app, about, time, digest) + @'
for (const d of ['Touchdown had a problem with the detailed log. It carries on. Chrome FAILED to install.', 'Touchdown stopped by surprise and started again. It did NOT answer.']) { const e = { seq: 1, type: 'info', timeUtc: '2026-12-19T15:01:00Z', detail: d }, r = { checks: [], log: [e] }; console.log(about(e) + '/' + logText(e, r)[1] + '/' + digest(r).apps.size); }
'@
        Assert-Equal (@($ask | & $node -) -join ' ') 'Computer/warn/0 Computer/warn/0'
    }
    It 'says in one note what is wrong with Touchdown itself, and nothing when all is well' -Skip:(-not $node) {
        $ask = (Get-TdPageCode health) + @'
const d = n => new Date(Date.now() + n * 864e5).toISOString(), well = { history: 0, notify: 0, droppedAlerts: 0, refused: 0, refusedWhy: '', lastReportUtc: d(-.1), caExpiresUtc: d(400), checkedUtc: d(0) }, h = more => { const x = health({ ...well, ...more }); return x.bad + ':' + x.list.map(l => l[0].replace(/ since .*/, ' since')).join('+'); };
console.log([health({}).list.length, h({}), h({ refused: 3 }), h({ caExpiresUtc: d(59.5) }), h({ caExpiresUtc: d(61) }), h({ caExpiresUtc: d(.5) }), h({ caExpiresUtc: d(-1) }), h({ droppedAlerts: 1 }), h({ lastReportUtc: d(-2.9) }), h({ lastReportUtc: d(-4) }), h({ checkedUtc: d(-.04) }), h({ notify: 2, history: 1 }), health({ ...well, refused: 1, refusedWhy: 'Not in Intune.' }).list[0].join('/')].join('\n'));
'@
        Assert-Equal (($ask | & $node -) -join '|') ('0|false:|true:3 reports from computers were refused|true:A certificate ends in 59 days|false:|true:A certificate ends in less than a day|true:A certificate has ended|true:1 alert was dropped|false:|false:No computer has reported since|true:Touchdown has not checked itself since|true:2 alerts could not be sent+Some log lines could not be saved|1 report from computers was refused/Not in Intune.')
    }
    It 'draws at most four times a second, however many instant updates come' -Skip:(-not $node) {
        $ask = (Get-TdPageCode draw) + @'
let n = 0, stopped = false; function paint() { clearTimeout(waiting); waiting = 0; n++; drawnAt = performance.now(); }
const from = performance.now(), t = setInterval(() => { for (let i = 0; i < 20; i++) draw(); if (performance.now() - from > 1100) { clearInterval(t); const most = Math.floor((performance.now() - from) / 250) + 2; setTimeout(() => { const had = n; stopped = true; draw(); setTimeout(() => console.log(had >= 3 && had <= most && n === had ? 'good' : 'drawn ' + had + ' then ' + n), 300); }, 300); } }, 5);
'@
        Assert-Equal ($ask | & $node -) 'good'
    }
    It 'shows nothing more to somebody who was taken off the list, and closes the connection' -Skip:(-not $node) {
        $ask = (Get-TdPageCode unlink, stop, push, load) + @'
const box = {}, $ = id => box[id] ??= { kids: ['computer'], replaceChildren() { this.kids = []; }, append(x) { this.kids.push(x); }, removeAttribute() { } }, rows = $('rows'), gone = []; globalThis.document = { hidden: false, querySelectorAll: () => [], querySelector: s => ({ replaceChildren: () => gone.push(s), remove: () => gone.push(s) }) };
const spread = new Set(), extra = new Set(), question = () => 'live/data', patient = td.patience(), lastGood = 1; let base = null, partial = false, first = null, closed = 0, asks = 0, drawn = 0, sock = { close: () => closed++ }, linked = true, joining = 0, retryTimer = 0, timer = 0, gapTimer = 0, sleepTimer = 0, waiting = 0, stopped = false, turn = 0, runs = [{ runId: '1' }], older = [1], all = [1], hits = [1], openRun = '1', asked = '', spot = '', find = ''; byNumber.set('1', 1); const saves = new Map([[1, 1]]), owed = new Map(), told = [], draw = () => drawn++, splitSource = x => x;
globalThis.fetch = async () => { asks++; return new Response('{}', { status: 403 }); }; td.trouble = p => p.title;
(async () => { await load(); await load(); onPush({ version: 1, run: { runId: '2' } }); console.log([closed, asks, drawn, runs.length + older.length + all.length + hits.length + byNumber.size + saves.size, linked, ['counts', 'tools', 'foot', 'period', 'panel', 'rows'].map(id => box[id].kids.length).join(''), box.notes.kids.join(), gone.length].join(' ')); })();
'@
        Assert-Equal ($ask | & $node -) '1 1 0 0 false 000000 You are no longer on the list for this page. 2'
    }
    It 'loads itself again once when the sign-in ended, never over and over' -Skip:(-not $node) {
        $ask = (Get-TdPageCode again) + @'
const kept = new Map(); let went = 0; globalThis.sessionStorage = { getItem: k => kept.get(k) ?? null, setItem: (k, v) => kept.set(k, v), removeItem: k => kept.delete(k) }; globalThis.history = { replaceState() { } }; globalThis.location = { reload: () => went++ }; const here = () => 'x', out = [];
out.push(signInAgain(), signInAgain()); signedIn(); out.push(signInAgain()); kept.set(AGAIN, String(Date.now() - 400000)); signedIn(); out.push(signInAgain(), went); globalThis.sessionStorage = null; out.push(signInAgain(), went); console.log(out.join(' '));
'@
        Assert-Equal ($ask | & $node -) 'true false false true 2 false 2'; Assert-True ($html -match "if \(p\.kind === 'signedout'\) \{ unlink\(\); if \(signInAgain\(\)\) return; \}")
    }
    It 'shows records and reasons only to admins, and stays as it was when it cannot ask' -Skip:(-not $node) {
        Assert-True ($html -match "td\.header\('live', early\.me\)\.then\(me => \{ records = me\.role !== 'viewer';") 'who is signed in decides about the records'
        $ask = (Get-TdPageCode text) + "const e = { type: 'declined', detail: 'Why' }, out = []; for (records of [true, false]) out.push(logText(e, { checks: [] }).join('/')); console.log(out.join(' '));"
        Assert-Equal ($ask | & $node -) 'Policy declined/warn/Why Policy declined/warn/'
    }
    It 'puts apps and scripts in two lists, with what the log has not named yet from the checklist' -Skip:(-not $node) {
        $ask = (Get-TdPageCode text, script, app, time, digest, needed, older, tabs, words, work) + @'
const L = (d, more) => ({ runId: '1', state: 'setup', status: 'progress', checks: [], log: d.map((detail, i) => ({ seq: i, type: 'info', timeUtc: new Date(1e12 + i * 6e4).toISOString(), detail })), ...more }), say = r => { const w = work(r, digest(r), (a, b) => String(a && b ? b - a : '')); return [w.apps, w.scripts].map(l => l.map(v => [v.cls, v.name, v.text, v.time, v.why, v.more].join('|')).join(' + ')).join(' & '); }, c = (name, status, setup = true) => ({ name, status, setup });
console.log(say(L(['Chrome is installing.', 'Chrome finished installing.', "Script 'Map printers' started.", "Script 'Map printers' finished: Failed.", "Health script 'Updates': found a problem."])));
console.log(say(L(['Chrome is downloading: 40% of 120.5 MB at 3.1 MB/s.'])));
console.log(say(L(['Chrome is installing.', 'Chrome FAILED to install. It broke.', 'Chrome is being tried again (try 2).'])) + say(L(['Chrome is installing.', 'Chrome FAILED to install. It broke.', 'Chrome is being tried again (try 2).', 'Chrome is installing.', 'Chrome finished installing.'])));
console.log(say(L(['Chrome (whole computer) is installing.'], { checks: [c('Chrome', 'waiting'), c('Teams', 'waiting'), c('Zoom', 'ok'), c('Slack', 'late'), c('Hello', 'waiting', false)], now: { doing: [{ name: 'Teams', what: 'downloading', percent: 12 }, { name: 'Hello', what: 'waiting' }] } })));
console.log(say(L([], { status: 'failed', state: 'failed', checks: [c('Teams', 'waiting')] })));
'@
        $said = @($ask | & $node -); Assert-Equal $said[0] 'ok|Chrome|Installed|60000|| & bad|Map printers|Failed|60000|| + warn|Updates|Found a problem||Health script|'
        Assert-Equal $said[1] 'go|Chrome|Downloading|40%||120.5 MB & '; Assert-Equal $said[2] 'warn|Chrome|Trying again|try 2|| & ok|Chrome|Installed|240000|| & '
        Assert-Equal $said[3] 'go|Chrome (whole computer)|Installing||| + go|Teams|Downloading|12%|| + ok|Zoom|Done||| + warn|Slack|Running late||| & ' 'a sign-in is not an app'; Assert-Equal $said[4] '|Teams|Not finished||| & '
        Assert-True ($html -match "scripts\.length \|\| sc\.total \? part\('Scripts'"); Assert-True ($html -match "part\('Apps', all \?"); Assert-True ($html -notmatch "'Apps and scripts'")
    }
    It 'says where a line came from only when that is certain' -Skip:(-not $node) {
        $ask = (Get-TdPageCode text, whence) + @'
const w = (detail, source, more) => whence({ type: 'info', detail, source, ...more }) || '-'; console.log([w('A is installing.', 'C:\\ProgramData\\Microsoft\\IntuneManagementExtension\\Logs\\AppWorkload.log'), w('x', 'Registry HKLM\\SOFTWARE\\Microsoft\\IntuneManagementExtension\\Policies'), w('x', 'Event Viewer System, event 12'), w('x', 'Registry HKLM\\SOFTWARE\\Microsoft\\Provisioning\\AutopilotSettings'), w('All apps are there.', "Touchdown's own checklist, not Windows"), w('Health: processor 3%.'), w('Touchdown had a problem with x.')].join());
console.log([w('A is installing.'), w('Group tag: Austin.'), w('x', 'C:\\Temp\\setup.log'), w('x', 'Event Viewer'), w('x', '', { raw: { provider: 'P' } }), whence({ type: 'check' }), whence({ type: 'setup' }), whence({ type: 'started' }), whence({ type: 'accepted' })].join());
'@
        $said = @($ask | & $node -); Assert-Equal $said[0] 'Intune,Intune,Windows,Windows,Touchdown,Touchdown,Touchdown'; Assert-Equal $said[1] '-,-,-,-,Windows,Touchdown,Touchdown,Person,Person'
    }
    It 'shows when a stage began, and nothing when that is not known' -Skip:(-not $node) {
        $ask = (Get-TdPageCode stages) + @'
const day = '2026-12-31T', r = { startedAt: day + '15:41:00Z', endedAt: '', stageTimes: { Apps: day + '15:58:00Z', 'Device setup': 'x' } }, j = { steps: [{ name: 'Started', text: 'Done', state: 'done' }, { name: 'Device setup', text: 'Done', state: 'done' }, { name: 'Apps', text: '6 of 12', state: 'on' }, { name: 'Account setup', text: 'Skipped', state: '' }, { name: 'Policy', text: '', state: '' }] };
const say = (r, j) => stages(r, j).map(s => s.name + '=' + s.text).join('|'), c = td.clock(r.stageTimes.Apps); td.when = t => 'W' + td.clock(t);
console.log(say(r, j).replaceAll(c, 'T').replace(td.clock(r.startedAt), 'S')); console.log(say({ startedAt: r.startedAt }, j).replace(td.clock(r.startedAt), 'S'));
console.log(say(r, { steps: [{ name: 'Apps', text: '3 of 4, 1 failed', state: 'stop' }] }).replace(c, 'T') + '/' + say({ ...r, stageTimes: { 'Device setup': day + '15:58:00Z' } }, { steps: [{ name: 'Device setup', text: 'Running', state: 'on' }] }).replace(c, 'T'));
'@
        $said = @($ask | & $node -); Assert-Equal $said[0] 'Started=WS|Device setup=|Apps=6 of 12, since T|Account setup=Skipped|Policy='; Assert-Equal $said[1] 'Started=WS|Device setup=|Apps=6 of 12|Account setup=Skipped|Policy=' 'an older relay'; Assert-Equal $said[2] 'Apps=T, 3 of 4, 1 failed/Device setup=Since T'
    }
    It 'says in the open row what went wrong, when it was pre-provisioned and who worked that out' -Skip:(-not $node) {
        $ask = (Get-TdPageCode needed, older, tabs, words, news) + @'
const at = new Date(Date.now() - 36e5).toISOString(), N = (more, x = {}) => { const n = news({ runId: '1', state: 'setup', status: 'ready', preProvisioned: true, startedAt: at, lastSeenUtc: at, preparedAt: at, checks: [{ name: 'A', status: 'ok', setup: true }], ...more }, x, { say: 'J.' }); return [n.wrong.join('+'), n.say].join('|').replaceAll(since(at).replace(/^./, c => c.toLowerCase()), 'T'); };
console.log([N({ preBy: 'touchdown' }), N({ preBy: 'windows', resealedAt: at }), N({ status: 'failed', preProvisioned: false, preFailed: 'it broke at the apps' }), N({ status: 'failed', state: 'failed', preProvisioned: false, awayMinutes: 90, now: { wrong: [{ name: 'B', what: 'failed', why: 'Code 5.' }] }, checks: [{ name: 'C', status: 'waiting', required: true }] }, { prep: 'FAILED' })].join('\n'));
console.log([{ status: 'quiet', preProvisioned: false, onPurpose: true }, { onPurpose: true, preparedAt: '' }, { status: 'quiet', preProvisioned: false }].map(x => N(x).split('|')[1]).join('|'));
'@
        $said = @($ask | & $node -); Assert-Equal $said[0] '|J. Pre-provisioned T, worked out by Touchdown. Press Reseal.'; Assert-Equal $said[1] '|J. Pre-provisioned T. Resealed T, waiting to be handed out.'; Assert-Equal $said[2] 'It broke at the apps.|J.'; $last = @($said[-1] -split '\|'); Assert-True ($last[0] -match '^J\. Stopped reporting on purpose, last heard from .* ago\.') $last[0]; Assert-True ($last[1] -match 'Stopped reporting on purpose, last heard from .* ago\.') $last[1]; Assert-True ($last[2] -match '^J\. Last heard from .* ago\.') $last[2]
        Assert-Equal $said[3] 'B: failed. Code 5.+Preparing the computer: failed.|J. It was switched off in its box for 1 h 30 min, and that time does not count.'
    }
    It 'asks for the data, the role and the ticket at once, before the rest of the page is there' -Skip:(-not $node) {
        $head = [regex]::Match($html, '(?s)<script id="early">(.*?)</script>'); Assert-True ($head.Success -and $head.Index -lt $html.IndexOf('<style>')) 'before the styles'
        $ask = { param($Search, $Code) $t = "const said = []; globalThis.location = { search: '$Search' }; globalThis.document = { hidden: false }; globalThis.fetch = async (u, o) => { said.push((o.method || 'GET') + ' ' + u + ' ' + o.cache); throw 1; };`n$Code`nconsole.log(said.join(', ') + '|' + early.asked);"; "$($t | & $node -)" }; $id = 'ABCDEF01-0000-4000-8000-000000000001'
        Assert-Equal (& $ask '' $head.Groups[1].Value) 'GET live/data no-store, GET api/me no-store|'
        Assert-Equal (& $ask "?run=$id" $head.Groups[1].Value.Replace('/*td-push*/false', 'true')) "GET live/data?log=$($id.ToLower()) no-store, GET api/me no-store, POST negotiate no-store|$($id.ToLower())"
        Assert-Equal (& $ask '?run=x%26all%3D1' $head.Groups[1].Value) 'GET live/data no-store, GET api/me no-store|' 'only a real number goes in the address'
        Assert-Equal $html.Split('/*td-push*/false').Count 2; Assert-True ($html -match 'const going = early\.ticket; early\.ticket = null;') 'the ticket is used once'
    }
    It 'uses the answer that is on its way once, and then asks again' -Skip:(-not $node) {
        $ask = $kit + "`n" + "let asks = 0; globalThis.fetch = async () => { asks++; return new Response('{`"n`":2}'); };`n(async () => { const a = await td.ask('live', { began: Promise.resolve(new Response('{`"n`":1}')) }), b = await td.ask('live', { began: null }), c = await td.ask('live', { began: Promise.reject(1) }).catch(p => p.kind); console.log(a.n, b.n, c, asks); })();"
        Assert-Equal ($ask | & $node -) '1 2 offline 1'
    }
    It 'says it is connecting until it knows how news comes in' -Skip:(-not $node) {
        $ask = (Get-TdPageCode fresh) + @'
const foot = { textContent: '' }, $ = () => foot, out = []; let lastGood = 0, problem = null, pushOn = true, tried = false, on = false; const instant = () => on, say = f => { f(); fresh(); out.push(foot.textContent.replace(/^Updated .* \u00b7 /, '')); };
say(() => { }); say(() => { lastGood = Date.now(); }); say(() => { on = tried = true; }); say(() => { on = false; }); say(() => { pushOn = tried = false; }); say(() => { problem = {}; }); console.log(out.join('|').replaceAll('\u2026', '...'));
'@
        Assert-Equal ($ask | & $node -) 'Connecting...|connecting...|instant updates are on|checks every 3 seconds|checks every 3 seconds|not connected'
    }
    It 'says Loading until the data is there, and writes no computer to the browser' {
        Assert-True ($html -match '<div id="panel"[^>]*><p class="soft" data-key="wait">Loading</p></div>')
        Assert-True ($html -notmatch 'localStorage|indexedDB'); Assert-Equal ([regex]::Matches($html, 'sessionStorage\.setItem\(([^;]*)\);')[0].Groups[1].Value) 'AGAIN, String(Date.now())'; Assert-Equal ([regex]::Matches($html, 'setItem|td\.keep\(').Count) 1
        Assert-True ($kit -match "(?m)^  globalThis\.addEventListener\?\.\('pagehide', e => \{ if \(e\.persisted\) document\.body\.replaceChildren\(\); \}\);" -and $kit -match "(?m)^  globalThis\.addEventListener\?\.\('pageshow', e => \{ if \(e\.persisted\) location\.reload\(\); \}\);") 'Back never shows names again, on every page'
    }
    It 'keeps a computer that is still there, and moves nothing for somebody who wants less motion' {
        Assert-True ($html -match 'if \(stay\.has\(f\)\) return f;') 'the same row stays'; Assert-True ($html -notmatch 'td\.(arrive|tick|move)\(') 'only a row that opens or closes moves'; Assert-True ($html -match "return \['name', 'who', sites && f\(1\) && 'site', 'state', 'grow', f\(2\) && 'apps', f\(2\) && 'long', f\(0\) && 'when'\]") 'the order of the columns'; Assert-True ($html -notmatch '\.animate\(') 'only td.js moves things, because it asks first'
        Assert-Equal ([regex]::Matches($kit, '\.animate\(').Count) 1; Assert-True ($kit -match '!e\.animate \|\| still\(\) \? null : e\.animate\('); Assert-True ($kit -match 'prefers-reduced-motion: reduce')
        Assert-True ([IO.File]::ReadAllText("$root\LiveView\Shared\td.css") -match '@media \(prefers-reduced-motion:reduce\)\{\*,::before,::after,::backdrop\{transition:none!important;animation:none!important\}\}')
    }
    It 'shows what the log itself said about a line, and when it came in' -Skip:(-not $node) {
        $ask = (Get-TdPageCode raw) + @'
const at = '2026-12-31T10:00:00Z', say = e => rawFacts({ timeUtc: at, ...e }).map(f => f[0] + '=' + f[2]).join('|'), got = s => say({ gotUtc: s });
console.log(say({ raw: { log: 'System', provider: 'P', id: 0, level: 'Error', record: 7, text: 'x' }, gotUtc: '2026-12-31T10:00:00.400Z' })); console.log('[' + say({}) + ']');
console.log(got('2026-12-31T10:00:02.500Z')); console.log(got('2026-12-31T10:00:45Z')); console.log(got('2026-12-31T10:05:12Z')); console.log(got('2026-12-31T09:59:00Z')); console.log(say({ raw: { id: 5, log: '' } }));
console.log(rawLines({ timeUtc: at, raw: { text: 'one\r\n  <b>two</b>' } }).join('|'));
console.log(say({ raw: { id: 5, utc: '2026-12-31T09:59:58.1234567Z' } })); console.log(say({ raw: { id: 5, utc: 'x' } })); console.log(rawLines({ timeUtc: at, raw: { text: 'one\n\ntwo' } }).join('|'));
'@
        $said = @($ask | & $node -); Assert-Equal $said[0] 'Written=2026-12-31T10:00:00Z|Received=2026-12-31T10:00:00.400Z, 0.4 s later|Log name=System|Event number=0|Level=Error|Record number=7|Source=P'; Assert-Equal $said[1] '[]' 'nothing to open'
        Assert-Equal $said[2] 'Written=2026-12-31T10:00:00Z|Received=2026-12-31T10:00:02.500Z, 2.5 s later'; Assert-True ($said[3] -like '*, 45 s later'); Assert-True ($said[4] -like '*, 5 min 12 s later, read back afterwards'); Assert-True ($said[5] -like '*the clock of the computer is ahead')
        Assert-Equal $said[6] 'Written=2026-12-31T10:00:00Z|Event number=5'; Assert-Equal $said[7] 'Written: 2026-12-31T10:00:00Z|Original text:|    one|      <b>two</b>'
        Assert-Equal $said[8] "Written=2026-12-31T10:00:00Z|Windows' time=2026-12-31T09:59:58.1234567Z|Event number=5"; Assert-Equal $said[9] 'Written=2026-12-31T10:00:00Z|Event number=5' 'not a time'; Assert-Equal $said[10] 'Written: 2026-12-31T10:00:00Z|Original text:|    one|    |    two'
        Assert-True ($html -match '\.raw pre\{[^}]*white-space:pre-wrap') 'line breaks show'; Assert-True ($html -match "el\('pre', '', text\)"); Assert-True ($html -notmatch 'innerHTML|insertAdjacentHTML|outerHTML') 'only ever as text'; Assert-True ($html -match "'aria-expanded': String\(on\), 'aria-label': 'Details: ' \+ all"); Assert-True ($html -match 'saves\.clear\(\); spread\.clear\(\);')
    }
    It 'puts the details under their line in the exported log, and changes no other line' -Skip:(-not $node) {
        $file = [regex]::Match($html, '(?s)const stamp = s =>.*?function traceLog\(r\) \{.*?\r?\n\}').Value; Assert-True ([bool]$file)
        $ask = (Get-TdPageCode text, script, app, about, time, raw) + $file + @'

const said = () => 'In progress', line = { seq: 1, type: 'info', detail: 'The window is on screen.', timeUtc: '2026-12-31T10:00:00Z' }, r = l => traceLog({ device: 'D', serial: 'S', startedUtc: line.timeUtc, checks: [], status: 'progress', lastSeq: 1, log: [l] }).split('\r\n');
const more = x => /^<!\[LOG\[    /.test(x), a = r(line), b = r({ ...line, gotUtc: '2026-12-31T10:00:00.400Z', raw: { id: 12, text: 'an error\nb' } }); console.log(b.filter(x => !more(x)).join() === a.join()); console.log(b.filter(more).map(x => /\[LOG\[(.*)\]LOG\]/.exec(x)[1]).join('|')); console.log(b.findIndex(more) - a.findIndex(x => /on screen/.test(x)));
// Every line is one CMTrace can read, and its type is the color on the page.
const whole = traceLog({ device: 'D', serial: 'S', startedUtc: line.timeUtc, status: 'failed', lastSeq: 9, checks: [{ name: 'Zoom', status: 'waiting' }, { name: 'Teams', status: 'late' }], log: ['Zoom FAILED to install.', 'Zoom is being tried again (try 2).', 'Zoom finished installing.', 'Zoom is installing.', 'Autopilot wrote an error (HRESULT 0x1). This can also come in a setup that goes well.'].map((detail, i) => ({ seq: i + 1, type: 'info', detail, timeUtc: line.timeUtc, raw: { level: 'Error', provider: 'P', text: 'error' } })) }).split('\r\n').slice(0, -1);
const as = whole.map(x => /^<!\[LOG\[(.*)\]LOG\]!><time="\d\d:\d\d:\d\d\.\d{3}[+-]\d{3}" date="\d\d-\d\d-\d{4}" component="[^"]+" context="" type="([123])" thread="\d+" file="">$/.exec(x)); console.log(as.every(Boolean) + ' ' + as.filter(x => !/^    |^(Computer|Serial|Person|Windows)/.test(x[1])).map(x => x[2]).join('') + ' ' + as.filter(x => /^    /.test(x[1])).every(x => x[2] === '1'));
'@
        $said = @($ask | & $node -); Assert-Equal $said[0] 'true'; Assert-Equal $said[1] '    Written: 2026-12-31T10:00:00Z|    Received: 2026-12-31T10:00:00.400Z, 0.4 s later|    Event number: 12|    Original text:|        an error|        b'; Assert-Equal $said[2] '1'
        Assert-Equal $said[3] 'true 321111232 true' 'the lines, then Zoom waits, Teams is late, the setup failed, and older lines are gone'
    }
    It 'says how many lines are not shown and how many are no longer kept' { Assert-True ($html -match 'no longer kept'); Assert-True ($html -match 'gone = r\.log \? Math\.max\(0, \(r\.lastSeq') }
    It 'never turns text from a computer into HTML' { Assert-True ($html -notmatch '\b(innerHTML|outerHTML|insertAdjacentHTML|document\.write|DOMParser|createContextualFragment|srcdoc)\b|\beval\(|new Function') }
    It 'gets the shared look and tools once' { foreach ($x in '/*td-shared-css*/', '/*td-shared-js*/') { Assert-Equal ($html.Split($x).Count) 2 } }
    It 'loads nothing from another site' { Assert-True ((Get-Content "$root\LiveView\Page\index.html" -Raw) -notmatch '(?i)<script[^>]+src|<link|https?://') }
}
Describe 'The Azure plan' {
    $t = Get-Content "$root\Azure\azuredeploy.json" -Raw | ConvertFrom-Json -AsHashtable -Depth 60
    $extra = @($t.resources | Where-Object { $_.condition -and $_.name -ne 'touchdown-records' })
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
