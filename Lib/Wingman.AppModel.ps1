#Requires -Version 7.0
<#
  Wingman.AppModel.ps1
  Everything a Win32 app can carry in Intune, built as plain payload functions
  so each piece can be tested without a tenant.

  Split out from Wingman.Intune.ps1 (which owns the upload mechanics) because
  the field surface here is large and changes on a different schedule.
#>

Set-StrictMode -Version Latest

# ---------------------------------------------------------------------------
# Windows releases Intune accepts as a minimum, newest first.
# ---------------------------------------------------------------------------
function Get-WingmanWindowsRelease {
    [CmdletBinding()]
    param()
    @(
        [pscustomobject]@{ Value = 'windows11_23H2'; Title = 'Windows 11 23H2' }
        [pscustomobject]@{ Value = 'windows11_22H2'; Title = 'Windows 11 22H2' }
        [pscustomobject]@{ Value = 'windows11_21H2'; Title = 'Windows 11 21H2' }
        [pscustomobject]@{ Value = 'win10_22H2';     Title = 'Windows 10 22H2' }
        [pscustomobject]@{ Value = 'win10_21H2';     Title = 'Windows 10 21H2' }
        [pscustomobject]@{ Value = 'win10_20H2';     Title = 'Windows 10 20H2' }
        [pscustomobject]@{ Value = 'win10_2004';     Title = 'Windows 10 2004' }
        [pscustomobject]@{ Value = 'win10_1909';     Title = 'Windows 10 1909' }
        [pscustomobject]@{ Value = 'win10_1809';     Title = 'Windows 10 1809' }
        [pscustomobject]@{ Value = 'win10_1607';     Title = 'Windows 10 1607' }
    )
}

# ---------------------------------------------------------------------------
# Requirement rules — checked before Intune attempts the install
# ---------------------------------------------------------------------------
function New-WingmanRequirementRule {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('File','Registry','Script')][string]$Kind,

        [string]$Path,
        [string]$FileOrFolderName,
        [ValidateSet('exists','doesNotExist','modifiedDate','createdDate','sizeInMB','version')][string]$FileCheck = 'exists',

        [string]$RegistryKey,
        [string]$RegistryValue,
        [ValidateSet('exists','doesNotExist','string','integer','version')][string]$RegistryCheck = 'exists',

        [string]$ScriptContent,
        [ValidateSet('string','dateTime','integer','float','version','boolean')][string]$ScriptOutputType = 'string',
        [switch]$RunAs32Bit,
        [switch]$EnforceSignatureCheck,
        [ValidateSet('system','user')][string]$RunAsAccount = 'system',

        [ValidateSet('notConfigured','equal','notEqual','greaterThan','greaterThanOrEqual','lessThan','lessThanOrEqual')][string]$Operator = 'notConfigured',
        [string]$ComparisonValue,
        [switch]$Check32BitOn64System
    )
    switch ($Kind) {
        'File' {
            if (-not $Path -or -not $FileOrFolderName) { throw 'A file requirement needs a folder and a file or folder name.' }
            @{
                '@odata.type'        = '#microsoft.graph.win32LobAppFileSystemRequirement'
                path                 = $Path
                fileOrFolderName     = $FileOrFolderName
                detectionType        = $FileCheck
                operator             = $Operator
                detectionValue       = $ComparisonValue
                check32BitOn64System = [bool]$Check32BitOn64System
            }
        }
        'Registry' {
            if (-not $RegistryKey) { throw 'A registry requirement needs a key path.' }
            @{
                '@odata.type'        = '#microsoft.graph.win32LobAppRegistryRequirement'
                keyPath              = $RegistryKey
                valueName            = $RegistryValue
                detectionType        = $RegistryCheck
                operator             = $Operator
                detectionValue       = $ComparisonValue
                check32BitOn64System = [bool]$Check32BitOn64System
            }
        }
        'Script' {
            if (-not $ScriptContent) { throw 'A script requirement needs script content.' }
            @{
                '@odata.type'          = '#microsoft.graph.win32LobAppPowerShellScriptRequirement'
                displayName            = 'Wingman requirement script'
                scriptContent          = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($ScriptContent))
                enforceSignatureCheck  = [bool]$EnforceSignatureCheck
                runAs32Bit             = [bool]$RunAs32Bit
                runAsAccount           = $RunAsAccount
                detectionType          = $ScriptOutputType
                operator               = $Operator
                detectionValue         = $ComparisonValue
            }
        }
    }
}

