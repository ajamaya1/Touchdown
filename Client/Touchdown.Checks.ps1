<#
  Touchdown.Checks.ps1
  Works out which checklist items are done. Runs as the signed-in user.
  Windows PowerShell 5.1. Keep this file plain ASCII.
#>

function Read-TdConfig {
    param([Parameter(Mandatory)][string]$Path)
    $c = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $c.items -or -not $c.timing) { throw "$Path is not a Touchdown checklist." }
    $c
}

function Get-TdProp {
    param($Object, [string]$Name, $Default = $null)
    if ($null -ne $Object -and $Object.PSObject.Properties[$Name] -and $null -ne $Object.$Name) { $Object.$Name } else { $Default }
}

function ConvertTo-TdVersion {
    param([string]$Text)
    $v = $null
    if ($Text -match '\d+(\.\d+){1,3}' -and [version]::TryParse($Matches[0], [ref]$v)) { $v } else { $null }
}

function Test-TdVersion {
    param([string]$Found, [string]$Minimum)
    if (-not $Minimum) { return $true }
    $f = ConvertTo-TdVersion $Found
    [bool]($f -and $f -ge (ConvertTo-TdVersion $Minimum))
}

function Test-TdSessionProcess {
    # Only counts programs in this person's own session, not someone else's.
    param([string]$Name)
    $mine = [Diagnostics.Process]::GetCurrentProcess().SessionId
    [bool](Get-Process -Name $Name -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $mine })
}

function New-TdResult { param([bool]$Ok, [string]$Detail = '') [pscustomobject]@{ Ok = $Ok; Detail = $Detail } }

function Test-TdOneDrive {
    param([string]$AccountKey = 'HKCU:\Software\Microsoft\OneDrive\Accounts\Business1', [string]$ProcessName = 'OneDrive')
    if (-not (Test-TdSessionProcess $ProcessName)) { return New-TdResult $false 'OneDrive is not running.' }
    $a = Get-ItemProperty -LiteralPath $AccountKey -ErrorAction SilentlyContinue
    if (-not (Get-TdProp $a 'UserEmail')) { return New-TdResult $false 'OneDrive is running but nobody is signed in.' }
    New-TdResult $true
}

function Test-TdInstalledApp {
    param([string]$Name, [string]$MinVersion)
    $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    $hits = @(Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { (Get-TdProp $_ 'DisplayName' '') -like $Name })
    if (-not $hits.Count) { return New-TdResult $false 'Not installed yet.' }
    foreach ($h in $hits) { if (Test-TdVersion (Get-TdProp $h 'DisplayVersion' '') $MinVersion) { return New-TdResult $true } }
    New-TdResult $false "An older version is installed. Waiting for $MinVersion."
}

function Test-TdMsi {
    # The product code Intune shows for an MSI, like {1234ABCD-...}.
    param([string]$Code, [string]$MinVersion)
    $found = foreach ($r in 'HKLM:\SOFTWARE', 'HKLM:\SOFTWARE\WOW6432Node', 'HKCU:\SOFTWARE') {
        Get-ItemProperty -LiteralPath "$r\Microsoft\Windows\CurrentVersion\Uninstall\$Code" -ErrorAction SilentlyContinue
    }
    if (-not $found) { return New-TdResult $false 'Not installed yet.' }
    foreach ($f in @($found)) { if (Test-TdVersion (Get-TdProp $f 'DisplayVersion' '') $MinVersion) { return New-TdResult $true } }
    New-TdResult $false "An older version is installed. Waiting for $MinVersion."
}

function Test-TdRegistry {
    param($Check)
    if (-not (Test-Path -LiteralPath $Check.path)) { return New-TdResult $false 'Not set yet.' }
    $name = Get-TdProp $Check 'name'
    if (-not $name) { return New-TdResult $true }
    $value = Get-TdProp (Get-ItemProperty -LiteralPath $Check.path -ErrorAction SilentlyContinue) $name
    if ($null -eq $value) { return New-TdResult $false 'Not set yet.' }
    $want = Get-TdProp $Check 'equals'
    if ($null -ne $want -and [string]$value -ne $want) { return New-TdResult $false 'Set to something else.' }
    New-TdResult $true
}

