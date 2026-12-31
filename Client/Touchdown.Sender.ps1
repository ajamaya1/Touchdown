<#
  Touchdown.Sender.ps1
  Runs as SYSTEM. Collects what the window reports, writes the audit log,
  and sends it to the relay. Anything that came from the window is treated
  as untrusted, because any user can write to the drop folder.
  Windows PowerShell 5.1. Keep this file plain ASCII.
#>

$script:MaxDropBytes = 16KB
$script:MaxDropsPerPass = 200
$script:MaxDropsWaiting = 1000        # more than this is not a setup, it is someone filling the folder
$script:MaxRunsPerDay = 3             # new runs one person may start in 24 hours. A reset by IT starts the count again
$script:MaxDeclinesPerDay = 20
$script:NoteTries = @{}               # notes that could not be handled yet, and how often we tried
$script:NoteDone = @{}                # notes that are handled but would not go away
$script:MaxNoteTries = 20             # about a minute. After that the notes behind it no longer wait
$script:AuditLeft = @{}               # log lines that could not be written yet
$script:Told = @{}                    # things already written in the log since this program started
$script:MaxEventsPerRun = 2000
$script:LastDay = 14                  # days after which an unfinished run ends anyway, however little the computer was on
$script:MaxLogBytes = 5MB
$script:LastSendError = ''
$script:Clock = [Diagnostics.Stopwatch]::StartNew()      # for waiting. Windows can set the real clock back during setup
$script:LastPost = -60                # when the relay last heard from us, on that clock
$script:SetupChecks = 'app', 'appx', 'msi', 'service', 'file'      # these can turn green during Windows setup, before anyone is at the desktop
$script:AfterFinish = 'info', 'policy', 'ticked', 'unticked', 'accepted', 'declined', 'done', 'paused', 'resumed'      # still worth logging once setup is complete

function Test-TdSetupItem {
    # Part of device setup, or something for later at the desktop?
    param($Item)
    $Item.check.type -in $script:SetupChecks -and (Get-TdProp $Item 'when') -ne 'desktop'
}

function Get-TdPaths {
    param([Parameter(Mandatory)][string]$Root)
    [pscustomobject]@{
        Root = $Root; Config = "$Root\touchdown.json"; Drop = "$Root\Drop"; Queue = "$Root\Private\Queue"; Runs = "$Root\Private\Runs"
        Logs = "$Root\Logs"; Audit = "$Root\Logs\touchdown-audit.jsonl"; Trace = "$Root\Logs\Touchdown.log"
    }
}

function Limit-TdText {
    param($Value, [int]$Max)
    $s = ([string]$Value -replace '\p{C}', ' ').Trim()
    if ($s.Length -gt $Max) { $s.Substring(0, $Max) } else { $s }
}

function ConvertTo-TdTime {
    <# A time that came from outside, in UTC. Nothing when it can't be read or can't be right, like the year 1 or 9999. #>
    param($Value)
    $x = [DateTimeOffset]::MinValue
    if ($Value -and [DateTimeOffset]::TryParse([string]$Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$x) -and $x.UtcDateTime.Year -ge 2000 -and $x.UtcDateTime.Year -lt 2100) { $x.UtcDateTime }
}

function ConvertTo-TdTraceLine {
    <# One line the way Microsoft's CMTrace reads it: text, component, date and time, thread, and 1 normal, 2 warning, 3 error. #>
    param([string]$Text, [string]$Component = 'Touchdown', [int]$Type = 1, [DateTime]$TimeUtc = [DateTime]::UtcNow, [int]$Thread = $PID)
    [TimeZoneInfo]::ClearCachedData()          # Windows can change the time zone during setup
    $t = $TimeUtc.ToUniversalTime().ToLocalTime(); $inv = [Globalization.CultureInfo]::InvariantCulture
    $bias = (-[TimeZoneInfo]::Local.GetUtcOffset($t).TotalMinutes).ToString('+000;-000;+000', $inv)
    '<![LOG[{0}]LOG]!><time="{1}{2}" date="{3}" component="{4}" context="" type="{5}" thread="{6}" file="">' -f ($Text -replace '\]LOG\]', ']LOG)'), $t.ToString('HH:mm:ss.fff', $inv), $bias, $t.ToString('MM-dd-yyyy', $inv), $Component, $Type, $Thread
}

function Get-TdTraceWords {
    <# The words, component and severity for one entry. The live page sorts the same sentences in the same way. #>
    param([string]$Action, [hashtable]$Data)
    $detail = [string]$Data['detail']; $more = if ($detail) { " $detail" } else { '' }; $part = 'Person'; $type = 1
    $text = switch ($Action) {
        'info' {
            $part = switch -Regex -CaseSensitive ($detail) {
                "^(Health script|Script) '" { 'Script'; break } '^Setup screen' { 'Setup'; break } '^Health:' { 'Health'; break }
                '^(Windows Hello|Signed in|The desktop|The window|Do Not Disturb|Turning off Do)' { 'Person'; break } '^(Intune|A setting)' { 'Intune'; break }
                '^(Windows update|Autopilot|A restart|The computer (stopped|went|woke|restarted))' { 'Windows'; break }
                '^(Computer|Windows:|Security chip|Secure Boot|Disk|Autopilot profile|Time zone|Network|Proxy|Local administrators|Touchdown|The computer is joined)' { 'Computer'; break } default { 'App' }
            }
            if ($detail -cmatch 'FAILED|finished: Fail|\bNOT\b|LOW|OFF\.|too long|Nothing has moved|properly') { $type = 3 } elseif ($detail -match '^A setting was not accepted|ended with code (?!(?:0|3010|1641)\b)') { $type = 2 }
            $detail
        }
        'check'     { $part = 'App'; "$($Data['itemId']): $(switch ($Data['status']) { 'ok' { 'done' } 'late' { $type = 3; 'late' } default { 'waiting again' } }).$more" }
        'setup'     { $part = 'Setup'; "Device setup started.$more" }          'started'   { "Signed in, checklist started.$more" }
        'resumed'   { "Setup picked up again.$more" }                          'paused'    { $type = 2; "Window closed.$more" }
        'overdue'   { $type = 3; "Taking too long.$more" }                     'completed' { "Everything is done.$more" }
        'failed'    { $type = 3; "Setup did not finish.$more" }                'policy'    { "Policy link clicked.$more" }
        'ticked'    { "Policy box checked.$more" }                             'unticked'  { $type = 2; "Policy box unchecked.$more" }
        'declined'  { $type = 2; "Policy declined.$more" }
        'accepted'  { "Policy accepted.$more" }                                'done'      { "Done, window closed.$more" }
        default {
            $part = 'Touchdown'; if ($Action -notin 'sent', 'cleanup', 'waiting') { $type = 2 }
            $why = [string]$Data['reason']
            switch ($Action) { 'sent' { "Sent $($Data['events']) lines to the relay." } 'cleanup' { 'Finished. Tidying up.' } 'send-delayed' { "Could not reach the relay, trying again. $why" } default { "${Action}: $why" } }
        }
    }
    [pscustomobject]@{ Text = "$text".Trim(); Component = $part; Type = $type }
}

function Write-TdTrace {
    <# Touchdown.log, for people. A log that cannot be written must never stop a setup. #>
    param($Paths, [string]$Action, [hashtable]$Data, [DateTime]$TimeUtc)
    $f = Get-TdProp $Paths 'Trace'; if (-not $f) { return }
    try {
        if ((Test-Path -LiteralPath $f) -and (Get-Item -LiteralPath $f).Length -gt $script:MaxLogBytes) { Move-Item -LiteralPath $f -Destination ($f -replace '\.log$', '.lo_') -Force }
        $w = Get-TdTraceWords $Action $Data
        [IO.File]::AppendAllText($f, (ConvertTo-TdTraceLine $w.Text $w.Component $w.Type $TimeUtc) + "`r`n")
    } catch { }
}

function Write-TdAudit {
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)][string]$Action, [hashtable]$Data = @{}, [DateTime]$TimeUtc = [DateTime]::UtcNow)
    Write-TdTrace $Paths $Action $Data $TimeUtc
    $f = $Paths.Audit
    $e = [ordered]@{ timeUtc = [DateTime]::UtcNow.ToString('o'); device = $env:COMPUTERNAME; action = $Action }
    foreach ($k in $Data.Keys | Sort-Object) { $e[$k] = $Data[$k] }
    # Another program can hold the file for a moment. That must never stop a setup, so the line waits for the next time.
    $lines = @(@($script:AuditLeft[$f] | Where-Object { $_ }) + (($e | ConvertTo-Json -Compress -Depth 5) + "`r`n") | Select-Object -Last 500)
    try {
        if ((Test-Path -LiteralPath $f) -and (Get-Item -LiteralPath $f).Length -gt $script:MaxLogBytes) {
            Move-Item -LiteralPath $f -Destination ($f -replace '\.jsonl$', '.old.jsonl') -Force -ErrorAction Stop      # one older file is kept
        }
    } catch { }
    try { [IO.File]::AppendAllText($f, (-join $lines)); $script:AuditLeft.Remove($f) } catch { $script:AuditLeft[$f] = $lines }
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

