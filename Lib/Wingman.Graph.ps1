#Requires -Version 7.0
<#
  Wingman.Graph.ps1
  Everything that talks to Microsoft Graph lives here. Payload builders are
  kept separate from the calls so they can be unit-tested without a tenant.
#>

Set-StrictMode -Version Latest

$script:GraphResourceAppId = '00000003-0000-0000-c000-000000000000'   # Microsoft Graph
$script:GraphCliAppId      = '14d82eec-204b-4c2f-b7e8-296a70dab67e'   # Microsoft Graph Command Line Tools (bootstrap sign-in)
$script:PublicRedirectUri  = 'http://localhost'

# ----------------------------------------------------------------------------
# Permission catalog: what Wingman asks for and why, in plain words.
# IDs are resolved against the Graph service principal at run time so they're
# always right for the tenant; nothing is hard-coded.
# ----------------------------------------------------------------------------
function Get-WingmanPermissionCatalog {
    [CmdletBinding()]
    param()
    @(
        [pscustomobject]@{
            Value    = 'DeviceManagementApps.ReadWrite.All'
            Title    = 'Create and update apps in Intune'
            Why      = 'Needed to make Win32 and winget apps and upload their content.'
            Required = $true
        }
        [pscustomobject]@{
            Value    = 'Group.Read.All'
            Title    = 'Look up groups'
            Why      = 'Lets you pick assignment groups by name instead of ID. Read only.'
            Required = $false
        }
        [pscustomobject]@{
            Value    = 'User.Read'
            Title    = 'Read your own profile'
            Why      = 'Standard for any sign-in so the tool can show who is logged in.'
            Required = $true
        }
    )
}

# Thin wrapper so tests can mock one function instead of the whole SDK.
function Invoke-WingmanGraph {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('GET','POST','PATCH','DELETE')][string]$Method,
        [Parameter(Mandatory)][string]$Uri,
        [hashtable]$Body
    )
    $params = @{ Method = $Method; Uri = $Uri; OutputType = 'PSObject' }
    if ($Body) {
        $params.Body        = ($Body | ConvertTo-Json -Depth 10)
        $params.ContentType = 'application/json'
    }
    Invoke-MgGraphRequest @params
}

# ----------------------------------------------------------------------------
# Sign-in for the wizard itself
# ----------------------------------------------------------------------------
function Connect-WingmanAdmin {
    [CmdletBinding()]
    param(
        [string]$TenantId,
        [switch]$TryGrantScope   # also ask for the scope that lets us consent without the browser
    )
    $scopes = @('Application.ReadWrite.All')
    if ($TryGrantScope) { $scopes += 'DelegatedPermissionGrant.ReadWrite.All' }

    $connect = @{ Scopes = $scopes; ClientId = $script:GraphCliAppId; NoWelcome = $true }
    if ($TenantId) { $connect.TenantId = $TenantId }
    Connect-MgGraph @connect | Out-Null

    $ctx = Get-MgContext
    $org = Invoke-WingmanGraph -Method GET -Uri 'https://graph.microsoft.com/v1.0/organization?$select=id,displayName'
    [pscustomobject]@{
        Account    = $ctx.Account
        TenantId   = $ctx.TenantId
        TenantName = $org.value[0].displayName
        Scopes     = $ctx.Scopes
        CanGrant   = ($ctx.Scopes -contains 'DelegatedPermissionGrant.ReadWrite.All')
    }
}

# Checks whether the signed-in user can actually create app registrations.
# Returns $true/$false and a plain-language reason.
function Test-WingmanCanCreateApps {
    [CmdletBinding()]
    param()
    $roles = Invoke-WingmanGraph -Method GET -Uri 'https://graph.microsoft.com/v1.0/me/memberOf/microsoft.graph.directoryRole?$select=displayName'
    $names = @($roles.value | ForEach-Object displayName)
    $ok = @('Global Administrator','Application Administrator','Cloud Application Administrator')
    $hit = $names | Where-Object { $_ -in $ok }
    if ($hit) {
        return [pscustomobject]@{ Ok = $true; Reason = "You are $($hit -join ', '). You can create app registrations." }
    }
    # Users without a role may still be allowed if the tenant permits it.
    $policy = Invoke-WingmanGraph -Method GET -Uri 'https://graph.microsoft.com/v1.0/policies/authorizationPolicy?$select=defaultUserRolePermissions'
    if ($policy.defaultUserRolePermissions.allowedToCreateApps) {
        return [pscustomobject]@{ Ok = $true; Reason = 'This tenant lets standard users create app registrations.' }
    }
    [pscustomobject]@{ Ok = $false; Reason = 'Your account cannot create app registrations. Ask for Cloud Application Administrator or have someone with that role run Wingman.' }
}

