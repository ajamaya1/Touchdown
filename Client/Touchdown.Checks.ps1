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

$PSDefaultParameterValues['Get-CimInstance:OperationTimeoutSec'] = 30; $PSDefaultParameterValues['Invoke-CimMethod:OperationTimeoutSec'] = 30          # Windows sometimes never answers these
$script:HangSeconds = 180          # a check that takes longer than this never answers

function Get-TdProp {
    param($Object, [string]$Name, $Default = $null)
    if ($null -ne $Object -and $Object.PSObject.Properties[$Name] -and $null -ne $Object.$Name) { $Object.$Name } else { $Default }
}

function Limit-TdText {
    # Cutting twice gives the same as cutting once: the window cuts, and the sender compares.
    param($Value, [int]$Max)
    $s = ([string]$Value -replace '\p{C}', ' ').Trim()
    if ($s.Length -gt $Max) { $s.Substring(0, $Max).TrimEnd() } else { $s }
}

function Format-TdTime {
    <# A time the way it is sent and stored: the same whatever language or calendar Windows uses. #>
    param([Parameter(Mandatory)][DateTime]$Time, [string]$Format = 'yyyy-MM-ddTHH:mm:ssZ')
    $Time.ToString($Format, [Globalization.CultureInfo]::InvariantCulture)
}

function Format-TdText {
    <# Like -f, but numbers look the same whatever language Windows uses. For text that is sent. #>
    param([string]$Text, [object[]]$With)
    [string]::Format([Globalization.CultureInfo]::InvariantCulture, $Text, $With)
}

function Save-TdSafely {
    <# Swapped in one go, so nobody ever reads half a file. It is really on the disk before the swap, so a power cut cannot leave an empty one.
       If the computer stops in the middle of the swap, the whole new file is there as .tmp, and whoever reads progress looks for that.
       Quick skips the wait for the disk, for things that are easy to miss. #>
    param([string]$Path, [string]$Text, [switch]$Quick)
    $b = (New-Object Text.UTF8Encoding $false).GetBytes($Text); $fs = [IO.File]::Create("$Path.tmp")
    try { $fs.Write($b, 0, $b.Length); $fs.Flush(-not $Quick) } finally { $fs.Dispose() }
    for ($n = 1; $true; $n++) {
        try { if ([IO.File]::Exists($Path)) { [IO.File]::Replace("$Path.tmp", $Path, [NullString]::Value) } else { [IO.File]::Move("$Path.tmp", $Path) }; return }
        catch { if ($n -ge 3) { throw }; Start-Sleep -Milliseconds 50 }          # a virus scanner can hold a new file for a moment
    }
}

function Save-TdWithCopy {
    <# Progress is kept twice. If one file gets damaged, the other one still knows what was done. #>
    param([string]$Path, [string]$Text)
    Save-TdSafely $Path $Text
    try { Save-TdSafely "$Path.bak" $Text -Quick } catch { }
}

function ConvertTo-TdVersion {
    <# Always four parts, so 16, 16.0 and 16.0.0 are the same version. Some programs write "5, 1, 0, 0". #>
    param([string]$Text)
    $v = $null
    if ($Text -notmatch '\d+(\s*[.,]\s*\d+){1,3}' -and $Text -notmatch '\d+') { return }
    $n = @($Matches[0] -split '\s*[.,]\s*'); while ($n.Count -lt 4) { $n += '0' }
    if ([version]::TryParse($n -join '.', [ref]$v)) { $v }
}

function Test-TdVersion {
    param([string]$Found, [string]$Minimum)
    if (-not $Minimum) { return $true }
    $f = ConvertTo-TdVersion $Found; $m = ConvertTo-TdVersion $Minimum
    [bool]($f -and $m -and $f -ge $m)
}

function Get-TdSessionProcess {
    # Only programs in this person's own session, not someone else's. The name is taken as it is: * and [ mean nothing special.
    param([string]$Name)
    if (-not $Name) { return }
    try { $mine = [Diagnostics.Process]::GetCurrentProcess().SessionId; [Diagnostics.Process]::GetProcessesByName($Name) | Where-Object { $_.SessionId -eq $mine } } catch { }
}

function Test-TdSessionProcess { param([string]$Name) [bool]@(Get-TdSessionProcess $Name).Count }

