# Every 15 minutes: is a daily summary due? If so, it goes in the notify queue, and Notify sends it.
# The hour is in local time, so the clock is checked here and not in the schedule. An error waits for the next turn.
param($Timer)
Import-Module Touchdown.Relay
try { $n = Start-TdDailyReport; if ($n) { Write-Host "Queued $n daily summary message(s)." } } catch { Write-Error -ErrorAction Continue "The daily summary could not be queued: $($_.Exception.Message)" }
