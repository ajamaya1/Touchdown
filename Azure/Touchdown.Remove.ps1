#Requires -Version 7.4
<#
  Takes Touchdown out of your Azure and Entra. It shows what will go and what stays, and asks for the name of your company before it does anything.
  Easiest: start Setup and choose Remove Touchdown. By itself:

      .\Azure\Touchdown.Remove.ps1 -TenantId <company> -SubscriptionId <subscription> [-ResourceGroup rg-touchdown] [-ListOnly]

  -ListOnly   shows the list and stops

  It only removes what Touchdown made: things with exactly the names Touchdown gives them in this resource group, the roles it made, and its own address in the sign-in app.
  Policy records are never deleted. Their storage account stays as long as there is one record in it.
  You need Owner on the resource group in Azure, and Cloud Application Administrator in Entra for the sign-in app. Safe to run again when something could not be removed.
#>
# There is no param block, on purpose: Setup loads this file, and parameters would replace variables of Setup that have the same name.
. "$PSScriptRoot\Touchdown.Deploy.ps1"; . "$PSScriptRoot\Touchdown.Alerts.ps1"

function Get-TdRemoveName {
    <# Everything Deploy-TouchdownRelay.ps1 makes, in the order it can be deleted. The records account is not here. #>
    param([Parameter(Mandatory)][string]$Suffix)
    $add = { param($Type, $Name, $Api, $Text) [pscustomobject]@{ Type = $Type; Name = $Name; Api = $Api; Text = $Text } }
    & $add 'Microsoft.Insights/scheduledQueryRules' 'touchdown-relay-quiet' '2022-06-15' 'the email when the relay is silent'
    & $add 'Microsoft.Insights/scheduledQueryRules' 'touchdown-relay-refused' '2022-06-15' 'the email about refused computers'
    & $add 'Microsoft.Insights/scheduledQueryRules' 'touchdown-alerts-unsent' '2022-06-15' 'the email about alerts that could not be sent'
    & $add 'Microsoft.Insights/actionGroups' 'touchdown-trouble' '2023-01-01' 'who gets those emails'
    & $add 'Microsoft.Web/sites' "touchdown-relay-$Suffix" '2023-12-01' 'the relay'
    & $add 'Microsoft.Web/sites' "touchdown-live-$Suffix" '2023-12-01' 'the live view'
    & $add 'Microsoft.Web/serverfarms' 'touchdown-plan' '2023-12-01' 'the server they run on'
    & $add 'Microsoft.SignalRService/signalR' "touchdown-signalr-$Suffix" '2023-02-01' 'instant updates'
    & $add 'Microsoft.Insights/dataCollectionRules' 'touchdown-events' '2023-03-11' 'how history gets into the log'
    & $add 'Microsoft.OperationalInsights/workspaces' 'touchdown-logs' '2022-10-01' 'the log, with the history of every setup'
    & $add 'Microsoft.Storage/storageAccounts' "touchdownlive$Suffix" '2023-05-01' 'storage of the live view'
    & $add 'Microsoft.Storage/storageAccounts' "touchdown$Suffix" '2023-05-01' 'storage of the relay, with the setups on the live view'
    & $add 'Microsoft.KeyVault/vaults' "touchdown-$Suffix" '2023-07-01' 'the Key Vault, with the alert links'
}

