#Requires -Version 7.4
#Requires -Modules Az.Accounts
<#
  Builds the relay and the live view in your Azure. Safe to run again: it updates what is there.
  The time zone and how long things are kept stay as they are, unless you say otherwise.

  A second run also leaves alone what you changed in Azure: how long the log workspace keeps data, its daily limit,
  the kind of storage and its network limits, and the size of the server. It says what it keeps.

  You sign in once, with Azure. These are the roles that account needs:
    Azure  Owner on the resource group. If there is no group yet, or a service has to be switched on: Owner on the subscription.
    Entra  Privileged Role Administrator, to let the relay read devices in Intune, and Cloud Application Administrator, for the
           sign-in of the live view. Global Administrator has both. -AppSearch needs the first one too. PIM: switch them on first.

  Your own account gets access to the files and the alert links only while this runs. It keeps no right.

  -CheckOnly   ask Azure if the plan is valid, but build nothing
  -Package     go back to an earlier version: give a folder under Output\Deployed. Every run keeps what it uploaded there, with the version and the time in the name.
               Only the code of the two apps goes back. Settings, records and alerts stay as they are. It needs no certificate file and no role in Entra
  -PassThru    give the addresses and names back to another script, instead of showing them
  -TroubleEmail  send an email when the relay itself is in trouble: its timer stopped for an hour, or it refused 20 or more reports in an hour.
               Also when an alert could not be sent. Off by default, because Azure Monitor charges for the three rules: about 1.50 US dollars a month together. Look it up in the Azure pricing calculator.
               Azure sends the email, so it also works when the relay is down. -TroubleEmail off removes it again
  -RemoveUnknownSettings  do not ask about app settings that somebody added by hand in Azure. They are removed, because every run writes the whole list again
  -OnlyFileCertificates  trust only the certificates in -IntuneCaPath. Left out: the ones the relay trusts already stay too
  -WallTv      digital signage on a TV, with an 8-digit code instead of a Microsoft sign-in. Three addresses open for everybody then: /tv, /tv-code and /tv-data.
               After the build this checks that nothing else is open. If that is not certain, it switches the TVs off again and says so
  -AppSearch   let admins look up your apps in Intune in the Configurator, so they do not have to type them in. Off by default.
               It gives the live view one right in Microsoft Graph: DeviceManagementApps.Read.All. That reads every app in Intune with its settings, app policies and who it is assigned to,
               and can change nothing. Left out: what is there now. -AppSearch:$false takes the right away again
  -SignInAppId   the client ID of the sign-in app in Entra. Only needed when this script says it is not sure which app is yours
  -RecordsLock   also put a delete lock on the container with policy records. Off by default: Touchdown cannot be removed while it is there. -RecordsLock:$false takes it off
  -CustomDomain  an own name for the live view, like touchdown.contoso.example, with a free certificate. It shows the two DNS records you need, and goes on when they are there.
               The name Azure gives keeps working. Left out: what is there now. -CustomDomain off takes the name away again
  -LiveUpdates also build Azure SignalR, so the live view changes instantly. See Docs\Instant-Updates.md.
               Left out: what is there now. -LiveUpdates:$false turns it off, and the live view checks every 3 seconds again.
