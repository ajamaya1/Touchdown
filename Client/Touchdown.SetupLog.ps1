<#
  Touchdown.SetupLog.ps1
  The detailed log. Turns what Windows and Intune write down during setup into plain sentences.
  Only reads. Script output is never sent, because it can hold secrets.
  Where it looks: Intune's own logs (IntuneManagementExtension.log, AppWorkload.log), the setup screen's
  status in the registry, and the Windows event logs (Hello, updates, restarts, Autopilot).
  Left out on purpose because they are private: location, internet address, Wi-Fi name, and names of local accounts.
  Windows PowerShell 5.1. Keep this file plain ASCII.
#>

$script:MaxLogRead   = 8MB
$script:GuidPattern  = '[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}'
$script:DesktopNews  = @()
$script:FactTime     = @{}      # when something really happened, for the facts that know
$script:NextComputerLook = [DateTime]::MinValue
$script:Pace         = @{}      # how far each download was, to work out its speed
$script:HealthSlot   = ''
$script:HealthLast   = $null
$script:Running      = @{}      # programs Intune started that are still going
$script:ImeLogFolder = 'C:\ProgramData\Microsoft\IntuneManagementExtension\Logs'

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

function ConvertFrom-TdImeText {
    <# Splits Intune's log format into messages with a time.
       The log does not say which time zone it uses, and Windows can change zones during setup. WrittenUtc, when the file was
       last written, is the true time of the last message, so the difference between the two is the time zone. #>
    param([string]$Text, [DateTime]$WrittenUtc = [DateTime]::MinValue)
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
    <# An install command without passwords, keys and tokens. #>
    param([string]$Text)
    $t = [regex]::Replace($Text, '(?i)([\w-]*(?:passw|pwd|secret|token|key|credential|passphrase|sas|sig|auth)[\w-]*["'']?\s*[=:]\s*|[-/][\w-]*(?:passw|pwd|secret|token|key|credential|passphrase|sas|auth)[\w-]*\s+)("[^"]*"|''[^'']*''|[^\s"''&;]+)', '$1***')
    $t = [regex]::Replace($t, '(?i)(://)[^/\s:@]+:[^/\s@]+@', '$1***@')
    [regex]::Replace($t, '(?<![\\\w+/=-])[\w+/=-]{40,}(?![\\\w.])', '***')          # long random text is probably a key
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
        if ($c.Success) { $Seen["cmd:$x"] = Hide-TdSecret (& $plain $c.Groups[1].Value) }
    }
}

