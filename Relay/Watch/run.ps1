# Every 15 minutes: is there history or a message that could not be delivered? The live page shows the answer.
# Then take a small batch of old runs off the live page.
param($Timer)
Import-Module Touchdown.Relay
Update-TdTrouble
try { $n = Remove-TdOldRun; if ($n) { Write-Host "Removed $n old run(s)." } } catch { Write-Error -ErrorAction Continue "Old runs could not be removed: $($_.Exception.Message)" }
