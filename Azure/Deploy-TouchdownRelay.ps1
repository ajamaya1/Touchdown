#Requires -Version 7.4
#Requires -Modules Az.Accounts, Microsoft.Graph.Authentication
<#
  Builds the relay and the live view in your Azure. Safe to run again: it updates what is there.
  The time zone and how long things are kept stay as they are, unless you say otherwise.

  A second run also leaves alone what you changed in Azure: how long the log workspace keeps data, its daily limit,
  the kind of storage and its network limits, and the size of the server. It says what it keeps.

  You need, with one and the same account:
    Azure  Owner on the resource group. If there is no group yet, or a service has to be switched on: Owner on the subscription.
    Entra  Privileged Role Administrator, to let the relay read devices in Intune, and Cloud Application Administrator, for the
           sign-in of the live view. Global Administrator has both. PIM: switch them on first.

  -CheckOnly   ask Azure if the plan is valid, but build nothing
  -OnlyFileCertificates  trust only the certificates in -IntuneCaPath. Left out: the ones the relay trusts already stay too
  -LiveUpdates also build Azure SignalR, so the live view changes instantly. See Docs\Instant-Updates.md.
               Left out: what is there now. -LiveUpdates:$false turns it off, and the live view checks every 3 seconds again.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][guid]$TenantId,        # which company: test or production
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$IntuneCaPath,
    [string]$ResourceGroup = 'rg-touchdown',
    [string]$Location,                                       # only for the first run. Left out: where it is now, or southcentralus the first time
    [string]$TimeZone,                                       # left out: what is there now, or America/Chicago the first time
    [ValidateRange(1, 146000)][int]$RecordRetentionDays,     # policy records cannot be changed or deleted for this long. Left out: what is there now, or 365 the first time. The rule stays unlocked
    [switch]$ShortenRecordRetention,                         # needed to make that shorter than it is now
    [ValidateRange(7, 3650)][int]$RunDays,                   # a run goes off the live page's table when it was not heard from for this long. Left out: what is there now, or 30 the first time
    [ValidateRange(0, 23)][int]$ReportHour,                  # the hour of the daily summary, in the time zone above. Left out: what is there now, or 7 the first time
    [switch]$ReportWhenQuiet,                                # also send it when there were no setups. Left out: what is there now. -ReportWhenQuiet:$false turns it off
    [switch]$ImagedAt,                                       # look up the approximate place a computer was set up, from its internet address. Left out: what is there now, or on the first time. -ImagedAt:$false turns it off
    [switch]$LiveUpdates,
    [ValidateSet('Free_F1', 'Standard_S1')][string]$LiveUpdatesSku,      # Standard costs money. Left out: what is there now, or free
    [switch]$OnlyFileCertificates,
    [switch]$CheckOnly
)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
. "$here\Touchdown.Deploy.ps1"; . "$here\Touchdown.Alerts.ps1"
function Step($t) { Write-Host "`n$t" -ForegroundColor Cyan }

if ($TimeZone) { $TimeZone = Resolve-TdTimeZone $TimeZone }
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
Assert-TdSameAccount -Tenant $tenant -GraphTenant (Get-MgContext).TenantId -Me $me
Write-Host "Azure and Entra: $($me.userPrincipalName) in $(Get-TdCompanyText $tenant)"

$hash   = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes("$SubscriptionId/$ResourceGroup".ToLowerInvariant()))
$suffix = [Convert]::ToHexString($hash).Substring(0, 8).ToLowerInvariant()
$sub    = "/subscriptions/$SubscriptionId"
$rg     = "$sub/resourceGroups/$ResourceGroup"
$live   = "touchdown-live-$suffix"

Step 'Reading what is there now'
$given = @{}; foreach ($k in 'TimeZone', 'RecordRetentionDays', 'RunDays', 'ReportHour', 'LiveUpdatesSku') { if ($PSBoundParameters.ContainsKey($k)) { $given[$k] = $PSBoundParameters[$k] } }
if ($PSBoundParameters.ContainsKey('ReportWhenQuiet')) { $given.ReportWhenQuiet = [bool]$ReportWhenQuiet }
if ($PSBoundParameters.ContainsKey('ImagedAt')) { $given.ImagedAt = [bool]$ImagedAt }
if ($PSBoundParameters.ContainsKey('LiveUpdates')) { $given.LiveUpdates = [bool]$LiveUpdates }
$place = @(Get-TdPlace -Group $rg -Suffix $suffix); $gone = $null
if ("touchdown-$suffix" -notin $place.Name) { $gone = Get-TdDeletedVault -Subscription $sub -Name "touchdown-$suffix"; if ($gone) { $place += [pscustomobject]@{ Name = "$($gone.name) (deleted)"; Region = ("$($gone.properties.location)" -replace '\s').ToLowerInvariant() } } }
$Location = Select-TdRegion -There $place -Given $Location; Write-Host "  Region: $Location"
$there = Get-TdDeploySetting -Group $rg -Suffix $suffix
$keep = Select-TdDeploySetting -Now $there -Given $given -ShortenRecordRetention:$ShortenRecordRetention
Write-Host "  Time zone: $($keep.timeZone). Policy records are protected for $($keep.recordRetentionDays) days."
Write-Host "  Approximate place of each setup: $(if ($keep.ContainsKey('imagedAt')) { 'off' } else { 'on. -ImagedAt:$false turns it off' })."
$kept = @(Get-TdKeptText $keep); if ($kept.Count) { Write-Host '  Stays as it is now:'; $kept | ForEach-Object { Write-Host "    $_" } }

