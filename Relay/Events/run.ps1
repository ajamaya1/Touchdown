# Devices post here. "anonymous" only means no function key: the device
# certificate is the sign-in, and Invoke-TdIngest refuses anything without one.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay

if (-not $script:TrustedCa) {
    $pem = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((Get-TdSetting TOUCHDOWN_INTUNE_CA '')))
    $script:TrustedCa = ConvertFrom-TdPem $pem
}
try {
    $r = Invoke-TdIngest -CertificateHeader $Request.Headers['x-arr-clientcert'] -Body $Request.RawBody -TrustedCa $script:TrustedCa
} catch {
    Write-Error -ErrorAction Continue "Report failed: $($_.Exception.Message)"
    $r = [pscustomobject]@{ StatusCode = 503; Body = @{ message = 'Try again later.' } }
}
Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{ StatusCode = $r.StatusCode; Body = $r.Body; ContentType = 'application/json' })