function Test-TdFile {
    param($Check)
    $p = [Environment]::ExpandEnvironmentVariables($Check.path)
    if (-not (Test-Path -LiteralPath $p)) { return New-TdResult $false 'Not there yet.' }
    $min = Get-TdProp $Check 'minVersion'
    if ($min -and -not (Test-TdVersion (Get-Item -LiteralPath $p).VersionInfo.ProductVersion $min)) { return New-TdResult $false "Waiting for version $min." }
    New-TdResult $true
}

function Test-TdScript {
    # Own process with a time limit, so a stuck script cannot freeze the checklist.
    param([string]$File, [string]$Folder, [int]$TimeoutSeconds = 30)
    $path = Join-Path $Folder ([IO.Path]::GetFileName($File))
    if (-not (Test-Path -LiteralPath $path)) { return New-TdResult $false "The check script $File is missing." }
    $cmd = "`$r = & '$($path.Replace("'", "''"))' | Select-Object -Last 1; if (`$r -is [bool] -and `$r) { exit 0 } else { exit 1 }"
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmd))
    $si = New-Object Diagnostics.ProcessStartInfo -Property @{
        FileName = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"; UseShellExecute = $false; CreateNoWindow = $true
        Arguments = "-NoProfile -NonInteractive -ExecutionPolicy $(Get-ExecutionPolicy) -EncodedCommand $enc"
    }
    $p = [Diagnostics.Process]::Start($si)
    if (-not $p.WaitForExit($TimeoutSeconds * 1000)) { try { $p.Kill() } catch { }; return New-TdResult $false 'The check took too long.' }
    New-TdResult ($p.ExitCode -eq 0)
}