function Get-TdRecordCount {
    <# How many policy records there are, and until when the last one is protected. Known is false when they could not be read, and then they count as there. #>
    param([Parameter(Mandatory)][string]$StorageName, [int]$Days)
    $n = 0; $files = 0; $last = [DateTimeOffset]::MinValue; $next = ''
    do {
        $r = Wait-TdRight 'records' {
            $a = Invoke-WebRequest -Method Get -Uri "https://$StorageName.blob.core.windows.net/policy-records?restype=container&comp=list$(if ($next) { "&marker=$([uri]::EscapeDataString($next))" })" -Authentication Bearer -Token (Get-TdLogin 'https://storage.azure.com/') -Headers @{ 'x-ms-version' = '2020-12-06' } -SkipHttpErrorCheck -TimeoutSec 60
            [pscustomobject]@{ Code = [int]$a.StatusCode; Net = (Get-TdStoreError $a) -eq 'AuthorizationFailure'; Answer = $a }
        }
        if ($r.Code -eq 404 -and (Get-TdStoreError $r.Answer) -eq 'ContainerNotFound') { return [pscustomobject]@{ Known = $true; Files = 0; Records = 0; Until = $null } }
        if ($r.Code -ne 200) { return [pscustomobject]@{ Known = $false; Files = -1; Records = -1; Until = $null } }
        $x = [xml][Text.Encoding]::UTF8.GetString($r.Answer.RawContentStream.ToArray()).TrimStart([char]0xFEFF)
        foreach ($b in $x.SelectNodes('/EnumerationResults/Blobs/Blob')) {
            $files++; if ($b.SelectSingleNode('Name').InnerText -match '/TD-[^/]+\.json\z') { $n++ }
            $at = [DateTimeOffset]::Parse($b.SelectSingleNode('Properties/Last-Modified').InnerText, [Globalization.CultureInfo]::InvariantCulture); if ($at -gt $last) { $last = $at }
        }
        $more = $x.SelectSingleNode('/EnumerationResults/NextMarker'); $next = if ($more) { $more.InnerText } else { '' }
    } while ($next)
    [pscustomobject]@{ Known = $true; Files = $files; Records = $n; Until = $(if ($files) { $last.UtcDateTime.AddDays($Days) }) }
}

