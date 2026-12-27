#Requires -Version 7.0
<#
  Wingman.Intune.ps1
  Creates the Win32 app in Intune and gets the package into it.

  The upload dance, in order:
    1. POST the app (win32LobApp) with install/uninstall commands and detection
    2. POST a content version, then POST a file record with the sizes
    3. Poll the file until Intune hands back an Azure storage SAS URI
    4. PUT the encrypted payload to Azure in blocks, then PUT the block list
    5. POST commit with the same encryption info that's in Detection.xml
    6. Poll commit, then PATCH the app to point at the committed version
#>

Set-StrictMode -Version Latest

$script:ChunkSize = 6MB   # Azure block limit is 100MB; 6 keeps retries cheap

# ---------------------------------------------------------------------------
# Payload builders (pure)
# ---------------------------------------------------------------------------
function New-WingmanDetectionRule {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Msi','Registry','File')][string]$Kind,
        [string]$ProductCode,
        [string]$ProductVersion,
        [string]$RegistryKey,
        [string]$RegistryValue,
        [string]$FilePath,
        [string]$FileName,
        [string]$Version,
        [ValidateSet('equal','greaterThanOrEqual')][string]$Operator = 'greaterThanOrEqual'
    )
    switch ($Kind) {
        'Msi' {
            if (-not $ProductCode) { throw 'MSI detection needs a product code.' }
            $r = @{ '@odata.type' = '#microsoft.graph.win32LobAppProductCodeDetection'; productCode = $ProductCode }
            if ($ProductVersion) {
                $r.productVersion = $ProductVersion
                $r.productVersionOperator = $Operator
            } else { $r.productVersionOperator = 'notConfigured' }
            $r
        }
        'Registry' {
            if (-not $RegistryKey) { throw 'Registry detection needs a key path.' }
            $r = @{
                '@odata.type'       = '#microsoft.graph.win32LobAppRegistryDetection'
                keyPath             = $RegistryKey
                valueName           = $RegistryValue
                check32BitOn64System = $false
            }
            if ($Version) {
                $r.detectionType  = 'version'
                $r.operator       = $Operator
                $r.detectionValue = $Version
            } else {
                $r.detectionType = 'exists'
                $r.operator      = 'notConfigured'
            }
            $r
        }
        'File' {
            if (-not $FilePath -or -not $FileName) { throw 'File detection needs a folder and a file name.' }
            @{
                '@odata.type'        = '#microsoft.graph.win32LobAppFileSystemDetection'
                path                 = $FilePath
                fileOrFolderName     = $FileName
                detectionType        = 'exists'
                operator             = 'notConfigured'
                check32BitOn64System = $false
            }
        }
    }
}

