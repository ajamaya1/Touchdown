# One printable policy record. The same sign-in as the live view.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay

$code = 200; $type = 'text/plain; charset=utf-8'
if ((Get-TdSetting WEBSITE_AUTH_ENABLED 'False') -ne 'True' -or -not $Request.Headers['x-ms-client-principal-id']) { $code = 401; $body = 'Sign in first.' }
else {
    try {
        $body = Get-TdRecordPage ([string]$Request.Params['id'])
        if ($body) { $type = 'text/html; charset=utf-8' } else { $code = 404; $body = 'There is no record with this number.' }
    } catch {
        Write-Error -ErrorAction Continue "Record failed: $($_.Exception.Message)"
        $code = 503; $body = 'Could not read the record. Try again later.'
    }
}
Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
    StatusCode = $code; Body = $body; ContentType = $type
    Headers = @{ 'Content-Security-Policy' = "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'"; 'X-Content-Type-Options' = 'nosniff'; 'Cache-Control' = 'no-store' }
})