function Get-TdRemovePlan {
    <# What will go and what stays. Only reads. Group: the path of the resource group. #>
    param([Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][string]$Suffix)
    $id = $Group -split '/'
    $own = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes("$($id[2])/$($id[4])".ToLowerInvariant()))).Substring(0, 8).ToLowerInvariant()
    if ($own -ne $Suffix) { throw 'The names in this resource group do not belong to a Touchdown that was made here. Nothing was changed.' }
    $all = @(Get-TdArmList "$Group/resources?api-version=2021-04-01")
    $things = @(foreach ($n in Get-TdRemoveName $Suffix) { if (@($all | Where-Object { $_.name -eq $n.Name -and $_.type -eq $n.Type }).Count) { $n | Add-Member Path "$Group/providers/$($n.Type)/$($n.Name)" -PassThru } })
    # The certificate of an own name. It can only go after the live view, and before the server.
    $mine = @($all | Where-Object { $_.type -eq 'Microsoft.Web/certificates' -and "$($_.name)" -like "touchdown-live-$Suffix-*" } | ForEach-Object { [string]$_.name }); $own = @($mine | ForEach-Object { $_.Substring("touchdown-live-$Suffix-".Length) })
    if ($mine.Count) {
        $extra = @($mine | ForEach-Object { [pscustomobject]@{ Type = 'Microsoft.Web/certificates'; Name = $_; Api = '2023-12-01'; Text = 'the certificate of the own name'; Path = "$Group/providers/Microsoft.Web/certificates/$_" } })
        $before = @($things | Where-Object { $_.Type -in 'Microsoft.Insights/scheduledQueryRules', 'Microsoft.Insights/actionGroups', 'Microsoft.Web/sites' }); $things = $before + $extra + @($things | Where-Object { $_ -notin $before })
    }
    $rec = "$Group/providers/Microsoft.Storage/storageAccounts/touchdownrec$Suffix"; $there = [bool]@($all | Where-Object { $_.name -eq "touchdownrec$Suffix" -and $_.type -eq 'Microsoft.Storage/storageAccounts' }).Count
    $rule = if ($there) { Get-TdArmProperty "$rec/blobServices/default/containers/policy-records/immutabilityPolicies/default?api-version=2023-05-01" }
    $count = if ($there) { Get-TdRecordCount "touchdownrec$Suffix" ([int]$rule.immutabilityPeriodSinceCreationInDays) }
    $names = "Touchdown record writer $Suffix", "Touchdown checklist writer $Suffix", "Touchdown alert link writer $Suffix", "Touchdown place lookup $Suffix", "Touchdown send updates ($Suffix)", "Touchdown listen tickets ($Suffix)"
    $roles = @(Get-TdArmList "$Group/providers/Microsoft.Authorization/roleDefinitions?api-version=2022-04-01&`$filter=type eq 'CustomRole'" | Where-Object { $_.properties.roleName -in $names })
    # Rights that would stay behind: everything that uses one of our own roles, and what the two apps and the scripts have on the records account.
    $who = @(foreach ($a in 'relay', 'live') { [string](Get-TdArmThing "$Group/providers/Microsoft.Web/sites/touchdown-$a-${Suffix}?api-version=2023-12-01").identity.principalId }) | Where-Object { $_ }
    $rights = @(Get-TdArmList "$Group/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01" | Where-Object {
        $role = ("$($_.properties.roleDefinitionId)" -split '/')[-1]; $at = [string]$_.properties.scope
        $at -like "$Group/*" -and ($role -in @($roles.name) -or ($at -like "$rec/*" -and ($_.properties.principalId -in $who -or $at -match '/containers/touchdown-(access|config)\z')))
    })
    $address = @(@("touchdown-live-$Suffix.azurewebsites.net") + $own | ForEach-Object { Get-TdSignInAddress $_ })
    $apps = @((Invoke-TdGraph GET "/applications?`$filter=displayName eq 'Touchdown live view'").value | Where-Object { $address[0] -in $_.web.redirectUris })
    $g = Get-TdArmThing "${Group}?api-version=2021-04-01"; $known = @($things.Name) + "touchdownrec$Suffix"
    [pscustomobject]@{
        Group = $Group; GroupName = $id[4]; Suffix = $Suffix; Things = $things; Roles = $roles; Rights = $rights; Address = $address; Apps = $apps
        OwnNames = $own; Locked = $there -and [bool]@(Get-TdRecordLock $Group $Suffix).Count
        Records = $(if ($there) { $rec }); RecordsStay = $there -and $count.Files -ne 0; Count = $count; RuleLocked = [string]$rule.state -eq 'Locked'
        Others = @($all | Where-Object { $_.name -notin $known } | ForEach-Object { [string]$_.name })          # not ours, so not touched
        OwnGroup = [string]$g.tags.'made-by' -eq 'Touchdown'; Begun = [string]$g.tags.'touchdown-setup' -eq 'removing'; Deployment = [bool](Get-TdArmThing "$Group/providers/Microsoft.Resources/deployments/touchdown?api-version=2022-09-01")
    }
}

function Test-TdRemoveGroup { param([Parameter(Mandatory)]$Plan) $Plan.OwnGroup -and -not $Plan.RecordsStay -and -not $Plan.Others.Count }