function Get-TdEnrolledUser {
    # Who signed in when this computer joined Intune. Windows keeps it from the start of setup, long before the desktop.
    param([string]$Key = 'HKLM:\SOFTWARE\Microsoft\Enrollments')
    foreach ($k in @(Get-ChildItem -LiteralPath $Key -ErrorAction SilentlyContinue)) {
        $upn = [string]$k.GetValue('UPN')
        if ($k.GetValue('ProviderID') -eq 'MS DM Server' -and $upn -match '^[^@\s]+@[^@\s]+$' -and $upn -notmatch '^(fooUser|autopilot)@') { return $upn }      # those two are stand-ins, not people
    }
    ''
}

$script:AdminGroup = 'S-1-5-32-544'
function Get-TdNotePerson {
    <# Who wrote a note that belongs to the Administrators group. Windows can give an administrator's files to the group, so the owner does not say who.
       Only two things are certain: the note has the number of someone's own run, or only one person is signed in. Otherwise ''. #>
    param([string]$RunId, [object[]]$Runs = @(), [object[]]$Processes = @())
    $person = '^S-1-(5-21|12-1)-'
    $own = @($Runs | Where-Object { $_ -and $_.sid -match $person -and $RunId -in $_.runId, (Get-TdProp $_ 'windowRunId') } | ForEach-Object { $_.sid } | Select-Object -Unique)
    if ($own.Count -eq 1) { return $own[0] }
    if (@($Processes | Where-Object { -not $_.Sid }).Count) { return '' }            # Windows does not say whose that is
    $here = @($Processes | ForEach-Object { $_.Sid } | Where-Object { $_ -match $person } | Select-Object -Unique)
    if ($here.Count -eq 1) { $here[0] } else { '' }
}

$script:SeenDesktops = @{}
$script:MainDesktop = @{}
$script:DesktopNews = @()
function Test-TdNewDesktop {
    <# True when a person signs in (sihost, before the desktop) and again when their desktop opens (explorer).
       Windows can hold back sign-in tasks for minutes, so we look ourselves. #>
    param([object[]]$Explorer = @(Get-Process -Name sihost, explorer -ErrorAction SilentlyContinue), [scriptblock]$Owner = {
        param($Id) (Invoke-CimMethod -InputObject (Get-CimInstance Win32_Process -Filter "ProcessId=$Id") -MethodName GetOwner).User })
    $new = $false
    foreach ($p in $Explorer) {
        if ($script:SeenDesktops[$p.Id]) { continue }
        try { $who = & $Owner $p.Id } catch { continue }
        if (-not $who) { continue }                                        # just starting or just closed: look again next time
        $script:SeenDesktops[$p.Id] = $true
        # Opening a folder or app through explorer.exe starts another one for a moment. Only the first counts, until it closes.
        $kind = "$(Get-TdProp $p 'ProcessName')|$who|$(Get-TdProp $p 'SessionId')"
        if ($script:MainDesktop[$kind] -and $script:MainDesktop[$kind] -in @($Explorer | ForEach-Object { $_.Id })) { continue }
        $script:MainDesktop[$kind] = $p.Id
        if ($who -notmatch '^(defaultuser\d+|WDAGUtilityAccount)$') { $new = $true; $script:DesktopNews += [pscustomobject]@{ Key = $kind; Text = $(if ((Get-TdProp $p 'ProcessName') -eq 'sihost') { 'Signed in to Windows.' } else { 'The desktop appeared.' }) } }      # Windows' own setup accounts are not a person
    }
    $new
}

function Get-TdPersonProcess {
    <# Every desktop and every Touchdown window on this computer, and whose it is. #>
    foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='explorer.exe'" -ErrorAction Stop)) {
        if ($p.Name -ne 'explorer.exe' -and $p.CommandLine -notmatch 'Start-Touchdown\.ps1') { continue }
        [pscustomobject]@{ Name = $p.Name; CommandLine = $p.CommandLine; Sid = [string](Invoke-CimMethod -InputObject $p -MethodName GetOwnerSid -ErrorAction SilentlyContinue).Sid }
    }
}

function Get-TdWindowOwner {
    <# Which of these people have the window open. When Windows doesn't say, all of them count, so nothing is removed under someone. #>
    param([object[]]$Runs = @(), [scriptblock]$Look = { Get-TdPersonProcess })
    $people = @($Runs | Where-Object { $_ } | ForEach-Object { $_.sid } | Select-Object -Unique)
    if (-not $people.Count) { return }
    try { $open = @(& $Look | Where-Object { $_.CommandLine -match 'Start-Touchdown\.ps1' }) } catch { return $people }
    if (@($open | Where-Object { -not $_.Sid }).Count) { return $people }
    $people | Where-Object { $_ -in @($open | ForEach-Object { $_.Sid }) }
}

