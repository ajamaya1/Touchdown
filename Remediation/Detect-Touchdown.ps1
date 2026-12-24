# Intune Remediation, detection script. Run as SYSTEM, 64-bit.
# Exit 1 = stuck, run the fix. Exit 0 = fine.
$StuckAfterHours = 4
$m = Get-ItemProperty 'HKLM:\SOFTWARE\Touchdown' -ErrorAction SilentlyContinue
if (-not $m)                      { 'Touchdown is not installed.'; exit 0 }
if ($m.Status -eq 'skipped')      { 'Skipped: this computer was already in use.'; exit 0 }
if ($m.Status -eq 'completed')    { "Finished $($m.FinishedUtc)."; exit 0 }
if ($m.Status -eq 'failed')       { "Gave up $($m.FinishedUtc)."; exit 1 }

$tasks = @(Get-ScheduledTask -TaskPath '\Touchdown\' -TaskName 'Touchdown*' -ErrorAction SilentlyContinue)
if ($tasks.Count -lt 2)           { 'A scheduled task is missing.'; exit 1 }
$hours = ((Get-Date) - ([DateTimeOffset]$m.InstalledUtc).LocalDateTime).TotalHours
if ($hours -gt $StuckAfterHours)  { "Not finished after $([int]$hours) hours."; exit 1 }
'In progress.'; exit 0
