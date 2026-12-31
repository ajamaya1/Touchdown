<#
  Run this on any computer that is already in your Intune.
  It saves the public certificates that prove "Intune issued this ID card".
  They are public. There is nothing secret in the file.
#>
param([string]$OutFile = "$PWD\intune-ca.pem")
$device = Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.Issuer -match 'Microsoft Intune.*MDM Device CA' } | Sort-Object NotAfter -Descending | Select-Object -First 1
if (-not $device) { throw 'This computer has no Intune certificate. Run this on a computer that is enrolled in Intune.' }

$found = @(); $want = $device.Issuer
while ($want) {
    $next = @(Get-ChildItem Cert:\LocalMachine\CA, Cert:\LocalMachine\Root | Where-Object { $_.Subject -eq $want })
    if (-not $next.Count) { throw "Could not find the certificate for: $want" }
    $found += $next
    $want = if ($next[0].Issuer -eq $next[0].Subject) { $null } else { $next[0].Issuer }
}
$pem = foreach ($c in $found | Sort-Object Thumbprint -Unique) {
    "-----BEGIN CERTIFICATE-----`n" + [Convert]::ToBase64String($c.RawData, 'InsertLineBreaks').Replace("`r", '') + "`n-----END CERTIFICATE-----"
}
[IO.File]::WriteAllText($OutFile, ($pem -join "`n") + "`n")
$found | Sort-Object Thumbprint -Unique | Select-Object Subject, NotAfter, Thumbprint
"Saved to $OutFile"