function Test-TdWindowMissing {
    <# True when someone at their desktop still has to answer the policy, but their window is gone, for example ended in Task Manager. #>
    param($Config, [object[]]$Runs = @(), [scriptblock]$Look = { Get-TdPersonProcess })
    $a = Get-TdProp $Config 'accept'; if (-not (Get-TdProp $a 'mustAnswer' $false)) { return $false }
    $open = @($Runs | Where-Object { (Get-TdProp $_ 'result') -eq 'completed' -and -not (Get-TdProp $_ 'acceptedUtc') -and (-not @(Get-TdProp $_ 'declines' @()).Count -or (Test-TdSignOutOnDecline $Config)) })
    if (-not $open.Count) { return $false }
    try { $all = @(& $Look) } catch { return $false }
    foreach ($r in $open) {
        $theirs = @($all | Where-Object { [string](Get-TdProp $_ 'Sid') -eq [string](Get-TdProp $r 'sid') })
        if (@($theirs | Where-Object { $_.Name -eq 'explorer.exe' }).Count -and -not @($theirs | Where-Object { $_.CommandLine -match 'Start-Touchdown\.ps1' }).Count) { return $true }
    }
    $false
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

function Get-TdDeviceType {
    <# laptop, desktop or virtual machine. '' when Windows doesn't say. #>
    param([string]$Maker, [string]$Model, [int[]]$Chassis, [int]$Kind)
    if ("$Maker $Model" -match 'Virtual Machine|VMware|VirtualBox|innotek|QEMU|KVM|Xen|Parallels|Bochs' -or "$Model" -match '^Cloud PC') { return 'virtual machine' }
    if (@($Chassis | Where-Object { $_ -in 8, 9, 10, 11, 12, 14, 30, 31, 32 }).Count -or $Kind -eq 2) { return 'laptop' }        # also tablets and 2-in-1s
    if (@($Chassis | Where-Object { $_ -in 3, 4, 5, 6, 7, 13, 15, 16, 24, 35, 36 }).Count -or $Kind -in 1, 3) { return 'desktop' }
    ''
}

function Get-TdGroupTag {
    # Windows does not normally keep the Autopilot group tag. If a profile file or value does have it, use it.
    param([string]$File = "$env:WINDIR\ServiceState\wmansvc\AutopilotDDSZTDFile.json", [string]$Key = 'HKLM:\SOFTWARE\Microsoft\Provisioning')
    $all = @()
    try { $all += [IO.File]::ReadAllText($File) } catch { }
    $all += [string](Get-TdProp (Get-ItemProperty -LiteralPath "$Key\AutopilotPolicyCache" -ErrorAction SilentlyContinue) 'PolicyJsonCache' '')
    foreach ($t in $all) {
        try { $j = ConvertFrom-Json -InputObject $t } catch { continue }
        foreach ($n in 'GroupTag', 'OrderIdentifier', 'OrderId') { $v = Get-TdProp $j $n; if ($v -is [string] -and $v) { return (Limit-TdText $v 128) } }
    }
    ''
}

$script:AboutDevice = $null
function Get-TdAboutDevice {
    <# The "about" part of setup and started. SYSTEM reads it here, so nobody can make it up. #>
    param($Config, $Run)
    if (-not $script:AboutDevice) {
        $c = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue; $p = Get-CimInstance Win32_ComputerSystemProduct -ErrorAction SilentlyContinue
        $box = @(Get-CimInstance Win32_SystemEnclosure -ErrorAction SilentlyContinue | ForEach-Object { $_.ChassisTypes })
        $maker = Limit-TdText (Get-TdProp $c 'Manufacturer' '') 60; $model = Limit-TdText (Get-TdProp $c 'Model' '') 80
        $type = Get-TdDeviceType $maker $model $box ([int](Get-TdProp $c 'PCSystemType' 0))
        if ($maker -match 'lenovo' -and (Get-TdProp $p 'Version')) { $model = Limit-TdText $p.Version 80 }         # Lenovo keeps the readable name in Version
        $blank = '(?i)^(system product name|system manufacturer|to be filled.*|default string|none)$'
        $caption = [string](Get-TdProp (Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue) 'Caption' '')
        $script:AboutDevice = [pscustomobject]@{
            deviceType = $type; manufacturer = $maker -replace $blank, ''; model = $model -replace $blank, ''
            windows = (Limit-TdText "$($caption -replace '^Microsoft ', '') $(Get-TdProp (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion') 'DisplayVersion')" 80)
        }
    }
    $d = $script:AboutDevice
    [ordered]@{
        email = $(if ($Run.user -match '^[^@\s\\]+@[^@\s\\]+$') { $Run.user } else { '' }); deviceType = $d.deviceType; manufacturer = $d.manufacturer; model = $d.model
        windows = $d.windows; build = (Get-TdDeviceInfo).OsBuild; groupTag = (Get-TdGroupTag); touchdownVersion = [string]$Config.version
    }
}

function Get-TdResetToken { [string](Get-TdProp (Get-ItemProperty 'HKLM:\SOFTWARE\Touchdown' -ErrorAction SilentlyContinue) 'ResetToken' '') }

function Get-TdDeviceCertificate {
    <# The ID card Intune gave this device. Only SYSTEM can use its key. #>
    Get-ChildItem Cert:\LocalMachine\My -ErrorAction SilentlyContinue |
        Where-Object { $_.Issuer -match 'Microsoft Intune.*MDM Device CA' -and $_.HasPrivateKey -and $_.NotAfter -gt (Get-Date) -and $_.NotBefore -lt (Get-Date) } |
        Sort-Object NotAfter -Descending | Select-Object -First 1
}

# ---------------------------------------------------------------- reading the drop folder
function ConvertTo-TdPolicy {
    <# The details of an accept or decline, cleaned. Everything here is what the window says it showed. #>
    param($Policy)
    $time = { param($t) $x = ConvertTo-TdTime $t; if ($x) { Format-TdTime $x } else { '' } }
    $n = 0; [void][int]::TryParse([string](Get-TdProp $Policy 'timesDeclined' 0), [ref]$n)
    $link = [string](Get-TdProp $Policy 'address' ''); $mode = [string](Get-TdProp $Policy 'mode' ''); $sha = [string](Get-TdProp $Policy 'sha256' '')
    [pscustomobject][ordered]@{
        name = (Limit-TdText (Get-TdProp $Policy 'name') 80); mode = $(if ($mode -cin 'text', 'link') { $mode } else { '' }); wording = (Limit-TdText (Get-TdProp $Policy 'wording') 300)
        address = $(if ($mode -ceq 'link' -and $link.Length -le 500 -and (Test-TdWebLink $link)) { $link } else { '' })      # a cut-off address would be a wrong one
        sha256 = $(if ($sha -cmatch '^[0-9a-f]{64}\z') { $sha } else { '' }); openedUtc = (& $time (Get-TdProp $Policy 'openedUtc')); decidedUtc = (& $time (Get-TdProp $Policy 'decidedUtc'))
        reason = (Limit-TdText (Get-TdProp $Policy 'reason') 500); timesDeclined = [Math]::Max(0, [Math]::Min($n, 9999))
    }
}

function Get-TdKnownPolicy {
    <# The policies this computer can have shown: the one in the checklist now, then older ones. SYSTEM keeps that list, nobody else can write it. #>
    param([Parameter(Mandatory)]$Paths, $Config)
    $now = Get-TdPolicyFact (Get-TdProp $Config 'accept'); if ($now) { $now | Add-Member -NotePropertyName now -NotePropertyValue $true -PassThru }
    $f = Join-Path (Split-Path $Paths.Runs) 'policies.json'
    if (Test-Path -LiteralPath $f) { try { $old = Get-Content -LiteralPath $f -Raw -Encoding UTF8 | ConvertFrom-Json; foreach ($o in $old) { $o } } catch { } }
}

function Save-TdKnownPolicy {
    <# Remembers the policy of each checklist we use. A window that opened before a change still shows the older one. #>
    param([Parameter(Mandatory)]$Paths, [object[]]$Config)
    try {
        $all = @(Get-TdKnownPolicy $Paths $null); $was = $all.Count
        foreach ($c in $Config) {
            $p = Get-TdPolicyFact (Get-TdProp $c 'accept'); if (-not $p) { continue }
            $same = @($all | Where-Object { "$($_.name)|$($_.mode)|$($_.wording)|$($_.sha256)|$($_.address)" -ceq "$($p.name)|$($p.mode)|$($p.wording)|$($p.sha256)|$($p.address)" })
            if (-not $same.Count) { $all = @($p) + $all }
        }
        if ($all.Count -ne $was) { Save-TdSafely (Join-Path (Split-Path $Paths.Runs) 'policies.json') (ConvertTo-Json -InputObject @($all | Select-Object -First 20) -Depth 3) }
    } catch { Write-TdAudit $Paths 'checklist' @{ reason = "The policy could not be remembered. $($_.Exception.Message)" } }
}

function Confirm-TdPolicy {
    <# The name, mode and wording for IT come from a checklist SYSTEM had, not from the note. The note only says which one: every part has to fit.
       When none fits, what the window said stays as it is and is marked, so nobody takes it for the real policy. #>
    param([Parameter(Mandatory)]$Event, [object[]]$Known = @())
    $p = $Event.policy; $say = 'NOT confirmed: the checklist on this computer does not have this policy.'
    foreach ($k in $Known) {
        $name = Limit-TdText $k.name 80; $wording = Limit-TdText $k.wording 300
        if ($p.mode -cne $k.mode -or $p.name -cne $name -or $p.wording -cne $wording) { continue }
        if ($k.mode -eq 'text') { if ($p.sha256 -cne $k.sha256) { continue } } elseif ($p.address -and $p.address -cne $k.address) { continue }
        $p.name = $name; $p.mode = $k.mode; $p.wording = $wording
        $say = if (Get-TdProp $k 'now') { '' } else { 'The checklist has another policy now.' }
        $Event | Add-Member -NotePropertyName policyNote -NotePropertyValue $say -Force; return
    }
    $p.name = Limit-TdText "Not confirmed: $($p.name)" 80
    $Event | Add-Member -NotePropertyName policyNote -NotePropertyValue $say -Force
}

function Get-TdAnswerNote {
    <# The sentence for IT with an accept or decline. Made here, not taken from the window. #>
    param($Event, $Config, [int]$Times)
    $p = $Event.policy; $opened = ConvertTo-TdTime $p.openedUtc
    $say = if ($Event.type -eq 'declined') { "Declined: $(if ($p.name) { $p.name } else { 'the policy' })$(if ($Times -gt 1) { ", $Times times now" }). $(if (Test-TdSignOutOnDecline $Config) { 'They are being signed out. ' })It comes back at the next sign-in." }
        else { "$(if ($opened) { "Opened the policy at $(Format-TdTime $opened 'yyyy-MM-dd HH:mm') UTC. " } elseif ($p.mode -eq 'link') { 'Did not open the policy. ' })Agreed: $($p.wording)" }
    Limit-TdText "$(Get-TdProp $Event 'policyNote' '') $say" 300
}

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
    if ($j.type -notin 'started', 'check', 'paused', 'resumed', 'overdue', 'completed', 'info', 'policy', 'ticked', 'unticked', 'accepted', 'declined', 'done') { return $null }
    if ($j.type -eq 'check' -and ($j.status -notin 'waiting', 'ok', 'late' -or $j.itemId -notin (@($Config.items | ForEach-Object { $_.id }) + @(Get-TdProp $Config 'oldIds' @())))) { return $null }
    # A time that can't be right would break sums later on. Use our own clock then.
    $when = ConvertTo-TdTime $j.timeUtc; if (-not $when) { $when = [DateTime]::UtcNow }
    $from = ConvertTo-TdTime $j.startedUtc; if (-not $from) { $from = $when }
    $out = [pscustomobject]@{
        runId = $id.ToString(); type = [string]$j.type; timeUtc = (Format-TdTime $when); startedUtc = (Format-TdTime $from)
        itemId = (Limit-TdText $j.itemId 40); status = (Limit-TdText $j.status 20); detail = (Limit-TdText $j.detail 300)
    }
    if ($j.type -in 'accepted', 'declined' -and (Get-TdProp $j 'policy') -is [Management.Automation.PSCustomObject]) { $out | Add-Member -NotePropertyName policy -NotePropertyValue (ConvertTo-TdPolicy $j.policy) }
    $out
}

