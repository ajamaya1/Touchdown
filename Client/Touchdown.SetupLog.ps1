<#
  Touchdown.SetupLog.ps1
  The detailed log. Turns what Windows and Intune write down during setup into plain sentences.
  Only reads. Script output is never sent, because it can hold secrets.
  Where it looks: Intune's own logs (IntuneManagementExtension.log, AppWorkload.log), the setup screen's
  status in the registry, and the Windows event logs (Hello, updates, restarts, what Windows says about pre-provisioning, and every warning
  and error about Autopilot, device management, Microsoft Entra ID and device registration).
  Left out on purpose because they are private: location, internet address, Wi-Fi and VPN names, names of local accounts,
  and every value in an install command.
  Windows PowerShell 5.1. Keep this file plain ASCII.
#>

$script:MaxLogRead   = 8MB
$script:GuidPattern  = '[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}'
$script:DesktopNews  = @()
$script:FactTime     = @{}      # when something really happened, for the facts that know
$script:FactExact    = @{}      # the ones of those whose time is believed however long ago it is, like Reseal a week before the next start
$script:NextComputerLook = -1    # seconds on $script:Clock. -1: not looked yet
$script:Pace         = @{}      # how far each download was, to work out its speed
$script:HealthSlot   = ''
$script:HealthLast   = $null
$script:BootKnown    = $false   # looked at the start time of the computer since this program started
$script:Running      = @{}      # programs Intune started that are still going
$script:ImeLogFolder = 'C:\ProgramData\Microsoft\IntuneManagementExtension\Logs'
$script:ImeLogs      = 'IntuneManagementExtension.log', 'AppWorkload.log', 'HealthScripts.log'
$script:ImeWords     = 'Get policies = |Win32App|WinGet|StatusService|Agent version|Decryption|^\[HS\]|Policies\\Scripts|fail\w*\b[^\r\n]{0,80}\btoken\b|DO TEL|^Powershell execution is done'      # a message without any of these says nothing we use
$script:ImeRead      = ''      # the files and the places in them after the last look that read everything
$script:ImeStamp     = ''      # what those files looked like when they were last read
$script:EventIds     = [ordered]@{      # the event logs we read, and the numbers that matter in each
    'System' = 1, 19, 20, 21, 41, 42, 43, 107, 506, 507, 1074; 'Application' = 1033, 1034; 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin' = 72, 75, 404
    'Microsoft-Windows-User Device Registration/Admin' = 300, 306, 358; 'Microsoft-Windows-ModernDeployment-Diagnostics-Provider/Autopilot' = @(170)
    'Microsoft-Windows-HelloForBusiness/Operational' = 3055, 5812, 7055, 8055; 'Microsoft-Windows-Shell-Core/Operational' = 62404, 62406, 62407
    'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Enrollment' = 72, 75; 'Microsoft-Windows-LAPS/Operational' = 10005, 10013, 10017, 10018, 10019, 10025, 10026, 10028, 10029
}
# The logs of which every warning, error and critical event counts, whatever its number. Id: short name in said.json. Must: every Windows 11 has this log, so say so when it cannot be read.
# The others exist only on some versions: newer ones write about enrolling, syncing and the setup screen in logs of their own instead of in Admin.
$script:ErrorLogs    = [ordered]@{
    'Microsoft-Windows-ModernDeployment-Diagnostics-Provider/Autopilot' = @{ Id = 'AP'; Area = 'Autopilot'; Must = $true }; 'Microsoft-Windows-ModernDeployment-Diagnostics-Provider/ManagementService' = @{ Id = 'MS'; Area = 'Autopilot' }
    'Microsoft-Windows-ModernDeployment-Diagnostics-Provider/Diagnostics' = @{ Id = 'DG'; Area = 'Autopilot' }; 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin' = @{ Id = 'MDM'; Area = 'Device management'; Must = $true }
    'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Enrollment' = @{ Id = 'ENR'; Area = 'Device management' }; 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Sync' = @{ Id = 'SYN'; Area = 'Device management' }
    'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Operational' = @{ Id = 'OP'; Area = 'Device management' }
    'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Autopilot' = @{ Id = 'ESP'; Area = 'Device management' }; 'Microsoft-Windows-AAD/Operational' = @{ Id = 'AAD'; Area = 'Microsoft Entra sign-in'; Must = $true }
    'Microsoft-Windows-User Device Registration/Admin' = @{ Id = 'REG'; Area = 'Device registration'; Must = $true }
}
foreach ($l in $script:ErrorLogs.Keys) { if (-not $script:EventIds.Contains($l)) { $script:EventIds[$l] = @() } }
$script:TroubleNames = @{      # the ones we have plain words for. All others are said in Windows' own words
    AP115 = 'Autopilot: no device management was found for this company'; AP165 = 'Autopilot: waiting for the internet'; AP172 = 'Autopilot: the profile could NOT be saved'; AP180 = 'Autopilot: the device enrollment phase FAILED'; AP185 = 'Autopilot: could NOT get its settings'
    AP826 = 'Autopilot: Windows did not get a device link address'; AP831 = 'Autopilot: the download of the device link failed'; AP834 = 'Autopilot: looking up where to get the device link failed'
    REG301 = 'Windows Hello: registration FAILED'; REG304 = 'Joining Microsoft Entra ID FAILED'; REG305 = 'Signing in to Microsoft Entra ID for the computer FAILED'; REG360 = 'Windows Hello: setup does not start at this sign-in'; REG362 = 'Windows Hello: setup is blocked for now'
    MDM71 = 'Enrolling in device management FAILED'; ENR71 = 'Enrolling in device management FAILED'; MDM76 = 'Enrolling in device management by itself FAILED'; ENR76 = 'Enrolling in device management by itself FAILED'
}
# Windows writes these during a pre-provisioning that ends with the green screen too (seen on a real laptop). The line says so, because alone they are no sign of trouble.
# Each one is the log and the event, the code, and the words that decide it. The number alone never counts, and neither does an event with one more code than these.
$script:NormalTrouble = @(
    @('AP801', '0x800700CB', ''), @('AP817', '0x8103C00D', ''), @('AP826', 'PreassociationNotFound', ''), @('MS1005', '0x8007029C', ''), @('MS1005', '0x8103C001', ''), @('AP100', '', 'policy \[\w+\] not found')
    @('MDM454', '0x86000002', 'CSP Name: \((NodeCache|EnrollmentStatusTracking)\)'), @('MDM454', '0x82AA0002', 'CSP Name: \(DMClient\)')
    # Policy and Defender hold all the settings that matter, so only these addresses, to the last letter.
    @('MDM454', '0x82AA0002', 'CSP URI: \(\./(Device/)?Vendor/MSFT/(Policy/Config/System/AllowOOBEUpdates|WindowsAdvancedThreatProtection/Configuration/AadDeviceId)/?\)'), @('MDM454', '0x86000009', 'CSP URI: \(\./(Device/)?Vendor/MSFT/Policy/ConfigOperations/ADMXInstall/?\)')
    @('ENR4022', '0x80070002', 'MMP-C'), @('OP93', '0x80070002', 'AADJ joined info'), @('OP2545', '0x80070002', 'Declared Configuration'), @('OP2545', '0x80004005', 'Declared Configuration'), @('REG204', '0x801C03F2', '')
    @('AAD1097', '0x8AA500DB', 'success'), @('AAD1097', '0x8AA500E6', 'success'), @('AAD1097', '0x8AA50131', 'succeeded'), @('AAD1097', '0x4AA500F0', 'success'), @('AAD1097', '0x8AA100DA', 'complete'), @('AAD1097', '0x4AA50081', 'application specific account')
    @('SYN212', '0xCAA10001', '', 'nobody'), @('SYN224', '0xCAA10001', '', 'nobody')          # only while nobody has signed in
    @('MDM2900', '', 'BitLocker CSP', 'open'), @('MDM2905', '', 'BitLocker CSP', 'open'), @('MDM2906', '', 'BitLocker CSP', 'open'), @('MDM2914', '', 'BitLocker CSP', 'open')          # only until the disk is protected
)
$script:LookBack     = 240      # minutes before Touchdown arrived that still belong to this setup
$script:FactQuiet    = @{}      # facts that are no sign that the setup moves, like an error that repeats itself or how much memory there is
$script:FactSource   = @{}      # where a fact came from, for the facts that know it exactly
$script:FactRaw      = @{}      # the event behind a fact in Windows' own fields, for the details on Live
$script:AdapterSaid  = ''       # the network adapters and the power as they were last said, so a changing Wi-Fi speed or battery is no news
$script:PowerSaid    = ''
$script:EventLogs    = @($script:EventIds.Keys)
$script:EventMark    = @{}      # how far each event log was when it was last searched
$script:EventLost    = @{}      # logs in which Windows wrote over events before we read them, and the oldest number that is left
$script:EventFrom    = ''
$script:NextAllEvents = 0
$script:EventWatch   = @{}      # Windows tells us about new events through these, one for each log
$script:ScreenSince  = @{}      # when the registry first said that a part of the setup screen is over. See Update-TdSetupLog
$script:EventTold    = @{}      # the logs it told us about, until they are searched
$script:Said         = $null    # what was said so far, so the file is not read again for every look
$script:OwnList      = "Touchdown's own checklist, not Windows"      # the source of a line that only our checklist knows
$script:PersonWords  = $null    # see Get-TdPersonWord
$script:WinKnown     = @{}      # what Read-TdNewEvent and the two that use it found before, so an old event is read and cleaned only once
$script:PersonNext   = 0
$script:LineKnown    = @{}      # the events that are in words already, see Get-TdTroubleFact
$script:LapsSaid     = $null    # see Test-TdLapsWait
$script:PendingRun   = '?'      # the run with lines that maybe are not queued yet. ?: not looked since this program started. See Restore-TdPending
$script:PendingSince = $null
$script:PendingLate  = $false
$script:LastNews     = 0        # when something other than a health line was last found

# What Windows' setup screens write in their own log about pre-provisioning (events 62406 and 62407). Each has a name, and 62407 also a value.
$script:ShellLog     = 'Microsoft-Windows-Shell-Core/Operational'
$script:ShellIds     = 62406, 62407
$script:MaxShellRead = 5000     # the log holds about 2300 events, so this is all of it
$script:ShellNames   = [ordered]@{      # what a name means. Only these whole names count: others that end in _Failed are written in every good pre-provisioning too
    '^CommercialOOBE_WhiteGlove_TechnicianFlow_Started$'      = 'started'
    '^CommercialOOBE_ESPProgress_Category_Started$'           = 'part'
    '^CommercialOOBE_ESPProgress_Category_Success$'           = 'partdone'
    '^(CommercialOOBE_ESPProgress_WhiteGlove_Success|Autopilot white glove success|CommercialOOBE_WhiteGlove_TechnicianFlow_Succeeded)$' = 'done'
    '^AutopilotWhiteGlove: QR code result$'                   = 'result'
    '^White glove reseal started$'                            = 'resealed'
    '^CommercialOOBE_ESPProgress_Category_Failed$'            = 'partfailed'
    '^CommercialOOBE_ESPProgress_WhiteGlove_Failed$'          = 'failed'
    '^Autopilot white glove error$'                           = 'error'
    # Why it failed. Windows writes these up to 8 seconds before the red screen.
    '^CommercialOOBE_BootstrapStatusCategory_SubcategoryProcessing_Failed$' = 'whystep'
    '^BootstrapStatus: Monitoring [a-z ]+ from management server failed\. Expected \d+ items provisioned, but got only \d+\.$' = 'whycount'
    '^CommercialOOBE_ESPDevicePreparation_DeviceEnrollment_Failed$' = 'whycode'          # enrolling stopped, with the error code. Right before the step that failed
    # Not seen in a log yet. These names are in the setup pages of Windows 11 itself (C:\Windows\SystemApps, CloudExperienceHost).
    '^CommercialOOBE_WhiteGlove_TechnicianFlow_FailedDueTo\w+$' = 'failed'
    '^CommercialOOBE_(ESPDevicePreparation_DeviceEnrollment_WhiteGlove\w+Error|ESPDeviceSetup_\w+Installation_Failed)$' = 'whycode'
    '^CommercialOOBE_ESPDevicePreparation_PolicyProvidersInstallation_(Failed|TimedOut)$' = 'whycode'
}
$script:ShellCodes   = [ordered]@{ 'DeviceEnrollment_' = 'MdmEnrollment'; 'PolicyProviders' = 'EspProviderInstallation'; '_Policies' = 'SecurityPolicies'; 'NetworkProfiles' = 'NetworkConnections'; 'Applications' = 'Apps'; 'Certificates' = 'Certificates' }      # which step such a code is about
$script:ShellSteps   = @{ Apps = 'the apps'; Certificates = 'the certificates'; NetworkConnections = 'the network profiles'; SecurityPolicies = 'the security policies'
    TpmAttestation = 'the check of the security chip'; Aadj = 'joining Microsoft Entra ID'; MdmEnrollment = 'enrolling in Intune'; EspProviderInstallation = 'preparing device management' }
$script:ShellHold    = 0        # when to look again for a red screen of which Windows has not said everything yet, on $script:Clock. 0: nothing to wait for
$script:ShellDue     = @{ For = ''; At = 0 }      # which one that is, and when its line goes out anyway
$script:ScreenParts  = @{ DevicePreparationCategory = 'preparing the computer'; DeviceSetupCategory = 'device setup'; AccountSetupCategory = 'account setup' }

# ---------------------------------------------------------------- Intune's log files
function Get-TdOldLog {
    <# What Intune put aside of this log since setup began, oldest first, two at most. Only for the first looks: after that we were there ourselves. #>
    param([Parameter(Mandatory)][string]$File)
    $base = [IO.Path]::GetFileNameWithoutExtension($File); $from = [DateTime]::UtcNow.AddMinutes(-$script:LookBack)
    Get-ChildItem -Path (Join-Path (Split-Path $File) "$base-*.log") -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTimeUtc -ge $from } | Sort-Object LastWriteTimeUtc | Select-Object -Last 2
}

function Read-TdPart {
    <# A log file from this place on, up to the last whole line. #>
    param([string]$Path, [long]$Start)
    $s = New-Object IO.FileStream $Path, 'Open', 'Read', 'ReadWrite, Delete'
    try {
        if ($s.Length - $Start -gt $script:MaxLogRead) { $Start = $s.Length - $script:MaxLogRead }
        [void]$s.Seek($Start, 'Begin'); $b = New-Object byte[] ([int]($s.Length - $Start)); $n = 0
        while ($n -lt $b.Length) { $got = $s.Read($b, $n, $b.Length - $n); if (-not $got) { break }; $n += $got }
        $end = if ($n) { [Array]::LastIndexOf($b, [byte]10, $n - 1) } else { -1 }
        [pscustomobject]@{ Text = $(if ($end -ge 0) { [Text.Encoding]::UTF8.GetString($b, 0, $end + 1) } else { '' }); Next = $Start + $end + 1 }
    } finally { $s.Dispose() }
}

function Select-TdImeText {
    <# Only the messages we have words for, and the last one, which tells the time zone. Done on the text, because making an object of each of 20,000 messages takes long and much memory. #>
    param([string]$Text)
    $all = $Text.Split([string[]]@('<![LOG['), 'RemoveEmptyEntries'); if ($all.Count -lt 2) { return $Text }
    $mark = '<![LOG['; $mark + ((@($all[0..($all.Count - 2)] -match $script:ImeWords) + $all[-1]) -join $mark)
}

function Read-TdNewText {
    <# What was added to a log file since last time. Seen remembers how far we got. Half-written lines wait for the next look. #>
    param([Parameter(Mandatory)][string]$File, [Parameter(Mandatory)][hashtable]$Seen)
    if (-not (Test-Path -LiteralPath $File)) { return '' }
    $key = "pos:$([IO.Path]::GetFileName($File))"; $from = [long]$Seen[$key]; $text = ''
    if ((Get-Item -LiteralPath $File).Length -lt $from) {
        # Intune started a new file. Finish the old one first.
        $base = [IO.Path]::GetFileNameWithoutExtension($File)
        $old = Get-ChildItem -Path (Join-Path (Split-Path $File) "$base-*.log") -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc | Select-Object -Last 1
        if ($old -and $old.Length -ge $from) { $text = (Read-TdPart $old.FullName $from).Text }
        $from = 0
    }
    $r = Read-TdPart $File $from; $Seen[$key] = $r.Next
    $text + $r.Text
}

function Get-TdImeStamp {
    <# Changes when one of Intune's logs gets longer or starts again. Costs next to nothing, so it can be asked twice a second. #>
    param([string]$Folder = $script:ImeLogFolder)
    @(foreach ($f in $script:ImeLogs) { $i = New-Object IO.FileInfo (Join-Path $Folder $f); if ($i.Exists) { "$($i.Length) $($i.CreationTimeUtc.Ticks)" } else { '-' } }) -join '|'
}

function ConvertFrom-TdImeText {
    <# Splits Intune's log format into messages with a time.
       The log does not say which time zone it uses, and Windows can change zones during setup. WrittenUtc, when the file was
       last written, is the true time of the last message, so the difference between the two is the time zone.
       NotBeforeUtc is a time all of these messages came after. It shows which ones were written before Windows changed zones. #>
    param([string]$Text, [DateTime]$WrittenUtc = [DateTime]::MinValue, [DateTime]$NotBeforeUtc = [DateTime]::MinValue)
    $all = @(
    foreach ($m in [regex]::Matches($Text, '(?s)<!\[LOG\[(.*?)\]LOG\]!><time="(\d{1,2}:\d{2}:\d{2})[^"]*" date="(\d{1,2}-\d{1,2}-\d{4})"')) {
        $t = [DateTime]::MinValue
        $ok = [DateTime]::TryParseExact("$($m.Groups[3].Value) $($m.Groups[2].Value)", 'M-d-yyyy H:mm:ss', [Globalization.CultureInfo]::InvariantCulture, 'AssumeUniversal, AdjustToUniversal', [ref]$t)
        [pscustomobject]@{ Message = $m.Groups[1].Value; TimeUtc = $(if ($ok) { $t } else { [DateTime]::MinValue }) }
    })
    if (-not $all.Count) { return }
    $last = $all[-1].TimeUtc
    if ($WrittenUtc -gt [DateTime]::MinValue -and $last -gt [DateTime]::MinValue) {
        $zone = [Math]::Round(($WrittenUtc - $last).TotalMinutes / 15) * 15
        foreach ($m in $all) { if ($m.TimeUtc -gt [DateTime]::MinValue) { $m.TimeUtc = $m.TimeUtc.AddMinutes($zone) } }
    }
    # The order in the file is the real order. A line that seems later than the one after it was written in another time zone.
    # So go back from the end, and move it and everything before it.
    $next = [DateTime]::MaxValue; $move = 0
    for ($i = $all.Count - 1; $i -ge 0; $i--) {
        $m = $all[$i]
        if ($m.TimeUtc -eq [DateTime]::MinValue) { if ($next -lt [DateTime]::MaxValue) { $m.TimeUtc = $next }; continue }
        $t = $m.TimeUtc.AddMinutes(-$move)
        if ($t -gt $next) { $back = [Math]::Round(($t - $next).TotalMinutes / 15) * 15; $move += $back; $t = $t.AddMinutes(-$back); if ($t -gt $next) { $t = $next } }
        $m.TimeUtc = $t; $next = $t
    }
    for ($i = 1; $i -lt $all.Count; $i++) { if ($all[$i].TimeUtc -lt $all[$i - 1].TimeUtc) { $all[$i].TimeUtc = $all[$i - 1].TimeUtc } }      # lines without a time at the end
    # Too early to be true: Windows changed zones after those lines, and the biggest jump in time is where. Move everything before it.
    for ($try = 0; $try -lt 3 -and $NotBeforeUtc -le $WrittenUtc -and $all[0].TimeUtc -gt [DateTime]::MinValue -and $all[0].TimeUtc.AddMinutes(10) -lt $NotBeforeUtc; $try++) {
        $at = 0; $gap = 0
        for ($i = 1; $i -lt $all.Count; $i++) { $g = ($all[$i].TimeUtc - $all[$i - 1].TimeUtc).TotalMinutes; if ($g -gt $gap) { $gap = $g; $at = $i } }
        $zone = [Math]::Round($gap / 15) * 15; if ($zone -lt 30) { break }
        for ($i = 0; $i -lt $at; $i++) { $t = $all[$i].TimeUtc.AddMinutes($zone); $all[$i].TimeUtc = $(if ($t -gt $all[$at].TimeUtc) { $all[$at].TimeUtc } else { $t }) }
    }
    $all
}

function Get-TdIntuneName {
    <# Our own list of names first, then what Intune's log calls it, then the start of its ID. #>
    param($Config, [hashtable]$Seen, [string]$Id, [string]$Kind = 'App')
    $g = $Id.ToLower(); $names = Get-TdProp $Config 'intuneNames'
    $n = if ($names) { Get-TdProp $names $g }
    if ($n) { $n } elseif ($Seen["name:$g"]) { $Seen["name:$g"] } else { "$Kind $($g.Substring(0, 8))" }
}

# Names that hold a secret, and the other shapes a secret has. Each shape: the pattern, and what comes in its place. Made once, because every line goes through them.
$script:SecretName = 'passw|passphrase|passcode|pwd|secret|token|api[_ -]?key|private[_ -]?key|credential|psk|kennwort|wachtwoord|contrase|senha'
$script:SecretHint = [regex]"(?i)pass|(?:pw|rp|ipk|pin|otp)\b|key|auth|bearer|basic|eyJ|private|net.*user|-p|-\w{5,6}-|$($script:SecretName)"          # a line without any of these is done quickly
$script:SecretShapes = @(
    @('(?is)-----BEGIN [\w ]*(?:PRIVATE|SECRET).*?(?:-----END[^-]*-----|\z)', '***'),
    @('(?<![\w-])eyJ[\w-]{5,}(?:\.[\w*-]*)*', '***'),          # a sign-in token
    @('(?i)\b(authorization[\\"'']*\s*[:=])[^\r\n]+', '$1***'),
    @('(?i)\b((?:bearer|basic)\s+)(?=\S*[\d=]|\S{20})[\w.~+/=-]{6,}', '$1***'),
    @("(?is)((?:[\w-]*(?:$($script:SecretName)|key)[\w-]*|(?<![\w-])(?:pw|pin|otp))(\\*)([""'])\s*:\s*)(?:\2\3(?:(?!(?<!\\)\2\3).)*(?:\2\3|\z)|[^\s,}\]""'\\]+)", '$1***'),          # {"password":"x"}, also as {\"password\":\"x\"}
    @("(?is)\b((?:key|name|id)\s*=\s*([""'])[^""']*(?:$($script:SecretName)|key)[^""']*\2\s+value\s*=\s*)([""']).*?(?:\3|\z)", '$1***'),          # <add key="ApiKey" value="x"/>
    @("(?is)(?<![/\w:.-])([\w:.-]*(?:$($script:SecretName)|key)[\w:.-]*(?:\s[^<>]*[""'])?(?:>|&gt;))(?!\s*(?:<|&lt;)/)(?:(?!(?:<|&lt;)/).)*", '$1***'),          # <Password>x</Password>
    @('(?i)\b((?:pass(?:word|code|phrase|wort)|kennwort|wachtwoord|pwd)\s+(?:(?:(?:is|was|ist)\s+)?(?:set\s+to|now|is|was|ist)\s*:?\s+(?!(?:an?|the|not?|set|in|on|to|go|now|only|still|too|being|changed|saved|stored|wrong|(?:in)?correct|(?:in)?valid|expired|required|missing|empty|ready|never|reset|rejected|refused)\b)|(?=["''])))(?:"[^"]*"?|''[^'']*''?|\S+)', '$1***'),
    @("(?i)(?<![\w-])((?:[\w-]*(?:$($script:SecretName))\w*|pass|(?:product|licen[cs]e|activation|recovery) key)\s+(?:is\s+|was\s+)?)(?!0x|[{(]|v?\d+(?:\.\d+)*[.,)]?(?:\s|$))(?=\S*\d)(?=\S*[a-z])[^\s""']{4,}", '$1***'),          # a word with letters and numbers right after it
    @('(?i)\b(passphrase\s*[=:]\s*)(?!["''*])[^,;\r\n]+', '$1***'),
    @('(?i)(\bnet1?(?:\.exe)?["'']?\s+user\s+)(?!/)(?:"[^"]*"|\S+)\s+(?!/)(?:"[^"]*"?|\S+)', '$1***'),
    @('(?i)(?<!\S)(-p)(?!ath|ort|ro|ackage|olicy|atch|rint|lat|refix|aram)(?=\S*\d)(?=\S*[a-z])[^\s:=]{4,}', '$1***'),          # -pSecret1
    @('(?i)(?<![\w-])(?:[A-Z0-9]{5}(?:-[A-Z0-9]{5}){4}|\d{6}(?:-\d{6}){3,7})(?![\w-])', '***')) | ForEach-Object { , @([regex]$_[0], $_[1]) }          # a product key, a recovery key of BitLocker