#>
[CmdletBinding(DefaultParameterSetName = 'Build')]
param(
    [Parameter(Mandatory)][guid]$TenantId,        # which company: test or production
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory, ParameterSetName = 'Build')][string]$IntuneCaPath,
    [Parameter(Mandatory, ParameterSetName = 'Package')][string]$Package,
    [string]$ResourceGroup = 'rg-touchdown',
    [string]$Location,                                       # only for the first run. Left out: where it is now, or southcentralus the first time
    [string]$TimeZone,                                       # left out: what is there now, or America/Chicago the first time
    [ValidateRange(1, 146000)][int]$RecordRetentionDays,     # policy records cannot be changed or deleted for this long. Left out: what is there now, or 365 the first time. The rule stays unlocked
    [switch]$ShortenRecordRetention,                         # needed to make that shorter than it is now
    [ValidateRange(7, 3650)][int]$RunDays,                   # a run goes off the live page's table when it was not heard from for this long. Left out: what is there now, or 30 the first time
    [ValidateRange(0, 23)][int]$ReportHour,                  # the hour of the daily summary, in the time zone above. Left out: what is there now, or 7 the first time
    [switch]$ReportWhenQuiet,                                # also send it when there were no setups. Left out: what is there now. -ReportWhenQuiet:$false turns it off
    [switch]$ImagedAt,                                       # look up the approximate location where a computer was set up, from its internet address. Left out: what is there now, or on the first time. -ImagedAt:$false turns it off
    [switch]$WallTv,                                         # digital signage on a TV with an 8-digit code, without a Microsoft sign-in. Left out: what is there now, or off. It opens three addresses without a sign-in. -WallTv:$false turns it off
    [switch]$AppSearch,                                      # look up apps in Intune from the Configurator. Left out: what is there now, or off. -AppSearch:$false turns it off
    [switch]$RecordsLock,                                    # left out: what is there now, or off
    [string]$CustomDomain,                                   # left out: what is there now, or none
    [guid]$SignInAppId,
    [switch]$LiveUpdates,
    [ValidateSet('Free_F1', 'Standard_S1')][string]$LiveUpdatesSku,      # Standard costs money. Left out: what is there now, or free
    [ValidatePattern('\A(off|[^@\s,;<>"'']+@[^@\s,;<>"'']+\.[^@\s,;<>"'']+)\z')][string]$TroubleEmail,      # left out: what is there now, or off
    [switch]$OnlyFileCertificates,
    [switch]$RemoveUnknownSettings,
    [switch]$CheckOnly,
    [switch]$PassThru
)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
. "$here\Touchdown.Deploy.ps1"; . "$here\Touchdown.Alerts.ps1"; . "$here\Touchdown.Health.ps1"; . "$here\Touchdown.Domain.ps1"
function Step($t) { Write-Host "`n$t" -ForegroundColor Cyan }

if ($TimeZone) { $TimeZone = Resolve-TdTimeZone $TimeZone }
if ($PSBoundParameters.ContainsKey('CustomDomain') -and $CustomDomain -ne 'off') { $CustomDomain = Resolve-TdOwnName $CustomDomain }
if ($Package) {
    $no = @($PSBoundParameters.Keys | Where-Object { $_ -notin 'TenantId', 'SubscriptionId', 'ResourceGroup', 'Package', 'PassThru', 'CheckOnly' -and $_ -notin [Management.Automation.Cmdlet]::CommonParameters })
    if ($no.Count) { throw "-Package only puts code back, so it cannot be used with -$($no -join ', -'). Nothing was changed." }
    $pair = Read-TdPackage $Package
}
else {
    $version = Get-TdVersion "$here\.."
    $pem = Get-Content $IntuneCaPath -Raw
    $cas = [Security.Cryptography.X509Certificates.X509Certificate2Collection]::new(); $cas.ImportFromPem($pem)
    if (-not ($cas | Where-Object { $_.Subject -eq $_.Issuer })) { throw "$IntuneCaPath has no root certificate. Make it again with Export-IntuneCa.ps1." }
}

Step 'Signing in'
$ctx = Get-AzContext
if (-not $ctx -or $ctx.Subscription.Id -ne $SubscriptionId -or $ctx.Tenant.Id -ne "$TenantId") { Connect-AzAccount -Tenant $TenantId -Subscription $SubscriptionId | Out-Null }
$tenant = (Get-AzContext).Tenant.Id
if ($tenant -ne "$TenantId") { throw "Signed in to the wrong tenant ($tenant). Nothing was changed." }
try { $me = Invoke-TdGraph GET '/me?$select=id,userPrincipalName' } catch { throw "Could not see who is signed in. This script needs a person, not an app. Nothing was changed. $($_.Exception.Message)" }
Write-Host "$($me.userPrincipalName) in $(Get-TdCompanyText $tenant)"

$hash   = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes("$SubscriptionId/$ResourceGroup".ToLowerInvariant()))
$suffix = [Convert]::ToHexString($hash).Substring(0, 8).ToLowerInvariant()
$sub    = "/subscriptions/$SubscriptionId"
$rg     = "$sub/resourceGroups/$ResourceGroup"
$live   = "touchdown-live-$suffix"