function Limit-TdDropFolder {
    <# Anyone can post here. When it overflows, each person keeps their oldest 200 notes, so nobody can crowd out anyone else. #>
    param([Parameter(Mandatory)]$Paths)
    $files = @(Get-ChildItem -LiteralPath $Paths.Drop -Force -ErrorAction SilentlyContinue)
    $odd = @($files | Where-Object { $_.PSIsContainer -or $_.Extension -ne '.json' })
    foreach ($f in $odd) { try { if ($f.PSIsContainer) { [IO.Directory]::Delete($f.FullName) } else { [IO.File]::Delete($f.FullName) } } catch { } }       # only notes belong here
    if ($files.Count -le $script:MaxDropsWaiting) { return }
    $count = @{}; $gone = 0
    foreach ($f in @($files | Where-Object { $_ -notin $odd } | Sort-Object Name)) {
        try { $who = $f.GetAccessControl([Security.AccessControl.AccessControlSections]::Owner).GetOwner([Security.Principal.SecurityIdentifier]).Value } catch { $who = '?' }
        $count[$who] = 1 + $count[$who]
        if ($count[$who] -gt $script:MaxDropsPerPass) { try { $f.Delete(); $gone++ } catch { } }
    }
    if ($gone) { Write-TdAudit $Paths 'ignored' @{ reason = "Too many notes in the drop folder. $gone were thrown away."; owner = (@($count.Keys | Sort-Object { $count[$_] })[-1]) } }
}

function Get-TdNoteOwner { param($Stream) $Stream.GetAccessControl().GetOwner([Security.Principal.SecurityIdentifier]).Value }

function Read-TdDrop {
    <# The notes that are waiting, oldest first, up to 200 for each person. With -Keep each one stays until Complete-TdDrop removes it. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config, [switch]$Keep)
    Limit-TdDropFolder $Paths
    $read = @{}; $bad = 0; $badOwner = ''; $known = $null; $here = $null
    foreach ($f in @(Get-ChildItem -LiteralPath $Paths.Drop -Filter *.json -File -Force -ErrorAction SilentlyContinue | Sort-Object Name)) {
        if ($f.Attributes -band [IO.FileAttributes]::ReparsePoint -or $f.Length -gt $script:MaxDropBytes) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue; continue }
        try { $fs = [IO.File]::Open($f.FullName, 'Open', 'Read', 'None') } catch { continue }       # still being written
        try {
            $sid = Get-TdNoteOwner $fs    # the file owner, not what the file claims
            if (-not $script:NoteTries.ContainsKey($f.FullName)) {              # one that was tried before must not take the place of a new one
                if ([int]$read[$sid] -ge $script:MaxDropsPerPass) { continue }  # counted for each person, so nobody has to wait for someone else
                $read[$sid] = 1 + $read[$sid]
            }
            $buf = New-Object byte[] $script:MaxDropBytes
            $json = [Text.Encoding]::UTF8.GetString($buf, 0, $fs.Read($buf, 0, $buf.Length))
        } catch { $script:NoteTries[$f.FullName] = 0; continue } finally { $fs.Dispose() }
        $e = try { ConvertFrom-TdDrop -Json $json -Config $Config } catch { $null }
        # A yes or no to the policy stays here until it is safely in the queue. Complete-TdDrop removes it.
        if ($e -and ($Keep -or $e.type -in 'accepted', 'declined')) { $e | Add-Member -NotePropertyName dropFile -NotePropertyValue $f.FullName } else { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
        if (-not $e) { $bad++; $badOwner = $sid; continue }
        if ($sid -eq $script:AdminGroup) {
            if ($null -eq $here) { $here = try { @(Get-TdPersonProcess) } catch { @([pscustomobject]@{ Sid = '' }) } }
            $c = Get-TdNotePerson $e.runId @(Read-TdRun $Paths) $here; if ($c) { $sid = $c }
        }
        if (Get-TdProp $e 'policy') { if ($null -eq $known) { $known = @(Get-TdKnownPolicy $Paths $Config) }; Confirm-TdPolicy $e $known }
        $e | Add-Member -NotePropertyName sid -NotePropertyValue $sid -PassThru
    }
    if ($bad) { Write-TdAudit $Paths 'ignored' @{ reason = "$bad note(s) in the drop folder were not valid."; owner = $badOwner } }
}

function Complete-TdDrop { param($Event) $f = Get-TdProp $Event 'dropFile'; if ($f) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue } }

function Test-TdNewNote {
    <# Did the window post something? Not true for notes that failed before: those keep their own pace. #>
    param([Parameter(Mandatory)]$Paths)
    try { foreach ($f in [IO.Directory]::EnumerateFiles($Paths.Drop, '*.json')) { if (-not $script:NoteTries.ContainsKey($f) -and -not $script:NoteDone.ContainsKey($f)) { return $true } } } catch { }
    $false
}

function Receive-TdDrop {
    <# Handles every waiting note, and removes each one only after that. Returns how many went well.
       A note that fails is tried again. For the first tries the later notes of that run wait, so the order stays right.
       After that they go on without it, and after a day it is thrown away. An answer to the policy is never thrown away. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config)
    $good = 0; $hold = @{}
    foreach ($e in @(Read-TdDrop $Paths $Config -Keep)) {
        if (-not $e) { continue }
        $f = $e.dropFile; $run = $e.runId; $type = $e.type          # Add-TdEvent can change the run and the type
        if ($hold[$run]) { if (-not $script:NoteTries.ContainsKey($f)) { $script:NoteTries[$f] = 0 }; continue }
        try {
            if (-not $script:NoteDone[$f]) { Add-TdEvent $Paths $Config $e; $good++ }
            Complete-TdDrop $e; $script:NoteTries.Remove($f)
            if (Test-Path -LiteralPath $f) { $script:NoteDone[$f] = $true } else { $script:NoteDone.Remove($f) }
        } catch {
            $why = Limit-TdText $_.Exception.Message 200; $n = $script:NoteTries[$f] = 1 + $script:NoteTries[$f]
            if ($n -eq 1) { Write-TdAudit $Paths 'note-problem' @{ reason = "A '$type' note could not be handled. Trying again. $why"; runId = $run } }
            if ($n -lt $script:MaxNoteTries) { $hold[$run] = $true; continue }
            $age = try { [Math]::Abs(([DateTime]::UtcNow - (Get-Item -LiteralPath $f -Force -ErrorAction Stop).LastWriteTimeUtc).TotalDays) } catch { 0 }
            if ($age -ge 1 -and $type -notin 'accepted', 'declined') { Complete-TdDrop $e; $script:NoteTries.Remove($f); Write-TdAudit $Paths 'ignored' @{ reason = "A '$type' note could not be handled for a day and was thrown away. $why"; runId = $run; owner = $e.sid } }
        }
    }
    $good
}

# ---------------------------------------------------------------- runs
function Get-TdRunFile { param($Paths, [string]$RunId) Join-Path $Paths.Runs "$RunId.json" }

function Read-TdRun {
    param($Paths)
    foreach ($f in @(Get-ChildItem -LiteralPath $Paths.Runs -Filter *.json -File -ErrorAction SilentlyContinue)) {
        try { Read-TdRunFile $Paths $f.FullName } catch { }
    }
    foreach ($f in @(Get-ChildItem -LiteralPath $Paths.Runs -Filter *.json.tmp -File -ErrorAction SilentlyContinue)) {
        $file = $f.FullName -replace '\.tmp$', ''; if (-not [IO.File]::Exists($file)) { try { Read-TdRunFile $Paths $file } catch { } }          # stopped in the middle of a save
    }
}

function Read-TdRunFile {
    <# One run. When the file is damaged its copy is used. When both are, the run is set aside and Restore-TdRun puts it together again.
       A file that is only locked throws, so that nothing takes it for damaged. #>
    param($Paths, [Parameter(Mandatory)][string]$File)
    $id = [IO.Path]::GetFileNameWithoutExtension($File); $run = $null; $gone = -not [IO.File]::Exists($File)
    foreach ($f in $(if ($gone) { "$File.tmp" } else { $File, "$File.bak" })) {
        if (-not [IO.File]::Exists($f)) { continue }
        $text = [IO.File]::ReadAllText($f); try { $r = ConvertFrom-Json -InputObject $text } catch { continue }
        if ((Get-TdProp $r 'runId') -eq $id -and (Get-TdProp $r 'sid') -and (Get-TdProp $r 'checks')) { $run = $r; break }
    }
    if ($run -and $f -eq $File) { return $run }
    if ($gone -and (-not $run -or (Get-TdProp $run 'resetToken' '') -ne (Get-TdResetToken))) { return }          # removed on purpose
    if (-not $run) {
        # The mark holds the reset token, so a run from before a reset by IT is not brought back.
        [IO.File]::WriteAllText("$File.damaged", (Get-TdResetToken)); Remove-Item -LiteralPath $File, "$File.bak" -Force -ErrorAction SilentlyContinue
        Write-TdAudit $Paths 'damaged' @{ runId = $id; reason = 'The progress file of this run could not be read, and neither could its copy.' }
        return
    }
    $run.seq = [Math]::Max([int]$run.seq, (Get-TdLastQueued $Paths $id)) + 10          # the copy can be a step behind. A number must not be used twice, a gap is fine
    Save-TdRunFile $Paths $run
    Write-TdAudit $Paths 'repaired' @{ runId = $id; reason = 'The progress file of this run was damaged or missing. The copy was used.' }
    $run
}

