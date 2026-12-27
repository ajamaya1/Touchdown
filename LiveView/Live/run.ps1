# The data behind the live view.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay

# Azure adds this header after sign-in. If sign-in is ever switched off by mistake, show nothing.
if ((Get-TdSetting WEBSITE_AUTH_ENABLED 'False') -ne 'True' -or -not $Request.Headers['x-ms-client-principal-id']) {
    Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{ StatusCode = 401; Body = @{ message = 'Sign in first.' }; ContentType = 'application/json' })
    return
}
try {
    $data = @{ serverUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); trouble = Get-TdTrouble; runs = @(Get-TdLiveRun -Days 7 -LogRunId ([string]$Request.Query['log']) -All:([string]$Request.Query['all'] -eq '1')) }
    if (Get-TdPushEndpoint) { $data.push = $true }        # tells the page it can ask for instant updates
    $body = ConvertTo-Json $data -Depth 6 -Compress
    $code = 200
} catch {
    Write-Error -ErrorAction Continue "Live view failed: $($_.Exception.Message)"
    $body = '{"message":"Could not read the live status."}'; $code = 503
}
Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{ StatusCode = $code; Body = $body; ContentType = 'application/json'; Headers = @{ 'Cache-Control' = 'no-store'; 'X-Content-Type-Options' = 'nosniff' } })
