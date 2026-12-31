# Gives a signed-in browser a short-lived ticket to listen for instant updates.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay

# Same rule as the live data: no role, no ticket.
$me = Get-TdCaller $Request
if ($me.Code -ne 200) { Push-OutputBinding -Name Response -Value ([HttpResponseContext](New-TdAnswer $me.Code @{ message = $me.Message })); return }
try {
    $ticket = Get-TdLiveTicket
    $answer = if ($ticket) { New-TdAnswer 200 $ticket } else { New-TdAnswer 404 @{ message = 'Instant updates are off.' } }
} catch {
    Write-Error -ErrorAction Continue "No ticket for instant updates: $($_.Exception.Message)"
    $answer = New-TdAnswer 503 @{ message = 'Instant updates are not available.' }
}
Push-OutputBinding -Name Response -Value ([HttpResponseContext]$answer)
