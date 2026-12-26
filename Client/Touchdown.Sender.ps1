<#
  Touchdown.Sender.ps1
  Runs as SYSTEM. Collects what the window reports, writes the audit log,
  and sends it to the relay. Anything that came from the window is treated
  as untrusted, because any user can write to the drop folder.
  Windows PowerShell 5.1. Keep this file plain ASCII.
#>

$script:MaxDropBytes = 16KB
$script:MaxDropsPerPass = 200
$script:MaxEventsPerRun = 500
$script:MaxLogBytes = 5MB
$script:LastSendError = ''

function Get-TdPaths {
    param([Parameter(Mandatory)][string]$Root)
    [pscustomobject]@{
        Root = $Root; Config = "$Root\touchdown.json"; Drop = "$Root\Drop"; Queue = "$Root\Private\Queue"; Runs = "$Root\Private\Runs"
        Logs = "$Root\Logs"; Audit = "$Root\Logs\touchdown-audit.jsonl"
    }
}

function Limit-TdText {
    param($Value, [int]$Max)
    $s = ([string]$Value -replace '\p{C}', ' ').Trim()
    if ($s.Length -gt $Max) { $s.Substring(0, $Max) } else { $s }
}

function Write-TdAudit {
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)][string]$Action, [hashtable]$Data = @{})
    $f = $Paths.Audit
    if ((Test-Path -LiteralPath $f) -and (Get-Item -LiteralPath $f).Length -gt $script:MaxLogBytes) {
        Move-Item -LiteralPath $f -Destination ($f -replace '\.jsonl$', '.old.jsonl') -Force      # one older file is kept
    }
    $e = [ordered]@{ timeUtc = [DateTime]::UtcNow.ToString('o'); device = $env:COMPUTERNAME; action = $Action }
    foreach ($k in $Data.Keys | Sort-Object) { $e[$k] = $Data[$k] }
    [IO.File]::AppendAllText($f, (($e | ConvertTo-Json -Compress -Depth 5) + "`r`n"))
}

function Write-TdEventLog {
    param([int]$Id, [string]$Message, [string]$Level = 'Information')
    try { Write-EventLog -LogName Application -Source Touchdown -EventId $Id -EntryType $Level -Message $Message -ErrorAction Stop } catch { }
}

# ---------------------------------------------------------------- who is this
function Get-TdUserName {
    param([string]$Sid)
    $k = "HKLM:\SOFTWARE\Microsoft\IdentityStore\Cache\$Sid\IdentityCache\$Sid"
    $upn = (Get-ItemProperty -LiteralPath $k -ErrorAction SilentlyContinue).UserName
    if ($upn) { return $upn }
    try { (New-Object Security.Principal.SecurityIdentifier $Sid).Translate([Security.Principal.NTAccount]).Value } catch { $Sid }
}

function Get-TdConsoleSid {
    $p = Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($p) { (Invoke-CimMethod -InputObject $p -MethodName GetOwnerSid -ErrorAction SilentlyContinue).Sid }
}

$script:DeviceInfo = $null
function Get-TdDeviceInfo {
    if (-not $script:DeviceInfo) {
        $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
        $serial = ([string](Get-CimInstance Win32_BIOS -ErrorAction SilentlyContinue).SerialNumber).Trim()
        if ($serial -match '^(Default string|To be filled by O\.E\.M\.|System Serial Number|None|0+)$') { $serial = '' }   # filler text, not a serial
        $script:DeviceInfo = [pscustomobject]@{
            Name = $env:COMPUTERNAME; Serial = $serial
            OsBuild = "$($cv.CurrentBuild).$($cv.UBR)"
        }
    }
    $script:DeviceInfo
}

function Get-TdDeviceCertificate {
    <# The ID card Intune gave this device. Only SYSTEM can use its key. #>
    Get-ChildItem Cert:\LocalMachine\My -ErrorAction SilentlyContinue |
        Where-Object { $_.Issuer -match 'Microsoft Intune.*MDM Device CA' -and $_.HasPrivateKey -and $_.NotAfter -gt (Get-Date) -and $_.NotBefore -lt (Get-Date) } |
        Sort-Object NotAfter -Descending | Select-Object -First 1
}

