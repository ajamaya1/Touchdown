# Opens Company Portal once for each person, at their first sign-in.
# Based on Rudy Ooms' method: https://patchmypc.com/blog/launching-the-company-portal-automatically-after-autopilot/
# Changed from the original: it waits until Company Portal is ready before opening it. Also, the launcher lives in Program Files, not C:\Scripts, because ordinary users can change files in C:\Scripts.
# Intune: run as SYSTEM, 64-bit.
$ErrorActionPreference = 'Stop'
$folder   = 'C:\Program Files\CompanyPortalLauncher'
$launcher = "$folder\LaunchCompanyPortal.ps1"
$shortcut = 'C:\ProgramData\Microsoft\Windows\Start Menu\Programs\StartUp\LaunchCompanyPortal.lnk'
$code = @"
`$key = 'HKCU:\Software\CompanyPortalLauncher'
if (-not (Get-ItemProperty -Path `$key -Name Launched -ErrorAction SilentlyContinue)) {
    # At a first sign-in Windows can take a few minutes to get Company Portal ready for this person, and opening it can fail at first.
    # Keep trying for up to 15 minutes, until it is really open.
    `$me = [Diagnostics.Process]::GetCurrentProcess().SessionId; `$app = `$null; `$end = (Get-Date).AddMinutes(15); `$next = Get-Date
    while (-not (`$open = Get-Process -Name CompanyPortal -ErrorAction SilentlyContinue | Where-Object SessionId -eq `$me) -and (Get-Date) -lt `$end) {
        if (-not `$app) { `$app = Get-AppxPackage -Name Microsoft.CompanyPortal | Where-Object Status -eq 'Ok' | Select-Object -First 1 }
        if (`$app -and (Get-Date) -ge `$next) { Start-Process explorer.exe "shell:AppsFolder\`$(`$app.PackageFamilyName)!App"; `$next = (Get-Date).AddSeconds(45) }
        Start-Sleep -Seconds 3
    }
    if (-not `$open) { exit }          # still not open: try again at the next sign-in
    if (-not (Test-Path `$key)) { New-Item -Path `$key -Force | Out-Null }
    Set-ItemProperty -Path `$key -Name Launched -Value 'True'
}
"@
try {
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    Set-Content -Path $launcher -Value $code -Force
    $s = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
    $s.TargetPath = "$env:WINDIR\System32\conhost.exe"     # starts it without a window
    $s.Arguments = "--headless `"$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe`" -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$launcher`""
    $s.WorkingDirectory = $folder
    $s.Save()
    Write-Host 'Company Portal will open at the first sign-in.'
} catch { Write-Host "Failed: $($_.Exception.Message)"; exit 1 }
