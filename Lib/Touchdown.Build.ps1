#Requires -Version 7.4
# Helpers for Build-TouchdownPackage.ps1.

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

function Test-TdConfigText {
    <# Returns a list of problems in plain words. Empty means good. #>
    param([string]$Text, [string]$SchemaPath, [string]$ChecksFolder)
    try { $c = $Text | ConvertFrom-Json } catch { return "The file is not valid JSON: $($_.Exception.Message)" }
    $errs = $null
    if (-not (Test-Json -Json $Text -SchemaFile $SchemaPath -ErrorAction SilentlyContinue -ErrorVariable errs)) {
        return @($errs | ForEach-Object { $_.Exception.Message } | Select-Object -Unique)
    }
    if ($c.relayUrl -match 'CHANGE-ME') { 'relayUrl is still the placeholder. Run again with -RelayUrl and the address from Deploy-TouchdownRelay.ps1.' }
    foreach ($d in $c.items | Group-Object id | Where-Object Count -gt 1) { "Two items share the id '$($d.Name)'." }
    foreach ($i in $c.items | Where-Object { $_.check.type -eq 'script' }) {
        if (-not (Test-Path -LiteralPath (Join-Path $ChecksFolder $i.check.file))) { "'$($i.name)' uses $($i.check.file), which is not in Client\Checks." }
    }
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
