# Devices post here. "anonymous" only means no function key: the device
# certificate is the sign-in, and Invoke-TdIngest refuses anything without one.
# EventsApi is the same thing at /api/events.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay

try {
    # Too large by its own header: refused before the body is touched.
    $r = if (Test-TdBodyTooLarge $Request.Headers['content-length']) { Add-TdHealth -Refused 'The report is too large.'; [pscustomobject]@{ StatusCode = 400; Body = @{ message = 'The report is too large.' } } }
    else { Invoke-TdIngest -CertificateHeader $Request.Headers['x-arr-clientcert'] -Body $Request.RawBody -TrustedCa (Get-TdTrustedCa) -ForwardedFor $Request.Headers['x-forwarded-for'] }
} catch {
    Write-Error -ErrorAction Continue "Report failed: $($_.Exception.Message)"
    $r = [pscustomobject]@{ StatusCode = 503; Body = @{ message = 'Try again later.' } }
}
Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{ StatusCode = $r.StatusCode; Body = $r.Body; ContentType = 'application/json' })