function New-WingmanWin32AppBody {
    [CmdletBinding()]
    param(
        # --- app information ---
        [Parameter(Mandatory)][string]$DisplayName,
        [Parameter(Mandatory)][string]$Publisher,
        [string]$Description,
        [string]$Version,
        [string]$Developer,
        [string]$Owner,
        [string]$Notes,
        [string]$InformationUrl,
        [string]$PrivacyUrl,
        [switch]$Featured,
        [string[]]$ScopeTagId = @(),

        # --- program ---
        [Parameter(Mandatory)][string]$InstallCommand,
        [Parameter(Mandatory)][string]$UninstallCommand,
        [Parameter(Mandatory)][string]$SetupFile,
        [ValidateSet('system','user')][string]$InstallContext = 'system',
        [ValidateSet('basedOnReturnCode','allow','suppress','force')][string]$RestartBehavior = 'suppress',
        [ValidateRange(1,1440)][int]$MaxRunTimeMinutes = 60,
        [object[]]$ReturnCode,
        [switch]$AllowUserUninstall,

        # --- requirements ---
        [ValidateSet('x86','x64','arm64')][string[]]$Architecture = @('x64'),
        [string]$MinimumOs = 'win10_1809',
        [int]$MinimumDiskMB,
        [int]$MinimumMemoryMB,
        [int]$MinimumProcessors,
        [int]$MinimumCpuMHz,
        [hashtable[]]$RequirementRule = @(),

        # --- detection ---
        [Parameter(Mandatory)][hashtable[]]$DetectionRule
    )
    if (-not $DetectionRule -or $DetectionRule.Count -eq 0) { throw 'At least one detection rule is required or Intune can never tell if the app installed.' }
    if ($MaxRunTimeMinutes -lt 1) { throw 'Maximum run time must be at least one minute.' }

    $body = @{
        '@odata.type'           = '#microsoft.graph.win32LobApp'
        displayName             = $DisplayName
        publisher               = $Publisher
        description             = if ($Description) { $Description } else { $DisplayName }
        displayVersion          = $Version
        developer               = $Developer
        owner                   = $Owner
        notes                   = if ($Notes) { $Notes } else { 'Packaged by Wingman.' }
        informationUrl          = $InformationUrl
        privacyInformationUrl   = $PrivacyUrl
        isFeatured              = [bool]$Featured
        roleScopeTagIds         = @($ScopeTagId)

        fileName                = "$DisplayName.intunewin"
        setupFilePath           = $SetupFile
        installCommandLine      = $InstallCommand
        uninstallCommandLine    = $UninstallCommand
        allowAvailableUninstall = [bool]$AllowUserUninstall
        installExperience       = @{
            '@odata.type'         = '#microsoft.graph.win32LobAppInstallExperience'
            runAsAccount          = $InstallContext
            deviceRestartBehavior = $RestartBehavior
            maxRunTimeInMinutes   = $MaxRunTimeMinutes
        }
        returnCodes             = New-WingmanReturnCodeTable -ReturnCode $ReturnCode

        applicableArchitectures        = (($Architecture | Sort-Object -Unique) -join ',')
        minimumSupportedWindowsRelease = $MinimumOs
        detectionRules                 = $DetectionRule
        requirementRules               = @($RequirementRule)
        msiInformation                 = $null
    }

    # Omit the hardware floors that weren't set; Intune treats 0 as "configured".
    if ($PSBoundParameters.ContainsKey('MinimumDiskMB'))     { $body.minimumFreeDiskSpaceInMB   = $MinimumDiskMB }
    if ($PSBoundParameters.ContainsKey('MinimumMemoryMB'))   { $body.minimumMemoryInMB          = $MinimumMemoryMB }
    if ($PSBoundParameters.ContainsKey('MinimumProcessors')) { $body.minimumNumberOfProcessors  = $MinimumProcessors }
    if ($PSBoundParameters.ContainsKey('MinimumCpuMHz'))     { $body.minimumCpuSpeedInMHz       = $MinimumCpuMHz }

    $body
}

function New-WingmanAssignmentBody {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$GroupId,
        [Parameter(Mandatory)][ValidateSet('required','available','uninstall')][string]$Intent,
        [ValidateSet('hide','show','available','notConfigured')][string]$Notification = 'showReboot',
        [switch]$Exclude
    )
    $target = if ($Exclude) {
        @{ '@odata.type' = '#microsoft.graph.exclusionGroupAssignmentTarget'; groupId = $GroupId }
    } else {
        @{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = $GroupId }
    }
    @{
        '@odata.type' = '#microsoft.graph.mobileAppAssignment'
        intent        = $Intent
        target        = $target
        settings      = @{
            '@odata.type'        = '#microsoft.graph.win32LobAppAssignmentSettings'
            notifications        = 'showAll'
            deliveryOptimizationPriority = 'notConfigured'
        }
    }
}

function New-WingmanFileBody {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][long]$Size,
        [Parameter(Mandatory)][long]$SizeEncrypted
    )
    @{
        '@odata.type'   = '#microsoft.graph.mobileAppContentFile'
        name            = $Name
        size            = $Size
        sizeEncrypted   = $SizeEncrypted
        manifest        = $null
        isDependency    = $false
    }
}

function New-WingmanCommitBody {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Encryption)
    @{
        fileEncryptionInfo = @{
            encryptionKey        = $Encryption.EncryptionKey
            macKey               = $Encryption.MacKey
            initializationVector = $Encryption.InitializationVector
            mac                  = $Encryption.Mac
            profileIdentifier    = $Encryption.ProfileIdentifier
            fileDigest           = $Encryption.FileDigest
            fileDigestAlgorithm  = $Encryption.FileDigestAlgorithm
        }
    }
}

# Azure block IDs must all be the same length once base64-encoded.
function Get-WingmanBlockId {
    [CmdletBinding()]
    param([Parameter(Mandatory)][int]$Index)
    [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('block-{0:D8}' -f $Index))
}

