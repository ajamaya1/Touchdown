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
$script:ImeStamp     = ''      # what those files looked like when they were last read
$script:EventIds     = [ordered]@{      # the event logs we read, and the numbers that matter in each
    'System' = 1, 19, 20, 21, 41, 42, 43, 107, 506, 507, 1074; 'Application' = 1033, 1034; 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin' = 72, 75, 404
    'Microsoft-Windows-User Device Registration/Admin' = 300, 306, 358; 'Microsoft-Windows-ModernDeployment-Diagnostics-Provider/Autopilot' = @(170)
    'Microsoft-Windows-HelloForBusiness/Operational' = 3055, 5812, 7055, 8055; 'Microsoft-Windows-Shell-Core/Operational' = 62404, 62406, 62407
    'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Enrollment' = 72, 75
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
$script:NormalTrouble = 'AP801', 'AP817', 'AP826', 'MS1005'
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
    # Not seen in a log yet. These names are in the setup pages of Windows 11 itself (C:\Windows\SystemApps, CloudExperienceHost).
    '^CommercialOOBE_WhiteGlove_TechnicianFlow_FailedDueTo\w+$' = 'failed'
    '^CommercialOOBE_(ESPDevicePreparation_DeviceEnrollment_WhiteGlove\w+Error|ESPDeviceSetup_\w+Installation_Failed)$' = 'whycode'
}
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

