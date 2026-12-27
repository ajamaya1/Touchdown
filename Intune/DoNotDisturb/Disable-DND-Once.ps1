<#
.SYNOPSIS
    Install a logon task that disables Do Not Disturb once per user on this PC.
.EXAMPLE
    .\Disable-DND-Once.ps1
    # Run as SYSTEM or an elevated administrator to install.
.EXAMPLE
    .\Disable-DND-Once.ps1 -RunOnce
    # Run as the interactive user to test the payload directly.
.EXAMPLE
    .\Disable-DND-Once.ps1 -Uninstall
    # Remove the task and installed script, but keep user markers and logs.
.NOTES
    Experimental Autopilot lab script. Uses the COM interop from Test-DND-v2.ps1
    (manual profile change tested by the user). Automatic rule clearing and
    scheduled task execution during OOBE have not been verified.
    COM layout adapted from Rafael Rivera's published MIT-licensed IDL:
    https://gist.github.com/riverar/085d98ffb1343e92225a10817109b2e3
    Does not directly modify CloudStore or restart Explorer/services.
    The task remains registered for other users. It starts as soon as the person
    signs in, while the setup screens are still up, so it can be off before the
    desktop shows. It looks again until 2 minutes after the desktop, in case
    Windows turns it back on. After that it never runs again for that person,
    so it does not override their choice. If it fails, up to 3 sign-ins try.
    A separate Shell quiet-time restriction might remain active.