$script:LongWord = [regex]'[\w.-]{200,}|["\\]{40,}'          # no word is this long, so it is a key or a file. It goes first, because the other rules take seconds for it
function Hide-TdSecret {
    <# A sentence without passwords, keys and tokens. For any line we send. Install commands get ConvertTo-TdSafeCommand first. #>
    param([string]$Text)
    $Text = $script:LongWord.Replace($Text, '***')
    if ($script:SecretHint.IsMatch($Text)) { foreach ($s in $script:SecretShapes) { $Text = $s[0].Replace($Text, $s[1]) } }
    $value = '(?:"[^"]*(?:"|$)|''[^'']*(?:''|$)|[^\s"''])+'
    $loose = 'pass(?!ive)|pwd|secret|token|key|credential|sas|sig|auth|licen[cs]e|serial|activation'      # anywhere in a name
    $whole = '(?:[\w-]*pw|(?:[\w-]*[_-])?(?:pin|psk|otp|cid|rp|ipk|customer_?id))\d*'                                                      # too short for that: only as a word of its own
    $t = [regex]::Replace($Text, '(?i)(\bnet(?:\.exe)?\s+use\s+)(?=\S*[:\\*]).*', '$1***')
    $t = [regex]::Replace($t, "(?i)((?:[\w-]*(?:$loose)[\w-]*|(?<![\w-])$whole)[`"']?(?:\s*=\s*|\s*:(?![\s\\]|//)))$value", '$1***')          # NAME=x and name:x
    $t = [regex]::Replace($t, "(?i)([\w-]*(?:$($script:SecretName))[\w-]*[`"']?\s*:\s+)$value", '$1***')        # Password: x
    $t = [regex]::Replace($t, "(?i)(?<!\S)([`"']?[-/]{1,2}(?:[\w-]*(?:$loose)[\w-]*|$whole|p(?!\s+\S+\.msp\b))[`"']?\s+)$value", '$1***')      # -Password x and -p x
    $t = [regex]::Replace($t, '(?i)(://)[^/\s@]+@', '$1***@')
    # Long random text is probably a key. IDs and setting addresses are long too, but not random.
    [regex]::Replace($t, '(?<![\\\w+/=-])(?>[\w+/=-]{32,})(?![\\.]\w)', [Text.RegularExpressions.MatchEvaluator]{
        param($m) $x = $m.Value; if ($x -match $script:GuidPattern) { return $x }
        foreach ($part in $x -split '/') { $n = ($part -replace '\D').Length; if (($part.Length -ge 40 -and $n) -or ($part.Length -ge 24 -and $n -ge 3 -and $part -cmatch '[a-z]' -and $part -cmatch '[A-Z]')) { return '***' } }
        $x
    })
}

# The ID of a person in Intune's own logs: in the name of a script file, and after the word user.
$script:UserId = "(?i)(\bScripts\\|\buser(?: ?id)?[`"']?\s*[=:]?\s*[`"']?)$script:GuidPattern"
function Get-TdPersonWord {
    <# The names of this computer's domain and of the people who sign in to it, to take them out of Windows' own words. Looked up once a minute. Names that are part of Windows, or too short to be sure of, are left out. #>
    param([string]$Logon = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\LogonUI', [string]$Net = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters',
          [string]$People = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList', [string]$Enrolled, [switch]$Fresh)
    if (-not $Fresh -and $null -ne $script:PersonWords -and $script:Clock.Elapsed.TotalSeconds -lt $script:PersonNext) { return $script:PersonWords }
    $all = @($(if ($PSBoundParameters.ContainsKey('Enrolled')) { $Enrolled } else { Get-TdEnrolledUser }))          # not as a default: that would search the registry for every line
    try { $k = Get-ItemProperty -LiteralPath $Logon -ErrorAction Stop; $all += foreach ($n in 'LastLoggedOnUser', 'LastLoggedOnSAMUser', 'LastLoggedOnDisplayName') { [string](Get-TdProp $k $n) } } catch { }
    try { $k = Get-ItemProperty -LiteralPath $Net -ErrorAction Stop; $all += foreach ($n in 'Domain', 'NV Domain', 'DhcpDomain') { $d = [string](Get-TdProp $k $n); $d; $d.Split('.')[0] } } catch { }
    try { $all += @(Get-ChildItem -LiteralPath $People -ErrorAction Stop | Where-Object { $_.PSChildName -match '^S-1-(5-21|12-1)-' } | ForEach-Object { ([string]$_.GetValue('ProfileImagePath') -split '\\')[-1] }) } catch { }
    # jane@contoso.example also gives jane and contoso, and CONTOSO\jane gives both parts.
    $parts = foreach ($a in $all) { "$a" -split '[\\@]'; if ("$a" -match '@([\w-]+)\.') { $Matches[1] } }
    $script:PersonWords = @($parts | ForEach-Object { "$_".Trim() } | Where-Object { $_.Length -ge 3 -and $_ -notmatch '^(defaultuser\d*|default|public|administrators?|admin|user|users|guest|system|windows|microsoft|azuread|workgroup|local|localdomain|home|lan|intune|autopilot|device|error|com|net|org|\d+)$' } | Sort-Object -Unique | Sort-Object Length -Descending)
    $script:PersonNext = $script:Clock.Elapsed.TotalSeconds + 60; $script:PersonWords
}

function Hide-TdPerson {
    <# Windows' or Intune's own words without who it is about: email addresses, account names, account IDs, profile folders, and the company in an address or behind a label. #>
    param([string]$Text, [string[]]$Words = (Get-TdPersonWord))
    $t = [regex]::Replace($script:LongWord.Replace($Text, '***'), '(?i)https?://([^\s/,;)"'']+)[^\s,;)"'']*', [Text.RegularExpressions.MatchEvaluator]{ param($m) if ($m.Groups[1].Value -match '(^|\.)(microsoft|microsoftonline|windows|azure)\.(com|net)$') { "https://$($m.Groups[1].Value)/***" } else { '***' } })
    $t = $t -replace '(?i)(?<!\w)(CN|OU|O|DC|UID|GN|SN)=(?!Microsoft\b)(?:"[^"]*"?|(?:\\.|[^,+/;"''<>()\r\n\\])+)', '$1=***'          # a name in a certificate or a directory
    $t = $t -replace '(?i)\b(?:ldaps?|file|smb|ftps?|sftp)://[^\s,;)"''<>]+', '***' -replace '[^\s"''<>(]+(?:@|%40)[^\s"''<>)]+', '***' -replace 'S-1-\d+(-\d+)+', '***' -replace '(?i)[\w-]+\.onmicrosoft\.com', '***' -replace '(?i)\bAzureAD\\+[^\\\s,;)]+', '***'
    # A share: the name of the server is the company's, and a folder on it is often a person's. Not \\?\C:\ and \\.\, which are this computer.
    $t = $t -replace '(?<![^\s"''(=,;<>\[:])(?<![A-Za-z]:)([\\/]{2,})(?![?.][\\/])[^\\/\s"''<>|]+[\\/](?:[^"''<>|\r\n]*[\\/])?[^\s"''<>|]*', '$1***'
    $t = $t -replace '(?i)([\\/]+(?:Users|Profiles)[\\/]+)[^\\/"''<>|\r\n]+', '$1***' -replace '(?i)(\bOneDrive - )[^\\/"''<>|\r\n]+', '$1***'
    # The names of this computer's own domain and people, wherever they stand.
    foreach ($w in $Words) { $t = $t -replace "(?i)(?<![\w-])$([regex]::Escape($w))(?:\\+[^\\/\s,;:""')]+)?(?![\w-])", '***' }
    # DOMAIN\name, but no path: the domain is in capitals or stands behind a word like user, there is one backslash, and it is no part of the registry or a file.
    $name = '(?![\w.$-]+\.(?:exe|dll|ps1|psm1|log|json|cmd|bat|msi|msix|txt|inf|sys|xml|cab|dat)\b)[\w.$-]*[\w$](?![\\\w])'
    $t = $t -creplace "(?<![\\/:\w.%-])(?!(?:HK[A-Z_]+|SOFTWARE|SYSTEM|SYSTEM32|SECURITY|SAM|HARDWARE|MACHINE|REGISTRY|WINDOWS|USERS|MICROSOFT|BUILTIN|AUTHORITY)\\)[A-Z0-9][A-Z0-9-]{0,14}\\$name", '***' -replace "(?<=\b(?:for|by|as|user|account) )(?!(?:HK\w+|SOFTWARE|SYSTEM|BUILTIN)\\)[\w-]{1,15}\\$name", '***'
    $t = $t -replace '(?i)<(\w*(?:user|upn|domain|tenant|(?:display|given|full|first|last|family|sur)_?name|mail)\w*)>[^<]*<', '<$1>***<'
    $t = $t -replace '(?i)\b((?:signed|logged|signing|logging|sign|log)[ -]?(?:in|on) as(?: user)?:? )(?!(?:the|an?|another|this|system|user)\b)(?:"[^"]*"?|''[^'']*''?|[^\s,;]+(?-i:(?: [A-Z][\w''-]+){0,2}))', '$1***'
    $t = $t -creplace '\b((?i:display|given|full|first|last|family|sur) ?(?i:name) )(?!(?i:is|was|not|of|for|and|or)\b)[A-Z][\w''-]+(?: [A-Z][\w''-]+){0,2}', '$1***'
    $t -replace '(?i)\b((?:(?:current|login|impersonated) )?(?:\w*user(?: ?(?:principal ?name|name|email|id|sid|display ?name))?|upn|sid)|\w*(?:display|given|full|first|last|family|middle|nick|sur)[ _]?name|(?:preferred|unique|samaccount)_?(?:user)?name|e?-?mail(?: ?address)?|benutzer(?:name)?|utilisateur|usuario|gebruiker|(?:tenant|idp) ?(?:name|id)|\w*(?: |\b|(?<=\w))domain(?: ?name)?|account ?name|vpn(?: ?(?:name|profile|connection))?|auth ?token|password|ssid)(?:\\*["''])? *[:=] *(\((?:[^()]|\([^()]*\))*\)|\\*"[^"]*"|[^,;\r\n]+)', '$1: ***'
}

# Events of device management that hold what a setting is set to, or a whole command. Some have a label before it that we know, some have none.
$script:ValueIds = 239, 241, 242, 243, 244, 307, 809, 810, 817, 820, 849, 850, 852, 860, 861, 880, 1108, 1924, 1925, 1926, 1928, 2407, 2449, 2451, 4105, 4223, 4504, 4505, 4510, 4901
function Hide-TdSettingValue {
    <# What a setting is set to can be anything, like the key of a Wi-Fi network, with brackets and line breaks in it. So everything from its label up to the last "Result:" goes, or all the rest when there is none.
       An event that is known to have a value, but not with a label we know, keeps only how it begins and its code. Of a command only the names stay. #>
    param([string]$Text, [int]$Id)
    $Text = $script:LongWord.Replace($Text, '***')
    $t = [regex]::Replace($Text, '(?is)\b((?:(?:un)?install )?command) *: *\((.*?)(?:\)(?=,? *(?:MSI ProductCode|URI)\b)|\z)', [Text.RegularExpressions.MatchEvaluator]{ param($m) "$($m.Groups[1].Value): ($(ConvertTo-TdSafeCommand $m.Groups[2].Value))" })
    $out = [regex]::Replace($t, '(?is)\b((?:\w+ )?(?:value|data|payload|string|int|binary|blob|xml))["'']? *: *(?:.*(?=\bResult *:)|.*\z)', '$1: *** ')
    if ($Id -notin $script:ValueIds -or $out -ne $Text) { return $out }
    $code = [regex]::Match($Text, '(?i)\b(?:Result|HRESULT) *: *\(?(0x[0-9a-f]{1,8})\b', 'RightToLeft'); $end = if ($code.Success) { ' Result: (' + $code.Groups[1].Value + ')' }
    $Text.Split(',(')[0] + ': ***' + $end
}

function Get-TdRawText {
    <# The message of an event as Windows wrote it, cleaned. Names stand behind English labels, so for the logs that have them another language gives nothing at all rather than a guess.
       IDs are taken out, except the one of a request (correlation, activity): Microsoft finds its own log with it. #>
    param([string]$Text, [string]$Area, [bool]$English = ([Globalization.CultureInfo]::CurrentUICulture.TwoLetterISOLanguageName -eq 'en'), [int]$Id)
    if (-not $Text -or ($Area -and $Area -ne 'Autopilot' -and -not $English)) { return '' }
    $t = if ($Text.Length -gt 4000) { $Text.Substring(0, 4000) } else { $Text }
    if ($Area -eq 'Device registration') {
        # These hold the person, the company and keys, each on a line of its own. Only the first line, and the lines that are known to be safe.
        $n = 0; $t = @($t.Trim() -split '[\r\n]+' | Where-Object { $n++ -eq 0 -or $_ -match '^\s*(Exit code|Error( code)?|Server error( message| code)?|Tenant type|Registration type|Activity Id|(The server returned )?HTTP ?status|Client request ID|Server request ID|CorrelationId|Request status code|Recommended client response)\b' -or $_ -match ': (Yes|No|Not Tested)\s*$' }) -join "`n"
    } elseif ($Area -eq 'Device management') { $t = Get-TdSafeSetting (Hide-TdSettingValue $t $Id) }
    (Hide-TdPerson $t) -replace "(?<!(?i:correlation|request|activity) ?id[^:=\r\n]{0,25}[:=] *[({]?)\b$script:GuidPattern", '***'
}

function New-TdRaw {
    <# What goes next to a line for Microsoft support: where it was written, and the cleaned original. #>
    param([string]$Log, [string]$Text, [string]$Provider, [int]$Id, [int]$Level, [long]$Record)
    $text = Limit-TdText (Hide-TdSecret $(if ($Text.Length -gt 4000) { $Text.Substring(0, 4000) } else { $Text })) 1000
    if (-not $Id) { return [ordered]@{ log = (Limit-TdText $Log 120); text = $text } }
    [ordered]@{ log = (Limit-TdText $Log 120); provider = (Limit-TdText $Provider 120); id = $Id; level = $(switch ($Level) { 1 { 'Critical' } 2 { 'Error' } 3 { 'Warning' } default { 'Information' } }); record = $Record; text = $text }
}

function New-TdEventRaw {
    <# The same for an event, with Windows' own time: the time of the line can be another one, when the clock was wrong. #>
    param($Event, [string]$Text)
    $raw = New-TdRaw (Get-TdProp $Event 'LogName' $script:ShellLog) $Text (Get-TdProp $Event 'ProviderName' '') $Event.Id (Get-TdProp $Event 'Level' 4) $Event.RecordId
    $t = Get-TdProp $Event 'TimeUtc' (Get-TdProp $Event 'TimeCreated'); if ($t) { $raw.utc = Format-TdTime $t.ToUniversalTime() }
    $raw
}

function ConvertTo-TdSafeCommand {
    <# An install command for IT: the program, the package file, and the names of switches and properties. Every value becomes ***, because any of them can be a secret.
       When it is not clear what a word is, it counts as a value. #>
    param([string]$Text)
    $kinds = 'msi|msp|mst|msix|msixbundle|appx|appxbundle|exe|ps1|cmd|bat|vbs|js|com|reg|inf|zip|cab'
    $file = {
        param([string]$Word)
        $n = ($Word -split '[\\/]')[-1]
        if ($n.Length -le 100 -and $n -match "^(?!.* [-/])(?!.*\.(?:$kinds) )[\w .+()\[\]-]+\.(?:$kinds)$") { if ($n -match ' ') { "`"$n`"" } else { $n } }
    }
    if ($Text.Trim() -notmatch '(?s)^(?:"([^"]+)"|((?:[A-Za-z]:|%[^%\s]+%|\\\\)[^"/=:*?<>|]*?\.(?:exe|com|cmd|bat|ps1|msi|vbs))(?=\s|$)|([^\s"]+))(.*)$') { return $(if ($Text.Trim()) { '***' } else { '' }) }
    $word = "$($Matches[1])$($Matches[2])$($Matches[3])"; $rest = $Matches[4]
    $program = & $file $word; if (-not $program) { $n = ($word -split '\\')[-1]; $program = if ($word -notmatch '=' -and $n -match '^[\w.+()-]{1,60}$') { $n } else { '***' } }
    $out = @($program); $hide = $false; $before = ''
    foreach ($m in [regex]::Matches($rest, '(?:"[^"]*(?:"|$)|''[^'']*(?:''|$)|[^\s"''])+')) {
        $w = $m.Value -replace '^"([^"]*)"$', '$1' -replace "^'([^']*)'$", '$1'; $was = $hide; $hide = $false; $patch = $before -match '^[-/]p$' -and $w -match '\.msp$'; $before = $w
        if ($was -and -not $patch) { $out += '***'; continue }                               # what comes after -Password, whatever it looks like
        if ($w -match '^([-/]{1,2})([A-Za-z?][\w*+!?-]{0,39})(?:([:=])(.*)|(["''].*))?$') {
            $dash = $Matches[1]; $name = $Matches[2]; $sign = [string]$Matches[3]; $has = [bool]"$($Matches[4])$($Matches[5])"
            # -pSecret and -key12345 have the value stuck to the name.
            if ($dash.Length -eq 1 -and $name -match '^p.' -and $name -notmatch '^p(ass(ive|word|wd|phrase|code|key)?|w|wd|sk|in|ath|ackage|roduct|rop(erty|erties)|rofile|roxy|ort|olicy|atch|rint|latform|refix|aram(eter)?s?)[A-Za-z_-]*$') { $name = $name[0]; $has = $true }
            elseif ($name -match '\d' -and $name -notmatch '^\D*(x64|x86|amd64|arm64|win32|win64|32|64|32bit|64bit|32-bit|64-bit)$') { $name = $name[0]; $has = $true }
            $hide = -not $has -and $name -match '^(p|pw|pin|psk|otp|cid)$|pass(?!ive)|pwd|secret|token|key|credential|licen[cs]e|serial|auth|activation|code'
            $out += "$dash$name$sign$(if ($has) { '***' })"; continue
        }
        if ($w -match '^([A-Za-z_][\w.-]{0,59})=(.*)$') { $out += $(if ($Matches[2] -notmatch '^=*$') { "$($Matches[1])=***" } elseif (-not $Matches[2] -and $Matches[1] -cmatch '^[A-Z_][A-Z0-9_]*$' -and $Matches[1].Length -le 30) { "$($Matches[1])=" } else { '***' }); continue }      # one that ends in = is a key, not a name
        $f = & $file $w; $out += $(if ($f) { $f } else { '***' })
    }
    ($out -join ' ') -replace '\*\*\*(?: \*\*\*)+(?= |$)', '***'
}

function Get-TdOwnLog {
    <# Where an install command says its own log goes. Only a real path to a file, or nothing. #>
    param([string]$Text)
    if ($Text -notmatch '(?i)\s[/-]+(?:l[iwearucmopvx*!+]{0,14}|log(?!in|on)[a-z-]*)(?:\s+|[=:]|(?="))("[^"]+"|[^\s"]+)') { return }
    $p = $Matches[1].Trim('"')
    if ($p -match '^(?:[A-Za-z]:|%[\w()]+%)\\[^:*?"<>|=;&@]+$' -or $p -match '^[^:*?"<>|=;&@/]*\\[^:*?"<>|=;&@/]+\.(?:log|txt)$') { Hide-TdPerson (Hide-TdSecret $p) }
}

function Get-TdSafeSetting {
    <# The address of a Windows setting, cut off where the name of a Wi-Fi network, a VPN or a local account would come. #>
    param([string]$Address)
    [regex]::Replace($Address, '(?is)([/\\](?:Wi-?Fi(?:[/\\]Profile)?|WLAN\w*(?:[/\\]Profile)?|VPN(?:v2)?|Accounts[/\\]Users|LocalUsersAndGroups[/\\]Configure|CM_CellularEntries))[/\\].*$', '$1/...')
}

function Test-TdRestart {
    <# True when the computer really started again since last time. Windows works its start time out from the clock, so when the clock is set, that time moves too.
       A restart also ends this program, so only its first look can find one. #>
    param([Parameter(Mandatory)][hashtable]$Seen, [Parameter(Mandatory)][DateTime]$BootUtc)
    $was = $null; if ($Seen['bootUtc']) { try { $was = ([DateTimeOffset]$Seen['bootUtc']).UtcDateTime } catch { } }
    $Seen['bootUtc'] = $BootUtc.ToString('o'); $first = -not $script:BootKnown; $script:BootKnown = $true
    [bool]($first -and $was -and ($BootUtc - $was).TotalMinutes -gt 3)
}

function Get-TdExitWords {
    <# What the usual installer codes mean. Empty when we do not know. #>
    param([string]$Code)
    switch ($Code) {
        '3010' { 'worked, needs a restart' }                       '1641' { 'worked, the installer started a restart' }
        '1'    { 'general failure, see the installer log' }        '2' { 'file not found' }          '5' { 'access denied' }
        '1602' { 'cancelled' }                                     '1603' { 'fatal error during the installation, see the installer log' }
        '1605' { 'the program is not installed' }                  '1612' { 'the installation source is missing' }
        '1618' { 'another installation was already running' }      '1619' { 'the installer package could not be opened' }
        '1620' { 'the installer package is not valid' }            '1625' { 'blocked by a policy' }
        '1633' { 'made for another type of processor' }            '1638' { 'another version is already installed' }
        '-2147024891' { 'access denied' }                          '-2147024894' { 'file not found' }
        '-1978335189' { 'no newer version was found' }
    }
}

function Get-TdLogSource {
    <# Where a fact came from, so the owner knows where to look. Empty for things Touchdown measured itself. #>
    param([string]$Key)
    $ime = 'Registry HKLM\SOFTWARE\Microsoft\IntuneManagementExtension'
    switch -Regex ($Key) {
        '^win:pre:resealed:'  { "Event Viewer $script:ShellLog, event 62406"; break }
        '^(win:pre:(?!unread)|screenstart:)' { "Event Viewer $script:ShellLog, event 62407"; break }
        '^win:pre:unread$'    { "Event Viewer $script:ShellLog"; break }
        '^screen:'            { 'Registry HKLM\SOFTWARE\Microsoft\Provisioning\AutopilotSettings'; break }
        '^app:'               { "$ime\Win32Apps"; break }
        '^script:'            { "$ime\Policies"; break }
        '^dnd$'               { 'Registry HKCU\Software\AutopilotDND'; break }
        '^prog:'              { 'Registry HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'; break }
        '^setting:'           { 'Event Viewer Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin, event 404'; break }
        '^win:autopilot:(\d+)' { "Event Viewer Microsoft-Windows-ModernDeployment-Diagnostics-Provider/Autopilot, event $($Matches[1])"; break }
        '^win:(.+):\d+$'      { "Event Viewer $($Matches[1])"; break }
        '^hello:62404:'       { 'Event Viewer Microsoft-Windows-Shell-Core/Operational, event 62404'; break }
        '^hello:(3055|7055|8055|5812):' { "Event Viewer Microsoft-Windows-HelloForBusiness/Operational, event $($Matches[1])"; break }
        '^hello:(\d+):'       { "Event Viewer Microsoft-Windows-User Device Registration/Admin, event $($Matches[1])"; break }
    }
}

function Join-TdSource {
    <# The sentence with its source behind it. A long sentence is cut, never the source. The live page splits them again. #>
    param([string]$Text, [string]$Source)
    if (-not $Source) { return Limit-TdText $Text 300 }
    $tail = " (Log: $(Limit-TdText $Source 150))"; (Limit-TdText $Text (300 - $tail.Length)) + $tail
}

function Read-TdPolicyList {
    <# Intune writes down the apps it is about to look at, with their names and install commands. Keep both, without secrets. #>
    param([string]$Message, [hashtable]$Seen)
    $plain = { param($Raw) try { "[`"$Raw`"]" | ConvertFrom-Json | Select-Object -First 1 } catch { '' } }
    $ids = @([regex]::Matches($Message, "`"Id`":`"($script:GuidPattern)`",`"Name`":`"((?:\\.|[^`"\\])*)`""))
    for ($i = 0; $i -lt $ids.Count; $i++) {
        $x = $ids[$i].Groups[1].Value.ToLower(); $from = $ids[$i].Index; $to = if ($i + 1 -lt $ids.Count) { $ids[$i + 1].Index } else { $Message.Length }
        $name = Limit-TdText (& $plain $ids[$i].Groups[2].Value) 80; if ($name) { $Seen["name:$x"] = $name }
        $c = [regex]::Match($Message.Substring($from, $to - $from), '"InstallCommandLine":"((?:\\.|[^"\\])*)"')
        if ($c.Success) { $raw = & $plain $c.Groups[1].Value; $Seen["command:$x"] = ConvertTo-TdSafeCommand $raw; $Seen["logfile:$x"] = [string](Get-TdOwnLog $raw) }      # the whole command is never kept
    }
}

function ConvertFrom-TdImeMessage {
    <# One Intune log message in, usually at most one key and sentence out. The start of an install can give three. #>
    param([string]$Message, $Config, [hashtable]$Seen, [DateTime]$TimeUtc = [DateTime]::MinValue, [string]$File = '')
    if ($Message -notmatch $script:ImeWords -or $Message -match 'SimulatedExecution') { return }          # Intune first walks through every app without installing it
    $g = $script:GuidPattern
    if ($Message -match 'Get policies = ') { Read-TdPolicyList $Message $Seen; return }
    if ($Message -match "EspManager\].*?App ($g) has been registered.*?App name: (.+?)\s*$" -or $Message -match "for app \(id = ($g), name = (.*?)\)") { $Seen["name:$($Matches[1].ToLower())"] = Limit-TdText $Matches[2] 80 }
    $say = { param($Id, $Words, $Key = 'app') $x = $Id.ToLower(); $Seen["log:$x"] = 'yes'; [pscustomobject]@{ Key = "${Key}:$x"; Text = "$(Get-TdIntuneName $Config $Seen $x) $Words" } }
    $current = [string]$Seen['current']; $out = { param($Id) $Seen["kind:$("$Id".ToLower())"] -eq 'out' }          # Intune is removing it
    $start = {
        param($Id)
        & $say $Id 'is installing.'
        $x = $Id.ToLower(); $cmd = [string]$Seen["command:$x"]; if (-not $cmd) { return }
        & $say $Id "install command: $(Limit-TdText $cmd 170)" 'saidcommand'
        $own = [string]$Seen["logfile:$x"]; if ($own) { & $say $Id "writes its own log here: $own" 'ownlog' }
    }

    if ($Message -match '^Agent version is: ([\d.]+)') { return [pscustomobject]@{ Key = 'ime'; Text = "Intune Management Extension is running, version $($Matches[1])." } }
    if ($Message -match "Policies\\Scripts\\.*_($g)\.ps1 is generated") { $x = $Matches[1].ToLower(); $Seen["lastscript:$File"] = $x; return [pscustomobject]@{ Key = "run:$x"; Text = "Script '$(Get-TdIntuneName $Config $Seen $x 'Script')' started." } }
    # This line does not say which script. It is the one that started last in the same file, and only once. Health scripts write the same line in their own file.
    if ($Message -match '^Powershell execution is done, exitCode = (-?\d+)') { $x = [string]$Seen["lastscript:$File"]; if (-not $x) { return }; $Seen["lastscript:$File"] = ''; return [pscustomobject]@{ Key = "code:$x"; Text = "Script '$(Get-TdIntuneName $Config $Seen $x 'Script')' ended with code $($Matches[1])." } }
    if ($Message -match "^\[HS\] the (pre|post)?.*detection script (?:compliance )?result for ($g) is (True|False)") {
        $x = $Matches[2].ToLower(); $good = $Matches[3] -eq 'True'; $after = $Matches[1] -eq 'post'
        return [pscustomobject]@{ Key = "health:$x"; Text = "Health script '$(Get-TdIntuneName $Config $Seen $x 'Script')': $(if ($good) { if ($after) { 'fixed the problem' } else { 'all good' } } else { if ($after) { 'the problem is still there' } else { 'found a problem' } })." }
    }
    if ($Message -match '\bfail\w*\b[^\r\n]{0,80}\btoken\b' -and $Message -match 'error ?code\s*[=:]\s*(0x[0-9a-f]{8}|-?\d{1,10})\b') {
        $raw = $Matches[1]; $n = if ($raw -like '0x*') { [Convert]::ToInt64($raw, 16) } else { [long]$raw }
        if ($n) { $hex = '0x{0:X8}' -f ($n -band 4294967295); return [pscustomobject]@{ Key = "token:$hex"; Text = "Intune Management Extension could not get a sign-in token (error $hex$(if ($raw -ne $hex) { ", written as $raw" })).$(if ($Seen['nobody']) { ' Nobody has signed in yet.' })" } }
    }
    if ($Message -match '^Failed to get AAD token') { if ($Seen['nobody']) { return }; return [pscustomobject]@{ Key = 'token'; Text = 'Intune could not sign in as the person yet. It keeps trying.' } }
    if ($Message -match 'Completed user session \d+') { if ($Seen['nobody']) { return }; return [pscustomobject]@{ Key = 'usersession'; Text = 'Intune finished checking the apps for this person.' } }
    if ($Message -match 'Execute retry (\d+)\s*$' -and [int]$Matches[1] -gt 0 -and $current) { return & $say $current "is being tried again (try $([int]$Matches[1] + 1))." }
    if ($Message -match '^\[DO TEL\] = (\{.*\})') {
        try { $j = $Matches[1] | ConvertFrom-Json } catch { return }
        $size = [double](Get-TdProp $j 'FileSize' 0); $peer = [double](Get-TdProp $j 'BytesFromPeers' 0); $key = [string](Get-TdProp $j 'FileId' ''); if ($size -le 0) { return }
        $x = if ($key -match "($g)") { Get-TdIntuneName $Config $Seen $Matches[1] } else { 'A download' }
        return [pscustomobject]@{ Key = "dl:$key"; Text = (Format-TdText '{0} download: {1:N1} MB, {2:N0}% from nearby computers.' $x, ($size / 1MB), ([Math]::Min(100, $peer / $size * 100))) }
    }
    if ($Message -match "Detection state for app with id: ($g).*?DetectedIdentityVersion`"+:\{.*?NewValue`"+:`"+([^`"]+)`"") { return & $say $Matches[1] "version $($Matches[2]) is on the computer." 'version' }
    if ($Message -match 'EspPhase: (\w+)') {
        if ($Matches[1] -eq 'DeviceSetup' -and $Seen['all']) { return }          # Intune says it again after Reseal, with nothing left to install
        $p = switch ($Matches[1]) { 'DeviceSetup' { 'Intune is installing the apps for the computer.' } 'AccountSetup' { 'Intune is installing the apps for the person.' } 'NotInEsp' { if ($Seen['shellstate'] -eq 'failed' -or $Seen['why:fail']) { 'Intune says it left the setup screens. Windows still shows its red screen.' } else { 'Intune says the setup screens are finished.' } } }
        if ($p) { return [pscustomobject]@{ Key = 'phase'; Text = $p } }
        return
    }
    if ($Message -match "Downloading app \(id = ($g).*?bytes (\d+)/(\d+)") {
        $id = $Matches[1]; $have = [double]$Matches[2]; $all = [double]$Matches[3]; if ($all -lt 52429) { return }          # it would say 0.0 MB. Apps from the Store do that
        $step = [Math]::Floor($have / $all * 10) * 10; $x = $id.ToLower()
        if ("$($Seen["step:$x"])" -eq "$step") { return }          # every 10%, once
        $Seen["step:$x"] = "$step"; $was = $script:Pace[$x]; $speed = ''
        if ($was -and $have -gt $was.Bytes) { $took = ($TimeUtc - $was.Time).TotalSeconds; if ($took -ge 2) { $speed = Format-TdText ' at {0:N1} MB/s' (($have - $was.Bytes) / 1MB / $took) } }
        $script:Pace[$x] = @{ Bytes = $have; Time = $TimeUtc }
        return & $say $id $(if ($step -ge 100) { Format-TdText 'has downloaded ({0:N1} MB).' ($all / 1MB) } else { Format-TdText 'is downloading: {0}% of {1:N1} MB{2}.' $step, ($all / 1MB), $speed })
    }
    if ($Message -match "execution type: (\w+) for policy with id: ($g)") {
        $kind = $Matches[1]; $id = $Matches[2]; $x = $Seen['current'] = $id.ToLower()
        # Intune also removes apps, and then writes the same lines as for an install. So remember which it is, until the same app is installed.
        if ($kind -eq 'Install') { $Seen.Remove("kind:$x"); return & $start $id }
        if ($kind -eq 'Uninstall') { $Seen["kind:$x"] = 'out'; return & $say $id 'is being removed.' }
        return
    }
    if ($Message -match "SetCurrentDirectory:.*\\($g)_\d+") { $Seen['current'] = $Matches[1].ToLower(); return }
    if ($Message -match 'lpExitCode (-?\d+)\s*$' -and $current) { $c = $Matches[1]; $w = Get-TdExitWords $c; return & $say $current "$(if (& $out $current) { 'un' })installer ended with code $c$(if ($w) { " ($w)" })." 'exit' }
    if ($Message -match 'Installation is timeout' -and $current) { return & $say $current "took too long to $(if (& $out $current) { 'be removed' } else { 'install' }), so Intune stopped it." }
    if ($Message -match "Operation Phase = (\w+)") {
        $phase = $Matches[1]; if ($Message -notmatch "app = ($g)") { return }; $id = $Matches[1]
        if ($phase -ne 'Downloading' -and (& $out $id)) { if ($phase -eq 'Error') { return & $say $id 'could not be removed.' }; return }
        switch ($phase) { 'Downloading' { return & $say $id 'is downloading.' } 'Installing' { return & $start $id } 'Error' { return & $say $id 'FAILED to install.' } }
        return
    }
    if ($Message -match "Execution state for app with id: ($g).*?`"+NewValue`"+:`"+(\w+)") {
        $id = $Matches[1]; $new = $Matches[2]
        if (& $out $id) { switch -Regex ($new) { '^Success' { return & $say $id 'was removed.' } 'PendingReboot' { return & $say $id 'was removed. The computer needs a restart.' } '^Error' { return & $say $id "could not be removed ($_)." } }; return }
        switch -Regex ($new) { '^Success' { return & $say $id 'finished installing.' } 'PendingReboot' { return & $say $id 'is installed and needs a restart.' } '^Error' { return & $say $id "FAILED to install ($_)." } }
        return
    }
    if ($Message -match "Download state for app with id: ($g).*?`"+NewValue`"+:`"+(Error\w+)") { return & $say $Matches[1] "FAILED to download ($($Matches[2]))." }
    if ($Message -match "Decryption is failed for appId ($g)") { return & $say $Matches[1] 'FAILED to unpack.' }
    if ($Message -match "Detection for policy with id: ($g).*?detection state: (\w+)") {
        if ($Matches[2] -eq 'Detected') { return & $say $Matches[1] 'was found on the computer.' 'found' }
        $id = $Matches[1]; return & $say $id "is $(if (& $out $id) { 'no longer on the computer' } else { 'not on the computer yet' })." 'found'
    }
    if ($Message -match "Applicability check for policy with id: ($g).*?applicability state: NotApplicable") { return & $say $Matches[1] 'does not apply to this computer, so it was skipped.' }
    if ($Message -match "App with id: ($g) to install is in GRS") { return & $say $Matches[1] 'failed earlier. Intune will try again later.' }
    if ($Message -match 'A restart is required to continue processing apps') { return [pscustomobject]@{ Key = 'restart'; Text = 'Intune needs a restart before it can install more apps.' } }
}

function Get-TdImeNews {
    <# Everything new in Intune's logs, oldest first. #>
    param($Config, [hashtable]$Seen, [string]$Folder = $script:ImeLogFolder)
    $script:ImeStamp = Get-TdImeStamp $Folder          # before reading: what comes in meanwhile is seen as new
    # Nothing was written, and what we know of these files is from that same look: nothing to do. Most looks end here. When a look broke off, the places in the files are from before it, so they are read again.
    $mark = { "$Folder $($script:ImeStamp) $($Seen['oldlogs']) $(@($script:ImeLogs | ForEach-Object { "$($Seen["pos:$_"])" }) -join ' ')" }; if ($script:ImeRead -eq (& $mark)) { return }; $script:ImeRead = ''; $whole = $true
    # Files that Intune put aside before we came. Windows' own logs go first and these after that, one in each look, because one can hold 20,000 messages. Intune's present files wait for them, so the order stays right.
    $done = @(([string]$Seen['oldlogs']) -split '\|' | Where-Object { $_ })
    $old = @(foreach ($f in $script:ImeLogs) { if (-not $Seen.ContainsKey("pos:$f")) { Get-TdOldLog (Join-Path $Folder $f) | Where-Object { $_.Name -notin $done } } }) | Sort-Object LastWriteTimeUtc | Select-Object -First 1
    if ($old) { $script:ImeStamp = ''; if (-not $Seen.ContainsKey('oldlogs')) { $Seen['oldlogs'] = ''; return }; $Seen['oldlogs'] = @($done + $old.Name) -join '|' }
    $all = if ($old) { try { ConvertFrom-TdImeText (Select-TdImeText (Read-TdPart $old.FullName 0).Text) $old.LastWriteTimeUtc $old.CreationTimeUtc | Add-Member -NotePropertyName File -NotePropertyValue $old.FullName -PassThru } catch { } } else { foreach ($f in $script:ImeLogs) { try {
        # New lines came after the last one we read, and the first ones came after the file was made.
        $p = Join-Path $Folder $f; $after = if ($Seen["at:$f"]) { ([DateTimeOffset]$Seen["at:$f"]).UtcDateTime } elseif (-not $Seen["pos:$f"]) { [IO.File]::GetCreationTimeUtc($p) } else { [DateTime]::MinValue }
        $new = @(ConvertFrom-TdImeText (Read-TdNewText $p $Seen) ([IO.File]::GetLastWriteTimeUtc($p)) $after)
        if ($new.Count) { $Seen["at:$f"] = $new[-1].TimeUtc.ToString('o'); $new | Add-Member -NotePropertyName File -NotePropertyValue $p -PassThru }
    } catch { $whole = $false } } }          # locked: the next look tries again
    $n = 0
    foreach ($m in @($all | ForEach-Object { $_ | Add-Member -NotePropertyName Order -NotePropertyValue ($n++) -PassThru } | Sort-Object TimeUtc, Order)) {
        foreach ($x in @(ConvertFrom-TdImeMessage $m.Message $Config $Seen $m.TimeUtc ([IO.Path]::GetFileName($m.File)))) {
            if (-not $x -or $Seen[$x.Key] -eq $x.Text) { continue }
            $Seen[$x.Key] = $x.Text; [pscustomobject]@{ Text = $x.Text; TimeUtc = $m.TimeUtc; Source = $m.File; Raw = $(if ($x.Text -notmatch ' is downloading: ') { New-TdRaw $m.File (Hide-TdPerson ($m.Message -replace $script:UserId, '$1***')) }) }
        }
    }
    if (-not $old -and $whole) { $script:ImeRead = & $mark }
}

function Get-TdProblemWord {
    <# What a line about an app means for the window: a problem in plain words, '' when it is solved, nothing when it is neither. #>
    param([string]$Text)
    if ($Text -match '^(.+) installer ended with code (-?\d+)') { $name = $Matches[1]; $code = $Matches[2]; return [pscustomobject]@{ Name = $name; Say = $(if ($code -in '0', '1707', '3010', '1641') { '' } else { "The installer stopped with code $code." }) } }
    if ($Text -match '^(.+) took too long to install') { return [pscustomobject]@{ Name = $Matches[1]; Say = 'The installer took too long and was stopped.' } }
    if ($Text -match '^(.+) FAILED to download') { return [pscustomobject]@{ Name = $Matches[1]; Say = "It couldn't be downloaded." } }
    if ($Text -match '^(.+) (finished installing|was found on the computer|is installed and needs a restart)') { return [pscustomobject]@{ Name = $Matches[1]; Say = '' } }
}

function Save-TdProblem {
    <# Leaves what went wrong where the window can read it. People can read this key but not change it. #>
    param([string[]]$Text, [string]$Key = 'HKLM:\SOFTWARE\Touchdown\Problems')
    if (-not $Text -or -not (Test-Path (Split-Path $Key))) { return }
    foreach ($x in @($Text | ForEach-Object { Get-TdProblemWord $_ })) {
        if ($x.Say) { if (-not (Test-Path $Key)) { [void](New-Item $Key) }; [Microsoft.Win32.Registry]::SetValue((Get-Item $Key).Name, $x.Name, $x.Say) }
        elseif (Test-Path $Key) { (Get-Item $Key).OpenSubKey('', $true).DeleteValue($x.Name, $false) }
    }
}

# ---------------------------------------------------------------- the registry and the event logs
function Get-TdEventFilter {
    <# Which events of a log we want to hear about, in the words Windows uses for it. #>
    param([string]$Log)
    "*[System[($(@(@($script:EventIds[$Log] | ForEach-Object { "EventID=$_" }) + @(if ($script:ErrorLogs.Contains($Log)) { 1..3 | ForEach-Object { "Level=$_" } })) -join ' or '))]]"
}

function Stop-TdEventWatch {
    <# Windows stops telling us, and nothing is left behind. #>
    foreach ($l in @($script:EventWatch.Keys)) { try { $script:EventWatch[$l].Enabled = $false } catch { }; Unregister-Event "TdLog:$l" -ErrorAction SilentlyContinue; try { $script:EventWatch[$l].Dispose() } catch { } }
    $script:EventWatch = @{}; Get-Event | Where-Object { $_.SourceIdentifier -like 'TdLog:*' } | Remove-Event
}

function Start-TdEventWatch {
    <# Asks Windows to tell us about each new event we care about, the moment it is written. Its message comes in on another thread. PowerShell keeps it in its own queue, and only Test-TdEventTold takes it out,
       so nothing else runs at the same time as the rest of this program. The logs themselves are still read in the normal way: a message only says that there is something to read, so one that is lost only costs a second or two. #>
    foreach ($l in $script:EventLogs) {
        if ($script:EventWatch[$l]) { continue }
        $w = $null
        try {
            $q = New-Object Diagnostics.Eventing.Reader.EventLogQuery $l, 'LogName', (Get-TdEventFilter $l)
            $w = New-Object Diagnostics.Eventing.Reader.EventLogWatcher $q
            Register-ObjectEvent $w EventRecordWritten -SourceIdentifier "TdLog:$l" -MessageData $l; $w.Enabled = $true; $script:EventWatch[$l] = $w
        } catch { Unregister-Event "TdLog:$l" -ErrorAction SilentlyContinue; if ($w) { $w.Dispose() } }          # no such log: then it is only asked about once a second, like before
    }
}

function Test-TdEventTold {
    <# Did Windows tell us about an event that is not read yet? Takes well under a millisecond. -Shell: only what the setup screens wrote. #>
    param([switch]$Shell)
    if ($script:EventWatch.Count -and $ExecutionContext.Events.ReceivedEvents.Count) {          # asked ten times a second, and the count is cheaper than Get-Event
        foreach ($m in @(Get-Event | Where-Object { $_.SourceIdentifier -like 'TdLog:*' })) {
            Remove-Event -EventIdentifier $m.EventIdentifier; $l = [string]$m.MessageData; $e = $m.SourceEventArgs.EventRecord
            # The setup screens write thousands of 62407, and only a few names matter.
            try { if (-not $e -or $l -ne $script:ShellLog -or $e.Id -notin $script:ShellIds -or (Get-TdShellWhat ([string]$e.Properties[0].Value))) { $script:EventTold[$l] = $true } } catch { $script:EventTold[$l] = $true } finally { if ($e) { $e.Dispose() } }
        }
    }
    if ($script:ShellHold -and $script:Clock.Elapsed.TotalSeconds -ge $script:ShellHold) { $script:ShellHold = 0; $script:EventTold[$script:ShellLog] = $true }          # waited long enough for the rest of a red screen
    if ($Shell) { [bool]$script:EventTold[$script:ShellLog] } else { $script:EventTold.Count -gt 0 }
}

function Test-TdEventSince {
    <# Is there an event we care about after this number? Reads back from the newest one, which is much quicker than searching the log. #>
    param([string]$Log, [long]$After)
    $r = $null
    try {
        $q = New-Object Diagnostics.Eventing.Reader.EventLogQuery $Log, 'LogName'; $q.ReverseDirection = $true; $r = New-Object Diagnostics.Eventing.Reader.EventLogReader $q
        for ($n = 0; $n -lt 200; $n++) {
            $e = $r.ReadEvent(); if (-not $e) { return $false }
            # The setup screens write thousands of 62407, and only a few names matter.
            $id = $e.Id; $at = $e.RecordId; $mine = ($id -in $script:EventIds[$Log] -or ($script:ErrorLogs.Contains($Log) -and $e.Level -in 1, 2, 3)) -and ($Log -ne $script:ShellLog -or $id -notin $script:ShellIds -or (Get-TdShellWhat ([string]$e.Properties[0].Value))); $e.Dispose()
            if ($at -le $After) { return $false }; if ($mine) { return $true }
        }
        $true          # too many to look at one by one
    } catch { $true } finally { if ($r) { $r.Dispose() } }
}

function Get-TdEventLogNews {
    <# The event logs worth searching: something we care about came in since last time. Searching one takes long, this does not.
       Every 5 minutes all of them, in case one could not be read. With -Peek they still count as not searched. #>
    param([string]$From = $script:EventFrom, [switch]$Peek)
    $tick = $script:Clock.Elapsed.TotalSeconds; $all = $From -ne $script:EventFrom -or (-not $Peek -and $tick -ge $script:NextAllEvents)
    if ($all -and -not $Peek) { $script:EventFrom = $From; $script:NextAllEvents = $tick + 300 }
    foreach ($l in $script:EventLogs) {
        $oldest = [long]0; $last = try { $i = [Diagnostics.Eventing.Reader.EventLogSession]::GlobalSession.GetLogInformation($l, 'LogName'); $oldest = [long]$i.OldestRecordNumber; $oldest + $i.RecordCount - 1 } catch { -1 }
        $was = $script:EventMark[$l]; $told = [bool]$script:EventTold[$l]; if (-not $all -and -not $told -and $last -eq $was) { continue }
        $lost = $null -ne $was -and $was -ge 0 -and $last -ge $was -and $oldest -gt $was + 1; if ($lost) { $script:EventLost[$l] = $oldest }          # a full log writes over its oldest events
        if (-not $Peek) { $script:EventTold.Remove($l) }          # before it is read, so one that comes in meanwhile counts for the next time
        $hit = $all -or $told -or $lost -or $null -eq $was -or $last -lt $was -or (Test-TdEventSince $l $was)          # lower: the log was cleared
        if (-not $hit -or -not $Peek) { $script:EventMark[$l] = $last }; if ($hit) { $l }
    }
}
function Get-TdKey {
    <# A registry key, or the keys this many levels below it. Test-Path and Get-Item with stars need up to 100 times as long, and this is asked every few seconds. #>
    param([string]$Path, [int]$Deep = 0)
    $top, $rest = ($Path -replace '^Registry::') -split '\\', 2
    $hive = switch -Regex ($top) { 'HKLM|MACHINE' { [Microsoft.Win32.Registry]::LocalMachine; break } 'HKCU|CURRENT_USER' { [Microsoft.Win32.Registry]::CurrentUser; break } default { [Microsoft.Win32.Registry]::Users } }
    $keys = @(try { $hive.OpenSubKey($rest) } catch { })
    for (; $Deep -gt 0; $Deep--) { $keys = @(foreach ($k in $keys) { if ($k) { foreach ($n in $k.GetSubKeyNames() | Sort-Object) { try { $k.OpenSubKey($n) } catch { } } } }) }
    $keys | Where-Object { $_ }
}
function Test-TdLogNews {
    <# Is there something to read right now? Cheap enough to ask twice a second. #>
    param([switch]$Events, [string]$Folder = $script:ImeLogFolder)
    [bool]($script:DesktopNews.Count -or (Get-TdImeStamp $Folder) -cne $script:ImeStamp -or ($Events -and @(Get-TdEventLogNews -Peek).Count))
}

function Get-TdSetupFact {
    <# What Windows and Intune say about this setup right now, as key = sentence. Anything missing is left out. #>
    param($Config, [string]$Sid, [DateTime]$Since, [hashtable]$Seen = @{},
          [string]$Esp = 'HKLM:\SOFTWARE\Microsoft\Windows\Autopilot\EnrollmentStatusTracking\ESPTrackingInfo\Diagnostics\Sidecar',
          [string]$Ime = 'HKLM:\SOFTWARE\Microsoft\IntuneManagementExtension', [string]$Screen = 'HKLM:\SOFTWARE\Microsoft\Provisioning\AutopilotSettings',
          [string]$UserHive = "Registry::HKEY_USERS\$Sid", [switch]$NoEvents)
    $facts = [ordered]@{}; $id = $script:GuidPattern

    # The setup screen itself, step by step.
    $k = Get-TdKey $Screen
    foreach ($part in @(@('DevicePreparationCategory.Status', 'preparing the computer'), @('DeviceSetupCategory.Status', 'device setup'), @('AccountSetupCategory.Status', 'account setup'))) {
        $raw = if ($k) { [string]$k.GetValue($part[0]) }; if (-not $raw) { continue }
        try { $j = $raw | ConvertFrom-Json } catch { continue }
        foreach ($p in $j.PSObject.Properties | Where-Object Name -like '*Subcategory') {
            $words = if ($p.Value -is [string]) { $p.Value } else { "$(Get-TdProp $p.Value 'subcategoryStatusText' '')" }
            if ($words) { $facts["screen:$($part[0]):$($p.Name)"] = "Setup screen, $($part[1]): $words." }
        }
        $done = Get-TdProp $j 'categorySucceeded'
        if ("$done" -eq 'True') { $facts["screen:$($part[0])"] = "Setup screen, $($part[1]): finished." } elseif ("$done" -eq 'False') { $facts["screen:$($part[0])"] = "Setup screen, $($part[1]): FAILED." }
    }

    # Apps. Used only for apps Intune's log files have said nothing about.
    $app = [ordered]@{}
    foreach ($k in @(Get-TdKey $Esp) + @(Get-TdKey $Esp 1)) {
        if (-not $k -or $k.Name -match 'LastLoggedState') { continue }
        foreach ($p in $k.GetValueNames()) {
            if ($p -notmatch "Win32App_($id)") { continue }
            $g = $Matches[1].ToLower()
            switch ([string]$k.GetValue($p)) { '1' { $app[$g] = 'is in line to install' } '2' { $app[$g] = 'is downloading or installing' } '3' { $app[$g] = 'finished installing' } '4' { $app[$g] = 'FAILED to install' } }
        }
    }
    foreach ($k in @(Get-TdKey "$Ime\Win32Apps" 2 | ForEach-Object { try { $_.OpenSubKey('EnforcementStateMessage') } catch { } })) {
        if (-not $k -or $k.Name -notmatch "\\($id)_\d+\\EnforcementStateMessage$") { continue }
        $g = $Matches[1].ToLower()
        try { $m = [string]$k.GetValue('EnforcementStateMessage') | ConvertFrom-Json } catch { continue }
        $state = [int](Get-TdProp $m 'EnforcementState' 0); $code = Get-TdProp $m 'ErrorCode' 0
        if ($state -ge 5000) { $app[$g] = "FAILED to install (state $state, error $code)" } elseif ($state -ge 3000) { $app[$g] = "was skipped (state $state)" }
        elseif ($state -ge 2000) { $app[$g] = 'is downloading or installing' } elseif ($state -ge 1000) { $app[$g] = 'finished installing' }
    }
    foreach ($g in $app.Keys) { if (-not $Seen["log:$g"]) { $facts["app:$g"] = "$(Get-TdIntuneName $Config $Seen $g) $($app[$g])." } }

    # Intune's setup scripts: only whether they worked, never what they printed.
    foreach ($k in @(Get-TdKey "$Ime\Policies" 2)) {
        $name = ($k.Name -split '\\')[-1]; if ($name -notmatch "^$id$") { continue }
        $r = [string]$k.GetValue('Result'); if (-not $r) { continue }
        # Its result is known, so a later exit code in Intune's log belongs to something else, like a health script.
        foreach ($f in @($Seen.Keys -like 'lastscript:*')) { if ($Seen[$f] -eq $name) { $Seen[$f] = '' } }
        $key = "script:$($name.ToLower())"; $facts[$key] = "Script '$(Get-TdIntuneName $Config $Seen $name 'Script')' finished: $r."
        $t = [DateTime]::MinValue
        if ([DateTime]::TryParse([string]$k.GetValue('LastUpdatedTimeUtc'), [Globalization.CultureInfo]::InvariantCulture, 'AssumeUniversal, AdjustToUniversal', [ref]$t)) { $script:FactTime[$key] = $t }
    }

    # What the setup scripts did for this person.
    $d = Get-ItemProperty -LiteralPath "$UserHive\Software\AutopilotDND" -ErrorAction SilentlyContinue
    switch (Get-TdProp $d 'Status') {
        'Started'    { $facts['dnd'] = "Turning off Do not disturb$(if (Get-TdProp $d 'Step') { ": $(Get-TdProp $d 'Step')" })." }
        'ProfileOff' { $facts['dnd'] = "Do not disturb is off$(if (Get-TdProp $d 'When') { ", $(Get-TdProp $d 'When')" }).$(if (Get-TdProp $d 'Before') { " Before: $(Get-TdProp $d 'Before')." })$(if ((Get-TdProp $d 'ShellState') -match 'QUIET_TIME') { ' Windows is still in its first-sign-in quiet time, so some notifications may be held back.' })" }
        'Failed'     { $facts['dnd'] = "Do not disturb could NOT be turned off: $(Get-TdProp $d 'LastError')" }
    }

    if (-not $NoEvents) { $more = Get-TdHelloFact $Since $Seen; foreach ($k in $more.Keys) { $facts[$k] = $more[$k] } }
    $facts
}

function Read-TdNewEvent {
    <# The events of one log that fit one of these filters and are new since the last time. The first time everything since From, after that Windows is only asked for what was written since: going back from the newest one takes milliseconds,
       searching the log and putting every old event into words again takes a good part of a second. Known keeps how far we were. When a log cannot be read, the next time starts at the same place. #>
    param([string]$Log, [object[]]$Filter, [DateTime]$From, [hashtable]$Known)
    $after = $Known["at:$Log"]; $top = $script:EventMark[$Log]; if ($null -ne $after -and $null -ne $top -and $top -ge 0 -and $top -lt $after) { $after = $null }          # the log was cleared and counts from 1 again
    $found = @(); $bad = $false
    if ($null -eq $after) {
        foreach ($f in $Filter) {
            $h = @{ LogName = $Log; StartTime = $From; Id = $f.Id }; if ($f.Provider) { $h.ProviderName = $f.Provider }; $err = $null
            $found += @(Get-WinEvent -FilterHashtable $h -MaxEvents $f.Most -ErrorAction SilentlyContinue -ErrorVariable err | Where-Object { $_ }); if (@($err | Where-Object { "$($_.FullyQualifiedErrorId)" -notmatch 'NoMatchingEventsFound' }).Count) { $bad = $true }
        }
    } else {
        $r = $null
        try {
            $q = New-Object Diagnostics.Eventing.Reader.EventLogQuery $Log, 'LogName'; $q.ReverseDirection = $true; $r = New-Object Diagnostics.Eventing.Reader.EventLogReader $q
            for ($n = 0; $n -lt $script:MaxShellRead; $n++) {
                $e = $r.ReadEvent(); if (-not $e) { break }; if ($e.RecordId -le $after) { $e.Dispose(); break }; if ($null -eq $top -or $e.RecordId -gt $top) { $top = $e.RecordId }
                $id = $e.Id; if (@($Filter | Where-Object { $id -in $_.Id -and (-not $_.Provider -or $_.Provider -eq $e.ProviderName) }).Count) { $found += $e | Add-Member -NotePropertyName Message -NotePropertyValue $(try { [string]$e.FormatDescription() } catch { '' }) -PassThru } else { $e.Dispose() }
            }
        } catch { $bad = $true } finally { if ($r) { $r.Dispose() } }
    }
    if (-not $bad -and $null -ne $top -and $top -ge 0) { foreach ($e in $found) { if ($e.RecordId -gt $top) { $top = $e.RecordId } }; $Known["at:$Log"] = [long]$top }
    $found
}

function Get-TdKnownFact {
    <# The facts one reader found so far in this setup, with their time and source. A new setup, or another start, begins with none. #>
    param([string]$Name, [DateTime]$Since)
    $k = $script:WinKnown[$Name]; if (-not $k -or $k.Since -ne $Since.Ticks) { $k = $script:WinKnown[$Name] = @{ Since = $Since.Ticks; Facts = [ordered]@{}; Time = @{}; Source = @{}; Raw = @{} } }
    $k
}

function Get-TdKnownCopy {
    <# A copy to hand out. The time and the source go where the rest of this file looks for them. #>
    param([hashtable]$Known)
    $out = [ordered]@{}; foreach ($k in $Known.Facts.Keys) { $out[$k] = $Known.Facts[$k]; $script:FactTime[$k] = $Known.Time[$k]; $script:FactExact[$k] = $true; if ($Known.Source[$k]) { $script:FactSource[$k] = $Known.Source[$k] }; $script:FactRaw[$k] = $Known.Raw[$k] }
    $out
}

function Get-TdHelloFact {
    <# Windows Hello and restarts, from the Windows event logs. Only: the logs worth searching. #>
    param([DateTime]$Since, [hashtable]$Seen = @{}, [string[]]$Only = $script:EventLogs)
    $known = Get-TdKnownFact 'hello' $Since
    $say = @{ 358 = 'Windows Hello: Windows will ask for a PIN.'; 300 = 'Windows Hello: set up and registered.'; 3055 = 'Windows Hello: started setting up.'; 8055 = 'Windows Hello: the PIN is ready on this computer.'; 7055 = 'Windows Hello: setup FAILED.'; 5812 = 'Windows Hello: PIN changed.'; 62404 = 'Windows Hello: the PIN screen opened.' }
    $logs = @(@('Microsoft-Windows-User Device Registration/Admin', @(300, 358)), @('Microsoft-Windows-HelloForBusiness/Operational', @(3055, 7055, 8055, 5812)), @('Microsoft-Windows-Shell-Core/Operational', @(62404)))
    $found = foreach ($q in @($logs | Where-Object { $_[0] -in $Only })) { Read-TdNewEvent $q[0] @(@{ Id = $q[1]; Most = 30 }) $Since.ToLocalTime() $known }
    foreach ($e in @($found | Sort-Object TimeCreated)) {
        if ($e.Id -eq 62404 -and $e.Message -notmatch 'AADHello|NGC') { continue }      # other setup pages use the same number
        $k = "hello:$($e.Id):$($e.RecordId)"; $known.Facts[$k] = $say[[int]$e.Id]; $known.Time[$k] = $e.TimeCreated.ToUniversalTime()
        $known.Raw[$k] = New-TdEventRaw $e $(if ($e.Id -eq 62404) { Hide-TdPerson ([string]@($e.Properties)[0].Value) } else { Get-TdRawText $e.Message 'Device registration' })
    }
    $facts = Get-TdKnownCopy $known
    if ('System' -in $Only) { try {          # Windows also writes there when it starts, and number 1 when the clock is set
        $boot = (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime.ToUniversalTime()
        if (Test-TdRestart $Seen $boot) {
            foreach ($k in @($Seen.Keys | Where-Object { $_ -eq 'boot' -or $_ -like 'desk:*' })) { $Seen.Remove($k) }      # new sign-ins from here on
            # Windows writes down each start itself (event 12). Its own summary of that time is only for when that event is gone.
            $e = Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-General'; Id = 12 } -MaxEvents 1 -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($e -and $e.Id -eq 12 -and [Math]::Abs(($e.TimeCreated.ToUniversalTime() - $boot).TotalMinutes) -lt 5) { $boot = $e.TimeCreated.ToUniversalTime() }
            [TimeZoneInfo]::ClearCachedData(); $facts['boot'] = "The computer restarted at $(Format-TdTime $boot.ToLocalTime() 'HH:mm') (computer time).$(Get-TdOffWords)"; $script:FactTime['boot'] = $boot; $script:FactExact['boot'] = $true
        }
    } catch { } }
    $facts
}

# ---------------------------------------------------------------- what Windows says about pre-provisioning
function Get-TdLostFact {
    <# Windows wrote over events before we read them, or somebody cleared the log. Said once for each time, because something can be missing in our log then. #>
    $facts = [ordered]@{}
    foreach ($l in @($script:EventLost.Keys)) {
        $area = if ($script:ErrorLogs.Contains($l)) { $script:ErrorLogs[$l].Area } elseif ($l -eq $script:ShellLog) { 'the setup screens' } elseif ($l -eq 'System') { 'restarts, sleep and updates' }
        if ($area) { $k = "lost:${l}:$($script:EventLost[$l])"; $script:FactQuiet[$k] = $true; $facts[$k] = "The log where Windows writes about this no longer had its oldest events when it was read: $area. Something can be missing here."; $script:FactSource[$k] = "Event Viewer $l" }
        $script:EventLost.Remove($l)
    }
    $facts
}

function Get-TdSetupStart {
    <# How far back the very first look for warnings goes: to when Windows was installed, and a day more, because the clock can have been wrong then. After that only the numbers of the events count, never the time. #>
    param([DateTime]$SeenUtc, $Installed = (Get-TdProp (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue) 'InstallDate' 0))
    $at = $SeenUtc.AddMinutes(-$script:LookBack); $n = [long]0
    if ([long]::TryParse([string]$Installed, [ref]$n) -and $n -gt 0) { $w = (New-Object DateTime 1970, 1, 1, 0, 0, 0, ([DateTimeKind]::Utc)).AddSeconds($n); if ($w -lt $at) { $at = $w } }
    $at.AddDays(-1)
}

function Test-TdPrepared {
    <# Everything is on this computer and it waits for its person. New events come in by themselves, so a full look now and then is enough. #>
    [bool]($script:Said -and $script:Said.Data['nobody'] -and $script:Said.Data['all'] -and $script:Said.Data['shellstate'] -ne 'failed')
}

function Get-TdShellWhat {
    <# What the name of an event of the setup screens means, or ''. #>
    param([string]$Name)
    foreach ($k in $script:ShellNames.Keys) { if ($Name -match $k) { return $script:ShellNames[$k] } }
    ''
}

function Get-TdShellValue {
    <# The few things we use from the value of such an event. The value itself is never sent: the one of the QR code holds the IDs of the computer. Numbers that name a computer and addresses are taken out of the message too. #>
    param([string]$Value)
    $j = $null; if ($Value -match '^\s*\{') { try { $j = $Value | ConvertFrom-Json; if ((Get-TdProp $j 'data') -is [string]) { $j = $j.data | ConvertFrom-Json } } catch { $j = $null } }
    $say = if ($j) { [string](Get-TdProp $j 'message' '') } elseif ($Value -match '^[\w .,:''()-]{1,200}$') { $Value } else { '' }          # one of them is a plain sentence
    $say = (($say -replace '^(BootstrapStatus|AutopilotWhiteGlove): *') -replace $script:GuidPattern, '***') -replace '\S+@\S+', '***'
    $n = [long]0; $code = ''; $raw = [string](Get-TdProp $j 'errorCode' '')
    if ([long]::TryParse($raw, [ref]$n)) { if ($n) { $code = '0x{0:X8}' -f ($n -band 4294967295) } } elseif ($raw -match '^0x[0-9A-Fa-f]{1,8}$') { $code = $raw }
    $took = [double]0          # Windows works this out from the clock, so it is nonsense when the clock was set in between
    [void][double]::TryParse([string](Get-TdProp $j 'ElapsedTimeMilliseconds' ''), 'Float', [Globalization.CultureInfo]::InvariantCulture, [ref]$took)
    [pscustomobject]@{ Message = (Limit-TdText $say 150).TrimEnd('. '); Code = $code; Result = $(if ([string](Get-TdProp $j 'Result' '') -match '^[A-Za-z]{1,30}$') { $Matches[0] } else { '' }); Seconds = $(if ($took -ge 1000 -and $took -lt 86400000) { [int][Math]::Floor($took / 1000) } else { 0 }); Part = $(if ($say -match '\b(DevicePreparation|DeviceSetup|AccountSetup)Category\b') { $Matches[0] } else { '' }) }
}

function Read-TdShellEvent {
    <# The events with a name we use, after this number. Goes back from the newest one and stops at the number, so it is quick. The time never counts: the clock can be hours wrong during setup, and a computer can be off for weeks after Reseal. Throws when the log cannot be read or is switched off. #>
    param([long]$After)
    if (-not (New-Object Diagnostics.Eventing.Reader.EventLogConfiguration $script:ShellLog).IsEnabled) { throw 'The log is switched off.' }
    $q = New-Object Diagnostics.Eventing.Reader.EventLogQuery $script:ShellLog, 'LogName', "*[System[($(@($script:ShellIds | ForEach-Object { "EventID=$_" }) -join ' or '))]]"; $q.ReverseDirection = $true
    $r = New-Object Diagnostics.Eventing.Reader.EventLogReader $q; $last = $After; $found = @()
    try {
        for ($n = 0; $n -lt $script:MaxShellRead; $n++) {
            $e = $r.ReadEvent(); if (-not $e) { break }
            try {
                if ($e.RecordId -le $After) { break }; if ($e.RecordId -gt $last) { $last = $e.RecordId }
                $name = [string]$e.Properties[0].Value; if (-not (Get-TdShellWhat $name)) { continue }
                $found += [pscustomobject]@{ RecordId = [long]$e.RecordId; LogName = $script:ShellLog; ProviderName = $e.ProviderName; Id = [int]$e.Id; Level = [int]$e.Level; TimeUtc = $e.TimeCreated.ToUniversalTime(); Name = $name; Value = $(if ($e.Properties.Count -gt 1) { [string]$e.Properties[1].Value } else { '' }) }
            } finally { $e.Dispose() }
        }
    } finally { $r.Dispose() }
    [pscustomobject]@{ Last = $last; Events = @($found | Sort-Object RecordId) }
}

function Get-TdShellReason {
    <# Why pre-provisioning failed, in plain words, from what was collected in Seen (why:...). Starts with a colon or a space, and can be empty. #>
    param([hashtable]$Seen)
    # Each code right behind its own step. Without a step only when there is one code, so it is clear which one.
    $one = @($Seen.Keys -like 'why:code:*' | ForEach-Object { $Seen[$_] } | Select-Object -Unique); $one = if ($one.Count -eq 1) { [string]$one[0] }; $code = if ($one) { " (error $one)" }
    $in = @(([string]$Seen['why:steps']) -split ',' | Where-Object { $_ }); $in = @($in | Where-Object { $_ -ne 'Apps' }) + @($in -eq 'Apps')          # the apps last: the relay takes "failed at the apps" for the only step, and the count behind it is about them
    $steps = @($in | ForEach-Object { "$(if ($script:ShellSteps[$_]) { $script:ShellSteps[$_] } else { $_ })$(if ($Seen["why:code:$_"]) { " (error $($Seen["why:code:$_"]))" })" }); $took = [int]$Seen['why:took']
    $say = if ($Seen['why:part']) { "$($Seen['why:part']) failed$(if ($steps.Count) { " at $($steps -join ' and ')" } else { $code })$(if ($Seen['why:count']) { ", $($Seen['why:count'])" })" } elseif ($Seen['why:text']) { "$($Seen['why:text'])$(if ($Seen['why:code:text']) { " (error $($Seen['why:code:text']))" })" } elseif ($one) { "error $one" }
    $time = if ($took) { "after $([Math]::Floor($took / 60)) min $($took % 60) s" }
    "$(if ($say) { ": $say$(if ($time) { ", $time" })" } elseif ($time) { " $time" })"
}

function Get-TdShellFact {
    <# Pre-provisioning and the parts of the setup screen, as Windows itself wrote them down, each with Windows' own time.
       Seen keeps the number of the last event (shellat) and how far pre-provisioning is (shellstate: started, again, done, failed, resealed). So each event is read once, also after a restart,
       and what Windows says in three events becomes one line. The relay knows these lines by the start of their key, like win:pre:done.
       A red screen takes Windows about 8 seconds and several events. What they say is collected (why:...) and goes out as one line, with the time of the event that says it failed:
       as soon as the result is there, and otherwise 6 seconds after that event, or 10 after a part of the setup screen failed. #>
    param([Parameter(Mandatory)][hashtable]$Seen, [string[]]$Only = $script:EventLogs)
    $facts = [ordered]@{}; if ($script:ShellLog -notin $Only) { return $facts }
    $after = [long]$Seen['shellat']; $newest = $script:EventMark[$script:ShellLog]; if ($newest -gt 0 -and $newest -lt $after) { $after = 0 }          # the log was cleared and counts from 1 again
    try { $new = Read-TdShellEvent $after } catch {
        if ($Seen['why:fail']) { $script:ShellHold = $script:Clock.Elapsed.TotalSeconds + 5 }
        $facts['win:pre:unread'] = 'The log where Windows writes about pre-provisioning could NOT be read.'; return $facts
    }
    $Seen['shellat'] = $new.Last
    # Of the value only the parts we know: the whole of it can hold the IDs of the computer.
    $own = { param($Name, $V) "$Name$(if ($V.Message -and $V.Message -ne $Name) { " | $($V.Message)" })$(if ($V.Code) { " | errorCode $($V.Code)" })$(if ($V.Result) { " | Result $($V.Result)" })" }
    $add = { param($Key, $Text, $TimeUtc = $e.TimeUtc, $Raw = (New-TdEventRaw $e (& $own $e.Name $v))) $facts[$Key] = $Text; $script:FactTime[$Key] = $TimeUtc; $script:FactExact[$Key] = $true; $script:FactRaw[$Key] = $Raw }
    $forget = { foreach ($k in @($Seen.Keys -like 'why:*')) { $Seen.Remove($k) }; $script:ShellHold = 0 }
    $fail = { param($How) $Seen['why:fail'] = "$($e.RecordId) $($e.TimeUtc.Ticks) $How"; $Seen['why:own'] = & $own $e.Name $v }          # how: part (the red screen is still to come) or screen
    $red = { $id, $ticks, $null = $Seen['why:fail'] -split ' '; & $add "win:pre:failed:$id" "Windows says pre-provisioning FAILED (red screen)$(Get-TdShellReason $Seen)." (New-Object DateTime ([long]$ticks), ([DateTimeKind]::Utc)) (New-TdEventRaw ([pscustomobject]@{ Id = 62407; RecordId = [long]$id; ProviderName = 'Microsoft-Windows-Shell-Core'; TimeUtc = (New-Object DateTime ([long]$ticks), ([DateTimeKind]::Utc)) }) $Seen['why:own']); $Seen['shellstate'] = 'failed'; $Seen['wasred'] = 'yes'; . $forget }
    foreach ($e in $new.Events) {
        $what = Get-TdShellWhat $e.Name; if (-not $what) { continue }
        if ($what -eq 'started') { $id = "$($e.RecordId) $($e.TimeUtc.Ticks)"; if ($Seen['shellstart'] -eq $id) { continue }; $Seen['shellstart'] = $id }          # the same start read twice is not a new try
        $v = Get-TdShellValue $e.Value; $part = if ($v.Part) { $script:ScreenParts[$v.Part] }
        if ($Seen['why:fail'] -and ($what -eq 'started' -or ($what -eq 'part' -and $Seen['why:fail'] -like '* screen'))) { . $red }          # the next try began already
        $state = [string]$Seen['shellstate']; $over = $state -in 'done', 'failed', 'resealed'
        if ($what -eq 'started' -or ($what -eq 'part' -and $state -eq 'failed')) {
            if ($state -ne 'started') {
                # A new try, maybe after a red screen. Its parts are said again. The registry can still hold the end of the last try: see Update-TdSetupLog.
                . $forget; $script:ScreenSince = @{}
                foreach ($p in $script:ScreenParts.Keys) { $k = "screen:$p.Status"; if ($Seen[$k]) { $Seen["old$k"] = $Seen[$k]; $Seen.Remove($k) }; $Seen.Remove("screenstart:$p") }
                # Without Windows' own start it is only known that the screen runs again. It can also be a normal setup, after somebody left the red screen.
                if ($what -eq 'started') { $Seen['shellstate'] = 'started'; & $add "win:pre:started:$($e.RecordId)" 'Pre-provisioning started.' }
                else { $Seen['shellstate'] = 'again'; & $add "win:pre:again:$($e.RecordId)" 'The setup screen started again after the red screen.' }
            }
            if ($what -eq 'started') { . $forget; continue }          # also when the try before ended without a red screen
        }
        if ($what -like 'part*') {
            if ($what -eq 'partdone' -and -not $Seen['why:part']) { foreach ($k in @($Seen.Keys -match '^why:(code|steps|count)')) { $Seen.Remove($k) } }          # it went on after that, so the red screen is not about it
            # The end has the same key as the one from the registry, so it is said once.
            if ($part -and $what -eq 'part') { & $add "screenstart:$($v.Part)" "Setup screen, ${part}: started." }
            elseif ($part) { $Seen.Remove("oldscreen:$($v.Part).Status"); & $add "screen:$($v.Part).Status" "Setup screen, ${part}: $(if ($what -eq 'partdone') { 'finished' } else { 'FAILED' })." }
            # The setup screen of a normal Autopilot uses the same log, so a part that failed only counts while pre-provisioning is going on.
            if ($what -eq 'partfailed' -and $state -in 'started', 'again' -and -not $Seen['why:part']) { $Seen['why:part'] = $part; if ($state -eq 'started' -and -not $Seen['why:fail']) { . $fail 'part' } }
            continue
        }
        if ($what -like 'why*') {
            if ($over) { continue }
            if ($what -eq 'whycode') { if ($v.Code -and -not $Seen['why:part']) { $k = @($script:ShellCodes.Keys | Where-Object { $e.Name -match $_ })[0]; $Seen["why:code:$(if ($k) { $script:ShellCodes[$k] })"] = $v.Code } }          # the line names the first part that failed, so a code of a later part is not for it
            elseif ($what -eq 'whystep') { if ($v.Message -match '\.(\w+)Subcategory; state = failed$' -and ",$($Seen['why:steps'])," -notlike "*,$($Matches[1]),*") { $Seen['why:steps'] = "$($Seen['why:steps']),$($Matches[1])".Trim(',') } }
            elseif ($e.Name -match 'Monitoring ([a-z ]+) from .+ Expected (\d+) .+ only (\d+)' -and (-not $Seen['why:count'] -or $Matches[1] -eq 'apps')) { $Seen['why:count'] = "$($Matches[3]) of $($Matches[2]) $(if ($Matches[1] -eq 'apps') { 'installed' } else { 'done' })" }
            continue
        }
        if ($what -eq 'result') {
            if (-not $v.Result) { continue }          # the code from before the start has none
            if ($v.Result -eq 'Success') { if ($v.Seconds) { & $add "win:pre:took:$($e.RecordId)" "Windows measured $([Math]::Floor($v.Seconds / 60)) min $($v.Seconds % 60) s for pre-provisioning." }; $what = 'done' }
            elseif (-not $over) { $Seen['why:took'] = $v.Seconds; if ($Seen['why:fail'] -notlike '* screen') { . $fail 'screen' }; . $red; continue }          # the last thing Windows says about it
        }
        if ($what -eq 'error') { if ($e.Value -notmatch 'failure page because') { continue }; $what = 'failed' }          # the same name is used for trouble with something small
        if ($what -eq 'failed') {
            if ($over) { continue }
            if ($e.Name -like '*_FailedDueTo*') { $Seen['why:text'] = $v.Message; if ($v.Code -and -not $Seen['why:part']) { $Seen['why:code:text'] = $v.Code } }
            if ($Seen['why:fail'] -notlike '* screen') { . $fail 'screen' }; continue
        }
        if ($state -eq $what -or ($what -eq 'done' -and $state -eq 'resealed')) { continue }
        . $forget; $Seen['shellstate'] = $what
        & $add "win:pre:${what}:$($e.RecordId)" $(if ($what -eq 'done') { 'Windows says pre-provisioning succeeded (green screen).' } else { 'Reseal was pressed.' })
    }
    if ($Seen['why:fail']) {
        $tick = $script:Clock.Elapsed.TotalSeconds
        if ($script:ShellDue.For -ne $Seen['why:fail']) {
            $null, $ticks, $how = $Seen['why:fail'] -split ' '; $most = if ($how -eq 'screen') { 6 } else { 10 }
            $script:ShellDue = @{ For = $Seen['why:fail']; At = $tick + [Math]::Max(0, [Math]::Min($most, $most - ([DateTime]::UtcNow.Ticks - [long]$ticks) / 1e7)) }
        }
        if ($tick -ge $script:ShellDue.At) { . $red } else { $script:ShellHold = $script:ShellDue.At }
    }
    $facts
}

# ---------------------------------------------------------------- every warning and error Windows writes about setup
function Read-TdTrouble {
    <# The warnings, errors and critical events of one log after this number, oldest first. Since is only for the very first look: everything from the first event after it on, by number, so a clock that was set back in between hides nothing. Throws when the log cannot be read. #>
    param([string]$Log, [long]$After, [DateTime]$Since = [DateTime]::MinValue)
    if (-not (New-Object Diagnostics.Eventing.Reader.EventLogConfiguration $Log).IsEnabled) { throw 'The log is switched off.' }
    $q = New-Object Diagnostics.Eventing.Reader.EventLogQuery $Log, 'LogName', '*[System[(Level=1 or Level=2 or Level=3)]]'; $q.ReverseDirection = $true
    $r = New-Object Diagnostics.Eventing.Reader.EventLogReader $q; $last = $After; $found = @()
    try {
        for ($n = 0; $n -lt $script:MaxShellRead; $n++) {
            $e = $r.ReadEvent(); if (-not $e) { break }
            try {
                if ($e.RecordId -le $After) { break }; if ($e.RecordId -gt $last) { $last = $e.RecordId }
                $t = $e.TimeCreated.ToUniversalTime()
                $found += [pscustomobject]@{ RecordId = [long]$e.RecordId; LogName = $Log; ProviderName = $e.ProviderName; TimeUtc = $t; Id = [int]$e.Id; Level = [int]$e.Level; Values = @($e.Properties | ForEach-Object { $_.Value }); Message = $(try { [string]$e.FormatDescription() } catch { '' }) }
            } finally { $e.Dispose() }
        }
    } finally { $r.Dispose() }
    [pscustomobject]@{ Last = $last; Events = @(Select-TdFromStart $found $Since) }
}

function Select-TdFromStart {
    <# The events in the order Windows wrote them, from the first one that is not older than Since. When all are older the clock was wrong, and then all of them count. #>
    param([object[]]$Events = @(), [DateTime]$Since)
    $all = @($Events | Where-Object { $_ } | Sort-Object RecordId); $from = @($all | Where-Object { $_.TimeUtc -ge $Since })[0]
    $all | Where-Object { -not $from -or $_.RecordId -ge $from.RecordId }
}

function Get-TdTroubleWords {
    <# Windows' own words, cleaned and short. The codes are already in front of the line, so they are left out here. #>
    param([string]$Text, [string]$Area, [int]$Id)
    $t = $Text
    if ($Area -eq 'Device registration') { $t = ($t.Trim() -split '[\r\n]+')[0]; if ($Text -match '(?i)Server error(?: message)?: *([^\r\n]{3,})') { $t = "$($t.TrimEnd('. ')). $($Matches[1])" } }
    elseif ($Area -eq 'Microsoft Entra sign-in') { $t = $t -replace '(?s)\b(Logged at |Request: |Trace ID: |Exception of type ).*$' }
    $t = Get-TdRawText $t $Area -Id $Id
    $t = $t -replace "(?i)[,.;]? *\b(HRESULT|MS-CV|Correlation ?(?:ID|vector)[^:=]{0,25}|Status code|Exit code) *[:=] *(0x[0-9a-f]+|\*\*\*|[\w+/.-]*\w)", '' -replace '\b(Error|Result) *: *\(?(0x[0-9A-Fa-f]{8})\)? *', ''
    ($t -replace '\s+', ' ' -replace ' ([.,])', '$1' -replace '\.{2,}', '.').Trim(' .,:;')
}

function Test-TdNormalTrouble {
    <# Is this one of the events Windows also writes in a setup that goes well? The log, the number, every code in it and the words all have to fit. #>
    param([string]$Key, [string[]]$Codes = @(), [string]$Text, [hashtable]$Seen = @{})
    $ok = { param($c) @($script:NormalTrouble | Where-Object { $_[0] -eq $Key -and $_[1] -eq $c -and (-not $_[2] -or $Text -match $_[2]) -and $(switch ($_[3]) { 'nobody' { $Seen['nobody'] -eq 'yes' } 'open' { "$($Seen['bitlocker'])" -notmatch 'protection is on\.' } default { $true } }) }).Count -gt 0 }
    if ($Key -eq 'MDM454' -and $Text -match 'LocalUsersAndGroups|RecoveryPassword') { return $false }          # IT has to see these, whatever the code
    if (-not @($Codes).Count) { return (& $ok '') }; foreach ($c in $Codes) { if (-not (& $ok $c)) { return $false } }; $true
}

function Test-TdLapsWait {
    <# Was this error there because the computer is not joined yet? Windows refuses the settings for the password of the local administrator (LAPS) until it is, and says so itself: event 20000. 10068 and 10070: joined to Microsoft Entra ID, to Active Directory.
       Joined at or after the error: then it was waiting, however late we read it. Only the first time counts, because Windows could write it again.
       Without any of those, the list of joins in the registry decides. #>
    param([DateTime]$TimeUtc, [string]$Key = 'HKLM:\SYSTEM\CurrentControlSet\Control\CloudDomainJoin\JoinInfo')
    $now = $script:Clock.Elapsed.TotalSeconds
    $ask = { param([int[]]$Id, [switch]$Old) Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-LAPS/Operational'; Id = $Id } -MaxEvents 1 -Oldest:$Old -ErrorAction SilentlyContinue | Select-Object -First 1 }
    if (-not $script:LapsSaid -or $now -ge $script:LapsSaid.Until) { $script:LapsSaid = @{ Until = $now + 5; Last = (& $ask 20000, 10068, 10070); Join = (& $ask 10068, 10070 -Old) } }
    $e = $script:LapsSaid.Join; if ($e -and $e.TimeCreated.ToUniversalTime() -ge $TimeUtc) { return $true }
    $e = $script:LapsSaid.Last; if ($e) { return ($e.Id -eq 20000 -and [Math]::Abs(($TimeUtc - $e.TimeCreated.ToUniversalTime()).TotalMinutes) -lt 30) }
    -not @(Get-ChildItem -LiteralPath $Key -ErrorAction SilentlyContinue).Count
}

function Get-TdLapsPolicy {
    <# Are the LAPS settings of Intune on this computer, and where does the password go? Never the password or the name of the account. #>
    param([string]$Key = 'HKLM:\SOFTWARE\Microsoft\Policies\LAPS')
    $k = Get-Item -LiteralPath $Key -ErrorAction SilentlyContinue; if (-not $k -or -not $k.ValueCount) { return }
    "LAPS settings are in place. The password of the local administrator $(switch ([int]$k.GetValue('BackupDirectory', 0)) { 1 { 'is set to go to Microsoft Entra ID' } 2 { 'is set to go to Active Directory' } default { 'is not saved anywhere, because that is turned off' } })."
}

function Join-TdSetting {
    <# One line for settings that had the same problem. How: MDM454, AP100, or name for any event that only differs in one name between quotes (Code is then the start of the line, and Result the words with '...' for the name). Tail: the code and what Windows says about it. Each setting has a path (p) or only the part of Windows it belongs to (a). #>
    param([string]$How, [string]$Level, [string]$Code, [string]$Result, [bool]$Normal, [object[]]$Settings)
    $n = @($Settings).Count; $usual = if ($Normal) { ' This can also come in a setup that goes well.' }; $last = { param($p) ([string]$p).TrimEnd('/') -replace '^.*/(?=[^/.])' }
    $names = @($Settings | Where-Object { $_.p } | ForEach-Object { & $last $_.p } | Select-Object -Unique); $first = if ($names.Count) { " First: $(@($names | Select-Object -First 4) -join ', ')$(if ($names.Count -gt 4) { ' and more' })." }
    if ($How -eq 'AP100') { if ($n -eq 1) { return "Autopilot: the profile has no value for $($names[0]) ($Level).$usual" } else { return "Autopilot: the profile has no value for $n settings ($Level).$usual$first" } }
    if ($How -like '*name') {
        if ($n -eq 1) { return "${Code}: $(([regex]'(?<=[''"])\.\.\.(?=[''"])').Replace($Result, [string]$Settings[0].p.Replace('$', '$$'), 1))." }
        if ($How -eq 'DG1508name') { return "Autopilot's own diagnosis in Windows did not know $n events that it looked at ($Level). This is only about that diagnosis, not about a step of the setup.$first" }
        return "$Code $n times, each with another name.$first $Result."
    }
    $why = @($(if ($Code) { "HRESULT $Code" } else { $Level }), $(if (-not $Normal) { $Result })) | Where-Object { $_ }; $tail = "($($why -join ', '))"; $said = if ($Normal -and $Result) { " $Result." }
    if ($n -eq 1) {
        $p = [string]$Settings[0].p; if ($p.Length -gt 80) { $p = ".../" + ($p.Substring($p.Length - 76) -replace '^[^/]*/') }          # the end is the name. The whole path is in the details
        return "A setting was not accepted by Windows: $(if ($p) { $p } else { "$($Settings[0].a), no path given" }) $tail.$usual$said"
    }
    "$n settings were not accepted by Windows, in $(@($Settings | ForEach-Object { $_.a } | Where-Object { $_ } | Select-Object -Unique) -join ', ') $tail.$usual$first"
}

function Get-TdTroubleLine {
    <# One warning or error as a sentence: plain words, then what Microsoft support asks for (codes, status, correlation ID), then Windows' own words. A long line loses its end first.
       Key is the same for an event that repeats itself. #>
    param([string]$Log, $Event, [hashtable]$Seen = @{})
    $a = $script:ErrorLogs[$Log]; $ap = $a.Area -eq 'Autopilot'; $msg = [string]$Event.Message; $codes = @(); $facts = @()
    # Codes and IDs are taken from everything the event has, but never from what a setting is set to. In another language there is no label to find it by, so then only the last code counts.
    $values = @($Event.Values); $open = $msg
    if ($a.Area -eq 'Device management') {
        $open = Hide-TdSettingValue $msg $Event.Id
        if ($open -ne $msg) { $values = @(); if ($open -notmatch '\bResult *:') { $open = if ($msg -match '\((0x[0-9A-Fa-f]{8})\)[^()]*\z') { $Matches[1] } } }
    }
    $all = ((@($values | ForEach-Object { [string]$_ }) + $open) -join "`n") -replace '\\"', '"'
    foreach ($v in $values) { if ($v -is [int] -or $v -is [uint32] -or $v -is [long]) { $n = [long]$v; if ($n -lt 0 -or ($n -ge 2147483648 -and $n -le 4294967295)) { $codes += '0x{0:X8}' -f ($n -band 4294967295) } } }
    foreach ($m in [regex]::Matches($all, '\b0x([0-9A-Fa-f]{8})(?![0-9A-Fa-f])')) { $codes += "0x$($m.Groups[1].Value.ToUpperInvariant())" }
    $codes = @($codes | Where-Object { $_ -ne '0x00000000' } | Select-Object -Unique -First 2)
    $name = if ($all -match '"ErrorCode"\s*:\s*"([\w.-]{1,60})"' -or $all -match '\b(AADSTS\d{4,8})\b') { $Matches[1] }
    $status = if ($all -match '(?i)\b(?:status code|http ?status(?: code)?|request status|response code) *[:=]? *(\d{3})\b') { $Matches[1] } elseif ($ap -and $Event.Id -in 826, 831, 834, 840, 842) { @($values | Where-Object { "$_" -match '^[1-5]\d\d$' })[0] }
    if ($name) { $facts += $name }; foreach ($c in $codes) { $facts += "$(if ($ap -or $a.Area -eq 'Device management') { 'HRESULT' } else { 'code' }) $c" }; if ($status) { $facts += "status $status" }
    # These two name one request, not a person or a computer. Microsoft finds its own log of that request with them.
    if ($ap -and $all -cmatch '(?<![\w+/=.-])([A-Za-z0-9+/]{16,22}(?:\.\d{1,5}){1,6})(?![\w+/=-])') { $facts += "MS-CV $($Matches[1])" }
    if ($open -match "(?i)\b(?:correlation|server request|client request|activity) ?id[^:=\r\n]{0,25}[:=] *\{?($script:GuidPattern)") { $facts += "correlation ID $($Matches[1])" }
    elseif ($a.Id -eq 'AAD' -and $Event.Id -ne 1263) { $g = @($Event.Values | Where-Object { "$_" -match "^\{?$script:GuidPattern\}?$" })[0]; if ($g) { $facts += "correlation ID $("$g".Trim('{}'))" } }
    $level = switch ($Event.Level) { 1 { 'critical error' } 3 { 'warning' } default { 'error' } }
    $server = if ($all -match '"(?:ErrorMessage|message)"\s*:\s*"([^"]{3,})"') { $Matches[1] }
    $words = if ($server) { Get-TdTroubleWords $server 'Autopilot' } else { Get-TdTroubleWords $msg $a.Area $Event.Id }
    $plain = $script:TroubleNames["$($a.Id)$($Event.Id)"]
    $usual = Test-TdNormalTrouble "$($a.Id)$($Event.Id)" @(@($name) + $codes | Where-Object { $_ }) $msg $Seen; $normal = if ($usual) { ' This can also come in a setup that goes well.' }
    # Some events name one setting each, and come a dozen at a time. Get-TdTroubleFact says those together.
    $set = $null
    if ("$($a.Id)$($Event.Id)" -eq 'MDM454') {
        $path = if ($msg -match 'CSP URI: \((.+?)\)' -or $all -match '(?<![\w/.])(\./(?:Device|User|Vendor)/[^\s),;"'']+)') { Hide-TdPerson (Limit-TdText (Get-TdSafeSetting $Matches[1]) 200) }; $part = if ($msg -match 'CSP Name: \(([\w.-]{1,60})\)') { $Matches[1] }
        $result = if ($msg -match '(?s)\bResult: *\((.+)\)\W*$') { (Limit-TdText ((Get-TdRawText $Matches[1] 'Device management') -replace '(?i)Unknown Win32 Error code:?|\(?0x[0-9a-f]{8}\)?' -replace '\s+', ' ') 60).Trim(' .,:;') }
        if ($path -or $part) { $set = @{ How = 'MDM454'; Code = "$($codes[0])"; Result = "$result"; p = "$path"; a = $(if ($part) { $part } elseif ($path -match '/(\w+)/Config/|/MSFT/(\w+)') { @($Matches[1], $Matches[2] | Where-Object { $_ })[0] } else { '' }) } }
    } elseif ("$($a.Id)$($Event.Id)" -eq 'AP100' -and $msg -match 'policy \[(\w{1,80})\] not found') { $set = @{ How = 'AP100'; Code = ''; Result = ''; p = $Matches[1]; a = '' } }
    elseif ($words -and -not $plain -and -not $usual -and -not $server -and "$facts" -notmatch 'MS-CV|correlation') {          # the same words with another name each time. A number for support would get lost
        $q = [regex]::Matches($words, '(?<!\w)([''"])([\w.-]{2,80})\1(?!\w)')
        if ($q.Count -eq 1) { $q = $q[0].Groups[2]; $set = @{ How = "$($a.Id)$($Event.Id)name"; Code = "$($a.Area) reported $(if ($level -eq 'error') { 'an' } else { 'a' }) $level$(if ($facts.Count) { " ($($facts -join ', '))" })"; Result = $words.Remove($q.Index, $q.Length).Insert($q.Index, '...'); p = $q.Value; a = '' } }
    }
    if ($set) { $set.Level = $level; $set.Normal = [bool]$usual; $set.Group = "$($a.Id)$($Event.Id):$($codes -join ','):$([int]$set.Normal)$(if ($set.a -eq 'LAPS') { ':LAPS' } elseif ($set.How -like '*name') { ":$((Get-TdTextHash "$($set.Code)$($set.Result)").Substring(0, 12))" })" }
    $text = if ($set) { Join-TdSetting $set.How $level $set.Code $set.Result $set.Normal @($set) }
        elseif ($plain) { "$plain ($((@($level) + $facts) -join ', ')).$normal$(if ($words -and $server) { " $words." })" }
        elseif ($normal) { "$($a.Area) wrote $(if ($level -eq 'error') { 'an' } else { 'a' }) $level$(if ($facts.Count) { " ($($facts -join ', '))" }).$normal$(if ($words) { " $words." })" }
        else { "$($a.Area) reported $(if ($level -eq 'error') { 'an' } else { 'a' }) $level$(if ($facts.Count) { " ($($facts -join ', '))" })$(if ($words) { ": $words" })." }
    # One number is used for many things, like every policy that fails, so the words count too. Not the numbers, IDs and times in them, because those differ each time. In another language the cleaned words can be empty; a fingerprint of the original stays on this computer.
    $same = $(if ($set) { "$($set.a) $($set.p) " } else { '' }) + (($(if ($words) { $words } else { $msg }) -replace $script:GuidPattern, '#' -creplace '(?<![\w+/=.-])[A-Za-z0-9+/]{16,22}(?:\.\d{1,5}){1,6}', '#') -replace '(?i)0x[0-9a-f]+|\d+', '#' -replace '\s+', ' ')
    $same = $same.ToLowerInvariant()          # a setting counts with its whole path, also the numbers in it
    [pscustomobject]@{ Text = $text; Set = $set; Key = "$($a.Id):$($Event.Id):$((@($name) + $codes | Where-Object { $_ }) -join ','):$((Get-TdTextHash $same).Substring(0, 12))" }
}

function Get-TdSettingGroup {
    <# One line for each group of settings that had the same problem, when no more of them are coming. Takes the group out of Seen. Now: do not wait, because nobody looks again. #>
    param([Parameter(Mandatory)][hashtable]$Seen, [DateTime]$NowUtc = [DateTime]::UtcNow, [switch]$Now)
    foreach ($g in @($Seen.Keys -like 'grp:*')) {
        $in = @($Seen[$g] | Where-Object { $_ }); $wait = { param($Ticks, $Max) $s = ($NowUtc.Ticks - [long]$Ticks) / 1e7; $s -ge 0 -and $s -lt $Max }          # a clock that was set back never makes it wait
        if (-not $Now) { if ((& $wait $in[-1].t 5) -and (& $wait $Seen["since$g"] 10)) { continue }; if ($Seen["at$g"] -and (& $wait $Seen["at$g"] 60)) { continue } }
        $h = @($Seen["how$g"]); $f = "err:$($g):$($in[0].n)"; $text = Join-TdSetting $h[0] $h[1] $h[2] $h[3] ($h[4] -eq '1') $in
        # The first event as Windows wrote it, and the number and the setting of each other one, to find it in the log.
        $raw = $in[0].raw; if ($raw -and $in.Count -gt 1) { $raw.text = Limit-TdText "$(Limit-TdText $raw.text 450) | The same with: $(@($in | Select-Object -Skip 1 | ForEach-Object { "record $($_.n) $(if ($_.p) { $_.p } else { $_.a })" }) -join '; ')" 1000 }
        [pscustomobject]@{ Key = $f; Text = $text; TimeUtc = (New-Object DateTime ([long]$in[0].t), ([DateTimeKind]::Utc)); Source = $h[5]; Raw = $raw }
        $Seen["at$g"] = [string]$NowUtc.Ticks; $Seen["all$g"] = Limit-TdText $text 230; $Seen.Remove($g); $Seen.Remove("since$g")
    }
}

function Get-TdTroubleFact {
    <# Every warning, error and critical event of the logs in $script:ErrorLogs, with Windows' own time. Seen keeps the number of the last event of each log (errat:...), so what was written
       while Touchdown or the computer was off is read at the next start, and nothing is said twice.
       The same event with the same code is said once. After that only when it was seen 10 times, 100 times and so on, and not in the first 5 minutes.
       Settings that had the same problem are kept apart here, but they come in one line. That waits until no more came for 5 seconds, 10 at most, and comes once a minute. #>
    param([DateTime]$Since, [Parameter(Mandatory)][hashtable]$Seen, [string[]]$Only = $script:EventLogs, [DateTime]$NowUtc = [DateTime]::UtcNow, [switch]$Now)          # Now: setup is over, so a group of settings does not wait for more
    $facts = [ordered]@{}; $joinFirst = 'The local administrator password settings (LAPS) wait until the computer is joined to Microsoft Entra ID.'
    $add = { param($Key, $Text, $TimeUtc, $Source) $facts[$Key] = $Text; $script:FactTime[$Key] = $TimeUtc; $script:FactExact[$Key] = $true; $script:FactSource[$Key] = $Source; $script:FactQuiet[$Key] = $true }          # quiet: the same error again and again is no progress
    foreach ($log in @($script:ErrorLogs.Keys | Where-Object { $_ -in $Only })) {
        $a = $script:ErrorLogs[$log]; $after = [long]$Seen["errat:$($a.Id)"]; $newest = $script:EventMark[$log]; if ($newest -gt 0 -and $newest -lt $after) { $after = 0 }          # the log was cleared and counts from 1 again
        try { $new = if ($Seen.ContainsKey("errat:$($a.Id)")) { Read-TdTrouble $log $after } else { Read-TdTrouble $log $after $Since } } catch {
            # Once can be bad luck, so it is tried again soon. Only the second time it is said.
            if ($a.Must) { $n = $Seen["bad:$($a.Id)"] = 1 + [int]$Seen["bad:$($a.Id)"]; if ($n -lt 2) { $script:EventMark.Remove($log); continue }
                $k = "win:unread:$($a.Id)"; $script:FactQuiet[$k] = $true; $facts[$k] = "The log where Windows writes about this could NOT be read: $($a.Area). Its warnings and errors are missing here."; $script:FactSource[$k] = "Event Viewer $log" }
            continue
        }
        if ([int]$Seen["bad:$($a.Id)"] -ge 2) { $k = "win:unread:$($a.Id)"; $script:FactQuiet[$k] = $true; $facts[$k] = "The log where Windows writes about this can be read again: $($a.Area)."; $script:FactSource[$k] = "Event Viewer $log" }; $Seen.Remove("bad:$($a.Id)")
        $Seen["errat:$($a.Id)"] = $new.Last
        foreach ($e in $new.Events) {
            if (($a.Id -eq 'MDM' -and $e.Id -eq 404) -or $e.Message -match 'FakePolicy') { continue }          # 404 has its own line, with the setting: see Get-TdWindowsFact
            # The same event often comes a dozen times, and putting one into words takes long. So a line is kept for as long as what it depends on is the same.
            $same = "$($a.Id) $($e.Id) $($e.Level) $($Seen['nobody']) $($Seen['bitlocker']) $(@($e.Values) -join '|') $($e.Message)"; $line = $script:LineKnown[$same]
            if (-not $line) { if ($script:LineKnown.Count -ge 300) { $script:LineKnown = @{} }; $line = $script:LineKnown[$same] = Get-TdTroubleLine $log $e $Seen }
            $k = "rep:$($line.Key)"; $source = "Event Viewer $log, event $($e.Id)"
            if ($line.Set -and $line.Set.a -eq 'LAPS' -and $line.Set.Code -eq '0x86000011' -and (Test-TdLapsWait $e.TimeUtc)) {          # no error yet, and the same one after joining is
                if (-not $Seen['lapswait']) { $Seen['lapswait'] = 'yes'; & $add 'err:lapswait' $joinFirst $e.TimeUtc $source; $script:FactRaw['err:lapswait'] = New-TdEventRaw $e (Get-TdRawText $e.Message $a.Area -Id $e.Id) }; continue
            }
            if (-not $Seen[$k]) {
                $raw = New-TdEventRaw $e (Get-TdRawText $e.Message $a.Area -Id $e.Id); $s = $line.Set
                if ($s) {
                    $g = "grp:$($s.Group)"; if (-not @($Seen[$g]).Count -or -not $Seen[$g]) { $Seen[$g] = @(); $Seen["since$g"] = [string]$NowUtc.Ticks }
                    $Seen[$g] = @($Seen[$g]) + @{ t = [string]$e.TimeUtc.Ticks; n = $e.RecordId; p = $s.p; a = $s.a; raw = $(if (-not @($Seen[$g]).Count) { $raw }) }
                    $Seen["how$g"] = @($s.How, $s.Level, $s.Code, $s.Result, [string][int]$s.Normal, $source); $Seen["in$k"] = $s.Group
                } else { $f = "err:$($a.Id):$($e.Id):$($e.RecordId)"; & $add $f $line.Text $e.TimeUtc $source; $script:FactRaw[$f] = $raw }
                $Seen[$k] = "1|1|$($e.TimeUtc.Ticks)|$($e.TimeUtc.Ticks)|0|$($e.TimeUtc.AddMinutes(5).Ticks)|$source"; $Seen["say$k"] = Limit-TdText $line.Text 230; continue
            }
            $p = $Seen[$k] -split '\|'; $p[0] = [long]$p[0] + 1; $p[3] = [Math]::Max([long]$p[3], $e.TimeUtc.Ticks); $Seen[$k] = $p -join '|'
        }
    }
    foreach ($x in @(Get-TdSettingGroup $Seen $NowUtc -Now:$Now)) { & $add $x.Key $x.Text $x.TimeUtc $x.Source; $script:FactRaw[$x.Key] = $x.Raw }
    foreach ($k in @($Seen.Keys -like 'rep:*')) {          # seen, said, first, last, not used, not before, source
        $p = $Seen[$k] -split '\|'; if ([long]$p[0] -lt 10) { continue }; $step = [Math]::Pow(10, [Math]::Floor([Math]::Log10([long]$p[0]) + 1e-9)); if ([long]$p[1] -ge $step -or $NowUtc.Ticks -lt [long]$p[5]) { continue }
        $g = $Seen["in$k"]; if ($g) { if ($Seen["grp:$g"]) { continue }; if ([long]$Seen["rep$g"] -ge $step) { $p[1] = $p[0]; $Seen[$k] = $p -join '|'; continue }; $Seen["rep$g"] = [string]$step }          # one line for all settings with this problem
        $from = (New-Object DateTime ([long]$p[2]), ([DateTimeKind]::Utc)).ToLocalTime(); $to = New-Object DateTime ([long]$p[3]), ([DateTimeKind]::Utc)
        & $add "err:again:$($p[0]):$k" "Seen $($p[0]) times since $(Format-TdTime $from $(if ($from.Date -eq $NowUtc.ToLocalTime().Date) { 'HH:mm' } else { 'yyyy-MM-dd HH:mm' })) (computer time): $(if ($g -and $Seen["allgrp:$g"]) { $Seen["allgrp:$g"] } else { $Seen["say$k"] })" $to $p[6]
        $p[1] = $p[0]; $Seen[$k] = $p -join '|'
    }
    $facts
}

# ---------------------------------------------------------------- the computer itself
function Get-TdModelName {
    <# "Contoso" and "Book 5" is "Contoso Book 5". Many models have the maker in front already: "HP" and "HP EliteBook 840" is "HP EliteBook 840". The relay has the same rules. #>
    param([string]$Maker, [string]$Model)
    $Maker = $Maker.Trim(); $Model = $Model.Trim(); $short = $Maker -replace '[, ]+(inc|corp|corporation|co|ltd|limited|gmbh)\b.*$'
    if ($short -and $Model -match "^$([regex]::Escape($short))(?![\w-])") { $Model } else { "$Maker $Model".Trim() }
}

function Get-TdDiskFact {
    <# What BitLocker says about the Windows disk. Only for administrators: without those rights Windows takes 5 seconds to say no. #>
    $d = Get-CimInstance -Namespace root\cimv2\Security\MicrosoftVolumeEncryption -ClassName Win32_EncryptableVolume -Filter "DriveLetter='$env:SystemDrive'" -ErrorAction Stop
    switch ([int]$d.ConversionStatus) { 1 { "Disk encryption (BitLocker): done$(if ($d.ProtectionStatus -eq 1) { ', protection is on' } else { ', protection is not on yet' })." } 2 { 'Disk encryption (BitLocker): encrypting now.' } 0 { 'Disk encryption (BitLocker): not encrypted yet.' } default { 'Disk encryption (BitLocker): paused.' } }
}

function Get-TdComputerFact {
    <# Hardware, security, network and health. Slow to ask, so once a minute is enough. A part that fails is left out. #>
    param([DateTime]$NowUtc = [DateTime]::UtcNow, [switch]$Again)      # Again: skip what cannot change
    $admin = (New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)      # without rights the two security questions stall for 5 seconds
    $facts = [ordered]@{}; $try = { param($Do) try { & $Do } catch { } }
    . $try {
        $v = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'; $facts['windows'] = "Windows: $($v.EditionID) $($v.DisplayVersion), build $($v.CurrentBuildNumber).$($v.UBR)."
    }
    if (-not $Again) { . $try {
        $c = Get-CimInstance Win32_ComputerSystem; $p = Get-ItemProperty 'HKLM:\HARDWARE\DESCRIPTION\System\CentralProcessor\0'
        $facts['hardware'] = Format-TdText 'Computer: {0}, {1:N0} GB memory, {2}.' (Get-TdModelName $c.Manufacturer $c.Model), ($c.TotalPhysicalMemory / 1GB), (($p.ProcessorNameString -replace '\s+', ' ').Trim())
    } }
    if ($admin -and -not $Again) { . $try { $t = Get-CimInstance -Namespace root\cimv2\Security\MicrosoftTpm -ClassName Win32_Tpm -ErrorAction Stop; if ($t) { $facts['tpm'] = "Security chip (TPM): version $(($t.SpecVersion -split ',')[0]), $(if ($t.IsEnabled_InitialValue -and $t.IsActivated_InitialValue) { 'on' } else { 'NOT ready' })." } else { $facts['tpm'] = 'Security chip (TPM): NOT found.' } } }
    . $try { $s = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State' -ErrorAction Stop; $facts['secureboot'] = "Secure Boot is $(if ($s.UEFISecureBootEnabled) { 'on' } else { 'OFF' })." }
    if ($admin) { . $try {
        $facts['bitlocker'] = Get-TdDiskFact
    } }
    . $try { $a = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Provisioning\Diagnostics\Autopilot' -ErrorAction Stop; $n = Get-TdProp $a 'DeploymentProfileName'; if ($n) { $facts['profile'] = "Autopilot profile: $n." } }
    . $try { if (@(Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\CloudDomainJoin\JoinInfo' -ErrorAction SilentlyContinue).Count) { $facts['join'] = 'The computer is joined to Microsoft Entra ID.' } elseif (-not $Again) { $facts['join'] = 'The computer is not joined to Microsoft Entra ID yet.' } }
    . $try { $facts['timezone'] = "Time zone: $((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\TimeZoneInformation').TimeZoneKeyName)." }
    . $try {
        $up = @([Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object { $_.OperationalStatus -eq 'Up' -and $_.NetworkInterfaceType -in 'Ethernet', 'Wireless80211' -and $_.GetIPProperties().GatewayAddresses.Count })
        $how = @($up | ForEach-Object { if ($_.NetworkInterfaceType -eq 'Wireless80211') { 'Wi-Fi' } else { 'cable' } } | Sort-Object -Unique)
        $facts['network'] = if ($how.Count) { "Network: connected by $($how -join ' and ')." } else { 'Network: NOT connected.' }
    }
    . $try { $x = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings\Connections' -ErrorAction Stop; $b = Get-TdProp $x 'WinHttpSettings'; $facts['proxy'] = "Proxy for Windows services: $(if ($b -and $b.Length -gt 8 -and ($b[8] -band 2)) { 'set' } else { 'none' })." }
    . $try { $s = Get-Service IntuneManagementExtension -ErrorAction Stop; $facts['imeservice'] = "Intune Management Extension service: $("$($s.Status)".ToLower() -replace '^(start|stop)pending$', '$1ing' -replace 'stoping', 'stopping')." }
    . $try { $o = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration' -ErrorAction Stop; $n = Get-TdProp $o 'VersionToReport'; if ($n) { $facts['office'] = "Microsoft 365 Apps are on the computer, version $n." } }
    . $try { $n = @(([ADSI]"WinNT://./$((New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-544').Translate([Security.Principal.NTAccount]).Value.Split('\')[-1]),group").Invoke('Members')).Count; $facts['admins'] = "Local administrators on this computer: $n." }
    . $try {
        $disk = New-Object IO.DriveInfo $env:SystemDrive; $free = $disk.AvailableFreeSpace / 1GB
        $facts['disk'] = if ($free -lt 5) { 'Disk space is LOW: less than 5 GB free.' } else { 'Disk space is fine: more than 5 GB free.' }
    }
    $facts
}

function Get-TdHelloPolicy {
    <# Whether a policy turns Windows Hello for Business on or off, and whose policy it is. The Intune part has the ID of the company in its address, so that is never in the line. #>
    param([string]$Intune = 'HKLM:\SOFTWARE\Microsoft\Policies\PassportForWork', [string]$Group = 'HKLM:\SOFTWARE\Policies\Microsoft\PassportForWork')
    $say = @(
        foreach ($k in @(1..4 | ForEach-Object { Get-TdKey $Intune $_ })) { $v = $k.GetValue('UsePassportForWork'); if ($null -ne $v) { "$(if ($v) { 'on' } else { 'off' }) (Intune $(if ($k.Name -match '\\S-1-') { 'user' } else { 'device' }) policy)" } }
        $k = Get-TdKey $Group; if ($k) { $v = $k.GetValue('Enabled'); if ($null -ne $v) { "$(if ($v) { 'on' } else { 'off' }) (group policy)" } }
    ) | Select-Object -Unique
    "Windows Hello for Business policy: $(if ($say) { $say -join ', ' } else { 'not set' })."
}

function Get-TdScreenSetting {
    <# How Intune set up the setup screen (Enrollment Status Page), as Windows keeps it for the enrollment. Not the time limit from the Shell-Core log: that one said 60 when it was 5. #>
    param([string]$Root = 'HKLM:\SOFTWARE\Microsoft\Enrollments')
    foreach ($k in @(Get-TdKey $Root 1)) {
        $f = try { $k.OpenSubKey('FirstSync') } catch { }; if (-not $f) { continue }; $say = @()
        foreach ($p in @('SkipDeviceStatusPage', 'device part'), @('SkipUserStatusPage', 'user part')) { $v = $f.GetValue($p[0]); if ($null -ne $v) { $say += "$($p[1]) $(if ($v) { 'skipped' } else { 'shown' })" } }
        $v = $f.GetValue('SyncFailureTimeout'); if ($v) { $say += "time limit $v minutes" }
        $v = $f.GetValue('BlockInStatusPage'); if ($null -ne $v) { $b = @(if ($v -band 1) { 'reset' }; if ($v -band 2) { 'try again' }; if ($v -band 4) { 'continue anyway' }); $say += if ($b.Count) { "the computer is blocked until it is done, buttons after a failure: $($b -join ', ')" } else { 'the person can leave it early' } }
        if ($say.Count) { return "Setup screen settings: $($say -join ', ')." }
    }
}

function Get-TdProfileSetting {
    <# What the Autopilot profile asks for. Only what Microsoft documents is put in words. The rest is in the number, which support can read. Never the company or the template for the name. #>
    param([string]$Key = 'HKLM:\SOFTWARE\Microsoft\Provisioning\Diagnostics\Autopilot', [string]$File = "$env:WINDIR\ServiceState\wmansvc\AutopilotDDSZTDFile.json")
    $k = Get-TdKey $Key; $j = try { [IO.File]::ReadAllText($File) | ConvertFrom-Json } catch { }
    $get = { param($Name) $v = if ($k) { $k.GetValue($Name) }; if ($null -eq $v) { $v = Get-TdProp $j $Name }; $v }
    $n = & $get 'CloudAssignedOobeConfig'; if ($null -eq $n) { return }
    $join = Get-TdProp $j 'CloudAssignedDomainJoinMethod'; if ($null -eq $join) { $join = & $get 'CloudAssignedDomainJoinMethod' }          # Windows 11 has this one only in the file
    $say = @(switch ("$join") { '0' { 'joins Microsoft Entra ID' } '1' { 'joins Active Directory and Microsoft Entra ID (hybrid)' } })
    $say += "the person becomes $(if ([long]$n -band 2) { 'a standard user' } else { 'a local administrator' })"
    if (& $get 'CloudAssignedDeviceName') { $say += 'the computer name comes from a template' } elseif ($j) { $say += 'no template for the computer name' }
    "Autopilot profile settings: classic Autopilot, $($say -join ', '), CloudAssignedOobeConfig $n."
}

function Get-TdMachineFact {
    <# Facts that explain why a setup goes the way it goes. Asked once a minute, said only when they changed. A part that fails is left out. #>
    param([hashtable]$Seen = @{}, [switch]$Again)      # Again: skip what cannot change while Windows runs
    $facts = [ordered]@{}; $try = { param($Do) try { & $Do } catch { } }
    if (-not $Again) {
        if (-not $Seen['started']) { . $try { $facts['started'] = "Windows last started at $(Format-TdTime (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime 'yyyy-MM-dd HH:mm') (computer time)." } }
        . $try {
            $m = @(Get-CimInstance Win32_PhysicalMemory -ErrorAction Stop); $kind = @{ 24 = 'DDR3'; 26 = 'DDR4'; 29 = 'LPDDR3'; 30 = 'LPDDR4'; 34 = 'DDR5'; 35 = 'LPDDR5' }[[int]$m[0].SMBIOSMemoryType]
            if ($m.Count) { $facts['memory'] = Format-TdText 'Memory: {0:N0} GB{1}.' (($m | Measure-Object Capacity -Sum).Sum / 1GB), $(if ($kind) { " $kind" }) }
        }
        . $try {
            $where = @{ Namespace = 'root\Microsoft\Windows\Storage'; ErrorAction = 'Stop' }; $n = @(Get-CimInstance @where MSFT_Partition | Where-Object { "$($_.DriveLetter)" -eq $env:SystemDrive[0] })[0].DiskNumber
            $d = @(Get-CimInstance @where MSFT_PhysicalDisk | Where-Object { "$($_.DeviceId)" -eq "$n" })[0]
            if ($d) { $facts['diskkind'] = Format-TdText 'Disk: {0:N0} GB{1}{2}.' ($d.Size / 1GB), $(switch ([int]$d.BusType) { 7 { ' USB' } 8 { ' RAID' } 11 { ' SATA' } 17 { ' NVMe' } 19 { ' UFS' } }), $(switch ([int]$d.MediaType) { 3 { ' hard disk' } 4 { ' SSD' } }) }
        }
        # Without rights this question stalls for 5 seconds, see Get-TdComputerFact.
        if ((New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { . $try { $t = Get-CimInstance -Namespace root\cimv2\Security\MicrosoftTpm -ClassName Win32_Tpm -ErrorAction Stop; if ($t.ManufacturerIdTxt) { $facts['tpmmaker'] = "Security chip maker: $(("$($t.ManufacturerIdTxt)" -replace '[^\w ]').Trim()), version $($t.ManufacturerVersion)." } } }
        . $try { $s = [int](Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\tzautoupdate' -ErrorAction Stop).Start; $facts['timezoneauto'] = "Time zone is set automatically: $(if ($s -eq 4) { 'no' } else { 'yes' })." }
    }
    . $try { $s = [string](Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\Servicing' -ErrorAction Stop).UEFICA2023Status; $w = @{ Updated = 'in place'; InProgress = 'being put in place'; NotStarted = 'not in place yet' }[$s]; if ($w) { $facts['secureboot2023'] = "Secure Boot certificates of 2023: $w." } }
    . $try {
        # Only real hardware. The name of a virtual one can give away which VPN a company uses.
        $real = @{}; foreach ($k in @(Get-TdKey 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}' 1)) { if ([int]$k.GetValue('Characteristics') -band 4) { $real["$($k.GetValue('NetCfgInstanceId'))"] = $true } }
        $net = @([Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object { $_.NetworkInterfaceType -in 'Ethernet', 'Wireless80211' })
        $all = @($net | Where-Object { $real[$_.Id] -and $_.Description -notmatch 'Bluetooth' } | Sort-Object { $_.OperationalStatus -ne 'Up' }, Description)
        $now = @($all | ForEach-Object { "$($_.Description) $($_.OperationalStatus)" }) -join '|'
        if ($all.Count -and $now -ne $script:AdapterSaid) {
            $script:AdapterSaid = $now
            $facts['adapters'] = "Network adapters: $(@($all | ForEach-Object { "$(Limit-TdText $_.Description 70) ($(if ($_.NetworkInterfaceType -eq 'Wireless80211') { 'Wi-Fi' } else { 'cable' }), $(if ($_.OperationalStatus -ne 'Up') { 'not connected' } elseif ($_.Speed -gt 0) { Format-TdText '{0:0.#} Mbps' ($_.Speed / 1e6) } else { 'connected' }))" }) -join '; ')."
        }
        # An IPv6 address of a name server at home can show where that home is, so those are only counted.
        $dns = @($net | Where-Object { $_.OperationalStatus -eq 'Up' -and $_.GetIPProperties().GatewayAddresses.Count } | ForEach-Object { $_.GetIPProperties().DnsAddresses } | Where-Object { "$_" -notlike 'fec0:*' })
        $four = @($dns | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | ForEach-Object { "$_" } | Select-Object -Unique); $six = @($dns | Where-Object { $_.AddressFamily -ne 'InterNetwork' } | ForEach-Object { "$_" } | Select-Object -Unique).Count
        if ($four.Count + $six) { $facts['dns'] = "DNS servers: $((@($four) + @(if ($six) { "$six with IPv6" })) -join ', ')." }
    }
    . $try {
        $b = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings\Connections' -ErrorAction Stop).DefaultConnectionSettings
        if ($b -and $b.Length -gt 8) { $how = @(if ($b[8] -band 2) { 'a fixed proxy' }; if ($b[8] -band 4) { 'a setup script (PAC)' }; if ($b[8] -band 8) { 'detected automatically' }); $facts['systemproxy'] = "Proxy for the system account: $(if ($how.Count) { $how -join ', ' } else { 'none' })." }
    }
    if ($script:PowerSaid -ne 'no battery') { . $try {
        $b = @(Get-CimInstance Win32_Battery -ErrorAction Stop)[0]; if (-not $b) { $script:PowerSaid = 'no battery' } else {
            $on = try { [bool]@(Get-CimInstance -Namespace root\wmi -ClassName BatteryStatus -ErrorAction Stop)[0].PowerOnline } catch { $b.BatteryStatus -notin 1, 4, 5 }
            if ($script:PowerSaid -ne "$on") { $script:PowerSaid = "$on"; $facts['power'] = "Power: $(if ($on) { 'plugged in' } else { 'on battery' }), battery $([Math]::Min(100, [int]$b.EstimatedChargeRemaining))%." }
        }
    } }
    . $try { $facts['hellopolicy'] = Get-TdHelloPolicy }
    . $try { $s = Get-TdScreenSetting; if ($s) { $facts['screensettings'] = $s } }
    if ($Seen['nobody'] -ne 'yes') { . $try { $s = Get-TdLapsPolicy; if ($s) { $facts['laps'] = $s } elseif ($Seen['lapswait']) { $facts['laps'] = 'LAPS settings are not in place yet.' } } }          # only when we know that they are coming
    . $try { $s = Get-TdProfileSetting; if ($s) { $facts['profilesettings'] = $s } }
    . $try {
        $why = @(
            if (Get-TdKey 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { 'Windows Update' }
            if (Get-TdKey 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { 'Windows components' }
        )
        if ($why.Count) { $facts['restartwait'] = "A restart is waiting, for: $($why -join ', ')." } elseif ($Seen['restartwait']) { $facts['restartwait'] = 'No restart is waiting any more.' }
    }
    $facts
}

function Get-TdHealthFact {
    <# Processor, memory, disk, network speed and the busiest program, every 30 seconds. #>
    param([DateTime]$NowUtc = [DateTime]::UtcNow)
    $slot = "$(Format-TdTime $NowUtc 'yyyyMMddHHmm')$([Math]::Floor($NowUtc.Second / 30))"; if ($slot -eq $script:HealthSlot) { return }
    $script:HealthSlot = $slot; $facts = [ordered]@{}
    try {
        $now = @{ Time = [DateTime]::UtcNow; Idle = [double](Get-CimInstance Win32_Process -Filter 'ProcessId=0' -Property KernelModeTime -ErrorAction SilentlyContinue).KernelModeTime / 1e7; Down = [long]0; Up = [long]0; Cpu = @{} }
        foreach ($n in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            if ($n.OperationalStatus -ne 'Up' -or $n.NetworkInterfaceType -notin 'Ethernet', 'Wireless80211' -or -not $n.GetIPProperties().GatewayAddresses.Count) { continue }
            $s = $n.GetIPStatistics(); $now.Down += $s.BytesReceived; $now.Up += $s.BytesSent
        }
        foreach ($p in [Diagnostics.Process]::GetProcesses()) { try { if ($p.Id -gt 4) { $now.Cpu["$($p.Id) $($p.ProcessName)"] = $p.TotalProcessorTime.TotalSeconds } } catch { } finally { $p.Dispose() } }
        $more = ''; $cpu = -1; $was = $script:HealthLast; $script:HealthLast = $now
        if ($was) {
            $sec = [Math]::Max(1, ($now.Time - $was.Time).TotalSeconds)
            if ($now.Idle -gt $was.Idle -and $was.Idle) { $cpu = [int][Math]::Max(0, [Math]::Min(100, 100 - ($now.Idle - $was.Idle) / $sec / [Environment]::ProcessorCount * 100)) }
            if ($now.Down -ge $was.Down -and $now.Up -ge $was.Up) { $more += Format-TdText ', network {0:N1} Mbps down and {1:N1} Mbps up' (($now.Down - $was.Down) * 8 / 1e6 / $sec), (($now.Up - $was.Up) * 8 / 1e6 / $sec) }
            $top = $now.Cpu.Keys | ForEach-Object { [pscustomobject]@{ Name = ($_ -split ' ', 2)[1]; Used = ($now.Cpu[$_] - [double]$was.Cpu[$_]) / $sec / [Environment]::ProcessorCount * 100 } } | Sort-Object Used -Descending | Select-Object -First 1
            if ($top -and $top.Used -ge 5) { $more += Format-TdText ', busiest program {0} ({1:N0}%)' $top.Name, ([Math]::Min(100, $top.Used)) }
        }
        $o = Get-CimInstance Win32_OperatingSystem; if ($cpu -lt 0) { $cpu = [int](Get-CimInstance Win32_Processor | Measure-Object LoadPercentage -Average).Average }      # this question takes a second, so only the first time
        $facts["health:$slot"] = Format-TdText 'Health: processor {0}%, memory {1:N0}% used, {2:N0} GB disk free{3}.' $cpu, (100 - $o.FreePhysicalMemory / $o.TotalVisibleMemorySize * 100), ((New-Object IO.DriveInfo $env:SystemDrive).AvailableFreeSpace / 1GB), $more
    } catch { }
    $facts
}

function Get-TdInstallerFact {
    <# Programs Intune starts, and when they end. Names only: a command line can hold secrets. Scripts have their own lines. #>
    param([object[]]$All = @(Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, CreationDate -ErrorAction SilentlyContinue), [DateTime]$NowUtc = [DateTime]::UtcNow)
    $facts = [ordered]@{}; $kids = @{}; $here = @{}; if (-not $All.Count) { return $facts }
    foreach ($p in $All) { $k = [int]$p.ParentProcessId; if (-not $kids[$k]) { $kids[$k] = New-Object Collections.ArrayList }; [void]$kids[$k].Add($p) }
    $todo = New-Object Collections.Queue; foreach ($p in $All) { if ($p.Name -eq 'Microsoft.Management.Services.IntuneWindowsAgent.exe') { $todo.Enqueue($p) } }
    while ($todo.Count) {
        $up = $todo.Dequeue()
        foreach ($p in @($kids[[int]$up.ProcessId])) {
            if (-not $p -or $p.CreationDate -lt $up.CreationDate) { continue }          # Windows reuses process numbers
            $todo.Enqueue($p); if ($p.Name -match '^(powershell|pwsh|cmd|conhost|AgentExecutor|Microsoft\.Management\..*)\.exe$') { continue }
            $id = "$($p.ProcessId)-$($p.CreationDate.Ticks)"; $here[$id] = $true
            if (-not $script:Running[$id]) { $script:Running[$id] = @{ Name = (Limit-TdText $p.Name 60); Since = $p.CreationDate.ToUniversalTime() } }
            $facts["program:$id"] = "Program started by Intune: $($script:Running[$id].Name)."; $script:FactTime["program:$id"] = $script:Running[$id].Since
        }
    }
    foreach ($id in @($script:Running.Keys)) {
        if ($here[$id]) { continue }
        $facts["programend:$id"] = "Program ended: $($script:Running[$id].Name), after about $([Math]::Max(1, [int]($NowUtc - $script:Running[$id].Since).TotalSeconds)) seconds."; $script:Running.Remove($id)
    }
    $facts
}

function Get-TdProgramFact {
    <# Every program in Windows' own list of installed programs, with its version. #>
    param([string[]]$Key = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'))
    $facts = [ordered]@{}
    foreach ($k in @(Get-ChildItem -Path $Key -ErrorAction SilentlyContinue)) {
        $n = Limit-TdText $k.GetValue('DisplayName') 90; if (-not $n -or $k.GetValue('SystemComponent') -eq 1) { continue }
        $facts["prog:$($n.ToLower())"] = "Program installed: $n $(Limit-TdText $k.GetValue('DisplayVersion') 30)".Trim() + '.'
    }
    $facts
}

function Format-TdLong { param([double]$Minutes) if ($Minutes -lt 90) { "$([int]$Minutes) minutes" } elseif ($Minutes -lt 2880) { "$([int]($Minutes / 60)) hours" } else { "$([int]($Minutes / 1440)) days" } }

function Get-TdOffWords {
    <# How long the computer was off before it last started, or nothing: too short to matter, or it stopped without shutting down. #>
    try {
        $two = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-General'; Id = 12, 13 } -MaxEvents 2 -ErrorAction Stop | Sort-Object TimeCreated -Descending)
        if ($two.Count -ne 2 -or $two[0].Id -ne 12 -or $two[1].Id -ne 13) { return '' }          # 12 is a start, 13 a shutdown
        $m = ($two[0].TimeCreated - $two[1].TimeCreated).TotalMinutes; if ($m -lt 3 -or $m -gt 525600) { return '' }
        " It was off for about $(Format-TdLong $m)."
    } catch { '' }
}

function Get-TdStopWords {
    <# Who asked for a restart or a shutdown. Windows writes the kind in its own language, so only the English words are used. #>
    param([string]$Program, [string]$Kind)
    $what = if ($Kind -eq 'restart') { 'A restart' } elseif ($Kind -in 'power off', 'shutdown') { 'A shutdown' } else { 'A restart or shutdown' }
    $by = if ($Program -eq 'CloudExperienceHostBroker.exe') { 'Windows setup' } elseif ($Program -eq 'winlogon.exe') { 'Windows' } else { $Program }          # Windows setup does it after Reseal, for one
    "$what was asked for by $by."
}

function Get-TdWindowsFact {
    <# Updates, restarts, sleep, settings that were refused and a few things that went well, from the Windows event logs. Warnings and errors: see Get-TdTroubleFact. Only: the logs worth searching. #>
    param([DateTime]$Since, [string[]]$Only = $script:EventLogs)
    $known = Get-TdKnownFact 'windows' $Since; $facts = $known.Facts; $from = $Since.ToLocalTime()
    $ask = { param($Log, $Filter) if ($Log -in $Only) { Read-TdNewEvent $Log $Filter $from $known } }
    $all = @(
        & $ask 'System' @(@{ Provider = 'Microsoft-Windows-WindowsUpdateClient'; Id = 19, 20, 21, 43; Most = 200 }, @{ Provider = 'User32'; Id = @(1074); Most = 40 }, @{ Provider = 'Microsoft-Windows-Kernel-Power'; Id = 41, 42, 107; Most = 40 }, @{ Provider = 'Microsoft-Windows-Kernel-Power'; Id = 506, 507; Most = 60 })          # a new computer gets dozens of drivers at once
        & $ask 'Application' @(@{ Provider = 'MsiInstaller'; Id = 1033, 1034; Most = 40 })
        & $ask 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin' @(@{ Id = 72, 75, 404; Most = 200 })
        & $ask 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Enrollment' @(@{ Id = 72, 75; Most = 40 })
        & $ask 'Microsoft-Windows-LAPS/Operational' @(@{ Id = $script:EventIds['Microsoft-Windows-LAPS/Operational']; Most = 40 })
        & $ask 'Microsoft-Windows-User Device Registration/Admin' @(@{ Id = @(306); Most = 40 })
        & $ask 'Microsoft-Windows-ModernDeployment-Diagnostics-Provider/Autopilot' @(@{ Id = @(170); Most = 40 })
    )
    # Newer laptops sleep another way (Modern Standby), with a start and an end. The screen going off for a moment is written down too, so only 3 minutes or more count.
    $in = $known.Standby          # from an earlier look: it went to sleep and did not wake up yet
    foreach ($e in @($all | Where-Object { $_ -and $_.Id -in 506, 507 } | Sort-Object RecordId)) {
        if ($e.Id -eq 506) { $in = $e; continue }; if (-not $in) { continue }
        $m = ($e.TimeCreated - $in.TimeCreated).TotalMinutes
        if ($m -ge 3 -and $m -lt 525600) { foreach ($x in $in, $e) {
            $key = "win:System:$($x.RecordId)"; $facts[$key] = if ($x.Id -eq 506) { 'The computer went into standby.' } else { "The computer woke up from standby after about $(Format-TdLong $m)." }
            $known.Time[$key] = $x.TimeCreated.ToUniversalTime(); $known.Source[$key] = "Event Viewer System, event $($x.Id)"; $known.Raw[$key] = New-TdEventRaw $x (Get-TdRawText $x.Message)
        } }
        $in = $null
    }
    $known.Standby = $in
    foreach ($e in @($all | Where-Object { $_ -and $_.Id -notin 506, 507 } | Sort-Object TimeCreated)) {
        $one = if ($e.Properties.Count) { Limit-TdText $e.Properties[0].Value 90 } else { '' }
        $who = [IO.Path]::GetFileName(($one -split ' \(')[0])
        $setting = ''; $result = ''; $busy = ''
        if ($e.Id -eq 404) {
            # The parts of the event are the same in every language. The sentence around them is not.
            $whole = $e.Properties.Count -ge 6; $uri = if ($whole) { [string]$e.Properties[4].Value } elseif ($e.Message -match 'CSP URI: \((.+?)\)') { $Matches[1] }
            if ($uri) { $setting = Limit-TdText (Get-TdSafeSetting $uri) 160 }
            $hex = if ($whole) { try { '0x{0:X8}' -f ([long]$e.Properties[5].Value -band 4294967295) } catch { '' } }
            $result = if ($e.Message -match 'Result: \((.+?)\)') { "$(Limit-TdText $Matches[1] 80)$(if ($hex) { ", $hex" })" } elseif ($hex) { "error $hex" } else { '' }
        }
        $laps = $e.Id -in $script:EventIds['Microsoft-Windows-LAPS/Operational']; $why = if ($laps) { $v = @($e.Properties)[$(switch ($e.Id) { 10013 { 1 } 10019 { 2 } default { 0 } })]; if ($v) { try { ' (error 0x{0:X8})' -f ([long]$v.Value -band 4294967295) } catch { if ("$($v.Value)" -match '^(?:0x)?([0-9A-Fa-f]{8})$') { " (error 0x$($Matches[1].ToUpper()))" } } } }
        $code = if ($e.Id -in 1033, 1034 -and $e.Properties.Count -gt 3) { $e.Properties[3].Value }
        if ($e.Id -eq 20) {
            # Code 0x80240016 only means that another install is running. Windows says it again every few seconds, for every update that waits.
            $name = if ($e.Properties.Count -gt 1) { Limit-TdText $e.Properties[1].Value 80 } else { 'unknown' }
            if ($one -match '\A-?\d+\z') { $one = '0x{0:X8}' -f ([long]$one -band 4294967295) }
            if ($one -eq '0x80240016') { $busy = $name }
        }
        $t = switch ([int]$e.Id) {
            1033 { "Windows Installer finished: $one $(Limit-TdText $e.Properties[1].Value 30), code $code." } 1034 { "Windows Installer removed: $one, code $code." }
            404 { if ($setting) { "A setting was not accepted by Windows: $setting$(if ($result) { " ($result)" })." } }
            43  { "Windows update started: $one." } 19 { "Windows update installed: $one." }
            20  { if ($busy) { "Windows update waits for another install to finish: $busy." } else { "Windows update FAILED: $name ($one)." } }
            21  { 'Windows updates need a restart.' }
            10029 { 'LAPS: the password of the local administrator was saved in Microsoft Entra ID.' } 10018 { 'LAPS: the password of the local administrator was saved in Active Directory.' }
            10028 { "LAPS: the password of the local administrator could NOT be saved in Microsoft Entra ID$why." } 10017 { "LAPS: the password of the local administrator could NOT be saved in Active Directory$why." } 10013 { "LAPS: the local administrator account was NOT found$why." }
            10005 { "LAPS: Windows could NOT carry out the settings$why." } 10019 { "LAPS: the new password could NOT be set on the local administrator account$why." } 10025 { "LAPS: Microsoft Entra ID could NOT be found$why." } 10026 { "LAPS: the computer could NOT sign in to Microsoft Entra ID$why." }
            1074 { "$(Get-TdStopWords $who $(if ($e.Properties.Count -gt 4) { $e.Properties[4].Value }))" }
            41  { 'The computer stopped without shutting down properly.' } 42 { 'The computer went to sleep.' } 107 { 'The computer woke up.' }
            170 { 'Autopilot: the profile was downloaded.' } 306 { 'Joining Microsoft Entra ID succeeded.' } 72 { 'Enrolling in device management succeeded.' } 75 { 'Enrolling in device management by itself succeeded.' }
        }
        if (-not $t -or $setting -match 'FakePolicy') { continue }          # Windows tests itself with a setting that never exists
        $key = if ($setting) { "setting:$setting" } elseif ($busy) { "win:waits:$($busy.ToLower())" } elseif ($e.LogName -like '*ModernDeployment*') { "win:autopilot:$($e.Id)" } elseif ($laps) { "win:laps:$($e.Id)$why" } else { "win:$($e.LogName):$($e.RecordId)" }      # Autopilot repeats itself, so each of its messages counts once
        if (-not $facts.Contains($key)) {
            $facts[$key] = $t; $known.Time[$key] = $e.TimeCreated.ToUniversalTime(); $known.Source[$key] = "Event Viewer $($e.LogName), event $($e.Id)"
            # Who asked for a restart is in that event by name, so only the parts we use.
            $known.Raw[$key] = New-TdEventRaw $e $(if ($laps) { $t } elseif ($e.Id -eq 1074) { "$who, $(@($e.Properties | Select-Object -Skip 3 -First 2 | ForEach-Object { $_.Value }) -join ', ')" } else { Get-TdRawText $e.Message $(if ($e.LogName -like '*DeviceManagement*' -or $e.Id -eq 404) { 'Device management' } elseif ($e.LogName -like '*Registration*') { 'Device registration' }) })
        }
    }
    Get-TdKnownCopy $known
}

# ---------------------------------------------------------------- send what is new
function Read-TdSaid {
    <# What was said so far, from its file. Nothing when there is none, or when it is not valid. A file that is only locked is tried a few times and then throws, so that nobody starts from empty because of it. #>
    param([Parameter(Mandatory)][string]$File)
    for ($n = 1; $true; $n++) {
        try {
            if (-not [IO.File]::Exists($File)) { if (-not [IO.File]::Exists("$File.tmp")) { return }; [IO.File]::Move("$File.tmp", $File) }          # the computer stopped in the middle of a save
            $text = [IO.File]::ReadAllText($File); break
        } catch { if ($n -ge 4) { throw }; Start-Sleep -Milliseconds 100 }
    }
    $said = @{}
    try { (ConvertFrom-Json -InputObject $text).PSObject.Properties | ForEach-Object { if ($_.Name -notmatch '^(cmd|saidcmd):') { $said[$_.Name] = $_.Value } } } catch { return }          # an older Touchdown kept install commands with less hidden
    if ($said.Count) { $said }
}

function Restore-TdPending {
    <# Lines that were noted down but maybe never queued, because the computer or this program stopped, or the disk was full. They have their numbers already, and the relay only takes higher numbers than it has. So they are queued before anything of that run goes out.
       When that does not work for 5 minutes the rest no longer waits. The lines lose their numbers then, and the next look gives them new ones. #>
    param([Parameter(Mandatory)]$Paths)
    if (-not $script:PendingRun) { return }
    $file = Join-Path (Split-Path $Paths.Runs) 'said.json'
    try {
        $said = Read-TdSaid $file
        $of = if ($said -and $said['pending']) { Read-TdRun $Paths | Where-Object { (Get-TdProp $_ 'batch') -eq $said['batch'] } | Select-Object -First 1 }
        if ($of -and $script:PendingLate) { Clear-TdPending $Paths $of @($said['pending']) }
        elseif ($of) {
            Add-TdLine $Paths $of @($said['pending'])
            if (@($said['pending'] | Where-Object { $_.itemId -like 'win:pre:*' }).Count) { $script:SendNow = $true }
            $said.Remove('pending'); try { Save-TdSafely $file ($said | ConvertTo-Json -Compress -Depth 5) } catch { }          # when this fails they are queued once more, under the same numbers
        }
        $script:PendingRun = ''; $script:PendingSince = $null; $script:PendingLate = $false
    } catch {
        $now = $script:Clock.Elapsed.TotalSeconds; if ($null -eq $script:PendingSince) { $script:PendingSince = $now }
        if (-not $script:PendingLate -and $now - $script:PendingSince -ge 300) {
            $script:PendingLate = $true; try { Write-TdAudit $Paths 'log-problem' @{ reason = "Lines of the log could not be queued for 5 minutes. The rest goes on without them, and they follow later. $($_.Exception.GetBaseException().Message)" } } catch { }
            if ($of) { try { Clear-TdPending $Paths $of @($said['pending']) } catch { } }
        }
    }
}

function Clear-TdPending {
    <# Takes their numbers away from lines that never went out, so the next look gives them new ones. #>
    param($Paths, $Run, [object[]]$Events)
    foreach ($e in $Events) { [IO.File]::Delete((Join-Path $Paths.Queue "$($Run.runId)\$('{0:D8}' -f [int]$e.seq).json")) }          # the ones that were queued already would come twice
    $Run.PSObject.Properties.Remove('batch'); Save-TdRunFile $Paths $Run
}

function Update-TdSetupLog {
    <# Sends whatever is new since last time. What was already said is kept in a file, so a restart does not repeat it.
       Part: all, or only the quick ones. ime is Intune's log files, events is those and the Windows event logs. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config, [string]$Folder = $script:ImeLogFolder, [scriptblock]$Look = {
        param($c, $s, $t, $seen, $part)
        $x = if ($part -eq 'all') { Get-TdSetupFact $c $s $t $seen -NoEvents } else { [ordered]@{} }
        $back = Get-TdSetupStart ([DateTimeOffset]$run.firstSeenUtc).UtcDateTime; $logs = @(Get-TdEventLogNews "$($t.Ticks) $($run.runId)"); $more = @(if ($logs.Count) { Get-TdHelloFact $t $seen $logs; Get-TdWindowsFact $t $logs; Get-TdShellFact $seen $logs }; if ($logs.Count -or @($seen.Keys -like 'grp:*').Count) { Get-TdTroubleFact $back $seen $logs -Now:([bool]$run.result) }; Get-TdLostFact)          # pre-provisioning can begin long before Touchdown is installed
        if ($part -eq 'all') {
            if ($script:Clock.Elapsed.TotalSeconds -ge $script:NextComputerLook) { $own = @(Get-TdComputerFact -Again:($script:NextComputerLook -ge 0)) + @(Get-TdMachineFact $seen -Again:($script:NextComputerLook -ge 0)); foreach ($m in $own) { if ($m) { foreach ($k in $m.Keys) { $script:FactQuiet[$k] = $true } } }; $more += $own; $script:NextComputerLook = $script:Clock.Elapsed.TotalSeconds + 60 }
            # These take long, and can wait when the setup screens just wrote something. Not in the first look, because what is there then is not news later.
            foreach ($slow in { if (-not $run.result) { Get-TdHealthFact } }, { Get-TdInstallerFact }, { Get-TdProgramFact }) { if ($seen['looked'] -and -not $seen['partly'] -and (Test-TdEventTold -Shell)) { break }; $more += & $slow }
        }
        foreach ($m in $more) { if ($m) { foreach ($k in $m.Keys) { $x[$k] = $m[$k] } } }
        $x
    }, [ValidateSet('all', 'events', 'ime')][string]$Part = 'all', [switch]$NoFull)          # NoFull: the full look never answered last time, so only the quick ones, also the first time
    $run = Read-TdRun $Paths | Where-Object { $_.result -ne 'failed' -and -not (Get-TdProp $_ 'closedUtc') } | Sort-Object firstSeenUtc | Select-Object -Last 1
    if (-not $run) { return }          # the window closed as done: no line counts any more, also when the policy is still open. From here on it is Update-TdFollowUp that looks
    $file = Join-Path (Split-Path $Paths.Runs) 'said.json'; $said = @{}; $first = $true; $was = $script:Said; $script:Said = $null          # if this look breaks off, the next one starts from the file
    # What a look uses up in memory. When it breaks off before it is saved, that is put back, so the next one still finds the restart and the sign-in.
    $mark = @{ Desk = @($script:DesktopNews); Boot = $script:BootKnown; Lost = $script:EventLost.Clone(); Top = $script:EventMark.Clone() }; $kept = $false
    try {
    $stamp = { $i = New-Object IO.FileInfo $file; if ($i.Exists) { "$file $($i.Length) $($i.LastWriteTimeUtc.Ticks)" } }
    if ($was -and $was.Stamp -ne (& $stamp)) { $was = $null }          # somebody changed or removed the file
    if (-not $was) {          # lines that still wait for their place in the queue go first
        if (-not $script:PendingRun) { $script:PendingRun = '?' }; Restore-TdPending $Paths
        if ($script:PendingRun) { throw 'Lines from before could not be queued yet.' }
        $run = Read-TdRun $Paths | Where-Object { $_.runId -eq $run.runId } | Select-Object -First 1; if (-not $run) { return }
    }
    if ($was) { $said = $was.Data; $first = $false }
    else { $read = Read-TdSaid $file; if ($read) { $said = $read; $first = $false } }
    if ($first -and -not $NoFull) { $Part = 'all' } elseif ($NoFull -and $Part -eq 'all') { $Part = 'events' }
    if ($first -and $NoFull) { $said['partly'] = 'yes' }; $whole = $first -or ($Part -eq 'all' -and $said['partly'])          # the first full look: the programs it finds were there already
    $left = @($said['pending'] | Where-Object { $_ }); $said.Remove('pending')          # from a look that broke off before the run knew their numbers: they go along with the lines of this one
    if (-not $was) {          # how far each log was, to notice when Windows wrote over events in the meantime. The first time that is from its first event on
        foreach ($l in $script:EventLogs) { $at = $said["top:$l"]; if ($null -eq $at -and $first -and ($script:ErrorLogs.Contains($l) -or $l -eq $script:ShellLog)) { $at = 0 }; if ($null -ne $at -and $null -eq $script:EventMark[$l]) { $script:EventMark[$l] = [long]$at } }
    }
    if (-not $was) { $script:EventFrom = '' }          # read from the file, maybe because the last look broke off: search every event log again
    $said['nobody'] = if ($run.sid -eq $script:SetupSid -and -not $run.user) { 'yes' } else { '' }          # then a line about the person makes no sense
    $now = [DateTime]::UtcNow; $ime = @(Get-TdImeNews $Config $said $Folder)
    try { Save-TdProblem @($ime | ForEach-Object Text) } catch { Write-TdAudit $Paths 'problem-note' @{ reason = $_.Exception.Message } }
    # The clock can also be wrong early in setup, so a time in the future or from long ago is not trusted.
    # In Intune's files such a line gets the time of the next good one, so the order stays right.
    $next = @{}
    for ($i = $ime.Count - 1; $i -ge 0; $i--) { $x = $ime[$i]; if ($x.TimeUtc -gt $now -or ($now - $x.TimeUtc).TotalHours -gt 4) { $x | Add-Member -NotePropertyName Was -NotePropertyValue $x.TimeUtc -Force; $x.TimeUtc = $(if ($next[$x.Source]) { $next[$x.Source] } else { $now }) }; $next[$x.Source] = $x.TimeUtc }
    # Before anyone is at the desktop, look further back: setup was going on before Touchdown arrived.
    $script:FactTime = @{}; $script:FactExact = @{}; $script:FactSource = @{}; $script:FactRaw = @{}; $script:FactQuiet = @{}
    $facts = if ($Part -ne 'ime') { & $Look $Config $run.sid ([DateTimeOffset]$run.firstSeenUtc).UtcDateTime.AddMinutes($(if ($run.sid -eq $script:SetupSid) { -$script:LookBack } else { -5 })) $said $Part } else { @{} }
    foreach ($l in @($script:EventMark.Keys)) { if ($script:EventMark[$l] -ge 0) { $said["top:$l"] = $script:EventMark[$l] } }
    $news = @()
    # After pre-provisioning the person signs in on the setup screen, long before the desktop. Windows then knows who it is, and every report from here on says so.
    if ($Part -eq 'all' -and $run.sid -eq $script:SetupSid -and -not $run.user) {
        $who = Get-TdEnrolledUser
        if ($who) { $run.user = $who; Save-TdRunFile $Paths $run; $news += [pscustomobject]@{ Text = 'Somebody signed in to Windows setup.'; TimeUtc = $now } }
    }
    # Once for each sign-in, also when the desktop itself restarts or this program does.
    $desk = @($script:DesktopNews); $script:DesktopNews = @()
    foreach ($d in $desk) {
        $text = [string](Get-TdProp $d 'Text' $d); $key = "desk:$(Get-TdProp $d 'Key' $text)"
        if (($d -is [string] -and @($news | Where-Object { $_.Text -eq $text }).Count) -or ($d -isnot [string] -and $said[$key])) { continue }
        if ($d -isnot [string]) { $said[$key] = 'yes' }; $news += [pscustomobject]@{ Text = $text; TimeUtc = $now }
    }
    $news += $ime
    # A computer that waits for its person can wait for days. One health line every 5 minutes then, so there is room left for the sign-in.
    $idle = $said['nobody'] -and $said['all'] -and $said['heard'] -and ($now - ([DateTimeOffset]$said['heard']).UtcDateTime).TotalMinutes -ge 3
    foreach ($k in $facts.Keys) {
        if ($k -like 'health:*') {
            if ($run.result -or (Get-TdProp $run 'waitingUtc')) { continue }
            if ($idle -and $said['healthat']) { $gap = ($now - ([DateTimeOffset]$said['healthat']).UtcDateTime).TotalMinutes; if ($gap -ge 0 -and $gap -lt 5) { continue } }
            $said['healthat'] = $now.ToString('o')
        }
        if ($k -like 'screen:*.Status' -and -not $script:FactExact[$k] -and $said["old$k"] -eq $facts[$k]) { continue }          # from the try before this one
        # Windows' own event says this too, with the exact time. The registry is only the backup, so it waits 10 seconds for that event.
        if ($k -like 'screen:*.Status' -and -not $first -and -not $script:FactExact[$k] -and $said[$k] -ne $facts[$k] -and $script:EventWatch[$script:ShellLog] -and $facts[$k] -match '(finished|FAILED)\.$') {
            if (-not $script:ScreenSince[$k]) { $script:ScreenSince[$k] = $script:Clock.Elapsed.TotalSeconds }
            if ($script:Clock.Elapsed.TotalSeconds - $script:ScreenSince[$k] -lt 10) { continue }
        }
        if ($said[$k] -ne $facts[$k]) { $said[$k] = $facts[$k]; if (-not ($first -and $k -eq 'boot') -and -not ($whole -and $k -like 'prog:*')) { $news += [pscustomobject]@{ Key = $k; Quiet = [bool]$script:FactQuiet[$k]; Text = $facts[$k]; Source = $(if ($script:FactSource[$k]) { $script:FactSource[$k] } else { Get-TdLogSource $(if ($k -like 'screen:*' -and $script:FactExact[$k]) { "screenstart:$k" } else { $k }) }); Raw = $script:FactRaw[$k]; TimeUtc = $(if ($script:FactTime[$k]) { $script:FactTime[$k] } else { $now }); Exact = [bool]$script:FactExact[$k]; Now = $k -match '^(win:pre:|screen|boot$)'; ItemId = $(if ($k -match '^win:pre:[a-z]+') { $Matches[0] } else { '' }) } } }
    }
    $sure = $said['shellstate'] -ne 'failed' -and ($said['shellstate'] -in 'done', 'resealed' -or $said['screen:DeviceSetupCategory.Status'] -like '*: finished.')          # Windows said it, not only our checklist
    if ($run.sid -eq $script:SetupSid -and -not $said['all']) {
        $can = @($Config.items | Where-Object { Test-TdSetupItem $_ }); $ok = @($can | Where-Object { $run.checks.($_.id) -eq 'ok' })
        if (-not $can.Count -or $ok.Count -ne $can.Count -or $said['why:fail']) { }          # a red screen is about to be said: first that
        elseif ($said['shellstate'] -eq 'failed') { if (-not $said['allred']) { $said['allred'] = 'yes'; $news += [pscustomobject]@{ Text = "All $($can.Count) of $($can.Count) apps are installed. Windows still shows its red screen."; Source = $script:OwnList; TimeUtc = $now } } }
        elseif (-not $said['wasred'] -or $sure) {          # after a red screen only Windows can say so
            $said['all'] = 'yes'; $news += [pscustomobject]@{ Text = "All $($can.Count) of $($can.Count) apps are installed. Device setup is done."; Source = $script:OwnList; TimeUtc = $now }
        }
    }
    # Say so, once, when setup goes quiet for 15 minutes with apps still missing. Time that the computer was off or asleep does not count.
    if ($said['heard'] -and $said['looked'] -and ($now - ([DateTimeOffset]$said['looked']).UtcDateTime).TotalSeconds -gt $script:MaxLookGap) { $said['heard'] = $now.ToString('o') }
    $said['looked'] = $now.ToString('o'); if ($Part -eq 'all') { $said.Remove('partly') }
    if (@($news | Where-Object { $_.Text -notmatch '^Health:' -and -not (Get-TdProp $_ 'Quiet') }).Count -or -not $said['heard']) { $said['heard'] = $now.ToString('o'); $said['quiet'] = ''; $script:LastNews = $script:Clock.Elapsed.TotalSeconds }
    elseif (-not $run.result -and -not $said['quiet'] -and ($now - ([DateTimeOffset]$said['heard']).UtcDateTime).TotalMinutes -ge 15) {
        $wait = @($Config.items | Where-Object { $_.required -and $run.checks.($_.id) -ne 'ok' } | ForEach-Object name)
        $text = if ($run.sid -eq $script:SetupSid -and $said['all'] -and -not $run.user) { "$(if ($sure) { 'Device setup is done' } else { 'All apps on the checklist are installed' }). Nobody has signed in yet." } elseif ($wait.Count) { "Nothing has moved for 15 minutes. Still waiting for: $($wait -join ', ')." }
        if ($text) { $said['quiet'] = 'yes'; $news += [pscustomobject]@{ Text = $text; TimeUtc = $now } }
    }
    foreach ($x in $news) { if ($x.TimeUtc -gt $now -or (($now - $x.TimeUtc).TotalHours -gt 4 -and -not (Get-TdProp $x 'Exact'))) { if (-not (Get-TdProp $x 'Was')) { $x | Add-Member -NotePropertyName Was -NotePropertyValue $x.TimeUtc -Force }; $x.TimeUtc = $now } }
    $n = 0; $events = @(foreach ($x in @($news | ForEach-Object { $_ | Add-Member -NotePropertyName Order -NotePropertyValue ($n++) -PassThru } | Sort-Object TimeUtc, Order)) {
        if ((Get-TdProp $x 'Exact') -and (Get-TdProp $x 'Now')) { $script:SendNow = $true }          # what Windows wrote about the setup screens. Reseal switches the computer off within a second or two
        $from = [string](Get-TdProp $x 'Source' ''); $raw = Get-TdProp $x 'Raw'; $old = Get-TdProp $x 'Was'
        if ($old) {          # the line has another time than the log, so it says so, and the original time is in the details
            if (-not $raw) { $raw = [ordered]@{ log = (Limit-TdText $from 120) } }; $raw.utc = Format-TdTime $old; $from = "$(Limit-TdText $from 130), time estimated".TrimStart(', ')
        }
        [pscustomobject]@{ seq = 0; type = 'info'; timeUtc = (Format-TdTime $x.TimeUtc); itemId = [string](Get-TdProp $x 'ItemId' ''); status = ''; detail = (Join-TdSource (Hide-TdSecret $x.Text) $from); raw = $raw; key = [string](Get-TdProp $x 'Key' ''); quiet = [bool](Get-TdProp $x 'Quiet' $false) }
    })
    $events = @(foreach ($e in @($left) + $events) { if ($e -and (Step-TdRun $Config $run $e)) { $e.seq = $run.seq; $e } })          # each gets its number. What does not count, or has no room, is left out
    # First this file, with the lines that are about to be queued. Then the run, with their numbers. Then the lines themselves. So wherever the computer stops, or when the disk is full, the next look knows what is still to do: nothing is lost and nothing comes twice.
    # Without news it can wait a while: after a restart the same lines are read again, and still are no news.
    if ($events.Count) { $script:PendingRun = $run.runId; $said['pending'] = $events; $said['batch'] = "$($run.runId) $($run.seq)"; $run | Add-Member -NotePropertyName batch -NotePropertyValue $said['batch'] -Force }; $tick = $script:Clock.Elapsed.TotalSeconds
    if ($events.Count -or $first -or -not $was -or $tick -ge $was.Next -or @($said.Keys -like 'grp:*').Count) { Save-TdSafely $file ($said | ConvertTo-Json -Compress -Depth 5); $was = @{ Stamp = (& $stamp); Next = $tick + 30 } }; $kept = $true
    if ($events.Count) { Save-TdRunFile $Paths $run; Add-TdLine $Paths $run $events; $script:PendingRun = '' }
    $said.Remove('pending'); $script:Said = @{ Stamp = $was.Stamp; Next = $was.Next; Data = $said }          # only now: when something above failed, the next look starts from the file
    } catch {
        if (-not $kept) { $script:DesktopNews = @($mark.Desk); $script:BootKnown = $mark.Boot; $script:EventLost = $mark.Lost; $script:EventMark = $mark.Top }
        throw
    }
}

# ---------------------------------------------------------------- after the finish
$script:FollowHours  = 24       # with the computer on. After that we stop looking at what was still open
$script:FollowLooked = @{}      # runs this program has looked at. A new start looks at once, because a restart often ends an install

function Test-TdLateItem {
    <# One item of the checklist, looked at without the person's window. Look: ok, open, or unseen when only that window can tell. #>
    param([Parameter(Mandatory)]$Item, [string]$Sid, [scriptblock]$Owner = { param($Name) foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name='$($Name -replace "(['\\])", '\$1').exe'" -ErrorAction Stop)) { (Invoke-CimMethod -InputObject $p -MethodName GetOwnerSid -ErrorAction SilentlyContinue).Sid } })
    $c = $Item.check; $own = "Registry::HKEY_USERS\$Sid"; $say = { param($Look, $Detail = '') [pscustomobject]@{ Look = $Look; Detail = $Detail } }          # their own part of the registry. It is only there while they are signed in
    if ($c.type -in 'onedrive', 'script' -or ($c.type -eq 'process' -and (Get-TdProp $c 'loaded' $false)) -or ($c.type -eq 'file' -and $c.path -match $script:OwnPath)) { return & $say 'unseen' }
    try {
        $r = switch ($c.type) {
            'process'  { New-TdResult ($Sid -in @(& $Owner $c.name)) }
            'app'      { Test-TdInstalledApp -Name $c.name -MinVersion (Get-TdProp $c 'minVersion') -Mine "$own\SOFTWARE" }
            'msi'      { Test-TdMsi -Code $c.code -MinVersion (Get-TdProp $c 'minVersion') -Mine "$own\SOFTWARE" }
            'registry' { $x = $c | Select-Object *; $x.path = $x.path -replace '^(Registry::)?(HKCU:?|HKEY_CURRENT_USER)(?=\\)', $own.Replace('$', '$$'); Test-TdRegistry $x }
            default    { Test-TdItem -Item $Item }
        }
    } catch { return & $say 'open' }
    if ($r.Ok) { & $say 'ok' $r.Detail } else { & $say 'open' }
}

function Get-TdLateWord {
    <# What a line about an app, a script or the disk comes down to: good, bad, or busy. Nothing for no line. #>
    param([string]$Text)
    if (-not $Text) { return }
    if ($Text -match 'FAILED|too long to install|failed earlier|finished: (?!Success)') { 'bad' } elseif ($Text -match ' (finished installing|is installed and needs a restart|was skipped|so it was skipped)|finished: Success|protection is on\.') { 'good' } else { 'busy' }
}

function Join-TdShort { param([string[]]$Names) $n = @($Names | Select-Object -Unique); if ($n.Count -gt 6) { $n = @($n[0..4]) + "$($n.Count - 5) more" }; Join-TdWords @($n | ForEach-Object { Limit-TdText $_ 30 }) }

function Update-TdFollowUp {
    <# After "done": was something still open or wrong? Then look again now and then, and send only what changed, until all is right or the computer was on for 24 hours.
       Every minute for 15 minutes, every 5 minutes up to 2 hours, then every 30 minutes. What is open is kept on the run, so a restart changes nothing. True while there is something to follow. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config, [scriptblock]$Look = {
        param($c, $s, $t, $seen) $f = Get-TdSetupFact $c $s $t $seen -NoEvents; try { $d = Get-TdDiskFact; if ($d) { $f['bitlocker'] = $d } } catch { }; $f }, [scriptblock]$Item = { param($i, $s) Test-TdLateItem $i $s })
    $busy = $false
    foreach ($r in @(Read-TdRun $Paths | Where-Object { Test-TdFollowed $_ -New })) {
        $f = Get-TdProp $r 'follow'; $used = [double](Get-TdProp $r 'usedSeconds' 0); $first = -not $f; $over = $false
        if ($first) { $f = [pscustomobject]@{ from = $used; looked = $used; ended = ''; last = ''; all = @(); open = @(); unseen = @(); told = [pscustomobject]@{} } }
        else {
            $busy = $true; $age = $used - $f.from; $over = $age -ge $script:FollowHours * 3600
            if (-not $over -and $script:FollowLooked[$r.runId] -and $used - $f.looked -lt $(if ($age -lt 900) { 50 } elseif ($age -lt 7200) { 290 } else { 1790 })) { continue }
        }
        $script:FollowLooked[$r.runId] = $true; $file = Join-Path (Split-Path $Paths.Runs) 'said.json'
        # What this program knows can be newer than the file.
        $said = if ($script:Said -and $script:Said.Stamp -like "$([Management.Automation.WildcardPattern]::Escape($file)) *") { $script:Said.Data.Clone() } else { try { Read-TdSaid $file } catch { $busy = $true; continue } }; if (-not $said) { $said = @{} }          # locked for a moment: next round
        $news = @(); $open = @(); $unseen = @()
        $add = { param($Type, $Id, $Status, $Detail) [pscustomobject]@{ runId = $r.runId; sid = $r.sid; startedUtc = $r.startedUtc; type = $Type; timeUtc = (Format-TdTime ([DateTime]::UtcNow)); itemId = $Id; status = $Status; detail = $Detail; follow = $true; raw = $null } }
        # Settings that were still waiting for more of their kind when the window closed. Nobody else says them now.
        $left = @(if ($first) { Get-TdSettingGroup $said -Now }); foreach ($x in $left) { $e = & $add 'info' '' '' (Join-TdSource (Hide-TdSecret $x.Text) $x.Source); $e.timeUtc = Format-TdTime $x.TimeUtc; $e.raw = $x.Raw; $news += $e }
        if ($over -and $f.last) { $open = @($f.open); $unseen = @($f.unseen) }          # the last look never answered. Say what we know and stop
        else {
            if ($over) { $f.last = 'yes'; $r | Add-Member -NotePropertyName follow -NotePropertyValue $f -Force; Save-TdRunFile $Paths $r }
            foreach ($i in $Config.items) {
                if (-not $r.checks.PSObject.Properties[$i.id] -or $r.checks.($i.id) -eq 'ok') { continue }
                $x = & $Item $i $r.sid
                if ($x.Look -eq 'ok') { $news += & $add 'check' $i.id 'ok' $x.Detail } elseif ($x.Look -eq 'unseen') { $unseen += $i.name } else { $open += $i.name }
            }
            $seen = $said.Clone(); foreach ($k in @($seen.Keys -like 'log:*')) { $seen.Remove($k) }          # now Windows' registry is the only source, also for apps that Intune's log files spoke about
            $facts = & $Look $Config $r.sid ([DateTimeOffset]$r.firstSeenUtc).UtcDateTime $seen
            foreach ($k in @($facts.Keys) -match '^(app:|script:|bitlocker$)') {
                $text = [string]$facts[$k]; $word = Get-TdLateWord $text; $disk = $k -eq 'bitlocker'
                $was = [string](Get-TdProp $f.told $k $said[$k]); $heard = Get-TdLateWord $was          # the last that IT heard about it
                if ($word -ne 'good') { $open += $(if ($disk) { 'BitLocker' } else { Get-TdIntuneName $Config $seen ($k -split ':')[1] $(if ($k -like 'script:*') { 'Script' } else { 'App' }) }) }
                if ($(if ($disk) { $text -cne $was -and ($was -or $word -ne 'good') } elseif ($word -eq 'good') { $heard -and $heard -ne 'good' } else { $word -eq 'bad' -and $heard -ne 'bad' })) {
                    $news += & $add 'info' '' '' (Join-TdSource (Hide-TdSecret $text) (Get-TdLogSource $k)); $f.told | Add-Member -NotePropertyName $k -NotePropertyValue $text -Force
                }
            }
            # Windows did not answer about the disk this time.
            if (-not $facts['bitlocker']) { $was = [string](Get-TdProp $f.told 'bitlocker' $said['bitlocker']); if ($was -and (Get-TdLateWord $was) -ne 'good') { $open += 'BitLocker' } }
            $open = @($open | Select-Object -Unique)
        }
        $f.looked = $used; $f.open = $open; $f.unseen = $unseen; $f.all = @(@($f.all) + $open | Where-Object { $_ } | Select-Object -Unique)
        if (-not $open.Count -or $over) {
            $f.ended = if ($open.Count) { 'late' } elseif ($unseen.Count) { 'unseen' } else { 'right' }
            $text = @(if ($open.Count) { "Still open $($script:FollowHours) hours after the finish: $(Join-TdShort $open). Touchdown stops checking." } elseif ($f.all.Count) { "Everything that was still open is right now: $(Join-TdShort $f.all)." }
                if ($unseen.Count) { "Not checked, because only the person's own window can see it: $(Join-TdShort $unseen)." })
            if ($text.Count) { $text += @(if ($said['secureboot'] -cmatch 'OFF') { 'Secure Boot is OFF.' }; if ($said['tpm'] -cmatch 'NOT') { 'The security chip (TPM) is not ready.' }); $news += & $add 'info' '' '' (Limit-TdText ($text -join ' ') 300) }
        } elseif ($first) { $busy = $true; Write-TdAudit $Paths 'follow' @{ runId = $r.runId; reason = "Still open at the finish: $($open -join ', '). Touchdown keeps checking."; notseen = ($unseen -join ', ') } }
        foreach ($e in $news) { Add-TdEvent $Paths $Config $e }
        if ($left.Count) { Save-TdSafely $file ($said | ConvertTo-Json -Compress -Depth 5); $script:Said = $null }
        $r = Read-TdRun $Paths | Where-Object { $_.runId -eq $r.runId } | Select-Object -First 1          # with the new numbers
        if ($r) { $r | Add-Member -NotePropertyName follow -NotePropertyValue $f -Force; Save-TdRunFile $Paths $r }
    }
    $busy -and [bool]@(Read-TdRun $Paths | Where-Object { Test-TdFollowed $_ }).Count
}