# Only the code, from an earlier run.
if ($Package) {
    $sites = [ordered]@{ "$rg/providers/Microsoft.Web/sites/touchdown-relay-$suffix" = $pair.Relay; "$rg/providers/Microsoft.Web/sites/$live" = $pair.LiveView }
    foreach ($s in $sites.Keys) { if (-not (Get-TdArmThing "${s}?api-version=2023-12-01")) { throw "$(($s -split '/')[-1]) is not in $ResourceGroup, so there is nothing to put the code back in. Nothing was changed." } }
    $now = [string](Get-TdArmProperty "$(@($sites.Keys)[0])/config/appsettings/list?api-version=2023-12-01" -Method POST).TOUCHDOWN_VERSION
    Write-Host "Running now: $(if ($now) { $now } else { 'a version from before 1.2.0' }). The saved package: $($pair.Version)."
    # Pages that know /live?run= go first. An older pair goes the other way: its relay links to /board, which the pages from before and after know.
    $z = [IO.Compression.ZipFile]::OpenRead($pair.LiveView); try { $newPage = [bool]@($z.Entries | Where-Object { ($_.FullName -replace '\\', '/') -eq 'Board/function.json' }).Count } finally { $z.Dispose() }
    $order = @($sites.Keys); if ($newPage) { [array]::Reverse($order) }
    if ($CheckOnly) { Write-Host 'The saved package is good. Nothing was changed.'; return }
    Step "Putting version $($pair.Version) back"
    $work = Join-Path ([IO.Path]::GetTempPath()) "touchdown-$([guid]::NewGuid())"; $ups = @{}; $states = @{}
    try {
        foreach ($s in $order) {
            $name = ($s -split '/')[-1]; $stage = Join-Path $work $name; Expand-Archive -LiteralPath $sites[$s] $stage
            Set-TdAppSetting -Site $s -Name 'TOUCHDOWN_VERSION' -Value $pair.Version          # before the code: it starts a copy too, and after the upload that would be one more
            $ups[$s] = Send-TdCode -Site $s -Zip $sites[$s]
            $missing = @(Wait-TdFunctionList -Site $s -Folder $stage)
            if ($newPage -and $name -eq $live) { $states[$s] = Assert-TdNewPage $s $missing -Upload $ups[$s] }
            elseif ($missing.Count) { $states[$s] = 'unknown'; Write-Warning "The code for $name is uploaded, but Azure does not list these functions yet: $($missing -join ', '). Restart $name in the Azure portal, wait a minute, then look under Functions." }
            else {
                $states[$s] = Wait-TdNewCopy $s $ups[$s]
                # An older pair: the relay goes first, and the one that still runs links to /live, which the older pages do not know.
                if ($states[$s] -eq 'old' -and -not $newPage -and $s -ne $order[-1]) { throw "The new copy of $name did not start within 12 minutes, so the version from before still answers. So the live view did not get the code of version $($pair.Version). Nothing is lost, and Azure goes on trying. Restart $name in the Azure portal, wait 5 minutes, then run this again." }
            }          # one after the other: two apps that start at once can be too much for a small server
            Write-Host "  $name"
        }
    } finally { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }
    [void](Show-TdAnswer @($sites.Keys) -State $states -Upload $ups)
    $own = [string](Get-TdArmProperty "$rg/providers/Microsoft.Web/sites/$live/config/appsettings/list?api-version=2023-12-01" -Method POST).TOUCHDOWN_LIVE_HOST; $at = "https://$(if ($own) { $own } else { "$live.azurewebsites.net" })"
    $result = [pscustomobject]@{ RelayUrl = "https://touchdown-relay-$suffix.azurewebsites.net"; LiveView = "$at/$(if ($newPage) { 'live' } else { 'board' })"; Builder = "$at/builder"; KeyVault = "touchdown-$suffix"; Records = "touchdownrec$suffix"; Version = $pair.Version; First = $false }
    if ($PassThru) { return $result }
    $result | Select-Object * -ExcludeProperty First | Format-List; Write-Host 'To go forward again, run this script with -IntuneCaPath instead of -Package.'; return
}