$ca = Join-TdIntuneCa -Pem $pem -Saved $there.intuneCa -OnlyFile:$OnlyFileCertificates; $pem = $ca.Pem
if ($ca.Damaged) { Write-Warning 'The Intune certificates saved in the relay cannot be read, so only the ones in your file are used.' }
if ($ca.Extra.Count) {
    Write-Host "  The relay also trusts $($ca.Extra.Count) Intune certificate(s) that are not in your file. $(if ($OnlyFileCertificates) { 'After this it does not, and computers that need them are refused:' } else { 'They stay:' })"
    $ca.Extra | ForEach-Object { Write-Host "    $($_.Subject), until $($_.NotAfter.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)), $($_.Thumbprint)" }
}
if ($gone -and $CheckOnly) { Write-Warning "The Key Vault $($gone.name) was deleted, and Azure still keeps its name. A real run asks if it may bring it back." } elseif ($gone) { Confirm-TdVaultReturn $gone }

if (-not $keep.liveUpdates -and $there.liveUpdatesSku -like 'Standard*') { Write-Warning "Instant updates are off, but touchdown-signalr-$suffix is still there and costs money. Delete it in the Azure portal if you do not need it." }

$template = Get-Content "$here\azuredeploy.json" -Raw | ConvertFrom-Json -Depth 60 -AsHashtable
$deployment = {
    param($clientId)
    $r = Set-TdRoleAssignment -Template $template -Group $rg -Suffix $suffix -Deployer $me.id -LiveUpdates:([bool]$keep.liveUpdates)
    if ($r.There) { Write-Host "  Role assignments: $($r.There) are there already, $($r.Added) to add." }
    if ($r.Old) { Write-Warning "$($r.Old) old role assignment(s) belong to another app, most likely this one before it was made again. They are not used. You can remove them in the Azure portal, under Access control (IAM), where they say 'Identity not found'.$(if ($r.OldRelay) { ' Do you send alerts by email? Then run Add-TouchdownAlerts.ps1 again for email, because Exchange only knows the old relay.' })" }
    $p = @{
        location = @{ value = $Location }; suffix = @{ value = $suffix }; deployerObjectId = @{ value = $me.id }; liveClientId = @{ value = $clientId }
        intuneCa = @{ value = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($pem)) }
    }
    foreach ($k in $keep.Keys) { $p[$k] = @{ value = $keep[$k] } }
    @{ properties = @{ mode = 'Incremental'; template = $template; parameters = $p } }
}

if ($CheckOnly) {
    Step 'Checking the plan (nothing is built)'
    $exists = (Invoke-Arm GET "${rg}?api-version=2021-04-01" -Allow 404).Code -eq 200
    if (-not $exists) { throw "Azure can only check against a resource group that exists. Create $ResourceGroup first, or run without -CheckOnly." }
    $r = Invoke-Arm POST "$rg/providers/Microsoft.Resources/deployments/touchdown/validate?api-version=2022-09-01" (& $deployment '00000000-0000-0000-0000-000000000000')
    Write-Host "Azure says: $($r.Data.properties.provisioningState ?? 'valid')"; return
}

Step 'Getting the subscription and resource group ready'
$providers = @('Microsoft.Web', 'Microsoft.Storage', 'Microsoft.KeyVault', 'Microsoft.OperationalInsights', 'Microsoft.Insights') + @(if ($keep.liveUpdates) { 'Microsoft.SignalRService' })
Register-TdProvider -Subscription $sub -Name $providers
# A group cannot change region, so keep one that is already there. What is inside it can be in another region.
if ((Invoke-Arm GET "${rg}?api-version=2021-04-01" -Allow 404).Code -eq 404) { [void](Invoke-Arm PUT "${rg}?api-version=2021-04-01" @{ location = $Location }) }
if ($gone) { Restore-TdVault -Group $rg -Vault $gone -Tenant $tenant; Write-Host "  $($gone.name) is back." }          # before the role assignments are read, because Azure removed the ones on it

