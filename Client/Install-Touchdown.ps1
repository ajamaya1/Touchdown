<#
  Install-Touchdown.ps1   (Intune runs this as SYSTEM)

  no switch    install or update
  -Uninstall   remove everything, including logs
  -AnyDevice   for testing: install even if this computer is already in use
  -InstalledBy app or script: how Intune delivered it, so Fix-Touchdown.ps1 knows if it can come back
  -Cleanup     what Touchdown does when finished: keep the logs and the "installed" marker, remove the rest
#>
[CmdletBinding()]
param([switch]$Uninstall, [switch]$Cleanup, [switch]$AnyDevice, [ValidateSet('app', 'script')][string]$InstalledBy = 'app')
$ErrorActionPreference = 'Stop'
$PSDefaultParameterValues['Get-CimInstance:OperationTimeoutSec'] = 30; $PSDefaultParameterValues['Invoke-CimMethod:OperationTimeoutSec'] = 30          # Windows sometimes never answers these

# Intune starts a 32-bit PowerShell. Switch to 64-bit so the registry marker lands in the right place.
if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    if ($Uninstall) { $a += '-Uninstall' }; if ($Cleanup) { $a += '-Cleanup' }; if ($AnyDevice) { $a += '-AnyDevice' }; $a += '-InstalledBy', $InstalledBy
    $p = Start-Process "$env:WINDIR\Sysnative\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $a -Wait -PassThru -WindowStyle Hidden
    exit $p.ExitCode
}

$root     = "$env:ProgramData\Touchdown"
$marker   = 'HKLM:\SOFTWARE\Touchdown'
$taskPath = '\Touchdown\'
$tasks    = 'Touchdown Window', 'Touchdown Sender'
$files    = 'Start-Touchdown.ps1', 'Send-Touchdown.ps1', 'Touchdown.Checks.ps1', 'Touchdown.Config.ps1', 'Touchdown.Sender.ps1', 'Touchdown.SetupLog.ps1', 'Touchdown.Window.ps1', 'Touchdown.xaml', 'Install-Touchdown.ps1', 'touchdown.json', 'touchdown.schema.json'