Step 'Reading what is there now'
$given = @{}; foreach ($k in 'TimeZone', 'RecordRetentionDays', 'RunDays', 'ReportHour', 'LiveUpdatesSku', 'TroubleEmail') { if ($PSBoundParameters.ContainsKey($k)) { $given[$k] = $PSBoundParameters[$k] } }
if ($PSBoundParameters.ContainsKey('ReportWhenQuiet')) { $given.ReportWhenQuiet = [bool]$ReportWhenQuiet }
if ($PSBoundParameters.ContainsKey('ImagedAt')) { $given.ImagedAt = [bool]$ImagedAt }
if ($PSBoundParameters.ContainsKey('WallTv')) { $given.WallTv = [bool]$WallTv }
if ($PSBoundParameters.ContainsKey('CustomDomain')) { $given.CustomDomain = $CustomDomain }          # as it was made right above, not as it was typed
if ($PSBoundParameters.ContainsKey('RecordsLock')) { $given.RecordsLock = [bool]$RecordsLock }
if ($PSBoundParameters.ContainsKey('LiveUpdates')) { $given.LiveUpdates = [bool]$LiveUpdates }
$place = @(Get-TdPlace -Group $rg -Suffix $suffix); $gone = $null
if ("touchdown-relay-$suffix" -notin $place.Name) {
    # A first run. Better to stop now than halfway.
    try { Assert-TdEntraRole; Assert-TdAzureRole $(if ((Invoke-Arm GET "${rg}?api-version=2021-04-01" -Allow 403, 404).Code -eq 200) { $rg } else { $sub }) }
    catch { if ($CheckOnly) { Write-Warning $_.Exception.Message } else { throw } }
}
if ("touchdown-$suffix" -notin $place.Name) { $gone = Get-TdDeletedVault -Subscription $sub -Name "touchdown-$suffix"; if ($gone) { $place += [pscustomobject]@{ Name = "$($gone.name) (deleted)"; Region = ("$($gone.properties.location)" -replace '\s').ToLowerInvariant() } } }
$Location = Select-TdRegion -There $place -Given $Location; Write-Host "  Region: $Location"
$there = Get-TdDeploySetting -Group $rg -Suffix $suffix
$keep = Select-TdDeploySetting -Now $there -Given $given -ShortenRecordRetention:$ShortenRecordRetention
Write-Host "  Version running now: $(if ($there.version) { $there.version } elseif ("touchdown-relay-$suffix" -in $place.Name) { 'from before 1.2.0' } else { 'none' }). This folder: $version."
if (($there.version -as [version]) -gt [version]$version) { Write-Warning "Azure has a newer version ($($there.version)) than this folder ($version). Use the newest folder, unless you want to go back." }
Write-Host "  Time zone: $($keep.timeZone). Policy records are protected for $($keep.recordRetentionDays) days.$(if ($there.recordRuleLocked) { ' That rule is locked in Azure, so it stays exactly as it is.' })"
Write-Host "  Approximate location of each setup: $(if ($keep.ContainsKey('imagedAt')) { 'off' } else { 'on. -ImagedAt:$false turns it off' })."
Write-Host "  Digital signage on a TV with a code: $(if ($keep.wallTv) { 'on. /tv, /tv-code and /tv-data open without a sign-in. -WallTv:$false turns it off' } else { 'off. -WallTv turns it on' })."
Write-Host "  Delete lock on policy records: $(if ($keep.recordsLock) { 'on. -RecordsLock:$false takes it off' } else { 'off' })."
if ($keep.troubleEmail) { Write-Host "  Email when the relay is in trouble: to $($keep.troubleEmail). -TroubleEmail off turns it off."; if ($there.troubleAlarmNew) { Write-Host "  New: $script:TdAlarmText" } }
$site = "$rg/providers/Microsoft.Web/sites/$live"; $ownOld = [string]$there.liveHost; $ownNew = $null
if ($keep.liveHost) { Write-Host "  Own name of the live view: $($keep.liveHost)." }
if ($given.CustomDomain -and $given.CustomDomain -ne 'off') {
    try { $ownNew = Get-TdOwnNameState $site $keep.liveHost; if (-not $ownNew.Secure) { Get-TdOwnNameText $ownNew | ForEach-Object { Write-Host "  $_" } }; Assert-TdOwnName $ownNew }
    catch { if ($CheckOnly) { Write-Warning $_.Exception.Message } else { throw } }
}
$ownGone = if ($ownOld -and $ownOld -ne $keep.liveHost) { $ownOld }
$app = $null; $signId = if ($SignInAppId) { "$SignInAppId" } else { '' }
try { $app = Find-TdSignInApp -Group $rg -Suffix $suffix -Id $signId -UserId $me.id -Own @($ownOld, $keep.liveHost | Where-Object { $_ }) } catch { if ($CheckOnly) { Write-Warning $_.Exception.Message } else { throw } }
$kept = @(Get-TdKeptText $keep); if ($kept.Count) { Write-Host '  Stays as it is now:'; $kept | ForEach-Object { Write-Host "    $_" } }

$ca = Join-TdIntuneCa -Pem $pem -Saved $there.intuneCa -OnlyFile:$OnlyFileCertificates; $pem = $ca.Pem
if ($ca.Damaged) { Write-Warning 'The Intune certificates saved in the relay cannot be read, so only the ones in your file are used.' }
if ($ca.Extra.Count) {
    Write-Host "  The relay also trusts Intune certificates that are not in your file ($($ca.Extra.Count)). $(if ($OnlyFileCertificates) { 'After this it does not, and computers that need them are refused:' } else { 'They stay:' })"
    $ca.Extra | ForEach-Object { Write-Host "    $($_.Subject), until $($_.NotAfter.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)), $($_.Thumbprint)" }
}
if ($gone -and $CheckOnly) { Write-Warning "The Key Vault $($gone.name) was deleted, and Azure still keeps its name. A real run asks if it may bring it back." } elseif ($gone) { Confirm-TdVaultReturn $gone }