# ----------------------------------------------------------------------------
# Resolve permission names to the IDs the tenant's Graph service principal uses
# ----------------------------------------------------------------------------
function Resolve-WingmanPermission {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Value,
        [ValidateSet('Delegated','Application')][string]$Type = 'Delegated'
    )
    $uri = "https://graph.microsoft.com/v1.0/servicePrincipals?`$filter=appId eq '$script:GraphResourceAppId'&`$select=id,appId,oauth2PermissionScopes,appRoles"
    $sp = (Invoke-WingmanGraph -Method GET -Uri $uri).value | Select-Object -First 1
    if (-not $sp) { throw 'Could not find the Microsoft Graph service principal in this tenant.' }

    $pool = if ($Type -eq 'Delegated') { $sp.oauth2PermissionScopes } else { $sp.appRoles }
    foreach ($v in $Value) {
        $match = $pool | Where-Object { $_.value -eq $v } | Select-Object -First 1
        if (-not $match) { throw "Permission '$v' ($Type) does not exist on Microsoft Graph in this tenant." }
        [pscustomobject]@{
            Value      = $v
            Id         = $match.id
            Type       = if ($Type -eq 'Delegated') { 'Scope' } else { 'Role' }
            ResourceId = $sp.id      # service principal object ID, needed for consent
        }
    }
}

# ----------------------------------------------------------------------------
# Payload builders (pure, no network)
# ----------------------------------------------------------------------------
function New-WingmanApplicationBody {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DisplayName,
        [Parameter(Mandatory)][object[]]$Permission,      # output of Resolve-WingmanPermission
        [ValidateSet('Delegated','Certificate')][string]$AuthMode = 'Delegated'
    )
    if ($DisplayName -notmatch '^[\w .\-]{1,120}$') {
        throw 'Display name may only contain letters, numbers, spaces, dots, dashes and underscores.'
    }
    $access = @($Permission | ForEach-Object { @{ id = $_.Id; type = $_.Type } })
    $body = @{
        displayName            = $DisplayName
        signInAudience         = 'AzureADMyOrg'
        notes                  = 'Created by Wingman. Used by WinGetTuner to package winget apps and publish them to Intune.'
        tags                   = @('Wingman','WinGetTuner')
        requiredResourceAccess = @(
            @{ resourceAppId = $script:GraphResourceAppId; resourceAccess = $access }
        )
    }
    if ($AuthMode -eq 'Delegated') {
        $body.isFallbackPublicClient = $true
        $body.publicClient = @{ redirectUris = @($script:PublicRedirectUri) }
    }
    $body
}

function New-WingmanServicePrincipalBody {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$AppId)
    @{ appId = $AppId; tags = @('WindowsAzureActiveDirectoryIntegratedApp','Wingman') }
}

function New-WingmanGrantBody {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ClientServicePrincipalId,
        [Parameter(Mandatory)][string]$ResourceServicePrincipalId,
        [Parameter(Mandatory)][string[]]$Scope
    )
    @{
        clientId    = $ClientServicePrincipalId
        consentType = 'AllPrincipals'
        resourceId  = $ResourceServicePrincipalId
        scope       = ($Scope -join ' ')
    }
}

function Get-WingmanAdminConsentUrl {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TenantId,
        [Parameter(Mandatory)][string]$ClientId
    )
    "https://login.microsoftonline.com/$TenantId/adminconsent?client_id=$ClientId&redirect_uri=$([uri]::EscapeDataString($script:PublicRedirectUri))"
}

# ----------------------------------------------------------------------------
# Live operations
# ----------------------------------------------------------------------------
function Find-WingmanApplication {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$DisplayName)
    $safe = $DisplayName.Replace("'", "''")
    $uri  = "https://graph.microsoft.com/v1.0/applications?`$filter=displayName eq '$safe'&`$select=id,appId,displayName,createdDateTime,tags"
    (Invoke-WingmanGraph -Method GET -Uri $uri).value
}

function New-WingmanApplication {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$DisplayName,
        [Parameter(Mandatory)][string[]]$PermissionValue,
        [ValidateSet('Delegated','Certificate')][string]$AuthMode = 'Delegated',
        [scriptblock]$OnStep = { param($name) }
    )
    $permType = if ($AuthMode -eq 'Delegated') { 'Delegated' } else { 'Application' }
    $perms    = Resolve-WingmanPermission -Value $PermissionValue -Type $permType

    if (-not $PSCmdlet.ShouldProcess($DisplayName, 'Create app registration')) { return }

    & $OnStep 'application'
    $appBody = New-WingmanApplicationBody -DisplayName $DisplayName -Permission $perms -AuthMode $AuthMode
    $app     = Invoke-WingmanGraph -Method POST -Uri 'https://graph.microsoft.com/v1.0/applications' -Body $appBody

    & $OnStep 'servicePrincipal'
    $sp = Invoke-WingmanGraph -Method POST -Uri 'https://graph.microsoft.com/v1.0/servicePrincipals' -Body (New-WingmanServicePrincipalBody -AppId $app.appId)

    & $OnStep 'settings'
    [pscustomobject]@{
        ObjectId           = $app.id
        AppId              = $app.appId
        DisplayName        = $app.displayName
        ServicePrincipalId = $sp.id
        Permissions        = $perms
        AuthMode           = $AuthMode
    }
}

