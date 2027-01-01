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
$script:NoteName = '^\d{19}-\d{6}-[0-9a-f]{8}\.json$'      # what Write-TdDrop calls its files. Nothing else in the drop folder is ever read or deleted
$script:DropBad = $false              # the drop folder was not safe the last time we looked
$script:DropWhy = ''                  # why, and since when
$script:DropSince = $null
$script:TraceLeft = ''                # lines for Touchdown.log that go out together with the next one
$script:NoteTries = @{}               # notes that could not be handled yet, and how often we tried
$script:NoteDone = @{}                # notes that are handled but would not go away
$script:NotePicked = @{}              # when we first saw each note that has a policy answer, by our own clock
$script:MaxNoteTries = 20             # about a minute. After that the notes behind it no longer wait
$script:AuditLeft = @{}               # log lines that could not be written yet
$script:Told = @{}                    # things already written in the log since this program started
$script:MaxEventsPerRun = 2000
$script:LastDay = 14                  # days after which an unfinished run ends anyway, however little the computer was on
$script:MaxLogBytes = 5MB
$script:MaxReport = 50000          # characters in one report. The relay takes 60000
$script:LastSendError = ''
$script:SendNow = $false              # a line that cannot wait for the pause between two reports: what Windows says about pre-provisioning and its setup screens
$script:Clock = [Diagnostics.Stopwatch]::StartNew()      # for waiting. Windows can set the real clock back during setup
$script:Beat = [hashtable]::Synchronized(@{ N = 0; At = ''; Stop = $false })      # counts up while the sender gets on with its work. Start-TdWatch looks at it
$script:LastPost = -60                # when the relay last heard from us, on that clock
$script:NetCut = $false               # the relay's address could not be reached since the last failed report
$script:NextReach = 0                 # when to look at that again, on that clock
$script:SetupChecks = 'app', 'appx', 'msi', 'service', 'file'      # these can turn green during Windows setup, before anyone is at the desktop
$script:AfterFinish = 'info', 'policy', 'ticked', 'unticked', 'accepted', 'declined', 'done', 'paused', 'resumed'      # still worth logging once setup is complete

$script:OwnPath = '%(USER\w*|LOCALAPPDATA|APPDATA|TE?MP|HOME\w*|OneDrive\w*)%'          # a place that is another folder for each person. SYSTEM would look in its own
function Test-TdSetupItem {
    # Part of device setup, or something for later at the desktop?
    param($Item)
    $Item.check.type -in $script:SetupChecks -and (Get-TdProp $Item 'when') -ne 'desktop' -and -not ($Item.check.type -eq 'file' -and $Item.check.path -match $script:OwnPath)
}

function Get-TdPaths {
    param([Parameter(Mandatory)][string]$Root)
    [pscustomobject]@{
        Root = $Root; Config = "$Root\touchdown.json"; Drop = "$Root\Drop"; Queue = "$Root\Private\Queue"; Runs = "$Root\Private\Runs"
        Logs = "$Root\Logs"; Audit = "$Root\Logs\touchdown-audit.jsonl"; Trace = "$Root\Logs\Touchdown.log"
    }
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
                '^(Windows Hello|Signed in|The desktop|The window|Do [Nn]ot [Dd]isturb|Turning off Do)' { 'Person'; break } '^Intune|not accepted by W' { 'Intune'; break }
                '^(Windows (update|says|waits|measured)|The setup screen|Autopilot|Pre-provisioning|Reseal|The log where Windows|A restart|The computer (stopped|went|woke|restarted))' { 'Windows'; break }
                '^(Computer|Windows:|Security chip|Secure Boot|Disk|Autopilot profile|Time zone|Network|Proxy|Local administrators|Touchdown|The computer is joined|Joining Microsoft Entra|Signing in to Microsoft Entra)' { 'Computer'; break } default { 'App' }
            }
            if ($detail -cmatch 'FAILED|finished: Fail|\bNOT\b|LOW|OFF\.|too long|Nothing has moved|properly') { $type = 3 } elseif ($detail -match 'not accepted by W|ended with code (?!(?:0|3010|1641)\b)') { $type = 2 }
            $detail
        }
        'check'     { $part = 'App'; "$($Data['itemId']): $(switch ($Data['status']) { 'ok' { 'done' } 'late' { $type = 3; 'late' } default { 'waiting again' } }).$more" }
        'setup'     { $part = 'Setup'; "Device setup started.$more" }          'started'   { "Signed in, checklist started.$more" }
        'resumed'   { "Setup picked up again.$more" }                          'paused'    { $type = 2; "Window closed.$more" }
        'overdue'   { $type = 3; "Taking too long.$more" }                     'completed' { "Apps and sign-ins are done.$more" }
        'failed'    { $type = 3; "Setup did not finish.$more" }                'policy'    { "Policy opened.$more" }
        'ticked'    { "Policy box checked.$more" }                             'unticked'  { $type = 2; "Policy box unchecked.$more" }
        'declined'  { $type = 2; "Policy declined.$more" }
        'accepted'  { "Policy accepted.$more" }                                'done'      { "Done, window closed.$more" }
        default {
            $part = 'Touchdown'; if ($Action -notin 'sent', 'cleanup', 'waiting') { $type = 2 }
            $why = [string]$Data['reason']
            switch ($Action) { 'sent' { "Sent $($Data['events']) lines to the relay." } 'cleanup' { 'Finished. Tidying up.' } 'send-delayed' { "Could not reach the relay. Trying again. $why" } default { "${Action}: $why" } }
        }
    }
    [pscustomobject]@{ Text = "$text".Trim(); Component = $part; Type = $type }
}

function Write-TdTrace {
    <# Touchdown.log, for people. A log that cannot be written must never stop a setup. #>
    param($Paths, [string]$Action, [hashtable]$Data, [DateTime]$TimeUtc, [switch]$Hold)
    $f = Get-TdProp $Paths 'Trace'; if (-not $f) { return }
    try {
        $w = Get-TdTraceWords $Action $Data; $script:TraceLeft += (ConvertTo-TdTraceLine $w.Text $w.Component $w.Type $TimeUtc) + "`r`n"; if ($Hold) { return }          # more comes in a moment: one write for all of them
        $text = $script:TraceLeft; $script:TraceLeft = ''
        if ((Test-Path -LiteralPath $f) -and (Get-Item -LiteralPath $f).Length -gt $script:MaxLogBytes) { Move-Item -LiteralPath $f -Destination ($f -replace '\.log$', '.lo_') -Force }
        [IO.File]::AppendAllText($f, $text)
    } catch { }
}

function Write-TdAudit {
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)][string]$Action, [hashtable]$Data = @{}, [DateTime]$TimeUtc = [DateTime]::UtcNow, [switch]$Hold)
    if ($Data['reason']) { $Data['reason'] = Hide-TdSecret $Data['reason'] }          # often what Windows said about an error
    Write-TdTrace $Paths $Action $Data $TimeUtc -Hold:$Hold
    $f = $Paths.Audit
    $e = [ordered]@{ timeUtc = [DateTime]::UtcNow.ToString('o'); device = $env:COMPUTERNAME; action = $Action }
    foreach ($k in $Data.Keys | Sort-Object) { $e[$k] = $Data[$k] }
    # Another program can hold the file for a moment. That must never stop a setup, so the line waits for the next time.
    $lines = @(@($script:AuditLeft[$f] | Where-Object { $_ }) + (($e | ConvertTo-Json -Compress -Depth 5) + "`r`n") | Select-Object -Last 500)
    if ($Hold) { $script:AuditLeft[$f] = $lines; return }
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
        if ($who -match '^defaultuser\d+$' -and (Get-TdProp $p 'ProcessName') -eq 'explorer') { $script:DesktopNews += [pscustomobject]@{ Key = $kind; Text = "There is a desktop, but it belongs to Windows' own setup account ($who), not to a person." } }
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
    $say = if ($Event.type -eq 'declined') { "Declined: $(if ($p.name) { $p.name } else { 'the policy' })$(if ($Times -gt 1) { ", $Times times now" }). $(if (Test-TdSignOutOnDecline $Config) { 'The person is being signed out. ' })The policy comes back at the next sign-in." }
        else { "$(if ($opened) { "Opened the policy at $(Format-TdTime $opened 'yyyy-MM-dd HH:mm') UTC. " } elseif ($p.mode -eq 'link') { 'Did not open the policy. ' })Accepted: $($p.wording)" }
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
    if ($out.itemId -like 'win:*' -or $out.itemId -eq $script:QuietId) { $out.itemId = '' }          # the relay believes lines with these, and only SYSTEM writes them
    $token = $j.PSObject.Properties['resetToken']; if ($token) { $out | Add-Member -NotePropertyName resetToken -NotePropertyValue (Limit-TdText $token.Value 64) }          # an older window does not send it
    if ($j.type -in 'started', 'resumed', 'completed' -and (Get-TdProp $j 'done') -is [array]) { $out | Add-Member -NotePropertyName snapshot -NotePropertyValue ([pscustomobject]@{ done = @($Config.items | Where-Object { $_.id -in $j.done } | ForEach-Object { $_.id }); completed = (Get-TdProp $j 'result') -eq 'completed' }) }
    $out
}