if (-not $keep.liveUpdates -and $there.liveUpdatesSku -like 'Standard*') { Write-Warning "Instant updates are off, but touchdown-signalr-$suffix is still there and costs money. Delete it in the Azure portal if you do not need it." }

$text = Get-Content "$here\azuredeploy.json" -Raw; $template = $text | ConvertFrom-Json -Depth 60 -AsHashtable
# A rule that somebody locked is never touched, not even to write the same number again.
if ($there.recordRuleLocked) { $template.resources = @($template.resources | Where-Object type -notlike '*/immutabilityPolicies') }
$odd = @(Get-TdUnknownSetting -TemplateText $text -Name $there.settingNames)
if ($odd.Count) {
    $say = "Somebody added app settings that Touchdown does not know: $($odd -join ', '). Every run writes the whole list again, so these will be removed."
    if ($CheckOnly -or $RemoveUnknownSettings) { Write-Warning $say }
    elseif ((Read-Host "$say Write down their values first if you need them. Go on? (Y or N)") -notmatch '^\s*y') { throw 'The app settings that Touchdown does not know are still there. Nothing was changed.' }
}
$deployment = {
    param($clientId)
    $r = Set-TdRoleAssignment -Template $template -Group $rg -Suffix $suffix -LiveUpdates:([bool]$keep.liveUpdates)
    if ($r.There) { Write-Host "  Role assignments: $($r.There) are there already, $($r.Added) to add." }
    if ($r.Old) { Write-Warning "Old role assignments belong to another app ($($r.Old)), most likely this one before it was made again. They are not used. You can remove them in the Azure portal, under Access control (IAM), where they say 'Identity not found'.$(if ($r.OldRelay) { ' Do you send alerts by email? Then run Add-TouchdownAlerts.ps1 again for email, because Exchange only knows the old relay.' })" }
    $p = @{
        version = @{ value = $version }; location = @{ value = $Location }; suffix = @{ value = $suffix }; deployerObjectId = @{ value = $me.id }; liveClientId = @{ value = $clientId }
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
if ((Invoke-Arm GET "${rg}?api-version=2021-04-01" -Allow 404).Code -eq 404) { [void](Invoke-Arm PUT "${rg}?api-version=2021-04-01" @{ location = $Location; tags = @{ 'made-by' = 'Touchdown' } }) }          # the tag lets Touchdown.Remove.ps1 see that the group may go too
if ($gone) { Restore-TdVault -Group $rg -Vault $gone -Tenant $tenant; Write-Host "  $($gone.name) is back." }          # before the role assignments are read, because Azure removed the ones on it

Step 'Setting up sign-in for the live view'
$need = 'Cloud Application Administrator'
$appBody = New-TdSignInBody -App $app -Address @("$live.azurewebsites.net", $keep.liveHost | Where-Object { $_ } | ForEach-Object { Get-TdSignInAddress $_ })
if ($app -and (Test-TdSignInApp $app $appBody)) { Write-Host '  The sign-in app is right already.' }
elseif ($app) { [void](Invoke-TdGraph PATCH "/applications/$($app.id)" $appBody -Need $need) }
else { $app = Invoke-TdGraph POST '/applications' $appBody -Need $need }
$sp = (Invoke-TdGraph GET "/servicePrincipals?`$filter=appId eq '$($app.appId)'").value | Select-Object -First 1
$isNew = -not $sp
if ($isNew) {
    # Only people you add can open the live view.
    # Entra can need a few seconds before it knows the app that was just made.
    for ($n = 1; -not $sp; $n++) { try { $sp = Invoke-TdGraph POST '/servicePrincipals' @{ appId = $app.appId; appRoleAssignmentRequired = $true } -Need $need } catch { if ($n -ge 6 -or $_.Exception.Message -notmatch 'HTTP 40[04]') { throw }; Start-Sleep 10 } }
}
# Checked every time, because an earlier run may have stopped before this. You are added before the door closes, so you keep your way in.
if (Add-TdLiveViewer -AppId $sp.id -UserId $me.id) { Write-Host '  You are added to the live view.' }
if ($isNew -or $sp.appRoleAssignmentRequired) { Write-Host '  Only people you add can open the live view.' }
else {
    # Made some other way, or switched off since: everyone in the company could open it.
    [void](Invoke-TdGraph PATCH "/servicePrincipals/$($sp.id)" @{ appRoleAssignmentRequired = $true } -Need $need)
    Write-Warning 'The live view was open to everyone in your company. Fixed: only people you add can open it now. Add the others in Entra, under Enterprise applications, Touchdown live view, Users and groups.'
}

if ($ownNew) {
    Step "Giving the live view the name $($keep.liveHost)"
    try { Add-TdOwnName $site $ownNew }
    catch {
        # The name is only used in links once it has a certificate. Until then everything stays on the name from before.
        Write-Warning "$($_.Exception.Message) The live view keeps the name it had. The rest goes on."
        $ownGone = $null; if (-not $ownOld) { $keep.Remove('liveHost') } else { $keep.liveHost = $ownOld }
    }
}

$sent = $false; $ended = $false          # was the build sent to Azure, and did everything after it work?
Start-TdRight -Suffix $suffix -Group $rg -UserId $me.id
try {
if ("touchdownrec$suffix" -in $place.Name) { [void](Add-TdRight config) }; if ("touchdownlive$suffix" -in $place.Name) { [void](Add-TdRight access) }          # asked for early, so it works by the time the build is done
Step 'Building in Azure (a few minutes)'
$dep = "$rg/providers/Microsoft.Resources/deployments/touchdown"
$sent = $true; [void](Invoke-Arm PUT "${dep}?api-version=2022-09-01" (& $deployment $app.appId))
do { Start-Sleep 10; $d = (Invoke-Arm GET "${dep}?api-version=2022-09-01").Data.properties; Write-Host "  $($d.provisioningState)" } while ($d.provisioningState -in 'Accepted', 'Running', 'Creating', 'Updating')
if ($d.provisioningState -ne 'Succeeded') { throw "The build failed: $($d.error | ConvertTo-Json -Depth 20)" }
$out = $d.outputs
foreach ($k in 'access', 'config') { [void](Add-TdRight $k) }          # both now, so there is one wait and not two

Step 'Letting the relay look up devices in Intune (read only)'
$graphSp = @((Invoke-TdGraph GET "/servicePrincipals?`$filter=appId eq '00000003-0000-0000-c000-000000000000'").value)[0]
$relaySp = $out.relayPrincipalId.value
$rightNow = @((Invoke-TdGraph GET "/servicePrincipals/$relaySp/appRoleAssignments").value | Where-Object { $_ }); $have = @($rightNow.appRoleId)
$odd = @(Get-TdExtraRight -Have $rightNow -Graph $graphSp -Allowed $script:RelayGraph); if ($odd.Count) { Write-Warning "The relay may do more in Entra than Touchdown gives it: $($odd -join ', '). Touchdown does not need that. Take it away in Entra: Enterprise applications, $($out.relayName.value), Permissions." }
$allow = {
    param($name)
    $role = $graphSp.appRoles | Where-Object { $_.value -eq $name -and $_.allowedMemberTypes -contains 'Application' }
    if (-not $role) { throw "Microsoft Graph has no permission called $name." }
    if ($role.id -notin $have) { [void](Invoke-TdGraph POST "/servicePrincipals/$relaySp/appRoleAssignments" @{ principalId = $relaySp; resourceId = $graphSp.id; appRoleId = $role.id } -Need 'Privileged Role Administrator') }
}
& $allow 'DeviceManagementManagedDevices.Read.All'
try { & $allow 'DeviceManagementServiceConfig.Read.All' } catch { Write-Warning "The relay cannot read group tags yet, so sites come from the approximate location only. Everything else works. Run this script again later. $($_.Exception.Message)" }

Step 'Looking up apps in Intune from the Configurator (read only)'
$liveSp = [string]$out.livePrincipalId.value
try {
    $odd = @(Get-TdExtraRight -Have @((Invoke-TdGraph GET "/servicePrincipals/$liveSp/appRoleAssignments").value) -Graph $graphSp -Allowed $script:LiveGraph); if ($odd.Count) { Write-Warning "The live view may do more in Entra than Touchdown gives it: $($odd -join ', '). Touchdown does not need that. Take it away in Entra: Enterprise applications, $live, Permissions." }
    if ($PSBoundParameters.ContainsKey('AppSearch')) {
        switch (Set-TdAppSearch -LiveId $liveSp -Graph $graphSp -On ([bool]$AppSearch)) {
            'given' { Write-Host "  On. The live view got one right: $script:LiveGraph. It can take some hours before it works." }
            'there' { Write-Host '  On. The live view had the right already.' }
            'taken' { Write-Host '  Off. The right is taken away. Azure can let the live view use it for up to a day more.' }
            'none'  { Write-Host '  Off. The live view did not have the right.' }
        }
    }
    else { Write-Host "  $(if (@(Get-TdAppSearchRight $liveSp $graphSp).Count) { 'On. It stays on. -AppSearch:$false turns it off.' } else { 'Off. -AppSearch turns it on.' })" }
}
catch { Write-Warning "$(if (-not $PSBoundParameters.ContainsKey('AppSearch')) { 'Entra does not say if the live view may look up apps in Intune. That stays as it is.' } elseif ($AppSearch) { 'The live view may not look up apps in Intune yet. Typing an app in works.' } else { 'The right to look up apps in Intune is NOT taken away.' }) Everything else goes on. $($_.Exception.Message)" }

# Before the code, so that the new page never runs without a list.
Step 'Choosing who is an admin'
$first = $false; $records = $out.recordsName.value
# The lists of admins and alert places get a container of their own. Until the new code is there, the apps still use the old one.
$move = {
    param([switch]$Last)
    foreach ($f in 'access.json', 'alerts.json') {
        try { if ((Copy-TdOldFile $records (Get-TdLogin 'https://storage.azure.com/') $f) -and -not $Last) { Write-Host "  $f is moved to its own container, touchdown-access." } }
        catch { Write-Warning "$($_.Exception.Message) The old one still works. Run this script again in a few minutes to finish moving it."; continue }
        # Only when the new code runs for sure. The old code still needs the old place.
        if ($Last -and -not $unlisted) { try { Complete-TdOldFile $records (Get-TdLogin 'https://storage.azure.com/') $f } catch { Write-Warning "$($_.Exception.Message) Touchdown works. Run this script again in a few minutes to finish it." } }
    }
}
& $move
try {
    $tok = Get-TdLogin 'https://storage.azure.com/'
    $first = Add-TdFirstAdmin -StorageName $out.recordsName.value -Token $tok -Name $me.userPrincipalName -Id $me.id
    if ($first) { Write-Host '  You are the first admin. Nobody else is on the list yet.' } else { Write-Host '  There is a list already. It stays as it is.' }
} catch { Write-Warning "$($_.Exception.Message) Until there is an admin, nobody can change the checklist on the page. Run Set-TouchdownAdmin.ps1 -StorageName $($out.recordsName.value) in a few minutes." }

Step 'Uploading the code'
$unlisted = $false; $ups = @{}; $states = @{}; $zips = @{}; $work = Join-Path ([IO.Path]::GetTempPath()) "touchdown-$([guid]::NewGuid())"
try {
    foreach ($x in @{ Folder = 'LiveView'; Name = $out.liveName.value }, @{ Folder = 'Relay'; Name = $out.relayName.value }) {          # the pages first: a new relay sends links to /live, which only the new pages know
        $stage = Join-Path $work $x.Folder
        New-TdStage -Root "$here\.." -App $x.Folder -To $stage
        $zip = "$stage.zip"; Compress-Archive "$stage\*" $zip
        $s = "$rg/providers/Microsoft.Web/sites/$($x.Name)"; $isNew = $x.Name -notin $place.Name; $ups[$s] = Send-TdCode -Site $s -Zip $zip; $zips[$x.Folder] = $zip
        $missing = @(Wait-TdFunctionList -Site $s -Folder $stage)
        if ($x.Folder -eq 'LiveView') { $states[$s] = Assert-TdNewPage $s $missing -Upload $ups[$s] -First:$isNew }
        elseif ($missing.Count) { $unlisted = $true; $states[$s] = 'unknown'; Write-Warning "The code for $($x.Name) is uploaded, but Azure does not list these functions yet: $($missing -join ', '). They will not run until it does. Restart $($x.Name) in the Azure portal, wait a minute, then look under Functions." }
        else { $states[$s] = Wait-TdNewCopy $s $ups[$s] -First:$isNew; if ($states[$s] -eq 'old') { $unlisted = $true } }
        Write-Host "  $($x.Name)"
    }
    try { $kept = Save-TdPackage -Relay $zips.Relay -LiveView $zips.LiveView -Version $version -Under "$here\..\Output\Deployed"; Write-Host "  Kept in $((Resolve-Path -LiteralPath $kept).ProviderPath). To put this version back later, use -Package with that folder." }
    catch { Write-Warning "The code is uploaded, but a copy could not be kept in Output\Deployed. $($_.Exception.Message)" }
} finally { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }

& $move -Last          # somebody may have changed a list on the old page while this ran
# After the code, because only the new code knows this file. Until it is there, the relay uses the list from before.
Step 'Getting the list of alert places ready'
if ($unlisted) { Write-Warning 'Not done, because the relay does not run all of its new code yet. Alerts keep working the way they did. Run this script again later to use the Alerts tab.' }
else {
    try {
        $moved = Move-TdAlert -Vault $out.vaultName.value -Storage $out.recordsName.value
        if ($null -eq $moved) { Write-Host '  There is a list already. It stays as it is.' } elseif ($moved) { Write-Host "  Alert places moved: $moved. Alerts go to the same places as before." } else { Write-Host '  There are no alert places yet.' }
    } catch { Write-Warning "$($_.Exception.Message) The Alerts tab on the builder page cannot be used until this works." }
}

# Last, because until now something could still need them.
Step 'Taking away access that is not needed any more'
try { $did = @(Remove-TdOldRight -Group $rg -Suffix $suffix -UserId $me.id -Made @($out.oldRights.value)); if ($did.Count) { $did | ForEach-Object { Write-Host "  $_" } } else { Write-Host '  There is nothing to take away.' } }
catch { Write-Warning "Not everything could be taken away. Touchdown works. Run this script again later. $($_.Exception.Message)" }
if ($TroubleEmail -eq 'off') {
    foreach ($x in 'scheduledQueryRules/touchdown-relay-quiet?api-version=2022-06-15', 'scheduledQueryRules/touchdown-relay-refused?api-version=2022-06-15', 'scheduledQueryRules/touchdown-alerts-unsent?api-version=2022-06-15', 'actionGroups/touchdown-trouble?api-version=2023-01-01') { [void](Invoke-Arm DELETE "$rg/providers/Microsoft.Insights/$x" -Allow 404) }
    Write-Host '  The email about trouble with the relay is off.'
}
if ($given.ContainsKey('RecordsLock') -and -not $given.RecordsLock) { [void](Invoke-Arm DELETE "$(Get-TdRecordBox $rg $suffix)/providers/Microsoft.Authorization/locks/touchdown-records?api-version=2020-05-01" -Allow 404); Write-Host '  The delete lock on policy records is off.' }          # a template never takes a lock away
if ($ownGone) {
    # Last, because until now links and sign-ins could still use it.
    try {
        Remove-TdOwnName $site $ownGone
        $app = Find-TdSignInApp -Group $rg -Suffix $suffix -Id $app.appId -Own @($ownGone, $keep.liveHost | Where-Object { $_ })
        [void](Invoke-TdGraph PATCH "/applications/$($app.id)" (New-TdSignInBody -App $app -Address (Get-TdSignInAddress "$live.azurewebsites.net") -Drop (Get-TdSignInAddress $ownGone)) -Need $need)
    } catch { Write-Warning "$ownGone could not be taken away completely. Look in the Azure portal at $live, Custom domains, and in Entra at the reply addresses of the app 'Touchdown live view'. $($_.Exception.Message)" }
}
$ended = $true
} finally {
    Stop-TdRight; Remove-TdLeftRight $rg $suffix
    # Stopped halfway with the open addresses for TVs on: the check at the end never comes, so it happens here.
    if ($sent -and -not $ended -and $keep.wallTv) { [void](Confirm-TdOpenPage $rg $suffix -Tries 1) }
}

[void](Show-TdAnswer "$rg/providers/Microsoft.Web/sites/$($out.relayName.value)", $site -State $states -Upload $ups)
if ($keep.wallTv) { [void](Confirm-TdOpenPage $rg $suffix) }
$at = "https://$(if ($keep.liveHost) { $keep.liveHost } else { "$live.azurewebsites.net" })"
$result = [pscustomobject]@{
    RelayUrl = "https://$($out.relayName.value).azurewebsites.net"
    LiveView = "$at/live"
    Builder  = "$at/builder"
    KeyVault = $out.vaultName.value
    Records  = $out.recordsName.value
    Version  = $version
    First    = $first
}
if ($first) { Write-Warning 'Only you can open the live view and the builder now. Add the others on the builder page, also people who could open the live view before. They need to be in Entra too, under Enterprise applications, Touchdown live view, Users and groups.' }
if ($PassThru) { return $result }
$result | Select-Object * -ExcludeProperty First | Format-List
Write-Host 'Next: set up alerts in Teams or by email with Add-TouchdownAlerts.ps1.'
Write-Host "Then: publish your checklist with Set-TouchdownChecklist.ps1 -StorageName $($out.recordsName.value)"