function Get-TdRemoveText {
    <# The plan in words. #>
    param([Parameter(Mandatory)]$Plan)
    $p = $Plan; $rec = "touchdownrec$($p.Suffix)"; 'This will be deleted, for good:'
    foreach ($t in $p.Things) { "  $($t.Name): $($t.Text)" }
    if ($p.Records) { if ($p.RecordsStay) { "  In ${rec}: the checklist, the list of admins and the list of alert places" } else { "  ${rec}: the checklist, the list of admins and the list of alert places. There are no policy records in it" } }
    if ($p.Roles.Count) { "  Roles that were made for Touchdown: $($p.Roles.Count)" }
    foreach ($a in $p.Apps) { if (@($a.web.redirectUris | Where-Object { $_ -notin $p.Address }).Count) { '  In Entra: the address of this live view, in the sign-in app "Touchdown live view". The app stays, because it has other addresses too' } else { '  In Entra: the sign-in app "Touchdown live view", with the list of who can open it' } }
    if (Test-TdRemoveGroup $p) { "  The resource group $($p.GroupName), because Touchdown made it and it will be empty" }
    ''; 'This stays:'
    if ($p.RecordsStay) {
        if ($p.Count.Known) { "  Policy records: $($p.Count.Records). They are the proof of who accepted a policy, so this never deletes them. Azure protects the last one until $($p.Count.Until.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture))." }
        else { '  The policy records. They could not be read, so nobody knows here how many there are, and they are left alone.' }
        "  Their storage account $rec stays too. It costs very little. You can delete it in the Azure portal when no record is protected any more and nobody needs them.$(if ($p.RuleLocked) { ' Somebody locked the rule, so Azure does not allow it earlier for anyone.' })"
        "  To save a copy of the records: Azure\Get-TouchdownRecord.ps1 -StorageName $rec -From 2020-01-01 -Save <folder>"
    }
    if (@($p.Things | Where-Object Type -eq 'Microsoft.KeyVault/vaults').Count) { "  The name of the Key Vault, touchdown-$($p.Suffix). Azure keeps a deleted vault for 30 days. In that time, Deploy-TouchdownRelay.ps1 can bring it back." }
    if (@($p.Things | Where-Object Name -eq 'touchdown-logs').Count) { '  The log can be brought back for 14 days. After that, Azure deletes it for good.' }
    if (-not (Test-TdRemoveGroup $p)) { "  The resource group $($p.GroupName).$(if ($p.Others.Count) { " These things in it are not from Touchdown: $($p.Others -join ', ')." })" }
    foreach ($n in $p.OwnNames) { "  The DNS records of ${n}: the CNAME, and the TXT asuid.$n. Delete them yourself, before you go on. A CNAME that points at nothing can be misused." }
    '  Email alerts: the mailbox they come from, and the rule "Touchdown mailbox only" in Exchange. Set-TouchdownMailbox.ps1 -Remove takes the rule and the right away. The mailbox stays until you delete it in the Exchange admin center.'
    "  On computers that were set up: Touchdown's own files and logs."
}

function Remove-TdAzure {
    <# Deletes what is in the plan. One problem does not stop the rest. Gives back Done and Failed, in words. #>
    param([Parameter(Mandatory)]$Plan, [switch]$KeepGroup, [int]$Tries = 60, [int]$Seconds = 10)
    $p = $Plan; $done = [Collections.Generic.List[string]]::new(); $bad = [Collections.Generic.List[string]]::new()
    $try = { param($Say, [scriptblock]$Do) try { & $Do; $done.Add($Say); Write-Host "  Deleted: $Say" } catch { $bad.Add("${Say}: $($_.Exception.Message)"); Write-Warning "Could not delete ${Say}. $($_.Exception.Message)" } }
    # Azure answers at once and deletes later. It is gone when Azure says 404.
    $gone = { param($Path, $Api) for ($n = 1; (Invoke-Arm GET "${Path}?api-version=$Api" -Allow 404).Code -ne 404; $n++) { if ($n -ge $Tries) { throw 'Azure is still busy with it. Run this again in a few minutes.' }; Start-Sleep $Seconds } }
    # Counted again when the relay is gone, because a computer can still have sent a record.
    $fresh = { Start-TdRight -Suffix $p.Suffix -Group $p.Group; try { (Get-TdRecordCount "touchdownrec$($p.Suffix)" 0).Files } finally { Stop-TdRight } }
    if ($p.Rights.Count) { & $try "access that Touchdown gave ($($p.Rights.Count))" { foreach ($r in $p.Rights) { [void](Invoke-Arm DELETE "$($r.id)?api-version=2022-04-01" -Allow 404) } } }
    foreach ($r in $p.Roles) { & $try "the role $($r.properties.roleName)" { [void](Invoke-Arm DELETE "$($p.Group)/providers/Microsoft.Authorization/roleDefinitions/$($r.name)?api-version=2022-04-01" -Allow 404) } }
    foreach ($t in $p.Things) { & $try $t.Name { if ($t.Type -eq 'Microsoft.Web/sites') { [void](Invoke-Arm DELETE "$($t.Path)/providers/Microsoft.Insights/diagnosticSettings/to-logs?api-version=2021-05-01-preview" -Allow 404) }; [void](Invoke-Arm DELETE "$($t.Path)?api-version=$($t.Api)" -Allow 404); & $gone $t.Path $t.Api } }
    if ($p.Records) {
        if ($p.RecordsStay) { foreach ($c in 'touchdown-access', 'touchdown-config') { & $try "$c in touchdownrec$($p.Suffix)" { [void](Invoke-Arm DELETE "$($p.Records)/blobServices/default/containers/${c}?api-version=2023-05-01" -Allow 404) } } }
        else { & $try "touchdownrec$($p.Suffix)" { if ((& $fresh) -ne 0) { throw 'A policy record came in after the list was made, or nobody could check. It stays. Run this again to see the new list.' }; [void](Invoke-Arm DELETE "$($p.Records)?api-version=2023-05-01" -Allow 404); & $gone $p.Records '2023-05-01' } }
    }
    if ($p.Deployment) { & $try 'the entry of the build in Azure' { [void](Invoke-Arm DELETE "$($p.Group)/providers/Microsoft.Resources/deployments/touchdown?api-version=2022-09-01" -Allow 404) } }
    if ((Test-TdRemoveGroup $p) -and -not $bad.Count -and -not $KeepGroup) {          # KeepGroup: something in Entra is still there. Without the group, nobody could find back what is left
        # Looked at again, because deleting a group deletes everything in it.
        & $try "the resource group $($p.GroupName)" {
            $left = @(Get-TdArmList "$($p.Group)/resources?api-version=2021-04-01" | ForEach-Object { [string]$_.name }); if ($left.Count) { throw "It is not empty: $($left -join ', ')." }
            [void](Invoke-Arm DELETE "$($p.Group)?api-version=2021-04-01" -Allow 404)
        }
    }
    [pscustomobject]@{ Done = $done.ToArray(); Failed = $bad.ToArray() }
}

