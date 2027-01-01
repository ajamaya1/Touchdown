# The daily summary by email, and finding policy records. Run with PowerShell 7. A pretend table, queue, storage account and web: nothing leaves this computer.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"
Set-StrictMode -Off
Import-Module "$root\Relay\Modules\Touchdown.Relay" -Force
$mod = Get-Module Touchdown.Relay
$envWas = @{}; foreach ($k in 'TOUCHDOWN_TIMEZONE', 'TOUCHDOWN_STORAGE', 'TOUCHDOWN_RECORDS', 'TOUCHDOWN_LIVE_URL', 'TOUCHDOWN_REPORT_HOUR', 'TOUCHDOWN_REPORT_QUIET', 'TOUCHDOWN_RUN_DAYS') { $envWas[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $null) }
$env:TOUCHDOWN_TIMEZONE = 'America/Chicago'; $env:TOUCHDOWN_STORAGE = 'store'; $env:TOUCHDOWN_RECORDS = 'recs'; $env:TOUCHDOWN_LIVE_URL = 'https://live.example'
& $mod {
    function script:Get-TdStorageHeader { @{} }
    function script:Get-TdChecklist { $script:List }
    function script:Get-TdToken { param($Resource) if ($script:TokenDown) { throw 'no token' }; "T $Resource" }
    function script:Get-TdWebhook { if ($script:VaultDown) { throw 'no list' }; ConvertFrom-TdWebhookList $script:Hooks }
    function script:Add-TdQueueMessage { param($Queue, $Message) if ($script:QueueDown -eq $Queue) { throw 'the queue is down' }; $script:Sent.Add([pscustomobject]@{ Queue = $Queue; Message = $Message }) }
    # The mail server. Answer is what it says: 202, another number, or the kind of network problem. BeforeSend runs just before.
    function script:Invoke-WebRequest {
        param($Uri, $Method = 'Get', $Headers, $Body, $ContentType, $TimeoutSec, $OperationTimeoutSeconds, [switch]$SkipHttpErrorCheck)
        if ($script:BeforeSend) { & $script:BeforeSend }
        $script:Web.Add([pscustomobject]@{ Uri = $Uri; Method = $Method; Headers = $Headers; Text = [Text.Encoding]::UTF8.GetString($Body); Size = $Body.Length })
        if ($script:Answer -is [string]) { throw [Net.Http.HttpRequestException]::new([Net.Http.HttpRequestError]$script:Answer, "could not reach $Uri") }
        if ($script:Answer -ne 202) { throw [Microsoft.PowerShell.Commands.HttpResponseException]::new("no from $Uri", [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]$script:Answer)) }
    }
    # A table that knows ETags, gives two rows on a page, and only the rows that fit the filter.
    function script:Invoke-RestMethod {
        param($Uri, $Method = 'Get', $Headers, $Body, $ContentType, $TimeoutSec, [switch]$SkipHttpErrorCheck, $StatusCodeVariable, $ResponseHeadersVariable)
        if ($script:TableDown) { throw 'the table is down' }
        $code = 204; $tag = ''; $out = $null
        if ($Method -eq 'Get' -and $Uri -like '*Runs()*') {
            $script:Pages++; $since = [regex]::Match([uri]::UnescapeDataString($Uri), "LastSeenUtc ge '([^']+)'").Groups[1].Value
            $all = @($script:Rows.Keys | Sort-Object | Where-Object { $_ -ge [regex]::Match([uri]::UnescapeDataString($Uri), 'NextRowKey=(.+)$').Groups[1].Value } | ForEach-Object { $script:Rows[$_].Json | ConvertFrom-Json } | Where-Object { (Get-TdProp $_ 'LastSeenUtc') -and (ConvertTo-TdUtc $_.LastSeenUtc) -ge $since })
            if ($all.Count -gt 2) { Set-Variable -Name $ResponseHeadersVariable -Value @{ 'x-ms-continuation-NextPartitionKey' = @('p'); 'x-ms-continuation-NextRowKey' = @($all[2].RowKey) } -Scope 1 }
            return [pscustomobject]@{ value = @($all | Select-Object -First 2 | Select-Object * -ExcludeProperty *LogJson*) }
        }
        if ($Method -eq 'Get') {
            $key = [regex]::Match($Uri, "RowKey='([^']+)'").Groups[1].Value; $row = $script:Rows[$key]
            if ($script:BadLog -and $key -eq $script:BadLog) { throw 'the log is broken' }
            if ($row) { $code = 200; $tag = $row.Tag; $out = $row.Json | ConvertFrom-Json } else { $code = 404 }
        } else {
            $json = [Text.Encoding]::UTF8.GetString($Body); $key = ($json | ConvertFrom-Json).RowKey; $row = $script:Rows[$key]
            if ($Method -eq 'Post' -and $row) { $code = 409 } elseif ($Headers['If-Match'] -and (-not $row -or $row.Tag -cne $Headers['If-Match'])) { $code = 412 }
            else { $script:TagNo++; $tag = "W/`"$script:TagNo`""; $script:Rows[$key] = @{ Tag = $tag; Json = $json } }
        }
        Set-Variable -Name $StatusCodeVariable -Value $code -Scope 1; Set-Variable -Name $ResponseHeadersVariable -Value @{ ETag = @($tag) } -Scope 1; $out
    }
}
function Reset-Fake {
    $env:TOUCHDOWN_REPORT_HOUR = $null; $env:TOUCHDOWN_REPORT_QUIET = $null; $env:TOUCHDOWN_TIMEZONE = 'America/Chicago'
    & $mod {
        $script:Rows = @{}; $script:TagNo = 0; $script:Sent = [Collections.Generic.List[object]]::new(); $script:Web = [Collections.Generic.List[object]]::new(); $script:Answer = 202; $script:Pages = 0; $script:BeforeSend = $null
        $script:TableDown = $script:TokenDown = $script:VaultDown = $false; $script:QueueDown = ''; $script:BadLog = ''; $script:List = $null; $script:MaxReportHtml = 90000; $script:MaxReportCsv = 2000000; $script:ReportLogSeconds = 180
        $script:Hooks = '[{"name":"daily-it","kind":"email","from":"touchdown@x.com","to":["it@x.com"],"types":["daily"],"details":true},{"name":"mail","kind":"email","from":"touchdown@x.com","to":["desk@x.com"],"types":["started","completed","overdue","failed","accepted","declined"]},{"name":"old","kind":"email","from":"touchdown@x.com","to":["old@x.com"],"events":["started","completed","failed"]},{"name":"it","kind":"teams","url":"https://hook.example/t","types":["daily"]}]'
    }
}
function Set-Fake { param([hashtable]$To) & $mod { param($t) foreach ($k in $t.Keys) { Set-Variable -Name $k -Value $(if ($t[$k] -is [scriptblock]) { $ExecutionContext.SessionState.Module.NewBoundScriptBlock($t[$k]) } else { $t[$k] }) -Scope Script } } $To }
function Get-Queue { $q = @(& $mod { $script:Sent.ToArray(); $script:Sent.Clear() }); , $q }
function Get-Mail { $m = @(& $mod { $script:Web.ToArray() }); , $m }
function Read-Mail { param($Mail) $m = ($Mail.Text | ConvertFrom-Json).message; $c = if ($m.attachments) { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($m.attachments[0].contentBytes)).TrimStart([char]0xFEFF) }; [pscustomobject]@{ Subject = $m.subject; Html = $m.body.content; To = @($m.toRecipients.emailAddress.address); Csv = $c; File = $(if ($m.attachments) { $m.attachments[0].name }) } }
function Get-Mark { & $mod { $script:Rows.Values | ForEach-Object { $_.Json | ConvertFrom-Json } | Where-Object { Get-TdProp $_ 'Place' } } }
function At { param($Text) [DateTimeOffset]::Parse($Text, [Globalization.CultureInfo]::InvariantCulture, 'AssumeUniversal') }
function Item { param($Day, $Name = 'daily-it') @{ Webhook = $Name; Type = 'daily'; Day = $Day } | ConvertTo-Json | ConvertFrom-Json }
# One run. Everything happened on December 27 in Chicago, unless told otherwise.
$about = @{ email = 'sam@x.com'; manufacturer = 'Contoso'; model = 'Book 5'; windows = 'Windows 11 Pro 25H2'; build = '26200.1' }
function Add-Run {
    param([hashtable]$Set = @{}, $About = $about, [object[]]$Log, [string]$Id = [guid]::NewGuid().ToString())
    $r = [ordered]@{ PartitionKey = '11111111-1111-1111-1111-111111111111'; RowKey = $Id; DeviceName = 'PC-1'; Serial = 'SN-1'; User = 'sam@x.com'; OsBuild = '26200.1'; State = 'completed'; StartedUtc = '2026-12-27T15:00:00Z'; FinishedUtc = '2026-12-27T15:45:00Z'; LastSeenUtc = '2026-12-27T15:46:00Z'
        FirstSeenUtc = '2026-12-27T15:00:05Z'; ChangedUtc = '2026-12-27T15:45:05Z'; ChecksJson = '[{"id":"a","name":"Item A","required":true,"status":"ok","timeUtc":""}]'; AcceptedUtc = ''; DeclinedUtc = ''; Decision = ''; RecordId = ''; PolicyName = ''; AboutJson = ($About | ConvertTo-Json -Compress); LogJson = (ConvertTo-Json @($Log | Where-Object { $_ }) -Compress) }
    foreach ($k in $Set.Keys) { $r[$k] = $Set[$k] }
    & $mod { param($k, $j) $script:Rows[$k] = @{ Tag = "W/`"$k`""; Json = $j } } $Id ($r | ConvertTo-Json); $Id
}
function Line { param($Seq, $Text) [ordered]@{ seq = $Seq; timeUtc = '2026-12-27T15:10:00Z'; type = 'info'; itemId = ''; status = ''; detail = $Text; phase = 'setup' } }
function Get-Report { param($Day = '2026-12-27', $Now = '2026-12-28T13:00:00Z', $Details = $true) New-TdDailyReport -Day ([DateTime]$Day) -Details $Details -Now (At $Now) }
$seven = At '2026-12-28T13:00:00Z'          # 7:00 AM in Chicago, in winter

try {
Describe 'Which day, and when' {
    It 'starts at 7 in local time, in winter and in summer, and not before' {
        foreach ($c in @('2026-12-28T12:59:00Z', 0), @('2026-12-28T13:00:00Z', 1), @('2026-07-15T11:59:00Z', 0), @('2026-07-15T12:00:00Z', 1)) {
            Reset-Fake; $now = At $c[0]; [void](Save-TdReportMark -Name 'daily-it' -Day $now.UtcDateTime.Date.AddDays(-2) -State sent -Now $now.AddDays(-1))
            Assert-Equal (Start-TdDailyReport -Now $now) $c[1] $c[0]; $q = Get-Queue; Assert-Equal $q.Count $c[1]
            if ($c[1]) { Assert-Equal $q[0].Queue 'touchdown-notify'; Assert-Equal "$($q[0].Message.Type) $($q[0].Message.Webhook) $($q[0].Message.Day)" "daily daily-it $($now.UtcDateTime.Date.AddDays(-1).ToString('yyyy-MM-dd'))" }
        }
    }
    It 'gives a new place its first summary at the next 7, also when it was added a moment before' {
        Reset-Fake; Assert-Equal (Start-TdDailyReport -Now (At '2026-12-28T20:00:00Z')) 0 'added in the afternoon'; Assert-Equal (Get-Mark).State 'new'
        Assert-Equal (Start-TdDailyReport -Now (At '2026-12-29T12:45:00Z')) 0; Assert-Equal (Start-TdDailyReport -Now (At '2026-12-29T13:00:00Z')) 1; Assert-Equal (Get-Queue)[0].Message.Day '2026-12-28'
        Reset-Fake; Assert-Equal (Start-TdDailyReport -Now $seven) 1 'added at 6:50, first seen at 7:00'; Assert-Equal (Get-Queue)[0].Message.Day '2026-12-27'
    }
    It 'only asks for email places that want it' {
        Reset-Fake; [void](Start-TdDailyReport -Now $seven); Assert-Equal (@((Get-Queue).Message.Webhook) -join ',') 'daily-it'
        Assert-Equal @(& $mod { Get-TdWebhook | Where-Object { Test-TdHookWants $_ 'daily' } }).Count 2 'the Teams one is left out by its kind'
        Set-Fake @{ Hooks = '[]' }; Assert-Equal (Start-TdDailyReport -Now $seven) 0
    }
    It 'catches up on every day it missed, oldest first, and starts again after a very long stop' {
        Reset-Fake; [void](Add-Run); [void](Save-TdReportMark -Name 'daily-it' -Day ([DateTime]'2026-12-24') -State sent -Now (At '2026-12-25T13:00:00Z')); $env:TOUCHDOWN_REPORT_QUIET = 'true'
        $days = foreach ($n in 0..4) { $now = (At '2026-12-28T16:10:00Z').AddMinutes(15 * $n); [void](Start-TdDailyReport -Now $now); foreach ($q in (Get-Queue)) { if ($q.Queue -eq 'touchdown-notify') { $q.Message.Day; [void](Send-TdDailyReport (Item $q.Message.Day) -Now $now 6>$null); [void](Get-Queue) } } }
        Assert-Equal ($days -join ',') '2026-12-25,2026-12-26,2026-12-27'; Assert-Equal (Get-Mail).Count 3
        Reset-Fake; [void](Save-TdReportMark -Name 'daily-it' -Day ([DateTime]'2026-10-01') -State sent -Now $seven); Assert-Equal (Start-TdDailyReport -Now (At '2026-12-28T20:00:00Z')) 0; Assert-Equal (Get-Mark).Day '2026-12-27'
    }
    It 'sends only the last day when it was switched off and on again' {
        $on = & $mod { $script:Hooks }; $gone = $on.Replace('"types":["daily"],"details"', '"types":["failed"],"details"'); Assert-True ($gone -ne $on)
        foreach ($c in @(5, 'sent', 1, '2026-12-27'), @(20, 'sent', 1, '2026-12-27'), @(5, 'waiting', 1, '2026-12-27'), @(1, 'sent', 0, ''), @(1, 'waiting', 1, '2026-12-27')) {          # days since the last one, how that went, and what comes
            Reset-Fake; [void](Save-TdReportMark -Name 'daily-it' -Day ([DateTime]'2026-12-28').AddDays(-$c[0]) -State $c[1] -Now (At '2026-12-20T13:00:00Z')); Set-Fake @{ Hooks = $gone }
            foreach ($n in 1..2) { Assert-Equal (Start-TdDailyReport -Now (At '2026-12-28T18:00:00Z')) 0 }; Assert-Equal (Get-Mark).State 'off'; Set-Fake @{ Hooks = $on }
            $why = "$($c[0]) $($c[1])"; Assert-Equal (Start-TdDailyReport -Now (At '2026-12-28T20:00:00Z')) $c[2] $why; $q = Get-Queue; Assert-Equal "$(@($q)[0].Message.Day)" $c[3] $why
            foreach ($x in $q) { [void](Send-TdDailyReport (Item $x.Message.Day) -Now (At '2026-12-28T20:00:00Z') 6>$null) }; [void](Get-Queue); Assert-Equal (Start-TdDailyReport -Now (At '2026-12-28T20:15:00Z')) 0 'nothing older'
            Assert-Equal (Start-TdDailyReport -Now (At '2026-12-29T13:00:00Z')) 1; Assert-Equal (Get-Queue)[0].Message.Day '2026-12-28' 'and then every morning'
        }
        Reset-Fake; Set-Fake @{ Hooks = $gone }; [void](Start-TdDailyReport -Now $seven); Assert-True (-not (Get-Mark)) 'a place that never had one gets no mark'
    }
    It 'knows where a day begins when the clocks change' {
        $z = [TimeZoneInfo]::FindSystemTimeZoneById('America/Chicago'); $hours = { param($d, $zone) ([DateTimeOffset](ConvertTo-TdDayStart ([DateTime]$d).AddDays(1) $zone) - [DateTimeOffset](ConvertTo-TdDayStart ([DateTime]$d) $zone)).TotalHours }
        Assert-Equal (ConvertTo-TdDayStart ([DateTime]'2026-12-27') $z) '2026-12-27T06:00:00Z'; Assert-Equal (& $hours '2026-12-27' $z) 24; Assert-Equal (& $hours '2026-03-08' $z) 23; Assert-Equal (& $hours '2026-11-01' $z) 25
        # A place where the clock skips, and later repeats, midnight. Made here, because Windows and Linux do not agree about the real ones.
        $at = { param($m, $d, $h) [TimeZoneInfo+TransitionTime]::CreateFixedDateRule([DateTime]::new(1, 1, 1, $h, 0, 0), $m, $d) }; $rule = [TimeZoneInfo+AdjustmentRule]::CreateAdjustmentRule([DateTime]::new(2020, 1, 1), [DateTime]::new(2030, 1, 1), [TimeSpan]::FromHours(1), (& $at 3 8 0), (& $at 11 1 1))
        $h = [TimeZoneInfo]::CreateCustomTimeZone('Midnight', [TimeSpan]::FromHours(-5), 'Midnight', 'Midnight', 'Midnight summer', @($rule))
        Assert-Equal (ConvertTo-TdDayStart ([DateTime]'2026-03-08') $h) '2026-03-08T05:00:00Z'; Assert-Equal (& $hours '2026-03-08' $h) 23; Assert-Equal (& $hours '2026-11-01' $h) 25; Assert-Equal (ConvertTo-TdDayStart ([DateTime]'2026-11-01') $h) '2026-11-01T04:00:00Z'
    }
    It 'sends once on the days the clocks change, at an hour that is skipped or comes twice' {
        foreach ($c in @('2026-03-08T05:00:00Z', '2', '2026-03-07'), @('2026-11-01T04:00:00Z', '1', '2026-10-31')) {
            Reset-Fake; $env:TOUCHDOWN_REPORT_HOUR = $c[1]; $env:TOUCHDOWN_REPORT_QUIET = 'true'; $from = At $c[0]; [void](Save-TdReportMark -Name 'daily-it' -Day ([DateTime]$c[2]).AddDays(-1) -State sent -Now $from.AddDays(-1)); $sent = @()
            for ($t = $from; $t -lt $from.AddHours(20); $t = $t.AddMinutes(15)) { [void](Start-TdDailyReport -Now $t); foreach ($q in (Get-Queue)) { if ($q.Message.Type -eq 'daily') { $sent += $q.Message.Day; [void](Send-TdDailyReport (Item $q.Message.Day) -Now $t 6>$null) } } }
            Assert-Equal ($sent -join ',') $c[2]; Assert-Equal (Get-Mail).Count 1
        }
    }
    It 'takes any hour, and falls back when the settings make no sense' {
        try { foreach ($c in @('0', 0), @('23', 23), @('', 7), @('24', 7), @('-1', 7), @('seven', 7)) { $env:TOUCHDOWN_REPORT_HOUR = $c[0]; Assert-Equal (& $mod { Get-TdReportHour 3>$null }) $c[1] $c[0] } } finally { $env:TOUCHDOWN_REPORT_HOUR = $null }
        $env:TOUCHDOWN_TIMEZONE = 'Texas'; Assert-Equal (Get-TdReportZone).Id 'UTC'; $env:TOUCHDOWN_TIMEZONE = 'America/Chicago'
    }
    It 'lets one bad place, or a queue that is down, wait for the next turn' {
        Reset-Fake; Set-Fake @{ QueueDown = 'touchdown-notify' }; Assert-Equal (Start-TdDailyReport -Now $seven 2>$null) 0
        Set-Fake @{ QueueDown = '' }; Assert-Equal (Start-TdDailyReport -Now $seven.AddMinutes(15)) 1; Assert-Equal (Get-Queue)[0].Message.Day '2026-12-27' 'nothing was lost'
    }
}
Describe 'Which runs' {
    It 'takes exactly the runs of that day, over every page' {
        Reset-Fake; $in = @(1..5 | ForEach-Object { Add-Run @{ FirstSeenUtc = '2026-12-27T06:00:00Z' } })
        [void](Add-Run @{ FirstSeenUtc = '2026-12-27T05:59:59Z'; ChangedUtc = '2026-12-27T05:59:59Z'; StartedUtc = '2026-12-27T05:50:00Z'; FinishedUtc = '' }); [void](Add-Run @{ StartedUtc = '2026-12-28T06:00:00Z'; FirstSeenUtc = '2026-12-28T06:00:00Z'; ChangedUtc = '2026-12-28T06:10:00Z'; FinishedUtc = ''; LastSeenUtc = '2026-12-28T06:10:00Z' })
        $r = Get-Report; Assert-Equal ((@($r.Rows.RunId) | Sort-Object) -join ',') (($in | Sort-Object) -join ','); Assert-True ((& $mod { $script:Pages }) -ge 3) 'more than one page'
    }
    It 'finds a run whose clock is wrong, one that reported a day late, and one that finished days after it started' {
        Reset-Fake; $wrong = Add-Run @{ StartedUtc = '2019-01-01T00:00:00Z'; FinishedUtc = '2019-01-01T01:00:00Z' }
        $late = Add-Run @{ StartedUtc = '2026-12-25T15:00:00Z'; FinishedUtc = '2026-12-25T16:00:00Z'; FirstSeenUtc = '2026-12-25T15:00:00Z'; ChangedUtc = '2026-12-27T18:00:00Z'; LastSeenUtc = '2026-12-27T18:00:00Z' }
        [void](Add-Run @{ StartedUtc = '2026-12-25T15:00:00Z'; FinishedUtc = ''; State = 'active'; FirstSeenUtc = '2026-12-25T15:00:00Z'; ChangedUtc = '2026-12-25T15:20:00Z'; LastSeenUtc = '2026-12-27T18:00:00Z' })          # on, but nothing happened
        Assert-Equal ((@((Get-Report).Rows.RunId) | Sort-Object) -join ',') ((@($wrong, $late) | Sort-Object) -join ',')
    }
    It 'finds a run of yesterday that changed again this morning, before the summary was made' {
        $step = { param($Was, $Now, $Type, $Seq) (Update-TdRun -Previous $Was -Report ([pscustomobject]@{ RunId = '33333333-3333-3333-3333-333333333333'; StartedUtc = '2026-12-25T15:00:00Z'; User = 'u'; DeviceName = 'd'; Serial = 's'; OsBuild = ''; AppVersion = ''; Items = @(); Events = @(if ($Type) { [pscustomobject]@{ Seq = $Seq; Type = $Type; TimeUtc = '2026-12-25T15:00:00Z'; ItemId = ''; Status = ''; Detail = ''; About = $null; Policy = $null } }) }) -Device ([pscustomobject]@{ deviceName = 'd'; serialNumber = 's' }) -DeviceId 'x' -NowUtc $Now).Run | ConvertTo-Json | ConvertFrom-Json }
        $r = & $step $null '2026-12-25T15:00:00Z' started 1; $r = & $step $r '2026-12-27T15:00:00Z' overdue 2; $r = & $step $r '2026-12-27T16:00:00Z' completed 3; $r = & $step $r '2026-12-28T12:00:00Z' declined 4; $r = & $step $r '2026-12-28T12:30:00Z' $null 5
        Assert-Equal $r.ChangeTimes '2026-12-25T15:00:00Z,2026-12-27T16:00:00Z,2026-12-28T12:00:00Z' 'one for each day'
        foreach ($c in @('2026-12-27', 1), @('2026-12-28', 1), @('2026-12-26', 0)) { Reset-Fake; $set = @{}; foreach ($p in $r.PSObject.Properties) { $set[$p.Name] = $p.Value }; $set.StartedUtc = $set.FinishedUtc = $set.DeclinedUtc = '2026-12-25T15:00:00Z'; [void](Add-Run $set -Id $r.RowKey); Assert-Equal @((Get-Report $c[0] '2026-12-29T13:00:00Z').Rows).Count $c[1] $c[0] }
        # A row from before this keeps its last change, and a long life does not make the row grow forever.
        $r.PSObject.Properties.Remove('ChangeTimes'); $r = & $step $r '2026-12-29T12:00:00Z' accepted 6; Assert-Equal $r.ChangeTimes '2026-12-28T12:00:00Z,2026-12-29T12:00:00Z'
        $t = ''; foreach ($n in 0..99) { $t = & $mod { param($t, $n) Join-TdChangeTime $t $n } $t ([DateTime]::new(2026, 1, 1, 12, 0, 0).AddDays($n).ToString('yyyy-MM-ddTHH:mm:ssZ')) }; Assert-Equal @($t -split ',').Count 31; Assert-True $t.EndsWith('2026-04-10T12:00:00Z')
        Assert-Equal (& $mod { Join-TdChangeTime '' '' }) ''
    }
    It 'takes runs from before the relay kept those times' {
        Reset-Fake; $id = Add-Run; & $mod { param($k) $r = $script:Rows[$k]; $j = $r.Json | ConvertFrom-Json; foreach ($n in 'FirstSeenUtc', 'ChangedUtc', 'Decision', 'RecordId', 'PolicyName') { $j.PSObject.Properties.Remove($n) }; $j.AcceptedUtc = '2026-12-27T15:40:00Z'; $r.Json = $j | ConvertTo-Json } $id
        $r = @((Get-Report).Rows); Assert-Equal $r.Count 1; Assert-Equal $r[0].Answer 'accepted'; Assert-Equal @((Get-Report '2026-12-26').Rows).Count 0
    }
    It 'the relay marks when it first heard of a run and when something changed, and not for a closed window or a heartbeat' {
        $step = { param($Was, $Now, $Type, $Seq) $e = @(if ($Type) { [pscustomobject]@{ Seq = $Seq; Type = $Type; TimeUtc = '2019-01-01T00:00:00Z'; ItemId = ''; Status = ''; Detail = ''; About = $null; Policy = $null } })
            (Update-TdRun -Previous $Was -Report ([pscustomobject]@{ RunId = 'r'; StartedUtc = '2019-01-01T00:00:00Z'; User = 'u'; DeviceName = 'd'; Serial = 's'; OsBuild = ''; AppVersion = ''; Items = @(); Events = $e }) -Device ([pscustomobject]@{ deviceName = 'd'; serialNumber = 's' }) -DeviceId 'x' -NowUtc $Now).Run | ConvertTo-Json | ConvertFrom-Json }          # comes back with dates, like from the real table
        $r = $null; $said = foreach ($s in @('setup', 1), @($null, 2), @('started', 3), @('paused', 4), @('resumed', 5), @('completed', 6), @('declined', 7), @('declined', 8), @('done', 9), @($null, 10)) { $r = & $step $r "2026-12-27T15:0$($s[1] % 10):00Z" $s[0] $s[1]; ([DateTimeOffset]$r.ChangedUtc).Minute }
        Assert-Equal ($said -join ',') '1,1,3,3,3,6,7,8,8,8'; Assert-Equal (ConvertTo-TdUtc $r.FirstSeenUtc) '2026-12-27T15:01:00Z'
        $r.PSObject.Properties.Remove('FirstSeenUtc'); $r.PSObject.Properties.Remove('ChangedUtc'); $r = & $step $r '2026-12-28T15:00:00Z' $null 11; Assert-Equal "$($r.FirstSeenUtc)|$($r.ChangedUtc)" '|' 'an older run is not new'
    }
}
Describe 'What the email says' {
    $record = 'TD-202612-0123456789ABCDEF0123'
    $fill = {
        Reset-Fake
        [void](Add-Run @{ DeviceName = 'PC-DONE'; Decision = 'accepted'; AcceptedUtc = '2026-12-27T15:44:00Z'; RecordId = $record; PolicyName = 'Computer use' })
        [void](Add-Run @{ DeviceName = 'PC-GOING'; User = ''; State = 'setup'; FinishedUtc = ''; ChecksJson = '[{"id":"a","name":"Item A","required":true,"status":"waiting"},{"id":"b","name":"Item B","required":false,"status":"waiting"}]' } @{})
        [void](Add-Run @{ DeviceName = 'PC-BAD'; User = 'alex@x.com'; State = 'overdue'; FinishedUtc = ''; Decision = 'declined'; DeclinedUtc = '2026-12-27T16:00:00Z'; RecordId = $record } $about @((Line 1 '7-Zip is installing.'), (Line 2 '7-Zip FAILED to install (state 5000, error 1603).'), (Line 3 'Chrome FAILED to install.'), (Line 4 'Chrome finished installing.'), (Line 5 'Policy declined. Reason: SECRET')))
    }
    It 'has the totals first, then the ones that need somebody' {
        & $fill; Assert-Equal (Send-TdDailyReport (Item '2026-12-27') -Now $seven 6>$null) $false; $w = Get-Mail; Assert-Equal $w.Count 1
        Assert-Equal "$($w[0].Method) $($w[0].Uri) $($w[0].Headers.Authorization)" 'Post https://graph.microsoft.com/v1.0/users/touchdown%40x.com/sendMail Bearer T https://graph.microsoft.com'
        $m = Read-Mail $w[0]; Assert-Equal ($m.To -join ',') 'it@x.com'; Assert-Equal $m.Subject 'Touchdown daily summary, Dec 27: 3 setups, 1 needs attention'
        Assert-True ($m.Html.Contains('Touchdown: Sunday, December 27, 2026')); Assert-True ($m.Html.Contains('3 setups: 1 finished, 1 in progress, 1 needs attention')); Assert-True ($m.Html.Contains('Policy: 1 accepted, 1 declined'))
        Assert-True ($m.Html.IndexOf('PC-BAD') -lt $m.Html.IndexOf('PC-GOING') -and $m.Html.IndexOf('PC-GOING') -lt $m.Html.IndexOf('PC-DONE')) 'the order'
    }
    It 'says "Finished with problems" with what is open, and still counts it as finished' {
        Reset-Fake; $c = '[{"id":"a","name":"Item A","required":true,"status":"ok","timeUtc":""},{"id":"b","name":"Zoom","required":false,"status":"late","timeUtc":""}]'; foreach ($f in 'problems', 'ready', '') { [void](Add-Run @{ DeviceName = "PC-$f"; DoneSeq = 9; Finish = $f; ChecksJson = $c }) }
        Assert-Equal ((@((Get-Report).Rows | Sort-Object Computer | ForEach-Object { "$($_.Computer) $($_.Group) $($_.Result) $($_.Open)".Trim() })) -join ',') 'PC- finished Ready to work,PC-problems finished Finished with problems Zoom,PC-ready finished Ready to work'
        [void](Send-TdDailyReport (Item '2026-12-27') -Now $seven 6>$null); $m = Read-Mail (Get-Mail)[0]; Assert-Equal $m.Subject 'Touchdown daily summary, Dec 27: 3 setups'; Assert-True ($m.Html.Contains('Finished with problems') -and $m.Html -match 'Still open</td><td[^>]*>Zoom<')
    }
    It 'says what really happened when everything is done but the policy' {
        Reset-Fake; [void](Add-Run @{ DeviceName = 'PC-OK'; Decision = 'accepted'; AcceptedUtc = '2026-12-27T15:44:00Z'; DoneSeq = 9 }); [void](Add-Run @{ DeviceName = 'PC-OPEN'; DoneSeq = 0 }); [void](Add-Run @{ DeviceName = 'PC-NO'; Decision = 'declined'; DeclinedUtc = '2026-12-27T15:44:00Z'; RecordId = $record; DoneSeq = 0 })
        Assert-Equal ((@((Get-Report).Rows | ForEach-Object { "$($_.Computer) $($_.Group) $($_.Result)" })) -join ',') 'PC-NO attention Policy declined,PC-OPEN going Waiting for the policy,PC-OK finished Ready to work'
        [void](Send-TdDailyReport (Item '2026-12-27') -Now $seven 6>$null); $m = Read-Mail (Get-Mail)[0]; Assert-Equal $m.Subject 'Touchdown daily summary, Dec 27: 3 setups, 1 needs attention'; Assert-True $m.Html.Contains('3 setups: 1 finished, 1 in progress, 1 needs attention'); Assert-Equal ([regex]::Matches($m.Html, '>Apps finished<').Count) 2; Assert-Equal @($m.Csv | ConvertFrom-Csv)[0].Result 'Policy declined'
        Set-Fake @{ List = [pscustomobject]@{ Json = @{ items = @() } } }; Assert-Equal @((Get-Report).Rows)[1].Result 'Window not closed yet' 'no policy to wait for'
    }
    It 'leaves out an app that failed and is there now, the same as an alert' {
        Reset-Fake; [void](Add-Run @{ State = 'overdue'; ChecksJson = '[{"id":"a","name":"Company Portal","required":true,"status":"ok","timeUtc":""},{"id":"b","name":"Teams","required":true,"status":"late","timeUtc":""}]' } $about @((Line 1 'Company Portal (whole computer) FAILED to install.'), (Line 2 'Teams FAILED to install.')))
        $f = @((Get-Report).Rows)[0].Failed; Assert-Equal $f.Count 1; Assert-True ($f[0] -like 'Teams: *') $f[0]
    }
    It 'has every fact about a run, and no reason for declining' {
        & $fill; [void](Send-TdDailyReport (Item '2026-12-27') -Now $seven 6>$null); $m = Read-Mail (Get-Mail)[0]
        foreach ($x in 'sam@x.com', 'SN-1', 'Contoso Book 5', 'Windows 11 Pro 25H2, build 26200.1', 'Dec 27, 9:00 AM', 'Dec 27, 9:45 AM', '45 min', 'Computer use', 'Accepted, Dec 27, 9:44 AM', $record, "policy-records/2026/12/$record.html", 'Nobody signed in yet', 'Running late', '7-Zip: the installer ran into a problem (1603)', "https://live.example/record/$record", 'https://live.example/live?run=') { Assert-True $m.Html.Contains($x) $x }
        Assert-True (-not $m.Html.Contains('Chrome')) 'it worked in the end'; Assert-True (-not $m.Html.Contains('Item B')) 'not required'; Assert-True ($m.Text -notmatch 'SECRET' -and "$($m.Html)$($m.Csv)" -notmatch 'SECRET'); Assert-True ($m.Html -match 'reason for declining is private')
        Assert-Equal $m.File 'touchdown-2026-12-27.csv'; $c = @($m.Csv | ConvertFrom-Csv); Assert-Equal $c.Count 3
        Assert-Equal "$($c[2].Person)|$($c[2].Computer)|$($c[2].'Serial number')|$($c[2].Model)|$($c[2].Started)|$($c[2].Duration)|$($c[2].Result)|$($c[2].'Policy answer')|$($c[2].'Record file')" "sam@x.com|PC-DONE|SN-1|Contoso Book 5|2026-12-27 09:00|45 min|Ready to work|accepted|policy-records/2026/12/$record.html"; Assert-Equal $c[0].'Apps that failed' '7-Zip: the installer ran into a problem (1603)'
    }
    It 'has the group tag of a setup, from Intune first, and only with the details' {
        foreach ($c in @(@{ GroupTag = 'Austin-STD' }, 'Austin-STD'), @(@{ GroupTag = '' }, 'SELF'), @(@{}, 'SELF')) {
            foreach ($d in 'true', 'false') {
                Reset-Fake; Set-Fake @{ Hooks = '[{"name":"daily-it","kind":"email","from":"touchdown@x.com","to":["it@x.com"],"types":["daily"],"details":' + $d + '}]' }; [void](Add-Run $c[0] @{ model = 'Book 5'; groupTag = 'SELF' })
                [void](Send-TdDailyReport (Item '2026-12-27') -Now $seven 6>$null); $m = Read-Mail (Get-Mail)[0]; $r = @($m.Csv | ConvertFrom-Csv)[0]
                if ($d -eq 'true') { Assert-Equal $r.'Group tag' $c[1]; Assert-True ($m.Html -match ">Group tag</td><td[^>]*>$($c[1])<") } else { Assert-True ("$($m.Html)$($m.Csv)" -notmatch 'Group tag|Austin|SELF') }
            }
        }
        Reset-Fake; [void](Add-Run @{} @{ model = 'Book 5' }); [void](Send-TdDailyReport (Item '2026-12-27') -Now $seven 6>$null); Assert-True ((Read-Mail (Get-Mail)[0]).Html -notmatch 'Group tag') 'no empty line'
    }
    It 'leaves the technical details out for a place without them, in the file too' {
        & $fill; Set-Fake @{ Hooks = '[{"name":"daily-it","kind":"email","from":"touchdown@x.com","to":["hr@x.com"],"types":["daily"],"details":false}]' }; [void](Send-TdDailyReport (Item '2026-12-27') -Now $seven 6>$null); $m = Read-Mail (Get-Mail)[0]
        foreach ($x in 'SN-1', 'Contoso', '26200', '7-Zip', '1603', '/live?run=') { Assert-True (-not "$($m.Html)$($m.Csv)".Contains($x)) $x }; Assert-True $m.Html.Contains("record/$record"); Assert-True ($m.Csv -notmatch 'Serial|Model|Windows|failed')
    }
    It 'fits a phone and dark mode' {
        & $fill; [void](Send-TdDailyReport (Item '2026-12-27') -Now $seven 6>$null); $h = (Read-Mail (Get-Mail)[0]).Html
        Assert-True ($h.Contains('name="color-scheme" content="light dark"') -and $h.Contains('width=device-width')); Assert-True ($h -notmatch '[;"]\s*(background|color)\s*:') 'no fixed text or background color'; Assert-True ($h -notmatch '[^-]width:\s*\d+px')
    }
    It 'makes hostile text harmless, in the email and in Excel' {
        Reset-Fake; $x = '<img src=x onerror=1>"''&'; [void](Add-Run @{ User = "=HYPERLINK(`"http://evil`")"; DeviceName = $x; Serial = '+1'; PolicyName = '@SUM(1)'; Decision = 'accepted'; RecordId = "../../$x" } @{ model = '-2+3'; windows = $x } @((Line 1 "$x FAILED to install.")))
        [void](Send-TdDailyReport (Item '2026-12-27') -Now $seven 6>$null); $m = Read-Mail (Get-Mail)[0]; Assert-True ($m.Html -notmatch '<img|onerror=1>[^&]'); Assert-True $m.Html.Contains('&lt;img')
        $c = @($m.Csv | ConvertFrom-Csv)[0]; Assert-Equal $c.Person "'=HYPERLINK(`"http://evil`")"; Assert-Equal $c.'Serial number' "'+1"; Assert-Equal $c.Model "'-2+3"; Assert-Equal $c.Policy "'@SUM(1)"; Assert-Equal $c.'Record file' ''; Assert-True ($m.Html -notmatch 'href="[^"]*\.\./')
    }
    It 'writes cells Excel cannot run anything from, by the same list as the pages' {
        $list = [IO.File]::ReadAllText("$PSScriptRoot\csv-cells.json") | ConvertFrom-Json; Assert-Equal $list.Count 26
        foreach ($x in $list) { Assert-Equal (& (Get-Module Touchdown.Relay) { param($v) ConvertTo-TdCsvCell $v } $x[0]) ('"' + $x[1].Replace('"', '""') + '"') $x[0] }
    }
    It 'stays small enough: the email first, then the file, and says so' {
        Reset-Fake; foreach ($n in 1..30) { [void](Add-Run @{ DeviceName = "PC-$n" }) }; Set-Fake @{ MaxReportHtml = 9000; MaxReportCsv = 4000 }; [void](Send-TdDailyReport (Item '2026-12-27') -Now $seven 6>$null); $m = Read-Mail (Get-Mail)[0]
        Assert-True ($m.Html.Length -lt 11000); Assert-True ($m.Html -match 'Showing (\d+) of 30\. The rest are in the attached file'); Assert-True ([int]$Matches[1] -ge 3); $rows = @($m.Csv | ConvertFrom-Csv).Count; Assert-True ($rows -gt 5 -and $rows -lt 30); Assert-True $m.Html.Contains("The file has the first $rows,"); Assert-True ($m.Html.Contains('30 setups:')) 'the totals still count all'
    }
    It 'keeps going when one run or its log cannot be read' {
        & $fill; $bad = Add-Run @{ DeviceName = 'PC-ODD'; AboutJson = '{bad' }; Set-Fake @{ BadLog = $bad }; $said = @(Send-TdDailyReport (Item '2026-12-27') -Now $seven 3>&1 6>$null); $m = Read-Mail (Get-Mail)[0]
        Assert-True $m.Html.Contains('PC-ODD'); Assert-True $m.Html.Contains('4 setups:'); Assert-True ($m.Html -match 'For 1 of them the log was not read'); Assert-True ("$said" -match 'could not be read' -and "$said" -notmatch 'PC-ODD|@')
        & $fill; Set-Fake @{ ReportLogSeconds = -1 }; [void](Send-TdDailyReport (Item '2026-12-27') -Now $seven 6>$null); Assert-True ((Read-Mail (Get-Mail)[0]).Html -match 'For 3 of them the log was not read') 'out of time'
    }
    It 'says nothing about a day without setups, unless a setting asks' {
        Reset-Fake; Assert-Equal (Send-TdDailyReport (Item '2026-12-27') -Now $seven 6>$null) $false; Assert-Equal (Get-Mail).Count 0; Assert-Equal (Get-Mark).State 'quiet'; Assert-Equal (Start-TdDailyReport -Now $seven.AddMinutes(15)) 0
        Reset-Fake; $env:TOUCHDOWN_REPORT_QUIET = 'True'; [void](Send-TdDailyReport (Item '2026-12-27') -Now $seven 6>$null); $m = Read-Mail (Get-Mail)[0]; Assert-Equal $m.Subject 'Touchdown daily summary, Dec 27: no setups'; Assert-True ($m.Html -match 'All quiet'); Assert-True (-not $m.File)
    }
}
Describe 'Never twice, and never lost without a word' {
    $mail = { param($Now = $seven) Send-TdDailyReport (Item '2026-12-27') -Now $Now 6>$null }
    It 'sends a day once, however often it is queued' {
        Reset-Fake; [void](Add-Run); foreach ($n in 1..3) { [void](& $mail) }; Assert-Equal (Get-Mail).Count 1; Assert-Equal "$((Get-Mark).Day) $((Get-Mark).State)" '2026-12-27 sent'
        [void](Send-TdDailyReport (Item '2026-12-26') -Now $seven 6>$null); Assert-Equal (Get-Mail).Count 1 'an older one that comes late'
        Assert-Equal (Start-TdDailyReport -Now $seven.AddMinutes(15)) 0
        $q = @((Get-Queue) | Where-Object Queue -eq 'touchdown-history'); Assert-Equal $q.Count 1; Assert-Equal $q[0].Message.rows[0].Detail 'Sent the daily summary of 2026-12-27 to daily-it, setups: 1'; Assert-True (($q | ConvertTo-Json -Depth 6) -notmatch '@x\.com')
    }
    It 'lets one of two copies win' {
        Reset-Fake; [void](Add-Run); $key = & $mod { "daily-$((Get-TdSha256 'daily-it').Substring(0, 24))" }
        # The other one claims after this one looked, while it is still reading the runs.
        & $mod { $script:RealNew = ${function:script:New-TdDailyReport}; function script:New-TdDailyReport { param($Day, $Details, $Now) [void](Save-TdReportMark -Name 'daily-it' -Day $Day -State sending -Now $Now); & $script:RealNew -Day $Day -Details $Details -Now $Now } }
        try { Assert-Equal (& $mail) $false } finally { & $mod { Set-Item function:script:New-TdDailyReport $script:RealNew } }
        Assert-Equal (Get-Mail).Count 0; Assert-Equal (Get-Mark).State 'sending'
    }
    It 'claims before it sends, and a crash halfway does not send again' {
        Reset-Fake; [void](Add-Run); $script:seen = ''; Set-Fake @{ BeforeSend = { $script:AtSend = ($script:Rows.Values | ForEach-Object { $_.Json | ConvertFrom-Json } | Where-Object { Get-TdProp $_ 'Place' }).State } }; [void](& $mail); Assert-Equal (& $mod { $script:AtSend }) 'sending'
        Reset-Fake; [void](Add-Run); [void](Save-TdReportMark -Name 'daily-it' -Day ([DateTime]'2026-12-27') -State sending -Now $seven); [void](& $mail); Assert-Equal (Get-Mail).Count 0
        Assert-Equal (Start-TdDailyReport -Now $seven.AddMinutes(15)) 0; $said = @(Start-TdDailyReport -Now $seven.AddMinutes(45) 2>&1); Assert-True ("$($said[0])" -match 'may or may not have arrived.*Send-TouchdownReport'); Assert-Equal @(Start-TdDailyReport -Now $seven.AddMinutes(60) 2>&1).Count 1 'said once'
        Assert-Equal (Start-TdDailyReport -Now $seven.AddDays(1)) 1; Assert-Equal @((Get-Queue) | Where-Object { $_.Message.Type -eq 'daily' })[0].Message.Day '2026-12-28' 'the next day goes on'
    }
    It 'tries again when it surely did not leave' {
        foreach ($no in 403, 429, 503, 'NameResolutionError', 'ConnectionError') {
            Reset-Fake; [void](Add-Run); Set-Fake @{ Answer = $no }; $why = ''; try { [void](& $mail) } catch { $why = "$($_.Exception.Message)" }
            Assert-True ($why -like "Sending the daily summary of 2026-12-27 to 'daily-it' failed*") "$no > $why"; Assert-True ($why -notmatch '@|%40|graph') $why; Assert-Equal ($why -match 'Set-TouchdownMailbox') ($no -eq 403); Assert-Equal "$((Get-Mark).State) $((Get-Mark).Tries)" 'waiting 1'
            Set-Fake @{ Answer = 202 }; [void](& $mail); Assert-Equal (Get-Mark).State 'sent'; Assert-Equal (Get-Mail).Count 2
        }
    }
    It 'does not try again when it may have left' {
        foreach ($maybe in 500, 502, 504, 'ResponseEnded', 'Unknown') {
            Reset-Fake; [void](Add-Run); Set-Fake @{ Answer = $maybe }; $said = @(& $mail 2>&1); Assert-True ("$($said[0])" -match 'may or may not have arrived') "$maybe > $said"; Assert-True ("$said" -notmatch '@|%40'); Assert-Equal (Get-Mark).State 'unsure'
            Set-Fake @{ Answer = 202 }; [void](& $mail); Assert-Equal (Get-Mail).Count 1; Assert-Equal (Start-TdDailyReport -Now $seven.AddMinutes(60)) 0
        }
    }
    It 'comes back after the queue gave up, a few times, and then goes on with the next day' {
        Reset-Fake; [void](Add-Run); Set-Fake @{ Answer = 403 }; $n = 0
        for ($t = $seven; $t -lt $seven.AddHours(12); $t = $t.AddMinutes(15)) { [void](Start-TdDailyReport -Now $t 2>$null); foreach ($q in (Get-Queue)) { foreach ($try in 1..8) { try { [void](Send-TdDailyReport (Item $q.Message.Day) -Now $t.AddSeconds($try) 6>$null) } catch { $n++ } } } }
        Assert-Equal $n 24; Assert-Equal (Get-Mark).State 'failed'; Set-Fake @{ Answer = 202 }; Assert-Equal (Start-TdDailyReport -Now $seven.AddDays(1)) 1; Assert-Equal (Get-Queue)[-1].Message.Day '2026-12-28'
    }
    It 'waits when the runs, the sign-in or the list of places cannot be read, and loses nothing' {
        Reset-Fake; [void](Add-Run); Set-Fake @{ TokenDown = $true }; Assert-Throws { & $mail } 'no token'; Assert-Equal (Get-Mark).State 'waiting'; Set-Fake @{ TokenDown = $false }; [void](& $mail); Assert-Equal (Get-Mail).Count 1
        Reset-Fake; [void](Add-Run); Set-Fake @{ TableDown = $true }; Assert-Throws { & $mail } '*table is down*'; Assert-Equal (Start-TdDailyReport -Now $seven 2>$null) 0; Set-Fake @{ TableDown = $false }; Assert-Equal (Start-TdDailyReport -Now $seven.AddMinutes(15)) 1; [void](& $mail); Assert-Equal (Get-Mail).Count 1
        Reset-Fake; Set-Fake @{ VaultDown = $true }; Assert-Throws { Start-TdDailyReport -Now $seven } 'no list'
    }
    It 'does not send twice when only the note afterwards fails' {
        Reset-Fake; [void](Add-Run); Set-Fake @{ QueueDown = 'touchdown-history' }; Assert-Equal @(& $mail 3>$null)[-1] $false; [void](& $mail); Assert-Equal (Get-Mail).Count 1
        Reset-Fake; [void](Add-Run); Set-Fake @{ BeforeSend = { $script:TableDown = $true } }; Assert-Equal @(& $mail 3>$null)[-1] $false; Set-Fake @{ TableDown = $false; BeforeSend = $null }; [void](& $mail); Assert-Equal (Get-Mail).Count 1
    }
    It 'refuses a message that makes no sense' {
        Reset-Fake; [void](Add-Run)
        foreach ($x in @('2026-12-27', 'nobody'), @('2026-12-27', 'it'), @('2026-12-27', 'mail'), @('2026-12-29', 'daily-it'), @('2026-10-01', 'daily-it'), @('yesterday', 'daily-it'), @('', 'daily-it')) { $said = @(Send-TdDailyReport (Item $x[0] $x[1]) -Now $seven 3>&1); Assert-Equal $said.Count 2 "$x"; Assert-True ($said[1] -is [bool] -and -not $said[1]) }
        Assert-Equal (Get-Mail).Count 0
    }
    It 'the timer never throws, and leaves the marks out of the clean-up and the live page' {
        Reset-Fake; $timer = "$root\Relay\Report\run.ps1"; $path = $env:PSModulePath; $env:PSModulePath = "$root\Relay\Modules;$path"
        try { Set-Fake @{ VaultDown = $true }; $said = @(& $timer 2>&1); Assert-True ("$said" -match 'could not be queued: no list') "$said" } finally { $env:PSModulePath = $path }
        [void](Save-TdReportMark -Name 'daily-it' -Day ([DateTime]'2020-01-01') -State sent -Now $seven); $m = Get-Mark; Assert-True (-not $m.LastSeenUtc); Assert-Equal (Test-TdRunOld $m '2030-01-01T00:00:00Z') $false
        $f = Get-Content "$root\Relay\Report\function.json" -Raw | ConvertFrom-Json; Assert-Equal "$($f.bindings[0].type) $($f.bindings[0].schedule)" 'timerTrigger 0 */15 * * * *'
    }
}
Describe 'Sending one by hand' {
    It 'goes through the same queue function, whatever was sent before, and leaves the morning one alone' {
        Reset-Fake; $now = [DateTime]::UtcNow; $day = [TimeZoneInfo]::ConvertTimeBySystemTimeZoneId($now, 'America/Chicago').Date.AddDays(-1); $noon = [TimeZoneInfo]::ConvertTimeToUtc($day.AddHours(12), [TimeZoneInfo]::FindSystemTimeZoneById('America/Chicago')).ToString('yyyy-MM-ddTHH:mm:ssZ')
        [void](Add-Run @{ FirstSeenUtc = $noon; ChangedUtc = $noon; LastSeenUtc = $noon })
        foreach ($d in '', $day.ToString('yyyy-MM-dd')) { Assert-Equal (Send-TdNotification @{ Webhook = 'mail'; Type = 'daily'; Ask = $true; Day = $d } 6>$null) $false }          # "mail" does not get the morning one
        $w = Get-Mail; Assert-Equal $w.Count 2; $m = Read-Mail $w[0]; Assert-Equal ($m.To -join ',') 'desk@x.com'; Assert-True ($m.Html -match 'Sent again by an admin'); Assert-True ($m.Html -match '1 setup: 1 finished'); Assert-True (-not (Get-Mark)) 'no claim'
        Reset-Fake; [void](Send-TdNotification @{ Webhook = 'daily-it'; Type = 'daily'; Ask = $true } 6>$null); Assert-True ((Read-Mail (Get-Mail)[0]).Html -match 'All quiet') 'also without setups, so a test always arrives'
        Reset-Fake; [void](Send-TdDailyReport ([pscustomobject]@{ Webhook = 'daily-it'; Ask = $true; Day = '2026-12-28' }) -Now $seven 6>$null); Assert-True ((Read-Mail (Get-Mail)[0]).Html -match 'No setups so far on this day')
    }
    It 'asks the relay the same way as the test alert' {
        . "$root\Azure\Touchdown.Alerts.ps1"; $asked = [Collections.Generic.List[object]]::new(); function Invoke-Arm { param($Method, $Path, $Body) $asked.Add([pscustomobject]@{ To = "$Method $Path"; Message = $Body.input | ConvertFrom-Json }) }
        $relay = [pscustomobject]@{ Id = '/relay' }; Send-TdTestAlert $relay t; Send-TdReportNow -Relay $relay -Name t; Send-TdReportNow -Relay $relay -Name t -Day '2026-12-27'
        Assert-Equal @($asked.To | Select-Object -Unique).Count 1; Assert-Equal "$($asked[1].Message.Type) $($asked[1].Message.Ask) [$($asked[1].Message.Day)] [$($asked[2].Message.Day)]" 'daily True [] [2026-12-27]'
        foreach ($c in @('7', '7 AM'), @('0', '12 AM'), @('18', '6 PM'), @('', '7 AM'), @('99', '7 AM')) { Assert-Equal (Get-TdHourText $c[0]) $c[1] }
    }
    It 'a computer cannot ask for one' { Assert-True ('daily' -notin (& $mod { $script:EventTypes })); Assert-True ('daily' -notin (& $mod { $script:MessageTypes })) }
}
Describe 'Setting it up' {
    $plan = Get-Content "$root\Azure\azuredeploy.json" -Raw | ConvertFrom-Json -Depth 60
    It 'has the hour and the quiet days in the template, for the relay only' {
        Assert-Equal "$($plan.parameters.reportHour.defaultValue) $($plan.parameters.reportWhenQuiet.defaultValue)" '7 False'; Assert-Equal (@($plan.variables.reportSettings.name) -join ',') 'TOUCHDOWN_REPORT_HOUR,TOUCHDOWN_REPORT_QUIET'
        $sites = @($plan.resources | Where-Object type -eq 'Microsoft.Web/sites'); Assert-Equal (@($sites | Where-Object { $_.properties.siteConfig.appSettings -match 'reportSettings' }).name -join ',') "[variables('relay')]"
    }
    It 'keeps both when the deployment runs again' {
        . "$root\Azure\Touchdown.Deploy.ps1"; $now = @{ timeZone = 'UTC'; reportHour = '0'; reportWhenQuiet = $true }
        $s = Select-TdDeploySetting -Now $now; Assert-Equal "$($s.reportHour) $($s.reportWhenQuiet)" '0 True' 'midnight counts'; $s = Select-TdDeploySetting -Now $now -Given @{ ReportHour = 6; ReportWhenQuiet = $false }; Assert-Equal "$($s.reportHour) $($s.ContainsKey('reportWhenQuiet'))" '6 False'
        foreach ($odd in '', '24', 'soon') { Assert-True (-not (Select-TdDeploySetting -Now @{ timeZone = 'UTC'; reportHour = $odd }).ContainsKey('reportHour')) $odd }; foreach ($k in $s.Keys) { Assert-True ([bool]$plan.parameters.$k) $k }
    }
    It 'adds nothing to what other places get' {
        Reset-Fake; $all = @(& $mod { Get-TdWebhook }); foreach ($n in 'mail', 'old') { Assert-Equal (Test-TdHookWants ($all | Where-Object name -eq $n) 'daily') $false $n }
        Assert-True (-not (New-TdMessageInfo -Run ([pscustomobject]@{ ChecksJson = '[]'; LogJson = (ConvertTo-Json @(Line 1 'Chrome FAILED to install.')) }) -Type completed).PSObject.Properties['failures']) 'queued messages do not grow'
    }
}

# ---------------------------------------------------------------- policy records
. "$root\Azure\Touchdown.RecordSearch.ps1"
$script:Files = [ordered]@{}; $script:Say = $null; $script:Asked = [Collections.Generic.List[string]]::new()
function Get-AzAccessToken { param($ResourceUrl) if ($ResourceUrl -ne 'https://storage.azure.com/') { throw 'wrong token' }; [pscustomobject]@{ Token = (ConvertTo-SecureString 'tok' -AsPlainText -Force) } }
function Get-AzContext { [pscustomobject]@{ Tenant = [pscustomobject]@{ Id = 't' } } }
function Out-Host { $script:Shown = $input | Out-String }
function Connect-AzAccount { throw 'should not sign in again' }
function Invoke-WebRequest {
    param($Uri, $Method, $Authentication, $Token, $Headers, [switch]$SkipHttpErrorCheck, $TimeoutSec)
    if ($Method -ne 'Get') { throw 'Only reading is allowed.' }; if ($Authentication -ne 'Bearer' -or -not $Token -or -not $Headers['x-ms-version']) { throw 'Not signed in the right way.' }
    $script:Asked.Add($Uri); $out = { param($Code, $Text, $Why) [pscustomobject]@{ StatusCode = $Code; RawContentStream = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes("$Text")); Headers = @{ 'x-ms-error-code' = @($Why) } } }
    if ($script:Say -is [string]) { throw $script:Say }; if ($script:Say) { return & $out $script:Say[0] '' $script:Say[1] }
    $base = 'https://recs.blob.core.windows.net/policy-records'
    if ($Uri -match '\?restype=container&comp=list(?:&marker=(.+))?$') {          # three files on a page
        $names = @($script:Files.Keys); $from = if ($Matches[1]) { [int]([uri]::UnescapeDataString($Matches[1]) -replace '\D') } else { 0 }
        $x = foreach ($k in $names[$from..([Math]::Min($from + 2, $names.Count - 1))]) { "<Blob><Name>$k</Name><Properties><Last-Modified>$($script:Files[$k].At.ToString('R'))</Last-Modified></Properties></Blob>" }
        return & $out 200 "$([char]0xFEFF)<?xml version=`"1.0`" encoding=`"utf-8`"?><EnumerationResults><Blobs>$x</Blobs><NextMarker>$(if ($from + 3 -lt $names.Count) { "m/$($from + 3)" })</NextMarker></EnumerationResults>"
    }
    $f = $script:Files[$Uri.Substring($base.Length + 1)]; if ($f) { & $out 200 $f.Text } else { & $out 404 '' 'BlobNotFound' }
}
function Add-Record {
    param([int]$N, $User, $Computer, $Serial, $At, $Primary = $User, $Month = '2026/12')
    $id = 'TD-{0}-{1:X20}' -f $Month.Replace('/', ''), $N; $when = [DateTime]::SpecifyKind([DateTime]$At, 'Utc')
    $j = [ordered]@{ schema = 1; recordId = $id; decision = 'accepted'; userCheck = @{ result = 'match' }; fromIntune = @{ deviceName = $Computer; serial = $Serial; primaryUser = $Primary }; reportedByComputer = @{ user = $User; email = $User; deviceName = 'FAKE'; serial = ''; eventUtc = $when.ToString('yyyy-MM-ddTHH:mm:ssZ'); policy = @{ name = 'Computer use'; decidedUtc = $when.ToString('yyyy-MM-ddTHH:mm:ssZ'); reason = '' } } }
    $script:Files["$Month/$id.html"] = @{ Text = "<h1>$id</h1>"; At = $when }; $script:Files["$Month/$id.json"] = @{ Text = ($j | ConvertTo-Json -Depth 5); At = $when }; $id
}
$one = Add-Record 1 'sam@x.com' 'PC-1' 'SN-100' '2026-12-10T18:00:00'; $two = Add-Record 2 'alex@x.com' 'PC-2' 'SN-200' '2026-12-20T18:00:00' 'Sam.Two@x.com'; $three = Add-Record 3 'jo@x.com' 'LAB-3' 'SN-300' '2026-12-27T18:00:00' 'jo@x.com' '2019/01'
$script:Files['policies/abc.pdf'] = @{ Text = 'pdf'; At = [DateTime]'2026-12-27' }
# The script itself, without the check for the Az module. Everything it says and gives back comes along.
$tool = [scriptblock]::Create(((Get-Content "$root\Azure\Get-TouchdownRecord.ps1" -Raw) -replace '(?m)^#Requires.*$').Replace('$PSScriptRoot', "$root\Azure"))
$find = { param([hashtable]$With = @{}) @(& $tool -StorageName recs -PassThru @With 6>$null).Record -join ',' }

Describe 'Finding policy records' {
    It 'finds by person, computer and serial number, over every page of the list' {
        Assert-Equal (& $find @{ Person = 'SAM@x.com' }) $one; Assert-Equal (& $find @{ Person = 'sam' }) "$one,$two" 'also the primary user in Intune'; Assert-Equal (& $find @{ ComputerName = 'pc-' }) "$one,$two"; Assert-Equal (& $find @{ Serial = 'SN-300' }) $three
        Assert-Equal (& $find @{ Person = 'sam'; Serial = '200' }) $two 'all of it must fit'; Assert-Equal (& $find @{ Person = '*' }) '' 'as typed'; Assert-Equal (& $find @{ Person = '[a' }) ''
    }
    It 'goes by when a record arrived, and does not open the others' {
        $script:Asked.Clear(); Assert-Equal (& $find @{ From = '2026-12-20'; To = '2026-12-20' }) $two; Assert-Equal @($script:Asked | Where-Object { $_ -like '*.json' }).Count 1
        Assert-Equal (& $find @{ From = '2026-12-21' }) $three 'a computer with a wrong clock put it in 2019'; Assert-Equal (& $find @{ To = '2026-12-15' }) $one
    }
    It 'opens one record by its number, typed in any way' { $script:Asked.Clear(); Assert-Equal (& $find @{ RecordId = " $($two.ToLower()) " }) $two; Assert-Equal $script:Asked.Count 1; Assert-Equal @(& $tool -StorageName recs -PassThru -RecordId ('TD-202612-' + 'F' * 20) 3>&1 6>$null | ForEach-Object { "$_" })[0] "There is no record TD-202612-$('F' * 20)." }
    It 'shows a table with what matters' {
        $t = (& $tool -StorageName recs -Person 'jo@' 6>&1 | Out-String); Assert-True ($t -match 'Records found: 1\.'); Assert-True ($script:Shown -match "Answered.+Person.+Record" -and $script:Shown.Contains($three)); $r = @(& $tool -StorageName recs -Person 'jo@' -PassThru 6>$null)[0]
        Assert-Equal (@($r.PSObject.Properties.Name) -join ',') 'Answered,Answer,Person,Computer,Serial,Policy,NameCheck,Record'; Assert-Equal "$($r.Answer) $($r.Computer) $($r.Serial)" 'accepted LAB-3 SN-300'
    }
    It 'saves the page and the data as they are, and never writes over a different file' {
        $dir = Join-Path $TestDrive 'out folder'; $say = & $tool -StorageName recs -Person 'jo@' -Save $dir 6>&1 | Out-String; Assert-True ($say -match 'Files in .+: 2\.'); Assert-Equal ((Get-ChildItem $dir).Name -join ',') "$three.html,$three.json"
        foreach ($e in 'html', 'json') { Assert-Equal ([IO.File]::ReadAllText("$dir\$three.$e")) $script:Files["2019/01/$three.$e"].Text }
        Set-Content "$dir\$three.html" 'mine'; $say = @(& $tool -StorageName recs -Person 'jo@' -Save $dir 3>&1 6>$null | ForEach-Object { "$_" }); Assert-True ("$say" -match 'already there and is different'); Assert-Equal (Get-Content "$dir\$three.html") 'mine'
    }
    It 'says what is wrong in plain words' {
        foreach ($c in @(@{ RecordId = 'TD-1' }, '*not a record number*'), @(@{ RecordId = '../../x' }, '*not a record number*'), @(@{ From = '12/27/2026' }, '*not a day for -From*'), @(@{ From = '2026-12-27'; To = '2026-12-01' }, '-From is after -To.'), @(@{ RecordId = $one; From = '2026-12-01' }, '*leave out -From*')) { $script:Asked.Clear(); $w = $c[0]; Assert-Throws { & $tool -StorageName recs @w } $c[1]; Assert-Equal $script:Asked.Count 0 }
        try {
            foreach ($c in @((403, 'AuthorizationPermissionMismatch'), '*Storage Blob Data Reader*'), @((403, 'AuthorizationFailure'), '*network rules*'), @((404, 'ContainerNotFound'), '*records account*'), @((401, 'InvalidAuthenticationInfo'), '*another company*'), @((500, 'InternalError'), '*HTTP 500 InternalError*'), @('No such host is known', '*Could not reach*')) { $script:Say = $c[0]; Assert-Throws { & $tool -StorageName recs -Person x } $c[1]; Assert-Throws { & $tool -StorageName recs -RecordId $one } $c[1] }
        } finally { $script:Say = $null }
    }
    It 'skips a file it cannot read and goes on' { $script:Files["2026/12/$one.json"].Text = '{bad'; $out = @(& $tool -StorageName recs -ComputerName 'PC-' -PassThru 3>&1 6>$null); Assert-True ("$($out[0])" -match "$one could not be read"); Assert-Equal $out[1].Record $two }
    It 'only ever reads' { foreach ($f in 'Get-TouchdownRecord.ps1', 'Touchdown.RecordSearch.ps1') { Assert-True ((Get-Content "$root\Azure\$f" -Raw) -notmatch "-Method\s+'?(Put|Post|Delete|Patch|Merge)") $f } }
}
} finally { foreach ($k in $envWas.Keys) { [Environment]::SetEnvironmentVariable($k, $envWas[$k]) }; Remove-Module Touchdown.Relay -Force -ErrorAction SilentlyContinue }
