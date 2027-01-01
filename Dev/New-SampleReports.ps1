<#
  Makes the report in every format from 12 made-up computers, with the real code, to look at on this PC. Nothing is read from Azure and nothing is sent.
    .\Dev\New-SampleReports.ps1 -To C:\Temp\reports            one file of each format
    .\Dev\New-SampleReports.ps1 -To C:\Temp\reports -Count 1000
#>
param([Parameter(Mandatory)][string]$To, [int]$Count = 12, [string[]]$LeaveOut, [ValidateSet('day', 'week', 'month')][string]$Every = 'week')
Import-Module "$PSScriptRoot\..\Relay\Modules\Touchdown.Relay" -Force
$was = $env:TOUCHDOWN_TIMEZONE, $env:TOUCHDOWN_LIVE_URL; $env:TOUCHDOWN_TIMEZONE = 'America/Chicago'; $env:TOUCHDOWN_LIVE_URL = 'https://touchdown.contoso.example'
try {
    & (Get-Module Touchdown.Relay) {
        param($To, $Count, $LeaveOut, $Every)
        $people = 'jordan.lee', 'alex.kim', 'casey.moore', 'sam.rivera', 'morgan.diaz', 'taylor.nguyen', 'robin.haas', 'zoë.lefèvre', 'björn.ångström', 'łucja.żółć', 'maximiliana.featherstonehaugh-montgomery', 'pat.oneill'
        $models = @('Dell Inc.', 'Latitude 5450'), @('LENOVO', 'ThinkPad T14 Gen 5'), @('HP', 'EliteDesk 800 G9'), @('HP', 'EliteBook 840 G11'); $sites = 'Austin-STD', 'Lyon-STD', 'Chicago-STD', ''
        $how = 'ready', 'ready', 'problems', 'ready', 'failed', 'ready', 'boxed', 'ready', 'quiet', 'ready', 'prefailed', 'late'
        $script:SampleRows = @(for ($i = 0; $i -lt $Count; $i++) {
            $h = $how[$i % 12]; $start = [DateTime]::new(2026, 12, 21, 14, 5, 0).AddMinutes(($i % 12) * 791 % 9300 + $i); $t = { param($m) $start.AddMinutes($m).ToString('yyyy-MM-ddTHH:mm:ssZ') }; $took = 41 + $i * 17 % 38; $nobody = $h -in 'boxed', 'prefailed'
            $done = $h -in 'ready', 'problems'; $m = $models[$i % 4]; $bad = $h -in 'problems', 'failed', 'late'; $mail = if ($nobody) { '' } else { "$($people[$i % 12])@contoso.example" }
            $now = if ($h -eq 'late') { [DateTime]::new(2026, 12, 28, 12, 55, 0).ToString('yyyy-MM-ddTHH:mm:ssZ') } else { & $t $took }
            [pscustomobject]@{
                PartitionKey = [guid]::NewGuid().ToString(); RowKey = [guid]::NewGuid().ToString(); DeviceName = 'PC-{0:0000}' -f ($i + 1); Serial = 'SN{0}' -f (70000 + $i * 913); User = $mail; OsBuild = '26200.1'
                State = $(if ($done) { 'completed' } elseif ($nobody) { 'setup' } elseif ($h -eq 'failed') { 'failed' } elseif ($h -eq 'late') { 'overdue' } else { 'active' })
                StartedUtc = (& $t 0); FirstSeenUtc = (& $t 0); ChangedUtc = (& $t $took); LastSeenUtc = $now; FinishedUtc = $(if ($done) { & $t $took }); BeganUtc = (& $t 0); EndedUtc = $(if ($done -or $h -eq 'failed') { & $t $took })
                Finish = $(if ($done) { @{ ready = 'ready'; problems = 'problems' }[$h] }); DoneSeq = $(if ($done) { 9 } else { 0 }); Decision = $(if ($done) { 'accepted' }); AcceptedUtc = $(if ($done) { & $t ($took - 1) }); PolicyName = 'Computer use policy'; RecordId = $(if ($done) { 'TD-202612-{0:X20}' -f (11223344556677 * ($i + 3)) })
                GroupTag = $sites[$i % 4]; SetupUtc = (& $t 0); ProvisionedUtc = $(if ($h -eq 'boxed') { & $t $took }); PreJson = $(if ($nobody) { ConvertTo-Json @{ by = 'windows'; start = (& $t 0); done = $(if ($h -eq 'boxed') { & $t $took }); failed = $(if ($h -eq 'prefailed') { & $t $took }); why = $(if ($h -eq 'prefailed') { 'An app that is needed did not install' }) } })
                AboutJson = (ConvertTo-Json @{ email = $mail; manufacturer = $m[0]; model = $m[1]; windows = 'Windows 11 Pro 25H2'; build = '26200.1' })
                ChecksJson = (ConvertTo-Json @(@{ id = 'a'; name = 'Company Portal'; required = $true; status = 'ok' }, @{ id = 'b'; name = 'Zscaler Client Connector'; required = $true; status = $(if ($bad) { 'late' } elseif ($h -in 'quiet', 'prefailed') { 'waiting' } else { 'ok' }) }, @{ id = 'c'; name = 'OneDrive'; required = $false; status = $(if ($done -or $h -eq 'boxed') { 'ok' } else { 'waiting' }) }))
                StatsJson = $(if ($h -in 'problems', 'failed') { '{"times":{},"late":[],"bad":[],"apps":[{"n":"Zscaler Client Connector","s":60,"f":1,"y":"The installer ended with code 1603."}]}' } else { '' })
            }
        })
        function script:Get-TdReportRun { $script:SampleRows }; function script:Get-TdRun { }
        $now = [DateTimeOffset]$(if ($Every -eq 'month') { '2027-01-01T13:00:00Z' } else { '2026-12-28T13:00:00Z' }); $last = [DateTime]$(if ($Every -eq 'month') { '2026-12-31' } else { '2026-12-27' }); $days = Get-TdReportPeriod $Every $last -Now $now; $r = New-TdReport -From $days.From -To $days.To -LeaveOut $LeaveOut -Now $now
        [void](New-Item -ItemType Directory -Force $To)
        foreach ($f in $script:ReportFormats.Keys) { $w = [Diagnostics.Stopwatch]::StartNew(); $x = ConvertTo-TdReportFile $r $f; [IO.File]::WriteAllBytes((Join-Path $To $x.Name), $x.Bytes); '{0}  {1:n0} KB  {2:n1} s' -f (Join-Path $To $x.Name), ($x.Bytes.Length / 1024), $w.Elapsed.TotalSeconds }
    } $To $Count $LeaveOut $Every
} finally { $env:TOUCHDOWN_TIMEZONE, $env:TOUCHDOWN_LIVE_URL = $was; Remove-Module Touchdown.Relay }
