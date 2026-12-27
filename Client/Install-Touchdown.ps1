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
function Set-TdAcl {
    # Replaces the whole permission list. Each rule: who, rights, what it applies to.
    param([string]$Path, [object[]]$Rules)
    $acl = New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true, $false)
    $acl.SetOwner((New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-544'))
    $base = @(, @('S-1-5-18', 'FullControl', 'All')) + @(, @('S-1-5-32-544', 'FullControl', 'All'))
    foreach ($r in $base + $Rules) {
        $inherit = if ($r[2] -eq 'All') { 'ContainerInherit, ObjectInherit' } else { 'None' }
        $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule (New-Object Security.Principal.SecurityIdentifier $r[0]), $r[1], $inherit, 'None', 'Allow'))
    }
    [IO.Directory]::SetAccessControl($Path, $acl)
}

try {
    if ($Uninstall) {
        Remove-TdTask; Stop-TdProcess
        if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        if (Test-Path $marker) { Remove-Item $marker -Recurse -Force }
        exit 0
    }

    if ($Cleanup) {
        # Called by the sender itself, so it must not stop running processes.
        Remove-TdTask
        Get-ChildItem -LiteralPath $root -Force | Where-Object { $_.Name -ne 'Logs' } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        return
    }

    $config = Get-Content -LiteralPath "$PSScriptRoot\touchdown.json" -Raw -Encoding UTF8 | ConvertFrom-Json

    . "$PSScriptRoot\Touchdown.Checks.ps1"
    $was = Get-ItemProperty $marker -ErrorAction SilentlyContinue
    # Intune can still run an older script after a newer app. The version we note never goes down, or Intune would install the app again.
    $note = if (Test-TdNewer (Get-TdProp $was 'Version') $config.version) { $was.Version } else { $config.version }

    # Already done here, and this is only a new version: note the version and leave the person alone.
    if ($config.runFor -eq 'firstUser' -and $was -and (Get-TdProp $was 'Status') -eq 'completed') {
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
        Write-Output 'Skipped: this computer is already in use.'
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
    Set-ItemProperty $marker -Name NewDevice -Value 1
    Set-ItemProperty $marker -Name InstalledBy -Value $InstalledBy

    # Intune can run this again right after someone signs in. If this exact version is already here, leave it alone:
    # installing again would close the window in the middle of helping them. Also when someone before them has finished.
    if ($step -eq 'same') {
        Start-ScheduledTask -TaskPath $taskPath -TaskName $tasks[1] -ErrorAction SilentlyContinue          # does nothing if it is already running
        Write-Output "Touchdown $($config.version) is already installed. Nothing changed."
        exit 0
    }
    Remove-TdTask; Stop-TdProcess

    # Any user can create folders in ProgramData. Make sure nobody got here first with a trick folder.
    $admins = 'S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'
    foreach ($d in @($root)) {
        $item = Get-Item -LiteralPath $d -Force -ErrorAction SilentlyContinue
        if ($item) {
            $owner = $item.GetAccessControl().GetOwner([Security.Principal.SecurityIdentifier]).Value
            $isLink = [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint)
            if ($isLink) { [IO.Directory]::Delete($d) }                                   # removes the link, not what it points to
            elseif ($owner -notin $admins) { Rename-Item -LiteralPath $d -NewName "$(Split-Path $d -Leaf).untrusted-$(Get-Date -Format yyyyMMddHHmmss)" }
        }
        if (-not (Test-Path -LiteralPath $d)) {
            [void](New-Item -ItemType Directory -Path $d)
            Set-TdAcl $d @(, @('S-1-5-32-545', 'ReadAndExecute', 'All'))
        }
    }
    # An update replaces the program files but keeps logs and unsent reports.
    Get-ChildItem -LiteralPath $root -Force | Where-Object { $_.Name -notin 'Logs', 'Private', 'Drop' } | Remove-Item -Recurse -Force
    foreach ($n in 'Logs', 'Private', 'Drop') { if (-not (Test-Path -LiteralPath "$root\$n")) { [void](New-Item -ItemType Directory -Path "$root\$n") } }

    Set-TdAcl $root           @(, @('S-1-5-32-545', 'ReadAndExecute', 'All'))          # users: read
    Set-TdAcl "$root\Logs"    @(, @('S-1-5-32-545', 'ReadAndExecute', 'All'))          # users: read
    Set-TdAcl "$root\Private" @()                                                      # users: nothing
    Set-TdAcl "$root\Drop"    @(, @('S-1-5-32-545', 'CreateFiles, Traverse, ReadAttributes, Synchronize', 'Here'))   # users: post only

    foreach ($f in $files) {
        Copy-Item -LiteralPath "$PSScriptRoot\$f" -Destination $root -Force
    }
    if (Test-Path -LiteralPath "$PSScriptRoot\logo.png") { Copy-Item -LiteralPath "$PSScriptRoot\logo.png" -Destination $root -Force }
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
    $sender = @{
        TaskName = $tasks[1]; TaskPath = $taskPath; Force = $true
        Action = New-ScheduledTaskAction -Execute $ps -Argument "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy $policy -File `"$root\Send-Touchdown.ps1`""
        Trigger = @((New-ScheduledTaskTrigger -AtStartup), (New-ScheduledTaskTrigger -AtLogOn), (New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 15)))
        Principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
        Settings = New-ScheduledTaskSettingsSet @common -MultipleInstances IgnoreNew
    }
    [void](Register-ScheduledTask @window); [void](Register-ScheduledTask @sender)

    # Start now. The sender reports during the Windows setup screens. The window closes itself if nobody has signed in yet,
    # and waits for the desktop if someone has.
    foreach ($t in $tasks) { Start-ScheduledTask -TaskPath $taskPath -TaskName $t -ErrorAction SilentlyContinue }

    # Written last: Intune reads Version to decide the install worked.
    Set-ItemProperty $marker -Name Status -Value 'Installed'
    Set-ItemProperty $marker -Name InstalledUtc -Value ([DateTime]::UtcNow.ToString('o'))
    Remove-ItemProperty $marker -Name FinishedUtc, User -ErrorAction SilentlyContinue
    Set-ItemProperty $marker -Name Version -Value $config.version
    exit 0
} catch {
    Write-Output "Touchdown install failed: $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))"
    exit 1
}
