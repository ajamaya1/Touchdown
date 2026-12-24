#Requires -Version 7.0
<#
  Wingman.Package.ps1
  Builds a .intunewin file without IntuneWinAppUtil.exe.

  The format, for anyone reading this later:
    - Zip the source folder. That zip is the payload.
    - Encrypt it AES-256-CBC with a random key and IV.
    - Prepend an HMAC-SHA256 (computed with a second random key) over IV+ciphertext.
      Final layout: [32-byte HMAC][16-byte IV][ciphertext]
    - Put that at IntuneWinPackage/Contents/IntunePackage.intunewin inside an
      outer zip, alongside IntuneWinPackage/Metadata/Detection.xml which carries
      the keys, the digest of the *unencrypted* zip, and the setup file name.
    - Intune gets the same keys again in the commit call, which is what lets the
      service decrypt what we uploaded.
#>

Set-StrictMode -Version Latest

function New-WingmanEncryptionKey {
    [CmdletBinding()]
    param()
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $key = [byte[]]::new(32); $mac = [byte[]]::new(32)
    $rng.GetBytes($key); $rng.GetBytes($mac)
    [pscustomobject]@{ Key = $key; MacKey = $mac }
}

# Encrypts $Path in place to $OutFile and returns everything Intune needs to decrypt it.
function Protect-WingmanFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$OutFile,
        [byte[]]$Key,
        [byte[]]$MacKey
    )
    if (-not $Key)    { $k = New-WingmanEncryptionKey; $Key = $k.Key; $MacKey = $k.MacKey }
    if (-not $MacKey) { throw 'MacKey is required when Key is supplied.' }

    $plain      = [System.IO.File]::ReadAllBytes($Path)
    $fileDigest = [System.Security.Cryptography.SHA256]::HashData($plain)

    $aes = [System.Security.Cryptography.Aes]::Create()
    $aes.Mode = 'CBC'; $aes.Padding = 'PKCS7'; $aes.KeySize = 256
    $aes.Key = $Key
    $aes.GenerateIV()
    $iv = $aes.IV

    $cipher = $aes.CreateEncryptor().TransformFinalBlock($plain, 0, $plain.Length)

    # HMAC covers IV + ciphertext, and is written ahead of both.
    $body = [byte[]]::new($iv.Length + $cipher.Length)
    [Array]::Copy($iv, 0, $body, 0, $iv.Length)
    [Array]::Copy($cipher, 0, $body, $iv.Length, $cipher.Length)

    $hmac = [System.Security.Cryptography.HMACSHA256]::new($MacKey)
    $mac  = $hmac.ComputeHash($body)

    $out = [byte[]]::new($mac.Length + $body.Length)
    [Array]::Copy($mac, 0, $out, 0, $mac.Length)
    [Array]::Copy($body, 0, $out, $mac.Length, $body.Length)
    [System.IO.File]::WriteAllBytes($OutFile, $out)

    $aes.Dispose(); $hmac.Dispose()

    [pscustomobject]@{
        EncryptionKey        = [Convert]::ToBase64String($Key)
        MacKey               = [Convert]::ToBase64String($MacKey)
        InitializationVector = [Convert]::ToBase64String($iv)
        Mac                  = [Convert]::ToBase64String($mac)
        ProfileIdentifier    = 'ProfileVersion1'
        FileDigest           = [Convert]::ToBase64String($fileDigest)
        FileDigestAlgorithm  = 'SHA256'
        UnencryptedSize      = $plain.LongLength
        EncryptedSize        = $out.LongLength
    }
}