function Add-TdLinkType {
    if (-not ('Touchdown.Files' -as [type])) { Add-Type -Namespace Touchdown -Name Files -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool GetFileInformationByHandle(Microsoft.Win32.SafeHandles.SafeFileHandle file, [Out] uint[] info);
[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] public static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr security, uint how, uint flags, IntPtr template);
'@ }
}

function Open-TdDrop {
    <# Makes sure that the drop folder is ours before anything in it is read or deleted, and gives back the open folder. As long as it is open, nobody can move the folder or turn it into a link. New notes still come in.
       People may add files to this folder, and that right is enough to turn an empty one into a link to another folder. We run as SYSTEM, so then we would delete files there.
       A link is removed and the folder is made again. In every other doubt: nothing, and the notes wait. #>
    param([Parameter(Mandatory)]$Paths, [string[]]$Owners = $script:SafeOwners + [Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
    $d = $Paths.Drop; $h = $null; $why = ''
    try {
        Add-TdLinkType
        $h = [Touchdown.Files]::CreateFile($d, 0x20081, 1, [IntPtr]::Zero, 3, 0x02200000, [IntPtr]::Zero)          # read, others may only read too, and the link itself instead of what it points to
        if ($h.IsInvalid) { $why = 'It could not be opened.' } else {
            $x = New-Object uint32[] 13; if (-not [Touchdown.Files]::GetFileInformationByHandle($h, $x)) { $why = 'Windows does not say what it is.' }
            elseif ($x[0] -band 0x400) {
                $why = 'It was a link to another place. The link was removed.'; $h.Dispose(); [IO.Directory]::Delete($d)
                $acl = New-Object Security.AccessControl.DirectorySecurity; $acl.SetAccessRuleProtection($true, $false)          # the same rights as the installer gives
                foreach ($r in @('S-1-5-18', 'FullControl', 3), @('S-1-5-32-544', 'FullControl', 3), @([Security.Principal.WindowsIdentity]::GetCurrent().User.Value, 'FullControl', 3), @('S-1-5-32-545', 'CreateFiles, Traverse, ReadAttributes, Synchronize', 0)) { $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule (New-Object Security.Principal.SecurityIdentifier $r[0]), $r[1], $r[2], 'None', 'Allow')) }
                [void][IO.Directory]::CreateDirectory($d, $acl)
            }
            elseif (-not ($x[0] -band 0x10)) { $why = 'It is not a folder.' }
            elseif ([IO.Directory]::GetAccessControl($d, 'Owner').GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $Owners) { $why = 'It belongs to someone else.' }
        }
    } catch { $why = Limit-TdText $_.Exception.GetBaseException().Message 150 }
    $script:DropBad = [bool]$why; $script:DropWhy = $why; if (-not $why) { $script:DropSince = $null; return $h }
    if ($null -eq $script:DropSince) { $script:DropSince = $script:Clock.Elapsed.TotalSeconds }
    if ($h) { $h.Dispose() }
    if (-not $script:Told["drop:$why"]) { $script:Told["drop:$why"] = $true; Write-TdAudit $Paths 'ignored' @{ reason = "The drop folder was not safe to use. $why" } }
}

function Limit-TdDropFolder {
    <# Anyone can post here. When it overflows, each person keeps their oldest 200 notes, so nobody can crowd out anyone else. Anything that is not a note is left alone. Only used while Open-TdDrop holds the folder. #>
    param([Parameter(Mandatory)]$Paths)
    $all = @(Get-ChildItem -LiteralPath $Paths.Drop -Force -ErrorAction SilentlyContinue); $files = @($all | Where-Object { -not $_.PSIsContainer -and $_.Name -match $script:NoteName })
    if ($files.Count -lt $all.Count -and -not $script:Told["odd:$($Paths.Drop)"]) { $script:Told["odd:$($Paths.Drop)"] = $true; Write-TdAudit $Paths 'ignored' @{ reason = "There is something in the drop folder that is not a note from the window: $($all.Count - $files.Count). It was left alone." } }
    if ($files.Count -le $script:MaxDropsWaiting) { return }
    $count = @{}; $gone = 0
    foreach ($f in @($files | Sort-Object Name)) {
        try { $who = $f.GetAccessControl([Security.AccessControl.AccessControlSections]::Owner).GetOwner([Security.Principal.SecurityIdentifier]).Value } catch { $who = '?' }
        $count[$who] = 1 + $count[$who]
        if ($count[$who] -gt $script:MaxDropsPerPass) { try { $f.Delete(); $gone++ } catch { } }
    }
    if ($gone) { Write-TdAudit $Paths 'ignored' @{ reason = "Too many notes in the drop folder. $gone were thrown away."; owner = (@($count.Keys | Sort-Object { $count[$_] })[-1]) } }
}

function Get-TdNoteOwner { param($Stream) $Stream.GetAccessControl().GetOwner([Security.Principal.SecurityIdentifier]).Value }

function Get-TdLinkCount {
    <# How many names an open file has. More than one: someone made a second name for it, maybe for a file that belongs to someone else. -1 when Windows does not say. #>
    param($Stream)
    try {
        Add-TdLinkType; $x = New-Object uint32[] 13; if ([Touchdown.Files]::GetFileInformationByHandle($Stream.SafeFileHandle, $x)) { return [int]$x[10] }
    } catch { }
    -1
}

function Read-TdDrop {
    <# The notes that are waiting, oldest first, up to 200 for each person. With -Keep each one stays until Complete-TdDrop removes it. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config, [switch]$Keep)
    $read = @{}; $bad = 0; $badOwner = ''; $known = $null; $here = $null; $linked = 0; $unsure = 0
    $open = Open-TdDrop $Paths; if (-not $open) { return }
    try {
    Limit-TdDropFolder $Paths
    foreach ($f in @(Get-ChildItem -LiteralPath $Paths.Drop -Filter *.json -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $script:NoteName } | Sort-Object Name)) {
        if ($f.Attributes -band [IO.FileAttributes]::ReparsePoint -or $f.Length -gt $script:MaxDropBytes) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue; continue }
        try { $fs = [IO.File]::Open($f.FullName, 'Open', 'Read', 'None') } catch { continue }       # still being written
        try {
            $names = Get-TdLinkCount $fs; $sid = Get-TdNoteOwner $fs    # the file owner, not what the file claims
            if (-not $script:NotePicked[$f.FullName]) { $script:NotePicked[$f.FullName] = Format-TdTime ([DateTime]::UtcNow) }
            if ($names -lt 1) { $unsure++; $script:NoteTries[$f.FullName] = 0; continue }          # Windows does not say how many names it has, so it is not believed. It stays and is looked at again
            if ($names -gt 1) { $linked++; $fs.Dispose(); Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue; $script:NotePicked.Remove($f.FullName); continue }          # its owner can be someone who never wrote a note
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
        $picked = $script:NotePicked[$f.FullName]; if (-not (Get-TdProp $e 'dropFile')) { $script:NotePicked.Remove($f.FullName) }
        if (-not $e) { $bad++; $badOwner = $sid; continue }
        if ($sid -eq $script:AdminGroup) {
            if ($null -eq $here) { $here = try { @(Get-TdPersonProcess) } catch { @([pscustomobject]@{ Sid = '' }) } }
            $c = Get-TdNotePerson $e.runId @(Read-TdRun $Paths) $here; if ($c) { $sid = $c }
        }
        if (Get-TdProp $e 'policy') { $e.policy | Add-Member -NotePropertyName collectedUtc -NotePropertyValue $picked; if ($null -eq $known) { $known = @(Get-TdKnownPolicy $Paths $Config) }; Confirm-TdPolicy $e $known }
        $e | Add-Member -NotePropertyName sid -NotePropertyValue $sid -PassThru
    }
    if ($bad) { Write-TdAudit $Paths 'ignored' @{ reason = "Notes in the drop folder were not valid: $bad."; owner = $badOwner } }
    if ($linked) { Write-TdAudit $Paths 'ignored' @{ reason = "Notes in the drop folder were links to another file: $linked. They were removed." } }
    if ($unsure -and -not $script:Told['unsure']) { $script:Told['unsure'] = $true; Write-TdAudit $Paths 'ignored' @{ reason = "Windows does not say whether notes in the drop folder are links: $unsure. They wait." } }
    } finally { $open.Dispose() }
}

function Complete-TdDrop { param($Event) $f = Get-TdProp $Event 'dropFile'; if ($f) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue; $script:NotePicked.Remove($f) } }

function Test-TdNewNote {
    <# Did the window post something? Not true for notes that failed before: those keep their own pace. #>
    param([Parameter(Mandatory)]$Paths)
    if ($script:DropBad) { return $false }          # looked at again in every round
    try { foreach ($f in [IO.Directory]::EnumerateFiles($Paths.Drop, '*.json')) { if ([IO.Path]::GetFileName($f) -match $script:NoteName -and -not $script:NoteTries.ContainsKey($f) -and -not $script:NoteDone.ContainsKey($f)) { return $true } } } catch { }
    $false
}