function Get-TdLastQueued {
    <# The highest number we know was given out: of what still waits, and the one noted beside it. #>
    param($Paths, [string]$RunId)
    $q = Join-Path $Paths.Queue $RunId; $n = 0
    try { $n = [int](Get-TdProp (Get-Content -LiteralPath "$q.info" -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json) 'seq' 0) } catch { }
    foreach ($f in @(Get-ChildItem -LiteralPath $q -Filter *.json -File -Recurse -ErrorAction SilentlyContinue)) { if ($f.BaseName -match '^\d{1,9}$') { $n = [Math]::Max($n, [int]$f.BaseName) } }
    $n
}

function Restore-TdRun {
    <# Both files of a run were damaged. Puts it together again from our own audit log, so a finished setup stays finished and gets tidied up.
       The log says whose run it is. An older Touchdown did not write that down: then it waits for an event of the person whose name is in it. True when a run is back. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config, $Event)
    $back = $false
    foreach ($mark in @(Get-ChildItem -LiteralPath $Paths.Runs -Filter *.damaged -File -ErrorAction SilentlyContinue)) {
        $id = $mark.Name -replace '\.json\.damaged$', ''
        if ([IO.File]::ReadAllText($mark.FullName) -ne (Get-TdResetToken)) { Remove-Item -LiteralPath $mark.FullName -Force -ErrorAction SilentlyContinue; continue }          # IT started it over since
        if (-not $Event -and $script:Told["lost:$id"]) { continue }          # looked before, and the log did not say whose it is
        $lines = @(@(foreach ($log in ($Paths.Audit -replace '\.jsonl$', '.old.jsonl'), $Paths.Audit) {
            if (Test-Path -LiteralPath $log) { foreach ($l in [IO.File]::ReadLines($log)) { if ($l.Contains($id)) { try { $l | ConvertFrom-Json } catch { } } } }
        }) | Where-Object { (Get-TdProp $_ 'runId') -eq $id -and $_.PSObject.Properties['itemId'] })          # only events have an itemId
        $known = @($lines | Where-Object { Get-TdProp $_ 'sid' })[-1]; $sid = Get-TdProp $known 'sid'
        if (-not $sid -and $Event -and $Event.sid -ne $script:AdminGroup -and $lines.Count -and $lines[-1].user -eq (Get-TdUserName $Event.sid)) { $sid = $Event.sid }
        if (-not $sid) { $script:Told["lost:$id"] = $true; continue }
        $checks = [ordered]@{}; foreach ($i in $Config.items) { $checks[$i.id] = 'waiting' }
        $run = [pscustomobject]@{ runId = $id; sid = $sid; user = $lines[-1].user; startedUtc = (Get-TdProp $known 'startedUtc' (Get-TdProp $Event 'startedUtc' $lines[0].timeUtc)); firstSeenUtc = $lines[0].timeUtc; finishedUtc = ''; result = ''; seq = 0; resetToken = (Get-TdResetToken); checks = $null; activeUtc = $lines[-1].timeUtc }
        $set = @{}; $no = @()
        foreach ($l in $lines) {
            $run.seq = [Math]::Max($run.seq + 1, [int](Get-TdProp $l 'seq' 0)); $at = Format-TdTime ([DateTimeOffset]$l.timeUtc).UtcDateTime
            switch ($l.action) {
                'check'    { $checks[$l.itemId] = $l.status }
                'started'  { $set.startedSeen = $true }
                'overdue'  { $set.overdueUtc = $at }
                'accepted' { $set.acceptedUtc = $at }
                'declined' { $no += Get-TdProp $l 'decidedUtc' $at }
                'done'     { if ($run.result) { $set.closedUtc = $at } }
                { $_ -in 'completed', 'failed' } { $run.result = $l.action; $run.finishedUtc = $at }
                { $_ -in 'completed', 'accepted', 'declined' } { $set.Remove('closedUtc') }          # the same rules as Add-TdEvent
            }
        }
        $run.seq = [Math]::Max($run.seq, (Get-TdLastQueued $Paths $id)) + 10; $run.checks = [pscustomobject]$checks; if ($no.Count) { $set.declines = $no }
        $window = if ($known) { Get-TdProp $known 'windowRunId' } else { $Event.runId }; if ($window) { $set.windowRunId = $window }
        foreach ($k in $set.Keys) { $run | Add-Member -NotePropertyName $k -NotePropertyValue $set[$k] }
        Save-TdRunFile $Paths $run; Remove-Item -LiteralPath $mark.FullName -Force -ErrorAction SilentlyContinue; $back = $true
        Write-TdAudit $Paths 'repaired' @{ runId = $id; reason = 'This run was put together again from this log.' }
    }
    $back
}

function Save-TdRunFile {
    param($Paths, $Run)
    Save-TdWithCopy (Get-TdRunFile $Paths $Run.runId) ($Run | ConvertTo-Json -Depth 5)
}

function Get-TdMainRun {
    <# The run that says how this computer did. Someone who signs in later and never finishes does not undo a finished setup. #>
    param([object[]]$Finished)
    $all = @($Finished | Where-Object { $_ } | Sort-Object finishedUtc); $good = @($all | Where-Object { $_.result -eq 'completed' })
    if ($good.Count) { $good[-1] } elseif ($all.Count) { $all[-1] }
}

function ConvertTo-TdHtml { param($Text) [Net.WebUtility]::HtmlEncode([string]$Text) }

function Write-TdCertificate {
    param($Paths, $Run, $Config)
    if ($Run.result -ne 'completed' -and @(Read-TdRun $Paths | Where-Object { $_.result -eq 'completed' }).Count) { return 'the page of the finished setup was kept' }
    $d = Get-TdDeviceInfo
    $rows = foreach ($i in $Config.items) {
        $ok = $Run.checks.($i.id) -eq 'ok'
        "<tr><td>$(ConvertTo-TdHtml $i.name)</td><td>$(if ($ok) { 'Done' } elseif ($i.required) { 'Not done' } else { 'Not done (optional)' })</td></tr>"
    }
    $took = [long][Math]::Max([double]0, (([DateTimeOffset]$Run.finishedUtc) - ([DateTimeOffset]$Run.startedUtc)).TotalMinutes)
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
    try { [IO.File]::WriteAllText($path, $html, (New-Object Text.UTF8Encoding $true)); $path } catch { 'could not be saved' }      # nice to have, never worth stopping for
}

# ---------------------------------------------------------------- before anyone signs in
$script:SetupSid = 'S-1-5-18'

function Start-TdSetupRun {
    <# Reports this computer as soon as Touchdown is installed. Once per computer. The first person to sign in takes the run over. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config)
    $flag = Join-Path (Split-Path $Paths.Runs) 'setup-reported'
    if ((Test-Path -LiteralPath $flag) -or @(Read-TdRun $Paths).Count) { return }
    $now = Format-TdTime ([DateTime]::UtcNow)
    Add-TdEvent $Paths $Config ([pscustomobject]@{ runId = [guid]::NewGuid().ToString(); sid = $script:SetupSid; startedUtc = $now; type = 'setup'; timeUtc = $now; itemId = ''; status = ''; detail = "Touchdown $($Config.version) is installed and reporting. Windows build $((Get-TdDeviceInfo).OsBuild)." })
    [IO.File]::WriteAllText($flag, $now)
}

function Update-TdSetupRun {
    <# Until someone signs in, watch the items that do not depend on a person. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config)
    foreach ($r in @(Read-TdRun $Paths | Where-Object { $_.sid -eq $script:SetupSid -and -not $_.result })) {
        foreach ($i in $Config.items) {
            if ($i.check.type -notin $script:SetupChecks -or $r.checks.($i.id) -eq 'ok') { continue }
            $t = Test-TdItem -Item $i
            if (-not $t.Ok) { continue }
            Add-TdEvent $Paths $Config ([pscustomobject]@{ runId = $r.runId; sid = $r.sid; startedUtc = $r.startedUtc; type = 'check'; timeUtc = (Format-TdTime ([DateTime]::UtcNow)); itemId = $i.id; status = 'ok'; detail = $t.Detail })
        }
    }
}

function Test-TdStillCounts {
    <# May this still be added to the run? A finished run takes only what can really come after it.
       The policy can arrive after the window closed as done, and a run we gave up on can still be finished. #>
    param($Run, [string]$Type)
    if (-not $Run.result -or $Type -in 'accepted', 'declined') { return $true }
    if ($Run.result -ne 'completed' -and $Type -eq 'completed') { return $true }
    if (Get-TdProp $Run 'closedUtc') { return $false }
    if ($Run.result -eq 'completed') { $Type -in $script:AfterFinish } else { $Type -in 'check', 'done' }
}

function Get-TdDeclineTime {
    <# When this person declined. An older Touchdown could save an empty time. The decline was real, so it gets a time we do know. #>
    param($Run)
    foreach ($d in @(Get-TdProp $Run 'declines' @())) {
        if (ConvertTo-TdTime $d) { [string]$d; continue }
        $known = @((Get-TdProp $Run 'finishedUtc'), (Get-TdProp $Run 'firstSeenUtc') | Where-Object { ConvertTo-TdTime $_ })
        if ($known.Count) { [string]$known[0] }
    }
}