# The mirror image, used by the tests to prove a package is actually decryptable.
function Unprotect-WingmanFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$OutFile,
        [Parameter(Mandatory)][string]$EncryptionKey,
        [Parameter(Mandatory)][string]$MacKey
    )
    $all = [System.IO.File]::ReadAllBytes($Path)
    $mac  = $all[0..31]
    $body = $all[32..($all.Length - 1)]

    $hmac = [System.Security.Cryptography.HMACSHA256]::new([Convert]::FromBase64String($MacKey))
    $calc = $hmac.ComputeHash($body)
    if (-not [System.Linq.Enumerable]::SequenceEqual([byte[]]$calc, [byte[]]$mac)) { throw 'HMAC does not match; the file was altered.' }

    $aes = [System.Security.Cryptography.Aes]::Create()
    $aes.Mode = 'CBC'; $aes.Padding = 'PKCS7'; $aes.Key = [Convert]::FromBase64String($EncryptionKey)
    $aes.IV = $body[0..15]
    $plain = $aes.CreateDecryptor().TransformFinalBlock($body, 16, $body.Length - 16)
    [System.IO.File]::WriteAllBytes($OutFile, $plain)
    $aes.Dispose(); $hmac.Dispose()
    $OutFile
}

function New-WingmanDetectionXml {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,           # name of the .intunewin
        [Parameter(Mandatory)][string]$SetupFile,      # the installer inside the package
        [Parameter(Mandatory)][long]$UnencryptedSize,
        [Parameter(Mandatory)][object]$Encryption,
        [string]$ToolVersion = '1.8.6'
    )
    $x = [System.Xml.Linq.XDocument]::new(
        [System.Xml.Linq.XDeclaration]::new('1.0', 'utf-8', $null),
        [System.Xml.Linq.XElement]::new([System.Xml.Linq.XName]::Get('ApplicationInfo'),
            [System.Xml.Linq.XAttribute]::new([System.Xml.Linq.XName]::Get('ToolVersion'), $ToolVersion),
            [System.Xml.Linq.XElement]::new([System.Xml.Linq.XName]::Get('Name'), $Name),
            [System.Xml.Linq.XElement]::new([System.Xml.Linq.XName]::Get('UnencryptedContentSize'), $UnencryptedSize),
            [System.Xml.Linq.XElement]::new([System.Xml.Linq.XName]::Get('FileName'), 'IntunePackage.intunewin'),
            [System.Xml.Linq.XElement]::new([System.Xml.Linq.XName]::Get('SetupFile'), $SetupFile),
            [System.Xml.Linq.XElement]::new([System.Xml.Linq.XName]::Get('EncryptionInfo'),
                [System.Xml.Linq.XElement]::new([System.Xml.Linq.XName]::Get('EncryptionKey'), $Encryption.EncryptionKey),
                [System.Xml.Linq.XElement]::new([System.Xml.Linq.XName]::Get('MacKey'), $Encryption.MacKey),
                [System.Xml.Linq.XElement]::new([System.Xml.Linq.XName]::Get('InitializationVector'), $Encryption.InitializationVector),
                [System.Xml.Linq.XElement]::new([System.Xml.Linq.XName]::Get('Mac'), $Encryption.Mac),
                [System.Xml.Linq.XElement]::new([System.Xml.Linq.XName]::Get('ProfileIdentifier'), $Encryption.ProfileIdentifier),
                [System.Xml.Linq.XElement]::new([System.Xml.Linq.XName]::Get('FileDigest'), $Encryption.FileDigest),
                [System.Xml.Linq.XElement]::new([System.Xml.Linq.XName]::Get('FileDigestAlgorithm'), $Encryption.FileDigestAlgorithm)
            )
        )
    )
    $x.ToString()
}