function Split-WingmanFileSize {
    [CmdletBinding()]
    param([Parameter(Mandatory)][long]$Size, [long]$ChunkSize = $script:ChunkSize)
    if ($Size -le 0) { return @() }
    $n = [Math]::Ceiling($Size / $ChunkSize)
    0..($n - 1) | ForEach-Object {
        $offset = [long]$_ * $ChunkSize
        [pscustomobject]@{
            Index  = $_
            Offset = $offset
            Length = [Math]::Min($ChunkSize, $Size - $offset)
            Id     = Get-WingmanBlockId -Index $_
        }
    }
}

# ---------------------------------------------------------------------------
# Live calls
# ---------------------------------------------------------------------------
function Search-WingmanGroup {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Query, [int]$Top = 15)
    $safe = $Query.Replace("'", "''")
    $uri = "https://graph.microsoft.com/v1.0/groups?`$filter=startswith(displayName,'$safe')&`$select=id,displayName,description&`$top=$Top"
    (Invoke-WingmanGraph -Method GET -Uri $uri).value
}

function New-WingmanWin32App {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][hashtable]$Body)
    if (-not $PSCmdlet.ShouldProcess($Body.displayName, 'Create Win32 app in Intune')) { return }
    Invoke-WingmanGraph -Method POST -Uri 'https://graph.microsoft.com/beta/deviceAppManagement/mobileApps' -Body $Body
}

function Wait-WingmanFileState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$AppId,
        [Parameter(Mandatory)][string]$ContentVersionId,
        [Parameter(Mandatory)][string]$FileId,
        [Parameter(Mandatory)][string]$State,
        [int]$TimeoutSeconds = 300
    )
    $uri = "https://graph.microsoft.com/beta/deviceAppManagement/mobileApps/$AppId/microsoft.graph.win32LobApp/contentVersions/$ContentVersionId/files/$FileId"
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        $file = Invoke-WingmanGraph -Method GET -Uri $uri
        if ($file.uploadState -eq $State) { return $file }
        if ($file.uploadState -like '*Failed') { throw "Intune reported '$($file.uploadState)' while waiting for '$State'." }
        Start-Sleep -Seconds 3
    } while ((Get-Date) -lt $deadline)
    throw "Timed out waiting for '$State'. Intune last said '$($file.uploadState)'."
}

# Uploads one block to Azure. Separated so tests can mock the network only.
function Send-WingmanBlock {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SasUri,
        [Parameter(Mandatory)][string]$BlockId,
        [Parameter(Mandatory)][byte[]]$Content
    )
    $uri = "$SasUri&comp=block&blockid=$([uri]::EscapeDataString($BlockId))"
    Invoke-WebRequest -Method PUT -Uri $uri -Body $Content -Headers @{ 'x-ms-blob-type' = 'BlockBlob' } -ContentType 'application/octet-stream' -UseBasicParsing | Out-Null
}

function Complete-WingmanBlockList {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SasUri, [Parameter(Mandatory)][string[]]$BlockId)
    $xml = "<?xml version=`"1.0`" encoding=`"utf-8`"?><BlockList>" +
           (($BlockId | ForEach-Object { "<Latest>$_</Latest>" }) -join '') + '</BlockList>'
    Invoke-WebRequest -Method PUT -Uri "$SasUri&comp=blocklist" -Body $xml -ContentType 'application/xml' -UseBasicParsing | Out-Null
}

function Send-WingmanContent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,          # the encrypted payload
        [Parameter(Mandatory)][string]$SasUri,
        [scriptblock]$OnProgress = { param($pct) }
    )
    $size   = (Get-Item $Path).Length
    $chunks = @(Split-WingmanFileSize -Size $size)
    $stream = [System.IO.File]::OpenRead($Path)
    try {
        foreach ($c in $chunks) {
            $buf = [byte[]]::new($c.Length)
            $stream.Position = $c.Offset
            $read = $stream.Read($buf, 0, $c.Length)
            if ($read -ne $c.Length) { throw "Short read at block $($c.Index)." }
            Send-WingmanBlock -SasUri $SasUri -BlockId $c.Id -Content $buf
            & $OnProgress ([int](100 * ($c.Index + 1) / $chunks.Count))
        }
    } finally { $stream.Dispose() }
    Complete-WingmanBlockList -SasUri $SasUri -BlockId @($chunks.Id)
    $chunks.Count
}