function Test-TdLogRoom {
    <# Health and download progress come all day and would fill the log. All of it at first, then less and less, so there is always room for what matters. #>
    param($Run, [string]$Detail, [DateTime]$NowUtc = [DateTime]::UtcNow)
    if ($Detail -match '^Health: ') {
        $n = [int](Get-TdProp $Run 'healthLines' 0); $was = Get-TdProp $Run 'healthUtc'
        $every = if ($n -lt 240) { 0 } elseif ($n -lt 400) { 5 } elseif ($n -lt 500) { 30 } else { return $false }          # minutes. The first 240 are about 2 hours
        if ($every -and $was) { $gap = ($NowUtc - ([DateTimeOffset]$was).UtcDateTime).TotalMinutes; if ($gap -ge 0 -and $gap -lt $every) { return $false } }
        $Run | Add-Member -NotePropertyName healthLines -NotePropertyValue ($n + 1) -Force; $Run | Add-Member -NotePropertyName healthUtc -NotePropertyValue $NowUtc.ToString('o') -Force
    } elseif ($Detail -match ' is downloading: \d+% of ') {
        $n = [int](Get-TdProp $Run 'progressLines' 0); if ($n -ge 400) { return $false }
        $Run | Add-Member -NotePropertyName progressLines -NotePropertyValue ($n + 1) -Force
    }
    $true
}

function Add-TdEvent {
    <# Numbers the event, logs it, and queues it for sending. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$Event)
    # The window picks its own run number. If this computer was already reporting, that person's events join the same run.
    $file = Get-TdRunFile $Paths $Event.runId; $run = if (Test-Path -LiteralPath $file) { Read-TdRunFile $Paths $file }
    if (-not $run) {
        $all = @(Read-TdRun $Paths)
        if (Restore-TdRun $Paths $Config $Event) { $all = @(Read-TdRun $Paths); $run = $all | Where-Object { $_.runId -eq $Event.runId } | Select-Object -First 1 }
    }
    if ($Event.sid -ne $script:SetupSid -and -not $run) {
        $join = $all | Where-Object { (Get-TdProp $_ 'windowRunId') -eq $Event.runId -and $_.sid -eq $Event.sid } | Select-Object -First 1
        if (-not $join -and $Event.sid -ne $script:AdminGroup) {          # when it is not certain who this is, the computer's own run waits for a person
            $join = $all | Where-Object { $_.sid -eq $script:SetupSid -and -not $_.result } | Select-Object -First 1
            if ($join) {
                $join.sid = $Event.sid; $join.user = Get-TdUserName $Event.sid; $join.firstSeenUtc = [DateTime]::UtcNow.ToString('o')
                $join | Add-Member -NotePropertyName windowRunId -NotePropertyValue $Event.runId -Force
                foreach ($n in $script:TimeFields) { $join.PSObject.Properties.Remove($n) }          # their time starts now, not when the computer was prepared
                Save-TdRunFile $Paths $join
            }
        }
        if ($join) { $Event.runId = $join.runId }
    }
    $file = Get-TdRunFile $Paths $Event.runId; $reset = Get-TdResetToken
    if (-not (Test-Path -LiteralPath $file) -and $Event.sid -ne $script:SetupSid) {
        # One setup is one run. A few more are fine (a damaged file, a reset), but not an endless stream: each run can send messages.
        $day = [DateTime]::UtcNow.AddHours(-24)
        $made = @(Read-TdRun $Paths | Where-Object { $_.sid -eq $Event.sid -and (Get-TdProp $_ 'resetToken' '') -eq $reset -and ([DateTimeOffset]$_.firstSeenUtc).UtcDateTime -gt $day }).Count
        if ($made -ge $script:MaxRunsPerDay) {
            if (-not $script:Told["runs:$($Event.sid)"]) { $script:Told["runs:$($Event.sid)"] = $true; Write-TdAudit $Paths 'ignored' @{ reason = "Too many new runs from one person in a day. Only $($script:MaxRunsPerDay) count."; owner = $Event.sid } }
            return
        }
    }
    $run = if (Test-Path -LiteralPath $file) { Read-TdRunFile $Paths $file }
    if (-not $run) {
        $checks = [ordered]@{}; foreach ($i in $Config.items) { $checks[$i.id] = 'waiting' }
        $run = [pscustomobject]@{ runId = $Event.runId; sid = $Event.sid; user = $(if ($Event.sid -eq $script:SetupSid) { Get-TdEnrolledUser } else { Get-TdUserName $Event.sid }); startedUtc = $Event.startedUtc; firstSeenUtc = [DateTime]::UtcNow.ToString('o'); finishedUtc = ''; result = ''; seq = 0; resetToken = $reset; checks = [pscustomobject]$checks }
    }
    if ($run.sid -eq $script:AdminGroup -and $Event.sid -match '^S-1-(5-21|12-1)-') { $run.sid = $Event.sid; $run.user = Get-TdUserName $Event.sid }      # now it is certain whose run this is
    if ($run.sid -ne $Event.sid) { Write-TdAudit $Paths 'ignored' @{ reason = 'The run belongs to someone else.'; runId = $Event.runId; owner = $Event.sid }; return }
    if (-not (Test-TdStillCounts $run $Event.type)) { return }
    if ($Event.type -in 'accepted', 'declined' -and (Get-TdProp $run 'acceptedUtc')) { return }         # agreeing counts once, and settles it
    $policy = Get-TdProp $Event 'policy'; $declines = @(Get-TdDeclineTime $run)
    if ($Event.type -eq 'declined') {
        $mark = [string](Get-TdProp $policy 'decidedUtc'); if (-not (ConvertTo-TdTime $mark)) { $mark = [string]$Event.timeUtc }
        $day = (ConvertTo-TdTime $mark); $day = if ($day) { $day.AddHours(-24) } else { [DateTime]::UtcNow.AddHours(-24) }
        if ($declines -contains $mark -or @($declines | Where-Object { (ConvertTo-TdTime $_) -gt $day }).Count -ge $script:MaxDeclinesPerDay) { return }      # the same one again, or far too many
        $declines += $mark
    }
    if ($Event.type -eq 'overdue' -and (Get-TdProp $run 'overdueUtc')) { return }                         # said once
    if ($Event.type -eq 'started') { if (Get-TdProp $run 'startedSeen') { $Event.type = 'resumed' } }     # and started once
    if ($Event.type -eq 'check' -and $run.checks.($Event.itemId) -eq $Event.status) { return }      # already reported
    if ($Event.type -eq 'info' -and ($run.seq -ge $script:MaxEventsPerRun - 100 -or -not (Test-TdLogRoom $run $Event.detail))) { return }      # a wordy log must not crowd out the checklist
    if ($run.seq -ge $script:MaxEventsPerRun -and $Event.type -notin 'completed', 'failed', 'accepted', 'declined', 'done') { return }

    $run.seq = [int]$run.seq + 1
    if ($Event.type -eq 'check') { $run.checks | Add-Member -NotePropertyName $Event.itemId -NotePropertyValue $Event.status -Force }
    if ($Event.type -in 'completed', 'failed') { $run.result = $Event.type; $run.finishedUtc = $Event.timeUtc; foreach ($n in $script:TimeFields) { $run.PSObject.Properties.Remove($n) } }      # from here on it counts how long the result has been waiting
    if ($Event.type -in 'completed', 'accepted', 'declined') { $run.PSObject.Properties.Remove('closedUtc') }      # the window was open again, so it closes again
    if ($Event.type -eq 'accepted') { $run | Add-Member -NotePropertyName acceptedUtc -NotePropertyValue $Event.timeUtc -Force }
    if ($declines.Count) { $run | Add-Member -NotePropertyName declines -NotePropertyValue $declines -Force }
    # When something last moved. The Intune fix script leaves a run alone while this is recent.
    if ($Event.type -notin 'setup', 'failed' -and -not ($Event.type -eq 'info' -and $Event.detail -match '^(Health:|Nothing has moved)')) { $run | Add-Member -NotePropertyName activeUtc -NotePropertyValue ([DateTime]::UtcNow.ToString('o')) -Force }
    if ($Event.type -eq 'overdue') { $run | Add-Member -NotePropertyName overdueUtc -NotePropertyValue $Event.timeUtc -Force }
    if ($Event.type -eq 'started') { $run | Add-Member -NotePropertyName startedSeen -NotePropertyValue $true -Force }
    if ($Event.type -eq 'done' -and $run.result) { $run | Add-Member -NotePropertyName closedUtc -NotePropertyValue $Event.timeUtc -Force }

    $q = Join-Path $Paths.Queue $run.runId
    if (-not (Test-Path -LiteralPath $q)) { [void](New-Item -ItemType Directory -Path $q -Force) }
    if ($policy) { $policy.timesDeclined = $declines.Count; $Event.detail = Get-TdAnswerNote $Event $Config $declines.Count }      # our own count, not the window's
    $out = [ordered]@{ seq = $run.seq; type = $Event.type; timeUtc = $Event.timeUtc; itemId = $Event.itemId; status = $Event.status; detail = $Event.detail }
    if ($Event.type -in 'setup', 'started') { $out.about = Get-TdAboutDevice $Config $run }
    if ($policy) { $out.policy = $policy }
    # Who and when travels with the queue, so a run that is reset or removed can still be sent.
    [IO.File]::WriteAllText("$q.info", ([pscustomobject]@{ runId = $run.runId; startedUtc = $run.startedUtc; user = $run.user; seq = $run.seq } | ConvertTo-Json -Compress))
    $wait = Join-Path $q ('{0:D8}.json' -f $run.seq)
    Save-TdSafely $wait ($out | ConvertTo-Json -Compress -Depth 4) -Quick:($Event.type -eq 'info')
    # Without the run saved, this number would be given out again. The note is still there, so it all happens again on the next try.
    try { Save-TdRunFile $Paths $run } catch { Remove-Item -LiteralPath $wait -Force -ErrorAction SilentlyContinue; throw }
    $line = @{ runId = $run.runId; seq = $run.seq; user = $run.user; serial = (Get-TdDeviceInfo).Serial; itemId = $Event.itemId; status = $Event.status; detail = $Event.detail }
    if ($Event.type -ne 'info') { $line.sid = $run.sid; $line.startedUtc = $run.startedUtc; $line.windowRunId = Get-TdProp $run 'windowRunId' ''; if ($policy) { $line.decidedUtc = $policy.decidedUtc } }      # enough for Restore-TdRun
    Write-TdAudit $Paths $Event.type $line ([DateTimeOffset]$Event.timeUtc).UtcDateTime
    switch ($Event.type) {
        'started'   { Write-TdEventLog 1000 "Touchdown started for $($run.user)." }
        'completed' { Write-TdEventLog 1001 "Touchdown complete for $($run.user). Certificate: $(Write-TdCertificate $Paths $run $Config)" }
        'overdue'   { Write-TdEventLog 1002 "Touchdown is taking too long for $($run.user)." 'Warning' }
        'failed'    { Write-TdEventLog 1003 "Touchdown incomplete for $($run.user). $($Event.detail) Certificate: $(Write-TdCertificate $Paths $run $Config)" 'Warning' }
    }
}

