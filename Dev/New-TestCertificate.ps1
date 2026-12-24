# Makes a pretend Intune root, issuing certificate and device certificate, in memory only.
function New-TestIntunePki {
    param([string]$DeviceId = [guid]::NewGuid().ToString(), [string]$Eku = '1.3.6.1.5.5.7.3.2', [int]$DeviceDays = 300)
    $sha = [Security.Cryptography.HashAlgorithmName]::SHA256; $pad = [Security.Cryptography.RSASignaturePadding]::Pkcs1
    $t = [DateTimeOffset]::UtcNow.AddDays(-400)
    $ca = { param($cn, $signer)
        $k = [Security.Cryptography.RSA]::Create(2048)
        $q = [Security.Cryptography.X509Certificates.CertificateRequest]::new("CN=$cn", $k, $sha, $pad)
        $q.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($true, $false, 0, $true))
        if (-not $signer) { return $q.CreateSelfSigned($t, $t.AddYears(10)) }
        [Security.Cryptography.X509Certificates.RSACertificateExtensions]::CopyWithPrivateKey($q.Create($signer, $t, $t.AddYears(5), [byte[]](1..8)), $k)
    }
    $root = & $ca 'Microsoft Intune Root Certification Authority'
    $mid  = & $ca 'Microsoft Intune MDM Device CA' $root
    $k = [Security.Cryptography.RSA]::Create(2048)
    $q = [Security.Cryptography.X509Certificates.CertificateRequest]::new("CN=$DeviceId", $k, $sha, $pad)
    $o = [Security.Cryptography.OidCollection]::new(); [void]$o.Add([Security.Cryptography.Oid]::new($Eku))
    $q.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]::new($o, $false))
    $leaf = $q.Create($mid, $t, [DateTimeOffset]::UtcNow.AddDays($DeviceDays), [byte[]](9..16))
    $set = [Security.Cryptography.X509Certificates.X509Certificate2Collection]::new()
    $pem = $root.ExportCertificatePem() + "`n" + $mid.ExportCertificatePem()
    $set.ImportFromPem($pem)
    [pscustomobject]@{ DeviceId = $DeviceId; Ca = $set; CaPem = $pem; DeviceHeader = [Convert]::ToBase64String($leaf.RawData) }
}