Step 'Setting up sign-in for the live view'
$g = 'https://graph.microsoft.com/v1.0'
$app = (Invoke-MgGraphRequest GET "$g/applications?`$filter=displayName eq 'Touchdown live view'" -OutputType PSObject).value | Select-Object -First 1
$appBody = New-TdSignInBody -App $app -Address "https://$live.azurewebsites.net/.auth/login/aad/callback"
if ($app -and (Test-TdSignInApp $app $appBody)) { Write-Host '  The sign-in app is right already.' }
elseif ($app) { Invoke-MgGraphRequest PATCH "$g/applications/$($app.id)" -Body ($appBody | ConvertTo-Json -Depth 5) -ContentType 'application/json' | Out-Null }
else { $app = Invoke-MgGraphRequest POST "$g/applications" -Body ($appBody | ConvertTo-Json -Depth 5) -ContentType 'application/json' -OutputType PSObject }
$sp = (Invoke-MgGraphRequest GET "$g/servicePrincipals?`$filter=appId eq '$($app.appId)'" -OutputType PSObject).value | Select-Object -First 1
$isNew = -not $sp
if ($isNew) {
    # Only people you add can open the live view.
    $sp = Invoke-MgGraphRequest POST "$g/servicePrincipals" -Body (@{ appId = $app.appId; appRoleAssignmentRequired = $true } | ConvertTo-Json) -ContentType 'application/json' -OutputType PSObject
}
# Checked every time, because an earlier run may have stopped before this. You are added before the door closes, so you keep your way in.
if (Add-TdLiveViewer -Graph $g -AppId $sp.id -UserId $me.id) { Write-Host '  You are added to the live view.' }
if ($isNew -or $sp.appRoleAssignmentRequired) { Write-Host '  Only people you add can open the live view.' }
else {
    # Made some other way, or switched off since: everyone in the company could open it.
    Invoke-MgGraphRequest PATCH "$g/servicePrincipals/$($sp.id)" -Body (@{ appRoleAssignmentRequired = $true } | ConvertTo-Json) -ContentType 'application/json' | Out-Null
    Write-Warning 'The live view was open to everyone in your company. Fixed: only people you add can open it now. Add the others in Entra, under Enterprise applications, Touchdown live view, Users and groups.'
}

Step 'Building in Azure (a few minutes)'
$dep = "$rg/providers/Microsoft.Resources/deployments/touchdown"
[void](Invoke-Arm PUT "${dep}?api-version=2022-09-01" (& $deployment $app.appId))
do { Start-Sleep 10; $d = (Invoke-Arm GET "${dep}?api-version=2022-09-01").Data.properties; Write-Host "  $($d.provisioningState)" } while ($d.provisioningState -in 'Accepted', 'Running', 'Creating', 'Updating')
if ($d.provisioningState -ne 'Succeeded') { throw "The build failed: $($d.error | ConvertTo-Json -Depth 20)" }
$out = $d.outputs

Step 'Letting the relay look up devices in Intune (read only)'
$graphSp = (Invoke-MgGraphRequest GET "$g/servicePrincipals?`$filter=appId eq '00000003-0000-0000-c000-000000000000'" -OutputType PSObject).value[0]
$relaySp = $out.relayPrincipalId.value
$have = @((Invoke-MgGraphRequest GET "$g/servicePrincipals/$relaySp/appRoleAssignments" -OutputType PSObject).value.appRoleId)
$allow = {
    param($name)
    $role = $graphSp.appRoles | Where-Object { $_.value -eq $name -and $_.allowedMemberTypes -contains 'Application' }
    if (-not $role) { throw "Microsoft Graph has no permission called $name." }
    if ($role.id -notin $have) { Invoke-MgGraphRequest POST "$g/servicePrincipals/$relaySp/appRoleAssignments" -Body (@{ principalId = $relaySp; resourceId = $graphSp.id; appRoleId = $role.id } | ConvertTo-Json) -ContentType 'application/json' | Out-Null }
}
& $allow 'DeviceManagementManagedDevices.Read.All'
try { & $allow 'DeviceManagementServiceConfig.Read.All' } catch { Write-Warning "The relay may not read group tags yet, so sites come from the approximate place only. Everything else works. Run this script again later. $($_.Exception.Message)" }