# ---------------------------------------------------------------- reading the drop folder
function ConvertFrom-TdDrop {
    <# Checks one note from the window. Returns $null for anything odd. #>
    param([string]$Json, $Config)
    try { $j = $Json | ConvertFrom-Json } catch { return $null }
    if (-not $j -or $j -is [array] -or $j.schema -ne 1) { return $null }
    $id = [guid]::Empty; $t = [DateTimeOffset]::MinValue; $s = [DateTimeOffset]::MinValue
    $inv = [Globalization.CultureInfo]::InvariantCulture; $style = [Globalization.DateTimeStyles]::AssumeUniversal
    if (-not [guid]::TryParse([string]$j.runId, [ref]$id)) { return $null }
    if (-not [DateTimeOffset]::TryParse([string]$j.timeUtc, $inv, $style, [ref]$t)) { return $null }
    if (-not [DateTimeOffset]::TryParse([string]$j.startedUtc, $inv, $style, [ref]$s)) { return $null }
    if ($j.type -notin 'started', 'check', 'paused', 'resumed', 'overdue', 'completed', 'accepted') { return $null }
    if ($j.type -eq 'check' -and ($j.status -notin 'waiting', 'ok', 'late' -or $j.itemId -notin @($Config.items | ForEach-Object { $_.id }))) { return $null }
    [pscustomobject]@{
        runId = $id.ToString(); type = [string]$j.type; timeUtc = $t.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ'); startedUtc = $s.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ')
        itemId = (Limit-TdText $j.itemId 40); status = (Limit-TdText $j.status 20); detail = (Limit-TdText $j.detail 300)
    }
}

function Read-TdDrop {
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config)
    foreach ($f in @(Get-ChildItem -LiteralPath $Paths.Drop -Filter *.json -File -Force -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -First $script:MaxDropsPerPass)) {
        if ($f.Attributes -band [IO.FileAttributes]::ReparsePoint -or $f.Length -gt $script:MaxDropBytes) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue; continue }
        try { $fs = [IO.File]::Open($f.FullName, 'Open', 'Read', 'None') } catch { continue }       # still being written
        try {
            $sid = $fs.GetAccessControl().GetOwner([Security.Principal.SecurityIdentifier]).Value    # the file owner, not what the file claims
            $buf = New-Object byte[] $script:MaxDropBytes
            $json = [Text.Encoding]::UTF8.GetString($buf, 0, $fs.Read($buf, 0, $buf.Length))
        } finally { $fs.Dispose() }
        Remove-Item -LiteralPath $f.FullName -Force
        $e = ConvertFrom-TdDrop -Json $json -Config $Config
        if (-not $e) { Write-TdAudit $Paths 'ignored' @{ reason = 'A note in the drop folder was not valid.'; owner = $sid }; continue }
        if ($sid -eq 'S-1-5-32-544') { $c = Get-TdConsoleSid; if ($c) { $sid = $c } }
        $e | Add-Member -NotePropertyName sid -NotePropertyValue $sid -PassThru
    }
}

# ---------------------------------------------------------------- runs
function Get-TdRunFile { param($Paths, [string]$RunId) Join-Path $Paths.Runs "$RunId.json" }

