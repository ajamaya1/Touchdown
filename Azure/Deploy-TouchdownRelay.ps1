#Requires -Version 7.4
#Requires -Modules Az.Accounts, Microsoft.Graph.Authentication
<#
  Builds the relay and the live view in your Azure. Safe to run again: it updates what is there.

  You need: Owner on the resource group (or rights to create one), and an Entra role
  that can register apps and approve permissions (Privileged Role Administrator).

  -CheckOnly   ask Azure if the plan is valid, but build nothing
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][guid]$TenantId,        # which company: test or production
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$IntuneCaPath,
    [string]$ResourceGroup = 'rg-touchdown',
    [string]$Location = 'southcentralus',
    [string]$TimeZone = 'America/Chicago',
    [switch]$CheckOnly
)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
function Step($t) { Write-Host "`n$t" -ForegroundColor Cyan }

function Invoke-Arm {
    param([string]$Method, [string]$Path, $Body, [int[]]$Allow = @())
    $a = @{ Method = $Method; Path = $Path }
    if ($null -ne $Body) { $a.Payload = $Body | ConvertTo-Json -Depth 60 -Compress }
    $r = Invoke-AzRestMethod @a
    if ($r.StatusCode -ge 400 -and $r.StatusCode -notin $Allow) { throw "Azure said no ($($r.StatusCode)): $($r.Content)" }
    [pscustomobject]@{ Code = $r.StatusCode; Data = $(if ($r.Content) { $r.Content | ConvertFrom-Json -Depth 60 }) }
}

$pem = Get-Content $IntuneCaPath -Raw
$cas = [Security.Cryptography.X509Certificates.X509Certificate2Collection]::new(); $cas.ImportFromPem($pem)
if (-not ($cas | Where-Object { $_.Subject -eq $_.Issuer })) { throw "$IntuneCaPath has no root certificate. Make it again with Export-IntuneCa.ps1." }

Step 'Signing in'
$ctx = Get-AzContext
if (-not $ctx -or $ctx.Subscription.Id -ne $SubscriptionId -or $ctx.Tenant.Id -ne "$TenantId") { Connect-AzAccount -Tenant $TenantId -Subscription $SubscriptionId | Out-Null }
$tenant = (Get-AzContext).Tenant.Id
if ($tenant -ne "$TenantId") { throw "Signed in to the wrong tenant ($tenant). Nothing was changed." }
Connect-MgGraph -TenantId $tenant -NoWelcome -Scopes 'Application.ReadWrite.All', 'AppRoleAssignment.ReadWrite.All', 'User.Read'
$me = Invoke-MgGraphRequest GET 'https://graph.microsoft.com/v1.0/me?$select=id,userPrincipalName' -OutputType PSObject
Write-Host "Azure and Entra: $($me.userPrincipalName)"

$hash   = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes("$SubscriptionId/$ResourceGroup".ToLowerInvariant()))
$suffix = [Convert]::ToHexString($hash).Substring(0, 8).ToLowerInvariant()
$sub    = "/subscriptions/$SubscriptionId"
$rg     = "$sub/resourceGroups/$ResourceGroup"
$live   = "touchdown-live-$suffix"
$template = Get-Content "$here\azuredeploy.json" -Raw | ConvertFrom-Json -Depth 60 -AsHashtable
$deployment = {
    param($clientId)
    @{ properties = @{ mode = 'Incremental'; template = $template; parameters = @{
        location = @{ value = $Location }; suffix = @{ value = $suffix }; deployerObjectId = @{ value = $me.id }; liveClientId = @{ value = $clientId }
        timeZone = @{ value = $TimeZone }; intuneCa = @{ value = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($pem)) }
    } } }
}

if ($CheckOnly) {
    Step 'Checking the plan (nothing is built)'
    $exists = (Invoke-Arm GET "${rg}?api-version=2021-04-01" -Allow 404).Code -eq 200
    if (-not $exists) { throw "Azure can only check against a resource group that exists. Create $ResourceGroup first, or run without -CheckOnly." }
    $r = Invoke-Arm POST "$rg/providers/Microsoft.Resources/deployments/touchdown/validate?api-version=2022-09-01" (& $deployment '00000000-0000-0000-0000-000000000000')
    Write-Host "Azure says: $($r.Data.properties.provisioningState ?? 'valid')"; return
}

Step 'Getting the subscription and resource group ready'
foreach ($p in 'Microsoft.Web', 'Microsoft.Storage', 'Microsoft.KeyVault', 'Microsoft.OperationalInsights', 'Microsoft.Insights') { [void](Invoke-Arm POST "$sub/providers/$p/register?api-version=2021-04-01") }
[void](Invoke-Arm PUT "${rg}?api-version=2021-04-01" @{ location = $Location })