function ConvertFrom-TdImeMessage {
    <# One Intune log message in, usually at most one key and sentence out. The start of an install can give three. #>
    param([string]$Message, $Config, [hashtable]$Seen, [DateTime]$TimeUtc = [DateTime]::MinValue)
    if ($Message -notmatch 'Get policies = |Win32App|WinGet|StatusService|Agent version|Decryption|^\[HS\]|Policies\\Scripts|AAD token|DO TEL|^Powershell execution is done') { return }
    $g = $script:GuidPattern
    if ($Message -match 'Get policies = ') { Read-TdPolicyList $Message $Seen; return }
    if ($Message -match "EspManager\].*?App ($g) has been registered.*?App name: (.+?)\s*$" -or $Message -match "for app \(id = ($g), name = (.*?)\)") { $Seen["name:$($Matches[1].ToLower())"] = Limit-TdText $Matches[2] 80 }
    $say = { param($Id, $Words, $Key = 'app') $x = $Id.ToLower(); $Seen["log:$x"] = 'yes'; [pscustomobject]@{ Key = "${Key}:$x"; Text = "$(Get-TdIntuneName $Config $Seen $x) $Words" } }
    $current = [string]$Seen['current']
    $start = {
        param($Id)
        & $say $Id 'is installing.'
        $x = $Id.ToLower(); $cmd = [string]$Seen["cmd:$x"]; if (-not $cmd) { return }
        & $say $Id "install command: $(Limit-TdText $cmd 170)" 'saidcmd'
        if ($cmd -match '(?i)\s[/-]+(?:l[a-z*!+]*|log)(?:\s+|=|:)?("[^"]+"|[^\s"]*[\\%][^\s"]*)') { & $say $Id "writes its own log here: $($Matches[1].Trim('"'))" 'ownlog' }
    }

    if ($Message -match '^Agent version is: ([\d.]+)') { return [pscustomobject]@{ Key = 'ime'; Text = "Intune's helper is running, version $($Matches[1])." } }
    if ($Message -match "Policies\\Scripts\\.*_($g)\.ps1 is generated") { $x = $Matches[1].ToLower(); $Seen['script'] = $x; return [pscustomobject]@{ Key = "run:$x"; Text = "Script '$(Get-TdIntuneName $Config $Seen $x 'Script')' started." } }
    if ($Message -match '^Powershell execution is done, exitCode = (-?\d+)' -and $Seen['script']) { $x = [string]$Seen['script']; return [pscustomobject]@{ Key = "code:$x"; Text = "Script '$(Get-TdIntuneName $Config $Seen $x 'Script')' ended with code $($Matches[1])." } }
    if ($Message -match "^\[HS\] the (pre|post)?.*detection script (?:compliance )?result for ($g) is (True|False)") {
        $x = $Matches[2].ToLower(); $good = $Matches[3] -eq 'True'; $after = $Matches[1] -eq 'post'
        return [pscustomobject]@{ Key = "health:$x"; Text = "Health script '$(Get-TdIntuneName $Config $Seen $x 'Script')': $(if ($good) { if ($after) { 'fixed the problem' } else { 'all good' } } else { if ($after) { 'the problem is still there' } else { 'found a problem' } })." }
    }
    if ($Message -match '^Failed to get AAD token') { return [pscustomobject]@{ Key = 'token'; Text = 'Intune could not sign in as the person yet. It keeps trying.' } }
    if ($Message -match 'Completed user session \d+') { return [pscustomobject]@{ Key = 'usersession'; Text = 'Intune finished checking the apps for this person.' } }
    if ($Message -match 'Execute retry (\d+)\s*$' -and [int]$Matches[1] -gt 0 -and $current) { return & $say $current "is being tried again (try $([int]$Matches[1] + 1))." }
    if ($Message -match '^\[DO TEL\] = (\{.*\})') {
        try { $j = $Matches[1] | ConvertFrom-Json } catch { return }
        $size = [double](Get-TdProp $j 'FileSize' 0); $peer = [double](Get-TdProp $j 'BytesFromPeers' 0); $key = [string](Get-TdProp $j 'FileId' ''); if ($size -le 0) { return }
        $x = if ($key -match "($g)") { Get-TdIntuneName $Config $Seen $Matches[1] } else { 'A download' }
        return [pscustomobject]@{ Key = "dl:$key"; Text = ('{0} download: {1:N1} MB, {2:N0}% from nearby computers.' -f $x, ($size / 1MB), [Math]::Min(100, $peer / $size * 100)) }
    }
    if ($Message -match "Detection state for app with id: ($g).*?DetectedIdentityVersion`"+:\{.*?NewValue`"+:`"+([^`"]+)`"") { return & $say $Matches[1] "version $($Matches[2]) is on the computer." 'version' }
    if ($Message -match 'EspPhase: (\w+)') {
        $p = switch ($Matches[1]) { 'DeviceSetup' { 'Intune is installing the apps for the computer.' } 'AccountSetup' { 'Intune is installing the apps for the person.' } 'NotInEsp' { 'Intune says the setup screens are finished.' } }
        if ($p) { return [pscustomobject]@{ Key = 'phase'; Text = $p } }
        return
    }
    if ($Message -match "Downloading app \(id = ($g).*?bytes (\d+)/(\d+)") {
        $id = $Matches[1]; $have = [double]$Matches[2]; $all = [double]$Matches[3]; if ($all -le 0) { return }
        $step = [Math]::Floor($have / $all * 10) * 10; $x = $id.ToLower()
        if ("$($Seen["step:$x"])" -eq "$step") { return }          # every 10%, once
        $Seen["step:$x"] = "$step"; $was = $script:Pace[$x]; $speed = ''
        if ($was -and $have -gt $was.Bytes) { $took = ($TimeUtc - $was.Time).TotalSeconds; if ($took -ge 2) { $speed = ' at {0:N1} MB/s' -f (($have - $was.Bytes) / 1MB / $took) } }
        $script:Pace[$x] = @{ Bytes = $have; Time = $TimeUtc }
        return & $say $id $(if ($step -ge 100) { 'has downloaded ({0:N1} MB).' -f ($all / 1MB) } else { 'is downloading: {0}% of {1:N1} MB{2}.' -f $step, ($all / 1MB), $speed })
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
    $all = foreach ($f in 'IntuneManagementExtension.log', 'AppWorkload.log', 'HealthScripts.log') { try { $p = Join-Path $Folder $f; ConvertFrom-TdImeText (Read-TdNewText $p $Seen) ([IO.File]::GetLastWriteTimeUtc($p)) | Add-Member -NotePropertyName File -NotePropertyValue $p -PassThru } catch { } }
    $n = 0
    foreach ($m in @($all | ForEach-Object { $_ | Add-Member -NotePropertyName Order -NotePropertyValue ($n++) -PassThru } | Sort-Object TimeUtc, Order)) {
        foreach ($x in @(ConvertFrom-TdImeMessage $m.Message $Config $Seen $m.TimeUtc)) {
            if (-not $x -or $Seen[$x.Key] -eq $x.Text) { continue }
            $Seen[$x.Key] = $x.Text; [pscustomobject]@{ Text = $x.Text; TimeUtc = $m.TimeUtc; Source = $m.File }
        }
    }
}

# ---------------------------------------------------------------- the registry and the event logs
function Get-TdSetupFact {
    <# What Windows and Intune say about this setup right now, as key = sentence. Anything missing is left out. #>
    param($Config, [string]$Sid, [DateTime]$Since, [hashtable]$Seen = @{},
          [string]$Esp = 'HKLM:\SOFTWARE\Microsoft\Windows\Autopilot\EnrollmentStatusTracking\ESPTrackingInfo\Diagnostics\Sidecar',
          [string]$Ime = 'HKLM:\SOFTWARE\Microsoft\IntuneManagementExtension', [string]$Screen = 'HKLM:\SOFTWARE\Microsoft\Provisioning\AutopilotSettings',
          [string]$UserHive = "Registry::HKEY_USERS\$Sid", [switch]$NoEvents)
    $facts = [ordered]@{}; $id = $script:GuidPattern

    # The setup screen itself, step by step.
    $k = Get-Item -LiteralPath $Screen -ErrorAction SilentlyContinue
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
    foreach ($k in @(Get-Item -LiteralPath $Esp -ErrorAction SilentlyContinue) + @(Get-ChildItem -LiteralPath $Esp -ErrorAction SilentlyContinue | Sort-Object PSChildName)) {
        if (-not $k -or $k.Name -match 'LastLoggedState') { continue }
        foreach ($p in $k.Property) {
            if ($p -notmatch "Win32App_($id)") { continue }
            $g = $Matches[1].ToLower()
            switch ([string]$k.GetValue($p)) { '1' { $app[$g] = 'is in line to install' } '2' { $app[$g] = 'is downloading or installing' } '3' { $app[$g] = 'finished installing' } '4' { $app[$g] = 'FAILED to install' } }
        }
    }
    foreach ($k in @(Get-Item -Path "$Ime\Win32Apps\*\*\EnforcementStateMessage" -ErrorAction SilentlyContinue)) {
        if (-not $k -or $k.Name -notmatch "\\($id)_\d+\\EnforcementStateMessage$") { continue }
        $g = $Matches[1].ToLower()
        try { $m = [string]$k.GetValue('EnforcementStateMessage') | ConvertFrom-Json } catch { continue }
        $state = [int](Get-TdProp $m 'EnforcementState' 0); $code = Get-TdProp $m 'ErrorCode' 0
        if ($state -ge 5000) { $app[$g] = "FAILED to install (state $state, error $code)" } elseif ($state -ge 3000) { $app[$g] = "was skipped (state $state)" }
        elseif ($state -ge 2000) { $app[$g] = 'is downloading or installing' } elseif ($state -ge 1000) { $app[$g] = 'finished installing' }
    }
    foreach ($g in $app.Keys) { if (-not $Seen["log:$g"]) { $facts["app:$g"] = "$(Get-TdIntuneName $Config $Seen $g) $($app[$g])." } }

    # Intune's setup scripts: only whether they worked, never what they printed.
    foreach ($k in @(Get-Item -Path "$Ime\Policies\*\*" -ErrorAction SilentlyContinue)) {
        if ($k.PSChildName -notmatch "^$id$") { continue }
        $r = [string]$k.GetValue('Result'); if (-not $r) { continue }
        $key = "script:$($k.PSChildName.ToLower())"; $facts[$key] = "Script '$(Get-TdIntuneName $Config $Seen $k.PSChildName 'Script')' finished: $r."
        $t = [DateTime]::MinValue
        if ([DateTime]::TryParse([string]$k.GetValue('LastUpdatedTimeUtc'), [Globalization.CultureInfo]::InvariantCulture, 'AssumeUniversal, AdjustToUniversal', [ref]$t)) { $script:FactTime[$key] = $t }
    }

    # What the setup scripts did for this person.
    $d = Get-ItemProperty -LiteralPath "$UserHive\Software\AutopilotDND" -ErrorAction SilentlyContinue
    switch (Get-TdProp $d 'Status') {
        'Started'    { $facts['dnd'] = "Turning off Do Not Disturb$(if (Get-TdProp $d 'Step') { ": $(Get-TdProp $d 'Step')" })." }
        'ProfileOff' { $facts['dnd'] = "Do Not Disturb is off$(if (Get-TdProp $d 'When') { ", $(Get-TdProp $d 'When')" }).$(if (Get-TdProp $d 'Before') { " Before: $(Get-TdProp $d 'Before')." })$(if ((Get-TdProp $d 'ShellState') -match 'QUIET_TIME') { ' Windows is still in its first-sign-in quiet time, so some notifications may be held back.' })" }
        'Failed'     { $facts['dnd'] = "Do Not Disturb could NOT be turned off: $(Get-TdProp $d 'LastError')" }
    }

    # Windows Hello and restarts.
    if (-not $NoEvents) {
        $say = @{ 358 = 'Windows Hello: Windows will ask for a PIN.'; 300 = 'Windows Hello: set up and registered.'; 301 = 'Windows Hello: registration FAILED.'; 3055 = 'Windows Hello: started setting up.'; 8055 = 'Windows Hello: the PIN is ready on this computer.'; 7055 = 'Windows Hello: setup FAILED.'; 5812 = 'Windows Hello: PIN changed.'; 62404 = 'Windows Hello: the PIN screen opened.' }
        $logs = @(@('Microsoft-Windows-User Device Registration/Admin', @(300, 301, 358)), @('Microsoft-Windows-HelloForBusiness/Operational', @(3055, 7055, 8055, 5812)), @('Microsoft-Windows-Shell-Core/Operational', @(62404)))
        $found = foreach ($q in $logs) { Get-WinEvent -FilterHashtable @{ LogName = $q[0]; Id = $q[1]; StartTime = $Since.ToLocalTime() } -MaxEvents 30 -ErrorAction SilentlyContinue }
        foreach ($e in @($found | Sort-Object TimeCreated)) {
            if ($e.Id -eq 62404 -and $e.Message -notmatch 'AADHello|NGC') { continue }      # other setup pages use the same number
            $facts["hello:$($e.Id):$($e.RecordId)"] = $say[[int]$e.Id]; $script:FactTime["hello:$($e.Id):$($e.RecordId)"] = $e.TimeCreated.ToUniversalTime()
        }
        try { $facts['boot'] = "The computer restarted at $((Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToString('HH:mm')) (computer time)." } catch { }
    }
    $facts
}

# ---------------------------------------------------------------- the computer itself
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
        $facts['hardware'] = 'Computer: {0} {1}, {2:N0} GB memory, {3}.' -f $c.Manufacturer, $c.Model, ($c.TotalPhysicalMemory / 1GB), ($p.ProcessorNameString -replace '\s+', ' ').Trim()
    } }
    if ($admin -and -not $Again) { . $try { $t = Get-CimInstance -Namespace root\cimv2\Security\MicrosoftTpm -ClassName Win32_Tpm -ErrorAction Stop; if ($t) { $facts['tpm'] = "Security chip (TPM): version $(($t.SpecVersion -split ',')[0]), $(if ($t.IsEnabled_InitialValue -and $t.IsActivated_InitialValue) { 'on' } else { 'NOT ready' })." } else { $facts['tpm'] = 'Security chip (TPM): NOT found.' } } }
    . $try { $s = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State' -ErrorAction Stop; $facts['secureboot'] = "Secure Boot is $(if ($s.UEFISecureBootEnabled) { 'on' } else { 'OFF' })." }
    if ($admin) { . $try {
        $d = Get-CimInstance -Namespace root\cimv2\Security\MicrosoftVolumeEncryption -ClassName Win32_EncryptableVolume -Filter "DriveLetter='$env:SystemDrive'" -ErrorAction Stop
        $facts['bitlocker'] = switch ([int]$d.ConversionStatus) { 1 { "Disk encryption (BitLocker): done$(if ($d.ProtectionStatus -eq 1) { ', protection is on' } else { ', protection is not on yet' })." } 2 { 'Disk encryption (BitLocker): encrypting now.' } 0 { 'Disk encryption (BitLocker): not encrypted yet.' } default { 'Disk encryption (BitLocker): paused.' } }
    } }
    . $try { $a = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Provisioning\Diagnostics\Autopilot' -ErrorAction Stop; $n = Get-TdProp $a 'DeploymentProfileName'; if ($n) { $facts['profile'] = "Autopilot profile: $n." } }
    . $try { if (@(Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\CloudDomainJoin\JoinInfo' -ErrorAction SilentlyContinue).Count) { $facts['join'] = 'The computer is joined to Microsoft Entra.' } }
    . $try { $facts['timezone'] = "Time zone: $((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\TimeZoneInformation').TimeZoneKeyName)." }
    . $try {
        $up = @([Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object { $_.OperationalStatus -eq 'Up' -and $_.NetworkInterfaceType -in 'Ethernet', 'Wireless80211' -and $_.GetIPProperties().GatewayAddresses.Count })
        $how = @($up | ForEach-Object { if ($_.NetworkInterfaceType -eq 'Wireless80211') { 'Wi-Fi' } else { 'cable' } } | Sort-Object -Unique)
        $facts['network'] = if ($how.Count) { "Network: connected by $($how -join ' and ')." } else { 'Network: NOT connected.' }
    }
    . $try { $x = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings\Connections' -ErrorAction Stop; $b = Get-TdProp $x 'WinHttpSettings'; $facts['proxy'] = "Proxy for Windows services: $(if ($b -and $b.Length -gt 8 -and ($b[8] -band 2)) { 'set' } else { 'none' })." }
    . $try { $s = Get-Service IntuneManagementExtension -ErrorAction Stop; $facts['imeservice'] = "Intune's helper service: $("$($s.Status)".ToLower())." }
    . $try { $o = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration' -ErrorAction Stop; $n = Get-TdProp $o 'VersionToReport'; if ($n) { $facts['office'] = "Microsoft 365 apps are on the computer, version $n." } }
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
    $slot = "$($NowUtc.ToString('yyyyMMddHHmm'))$([Math]::Floor($NowUtc.Second / 30))"; if ($slot -eq $script:HealthSlot) { return }
    $script:HealthSlot = $slot; $facts = [ordered]@{}
    try {
        $now = @{ Time = [DateTime]::UtcNow; Down = [long]0; Up = [long]0; Cpu = @{} }
        foreach ($n in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            if ($n.OperationalStatus -ne 'Up' -or $n.NetworkInterfaceType -notin 'Ethernet', 'Wireless80211' -or -not $n.GetIPProperties().GatewayAddresses.Count) { continue }
            $s = $n.GetIPStatistics(); $now.Down += $s.BytesReceived; $now.Up += $s.BytesSent
        }
        foreach ($p in [Diagnostics.Process]::GetProcesses()) { try { if ($p.Id -gt 4) { $now.Cpu["$($p.Id) $($p.ProcessName)"] = $p.TotalProcessorTime.TotalSeconds } } catch { } finally { $p.Dispose() } }
        $more = ''; $was = $script:HealthLast; $script:HealthLast = $now
        if ($was) {
            $sec = [Math]::Max(1, ($now.Time - $was.Time).TotalSeconds)
            if ($now.Down -ge $was.Down -and $now.Up -ge $was.Up) { $more += ', network {0:N1} Mbps down and {1:N1} Mbps up' -f (($now.Down - $was.Down) * 8 / 1e6 / $sec), (($now.Up - $was.Up) * 8 / 1e6 / $sec) }
            $top = $now.Cpu.Keys | ForEach-Object { [pscustomobject]@{ Name = ($_ -split ' ', 2)[1]; Used = ($now.Cpu[$_] - [double]$was.Cpu[$_]) / $sec / [Environment]::ProcessorCount * 100 } } | Sort-Object Used -Descending | Select-Object -First 1
            if ($top -and $top.Used -ge 5) { $more += ', busiest program {0} ({1:N0}%)' -f $top.Name, [Math]::Min(100, $top.Used) }
        }
        $o = Get-CimInstance Win32_OperatingSystem; $cpu = [int](Get-CimInstance Win32_Processor | Measure-Object LoadPercentage -Average).Average
        $facts["health:$slot"] = 'Health: processor {0}%, memory {1:N0}% used, {2:N0} GB disk free{3}.' -f $cpu, (100 - $o.FreePhysicalMemory / $o.TotalVisibleMemorySize * 100), ((New-Object IO.DriveInfo $env:SystemDrive).AvailableFreeSpace / 1GB), $more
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

function Get-TdWindowsFact {
    <# Updates, restarts, sleep, sign-in trouble and Autopilot problems, from the Windows event logs. #>
    param([DateTime]$Since)
    $facts = [ordered]@{}; $from = $Since.ToLocalTime()
    $ask = { param($Filter) $Filter.StartTime = $from; Get-WinEvent -FilterHashtable $Filter -MaxEvents 40 -ErrorAction SilentlyContinue }
    $all = @(
        & $ask @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WindowsUpdateClient'; Id = 19, 20, 21, 43 }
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
        $setting = if ($e.Id -eq 404 -and $e.Message -match 'CSP URI: \((.+?)\)') { Limit-TdText $Matches[1] 160 }
        $code = if ($e.Id -in 1033, 1034 -and $e.Properties.Count -gt 3) { $e.Properties[3].Value }
        $t = switch ([int]$e.Id) {
            1033 { "Windows Installer finished: $one $(Limit-TdText $e.Properties[1].Value 30), code $code." } 1034 { "Windows Installer removed: $one, code $code." }
            404 { if ($setting) { "A setting was not accepted by Windows: $setting$(if ($e.Message -match 'Result: \((.+?)\)') { " ($(Limit-TdText $Matches[1] 80))" })." } }
            43  { "Windows update started: $one." } 19 { "Windows update installed: $one." }
            20  { "Windows update FAILED: $(if ($e.Properties.Count -gt 1) { Limit-TdText $e.Properties[1].Value 80 }) ($one)." }
            21  { 'Windows updates need a restart.' }
            1074 { "A restart or shutdown was asked for by $who." }
            41  { 'The computer stopped without shutting down properly.' } 42 { 'The computer went to sleep.' } 107 { 'The computer woke up.' }
            304 { 'Joining Microsoft Entra FAILED.' } 305 { 'Signing in to Microsoft Entra for the computer FAILED.' } 362 { 'Windows Hello: setup is blocked for now.' }
            115 { 'Autopilot: no device management was found for this company.' } 165 { 'Autopilot: waiting for the internet.' } 170 { 'Autopilot: the profile was downloaded.' }
            172 { 'Autopilot: the profile could NOT be saved.' } 180 { 'Autopilot: a step of joining FAILED.' } 185 { 'Autopilot: could NOT get its settings.' }
        }
        if (-not $t -or $setting -match 'FakePolicy') { continue }          # Windows tests itself with a setting that never exists
        $key = if ($setting) { "setting:$setting" } elseif ($e.LogName -like '*ModernDeployment*') { "win:autopilot:$($e.Id)" } else { "win:$($e.LogName):$($e.RecordId)" }      # Autopilot repeats itself, so each of its messages counts once
        if (-not $facts.Contains($key)) { $facts[$key] = $t; $script:FactTime[$key] = $e.TimeCreated.ToUniversalTime() }
    }
    $facts
}

# ---------------------------------------------------------------- send what is new
function Update-TdSetupLog {
    <# Sends whatever is new since last time. What was already said is kept in a file, so a restart does not repeat it. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$Config, [string]$Folder = $script:ImeLogFolder, [scriptblock]$Look = {
        param($c, $s, $t, $seen)
        $x = Get-TdSetupFact $c $s $t $seen; $more = @(Get-TdWindowsFact $t)
        if ([DateTime]::UtcNow -ge $script:NextComputerLook) { $more += Get-TdComputerFact -Again:($script:NextComputerLook -ne [DateTime]::MinValue); $script:NextComputerLook = [DateTime]::UtcNow.AddMinutes(1) }
        $more += Get-TdHealthFact; $more += Get-TdInstallerFact; $more += Get-TdProgramFact
        foreach ($m in $more) { if ($m) { foreach ($k in $m.Keys) { $x[$k] = $m[$k] } } }
        $x
    })
    $run = Read-TdRun $Paths | Where-Object { $_.result -ne 'failed' -and -not (Test-TdRunClosed $Config $_) } | Sort-Object firstSeenUtc | Select-Object -Last 1
    if (-not $run) { return }
    $file = Join-Path (Split-Path $Paths.Runs) 'said.json'; $said = @{}; $first = $true
    if (Test-Path -LiteralPath $file) { try { (Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $said[$_.Name] = $_.Value }; $first = $false } catch { $said = @{} } }
    $now = [DateTime]::UtcNow; $news = @($script:DesktopNews | Select-Object -Unique | ForEach-Object { [pscustomobject]@{ Text = $_; TimeUtc = $now } }); $script:DesktopNews = @()
    $news += @(Get-TdImeNews $Config $said $Folder)
    # Before anyone is at the desktop, look further back: setup was going on before Touchdown arrived.
    $script:FactTime = @{}
    $facts = & $Look $Config $run.sid ([DateTimeOffset]$run.firstSeenUtc).UtcDateTime.AddMinutes($(if ($run.sid -eq $script:SetupSid) { -60 } else { -5 })) $said
    foreach ($k in $facts.Keys) { if ($said[$k] -ne $facts[$k]) { $said[$k] = $facts[$k]; if (-not $first -or $k -notmatch '^(boot$|prog:)') { $news += [pscustomobject]@{ Text = $facts[$k]; Source = (Get-TdLogSource $k); TimeUtc = $(if ($script:FactTime[$k]) { $script:FactTime[$k] } else { $now }) } } } }
    if ($run.sid -eq $script:SetupSid -and -not $said['all']) {
        $can = @($Config.items | Where-Object { Test-TdSetupItem $_ }); $ok = @($can | Where-Object { $run.checks.($_.id) -eq 'ok' })
        if ($can.Count -and $ok.Count -eq $can.Count) { $said['all'] = 'yes'; $news += [pscustomobject]@{ Text = "All $($can.Count) of $($can.Count) apps are installed. Device setup is done."; TimeUtc = $now } }
    }
    # Say so, once, when setup goes quiet for 15 minutes with apps still missing.
    if (@($news | Where-Object { $_.Text -notmatch '^Health:' }).Count -or -not $said['heard']) { $said['heard'] = $now.ToString('o'); $said['quiet'] = '' }
    elseif (-not $run.result -and -not $said['quiet'] -and ($now - ([DateTimeOffset]$said['heard']).UtcDateTime).TotalMinutes -ge 15) {
        $wait = @($Config.items | Where-Object { $_.required -and $run.checks.($_.id) -ne 'ok' } | ForEach-Object name)
        if ($wait.Count) { $said['quiet'] = 'yes'; $news += [pscustomobject]@{ Text = "Nothing has moved for 15 minutes. Still waiting for: $($wait -join ', ')."; TimeUtc = $now } }
    }
    # Written first: if sending breaks halfway, nothing is said twice.
    [IO.File]::WriteAllText($file, ($said | ConvertTo-Json -Compress))
    # The clock can also be wrong early in setup, so a time in the future or from long ago is not trusted.
    foreach ($x in $news) { if ($x.TimeUtc -gt $now -or ($now - $x.TimeUtc).TotalHours -gt 4) { $x.TimeUtc = $now } }
    $n = 0; foreach ($x in @($news | ForEach-Object { $_ | Add-Member -NotePropertyName Order -NotePropertyValue ($n++) -PassThru } | Sort-Object TimeUtc, Order)) {
        $t = $x.TimeUtc
        Add-TdEvent $Paths $Config ([pscustomobject]@{ runId = $run.runId; sid = $run.sid; startedUtc = $run.startedUtc; type = 'info'; timeUtc = $t.ToString('yyyy-MM-ddTHH:mm:ssZ'); itemId = ''; status = ''; detail = (Join-TdSource $x.Text (Get-TdProp $x 'Source')) })
    }
}