function Read-TdRun {
    param($Paths)
    foreach ($f in @(Get-ChildItem -LiteralPath $Paths.Runs -Filter *.json -File -ErrorAction SilentlyContinue)) {
        try { Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
    }
}

function Save-TdRunFile {
    param($Paths, $Run)
    $f = Get-TdRunFile $Paths $Run.runId
    [IO.File]::WriteAllText("$f.tmp", ($Run | ConvertTo-Json -Depth 5))
    Move-Item -LiteralPath "$f.tmp" -Destination $f -Force
}

function ConvertTo-TdHtml { param($Text) [Net.WebUtility]::HtmlEncode([string]$Text) }

function Write-TdCertificate {
    param($Paths, $Run, $Config)
    $d = Get-TdDeviceInfo
    $rows = foreach ($i in $Config.items) {
        $ok = $Run.checks.($i.id) -eq 'ok'
        "<tr><td>$(ConvertTo-TdHtml $i.name)</td><td>$(if ($ok) { 'Done' } elseif ($i.required) { 'Not done' } else { 'Not done (optional)' })</td></tr>"
    }
    $took = [int](([DateTimeOffset]$Run.finishedUtc) - ([DateTimeOffset]$Run.startedUtc)).TotalMinutes
    $facts = [ordered]@{ Person = $Run.user; Device = $d.Name; Serial = $d.Serial; Finished = "$(([DateTimeOffset]$Run.finishedUtc).LocalDateTime.ToString('f'))"; Took = "$took min"; 'Windows build' = $d.OsBuild; 'Run ID' = $Run.runId }
    $factRows = foreach ($k in $facts.Keys) { "<tr><td>$k</td><td>$(ConvertTo-TdHtml $facts[$k])</td></tr>" }
    $word = if ($Run.result -eq 'completed') { 'Setup complete' } else { 'Setup incomplete' }
    $html = @"
<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>Touchdown: $word</title><style>
body{font:16px/1.5 "Segoe UI",sans-serif;color:#17232b;max-width:640px;margin:48px auto;padding:0 24px}
h1{font-size:30px;font-weight:600;margin:0 0 4px}h2{font-size:17px;margin:32px 0 8px}p{margin:0;color:#4c5c66}
table{width:100%;border-collapse:collapse}td{padding:8px 0;border-bottom:1px solid #dde4e8;vertical-align:top}td:first-child{width:45%;color:#4c5c66}
</style></head><body><h1>$word</h1><p>$(ConvertTo-TdHtml $Config.brand.company)</p>
<h2>Details</h2><table>$($factRows -join '')</table><h2>Checklist</h2><table>$($rows -join '')</table></body></html>
"@
    $safe = $d.Serial -replace '[^A-Za-z0-9_-]', ''
    if (-not $safe) { $safe = $d.Name }
    $path = Join-Path $Paths.Logs "Touchdown-Certificate-$safe.html"
    [IO.File]::WriteAllText($path, $html, (New-Object Text.UTF8Encoding $true))
    $path
}

function Add-TdEvent {
    <# Numbers the event, logs it, and queues it for sending. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$Event)
    $file = Get-TdRunFile $Paths $Event.runId
    if (Test-Path -LiteralPath $file) { $run = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json }
    else {
        $checks = [ordered]@{}; foreach ($i in $Config.items) { $checks[$i.id] = 'waiting' }
        $run = [pscustomobject]@{ runId = $Event.runId; sid = $Event.sid; user = (Get-TdUserName $Event.sid); startedUtc = $Event.startedUtc; firstSeenUtc = [DateTime]::UtcNow.ToString('o'); finishedUtc = ''; result = ''; seq = 0; checks = [pscustomobject]$checks }
    }
    if ($run.sid -ne $Event.sid) { Write-TdAudit $Paths 'ignored' @{ reason = 'The run belongs to someone else.'; runId = $Event.runId; owner = $Event.sid }; return }
    if ($run.result) { return }
    if ($run.seq -ge $script:MaxEventsPerRun -and $Event.type -notin 'completed', 'failed') { return }

    $run.seq = [int]$run.seq + 1
    if ($Event.type -eq 'check') { $run.checks | Add-Member -NotePropertyName $Event.itemId -NotePropertyValue $Event.status -Force }
    if ($Event.type -in 'completed', 'failed') { $run.result = $Event.type; $run.finishedUtc = $Event.timeUtc }

    $q = Join-Path $Paths.Queue $run.runId
    if (-not (Test-Path -LiteralPath $q)) { [void](New-Item -ItemType Directory -Path $q -Force) }
    $out = [ordered]@{ seq = $run.seq; type = $Event.type; timeUtc = $Event.timeUtc; itemId = $Event.itemId; status = $Event.status; detail = $Event.detail }
    [IO.File]::WriteAllText((Join-Path $q ('{0:D8}.json' -f $run.seq)), ($out | ConvertTo-Json -Compress))
    Save-TdRunFile $Paths $run
    Write-TdAudit $Paths $Event.type @{ runId = $run.runId; user = $run.user; serial = (Get-TdDeviceInfo).Serial; itemId = $Event.itemId; status = $Event.status; detail = $Event.detail }
    switch ($Event.type) {
        'started'   { Write-TdEventLog 1000 "Touchdown started for $($run.user)." }
        'completed' { Write-TdEventLog 1001 "Touchdown complete for $($run.user). Certificate: $(Write-TdCertificate $Paths $run $Config)" }
        'overdue'   { Write-TdEventLog 1002 "Touchdown is taking too long for $($run.user)." 'Warning' }
        'failed'    { Write-TdEventLog 1003 "Touchdown incomplete for $($run.user). $($Event.detail) Certificate: $(Write-TdCertificate $Paths $run $Config)" 'Warning' }
    }
}

function Stop-TdOldRun {
    <# Gives up on runs that never finished. #>
    param($Paths, $Config, [DateTime]$NowUtc = [DateTime]::UtcNow)
    foreach ($r in @(Read-TdRun $Paths | Where-Object { -not $_.result })) {
        # firstSeenUtc is ours. startedUtc came from the window, so it is not used here.
        if (($NowUtc - ([DateTimeOffset]$r.firstSeenUtc).UtcDateTime).TotalHours -lt $Config.timing.giveUpHours) { continue }
        Add-TdEvent $Paths $Config ([pscustomobject]@{ runId = $r.runId; sid = $r.sid; startedUtc = $r.startedUtc; type = 'failed'; timeUtc = $NowUtc.ToString('yyyy-MM-ddTHH:mm:ssZ'); itemId = ''; status = ''; detail = "Not finished after $($Config.timing.giveUpHours) hours." })
    }
}

# ---------------------------------------------------------------- sending
function New-TdReportBody {
    param($Config, $Run, [object[]]$Events = @())
    $d = Get-TdDeviceInfo
    [ordered]@{
        schema = 1; runId = $Run.runId; startedUtc = $Run.startedUtc; user = $Run.user
        deviceName = $d.Name; serial = $d.Serial; osBuild = $d.OsBuild; appVersion = $Config.version
        items = @($Config.items | ForEach-Object { [ordered]@{ id = $_.id; name = $_.name; required = [bool]$_.required } }); events = @($Events)
    } | ConvertTo-Json -Depth 5 -Compress
}

function Send-TdReport {
    <# Result is ok, retry or refused. #>
    param([Parameter(Mandatory)][string]$RelayUrl, [Parameter(Mandatory)][string]$Json, $Certificate)
    $a = @{ Uri = $RelayUrl.TrimEnd('/') + '/events'; Method = 'Post'; Body = [Text.Encoding]::UTF8.GetBytes($Json); ContentType = 'application/json; charset=utf-8'; UseBasicParsing = $true; TimeoutSec = 30 }
    if ($Certificate) { $a.Certificate = $Certificate }
    try { [void](Invoke-WebRequest @a -ErrorAction Stop); return [pscustomobject]@{ Result = 'ok'; Why = '' } }
    catch {
        $code = 0
        if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode }
        [pscustomobject]@{ Result = $(if ($code -eq 400) { 'refused' } else { 'retry' }); Why = $(if ($code) { "HTTP $code" } else { Limit-TdText $_.Exception.Message 200 }) }
    }
}

function Send-TdQueue {
    <# Sends everything waiting, oldest first. Returns $true if nothing is left. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config, $Certificate)
    foreach ($dir in @(Get-ChildItem -LiteralPath $Paths.Queue -Directory -ErrorAction SilentlyContinue | Sort-Object CreationTimeUtc)) {
        $run = Read-TdRun $Paths | Where-Object { $_.runId -eq $dir.Name } | Select-Object -First 1
        while ($run) {
            $files = @(Get-ChildItem -LiteralPath $dir.FullName -Filter *.json -File | Sort-Object Name | Select-Object -First 25)
            if (-not $files.Count) { break }
            $events = @($files | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json })
            $r = Send-TdReport -RelayUrl $Config.relayUrl -Json (New-TdReportBody $Config $run $events) -Certificate $Certificate
            if ($r.Result -eq 'retry') { $script:LastSendError = $r.Why; return $false }
            if ($r.Result -eq 'refused') { Write-TdAudit $Paths 'refused' @{ runId = $run.runId; reason = 'The relay could not read these events.'; events = $files.Count } }
            else { Write-TdAudit $Paths 'sent' @{ runId = $run.runId; events = $files.Count } }
            $files | Remove-Item -Force
        }
        Remove-Item -LiteralPath $dir.FullName -Recurse -Force -ErrorAction SilentlyContinue
    }
    $true
}

function Send-TdHeartbeat {
    <# Tells the live view we are still here. Not logged. #>
    param($Paths, $Config, $Certificate)
    foreach ($r in @(Read-TdRun $Paths | Where-Object { -not $_.result -and $_.seq -gt 0 })) {
        [void](Send-TdReport -RelayUrl $Config.relayUrl -Json (New-TdReportBody $Config $r) -Certificate $Certificate)
    }
}