function New-WingmanIntuneWin {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourceFolder,   # everything that ships to the device
        [Parameter(Mandatory)][string]$SetupFile,      # file name inside SourceFolder that runs first
        [Parameter(Mandatory)][string]$OutputFolder,
        [string]$PackageName,
        [scriptblock]$OnStep = { param($n) }
    )
    if (-not (Test-Path $SourceFolder)) { throw "Source folder not found: $SourceFolder" }
    if (-not (Test-Path (Join-Path $SourceFolder $SetupFile))) { throw "Setup file '$SetupFile' is not in the source folder." }
    if (-not (Test-Path $OutputFolder)) { New-Item -ItemType Directory -Path $OutputFolder -Force | Out-Null }

    $base = if ($PackageName) { $PackageName } else { [IO.Path]::GetFileNameWithoutExtension($SetupFile) }
    $work = Join-Path ([IO.Path]::GetTempPath()) "wingman-pkg-$([guid]::NewGuid())"
    New-Item -ItemType Directory -Path $work -Force | Out-Null

    try {
        & $OnStep 'zip'
        $payload = Join-Path $work 'payload.zip'
        Compress-Archive -Path (Join-Path $SourceFolder '*') -DestinationPath $payload -CompressionLevel Optimal -Force

        & $OnStep 'encrypt'
        $encFile = Join-Path $work 'IntunePackage.intunewin'
        $enc     = Protect-WingmanFile -Path $payload -OutFile $encFile

        & $OnStep 'wrap'
        $stage = Join-Path $work 'stage'
        $contents = Join-Path $stage 'IntuneWinPackage' 'Contents'
        $metadata = Join-Path $stage 'IntuneWinPackage' 'Metadata'
        New-Item -ItemType Directory -Path $contents, $metadata -Force | Out-Null
        Move-Item $encFile (Join-Path $contents 'IntunePackage.intunewin')
        New-WingmanDetectionXml -Name "$base.intunewin" -SetupFile $SetupFile -UnencryptedSize $enc.UnencryptedSize -Encryption $enc |
            Set-Content -Path (Join-Path $metadata 'Detection.xml') -Encoding utf8

        $final = Join-Path $OutputFolder "$base.intunewin"
        if (Test-Path $final) { Remove-Item $final -Force }
        Compress-Archive -Path (Join-Path $stage 'IntuneWinPackage') -DestinationPath $final -CompressionLevel Optimal -Force

        & $OnStep 'done'
        [pscustomobject]@{
            Path            = $final
            SetupFile       = $SetupFile
            Encryption      = $enc
            UnencryptedSize = $enc.UnencryptedSize
            Size            = (Get-Item $final).Length
        }
    } finally {
        Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Reads a .intunewin back. Used to verify a build and to publish a file someone
# else made with IntuneWinAppUtil.
function Read-WingmanIntuneWin {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
    $zip = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path $Path).Path)
    try {
        $entry = $zip.Entries | Where-Object { $_.FullName -match 'Metadata/Detection\.xml$' } | Select-Object -First 1
        if (-not $entry) { throw "$Path does not look like a .intunewin file (no Detection.xml)." }
        $reader = [System.IO.StreamReader]::new($entry.Open())
        [xml]$xml = $reader.ReadToEnd()
        $reader.Dispose()
        $info = $xml.ApplicationInfo
        [pscustomobject]@{
            Name            = $info.Name
            SetupFile       = $info.SetupFile
            UnencryptedSize = [long]$info.UnencryptedContentSize
            Encryption      = [pscustomobject]@{
                EncryptionKey        = $info.EncryptionInfo.EncryptionKey
                MacKey               = $info.EncryptionInfo.MacKey
                InitializationVector = $info.EncryptionInfo.InitializationVector
                Mac                  = $info.EncryptionInfo.Mac
                ProfileIdentifier    = $info.EncryptionInfo.ProfileIdentifier
                FileDigest           = $info.EncryptionInfo.FileDigest
                FileDigestAlgorithm  = $info.EncryptionInfo.FileDigestAlgorithm
            }
        }
    } finally { $zip.Dispose() }
}

# Pulls the encrypted payload out of a .intunewin so it can be uploaded.
function Export-WingmanIntuneWinContent {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$OutFile)
    $zip = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path $Path).Path)
    try {
        $entry = $zip.Entries | Where-Object { $_.FullName -match 'Contents/IntunePackage\.intunewin$' } | Select-Object -First 1
        if (-not $entry) { throw 'No payload found inside the .intunewin file.' }
        [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $OutFile, $true)
        Get-Item $OutFile
    } finally { $zip.Dispose() }
}