function Test-TdRunClosed {
    <# True when nothing more can come from this run, so it is safe to tidy up. #>
    param($Config, $Run)
    if ($Run.result -ne 'completed') { return [bool]$Run.result }
    [bool]((Get-TdProp $Run 'closedUtc') -and (-not (Get-TdProp $Config 'accept') -or (Get-TdProp $Run 'acceptedUtc')))
}

function Test-TdUnsentDecision {
    <# True while a yes or no to the policy has not reached the relay. #>
    param([Parameter(Mandatory)]$Paths)
    foreach ($f in @(Get-ChildItem -LiteralPath $Paths.Queue, $Paths.Drop -Filter *.json -File -Recurse -Force -ErrorAction SilentlyContinue)) {
        try { if ((Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json).type -in 'accepted', 'declined') { return $true } } catch { }
    }
    $false
}

function Get-TdNextStep {
    <# What to do once setup is finished. Only used when one person's setup is all there is (firstUser).
       stay    the window may be open: keep going
       rest    the policy still needs an answer: stay installed for the next sign-in, but stop when nothing is going on
       wait    everything is done but not sent yet
       tidy    done and sent
       giveup  done, and the relay could not be reached for 7 days, with the computer on for giveUpHours of them
       Active is the runs that are not finished. Windows is who has the window open. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config, [object[]]$Finished, [bool]$Sent, [DateTime]$NowUtc = [DateTime]::UtcNow, [object[]]$Active = @(), [string[]]$Windows = @())
    # Someone else is still being set up. This ends by itself: Stop-TdOldRun gives up on them after giveUpHours.
    if (@($Active | Where-Object { $_ -and $_.sid -match '^S-1-(5-21|12-1)-' -and $_.sid -notin @($Finished | ForEach-Object { $_.sid }) }).Count) { return 'stay' }
    # A week in a drawer is not a week of trying, so the computer also has to be on for giveUpHours since the result.
    $long = { param($Run, $When) $on = Get-TdProp $Run 'usedSeconds'; ($NowUtc - $When).TotalDays -ge 7 -and ($null -eq $on -or $on / 3600 -ge $Config.timing.giveUpHours) }
    $open = $false; $stay = $false; $last = [DateTime]::MinValue; $newest = $null
    foreach ($g in @($Finished | Group-Object sid)) {
        $r = @($g.Group | Sort-Object finishedUtc)[-1]; $when = ([DateTimeOffset]$r.finishedUtc).UtcDateTime; if ($when -gt $last) { $last = $when; $newest = $r }
        $old = & $long $r $when
        # We gave up on this one, but their window is still open and can still finish. Wait for it to close, 7 days at most.
        if ($r.result -ne 'completed' -and $r.sid -in $Windows -and -not $old) { $stay = $true; continue }
        if (Test-TdRunClosed $Config $r) { continue }
        if ((Get-TdProp $Config 'accept') -and -not (Get-TdProp $r 'acceptedUtc')) { if ($old -or @(Get-TdProp $r 'declines' @()).Count) { $open = $true } else { $stay = $true } }
        elseif (-not $old) { $stay = $true }
    }
    if ($stay) { return 'stay' }
    if ($open) { return 'rest' }
    if (Test-TdUnsentDecision $Paths) { return 'wait' }
    if ($Sent) { return 'tidy' }
    if (& $long $newest $last) { 'giveup' } else { 'wait' }
}

$script:TimeFields = 'usedSeconds', 'lookedUtc', 'backUtc'
function Add-TdRunTime {
    <# Counts how long the computer was on and awake: during a setup, and after it until giveUpHours. The sender looks every few seconds, so a longer gap means it was off or asleep.
       backUtc is when the computer last came back. The Intune scripts use these too. #>
    param($Paths, $Run, [DateTime]$NowUtc = [DateTime]::UtcNow)
    $was = Get-TdProp $Run 'lookedUtc'; $gap = if ($was) { ($NowUtc - ([DateTimeOffset]$was).UtcDateTime).TotalSeconds } else { 0 }
    if ($was -and $gap -ge 0 -and $gap -lt 60) { return }          # once a minute is enough
    $set = @{ lookedUtc = $NowUtc.ToString('o'); usedSeconds = [double](Get-TdProp $Run 'usedSeconds' 0) + [Math]::Max(0, [Math]::Min($gap, $script:MaxLookGap)) }
    if (-not $was -or $gap -gt $script:MaxLookGap) { $set.backUtc = $set.lookedUtc }
    foreach ($k in $set.Keys) { $Run | Add-Member -NotePropertyName $k -NotePropertyValue $set[$k] -Force }
    try { Save-TdRunFile $Paths $Run } catch { }          # a full disk must not stop the sender
}

function Stop-TdOldRun {
    <# Gives up on runs that never finished: after giveUpHours with the computer on, or after 14 days whatever happened.
       A computer that was away longer than that still gets an hour when it is back, so nothing fails while it starts. #>
    param($Paths, $Config, [DateTime]$NowUtc = [DateTime]::UtcNow)
    foreach ($r in @(Read-TdRun $Paths)) {
        if (-not $r.result -or [double](Get-TdProp $r 'usedSeconds' 0) / 3600 -lt $Config.timing.giveUpHours) { Add-TdRunTime $Paths $r $NowUtc }
        if ($r.result) { continue }
        # firstSeenUtc is ours. startedUtc came from the window, so it is not used here.
        $worn = $r.usedSeconds / 3600 -ge $Config.timing.giveUpHours
        if (-not $worn -and (($NowUtc - ([DateTimeOffset]$r.firstSeenUtc).UtcDateTime).TotalDays -lt $script:LastDay -or ($NowUtc - ([DateTimeOffset]$r.backUtc).UtcDateTime).TotalHours -lt 1)) { continue }
        # Nobody signed in yet, like a laptop waiting on a shelf. Stop reporting, but stay ready for them.
        if ($r.sid -eq $script:SetupSid) { $f = Get-TdRunFile $Paths $r.runId; Remove-Item -LiteralPath $f -Force; Remove-Item -LiteralPath "$f.bak" -Force -ErrorAction SilentlyContinue; Write-TdAudit $Paths 'waiting' @{ runId = $r.runId; reason = 'Nobody has signed in yet.' }; continue }
        Add-TdEvent $Paths $Config ([pscustomobject]@{ runId = $r.runId; sid = $r.sid; startedUtc = $r.startedUtc; type = 'failed'; timeUtc = (Format-TdTime $NowUtc); itemId = ''; status = ''; detail = $(if ($worn) { "Not finished after the computer was on for $($Config.timing.giveUpHours) hours." } else { "Not finished after $($script:LastDay) days." }) })
    }
}