# Before the code, so that the new page never runs without a list.
Step 'Choosing who is an admin'
$tok = (Get-AzAccessToken -ResourceUrl 'https://storage.azure.com/').Token
if ($tok -isnot [securestring]) { $tok = ConvertTo-SecureString $tok -AsPlainText -Force }
$first = $false
try {
    $first = Add-TdFirstAdmin -StorageName $out.recordsName.value -Token $tok -Name $me.userPrincipalName -Id $me.id
    if ($first) { Write-Host '  You are the first admin. Nobody else is on the list yet.' } else { Write-Host '  There is a list already. It stays as it is.' }
} catch { Write-Warning "$($_.Exception.Message) Until there is an admin, nobody can change the checklist on the page. Run Set-TouchdownAdmin.ps1 -StorageName $($out.recordsName.value) in a few minutes." }

Step 'Uploading the code'
$tok = (Get-AzAccessToken -ResourceUrl 'https://management.azure.com').Token
if ($tok -isnot [securestring]) { $tok = ConvertTo-SecureString $tok -AsPlainText -Force }
$unlisted = $false; $work = Join-Path ([IO.Path]::GetTempPath()) "touchdown-$([guid]::NewGuid())"
try {
    foreach ($x in @{ Folder = 'Relay'; Name = $out.relayName.value }, @{ Folder = 'LiveView'; Name = $out.liveName.value }) {
        $stage = Join-Path $work $x.Folder
        [void](New-Item -ItemType Directory $stage -Force)
        Copy-Item "$here\..\$($x.Folder)\*" $stage -Recurse
        if (-not (Test-Path "$stage\Modules")) { Copy-Item "$here\..\Relay\Modules" $stage -Recurse }
        if ($x.Folder -eq 'LiveView') { Copy-TdClientRule -Client "$here\..\Client" -Module "$stage\Modules\Touchdown.Relay" }
        $zip = "$stage.zip"; Compress-Archive "$stage\*" $zip
        $uri = "https://$($x.Name).scm.azurewebsites.net/api/zipdeploy?isAsync=false"
        for ($try = 1; ; $try++) {
            try { Invoke-WebRequest -Method Post -Uri $uri -InFile $zip -ContentType 'application/zip' -Authentication Bearer -Token $tok -TimeoutSec 300 | Out-Null; break }
            catch { if ($try -ge 6) { throw }; Write-Host '  Not ready yet, trying again in 20 seconds'; Start-Sleep 20 }
        }
        [void](Invoke-Arm POST "$rg/providers/Microsoft.Web/sites/$($x.Name)/syncfunctiontriggers?api-version=2023-12-01" -Allow 400, 409, 502, 503)
        $missing = @(Wait-TdFunctionList -Site "$rg/providers/Microsoft.Web/sites/$($x.Name)" -Folder $stage)
        if ($missing.Count) { $unlisted = $true; Write-Warning "The code for $($x.Name) is uploaded, but Azure does not list these functions yet: $($missing -join ', '). They will not run until it does. Restart $($x.Name) in the Azure portal, wait a minute, then look under Functions." }
        Write-Host "  $($x.Name)"
    }
} finally { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }

# After the code, because only the new code knows this file. Until it is there, the relay uses the list from before.
Step 'Getting the list of alert places ready'
if ($unlisted) { Write-Warning 'Not done, because Azure does not list every function yet. Alerts keep working the way they did. Run this script again later to use the Alerts tab.' }
else {
    try {
        $moved = Move-TdAlert -Vault $out.vaultName.value -Storage $out.recordsName.value
        if ($null -eq $moved) { Write-Host '  There is a list already. It stays as it is.' } elseif ($moved) { Write-Host "  Moved $moved place(s). Alerts go to the same places as before." } else { Write-Host '  There are no places yet.' }
    } catch { Write-Warning "$($_.Exception.Message) The Alerts tab on the builder page cannot be used until this works." }
}

Step 'Done'
[pscustomobject]@{
    RelayUrl = "https://$($out.relayName.value).azurewebsites.net"
    LiveView = "https://$($out.liveName.value).azurewebsites.net/board"
    Builder  = "https://$($out.liveName.value).azurewebsites.net/builder"
    KeyVault = $out.vaultName.value
    Records  = $out.recordsName.value
} | Format-List
if ($first) { Write-Warning 'Only you can open the live view and the builder now. Add the others on the builder page, also people who could open the live view before. They need to be in Entra too, under Enterprise applications, Touchdown live view, Users and groups.' }
Write-Host 'Next: set up alerts in Teams or by email with Add-TouchdownAlerts.ps1'
Write-Host "Then: put your checklist online with Set-TouchdownChecklist.ps1 -StorageName $($out.recordsName.value)"
