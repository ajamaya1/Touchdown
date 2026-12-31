# The scripts that set up Azure, above all a second run. Run with PowerShell 7.
# A pretend Azure, Entra and Exchange, never the real ones. No module is loaded by itself here, so a call nobody pretends fails instead of reaching the real thing.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"
Set-StrictMode -Off
Import-Module Microsoft.PowerShell.Archive, Microsoft.PowerShell.Utility, Microsoft.PowerShell.Management, Microsoft.PowerShell.Security
$oldLoad = $global:PSModuleAutoLoadingPreference; $global:PSModuleAutoLoadingPreference = 'None'
. "$root\Azure\Touchdown.Deploy.ps1"

$company = 'aaaaaaaa-0000-0000-0000-000000000001'; $other = 'aaaaaaaa-0000-0000-0000-000000000002'; $me = '11111111-1111-1111-1111-111111111111'; $subId = 'bbbbbbbb-0000-0000-0000-000000000001'
$relayId = 'cccccccc-0000-0000-0000-000000000001'; $liveId = 'cccccccc-0000-0000-0000-000000000002'; $goneId = 'cccccccc-0000-0000-0000-000000000009'
$hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes("$subId/rg-touchdown"))).Substring(0, 8).ToLowerInvariant()
$sub = "/subscriptions/$subId"; $rg = "$sub/resourceGroups/rg-touchdown"; $sfx = $hash
$mainStore = "$rg/providers/Microsoft.Storage/storageAccounts/touchdown$sfx"; $recStore = "$rg/providers/Microsoft.Storage/storageAccounts/touchdownrec$sfx"; $vaultAt = "$rg/providers/Microsoft.KeyVault/vaults/touchdown-$sfx"
$config = "$recStore/blobServices/default/containers/touchdown-config"; $records = "$recStore/blobServices/default/containers/policy-records"; $signal = "$rg/providers/Microsoft.SignalRService/signalR/touchdown-signalr-$sfx"
# Every role assignment of the template, written out by hand: who, where, which role.
$wanted = @(
    @('relay', $mainStore, 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b'), @('relay', $mainStore, '974c5e8b-45b9-4653-ba55-5f855dd0fb88'), @('relay', $mainStore, '0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3')
    @('live', $mainStore, 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b'), @('live', $mainStore, '76199698-9eea-4c19-bc75-cec21354c6b6')
    @('live', $vaultAt, 'id-link'), @('live', "$mainStore/queueServices/default/queues/touchdown-test", 'c6a89b2d-59bc-44d0-9896-0f6e12d7b80a'), @('live', $config, 'id-config'), @('relay', $config, '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1')
    @('relay', $records, 'id-record'), @('live', $records, '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1'), @('deployer', $config, 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'), @('relay', $vaultAt, '4633458b-17de-408a-b874-0445c86b69e6')
    @('deployer', $vaultAt, 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7'), @('relay', "$rg/providers/Microsoft.Insights/dataCollectionRules/touchdown-events", '3913510d-42f4-4e42-8a64-420c390055eb'), @('relay', "$rg/providers/Microsoft.OperationalInsights/workspaces/touchdown-logs", 'id-place')
    @('relay', $signal, 'id-send'), @('live', $signal, 'id-ticket'))
$roleNames = @{ "Touchdown alert link writer $sfx" = 'id-link'; "Touchdown checklist writer $sfx" = 'id-config'; "Touchdown record writer $sfx" = 'id-record'; "Touchdown place lookup $sfx" = 'id-place'; "Touchdown send updates ($sfx)" = 'id-send'; "Touchdown listen tickets ($sfx)" = 'id-ticket' }

function New-Right { param($Who, $Place, $Role, $Condition) $n = [guid]::NewGuid(); @{ id = "$Place/providers/Microsoft.Authorization/roleAssignments/$n"; name = "$n"; properties = @{ scope = $Place; roleDefinitionId = "$sub/providers/Microsoft.Authorization/roleDefinitions/$Role"; principalId = $Who; principalType = $(if ($Who -eq $me) { 'User' } else { 'ServicePrincipal' }); condition = $Condition } } }
function New-Cert {
    param([string]$Name, [int]$Until = 3650)
    $k = [Security.Cryptography.RSA]::Create(2048)
    [Security.Cryptography.X509Certificates.CertificateRequest]::new("CN=$Name", $k, 'SHA256', [Security.Cryptography.RSASignaturePadding]::Pkcs1).CreateSelfSigned([DateTimeOffset]::UtcNow.AddDays(-4000), [DateTimeOffset]::UtcNow.AddDays($Until))
}
function ConvertTo-Saved { param([string]$Pem) [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Pem)) }
function Read-Pem { param([string]$Pem) $c = [Security.Cryptography.X509Certificates.X509Certificate2Collection]::new(); $c.ImportFromPem($Pem); @($c | ForEach-Object Subject) -join ',' }

# The pretend Azure. $script:Az has what is there: the end of a path and the answer. $script:Codes has other HTTP codes.
function Set-Azure {
    param([switch]$Empty)
    $script:Az = @{}; $script:Codes = @{}; $script:Rights = [Collections.Generic.List[object]]::new(); $script:Calls = [Collections.Generic.List[string]]::new(); $script:Bodies = @{}; $script:Off = [Collections.Generic.List[string]]::new(); $script:AzMe = @{ id = $me; userPrincipalName = 'sam@contoso.com' }; $script:Deleted = @()
    if ($Empty) { return }
    $script:Az["$rg"] = @{ location = 'westeurope' }
    $script:Az["$rg/resources"] = @{ value = @(foreach ($n in "touchdown$sfx", "touchdownrec$sfx", "touchdown-$sfx", "touchdown-relay-$sfx", "touchdown-live-$sfx", 'touchdown-plan', 'touchdown-logs', 'touchdown-events') { @{ name = $n; location = $(if ($n -like '*relay*') { 'West Europe' } else { 'westeurope' }) } }; @{ name = 'somebody-elses'; location = 'eastus' }) }
    $script:Az["$rg/providers/Microsoft.Web/sites/touchdown-relay-$sfx"] = @{ identity = @{ principalId = $relayId } }; $script:Az["$rg/providers/Microsoft.Web/sites/touchdown-live-$sfx"] = @{ identity = @{ principalId = $liveId } }
    $script:Az["$rg/providers/Microsoft.Authorization/roleDefinitions"] = @{ value = @($roleNames.Keys | ForEach-Object { @{ name = $roleNames[$_]; properties = @{ roleName = $_ } } }) }
    foreach ($r in $wanted | Where-Object { $_[1] -ne $signal }) { $script:Rights.Add((New-Right @{ relay = $relayId; live = $liveId; deployer = $me }[$r[0]] $r[1] $r[2])) }
}
function Invoke-AzRestMethod {
    param($Method = 'GET', $Path, $Uri, $Payload)
    $say = { param($Code, $Data) [pscustomobject]@{ StatusCode = $Code; Content = ($Data | ConvertTo-Json -Depth 40) } }
    if ($Uri) { if ($Uri -like 'https://graph.microsoft.com/v1.0/me?*') { return & $say $(if ($script:AzMe) { 200 } else { 403 }) $script:AzMe }; throw "Nobody pretends $Uri" }
    $at = ($Path -split '\?')[0]; $script:Calls.Add("$Method $at"); if ($Payload) { $script:Bodies["$Method $at"] = $Payload | ConvertFrom-Json -Depth 60 }
    foreach ($k in $script:Codes.Keys) { if ("$Method $at" -like $k) { return & $say $script:Codes[$k] @{ error = @{ code = 'Pretend'; message = 'no' } } } }
    if ($at -match '^/subscriptions/[^/]+/providers/(Microsoft\.\w+)(/register)?$') { $p = $Matches[1]; if ($Matches[2]) { [void]$script:Off.Remove($p) }; return & $say 200 @{ registrationState = $(if ($p -in $script:Off) { 'NotRegistered' } else { 'Registered' }) } }
    if ($at -like '*/deletedVaults') { return & $say 200 @{ value = @($script:Deleted) } }
    if ($at -match '^(.+)/providers/Microsoft\.Authorization/roleAssignments$') { $p = $Matches[1]; return & $say 200 @{ value = @($script:Rights | Where-Object { $_.properties.scope -eq $p }) + @(New-Right $me $rg '8e3af657-a8ff-443c-a75c-2fe8c4bcb635') } }
    if ($Method -eq 'PUT') { if ($at -like '*/vaults/*') { $script:Deleted = @(); $script:Az[$at] = @{ properties = @{ provisioningState = 'Succeeded' } } }; return & $say 201 @{} }
    if ($at -like '*/deployments/touchdown') { return & $say 200 @{ properties = @{ provisioningState = 'Succeeded'; outputs = @{ relayName = @{ value = "touchdown-relay-$sfx" }; liveName = @{ value = "touchdown-live-$sfx" }; recordsName = @{ value = "touchdownrec$sfx" }; vaultName = @{ value = "touchdown-$sfx" }; relayPrincipalId = @{ value = $relayId } } } } }
    if ($at -like '*/validate') { return & $say 200 @{ properties = @{ provisioningState = 'Succeeded' } } }
    if ($at -like '*/functions') { $f = if ($at -like '*relay*') { 'Relay' } else { 'LiveView' }; return & $say 200 @{ value = @(Get-ChildItem "$root\$f" -Directory | ForEach-Object { @{ name = "x/$($_.Name)" } }) } }
    if ($at -like '*/syncfunctiontriggers') { return & $say 200 @{} }
    if ($script:Az.ContainsKey($at)) { return & $say 200 $script:Az[$at] }
    & $say 404 @{ error = @{ code = 'ResourceNotFound' } }
}
function Start-Sleep { }
function Get-AzContext { $script:Context }
function Connect-AzAccount { param($Tenant, $Subscription) $script:SignIns += , "$Tenant"; if ($script:Next) { $script:Context = $script:Next } }
function New-Context { param($Tenant = $company) [pscustomobject]@{ Account = [pscustomobject]@{ Id = 'sam@contoso.com' }; Tenant = [pscustomobject]@{ Id = $Tenant }; Subscription = [pscustomobject]@{ Id = $subId } } }
function Reset-SignIn { $script:Context = New-Context; $script:Next = $null; $script:SignIns = @(); $script:MgTenant = $company; $script:App = $null; $script:Graph = [Collections.Generic.List[string]]::new(); $script:Answers = [Collections.Generic.Queue[string]]::new(); $script:Questions = [Collections.Generic.List[string]]::new() }
function Read-Host { param($Prompt, [switch]$AsSecureString) $script:Questions.Add($Prompt); if (-not $script:Answers.Count) { throw "Nobody answers: $Prompt" }; $script:Answers.Dequeue() }
function Get-Template { Get-Content "$root\Azure\azuredeploy.json" -Raw | ConvertFrom-Json -Depth 60 -AsHashtable }
function Get-Script { param($Name) [scriptblock]::Create(((Get-Content "$root\Azure\$Name" -Raw) -replace '(?m)^#Requires.*$').Replace("= `$PSScriptRoot", "= '$root\Azure'").Replace('$PSScriptRoot', "$root\Azure")) }

try {
Reset-SignIn
Describe 'The Intune certificates on a second run' {
    $a = New-Cert 'Intune A'; $b = New-Cert 'Intune B'; $past = New-Cert 'Intune past' -Until -10; $pemA = $a.ExportCertificatePem() + "`n"
    It 'keeps the ones the relay has, also when they are over, each one once' {
        $r = Join-TdIntuneCa -Pem $pemA -Saved (ConvertTo-Saved ($b.ExportCertificatePem(), $a.ExportCertificatePem(), $past.ExportCertificatePem(), $b.ExportCertificatePem() -join "`n"))
        Assert-Equal $r.Extra.Count 2; $all = Read-Pem $r.Pem; Assert-Equal ($all -split ',').Count 3; foreach ($n in 'A', 'B', 'past') { Assert-True ($all -match "Intune $n") $n }; Assert-Equal $r.Damaged $false
    }
    It 'leaves the file as it is when there is nothing to add' { foreach ($s in '', (ConvertTo-Saved $pemA)) { $r = Join-TdIntuneCa -Pem $pemA -Saved $s; Assert-Equal $r.Pem $pemA; Assert-Equal $r.Extra.Count 0; Assert-Equal $r.Damaged $false } }
    It 'says so when the saved ones cannot be read' { foreach ($s in '%%%', (ConvertTo-Saved 'nothing here')) { $r = Join-TdIntuneCa -Pem $pemA -Saved $s; Assert-Equal $r.Damaged $true; Assert-Equal $r.Pem $pemA } }
    It 'drops them only when asked, and names them' { $r = Join-TdIntuneCa -Pem $pemA -Saved (ConvertTo-Saved $b.ExportCertificatePem()) -OnlyFile; Assert-Equal $r.Pem $pemA; Assert-Equal $r.Extra[0].Subject 'CN=Intune B' }
}
Describe 'Role assignments on a second run' {
    $go = { param([switch]$Live) $t = Get-Template; $r = Set-TdRoleAssignment -Template $t -Group $rg -Suffix $sfx -Deployer $me -LiveUpdates:$Live; [pscustomobject]@{ R = $r; T = $t; Left = @($t.resources | Where-Object type -eq 'Microsoft.Authorization/roleAssignments') } }
    It 'changes nothing about the names on a first run, and writes out the lists' {
        Set-Azure -Empty; $x = & $go -Live; Assert-Equal "$($x.R.There) $($x.R.Added) $($x.R.Old)" '0 18 0'
        foreach ($l in $x.Left) { Assert-True ($l.name -like '`[guid(resourceGroup().id, *') $l.name; Assert-True (-not $l.copy); Assert-True (($l | ConvertTo-Json -Depth 20) -notmatch 'copyIndex') $l.name }
        Assert-True ("[guid(resourceGroup().id, variables('relay'), variables('roleBlobOwner'))]" -in $x.Left.name); Assert-True ("[guid(resourceGroup().id, 'signalr-send', 'assignment')]" -in $x.Left.name); Assert-True ("[guid(resourceGroup().id, 'deployer-config', parameters('deployerObjectId'))]" -in $x.Left.name)
        $before = @((Get-Template).resources | Where-Object type -ne 'Microsoft.Authorization/roleAssignments'); Assert-Equal @($x.T.resources).Count ($before.Count + 18) 'everything else stays'
    }
    It 'knows for each one who, where and which role' {
        foreach ($r in $wanted) {
            Set-Azure; $script:Rights.Clear(); $script:Rights.Add((New-Right @{ relay = $relayId; live = $liveId; deployer = $me }[$r[0]] $r[1] $r[2])); $x = & $go -Live
            Assert-Equal "$($x.R.There) $($x.R.Added)" '1 17' ($r -join ' ')
        }
    }
    It 'leaves out the ones that are there, whatever their name' { Set-Azure; $x = & $go; Assert-Equal "$($x.R.There) $($x.R.Added) $($x.R.Old)" '16 0 0' }
    It 'does not take another one for the same' {
        foreach ($change in { $args[0].properties.principalId = $goneId }, { $args[0].properties.scope = $rg }, { $args[0].properties.roleDefinitionId = "$sub/providers/Microsoft.Authorization/roleDefinitions/other" }, { $args[0].properties.condition = 'only on Mondays' }) {
            Set-Azure; & $change $script:Rights[5]; $x = & $go; Assert-Equal "$($x.R.There) $($x.R.Added)" '15 1' "$change"
        }
    }
    It 'gives a new name when an app was made again, and says what is left over' {
        Set-Azure; $script:Az.Remove("$rg/providers/Microsoft.Web/sites/touchdown-relay-$sfx"); $x = & $go; Assert-Equal "$($x.R.There) $($x.R.Added) $($x.R.Old) $($x.R.OldRelay)" '8 8 8 True'
        foreach ($l in $x.Left) { $id = [guid]::Empty; Assert-True ([guid]::TryParse($l.name, [ref]$id)) $l.name; Assert-True ($l.properties.principalId -match "variables\('relay'\)") }; Assert-Equal @($x.Left.name | Select-Object -Unique).Count 8
        Set-Azure; $script:Az["$rg/providers/Microsoft.Web/sites/touchdown-live-$sfx"].identity.principalId = $goneId; $x = & $go; Assert-Equal "$($x.R.There) $($x.R.Added) $($x.R.Old) $($x.R.OldRelay)" '10 6 6 False'
    }
    It 'gives the next person who runs it their own two' { Set-Azure; $t = Get-Template; $r = Set-TdRoleAssignment -Template $t -Group $rg -Suffix $sfx -Deployer $other; Assert-Equal "$($r.There) $($r.Added) $($r.Old)" '14 2 0'; Assert-Equal @($t.resources | Where-Object { $_.type -like '*roleAssignments' -and $_.name -match 'deployerObjectId' }).Count 2 }
    It 'stops when it may not look' { Set-Azure; $script:Codes['GET */roleAssignments'] = 403; Assert-Throws { & $go } '*403*' }
}
Describe 'The region' {
    $in = { param($r, $n = 'touchdown-logs') [pscustomobject]@{ Name = $n; Region = $r } }
    It 'stays where it is, and is only a choice the first time' {
        Assert-Equal (Select-TdRegion @() '') 'southcentralus'; Assert-Equal (Select-TdRegion @() 'West Europe') 'westeurope'
        Set-Azure; $p = @(Get-TdPlace -Group $rg -Suffix $sfx); Assert-Equal $p.Count 8 'not what belongs to somebody else'; Assert-Equal (Select-TdRegion $p '') 'westeurope'; Assert-Equal (Select-TdRegion $p 'West Europe') 'westeurope'
    }
    It 'refuses another one' { Assert-Throws { Select-TdRegion @(& $in westeurope) 'eastus' } '*is in westeurope already*cannot move it to eastus*Nothing was changed*' }
    It 'names what is in the wrong region' { Assert-Throws { Select-TdRegion @((& $in westeurope), (& $in westeurope b), (& $in southcentralus touchdown-signalr-ab12)) '' } '*Most of it is in westeurope*touchdown-signalr-ab12 in southcentralus. Nothing was changed*' }
}
Describe 'What the owner changed in Azure' {
    $set = {
        Set-Azure
        $script:Az["$rg/providers/Microsoft.OperationalInsights/workspaces/touchdown-logs"] = @{ properties = @{ sku = @{ name = 'CapacityReservation'; capacityReservationLevel = 100; lastSkuUpdate = 'x' }; retentionInDays = 90; workspaceCapping = @{ dailyQuotaGb = 5.0; quotaNextResetTime = 'x' }; publicNetworkAccessForQuery = 'Disabled'; features = @{ legacy = 0; enableLogAccessUsingOnlyResourcePermissions = $false }; provisioningState = 'Succeeded' } }
        $script:Az["$rg/providers/Microsoft.Web/serverfarms/touchdown-plan"] = @{ sku = @{ name = 'P1v3'; capacity = 2 } }
        $script:Az[$recStore] = @{ sku = @{ name = 'Standard_ZRS'; tier = 'Standard' }; properties = @{ publicNetworkAccess = 'Enabled'; networkAcls = @{ bypass = 'AzureServices'; defaultAction = 'Deny'; ipRules = @(@{ value = '203.0.113.5'; action = 'Allow' }); virtualNetworkRules = @() } } }
        $script:Az[$mainStore] = @{ sku = @{ name = 'Standard_LRS' }; properties = @{} }
    }
    It 'stays: days, limits, storage and server' {
        . $set; $k = Select-TdDeploySetting -Now (Get-TdDeploySetting -Group $rg -Suffix $sfx); $w = $k.workspaceSettings
        Assert-Equal ($w | ConvertTo-Json -Depth 5 -Compress | ConvertFrom-Json -AsHashtable | ForEach-Object { "$($_.sku.name) $($_.sku.capacityReservationLevel) $($_.sku.Count) $($_.retentionInDays) $($_.workspaceCapping.dailyQuotaGb) $($_.workspaceCapping.Count) $($_.publicNetworkAccessForQuery) $($_.features.enableLogAccessUsingOnlyResourcePermissions) $($_.features.Count) $($_.Count)" }) 'CapacityReservation 100 2 90 5 1 Disabled False 1 5' 'only what the template may set'
        Assert-Equal "$($k.planSku) $($k.planCapacity)" 'P1v3 2'; Assert-Equal "$($k.recordsSettings.sku) $($k.recordsSettings.networkAcls.defaultAction) $($k.recordsSettings.networkAcls.ipRules[0].value)" 'Standard_ZRS Deny 203.0.113.5'
        Assert-Equal "$($k.storageSettings.sku) $($k.storageSettings.publicNetworkAccess) $($k.storageSettings.networkAcls.defaultAction)" 'Standard_LRS Enabled Allow' 'what Azure leaves out is its default'
        $t = @(Get-TdKeptText $k) -join '|'; Assert-Equal $t 'Log workspace: 90 days, CapacityReservation, at most 5 GB a day|Storage: Standard_LRS, no network limits|Records storage: Standard_ZRS, with your network limits|Server: P1v3, 2 of them'
        $plan = Get-Template; foreach ($n in $k.Keys) { Assert-True ([bool]$plan.parameters[$n]) "the template takes $n" }
    }
    It 'has no limit when Azure says -1, and says nothing on a first run' {
        . $set; $script:Az["$rg/providers/Microsoft.OperationalInsights/workspaces/touchdown-logs"].properties.workspaceCapping.dailyQuotaGb = -1.0; Assert-Equal (Get-TdWorkspaceSetting "$rg/providers/Microsoft.OperationalInsights/workspaces/touchdown-logs").ContainsKey('workspaceCapping') $false
        Set-Azure -Empty; Assert-Equal @(Get-TdKeptText (Select-TdDeploySetting -Now (Get-TdDeploySetting -Group $rg -Suffix $sfx))).Count 0
    }
    It 'never loosens the fixed rules, and starts the way it always did' {
        $t = Get-Template; $s = @($t.resources | Where-Object type -eq 'Microsoft.Storage/storageAccounts'); Assert-Equal $s.Count 2
        foreach ($x in $s) { Assert-Equal "$($x.properties.minimumTlsVersion) $($x.properties.supportsHttpsTrafficOnly) $($x.properties.allowBlobPublicAccess) $($x.properties.allowSharedKeyAccess)" 'TLS1_2 True False False' }
        Assert-True ($s[0].sku.name -match 'storageSettings' -and $s[0].name -match "'storage'" -and $s[1].sku.name -match 'recordsSettings' -and $s[1].name -match "'records'")
        $p = $t.parameters; Assert-Equal "$($p.planSku.defaultValue) $($p.planCapacity.defaultValue) $($p.workspaceSettings.defaultValue.sku.name) $($p.workspaceSettings.defaultValue.retentionInDays) $($p.storageSettings.defaultValue.sku) $($p.recordsSettings.defaultValue.sku)" 'B1 1 PerGB2018 30 Standard_LRS Standard_LRS'
    }
}
Describe 'A Key Vault that was deleted' {
    $gone = @{ name = "touchdown-$sfx"; properties = @{ location = 'westeurope'; deletionDate = '2026-12-01T10:00:00Z'; scheduledPurgeDate = '2026-12-31T10:00:00Z'; purgeProtectionEnabled = $false } }; $have = $gone | ConvertTo-Json -Depth 5 | ConvertFrom-Json
    It 'is found by its name' { Set-Azure -Empty; $script:Deleted = @(@{ name = 'touchdown-other' }, $gone); Assert-Equal (Get-TdDeletedVault -Subscription $sub -Name "touchdown-$sfx").properties.location 'westeurope'; Assert-Equal (Get-TdDeletedVault -Subscription $sub -Name 'touchdown-none') $null }
    It 'warns when it may not look, and stops at any other problem' {
        Set-Azure -Empty; $script:Codes['GET */deletedVaults'] = 403; $w = @(Get-TdDeletedVault -Subscription $sub -Name "touchdown-$sfx" 3>&1); Assert-True ("$w" -match 'Manage deleted vaults') "$w"
        $script:Codes['GET */deletedVaults'] = 500; Assert-Throws { Get-TdDeletedVault -Subscription $sub -Name x } '*500*'
    }
    It 'comes back only after a yes' {
        Reset-SignIn; $script:Answers.Enqueue('y'); $t = @(Confirm-TdVaultReturn $have 6>&1) -join ' '; Assert-True ($t -match 'deleted on 2026-12-01.*until 2026-12-31') $t; Assert-Equal $script:Questions.Count 1
        $script:Answers.Enqueue(''); Assert-Throws { Confirm-TdVaultReturn $have 6>$null } '*still deleted. Nothing was changed.*Purge*cannot be undone*'
        $have.properties.purgeProtectionEnabled = $true; $script:Answers.Enqueue('n'); Assert-Throws { Confirm-TdVaultReturn $have 6>$null } '*only comes free on 2026-12-31*'; $have.properties.purgeProtectionEnabled = $false
    }
    It 'is brought back, not made new' { Set-Azure -Empty; Restore-TdVault -Group $rg -Vault $have -Tenant $company; $b = $script:Bodies["PUT $vaultAt"]; Assert-Equal "$($b.properties.createMode) $($b.location) $($b.properties.tenantId)" "recover westeurope $company" }
}
Describe 'Signing in' {
    It 'switches on only the services that are off' {
        Set-Azure; $script:Off.Add('Microsoft.KeyVault'); Register-TdProvider -Subscription $sub -Name 'Microsoft.Web', 'Microsoft.KeyVault', 'Microsoft.Storage' -Seconds 0
        Assert-Equal (@($script:Calls | Where-Object { $_ -like 'POST *' }) -join ',') "POST $sub/providers/Microsoft.KeyVault/register"
    }
    It 'stops when Azure and Entra are not the same company or person' {
        Set-Azure; $sam = [pscustomobject]@{ id = $me; userPrincipalName = 'sam@contoso.com' }; Assert-TdSameAccount -Tenant $company -GraphTenant $company -Me $sam
        Assert-Throws { Assert-TdSameAccount -Tenant $company -GraphTenant $other -Me $sam } "*one company ($company) and Entra to another ($other). Nothing was changed*"
        $script:AzMe = @{ id = $relayId; userPrincipalName = 'kim@contoso.com' }; Assert-Throws { Assert-TdSameAccount -Tenant $company -GraphTenant $company -Me $sam } '*Azure is signed in as kim@contoso.com and Entra as sam@contoso.com. Nothing was changed*'
        $script:AzMe = $null; Assert-Throws { Assert-TdSameAccount -Tenant $company -GraphTenant $company -Me $sam } '*HTTP 403*'
    }
    It 'goes to the company that was asked for, or stops' {
        Reset-SignIn; Assert-Equal (Connect-TdAzure).Tenant.Id $company; Assert-Equal (Connect-TdAzure $company).Tenant.Id $company; Assert-Equal $script:SignIns.Count 0
        $script:Next = New-Context $other; Assert-Equal (Connect-TdAzure $other).Tenant.Id $other; Assert-Equal ($script:SignIns -join ',') $other
        Reset-SignIn; Assert-Throws { Connect-TdAzure $other } "*another company ($company). Nothing was changed*"
        Reset-SignIn; $script:Context = $null; $script:Next = New-Context; Assert-Equal (Connect-TdAzure).Tenant.Id $company; Assert-Equal $script:SignIns.Count 1
    }
    It 'says the name of the company when Azure knows it' { Set-Azure -Empty; Assert-Equal (Get-TdCompanyText $company) $company; $script:Az['/tenants'] = @{ value = @(@{ tenantId = $company; displayName = 'Contoso'; defaultDomain = 'contoso.com' }) }; Assert-Equal (Get-TdCompanyText $company) 'Contoso (contoso.com)' }
}
Describe 'The sign-in app' {
    It 'is left alone when it is right already' {
        $url = 'https://a.example/cb'; $app = New-TdSignInBody -App $null -Address $url | ConvertTo-Json -Depth 5 | ConvertFrom-Json; $body = { param($u) New-TdSignInBody -App $app -Address $u }
        Assert-Equal (Test-TdSignInApp $app (& $body $url)) $true; Assert-Equal (Test-TdSignInApp $app (& $body 'https://b.example/cb')) $false
        $app.groupMembershipClaims = $null; Assert-Equal (Test-TdSignInApp $app (& $body $url)) $false; $app.groupMembershipClaims = 'ApplicationGroup'; $app.web.implicitGrantSettings.enableIdTokenIssuance = $false; Assert-Equal (Test-TdSignInApp $app (& $body $url)) $false
    }
}
Describe 'The whole deploy script, with a pretend Azure' {
    $script:pemFile = Join-Path ([IO.Path]::GetTempPath()) "td-$([guid]::NewGuid()).pem"; [IO.File]::WriteAllText($script:pemFile, (New-Cert 'Intune new').ExportCertificatePem())
    function Connect-MgGraph { }
    function Get-MgContext { [pscustomobject]@{ TenantId = $script:MgTenant } }
    function Get-AzAccessToken { [pscustomobject]@{ Token = 'x' } }
    function Invoke-WebRequest { param($Method, $Uri, $InFile, $ContentType, $Authentication, $Token, $TimeoutSec, $Headers, $Body, [switch]$SkipHttpErrorCheck) $script:Calls.Add("$Method $Uri"); [pscustomobject]@{ StatusCode = $(if ($Uri -like '*access.json') { 409 } else { 200 }); Headers = @{ ETag = '1' }; RawContentStream = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes('{"places":[]}')) } }
    function Invoke-MgGraphRequest {
        param($Method, $Uri, $Body, $ContentType, $OutputType)
        $script:Graph.Add("$Method $($Uri -replace '^https://graph.microsoft.com/v1.0/')")
        if ($Uri -like '*/me?*') { return [pscustomobject]@{ id = $me; userPrincipalName = 'sam@contoso.com' } }
        if ($Uri -like '*/applications?*') { return [pscustomobject]@{ value = @($script:App | Where-Object { $_ }) } }
        if ($Uri -like '*servicePrincipals?*00000003-0000*') { return [pscustomobject]@{ value = @([pscustomobject]@{ id = 'graph'; appRoles = @(foreach ($r in $script:Permits.Keys) { [pscustomobject]@{ id = $r; value = $script:Permits[$r]; allowedMemberTypes = @('Application') } }) }) } }
        if ($Uri -like '*appRoleAssignments*' -and $Method -eq 'GET') { return [pscustomobject]@{ value = @($script:Given | ForEach-Object { [pscustomobject]@{ appRoleId = $_ } }) } }
        if ($Uri -like '*appRoleAssignments*' -and $Method -eq 'POST') { $new = ($Body | ConvertFrom-Json).appRoleId; if ($new -eq $script:NotAllowed) { throw 'Forbidden' }; $script:Allowed += $new }
        if ($Uri -like '*servicePrincipals?*') { return [pscustomobject]@{ value = @([pscustomobject]@{ id = 'sp'; appRoleAssignmentRequired = $true }) } }
        [pscustomobject]@{ id = 'app'; appId = 'app-id' }
    }
    $script:Permits = @{ read = 'DeviceManagementManagedDevices.Read.All'; tags = 'DeviceManagementServiceConfig.Read.All'; write = 'DeviceManagementServiceConfig.ReadWrite.All' }; $script:Given = 'read', 'tags'; $script:NotAllowed = ''; $script:Allowed = @()
    $deploy = Get-Script 'Deploy-TouchdownRelay.ps1'
    $run = { param([hashtable]$More = @{}) $a = @{ TenantId = $company; SubscriptionId = $subId; IntuneCaPath = $script:pemFile } + $More; $script:Said = (& { try { & $deploy @a } catch { "THROWN $($_.Exception.Message)" } } *>&1 | Out-String -Width 4000); $script:Said }
    $sent = { $script:Bodies["PUT $rg/providers/Microsoft.Resources/deployments/touchdown"].properties }
    $wrote = { @($script:Calls | Where-Object { $_ -match '^(PUT|PATCH|DELETE) |/register$' }).Count + @($script:Graph | Where-Object { $_ -notlike 'GET *' }).Count }
    It 'builds everything the first time' {
        Set-Azure -Empty; Reset-SignIn; $t = & $run; Assert-True ($t -match 'RelayUrl' -and $t -notmatch 'THROWN|WARNING') $t; $d = & $sent
        Assert-Equal $d.parameters.location.value 'southcentralus'; Assert-Equal @($d.template.resources | Where-Object type -eq 'Microsoft.Authorization/roleAssignments').Count 16; foreach ($k in 'workspaceSettings', 'storageSettings', 'planSku') { Assert-Equal ([bool]$d.parameters.$k) $false $k }
        Assert-Equal $script:Bodies["PUT $rg"].location 'southcentralus'
    }
    It 'keeps what is there the second time, and adds no role assignment' {
        Set-Azure; Reset-SignIn; $script:App = New-TdSignInBody -App $null -Address "https://touchdown-live-$sfx.azurewebsites.net/.auth/login/aad/callback" | ConvertTo-Json -Depth 5 | ConvertFrom-Json; $script:App | Add-Member id 'app'; $script:App | Add-Member appId 'app-id'
        $script:Az["$rg/providers/Microsoft.Web/sites/touchdown-relay-$sfx/config/appsettings/list"] = @{ properties = @{ TOUCHDOWN_TIMEZONE = 'Europe/Paris'; TOUCHDOWN_INTUNE_CA = (ConvertTo-Saved (New-Cert 'Intune old').ExportCertificatePem()) } }
        $script:Az["$rg/providers/Microsoft.Web/serverfarms/touchdown-plan"] = @{ sku = @{ name = 'B2'; capacity = 1 } }
        $t = & $run; Assert-True ($t -match 'RelayUrl' -and $t -notmatch 'THROWN|WARNING') $t; Assert-True ($t -match 'They stay:\s+CN=Intune old' -and $t -match 'Server: B2' -and $t -match 'Region: westeurope' -and $t -match '16 are there already, 0 to add') $t
        $d = & $sent; Assert-Equal "$($d.parameters.location.value) $($d.parameters.planSku.value) $($d.parameters.timeZone.value)" 'westeurope B2 Europe/Paris'
        $c = Read-Pem ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($d.parameters.intuneCa.value))); Assert-Equal $c 'CN=Intune new,CN=Intune old'
        Assert-Equal @($script:Calls -like '*/register').Count 0; Assert-Equal @($script:Graph -like 'PATCH *').Count 0; Assert-Equal @($d.template.resources | Where-Object type -eq 'Microsoft.Authorization/roleAssignments').Count 0
        $t = & $run @{ OnlyFileCertificates = $true }; Assert-True ($t -match 'After this it does not.*\s+CN=Intune old') $t; Assert-Equal (Read-Pem ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((& $sent).parameters.intuneCa.value)))) 'CN=Intune new'
    }
    It 'gives the relay the two rights to read Intune, only when missing, and goes on without the second' {
        $try = { param($Has, $No = '') Set-Azure; Reset-SignIn; $script:Given = $Has; $script:NotAllowed = $No; $script:Allowed = @(); & $run }
        try {
            $t = & $try @(); Assert-Equal ($script:Allowed -join ',') 'read,tags'; Assert-True ($t -notmatch 'may not read group tags') $t; [void](& $try @('read')); Assert-Equal ($script:Allowed -join ',') 'tags'; [void](& $try @('read', 'tags')); Assert-Equal $script:Allowed.Count 0
            $t = & $try @('read') 'tags'; Assert-True ($t -match 'The relay may not read group tags yet.*Forbidden' -and $t -match 'RelayUrl' -and $t -notmatch 'THROWN') $t
            $t = & $try @() 'read'; Assert-True ($t -match 'THROWN Forbidden') $t
        } finally { $script:Given = 'read', 'tags'; $script:NotAllowed = '' }
    }
    It 'looks up places unless it is turned off, and then it stays off' {
        $at = "$rg/providers/Microsoft.Web/sites/touchdown-relay-$sfx/config/appsettings/list"; $plan = Get-Template; Assert-Equal $plan.parameters.imagedAt.defaultValue $true
        foreach ($c in @('', @{}, $true), @('on', @{}, $true), @('off', @{}, $false), @('', @{ ImagedAt = $false }, $false), @('off', @{ ImagedAt = $true }, $true)) {
            Set-Azure; Reset-SignIn; $script:Az[$at] = @{ properties = @{ TOUCHDOWN_LOCATION = $c[0] } }; $t = & $run $c[1]; $p = (& $sent).parameters.imagedAt
            Assert-Equal ($null -eq $p) $c[2] "$($c[0]) $($c[1].Values)"; if (-not $c[2]) { Assert-Equal $p.value $false }; Assert-True ($t -match "Approximate place of each setup: $(if ($c[2]) { 'on' } else { 'off' })\.") $t
        }
    }
    It 'changes nothing when it stops' {
        Set-Azure; Reset-SignIn; $t = & $run @{ Location = 'eastus' }; Assert-True ($t -match 'THROWN.*westeurope already') $t; Assert-Equal (& $wrote) 0
        Set-Azure; Reset-SignIn; $script:MgTenant = $other; $t = & $run; Assert-True ($t -match 'THROWN.*Entra to another') $t; Assert-Equal (& $wrote) 0; Assert-Equal $script:Calls.Count 0 'before it reads anything'
    }
    It 'asks about a deleted vault, uses its region, and brings it back before the build' {
        $script:Deleted = @(); $del = @{ name = "touchdown-$sfx"; properties = @{ location = 'West Europe'; deletionDate = '2026-12-01T10:00:00Z'; scheduledPurgeDate = '2026-12-31T10:00:00Z' } }
        Set-Azure -Empty; Reset-SignIn; $script:Deleted = @($del); $script:Answers.Enqueue('n'); $t = & $run; Assert-True ($t -match 'THROWN.*still deleted') $t; Assert-Equal (& $wrote) 0
        Reset-SignIn; $script:Calls.Clear(); $script:Answers.Enqueue('y'); $t = & $run; Assert-True ($t -match 'is back' -and $t -match 'RelayUrl') $t; Assert-Equal (& $sent).parameters.location.value 'westeurope'
        $puts = @($script:Calls -like 'PUT /*'); Assert-Equal ($puts -join ',') "PUT $rg,PUT $vaultAt,PUT $rg/providers/Microsoft.Resources/deployments/touchdown"
    }
    It 'only looks with -CheckOnly' { Set-Azure; Reset-SignIn; $script:Az["$rg/resources"].value = @(); $script:Deleted = @(@{ name = "touchdown-$sfx"; properties = @{ location = 'westeurope' } }); $t = & $run @{ CheckOnly = $true }; Assert-True ($t -match 'A real run asks' -and $t -match 'Azure says: Succeeded') $t; Assert-Equal (& $wrote) 0 }
    It 'tells about the email when the relay was made again' { Set-Azure; Reset-SignIn; $script:Az["$rg/providers/Microsoft.Web/sites/touchdown-relay-$sfx"].identity.principalId = $goneId; $t = & $run; Assert-True ($t -match '8 old role assignment\(s\).*Identity not found.*Add-TouchdownAlerts.ps1 again') $t }
    It 'names both Entra roles, and does not say the resource group is always enough' { $h = ((Get-Content "$root\Azure\Deploy-TouchdownRelay.ps1" -Raw) -split '#>')[0]; foreach ($w in 'Privileged Role Administrator', 'Cloud Application Administrator', 'Global Administrator', 'Owner on the subscription') { Assert-True ($h -match $w) $w } }
    Remove-Item $script:pemFile
}
Describe 'The alert scripts and the company' {
    $say = { param($Script, [hashtable]$With) (& { try { & $Script @With } catch { "THROWN $($_.Exception.Message)" } } *>&1 | Out-String -Width 4000) }
    It 'all stop at another company, before they read anything' {
        foreach ($s in @('Add-TouchdownAlerts.ps1', @{}), @('Send-TouchdownReport.ps1', @{}), @('Set-TouchdownWebhook.ps1', @{ VaultName = 'touchdown-ab12'; List = $true })) {
            Set-Azure; Reset-SignIn; $t = & $say (Get-Script $s[0]) ($s[1] + @{ TenantId = $other }); Assert-True ($t -match 'THROWN You signed in to another company') "$($s[0]): $t"; Assert-Equal $script:SignIns[0] $other; Assert-Equal $script:Calls.Count 0
        }
    }
    It 'shows the company and asks, and stops at a second no' {
        Set-Azure; Reset-SignIn; $script:Az['/tenants'] = @{ value = @(@{ tenantId = $company; displayName = 'Contoso'; defaultDomain = 'contoso.com' }) }; 'n', 'n' | ForEach-Object { $script:Answers.Enqueue($_) }
        $t = & $say (Get-Script 'Add-TouchdownAlerts.ps1') @{}; Assert-True ($t -match 'sam@contoso.com in Contoso \(contoso.com\)' -and $t -match 'THROWN Nothing was changed. Run this again with -TenantId') $t; Assert-Equal $script:SignIns.Count 1; Assert-Equal @($script:Calls | Where-Object { $_ -notlike '*tenants' }).Count 0
    }
    It 'gives Exchange the same company' { Assert-True ((Get-Content "$root\Azure\Add-TouchdownAlerts.ps1" -Raw) -match 'Set-TouchdownMailbox\.ps1" .*-TenantId \$c\.Tenant\.Id') }
}
Describe 'The one mailbox' {
    # The real script with a pretend Exchange. It ends with "exit 1", which would end the tests, so that is an error here.
    $script:Boxes = @{}; $script:Rule = $null
    function Get-Module { 'there' }; function Import-Module { }; function Connect-ExchangeOnline { }; function Disconnect-ExchangeOnline { param([switch]$Confirm) }
    function Get-ConnectionInformation { [pscustomobject]@{ State = 'Connected'; TenantID = $company } }
    function Get-AcceptedDomain { [pscustomobject]@{ DomainName = 'contoso.com' } }
    function Get-Mailbox { param($Identity, $ResultSize) if ($Identity) { $script:Boxes[$Identity] } else { $script:Boxes.Values } }
    function New-Mailbox { param([switch]$Shared, $Name, $PrimarySmtpAddress, $Alias) $script:Did += "new $PrimarySmtpAddress"; $script:Boxes[$PrimarySmtpAddress] = [pscustomobject]@{ Alias = $Alias; PrimarySmtpAddress = $PrimarySmtpAddress; ExternalDirectoryObjectId = [guid]::NewGuid() } }
    function Get-Recipient { param($Filter) $script:Boxes.Values | Where-Object { $Filter -eq "Alias -eq '$($_.Alias)'" } }
    function Get-ServicePrincipal { 'there' }
    function Get-ManagementScope { [pscustomobject]@{ Name = 'Somebody elses rule'; RecipientFilter = "Alias -eq 'kim'" }; $script:Rule }          # an unknown name gives every rule
    function Set-ManagementScope { param($Identity, $RecipientRestrictionFilter) $script:Did += "set $RecipientRestrictionFilter"; $script:Rule.RecipientFilter = $RecipientRestrictionFilter }
    function New-ManagementScope { param($Name, $RecipientRestrictionFilter) $script:Did += "make $RecipientRestrictionFilter"; $script:Rule = [pscustomobject]@{ Name = $Name; RecipientFilter = $RecipientRestrictionFilter } }
    function New-ManagementRoleAssignment { $script:Did += 'assign' }
    function Test-ServicePrincipalAuthorization { param($Identity, $Resource) [pscustomobject]@{ RoleName = 'Application Mail.Send'; InScope = "Alias -eq '$($script:Boxes[$Resource].Alias)'" -eq $script:Rule.RecipientFilter } }
    $tool = [scriptblock]::Create((Get-Script 'Set-TouchdownMailbox.ps1').ToString().Replace('exit 1', 'throw "STOPPED"'))
    $go = { param($Box, [hashtable]$More = @{}) $script:Did = @(); (& { try { & $tool -Mailbox $Box -RelayAppId $relayId -RelayObjectId $relayId @More } catch { "$_" } } *>&1 | Out-String -Width 4000) }
    $start = { Reset-SignIn; $script:Rule = $null; $script:Boxes = @{}; foreach ($n in 'touchdown', 'hr') { $script:Boxes["$n@contoso.com"] = [pscustomobject]@{ Alias = $n; PrimarySmtpAddress = "$n@contoso.com"; ExternalDirectoryObjectId = [guid]::NewGuid() } } }
    It 'makes the rule the first time, and asks nothing for the same mailbox again' {
        . $start; $t = & $go 'touchdown@contoso.com'; Assert-True ($t -match 'can send from touchdown@contoso.com' -and $t -notmatch 'STOPPED') $t; Assert-Equal ($script:Did -join '|') "make Alias -eq 'touchdown'"
        $t = & $go 'touchdown@contoso.com'; Assert-True ($t -notmatch 'STOPPED') $t; Assert-Equal $script:Questions.Count 0
    }
    It 'says which mailbox is used, and leaves it when the answer is no' {
        . $start; [void](& $go 'touchdown@contoso.com'); $script:Answers.Enqueue(''); $t = & $go 'hr@contoso.com' @{ Yes = $true }
        Assert-True ($t -match 'sends from touchdown@contoso.com now' -and $t -match 'still sends from touchdown@contoso.com. Nothing was changed' -and $t -match 'STOPPED') $t; Assert-Equal $script:Did.Count 0; Assert-Equal $script:Rule.RecipientFilter "Alias -eq 'touchdown'"
        $script:Answers.Enqueue('n'); $t = & $go 'new@contoso.com' @{ Yes = $true }; Assert-Equal $script:Did.Count 0 'no mailbox was made either'
    }
    It 'changes it after a yes, and without a question when the old mailbox is gone' {
        . $start; [void](& $go 'touchdown@contoso.com'); $script:Answers.Enqueue('Y'); $t = & $go 'hr@contoso.com'; Assert-True ($t -match 'can send from hr@contoso.com') $t; Assert-Equal ($script:Did -join '|') "set Alias -eq 'hr'"
        $script:Boxes.Remove('hr@contoso.com'); $script:Questions.Clear(); $t = & $go 'touchdown@contoso.com'; Assert-True ($t -match 'can send from touchdown') $t; Assert-Equal $script:Questions.Count 0
    }
    It 'stops when it cannot see the rule' { . $start; $script:Rule = [pscustomobject]@{ Name = 'Touchdown mailbox only' }; $t = & $go 'touchdown@contoso.com'; Assert-True ($t -match 'Cannot see which mailbox.*Nothing was changed') $t; Assert-Equal $script:Did.Count 0 }
}
} finally { $global:PSModuleAutoLoadingPreference = $oldLoad; if ($null -eq $oldLoad) { Remove-Variable PSModuleAutoLoadingPreference -Scope Global -ErrorAction SilentlyContinue } }
