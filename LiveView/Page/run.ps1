# The live view page. Microsoft sign-in is enforced by Azure before this runs.
param($Request, $TriggerMetadata)
$html = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'index.html'))
Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
    StatusCode = 200; Body = $html; ContentType = 'text/html; charset=utf-8'
    Headers = @{ 'Content-Security-Policy' = "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'"; 'X-Content-Type-Options' = 'nosniff' }
})