Step 'Setting up sign-in for the live view'
$g = 'https://graph.microsoft.com/v1.0'
$app = (Invoke-MgGraphRequest GET "$g/applications?`$filter=displayName eq 'Touchdown live view'" -OutputType PSObject).value | Select-Object -First 1
$appBody = @{ displayName = 'Touchdown live view'; signInAudience = 'AzureADMyOrg'; web = @{ redirectUris = @("https://$live.azurewebsites.net/.auth/login/aad/callback"); implicitGrantSettings = @{ enableIdTokenIssuance = $true } } }
if ($app) { Invoke-MgGraphRequest PATCH "$g/applications/$($app.id)" -Body ($appBody | ConvertTo-Json -Depth 5) -ContentType 'application/json' | Out-Null }
else { $app = Invoke-MgGraphRequest POST "$g/applications" -Body ($appBody | ConvertTo-Json -Depth 5) -ContentType 'application/json' -OutputType PSObject }
$sp = (Invoke-MgGraphRequest GET "$g/servicePrincipals?`$filter=appId eq '$($app.appId)'" -OutputType PSObject).value | Select-Object -First 1
if (-not $sp) {
    # Only people you add can open the live view. You are added to start with.
    $sp = Invoke-MgGraphRequest POST "$g/servicePrincipals" -Body (@{ appId = $app.appId; appRoleAssignmentRequired = $true } | ConvertTo-Json) -ContentType 'application/json' -OutputType PSObject
    Invoke-MgGraphRequest POST "$g/servicePrincipals/$($sp.id)/appRoleAssignedTo" -Body (@{ principalId = $me.id; resourceId = $sp.id; appRoleId = [guid]::Empty.ToString() } | ConvertTo-Json) -ContentType 'application/json' | Out-Null
}

Step 'Building in Azure (a few minutes)'
$dep = "$rg/providers/Microsoft.Resources/deployments/touchdown"
[void](Invoke-Arm PUT "${dep}?api-version=2022-09-01" (& $deployment $app.appId))
do { Start-Sleep 10; $d = (Invoke-Arm GET "${dep}?api-version=2022-09-01").Data.properties; Write-Host "  $($d.provisioningState)" } while ($d.provisioningState -in 'Accepted', 'Running', 'Creating', 'Updating')
if ($d.provisioningState -ne 'Succeeded') { throw "The build failed: $($d.error | ConvertTo-Json -Depth 20)" }
$out = $d.outputs

Step 'Letting the relay look up devices in Intune (read only)'
$graphSp = (Invoke-MgGraphRequest GET "$g/servicePrincipals?`$filter=appId eq '00000003-0000-0000-c000-000000000000'" -OutputType PSObject).value[0]
$role = $graphSp.appRoles | Where-Object { $_.value -eq 'DeviceManagementManagedDevices.Read.All' -and $_.allowedMemberTypes -contains 'Application' }
$relaySp = $out.relayPrincipalId.value
$have = (Invoke-MgGraphRequest GET "$g/servicePrincipals/$relaySp/appRoleAssignments" -OutputType PSObject).value | Where-Object appRoleId -eq $role.id
if (-not $have) { Invoke-MgGraphRequest POST "$g/servicePrincipals/$relaySp/appRoleAssignments" -Body (@{ principalId = $relaySp; resourceId = $graphSp.id; appRoleId = $role.id } | ConvertTo-Json) -ContentType 'application/json' | Out-Null }

Step 'Uploading the code'
$tok = (Get-AzAccessToken -ResourceUrl 'https://management.azure.com').Token
if ($tok -isnot [securestring]) { $tok = ConvertTo-SecureString $tok -AsPlainText -Force }
$work = Join-Path ([IO.Path]::GetTempPath()) "touchdown-$([guid]::NewGuid())"
try {
    foreach ($x in @{ Folder = 'Relay'; Name = $out.relayName.value }, @{ Folder = 'LiveView'; Name = $out.liveName.value }) {
        $stage = Join-Path $work $x.Folder
        [void](New-Item -ItemType Directory $stage -Force)
        Copy-Item "$here\..\$($x.Folder)\*" $stage -Recurse
        if (-not (Test-Path "$stage\Modules")) { Copy-Item "$here\..\Relay\Modules" $stage -Recurse }
        $zip = "$stage.zip"; Compress-Archive "$stage\*" $zip
        $uri = "https://$($x.Name).scm.azurewebsites.net/api/zipdeploy?isAsync=false"
        for ($try = 1; ; $try++) {
            try { Invoke-WebRequest -Method Post -Uri $uri -InFile $zip -ContentType 'application/zip' -Authentication Bearer -Token $tok -TimeoutSec 300 | Out-Null; break }
            catch { if ($try -ge 6) { throw }; Write-Host '  Not ready yet, trying again in 20 seconds'; Start-Sleep 20 }
        }
        [void](Invoke-Arm POST "$rg/providers/Microsoft.Web/sites/$($x.Name)/syncfunctiontriggers?api-version=2023-12-01" -Allow 400, 409, 502, 503)
        Write-Host "  $($x.Name)"
    }
} finally { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }

Step 'Done'
[pscustomobject]@{
    RelayUrl = "https://$($out.relayName.value).azurewebsites.net"
    LiveView = "https://$($out.liveName.value).azurewebsites.net/board"
    KeyVault = $out.vaultName.value
} | Format-List
Write-Host "Next: add a Teams or Slack channel with Set-TouchdownWebhook.ps1 -VaultName $($out.vaultName.value)"