#>
#requires -Version 5.1
[CmdletBinding(DefaultParameterSetName='Install')]
param(
    [Parameter(Mandatory=$true, ParameterSetName='User')]
    [switch]$RunOnce,
    [Parameter(Mandatory=$true, ParameterSetName='Remove')]
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$taskName = 'Autopilot - Disable Do Not Disturb Once'
$marker = 'HKCU:\Software\AutopilotDND'
$programFiles = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
$installDir = Join-Path $programFiles 'AutopilotDND'
$installedScript = Join-Path $installDir 'Disable-DND-Once.ps1'
$library = Join-Path $installDir 'Dnd.dll'
$build = $false
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$sessionId = [Diagnostics.Process]::GetCurrentProcess().SessionId

function Initialize-DndInterop {
    if (-not ('DndTestV2.Controller' -as [type])) {
        if (-not $build -and (Test-Path -LiteralPath $library)) { try { Add-Type -LiteralPath $library; return } catch { } }
        $out = if ($build) { @{ OutputAssembly = $library; OutputType = 'Library' } } else { @{} }
        Add-Type @out -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace DndTestV2 {
    // Vtable order follows the published IDL, including unused slots.
    [ComImport, Guid("6BFF4732-81EC-4FFB-AE67-B6C1BC29631F"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IQuietHoursSettings {
        [PreserveSig] int GetUserSelectedProfile(out IntPtr profile);
        [PreserveSig] int SetUserSelectedProfile([MarshalAs(UnmanagedType.LPWStr)] string profile);
        [PreserveSig] int GetProfile([MarshalAs(UnmanagedType.LPWStr)] string profile, out IntPtr result);
        [PreserveSig] int GetAllProfileData(IntPtr count, IntPtr data);
        [PreserveSig] int GetDisplayNameForProfile([MarshalAs(UnmanagedType.LPWStr)] string profile, out IntPtr name);
        [PreserveSig] int GetQuietMomentsManager([MarshalAs(UnmanagedType.Interface)] out IQuietMomentsManager manager);
        [PreserveSig] int GetOffProfileId(out IntPtr profile);
        [PreserveSig] int GetActiveQuietMomentProfile(out IntPtr profile);
        [PreserveSig] int SetActiveQuietMomentProfile([MarshalAs(UnmanagedType.LPWStr)] string profile);
        [PreserveSig] int GetActiveProfile(out IntPtr profile);
    }

    [ComImport, Guid("B0217783-87B7-422C-B902-5C148C14F150"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IQuietMomentsManager {
        [PreserveSig] int GetAllQuietMomentModes(out uint count, out IntPtr modes);
        [PreserveSig] int GetQuietMoment(uint id, out IntPtr moment);
        [PreserveSig] int TurnOffCurrentlyActiveQuietMoment();
        [PreserveSig] int GetActiveQuietMoment(out uint id);
    }

    public sealed class Controller : IDisposable {
        private IQuietHoursSettings settings;

        private Controller(IQuietHoursSettings settings) {
            this.settings = settings;
        }

        public void Dispose() {
            if (settings != null) {
                Marshal.ReleaseComObject(settings);
                settings = null;
            }
        }
        [DllImport("ole32.dll", ExactSpelling = true)]
        private static extern int CoCreateInstance(ref Guid clsid, IntPtr outer,
            uint context, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] out IQuietHoursSettings settings);

        [DllImport("shell32.dll", ExactSpelling = true)]
        private static extern int SHQueryUserNotificationState(out int state);

        public static Controller Connect() {
            Guid clsid = new Guid("F53321FA-34F8-4B7F-B9A3-361877CB94CF");
            Guid iid = typeof(IQuietHoursSettings).GUID;
            IQuietHoursSettings settings;
            int hr = CoCreateInstance(ref clsid, IntPtr.Zero, 4, ref iid, out settings); // CLSCTX_LOCAL_SERVER
            Marshal.ThrowExceptionForHR(hr);
            if (settings == null) throw new InvalidOperationException("COM returned no settings interface.");
            return new Controller(settings);
        }

        private static string Hex(int hr) { return "0x" + hr.ToString("X8"); }

        private static string ReadString(int hr, IntPtr ptr) {
            try {
                if (hr != 0) return "HRESULT " + Hex(hr);
                return ptr == IntPtr.Zero ? "(none)" : Marshal.PtrToStringUni(ptr);
            } finally {
                if (ptr != IntPtr.Zero) Marshal.FreeCoTaskMem(ptr);
            }
        }

        public static string Selected(Controller c) {
            IntPtr p; int hr = c.settings.GetUserSelectedProfile(out p); return ReadString(hr, p);
        }
        public static string Active(Controller c) {
            IntPtr p; int hr = c.settings.GetActiveProfile(out p); return ReadString(hr, p);
        }
        public static string MomentProfile(Controller c) {
            IntPtr p; int hr = c.settings.GetActiveQuietMomentProfile(out p); return ReadString(hr, p);
        }
        public static string MomentId(Controller c) {
            IQuietMomentsManager m;
            int hr = c.settings.GetQuietMomentsManager(out m);
            if (hr != 0 || m == null) return "Manager HRESULT " + Hex(hr);
            try {
                uint id;
                hr = m.GetActiveQuietMoment(out id);
                return hr == 0 ? id.ToString() : "HRESULT " + Hex(hr);
            } finally { Marshal.ReleaseComObject(m); }
        }
        public static string SetProfile(Controller c, bool on) {
            string target = on ? "Microsoft.QuietHoursProfile.PriorityOnly" : "Microsoft.QuietHoursProfile.Unrestricted";
            int hr = c.settings.SetUserSelectedProfile(target);
            Marshal.ThrowExceptionForHR(hr);
            return Hex(hr);
        }
        public static string ClearMoment(Controller c) {
            IQuietMomentsManager m;
            int hr = c.settings.GetQuietMomentsManager(out m);
            Marshal.ThrowExceptionForHR(hr);
            if (m == null) throw new InvalidOperationException("No Quiet Moments manager returned.");
            try {
                hr = m.TurnOffCurrentlyActiveQuietMoment();
                Marshal.ThrowExceptionForHR(hr);
                return Hex(hr);
            } finally { Marshal.ReleaseComObject(m); }
        }
        public static string ShellState() {
            int state;
            int hr = SHQueryUserNotificationState(out state);
            if (hr != 0) return "HRESULT " + Hex(hr);
            string[] names = { "Unknown", "QUNS_NOT_PRESENT", "QUNS_BUSY", "QUNS_RUNNING_D3D_FULL_SCREEN",
                "QUNS_PRESENTATION_MODE", "QUNS_ACCEPTS_NOTIFICATIONS", "QUNS_QUIET_TIME", "QUNS_APP" };
            return (state > 0 && state < names.Length ? names[state] : "Unknown") + " (" + state + ")";
        }
    }
}
'@
    }
}

if (-not $RunOnce) {
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not ($identity.IsSystem -or $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))) {
        throw 'Install or uninstall using SYSTEM or an elevated administrator.'
    }
    if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
        throw 'Run the installer using 64-bit Windows PowerShell.'
    }
    if ($Uninstall) {
        if (Get-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction SilentlyContinue) {
            Unregister-ScheduledTask -TaskName $taskName -TaskPath '\' -Confirm:$false
        }
        if (Test-Path -LiteralPath $installedScript) { Remove-Item -LiteralPath $installedScript -Force }
        Write-Output 'Task and installed script removed. Per-user markers and logs retained.'
        return
    }
    if (-not $PSCommandPath -or -not (Test-Path -LiteralPath $PSCommandPath -PathType Leaf)) {
        throw 'Run this installer from a saved .ps1 file.'
    }
    # Store executable content in Program Files, not a user-writable directory.
    New-Item -Path $installDir -ItemType Directory -Force | Out-Null
    if ($PSCommandPath -ne $installedScript) {
        Copy-Item -LiteralPath $PSCommandPath -Destination $installedScript -Force
    }
    # Prepare the code now, during device setup. Doing it at the first sign-in is slow.
    try { $build = $true; Remove-Item -LiteralPath $library -Force -ErrorAction SilentlyContinue; Initialize-DndInterop } catch { Write-Output "Will prepare at sign-in instead: $($_.Exception.Message)" }
    $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments = '-NoLogo -NoProfile -NonInteractive -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -RunOnce' -f $installedScript
    # Start it without a window. "-WindowStyle Hidden" alone leaves a blank PowerShell window on screen while a slow computer loads it.
    $action = New-ScheduledTaskAction -Execute (Join-Path $env:SystemRoot 'System32\conhost.exe') -Argument ('--headless "{0}" {1}' -f $exe, $arguments) -WorkingDirectory $installDir
    $trigger = New-ScheduledTaskTrigger -AtLogOn
    # Builtin Users group activation: run with the signing-in user's token.
    # Group SID is language independent. No stored credentials or elevation.
    $taskPrincipal = New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-545' -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances Parallel -Priority 4 -ExecutionTimeLimit (New-TimeSpan -Hours 3)          # 4 = normal speed. The default makes Windows run it last on a busy computer.
    Register-ScheduledTask -TaskName $taskName -TaskPath '\' -Action $action -Trigger $trigger -Principal $taskPrincipal -Settings $settings -Description 'Disable DND once per interactive user profile. Later logons only check the HKCU marker.' -Force | Out-Null
    Write-Output "Registered: $taskName. Sign out and sign in to test."
    return
}

# From this point on the script must run as the interactive user, not SYSTEM.
$account = ($identity.Name -split '\\')[-1]
if ($sessionId -eq 0 -or $identity.User.Value -in @('S-1-5-18','S-1-5-19','S-1-5-20') -or $account -match '^(defaultuser\d*|defaultaccount|wdagutilityaccount|dwm-\d+|umfd-\d+)$') {
    Write-Output 'Skipping SYSTEM, service or temporary OOBE account.'
    return
}
$began = Get-Date
function Test-DndFinished {
    $m = Get-ItemProperty -LiteralPath $marker -ErrorAction SilentlyContinue
    [bool]($m -and ($m.CompletedAt -and $m.Status -eq 'ProfileOff' -or $m.Runs -ge 3))
}
if (Test-DndFinished) { return }

$logDir = Join-Path $env:LOCALAPPDATA 'AutopilotDND'
New-Item -Path $logDir -ItemType Directory -Force | Out-Null
$logFile = Join-Path $logDir 'Disable-DND-Once.log'
$trace = {          # one line the way CMTrace reads it
    param([string]$File, [string]$Text, [int]$Type = 1)
    $t = Get-Date; $inv = [Globalization.CultureInfo]::InvariantCulture; $bias = (-[TimeZoneInfo]::Local.GetUtcOffset($t).TotalMinutes).ToString('+000;-000;+000', $inv)
    [IO.File]::AppendAllText($File, ('<![LOG[{0}]LOG]!><time="{1}{2}" date="{3}" component="DoNotDisturb" context="" type="{4}" thread="{5}" file="">' -f $Text, $t.ToString('HH:mm:ss.fff', $inv), $bias, $t.ToString('MM-dd-yyyy', $inv), $Type, $PID) + "`r`n")
}
function Write-DndLog([string]$Message) {
    $line = '{0} | {1} | Session {2} | {3}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $identity.Name, $sessionId, $Message
    & $trace $logFile $Message $(if ($Message -match '^(Error|Gave up)') { 3 } elseif ($Message -match '^Try ') { 2 } else { 1 })
    Write-Host $line
}

# A lock also prevents two simultaneous sessions from changing the same profile.
try {
    $lock = [IO.File]::Open((Join-Path $logDir 'RunOnce.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
} catch [System.IO.IOException] {
    Write-Output 'Another instance is active or the lock is unavailable.'
    return
}

# What turns it off. It runs on its own thread, because right after a first sign-in Windows may not answer for minutes.
$work = {
    param($Marker, $LogFile, [bool]$Again, [string]$Trace)
    $ErrorActionPreference = 'Stop'
    $off = 'Microsoft.QuietHoursProfile.Unrestricted'
    $restricted = @('Microsoft.QuietHoursProfile.PriorityOnly', 'Microsoft.QuietHoursProfile.AlarmsOnly')
    function Set-Step([string]$Text) {
        Set-ItemProperty -LiteralPath $Marker -Name Step -Value $Text
        & ([scriptblock]::Create($Trace)) $LogFile $Text
    }
    function Get-DndState($Controller) {
        $selected = [DndTestV2.Controller]::Selected($Controller)
        $active = [DndTestV2.Controller]::Active($Controller)
        if ($selected -notin (@($off) + $restricted) -or $active -notin (@($off) + $restricted)) { throw "Unknown profile: Selected=$selected; Active=$active" }
        $s = [pscustomobject]@{ Selected = $selected; Active = $active; Moment = [DndTestV2.Controller]::MomentProfile($Controller); MomentId = [DndTestV2.Controller]::MomentId($Controller); Shell = [DndTestV2.Controller]::ShellState() }
        $s | Add-Member -NotePropertyName Text -NotePropertyValue ("chosen $($s.Selected), active $($s.Active), automatic $(if ($s.Moment) { $s.Moment } else { 'none' }), $($s.Shell)" -replace 'Microsoft\.QuietHoursProfile\.')
        $s
    }
    $controller = $null
    try {
        if (-not $Again) { Set-Step 'asking Windows for the setting' }
        $controller = [DndTestV2.Controller]::Connect()
        if (-not $Again) { Set-Step 'reading it' }
        $before = Get-DndState $controller
        if ($Again) {
            if ($before.Selected -eq $off -and $before.Active -in $restricted) {
                Set-Step "Windows turned it back on ($($before.Text)). Turning it off again"
                [void][DndTestV2.Controller]::ClearMoment($controller); Start-Sleep -Seconds 2
                $now = Get-DndState $controller; if ($now.Active -ne $off) { throw "Still on. $($now.Text)" }
            }
            return
        }
        Set-ItemProperty -LiteralPath $Marker -Name Before -Value $before.Text
        if ($before.Selected -in $restricted) {
            Set-Step 'switching it off'
            [void][DndTestV2.Controller]::SetProfile($controller, $false); Start-Sleep -Seconds 2
        }
        $current = Get-DndState $controller
        # Lab behavior: clear an active automatic rule if it is still restricting notifications.
        if ($current.Active -in $restricted) {
            Set-Step "clearing the automatic rule ($($current.MomentId))"
            [void][DndTestV2.Controller]::ClearMoment($controller); Start-Sleep -Seconds 2
        }
        Set-Step 'checking the result'
        $after = Get-DndState $controller
        Set-ItemProperty -LiteralPath $Marker -Name ShellState -Value $after.Shell
        Set-ItemProperty -LiteralPath $Marker -Name ActiveProfile -Value $after.Active
        if ($after.Selected -ne $off -or $after.Active -ne $off) { throw "Still on. $($after.Text)" }
        Set-Step "verified: $($after.Text)"
    } finally { if ($controller) { $controller.Dispose() } }
}

function Test-Desktop {          # the setup screens run in WWAHost, on top of everything
    $names = @(Get-Process -Name explorer, WWAHost -ErrorAction SilentlyContinue | Where-Object SessionId -eq $sessionId | ForEach-Object ProcessName)
    $names -contains 'explorer' -and $names -notcontains 'WWAHost'
}
function Set-Mark([string]$Name, $Value) { Set-ItemProperty -LiteralPath $marker -Name $Name -Value $Value }

$result = 1
try {
    if (Test-DndFinished) { return }          # finished in another session while we waited for the lock
    if (-not (Test-Path -LiteralPath $marker)) { New-Item -Path $marker -Force | Out-Null }
    Set-Mark Runs (1 + [int](Get-ItemProperty -LiteralPath $marker).Runs)
    Set-Mark Step 'getting ready'; Set-Mark Status 'Started'; Set-Mark AttemptedAt ($began.ToString('o'))
    Write-DndLog "Started. Desktop showing: $(Test-Desktop)."
    Initialize-DndInterop

    $end = $began.AddMinutes(170); $desktop = $null; $offAt = $null; $try = 0; $why = ''
    while ((Get-Date) -lt $end) {
        if (-not $desktop -and (Test-Desktop)) { $desktop = Get-Date; Write-DndLog "The desktop is showing. Do Not Disturb already off: $(-not $result)." }
        $try++
        $ps = [PowerShell]::Create(); [void]$ps.AddScript($work.ToString()).AddArgument($marker).AddArgument($logFile).AddArgument([bool]$offAt).AddArgument($trace.ToString())
        $run = $ps.BeginInvoke()
        if ($run.AsyncWaitHandle.WaitOne([TimeSpan]::FromSeconds(60))) {
            try { [void]$ps.EndInvoke($run); $why = if ($ps.HadErrors) { "$($ps.Streams.Error[0])" } else { '' } } catch { $why = $_.Exception.GetBaseException().Message }
            $ps.Dispose()
        } else { $why = "Windows did not answer in 60 seconds while $((Get-ItemProperty -LiteralPath $marker).Step)" }
        if ($why) {
            $result = 1; Write-DndLog "Try ${try}: $why"; Set-Mark LastError $why
            if (-not $offAt) { Set-Mark Step "try $try did not work ($why)" }
        } else {
            $result = 0
            if (-not $offAt) {
                $offAt = Get-Date; $when = if (Test-Desktop) { 'after the desktop showed' } else { 'before the desktop showed' }
                Set-Mark When $when; Set-Mark Status 'ProfileOff'; Write-DndLog "Off, $when."
            }
        }
        # Stop 2 minutes after the desktop when it is off, or after 10 minutes of failing there.
        if ($desktop -and ((Get-Date) - $desktop).TotalMinutes -ge $(if ($result) { 10 } else { 2 })) { break }
        Start-Sleep -Seconds $(if ($result) { 5 } else { 10 })
    }
    Set-Mark Status $(if ($result) { 'Failed' } else { 'ProfileOff' })
    Set-Mark CompletedAt (Get-Date -Format o)
    Write-DndLog $(if ($result) { "Gave up: $why" } else { 'Finished. It stays off unless the person turns it on.' })
} catch {
    $result = 1
    Set-ItemProperty -LiteralPath $marker -Name LastError -Value $_.Exception.GetBaseException().Message -ErrorAction SilentlyContinue
    Set-ItemProperty -LiteralPath $marker -Name Status -Value 'Failed' -ErrorAction SilentlyContinue
    Write-DndLog ('Error: ' + $_.Exception.GetBaseException().Message)
} finally { $lock.Dispose() }
[Environment]::Exit($result)          # also ends a thread Windows never answered