function Test-TdAppLoaded {
    <# True once a program's own window is really on screen. A Store app stuck on its start screen, or minimized, has only an empty frame. #>
    param([string]$Name)
    $ids = @(Get-TdSessionProcess $Name | ForEach-Object { [uint32]$_.Id })
    if (-not $ids.Count) { return $false }
    if (-not ('Touchdown.AppWindow' -as [type])) {
        Add-Type -TypeDefinition 'using System; using System.Text; using System.Runtime.InteropServices;
namespace Touchdown {
  public static class AppWindow {
    delegate bool Each(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(Each e, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr h);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int what, out int value, int size);
    public static bool Loaded(uint[] ids) {
      bool yes = false;
      EnumWindows((h, l) => {
        int cloaked; DwmGetWindowAttribute(h, 14, out cloaked, 4);
        if (!IsWindowVisible(h) || IsIconic(h) || cloaked != 0) return true;
        var c = new StringBuilder(99); GetClassName(h, c, 99); uint pid;
        if (c.ToString() == "ApplicationFrameWindow") {
          IntPtr k = IntPtr.Zero;
          while ((k = FindWindowEx(h, k, "Windows.UI.Core.CoreWindow", null)) != IntPtr.Zero) { GetWindowThreadProcessId(k, out pid); if (Array.IndexOf(ids, pid) >= 0) yes = true; }
        } else { GetWindowThreadProcessId(h, out pid); if (GetWindowTextLength(h) > 0 && Array.IndexOf(ids, pid) >= 0) yes = true; }
        return !yes;
      }, IntPtr.Zero);
      return yes;
    }
  }
}'
    }
    [Touchdown.AppWindow]::Loaded([uint32[]]$ids)
}

function Test-TdSameFiles {
    <# True when every file in From is also in To, unchanged. #>
    param([Parameter(Mandatory)][string]$From, [Parameter(Mandatory)][string]$To)
    $From = (Get-Item -LiteralPath $From).FullName.TrimEnd('\')
    foreach ($f in Get-ChildItem -LiteralPath $From -File -Recurse -Force) {
        $there = Join-Path $To $f.FullName.Substring($From.Length + 1)
        if (-not (Test-Path -LiteralPath $there -PathType Leaf)) { return $false }
        if ((Get-FileHash -LiteralPath $f.FullName).Hash -ne (Get-FileHash -LiteralPath $there).Hash) { return $false }
    }
    $true
}

function Test-TdNewer {
    <# True when Version is newer than Than. False when either can't be read. #>
    param([string]$Version, [string]$Than)
    $a = ConvertTo-TdVersion $Version; $b = ConvertTo-TdVersion $Than
    [bool]($a -and $b -and $a -gt $b)
}

function Test-TdWholeInstall {
    <# True when the Touchdown in this folder is complete and is the version the registry says. #>
    param([Parameter(Mandatory)][string]$Root, [string]$Version, [string[]]$Files)
    foreach ($n in $Files) {
        $f = Get-Item -LiteralPath (Join-Path $Root $n) -Force -ErrorAction SilentlyContinue
        if (-not $f -or -not $f.Length) { return $false }
        if ($f.Extension -eq '.ps1') { $bad = $null; [void][Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$bad); if ($bad) { return $false } }
    }
    try { $c = Read-TdConfig (Join-Path $Root 'touchdown.json') } catch { return $false }
    if ([string](Get-TdProp $c 'version') -ne $Version) { return $false }
    foreach ($i in $c.items) { if ($i.check.type -eq 'script' -and -not (Test-Path -LiteralPath (Join-Path $Root "Checks\$($i.check.file)") -PathType Leaf)) { return $false } }
    $true
}

function Get-TdInstallStep {
    <# What the installer does with the Touchdown that is already here.
       install  put this version on: nothing usable is here, it is older, or it is broken
       same     this exact version is here and whole: leave it alone, even when someone has finished already
       newer    a newer version is here and whole: leave it alone #>
    param($Was, [string]$Version, [bool]$TasksReady, [string]$From, [string]$Root, [string[]]$Files)
    $here = [string](Get-TdProp $Was 'Version')
    if (-not $TasksReady -or (Get-TdProp $Was 'Status') -notin 'Installed', 'completed', 'failed') { return 'install' }
    if ($here -eq $Version) { if (Test-TdSameFiles $From $Root) { return 'same' } }
    elseif ((Test-TdNewer $here $Version) -and (Test-TdWholeInstall $Root $here $Files)) { return 'newer' }
    'install'
}

function Test-TdDesktop {
    # The person is at the desktop. The Windows setup screens (ESP, PIN setup) run in WWAHost, on top of everything.
    (Test-TdSessionProcess 'explorer') -and -not (Test-TdSessionProcess 'WWAHost')
}

function New-TdResult { param([bool]$Ok, [string]$Detail = '') [pscustomobject]@{ Ok = $Ok; Detail = $Detail } }

# ---------------------------------------------------------------- OneDrive
$script:NoCloudType = $false
function Add-TdCloudType {
    <# The Windows calls below, compiled once. False when this computer does not allow that. It is not tried again, because trying is slow. #>
    if ('Touchdown.Cloud' -as [type]) { return $true }
    if ($script:NoCloudType) { return $false }
    # Status asks for CF_SYNC_ROOT_INFO_PROVIDER (2): a status number, a name and a version. State: Windows can hide the cloud marks from a program, so it shows them, for its own thread only.
    try {
        Add-Type -ErrorAction Stop -TypeDefinition 'using System; using System.Runtime.InteropServices;
namespace Touchdown {
  public static class Cloud {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode, Pack = 4)] struct FindData {
      public uint Attributes; public long Created, Accessed, Written; public uint SizeHigh, SizeLow, Tag, Reserved;
      [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string Name; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)] public string Short;
    }
    [DllImport("cldapi.dll", CharSet = CharSet.Unicode)] static extern int CfGetSyncRootInfoByPath(string path, int what, byte[] info, int size, out int got);
    [DllImport("cldapi.dll")] static extern int CfGetPlaceholderStateFromAttributeTag(uint attributes, uint tag);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindFirstFileW(string path, out FindData d);
    [DllImport("kernel32.dll")] static extern bool FindClose(IntPtr h);
    [DllImport("ntdll.dll")] static extern sbyte RtlSetThreadPlaceholderCompatibilityMode(sbyte mode);
    [DllImport("shell32.dll")] static extern int SHGetKnownFolderPath([MarshalAs(UnmanagedType.LPStruct)] Guid id, uint flags, IntPtr token, out IntPtr path);
    public static int? Status(string path) { var b = new byte[4 + 2 * 256 * 2]; int got; return CfGetSyncRootInfoByPath(path, 2, b, b.Length, out got) < 0 || got < 4 ? (int?)null : BitConverter.ToInt32(b, 0); }
    public static int? State(string path) {
      sbyte was = RtlSetThreadPlaceholderCompatibilityMode(2);
      try {
        FindData d; IntPtr h = FindFirstFileW(path, out d); if (h == new IntPtr(-1)) return null; FindClose(h);
        int s = CfGetPlaceholderStateFromAttributeTag(d.Attributes, (d.Attributes & 0x400) != 0 ? d.Tag : 0); return s == -1 ? (int?)null : s;
      } finally { if (was >= 0) RtlSetThreadPlaceholderCompatibilityMode(was); }
    }
    public static string Folder(string id) { IntPtr p; int hr = SHGetKnownFolderPath(new Guid(id), 0x4000, IntPtr.Zero, out p); try { return hr < 0 ? null : Marshal.PtrToStringUni(p); } finally { Marshal.FreeCoTaskMem(p); } }
  }
}'
        $true
    } catch { $script:NoCloudType = $true; $false }
}