function Receive-TdDrop {
    <# Handles every waiting note, and removes each one only after that. Returns how many went well.
       A note that fails is tried again. For the first tries the later notes of that run wait, so the order stays right.
       After that they go on without it, and after a day it is thrown away. An answer to the policy is never thrown away. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config)
    if (-not $script:DropBad) { try { if (-not @([IO.Directory]::GetFileSystemEntries($Paths.Drop)).Count) { return 0 } } catch { } }          # nothing there, like nearly always
    $good = 0; $hold = @{}; $before = 0; $reset = Get-TdResetToken
    $open = Open-TdDrop $Paths          # held until every note is handled
    if (-not $open) {
        if ($script:Clock.Elapsed.TotalSeconds - $script:DropSince -ge 120 -and -not $script:Told['dropwait']) { $script:Told['dropwait'] = $true; Add-TdNews $Paths $Config "The notes of the checklist window could not be read for 2 minutes. They wait, and nothing else does. $($script:DropWhy)" }
        return 0
    }
    try {
    foreach ($e in @(Read-TdDrop $Paths $Config -Keep)) {
        if (-not $e) { continue }
        $f = $e.dropFile; $run = $e.runId; $type = $e.type          # Add-TdEvent can change the run and the type
        if ($hold[$run]) { if (-not $script:NoteTries.ContainsKey($f)) { $script:NoteTries[$f] = 0 }; continue }
        # From before IT started this person over: that setup is gone, and these would bring back a part of it that never ends. An answer to the policy still counts.
        if ($type -notin 'accepted', 'declined' -and (Get-TdProp $e 'resetToken' $reset) -ne $reset) { Complete-TdDrop $e; $script:NoteTries.Remove($f); $before++; continue }
        try {
            if (-not $script:NoteDone[$f]) {
                if ($type -eq 'completed') { Add-TdSnapshot $Paths $Config $e $run }
                Add-TdEvent $Paths $Config $e; $good++
                if ($type -ne 'completed') { Add-TdSnapshot $Paths $Config $e $run }
            }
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
    } finally { $open.Dispose() }
    if ($before) { Write-TdAudit $Paths 'ignored' @{ reason = "Notes from before the setup was started over: $before." } }
    $good
}

# ---------------------------------------------------------------- runs
function Get-TdRunFile { param($Paths, [string]$RunId) Join-Path $Paths.Runs "$RunId.json" }

function Read-TdRun {
    param($Paths)
    $all = @(try { [IO.Directory]::GetFiles($Paths.Runs) | Sort-Object } catch { })          # asked several times in each round, so without the slower Get-ChildItem
    foreach ($f in $all) { if ($f.EndsWith('.json')) { try { Read-TdRunFile $Paths $f } catch { } } }
    foreach ($f in $all) {
        if (-not $f.EndsWith('.json.tmp')) { continue }; $file = $f -replace '\.tmp$', ''; if (-not [IO.File]::Exists($file)) { try { Read-TdRunFile $Paths $file } catch { } }          # stopped in the middle of a save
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

function Read-TdLate {
    <# late.json: the last number of each run whose own file can be gone, and the late answers it already got. A file that is only locked throws, so no number is used twice. #>
    param($Paths)
    $out = [ordered]@{}; $file = Join-Path (Split-Path $Paths.Runs) 'late.json'
    foreach ($f in $file, "$file.bak") {
        if (-not [IO.File]::Exists($f)) { continue }
        $text = [IO.File]::ReadAllText($f); try { $j = ConvertFrom-Json -InputObject $text } catch { continue }
        if ($j) { foreach ($p in $j.PSObject.Properties) { $out[$p.Name] = $p.Value }; break }
    }
    $out
}

function Save-TdLate {
    param($Paths, [string]$RunId, [int]$Seq, [string]$Answer)
    $all = Read-TdLate $Paths; $was = $all[$RunId]; $all.Remove($RunId)
    $all[$RunId] = [pscustomobject]@{ seq = [Math]::Max($Seq, [int](Get-TdProp $was 'seq' 0)); answers = @(@(Get-TdProp $was 'answers' @()) + $Answer | Where-Object { $_ } | Select-Object -Last 50) }
    while ($all.Count -gt 200) { $all.RemoveAt(0) }
    Save-TdWithCopy (Join-Path (Split-Path $Paths.Runs) 'late.json') ([pscustomobject]$all | ConvertTo-Json -Depth 4 -Compress)
}

function Get-TdLastQueued {
    <# The highest number we know was given out: of what still waits, the one noted beside it, and the one in late.json. #>
    param($Paths, [string]$RunId)
    $q = Join-Path $Paths.Queue $RunId; $n = [int](Get-TdProp (Read-TdLate $Paths)[$RunId] 'seq' 0)
    try { $n = [Math]::Max($n, [int](Get-TdProp (Get-Content -LiteralPath "$q.info" -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json) 'seq' 0)) } catch { }
    foreach ($f in @(Get-ChildItem -LiteralPath $q -Filter *.json -File -Recurse -ErrorAction SilentlyContinue)) { if ($f.BaseName -match '^\d{1,9}$') { $n = [Math]::Max($n, [int]$f.BaseName) } }
    $n
}

function Read-TdRunLog {
    <# The events of one run, from our own log, oldest first. Found by its number, or by the number its window uses. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)][string]$Id)
    $all = @(foreach ($log in ($Paths.Audit -replace '\.jsonl$', '.old.jsonl'), $Paths.Audit) {
        if (Test-Path -LiteralPath $log) { foreach ($l in [IO.File]::ReadLines($log)) { if ($l.Contains($Id)) { try { $l | ConvertFrom-Json } catch { } } } }
    })
    $own = @($all | Where-Object { (Get-TdProp $_ 'runId') -eq $Id -and $_.PSObject.Properties['itemId'] })          # only events have an itemId
    if ($own.Count) { return $own }
    $other = @($all | Where-Object { (Get-TdProp $_ 'windowRunId') -eq $Id })[-1]
    if ($other -and $other.runId -ne $Id) { Read-TdRunLog $Paths $other.runId }
}

function New-TdRunFromLog {
    <# Puts a run together from its log lines. Event helps when an older Touchdown did not write down whose run it is. Nothing when that stays unknown. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config, [object[]]$Lines = @(), $Event)
    if (-not $Lines.Count) { return }
    $known = @($Lines | Where-Object { Get-TdProp $_ 'sid' })[-1]; $sid = Get-TdProp $known 'sid'; $id = $Lines[0].runId
    if (-not $sid -and $Event -and $Event.sid -ne $script:AdminGroup -and $Lines[-1].user -eq (Get-TdUserName $Event.sid)) { $sid = $Event.sid }
    if (-not $sid) { return }
    $checks = [ordered]@{}; foreach ($i in $Config.items) { $checks[$i.id] = 'waiting' }
    $run = [pscustomobject]@{ runId = $id; sid = $sid; user = $Lines[-1].user; startedUtc = (Get-TdProp $known 'startedUtc' (Get-TdProp $Event 'startedUtc' $Lines[0].timeUtc)); firstSeenUtc = $Lines[0].timeUtc; finishedUtc = ''; result = ''; seq = 0; resetToken = (Get-TdResetToken); checks = $null; activeUtc = $Lines[-1].timeUtc }
    $set = @{}; $no = @()
    foreach ($l in $Lines) {
        $run.seq = [Math]::Max($run.seq + 1, [int](Get-TdProp $l 'seq' 0)); $at = Format-TdTime ([DateTimeOffset]$l.timeUtc).UtcDateTime
        switch ($l.action) {
            'check'    { $checks[$l.itemId] = $l.status }
            'started'  { $set.startedSeen = $true }
            'overdue'  { $set.overdueUtc = $at }
            'accepted' { $set.acceptedUtc = $at }
            'declined' { $no += Get-TdProp $l 'decidedUtc' $at }
            'done'     { if ($run.result) { $set.closedUtc = $at } }
            { $_ -in 'completed', 'failed' } { $run.result = $l.action; $run.finishedUtc = $at }
            { $_ -in 'completed', 'accepted', 'declined' } { $set.Remove('closedUtc') }          # the same rules as Step-TdRun
        }
    }
    $run.seq = [Math]::Max($run.seq, (Get-TdLastQueued $Paths $id)) + 10; $run.checks = [pscustomobject]$checks; if ($no.Count) { $set.declines = $no }
    $window = if ($known) { Get-TdProp $known 'windowRunId' } else { $Event.runId }; if ($window) { $set.windowRunId = $window }
    foreach ($k in $set.Keys) { $run | Add-Member -NotePropertyName $k -NotePropertyValue $set[$k] }
    $run
}

function Get-TdLoggedRun {
    <# The run of this event as our log has it, if it belongs to the same person. A log that is locked right now knows nothing. #>
    param($Paths, $Config, $Event)
    try { $run = New-TdRunFromLog $Paths $Config @(Read-TdRunLog $Paths $Event.runId) $Event } catch { return }
    if ($run -and $run.sid -eq $Event.sid) { $run }
}

function Restore-TdRun {
    <# Both files of a run were damaged. Puts it together again from our own audit log, so a finished setup stays finished and gets tidied up.
       When the log does not say whose run it is, it waits for an event of the person whose name is in it. True when a run is back. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config, $Event)
    $back = $false
    foreach ($mark in @(Get-ChildItem -LiteralPath $Paths.Runs -Filter *.damaged -File -ErrorAction SilentlyContinue)) {
        $id = $mark.Name -replace '\.json\.damaged$', ''
        if ([IO.File]::ReadAllText($mark.FullName) -ne (Get-TdResetToken)) { Remove-Item -LiteralPath $mark.FullName -Force -ErrorAction SilentlyContinue; continue }          # IT started it over since
        if (-not $Event -and $script:Told["lost:$id"]) { continue }          # looked before, and the log did not say whose it is
        $run = New-TdRunFromLog $Paths $Config @(Read-TdRunLog $Paths $id | Where-Object { $_.runId -eq $id }) $Event
        if (-not $run) { $script:Told["lost:$id"] = $true; continue }
        Save-TdRunFile $Paths $run; Remove-Item -LiteralPath $mark.FullName -Force -ErrorAction SilentlyContinue; $back = $true
        Write-TdAudit $Paths 'repaired' @{ runId = $id; reason = 'This run was put together again from this log.' }
    }
    $back
}

function Save-TdRunFile {
    param($Paths, $Run)
    Save-TdWithCopy (Get-TdRunFile $Paths $Run.runId) ($Run | ConvertTo-Json -Depth 5)
}

function Test-TdFollowed {
    <# True while we still look at what was open when this setup finished. New: also when nobody looked yet. #>
    param($Run, [switch]$New)
    if ($Run.result -ne 'completed' -or -not (Get-TdProp $Run 'closedUtc')) { return $false }
    $f = Get-TdProp $Run 'follow'; if ($f) { -not $f.ended } else { [bool]$New }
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
    $facts = [ordered]@{ Person = $Run.user; Computer = $d.Name; 'Serial number' = $d.Serial; Finished = "$(([DateTimeOffset]$Run.finishedUtc).LocalDateTime.ToString('f'))"; Duration = "$took min"; 'Windows build' = $d.OsBuild; 'Setup ID' = $Run.runId }
    $factRows = foreach ($k in $facts.Keys) { "<tr><td>$k</td><td>$(ConvertTo-TdHtml $facts[$k])</td></tr>" }
    $word = if ($Run.result -eq 'completed') { 'Setup finished' } else { 'Setup not finished' }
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

function Find-TdRun {
    <# The run an event belongs to, or nothing. The window picks its own number, so the event gets the number of the run it joins.
       One person has one run until IT starts them over, so a window that lost its progress goes on with the same run. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$Event)
    $file = Get-TdRunFile $Paths $Event.runId; $run = if (Test-Path -LiteralPath $file) { Read-TdRunFile $Paths $file }
    if ($run) { return $run }
    $all = @(Read-TdRun $Paths)
    if (Restore-TdRun $Paths $Config $Event) { $all = @(Read-TdRun $Paths) }
    $run = $all | Where-Object { $_.runId -eq $Event.runId } | Select-Object -First 1
    if ($run -or $Event.sid -eq $script:SetupSid) { return $run }
    $reset = Get-TdResetToken; $token = Get-TdProp $Event 'resetToken'
    $run = $all | Where-Object { (Get-TdProp $_ 'windowRunId') -eq $Event.runId -and $_.sid -eq $Event.sid } | Select-Object -First 1
    if (-not $run -and ($null -eq $token -or $token -eq $reset)) {
        $save = $false
        if ($Event.sid -ne $script:AdminGroup) { $run = @($all | Where-Object { $_.sid -eq $Event.sid -and (Get-TdProp $_ 'resetToken' '') -eq $reset } | Sort-Object { [bool]$_.result }, { $_.result -ne 'completed' }, firstSeenUtc)[0]; $save = [bool]$run }
        if (-not $run -and $null -ne $token -and -not $script:Told["nolog:$($Event.runId)"]) {
            # The note is from after the last start over, and our log knows this run: its file is lost, not removed on purpose.
            $run = Get-TdLoggedRun $Paths $Config $Event
            if ($run) { $save = $true; Write-TdAudit $Paths 'repaired' @{ runId = $run.runId; reason = 'The progress file of this run was gone. It was put together again from this log.' } }
        }
        if (-not $run -and $Event.sid -ne $script:AdminGroup) {          # when it is not certain who this is, the computer's own run waits for a person
            $run = $all | Where-Object { $_.sid -eq $script:SetupSid -and -not $_.result } | Select-Object -First 1
            if ($run) {
                $save = $true; $run.sid = $Event.sid; $run.user = Get-TdUserName $Event.sid; $run.firstSeenUtc = [DateTime]::UtcNow.ToString('o')
                foreach ($n in $script:TimeFields + 'healthLines', 'healthUtc') { $run.PSObject.Properties.Remove($n) }          # their time starts now, not when the computer was prepared
            }
        }
        if ($save) { if ($run.runId -ne $Event.runId) { $run | Add-Member -NotePropertyName windowRunId -NotePropertyValue $Event.runId -Force }; Save-TdRunFile $Paths $run }
    }
    if ($run) { $Event.runId = $run.runId }
    $run
}

$script:QuietId = 'quiet-on-purpose'          # the relay knows this name
function Step-TdRun {
    <# Works out what one event does to a run, and changes both. False when the event does not count. Touches no files, so it can be tried with any run. #>
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$Run, [Parameter(Mandatory)]$Event, [DateTime]$NowUtc = [DateTime]::UtcNow)
    $set = { param($Name, $Value) $Run | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force }
    $own = (Get-TdProp $Event 'follow') -eq $true -and $Event.type -in 'check', 'info' -and $Run.result -eq 'completed'          # from Update-TdFollowUp. A note from the window never has this
    if (-not $own -and -not (Test-TdStillCounts $Run $Event.type)) { return $false }
    if ($Event.type -in 'accepted', 'declined' -and (Get-TdProp $Run 'acceptedUtc')) { return $false }         # agreeing counts once, and settles it
    $policy = Get-TdProp $Event 'policy'; $declines = @(Get-TdDeclineTime $Run)
    if ($Event.type -eq 'declined') {
        $mark = [string](Get-TdProp $policy 'decidedUtc'); if (-not (ConvertTo-TdTime $mark)) { $mark = [string]$Event.timeUtc }
        $day = (ConvertTo-TdTime $mark); $day = if ($day) { $day.AddHours(-24) } else { $NowUtc.AddHours(-24) }
        if ($declines -contains $mark -or @($declines | Where-Object { (ConvertTo-TdTime $_) -gt $day }).Count -ge $script:MaxDeclinesPerDay) { return $false }      # the same one again, or far too many
        $declines += $mark
    }
    if ($Event.type -eq 'overdue' -and (Get-TdProp $Run 'overdueUtc')) { return $false }                         # said once
    if ($Event.type -eq 'started') { if (Get-TdProp $Run 'startedSeen') { $Event.type = 'resumed' } }     # and started once
    if ($Event.type -eq 'check' -and $Run.checks.($Event.itemId) -eq $Event.status) { return $false }      # already reported
    # What Windows says about pre-provisioning, a restart, and a part of the setup screen that failed: a few lines, and always room for them. Only our own log reader gives a key, a note from the window has none.
    $last = $Event.type -eq 'info' -and $Event.itemId -eq $script:QuietId -and (Get-TdProp $Event 'quiet')          # from Stop-TdOldRun
    $windows = $own -or $last -or ($Event.type -eq 'info' -and ($Event.itemId -like 'win:pre:*' -or ((Get-TdProp $Event 'key') -match '^(boot$|screen:)' -and $Event.detail -cmatch '^(The computer restarted at |Setup screen, [a-z ]+: FAILED\.)')))
    if ($Event.type -eq 'info' -and -not $windows -and ($Run.seq -ge $script:MaxEventsPerRun - 100 -or -not (Test-TdLogRoom $Run $Event.detail $NowUtc))) { return $false }      # a wordy log must not crowd out the checklist
    if ($Run.seq -ge $script:MaxEventsPerRun -and -not $windows -and $Event.type -notin 'completed', 'failed', 'accepted', 'declined', 'done') { return $false }

    $Run.seq = [int]$Run.seq + 1
    if ($Event.type -eq 'check') { $Run.checks | Add-Member -NotePropertyName $Event.itemId -NotePropertyValue $Event.status -Force }
    if ($Event.type -in 'completed', 'failed') { $Run.result = $Event.type; $Run.finishedUtc = $Event.timeUtc; foreach ($n in $script:TimeFields) { $Run.PSObject.Properties.Remove($n) } }      # from here on it counts how long the result has been waiting
    if ($Event.type -in 'completed', 'accepted', 'declined') { $Run.PSObject.Properties.Remove('closedUtc') }      # the window was open again, so it closes again
    if ($Event.type -eq 'accepted') { & $set acceptedUtc $Event.timeUtc }
    if ($declines.Count) { & $set declines $declines }
    # When something last moved. The Intune fix script leaves a run alone while this is recent.
    if ($Event.type -notin 'setup', 'failed' -and -not (Get-TdProp $Event 'quiet') -and -not ($Event.type -eq 'info' -and $Event.detail -match '^(Health:|Nothing has moved|(Device setup is done|All apps on the checklist are installed)\. Nobody)')) { & $set activeUtc $NowUtc.ToString('o'); $Run.PSObject.Properties.Remove('waitingUtc') }
    if ($last) { & $set waitingUtc $NowUtc.ToString('o') }
    if ($Event.type -eq 'overdue') { & $set overdueUtc $Event.timeUtc }
    if ($Event.type -eq 'started') { & $set startedSeen $true }
    if ($Event.type -eq 'done' -and $Run.result) { & $set closedUtc $Event.timeUtc }
    if ($policy) { $policy.timesDeclined = $declines.Count; $Event.detail = Get-TdAnswerNote $Event $Config $declines.Count }      # our own count, not the window's
    $true
}

function Add-TdEvent {
    <# Finds the run, numbers the event, logs it, and queues it for sending. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$Event)
    $reset = Get-TdResetToken; $token = Get-TdProp $Event 'resetToken'; $late = $false
    $run = Find-TdRun $Paths $Config $Event
    if (-not $run -and $null -ne $token -and $token -ne $reset) {
        # An answer to the policy from before IT started this person over. It still goes out, under its old run, but that run does not start again.
        $late = $true; $run = Get-TdLoggedRun $Paths $Config $Event
        if ($run) { $Event.runId = $run.runId }
        $mark = "$($Event.type) $(Get-TdProp (Get-TdProp $Event 'policy') 'decidedUtc' $Event.timeUtc)"
        if ($mark -in @(Get-TdProp (Read-TdLate $Paths)[$Event.runId] 'answers' @())) { return }          # the same answer again. The log can have lost it
    }
    if (-not $run -and -not $late -and $Event.sid -ne $script:SetupSid) {
        # One setup is one run. A few more are fine (a reset, or someone Windows can't name yet), but not an endless stream: each run can send messages.
        $day = [DateTime]::UtcNow.AddHours(-24)
        $made = @(Read-TdRun $Paths | Where-Object { $_.sid -eq $Event.sid -and (Get-TdProp $_ 'resetToken' '') -eq $reset -and ([DateTimeOffset]$_.firstSeenUtc).UtcDateTime -gt $day }).Count
        if ($made -ge $script:MaxRunsPerDay) {
            $script:Told["nolog:$($Event.runId)"] = $true          # its next notes do not have to search the log again
            if (-not $script:Told["runs:$($Event.sid)"]) { $script:Told["runs:$($Event.sid)"] = $true; Write-TdAudit $Paths 'ignored' @{ reason = "Too many new runs from one person in a day. Only $($script:MaxRunsPerDay) count."; owner = $Event.sid } }
            return
        }
    }
    if (-not $run) {
        $checks = [ordered]@{}; foreach ($i in $Config.items) { $checks[$i.id] = 'waiting' }
        $run = [pscustomobject]@{ runId = $Event.runId; sid = $Event.sid; user = $(if ($Event.sid -eq $script:SetupSid) { Get-TdEnrolledUser } else { Get-TdUserName $Event.sid }); startedUtc = $Event.startedUtc; firstSeenUtc = [DateTime]::UtcNow.ToString('o'); finishedUtc = ''; result = ''; seq = 0; resetToken = $reset; checks = [pscustomobject]$checks }
        if ($late) { $run.seq = [Math]::Max($script:MaxEventsPerRun + 100, (Get-TdLastQueued $Paths $run.runId)) }          # the log does not know it any more: surely above what the relay has seen
    }
    if ($run.sid -eq $script:AdminGroup -and $Event.sid -match '^S-1-(5-21|12-1)-') { $run.sid = $Event.sid; $run.user = Get-TdUserName $Event.sid }      # now it is certain whose run this is
    if ($run.sid -ne $Event.sid) { Write-TdAudit $Paths 'ignored' @{ reason = 'The run belongs to someone else.'; runId = $Event.runId; owner = $Event.sid }; return }
    if (-not (Step-TdRun $Config $run $Event)) { return }

    if ($Event.type -eq 'info' -and $Event.detail) { $Event.detail = Hide-TdSecret $Event.detail }          # a line from the window can have an error in Windows' own words in it
    $q = Join-Path $Paths.Queue $run.runId; $policy = Get-TdProp $Event 'policy'
    if (-not (Test-Path -LiteralPath $q)) { [void](New-Item -ItemType Directory -Path $q -Force) }
    $out = [ordered]@{ seq = $run.seq; type = $Event.type; timeUtc = $Event.timeUtc; itemId = $Event.itemId; status = $Event.status; detail = $Event.detail }
    if ($Event.type -in 'setup', 'started') { $out.about = Get-TdAboutDevice $Config $run }
    if ($policy) { $out.policy = $policy }
    $raw = Get-TdProp $Event 'raw'; if ($raw) { $out.raw = $raw }          # Windows' own fields, for the details on Live. Only our own log reader gives these: ConvertFrom-TdDrop leaves them out
    # Who and when travels with the queue, so a run that is reset or removed can still be sent.
    [IO.File]::WriteAllText("$q.info", ([pscustomobject]@{ runId = $run.runId; startedUtc = $run.startedUtc; user = $run.user; seq = $run.seq } | ConvertTo-Json -Compress))
    $wait = Join-Path $q ('{0:D8}.json' -f $run.seq)
    Save-TdSafely $wait ($out | ConvertTo-Json -Compress -Depth 4) -Quick:($Event.type -eq 'info' -and -not $Event.itemId)
    # Without the run saved, this number would be given out again. The note is still there, so it all happens again on the next try.
    try { if ($late) { Save-TdLate $Paths $run.runId $run.seq $mark } else { Save-TdRunFile $Paths $run } } catch { Remove-Item -LiteralPath $wait -Force -ErrorAction SilentlyContinue; throw }
    $line = @{ runId = $run.runId; seq = $run.seq; eventUtc = $Event.timeUtc; user = $run.user; serial = (Get-TdDeviceInfo).Serial; itemId = $Event.itemId; status = $Event.status; detail = $Event.detail }
    if ($Event.type -ne 'info') { $line.sid = $run.sid; $line.startedUtc = $run.startedUtc; $line.windowRunId = Get-TdProp $run 'windowRunId' ''; if ($policy) { $line.policy = $policy | Select-Object * -ExcludeProperty reason; $line.decidedUtc = $policy.decidedUtc; $line.collectedUtc = Get-TdProp $policy 'collectedUtc' '' } }      # enough for New-TdRunFromLog and Read-TdWaiting
    Write-TdAudit $Paths $Event.type $line ([DateTimeOffset]$Event.timeUtc).UtcDateTime
    switch ($Event.type) {
        'started'   { Write-TdEventLog 1000 "Touchdown started for $($run.user)." }
        'completed' { Write-TdEventLog 1001 "Setup finished for $($run.user). Receipt: $(Write-TdCertificate $Paths $run $Config)" }
        'overdue'   { Write-TdEventLog 1002 "Setup is taking too long for $($run.user)." 'Warning' }
        'failed'    { Write-TdEventLog 1003 "Setup not finished for $($run.user). $($Event.detail) Receipt: $(Write-TdCertificate $Paths $run $Config)" 'Warning' }
    }
}

function Add-TdLine {
    <# Queues the lines of one look at the logs. They have their numbers already, and the run with those numbers is saved. Writing the same ones again changes nothing, so this can be repeated after a power cut. Much less work than Add-TdEvent for each of them. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Run, [object[]]$Events)
    $q = Join-Path $Paths.Queue $Run.runId; [void][IO.Directory]::CreateDirectory($q)
    [IO.File]::WriteAllText("$q.info", ([pscustomobject]@{ runId = $Run.runId; startedUtc = $Run.startedUtc; user = $Run.user; seq = $Run.seq } | ConvertTo-Json -Compress))
    foreach ($e in $Events) {
        $out = [ordered]@{ seq = $e.seq; type = 'info'; timeUtc = $e.timeUtc; itemId = $e.itemId; status = ''; detail = $e.detail }; if ($e.raw) { $out.raw = $e.raw }
        Save-TdSafely (Join-Path $q ('{0:D8}.json' -f [int]$e.seq)) ($out | ConvertTo-Json -Compress -Depth 4) -Quick:($e.detail -like 'Health:*')
    }
    $n = 0; foreach ($e in $Events) { $n++; Write-TdAudit $Paths 'info' @{ runId = $Run.runId; seq = $e.seq; eventUtc = $e.timeUtc; user = $Run.user; serial = (Get-TdDeviceInfo).Serial; itemId = $e.itemId; status = ''; detail = $e.detail } ([DateTimeOffset]$e.timeUtc).UtcDateTime -Hold:($n -lt @($Events).Count -and $n % 200) }
}

function Add-TdSnapshot {
    <# The window says which steps were done when it opened or finished. What we do not have, because our own file was lost, is filled in as if it was reported now. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$Event, [string]$RunId = $Event.runId)
    $snap = Get-TdProp $Event 'snapshot'; if (-not $snap) { return }
    $run = Read-TdRun $Paths | Where-Object { $_.sid -eq $Event.sid -and $RunId -in $_.runId, (Get-TdProp $_ 'windowRunId') } | Select-Object -First 1
    $say = { param($Type, $Item, $Status) $e = [pscustomobject]@{ runId = $RunId; sid = $Event.sid; startedUtc = $Event.startedUtc; type = $Type; timeUtc = $Event.timeUtc; itemId = $Item; status = $Status; detail = '' }; $t = $Event.PSObject.Properties['resetToken']; if ($t) { $e | Add-Member -NotePropertyName resetToken -NotePropertyValue $t.Value }; Add-TdEvent $Paths $Config $e }
    foreach ($i in $snap.done) { if (-not $run -or $run.checks.$i -ne 'ok') { & $say 'check' $i 'ok' } }
    if ($snap.completed -and $Event.type -ne 'completed' -and $run -and $run.result -ne 'completed') { & $say 'completed' '' '' }
}

function Add-TdNews {
    <# A line about Touchdown itself. It goes to IT with the newest run that is still open. Without one, only in the log. Never throws. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Text, [string]$Action = 'problem')
    $Text = Limit-TdText $Text 300
    try {
        $run = @(Read-TdRun $Paths | Where-Object { -not (Test-TdRunClosed $Config $_) } | Sort-Object firstSeenUtc)[-1]
        if ($run) { Add-TdEvent $Paths $Config ([pscustomobject]@{ runId = $run.runId; sid = $run.sid; startedUtc = $run.startedUtc; type = 'info'; timeUtc = (Format-TdTime ([DateTime]::UtcNow)); itemId = ''; status = ''; detail = $Text }); return }
    } catch { }
    try { Write-TdAudit $Paths $Action @{ reason = $Text } } catch { }
}

function Read-TdCrash {
    <# Why the last sender stopped, once: its first line, and the part that never answered. The file is kept under another name. #>
    param([Parameter(Mandatory)]$Paths)
    $out = [pscustomobject]@{ Text = ''; Part = '' }; $f = "$($Paths.Logs)\sender-error.txt"
    try {
        if (-not (Test-Path -LiteralPath $f)) { return $out }
        $line = @([IO.File]::ReadAllLines($f) | ForEach-Object { ($_ -replace '^\d{4}-\d\d-\d\dT\S+\s*', '').Trim() } | Where-Object { $_ })[0]
        Move-Item -LiteralPath $f -Destination "$($Paths.Logs)\sender-error.old.txt" -Force
        $out.Text = Limit-TdText (Hide-TdSecret "$line") 200; if ($line -match '^No answer for \d+ minutes from: (.+)\.$') { $out.Part = $Matches[1] }
    } catch { }
    $out
}

function Start-TdWatch {
    <# Ends this program when one part of its work never answers, for example a question to Windows that hangs. The scheduled task starts a fresh one within 15 minutes.
       It counts its own looks and not the time, so a computer that was asleep does not count as stuck. #>
    param([Parameter(Mandatory)][hashtable]$Beat, [Parameter(Mandatory)][string]$File, [int]$Seconds = 15, [int]$Times = 40)
    $ps = [PowerShell]::Create()
    [void]$ps.AddScript({
        param($Beat, $File, $Seconds, $Times)
        $last = -1; $n = 0
        while (-not $Beat.Stop) {
            [Threading.Thread]::Sleep($Seconds * 1000)
            if ($Beat.N -ne $last) { $last = $Beat.N; $n = 0; continue }
            if (++$n -lt $Times -or $Beat.Stop) { continue }
            try { [IO.File]::WriteAllText($File, "$([DateTime]::UtcNow.ToString('o')) No answer for $([int]($Seconds * $Times / 60)) minutes from: $($Beat.At).") } catch { }
            [Diagnostics.Process]::GetCurrentProcess().Kill()
        }
    }).AddArgument($Beat).AddArgument($File).AddArgument($Seconds).AddArgument($Times)
    [void]$ps.BeginInvoke(); $ps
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
    $open = Open-TdDrop $Paths; if ($open) { $open.Dispose() }
    foreach ($f in @(Get-ChildItem -LiteralPath $Paths.Queue -Filter *.json -File -Recurse -Force -ErrorAction SilentlyContinue) + @(if ($open) { Get-ChildItem -LiteralPath $Paths.Drop -Filter *.json -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $script:NoteName -and $_.Length -le $script:MaxDropBytes } })) {
        try { if ([IO.File]::ReadAllText($f.FullName) -match '"type":\s*"(accepted|declined)"') { return $true } } catch { }          # asked every round, and a full queue is hundreds of files. Inside a text a quote has a backslash
    }
    $false
}