# Adds a certificate's public key to the registration (Certificate mode).
function Add-WingmanCertificate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ObjectId,
        [Parameter(Mandatory)][System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate
    )
    $body = @{
        keyCredentials = @(@{
            type        = 'AsymmetricX509Cert'
            usage       = 'Verify'
            key         = [Convert]::ToBase64String($Certificate.GetRawCertData())
            displayName = "Wingman $($Certificate.Thumbprint)"
        })
    }
    Invoke-WingmanGraph -Method PATCH -Uri "https://graph.microsoft.com/v1.0/applications/$ObjectId" -Body $body | Out-Null
}

# Tries to grant consent directly. Returns $true if it worked, $false if the
# caller should fall back to the browser flow.
function Grant-WingmanAdminConsent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ServicePrincipalId,
        [Parameter(Mandatory)][object[]]$Permission
    )
    $scopes = @($Permission | Where-Object Type -eq 'Scope')
    if (-not $scopes) { return $false }   # app-only roles are granted via appRoleAssignments; browser flow handles both
    $body = New-WingmanGrantBody -ClientServicePrincipalId $ServicePrincipalId -ResourceServicePrincipalId $scopes[0].ResourceId -Scope $scopes.Value
    try {
        Invoke-WingmanGraph -Method POST -Uri 'https://graph.microsoft.com/v1.0/oauth2PermissionGrants' -Body $body | Out-Null
        $true
    } catch {
        Write-Verbose "Direct grant not possible: $($_.Exception.Message)"
        $false
    }
}

# Polls until consent shows up (or gives up). Works for both delegated and app-only.
function Wait-WingmanConsent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ServicePrincipalId,
        [Parameter(Mandatory)][string[]]$Expected,
        [int]$TimeoutSeconds = 600,
        [int]$PollSeconds = 5
    )
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        if (Test-WingmanConsent -ServicePrincipalId $ServicePrincipalId -Expected $Expected) { return $true }
        Start-Sleep -Seconds $PollSeconds
    } while ((Get-Date) -lt $deadline)
    $false
}

function Test-WingmanConsent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ServicePrincipalId,
        [Parameter(Mandatory)][string[]]$Expected
    )
    $granted = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

    $grants = Invoke-WingmanGraph -Method GET -Uri "https://graph.microsoft.com/v1.0/servicePrincipals/$ServicePrincipalId/oauth2PermissionGrants"
    foreach ($g in @($grants.value)) {
        if ($g.consentType -eq 'AllPrincipals') { ($g.scope -split '\s+') | ForEach-Object { [void]$granted.Add($_) } }
    }
    $roles = Invoke-WingmanGraph -Method GET -Uri "https://graph.microsoft.com/v1.0/servicePrincipals/$ServicePrincipalId/appRoleAssignments"
    if (@($roles.value).Count -gt 0) {
        # Map role IDs back to names so app-only permissions count too
        $graphSp = (Invoke-WingmanGraph -Method GET -Uri "https://graph.microsoft.com/v1.0/servicePrincipals?`$filter=appId eq '$script:GraphResourceAppId'&`$select=appRoles").value[0]
        foreach ($r in $roles.value) {
            $name = ($graphSp.appRoles | Where-Object id -eq $r.appRoleId | Select-Object -First 1).value
            if ($name) { [void]$granted.Add($name) }
        }
    }
    foreach ($e in $Expected) { if (-not $granted.Contains($e)) { return $false } }
    $true
}

# Signs in as the new app and asks Intune for one app. Proves the whole chain works.
function Test-WingmanAccess {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TenantId,
        [Parameter(Mandatory)][string]$ClientId,
        [System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate
    )
    $connect = @{ TenantId = $TenantId; ClientId = $ClientId; NoWelcome = $true }
    if ($Certificate) { $connect.Certificate = $Certificate } else { $connect.Scopes = @('DeviceManagementApps.ReadWrite.All') }
    Connect-MgGraph @connect | Out-Null

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $r  = Invoke-WingmanGraph -Method GET -Uri 'https://graph.microsoft.com/v1.0/deviceAppManagement/mobileApps?$top=1&$count=true'
    $sw.Stop()
    [pscustomobject]@{
        Ok             = $true
        Milliseconds   = $sw.ElapsedMilliseconds
        AppCount       = $r.'@odata.count'
    }
}

function Remove-WingmanApplication {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param([Parameter(Mandatory)][string]$ObjectId)
    if ($PSCmdlet.ShouldProcess($ObjectId, 'Delete app registration')) {
        Invoke-WingmanGraph -Method DELETE -Uri "https://graph.microsoft.com/v1.0/applications/$ObjectId" | Out-Null
        # Also purge from the recycle bin so the name is free immediately
        try { Invoke-WingmanGraph -Method DELETE -Uri "https://graph.microsoft.com/v1.0/directory/deletedItems/$ObjectId" | Out-Null } catch { Write-Verbose 'Already purged.' }
    }
}