function Hide-TdSecret {
    <# A sentence without passwords, keys and tokens. For any line we send. Install commands get ConvertTo-TdSafeCommand first. #>
    param([string]$Text)
    $value = '(?:"[^"]*(?:"|$)|''[^'']*(?:''|$)|[^\s"''])+'
    $loose = 'pass(?!ive)|pwd|secret|token|key|credential|sas|sig|auth|licen[cs]e|serial|activation'      # anywhere in a name
    $whole = '(?:[\w-]*[_-])?(?:pw|pin|psk|otp|cid)\d*'                                                      # too short for that: only as a word of its own
    $t = [regex]::Replace($Text, '(?i)(\bnet(?:\.exe)?\s+use\s+)(?=\S*[:\\*]).*', '$1***')
    $t = [regex]::Replace($t, "(?i)((?:[\w-]*(?:$loose)[\w-]*|(?<![\w-])$whole)[`"']?(?:\s*=\s*|:(?![\s\\]|//)))$value", '$1***')          # NAME=x and name:x
    $t = [regex]::Replace($t, "(?i)([\w-]*(?:passw|passphrase|pwd|secret|api[_ -]?key|token)[\w-]*[`"']?\s*:\s+)$value", '$1***')        # Password: x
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
function Hide-TdPerson {
    <# Windows' or Intune's own words without who it is about: email addresses, account names, account IDs, profile folders, and the company in an address or behind a label. #>
    param([string]$Text)
    $t = [regex]::Replace($Text, '(?i)https?://([^\s/,;)"'']+)[^\s,;)"'']*', [Text.RegularExpressions.MatchEvaluator]{ param($m) if ($m.Groups[1].Value -match '(^|\.)(microsoft|microsoftonline|windows|azure)\.(com|net)$') { "https://$($m.Groups[1].Value)/***" } else { '***' } })
    $t = $t -replace '[^\s"''<>(]+@[^\s"''<>)]+', '***' -replace 'S-1-\d+(-\d+)+', '***' -replace '(?i)[\w-]+\.onmicrosoft\.com', '***' -replace '(?i)(\\Users\\)[^\\/"''<>|\r\n]+', '$1***' -replace '(?i)\bAzureAD\\[^\s,;)]+', '***'
    # DOMAIN\name, but no path: the domain is in capitals or stands behind a word like user, there is one backslash, and it is no part of the registry or a file.
    $name = '(?![\w.$-]+\.(?:exe|dll|ps1|psm1|log|json|cmd|bat|msi|msix|txt|inf|sys|xml|cab|dat)\b)[\w.$-]*[\w$](?![\\\w])'
    $t = $t -creplace "(?<![\\/:\w.%-])(?!(?:HK[A-Z_]+|SOFTWARE|SYSTEM|SYSTEM32|SECURITY|SAM|HARDWARE|MACHINE|REGISTRY|WINDOWS|USERS|MICROSOFT|BUILTIN|AUTHORITY)\\)[A-Z0-9][A-Z0-9-]{0,14}\\$name", '***' -replace "(?<=\b(?:for|by|as|user|account) )(?!(?:HK\w+|SOFTWARE|SYSTEM|BUILTIN)\\)[\w-]{1,15}\\$name", '***'
    $t -replace '(?i)\b((?:(?:current|login|impersonated) )?(?:user(?: ?(?:name|email|id|sid|display name))?|upn|sid)|(?:tenant|idp) ?(?:name|id)|\w*(?: |\b|(?<=\w))domain(?: ?name)?|account ?name|vpn(?: ?(?:name|profile|connection))?|auth ?token|password|ssid)["'']? *[:=] *(\((?:[^()]|\([^()]*\))*\)|"[^"]*"|[^,;\r\n]+)', '$1: ***'
}

function Get-TdRawText {
    <# The message of an event as Windows wrote it, cleaned. Names stand behind English labels, so for the logs that have them another language gives nothing at all rather than a guess.
       IDs are taken out, except the one of a request (correlation, activity): Microsoft finds its own log with it. #>
    param([string]$Text, [string]$Area, [bool]$English = ([Globalization.CultureInfo]::CurrentUICulture.TwoLetterISOLanguageName -eq 'en'))
    if (-not $Text -or ($Area -and $Area -ne 'Autopilot' -and -not $English)) { return '' }
    $t = if ($Text.Length -gt 4000) { $Text.Substring(0, 4000) } else { $Text }
    if ($Area -eq 'Device registration') {
        # These hold the person, the company and keys, each on a line of its own. Only the first line, and the lines that are known to be safe.
        $n = 0; $t = @($t.Trim() -split '[\r\n]+' | Where-Object { $n++ -eq 0 -or $_ -match '^\s*(Exit code|Error( code)?|Server error( message| code)?|Tenant type|Registration type|Activity Id|(The server returned )?HTTP ?status|Client request ID|Server request ID|CorrelationId|Request status code|Recommended client response)\b' -or $_ -match ': (Yes|No|Not Tested)\s*$' }) -join "`n"
    } elseif ($Area -eq 'Device management') { $t = (Get-TdSafeSetting $t) -replace '(?is)\b((?:string |int |binary )?(?:value|data|payload)) *:.*?(?=,? *Result *:|$)', '$1: ***' }          # what a setting is set to can be anything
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
    if ($p -match '^(?:[A-Za-z]:|%[\w()]+%)\\[^:*?"<>|=;&@]+$' -or $p -match '^[^:*?"<>|=;&@/]*\\[^:*?"<>|=;&@/]+\.(?:log|txt)$') { Hide-TdSecret $p }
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
    $current = [string]$Seen['current']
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
        $p = switch ($Matches[1]) { 'DeviceSetup' { 'Intune is installing the apps for the computer.' } 'AccountSetup' { 'Intune is installing the apps for the person.' } 'NotInEsp' { 'Intune says the setup screens are finished.' } }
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
    if ($Message -match "execution type: (\w+) for policy with id: ($g)") { $kind = $Matches[1]; $Seen['current'] = $Matches[2].ToLower(); if ($kind -eq 'Install') { return & $start $Matches[2] }; return }
    if ($Message -match "SetCurrentDirectory:.*\\($g)_\d+") { $Seen['current'] = $Matches[1].ToLower(); return }
    if ($Message -match 'lpExitCode (-?\d+)\s*$' -and $current) { $c = $Matches[1]; $w = Get-TdExitWords $c; return & $say $current "installer ended with code $c$(if ($w) { " ($w)" })." 'exit' }
    if ($Message -match 'Installation is timeout' -and $current) { return & $say $current 'took too long to install, so Intune stopped it.' }
    if ($Message -match "Operation Phase = (\w+)") {
        $phase = $Matches[1]; if ($Message -notmatch "app = ($g)") { return }; $id = $Matches[1]
        switch ($phase) { 'Downloading' { return & $say $id 'is downloading.' } 'Installing' { return & $start $id } 'Error' { return & $say $id 'FAILED to install.' } }
        return
    }
    if ($Message -match "Execution state for app with id: ($g).*?`"+NewValue`"+:`"+(\w+)") {
        $id = $Matches[1]
        switch -Regex ($Matches[2]) { '^Success' { return & $say $id 'finished installing.' } 'PendingReboot' { return & $say $id 'is installed and needs a restart.' } '^Error' { return & $say $id "FAILED to install ($_)." } }
        return
    }
    if ($Message -match "Download state for app with id: ($g).*?`"+NewValue`"+:`"+(Error\w+)") { return & $say $Matches[1] "FAILED to download ($($Matches[2]))." }
    if ($Message -match "Decryption is failed for appId ($g)") { return & $say $Matches[1] 'FAILED to unpack.' }
    if ($Message -match "Detection for policy with id: ($g).*?detection state: (\w+)") {
        if ($Matches[2] -eq 'Detected') { return & $say $Matches[1] 'was found on the computer.' 'found' }
        return & $say $Matches[1] 'is not on the computer yet.' 'found'
    }
    if ($Message -match "Applicability check for policy with id: ($g).*?applicability state: NotApplicable") { return & $say $Matches[1] 'does not apply to this computer, so it was skipped.' }
    if ($Message -match "App with id: ($g) to install is in GRS") { return & $say $Matches[1] 'failed earlier. Intune will try again later.' }
    if ($Message -match 'A restart is required to continue processing apps') { return [pscustomobject]@{ Key = 'restart'; Text = 'Intune needs a restart before it can install more apps.' } }
}

function Get-TdImeNews {
    <# Everything new in Intune's logs, oldest first. #>
    param($Config, [hashtable]$Seen, [string]$Folder = $script:ImeLogFolder)
    $script:ImeStamp = Get-TdImeStamp $Folder          # before reading: what comes in meanwhile is seen as new
    # Files that Intune put aside before we came. Windows' own logs go first and these after that, one in each look, because one can hold 20,000 messages. Intune's present files wait for them, so the order stays right.
    $done = @(([string]$Seen['oldlogs']) -split '\|' | Where-Object { $_ })
    $old = @(foreach ($f in $script:ImeLogs) { if (-not $Seen.ContainsKey("pos:$f")) { Get-TdOldLog (Join-Path $Folder $f) | Where-Object { $_.Name -notin $done } } }) | Sort-Object LastWriteTimeUtc | Select-Object -First 1
    if ($old) { $script:ImeStamp = ''; if (-not $Seen.ContainsKey('oldlogs')) { $Seen['oldlogs'] = ''; return }; $Seen['oldlogs'] = @($done + $old.Name) -join '|' }
    $all = if ($old) { try { ConvertFrom-TdImeText (Select-TdImeText (Read-TdPart $old.FullName 0).Text) $old.LastWriteTimeUtc $old.CreationTimeUtc | Add-Member -NotePropertyName File -NotePropertyValue $old.FullName -PassThru } catch { } } else { foreach ($f in $script:ImeLogs) { try {
        # New lines came after the last one we read, and the first ones came after the file was made.
        $p = Join-Path $Folder $f; $after = if ($Seen["at:$f"]) { ([DateTimeOffset]$Seen["at:$f"]).UtcDateTime } elseif (-not $Seen["pos:$f"]) { [IO.File]::GetCreationTimeUtc($p) } else { [DateTime]::MinValue }
        $new = @(ConvertFrom-TdImeText (Read-TdNewText $p $Seen) ([IO.File]::GetLastWriteTimeUtc($p)) $after)
        if ($new.Count) { $Seen["at:$f"] = $new[-1].TimeUtc.ToString('o'); $new | Add-Member -NotePropertyName File -NotePropertyValue $p -PassThru }
    } catch { } } }
    $n = 0
    foreach ($m in @($all | ForEach-Object { $_ | Add-Member -NotePropertyName Order -NotePropertyValue ($n++) -PassThru } | Sort-Object TimeUtc, Order)) {
        foreach ($x in @(ConvertFrom-TdImeMessage $m.Message $Config $Seen $m.TimeUtc ([IO.Path]::GetFileName($m.File)))) {
            if (-not $x -or $Seen[$x.Key] -eq $x.Text) { continue }
            $Seen[$x.Key] = $x.Text; [pscustomobject]@{ Text = $x.Text; TimeUtc = $m.TimeUtc; Source = $m.File; Raw = $(if ($x.Text -notmatch ' is downloading: ') { New-TdRaw $m.File (Hide-TdPerson ($m.Message -replace $script:UserId, '$1***')) }) }
        }
    }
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
    if ($script:EventWatch.Count) {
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

function Get-TdHelloFact {
    <# Windows Hello and restarts, from the Windows event logs. Only: the logs worth searching. #>
    param([DateTime]$Since, [hashtable]$Seen = @{}, [string[]]$Only = $script:EventLogs)
    $facts = [ordered]@{}
    $say = @{ 358 = 'Windows Hello: Windows will ask for a PIN.'; 300 = 'Windows Hello: set up and registered.'; 3055 = 'Windows Hello: started setting up.'; 8055 = 'Windows Hello: the PIN is ready on this computer.'; 7055 = 'Windows Hello: setup FAILED.'; 5812 = 'Windows Hello: PIN changed.'; 62404 = 'Windows Hello: the PIN screen opened.' }
    $logs = @(@('Microsoft-Windows-User Device Registration/Admin', @(300, 358)), @('Microsoft-Windows-HelloForBusiness/Operational', @(3055, 7055, 8055, 5812)), @('Microsoft-Windows-Shell-Core/Operational', @(62404)))
    $found = foreach ($q in @($logs | Where-Object { $_[0] -in $Only })) { Get-WinEvent -FilterHashtable @{ LogName = $q[0]; Id = $q[1]; StartTime = $Since.ToLocalTime() } -MaxEvents 30 -ErrorAction SilentlyContinue }
    foreach ($e in @($found | Sort-Object TimeCreated)) {
        if ($e.Id -eq 62404 -and $e.Message -notmatch 'AADHello|NGC') { continue }      # other setup pages use the same number
        $k = "hello:$($e.Id):$($e.RecordId)"; $facts[$k] = $say[[int]$e.Id]; $script:FactTime[$k] = $e.TimeCreated.ToUniversalTime(); $script:FactExact[$k] = $true
        $script:FactRaw[$k] = New-TdEventRaw $e $(if ($e.Id -eq 62404) { [string]@($e.Properties)[0].Value } else { Get-TdRawText $e.Message 'Device registration' })
    }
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
    [bool]($script:Said -and $script:Said.Data['nobody'] -and $script:Said.Data['all'])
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
    $steps = @(([string]$Seen['why:steps']) -split ',' | Where-Object { $_ } | ForEach-Object { if ($script:ShellSteps[$_]) { $script:ShellSteps[$_] } else { $_ } }); $took = [int]$Seen['why:took']
    $say = if ($Seen['why:part']) { "$($Seen['why:part']) failed$(if ($steps.Count) { " at $($steps -join ' and ')" })$(if ($Seen['why:count']) { ", $($Seen['why:count'])" })" } else { [string]$Seen['why:text'] }
    $time = if ($took) { "after $([Math]::Floor($took / 60)) min $($took % 60) s" }
    "$(if ($say) { ": $say$(if ($time) { ", $time" })" } elseif ($time) { " $time" })$(if ($Seen['why:code']) { " (error $($Seen['why:code']))" })"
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
    $red = { $id, $ticks, $null = $Seen['why:fail'] -split ' '; & $add "win:pre:failed:$id" "Windows says pre-provisioning FAILED (red screen)$(Get-TdShellReason $Seen)." (New-Object DateTime ([long]$ticks), ([DateTimeKind]::Utc)) (New-TdEventRaw ([pscustomobject]@{ Id = 62407; RecordId = [long]$id; ProviderName = 'Microsoft-Windows-Shell-Core'; TimeUtc = (New-Object DateTime ([long]$ticks), ([DateTimeKind]::Utc)) }) $Seen['why:own']); $Seen['shellstate'] = 'failed'; . $forget }
    foreach ($e in $new.Events) {
        $what = Get-TdShellWhat $e.Name; if (-not $what) { continue }; $v = Get-TdShellValue $e.Value; $part = if ($v.Part) { $script:ScreenParts[$v.Part] }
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
            if ($what -eq 'started') { continue }
        }
        if ($what -like 'part*') {
            # The end has the same key as the one from the registry, so it is said once.
            if ($part -and $what -eq 'part') { & $add "screenstart:$($v.Part)" "Setup screen, ${part}: started." }
            elseif ($part) { $Seen.Remove("oldscreen:$($v.Part).Status"); & $add "screen:$($v.Part).Status" "Setup screen, ${part}: $(if ($what -eq 'partdone') { 'finished' } else { 'FAILED' })." }
            # The setup screen of a normal Autopilot uses the same log, so a part that failed only counts while pre-provisioning is going on.
            if ($what -eq 'partfailed' -and $state -in 'started', 'again' -and -not $Seen['why:part']) { $Seen['why:part'] = $part; if ($state -eq 'started' -and -not $Seen['why:fail']) { . $fail 'part' } }
            continue
        }
        if ($what -like 'why*') {
            if ($over) { continue }
            if ($what -eq 'whycode') { if ($v.Code) { $Seen['why:code'] = $v.Code } }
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
            if ($e.Name -like '*_FailedDueTo*') { $Seen['why:text'] = $v.Message; if ($v.Code) { $Seen['why:code'] = $v.Code } }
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
    param([string]$Text, [string]$Area)
    $t = $Text
    if ($Area -eq 'Device registration') { $t = ($t.Trim() -split '[\r\n]+')[0]; if ($Text -match '(?i)Server error(?: message)?: *([^\r\n]{3,})') { $t = "$($t.TrimEnd('. ')). $($Matches[1])" } }
    elseif ($Area -eq 'Microsoft Entra sign-in') { $t = $t -replace '(?s)\b(Logged at |Request: |Trace ID: |Exception of type ).*$' }
    $t = Get-TdRawText $t $Area
    $t = $t -replace "(?i)[,.;]? *\b(HRESULT|MS-CV|Correlation ?(?:ID|vector)[^:=]{0,25}|Status code|Exit code) *[:=] *(0x[0-9a-f]+|\*\*\*|[\w+/.-]*\w)", '' -replace '\b(Error|Result) *: *\(?(0x[0-9A-Fa-f]{8})\)? *', ''
    ($t -replace '\s+', ' ' -replace ' ([.,])', '$1' -replace '\.{2,}', '.').Trim(' .,:;')
}

function Get-TdTroubleLine {
    <# One warning or error as a sentence: plain words, then what Microsoft support asks for (codes, status, correlation ID), then Windows' own words. A long line loses its end first.
       Key is the same for an event that repeats itself. #>
    param([string]$Log, $Event)
    $a = $script:ErrorLogs[$Log]; $ap = $a.Area -eq 'Autopilot'; $msg = [string]$Event.Message; $codes = @(); $facts = @()
    $all = ((@($Event.Values | ForEach-Object { [string]$_ }) + $msg) -join "`n") -replace '\\"', '"'
    foreach ($v in $Event.Values) { if ($v -is [int] -or $v -is [uint32] -or $v -is [long]) { $n = [long]$v; if ($n -lt 0 -or ($n -ge 2147483648 -and $n -le 4294967295)) { $codes += '0x{0:X8}' -f ($n -band 4294967295) } } }
    foreach ($m in [regex]::Matches($all, '\b0x([0-9A-Fa-f]{8})(?![0-9A-Fa-f])')) { $codes += "0x$($m.Groups[1].Value.ToUpperInvariant())" }
    $codes = @($codes | Where-Object { $_ -ne '0x00000000' } | Select-Object -Unique -First 2)
    $name = if ($all -match '"ErrorCode"\s*:\s*"([\w.-]{1,60})"' -or $all -match '\b(AADSTS\d{4,8})\b') { $Matches[1] }
    $status = if ($all -match '(?i)\b(?:status code|http ?status(?: code)?|request status|response code) *[:=]? *(\d{3})\b') { $Matches[1] } elseif ($ap -and $Event.Id -in 826, 831, 834, 840, 842) { @($Event.Values | Where-Object { "$_" -match '^[1-5]\d\d$' })[0] }
    if ($name) { $facts += $name }; foreach ($c in $codes) { $facts += "$(if ($ap -or $a.Area -eq 'Device management') { 'HRESULT' } else { 'code' }) $c" }; if ($status) { $facts += "status $status" }
    # These two name one request, not a person or a computer. Microsoft finds its own log of that request with them.
    if ($ap -and $all -cmatch '(?<![\w+/=.-])([A-Za-z0-9+/]{16,22}(?:\.\d{1,5}){1,6})(?![\w+/=-])') { $facts += "MS-CV $($Matches[1])" }
    if ($msg -match "(?i)\b(?:correlation|server request|client request|activity) ?id[^:=\r\n]{0,25}[:=] *\{?($script:GuidPattern)") { $facts += "correlation ID $($Matches[1])" }
    elseif ($a.Id -eq 'AAD' -and $Event.Id -ne 1263) { $g = @($Event.Values | Where-Object { "$_" -match "^\{?$script:GuidPattern\}?$" })[0]; if ($g) { $facts += "correlation ID $("$g".Trim('{}'))" } }
    $level = switch ($Event.Level) { 1 { 'critical error' } 3 { 'warning' } default { 'error' } }
    $server = if ($all -match '"(?:ErrorMessage|message)"\s*:\s*"([^"]{3,})"') { $Matches[1] }
    $words = if ($server) { Get-TdTroubleWords $server 'Autopilot' } else { Get-TdTroubleWords $msg $a.Area }
    $plain = $script:TroubleNames["$($a.Id)$($Event.Id)"]
    $normal = if ("$($a.Id)$($Event.Id)" -in $script:NormalTrouble) { ' This can also come in a setup that goes well.' }
    $text = if ($plain) { "$plain ($((@($level) + $facts) -join ', ')).$normal$(if ($words -and $server) { " $words." })" }
        elseif ($normal) { "$($a.Area) wrote $(if ($level -eq 'error') { 'an' } else { 'a' }) $level$(if ($facts.Count) { " ($($facts -join ', '))" }).$normal$(if ($words) { " $words." })" }
        else { "$($a.Area) reported $(if ($level -eq 'error') { 'an' } else { 'a' }) $level$(if ($facts.Count) { " ($($facts -join ', '))" })$(if ($words) { ": $words" })." }
    # One number is used for many things, like every policy that fails, so the words count too. Not the numbers, IDs and times in them, because those differ each time. In another language the cleaned words can be empty; a fingerprint of the original stays on this computer.
    $same = (($(if ($words) { $words } else { $msg }) -replace $script:GuidPattern, '#' -creplace '(?<![\w+/=.-])[A-Za-z0-9+/]{16,22}(?:\.\d{1,5}){1,6}', '#') -replace '(?i)0x[0-9a-f]+|\d+', '#' -replace '\s+', ' ').ToLowerInvariant()
    [pscustomobject]@{ Text = $text; Key = "$($a.Id):$($Event.Id):$((@($name) + $codes | Where-Object { $_ }) -join ','):$((Get-TdTextHash $same).Substring(0, 12))" }
}

function Get-TdTroubleFact {
    <# Every warning, error and critical event of the logs in $script:ErrorLogs, with Windows' own time. Seen keeps the number of the last event of each log (errat:...), so what was written
       while Touchdown or the computer was off is read at the next start, and nothing is said twice.
       The same event with the same code is said once. After that only how often it was seen: after 5 minutes, then 10, 20 and so on, up to every 4 hours. #>
    param([DateTime]$Since, [Parameter(Mandatory)][hashtable]$Seen, [string[]]$Only = $script:EventLogs, [DateTime]$NowUtc = [DateTime]::UtcNow)
    $facts = [ordered]@{}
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
            $line = Get-TdTroubleLine $log $e; $k = "rep:$($line.Key)"; $source = "Event Viewer $log, event $($e.Id)"
            if (-not $Seen[$k]) {
                $f = "err:$($a.Id):$($e.Id):$($e.RecordId)"; & $add $f $line.Text $e.TimeUtc $source; $script:FactRaw[$f] = New-TdEventRaw $e (Get-TdRawText $e.Message $a.Area)
                $Seen[$k] = "1|1|$($e.TimeUtc.Ticks)|$($e.TimeUtc.Ticks)|5|$($e.TimeUtc.AddMinutes(5).Ticks)|$source"; $Seen["say$k"] = Limit-TdText $line.Text 230; continue
            }
            $p = $Seen[$k] -split '\|'; $p[0] = [long]$p[0] + 1; $p[3] = [Math]::Max([long]$p[3], $e.TimeUtc.Ticks); $Seen[$k] = $p -join '|'
        }
    }
    foreach ($k in @($Seen.Keys -like 'rep:*')) {          # seen, said, first, last, minutes to wait, when to say it again, source
        $p = $Seen[$k] -split '\|'; if ($p[0] -eq $p[1] -or $NowUtc.Ticks -lt [long]$p[5]) { continue }
        $from = (New-Object DateTime ([long]$p[2]), ([DateTimeKind]::Utc)).ToLocalTime(); $to = New-Object DateTime ([long]$p[3]), ([DateTimeKind]::Utc)
        & $add "err:again:$($p[0]):$k" "Seen $($p[0]) times since $(Format-TdTime $from $(if ($from.Date -eq $NowUtc.ToLocalTime().Date) { 'HH:mm' } else { 'yyyy-MM-dd HH:mm' })) (computer time): $($Seen["say$k"])" $to $p[6]
        $wait = [Math]::Min(240, [int]$p[4] * 2); $p[1] = $p[0]; $p[4] = $wait; $p[5] = $NowUtc.AddMinutes($wait).Ticks; $Seen[$k] = $p -join '|'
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
        $d = Get-CimInstance -Namespace root\cimv2\Security\MicrosoftVolumeEncryption -ClassName Win32_EncryptableVolume -Filter "DriveLetter='$env:SystemDrive'" -ErrorAction Stop
        $facts['bitlocker'] = switch ([int]$d.ConversionStatus) { 1 { "Disk encryption (BitLocker): done$(if ($d.ProtectionStatus -eq 1) { ', protection is on' } else { ', protection is not on yet' })." } 2 { 'Disk encryption (BitLocker): encrypting now.' } 0 { 'Disk encryption (BitLocker): not encrypted yet.' } default { 'Disk encryption (BitLocker): paused.' } }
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
    $facts = [ordered]@{}; $from = $Since.ToLocalTime()
    $ask = { param($Filter, $Most = 40) if ($Filter.LogName -notin $Only) { return }; $Filter.StartTime = $from; Get-WinEvent -FilterHashtable $Filter -MaxEvents $Most -ErrorAction SilentlyContinue }
    $all = @(
        & $ask @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WindowsUpdateClient'; Id = 19, 20, 21, 43 } 200          # a new computer gets dozens of drivers at once
        & $ask @{ LogName = 'System'; ProviderName = 'User32'; Id = 1074 }
        & $ask @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41, 42, 107 }
        & $ask @{ LogName = 'Application'; ProviderName = 'MsiInstaller'; Id = 1033, 1034 }
        & $ask @{ LogName = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin'; Id = 72, 75, 404 } 200
        & $ask @{ LogName = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Enrollment'; Id = 72, 75 }
        & $ask @{ LogName = 'Microsoft-Windows-User Device Registration/Admin'; Id = 306 }
        & $ask @{ LogName = 'Microsoft-Windows-ModernDeployment-Diagnostics-Provider/Autopilot'; Id = 170 }
    )
    # Newer laptops sleep another way (Modern Standby), with a start and an end. The screen going off for a moment is written down too, so only 3 minutes or more count.
    $in = $null
    foreach ($e in @(& $ask @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 506, 507 } 60 | Where-Object { $_ } | Sort-Object RecordId)) {
        if ($e.Id -eq 506) { $in = $e; continue }; if (-not $in) { continue }
        $m = ($e.TimeCreated - $in.TimeCreated).TotalMinutes
        if ($m -ge 3 -and $m -lt 525600) { foreach ($x in $in, $e) {
            $key = "win:System:$($x.RecordId)"; $facts[$key] = if ($x.Id -eq 506) { 'The computer went into standby.' } else { "The computer woke up from standby after about $(Format-TdLong $m)." }
            $script:FactTime[$key] = $x.TimeCreated.ToUniversalTime(); $script:FactExact[$key] = $true; $script:FactSource[$key] = "Event Viewer System, event $($x.Id)"; $script:FactRaw[$key] = New-TdEventRaw $x (Get-TdRawText $x.Message)
        } }
        $in = $null
    }
    foreach ($e in @($all | Where-Object { $_ } | Sort-Object TimeCreated)) {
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
            1074 { "$(Get-TdStopWords $who $(if ($e.Properties.Count -gt 4) { $e.Properties[4].Value }))" }
            41  { 'The computer stopped without shutting down properly.' } 42 { 'The computer went to sleep.' } 107 { 'The computer woke up.' }
            170 { 'Autopilot: the profile was downloaded.' } 306 { 'Joining Microsoft Entra ID succeeded.' } 72 { 'Enrolling in device management succeeded.' } 75 { 'Enrolling in device management by itself succeeded.' }
        }
        if (-not $t -or $setting -match 'FakePolicy') { continue }          # Windows tests itself with a setting that never exists
        $key = if ($setting) { "setting:$setting" } elseif ($busy) { "win:waits:$($busy.ToLower())" } elseif ($e.LogName -like '*ModernDeployment*') { "win:autopilot:$($e.Id)" } else { "win:$($e.LogName):$($e.RecordId)" }      # Autopilot repeats itself, so each of its messages counts once
        if (-not $facts.Contains($key)) {
            $facts[$key] = $t; $script:FactTime[$key] = $e.TimeCreated.ToUniversalTime(); $script:FactExact[$key] = $true; $script:FactSource[$key] = "Event Viewer $($e.LogName), event $($e.Id)"
            # Who asked for a restart is in that event by name, so only the parts we use.
            $script:FactRaw[$key] = New-TdEventRaw $e $(if ($e.Id -eq 1074) { "$who, $(@($e.Properties | Select-Object -Skip 3 -First 2 | ForEach-Object { $_.Value }) -join ', ')" } else { Get-TdRawText $e.Message $(if ($e.LogName -like '*DeviceManagement*' -or $e.Id -eq 404) { 'Device management' } elseif ($e.LogName -like '*Registration*') { 'Device registration' }) })
        }
    }
    $facts
}

# ---------------------------------------------------------------- send what is new
function Update-TdSetupLog {
    <# Sends whatever is new since last time. What was already said is kept in a file, so a restart does not repeat it.
       Part: all, or only the quick ones. ime is Intune's log files, events is those and the Windows event logs. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config, [string]$Folder = $script:ImeLogFolder, [scriptblock]$Look = {
        param($c, $s, $t, $seen, $part)
        $x = if ($part -eq 'all') { Get-TdSetupFact $c $s $t $seen -NoEvents } else { [ordered]@{} }
        $back = Get-TdSetupStart ([DateTimeOffset]$run.firstSeenUtc).UtcDateTime; $logs = @(Get-TdEventLogNews "$($t.Ticks) $($run.runId)"); $more = @(if ($logs.Count) { Get-TdHelloFact $t $seen $logs; Get-TdWindowsFact $t $logs; Get-TdShellFact $seen $logs; Get-TdTroubleFact $back $seen $logs }; Get-TdLostFact)          # pre-provisioning can begin long before Touchdown is installed
        if ($part -eq 'all') {
            if ($script:Clock.Elapsed.TotalSeconds -ge $script:NextComputerLook) { $own = @(Get-TdComputerFact -Again:($script:NextComputerLook -ge 0)) + @(Get-TdMachineFact $seen -Again:($script:NextComputerLook -ge 0)); foreach ($m in $own) { if ($m) { foreach ($k in $m.Keys) { $script:FactQuiet[$k] = $true } } }; $more += $own; $script:NextComputerLook = $script:Clock.Elapsed.TotalSeconds + 60 }
            # These take long, and can wait when the setup screens just wrote something. Not in the first look, because what is there then is not news later.
            foreach ($slow in { if (-not $run.result) { Get-TdHealthFact } }, { Get-TdInstallerFact }, { Get-TdProgramFact }) { if ($seen['looked'] -and (Test-TdEventTold -Shell)) { break }; $more += & $slow }
        }
        foreach ($m in $more) { if ($m) { foreach ($k in $m.Keys) { $x[$k] = $m[$k] } } }
        $x
    }, [ValidateSet('all', 'events', 'ime')][string]$Part = 'all')
    $run = Read-TdRun $Paths | Where-Object { $_.result -ne 'failed' -and -not (Test-TdRunClosed $Config $_) } | Sort-Object firstSeenUtc | Select-Object -Last 1
    if (-not $run) { return }
    $file = Join-Path (Split-Path $Paths.Runs) 'said.json'; $said = @{}; $first = $true; $was = $script:Said; $script:Said = $null          # if this look breaks off, the next one starts from the file
    $stamp = { $i = New-Object IO.FileInfo $file; if ($i.Exists) { "$file $($i.Length) $($i.LastWriteTimeUtc.Ticks)" } }
    if ($was -and $was.Stamp -ne (& $stamp)) { $was = $null }          # somebody changed or removed the file
    if ($was) { $said = $was.Data; $first = $false }
    elseif ((Test-Path -LiteralPath $file) -or (Test-Path -LiteralPath "$file.tmp")) { try { if (-not (Test-Path -LiteralPath $file)) { [IO.File]::Move("$file.tmp", $file) }          # the computer stopped in the middle of a save
        (Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties | ForEach-Object { if ($_.Name -notmatch '^(cmd|saidcmd):') { $said[$_.Name] = $_.Value } }; $first = $false } catch { $said = @{} } }      # an older Touchdown kept install commands with less hidden
    if ($first) { $Part = 'all' }
    $left = @(); if ($said['pending']) {
        # The computer or this program stopped before the last lines were surely queued. When the run knows them they have their numbers: queue them again under the same ones, and nothing comes twice. When it does not, they go along with the lines of this look.
        $left = @($said['pending']); $of = Read-TdRun $Paths | Where-Object { (Get-TdProp $_ 'batch') -eq $said['batch'] } | Select-Object -First 1
        if ($of) { Add-TdLine $Paths $of $left; $left = @() }
        if (@($said['pending'] | Where-Object { $_.itemId -like 'win:pre:*' }).Count) { $script:SendNow = $true }; $said.Remove('pending')
    }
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
        if ($said[$k] -ne $facts[$k]) { $said[$k] = $facts[$k]; if (-not $first -or $k -notmatch '^(boot$|prog:)') { $news += [pscustomobject]@{ Key = $k; Quiet = [bool]$script:FactQuiet[$k]; Text = $facts[$k]; Source = $(if ($script:FactSource[$k]) { $script:FactSource[$k] } else { Get-TdLogSource $(if ($k -like 'screen:*' -and $script:FactExact[$k]) { "screenstart:$k" } else { $k }) }); Raw = $script:FactRaw[$k]; TimeUtc = $(if ($script:FactTime[$k]) { $script:FactTime[$k] } else { $now }); Exact = [bool]$script:FactExact[$k]; Now = $k -match '^(win:pre:|screen|boot$)'; ItemId = $(if ($k -match '^win:pre:[a-z]+') { $Matches[0] } else { '' }) } } }
    }
    if ($run.sid -eq $script:SetupSid -and -not $said['all']) {
        $can = @($Config.items | Where-Object { Test-TdSetupItem $_ }); $ok = @($can | Where-Object { $run.checks.($_.id) -eq 'ok' })
        if ($can.Count -and $ok.Count -eq $can.Count) { $said['all'] = 'yes'; $news += [pscustomobject]@{ Text = "All $($can.Count) of $($can.Count) apps are installed. Device setup is done."; Source = $script:OwnList; TimeUtc = $now } }
    }
    # Say so, once, when setup goes quiet for 15 minutes with apps still missing. Time that the computer was off or asleep does not count.
    if ($said['heard'] -and $said['looked'] -and ($now - ([DateTimeOffset]$said['looked']).UtcDateTime).TotalSeconds -gt $script:MaxLookGap) { $said['heard'] = $now.ToString('o') }
    $said['looked'] = $now.ToString('o')
    if (@($news | Where-Object { $_.Text -notmatch '^Health:' -and -not (Get-TdProp $_ 'Quiet') }).Count -or -not $said['heard']) { $said['heard'] = $now.ToString('o'); $said['quiet'] = ''; $script:LastNews = $script:Clock.Elapsed.TotalSeconds }
    elseif (-not $run.result -and -not $said['quiet'] -and ($now - ([DateTimeOffset]$said['heard']).UtcDateTime).TotalMinutes -ge 15) {
        $wait = @($Config.items | Where-Object { $_.required -and $run.checks.($_.id) -ne 'ok' } | ForEach-Object name)
        $sure = $said['shellstate'] -in 'done', 'resealed' -or $said['screen:DeviceSetupCategory.Status'] -like '*: finished.'          # Windows said it, not only our checklist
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
    if ($events.Count) { $said['pending'] = $events; $said['batch'] = "$($run.runId) $($run.seq)"; $run | Add-Member -NotePropertyName batch -NotePropertyValue $said['batch'] -Force }; $tick = $script:Clock.Elapsed.TotalSeconds
    if ($events.Count -or $first -or -not $was -or $tick -ge $was.Next) { Save-TdSafely $file ($said | ConvertTo-Json -Compress -Depth 5); $was = @{ Stamp = (& $stamp); Next = $tick + 30 } }
    if ($events.Count) { Save-TdRunFile $Paths $run; Add-TdLine $Paths $run $events }
    $said.Remove('pending'); $script:Said = @{ Stamp = $was.Stamp; Next = $was.Next; Data = $said }          # only now: when something above failed, the next look starts from the file
}
