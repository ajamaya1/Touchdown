# Devices fetch the checklist here. The device certificate is the sign-in, the same as for reports.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay

try {
    $r = Invoke-TdConfig -CertificateHeader $Request.Headers['x-arr-clientcert'] -IfNoneMatch $Request.Headers['if-none-match'] -TrustedCa (Get-TdTrustedCa)
} catch {
    Write-Error -ErrorAction Continue "Checklist failed: $($_.Exception.Message)"
    $r = [pscustomobject]@{ StatusCode = 503; Body = '{"message":"Try again later."}'; ETag = '' }
}
$h = @{ 'Cache-Control' = 'private, no-cache' }
if ($r.ETag) { $h['ETag'] = $r.ETag }
Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{ StatusCode = $r.StatusCode; Body = $r.Body; ContentType = 'application/json; charset=utf-8'; Headers = $h })