# ---------------------------------------------------------------------------
# Script detection — the escape hatch when no rule fits
# ---------------------------------------------------------------------------
function New-WingmanScriptDetectionRule {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ScriptContent,
        [switch]$RunAs32Bit,
        [switch]$EnforceSignatureCheck
    )
    @{
        '@odata.type'         = '#microsoft.graph.win32LobAppPowerShellScriptDetection'
        scriptContent         = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($ScriptContent))
        enforceSignatureCheck = [bool]$EnforceSignatureCheck
        runAs32Bit            = [bool]$RunAs32Bit
    }
}

# ---------------------------------------------------------------------------
# Return codes — the table Intune uses to read the installer's exit code
# ---------------------------------------------------------------------------
function Get-WingmanDefaultReturnCode {
    [CmdletBinding()]
    param()
    @(
        [pscustomobject]@{ ReturnCode = 0;    Type = 'success';    Meaning = 'Installed' }
        [pscustomobject]@{ ReturnCode = 1707; Type = 'success';    Meaning = 'Installed' }
        [pscustomobject]@{ ReturnCode = 3010; Type = 'softReboot'; Meaning = 'Installed, restart needed' }
        [pscustomobject]@{ ReturnCode = 1641; Type = 'hardReboot'; Meaning = 'Installer forced a restart' }
        [pscustomobject]@{ ReturnCode = 1618; Type = 'retry';      Meaning = 'Another install was running' }
    )
}

function New-WingmanReturnCodeTable {
    [CmdletBinding()]
    param([object[]]$ReturnCode)
    $src = if ($ReturnCode) { $ReturnCode } else { Get-WingmanDefaultReturnCode }
    @($src | ForEach-Object { @{ returnCode = [int]$_.ReturnCode; type = $_.Type } })
}

# ---------------------------------------------------------------------------
# Relationships — dependencies and supersedence
# ---------------------------------------------------------------------------
function New-WingmanDependencyBody {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TargetAppId,
        [ValidateSet('detect','autoInstall')][string]$DependencyType = 'autoInstall'
    )
    @{
        '@odata.type'  = '#microsoft.graph.mobileAppDependency'
        targetId       = $TargetAppId
        dependencyType = $DependencyType
    }
}

function New-WingmanSupersedenceBody {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TargetAppId,
        [ValidateSet('update','replace')][string]$SupersedenceType = 'update'
    )
    @{
        '@odata.type'     = '#microsoft.graph.mobileAppSupersedence'
        targetId          = $TargetAppId
        supersedenceType  = $SupersedenceType
    }
}

# 'update' keeps user data, 'replace' uninstalls the old app first. Explaining
# the difference in the UI is worth more than the enum name.
function Get-WingmanSupersedenceChoice {
    [CmdletBinding()]
    param()
    @(
        [pscustomobject]@{ Value = 'update';  Title = 'Update over the top'; Why = 'Installs on top of the old version. Keeps settings and data.' }
        [pscustomobject]@{ Value = 'replace'; Title = 'Uninstall first';     Why = 'Removes the old app, then installs this one. Use when versions conflict.' }
    )
}