function Get-TdSyncStatus { <# What OneDrive last told Windows about itself (CF_SYNC_PROVIDER_STATUS). Nothing when it can't be read. #> param([string]$Path) try { if (Add-TdCloudType) { [Touchdown.Cloud]::Status($Path) } } catch { } }
function Get-TdCloudState { <# How Windows sees this folder (CF_PLACEHOLDER_STATE): 1 it belongs to a cloud folder, 8 it is in sync. Nothing when it can't be read. #> param([string]$Path) try { if (Add-TdCloudType) { [Touchdown.Cloud]::State($Path.TrimEnd('\')) } } catch { } }

$script:BackupFolders = [ordered]@{ Desktop = 'B4BFCC3A-DB2C-424C-B029-7FE99A87C641', 'Desktop'; Documents = 'FDD39AD0-238F-46AF-ADB4-6C85480369C7', 'Personal'; Pictures = '33E28130-4E1E-4676-835A-98395C3BC3BB', 'My Pictures' }
function Get-TdKnownFolder {
    <# Where Windows says this folder is. Also what the registry says: a program that is already running can be told an old place after a move. #>
    param([string]$Name)
    $id, $value = $script:BackupFolders[$Name]
    try { if (Add-TdCloudType) { [Touchdown.Cloud]::Folder($id) } } catch { }
    [string](Get-TdProp (Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' -ErrorAction SilentlyContinue) $value '')
}

function Join-TdWords { param([string[]]$Words) if ($Words.Count -lt 2) { "$Words" } else { "$($Words[0..($Words.Count - 2)] -join ', ') and $($Words[-1])" } }

function Get-TdSyncAnswer {
    <# Is OneDrive syncing? Ok only on something Windows really says. Why is in plain words, and never has a path in it. Folders come in the order of BackupFolders. #>
    param([string]$Root, [string[]]$Folders)
    $no = { param($w) New-TdResult $false "OneDrive is signed in but not syncing yet. $w" | Add-Member -NotePropertyName Break -NotePropertyValue $true -PassThru }          # Break: signed in, and only the syncing stopped. Update-TdState goes by it
    $s = Get-TdSyncStatus $Root
    if ($null -ne $s) {
        if ($s -eq -1073741823) { return & $no 'It has stopped.' }          # 0xC0000001
        if ($s -lt 0) { return & $no 'It reports an error.' }               # 0xC0000002
        if ($s -band 0x40) { return & $no 'It has lost its connection.' }
    }
    if ($s) {
        # Before "busy": OneDrive is also busy while it still adds the folders.
        $names = @($script:BackupFolders.Keys); $late = @(for ($n = 0; $n -lt @($Folders).Count; $n++) { $x = Get-TdCloudState $Folders[$n]; if ($null -ne $x -and -not ($x -band 1)) { $names[$n] } })
        if ($late.Count) { return New-TdResult $false "OneDrive is signed in but not syncing yet. Your $(Join-TdWords $late) $(if ($late.Count -eq 1) { 'folder is' } else { 'folders are' }) still being added." }
        if ($s -band 0x3E) { return New-TdResult $true "Syncing now (status $s)." }
        return New-TdResult $true "Syncing, nothing waiting (status $s)."
    }
    $look = @(if ($Folders) { $Folders } else { $Root }); $states = @($look | ForEach-Object { Get-TdCloudState $_ } | Where-Object { $null -ne $_ })
    # No status, or 0 for not connected. Folders that Windows marks as in sync with the cloud are proof too. Without either, the answer is no.
    if ($states.Count -eq $look.Count -and -not @($states | Where-Object { -not ($_ -band 8) }).Count) { return New-TdResult $true 'In sync with the cloud.' }
    & $no $(if ($null -eq $s) { "Windows can't tell yet if it works." } else { 'It is not connected yet.' })
}

function Test-TdOneDrive {
    <# Signed in with the work account, with Backup the three folders really inside OneDrive, and syncing. The detail is for the person and the log, so no paths and no names. #>
    param([string]$AccountKey = 'HKCU:\Software\Microsoft\OneDrive\Accounts\Business1', [string]$ProcessName = 'OneDrive', [bool]$Backup = $false)
    if (-not (Test-TdSessionProcess $ProcessName)) { return New-TdResult $false 'OneDrive is not open yet. Sign in with your work account.' }
    $a = Get-ItemProperty -LiteralPath $AccountKey -ErrorAction SilentlyContinue; $root = [string](Get-TdProp $a 'UserFolder' '')
    if (-not (Get-TdProp $a 'UserEmail')) { return New-TdResult $false 'Sign in with your work account.' }
    if (-not $root -or -not (Test-Path -LiteralPath $root -PathType Container)) { return New-TdResult $false 'OneDrive is signed in, but its folder is not there yet.' }
    $in = [IO.Path]::GetFullPath($root).TrimEnd('\') + '\'; $folders = @(); $missing = @()
    if ($Backup) {
        foreach ($n in $script:BackupFolders.Keys) {
            $at = @(Get-TdKnownFolder $n | Where-Object { $_ } | ForEach-Object { [IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($_)) } | Where-Object { $_.TrimEnd('\').StartsWith($in, [StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $_ -PathType Container) })
            if ($at.Count) { $folders += $at[0] } else { $missing += $n }
        }
        if ($missing.Count) { return New-TdResult $false "Your $(Join-TdWords $missing) $(if ($missing.Count -eq 1) { 'folder is' } else { 'folders are' }) not backed up yet." }
    }
    $r = Get-TdSyncAnswer $in $folders
    if ($r.Ok) { $r.Detail = "Signed in. $(if ($Backup) { "$(Join-TdWords @($script:BackupFolders.Keys)) are in OneDrive. " })$($r.Detail)" }
    $r
}

function Test-TdInstalledApp {
    param([string]$Name, [string]$MinVersion, [string]$Mine = 'HKCU:\SOFTWARE')          # Mine: the person's own part of the registry
    $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
            "$Mine\Microsoft\Windows\CurrentVersion\Uninstall\*"
    $hits = @(Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { (Get-TdProp $_ 'DisplayName' '') -like $Name })
    if (-not $hits.Count) { return New-TdResult $false 'Not installed yet.' }
    foreach ($h in $hits) { if (Test-TdVersion (Get-TdProp $h 'DisplayVersion' '') $MinVersion) { $v = Get-TdProp $h 'DisplayVersion' ''; return New-TdResult $true $(if ($v) { "Version $v" } else { '' }) } }
    New-TdResult $false "An older version is installed. Waiting for $MinVersion."
}

function Test-TdAppx {
    <# A Store app. During Windows setup nobody has it yet, so being installed for the whole computer counts too. #>
    param([string]$Name, [string]$Store = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore\Applications')
    $mine = Get-AppxPackage -Name $Name -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($mine) { return New-TdResult $true "Version $($mine.Version)" }
    try { $any = Get-AppxPackage -AllUsers -Name $Name -ErrorAction Stop | Select-Object -First 1; if ($any) { return New-TdResult $true "Version $($any.Version)" } } catch { }      # only the system may ask this
    $all = Get-ChildItem -LiteralPath $Store -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -like "${Name}_*" } | Select-Object -First 1
    if ($all) { return New-TdResult $true "Version $(($all.PSChildName -split '_')[1])" }
    New-TdResult $false 'Not installed yet.'
}

function Test-TdMsi {
    # The product code Intune shows for an MSI, like {1234ABCD-...}.
    param([string]$Code, [string]$MinVersion, [string]$Mine = 'HKCU:\SOFTWARE')
    $found = foreach ($r in 'HKLM:\SOFTWARE', 'HKLM:\SOFTWARE\WOW6432Node', $Mine) {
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

function Get-TdFileVersion {
    <# The numbers Windows keeps for a file. The text beside them can say anything. It is only used when there are no numbers. #>
    param($Info)
    $n = $Info.FileMajorPart, $Info.FileMinorPart, $Info.FileBuildPart, $Info.FilePrivatePart
    if (@($n | Where-Object { $_ }).Count) { $n -join '.' } elseif ($Info.FileVersion) { $Info.FileVersion } else { [string]$Info.ProductVersion }
}

function Test-TdFile {
    param($Check)
    $p = [Environment]::ExpandEnvironmentVariables($Check.path)
    if (-not (Test-Path -LiteralPath $p)) { return New-TdResult $false 'Not there yet.' }
    $min = Get-TdProp $Check 'minVersion'
    if ($min) {
        $v = (Get-Item -LiteralPath $p -Force).VersionInfo          # some programs only keep the version people know in the product version
        if (-not (Test-TdVersion (Get-TdFileVersion $v) $min) -and -not (Test-TdVersion ([string]$v.ProductVersion) $min)) { return New-TdResult $false "Waiting for version $min." }
    }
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
            'onedrive' { return Test-TdOneDrive -Backup (Get-TdProp $c 'backup' $false) }
            'process'  {
                if (-not (Test-TdSessionProcess $c.name)) { return New-TdResult $false 'Not open yet.' }
                if ((Get-TdProp $c 'loaded' $false) -and -not (Test-TdAppLoaded $c.name)) { return New-TdResult $false 'Opened, but not loaded yet.' }
                return New-TdResult $true
            }
            'service'  {
                $s = Get-Service -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq $c.name } | Select-Object -First 1      # not -Name: that would read * and [ as a pattern
                if (-not $s) { return New-TdResult $false 'Not installed yet.' }
                if ("$($s.Status)" -ne 'Running') { return New-TdResult $false 'Installed but not running.' }
                return New-TdResult $true
            }
            'appx'     { return Test-TdAppx $c.name }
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
    $s = $null; $id = [guid]::Empty
    # A damaged file must not start a finished setup over, so then the copy is used. When the file is gone, only a .tmp counts (stopped in the
    # middle of a save). Without one, someone removed it on purpose.
    foreach ($f in $(if (Test-Path -LiteralPath $Path) { $Path, "$Path.bak" } else { "$Path.tmp" })) {
        try { $j = Get-Content -LiteralPath $f -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json } catch { continue }
        if ([guid]::TryParse([string](Get-TdProp $j 'runId'), [ref]$id) -and (Get-TdProp $j 'items')) { $s = $j; break }
    }
    if (-not $s -or (Get-TdProp $s 'resetToken' '') -ne $ResetToken) {
        $new = New-TdState -Config $Config -ResetToken $ResetToken
        $left = @(Get-TdProp $s 'unsentAnswers' @()); if ($left.Count) { $new | Add-Member -NotePropertyName unsentAnswers -NotePropertyValue $left }          # starting over does not take back what they answered
        return $new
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
    Save-TdWithCopy $Path ($State | ConvertTo-Json -Depth 5)
}

# ---------------------------------------------------------------- how long the computer was in use
$script:MaxLookGap = 300          # seconds. We look all the time, so a longer gap means the computer was off or asleep
function Get-TdAwakeSeconds {
    <# Seconds this computer has been on and awake since it started. Windows leaves out sleep, and a changed clock does not matter. #>
    try {
        if (-not ('Touchdown.Awake' -as [type])) { Add-Type -Namespace Touchdown -Name Awake -MemberDefinition '[DllImport("kernel32.dll")] public static extern bool QueryUnbiasedInterruptTime(out ulong time);' }
        $t = [uint64]0; if ([Touchdown.Awake]::QueryUnbiasedInterruptTime([ref]$t)) { return $t / 1e7 }
    } catch { }
    [Diagnostics.Stopwatch]::GetTimestamp() / [Diagnostics.Stopwatch]::Frequency
}

function Add-TdUsedTime {
    <# Counts the time since the last look, only while the computer was on and awake. Opened: the window just started, so a long gap can be real. #>
    param([Parameter(Mandatory)]$State, [double]$Awake = (Get-TdAwakeSeconds), [switch]$Opened, [DateTime]$NowUtc = [DateTime]::UtcNow)
    $was = Get-TdProp $State 'awakeMark'
    if ($null -eq $was) { $used = [Math]::Max(0, [Math]::Min($Awake, ($NowUtc - ([DateTimeOffset]$State.startedUtc).UtcDateTime).TotalSeconds)) }          # new, or from an older Touchdown
    else {
        $add = if ($Awake -ge [double]$was) { $Awake - [double]$was } else { $Awake }          # less than before: the computer restarted and counts from zero
        if (-not $Opened) { $add = [Math]::Min($add, $script:MaxLookGap) }
        $used = [double](Get-TdProp $State 'usedSeconds' 0) + $add
    }
    $State | Add-Member -NotePropertyName usedSeconds -NotePropertyValue $used -Force
    $State | Add-Member -NotePropertyName awakeMark -NotePropertyValue $Awake -Force
}

function Get-TdUsedMinutes {
    <# How long this setup has really been going. Every limit in the window uses this. #>
    param([Parameter(Mandatory)]$State, [DateTime]$NowUtc = [DateTime]::UtcNow)
    $used = Get-TdProp $State 'usedSeconds'
    if ($null -ne $used) { [double]$used / 60 } else { ($NowUtc - ([DateTimeOffset]$State.startedUtc).UtcDateTime).TotalMinutes }
}

function Get-TdReasonLeft {
    <# How many more characters the reason for declining needs. 0 when it is long enough, or when a reason is optional. Extra spaces and empty lines do not count. #>
    param($Config, [string]$Text)
    [Math]::Max(0, [int](Get-TdProp (Get-TdProp $Config 'accept') 'declineReasonMin' 0) - ($Text -replace '\s+', ' ').Trim().Length)
}

function Test-TdSignOutOnDecline { param($Config) $a = Get-TdProp $Config 'accept'; [bool]((Get-TdProp $a 'allowDecline' $false) -and (Get-TdProp $a 'signOutOnDecline' $false)) }

$script:PlannedSignOut = [uint32]2147483648          # 0x80000000. Written that way, PowerShell reads it as a negative number
$script:ForcedSignOut = [uint32]4          # sign out (0) plus EWX_FORCE (4): programs are closed without being asked
function Invoke-TdSignOut {
    <# Signs this person out of Windows. Forced: Windows closes every program and asks nothing, so nobody can cancel it. Unsaved work is lost; the window says so first. #>
    try {
        if (-not ('Touchdown.Session' -as [type])) { Add-Type -Namespace Touchdown -Name Session -MemberDefinition '[DllImport("user32.dll", SetLastError = true)] public static extern bool ExitWindowsEx(uint flags, uint reason);' }
        if ([Touchdown.Session]::ExitWindowsEx($script:ForcedSignOut, $script:PlannedSignOut)) { return }          # the reason says it was planned
    } catch { }
    & "$env:WINDIR\System32\shutdown.exe" /l /f
}

function Get-TdSignIn {
    <# A name for this sign-in: the number Windows gave it, and when Windows started. '' if it can't be read. #>
    try { $x = & "$env:WINDIR\System32\whoami.exe" /logonid 2>$null; if ("$x" -match 'S-1-5-5-\d+-\d+') { "$($Matches[0]) $(Format-TdTime (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime.ToUniversalTime() 'yyyyMMddHHmmss')" } else { '' } } catch { '' }
}

$script:BootSlack = 10          # minutes the start time of Windows can move while it is the same start
function Test-TdAskedAlready {
    <# True when this person already closed or declined the policy in this same sign-in. It comes back at the next one, not before.
       Windows works out its start time from the clock, so that moves a little each time the clock is set right. After a restart the numbers begin again, and then the start time is another one. #>
    param([Parameter(Mandatory)]$State, [string]$SignIn = (Get-TdSignIn))
    $was = [string](Get-TdProp $State 'askedSignIn'); if (-not $SignIn -or -not $was) { return $false }
    $a, $from = $was -split ' '; $b, $to = $SignIn -split ' '; if ($a -ne $b) { return $false }
    if ("$from" -eq "$to" -or ("$from".Length -eq 10 -and "$to".StartsWith("$from"))) { return $true }          # an older Touchdown kept only the hour
    try { $x, $y = $from, $to | ForEach-Object { [DateTime]::ParseExact($_, 'yyyyMMddHHmmss', [Globalization.CultureInfo]::InvariantCulture) }; [Math]::Abs(($x - $y).TotalMinutes) -le $script:BootSlack } catch { $false }
}

function Update-TdState {
    <# Applies fresh check results. Returns only what changed, as events to report. #>
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Config, [Parameter(Mandatory)][hashtable]$Results, [DateTime]$NowUtc = [DateTime]::UtcNow)
    if ($State.result -eq 'completed') { return }
    $minutes = Get-TdUsedMinutes $State $NowUtc
    $allDone = $true; $overdue = Get-TdProp $Config.timing 'overdueMinutes' 0; $news = @()
    foreach ($i in $Config.items) {
        $s = $State.items.($i.id)
        $r = $Results[$i.id]
        if ($r) {
            $drive = (Get-TdProp (Get-TdProp $i 'check') 'type') -eq 'onedrive'
            # Once proven it stays green, unless latch says no. For OneDrive only while they are signed in with their folders in it: a short break in syncing is not news, signing out is.
            $ok = $r.Ok -or ((Get-TdProp $i 'latch' $drive) -and $s.everOk -and (-not $drive -or (Get-TdProp $r 'Break')))
            $limit = Get-TdProp $i 'timeoutMinutes' $(if ($i.required) { $overdue } else { 0 })          # without a limit of its own, a required item would never count as stuck
            $new = if ($ok) { 'ok' } elseif ($limit -and $minutes -ge $limit) { 'late' } else { 'waiting' }
            if ($ok) { $s.everOk = $true } elseif ($drive) { $s.everOk = $false }          # it has to be proven again
            $s.detail = if ($ok) { '' } else { $r.Detail }
            if ($new -ne $s.status) {
                $s.status = $new
                $news += [pscustomobject]@{ type = 'check'; itemId = $i.id; status = $new; detail = $r.Detail }
            } elseif ($drive -and -not $ok -and $r.Detail -and $r.Detail -notin @(Get-TdProp $s 'told' @())) {          # which part it waits for, each one once
                $s | Add-Member -NotePropertyName told -NotePropertyValue (@(Get-TdProp $s 'told' @()) + $r.Detail) -Force
                $news += [pscustomobject]@{ type = 'info'; detail = "$($i.name): $($r.Detail)" }
            }
        }
        if ($i.required -and $s.status -ne 'ok') { $allDone = $false }
    }
    if (-not $allDone -and -not $State.overdueSent -and $minutes -ge $overdue) { $State.overdueSent = $true; [pscustomobject]@{ type = 'overdue' } }      # first that it takes too long, then which items
    $news
    if ($allDone) { $State.result = 'completed'; [pscustomobject]@{ type = 'completed' } }
}

# ---------------------------------------------------------------- handing events to the sender
$script:DropCounter = 0
# The longest part of each field of a policy answer that goes in a note. Even with every letter written as \u0027 the note stays under the 16 KB the sender reads.
# One more than the sender takes for an address and a fingerprint, so that a cut one never looks like a real one.
$script:PolicyRoom = [ordered]@{ name = 80; mode = 20; wording = 300; address = 501; sha256 = 65; openedUtc = 40; decidedUtc = 40; reason = 500; timesDeclined = 10 }
function Write-TdDrop {
    <# The folder is a letterbox: people can post into it but not look inside. #>
    param([Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Event)
    $script:DropCounter++
    $body = [ordered]@{ schema = 1; runId = $State.runId; startedUtc = $State.startedUtc; timeUtc = (Get-TdProp $Event 'timeUtc' ([DateTime]::UtcNow.ToString('o'))); type = $Event.type }
    foreach ($n in 'itemId', 'status', 'detail') { $v = Get-TdProp $Event $n; if ($v) { $body[$n] = Limit-TdText $v 300 } }
    $policy = Get-TdProp $Event 'policy'; if ($policy) { $body.policy = [ordered]@{}; foreach ($n in $script:PolicyRoom.Keys) { $v = Get-TdProp $policy $n; if ($null -ne $v) { $body.policy[$n] = Limit-TdText $v $script:PolicyRoom[$n] } } }
    $token = $State.PSObject.Properties['resetToken']; if ($token) { $body.resetToken = Limit-TdText $token.Value 64 }          # tells the sender which start over this belongs to
    # What is done so far. The sender fills in what it lost, so a damaged file on its side does not end as a setup that never finished.
    if ($Event.type -in 'started', 'resumed', 'completed' -and (Get-TdProp $State 'items')) { $body.result = [string](Get-TdProp $State 'result' ''); $body.done = @($State.items.PSObject.Properties | Where-Object { $_.Value.status -eq 'ok' } | ForEach-Object { $_.Name }) }
    $name = '{0:D19}-{1:D6}-{2}.json' -f [DateTime]::UtcNow.Ticks, $script:DropCounter, ([guid]::NewGuid().ToString('N').Substring(0, 8))
    $bytes = [Text.Encoding]::UTF8.GetBytes(($body | ConvertTo-Json -Compress -Depth 4))
    $fs = [IO.File]::Open((Join-Path $Folder $name), 'CreateNew', 'Write', 'None')
    try { $fs.Write($bytes, 0, $bytes.Length); $fs.Flush([bool]$policy) } finally { $fs.Dispose() }          # an answer is really on the disk before it counts as handed over
}

function Add-TdAnswer {
    <# Keeps a yes or no to the policy with this person's progress, until Send-TdAnswer has handed it to the sender. #>
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][string]$Type, [string]$Detail, $Policy)
    $a = [pscustomobject]@{ type = $Type; detail = $Detail; policy = $Policy; timeUtc = [DateTime]::UtcNow.ToString('o'); runId = $State.runId; startedUtc = $State.startedUtc; resetToken = [string](Get-TdProp $State 'resetToken' '') }
    $State | Add-Member -NotePropertyName unsentAnswers -NotePropertyValue (@(Get-TdProp $State 'unsentAnswers' @()) + $a) -Force
    $a
}

function Send-TdAnswer {
    <# Hands over the answers that are waiting. True when none is left. Handing over the same one twice is safe: the sender knows it by its time. #>
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][string]$Folder)
    $left = @(foreach ($a in @(Get-TdProp $State 'unsentAnswers' @())) { try { Write-TdDrop -Folder $Folder -State $a -Event $a } catch { $a } })
    $State | Add-Member -NotePropertyName unsentAnswers -NotePropertyValue $left -Force
    -not $left.Count
}

$script:OpenError = ''
function Start-TdStoreApp {
    <# Asks Windows itself to start a Store app. Works before the app's link is ready. Gives back '' or the error code. #>
    param([string]$AppId)
    if (-not ('Touchdown.StoreApp' -as [type])) {
        Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices;
namespace Touchdown {
  [ComImport, Guid("2e941141-7f97-4756-ba1d-9decde894a3d"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IActivate { [PreserveSig] int ActivateApplication([MarshalAs(UnmanagedType.LPWStr)] string id, [MarshalAs(UnmanagedType.LPWStr)] string args, int options, out uint pid); }
  [ComImport, Guid("45BA127D-10A8-46EA-8AB7-56EA9078943C")] class Manager { }
  public static class StoreApp { public static int Start(string id) { uint pid; return ((IActivate)new Manager()).ActivateApplication(id, null, 0, out pid); } }
}'
    }
    try { $hr = [Touchdown.StoreApp]::Start($AppId); if ($hr -lt 0) { '0x{0:X8}' -f $hr } else { '' } } catch { $_.Exception.GetBaseException().Message }
}

function Get-TdOpenWait {
    <# Seconds until opening something for the person is tried again. -1 means stop. #>
    param([int]$Tries, [bool]$Opened)
    if ($Opened) { if ($Tries -ge 10) { -1 } else { 60 } }          # Windows said yes: give the app time to load
    elseif ($Tries -ge 40) { -1 } else { 15 }
}

function Open-TdFix {
    <# Opens the first target that exists. Links are handed to Windows as they are. #>
    param([Parameter(Mandatory)]$Fix)
    $script:OpenError = ''
    foreach ($t in @($Fix.open)) {
        $p = [Environment]::ExpandEnvironmentVariables($t)
        if ($p -match '^shell:AppsFolder\\(.+!.+)$') { $script:OpenError = Start-TdStoreApp $Matches[1]; if (-not $script:OpenError) { return $true }; continue }
        $isLink = $p -match '^[a-z][a-z0-9+.-]+:' -and $p -notmatch '^[A-Za-z]:\\'
        if (-not $isLink -and -not (Test-Path -LiteralPath $p)) { continue }
        $a = @{ FilePath = $p }
        if (Get-TdProp $Fix 'arguments') { $a.ArgumentList = $Fix.arguments }
        try { Start-Process @a -ErrorAction Stop; return $true } catch { $script:OpenError = $_.Exception.GetBaseException().Message }
    }
    $false
}
