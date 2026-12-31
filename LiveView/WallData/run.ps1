# The totals for the wall display. Only totals: see Get-TdWallTotal. The same sign-in and access list as the live page.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay

$me = Get-TdCaller $Request
if ($me.Code -ne 200) { Push-OutputBinding -Name Response -Value ([HttpResponseContext](New-TdAnswer $me.Code @{ message = $me.Message })); return }
try { $answer = New-TdAnswer 200 (Get-TdWallText) }
catch {
    Write-Error -ErrorAction Continue "Wall display failed: $($_.Exception.Message)"
    $answer = New-TdAnswer 503 @{ message = 'Could not read the totals.' }
}
Push-OutputBinding -Name Response -Value ([HttpResponseContext]$answer)