# ---------------------------------------------------------------------------
# Assignments — the full settings surface
# ---------------------------------------------------------------------------
function New-WingmanAssignmentTarget {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Group','AllDevices','AllUsers')][string]$Kind,
        [string]$GroupId,
        [switch]$Exclude,
        [string]$FilterId,
        [ValidateSet('include','exclude','none')][string]$FilterMode = 'none'
    )
    $t = switch ($Kind) {
        'Group' {
            if (-not $GroupId) { throw 'A group target needs a group ID.' }
            if ($Exclude) { @{ '@odata.type' = '#microsoft.graph.exclusionGroupAssignmentTarget'; groupId = $GroupId } }
            else          { @{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget';          groupId = $GroupId } }
        }
        'AllDevices' { @{ '@odata.type' = '#microsoft.graph.allDevicesAssignmentTarget' } }
        'AllUsers'   { @{ '@odata.type' = '#microsoft.graph.allLicensedUsersAssignmentTarget' } }
    }
    if ($FilterId -and $FilterMode -ne 'none') {
        $t.deviceAndAppManagementAssignmentFilterId   = $FilterId
        $t.deviceAndAppManagementAssignmentFilterType = $FilterMode
    } else {
        $t.deviceAndAppManagementAssignmentFilterType = 'none'
    }
    $t
}

function New-WingmanAssignmentSettings {
    [CmdletBinding()]
    param(
        [ValidateSet('showAll','showReboot','hideAll')][string]$Notifications = 'showAll',
        [ValidateSet('notConfigured','foreground')][string]$DeliveryOptimization = 'notConfigured',

        [int]$RestartGraceMinutes,
        [int]$RestartCountdownMinutes = 15,
        [int]$RestartSnoozeMinutes    = 240,

        [datetime]$AvailableFrom,
        [datetime]$Deadline,
        [switch]$UseLocalTime,

        [switch]$AutoUpdateSuperseded
    )
    $s = @{
        '@odata.type'                = '#microsoft.graph.win32LobAppAssignmentSettings'
        notifications                = $Notifications
        deliveryOptimizationPriority = $DeliveryOptimization
    }

    # Only send restart settings when a grace period is actually configured;
    # sending nulls makes Intune show "restart required immediately".
    if ($PSBoundParameters.ContainsKey('RestartGraceMinutes')) {
        $s.restartSettings = @{
            '@odata.type'                             = '#microsoft.graph.win32LobAppRestartSettings'
            gracePeriodInMinutes                      = $RestartGraceMinutes
            countdownDisplayBeforeRestartInMinutes    = $RestartCountdownMinutes
            restartNotificationSnoozeDurationInMinutes = $RestartSnoozeMinutes
        }
    }

    if ($PSBoundParameters.ContainsKey('AvailableFrom') -or $PSBoundParameters.ContainsKey('Deadline')) {
        if ($PSBoundParameters.ContainsKey('AvailableFrom') -and $PSBoundParameters.ContainsKey('Deadline') -and $Deadline -lt $AvailableFrom) {
            throw 'The deadline is before the app becomes available. Move the deadline later.'
        }
        $fmt = { param($d) if ($UseLocalTime) { $d.ToString('yyyy-MM-ddTHH:mm:ss.fffZ') } else { $d.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ') } }
        $s.installTimeSettings = @{
            '@odata.type'    = '#microsoft.graph.mobileAppInstallTimeSettings'
            useLocalTime     = [bool]$UseLocalTime
            startDateTime    = if ($PSBoundParameters.ContainsKey('AvailableFrom')) { & $fmt $AvailableFrom } else { $null }
            deadlineDateTime = if ($PSBoundParameters.ContainsKey('Deadline'))      { & $fmt $Deadline }      else { $null }
        }
    }

    if ($AutoUpdateSuperseded) {
        $s.autoUpdateSettings = @{
            '@odata.type'            = '#microsoft.graph.win32LobAppAutoUpdateSettings'
            autoUpdateSupersededApps = 'enabled'
        }
    }
    $s
}

function New-WingmanFullAssignmentBody {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Target,
        [Parameter(Mandatory)][ValidateSet('required','available','uninstall','availableWithoutEnrollment')][string]$Intent,
        [hashtable]$Settings
    )
    # Intune rejects settings on an exclusion target.
    $isExclusion = $Target['@odata.type'] -eq '#microsoft.graph.exclusionGroupAssignmentTarget'
    $a = @{
        '@odata.type' = '#microsoft.graph.mobileAppAssignment'
        intent        = $Intent
        target        = $Target
    }
    if (-not $isExclusion) { $a.settings = if ($Settings) { $Settings } else { New-WingmanAssignmentSettings } }
    $a
}

function Get-WingmanNotificationChoice {
    [CmdletBinding()]
    param()
    @(
        [pscustomobject]@{ Value = 'showAll';    Title = 'Show all notifications';       Why = 'The person sees install progress and restart prompts.' }
        [pscustomobject]@{ Value = 'showReboot'; Title = 'Only restart notifications';   Why = 'Installs quietly, but still warns before a restart.' }
        [pscustomobject]@{ Value = 'hideAll';    Title = 'Hide all notifications';       Why = 'Nothing is shown. Use for silent background deployments.' }
    )
}

function Get-WingmanIntentChoice {
    [CmdletBinding()]
    param()
    @(
        [pscustomobject]@{ Value = 'required';  Title = 'Required';  Why = 'Installs automatically on every device in the group.' }
        [pscustomobject]@{ Value = 'available'; Title = 'Available'; Why = 'Appears in Company Portal for people to install themselves.' }
        [pscustomobject]@{ Value = 'uninstall'; Title = 'Uninstall'; Why = 'Removes the app from devices in the group.' }
    )
}

# ---------------------------------------------------------------------------
# Tenant lookups — scope tags, categories, filters, apps to depend on
# ---------------------------------------------------------------------------
function Get-WingmanScopeTag {
    [CmdletBinding()]
    param()
    (Invoke-WingmanGraph -Method GET -Uri 'https://graph.microsoft.com/beta/deviceManagement/roleScopeTags?$select=id,displayName,description').value
}

function Get-WingmanAppCategory {
    [CmdletBinding()]
    param()
    (Invoke-WingmanGraph -Method GET -Uri 'https://graph.microsoft.com/beta/deviceAppManagement/mobileAppCategories?$select=id,displayName').value
}

function Get-WingmanAssignmentFilter {
    [CmdletBinding()]
    param()
    $uri = "https://graph.microsoft.com/beta/deviceManagement/assignmentFilters?`$select=id,displayName,platform,rule"
    (Invoke-WingmanGraph -Method GET -Uri $uri).value | Where-Object { $_.platform -in 'windows10AndLater', 'unknownFutureValue' }
}

function Find-WingmanRelatableApp {
    [CmdletBinding()]
    param([string]$Query, [int]$Top = 25)
    $filter = "isof('microsoft.graph.win32LobApp')"
    if ($Query) {
        $safe = $Query.Replace("'", "''")
        $filter += " and contains(displayName,'$safe')"
    }
    $uri = "https://graph.microsoft.com/beta/deviceAppManagement/mobileApps?`$filter=$([uri]::EscapeDataString($filter))&`$select=id,displayName,displayVersion&`$top=$Top"
    (Invoke-WingmanGraph -Method GET -Uri $uri).value
}

# Categories attach by reference after the app exists, not in the create body.
function Add-WingmanAppCategory {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$AppId,
        [Parameter(Mandatory)][string[]]$CategoryId
    )
    foreach ($c in $CategoryId) {
        $body = @{ '@odata.id' = "https://graph.microsoft.com/beta/deviceAppManagement/mobileAppCategories/$c" }
        Invoke-WingmanGraph -Method POST -Uri "https://graph.microsoft.com/beta/deviceAppManagement/mobileApps/$AppId/categories/`$ref" -Body $body | Out-Null
    }
}

function Set-WingmanAppRelationship {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$AppId,
        [hashtable[]]$Relationship = @()
    )
    if (-not $Relationship.Count) { return }
    $body = @{ relationships = $Relationship }
    Invoke-WingmanGraph -Method POST -Uri "https://graph.microsoft.com/beta/deviceAppManagement/mobileApps/$AppId/updateRelationships" -Body $body | Out-Null
}
