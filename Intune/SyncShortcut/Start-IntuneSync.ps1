# Runs as SYSTEM. Starts the same sync Windows uses when Intune asks a computer to check in.
$ErrorActionPreference = 'Stop'
$tasks = @(Get-ScheduledTask -TaskPath '\Microsoft\Windows\EnterpriseMgmt\*' -ErrorAction SilentlyContinue)
$sync  = @($tasks | Where-Object TaskName -eq 'PushLaunch')
if (-not $sync.Count) { $sync = @($tasks | Where-Object TaskName -like 'Schedule #3*') }
if (-not $sync.Count) { exit 2 }          # this computer is not in Intune
$sync | Start-ScheduledTask