function Test-TdHeld { param([Parameter(Mandatory)]$Paths) [bool]@(Get-ChildItem -Path "$($Paths.Queue)\*\Held\*.json" -File -ErrorAction SilentlyContinue).Count }      # the relay refused something, and it waits for another try

function Get-TdNextStep {
    <# What to do once setup is finished. Only used when one person's setup is all there is (firstUser).
       stay    the window may be open: keep going
       rest    the policy still needs an answer: stay installed for the next sign-in, but stop when nothing is going on
       follow  everything is closed, but something was still open at the end: look now and then, see Update-TdFollowUp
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
    if (@($Finished | Where-Object { Test-TdFollowed $_ }).Count) { return 'follow' }
    if (Test-TdUnsentDecision $Paths) { return 'wait' }
    if ($Sent -and -not (Test-TdHeld $Paths)) { return 'tidy' }
    if (& $long $newest $last) { 'giveup' } else { 'wait' }
}

$script:TimeFields = 'usedSeconds', 'lookedUtc', 'backUtc', 'waitingUtc'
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

$script:ClockMark = $null             # how far the computer's clock is from our own, at the last look
function Move-TdRunClock {
    <# A clock that was far behind is set right during a setup. Those days did not pass, so the start of the setup moves along. Otherwise it would be 14 days old at once.
       Only a jump we see ourselves counts. Our own clock also runs while the computer sleeps, so a laptop that was closed for a week is no jump. #>
    param($Paths, [DateTime]$NowUtc = [DateTime]::UtcNow, [TimeSpan]$Up = $script:Clock.Elapsed)
    $mark = $NowUtc - $Up
    if ($script:ClockMark) {
        $jump = $mark - $script:ClockMark
        if ($jump.TotalDays -gt 1) {
            foreach ($r in @(Read-TdRun $Paths | Where-Object { -not $_.result })) {
                $first = ([DateTimeOffset]$r.firstSeenUtc).UtcDateTime; if ($first -gt $NowUtc - $jump) { continue }          # began after the clock was set right
                $r.firstSeenUtc = ($first + $jump).ToString('o'); Save-TdRunFile $Paths $r
                Write-TdAudit $Paths 'clock' @{ runId = $r.runId; reason = "The clock went forward by $([int]$jump.TotalDays) days. The time limit of this setup moved along." }
            }
        }
    }
    $script:ClockMark = $mark          # last: when saving fails, the next round does it
}

