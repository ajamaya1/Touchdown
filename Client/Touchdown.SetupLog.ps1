<#
  Touchdown.SetupLog.ps1
  The detailed log. Turns what Windows and Intune write down during setup into plain sentences.
  Only reads. Script output is never sent, because it can hold secrets.
  Where it looks: Intune's own logs (IntuneManagementExtension.log, AppWorkload.log), the setup screen's
  status in the registry, and the Windows event logs (Hello, updates, restarts, Autopilot, and what Windows says about pre-provisioning).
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
$script:ImeStamp     = ''      # what those files looked like when they were last read
$script:EventIds     = [ordered]@{      # the event logs we read, and the numbers that matter in each
    'System' = 1, 19, 20, 21, 41, 42, 43, 107, 1074; 'Application' = 1033, 1034; 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin' = @(404)
    'Microsoft-Windows-User Device Registration/Admin' = 300, 301, 304, 305, 358, 362; 'Microsoft-Windows-ModernDeployment-Diagnostics-Provider/Autopilot' = 115, 165, 170, 172, 180, 185
    'Microsoft-Windows-HelloForBusiness/Operational' = 3055, 5812, 7055, 8055; 'Microsoft-Windows-Shell-Core/Operational' = 62404, 62406, 62407
}
$script:EventLogs    = @($script:EventIds.Keys)
$script:EventMark    = @{}      # how far each event log was when it was last searched
$script:EventFrom    = ''
$script:NextAllEvents = 0
$script:EventWatch   = @{}      # Windows tells us about new events through these, one for each log
$script:ScreenSince  = @{}      # when the registry first said that a part of the setup screen is over. See Update-TdSetupLog
$script:EventTold    = @{}      # the logs it told us about, until they are searched
$script:Said         = $null    # what was said so far, so the file is not read again for every look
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
function Read-TdNewText {
    <# What was added to a log file since last time. Seen remembers how far we got. Half-written lines wait for the next look. #>
    param([Parameter(Mandatory)][string]$File, [Parameter(Mandatory)][hashtable]$Seen)
    if (-not (Test-Path -LiteralPath $File)) { return '' }
    $key = "pos:$([IO.Path]::GetFileName($File))"; $from = [long]$Seen[$key]; $text = ''
    $read = {
        param($Path, [long]$Start)
        $s = New-Object IO.FileStream $Path, 'Open', 'Read', 'ReadWrite, Delete'
        try {
            if ($s.Length - $Start -gt $script:MaxLogRead) { $Start = $s.Length - $script:MaxLogRead }
            [void]$s.Seek($Start, 'Begin'); $b = New-Object byte[] ([int]($s.Length - $Start)); $n = 0
            while ($n -lt $b.Length) { $got = $s.Read($b, $n, $b.Length - $n); if (-not $got) { break }; $n += $got }
            $end = if ($n) { [Array]::LastIndexOf($b, [byte]10, $n - 1) } else { -1 }
            [pscustomobject]@{ Text = $(if ($end -ge 0) { [Text.Encoding]::UTF8.GetString($b, 0, $end + 1) } else { '' }); Next = $Start + $end + 1 }
        } finally { $s.Dispose() }
    }
    if ((Get-Item -LiteralPath $File).Length -lt $from) {
        # Intune started a new file. Finish the old one first.
        $base = [IO.Path]::GetFileNameWithoutExtension($File)
        $old = Get-ChildItem -Path (Join-Path (Split-Path $File) "$base-*.log") -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc | Select-Object -Last 1
        if ($old -and $old.Length -ge $from) { $text = (& $read $old.FullName $from).Text }
        $from = 0
    }
    $r = & $read $File $from; $Seen[$key] = $r.Next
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
    if ($Message -notmatch 'Get policies = |Win32App|WinGet|StatusService|Agent version|Decryption|^\[HS\]|Policies\\Scripts|AAD token|DO TEL|^Powershell execution is done' -or $Message -match 'SimulatedExecution') { return }          # Intune first walks through every app without installing it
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
    $all = foreach ($f in $script:ImeLogs) { try {
        # New lines came after the last one we read, and the first ones came after the file was made.
        $p = Join-Path $Folder $f; $after = if ($Seen["at:$f"]) { ([DateTimeOffset]$Seen["at:$f"]).UtcDateTime } elseif (-not $Seen["pos:$f"]) { [IO.File]::GetCreationTimeUtc($p) } else { [DateTime]::MinValue }
        $new = @(ConvertFrom-TdImeText (Read-TdNewText $p $Seen) ([IO.File]::GetLastWriteTimeUtc($p)) $after)
        if ($new.Count) { $Seen["at:$f"] = $new[-1].TimeUtc.ToString('o'); $new | Add-Member -NotePropertyName File -NotePropertyValue $p -PassThru }
    } catch { } }
    $n = 0
    foreach ($m in @($all | ForEach-Object { $_ | Add-Member -NotePropertyName Order -NotePropertyValue ($n++) -PassThru } | Sort-Object TimeUtc, Order)) {
        foreach ($x in @(ConvertFrom-TdImeMessage $m.Message $Config $Seen $m.TimeUtc ([IO.Path]::GetFileName($m.File)))) {
            if (-not $x -or $Seen[$x.Key] -eq $x.Text) { continue }
            $Seen[$x.Key] = $x.Text; [pscustomobject]@{ Text = $x.Text; TimeUtc = $m.TimeUtc; Source = $m.File }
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
function Start-TdEventWatch {
    <# Asks Windows to tell us about each new event we care about, the moment it is written. Its message comes in on another thread. PowerShell keeps it in its own queue, and only Test-TdEventTold takes it out,
       so nothing else runs at the same time as the rest of this program. The logs themselves are still read in the normal way: a message only says that there is something to read, so one that is lost only costs a second or two. #>
    foreach ($l in $script:EventLogs) {
        if ($script:EventWatch[$l]) { continue }
        try {
            $q = New-Object Diagnostics.Eventing.Reader.EventLogQuery $l, 'LogName', "*[System[($(@($script:EventIds[$l] | ForEach-Object { "EventID=$_" }) -join ' or '))]]"
            $w = New-Object Diagnostics.Eventing.Reader.EventLogWatcher $q
            Register-ObjectEvent $w EventRecordWritten -SourceIdentifier "TdLog:$l" -MessageData $l; $w.Enabled = $true; $script:EventWatch[$l] = $w
        } catch { Unregister-Event "TdLog:$l" -ErrorAction SilentlyContinue }          # no such log: then it is only asked about once a second, like before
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
            $id = $e.Id; $at = $e.RecordId; $mine = $id -in $script:EventIds[$Log] -and ($Log -ne $script:ShellLog -or $id -notin $script:ShellIds -or (Get-TdShellWhat ([string]$e.Properties[0].Value))); $e.Dispose()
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
        $last = try { $i = [Diagnostics.Eventing.Reader.EventLogSession]::GlobalSession.GetLogInformation($l, 'LogName'); [long]$i.OldestRecordNumber + $i.RecordCount - 1 } catch { -1 }
        $was = $script:EventMark[$l]; $told = [bool]$script:EventTold[$l]; if (-not $all -and -not $told -and $last -eq $was) { continue }
        if (-not $Peek) { $script:EventTold.Remove($l) }          # before it is read, so one that comes in meanwhile counts for the next time
        $hit = $all -or $told -or $null -eq $was -or $last -lt $was -or (Test-TdEventSince $l $was)          # lower: the log was cleared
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
    $say = @{ 358 = 'Windows Hello: Windows will ask for a PIN.'; 300 = 'Windows Hello: set up and registered.'; 301 = 'Windows Hello: registration FAILED.'; 3055 = 'Windows Hello: started setting up.'; 8055 = 'Windows Hello: the PIN is ready on this computer.'; 7055 = 'Windows Hello: setup FAILED.'; 5812 = 'Windows Hello: PIN changed.'; 62404 = 'Windows Hello: the PIN screen opened.' }
    $logs = @(@('Microsoft-Windows-User Device Registration/Admin', @(300, 301, 358)), @('Microsoft-Windows-HelloForBusiness/Operational', @(3055, 7055, 8055, 5812)), @('Microsoft-Windows-Shell-Core/Operational', @(62404)))
    $found = foreach ($q in @($logs | Where-Object { $_[0] -in $Only })) { Get-WinEvent -FilterHashtable @{ LogName = $q[0]; Id = $q[1]; StartTime = $Since.ToLocalTime() } -MaxEvents 30 -ErrorAction SilentlyContinue }
    foreach ($e in @($found | Sort-Object TimeCreated)) {
        if ($e.Id -eq 62404 -and $e.Message -notmatch 'AADHello|NGC') { continue }      # other setup pages use the same number
        $facts["hello:$($e.Id):$($e.RecordId)"] = $say[[int]$e.Id]; $script:FactTime["hello:$($e.Id):$($e.RecordId)"] = $e.TimeCreated.ToUniversalTime()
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
    <# The events with a name we use, after this number. Goes back from the newest one and stops at the number, so it is quick. Throws when the log cannot be read or is switched off. #>
    param([long]$After, [DateTime]$Since)
    if (-not (New-Object Diagnostics.Eventing.Reader.EventLogConfiguration $script:ShellLog).IsEnabled) { throw 'The log is switched off.' }
    $q = New-Object Diagnostics.Eventing.Reader.EventLogQuery $script:ShellLog, 'LogName', "*[System[($(@($script:ShellIds | ForEach-Object { "EventID=$_" }) -join ' or '))]]"; $q.ReverseDirection = $true
    $r = New-Object Diagnostics.Eventing.Reader.EventLogReader $q; $last = $After; $found = @()
    try {
        for ($n = 0; $n -lt $script:MaxShellRead; $n++) {
            $e = $r.ReadEvent(); if (-not $e) { break }
            try {
                if ($e.RecordId -le $After) { break }; if ($e.RecordId -gt $last) { $last = $e.RecordId }
                $name = [string]$e.Properties[0].Value; if (-not (Get-TdShellWhat $name) -or $e.TimeCreated.ToUniversalTime() -lt $Since) { continue }
                $found += [pscustomobject]@{ RecordId = [long]$e.RecordId; TimeUtc = $e.TimeCreated.ToUniversalTime(); Name = $name; Value = $(if ($e.Properties.Count -gt 1) { [string]$e.Properties[1].Value } else { '' }) }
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
       Seen keeps the number of the last event (shellat) and how far pre-provisioning is (shellstate: started, done, failed, resealed). So each event is read once, also after a restart,
       and what Windows says in three events becomes one line. The relay knows these lines by the start of their key, like win:pre:done.
       A red screen takes Windows about 8 seconds and several events. What they say is collected (why:...) and goes out as one line, with the time of the event that says it failed:
       as soon as the result is there, and otherwise 6 seconds after that event, or 10 after a part of the setup screen failed. #>
    param([DateTime]$Since, [Parameter(Mandatory)][hashtable]$Seen, [string[]]$Only = $script:EventLogs)
    $facts = [ordered]@{}; if ($script:ShellLog -notin $Only) { return $facts }
    $after = [long]$Seen['shellat']; $newest = $script:EventMark[$script:ShellLog]; if ($newest -gt 0 -and $newest -lt $after) { $after = 0 }          # the log was cleared and counts from 1 again
    try { $new = Read-TdShellEvent $after $Since } catch {
        if ($Seen['why:fail']) { $script:ShellHold = $script:Clock.Elapsed.TotalSeconds + 5 }
        $facts['win:pre:unread'] = 'The log where Windows writes about pre-provisioning could NOT be read.'; return $facts
    }
    $Seen['shellat'] = $new.Last
    $add = { param($Key, $Text, $TimeUtc = $e.TimeUtc) $facts[$Key] = $Text; $script:FactTime[$Key] = $TimeUtc; $script:FactExact[$Key] = $true }
    $forget = { foreach ($k in @($Seen.Keys -like 'why:*')) { $Seen.Remove($k) }; $script:ShellHold = 0 }
    $fail = { param($How) $Seen['why:fail'] = "$($e.RecordId) $($e.TimeUtc.Ticks) $How" }          # how: part (the red screen is still to come) or screen
    $red = { $id, $ticks, $null = $Seen['why:fail'] -split ' '; & $add "win:pre:failed:$id" "Windows says pre-provisioning FAILED (red screen)$(Get-TdShellReason $Seen)." (New-Object DateTime ([long]$ticks), ([DateTimeKind]::Utc)); $Seen['shellstate'] = 'failed'; . $forget }
    foreach ($e in $new.Events) {
        $what = Get-TdShellWhat $e.Name; if (-not $what) { continue }; $v = Get-TdShellValue $e.Value; $part = if ($v.Part) { $script:ScreenParts[$v.Part] }
        if ($Seen['why:fail'] -and ($what -eq 'started' -or ($what -eq 'part' -and $Seen['why:fail'] -like '* screen'))) { . $red }          # the next try began already
        $state = [string]$Seen['shellstate']; $over = $state -in 'done', 'failed', 'resealed'
        if ($what -eq 'started' -or ($what -eq 'part' -and $state -eq 'failed')) {
            if ($state -ne 'started') {
                # A new try, maybe after a red screen. Its parts are said again. The registry can still hold the end of the last try: see Update-TdSetupLog.
                . $forget; $script:ScreenSince = @{}
                foreach ($p in $script:ScreenParts.Keys) { $k = "screen:$p.Status"; if ($Seen[$k]) { $Seen["old$k"] = $Seen[$k]; $Seen.Remove($k) }; $Seen.Remove("screenstart:$p") }
                $Seen['shellstate'] = 'started'; & $add "win:pre:started:$($e.RecordId)" 'Pre-provisioning started.'
            }
            if ($what -eq 'started') { continue }
        }
        if ($what -like 'part*') {
            # The end has the same key as the one from the registry, so it is said once.
            if ($part -and $what -eq 'part') { & $add "screenstart:$($v.Part)" "Setup screen, ${part}: started." }
            elseif ($part) { $Seen.Remove("oldscreen:$($v.Part).Status"); & $add "screen:$($v.Part).Status" "Setup screen, ${part}: $(if ($what -eq 'partdone') { 'finished' } else { 'FAILED' })." }
            # The setup screen of a normal Autopilot uses the same log, so a part that failed only counts while pre-provisioning is going on.
            if ($what -eq 'partfailed' -and $state -eq 'started' -and -not $Seen['why:part']) { $Seen['why:part'] = $part; if (-not $Seen['why:fail']) { . $fail 'part' } }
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
    . $try { if (@(Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\CloudDomainJoin\JoinInfo' -ErrorAction SilentlyContinue).Count) { $facts['join'] = 'The computer is joined to Microsoft Entra ID.' } }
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

function Get-TdOffWords {
    <# How long the computer was off before it last started, or nothing: too short to matter, or it stopped without shutting down. #>
    try {
        $two = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-General'; Id = 12, 13 } -MaxEvents 2 -ErrorAction Stop | Sort-Object TimeCreated -Descending)
        if ($two.Count -ne 2 -or $two[0].Id -ne 12 -or $two[1].Id -ne 13) { return '' }          # 12 is a start, 13 a shutdown
        $m = ($two[0].TimeCreated - $two[1].TimeCreated).TotalMinutes; if ($m -lt 3 -or $m -gt 525600) { return '' }
        $long = if ($m -lt 90) { "$([int]$m) minutes" } elseif ($m -lt 2880) { "$([int]($m / 60)) hours" } else { "$([int]($m / 1440)) days" }
        " It was off for about $long."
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
    <# Updates, restarts, sleep, sign-in trouble and Autopilot problems, from the Windows event logs. Only: the logs worth searching. #>
    param([DateTime]$Since, [string[]]$Only = $script:EventLogs)
    $facts = [ordered]@{}; $from = $Since.ToLocalTime()
    $ask = { param($Filter, $Most = 40) if ($Filter.LogName -notin $Only) { return }; $Filter.StartTime = $from; Get-WinEvent -FilterHashtable $Filter -MaxEvents $Most -ErrorAction SilentlyContinue }
    $all = @(
        & $ask @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WindowsUpdateClient'; Id = 19, 20, 21, 43 } 200          # a new computer gets dozens of drivers at once
        & $ask @{ LogName = 'System'; ProviderName = 'User32'; Id = 1074 }
        & $ask @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41, 42, 107 }
        & $ask @{ LogName = 'Application'; ProviderName = 'MsiInstaller'; Id = 1033, 1034 }
        & $ask @{ LogName = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin'; Id = 404 }
        & $ask @{ LogName = 'Microsoft-Windows-User Device Registration/Admin'; Id = 304, 305, 362 }
        & $ask @{ LogName = 'Microsoft-Windows-ModernDeployment-Diagnostics-Provider/Autopilot'; Id = 115, 165, 170, 172, 180, 185 }
    )
    foreach ($e in @($all | Where-Object { $_ } | Sort-Object TimeCreated)) {
        $one = if ($e.Properties.Count) { Limit-TdText $e.Properties[0].Value 90 } else { '' }
        $who = [IO.Path]::GetFileName(($one -split ' \(')[0])
        $setting = ''; $result = ''; $busy = ''
        if ($e.Id -eq 404) {
            # The parts of the event are the same in every language. The sentence around them is not.
            $whole = $e.Properties.Count -ge 6; $uri = if ($whole) { [string]$e.Properties[4].Value } elseif ($e.Message -match 'CSP URI: \((.+?)\)') { $Matches[1] }
            if ($uri) { $setting = Limit-TdText (Get-TdSafeSetting $uri) 160 }
            $result = if ($e.Message -match 'Result: \((.+?)\)') { Limit-TdText $Matches[1] 80 } elseif ($whole) { try { 'error 0x{0:X8}' -f [int]$e.Properties[5].Value } catch { try { 'error 0x{0:X8}' -f [uint32]$e.Properties[5].Value } catch { '' } } }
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
            304 { 'Joining Microsoft Entra ID FAILED.' } 305 { 'Signing in to Microsoft Entra ID for the computer FAILED.' } 362 { 'Windows Hello: setup is blocked for now.' }
            115 { 'Autopilot: no device management was found for this company.' } 165 { 'Autopilot: waiting for the internet.' } 170 { 'Autopilot: the profile was downloaded.' }
            172 { 'Autopilot: the profile could NOT be saved.' } 180 { 'Autopilot: a step of joining FAILED.' } 185 { 'Autopilot: could NOT get its settings.' }
        }
        if (-not $t -or $setting -match 'FakePolicy') { continue }          # Windows tests itself with a setting that never exists
        $key = if ($setting) { "setting:$setting" } elseif ($busy) { "win:waits:$($busy.ToLower())" } elseif ($e.LogName -like '*ModernDeployment*') { "win:autopilot:$($e.Id)" } else { "win:$($e.LogName):$($e.RecordId)" }      # Autopilot repeats itself, so each of its messages counts once
        if (-not $facts.Contains($key)) { $facts[$key] = $t; $script:FactTime[$key] = $e.TimeCreated.ToUniversalTime() }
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
        $logs = @(Get-TdEventLogNews "$($t.Ticks) $($run.runId)"); $more = @(if ($logs.Count) { Get-TdHelloFact $t $seen $logs; Get-TdWindowsFact $t $logs; Get-TdShellFact $t.AddHours(-3) $seen $logs })          # pre-provisioning can begin long before Touchdown is installed
        if ($part -eq 'all') {
            if ($script:Clock.Elapsed.TotalSeconds -ge $script:NextComputerLook) { $more += Get-TdComputerFact -Again:($script:NextComputerLook -ge 0); $script:NextComputerLook = $script:Clock.Elapsed.TotalSeconds + 60 }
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
    elseif (Test-Path -LiteralPath $file) { try { (Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties | ForEach-Object { if ($_.Name -notmatch '^(cmd|saidcmd):') { $said[$_.Name] = $_.Value } }; $first = $false } catch { $said = @{} } }      # an older Touchdown kept install commands with less hidden
    if ($first) { $Part = 'all' }
    if (-not $was) { $script:EventFrom = '' }          # read from the file, maybe because the last look broke off: search every event log again
    $said['nobody'] = if ($run.sid -eq $script:SetupSid -and -not $run.user) { 'yes' } else { '' }          # then a line about the person makes no sense
    $now = [DateTime]::UtcNow; $ime = @(Get-TdImeNews $Config $said $Folder)
    try { Save-TdProblem @($ime | ForEach-Object Text) } catch { Write-TdAudit $Paths 'problem-note' @{ reason = $_.Exception.Message } }
    # The clock can also be wrong early in setup, so a time in the future or from long ago is not trusted.
    # In Intune's files such a line gets the time of the next good one, so the order stays right.
    $next = @{}
    for ($i = $ime.Count - 1; $i -ge 0; $i--) { $x = $ime[$i]; if ($x.TimeUtc -gt $now -or ($now - $x.TimeUtc).TotalHours -gt 4) { $x.TimeUtc = $(if ($next[$x.Source]) { $next[$x.Source] } else { $now }) }; $next[$x.Source] = $x.TimeUtc }
    # Before anyone is at the desktop, look further back: setup was going on before Touchdown arrived.
    $script:FactTime = @{}; $script:FactExact = @{}
    $facts = if ($Part -ne 'ime') { & $Look $Config $run.sid ([DateTimeOffset]$run.firstSeenUtc).UtcDateTime.AddMinutes($(if ($run.sid -eq $script:SetupSid) { -60 } else { -5 })) $said $Part } else { @{} }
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
            if ($run.result) { continue }
            if ($idle -and $said['healthat']) { $gap = ($now - ([DateTimeOffset]$said['healthat']).UtcDateTime).TotalMinutes; if ($gap -ge 0 -and $gap -lt 5) { continue } }
            $said['healthat'] = $now.ToString('o')
        }
        if ($k -like 'screen:*.Status' -and -not $script:FactExact[$k] -and $said["old$k"] -eq $facts[$k]) { continue }          # from the try before this one
        # Windows' own event says this too, with the exact time. The registry is only the backup, so it waits 10 seconds for that event.
        if ($k -like 'screen:*.Status' -and -not $first -and -not $script:FactExact[$k] -and $said[$k] -ne $facts[$k] -and $script:EventWatch[$script:ShellLog] -and $facts[$k] -match '(finished|FAILED)\.$') {
            if (-not $script:ScreenSince[$k]) { $script:ScreenSince[$k] = $script:Clock.Elapsed.TotalSeconds }
            if ($script:Clock.Elapsed.TotalSeconds - $script:ScreenSince[$k] -lt 10) { continue }
        }
        if ($said[$k] -ne $facts[$k]) { $said[$k] = $facts[$k]; if (-not $first -or $k -notmatch '^(boot$|prog:)') { $news += [pscustomobject]@{ Text = $facts[$k]; Source = (Get-TdLogSource $(if ($k -like 'screen:*' -and $script:FactExact[$k]) { "screenstart:$k" } else { $k })); TimeUtc = $(if ($script:FactTime[$k]) { $script:FactTime[$k] } else { $now }); Exact = [bool]$script:FactExact[$k]; ItemId = $(if ($k -match '^win:pre:[a-z]+') { $Matches[0] } else { '' }) } } }
    }
    if ($run.sid -eq $script:SetupSid -and -not $said['all']) {
        $can = @($Config.items | Where-Object { Test-TdSetupItem $_ }); $ok = @($can | Where-Object { $run.checks.($_.id) -eq 'ok' })
        if ($can.Count -and $ok.Count -eq $can.Count) { $said['all'] = 'yes'; $news += [pscustomobject]@{ Text = "All $($can.Count) of $($can.Count) apps are installed. Device setup is done."; TimeUtc = $now } }
    }
    # Say so, once, when setup goes quiet for 15 minutes with apps still missing. Time that the computer was off or asleep does not count.
    if ($said['heard'] -and $said['looked'] -and ($now - ([DateTimeOffset]$said['looked']).UtcDateTime).TotalSeconds -gt $script:MaxLookGap) { $said['heard'] = $now.ToString('o') }
    $said['looked'] = $now.ToString('o')
    if (@($news | Where-Object { $_.Text -notmatch '^Health:' }).Count -or -not $said['heard']) { $said['heard'] = $now.ToString('o'); $said['quiet'] = ''; $script:LastNews = $script:Clock.Elapsed.TotalSeconds }
    elseif (-not $run.result -and -not $said['quiet'] -and ($now - ([DateTimeOffset]$said['heard']).UtcDateTime).TotalMinutes -ge 15) {
        $wait = @($Config.items | Where-Object { $_.required -and $run.checks.($_.id) -ne 'ok' } | ForEach-Object name)
        $text = if ($run.sid -eq $script:SetupSid -and $said['all'] -and -not $run.user) { 'Device setup is done. Nobody has signed in yet.' } elseif ($wait.Count) { "Nothing has moved for 15 minutes. Still waiting for: $($wait -join ', ')." }
        if ($text) { $said['quiet'] = 'yes'; $news += [pscustomobject]@{ Text = $text; TimeUtc = $now } }
    }
    # Written first: if sending breaks halfway, nothing is said twice. Without news it can wait a while: after a restart the same lines are read again, and still are no news.
    $tick = $script:Clock.Elapsed.TotalSeconds
    if ($news.Count -or $first -or -not $was -or $tick -ge $was.Next) { [IO.File]::WriteAllText($file, ($said | ConvertTo-Json -Compress)); $was = @{ Stamp = (& $stamp); Next = $tick + 30 } }
    $script:Said = @{ Stamp = $was.Stamp; Next = $was.Next; Data = $said }
    foreach ($x in $news) { if ($x.TimeUtc -gt $now -or (($now - $x.TimeUtc).TotalHours -gt 4 -and -not (Get-TdProp $x 'Exact'))) { $x.TimeUtc = $now } }
    $n = 0; foreach ($x in @($news | ForEach-Object { $_ | Add-Member -NotePropertyName Order -NotePropertyValue ($n++) -PassThru } | Sort-Object TimeUtc, Order)) {
        $t = $x.TimeUtc; $item = [string](Get-TdProp $x 'ItemId' ''); if (Get-TdProp $x 'Exact') { $script:SendNow = $true }          # what Windows wrote about the setup screens. Reseal switches the computer off within a second or two
        Add-TdEvent $Paths $Config ([pscustomobject]@{ runId = $run.runId; sid = $run.sid; startedUtc = $run.startedUtc; type = 'info'; timeUtc = (Format-TdTime $t); itemId = $item; status = ''; detail = (Join-TdSource (Hide-TdSecret $x.Text) (Get-TdProp $x 'Source')) })
    }
}