function Remove-TdTask {
    foreach ($t in $tasks) { Get-ScheduledTask -TaskPath $taskPath -TaskName $t -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false }
}
function Stop-TdProcess {
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match [regex]::Escape("$root\") + '(Start|Send)-Touchdown\.ps1' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}
$admins   = 'S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'      # SYSTEM, Administrators, Windows itself
function New-TdAcl {
    # A whole permission list. Each rule: who, rights, what it applies to.
    param([object[]]$Rules)
    $acl = New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true, $false)
    $acl.SetOwner((New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-544'))
    $base = @(, @('S-1-5-18', 'FullControl', 'All')) + @(, @('S-1-5-32-544', 'FullControl', 'All'))
    foreach ($r in $base + $Rules) {
        $inherit = if ($r[2] -eq 'All') { 'ContainerInherit, ObjectInherit' } else { 'None' }
        $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule (New-Object Security.Principal.SecurityIdentifier $r[0]), $r[1], $inherit, 'None', 'Allow'))
    }
    $acl
}
function Get-TdTrust {
    <# none: not there. link: points somewhere else. foreign: someone else made it. ok: ours. #>
    param([string]$Path, [string[]]$Owners = $admins)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue; if (-not $item) { return 'none' }
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { return 'link' }
    if ($item.GetAccessControl('Owner').GetOwner([Security.Principal.SecurityIdentifier]).Value -in $Owners) { 'ok' } else { 'foreign' }
}
function Move-TdForeign {
    <# Takes away what is not ours. A link goes, not what it points to. Anything else is moved next to the Touchdown folder, so nothing is lost. #>
    param([string]$Path, [string]$Trust, [string]$Aside)
    if ($Trust -eq 'link') { if ([IO.File]::GetAttributes($Path) -band [IO.FileAttributes]::Directory) { [IO.Directory]::Delete($Path) } else { [IO.File]::Delete($Path) } }
    else { Move-Item -LiteralPath $Path -Destination "$Aside.untrusted-$(Format-TdTime (Get-Date) 'yyyyMMddHHmmss')-$([guid]::NewGuid().ToString('N').Substring(0, 6))" -Force }
}
function Protect-TdFolder {
    <# Makes a folder and its permissions in one step, so there is no moment when someone else can get in. One that is there already has to be ours. #>
    param([string]$Path, [object[]]$Rules, [string]$Aside, [string[]]$Owners = $admins)
    $acl = New-TdAcl $Rules
    for ($i = 0; $i -lt 5; $i++) {
        $is = Get-TdTrust $Path $Owners
        if ($is -eq 'ok') { [IO.Directory]::SetAccessControl($Path, $acl); return }
        if ($is -ne 'none') { Move-TdForeign $Path $is $Aside }
        [void][IO.Directory]::CreateDirectory($Path, $acl)          # looked at again: someone can still have been first
    }
    throw "The folder $Path could not be made safe."
}
function Clear-TdForeign {
    <# Takes away everything inside a folder that someone else made. Does not look inside links. #>
    param([string]$Path, [string]$Aside, [string[]]$Owners = $admins)
    foreach ($x in @(Get-ChildItem -LiteralPath $Path -Force)) {
        $is = Get-TdTrust $x.FullName $Owners
        if ($is -in 'link', 'foreign') { Move-TdForeign $x.FullName $is $Aside } elseif ($is -eq 'ok' -and $x.PSIsContainer) { Clear-TdForeign $x.FullName $Aside $Owners }
    }
}
function Protect-TdRoot {
    <# The Touchdown folder and the ones inside it. Runs, reports that wait and logs stay. #>
    param([string]$Path, [string[]]$Owners = $admins)
    $read = @(, @('S-1-5-32-545', 'ReadAndExecute', 'All'))
    Protect-TdFolder $Path $read $Path $Owners                                       # users: read. First, so nobody can add anything below
    foreach ($n in 'Logs', 'Private', 'Private\Queue', 'Private\Runs') { Protect-TdFolder "$Path\$n" @() $Path $Owners }      # users: nothing. The logs have names and policy answers
    Protect-TdFolder "$Path\Drop" @(, @('S-1-5-32-545', 'CreateFiles, Traverse, ReadAttributes, Synchronize', 'Here')) $Path $Owners      # users: post only
    foreach ($n in 'Logs', 'Private') { Clear-TdForeign "$Path\$n" $Path $Owners }
}
function Protect-TdLogs {
    <# Older versions let everyone read the logs, and they stay after clean-up. #>
    param([string]$Path, [string[]]$Owners = $admins)
    if ((Get-TdTrust $Path $Owners) -eq 'ok' -and (Get-TdTrust "$Path\Logs" $Owners) -eq 'ok') { [IO.Directory]::SetAccessControl("$Path\Logs", (New-TdAcl @())) }
}

function Remove-TdTree {
    <# Deletes a folder and never goes through a link: of a link only the link itself goes. #>
    param([string]$Path)
    foreach ($x in @(Get-ChildItem -LiteralPath $Path -Force)) {
        if ($x.Attributes -band [IO.FileAttributes]::ReparsePoint) { Move-TdForeign $x.FullName 'link' } elseif ($x.PSIsContainer) { Remove-TdTree $x.FullName } else { Remove-Item -LiteralPath $x.FullName -Force }
    }
    [IO.Directory]::Delete($Path)
}
function Remove-TdRoot {
    <# Takes the Touchdown folder away, but only when it is ours. Says what was left, or nothing.
       People may add files to the folder Drop, so it is closed first, and there only notes of the window are deleted. #>
    param([string]$Path, [string[]]$Owners = $admins, [switch]$KeepLogs)
    $is = Get-TdTrust $Path $Owners; if ($is -eq 'none') { return }
    if ($is -eq 'link') { Move-TdForeign $Path 'link'; return "$Path was a link to another place. Only the link was removed." }
    if ($is -ne 'ok') { return "$Path was not made by Touchdown, so it was left alone." }
    Protect-TdRoot $Path $Owners; Protect-TdFolder "$Path\Drop" @() $Path $Owners
    Get-ChildItem -LiteralPath "$Path\Drop" -File -Force | Where-Object { $_.Name -match '^\d{19}-\d{6}-[0-9a-f]{8}\.json$' } | ForEach-Object { [IO.File]::Delete($_.FullName) }
    $left = @(try { [IO.Directory]::Delete("$Path\Drop") } catch { 'Drop' })          # only when it is empty
    foreach ($x in @(Get-ChildItem -LiteralPath $Path -Force | Where-Object { $_.Name -ne 'Drop' -and -not ($KeepLogs -and $_.Name -eq 'Logs') })) {
        try { if ($x.Attributes -band [IO.FileAttributes]::ReparsePoint) { Move-TdForeign $x.FullName 'link' } elseif ($x.PSIsContainer) { Remove-TdTree $x.FullName } else { Remove-Item -LiteralPath $x.FullName -Force -ErrorAction Stop } } catch { $left += $x.Name }
    }
    if (-not $KeepLogs -and -not $left.Count) { [IO.Directory]::Delete($Path) }
    if ($left.Count) { "Left in ${Path}: $($left -join ', ')." }
}
function Get-TdInstallLock {
    <# The app and the platform script can come at the same moment. The second one waits, 2 minutes at most, and then goes on anyway: nobody can stop an install by holding this. Windows lets go of it when the program ends. #>
    param([string]$Name = 'Global\Touchdown.Install', [int]$Seconds = 120)
    try { $m = New-Object Threading.Mutex $false, $Name } catch { return }
    try { if ($m.WaitOne($Seconds * 1000)) { return $m } } catch [Threading.AbandonedMutexException] { return $m }          # the other one stopped halfway
    $m.Dispose()
}

function Test-TdFollowing {
    <# Everybody is done and their windows are closed for good. The sender only still looks at what was open at the finish. A file that cannot be read, or a policy without an answer, is a no. #>
    param([string]$Path)
    try {
        $f = "$Path\touchdown.online.json"; if (-not (Test-Path -LiteralPath $f)) { $f = "$Path\touchdown.json" }; $c = [IO.File]::ReadAllText($f) | ConvertFrom-Json          # the one that is in use, not the new one
        $all = @(foreach ($f in [IO.Directory]::GetFiles("$Path\Private\Runs", '*.json')) { [IO.File]::ReadAllText($f) | ConvertFrom-Json }) | Where-Object { $_.sid -ne 'S-1-5-18' }          # that one is the computer itself
        $last = @($all | Group-Object sid | ForEach-Object { @($_.Group | Sort-Object { [string]$_.firstSeenUtc })[-1] })
        $last.Count -and -not @($last | Where-Object { $_.result -ne 'completed' -or -not $_.closedUtc -or ($c.accept -and -not $_.acceptedUtc) }).Count
    } catch { $false }
}
function Test-TdFinished {
    <# Set up, and tidied up or only being followed. While the policy still needs an answer, the program and its runs are here, and then an update goes on as usual. #>
    param($Config, $Was, [string]$Path)
    $Config.runFor -eq 'firstUser' -and (Get-TdProp $Was 'Status') -eq 'completed' -and (-not ((Test-Path -LiteralPath "$Path\Send-Touchdown.ps1") -and (Test-Path "$Path\Private\Runs\*.json")) -or (Test-TdFollowing $Path))
}
function Test-TdFirstTime {
    <# Nothing on this computer says Touchdown was here. Someone's old progress can still be, from before an uninstall. #>
    param($Was)
    -not (Get-TdProp $Was 'ResetToken') -and (Get-TdProp $Was 'Status') -notin 'Installed', 'completed', 'failed'
}
function Get-TdSignProblem {
    <# A good signature is not enough: this computer also has to trust the one who signed, or Windows would refuse to start the scripts. '' when all is well. #>
    param([string]$File, [string[]]$Trusted = @(Get-ChildItem Cert:\LocalMachine\TrustedPublisher -ErrorAction SilentlyContinue | ForEach-Object { $_.Thumbprint }))
    $s = Get-AuthenticodeSignature -LiteralPath $File
    if ($s.Status -ne 'Valid' -or $s.SignerCertificate.Thumbprint -in $Trusted) { return '' }
    "The scripts are signed by '$($s.SignerCertificate.GetNameInfo('SimpleName', $false))', and this computer does not trust that publisher yet. Add the signing certificate to Trusted Publishers with an Intune policy, then install again. Nothing was changed."
}

try {
    $lock = Get-TdInstallLock          # also when tidying up, so that never happens in the middle of an install
    if ($Uninstall) {
        Remove-TdTask; Stop-TdProcess
        $left = Remove-TdRoot $root; if ($left) { Write-Output $left }
        if (Test-Path $marker) { Remove-Item $marker -Recurse -Force }
        exit 0
    }

    if ($Cleanup) {
        # Called by the sender itself, so it must not stop running processes.
        Remove-TdTask; Remove-Item "$marker\Problems" -Recurse -Force -ErrorAction SilentlyContinue
        try { [void](Remove-TdRoot $root -KeepLogs) } catch { }
        return
    }

    $config = Get-Content -LiteralPath "$PSScriptRoot\touchdown.json" -Raw -Encoding UTF8 | ConvertFrom-Json

    . "$PSScriptRoot\Touchdown.Checks.ps1"
    $was = Get-ItemProperty $marker -ErrorAction SilentlyContinue
    # Intune can still run an older script after a newer app. The version we note never goes down, or Intune would install the app again.
    $note = if (Test-TdNewer (Get-TdProp $was 'Version') $config.version) { $was.Version } else { $config.version }

    try { Protect-TdLogs $root } catch { Write-Output "The logs could not be closed off: $($_.Exception.Message)" }

    # Already done here, and this is only a new version: note the version and leave the person alone.
    if (Test-TdFinished $config $was $root) {
        Set-ItemProperty $marker -Name Version -Value $note
        exit 0
    }

    # Brand-new computers only. Decided once and remembered. A computer already in use gets a note in the
    # registry, so Intune counts it as installed, and nothing else: no files, no tasks, no window.
    $accepted = (Get-TdProp $was 'NewDevice') -or (Get-TdProp $was 'ResetToken') -or (Get-TdProp $was 'Status') -eq 'Installed'
    if ((Get-TdProp $config 'newDevicesOnly' $true) -and -not $AnyDevice -and -not $accepted -and -not (Test-TdNewDevice)) {
        if (-not (Test-Path $marker)) { [void](New-Item $marker -Force) }
        Set-ItemProperty $marker -Name Status -Value 'skipped'
        Set-ItemProperty $marker -Name Version -Value $note
        Write-Output 'Skipped: this computer was already in use.'
        exit 0
    }
    # What is here already? An older script must not replace a newer Touchdown, unless that one is broken.
    $ready = @($tasks | Where-Object { Get-ScheduledTask -TaskPath $taskPath -TaskName $_ -ErrorAction SilentlyContinue })
    $step = Get-TdInstallStep $was $config.version ($ready.Count -eq $tasks.Count) $PSScriptRoot $root $files
    if ($step -eq 'newer') {
        Start-ScheduledTask -TaskPath $taskPath -TaskName $tasks[1] -ErrorAction SilentlyContinue          # does nothing if it is already running
        Write-Output "A newer Touchdown ($($was.Version)) is already installed. Nothing changed."
        exit 0
    }
    if (-not (Test-Path $marker)) { [void](New-Item $marker -Force) }
    if (Test-TdFirstTime $was) { Set-ItemProperty $marker -Name ResetToken -Value ([guid]::NewGuid().ToString()) }          # so progress from before an uninstall does not count
    Set-ItemProperty $marker -Name NewDevice -Value 1
    Set-ItemProperty $marker -Name InstalledBy -Value $InstalledBy

    # Intune can run this again right after someone signs in. If this exact version is already here, leave it alone:
    # installing again would close the window in the middle of helping them. Also when someone before them has finished.
    if ($step -eq 'same') {
        Start-ScheduledTask -TaskPath $taskPath -TaskName $tasks[1] -ErrorAction SilentlyContinue          # does nothing if it is already running
        Write-Output "Touchdown $($config.version) is already installed. Nothing changed."
        exit 0
    }
    $bad = Get-TdSignProblem "$PSScriptRoot\Start-Touchdown.ps1"; if ($bad) { throw $bad }          # before the old version is stopped
    Remove-TdTask; Stop-TdProcess

    # Any user can create folders in ProgramData. Make sure nobody got here first with a trick folder.
    Protect-TdRoot $root
    # An update replaces the program files but keeps logs and unsent reports.
    Get-ChildItem -LiteralPath $root -Force | Where-Object { $_.Name -notin 'Logs', 'Private', 'Drop' } | Remove-Item -Recurse -Force

    foreach ($f in $files) {
        Copy-Item -LiteralPath "$PSScriptRoot\$f" -Destination $root -Force
    }
    foreach ($p in 'logo.png', 'icon.png') { if (Test-Path -LiteralPath "$PSScriptRoot\$p") { Copy-Item -LiteralPath "$PSScriptRoot\$p" -Destination $root -Force } }
    if (Test-Path -LiteralPath "$PSScriptRoot\Checks") { Copy-Item -LiteralPath "$PSScriptRoot\Checks" -Destination $root -Recurse -Force }

    if (-not [Diagnostics.EventLog]::SourceExists('Touchdown')) { New-EventLog -LogName Application -Source Touchdown }

    # Signed scripts: Windows refuses to run them if anyone changes them.
    $policy = if ((Get-AuthenticodeSignature "$root\Start-Touchdown.ps1").Status -eq 'Valid') { 'AllSigned' } else { 'RemoteSigned' }
    $ps     = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
    $common = @{ AllowStartIfOnBatteries = $true; DontStopIfGoingOnBatteries = $true; ExecutionTimeLimit = [TimeSpan]::Zero; StartWhenAvailable = $true; Priority = 4 }      # tasks run at low priority unless told otherwise, which is slow at a first sign-in

    $window = @{
        TaskName = $tasks[0]; TaskPath = $taskPath; Force = $true
        Action = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\conhost.exe" -Argument "--headless `"$ps`" -NoProfile -STA -ExecutionPolicy $policy -File `"$root\Start-Touchdown.ps1`""
        Trigger = New-ScheduledTaskTrigger -AtLogOn
        Principal = New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-545' -RunLevel Limited
        Settings = New-ScheduledTaskSettingsSet @common -MultipleInstances Parallel
    }
    # The 15 minutes start a day ago. When the clock was ahead and is set right, a start of just now would lie in the future, and a stopped sender would wait for it.
    $sender = @{
        TaskName = $tasks[1]; TaskPath = $taskPath; Force = $true
        Action = New-ScheduledTaskAction -Execute $ps -Argument "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy $policy -File `"$root\Send-Touchdown.ps1`""
        Trigger = @((New-ScheduledTaskTrigger -AtStartup), (New-ScheduledTaskTrigger -AtLogOn), (New-ScheduledTaskTrigger -Once -At (Get-Date).AddDays(-1) -RepetitionInterval (New-TimeSpan -Minutes 15)))
        Principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
        Settings = New-ScheduledTaskSettingsSet @common -MultipleInstances IgnoreNew
    }
    [void](Register-ScheduledTask @window); [void](Register-ScheduledTask @sender)

    # Start now. The sender reports during the Windows setup screens. The window closes itself if nobody has signed in yet,
    # and waits for the desktop if someone has.
    foreach ($t in $tasks) { Start-ScheduledTask -TaskPath $taskPath -TaskName $t -ErrorAction SilentlyContinue }

    # Written last: Intune reads Version to decide the install worked.
    Remove-Item "$marker\Problems" -Recurse -Force -ErrorAction SilentlyContinue
    Set-ItemProperty $marker -Name InstalledUtc -Value ([DateTime]::UtcNow.ToString('o'))
    # Only the policy was left: still finished. The sender keeps the rest up to date.
    if ((Get-TdProp $was 'Status') -ne 'completed' -or -not (Test-Path "$root\Private\Runs\*.json")) { Set-ItemProperty $marker -Name Status -Value 'Installed'; Remove-ItemProperty $marker -Name FinishedUtc, User -ErrorAction SilentlyContinue }
    Set-ItemProperty $marker -Name Version -Value $config.version
    exit 0
} catch {
    Write-Output "Touchdown install failed: $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))"
    exit 1
}