function Test-TdItem {
    <# One item in, pass or fail out. Never throws. #>
    param([Parameter(Mandatory)]$Item, [string]$ScriptFolder)
    $c = $Item.check
    try {
        switch ($c.type) {
            'onedrive' { return Test-TdOneDrive }
            'process'  { if (Test-TdSessionProcess $c.name) { return New-TdResult $true }; return New-TdResult $false 'Not open yet.' }
            'service'  {
                $s = Get-Service -Name $c.name -ErrorAction SilentlyContinue
                if (-not $s) { return New-TdResult $false 'Not installed yet.' }
                if ("$($s.Status)" -ne 'Running') { return New-TdResult $false 'Installed but not running.' }
                return New-TdResult $true
            }
            'appx'     { if (Get-AppxPackage -Name $c.name -ErrorAction SilentlyContinue) { return New-TdResult $true }; return New-TdResult $false 'Not installed yet.' }
            'app'      { return Test-TdInstalledApp -Name $c.name -MinVersion (Get-TdProp $c 'minVersion') }
            'msi'      { return Test-TdMsi -Code $c.code -MinVersion (Get-TdProp $c 'minVersion') }
            'file'     { return Test-TdFile $c }
            'registry' { return Test-TdRegistry $c }
            'script'   { return Test-TdScript -File $c.file -Folder $ScriptFolder }
            default    { return New-TdResult $false "Unknown check type $($c.type)." }
        }
    } catch { New-TdResult $false "The check failed: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------- is this computer brand new?
function Get-TdPastUser {
    <# Everyone who has ever signed in here. Leaves out the accounts Windows uses during setup and the built-in Administrator. #>
    Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' | ForEach-Object {
        $sid = $_.PSChildName; $path = [Environment]::ExpandEnvironmentVariables([string](Get-TdProp (Get-ItemProperty $_.PSPath) 'ProfileImagePath' ''))
        if ($sid -notmatch '^S-1-(5-21|12-1)-' -or $sid -match '^S-1-5-21-.*-500$' -or (Split-Path $path -Leaf) -match '^(defaultuser\d*|WDAGUtilityAccount)(\.|$)') { return }
        $folder = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        [pscustomobject]@{ Sid = $sid; Since = $(if ($folder) { $folder.CreationTimeUtc } else { [DateTime]::MinValue }) }      # folder gone: they were here long ago
    }
}

function Test-TdNewDevice {
    <# New means nobody has used it yet, or the first person signed in less than a day ago. When in doubt it says no. #>
    param([object[]]$Users = @(Get-TdPastUser), [bool]$Upgraded = (Test-Path 'HKLM:\SYSTEM\Setup\Source OS*'), [DateTime]$NowUtc = [DateTime]::UtcNow, [int]$Hours = 24)
    $Users = @($Users | Where-Object { $_ })
    if (-not $Users.Count) { return $true }
    if ($Upgraded) { return $false }             # a Windows upgrade can make old folders look new
    -not @($Users | Where-Object { ($NowUtc - $_.Since).TotalHours -ge $Hours }).Count
}

# ---------------------------------------------------------------- who is signed in, and what computer this is
function Get-TdNetworkWord {
    try {
        $n = @(Get-NetConnectionProfile -ErrorAction Stop | Where-Object { $_.IPv4Connectivity -eq 'Internet' -or $_.IPv6Connectivity -eq 'Internet' })
        if ($n.Count) { "Connected ($($n[0].Name))" } else { 'No internet' }
    } catch { '' }
}

function Get-TdAbout {
    <# Shown on the left of the window. It stays on this computer. Anything that can't be read is left out. #>
    $read = { param($Code) try { ([string](& $Code)).Trim() } catch { '' } }
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $person = & $read {
        Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\LogonUI\SessionData' -ErrorAction Stop | Get-ItemProperty |
            Where-Object { (Get-TdProp $_ 'LoggedOnUserSID') -eq $sid } | ForEach-Object { Get-TdProp $_ 'LoggedOnDisplayName' } | Where-Object { $_ } | Select-Object -First 1
    }
    $mail = & $read { $ErrorActionPreference = 'Continue'; $u = & "$env:WINDIR\System32\whoami.exe" /upn 2>$null; if ($u -match '^\S+@\S+$') { $u } }
    $rows = [ordered]@{ 'Computer name' = $env:COMPUTERNAME }
    $rows['Model'] = & $read {
        $c = Get-CimInstance Win32_ComputerSystemProduct -ErrorAction Stop
        $m = if ($c.Vendor -match 'lenovo' -and $c.Version) { $c.Version } else { $c.Name }         # Lenovo keeps the readable name in Version
        $maker = ($c.Vendor -replace '(?i),?\s*(inc|corporation|corp|co|ltd)\b\.?', '').Trim(' .,')
        if ($m -match '(?i)^(system product name|to be filled|default string)') { '' } elseif ($m -like "$maker*") { $m } else { "$maker $m" }
    }
    $rows['Serial number'] = & $read { (Get-CimInstance Win32_BIOS -ErrorAction Stop).SerialNumber }
    if ($rows['Serial number'] -match '^(Default string|To be filled by O\.E\.M\.|System Serial Number|None|0+)$') { $rows['Serial number'] = '' }
    $rows['Windows'] = & $read { "$((Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).Caption -replace '^Microsoft ', '') $(Get-TdProp (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion') 'DisplayVersion')" }
    $rows['Memory'] = & $read { "$([Math]::Ceiling((Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).TotalPhysicalMemory / 1GB)) GB" }
    $rows['Storage'] = & $read { $d = New-Object IO.DriveInfo $env:SystemDrive; "$([Math]::Floor($d.AvailableFreeSpace / 1GB)) GB free of $([Math]::Round($d.TotalSize / 1GB)) GB" }
    $rows['Network'] = Get-TdNetworkWord
    [pscustomobject]@{ Person = $(if ($person) { $person } else { $env:USERNAME }); Mail = $mail; Rows = $rows }
}

# ---------------------------------------------------------------- progress for this person
function New-TdState {
    param([Parameter(Mandatory)]$Config, [string]$ResetToken = '')
    $items = [ordered]@{}
    foreach ($i in $Config.items) { $items[$i.id] = [pscustomobject]@{ status = 'waiting'; detail = ''; everOk = $false } }
    [pscustomobject]@{
        runId = [guid]::NewGuid().ToString(); startedUtc = [DateTime]::UtcNow.ToString('o'); resetToken = $ResetToken
        result = ''; overdueSent = $false; items = [pscustomobject]$items
    }
}

function Read-TdState {
    <# Picks up where we left off. Starts fresh if there is nothing usable, or IT asked for a reset. #>
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Config, [string]$ResetToken = '')
    $s = $null
    if (Test-Path -LiteralPath $Path) { try { $s = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $s = $null } }
    $id = [guid]::Empty
    if (-not $s -or -not [guid]::TryParse([string](Get-TdProp $s 'runId'), [ref]$id) -or -not (Get-TdProp $s 'items') -or (Get-TdProp $s 'resetToken' '') -ne $ResetToken) {
        return New-TdState -Config $Config -ResetToken $ResetToken
    }
    foreach ($i in $Config.items) {           # the checklist may have gained items since
        if (-not $s.items.PSObject.Properties[$i.id]) {
            $s.items | Add-Member -NotePropertyName $i.id -NotePropertyValue ([pscustomobject]@{ status = 'waiting'; detail = ''; everOk = $false })
        }
    }
    $s
}