# ---------------------------------------------------------------- sending
function New-TdReportBody {
    param($Config, $Run, [object[]]$Events = @())
    $d = Get-TdDeviceInfo
    [ordered]@{
        schema = 1; sentUtc = (Format-TdTime ([DateTime]::UtcNow) 'yyyy-MM-ddTHH:mm:ss.fffZ'); runId = $Run.runId; startedUtc = $Run.startedUtc; user = $Run.user
        deviceName = $d.Name; serial = $d.Serial; osBuild = $d.OsBuild; appVersion = $Config.version
        items = @($Config.items | ForEach-Object { [ordered]@{ id = $_.id; name = $_.name; required = [bool]$_.required; setup = (Test-TdSetupItem $_) } }); events = @($Events)
    } | ConvertTo-Json -Depth 6 -Compress
}

function Send-TdReport {
    <# Result is ok, retry or refused. #>
    param([Parameter(Mandatory)][string]$RelayUrl, [Parameter(Mandatory)][string]$Json, $Certificate)
    $a = @{ Uri = $RelayUrl.TrimEnd('/') + '/events'; Method = 'Post'; Body = [Text.Encoding]::UTF8.GetBytes($Json); ContentType = 'application/json; charset=utf-8'; UseBasicParsing = $true; TimeoutSec = 30 }
    if ($Certificate) { $a.Certificate = $Certificate }
    $script:LastPost = $script:Clock.Elapsed.TotalSeconds
    $a.MaximumRedirection = 0          # our relay never sends us on. Following would show the certificate and the report to someone else
    try {
        $code = [int](Invoke-WebRequest @a -ErrorAction Stop).StatusCode
        if ($code -ge 200 -and $code -lt 300) { return [pscustomobject]@{ Result = 'ok'; Why = '' } }
        return [pscustomobject]@{ Result = 'retry'; Why = "HTTP $code" }
    }
    catch {
        $code = 0
        if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode }
        [pscustomobject]@{ Result = $(if ($code -eq 400) { 'refused' } else { 'retry' }); Why = $(if ($code) { "HTTP $code" } else { Limit-TdText $_.Exception.Message 200 }) }
    }
}

$script:HeldTries = @{}               # runs with a refused answer: how often it was tried again, and when is the next time
$script:OnlyHeld = $false             # everything is sent, except answers the relay refused
function Restore-TdHeldAnswer {
    <# Puts answers the relay refused back in line, when it is time to try again: right away, then after 5 minutes, up to an hour apart.
       The relay skips numbers below the last one it has seen, so an answer goes back with a new number. It was refused, so it has no record yet. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Folder)
    $files = @(Get-ChildItem -LiteralPath (Join-Path $Folder.FullName 'Held') -Filter *.json -File -ErrorAction SilentlyContinue | Sort-Object Name)
    if (-not $files.Count) { return }
    $t = $script:HeldTries[$Folder.Name]; $note = Join-Path $Folder.FullName 'Held\tries.txt'          # the note is for the next start of the sender
    if (-not $t) { try { $x = (Get-Content -LiteralPath $note -Raw -ErrorAction Stop) | ConvertFrom-Json; $t = @{ Count = [int]$x.count; Next = [DateTime]::new([long]$x.next, 'Utc') } } catch { } }
    if ($t -and $t.Next -gt [DateTime]::UtcNow.AddHours(2)) { $t.Next = [DateTime]::MinValue }          # the clock was changed
    if ($t -and [DateTime]::UtcNow -lt $t.Next) { return }
    $n = if ($t) { $t.Count + 1 } else { 0 }
    $script:HeldTries[$Folder.Name] = @{ Count = $n; Next = [DateTime]::UtcNow.AddMinutes([Math]::Min(60, 5 * [Math]::Pow(2, [Math]::Min($n, 10)))) }
    try { Save-TdSafely $note (@{ count = $n; next = $script:HeldTries[$Folder.Name].Next.Ticks } | ConvertTo-Json -Compress) } catch { }
    $run = Read-TdRun $Paths | Where-Object { $_.runId -eq $Folder.Name } | Select-Object -First 1
    $info = $null; try { $info = Get-Content -LiteralPath "$($Folder.FullName).info" -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json } catch { }
    $last = [Math]::Max([int](Get-TdProp $run 'seq' 0), [int](Get-TdProp $info 'seq' 0)); if (-not $last) { $last = $script:MaxEventsPerRun + 100 }       # not known any more: surely above it
    foreach ($f in @($files) + @(Get-ChildItem -LiteralPath $Folder.FullName -Filter *.json -File)) { $x = 0; if ([int]::TryParse($f.BaseName, [ref]$x) -and $x -gt $last) { $last = $x } }
    foreach ($f in $files) {
        try { $e = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json; $e.seq = ++$last } catch { Write-TdAudit $Paths 'answer-held' @{ reason = "A policy answer that waits could not be read: $($f.Name)." }; continue }
        # The number is used up first. If we stop halfway, the answer simply gets another one.
        if ($run) { $run.seq = $last; Save-TdRunFile $Paths $run }
        if ($info) { $info | Add-Member -NotePropertyName seq -NotePropertyValue $last -Force; Save-TdSafely "$($Folder.FullName).info" ($info | ConvertTo-Json -Compress) }
        Save-TdSafely $f.FullName ($e | ConvertTo-Json -Compress -Depth 4)
        Move-Item -LiteralPath $f.FullName -Destination (Join-Path $Folder.FullName ('{0:D8}.json' -f $last)) -Force -ErrorAction Stop
    }
}

function Send-TdQueue {
    <# Sends everything waiting, oldest first. Returns $true if nothing is left. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config, $Certificate)
    $script:OnlyHeld = $false; $left = $false
    foreach ($dir in @(Get-ChildItem -LiteralPath $Paths.Queue -Directory -ErrorAction SilentlyContinue | Sort-Object CreationTimeUtc)) {
        $held = Join-Path $dir.FullName 'Held'; Restore-TdHeldAnswer $Paths $dir
        $run = Read-TdRun $Paths | Where-Object { $_.runId -eq $dir.Name } | Select-Object -First 1; $take = 25
        # The run was reset or removed before this was sent. Send it anyway.
        if (-not $run) { try { $run = Get-Content -LiteralPath "$($dir.FullName).info" -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json } catch { } }
        while ($true) {
            $files = @(Get-ChildItem -LiteralPath $dir.FullName -Filter *.json -File | Sort-Object Name | Select-Object -First $take)
            if (-not $files.Count) { break }
            $events = @(foreach ($f in $files) { try { Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch { Write-TdAudit $Paths 'ignored' @{ reason = "A waiting report was damaged: $($f.Name)." } } })
            if (-not $events.Count) { $files | Remove-Item -Force; continue }
            if (-not $run) { $run = [pscustomobject]@{ runId = $dir.Name; startedUtc = $events[0].timeUtc; user = '' } }        # queued by an older version
            $r = Send-TdReport -RelayUrl $Config.relayUrl -Json (New-TdReportBody $Config $run $events) -Certificate $Certificate
            if ($r.Result -eq 'retry') { $script:LastSendError = $r.Why; return $false }
            if ($r.Result -eq 'refused' -and $files.Count -gt 1) { $take = 1; continue }         # one bad line must not take the others with it
            if ($r.Result -eq 'refused' -and $events[0].type -in 'accepted', 'declined') {
                # Never thrown away, and nothing else waits for it.
                if (-not (Test-Path -LiteralPath $held)) { [void](New-Item -ItemType Directory -Path $held -Force); Write-TdAudit $Paths 'answer-held' @{ runId = $run.runId; reason = 'The relay does not understand a policy answer. It is kept and tried again.' } }
                Move-Item -LiteralPath $files[0].FullName -Destination $held -Force -ErrorAction Stop; continue
            }
            if ($r.Result -eq 'refused') { Write-TdAudit $Paths 'refused' @{ runId = $run.runId; reason = 'The relay could not read these events.'; events = $files.Count } }
            else { Write-TdAudit $Paths 'sent' @{ runId = $run.runId; events = $files.Count } }
            $files | Remove-Item -Force
        }
        if (@(Get-ChildItem -LiteralPath $held -Filter *.json -File -ErrorAction SilentlyContinue).Count) { $left = $true; continue }
        $script:HeldTries.Remove($dir.Name)
        Remove-Item -LiteralPath $dir.FullName, "$($dir.FullName).info" -Recurse -Force -ErrorAction SilentlyContinue
    }
    if ($left) { $script:OnlyHeld = $true; $script:LastSendError = 'A policy answer is kept and tried again.' }
    -not $left
}

function Send-TdHeartbeat {
    <# Tells the live view we are still here, also while a finished setup waits for the policy. Not logged. #>
    param($Paths, $Config, $Certificate)
    foreach ($r in @(Read-TdRun $Paths | Where-Object { $_.seq -gt 0 -and -not (Test-TdRunClosed $Config $_) })) {
        [void](Send-TdReport -RelayUrl $Config.relayUrl -Json (New-TdReportBody $Config $r) -Certificate $Certificate)
    }
}
