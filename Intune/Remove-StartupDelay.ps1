# Turns off the wait Windows adds before startup programs, so Company Portal opens sooner.
# From Rudy Ooms: https://patchmypc.com/blog/launching-the-company-portal-automatically-after-autopilot/
# Intune: run with the signed-in person's account, 64-bit.
$key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize'
if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
Set-ItemProperty -Path $key -Name WaitForIdleState -Value 0 -Type DWord
Set-ItemProperty -Path $key -Name StartupDelayInMSec -Value 0 -Type DWord