function Remove-TdSignInApp {
    <# Deletes the sign-in app of the live view, or only our address when another live view uses the same app. #>
    param([Parameter(Mandatory)]$Plan)
    $done = @(); $bad = @(); $need = 'Cloud Application Administrator'
    foreach ($a in $Plan.Apps) {
        $rest = @($a.web.redirectUris | Where-Object { $_ -notin $Plan.Address }); $say = if ($rest.Count) { 'our address in the sign-in app' } else { 'the sign-in app in Entra' }
        try {
            if ($rest.Count) { [void](Invoke-TdGraph PATCH "/applications/$($a.id)" @{ web = @{ redirectUris = $rest } } -Need $need) } else { [void](Invoke-TdGraph DELETE "/applications/$($a.id)" -Allow 404 -Need $need) }
            $done += $say; Write-Host "  Deleted: $say"
        } catch { $bad += "${say}: $($_.Exception.Message)"; Write-Warning "Could not delete ${say}. $($_.Exception.Message)" }
    }
    [pscustomobject]@{ Done = $done; Failed = $bad }
}

function Invoke-TdRemoval {
    <# The whole conversation. Setup: something with Company, Group and Suffix, and Changed when Setup wants to know. $true when everything is gone that should go. #>
    param([Parameter(Mandatory)]$Setup, [switch]$ListOnly)
    $S = $Setup
    Write-Host "`nRemove Touchdown from $($S.Company)" -ForegroundColor Cyan
    Write-Host 'Looking at what is there. This can take a few minutes.'
    Start-TdRight -Suffix $S.Suffix -Group $S.Group
    try { $plan = Get-TdRemovePlan -Group $S.Group -Suffix $S.Suffix } finally { Stop-TdRight }
    if (-not ($plan.Things.Count + $plan.Roles.Count + $plan.Apps.Count) -and -not $plan.Records -and -not ($plan.Begun -and (Test-TdRemoveGroup $plan))) { if (-not $ListOnly) { Set-TdGroupMark $S.Group '' }; Write-Host "There is nothing of Touchdown in $($plan.GroupName)."; return $true }
    Write-Host ''; Get-TdRemoveText $plan | ForEach-Object { Write-Host $_ }
    if ($plan.Locked) { Write-Host "`nThere is a delete lock on the policy records. Take it off first: run Deploy-TouchdownRelay.ps1 with -RecordsLock:`$false, or in the Azure portal: touchdownrec$($S.Suffix), Locks. Then run this again. Nothing was changed."; return $false }
    if ($ListOnly) { Write-Host "`nNothing was changed."; return $false }
    Write-Host "`nFirst, in Intune. This script cannot do that for you:"
    Write-Host '  Take the assignment off the platform script "Touchdown" and off the app "Touchdown", if you use them. Then delete them.'
    Write-Host '  Otherwise new computers keep starting Touchdown, and their reports go nowhere.'
    if (-not (Read-TdYes 'Is that done?')) { Write-Host 'Do that first, then run this again. Nothing was changed.'; return $false }
    $said = "$(Read-Host "This cannot be undone. To remove Touchdown, type the name of your company, $($S.Company)")".Trim()
    if (-not $said -or $said -ne "$($S.Company)".Trim()) { Write-Host 'That is not the name of the company. Nothing was changed.'; return $false }
    if ($S.PSObject.Properties['Changed']) { $S.Changed = $true }
    Write-Host "`nRemoving. This takes a few minutes."
    Set-TdGroupMark $S.Group 'removing'          # so Setup knows what happened when this stops halfway
    $e = Remove-TdSignInApp $plan; $a = Remove-TdAzure $plan -KeepGroup:([bool]@($e.Failed).Count)
    $bad = @(@($e.Failed) + @($a.Failed) | Where-Object { $_ })
    if ($bad.Count) { Write-Host "`nNot everything is gone. Run this again. It continues with what is left:"; $bad | ForEach-Object { Write-Host "  $_" }; return $false }
    if (-not (Test-TdRemoveGroup $plan)) { Set-TdGroupMark $S.Group '' }
    Write-Host "`nTouchdown is removed from $($S.Company).$(if ($plan.RecordsStay) { " Still there: touchdownrec$($S.Suffix), with the policy records." })"
    $true
}