function Stop-TdOldRun {
    <# Gives up on runs that never finished: after giveUpHours with the computer on, or after 14 days whatever happened.
       A computer that was away longer than that still gets an hour when it is back, so nothing fails while it starts. #>
    param($Paths, $Config, [DateTime]$NowUtc = [DateTime]::UtcNow)
    foreach ($r in @(Read-TdRun $Paths)) {
        if (-not $r.result -or [double](Get-TdProp $r 'usedSeconds' 0) / 3600 -lt $Config.timing.giveUpHours -or (Test-TdFollowed $r)) { Add-TdRunTime $Paths $r $NowUtc }
        if ($r.result) { continue }
        # firstSeenUtc is ours. startedUtc came from the window, so it is not used here.
        $worn = $r.usedSeconds / 3600 -ge $Config.timing.giveUpHours
        if (-not $worn -and (($NowUtc - ([DateTimeOffset]$r.firstSeenUtc).UtcDateTime).TotalDays -lt $script:LastDay -or ($NowUtc - ([DateTimeOffset]$r.backUtc).UtcDateTime).TotalHours -lt 1)) { continue }
        # Nobody signed in yet, like a laptop waiting on a shelf. After an hour without news it stops reporting. The run stays, with all it knows about pre-provisioning, and goes on with the next news or the first person.
        if ($r.sid -eq $script:SetupSid) {
            $news = ConvertTo-TdTime (Get-TdProp $r 'activeUtc')
            if (-not (Get-TdProp $r 'waitingUtc') -and (-not $news -or [Math]::Abs(($NowUtc - $news).TotalHours) -ge 1)) {
                # One last line, so the relay knows that this silence is on purpose and does not say "No contact". Step-TdRun sets waitingUtc with it.
                Add-TdEvent $Paths $Config ([pscustomobject]@{ runId = $r.runId; sid = $r.sid; startedUtc = $r.startedUtc; type = 'info'; timeUtc = (Format-TdTime $NowUtc); itemId = $script:QuietId; status = ''; quiet = $true; detail = "Nobody has signed in for $(if ($worn) { "$($Config.timing.giveUpHours) hours with the computer on" } else { "$($script:LastDay) days" }). This computer stops reporting until somebody does." })
                Write-TdAudit $Paths 'waiting' @{ runId = $r.runId; reason = 'Nobody has signed in yet.' } }
            continue
        }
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

$script:AnswerSeconds = 100          # the first call after the relay started again took 32 seconds. Azure itself stops after 230
$script:HurrySeconds = 30            # once a line waits that cannot wait
$script:Meanwhile = $null            # what the sender goes on with while the relay thinks
function Send-TdReport {
    <# Result is ok, retry or refused. Waiting for the answer does not stop the rest: Meanwhile is called ten times a second. #>
    param([Parameter(Mandatory)][string]$RelayUrl, [Parameter(Mandatory)][string]$Json, $Certificate)
    $script:LastPost = $script:Clock.Elapsed.TotalSeconds; $script:Beat.N++; $until = $script:LastPost + $script:AnswerSeconds; $soon = $false
    $ready = {
        param($Call)
        while (-not $Call.AsyncWaitHandle.WaitOne(100)) {
            $at = $script:Clock.Elapsed.TotalSeconds; if ($at -ge $until) { $q.Abort(); throw "No answer in $([int]($at - $script:LastPost)) seconds." }
            if ($script:Meanwhile) { & $script:Meanwhile }
            if ($script:SendNow -and -not $soon) { $soon = $true; $until = [Math]::Min($until, $at + $script:HurrySeconds) }          # the computer can be off soon. The relay skips what it has already
        }
    }
    try {
        $q = [Net.HttpWebRequest]::Create($RelayUrl.TrimEnd('/') + '/events'); $q.Method = 'POST'; $q.ContentType = 'application/json; charset=utf-8'; $q.UserAgent = 'Touchdown'          # some web filters refuse a call without a name
        $q.AllowAutoRedirect = $false          # our relay never sends us on. Following would show the certificate and the report to someone else
        if ($Certificate) { [void]$q.ClientCertificates.Add($Certificate) }
        $b = [Text.Encoding]::UTF8.GetBytes($Json); $c = $q.BeginGetRequestStream($null, $null); [void](. $ready $c); $s = $q.EndGetRequestStream($c); $s.Write($b, 0, $b.Length); $s.Close()
        $c = $q.BeginGetResponse($null, $null); [void](. $ready $c); $r = $q.EndGetResponse($c)
    }
    catch { $x = $_.Exception; while ($x.InnerException -and $x -isnot [Net.WebException]) { $x = $x.InnerException }; $r = Get-TdProp $x 'Response' }
    $code = 0; if ($r) { $code = [int]$r.StatusCode; $r.Close() }
    [pscustomobject]@{ Result = $(if ($code -ge 200 -and $code -lt 300) { 'ok' } elseif ($code -eq 400) { 'refused' } else { 'retry' }); Why = $(if ($code) { "HTTP $code" } else { Limit-TdText $x.Message 200 }) }
}

$script:HeldTries = @{}               # runs with something the relay refused: how often it was tried again, and when is the next time
$script:OnlyHeld = $false             # everything is sent, except what the relay refused
$script:NoState = 'info', 'policy', 'ticked', 'unticked'      # only worth a line in the log. Everything else says how the setup is doing
function Read-TdHeldNote {
    <# What we know about the refused events of a run: when to try again, and which later news the relay has taken since. Kept in a file for the next start of the sender. #>
    param([string]$Folder)
    try { $x = Get-Content -LiteralPath (Join-Path $Folder 'Held\tries.txt') -Raw -ErrorAction Stop | ConvertFrom-Json } catch { $x = $null }
    $sent = @{}; $s = Get-TdProp $x 'sent'; if ($s) { foreach ($p in $s.PSObject.Properties) { $sent[$p.Name] = [int]$p.Value } }
    @{ Count = $(if ($x) { [int]$x.count } else { -1 }); Next = $(if ($x) { [DateTime]::new([long]$x.next, 'Utc') } else { [DateTime]::MinValue }); Sent = $sent }
}
function Save-TdHeldNote { param([string]$Folder, $Note) try { Save-TdSafely (Join-Path $Folder 'Held\tries.txt') (@{ count = $Note.Count; next = $Note.Next.Ticks; sent = $Note.Sent } | ConvertTo-Json -Compress) } catch { } }

function Get-TdNewsKind {
    <# Which news replaces which. Empty: nothing ever replaces it, like an answer to the policy. #>
    param($Event)
    switch ($Event.type) { 'check' { "check:$($Event.itemId)" } { $_ -in 'completed', 'failed' } { 'result' } { $_ -in 'setup', 'paused', 'resumed', 'overdue' } { 'phase' } 'started' { 'started' } default { '' } }
}
function Get-TdNewsOrder { param($Event) [int](Get-TdProp $Event 'was' $Event.seq) }      # its first number. It gets a new one each time it goes back in line
function Test-TdOldNews {
    <# True when the relay already took something newer that says the opposite. Sending the old one now would turn the clock back. #>
    param($Event, [hashtable]$Sent)
    $kind = Get-TdNewsKind $Event; $n = Get-TdNewsOrder $Event
    [bool]($kind -and @($kind, $(if ($kind -in 'phase', 'started') { 'result' }) | Where-Object { $_ -and [int]$Sent[$_] -gt $n }).Count)
}

function Read-TdWaiting {
    <# One waiting report. One that is damaged or can't be read is made again from our own log. When the log does not have it, a line says which number is lost. #>
    param($Paths, $Config, [string]$RunId, $File)
    try { $e = [IO.File]::ReadAllText($File.FullName) | ConvertFrom-Json; if ($e.type -and $e.timeUtc -and [int]$e.seq) { return $e } } catch { }
    $no = 0; [void][int]::TryParse($File.BaseName, [ref]$no); $why = "$($File.Name) was damaged. "
    $l = try { @(Read-TdRunLog $Paths $RunId | Where-Object { $_.runId -eq $RunId -and (Get-TdProp $_ 'seq') -eq $no })[-1] } catch { }
    if ($l) {
        $e = [ordered]@{ seq = $no; type = $l.action; timeUtc = (Get-TdProp $l 'eventUtc' $l.timeUtc); itemId = $l.itemId; status = $l.status; detail = $l.detail }
        if ($l.action -in 'setup', 'started') { $e.about = Get-TdAboutDevice $Config $l }
        $policy = Get-TdProp $l 'policy'; if ($policy) { $e.policy = $policy }
        Write-TdAudit $Paths 'repaired' @{ runId = $RunId; reason = "${why}It was made again from this log." }
    } else {
        $e = [ordered]@{ seq = $no; type = 'info'; timeUtc = (Format-TdTime $File.LastWriteTimeUtc); itemId = ''; status = ''; detail = "Report number $no of this setup was damaged on the computer and is lost." }
        Write-TdAudit $Paths 'ignored' @{ runId = $RunId; reason = "${why}This log does not have it either." }
    }
    try { Save-TdSafely $File.FullName ($e | ConvertTo-Json -Compress -Depth 4) } catch { }          # so this is done once
    [pscustomobject]$e
}

function Restore-TdHeldAnswer {
    <# Puts events the relay refused back in line, when it is time to try again: right away, then after 5 minutes, up to an hour apart.
       The relay skips numbers below the last one it has seen, so an event goes back with a new number. It was refused, so the relay does not have it yet. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Folder, $Config)
    $files = @(Get-ChildItem -LiteralPath (Join-Path $Folder.FullName 'Held') -Filter *.json -File -ErrorAction SilentlyContinue | Sort-Object Name)
    if (-not $files.Count) { return }
    $t = $script:HeldTries[$Folder.Name]; if (-not $t) { $t = Read-TdHeldNote $Folder.FullName }
    if ($t.Next -gt [DateTime]::UtcNow.AddHours(2)) { $t.Next = [DateTime]::MinValue }          # the clock was changed
    if ([DateTime]::UtcNow -lt $t.Next) { $script:HeldTries[$Folder.Name] = $t; return }
    $t.Count++; $t.Next = [DateTime]::UtcNow.AddMinutes([Math]::Min(60, 5 * [Math]::Pow(2, [Math]::Min($t.Count, 10))))
    $script:HeldTries[$Folder.Name] = $t; Save-TdHeldNote $Folder.FullName $t
    $run = Read-TdRun $Paths | Where-Object { $_.runId -eq $Folder.Name } | Select-Object -First 1
    $info = $null; try { $info = Get-Content -LiteralPath "$($Folder.FullName).info" -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json } catch { }
    $last = [Math]::Max([Math]::Max([int](Get-TdProp $run 'seq' 0), [int](Get-TdProp $info 'seq' 0)), [int](Get-TdProp (Read-TdLate $Paths)[$Folder.Name] 'seq' 0)); if (-not $last) { $last = $script:MaxEventsPerRun + 100 }       # not known any more: surely above it
    foreach ($f in @($files) + @(Get-ChildItem -LiteralPath $Folder.FullName -Filter *.json -File)) { $x = 0; if ([int]::TryParse($f.BaseName, [ref]$x) -and $x -gt $last) { $last = $x } }
    Save-TdLate $Paths $Folder.Name ($last + $files.Count)          # the log only knows their first numbers, and the run can be removed after this
    foreach ($f in $files) {
        $e = Read-TdWaiting $Paths $Config $Folder.Name $f; $order = Get-TdNewsOrder $e
        if (Test-TdOldNews $e $t.Sent) { Remove-Item -LiteralPath $f.FullName -Force; Write-TdAudit $Paths 'refused' @{ runId = $Folder.Name; reason = "An older '$($e.type)' is not sent again. The relay has newer news." }; continue }
        $e | Add-Member -NotePropertyName was -NotePropertyValue $order -Force; $e.seq = ++$last
        # The number is used up first. If we stop halfway, the event simply gets another one.
        if ($run) { $run.seq = $last; Save-TdRunFile $Paths $run }
        if ($info) { $info | Add-Member -NotePropertyName seq -NotePropertyValue $last -Force; Save-TdSafely "$($Folder.FullName).info" ($info | ConvertTo-Json -Compress) }
        Save-TdSafely $f.FullName ($e | ConvertTo-Json -Compress -Depth 4)
        Move-Item -LiteralPath $f.FullName -Destination (Join-Path $Folder.FullName ('{0:D8}.json' -f $last)) -Force -ErrorAction Stop
    }
}

function Send-TdQueue {
    <# Sends everything waiting, oldest first. Returns $true if nothing is left. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config, $Certificate, [switch]$Now)
    $script:OnlyHeld = $false; $left = $false; $more = $false; $hurry = [bool]$Now
    Restore-TdPending $Paths; $waits = $false
    # Within one run the order never changes, because the relay only takes higher numbers. Something urgent can only go before what is left of other runs.
    :runs foreach ($dir in @(Get-ChildItem -LiteralPath $Paths.Queue -Directory -ErrorAction SilentlyContinue | Sort-Object CreationTimeUtc -Descending:$hurry)) {
        if ($script:PendingRun -in '?', $dir.Name -and -not $script:PendingLate) { $waits = $true; continue }
        $held = Join-Path $dir.FullName 'Held'; Restore-TdHeldAnswer $Paths $dir $Config; $no = 0
        $run = Read-TdRun $Paths | Where-Object { $_.runId -eq $dir.Name } | Select-Object -First 1; $take = $fit = 25
        # The run was reset or removed before this was sent. Send it anyway.
        if (-not $run) { try { $run = Get-Content -LiteralPath "$($dir.FullName).info" -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json } catch { } }
        while ($true) {
            if ($script:PendingRun -in '?', $dir.Name -and -not $script:PendingLate) { $waits = $true; continue runs }          # a look while the relay was thinking broke off. Its lines go first
            $files = @(Get-ChildItem -LiteralPath $dir.FullName -Filter *.json -File | Sort-Object Name | Select-Object -First ([Math]::Min($take, $fit)))
            if (-not $files.Count) { break }
            $events = @(foreach ($f in $files) { Read-TdWaiting $Paths $Config $dir.Name $f })
            if (-not $run) { $run = [pscustomobject]@{ runId = $dir.Name; startedUtc = $events[0].timeUtc; user = '' } }        # queued by an older version
            $body = New-TdReportBody $Config $run $events
            if ($body.Length -gt $script:MaxReport -and $files.Count -gt 1) { $fit = [Math]::Max(1, $files.Count - [Math]::Max(1, [Math]::Floor($files.Count * (1 - $script:MaxReport / $body.Length)))); continue }          # too much for one report: as many as fit now, the rest after it
            # A big first look is many reports. Half a second between them, unless the setup screens just said something.
            if ($more -and -not $hurry) { for ($n = 0; $n -lt 5 -and -not $hurry; $n++) { Start-Sleep -Milliseconds 100; $hurry = [bool](Test-TdEventTold -Shell) } }
            $more = $files.Count -eq 25 -or $fit -lt 25; $fit = 25; $r = Send-TdReport -RelayUrl $Config.relayUrl -Json $body -Certificate $Certificate
            if ($r.Result -eq 'retry') { $script:LastSendError = $r.Why; return $false }
            if ($r.Result -eq 'refused' -and $files.Count -gt 1) { $take = 1; continue }         # one bad line must not take the others with it
            if ($r.Result -eq 'refused' -and $events[0].type -notin $script:NoState) {
                # Never thrown away, and nothing else waits for it.
                if (-not (Test-Path -LiteralPath $held)) { [void](New-Item -ItemType Directory -Path $held -Force) }
                $what = if ($events[0].type -in 'accepted', 'declined') { 'a policy answer' } else { "'$($events[0].type)'" }
                if (-not $script:Told["held:$($run.runId):$what"]) { $script:Told["held:$($run.runId):$what"] = $true; Write-TdAudit $Paths 'answer-held' @{ runId = $run.runId; reason = "The relay did not take $what. It is kept and tried again." } }
                Move-Item -LiteralPath $files[0].FullName -Destination $held -Force -ErrorAction Stop
            }
            elseif ($r.Result -eq 'refused' -and (Send-TdReport -RelayUrl $Config.relayUrl -Json (New-TdReportBody $Config $run) -Certificate $Certificate).Result -ne 'ok') {
                # It does not even take a report without lines, so nothing is wrong with this line. Nothing is deleted: wait like for any other trouble.
                $script:LastSendError = "$($r.Why) for everything"; return $false
            }
            elseif ($r.Result -eq 'refused') { Write-TdAudit $Paths 'refused' @{ runId = $run.runId; reason = 'The relay could not read these events.'; events = $files.Count }; $files | Remove-Item -Force }
            else {
                if (Test-Path -LiteralPath $held) {
                    # What the relay took while older news waits, so that the older news does not undo it later.
                    $t = $script:HeldTries[$dir.Name]; if (-not $t) { $t = Read-TdHeldNote $dir.FullName }; $new = $false
                    foreach ($e in $events) { $kind = Get-TdNewsKind $e; $n = Get-TdNewsOrder $e; if ($kind -and $n -gt [int]$t.Sent[$kind]) { $t.Sent[$kind] = $n; $new = $true } }
                    if ($new) { if ($script:HeldTries[$dir.Name]) { $script:HeldTries[$dir.Name] = $t }; Save-TdHeldNote $dir.FullName $t }
                }
                Write-TdAudit $Paths 'sent' @{ runId = $run.runId; events = $files.Count }; $files | Remove-Item -Force
            }
            # Refused again and again: wait like for any other trouble.
            if ($r.Result -eq 'ok') { $no = 0 } elseif (++$no -ge 10) { $script:LastSendError = "$($r.Why), many times in a row"; return $false }
        }
        if (@(Get-ChildItem -LiteralPath $held -Filter *.json -File -ErrorAction SilentlyContinue).Count) { $left = $true; continue }
        $script:HeldTries.Remove($dir.Name)
        Remove-Item -LiteralPath $dir.FullName, "$($dir.FullName).info" -Recurse -Force -ErrorAction SilentlyContinue
    }
    if ($waits) { $script:LastSendError = 'Lines of the log wait for their place in the queue.'; return $false }
    if ($left) { $script:OnlyHeld = $true; $script:LastSendError = 'Something the relay refused is kept and tried again.' }
    -not $left
}

function Test-TdReach {
    <# Does the relay's address take a connection? Nothing is sent. Takes 1.5 seconds at most, also when looking up the name hangs. #>
    param([string]$Url)
    $c = New-Object Net.Sockets.TcpClient
    try { $u = [Uri]$Url; $a = $c.BeginConnect($u.Host, $u.Port, $null, $null); $a.AsyncWaitHandle.WaitOne(1500) -and $c.Connected } catch { $false } finally { $c.Close() }
}

function Test-TdNetBack {
    <# True once, when the network works again after it was cut. Asked while the sender waits after a failed report, and looks every 15 to 20 seconds at most.
       An answer from the relay, even a no, means the network is fine: then the normal wait counts. The same when the address was never out of reach. #>
    param([string]$Url, [double]$Now)
    if (-not $script:LastSendError -or $script:LastSendError -match '^HTTP \d') { $script:NetCut = $false; return $false }
    if ($Now -lt $script:NextReach) { return $false }
    $script:NextReach = $Now + 15 + (Get-Random -Maximum 5.0)
    $was = $script:NetCut; $script:NetCut = -not (Test-TdReach $Url)
    $was -and -not $script:NetCut
}

function Send-TdHeartbeat {
    <# Tells the live view we are still here, also while a finished setup waits for the policy. Not logged. #>
    param($Paths, $Config, $Certificate)
    foreach ($r in @(Read-TdRun $Paths | Where-Object { $_.seq -gt 0 -and -not (Get-TdProp $_ 'waitingUtc') -and -not (Test-TdRunClosed $Config $_) })) {
        [void](Send-TdReport -RelayUrl $Config.relayUrl -Json (New-TdReportBody $Config $r) -Certificate $Certificate)
    }
}
