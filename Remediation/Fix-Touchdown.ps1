# Intune Remediation, fix script. Run as SYSTEM, 64-bit.
# Starts the checklist again from the beginning for whoever is signed in.
$key  = 'HKLM:\SOFTWARE\Touchdown'
$root = "$env:ProgramData\Touchdown"
try {
    $tasks = @(Get-ScheduledTask -TaskPath '\Touchdown\' -TaskName 'Touchdown*' -ErrorAction SilentlyContinue)
    if ($tasks.Count -lt 2 -or -not (Test-Path "$root\Start-Touchdown.ps1")) {
        # The files are gone. Clear the marker so Intune sees it missing and installs it again.
        # The reset token stays so everyone starts over.
        Set-ItemProperty $key -Name ResetToken -Value ([guid]::NewGuid().ToString()) -ErrorAction Stop
        Remove-ItemProperty $key -Name Version, Status -ErrorAction SilentlyContinue
        'Marked for reinstall. Intune will put it back at its next app check.'; exit 0
    }
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -match [regex]::Escape("$root\") + '(Start|Send)-Touchdown\.ps1' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Remove-Item "$root\Private\Runs\*.json" -Force -ErrorAction SilentlyContinue
    Set-ItemProperty $key -Name ResetToken -Value ([guid]::NewGuid().ToString()) -ErrorAction Stop
    Set-ItemProperty $key -Name Status -Value 'Installed'
    Set-ItemProperty $key -Name InstalledUtc -Value ([DateTime]::UtcNow.ToString('o'))
    $tasks | Start-ScheduledTask
    'Restarted.'; exit 0
} catch { "Could not restart: $($_.Exception.Message)"; exit 1 }