# The whole publish, start to finish.
function Publish-WingmanApp {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][hashtable]$AppBody,
        [Parameter(Mandatory)][string]$IntuneWinPath,
        [hashtable[]]$Assignment = @(),
        [string[]]$CategoryId = @(),
        [hashtable[]]$Relationship = @(),
        [scriptblock]$OnStep = { param($name, $detail) }
    )
    if (-not $PSCmdlet.ShouldProcess($AppBody.displayName, 'Publish to Intune')) { return }

    $meta = Read-WingmanIntuneWin -Path $IntuneWinPath

    & $OnStep 'create' $AppBody.displayName
    $app = New-WingmanWin32App -Body $AppBody -Confirm:$false
    $appUri = "https://graph.microsoft.com/beta/deviceAppManagement/mobileApps/$($app.id)/microsoft.graph.win32LobApp"

    & $OnStep 'version' $null
    $cv = Invoke-WingmanGraph -Method POST -Uri "$appUri/contentVersions" -Body @{}

    $payload = Join-Path ([IO.Path]::GetTempPath()) "wingman-payload-$([guid]::NewGuid()).bin"
    try {
        Export-WingmanIntuneWinContent -Path $IntuneWinPath -OutFile $payload | Out-Null
        $encSize = (Get-Item $payload).Length

        $fileBody = New-WingmanFileBody -Name 'IntunePackage.intunewin' -Size $meta.UnencryptedSize -SizeEncrypted $encSize
        $file = Invoke-WingmanGraph -Method POST -Uri "$appUri/contentVersions/$($cv.id)/files" -Body $fileBody

        & $OnStep 'sas' $null
        $ready = Wait-WingmanFileState -AppId $app.id -ContentVersionId $cv.id -FileId $file.id -State 'azureStorageUriRequestSuccess'

        & $OnStep 'upload' $null
        $blocks = Send-WingmanContent -Path $payload -SasUri $ready.azureStorageUri -OnProgress { param($p) & $OnStep 'progress' $p }

        & $OnStep 'commit' $null
        Invoke-WingmanGraph -Method POST -Uri "$appUri/contentVersions/$($cv.id)/files/$($file.id)/commit" -Body (New-WingmanCommitBody -Encryption $meta.Encryption) | Out-Null
        Wait-WingmanFileState -AppId $app.id -ContentVersionId $cv.id -FileId $file.id -State 'commitFileSuccess' | Out-Null

        & $OnStep 'activate' $null
        Invoke-WingmanGraph -Method PATCH -Uri "https://graph.microsoft.com/beta/deviceAppManagement/mobileApps/$($app.id)" -Body @{ '@odata.type' = '#microsoft.graph.win32LobApp'; committedContentVersion = $cv.id } | Out-Null

        if ($CategoryId.Count) {
            & $OnStep 'categories' $CategoryId.Count
            Add-WingmanAppCategory -AppId $app.id -CategoryId $CategoryId
        }

        if ($Relationship.Count) {
            & $OnStep 'relationships' $Relationship.Count
            Set-WingmanAppRelationship -AppId $app.id -Relationship $Relationship
        }

        if ($Assignment.Count) {
            & $OnStep 'assign' $Assignment.Count
            foreach ($a in $Assignment) {
                Invoke-WingmanGraph -Method POST -Uri "https://graph.microsoft.com/beta/deviceAppManagement/mobileApps/$($app.id)/assignments" -Body $a | Out-Null
            }
        }

        & $OnStep 'done' $app.id
        [pscustomobject]@{
            Id          = $app.id
            DisplayName = $AppBody.displayName
            Blocks      = $blocks
            PortalUrl   = "https://intune.microsoft.com/#view/Microsoft_Intune_Apps/SettingsMenu/~/0/appId/$($app.id)"
        }
    } finally {
        Remove-Item $payload -Force -ErrorAction SilentlyContinue
    }
}

# Is this app already in Intune? Used to warn before making a duplicate.
function Find-WingmanIntuneApp {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$DisplayName)
    $safe = $DisplayName.Replace("'", "''")
    $uri = "https://graph.microsoft.com/beta/deviceAppManagement/mobileApps?`$filter=isof('microsoft.graph.win32LobApp') and displayName eq '$safe'&`$select=id,displayName,createdDateTime"
    (Invoke-WingmanGraph -Method GET -Uri $uri).value
}