function Save-TdState {
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][string]$Path)
    $dir = Split-Path $Path
    if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
    $tmp = "$Path.tmp"
    [IO.File]::WriteAllText($tmp, ($State | ConvertTo-Json -Depth 5))
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

function Update-TdState {
    <# Applies fresh check results. Returns only what changed, as events to report. #>
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Config, [Parameter(Mandatory)][hashtable]$Results, [DateTime]$NowUtc = [DateTime]::UtcNow)
    if ($State.result -eq 'completed') { return }
    $minutes = ($NowUtc - ([DateTimeOffset]$State.startedUtc).UtcDateTime).TotalMinutes
    $allDone = $true
    foreach ($i in $Config.items) {
        $s = $State.items.($i.id)
        $r = $Results[$i.id]
        if ($r) {
            $ok = $r.Ok -or ((Get-TdProp $i 'latch' $false) -and $s.everOk)
            $limit = Get-TdProp $i 'timeoutMinutes' 0
            $new = if ($ok) { 'ok' } elseif ($limit -and $minutes -ge $limit) { 'late' } else { 'waiting' }
            if ($ok) { $s.everOk = $true }
            $s.detail = if ($ok) { '' } else { $r.Detail }
            if ($new -ne $s.status) {
                $s.status = $new
                [pscustomobject]@{ type = 'check'; itemId = $i.id; status = $new; detail = $s.detail }
            }
        }
        if ($i.required -and $s.status -ne 'ok') { $allDone = $false }
    }
    if ($allDone) { $State.result = 'completed'; [pscustomobject]@{ type = 'completed' } }
    elseif (-not $State.overdueSent -and $minutes -ge $Config.timing.overdueMinutes) { $State.overdueSent = $true; [pscustomobject]@{ type = 'overdue' } }
}

# ---------------------------------------------------------------- handing events to the sender
$script:DropCounter = 0
function Write-TdDrop {
    <# The folder is a letterbox: people can post into it but not look inside. #>
    param([Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Event)
    $script:DropCounter++
    $body = [ordered]@{ schema = 1; runId = $State.runId; startedUtc = $State.startedUtc; timeUtc = [DateTime]::UtcNow.ToString('o'); type = $Event.type }
    foreach ($n in 'itemId', 'status', 'detail') { $v = Get-TdProp $Event $n; if ($v) { $body[$n] = $v } }
    $name = '{0:D19}-{1:D6}-{2}.json' -f [DateTime]::UtcNow.Ticks, $script:DropCounter, ([guid]::NewGuid().ToString('N').Substring(0, 8))
    $bytes = [Text.Encoding]::UTF8.GetBytes(($body | ConvertTo-Json -Compress))
    $fs = [IO.File]::Open((Join-Path $Folder $name), 'CreateNew', 'Write', 'None')
    try { $fs.Write($bytes, 0, $bytes.Length) } finally { $fs.Dispose() }
}

function Open-TdFix {
    <# Opens the first target that exists. Links are handed to Windows as they are. #>
    param([Parameter(Mandatory)]$Fix)
    foreach ($t in @($Fix.open)) {
        $p = [Environment]::ExpandEnvironmentVariables($t)
        $isLink = $p -match '^[a-z][a-z0-9+.-]+:' -and $p -notmatch '^[A-Za-z]:\\'
        if (-not $isLink -and -not (Test-Path -LiteralPath $p)) { continue }
        $a = @{ FilePath = $p }
        if (Get-TdProp $Fix 'arguments') { $a.ArgumentList = $Fix.arguments }
        try { Start-Process @a -ErrorAction Stop; return $true } catch { }
    }
    $false
}
