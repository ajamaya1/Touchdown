# The scripts that set up Azure, above all a second run. Run with PowerShell 7.
# A pretend Azure, Entra and Exchange, never the real ones. No module is loaded by itself here, so a call nobody pretends fails instead of reaching the real thing.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"; . "$PSScriptRoot\DnsFake.ps1"
Set-StrictMode -Off
Import-Module Microsoft.PowerShell.Archive, Microsoft.PowerShell.Utility, Microsoft.PowerShell.Management, Microsoft.PowerShell.Security
$oldLoad = $global:PSModuleAutoLoadingPreference; $global:PSModuleAutoLoadingPreference = 'None'
. "$root\Azure\Touchdown.Deploy.ps1"; . "$root\Azure\Touchdown.Alerts.ps1"; . "$root\Azure\Touchdown.Health.ps1"; . "$root\Azure\Touchdown.Domain.ps1"

$company = 'aaaaaaaa-0000-0000-0000-000000000001'; $other = 'aaaaaaaa-0000-0000-0000-000000000002'; $me = '11111111-1111-1111-1111-111111111111'; $subId = 'bbbbbbbb-0000-0000-0000-000000000001'
$relayId = 'cccccccc-0000-0000-0000-000000000001'; $liveId = 'cccccccc-0000-0000-0000-000000000002'; $goneId = 'cccccccc-0000-0000-0000-000000000009'
$hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes("$subId/rg-touchdown"))).Substring(0, 8).ToLowerInvariant()
$sub = "/subscriptions/$subId"; $rg = "$sub/resourceGroups/rg-touchdown"; $sfx = $hash
$mainStore = "$rg/providers/Microsoft.Storage/storageAccounts/touchdown$sfx"; $liveStore = "$rg/providers/Microsoft.Storage/storageAccounts/touchdownlive$sfx"; $recStore = "$rg/providers/Microsoft.Storage/storageAccounts/touchdownrec$sfx"; $vaultAt = "$rg/providers/Microsoft.KeyVault/vaults/touchdown-$sfx"
$config = "$recStore/blobServices/default/containers/touchdown-config"; $access = "$recStore/blobServices/default/containers/touchdown-access"; $records = "$recStore/blobServices/default/containers/policy-records"; $signal = "$rg/providers/Microsoft.SignalRService/signalR/touchdown-signalr-$sfx"
# Every role assignment of the template, written out by hand: who, where, which role.
$wanted = @(
    @('relay', $mainStore, 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b'), @('relay', $mainStore, '974c5e8b-45b9-4653-ba55-5f855dd0fb88'), @('relay', $mainStore, '0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3')
    @('live', $liveStore, 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b'), @('live', "$mainStore/tableServices/default/tables/Runs", '76199698-9eea-4c19-bc75-cec21354c6b6'), @('live', $access, 'id-config'), @('relay', $access, '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1')
    @('live', $vaultAt, 'id-link'), @('live', "$mainStore/queueServices/default/queues/touchdown-test", 'c6a89b2d-59bc-44d0-9896-0f6e12d7b80a'), @('live', $config, 'id-config'), @('relay', $config, '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1')
    @('relay', $records, 'id-record'), @('live', $records, '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1'), @('relay', $vaultAt, '4633458b-17de-408a-b874-0445c86b69e6')
    @('relay', "$rg/providers/Microsoft.Insights/dataCollectionRules/touchdown-events", '3913510d-42f4-4e42-8a64-420c390055eb'), @('relay', "$rg/providers/Microsoft.OperationalInsights/workspaces/touchdown-logs", 'id-place')
    @('relay', $signal, 'id-send'), @('live', $signal, 'id-ticket'))
# What the version before 1.2 had instead of the four about storage and the new container. The person who deployed also had the Key Vault and the checklist.
$before = @($wanted | Where-Object { $_[1] -notin $signal, $liveStore, $access, "$mainStore/tableServices/default/tables/Runs" }) + @(, @('live', $mainStore, 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b')) + @(, @('live', $mainStore, '76199698-9eea-4c19-bc75-cec21354c6b6')) + @(, @('deployer', $vaultAt, 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7')) + @(, @('deployer', $config, 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'))
$people = @{ relay = $relayId; live = $liveId; deployer = $me }
$roleNames = @{ "Touchdown alert link writer $sfx" = 'id-link'; "Touchdown checklist writer $sfx" = 'id-config'; "Touchdown record writer $sfx" = 'id-record'; "Touchdown place lookup $sfx" = 'id-place'; "Touchdown send updates ($sfx)" = 'id-send'; "Touchdown listen tickets ($sfx)" = 'id-ticket' }

# The names an older template gave to the two rights of the person who deployed. Azure works them out.
$oldNames = 'dddddddd-0000-0000-0000-000000000001', 'dddddddd-0000-0000-0000-000000000002'
function New-Right { param($Who, $Place, $Role, $Condition, $Name) $n = $Name ?? [guid]::NewGuid(); @{ id = "$Place/providers/Microsoft.Authorization/roleAssignments/$n"; name = "$n"; properties = @{ scope = $Place; roleDefinitionId = "$sub/providers/Microsoft.Authorization/roleDefinitions/$Role"; principalId = $Who; principalType = $(if ($Who -eq $me) { 'User' } else { 'ServicePrincipal' }); condition = $Condition } } }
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
    $script:MyId = $me; $script:Files = @{}; $script:Boxes = [Collections.Generic.List[string]]::new(); $script:Vault = @{}; $script:Guard = $false; $script:OnUpload = $null; $script:OnPut = $null; $script:Tag = 0; $script:MyRoles = $null; $script:GraphCodes = @{}; $script:Zips = @(); $script:Uploads = @(); $script:Web = @{}; $script:Dns = @{}; $script:DnsTxt = @{}; $script:DnsJson = $false; $script:Raw = @{}; $script:Owners = @(); $script:Clock = [DateTime]::new(2026, 12, 30, 10, 0, 0, [DateTimeKind]::Utc); $script:Logs = @{}; $script:NoDate = $false; $script:OnLog = $null
    if (-not $Empty) { 'touchdown-config', 'touchdown-access', 'policy-records' | ForEach-Object { $script:Boxes.Add($_) }; Set-File 'touchdown-access/access.json' '{"people":[]}'; Set-File 'touchdown-access/alerts.json' '{"places":[]}' }
    if ($Empty) { return }
    $script:Az["$rg"] = @{ location = 'westeurope' }
    $script:Az["$rg/resources"] = @{ value = @(foreach ($n in "touchdown$sfx", "touchdownlive$sfx", "touchdownrec$sfx", "touchdown-$sfx", "touchdown-relay-$sfx", "touchdown-live-$sfx", 'touchdown-plan', 'touchdown-logs', 'touchdown-events') { @{ name = $n; location = $(if ($n -like '*relay*') { 'West Europe' } else { 'westeurope' }) } }; @{ name = 'somebody-elses'; location = 'eastus' }) }
    $script:Az["$rg/providers/Microsoft.Web/sites/touchdown-relay-$sfx"] = @{ identity = @{ principalId = $relayId } }; $script:Az["$rg/providers/Microsoft.Web/sites/touchdown-live-$sfx"] = @{ identity = @{ principalId = $liveId } }
    $script:Az["$rg/providers/Microsoft.Authorization/roleDefinitions"] = @{ value = @($roleNames.Keys | ForEach-Object { @{ name = $roleNames[$_]; properties = @{ roleName = $_ } } }) }
    foreach ($r in $wanted | Where-Object { $_[1] -ne $signal }) { $script:Rights.Add((New-Right @{ relay = $relayId; live = $liveId; deployer = $me }[$r[0]] $r[1] $r[2])) }
}
function Set-File { param($Name, $Text, $Meta = @{}) $script:Tag++; $script:Files[$Name] = @{ Text = $Text; ETag = "`"0x$($script:Tag)`""; Meta = $Meta } }
# Does this person have a right there? Only asked when $script:Guard is on.
function Test-May { param([string[]]$Place, [string[]]$Role) -not $script:Guard -or @($script:Rights | Where-Object { $_.properties.principalId -eq $script:MyId -and $_.properties.scope -in $Place -and ("$($_.properties.roleDefinitionId)" -split '/')[-1] -in $Role }).Count }
# Azure's log of the two apps: a copy that is made now and has started 30 seconds later.
function Add-Copy { param($App, $Code) $at = { param($s) $script:Clock.AddSeconds($s).ToString('yyyy-MM-ddTHH:mm:ss.fffffff') + 'Z' }; $script:Logs[$App] += "$(& $at 1) Creating container.`n$(& $at 29) Site is running with deployment version: $Code`n$(& $at 30) Site started.`n$(& $at 31) State: Started, Action: None, LastError: ContainerTimeout, LastErrorDetails: Site started. exit code 134`n" }
# Everything on the web: Entra, storage, Key Vault and the upload. Nothing else exists.
function Invoke-WebRequest {
    param($Method = 'GET', $Uri, $InFile, $ContentType, $Authentication, $Token, $TimeoutSec, $Headers, $Body, $MaximumRedirection, $ErrorAction, [switch]$SkipHttpErrorCheck)
    $say = { param($Code, $Text = '', $Head = @{}) [pscustomobject]@{ StatusCode = $Code; Content = $Text; Headers = $Head; RawContentStream = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($Text)) } }
    if ($Uri -like 'https://graph.microsoft.com/v1.0/*') {
        $p = $Uri.Substring(32); foreach ($k in $script:GraphCodes.Keys) { if ("$Method $p" -like $k) { return & $say $script:GraphCodes[$k] '{"error":{"message":"Forbidden"}}' } }
        if ($p -notlike '*transitiveMemberOf*') { $script:Graph.Add("$Method $p") }
        $sent = if ($Body) { [Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json }; $script:GraphBodies["$Method $p"] = $sent
        $d = if ($p -like '/me[?]*') { if (-not $script:AzMe) { return & $say 403 '{"error":{"message":"no person"}}' }; $script:AzMe }
        elseif ($p -like '/me/transitiveMemberOf*') { if ($null -eq $script:MyRoles) { return & $say 403 '{}' }; @{ value = @($script:MyRoles | ForEach-Object { @{ displayName = $_[0]; roleTemplateId = $_[1] } }) } }
        elseif ($p -like '/applications[?]*') { $by = if ($p -match "appId eq '([^']*)'") { $Matches[1] }; @{ value = @($script:App | Where-Object { $_ -and (-not $by -or $_.appId -eq $by) }) } }
        elseif ($p -like '/applications/*/owners*') { @{ value = @($script:Owners) } }
        elseif ($p -like '/servicePrincipals[?]*00000003-0000*') { @{ value = @(@{ id = 'graph'; appRoles = @(foreach ($r in $script:Permits.Keys) { @{ id = $r; value = $script:Permits[$r]; allowedMemberTypes = @('Application') } }) }) } }
        elseif ($p -like "/servicePrincipals/$liveId/appRoleAssignments*" -and $Method -eq 'GET') { @{ value = @($script:LiveGiven | ForEach-Object { @{ id = "give-$_"; appRoleId = $_; resourceId = 'graph' } }) } }
        elseif ($p -like '*appRoleAssignments*' -and $Method -eq 'GET') { @{ value = @($script:Given | ForEach-Object { @{ appRoleId = $_; resourceId = 'graph' } }) } }
        elseif ($p -like '*appRoleAssignments*' -and $Method -eq 'POST') { if ($sent.appRoleId -eq $script:NotAllowed) { return & $say 403 '{"error":{"message":"Forbidden"}}' }; $script:Allowed += $sent.appRoleId; @{} }
        elseif ($p -like '/servicePrincipals[?]*') { @{ value = @(@{ id = 'sp'; appRoleAssignmentRequired = $true }) } }
        elseif ($Method -eq 'DELETE') { return & $say 204 }
        else { @{ id = 'app'; appId = 'app-id' } }
        return & $say 200 ($d | ConvertTo-Json -Depth 10)
    }
    $script:Calls.Add("$Method $Uri")
    if ($Uri -like '*.scm.azurewebsites.net/api/zipdeploy*') { $script:Uploads += $(if ($Uri -like '*relay*') { 'relay' } else { 'live' }); if ($InFile) { $x = [IO.Compression.ZipFile]::OpenRead($InFile); $script:Zips += , @($x.Entries.FullName -replace '\\', '/'); $x.Dispose() }; if ($script:OnUpload) { & $script:OnUpload $Uri }; $script:Clock = $script:Clock.AddSeconds(20); if (-not $script:OnLog) { Add-Copy $script:Uploads[-1] "new-$($script:Uploads.Count)" }; return & $say 200 }
    if ($Uri -match '^https://touchdownrec\w+\.blob\.core\.windows\.net/([\w-]+)/([^?]+)$') {
        $box = $Matches[1]; $at = "$box/$($Matches[2])"; if (-not (Test-May "$recStore/blobServices/default/containers/$box" 'ba92f5b4-2d11-453d-a403-e96b0029c9fe', 'id-config')) { return & $say 403 '' @{ 'x-ms-error-code' = 'AuthorizationPermissionMismatch' } }
        if ($box -notin $script:Boxes) { return & $say 404 '' @{ 'x-ms-error-code' = 'ContainerNotFound' } }
        $f = $script:Files[$at]
        if ($Method -eq 'Get') { if (-not $f) { return & $say 404 '' @{ 'x-ms-error-code' = 'BlobNotFound' } }; $h = @{ ETag = $f.ETag }; foreach ($k in $f.Meta.Keys) { $h["x-ms-meta-$k"] = $f.Meta[$k] }; return & $say 200 $f.Text $h }
        if (($Headers['If-None-Match'] -and $f) -or ($Headers['If-Match'] -and $Headers['If-Match'] -ne $f.ETag)) { return & $say 412 }
        $m = @{}; foreach ($k in $Headers.Keys) { if ($k -like 'x-ms-meta-*') { $m[$k.Substring(10)] = $Headers[$k] } }; if ($script:OnPut) { & $script:OnPut $at }; if ($Headers['If-Match'] -and $Headers['If-Match'] -ne $script:Files[$at].ETag) { return & $say 412 }; Set-File $at ([Text.Encoding]::UTF8.GetString($Body)) $m; return & $say 201 '' @{ ETag = $script:Files[$at].ETag }
    }
    # The apps themselves. $script:Web has other answers: a part of the address, and the code.
    foreach ($k in $script:Web.Keys) { if ($Uri -like "*$k*") { return & $say $script:Web[$k] } }
    if ($Uri -match '^https://touchdown-relay-\w+\.azurewebsites\.net/events$') { return & $say 403 }; if ($Uri -match '^https://(touchdown-live-\w+\.azurewebsites\.net|touchdown\.contoso\.example)/live(/data)?$') { return & $say 401 }
    throw "Nobody pretends $Uri"
}
function Invoke-RestMethod {
    param($Uri, $Method = 'Get', $Body, $ContentType, $Authentication, $Token, $StatusCodeVariable, [switch]$SkipHttpErrorCheck)
    if ($Uri -notmatch '^https://touchdown-\w+\.vault\.azure\.net/secrets/([\w-]+)\?') { throw "Nobody pretends $Uri" }
    $n = $Matches[1]; $code = if (-not (Test-May $vaultAt 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7', $(if ($Method -eq 'Put') { 'id-link' } else { '4633458b-17de-408a-b874-0445c86b69e6' }))) { 403 } elseif ($Method -eq 'Put') { $script:Vault[$n] = ([Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json).value; 200 } elseif ($script:Vault.ContainsKey($n)) { 200 } else { 404 }
    Set-Variable $StatusCodeVariable $code -Scope 1; [pscustomobject]@{ value = $(if ($code -eq 200) { $script:Vault[$n] }) }
}
function Get-AzAccessToken { [pscustomobject]@{ Token = 'x' } }
function Invoke-AzRestMethod {
    param($Method = 'GET', $Path, $Uri, $Payload)
    $say = { param($Code, $Data) [pscustomobject]@{ StatusCode = $Code; Content = ($Data | ConvertTo-Json -Depth 40); Headers = $(if ($script:NoDate) { @{} } else { @{ Date = [DateTimeOffset]$script:Clock } }) } }
    if ($Uri) { throw "Nobody pretends $Uri" }
    $at = ($Path -split '\?')[0]; $script:Calls.Add("$Method $at"); if ($Payload) { $script:Bodies["$Method $at"] = $Payload | ConvertFrom-Json -Depth 60 }
    foreach ($k in $script:Codes.Keys) { if ("$Method $at" -like $k) { return & $say $script:Codes[$k] @{ error = @{ code = 'Pretend'; message = 'no' } } } }
    if ($at -match '^/subscriptions/[^/]+/providers/(Microsoft\.\w+)(/register)?$') { $p = $Matches[1]; if ($Matches[2]) { [void]$script:Off.Remove($p) }; return & $say 200 @{ registrationState = $(if ($p -in $script:Off) { 'NotRegistered' } else { 'Registered' }) } }
    if ($at -match '/touchdown-(relay|live)-\w+/containerlogs$') { $app = $Matches[1]; if ($script:OnLog) { & $script:OnLog $app }; return [pscustomobject]@{ StatusCode = $(if ($script:Logs[$app]) { 200 } else { 404 }); Content = $script:Logs[$app] } }
    if ($at -like '*/hostruntime/admin/host/status') { return & $say 200 @{ state = 'Running' } }
    if ($at -like '*/analyzeCustomHostname') { return Get-FakeNameAnswer }
    if ($Method -eq 'PUT' -and $at -like '*/certificates/*') { $script:Az[$at] = @{ properties = @{ thumbprint = 'PRINT' } } }
    if ($at -like '*/deletedVaults') { return & $say 200 @{ value = @($script:Deleted) } }
    if ($at -match '^(.+)/providers/Microsoft\.Authorization/roleAssignments$') { $p = $Matches[1]; $below = $Path -notlike '*atScope()*'; return & $say 200 @{ value = @($script:Rights | Where-Object { $_.properties.scope -eq $p -or ($below -and $_.properties.scope -like "$p/*") }) + @(New-Right $me $rg '8e3af657-a8ff-443c-a75c-2fe8c4bcb635') } }
    if ($at -match '^(.+)/providers/Microsoft\.Authorization/roleAssignments/([0-9a-f-]{36})$') {
        $place = $Matches[1]; $name = $Matches[2]
        if ($Method -eq 'DELETE') { [void]$script:Rights.RemoveAll({ param($x) $x.name -eq $name }); return & $say 200 @{} }
        if ($Method -eq 'PUT') { $p = ($Payload | ConvertFrom-Json).properties; if (@($script:Rights | Where-Object { $_.properties.scope -eq $place -and $_.properties.principalId -eq $p.principalId -and "$($_.properties.roleDefinitionId)" -eq "$($p.roleDefinitionId)" }).Count) { return & $say 409 @{ error = @{ code = 'RoleAssignmentExists' } } }; $x = New-Right $p.principalId $place (("$($p.roleDefinitionId)" -split '/')[-1]); $x.name = $name; $x.id = $at; $x.properties.description = $p.description; $x.properties.principalType = $p.principalType; $x.properties.createdOn = [DateTime]::UtcNow.ToString('o'); $script:Rights.Add($x); return & $say 201 @{} }
    }
    if ($Method -eq 'PUT' -and $at -like '*/deployments/touchdown') {
        # The build: what is in the template and not there yet.
        foreach ($b in 'touchdown-config', 'touchdown-access', 'policy-records') { if ($b -notin $script:Boxes) { $script:Boxes.Add($b) } }
        $script:Az["$rg/providers/Microsoft.Web/sites/touchdown-relay-$sfx"] ??= @{ identity = @{ principalId = $relayId } }; $script:Az["$rg/providers/Microsoft.Web/sites/touchdown-live-$sfx"] ??= @{ identity = @{ principalId = $liveId } }
        foreach ($r in $wanted | Where-Object { $_[1] -ne $signal }) { if (-not @($script:Rights | Where-Object { $_.properties.scope -eq $r[1] -and $_.properties.principalId -eq $people[$r[0]] -and $_.properties.roleDefinitionId -like "*/$($r[2])" }).Count) { $script:Rights.Add((New-Right $people[$r[0]] $r[1] $r[2])) } }
    }
    if ($Method -eq 'PUT' -and $at -match '/touchdown-(relay|live)-\w+/config/appsettings$' -and -not $script:OnLog) { Add-Copy $Matches[1] "new-$($script:Uploads.Count)" }          # a changed setting starts one more copy
    if ($Method -eq 'PUT') { if ($at -like '*/vaults/*') { $script:Deleted = @(); $script:Az[$at] = @{ properties = @{ provisioningState = 'Succeeded' } } }; return & $say 201 @{} }
    if ($at -like '*/deployments/touchdown') { return & $say 200 @{ properties = @{ provisioningState = 'Succeeded'; outputs = @{ relayName = @{ value = "touchdown-relay-$sfx" }; liveName = @{ value = "touchdown-live-$sfx" }; recordsName = @{ value = "touchdownrec$sfx" }; vaultName = @{ value = "touchdown-$sfx" }; relayPrincipalId = @{ value = $relayId }; livePrincipalId = @{ value = $liveId }; oldRights = @{ value = $oldNames } } } } }
    if ($at -like '*/validate') { return & $say 200 @{ properties = @{ provisioningState = 'Succeeded' } } }
    if ($at -like '*/functions') { $f = if ($at -like '*relay*') { 'Relay' } else { 'LiveView' }; return & $say 200 @{ value = @(Get-ChildItem "$root\$f" -Directory | ForEach-Object { @{ name = "x/$($_.Name)" } }) } }
    if ($at -like '*/syncfunctiontriggers') { return & $say 200 @{} }
    if ($script:Az.ContainsKey($at)) { return & $say 200 $script:Az[$at] }
    & $say 404 @{ error = @{ code = 'ResourceNotFound' } }
}
function Start-Sleep { }
function Get-FakeRaw { param($Server, $Path) $v = if ($script:Raw.ContainsKey($Path)) { $script:Raw[$Path] } elseif (@($script:Calls -like 'PUT */authsettingsV2').Count -or $Path -notin '/tv', '/tv-data') { 302 } else { @{ '/tv' = 200; '/tv-data' = 401 }[$Path] }; [pscustomobject]@{ Code = [Math]::Abs($v); Own = $v -lt 0 } }          # /tv is open until the script closes it. Below zero: our own code gave that answer
function Get-AzContext { $script:Context }
function Connect-AzAccount { param($Tenant, $Subscription) $script:SignIns += , "$Tenant"; if ($script:Next) { $script:Context = $script:Next } }
function New-Context { param($Tenant = $company) [pscustomobject]@{ Account = [pscustomobject]@{ Id = 'sam@contoso.com' }; Tenant = [pscustomobject]@{ Id = $Tenant }; Subscription = [pscustomobject]@{ Id = $subId } } }
function Reset-SignIn { $script:Context = New-Context; $script:Next = $null; $script:SignIns = @(); $script:App = $null; $script:GraphBodies = @{}; $script:Graph = [Collections.Generic.List[string]]::new(); $script:Answers = [Collections.Generic.Queue[string]]::new(); $script:Questions = [Collections.Generic.List[string]]::new() }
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
    $go = { param([switch]$Live) $t = Get-Template; $r = Set-TdRoleAssignment -Template $t -Group $rg -Suffix $sfx -LiveUpdates:$Live; [pscustomobject]@{ R = $r; T = $t; Left = @($t.resources | Where-Object type -eq 'Microsoft.Authorization/roleAssignments') } }
    It 'changes nothing about the names on a first run, and writes out the lists' {
        Set-Azure -Empty; $x = & $go -Live; Assert-Equal "$($x.R.There) $($x.R.Added) $($x.R.Old)" '0 18 0'
        foreach ($l in $x.Left) { Assert-True ($l.name -like '`[guid(resourceGroup().id, *') $l.name; Assert-True (-not $l.copy); Assert-True (($l | ConvertTo-Json -Depth 20) -notmatch 'copyIndex') $l.name }
        Assert-True ("[guid(resourceGroup().id, variables('relay'), variables('roleBlobOwner'))]" -in $x.Left.name); Assert-True ("[guid(resourceGroup().id, 'signalr-send', 'assignment')]" -in $x.Left.name); Assert-Equal @($x.Left | Where-Object { $_.properties.principalType -ne 'ServicePrincipal' }).Count 0 'nothing for a person'
        $rest = @((Get-Template).resources | Where-Object type -ne 'Microsoft.Authorization/roleAssignments'); Assert-Equal @($x.T.resources).Count ($rest.Count + 18) 'everything else stays'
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
        Set-Azure; $script:Az.Remove("$rg/providers/Microsoft.Web/sites/touchdown-relay-$sfx"); $x = & $go; Assert-Equal "$($x.R.There) $($x.R.Added) $($x.R.Old) $($x.R.OldRelay)" '7 9 9 True'
        foreach ($l in $x.Left) { $id = [guid]::Empty; Assert-True ([guid]::TryParse($l.name, [ref]$id)) $l.name; Assert-True ($l.properties.principalId -match "variables\('relay'\)") }; Assert-Equal @($x.Left.name | Select-Object -Unique).Count 9
        Set-Azure; $script:Az["$rg/providers/Microsoft.Web/sites/touchdown-live-$sfx"].identity.principalId = $goneId; $x = & $go; Assert-Equal "$($x.R.There) $($x.R.Added) $($x.R.Old) $($x.R.OldRelay)" '9 7 7 False'
    }
    It 'stops when it may not look' { Set-Azure; $script:Codes['GET */roleAssignments'] = 403; Assert-Throws { & $go } '*403*' }
}
Describe 'The region' {
    $in = { param($r, $n = 'touchdown-logs') [pscustomobject]@{ Name = $n; Region = $r } }
    It 'stays where it is, and is only a choice the first time' {
        Assert-Equal (Select-TdRegion @() '') 'southcentralus'; Assert-Equal (Select-TdRegion @() 'West Europe') 'westeurope'
        Set-Azure; $p = @(Get-TdPlace -Group $rg -Suffix $sfx); Assert-Equal $p.Count 9 'not what belongs to somebody else'; Assert-Equal (Select-TdRegion $p '') 'westeurope'; Assert-Equal (Select-TdRegion $p 'West Europe') 'westeurope'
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
        $t = Get-Template; $s = @($t.resources | Where-Object type -eq 'Microsoft.Storage/storageAccounts'); Assert-Equal $s.Count 3
        foreach ($x in $s) { Assert-Equal "$($x.properties.minimumTlsVersion) $($x.properties.supportsHttpsTrafficOnly) $($x.properties.allowBlobPublicAccess) $($x.properties.allowSharedKeyAccess)" 'TLS1_2 True False False' }
        Assert-True ($s[0].sku.name -match 'storageSettings' -and $s[0].name -match "'storage'" -and $s[1].sku.name -match 'liveStorageSettings' -and $s[1].name -match "'liveStorage'" -and $s[2].sku.name -match 'recordsSettings' -and $s[2].name -match "'records'")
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
Describe 'Which sign-in app is ours' {
    $make = { param($Id, [string[]]$More = @()) $a = New-TdSignInBody -App $null -Address (@(Get-TdSignInAddress "touchdown-live-$sfx.azurewebsites.net") + $More) | ConvertTo-Json -Depth 5 | ConvertFrom-Json; $a | Add-Member id "o-$Id"; $a | Add-Member appId $Id; $a }
    $know = { param($Id) $script:Az["$rg/providers/Microsoft.Web/sites/touchdown-live-$sfx/config/authsettingsV2/list"] = @{ properties = @{ identityProviders = @{ azureActiveDirectory = @{ registration = @{ clientId = $Id } } } } } }; $find = { param($More = @{}) Find-TdSignInApp -Group $rg -Suffix $sfx -UserId $me @More }
    It 'goes by the client ID once it is known' { Set-Azure; Reset-SignIn; $script:App = @((& $make 'a'), (& $make 'b')); & $know 'b'; Assert-Equal (& $find).appId 'b'; Assert-Equal @($script:Graph -like '*displayName*').Count 0 }
    It 'stops when two have the name, and goes on with the ID' { Set-Azure; Reset-SignIn; $script:App = @((& $make 'a'), (& $make 'b')); Assert-Throws { & $find } '*2 apps called*a and b*-SignInAppId*Nothing was changed*'; Assert-Equal (& $find @{ Id = 'a' }).appId 'a'; Assert-Throws { & $find @{ Id = 'zz' } } '*no sign-in app with the client ID zz*' }
    It 'stops at a reply address nobody knows, and takes it with the ID' { Set-Azure; Reset-SignIn; $script:App = & $make 'a' 'https://old.example/.auth/login/aad/callback'; & $know 'a'; Assert-Throws { & $find } '*belong to no Touchdown you can see: https://old.example*'; Assert-Equal (& $find @{ Id = 'a' } 3>$null).appId 'a'; $script:App = & $make 'a' (Get-TdSignInAddress 'touchdown.contoso.example'); Assert-Equal (& $find @{ Own = 'touchdown.contoso.example' }).appId 'a' }
    It 'stops at a secret in an app it only knows by name, and says who else owns it' { Set-Azure; Reset-SignIn; $script:App = & $make 'a'; $script:Owners = @(@{ id = $other }); Assert-True ("$(& $find 3>&1)" -match 'Somebody else also owns'); $script:App | Add-Member passwordCredentials @(@{ keyId = 'k' }); Assert-Throws { & $find } '*has a secret or a certificate*'; & $know 'a'; Assert-Equal (& $find).appId 'a' }
    It 'finds nothing when there is none' { Set-Azure -Empty; Reset-SignIn; Assert-Equal (& $find) $null }
}
Describe 'An answer from Azure that is not JSON' {
    $page = '<html><body><h1>502 Bad Gateway</h1></body></html>'; function Invoke-AzRestMethod { param($Method, $Path, $Payload) [pscustomobject]@{ StatusCode = $script:Plain[0]; Content = $script:Plain[1] } }
    It 'is kept as text when it is an error that is allowed' {
        $script:Plain = 502, $page; $r = Invoke-Arm POST '/x/syncfunctiontriggers?api-version=1' -Allow 502; Assert-Equal $r.Code 502; Assert-Equal $r.Data $page; Assert-Equal @($r.Data.value).Where({ $_ }).Count 0
        $script:Plain = 404, $page; Assert-Equal $null (Get-TdArmThing '/x?api-version=1'); $script:Plain = 502, $page; Assert-Throws { Invoke-Arm GET '/x' } '*HTTP 502*Bad Gateway*'
    }
    It 'stops with the address and the code when Azure said yes' {
        $script:Plain = 200, $page; $why = try { Invoke-Arm GET '/subscriptions/1/functions?api-version=1' } catch { $_.Exception.Message }; Assert-Equal $why 'Azure answered in a form this script cannot read (HTTP 200, GET /subscriptions/1/functions).'
    }
    It 'may be empty' { foreach ($x in $null, '', " `r`n") { $script:Plain = 204, $x; $r = Invoke-Arm DELETE '/x'; Assert-Equal $r.Code 204; Assert-Equal $r.Data $null }; $script:Plain = 200, '{ "a": 1 }'; Assert-Equal (Invoke-Arm GET '/x').Data.a 1 }
}
Describe 'An own name for the live view' {
    It 'only takes a name that can work' {
        Assert-Equal (Resolve-TdOwnName ' Touchdown.Contoso.Example. ') 'touchdown.contoso.example'; foreach ($bad in '', 'touchdown', 'contoso.example', 'https://touchdown.contoso.example', 'touchdown.contoso.example/live', '*.contoso.example', 'a b.contoso.example', 'x.azurewebsites.net', "$('a' * 60).contoso.example") { Assert-Throws { Resolve-TdOwnName $bad } '*Nothing was changed*' }
    }
    It 'asks DNS for a TXT record itself, so it also works in Cloud Shell' {
        # A real question to a pretend DNS server on this computer. Its answer: an alias first, then the record in two parts, with names as pointers.
        $udp = [Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([Net.IPAddress]::Loopback, 0)); $at = $udp.Client.LocalEndPoint; $quiet = [Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([Net.IPAddress]::Loopback, 0)); $ps = [powershell]::Create()
        try {
            [void]$ps.AddScript({ param($u) $u.Client.ReceiveTimeout = 15000; foreach ($code in 0, 3) { $from = $null; $q = $u.Receive([ref]$from); $q
                $a = [Collections.Generic.List[byte]]::new([byte[]]$q); $a[2] = 0x81; $a[3] = 0x80 + $code; $a[7] = 2
                $a.AddRange([byte[]](0xC0, 12, 0, 5, 0, 1, 0, 0, 0, 60, 0, 2, 0xC0, 12)); $a.AddRange([byte[]](0xC0, 12, 0, 16, 0, 1, 0, 0, 0, 60, 0, 8, 3, 65, 66, 67, 3, 49, 50, 51)); [void]$u.Send($a.ToArray(), $a.Count, $from) } }).AddArgument($udp)
            $job = $ps.BeginInvoke(); Assert-Equal @(Find-TdTxtRecord 'asuid.touchdown.contoso.example' -Server $quiet.Client.LocalEndPoint, $at -Milliseconds 1500) 'ABC123' 'the first server says nothing, the second one does'
            Assert-Equal @(Find-TdTxtRecord 'asuid.touchdown.contoso.example' -Server $at -Milliseconds 5000).Count 0 'the server says there is no such name'
            $q = [byte[]]@($ps.EndInvoke($job)); $want = [byte[]]@(1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 5) + [Text.Encoding]::ASCII.GetBytes('asuid') + 9 + [Text.Encoding]::ASCII.GetBytes('touchdown') + 7 + [Text.Encoding]::ASCII.GetBytes('contoso') + 7 + [Text.Encoding]::ASCII.GetBytes('example') + [byte[]]@(0, 0, 16, 0, 1)
            Assert-Equal ($q[2..($want.Count + 1)] -join ',') ($want -join ',')
        } finally { $ps.Dispose(); $udp.Dispose(); $quiet.Dispose() }
        foreach ($bad in @(1, 2, 3), (@(0, 7, 0x81, 0x80, 0, 1, 0, 9) + @(255) * 20), (@(0, 8, 0x81, 0x80) + @(0) * 20)) { Assert-Equal @(Read-TdTxtAnswer ([byte[]]$bad) 7).Count 0 }
    }
    It 'does not take over a name that is in use' { $s = [pscustomobject]@{ Name = 'touchdown.contoso.example'; Taken = $true }; Assert-Throws { Assert-TdOwnName $s } '*Another web app*Nothing was changed*' }
}
Describe 'The whole deploy script, with a pretend Azure' {
    $script:pemFile = Join-Path ([IO.Path]::GetTempPath()) "td-$([guid]::NewGuid()).pem"; [IO.File]::WriteAllText($script:pemFile, (New-Cert 'Intune new').ExportCertificatePem())
    $script:Permits = @{ read = 'DeviceManagementManagedDevices.Read.All'; tags = 'DeviceManagementServiceConfig.Read.All'; write = 'DeviceManagementServiceConfig.ReadWrite.All'; apps = 'DeviceManagementApps.Read.All'; allapps = 'DeviceManagementApps.ReadWrite.All' }; $script:LiveGiven = @(); $script:Given = 'read', 'tags'; $script:NotAllowed = ''; $script:Allowed = @()
    $script:Kept = Join-Path ([IO.Path]::GetTempPath()) "td-kept-$([guid]::NewGuid())"
    $deploy = [scriptblock]::Create((Get-Script 'Deploy-TouchdownRelay.ps1').ToString().Replace('"$here\..\Output\Deployed"', "'$script:Kept'").Replace('Touchdown.Health.ps1"', 'Touchdown.Health.ps1"; ${function:Get-TdRawAnswer} = ${function:Get-FakeRaw}').Replace('Touchdown.Domain.ps1"', 'Touchdown.Domain.ps1"; ${function:Find-TdTxtRecord} = ${function:Find-FakeTxt}'))
    $run = { param([hashtable]$More = @{}) $a = @{ TenantId = $company; SubscriptionId = $subId; IntuneCaPath = $script:pemFile } + $More; $script:Said = (& { try { & $deploy @a } catch { "THROWN $($_.Exception.Message)" } } *>&1 | ForEach-Object { if ($_ -is [Management.Automation.WarningRecord]) { "WARNING: $_" } else { $_ } } | Out-String -Width 4000); $script:Said }
    $sent = { $script:Bodies["PUT $rg/providers/Microsoft.Resources/deployments/touchdown"].properties }
    $wrote = { @($script:Calls | Where-Object { $_ -match '^(PUT|PATCH|DELETE) |/register$' }).Count + @($script:Graph | Where-Object { $_ -notlike 'GET *' }).Count }
    It 'builds everything the first time' {
        Set-Azure -Empty; Reset-SignIn; $t = & $run; Assert-True ($t -match 'RelayUrl' -and $t -match 'WARNING: Only you can open' -and $t -notmatch 'THROWN|WARNING: (?!Only you can open)') $t; $d = & $sent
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
            $t = & $try @(); Assert-Equal ($script:Allowed -join ',') 'read,tags'; Assert-True ($t -notmatch 'cannot read group tags') $t; [void](& $try @('read')); Assert-Equal ($script:Allowed -join ',') 'tags'; [void](& $try @('read', 'tags')); Assert-Equal $script:Allowed.Count 0
            $t = & $try @('read') 'tags'; Assert-True ($t -match 'The relay cannot read group tags yet.*Forbidden' -and $t -match 'RelayUrl' -and $t -notmatch 'THROWN') $t
            $t = & $try @() 'read'; Assert-True ($t -match 'THROWN.*Privileged Role Administrator.*Forbidden') $t
        } finally { $script:Given = 'read', 'tags'; $script:NotAllowed = '' }
    }
    It 'looks up places unless it is turned off, and then it stays off' {
        $at = "$rg/providers/Microsoft.Web/sites/touchdown-relay-$sfx/config/appsettings/list"; $plan = Get-Template; Assert-Equal $plan.parameters.imagedAt.defaultValue $true
        foreach ($c in @('', @{}, $true), @('on', @{}, $true), @('off', @{}, $false), @('', @{ ImagedAt = $false }, $false), @('off', @{ ImagedAt = $true }, $true)) {
            Set-Azure; Reset-SignIn; $script:Az[$at] = @{ properties = @{ TOUCHDOWN_LOCATION = $c[0] } }; $t = & $run $c[1]; $p = (& $sent).parameters.imagedAt
            Assert-Equal ($null -eq $p) $c[2] "$($c[0]) $($c[1].Values)"; if (-not $c[2]) { Assert-Equal $p.value $false }; Assert-True ($t -match "Approximate location of each setup: $(if ($c[2]) { 'on' } else { 'off' })\.") $t
        }
    }
    It 'changes nothing when it stops' {
        Set-Azure; Reset-SignIn; $t = & $run @{ Location = 'eastus' }; Assert-True ($t -match 'THROWN.*westeurope already') $t; Assert-Equal (& $wrote) 0
        Set-Azure; Reset-SignIn; $script:AzMe = $null; $t = & $run; Assert-True ($t -match 'THROWN.*needs a person, not an app') $t; Assert-Equal (& $wrote) 0; Assert-Equal $script:Calls.Count 0 'before it reads anything'
    }
    It 'asks about a deleted vault, uses its region, and brings it back before the build' {
        $script:Deleted = @(); $del = @{ name = "touchdown-$sfx"; properties = @{ location = 'West Europe'; deletionDate = '2026-12-01T10:00:00Z'; scheduledPurgeDate = '2026-12-31T10:00:00Z' } }
        Set-Azure -Empty; Reset-SignIn; $script:Deleted = @($del); $script:Answers.Enqueue('n'); $t = & $run; Assert-True ($t -match 'THROWN.*still deleted') $t; Assert-Equal (& $wrote) 0
        Reset-SignIn; $script:Calls.Clear(); $script:Answers.Enqueue('y'); $t = & $run; Assert-True ($t -match 'is back' -and $t -match 'RelayUrl') $t; Assert-Equal (& $sent).parameters.location.value 'westeurope'
        $puts = @($script:Calls -like 'PUT /*' -notlike '*/roleAssignments/*'); Assert-Equal ($puts -join ',') "PUT $rg,PUT $vaultAt,PUT $rg/providers/Microsoft.Resources/deployments/touchdown"
    }
    It 'only looks with -CheckOnly' { Set-Azure; Reset-SignIn; $script:Az["$rg/resources"].value = @(); $script:Deleted = @(@{ name = "touchdown-$sfx"; properties = @{ location = 'westeurope' } }); $t = & $run @{ CheckOnly = $true }; Assert-True ($t -match 'A real run asks' -and $t -match 'Azure says: Succeeded') $t; Assert-Equal (& $wrote) 0 }
    It 'tells about the email when the relay was made again' { Set-Azure; Reset-SignIn; $script:Az["$rg/providers/Microsoft.Web/sites/touchdown-relay-$sfx"].identity.principalId = $goneId; $t = & $run; Assert-True ($t -match 'Old role assignments belong to another app \(9\).*Identity not found.*Add-TouchdownAlerts.ps1 again') $t }
    It 'names both Entra roles, and does not say the resource group is always enough' { $h = ((Get-Content "$root\Azure\Deploy-TouchdownRelay.ps1" -Raw) -split '#>')[0]; foreach ($w in 'Privileged Role Administrator', 'Cloud Application Administrator', 'Global Administrator', 'Owner on the subscription') { Assert-True ($h -match $w) $w } }
    $roles = @{ global = 'Global Administrator', '62e90394-69f5-4237-9190-012177145e10'; roles = 'Privileged Role Administrator', 'e8611ab8-c189-46e8-94e1-60213ab1f814'; apps = 'Cloud Application Administrator', '158c047a-c907-4556-b7ef-446551a6b5f7'; other = 'Intune Administrator', '3a2c62db-5318-420d-8d74-23affee5d9d5' }
    $today = {
        # A setup from before 1.2: one storage account, both lists next to the checklist, and the rights of then. The person really needs a right for each container.
        Set-Azure; Reset-SignIn; $script:Guard = $true; $script:Files.Clear(); [void]$script:Boxes.Remove('touchdown-access'); $script:Rights.Clear(); foreach ($r in $before) { $script:Rights.Add((New-Right $people[$r[0]] $r[1] $r[2] $null $(if ($r[0] -eq 'deployer') { $oldNames[[int]($r[1] -eq $vaultAt)] }))) }
        $script:Az["$rg/resources"].value = @($script:Az["$rg/resources"].value | Where-Object { $_.name -ne "touchdownlive$sfx" })
        $script:Az["$rg/providers/Microsoft.Web/sites/touchdown-relay-$sfx/config/appsettings/list"] = @{ properties = @{ TOUCHDOWN_TIMEZONE = 'Europe/Paris' } }
        $script:Az[$mainStore] = @{ sku = @{ name = 'Standard_LRS' }; properties = @{ publicNetworkAccess = 'Enabled'; networkAcls = @{ bypass = 'AzureServices'; defaultAction = 'Deny'; ipRules = @(@{ value = '203.0.113.5'; action = 'Allow' }); virtualNetworkRules = @() } } }
        Set-File 'touchdown-config/access.json' '{"people":[{"name":"kim","role":"admin"}]}' @{ who = 'kim' }; Set-File 'touchdown-config/alerts.json' '{"places":[1]}'; Set-File 'touchdown-config/touchdown.json' '{}'
    }
    $mine = { @($script:Rights | Where-Object { $_.properties.principalId -eq $me } | ForEach-Object { "$(($_.properties.scope -split '/')[-1]) $(($_.properties.roleDefinitionId -split '/')[-1])" }) -join ',' }
    It 'moves a setup from before 1.2 over without losing anything' {
        . $today; $t = & $run; Assert-True ($t -match 'RelayUrl' -and $t -notmatch 'THROWN|WARNING') $t; $d = & $sent
        Assert-Equal $script:Files['touchdown-access/access.json'].Text '{"people":[{"name":"kim","role":"admin"}]}'; Assert-Equal $script:Files['touchdown-access/alerts.json'].Text '{"places":[1]}'; Assert-Equal $script:Files['touchdown-access/access.json'].Meta.who 'kim'
        Assert-Equal $script:Files['touchdown-config/access.json'].Text '{"people":[]}' 'the old list is empty'; Assert-Equal $script:Files['touchdown-config/alerts.json'].Text '{"places":[]}'
        foreach ($f in 'access.json', 'alerts.json') { Assert-Equal $script:Files["touchdown-access/$f"].Meta.copiedfrom $null 'the mark is gone'; Assert-True ([bool]$script:Files["touchdown-access/moved/$f"]) }
        $kept = @($script:Files.Keys -match '^touchdown-config/history/access-\d{8}-\d{6}-[0-9a-f]{8}\.json$'); Assert-Equal $kept.Count 1; Assert-Equal $script:Files[$kept[0]].Text $script:Files['touchdown-access/access.json'].Text; Assert-Equal $script:Files[$kept[0]].Meta.who 'kim'; Assert-Equal $script:Files.Count 9 'and nothing else is made'; Assert-True ($t -match 'There is a list already' -and $t -notmatch 'You are the first admin') $t
        Assert-Equal "$($d.parameters.liveStorageSettings.value.networkAcls.defaultAction) $($d.parameters.liveStorageSettings.value.networkAcls.ipRules[0].value)" 'Deny 203.0.113.5' 'the new account starts with the same network limits'
        Assert-Equal @($d.template.resources | Where-Object type -eq 'Microsoft.Authorization/roleAssignments').Count 4 'only the new ones'
        Assert-Equal (& $mine) '' 'nothing stays for the person'
        Assert-Equal @($script:Rights | Where-Object { $_.properties.principalId -eq $liveId -and $_.properties.scope -eq $mainStore }).Count 0; Assert-Equal @($script:Rights | Where-Object { $_.properties.principalId -eq $relayId -and $_.properties.scope -eq $mainStore }).Count 3 'the relay keeps its own'
        Assert-Equal $script:Rights.Count 16; Assert-True ($t -match 'Both answer') $t
        $was = $script:Files['touchdown-access/access.json'].ETag; $t = & $run; Assert-True ($t -match 'There is nothing to take away' -and $t -notmatch 'THROWN|WARNING') $t; Assert-Equal $script:Files['touchdown-access/access.json'].ETag $was 'a second time changes nothing'; Assert-Equal $script:Rights.Count 16
    }
    It 'leaves every right that somebody gave on purpose' {
        # The same roles in the same places, for the same person, but not made by the template. And the one to look at policy records.
        . $today; foreach ($x in @($script:Rights | Where-Object { $_.name -in $oldNames })) { $n = [string][guid]::NewGuid(); $x.id = $x.id.Replace($x.name, $n); $x.name = $n }; $script:Rights.Add((New-Right $me $records '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1')); $script:Rights.Add((New-Right $other $records '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1'))
        $was = & $mine; $t = & $run; Assert-True ($t -match 'RelayUrl' -and $t -notmatch 'THROWN|standing access to the alert links and') $t; Assert-Equal (& $mine) $was; Assert-Equal @($script:Rights | Where-Object { $_.properties.principalId -eq $other }).Count 1
        $j = Get-Content "$root\Azure\azuredeploy.json" -Raw; foreach ($k in 'deployer-config', 'deployer-secrets') { Assert-True ($j.Contains("[guid(resourceGroup().id, '$k', parameters('deployerObjectId'))]")) 'the names of before 1.2, exactly' }
    }
    It 'takes along what somebody changes on the old page while it runs, also after a run that stopped halfway' {
        . $today; $script:OnUpload = { param($u) if ($u -like '*relay*') { Set-File 'touchdown-config/access.json' '{"people":["new"]}' } }; [void](& $run); Assert-Equal $script:Files['touchdown-access/access.json'].Text '{"people":["new"]}'
        . $today; $script:OnUpload = { throw 'cut off' }; $t = & $run; Assert-True ($t -match 'THROWN cut off') $t; Assert-Equal (& $mine) "touchdown-$sfx b86a8fe4-44ce-4948-aee5-eccb2c155cd7,touchdown-config ba92f5b4-2d11-453d-a403-e96b0029c9fe" 'the temporary right is gone, the old rights are not'
        Assert-Equal @($script:Rights | Where-Object { $_.properties.principalId -eq $liveId -and $_.properties.scope -eq $mainStore }).Count 2 'nothing is taken away before the new code is there'
        Set-File 'touchdown-config/access.json' '{"people":["later"]}'; $script:OnUpload = $null; [void](& $run); Assert-Equal $script:Files['touchdown-access/access.json'].Text '{"people":["later"]}'
        Set-File 'touchdown-access/access.json' '{"people":["page"]}'; Set-File 'touchdown-config/access.json' '{"people":["old page"]}'; [void](& $run); Assert-Equal $script:Files['touchdown-access/access.json'].Text '{"people":["page"]}' 'never over a list that somebody changed in the new place'
    }
    It 'never takes a list from the old place again when the move is complete' {
        . $today; [void](& $run); $was = $script:Files['touchdown-access/access.json'].Text; Set-File 'touchdown-config/access.json' '{"people":[{"name":"intruder","role":"admin"}]}'; [void](& $run); Assert-Equal $script:Files['touchdown-access/access.json'].Text $was; Assert-Equal $script:Files['touchdown-config/access.json'].Text '{"people":[]}'
        # An older version of the new list that somebody brought back, with the mark still on it.
        Set-File 'touchdown-access/access.json' $was @{ copiedfrom = '0xOLD' }; Set-File 'touchdown-config/access.json' '{"people":["intruder"]}'; [void](& $run); Assert-Equal $script:Files['touchdown-access/access.json'].Text $was; Assert-Equal $script:Files['touchdown-access/access.json'].Meta.copiedfrom $null
        # The new list is deleted.
        $script:Files.Remove('touchdown-access/access.json'); Set-File 'touchdown-config/access.json' '{"people":["intruder"]}'; $script:Guard = $false; $tok = ConvertTo-SecureString 'x' -AsPlainText -Force
        Assert-Equal (Invoke-TdConfigFile "touchdownrec$sfx" $tok 'access.json').StatusCode 404; Assert-Equal (Copy-TdOldFile "touchdownrec$sfx" $tok 'access.json') $false; Assert-Equal $script:Files.ContainsKey('touchdown-access/access.json') $false
    }
    It 'does the same for a first installation, where nothing was ever moved' { Set-Azure; Reset-SignIn; [void](& $run); foreach ($f in 'access.json', 'alerts.json') { Assert-True ([bool]$script:Files["touchdown-access/moved/$f"]) $f; Assert-Equal $script:Files.ContainsKey("touchdown-config/$f") $false } }
    It 'can stop at every step of the move and run again, and loses no change of the last moment' {
        $stops = 'touchdown-access/access.json', 'touchdown-config/history/access-*', 'touchdown-config/access.json', 'touchdown-access/moved/access.json'
        foreach ($s in $stops) {
            . $today; $script:Sent = $false; $script:OnUpload = { $script:Sent = $true }; $script:At = $s; $script:OnPut = { param($at) if ($script:Sent -and $at -like $script:At) { throw 'cut off' } }; $t = & $run; Assert-True ($t -match 'WARNING.*cut off') "$s $t"
            $script:OnPut = $null; [void](& $run); Assert-Equal $script:Files['touchdown-access/access.json'].Text '{"people":[{"name":"kim","role":"admin"}]}' $s; Assert-Equal $script:Files['touchdown-config/access.json'].Text '{"people":[]}' $s; Assert-True ([bool]$script:Files['touchdown-access/moved/access.json']) $s
        }
        # Somebody saves on the old page right before the old list is made empty, or on the new page right before the copy loses its mark.
        . $today; $script:OnPut = { param($at) if ($at -eq 'touchdown-config/access.json') { $script:OnPut = $null; Set-File $at '{"people":["last moment"]}' } }; [void](& $run); Assert-Equal $script:Files['touchdown-access/access.json'].Text '{"people":["last moment"]}'; Assert-Equal $script:Files['touchdown-config/access.json'].Text '{"people":[]}'
        $script:Files.Clear(); $script:Guard = $false; Set-File 'touchdown-config/access.json' '{"people":["not copied"]}'; $tok = ConvertTo-SecureString 'x' -AsPlainText -Force; Assert-Throws { Complete-TdOldFile "touchdownrec$sfx" $tok 'access.json' } '*not copied yet*'; Assert-Equal $script:Files.Count 1 'and nothing is emptied'
        . $today; $script:Sent = $false; $script:OnUpload = { $script:Sent = $true }; $script:OnPut = { param($at) if ($script:Sent -and $at -eq 'touchdown-access/access.json') { $script:OnPut = $null; Set-File $at '{"people":["new page"]}' } }; [void](& $run); Assert-Equal $script:Files['touchdown-access/access.json'].Text '{"people":["new page"]}'
    }
    It 'leaves the old list alone while Azure does not run the new code for sure' {
        . $today; $script:Codes = @{ 'GET *touchdown-live-*/functions' = 503 }; try { $t = & $run } finally { $script:Codes = @{} }; Assert-True ($t -match 'does not list all of the new pages') $t; Assert-Equal $script:Files['touchdown-config/access.json'].Text '{"people":[{"name":"kim","role":"admin"}]}'; Assert-Equal $script:Files.ContainsKey('touchdown-access/moved/access.json') $false
    }
    It 'gives both apps the three settings, and each app its own storage for the host' {
        $t = Get-Template; $c = @{}; foreach ($x in $t.variables.commonSettings) { $c[$x.name] = $x.value }
        Assert-Equal "$($c.TOUCHDOWN_TIMEZONE) $($c.TOUCHDOWN_VERSION) $($c.FUNCTIONS_REQUEST_BODY_SIZE_LIMIT)" "[parameters('timeZone')] [parameters('version')] 1048576"; Assert-Equal $c.ContainsKey('AzureWebJobsStorage__accountName') $false
        foreach ($a in @('relay', 'storage'), @('live', 'liveStorage')) { $v = ($t.resources | Where-Object { $_.type -eq 'Microsoft.Web/sites' -and $_.name -eq "[variables('$($a[0])')]" }).properties.siteConfig.appSettings; Assert-True ($v.Contains("variables('commonSettings')") -and $v.Contains("'AzureWebJobsStorage__accountName', 'value', variables('$($a[1])')")) $a[0] }
        Set-Azure; Reset-SignIn; [void](& $run); Assert-Equal (& $sent).parameters.version.value (Get-Content "$root\VERSION" -TotalCount 1).Trim(); Assert-True ((Get-TdVersion $root) -match '\A\d+\.\d+\.\d+\z')
    }
    It 'gives a slow start of both apps more time than the 230 seconds of Azure, and less than the deploy script waits' {
        $c = @{}; foreach ($x in (Get-Template).variables.commonSettings) { $c[$x.name] = $x.value }; $n = [int]$c.WEBSITES_CONTAINER_START_TIME_LIMIT
        Assert-True ($n -ge 400 -and $n -lt 720 -and $n -le 1800) "$n seconds: the longest good start took 189, the script waits 12 minutes, and Azure takes 1800 at most"
    }
    It 'loads the extension bundle only in the app that has queues' {
        # HTTP and timers are part of the Functions host itself. Anything else needs the bundle.
        foreach ($a in 'Relay', 'LiveView') {
            $kinds = @(Get-ChildItem "$root\$a" -Recurse -Filter function.json | ForEach-Object { (Get-Content $_.FullName -Raw | ConvertFrom-Json).bindings.type } | Where-Object { $_ -notin 'http', 'httpTrigger', 'timerTrigger' })
            Assert-Equal ([bool](Get-Content "$root\$a\host.json" -Raw | ConvertFrom-Json).extensionBundle) ($kinds.Count -gt 0) $a
        }
    }
    It 'keeps older versions of the records account, and never a shorter time than somebody chose' {
        $t = Get-Template; $d = $t.parameters.recordsBlobSettings.defaultValue; Assert-Equal "$($d.isVersioningEnabled) $($d.deleteRetentionPolicy.enabled) $($d.deleteRetentionPolicy.days) $($d.containerDeleteRetentionPolicy.days)" 'True True 30 30'
        Assert-Equal @($t.resources | Where-Object type -eq 'Microsoft.Storage/storageAccounts/blobServices')[0].properties "[parameters('recordsBlobSettings')]"
        Set-Azure; $script:Az["$recStore/blobServices/default"] = @{ properties = @{ deleteRetentionPolicy = @{ enabled = $true; days = 90 }; containerDeleteRetentionPolicy = @{ enabled = $true; days = 7 }; changeFeed = @{ enabled = $true } } }
        $b = Get-TdBlobSetting $recStore; Assert-Equal "$($b.isVersioningEnabled) $($b.deleteRetentionPolicy.days) $($b.containerDeleteRetentionPolicy.days) $($b.changeFeed.enabled)" 'True 90 30 True'
    }
    It 'does not touch a rule that somebody locked, and never locks one' {
        $rule = "$records/immutabilityPolicies/default"; Set-Azure; Reset-SignIn; $script:Az[$rule] = @{ properties = @{ immutabilityPeriodSinceCreationInDays = 2555; state = 'Locked' } }
        $t = & $run; Assert-True ($t -match 'locked in Azure, so it stays' -and $t -match 'RelayUrl') $t; Assert-Equal @((& $sent).template.resources | Where-Object type -like '*immutabilityPolicies').Count 0
        foreach ($m in @{ RecordRetentionDays = 30; ShortenRecordRetention = $true }, @{ RecordRetentionDays = 3000 }) { Set-Azure; Reset-SignIn; $script:Az[$rule] = @{ properties = @{ immutabilityPeriodSinceCreationInDays = 2555; state = 'Locked' } }; $t = & $run $m; Assert-True ($t -match 'THROWN.*locked that rule.*Nothing was changed') $t; Assert-Equal (& $wrote) 0 }
        Set-Azure; Reset-SignIn; $script:Az[$rule] = @{ properties = @{ immutabilityPeriodSinceCreationInDays = 2555; state = 'Unlocked' } }; [void](& $run); Assert-Equal @((& $sent).template.resources | Where-Object type -like '*immutabilityPolicies').Count 1
        foreach ($f in Get-ChildItem "$root\Azure" -File) { Assert-True ((Get-Content $f.FullName -Raw) -notmatch 'immutabilityPolicies/default/lock') $f.Name }
    }
    It 'names app settings it does not know, never their value, and asks before they go' {
        $odd = { Set-Azure; Reset-SignIn; $script:Az["$rg/providers/Microsoft.Web/sites/touchdown-live-$sfx/config/appsettings/list"] = @{ properties = @{ MY_PROXY = 'secret-value'; TOUCHDOWN_VAULT = 'x' } } }
        . $odd; $script:Answers.Enqueue('n'); $t = & $run; Assert-True ($script:Questions[0] -match "MY_PROXY \(touchdown-live-$sfx\)" -and $script:Questions[0] -notmatch 'TOUCHDOWN_VAULT|secret-value') $script:Questions[0]; Assert-True ($t -match 'THROWN.*Nothing was changed' -and $t -notmatch 'secret-value') $t; Assert-Equal (& $wrote) 0
        . $odd; $script:Answers.Enqueue('y'); Assert-True ((& $run) -match 'RelayUrl'); . $odd; $t = & $run @{ RemoveUnknownSettings = $true }; Assert-True ($t -match 'WARNING.*MY_PROXY' -and $t -match 'RelayUrl') $t; Assert-Equal $script:Questions.Count 0
        $all = @((Get-Template).resources | Where-Object type -eq 'Microsoft.Web/sites' | ForEach-Object { [regex]::Matches($_.properties.siteConfig.appSettings, "'name', '(\w+)'") | ForEach-Object { $_.Groups[1].Value } }) + @((Get-Template).variables.commonSettings.name); Assert-Equal @(Get-TdUnknownSetting -TemplateText (Get-Content "$root\Azure\azuredeploy.json" -Raw) -Name @{ a = $all }).Count 0 'its own are known'
    }
    It 'gives back an object with -PassThru, and nothing else' {
        Set-Azure; Reset-SignIn; $r = @(& $deploy -TenantId $company -SubscriptionId $subId -IntuneCaPath $script:pemFile -PassThru 3>$null 6>$null); Assert-Equal $r.Count 1
        Assert-Equal (@($r[0].PSObject.Properties.Name) -join ',') 'RelayUrl,LiveView,Builder,KeyVault,Records,Version,First'; Assert-Equal "$($r[0].Records) $($r[0].Version) $($r[0].First)" "touchdownrec$sfx $(Get-TdVersion $root) False"
    }
    It 'keeps what it uploaded, and puts it back with -Package' {
        Remove-Item $script:Kept -Recurse -Force -ErrorAction SilentlyContinue; Set-Azure; Reset-SignIn; [void](& $run); $v = Get-TdVersion $root; $p = @(Get-ChildItem $script:Kept)[0].FullName; Assert-True ((Split-Path $p -Leaf) -match "\A$([regex]::Escape($v))_\d{4}-\d\d-\d\d_\d{6}\z") $p; Assert-Equal ((Get-ChildItem $p).Name -join ',') 'LiveView.zip,package.json,Relay.zip'
        $set = @{ TenantId = $company; SubscriptionId = $subId; Package = $p }; $say = { param($a) (& { try { & $deploy @a } catch { "THROWN $($_.Exception.Message)" } } *>&1 | ForEach-Object { if ($_ -is [Management.Automation.WarningRecord]) { "WARNING: $_" } else { $_ } } | Out-String -Width 4000) }
        $start = { Set-Azure; Reset-SignIn; foreach ($a in 'relay', 'live') { $script:Az["$rg/providers/Microsoft.Web/sites/touchdown-$a-$sfx/config/appsettings/list"] = @{ properties = @{ TOUCHDOWN_VERSION = '9.9.9'; OTHER = 'stays' } } } }
        . $start; $t = & $say $set; Assert-True ($t -match 'Running now: 9.9.9' -and $t -match 'RelayUrl' -and $t -notmatch 'THROWN|WARNING') $t; Assert-Equal @($script:Calls -like '*zipdeploy*').Count 2; Assert-Equal @($script:Calls -like 'PUT */deployments/*').Count 0
        foreach ($a in 'relay', 'live') { $b = $script:Bodies["PUT $rg/providers/Microsoft.Web/sites/touchdown-$a-$sfx/config/appsettings"].properties; Assert-Equal "$($b.TOUCHDOWN_VERSION) $($b.OTHER)" "$v stays" }; Assert-Equal @($script:Graph | Where-Object { $_ -notlike 'GET /me*' }).Count 0
        Assert-Equal ($script:Uploads -join ',') 'live,relay'; Assert-True ($t -match 'Both answer, with the new code') $t
        # The setting first: it starts a copy too, and after the upload that would be one more.
        $c = @($script:Calls -match 'PUT .*/config/appsettings$|zipdeploy'); Assert-Equal (@($c | ForEach-Object { if ($_ -like 'PUT*') { 'set' } else { 'code' } }) -join ',') 'set,code,set,code'
        . $start; $script:Web['/live'] = 404; $t = & $say $set; Assert-True ($t -match 'THROWN The live view did not start') $t; Assert-Equal ($script:Uploads -join ',') 'live'
        # A pair from before /live was a page: its relay goes first.
        $old = "$script:Kept\old"; Copy-Item $p $old -Recurse; $z = [IO.Compression.ZipFile]::Open("$old\LiveView.zip", 'Update'); @($z.Entries | Where-Object { $_.FullName -match '^Board[\\/]' }) | ForEach-Object { $_.Delete() }; $z.Dispose()
        $j = Get-Content "$old\package.json" -Raw | ConvertFrom-Json; $j.files.'LiveView.zip' = (Get-FileHash "$old\LiveView.zip").Hash; [IO.File]::WriteAllText("$old\package.json", ($j | ConvertTo-Json)); . $start; $o = $set.Clone(); $o.Package = $old; $t = & $say $o; Assert-Equal ($script:Uploads -join ',') 'relay,live' $t; Assert-True ($t -match "LiveView\s+: https://touchdown-live-$sfx\.azurewebsites\.net/board") $t
        # The relay keeps its newer code, which links to /live. Then the older pages must not go up.
        . $start; $script:OnLog = { param($a) $script:Logs[$a] = "2026-12-30T06:00:00.1Z Creating container.`n2026-12-30T06:02:00.1Z Site is running with deployment version: old`n2026-12-30T06:02:00.2Z Site started.`n" }; $t = & $say $o; Assert-Equal ($script:Uploads -join ',') 'relay'; Assert-True ($t -match 'THROWN The new copy of touchdown-relay-\w+ did not start.*live view did not get the code') $t
        . $start; $t = & $say ($set + @{ CheckOnly = $true }); Assert-True ($t -match 'package is good') $t; Assert-Equal (& $wrote) 0; $t = & $say ($set + @{ TimeZone = 'UTC' }); Assert-True ($t -match 'THROWN.*cannot be used with -TimeZone') $t
        [IO.File]::AppendAllText("$p\Relay.zip", 'x'); $t = & $say $set; Assert-True ($t -match 'THROWN Relay.zip.*was changed. Nothing was changed') $t; Assert-Equal @($script:Calls -like '*zipdeploy*').Count 0
        Assert-True (Test-Path $old) 'a folder it did not make stays'
    }
    It 'keeps the last three packages, and always the newest one of another version' {
        $u = Join-Path ([IO.Path]::GetTempPath()) "td-three-$([guid]::NewGuid())"; [void](New-Item -ItemType Directory $u); [IO.File]::WriteAllText("$u\a.zip", 'a')
        $put = { param($Name, $Version, $Utc) [void](New-Item -ItemType Directory "$u\$Name"); [IO.File]::WriteAllText("$u\$Name\package.json", (@{ version = $Version; savedUtc = $Utc } | ConvertTo-Json)) }; $save = { param($v) Save-TdPackage -Relay "$u\a.zip" -LiveView "$u\a.zip" -Version $v -Under $u }
        try {
            & $put '1.2.0' '1.2.0' '2026-12-30T10:00:00Z'; & $put '1.2.0-before' '1.2.0' '2026-12-29T10:00:00Z'; & $put 'my own' '1.0.0' '2026-01-01T10:00:00Z'; & $put '1.1.0' '1.1.0' '2026-01-01T10:00:00Z'; Remove-Item "$u\1.1.0\package.json"
            [void](& $save '2.0.0'); Assert-True ((Test-Path "$u\1.2.0") -and (Test-Path "$u\1.2.0-before")) 'three'; $more = @(1..4 | ForEach-Object { & $save '2.0.0' }); Assert-Equal (Read-TdPackage $more[-1]).Version '2.0.0'; Assert-Equal @(Get-ChildItem $u -Directory -Filter '2.0.0_*').Count 3; foreach ($x in $more[1..3]) { Assert-True (Test-Path $x) 'the three newest' }
            Assert-True (Test-Path "$u\1.2.0") 'the way back stays'; Assert-True (-not (Test-Path "$u\1.2.0-before")); foreach ($n in 'my own', '1.1.0') { Assert-True (Test-Path "$u\$n") $n }; Assert-Equal @(Get-ChildItem $u -Filter '*.new').Count 0
        } finally { Remove-Item $u -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'says that the third alarm is new, and what it costs, before it builds' {
        $g = "$rg/providers/Microsoft.Insights"; $mail = { Set-Azure; Reset-SignIn; $script:Az["$g/actionGroups/touchdown-trouble"] = @{ properties = @{ emailReceivers = @(@{ emailAddress = 'it@contoso.example' }) } } }
        . $mail; $t = & $run @{ CheckOnly = $true }; Assert-True ($t -match 'New: A third alarm.+0\.50 a month more') $t; . $mail; $script:Az["$g/scheduledQueryRules/touchdown-alerts-unsent"] = @{ properties = @{} }; Assert-True ((& $run @{ CheckOnly = $true }) -notmatch 'third alarm'); . $mail; Assert-True ((& $run @{ CheckOnly = $true; TroubleEmail = 'off' }) -notmatch 'third alarm'); Set-Azure; Reset-SignIn; Assert-True ((& $run @{ CheckOnly = $true }) -notmatch 'third alarm')
    }
    It 'stops at the start of a first run when a role is missing, and names it' {
        $go = { param($Has, [hashtable]$More = @{}) Set-Azure -Empty; Reset-SignIn; $script:MyRoles = @($Has | ForEach-Object { , $roles[$_] }); & $run $More }
        $t = & $go @('other'); Assert-True ($t -match 'THROWN Entra: you still need Privileged Role Administrator and Cloud Application Administrator.*Active now: Intune Administrator.*PIM.*Nothing was changed') $t; Assert-Equal (& $wrote) 0
        $t = & $go @('roles'); Assert-True ($t -match 'still need Cloud Application Administrator\.') $t; foreach ($ok in @('global'), @('roles', 'apps')) { $t = & $go $ok; Assert-True ($t -match 'RelayUrl') $t }
        Set-Azure -Empty; Reset-SignIn; $script:Az["$sub/providers/Microsoft.Authorization/permissions"] = @{ value = @(@{ actions = @('*'); notActions = @('Microsoft.Authorization/*/Write') }) }; $t = & $run; Assert-True ($t -match 'THROWN Azure: you need Owner on the subscription.*Contributor is not enough.*Nothing was changed') $t; Assert-Equal (& $wrote) 0
        Set-Azure -Empty; Reset-SignIn; $script:Az["$sub/providers/Microsoft.Authorization/permissions"] = @{ value = @(@{ actions = @('*/read'); notActions = @() }, @{ actions = @('*'); notActions = @() }) }; Assert-True ((& $run) -match 'RelayUrl')
    }
    It 'sends the pages first, and stops before the relay when they do not come up' {
        Set-Azure; Reset-SignIn; $t = & $run; Assert-Equal ($script:Uploads -join ',') 'live,relay' $t
        foreach ($bad in 404, 200, 503, 0) { Set-Azure; Reset-SignIn; $script:Web['/live'] = $bad; $t = & $run; Assert-Equal ($script:Uploads -join ',') 'live' "$bad"; Assert-True ($t -match 'THROWN The live view did not start with its new code.*relay did not get new code' -and $t -notmatch 'RelayUrl') $t }
        Set-Azure; Reset-SignIn; $script:Codes['GET */touchdown-live-*/functions'] = 503; $script:Codes['GET */touchdown-live-*/admin/functions'] = 503; $t = & $run; Assert-Equal ($script:Uploads -join ',') 'live'; Assert-True ($t -match 'still does not list all of the new pages: .*Board') $t
        Set-Azure; Reset-SignIn; $script:Web['/live'] = 404; $script:Raw['/tv'] = 404; $script:Az["$rg/providers/Microsoft.Web/sites/touchdown-live-$sfx/config/authsettingsV2/list"] = @{ properties = @{ globalValidation = @{ requireAuthentication = $true; excludedPaths = @('/tv') } } }; $t = & $run @{ WallTv = $true }; Assert-True ($t -match 'being switched off again' -and @($script:Calls -like 'PUT */authsettingsV2').Count) $t
    }
    It 'leaves the open pages for TVs off, and switches them off again when something else is open' {
        $auth = "$rg/providers/Microsoft.Web/sites/touchdown-live-$sfx/config/authsettingsV2/list"; $go = { param($Raw, $More = @{ WallTv = $true }) Set-Azure; Reset-SignIn; $script:Raw = $Raw; $script:Az[$auth] = @{ properties = @{ platform = @{ enabled = $true }; globalValidation = @{ requireAuthentication = $true; excludedPaths = @('/tv', '/tv-code', '/tv-data') } } }; & $run $More }
        $t = & $go @{} @{}; Assert-Equal ($null -eq (& $sent).parameters.wallTv) $true; Assert-True ($t -match 'with a code: off') $t; $t = & $go @{}; Assert-Equal (& $sent).parameters.wallTv.value $true; Assert-True ($t -match 'Only digital signage for TVs opens' -and $t -notmatch 'switched off') $t; Assert-Equal @($script:Calls -like 'PUT */authsettingsV2').Count 0
        foreach ($r in @{ '/tv/../live' = -401 }, @{ '/live' = 200 }, @{ '/tv' = 0 }, @{ '/tv-data' = 200 }) { $t = & $go $r; Assert-True ($t -match 'So digital signage on a TV is being switched off again') $t; $b = $script:Bodies["PUT $rg/providers/Microsoft.Web/sites/touchdown-live-$sfx/config/authsettingsV2"].properties; Assert-Equal @($b.globalValidation.excludedPaths).Count 0; Assert-Equal $b.globalValidation.requireAuthentication $true; Assert-True ($t -match 'RelayUrl') }
    }
    It 'says so when the relay does not answer, and does not say it is done' { Set-Azure; Reset-SignIn; $script:Web['/events'] = 503; $t = & $run; Assert-True ($t -match 'not everything answers yet' -and $t -match 'touchdown-relay-\w+ did not answer within 12 minutes' -and $t -notmatch 'Both answer') $t }
    It 'has a delete lock on the records only when asked' {
        $at = "$records/providers/Microsoft.Authorization/locks"; Set-Azure; Reset-SignIn; $t = & $run; Assert-Equal ($null -eq (& $sent).parameters.recordsLock) $true; Assert-Equal (Get-Template).parameters.recordsLock.defaultValue $false; [void](& $run @{ RecordsLock = $true }); Assert-Equal (& $sent).parameters.recordsLock.value $true
        $script:Az[$at] = @{ value = @(@{ id = "$at/touchdown-records"; name = 'touchdown-records'; properties = @{ level = 'CanNotDelete' } }, @{ id = "$rg/providers/Microsoft.Authorization/locks/other"; name = 'other' }) }; [void](& $run); Assert-Equal (& $sent).parameters.recordsLock.value $true 'stays'; $script:Calls.Clear(); [void](& $run @{ RecordsLock = $false }); Assert-Equal @($script:Calls -like "DELETE $at/touchdown-records").Count 1
    }
    It 'lets the live view look up apps only when asked, with one right, and takes only that one away again' {
        $at = "/servicePrincipals/$liveId/appRoleAssignments"; $did = { @($script:Graph | Where-Object { $_ -like "*$at*" -and $_ -notlike 'GET *' }) }; $go = { param($Given, $More = @{}) Set-Azure; Reset-SignIn; $script:LiveGiven = $Given; $script:Allowed = @(); & $run $More }
        try {
            $t = & $go @(); Assert-Equal (& $did).Count 0; Assert-True ($t -match 'Off\. -AppSearch turns it on' -and $t -notmatch 'THROWN') $t
            $t = & $go @() @{ AppSearch = $true }; Assert-Equal ((& $did) -join ',') "POST $at"; $b = $script:GraphBodies["POST $at"]; Assert-Equal "$($b.principalId) $($b.resourceId) $($b.appRoleId)" "$liveId graph apps"; Assert-Equal ($script:Allowed -join ',') 'apps'; Assert-True ($t -match 'On\. The live view got one right: DeviceManagementApps\.Read\.All') $t
            $t = & $go @('apps') @{ AppSearch = $true }; Assert-Equal (& $did).Count 0 'it is there already'; Assert-True ($t -match 'had the right already') $t
            $t = & $go @('apps'); Assert-Equal (& $did).Count 0 'left out: nothing changes'; Assert-True ($t -match 'On\. It stays on' -and $t -notmatch 'may do more') $t
            $t = & $go @('apps', 'write') @{ AppSearch = $false }; Assert-Equal ((& $did) -join ',') "DELETE $at/give-apps" 'what somebody else gave stays, with a warning'; Assert-True ($t -match 'WARNING: The live view may do more in Entra.+ServiceConfig\.ReadWrite' -and $t -match 'taken away') $t
            $t = & $go @() @{ AppSearch = $false }; Assert-Equal (& $did).Count 0; Assert-True ($t -match 'did not have the right') $t
            $t = & $go @('allapps'); Assert-True ($t -match 'WARNING: The live view may do more in Entra.+DeviceManagementApps\.ReadWrite\.All' -and $t -match 'Off\. -AppSearch') $t
            $script:NotAllowed = 'apps'; $t = & $go @() @{ AppSearch = $true }; Assert-True ($t -match 'WARNING: The live view may not look up apps in Intune yet.+Privileged Role Administrator' -and $t -match 'RelayUrl' -and $t -notmatch 'THROWN') $t; $script:NotAllowed = ''
            Set-Azure; Reset-SignIn; $script:LiveGiven = @('apps'); $script:GraphCodes["DELETE $at/*"] = 403; $t = & $run @{ AppSearch = $false }; Assert-True ($t -match 'WARNING: The right to look up apps in Intune is NOT taken away' -and $t -match 'RelayUrl') $t
        } finally { $script:LiveGiven = @(); $script:NotAllowed = '' }
    }
    It 'warns when the relay may do more in Entra' { Set-Azure; Reset-SignIn; try { $script:Given = 'read', 'tags', 'write'; $t = & $run; Assert-True ($t -match 'WARNING: The relay may do more in Entra.*DeviceManagementServiceConfig\.ReadWrite\.All') $t } finally { $script:Given = 'read', 'tags' } }
    $dnsId = 'ABCDEF0123'; $named = { param([switch]$NoDns) Set-Azure; Reset-SignIn; $s = $script:Az["$rg/providers/Microsoft.Web/sites/touchdown-live-$sfx"]; $s.location = 'westeurope'; $s.properties = @{ defaultHostName = "touchdown-live-$sfx.azurewebsites.net"; customDomainVerificationId = $dnsId; serverFarmId = 'plan'; hostNameSslStates = @() }; if (-not $NoDns) { $script:Dns = @{ cNameRecords = @("touchdown-live-$sfx.azurewebsites.net"); customDomainVerificationTest = 'Passed' }; $script:DnsTxt = @{ 'asuid.touchdown.contoso.example' = $dnsId } } }
    It 'has an own name only when asked, and shows the two DNS records before anything changes' {
        Set-Azure; Reset-SignIn; $t = & $run; Assert-Equal ($null -eq (& $sent).parameters.liveHost) $true; Assert-True ($t -match "https://touchdown-live-$sfx\.azurewebsites\.net/live") $t; Assert-Equal @($script:Calls -match 'hostNameBindings|certificates|analyze').Count 0
        . $named -NoDns; $t = & $run @{ CustomDomain = 'touchdown.contoso.example' }; Assert-True ($t -match "CNAME\s+touchdown\.contoso\.example\s+->\s+touchdown-live-$sfx" -and $t -match "TXT\s+asuid\.touchdown\.contoso\.example\s+->\s+$dnsId" -and $t -match 'THROWN The DNS records.*Nothing was changed') $t; Assert-Equal (& $wrote) 0
        . $named; $t = & $run @{ CustomDomain = 'Touchdown.Contoso.Example.' }; Assert-True ($t -match 'https://touchdown\.contoso\.example/live' -and $t -notmatch 'THROWN') $t; Assert-Equal (& $sent).parameters.liveHost.value 'touchdown.contoso.example'
        $b = $script:Bodies["PUT $rg/providers/Microsoft.Web/sites/touchdown-live-$sfx/hostNameBindings/touchdown.contoso.example"].properties; Assert-Equal "$($b.sslState) $($b.thumbprint)" 'SniEnabled PRINT'; $u = @($script:GraphBodies.Values | Where-Object { $_.web.redirectUris }).web.redirectUris; foreach ($h in 'touchdown.contoso.example', "touchdown-live-$sfx.azurewebsites.net") { Assert-True ("https://$h/.auth/login/aad/callback" -in $u) $h }
    }
    It 'reads what Azure sees in XML and in JSON, and only warns about the TXT record when DNS does not have it either' {
        $ask = @{ CustomDomain = 'touchdown.contoso.example' }
        . $named; $t = & $run $ask; Assert-True ($t -match 'TXT .+\(it is in DNS\)' -and $t -match 'CNAME .+\(Azure sees it\)' -and $t -notmatch 'THROWN|WARNING: The TXT') $t
        . $named; $script:DnsTxt = @{}; $t = & $run $ask; Assert-True ($t -match 'WARNING: The TXT record asuid\.touchdown\.contoso\.example was not found, not by Azure and not in DNS' -and $t -notmatch 'THROWN') $t
        . $named; $script:DnsTxt = @{ 'asuid.touchdown.contoso.example' = 'somebody-else' }; Assert-True ((& $run $ask) -match 'WARNING: The TXT record') 'another value does not count'
        foreach ($json in $false, $true) { . $named; $script:DnsJson = $json; $script:DnsTxt = @{}; $script:Dns.txtRecords = @($dnsId); $t = & $run $ask; Assert-True ($t -match 'TXT .+\(Azure sees it\)' -and $t -notmatch 'THROWN|WARNING: The TXT') "json $json. $t" }
        . $named; $script:Dns.hasConflictOnScaleUnit = $true; $t = & $run $ask; Assert-True ($t -match 'THROWN Another web app') $t; Assert-Equal (& $wrote) 0
        . $named; $script:Dns.customDomainVerificationTest = 'Failed'; $t = & $run $ask; Assert-True ($t -match 'THROWN The DNS records') 'Azure has the last word'; Assert-Equal (& $wrote) 0
        . $named; $script:Codes['GET */analyzeCustomHostname'] = 500; $t = & $run $ask; Assert-True ($t -match 'THROWN Azure could not look at the name \(HTTP 500\)') $t
    }
    It 'keeps the name on an update, and takes it away with off' {
        $set = "$rg/providers/Microsoft.Web/sites/touchdown-live-$sfx/config/appsettings/list"; . $named; $script:Az[$set] = @{ properties = @{ TOUCHDOWN_LIVE_HOST = 'touchdown.contoso.example' } }; $t = & $run; Assert-Equal (& $sent).parameters.liveHost.value 'touchdown.contoso.example' $t; Assert-Equal @($script:Calls -like 'PUT */hostNameBindings/*').Count 0
        $t = & $run @{ CustomDomain = 'off' }; Assert-Equal ($null -eq (& $sent).parameters.liveHost) $true; foreach ($k in 'hostNameBindings', 'certificates') { Assert-Equal @($script:Calls -like "DELETE */$k/*touchdown.contoso.example").Count 1 $k }; Assert-True ($t -match 'Delete the two DNS records now') $t
    }
    It 'goes on with the old name when Azure makes no certificate' { . $named; $script:Codes['PUT */certificates/*'] = 409; $t = & $run @{ CustomDomain = 'touchdown.contoso.example' }; Assert-True ($t -match '(?s)WARNING: .*keeps the name it had' -and $t -match "https://touchdown-live-$sfx\.azurewebsites\.net/live") $t; Assert-Equal ($null -eq (& $sent).parameters.liveHost) $true }
    It 'makes the email about trouble only when asked, keeps it, and takes it away again' {
        $t = Get-Template; Assert-Equal $t.parameters.troubleEmail.defaultValue ''; $r = @($t.resources | Where-Object { $_.type -in 'Microsoft.Insights/actionGroups', 'Microsoft.Insights/scheduledQueryRules' }); Assert-Equal $r.Count 2; Assert-Equal $t.variables.troubleRules.Count 3; foreach ($x in $r) { Assert-True ($x.copy.count -like "*if(empty(parameters('troubleEmail')), 0, *") $x.type }
        Assert-True ($t.variables.troubleRules[1].query -match 'Refused:' -and (Get-Content "$root\Relay\Modules\Touchdown.Relay\Touchdown.Relay.psm1" -Raw) -match 'Write-Warning "Refused: ') 'the relay writes the word this looks for'; Assert-True (Test-Path "$root\Relay\Watch\function.json")
        $n = 'touchdown-trouble'; Set-Azure; Reset-SignIn; [void](& $run); Assert-Equal ($null -eq (& $sent).parameters.troubleEmail) $true; [void](& $run @{ TroubleEmail = 'it@contoso.com' }); Assert-Equal (& $sent).parameters.troubleEmail.value 'it@contoso.com'
        $script:Az["$rg/providers/Microsoft.Insights/actionGroups/$n"] = @{ properties = @{ emailReceivers = @(@{ emailAddress = 'it@contoso.com' }) } }; [void](& $run); Assert-Equal (& $sent).parameters.troubleEmail.value 'it@contoso.com' 'stays'
        $script:Calls.Clear(); $t = & $run @{ TroubleEmail = 'off' }; Assert-Equal ($null -eq (& $sent).parameters.troubleEmail) $true; Assert-Equal @($script:Calls -like 'DELETE */Microsoft.Insights/*').Count 4; Assert-True ((Get-Content "$root\Azure\Deploy-TouchdownRelay.ps1" -Raw) -match 'about 1\.50 US dollars a month')
    }
    # An update while the old copies still answer.
    $late = { param($App) $script:OnLog = { param($a) if (-not $script:Logs[$a]) { $script:Logs[$a] = "2026-12-30T06:00:00.1Z Creating container.`n2026-12-30T06:02:00.1Z Site is running with deployment version: old`n2026-12-30T06:02:00.2Z Site started.`n" }; if ($a -in $script:Uploads -and $a -ne $script:Late -and $script:Logs[$a] -notmatch 'version: new') { Add-Copy $a 'new' } }; $script:Late = $App }
    It 'says that both run the new code, and gives the relay its code only after the new pages started' {
        Set-Azure; Reset-SignIn; $t = & $run; Assert-True ($t -match 'Both answer, with the new code\.' -and $t -match 'Done' -and $t -notmatch 'could not be confirmed|old version') $t
        $c = @($script:Calls); $log = @(0..($c.Count - 1) | Where-Object { $c[$_] -like 'POST *touchdown-live-*/containerlogs' }); $send = @(0..($c.Count - 1) | Where-Object { $c[$_] -like '*touchdown-relay-*/api/zipdeploy*' })[0]; Assert-True (@($log | Where-Object { $_ -lt $send }).Count -ge 2) "$log $send"
    }
    It 'stops before the relay when only the old pages answer' {
        Set-Azure; Reset-SignIn; . $late 'live'; $t = & $run; Assert-Equal ($script:Uploads -join ',') 'live'; Assert-True ($t -match 'THROWN The live view did not start with its new code.*new copy did not start within 12 minutes, so the old version is still there.*relay did not get new code' -and $t -notmatch 'Both answer') $t
    }
    It 'does not say it is done when only the old relay answers, and leaves the old lists alone' {
        . $today; . $late 'relay'; $t = & $run; Assert-Equal ($script:Uploads -join ',') 'live,relay'; Assert-True ($t -match 'the new code does not run everywhere yet' -and $t -match 'touchdown-relay-\w+ still answers with the old version' -and $t -match 'the relay does not run all of its new code yet' -and $t -notmatch 'Both answer|(?m)^Done') $t
        Assert-Equal $script:Files['touchdown-config/access.json'].Text '{"people":[{"name":"kim","role":"admin"}]}'; Assert-Equal $script:Files.ContainsKey('touchdown-access/moved/access.json') $false
    }
    It 'goes on without the log or the time, as before, and says that it is not confirmed' {
        foreach ($how in { $script:OnLog = { } }, { $script:NoDate = $true }, { $script:Codes['POST */containerlogs'] = 403 }) { Set-Azure; Reset-SignIn; . $how; $t = & $run; Assert-Equal ($script:Uploads -join ',') 'live,relay' "$how"; Assert-True ($t -match 'Both answer\.' -and $t -match 'WARNING: It could not be confirmed that the new code runs in touchdown-relay-\w+ and touchdown-live-\w+' -and $t -match 'RelayUrl') $t }
    }
    It 'never stops a first installation because of the log' {
        Set-Azure -Empty; Reset-SignIn; . $late 'both'; $script:OnLog = { param($a) $script:Logs[$a] = "2026-12-30T06:00:00.1Z Creating container.`n" }; $t = & $run; Assert-Equal ($script:Uploads -join ',') 'live,relay' $t; Assert-True ($t -match 'RelayUrl' -and $t -notmatch 'old version still|still answers with the old') $t
    }
    Remove-Item $script:pemFile; Remove-Item $script:Kept -Recurse -Force -ErrorAction SilentlyContinue
}
Describe 'Entra, with the Azure sign-in only' {
    It 'needs no Graph module and no device code anywhere' {
        foreach ($f in Get-ChildItem "$root\Azure" -Filter *.ps1) { $t = Get-Content $f.FullName -Raw; Assert-True ($t -notmatch 'MgGraph|Microsoft\.Graph\.Authentication|UseDeviceAuthentication|DeviceCode|-Device\b') $f.Name }
        foreach ($f in Get-ChildItem "$root\Azure" -Filter *.ps1 | Where-Object Name -ne 'Touchdown.Graph.ps1') { Assert-True ((Get-Content $f.FullName -Raw) -notmatch 'https://graph\.microsoft\.com/v') "$($f.Name) goes through Invoke-TdGraph" }
    }
    It 'says what is wrong and which role is missing' {
        Set-Azure; Reset-SignIn; $script:GraphCodes = @{ 'PATCH /applications/*' = 403; 'GET /users/a' = 401; 'GET /users/b' = 404; 'GET /users/c' = 500 }
        Assert-Throws { Invoke-TdGraph PATCH '/applications/x' @{} -Need 'Cloud Application Administrator' } '*(HTTP 403)*role Cloud Application Administrator*PIM*Forbidden*'; Assert-Throws { Invoke-TdGraph GET '/users/a' } '*(HTTP 401)*Disconnect-AzAccount*'
        Assert-Equal (Invoke-TdGraph GET '/users/b' -Allow 404) $null; Assert-Throws { Invoke-TdGraph GET '/users/b' } '*(HTTP 404)*'; Assert-Throws { Invoke-TdGraph GET '/users/c' } '*(HTTP 500)*'
    }
    It 'gets every page, waits when it is busy, and gives the sign-in to nobody else' {
        $script:N = 0; $script:Went = @()
        function Invoke-WebRequest { param($Method, $Uri, $Authentication, $Token, [switch]$SkipHttpErrorCheck, $TimeoutSec, $Body, $ContentType) $script:N++; $script:Went += $Uri; $x = if ($script:N -eq 1) { 429, '' } elseif ($script:N -eq 2) { 200, '{"value":[],"@odata.nextLink":"https://graph.microsoft.com/v1.0/next"}' } else { 200, '{"value":[1,2],"@odata.nextLink":"https://elsewhere.example/x"}' }; [pscustomobject]@{ StatusCode = $x[0]; Content = $x[1] } }
        Assert-Equal ((Invoke-TdGraph GET '/users').value -join ',') '1,2'; Assert-Equal ($script:Went -join ' ') 'https://graph.microsoft.com/v1.0/users https://graph.microsoft.com/v1.0/users https://graph.microsoft.com/v1.0/next'; $script:N = 2; $script:Went = @(); [void](Invoke-TdGraph GET '/x' -Beta); Assert-Equal $script:Went[0] 'https://graph.microsoft.com/beta/x'
    }
}
Describe 'The new copy of an app after an upload' {
    $at = "$rg/providers/Microsoft.Web/sites/touchdown-relay-$sfx"; $day = { param($s) [DateTimeOffset]::Parse("2026-12-30T$($s)Z").UtcDateTime }
    $up = { param($Was = 'aaa', $From = '10:53:30', $To = '10:53:50') [pscustomobject]@{ From = & $day $From; To = & $day $To; Was = $Was } }
    # One copy: when it was made, when it was ready, and the code in it.
    $copy = { param($Made, $Ready, $Code) "2026-12-30T$Made.1234567Z Creating container.`n" + $(if ($Code) { "2026-12-30T$Ready.1000000Z Site is running with deployment version: $Code`n" }) + "2026-12-30T$Ready.2000000Z Site started.`n" }
    $broken = "2026-12-30T10:57:30.1Z Container has finished running with exit code: 134.`n2026-12-30T10:57:30.2Z Site startup probe failed after 229.05 seconds.`n2026-12-30T10:57:31.2Z Failed to start site. Revert by stopping site.`n"
    # Runs the wait. Each look at the log gives the next text; a number is an HTTP code; the last one stays.
    $wait = { param($Looks, $Upload, [hashtable]$More = @{}) $script:Looks = @($Looks); $script:Look = 0; $script:Slept = 0
        function Start-Sleep { param($s) $script:Slept += $s }
        function Get-TdContainerLog { param($Site) $x = $script:Looks[[Math]::Min($script:Look++, $script:Looks.Count - 1)]; if ($x -is [int]) { throw "Azure said no (HTTP $x)." }; $x }
        $script:Said = @(Wait-TdNewCopy $at $Upload @More 6>&1); "$($script:Said[-1])" }
    It 'knows a new copy by its code, and waits while the old one still answers' {
        $old = & $copy '06:00:00' '06:02:00' 'aaa'; $new = & $copy '10:59:39' '11:00:49' 'bbb'
        Assert-Equal (Get-TdCopyState $old (& $up)) ''; Assert-Equal (Get-TdCopyState ($old + $new) (& $up)) 'new'; Assert-Equal (Get-TdCopyState ($new + $old) (& $up)) 'new' 'the parts of the log can be in any order'; Assert-Equal (Get-TdCopyState ($old + $new).Replace("`n", "`r`n") (& $up)) 'new'
        Assert-Equal (& $wait @($old, $old, ($old + $new)) (& $up)) 'new'; Assert-Equal $script:Slept 20; Assert-Equal @($script:Said -match 'Waiting until the new copy').Count 1
    }
    It 'does not take a copy with the old code for the new one' {
        $early = & $copy '10:52:00' '10:54:09' 'aaa'; Assert-Equal (Get-TdCopyState $early (& $up)) '' 'made by the build, ready after the upload'; Assert-Equal (Get-TdCopyState (& $copy '10:54:00' '10:56:00' 'aaa') (& $up)) 'same'
        Assert-Equal (Get-TdCopyState (& $copy '10:52:00' '10:54:09' 'bbb') (& $up)) 'new' 'it took the new code while it started'
    }
    It 'goes by the time when the log does not name the code, and never by a repeated line' {
        Assert-Equal (Get-TdCopyState (& $copy '10:53:51' '10:56:00') (& $up)) 'new'; Assert-Equal (Get-TdCopyState (& $copy '10:53:40' '10:56:00') (& $up)) 'same'; Assert-Equal (Get-TdCopyState (& $copy '10:53:20' '10:56:00') (& $up)) ''
        Assert-Equal (Get-TdCopyState ((& $copy '06:00:00' '06:02:00' 'aaa') + (& $copy '10:54:00' '10:56:00' 'aaa')) (& $up '')) 'same' 'the code from before is in the log too'
        Assert-Equal (Get-TdCopyState "2026-12-30T10:54:00Z Creating container.`n2026-12-30T10:58:00.1Z State: Started, LastErrorDetails: Site started.`n Site started.`n" (& $up)) ''
    }
    It 'stays calm when Azure breaks off a start and tries again, and says it once' {
        $made = "2026-12-30T10:53:45.1Z Creating container.`n"; Assert-Equal (& $wait @($made, ($made + $broken), ($made + $broken), ($made + $broken + (& $copy '10:59:39' '11:00:49' 'bbb'))) (& $up)) 'new'; Assert-Equal @($script:Said -match 'broke off a start.*tries again by itself').Count 1
        Assert-Equal (& $wait @((& $copy '06:00:00' '06:02:00' 'aaa') + $broken.Replace('T10:', 'T09:')) (& $up)) 'old'; Assert-Equal @($script:Said -match 'broke off').Count 0 'one from before the upload is not ours'
        Assert-Equal (& $wait @((& $copy '06:00:00' '06:02:00' 'aaa') + "2026-12-30T10:58:00.1Z State: Stopping, LastErrorDetails: Site startup probe failed after 229 seconds. exit code 134`n") (& $up)) 'old'; Assert-Equal @($script:Said -match 'broke off').Count 0
    }
    It 'says old only when the log can be read and there was an old version, after 12 minutes' {
        $old = & $copy '06:00:00' '06:02:00' 'aaa'; Assert-Equal (& $wait @($old) (& $up)) 'old'; Assert-Equal $script:Slept 710; Assert-Equal (& $wait @($old) (& $up) @{ First = $true }) 'unknown'; Assert-Equal (& $wait @(& $copy '10:54:00' '10:56:00' 'aaa') (& $up)) 'unknown'
    }
    It 'never stops an update because Azure changed its words' {
        $old = (& $copy '06:00:00' '06:02:00' 'aaa') + (& $copy '10:59:39' '11:00:49' 'bbb')
        foreach ($log in $old.Replace('Creating container', 'Making a container').Replace('Site is running with', 'Now on').Replace('Site started', 'The site is up'), ($old -replace '(?m)^(?=2026)', '[platform] '), "2026-12-30T10:58:00.1Z INFORMATION: something the app says`n", 'x') { Assert-Equal (& $wait @($log) (& $up)) 'unknown' $log; Assert-Equal $script:Slept 290 }
        Assert-Equal (& $wait @($old.Replace('Site started', 'The site is up')) (& $up)) 'unknown' 'only some of the words'; Assert-Equal (& $wait @($old.Replace('Creating container', 'Making a container')) (& $up)) 'new'; Assert-Equal (& $wait @($old.Replace('Site is running with', 'Now on')) (& $up)) 'new'
    }
    It 'sees a start that Azure broke off after the new copy had started' {
        $good = (& $copy '10:53:45' '10:55:00' 'bbb'); $test = { param($Log) $script:One = $Log; function Get-TdContainerLog { if ($script:One -eq 'no') { throw 'no' }; $script:One }; Test-TdLaterBreak $at (& $up) }
        Assert-Equal (& $test ($good + $broken)) $true; Assert-Equal (& $test $good) $false; Assert-Equal (& $test ($good + $broken + (& $copy '10:59:39' '11:00:49' 'bbb'))) $false 'it came up after that'; Assert-Equal (& $test 'no') $false
        function Wait-TdAnswer { }; function Get-TdContainerLog { $script:One }; $script:One = $good + $broken; $t = @(Show-TdAnswer $at -State @{ $at = 'new' } -Upload @{ $at = (& $up) } *>&1); Assert-Equal $t[-1] $false; Assert-True ("$t" -match 'did not stay up.*Azure broke off a start' -and "$t" -notmatch 'Both answer') "$t"
    }
    It 'does not wait for ever for a log that is away' {
        Assert-Equal (& $wait @(404) (& $up)) 'unknown'; Assert-Equal $script:Slept 290; Assert-Equal (& $wait @(403) (& $up)) 'unknown'; Assert-Equal $script:Slept 0 'no right to read it'; Assert-Equal (& $wait @((@(404) * 20) + (& $copy '10:54:00' '10:56:00' 'bbb')) (& $up)) 'new'
        Assert-Equal (& $wait @('x') ([pscustomobject]@{ From = $null; To = $null; Was = '' })) 'unknown'; Assert-Equal $script:Look 0 'no time from Azure'
    }
    It 'takes the time from Azure, and not from this computer' {
        Set-Azure; Assert-Equal (Get-TdAzureTime $at) $script:Clock; $script:NoDate = $true; Assert-Equal (Get-TdAzureTime $at) $null
        function Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Headers = @{ Date = 'Wed, 30 Dec 2026 10:53:32 GMT' } } }; Assert-Equal (Get-TdAzureTime $at) (& $day '10:53:32')
    }
}
Describe 'The upload' {
    It 'believes the list of the app itself when the one Azure keeps is behind' {
        Set-Azure; $all = @(Get-ChildItem "$root\Relay" -Directory | Where-Object { Test-Path "$($_.FullName)\function.json" } | ForEach-Object Name); $at = "$rg/providers/Microsoft.Web/sites/touchdown-relay-$sfx"
        function Invoke-Arm { param($Method, $Path, $Body, $Allow) if ($Path -like '*/hostruntime/admin/functions*') { if ($script:Host404) { throw 'no' }; [pscustomobject]@{ Code = 200; Data = @($all | Where-Object { $_ -ne $script:NotRunning } | ForEach-Object { [pscustomobject]@{ name = $_ } }) } } else { [pscustomobject]@{ Code = 200; Data = [pscustomobject]@{ value = @($all | Where-Object { $_ -ne 'TestAlert' } | ForEach-Object { [pscustomobject]@{ name = "x/$_" } }) } } } }
        $script:Host404 = $false; $script:NotRunning = ''; Assert-Equal @(Wait-TdFunctionList -Site $at -Folder "$root\Relay" -Tries 1).Count 0
        $script:NotRunning = 'Watch'; Assert-Equal @(Wait-TdFunctionList -Site $at -Folder "$root\Relay" -Tries 1).Count 0 'together they have them all'; $script:NotRunning = 'TestAlert'; Assert-Equal (Wait-TdFunctionList -Site $at -Folder "$root\Relay" -Tries 1) 'TestAlert' 'in neither one'
        $script:Host404 = $true; Assert-Equal (Wait-TdFunctionList -Site $at -Folder "$root\Relay" -Tries 1) 'TestAlert'
    }
    It 'waits up to 12 minutes for the list on a small server, and says so once' {
        $script:Asked = 0; $script:Sync = 0; $script:Slept = 0; function Start-Sleep { param($s) $script:Slept += $s }; function Invoke-Arm { param($Method, $Path) if ($Method -eq 'POST') { $script:Sync++ } elseif ($Path -notlike '*hostruntime*') { $script:Asked++ }; [pscustomobject]@{ Code = 200; Data = [pscustomobject]@{ value = @(if ($script:Asked -ge 60) { Get-ChildItem "$root\Relay" -Directory | ForEach-Object { [pscustomobject]@{ name = "x/$($_.Name)" } } }) } } }
        $t = @(Wait-TdFunctionList -Site 's' -Folder "$root\Relay" 6>&1); Assert-Equal @($t -match 'up to 10 minutes').Count 1; Assert-Equal $t.Count 1 'nothing is missing'; Assert-Equal "$($script:Asked) $($script:Slept)" '60 590'; Assert-True ($script:Sync -lt 20) "$($script:Sync)"
        $script:Asked = -1000; $script:Slept = 0; Assert-True (@(Wait-TdFunctionList -Site 's' -Folder "$root\Relay" 6>$null).Count -gt 0); Assert-Equal $script:Slept 710
    }
    It 'takes every folder of the live view along, and only waits for the ones with a function' {
        $r = Join-Path ([IO.Path]::GetTempPath()) "td-$([guid]::NewGuid())"; $put = { param($n, $t = 'x') $f = "$r\$n"; [void](New-Item -ItemType Directory (Split-Path $f) -Force); [IO.File]::WriteAllText($f, $t) }
        try {
            foreach ($n in 'LiveView\host.json', 'LiveView\Shared\td.css', 'LiveView\Shared\td.js', 'LiveView\Shared\sign.css', 'LiveView\Shared\sign.js', 'LiveView\Wall\function.json', 'LiveView\Wall\index.html', 'LiveView\WallData\function.json', 'Relay\host.json', 'Relay\Watch\function.json', 'Relay\Modules\Touchdown.Relay\a.psm1', 'Client\Touchdown.Checks.ps1', 'Client\Touchdown.Config.ps1', 'Client\touchdown.schema.json') { & $put $n }
            New-TdStage -Root $r -App LiveView -To "$r\a"; foreach ($n in 'Shared\td.css', 'Shared\td.js', 'Shared\sign.js', 'Wall\index.html', 'WallData\function.json', 'Modules\Touchdown.Relay\a.psm1', 'Modules\Touchdown.Relay\Client\touchdown.schema.json') { Assert-True (Test-Path "$r\a\$n") $n }; Assert-True (-not (Get-ChildItem "$r\a" -Recurse -Filter touchdown.starter.json))
            & $put 'touchdown.starter.json'; New-TdStage -Root $r -App LiveView -To "$r\b"; Assert-True (Test-Path "$r\b\Modules\Touchdown.Relay\Client\touchdown.starter.json") 'where the page looks for it'; New-TdStage -Root $r -App Relay -To "$r\c"; [IO.File]::WriteAllText("$r\VERSION", '1.2.3'); foreach ($app in 'Relay', 'LiveView') { New-TdStage -Root $r -App $app -To "$r\v$app"; Assert-Equal (Get-Content "$r\v$app\Modules\Touchdown.Relay\VERSION") '1.2.3' $app }; Assert-True (-not (Get-ChildItem "$r\c" -Recurse -Filter touchdown.starter.json) -and (Test-Path "$r\c\Watch\function.json"))
            function Invoke-Arm { [pscustomobject]@{ Code = 200; Data = $null } }; Assert-Equal (@(Wait-TdFunctionList -Site 's' -Folder "$r\b" -Tries 1) -join ',') 'Wall,WallData' 'not Shared, and not Modules'
        } finally { Remove-Item $r -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
Describe 'Access for the person, only while a script runs' {
    $tok = ConvertTo-SecureString 'x' -AsPlainText -Force; $ask = { param($n = 'alerts.json') Invoke-TdConfigFile "touchdownrec$sfx" $tok $n }
    It 'gives nothing when no script asked for it' { Set-Azure; Reset-SignIn; $script:Guard = $true; $script:Rights.Clear(); Assert-Equal (& $ask).StatusCode 403; Assert-Equal $script:Rights.Count 0; Assert-Equal @($script:Calls -like 'PUT *').Count 0 }
    It 'gives the one right that is missing, and takes only that away' {
        Set-Azure; Reset-SignIn; $script:Guard = $true; $n = $script:Rights.Count; Start-TdRight -Suffix $sfx -Group $rg
        Assert-Equal (& $ask 6>$null).StatusCode 200; Assert-Equal $script:Rights.Count ($n + 1); $x = $script:Rights[-1].properties; Assert-Equal "$($x.scope) $($x.principalId)" "$access $me"; Assert-True ($x.description -match 'only while a script runs')
        [void](Invoke-TdVault "touchdown-$sfx" 'alert-x' -Value 'y' 6>$null); Assert-Equal $script:Vault['alert-x'] 'y'; Assert-Equal $script:Rights.Count ($n + 2); Stop-TdRight; Assert-Equal $script:Rights.Count $n; Assert-Equal (& $ask).StatusCode 403
    }
    It 'does nothing against a network limit, and lets the script say what is wrong when it cannot give a right' {
        Set-Azure; Reset-SignIn; $script:Guard = $true; $script:Codes['PUT */roleAssignments/*'] = 403; Start-TdRight -Suffix $sfx -Group $rg; Assert-Throws { Get-TdAlertStore "touchdown-$sfx" "touchdownrec$sfx" } '*not allowed to open the container touchdown-access (HTTP 403)*Owner*Nothing was changed*'; Stop-TdRight
        function Invoke-WebRequest { [pscustomobject]@{ StatusCode = 403; Headers = @{ 'x-ms-error-code' = 'AuthorizationFailure' } } }; Set-Azure; Start-TdRight -Suffix $sfx -Group $rg; Assert-Equal (& $ask).StatusCode 403; Assert-Equal @($script:Calls -like 'PUT *').Count 0; Stop-TdRight
    }
    It 'gives no wider right than needed: no deleting, and no reading when it only saves a link' {
        $mine = { @($script:Rights | Where-Object { $_.properties.principalId -eq $me } | ForEach-Object { ($_.properties.roleDefinitionId -split '/')[-1] }) -join ',' }
        Set-Azure; Reset-SignIn; $script:Guard = $true; $v = "touchdown-$sfx"; $script:Vault['alert-x'] = 'old'; Start-TdRight -Suffix $sfx -Group $rg; [void](& $ask 6>$null); [void](& $ask 'touchdown.json' 6>$null); Assert-Equal (& $mine) 'id-config,id-config'
        Assert-Equal (Invoke-TdVault $v 'alert-x' -Value 'y' 6>$null).Code 200; Assert-Equal (& $mine) 'id-config,id-config,id-link'; Assert-Equal (Invoke-TdVault $v 'alert-x' 6>$null).Value 'y'; Assert-Equal (& $mine) 'id-config,id-config,id-link,4633458b-17de-408a-b874-0445c86b69e6' 'reading is a right of its own'; Stop-TdRight; Assert-Equal (& $mine) ''
        # A setup from before those roles.
        Set-Azure; Reset-SignIn; $script:Guard = $true; $script:Az["$rg/providers/Microsoft.Authorization/roleDefinitions"] = @{ value = @() }; Start-TdRight -Suffix $sfx -Group $rg; Assert-Equal (& $ask 6>$null).StatusCode 200; Assert-Equal (Invoke-TdVault $v 'alert-x' -Value 'y' 6>$null).Code 200; Assert-Equal (& $mine) 'ba92f5b4-2d11-453d-a403-e96b0029c9fe,b86a8fe4-44ce-4948-aee5-eccb2c155cd7'; Stop-TdRight; Assert-Equal (& $mine) ''
        Start-TdRight -Suffix $sfx -Group $rg; Assert-Equal (Add-TdRight queue) $false 'never for all queues at once'; Stop-TdRight
    }
    It 'looks at the start of every script for what a stopped one left, and takes only that away' {
        $left = { param($Where, $Hours, $Note = $script:RightNote, $Who = $me) $x = New-Right $Who $Where 'id-config'; $x.properties.description = $Note; $x.properties.createdOn = [DateTime]::UtcNow.AddHours(-$Hours).ToString('o'); $script:Rights.Add($x) }
        Set-Azure; Reset-SignIn; $n = $script:Rights.Count; & $left $access 5; & $left "$mainStore/queueServices/default/queues/touchdown-notify-poison" 30 $script:RightNote $other; & $left $mainStore 50
        & $left $access 50 'somebody gave this'; & $left $liveStore 50; & $left $config 1; $script:LeftLooked.Clear(); $t = "$(Start-TdRight -Suffix $sfx -Group $rg 6>&1)"; Stop-TdRight
        Assert-Equal $script:Rights.Count ($n + 3) 'not one without our words, not one in another place, and not one that can be in use'; Assert-True ($t -match 'stopped early' -and $t -match 'has access now \(touchdown-config\)') $t
        $script:Calls.Clear(); Start-TdRight -Suffix $sfx -Group $rg; Stop-TdRight; Assert-Equal $script:Calls.Count 0 'once for each run'
        # Somebody who may not look at rights gets no message and no error. Without a group it is looked up.
        $script:Codes['GET */roleAssignments'] = 403; $script:LeftLooked.Clear(); Assert-Equal "$(Start-TdRight -Suffix $sfx -Group $rg *>&1)" ''; Stop-TdRight; $script:Codes.Clear(); $script:Az['/subscriptions'] = @{ value = @() }; $script:LeftLooked.Clear(); Assert-Equal "$(Start-TdRight -Suffix $sfx *>&1)" ''; Stop-TdRight
    }
    It 'leaves a right that another script of the same person may still use, and gets its own when that one is gone' {
        $put = { param($Hours, $Role = 'id-config') $x = New-Right $me $access $Role; $x.properties.description = $script:RightNote; if ($null -ne $Hours) { $x.properties.createdOn = [DateTime]::UtcNow.AddHours(-$Hours).ToString('o') }; $script:Rights.Add($x); $x.id }; $there = { param($Id) [bool]@($script:Rights | Where-Object id -eq $Id).Count }
        $begin = { Set-Azure; Reset-SignIn; $script:Guard = $true; $script:LeftLooked[$sfx] = $true }
        . $begin; $id = & $put 1; Start-TdRight -Suffix $sfx -Group $rg; $t = "$(Add-TdRight access 6>&1)"; Assert-True ($t -match 'uses it too, and leaves it there') $t; Stop-TdRight; Assert-Equal (& $there $id) $true 'the other script still runs'
        . $begin; $id = & $put 5; Start-TdRight -Suffix $sfx -Group $rg; [void](Add-TdRight access 6>$null); Stop-TdRight; Assert-Equal (& $there $id) $false 'left over'
        . $begin; $id = & $put 5 'id-other'; Start-TdRight -Suffix $sfx -Group $rg; [void](Add-TdRight access 6>$null); Stop-TdRight; Assert-Equal (& $there $id) $true 'another role is not the same right'
        . $begin; $id = & $put; Start-TdRight -Suffix $sfx -Group $rg; $t = "$(Add-TdRight access 6>&1)"; Stop-TdRight; Assert-Equal (& $there $id) $true; Assert-True ($t -match 'does not say since when') $t
        $t = "$(Remove-TdLeftRight $rg $sfx 6>&1)"; Assert-Equal (& $there $id) $true; Assert-True ($t -match 'does not say since when' -and $t -notmatch 'is taken away') $t
        # The other script ends while this one waits: it gets one of its own, and takes that away at the end.
        . $begin; $id = & $put 1; Start-TdRight -Suffix $sfx -Group $rg; $script:Turn = 0
        $r = Wait-TdRight access -Seconds 0 { $script:Turn++; if ($script:Turn -eq 3) { foreach ($x in @($script:Rights | Where-Object id -eq $id)) { [void]$script:Rights.Remove($x) } }; [pscustomobject]@{ Code = $(if ($script:Turn -gt 3 -and (Test-May $access 'id-config')) { 200 } else { 403 }) } } 6>$null
        Assert-Equal $r.Code 200; Assert-Equal @($script:Rights | Where-Object { $_.properties.description -eq $script:RightNote }).Count 1; Stop-TdRight; Assert-Equal @($script:Rights | Where-Object { $_.properties.description -eq $script:RightNote }).Count 0
    }
    It 'gives the right again when a script waited for hours and another one took it for a leftover' {
        Set-Azure; Reset-SignIn; $script:Guard = $true; $script:LeftLooked[$sfx] = $true; $mine = { @($script:Rights | Where-Object { $_.properties.description -eq $script:RightNote }) }
        Start-TdRight -Suffix $sfx -Group $rg; Assert-Equal (& $ask 6>$null).StatusCode 200; Assert-Equal @(& $mine).Count 1
        $script:RightFor.Given['access'] = [DateTime]::UtcNow.AddHours(-5); @(& $mine)[0].properties.createdOn = [DateTime]::UtcNow.AddHours(-5).ToString('o'); Remove-TdLeftRight $rg $sfx 6>$null; Assert-Equal @(& $mine).Count 0
        Assert-Equal (& $ask 6>$null).StatusCode 200; Assert-Equal @(& $mine).Count 1; Stop-TdRight; Assert-Equal @(& $mine).Count 0
    }
    It 'warns when a right could not be taken away' { Set-Azure; Reset-SignIn; $script:Guard = $true; Start-TdRight -Suffix $sfx -Group $rg; [void](& $ask 6>$null); $script:Codes['DELETE */roleAssignments/*'] = 500; $w = "$(Stop-TdRight 3>&1)"; Assert-True ($w -match 'still has access to touchdown-access.*Remove it') $w }
    It 'takes away what an old script left, but not what a running one uses' {
        Set-Azure; foreach ($d in -3, 0) { $x = New-Right $me $access 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'; $x.properties.description = $script:RightNote; $x.properties.createdOn = [DateTime]::UtcNow.AddDays($d).ToString('o'); $script:Rights.Add($x) }
        $script:Rights.Add((New-Right $other $vaultAt 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7')); $script:Rights[-1].properties.principalType = 'User'; $n = $script:Rights.Count
        $t = @(Remove-TdOldRight -Group $rg -Suffix $sfx -UserId $me -Made $oldNames) -join ' '; Assert-Equal $script:Rights.Count $n; Assert-True ($t -match 'people: 1') $t
        Assert-Equal @(Get-TdLeftRight $rg $sfx).Count 2; $t = "$(Remove-TdLeftRight $rg $sfx 6>&1)"; Assert-Equal $script:Rights.Count ($n - 1); Assert-True ($t -match 'stopped early.*touchdown-access') $t; Assert-Equal @(Get-TdLeftRight $rg $sfx).Count 1
        $script:Rights[-2].properties.createdOn = [DateTime]::UtcNow.AddDays(-1).ToString('o'); $script:Codes['DELETE */roleAssignments/*'] = 500; Assert-True ("$(Remove-TdLeftRight $rg $sfx 3>&1)" -match 'Could not take away') 'it runs in finally, so it never throws'
    }
    It 'reads a setup that was not updated yet in the old place, and never hides an old list' {
        Set-Azure; Reset-SignIn; $script:Files.Clear(); Set-File 'touchdown-config/alerts.json' 'OLD'; [void]$script:Boxes.Remove('touchdown-access'); Assert-Equal (& $ask).Content 'OLD'; Assert-Equal (Invoke-TdConfigFile "touchdownrec$sfx" $tok 'alerts.json' @{ 'If-Match' = $script:Files['touchdown-config/alerts.json'].ETag } ([byte[]](78, 69, 87))).StatusCode 201; Assert-Equal $script:Files['touchdown-config/alerts.json'].Text 'NEW'
        $script:Boxes.Add('touchdown-access'); Set-File 'touchdown-config/access.json' '{"people":[1]}'; Assert-Equal (Add-TdFirstAdmin "touchdownrec$sfx" $tok 'sam@contoso.com' $me) $false; Assert-Equal $script:Files['touchdown-access/access.json'].Text '{"people":[1]}'
        Assert-Equal (& $ask).Content 'NEW'; Assert-Equal $script:Files['touchdown-access/alerts.json'].Text 'NEW'; Assert-Equal (& $ask 'touchdown.json').StatusCode 404
    }
}
Describe 'A second alert place with the same name' {
    $have = [pscustomobject]@{ id = 'mail-1'; name = 'email-sam'; kind = 'email'; types = @('failed'); to = @('sam@contoso.com') }
    It 'asks, and only replaces after that answer' {
        Reset-SignIn; Assert-Equal (Select-TdAlertName @() 'email-sam' 'email') 'email-sam'; Assert-Equal $script:Questions.Count 0
        $script:Answers.Enqueue('1'); $t = @(Select-TdAlertName @($have) 'email-sam' 'email' 6>&1); Assert-Equal $t[-1] 'email-sam-2'; Assert-True ("$t" -match 'It gets: failed, to sam@contoso.com') "$t"; $script:Answers.Enqueue('2'); Assert-Equal (Select-TdAlertName @($have) 'email-sam' 'email' 6>$null) 'email-sam'
        $two = [pscustomobject]@{ id = 'x'; name = 'email-sam-2'; kind = 'email'; types = @('failed') }; $script:Answers.Enqueue('1'); Assert-Equal (Select-TdAlertName @($have, $two) 'email-sam' 'email' 6>$null) 'email-sam-3'
        $n = $script:Questions.Count; Assert-Equal (Select-TdAlertName @($have) 'email-sam' 'teams') 'email-sam-2' 'another kind is never replaced'; Assert-Equal $script:Questions.Count $n
        $long = 'a' * 40; $l = [pscustomobject]@{ id = 'y'; name = $long; kind = 'teams'; types = @() }; Assert-Equal (Select-TdAlertName @($l) $long 'email').Length 40
    }
    It 'is used by the script that asks questions, and the other one says what it replaced' {
        Assert-True ((Get-Content "$root\Azure\Add-TouchdownAlerts.ps1" -Raw) -match 'Select-TdAlertName \$old'); $go = Get-Script 'Set-TouchdownWebhook.ps1'; $a = @{ VaultName = "touchdown-$sfx"; Name = 'mail'; Kind = 'email'; From = 'touchdown@contoso.com'; To = 'sam@contoso.com' }
        Set-Azure; Reset-SignIn; $script:Az['/subscriptions'] = @{ value = @() }; $t = "$(& $go @a -Types failed)"; Assert-True ($t -match 'Saved mail' -and $t -notmatch 'took the place') $t; $t = "$(& $go @a -Types completed)"; Assert-True ($t -match 'took the place of the email alert place called mail.*It got: failed') $t
    }
}
Describe 'Trying again what could not be delivered' {
    $go = Get-Script 'Restore-TouchdownQueue.ps1'; $at = "touchdown$sfx.queue.core.windows.net"
    function Invoke-WebRequest {
        param($Method = 'Get', $Uri, $Authentication, $Token, $Headers, [switch]$SkipHttpErrorCheck, $TimeoutSec, $Body, $ContentType)
        $say = { param($Code, $Text = '', $Head = @{}) [pscustomobject]@{ StatusCode = $Code; Headers = $Head; RawContentStream = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($Text)) } }
        if ($Uri -like '*graph.microsoft.com*') { return [pscustomobject]@{ StatusCode = 200; Content = "{`"id`":`"$me`"}" } }
        if ($Uri -notmatch "^https://$([regex]::Escape($at))/([\w-]+)(/messages)?(/[^?]+)?(\?.*)?$") { throw "Nobody pretends $Uri" }
        $q = $Matches[1]; $id = "$($Matches[3])".TrimStart('/'); $query = "$($Matches[4])"; $script:Q.Did.Add("$Method $q $id")
        $roles = @('974c5e8b-45b9-4653-ba55-5f855dd0fb88'; if ($query -like '*comp=metadata*' -or $query -like '*peekonly=true*') { '19e7f393-937e-4f77-808e-94535e297925' }); if (-not (Test-May "$mainStore/queueServices/default/queues/$q" $roles)) { return & $say 403 }
        if ($query -like '*comp=metadata*') { if (-not $script:Q.ContainsKey($q)) { return & $say 404 }; return & $say 200 '' @{ 'x-ms-approximate-messages-count' = @("$($script:Q[$q].Count)") } }
        if ($Method -eq 'Post') { if ($script:Q.Full) { return & $say 503 }; $script:Q[$q] += , @{ Id = "n$($script:Q[$q].Count)"; Raw = ([xml]$Body).QueueMessage.MessageText }; return & $say 201 }
        if ($Method -eq 'Delete') { $script:Q[$q] = @($script:Q[$q] | Where-Object { $_.Id -ne $id }); return & $say 204 }
        $see = @($script:Q[$q] | Where-Object { -not $_.Hidden } | Select-Object -First 32); if ($query -notlike '*peekonly*') { foreach ($m in $see) { $m.Hidden = $true } }
        & $say 200 "<?xml version=`"1.0`"?><QueueMessagesList>$(@($see | ForEach-Object { "<QueueMessage><MessageId>$($_.Id)</MessageId><InsertionTime>Wed, 30 Dec 2026 10:00:00 GMT</InsertionTime><PopReceipt>r+/=</PopReceipt><MessageText>$($_.Raw)</MessageText></QueueMessage>" }) -join '')</QueueMessagesList>"
    }
    $b64 = { param($o) [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($o | ConvertTo-Json -Depth 5 -Compress))) }
    $start = {
        Set-Azure; Reset-SignIn; $script:Guard = $true; $script:Az['/subscriptions'] = @{ value = @(@{ id = $sub; state = 'Enabled'; displayName = 'Main' }) }; $script:Az["$sub/resources"] = @{ value = @(@{ id = "$rg/providers/Microsoft.Web/sites/touchdown-relay-$sfx"; name = "touchdown-relay-$sfx"; location = 'westeurope' }) }
        $script:Az["$rg/providers/Microsoft.Web/sites/touchdown-relay-$sfx/config/appsettings/list"] = @{ properties = @{ TOUCHDOWN_STORAGE = "touchdown$sfx" } }
        $script:Q = @{ Did = [Collections.Generic.List[string]]::new(); 'touchdown-notify' = @(); 'touchdown-history' = @(); 'touchdown-history-poison' = @(@{ Id = 'h1'; Raw = (& $b64 @{ rows = @(@{ EventTime = [DateTime]::UtcNow.ToString('o'); DeviceName = 'LAB-9' }) }) })
            'touchdown-notify-poison' = @(@(0..39 | ForEach-Object { @{ Id = "a$_"; Raw = (& $b64 @{ Webhook = 'it-team'; Type = 'failed'; TimeUtc = [DateTime]::UtcNow.AddHours(-1).ToString('o'); Run = @{ DeviceName = "LAB-$_" } }) } }) + @{ Id = 'old'; Raw = (& $b64 @{ Webhook = 'hr'; Type = 'declined'; TimeUtc = '2020-01-01T00:00:00Z' }) }) }
        foreach ($n in 'touchdown-notify-poison', 'touchdown-history-poison') { $script:Az["$mainStore/queueServices/default/queues/$n"] = @{ name = $n } }; $script:N0 = $script:Rights.Count
    }
    $say = { param([hashtable]$With = @{}) (& { try { & $go @With } catch { "THROWN $($_.Exception.Message)" } } *>&1 | ForEach-Object { if ($_ -is [Management.Automation.WarningRecord]) { "WARNING: $_" } else { $_ } } | Out-String -Width 4000) }
    function Out-Host { process { $_ } }
    It 'only shows what is there first' { . $start; $t = & $say; Assert-True ($t -match 'Alerts put aside: 41' -and $t -match 'History put aside: 1' -and $t -match 'There are more' -and $t -match 'Nothing was changed') $t; Assert-Equal @($script:Q.Did -notlike 'Get *').Count 0; Assert-Equal $script:Rights.Count $script:N0 'the right is gone again' }
    It 'moves everything as it was, more than fits in one answer' {
        . $start; $raw = $script:Q['touchdown-notify-poison'][3].Raw; $t = & $say @{ Restore = $true }; Assert-True ($t -match 'Tried again: 41' -and $t -match 'Tried again: 1\.') $t; Assert-Equal "$($script:Q['touchdown-notify'].Count) $($script:Q['touchdown-notify-poison'].Count) $($script:Q['touchdown-history'].Count)" '41 0 1'; Assert-True ($raw -cin $script:Q['touchdown-notify'].Raw); Assert-Equal $script:Rights.Count $script:N0
    }
    It 'gives a right on single queues only, and only to look when nothing is moved' {
        $gave = { @($script:Bodies.Keys | Where-Object { $_ -like 'PUT */roleAssignments/*' } | ForEach-Object { "$((($_ -split '/providers/Microsoft.Authorization/')[0] -split '/')[-1]) $(($script:Bodies[$_].properties.roleDefinitionId -split '/')[-1].Substring(0, 8))" } | Sort-Object) -join ',' }
        . $start; [void](& $say); Assert-Equal (& $gave) 'touchdown-history-poison 19e7f393,touchdown-notify-poison 19e7f393'
        . $start; [void](& $say @{ Restore = $true; Queue = 'history' }); Assert-Equal (& $gave) 'touchdown-history 974c5e8b,touchdown-history-poison 974c5e8b'; Assert-Equal $script:Rights.Count $script:N0
        . $start; $script:Az.Remove("$mainStore/queueServices/default/queues/touchdown-notify-poison"); $t = & $say @{ Queue = 'alerts' }; Assert-True ($t -match 'Alerts put aside: 0' -and $t -notmatch 'THROWN') $t; Assert-Equal (& $gave) '' 'nothing was ever put aside, so no right is needed'
    }
    It 'leaves old ones and the other queue when asked' { . $start; $t = & $say @{ Restore = $true; SkipOlderThanHours = 24; Queue = 'alerts' }; Assert-True ($t -match 'too old: 1') $t; Assert-Equal "$($script:Q['touchdown-notify'].Count) $($script:Q['touchdown-notify-poison'].Id) $($script:Q['touchdown-history'].Count)" '40 old 0' }
    It 'deletes nothing when the copy did not arrive' { . $start; $script:Q.Full = $true; $t = & $say @{ Restore = $true }; Assert-True ($t -match 'THROWN.*HTTP 503') $t; Assert-Equal @($script:Q.Did -like 'Delete *').Count 0; Assert-Equal $script:Q['touchdown-notify-poison'].Count 41 }
}
Describe 'The alert scripts and the company' {
    $say = { param($Script, [hashtable]$With) (& { try { & $Script @With } catch { "THROWN $($_.Exception.Message)" } } *>&1 | ForEach-Object { if ($_ -is [Management.Automation.WarningRecord]) { "WARNING: $_" } else { $_ } } | Out-String -Width 4000) }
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
    function Get-ServicePrincipal { $script:Pointer }; function New-ServicePrincipal { param($AppId, $ObjectId, $DisplayName) $script:Did += 'pointer'; $script:Pointer = 'there' }; function Remove-ServicePrincipal { param($Identity, [switch]$Confirm) $script:Did += 'no pointer'; $script:Pointer = $null }
    function Get-ManagementScope { [pscustomobject]@{ Name = 'Somebody elses rule'; RecipientFilter = "Alias -eq 'kim'" }; $script:Rule }          # an unknown name gives every rule
    function Set-ManagementScope { param($Identity, $RecipientRestrictionFilter) $script:Did += "set $RecipientRestrictionFilter"; $script:Rule.RecipientFilter = $RecipientRestrictionFilter }
    function New-ManagementScope { param($Name, $RecipientRestrictionFilter) $script:Did += "make $RecipientRestrictionFilter"; $script:Rule = [pscustomobject]@{ Name = $Name; RecipientFilter = $RecipientRestrictionFilter } }
    function Remove-ManagementScope { param($Identity, [switch]$Confirm) $script:Did += "delete $Identity"; $script:Rule = $null }
    function New-ManagementRoleAssignment { param($App, $Role, $CustomResourceScope) $script:Did += 'assign'; $script:Given += [pscustomobject]@{ Name = "$Role-1"; Role = $Role; RoleAssigneeName = $App; Scope = $CustomResourceScope } }
    function Get-ManagementRoleAssignment { $script:Given; [pscustomobject]@{ Name = 'someone else'; Role = 'Application Mail.Send'; RoleAssigneeName = 'another app' } }; function Remove-ManagementRoleAssignment { param($Identity, [switch]$Confirm) $script:Did += "take $Identity"; $script:Given = @($script:Given | Where-Object Name -ne $Identity) }
    function Test-ServicePrincipalAuthorization { param($Identity, $Resource) foreach ($g in $script:Given) { [pscustomobject]@{ RoleName = $g.Role; InScope = -not $g.Scope -or "Alias -eq '$($script:Boxes[$Resource].Alias)'" -eq $script:Rule.RecipientFilter } } }
    $tool = [scriptblock]::Create((Get-Script 'Set-TouchdownMailbox.ps1').ToString().Replace('exit 1', 'throw "STOPPED"'))
    $go = { param($Box, [hashtable]$More = @{}) $script:Did = @(); $what = if ($More["Remove"]) { @{} } else { @{ Mailbox = $Box; RelayAppId = $relayId } }; (& { try { & $tool @what -RelayObjectId $relayId @More } catch { "$_" } } *>&1 | ForEach-Object { if ($_ -is [Management.Automation.WarningRecord]) { "WARNING: $_" } else { $_ } } | Out-String -Width 4000) }
    $start = { Reset-SignIn; $script:Rule = $script:Pointer = $null; $script:Given = @(); $script:Boxes = @{}; foreach ($n in 'touchdown', 'hr') { $script:Boxes["$n@contoso.com"] = [pscustomobject]@{ Alias = $n; PrimarySmtpAddress = "$n@contoso.com"; ExternalDirectoryObjectId = [guid]::NewGuid() } } }
    It 'shows what it will do, and does nothing without a yes' {
        . $start; $script:Answers.Enqueue(''); $t = & $go 'touchdown@contoso.com'; Assert-True ($t -match 'This would change' -and $t -match 'Add a pointer' -and $t -match "Make the rule 'Touchdown mailbox only', for touchdown@contoso.com and nothing else" -and $t -match '(?s)Nothing was changed.*STOPPED') $t; Assert-Equal $script:Did.Count 0
        $script:Answers.Enqueue('n'); $t = & $go 'new@contoso.com'; Assert-True ($t -match 'Make the shared mailbox new@contoso.com') $t; Assert-Equal $script:Did.Count 0
    }
    It 'makes the rule the first time, and asks and changes nothing for the same mailbox again' {
        . $start; $script:Answers.Enqueue('y'); $t = & $go 'touchdown@contoso.com'; Assert-True ($t -match 'can send from touchdown@contoso.com' -and $t -match 'Refused: hr@contoso.com' -and $t -notmatch 'STOPPED') $t; Assert-Equal ($script:Did -join '|') "pointer|make Alias -eq 'touchdown'|assign"; Assert-Equal $script:Given[0].Scope 'Touchdown mailbox only'
        $script:Questions.Clear(); $t = & $go 'touchdown@contoso.com'; Assert-True ($t -match 'there already' -and $t -match 'Refused: hr@contoso.com' -and $t -notmatch 'STOPPED') $t; Assert-Equal $script:Questions.Count 0; Assert-Equal $script:Did.Count 0
    }
    It 'fails when another mailbox is allowed too, or when there is none to check with' {
        foreach ($r in 'Application Mail.Send', 'Application Mail Full Access') { . $start; $script:Pointer = 'there'; $script:Given = @([pscustomobject]@{ Name = 'wide'; Role = $r; RoleAssigneeName = $relayId; Scope = '' }); $t = & $go 'touchdown@contoso.com' @{ Yes = $true }; Assert-True ($t -match 'could also send from other mailboxes' -and $t -match 'STOPPED') $t }
        . $start; $script:Boxes.Remove('hr@contoso.com'); $t = & $go 'touchdown@contoso.com' @{ Yes = $true }; Assert-True ($t -match 'no other mailbox to check with' -and $t -match 'STOPPED') $t
        . $start; $t = & $go 'touchdown@contoso.com' @{ Yes = $true; OtherMailbox = 'hr@contoso.com' }; Assert-True ($t -match 'Refused: hr@contoso.com') $t
    }
    It 'takes everything away again, after a yes, and only its own' {
        . $start; [void](& $go 'touchdown@contoso.com' @{ Yes = $true }); $script:Answers.Enqueue('n'); $t = & $go '' @{ Remove = $true }; Assert-True ($t -match 'Delete the rule' -and $t -match 'Nothing was changed') $t; Assert-Equal $script:Did.Count 0
        $script:Answers.Enqueue('y'); $t = & $go '' @{ Remove = $true }; Assert-True ($t -match 'Removed' -and $t -notmatch 'STOPPED') $t; Assert-Equal ($script:Did -join '|') 'take Application Mail.Send-1|delete Touchdown mailbox only|no pointer'; Assert-Equal $script:Boxes.Count 2 'the mailbox stays'
        $script:Questions.Clear(); $t = & $go '' @{ Remove = $true }; Assert-True ($t -match 'nothing from Touchdown') $t; Assert-Equal "$($script:Did.Count) $($script:Questions.Count)" '0 0'
        . $start; [void](& $go 'touchdown@contoso.com' @{ Yes = $true }); $script:Given += [pscustomobject]@{ Name = 'other'; Role = 'Application Calendars.Read'; RoleAssigneeName = $relayId; Scope = 'x' }; $t = & $go '' @{ Remove = $true; Yes = $true }; Assert-True ($t -match 'pointer to the relay stays' -and $script:Did -notcontains 'no pointer') $t
    }
    It 'says which mailbox is used, and leaves it when the answer is no' {
        . $start; [void](& $go 'touchdown@contoso.com' @{ Yes = $true }); $script:Answers.Enqueue(''); $t = & $go 'hr@contoso.com' @{ Yes = $true }
        Assert-True ($t -match 'sends from touchdown@contoso.com now' -and $t -match 'still sends from touchdown@contoso.com. Nothing was changed' -and $t -match 'STOPPED') $t; Assert-Equal $script:Did.Count 0; Assert-Equal $script:Rule.RecipientFilter "Alias -eq 'touchdown'"
        $script:Answers.Enqueue('n'); $t = & $go 'new@contoso.com' @{ Yes = $true }; Assert-Equal $script:Did.Count 0 'no mailbox was made either'
    }
    It 'changes it after a yes, and without a question when the old mailbox is gone' {
        . $start; [void](& $go 'touchdown@contoso.com' @{ Yes = $true }); $script:Answers.Enqueue('Y'); $t = & $go 'hr@contoso.com'; Assert-True ($t -match 'can send from hr@contoso.com') $t; Assert-Equal ($script:Did -join '|') "set Alias -eq 'hr'"
        $script:Boxes.Remove('hr@contoso.com'); $script:Boxes['sam@contoso.com'] = [pscustomobject]@{ Alias = 'sam'; PrimarySmtpAddress = 'sam@contoso.com'; ExternalDirectoryObjectId = [guid]::NewGuid() }; $script:Questions.Clear(); $t = & $go 'touchdown@contoso.com' @{ Yes = $true }; Assert-True ($t -match 'can send from touchdown') $t; Assert-Equal $script:Questions.Count 0
    }
    It 'stops when it cannot see the rule' { . $start; $script:Rule = [pscustomobject]@{ Name = 'Touchdown mailbox only' }; $t = & $go 'touchdown@contoso.com'; Assert-True ($t -match 'Cannot see which mailbox.*Nothing was changed') $t; Assert-Equal $script:Did.Count 0 }
}
} finally { $global:PSModuleAutoLoadingPreference = $oldLoad; if ($null -eq $oldLoad) { Remove-Variable PSModuleAutoLoadingPreference -Scope Global -ErrorAction SilentlyContinue } }
