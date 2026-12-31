#Requires -Version 7.4
# Helpers for Build-TouchdownPackage.ps1.

function Resolve-TdPath {
    <# The full path, seen from the folder PowerShell is in. Windows itself keeps another current folder, which cd does not change. #>
    param([string]$Path)
    $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

function Set-TdJsonText {
    <# Changes one top-level text value and leaves the rest of the file exactly as you wrote it. #>
    param([string]$Text, [string]$Name, [string]$Value)
    $rx = [regex]('(?m)^(\s{0,4}"' + [regex]::Escape($Name) + '"\s*:\s*)"[^"]*"')
    if (-not $rx.IsMatch($Text)) { throw "Could not find $Name in the checklist." }
    $json = $Value | ConvertTo-Json
    $rx.Replace($Text, { param($m) $m.Groups[1].Value + $json }, 1)
}

function Get-TdNextVersion {
    param([string]$Version, [string]$Bump)
    $v = [version]$Version
    switch ($Bump) {
        'Major' { "$($v.Major + 1).0.0" }
        'Minor' { "$($v.Major).$($v.Minor + 1).0" }
        'Patch' { "$($v.Major).$($v.Minor).$($v.Build + 1)" }
        default { $Version }
    }
}

function Get-TdBuiltInText {
    <# The checklist inside what computers already have: touchdown.json itself, or a Touchdown-PlatformScript.ps1 that was built before. Nothing is run. #>
    param([Parameter(Mandatory)][string]$Path)
    $Path = (Resolve-Path -LiteralPath $Path).Path; $text = [IO.File]::ReadAllText($Path)
    if ($Path -notlike '*.ps1') { return $text }
    if ($text -notmatch "(?m)^\`$data = '([A-Za-z0-9+/=]+)'") { throw "$Path was not made by Build-TouchdownPackage.ps1." }
    $zip = [IO.Compression.ZipArchive]::new([IO.MemoryStream]::new([Convert]::FromBase64String($Matches[1])))
    try {
        $file = $zip.GetEntry('touchdown.json'); if (-not $file) { throw "There is no checklist in $Path." }
        $read = [IO.StreamReader]::new($file.Open()); try { $read.ReadToEnd() } finally { $read.Dispose() }
    } finally { $zip.Dispose() }
}

function Select-TdBuiltInPath {
    <# What to compare an online checklist with: what was asked for, else the last package built here, else touchdown.json. Same is true when that is the very file being checked. #>
    param([Parameter(Mandatory)][string]$Path, [string]$BuiltInPath, [Parameter(Mandatory)][string]$Root)
    $use = if ($BuiltInPath) { $BuiltInPath } elseif (Test-Path -LiteralPath "$Root\Output\Touchdown-PlatformScript.ps1") { "$Root\Output\Touchdown-PlatformScript.ps1" } else { "$Root\touchdown.json" }
    $use = (Resolve-Path -LiteralPath $use).Path
    [pscustomobject]@{ Path = $use; Same = $use -eq (Resolve-Path -LiteralPath $Path).Path }
}

function Get-TdPolicyFileNote {
    <# What to say about a policy document before it is uploaded, or nothing. #>
    param([Parameter(Mandatory)][string]$Path)
    if ($Path -match '\.html?$') { 'This is a web page. Computers never make a fingerprint of a web page, so no policy record will get a copy of it. Only the address is kept. Use a PDF or Word file if you want a copy with each record.' }
}

function Test-TdConfigText {
    <# Returns a list of problems in plain words. Empty means good. With -BuiltInText it is an online checklist, and computers allow less in those. #>
    param([string]$Text, [string]$SchemaPath, [string]$ChecksFolder, [string]$BuiltInText)
    try { $c = $Text | ConvertFrom-Json } catch { return "The file is not valid JSON: $($_.Exception.Message)" }
    $errs = $null
    if (-not (Test-Json -Json $Text -SchemaFile $SchemaPath -ErrorAction SilentlyContinue -ErrorVariable errs)) {
        return @($errs | ForEach-Object { $_.Exception.Message } | Select-Object -Unique)
    }
    if ($c.relayUrl -match 'CHANGE-ME') { 'relayUrl is still the placeholder. Run again with -RelayUrl and the address from Deploy-TouchdownRelay.ps1.' }
    # The same rules the computers use.
    . "$PSScriptRoot\..\Client\Touchdown.Checks.ps1"; . "$PSScriptRoot\..\Client\Touchdown.Config.ps1"
    if ($BuiltInText) {
        # The very check a computer does after it downloads one.
        try { $built = $BuiltInText | ConvertFrom-Json } catch { return "The built-in checklist is not valid JSON: $($_.Exception.Message)" }
        foreach ($p in (ConvertFrom-TdChecklist -Text $Text -BuiltIn $built -Root "$PSScriptRoot\..\Client").Problems) { 'Every computer would refuse this: ' + $p.Replace('hidden characters are not allowed.', 'line breaks and other hidden characters are not allowed here.') }
    }
    else { Test-TdChecklistRule $c $ChecksFolder }
    if ((Get-FileHash $SchemaPath).Hash -ne (Get-FileHash "$PSScriptRoot\..\Client\touchdown.schema.json").Hash) { 'Client\touchdown.schema.json is not the same as touchdown.schema.json. Copy it over again.' }
}

function Get-TdIntuneSetting {
    param([string]$Version)
    [pscustomobject][ordered]@{
        'Install command'   = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File Install-Touchdown.ps1'
        'Uninstall command' = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File Install-Touchdown.ps1 -Uninstall'
        'Install behavior'  = 'System'
        'Restart behavior'  = 'No specific action'
        'Detection type'    = 'Registry, version comparison, greater than or equal to'
        'Detection key'     = 'HKEY_LOCAL_MACHINE\SOFTWARE\Touchdown'
        'Detection value'   = 'Version'
        'Detection version' = $Version
        '32-bit on 64-bit'  = 'No'
    }
}

function New-TdAppBody {
    param([string]$Version)
    $s = Get-TdIntuneSetting $Version
    $rule = New-WingmanDetectionRule -Kind Registry -RegistryKey $s.'Detection key' -RegistryValue 'Version' -Version $Version
    $b = New-WingmanWin32AppBody -DisplayName 'Touchdown' -Publisher 'Touchdown' -Version $Version `
        -Description 'Checks that a new computer is ready to use and reports it to IT.' -Notes 'Built by Build-TouchdownPackage.ps1.' `
        -InstallCommand $s.'Install command' -UninstallCommand $s.'Uninstall command' -SetupFile 'Install-Touchdown.ps1' -MaxRunTimeMinutes 15 -DetectionRule $rule
    $b.minimumSupportedWindowsRelease = 'Windows11_22H2'
    $b
}

function New-TdPlatformScript {
    <# One file with the whole package inside. Intune runs platform scripts before apps, so Touchdown lands early. #>
    param([Parameter(Mandatory)][string]$SourceFolder, [Parameter(Mandatory)][string]$OutFile, [Parameter(Mandatory)][string]$Version)
    $SourceFolder = Resolve-TdPath $SourceFolder; $OutFile = Resolve-TdPath $OutFile
    $zip = Join-Path ([IO.Path]::GetTempPath()) "touchdown-$([guid]::NewGuid()).zip"
    try {
        [IO.Compression.ZipFile]::CreateFromDirectory($SourceFolder, $zip)
        $bytes = [IO.File]::ReadAllBytes($zip)
    } finally { Remove-Item $zip -Force -ErrorAction SilentlyContinue }
    $text = @'
# Installs Touchdown __VERSION__. Made by Build-TouchdownPackage.ps1. Do not edit: build it again instead.
# Intune settings: run as the signed-in user = No, check signature = No, 64-bit PowerShell = Yes.
param([string]$ExtractTo)      # testing: only unpack the files here
$ErrorActionPreference = 'Stop'
$hash = '__HASH__'
$data = '__DATA__'
$dir = $ExtractTo; $code = 1
try {
    $bytes = [Convert]::FromBase64String($data)
    $sha = [Security.Cryptography.SHA256]::Create()
    if ([BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '') -ne $hash) { throw 'The package inside this script is damaged.' }
    if (-not $ExtractTo) {
        # A folder only SYSTEM and administrators can open, so nobody can swap the files before they run.
        $dir = Join-Path $env:SystemRoot "Temp\Touchdown-$([guid]::NewGuid())"
        $acl = New-Object Security.AccessControl.DirectorySecurity
        $acl.SetAccessRuleProtection($true, $false)
        foreach ($sid in 'S-1-5-18', 'S-1-5-32-544') { $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule (New-Object Security.Principal.SecurityIdentifier $sid), 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow')) }
        [void][IO.Directory]::CreateDirectory($dir, $acl)
    }
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $zip = New-Object IO.Compression.ZipArchive (New-Object IO.MemoryStream (, $bytes))
    [IO.Compression.ZipFileExtensions]::ExtractToDirectory($zip, $dir); $zip.Dispose()
    if ($ExtractTo) { exit 0 }
    & "$PSHOME\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "$dir\Install-Touchdown.ps1" -InstalledBy script
    $code = $LASTEXITCODE
    Write-Output "Touchdown __VERSION__ install finished with code $code."
} catch {
    Write-Output "Touchdown script failed: $($_.Exception.Message)"
} finally {
    if (-not $ExtractTo -and $dir -and (Test-Path -LiteralPath $dir)) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}
exit $code
'@
    $text = $text.Replace('__VERSION__', $Version).Replace('__HASH__', [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))).Replace('__DATA__', [Convert]::ToBase64String($bytes))
    if ($text.Length -ge 200KB) { throw "The script is $([Math]::Round($text.Length / 1KB)) KB. Intune allows less than 200 KB. A smaller logo.png or icon.png usually fixes this." }
    [void](New-Item -ItemType Directory (Split-Path $OutFile) -Force)
    [IO.File]::WriteAllText($OutFile, $text)
    Get-Item $OutFile
}

function Publish-TdApp {
    <# First time: makes the app. After that: adds the new package to the same app, so assignments stay. #>
    param([string]$PackagePath, [string]$Version)
    $body  = New-TdAppBody $Version
    $found = @(Find-WingmanIntuneApp -DisplayName 'Touchdown')
    if ($found.Count -gt 1) { throw 'There are several apps called Touchdown in Intune. Remove the extras first.' }
    if (-not $found.Count) { return (Publish-WingmanApp -AppBody $body -IntuneWinPath $PackagePath -OnStep { param($n) Write-Host "  $n" }).Id }

    $id = $found[0].id
    $app = "https://graph.microsoft.com/beta/deviceAppManagement/mobileApps/$id"
    $lob = "$app/microsoft.graph.win32LobApp"
    $meta = Read-WingmanIntuneWin -Path $PackagePath
    $payload = Join-Path ([IO.Path]::GetTempPath()) "touchdown-$([guid]::NewGuid()).bin"
    try {
        Export-WingmanIntuneWinContent -Path $PackagePath -OutFile $payload | Out-Null
        $cv = Invoke-WingmanGraph -Method POST -Uri "$lob/contentVersions" -Body @{}
        $f  = Invoke-WingmanGraph -Method POST -Uri "$lob/contentVersions/$($cv.id)/files" -Body (New-WingmanFileBody -Name 'IntunePackage.intunewin' -Size $meta.UnencryptedSize -SizeEncrypted (Get-Item $payload).Length)
        $ready = Wait-WingmanFileState -AppId $id -ContentVersionId $cv.id -FileId $f.id -State 'azureStorageUriRequestSuccess'
        Send-WingmanContent -Path $payload -SasUri $ready.azureStorageUri | Out-Null
        Invoke-WingmanGraph -Method POST -Uri "$lob/contentVersions/$($cv.id)/files/$($f.id)/commit" -Body (New-WingmanCommitBody -Encryption $meta.Encryption) | Out-Null
        Wait-WingmanFileState -AppId $id -ContentVersionId $cv.id -FileId $f.id -State 'commitFileSuccess' | Out-Null
        # New package and new detection version go live together.
        Invoke-WingmanGraph -Method PATCH -Uri $app -Body @{ '@odata.type' = '#microsoft.graph.win32LobApp'; committedContentVersion = $cv.id; displayVersion = $Version; detectionRules = $body.detectionRules } | Out-Null
    } finally { Remove-Item $payload -Force -ErrorAction SilentlyContinue }
    $id
}
