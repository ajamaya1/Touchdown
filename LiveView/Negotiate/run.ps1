# Gives a signed-in browser a short-lived ticket to listen for instant updates.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay

# Same rule as the live data: no sign-in, no ticket.
if ((Get-TdSetting WEBSITE_AUTH_ENABLED 'False') -ne 'True' -or -not $Request.Headers['x-ms-client-principal-id']) {
    Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{ StatusCode = 401; Body = @{ message = 'Sign in first.' }; ContentType = 'application/json' })
    return
}
try {
    $ticket = Get-TdLiveTicket
    if ($ticket) { $code = 200; $body = ConvertTo-Json $ticket -Compress } else { $code = 404; $body = '{"message":"Instant updates are off."}' }
} catch {
    Write-Error -ErrorAction Continue "No ticket for instant updates: $($_.Exception.Message)"
    $code = 503; $body = '{"message":"Instant updates are not available."}'
}
Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{ StatusCode = $code; Body = $body; ContentType = 'application/json'; Headers = @{ 'Cache-Control' = 'no-store' } })
