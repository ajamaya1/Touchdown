# Taking Touchdown away again, against a pretend Azure and Entra. Nothing real is touched.
$root = Split-Path $PSScriptRoot; . "$PSScriptRoot\Assert.ps1"
Import-Module Microsoft.PowerShell.Utility
. "$root\Azure\Touchdown.Remove.ps1"

$subId = 'bbbbbbbb-0000-0000-0000-000000000001'; $rg = "/subscriptions/$subId/resourceGroups/rg-touchdown"; $me = 'cccccccc-0000-0000-0000-000000000001'
$sfx = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes("$subId/rg-touchdown"))).Substring(0, 8).ToLowerInvariant()
$rec = "$rg/providers/Microsoft.Storage/storageAccounts/touchdownrec$sfx"; $address = "https://touchdown-live-$sfx.azurewebsites.net/.auth/login/aad/callback"

# One request to Azure. $script:Az has every thing, by its path. Deleting really takes it out, with everything below it.
function Invoke-AzRestMethod {
    param($Method, $Path, $Payload, $Uri)
    $say = { param($Code, $Data) [pscustomobject]@{ StatusCode = $Code; Content = (ConvertTo-Json $Data -Depth 20 -Compress); Headers = $null } }
    if ($Uri) { throw "Nobody pretends $Uri" }
    $at = ($Path -split '\?')[0]; $script:Calls.Add("$Method $at")
    foreach ($k in $script:Codes.Keys) { if ("$Method $at" -like $k) { return & $say $script:Codes[$k] @{ error = @{ code = 'No'; message = 'pretend problem' } } } }
    if ($Method -eq 'DELETE') { foreach ($k in @($script:Az.Keys)) { if ($k -eq $at -or $k -like "$at/*") { $script:Az.Remove($k) } }; if ($script:OnDelete) { & $script:OnDelete $at }; return & $say 200 @{} }
    if ($Method -eq 'PATCH' -and $at -eq "$rg/providers/Microsoft.Resources/tags/default") { $p = $Payload | ConvertFrom-Json -AsHashtable; $script:Az[$rg].tags ??= @{}; foreach ($k in $p.properties.tags.Keys) { if ($p.operation -eq 'Delete') { $script:Az[$rg].tags.Remove($k) } else { $script:Az[$rg].tags[$k] = $p.properties.tags[$k] } }; return & $say 200 @{} }
    if ($Method -eq 'PUT') { $script:Az[$at] = $Payload | ConvertFrom-Json -AsHashtable; $script:Az[$at].id = $at; $script:Az[$at].name = ($at -split '/')[-1]; $script:Az[$at].properties.scope = ($at -split '/providers/Microsoft.Authorization/')[0]; return & $say 201 $script:Az[$at] }
    if ($at -eq "$rg/resources") { return & $say 200 @{ value = @($script:Az.Keys | Where-Object { $_ -match "^$([regex]::Escape($rg))/providers/([^/]+/[^/]+)/([^/]+)$" -and $_ -notlike '*/Microsoft.Authorization/*' -and $_ -notlike '*/deployments/*' } | ForEach-Object { $x = $_ -split '/'; @{ id = $_; name = $x[-1]; type = "$($x[-3])/$($x[-2])"; location = 'westeurope' } }) } }
    if ($at -like '*/roleDefinitions') { return & $say 200 @{ value = @($script:Az.Keys | Where-Object { $_ -like "$at/*" } | ForEach-Object { $script:Az[$_] }) } }
    if ($at -like '*/roleAssignments') { $under = $at -replace '/providers/Microsoft\.Authorization/roleAssignments$'; return & $say 200 @{ value = @($script:Az.Keys | Where-Object { $_ -like "$under/*roleAssignments/*" } | ForEach-Object { $script:Az[$_] }) } }
    if ($script:Az.ContainsKey($at)) { return & $say 200 $script:Az[$at] }
    & $say 404 @{ error = @{ code = 'ResourceNotFound'; message = 'not there' } }
}
function Get-AzAccessToken { [pscustomobject]@{ Token = 'x' } }
function Invoke-WebRequest {
    param($Method = 'GET', $Uri, $Authentication, $Token, $Headers, $Body, $ContentType, $TimeoutSec, [switch]$SkipHttpErrorCheck)
    $say = { param($Code, $Text = '', $Head = @{}) [pscustomobject]@{ StatusCode = $Code; Content = $Text; Headers = $Head; RawContentStream = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($Text)) } }
    if ($Uri -like 'https://graph.microsoft.com/v1.0/*') {
        $p = $Uri.Substring(32); $script:Graph.Add("$Method $p")
        if ($p -like '/me*') { return & $say 200 (@{ id = $me } | ConvertTo-Json) }
        if ($Method -eq 'GET') { return & $say 200 (@{ value = @($script:Apps) } | ConvertTo-Json -Depth 5) }
        if ($script:GraphCode) { return & $say $script:GraphCode '{"error":{"message":"Forbidden"}}' }
        if ($Method -eq 'PATCH') { $script:Patched = [Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json }; return & $say 204
    }
    if ($Uri -notlike "https://touchdownrec$sfx.blob.core.windows.net/policy-records[?]*comp=list*") { throw "Nobody pretends $Uri" }
    if ($script:NoRead) { return & $say 403 '' @{ 'x-ms-error-code' = 'AuthorizationFailure' } }
    if (-not @($script:Az.Keys -like "$rec/*policy-records/*roleAssignments/*").Count) { return & $say 403 '' @{ 'x-ms-error-code' = 'AuthorizationPermissionMismatch' } }
    $half = @(if ($Uri -like '*marker=*') { $script:Records | Select-Object -Skip 2 } else { $script:Records | Select-Object -First 2 }); $more = if ($Uri -notlike '*marker=*' -and $script:Records.Count -gt 2) { 'n&amp;1' }
    & $say 200 "$([char]0xFEFF)<?xml version=`"1.0`"?><EnumerationResults><Blobs>$(@($half | ForEach-Object { "<Blob><Name>$($_[0])</Name><Properties><Last-Modified>$($_[1])</Last-Modified></Properties></Blob>" }) -join '')</Blobs><NextMarker>$more</NextMarker></EnumerationResults>"
}
function Read-Host { param($Prompt) $script:Asked.Add($Prompt); if (-not $script:Answers.Count) { throw "Nobody answers: $Prompt" }; $script:Answers.Dequeue() }
function Start-Sleep { }

function Set-Azure {
    param([switch]$NoRecords)
    $script:Az = @{}; $script:Calls = [Collections.Generic.List[string]]::new(); $script:Graph = [Collections.Generic.List[string]]::new(); $script:Codes = @{}; $script:Asked = [Collections.Generic.List[string]]::new(); $script:Answers = [Collections.Generic.Queue[string]]::new()
    $script:NoRead = $false; $script:OnDelete = $null; $script:GraphCode = 0; $script:Patched = $null; $script:Apps = @(@{ id = 'app1'; displayName = 'Touchdown live view'; web = @{ redirectUris = @($address) } }, @{ id = 'app2'; displayName = 'Touchdown live view'; web = @{ redirectUris = @('https://somewhere.else/callback') } })
    $script:Records = @(); if (-not $NoRecords) { $script:Records = @(@('2026/12/TD-1.html', 'Tue, 01 Dec 2026 10:00:00 GMT'), @('2026/12/TD-1.json', 'Tue, 01 Dec 2026 10:00:00 GMT'), @('2026/12/TD-2.json', 'Fri, 04 Dec 2026 10:00:00 GMT')) }
    $script:Az[$rg] = @{ location = 'westeurope'; tags = @{ 'made-by' = 'Touchdown' } }
    foreach ($n in Get-TdRemoveName $sfx) { $script:Az["$rg/providers/$($n.Type)/$($n.Name)"] = @{ name = $n.Name; identity = @{ principalId = "$($n.Name)-id" }; properties = @{} } }
    $script:Az[$rec] = @{ properties = @{} }; foreach ($c in 'policy-records', 'touchdown-access', 'touchdown-config') { $script:Az["$rec/blobServices/default/containers/$c"] = @{ properties = @{} } }
    $script:Az["$rec/blobServices/default/containers/policy-records/immutabilityPolicies/default"] = @{ properties = @{ immutabilityPeriodSinceCreationInDays = 365; state = 'Unlocked' } }
    $script:Az["$rg/providers/Microsoft.Resources/deployments/touchdown"] = @{ properties = @{} }
    foreach ($r in @('r1', "Touchdown record writer $sfx"), @('r2', 'Our own helpdesk role')) { $script:Az["$rg/providers/Microsoft.Authorization/roleDefinitions/$($r[0])"] = @{ name = $r[0]; properties = @{ roleName = $r[1] } } }
    foreach ($r in @('a1', "$rec/blobServices/default/containers/policy-records", "touchdown-relay-$sfx-id", 'r1'), @('a2', "$rec/blobServices/default/containers/touchdown-config", $me, 'ba92'), @('a3', "$rec/blobServices/default/containers/policy-records", 'auditor', 'read'), @('a4', $rg, 'boss', 'owner')) {
        $id = "$($r[1])/providers/Microsoft.Authorization/roleAssignments/$($r[0])"; $script:Az[$id] = @{ id = $id; name = $r[0]; properties = @{ scope = $r[1]; principalId = $r[2]; roleDefinitionId = "/x/$($r[3])" } }
    }
}
$setup = { [pscustomobject]@{ Company = 'Contoso Ltd'; Group = $rg; Suffix = $sfx; Changed = $false } }
$run = { param([switch]$ListOnly) $script:S = & $setup; $script:Said = (& { try { $script:Got = Invoke-TdRemoval $script:S -ListOnly:$ListOnly } catch { $script:Got = $null; "THROWN $($_.Exception.Message)" } } *>&1 | ForEach-Object { if ($_ -is [Management.Automation.WarningRecord]) { "WARNING: $_" } else { "$_" } }) -join "`n"; $script:Said }
$deleted = { @($script:Calls -like 'DELETE *' | Where-Object { $_ -notlike '*/roleAssignments/*' }) }

Describe 'Removing Touchdown' {
    It 'knows everything the template makes' {
        $t = Get-Content "$root\Azure\azuredeploy.json" -Raw | ConvertFrom-Json -AsHashtable; $made = @($t.resources | Where-Object { @($_.type -split '/').Count -eq 2 -and $_.type -notlike 'Microsoft.Authorization/*' -and $_.type -ne 'Microsoft.Insights/diagnosticSettings' } | ForEach-Object type | Sort-Object -Unique); $known = @((Get-TdRemoveName $sfx).Type | Sort-Object -Unique)
        Assert-Equal ($known -join ',') ($made -join ','); foreach ($r in $t.resources | Where-Object type -eq 'Microsoft.Authorization/roleDefinitions') { $n = $r.properties.roleName; Assert-True ((Get-Content "$root\Azure\Touchdown.Remove.ps1" -Raw).Contains([regex]::Match($n, 'Touchdown [a-z ]+').Value)) $n }
    }
    It 'says what goes and what stays, and why, and changes nothing with -ListOnly' {
        Set-Azure; $n = $script:Az.Count; $t = & $run -ListOnly; Assert-Equal $script:Got $false; Assert-True ($t -match 'Policy records: 2\. They are the proof.*until 2027-12-04' -and $t -match "touchdown-relay-${sfx}: the relay" -and $t -match 'Nothing was changed' -and $t -notmatch 'THROWN|WARNING') $t
        Assert-True ($t -match 'vault for 30 days' -and $t -match 'log can be brought back for 14 days' -and $t -match 'Exchange') $t; Assert-Equal (& $deleted).Count 0; Assert-Equal $script:Az.Count $n 'the right to count the records is gone again'; Assert-Equal @($script:Graph -notlike 'GET *').Count 0; Assert-Equal $script:Asked.Count 0
    }
    It 'needs the work in Intune and the exact name of the company' {
        Set-Azure; $script:Answers.Enqueue('n'); $t = & $run; Assert-True ($t -match 'Do that first') $t
        foreach ($a in '', 'yes', 'Contoso') { Set-Azure; $script:Answers.Enqueue('y'); $script:Answers.Enqueue($a); $t = & $run; Assert-True ($t -match 'not the name of the company. Nothing was changed') $t; Assert-Equal $script:Got $false; Assert-Equal (& $deleted).Count 0; Assert-Equal $script:S.Changed $false; Assert-True ($script:Asked[-1] -match 'cannot be undone.*Contoso Ltd') }
    }
    $yes = { $script:Answers.Enqueue('y'); $script:Answers.Enqueue(' Contoso Ltd ') }
    It 'removes everything it made, keeps the records, and leaves the rest alone' {
        Set-Azure; $script:Az["$rg/providers/Microsoft.Web/sites/our-own-site"] = @{ properties = @{} }; . $yes; $t = & $run; Assert-Equal $script:Got $true $t; Assert-True ($t -match 'not from Touchdown: our-own-site' -and $t -notmatch 'WARNING|THROWN') $t; Assert-Equal $script:S.Changed $true
        Assert-Equal ((@($script:Az.Keys) -replace [regex]::Escape($rg), '' | ForEach-Object { ($_ -split '/')[-1] } | Sort-Object) -join ',') ",a3,a4,default,our-own-site,policy-records,r2,touchdownrec$sfx" $t
        Assert-Equal @($script:Calls -match '^DELETE .*policy-records$|^DELETE .*immutabilityPolicies').Count 0; Assert-Equal @($script:Calls -like 'DELETE */diagnosticSettings/to-logs').Count 2; Assert-Equal "$(@($script:Graph -like 'DELETE *'))" 'DELETE /applications/app1' 'not the app of somebody else'
    }
    It 'also removes the records account and its own resource group when there is nothing to keep' {
        Set-Azure -NoRecords; . $yes; $t = & $run; Assert-Equal $script:Got $true $t; Assert-True ($script:Calls -contains "DELETE $rec"); Assert-Equal $script:Calls[-1] "DELETE $rg"; Assert-True ($t -match 'There are no policy records in it') $t
        Set-Azure -NoRecords; $script:Az[$rg].tags = @{}; . $yes; [void](& $run); Assert-True ($script:Calls -notcontains "DELETE $rg") 'a group that somebody else made stays'
    }
    It 'keeps the records account when it cannot count, or when a record came in meanwhile' {
        Set-Azure -NoRecords; $script:NoRead = $true; . $yes; $t = & $run; Assert-True ($t -match 'could not be read, so nobody knows') $t; Assert-True ($script:Calls -notcontains "DELETE $rec" -and $script:Calls -notcontains "DELETE $rg") $t
        Set-Azure -NoRecords; $script:OnDelete = { param($at) if ($at -like '*touchdown-relay-*') { $script:Records = , @('2026/12/TD-9.json', 'Fri, 04 Dec 2026 10:00:00 GMT') } }; . $yes; $t = & $run; Assert-True ($t -match 'A policy record came in after') $t; Assert-Equal $script:Got $false; Assert-True ($script:Calls -notcontains "DELETE $rec" -and $script:Calls -notcontains "DELETE $rg") $t
    }
    It 'goes on after a problem, says what is left, and finishes the next time' {
        Set-Azure; $script:Codes["DELETE */touchdown-plan"] = 409; $script:GraphCode = 403; . $yes; $t = & $run; Assert-Equal $script:Got $false; Assert-True ($t -match 'Not everything is gone' -and $t -match 'touchdown-plan: Azure said no \(HTTP 409\)' -and $t -match 'Cloud Application Administrator') $t; Assert-True ($script:Calls -contains "DELETE $rg/providers/Microsoft.KeyVault/vaults/touchdown-$sfx")
        $script:Codes.Clear(); $script:GraphCode = 0; . $yes; Assert-Equal (& { [void](& $run); $script:Got }) $true $script:Said
    }
    It 'leaves a mark while it is not finished, and keeps the group until Entra is done too' {
        Set-Azure -NoRecords; $script:GraphCode = 403; . $yes; $t = & $run; Assert-Equal $script:Got $false; Assert-True ($script:Calls -notcontains "DELETE $rg") $t; Assert-Equal $script:Az[$rg].tags['touchdown-setup'] 'removing'
        $script:GraphCode = 0; . $yes; [void](& $run); Assert-Equal $script:Got $true $script:Said; Assert-Equal $script:Calls[-1] "DELETE $rg"
        Set-Azure; . $yes; [void](& $run); Assert-Equal $script:Got $true $script:Said; Assert-Equal ($script:Az[$rg].tags.Keys -join ',') 'made-by' 'the group stays with the records, without the mark'
        Set-Azure -NoRecords; $script:Az = @{ $rg = @{ tags = @{ 'made-by' = 'Touchdown'; 'touchdown-setup' = 'removing' } } }; $script:Apps = @(); . $yes; [void](& $run); Assert-Equal $script:Calls[-1] "DELETE $rg" 'only the empty group was left'
    }
    It 'takes an own name, its certificate and its address along, and says which DNS records to delete' {
        $cert = "touchdown-live-$sfx-touchdown.contoso.example"; Set-Azure; $script:Az["$rg/providers/Microsoft.Web/certificates/$cert"] = @{ name = $cert; properties = @{} }; $script:Apps[0].web.redirectUris = @($address, 'https://touchdown.contoso.example/.auth/login/aad/callback'); . $yes; $t = & $run; Assert-Equal $script:Got $true $t
        Assert-True ($t -match 'DNS records of touchdown\.contoso\.example: the CNAME, and the TXT asuid\.touchdown\.contoso\.example') $t; $c = @(& $deleted); $at = { param($like) $i = 0; foreach ($x in $c) { if ($x -like $like) { return $i }; $i++ }; -1 }
        Assert-True ((& $at "*sites/touchdown-live-$sfx") -lt (& $at "*certificates/$cert") -and (& $at "*certificates/$cert") -lt (& $at '*serverfarms/touchdown-plan')) ($c -join "`n"); Assert-Equal "$(@($script:Graph -like 'DELETE *'))" 'DELETE /applications/app1'
    }
    It 'stops before anything changes when there is a delete lock' {
        Set-Azure; $l = "$rec/blobServices/default/containers/policy-records/providers/Microsoft.Authorization/locks"; $script:Az[$l] = @{ value = @(@{ id = "$l/touchdown-records"; name = 'touchdown-records'; properties = @{ level = 'CanNotDelete' } }) }; . $yes; $t = & $run; Assert-Equal $script:Got $false; Assert-True ($t -match 'delete lock on the policy records.*-RecordsLock:\$false') $t; Assert-Equal (& $deleted).Count 0
    }
    It 'only takes its own address out of a sign-in app that others use' {
        Set-Azure; $script:Apps[0].web.redirectUris = @($address, 'https://other/callback'); . $yes; $t = & $run; Assert-True ($t -match 'The app stays') $t; Assert-Equal "$($script:Patched.web.redirectUris)" 'https://other/callback'; Assert-Equal @($script:Graph -like 'DELETE *').Count 0
    }
    It 'stops in a group with other names, and says so when nothing is there' {
        Assert-Throws { Get-TdRemovePlan -Group $rg -Suffix 'deadbeef' } '*do not belong to a Touchdown*Nothing was changed*'; Set-Azure; $script:Az = @{ $rg = @{} }; $script:Apps = @(); $t = & $run; Assert-True ($t -match 'There is nothing of Touchdown in rg-touchdown') $t; Assert-Equal $script:Got $true
    }
    It 'can be started by itself, and does nothing when it is only loaded' {
        function Get-AzContext { [pscustomobject]@{ Tenant = @{ Id = $me }; Subscription = @{ Id = $subId }; Account = @{ Id = 'sam@contoso.com' } } }
        Set-Azure; $script:Az['/tenants'] = @{ value = @(@{ tenantId = $me; displayName = 'Contoso Ltd' }) }; $t = (Start-TdRemovalByHand -TenantId $me -SubscriptionId $subId -ListOnly 6>&1 | Out-String); Assert-True ($t -match 'Remove Touchdown from Contoso Ltd' -and $t -match 'Nothing was changed') $t; Assert-Equal (& $deleted).Count 0
        Set-Azure; . "$root\Azure\Touchdown.Remove.ps1"; Assert-Equal $script:Calls.Count 0
    }
}
