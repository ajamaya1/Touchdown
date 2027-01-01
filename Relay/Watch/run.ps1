# Every 15 minutes: is Touchdown itself healthy? The live page shows the answer.
# Then an alert for each setup that went silent, and a small batch of old runs is taken off the live page.
# Each part stands on its own: when one fails, the others still run.
param($Timer)
Import-Module Touchdown.Relay
if ($v = Get-TdCodeText) { Write-Host $v }          # Setup's check reads this in the log
try { Update-TdTrouble } catch { Write-Error -ErrorAction Continue "The health of the relay could not be checked: $($_.Exception.Message)" }
try { $n = Send-TdQuietAlert; if ($n) { Write-Host "Queued $n quiet alert(s)." } } catch { Write-Error -ErrorAction Continue "Silent setups could not be looked for: $($_.Exception.Message)" }
try { $n = Remove-TdOldRun; if ($n) { Write-Host "Removed $n old run(s)." } } catch { Write-Error -ErrorAction Continue "Old runs could not be removed: $($_.Exception.Message)" }