function Start-TdRemovalByHand {
    <# Runs when this file is started by itself. #>
    param([Parameter(Mandatory)][guid]$TenantId, [Parameter(Mandatory)][guid]$SubscriptionId, [string]$ResourceGroup = 'rg-touchdown', [switch]$ListOnly)
    $c = Get-AzContext; if (-not $c -or "$($c.Tenant.Id)" -ne "$TenantId" -or "$($c.Subscription.Id)" -ne "$SubscriptionId") { Connect-AzAccount -Tenant "$TenantId" -Subscription "$SubscriptionId" | Out-Null; $c = Get-AzContext }
    if ("$($c.Tenant.Id)" -ne "$TenantId") { throw "You signed in to another company ($($c.Tenant.Id)). Nothing was changed." }
    $name = try { Get-TdArmList '/tenants?api-version=2021-04-01' | Where-Object tenantId -eq "$TenantId" | Select-Object -First 1 } catch { }
    $group = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup"
    if (-not (Get-TdArmThing "${group}?api-version=2021-04-01")) { throw "There is no resource group $ResourceGroup in this subscription. Nothing was changed." }
    $sfx = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes("$SubscriptionId/$ResourceGroup".ToLowerInvariant()))).Substring(0, 8).ToLowerInvariant()
    Write-Host "Signed in as $($c.Account.Id)."
    [void](Invoke-TdRemoval ([pscustomobject]@{ Company = $(if ($name.displayName) { $name.displayName } else { "$TenantId" }); Group = $group; Suffix = $sfx }) -ListOnly:$ListOnly)
}

if ($MyInvocation.InvocationName -ne '.') { $ErrorActionPreference = 'Stop'; Start-TdRemovalByHand @args }
