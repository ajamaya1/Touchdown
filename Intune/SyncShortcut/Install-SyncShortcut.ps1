# Puts a "Sync with Intune" shortcut on everyone's desktop. Runs as SYSTEM. -Uninstall takes it all away again.
# Starting a sync needs admin rights, so a SYSTEM task does it, and ordinary people are only allowed to start that task.
param([switch]$Uninstall)
$ErrorActionPreference = 'Stop'
$version  = '1.0.0'
$folder   = "$env:ProgramFiles\IntuneSync"
$shortcut = Join-Path ([Environment]::GetFolderPath('CommonDesktopDirectory')) 'Sync with Intune.lnk'
$key      = 'HKLM:\SOFTWARE\IntuneSyncShortcut'
$taskName = 'Intune Sync Now'
try {
    if ($Uninstall) {
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $shortcut, $folder, $key -Recurse -Force -ErrorAction SilentlyContinue
        exit 0
    }
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    Copy-Item "$PSScriptRoot\Start-IntuneSync.ps1", "$PSScriptRoot\Sync with Intune.cmd" $folder -Force

    $action = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$folder\Start-IntuneSync.ps1`""
    $who    = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
    $set    = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
    Register-ScheduledTask -TaskName $taskName -Action $action -Principal $who -Settings $set -Force | Out-Null
    $svc = New-Object -ComObject Schedule.Service; $svc.Connect()
    $svc.GetFolder('\').GetTask($taskName).SetSecurityDescriptor('D:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;GRGX;;;BU)', 0)     # people may see and start it, not change it

    $s = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
    $s.TargetPath = "$folder\Sync with Intune.cmd"
    $s.WorkingDirectory = $folder
    $s.Description = 'Get the latest apps and settings from work'
    $s.IconLocation = "$env:WINDIR\System32\shell32.dll,238"
    $s.Save()
    New-Item -Path $key -Force | Out-Null
    Set-ItemProperty -Path $key -Name Version -Value $version
} catch { Write-Output "Failed: $($_.Exception.Message)"; exit 1 }
