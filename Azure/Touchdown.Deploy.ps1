<#
  Touchdown.Deploy.ps1
  The parts of Deploy-TouchdownRelay.ps1 that decide something, so they can be tested without Azure. Loaded by that script.
#>
function Invoke-Arm {
    param([string]$Method, [string]$Path, $Body, [int[]]$Allow = @())
    $a = @{ Method = $Method; Path = $Path }
    if ($null -ne $Body) { $a.Payload = $Body | ConvertTo-Json -Depth 60 -Compress }
    $r = Invoke-AzRestMethod @a
    if ($r.StatusCode -ge 400 -and $r.StatusCode -notin $Allow) { throw "Azure said no ($($r.StatusCode)): $($r.Content)" }
    [pscustomobject]@{ Code = $r.StatusCode; Data = $(if ($r.Content) { $r.Content | ConvertFrom-Json -Depth 60 }) }
}

# ---------------------------------------------------------------- settings that must survive a second run
function Get-TdArmThing {
    <# One thing in Azure, or nothing when it is not there. Any other problem stops the script: guessing could shorten how long records are protected. #>
    param([string]$Path, [string]$Method = 'GET')
    $r = Invoke-Arm $Method $Path -Allow 404, 409
    if ($r.Code -eq 409 -and $r.Data.error.code -ne 'MissingSubscriptionRegistration') { throw "Azure said no (409): $($r.Data.error.message)" }      # that one means a new subscription, so nothing is there
    if ($r.Code -lt 400) { $r.Data }
}

function Get-TdArmProperty { param([string]$Path, [string]$Method = 'GET') (Get-TdArmThing $Path $Method).properties }

function Get-TdArmList {
    <# Everything in a list, also when Azure gives it in parts. #>
    param([string]$Path)
    while ($Path) { $d = Get-TdArmThing $Path; foreach ($x in $d.value) { $x }; $Path = ([uri]$d.nextLink).PathAndQuery }
}

function Get-TdStorageSetting {
    <# How one storage account is set up now, as far as the template would change it back. #>
    param([Parameter(Mandatory)][string]$Path)
    $a = Get-TdArmThing "${Path}?api-version=2023-05-01"; if (-not $a) { return }
    @{ sku = [string]$a.sku.name; publicNetworkAccess = [string]($a.properties.publicNetworkAccess ?? 'Enabled'); networkAcls = $a.properties.networkAcls ?? @{ bypass = 'AzureServices'; defaultAction = 'Allow'; ipRules = @(); virtualNetworkRules = @() } }
}

function Get-TdWorkspaceSetting {
    <# The same for the log workspace. #>
    param([Parameter(Mandatory)][string]$Path)
    $p = Get-TdArmProperty "${Path}?api-version=2022-10-01"; if (-not $p) { return }
    $out = @{ sku = @{ name = [string]$p.sku.name }; retentionInDays = [int]$p.retentionInDays; features = @{} }
    if ($p.sku.capacityReservationLevel) { $out.sku.capacityReservationLevel = [int]$p.sku.capacityReservationLevel }
    if ($p.workspaceCapping.dailyQuotaGb -gt 0) { $gb = $p.workspaceCapping.dailyQuotaGb; $out.workspaceCapping = @{ dailyQuotaGb = $(if ($gb -eq [Math]::Floor($gb)) { [int]$gb } else { $gb }) } }
    foreach ($k in 'publicNetworkAccessForIngestion', 'publicNetworkAccessForQuery') { if ($p.$k) { $out[$k] = [string]$p.$k } }
    foreach ($k in 'enableLogAccessUsingOnlyResourcePermissions', 'disableLocalAuth') { if ($null -ne $p.features.$k) { $out.features[$k] = [bool]$p.features.$k } }
    $out
}

function Get-TdDeploySetting {
    <# What an earlier run, or a person since then, has set. Only reads. Empty for what is not there. #>
    param([Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][string]$Suffix)
    $rule  = Get-TdArmProperty "$Group/providers/Microsoft.Storage/storageAccounts/touchdownrec$Suffix/blobServices/default/containers/policy-records/immutabilityPolicies/default?api-version=2023-05-01"
    $app   = Get-TdArmProperty "$Group/providers/Microsoft.Web/sites/touchdown-relay-$Suffix/config/appsettings/list?api-version=2023-12-01" -Method POST      # Azure wants a POST to show settings
    $push  = Invoke-Arm GET "$Group/providers/Microsoft.SignalRService/signalR/touchdown-signalr-${Suffix}?api-version=2023-02-01" -Allow 400, 404, 409      # 400 and 409: never used in this subscription
    $table = Get-TdArmProperty "$Group/providers/Microsoft.OperationalInsights/workspaces/touchdown-logs/tables/TouchdownEvents_CL?api-version=2022-10-01"
    $plan  = Get-TdArmThing "$Group/providers/Microsoft.Web/serverfarms/touchdown-plan?api-version=2023-12-01"
    @{
        intuneCa = [string]$app.TOUCHDOWN_INTUNE_CA; planSku = [string]$plan.sku.name; planCapacity = [int]$plan.sku.capacity
        workspaceSettings = Get-TdWorkspaceSetting "$Group/providers/Microsoft.OperationalInsights/workspaces/touchdown-logs"
        storageSettings = Get-TdStorageSetting "$Group/providers/Microsoft.Storage/storageAccounts/touchdown$Suffix"; recordsSettings = Get-TdStorageSetting "$Group/providers/Microsoft.Storage/storageAccounts/touchdownrec$Suffix"
        timeZone = [string]$app.TOUCHDOWN_TIMEZONE; runDays = $app.TOUCHDOWN_RUN_DAYS -as [int]; recordRetentionDays = [int]$rule.immutabilityPeriodSinceCreationInDays
        retentionDays = [int]$table.retentionInDays; totalRetentionDays = [int]$table.totalRetentionInDays
        reportHour = [string]$app.TOUCHDOWN_REPORT_HOUR; reportWhenQuiet = [string]$app.TOUCHDOWN_REPORT_QUIET -eq 'true'; imagedAtOff = [string]$app.TOUCHDOWN_LOCATION -eq 'off'
        liveUpdates = [bool]$app.TOUCHDOWN_SIGNALR; liveUpdatesSku = [string]$(if ($push.Code -eq 200) { $push.Data.sku.name }); liveUpdatesUnits = [int]$(if ($push.Code -eq 200) { $push.Data.sku.capacity })
    }
}

function Resolve-TdTimeZone {
    <# The time zone by the name that works everywhere, or an error in plain words. A wrong one would put wrong times on every message and record. #>
    param([Parameter(Mandatory)][string]$Name)
    $tz = $null; $iana = ''
    if (-not [TimeZoneInfo]::TryFindSystemTimeZoneById($Name, [ref]$tz)) { throw "The time zone '$Name' is not known. Nothing was changed. Use a name like America/Chicago or Europe/Paris, with the same capitals, after -TimeZone." }
    if (-not $tz.HasIanaId -and [TimeZoneInfo]::TryConvertWindowsIdToIanaId($tz.Id, [ref]$iana)) { $iana } else { $tz.Id }
}

function Select-TdDeploySetting {
    <# What was asked for, else what is there now, else the default for a first run. #>
    param([Parameter(Mandatory)][hashtable]$Now, [hashtable]$Given = @{}, [switch]$ShortenRecordRetention)
    $days = if ($Given.RecordRetentionDays) { [int]$Given.RecordRetentionDays } elseif ($Now.recordRetentionDays) { $Now.recordRetentionDays } else { 365 }
    if ($days -lt $Now.recordRetentionDays -and -not $ShortenRecordRetention) {
        throw "Policy records are protected for $($Now.recordRetentionDays) days now. $days days is shorter, so nothing was changed. Add -ShortenRecordRetention if you are sure."
    }
    $out = @{ recordRetentionDays = $days; timeZone = $(if ($Given.TimeZone) { $Given.TimeZone } elseif ($Now.timeZone) { $Now.timeZone } else { 'America/Chicago' }) }
    $out.timeZone = Resolve-TdTimeZone $out.timeZone
    if ($Given.RunDays) { $out.runDays = [int]$Given.RunDays } elseif ($Now.runDays -ge 7 -and $Now.runDays -le 3650) { $out.runDays = $Now.runDays }      # left out otherwise, and the template has the default
    if ($Given.ContainsKey('ReportHour')) { $out.reportHour = [int]$Given.ReportHour } elseif ($Now.reportHour -match '\A([01]?[0-9]|2[0-3])\z') { $out.reportHour = [int]$Now.reportHour }      # 0 is midnight, so it counts
    if ($(if ($Given.ContainsKey('ReportWhenQuiet')) { $Given.ReportWhenQuiet } else { $Now.reportWhenQuiet })) { $out.reportWhenQuiet = $true }
    if ($(if ($Given.ContainsKey('ImagedAt')) { -not $Given.ImagedAt } else { $Now.imagedAtOff })) { $out.imagedAt = $false }          # on unless somebody turned it off
    # Instant updates stay on once they are on. -LiveUpdates:$false turns them off.
    if ($(if ($Given.ContainsKey('LiveUpdates')) { $Given.LiveUpdates } else { $Now.liveUpdates })) {
        $out.liveUpdates = $true; $out.liveUpdatesSku = $(if ($Given.LiveUpdatesSku) { $Given.LiveUpdatesSku } elseif ($Now.liveUpdatesSku) { $Now.liveUpdatesSku } else { 'Free_F1' })
        if ($out.liveUpdatesSku -notin 'Free_F1', 'Standard_S1') { throw "SignalR has the size $($out.liveUpdatesSku) now, which this script does not know. Nothing was changed. Add -LiveUpdatesSku Standard_S1 or Free_F1 to change it." }
        if ($out.liveUpdatesSku -eq 'Standard_S1' -and $Now.liveUpdatesSku -eq 'Standard_S1' -and $Now.liveUpdatesUnits -gt 1) { $out.liveUpdatesUnits = $Now.liveUpdatesUnits }
    }
    foreach ($k in 'retentionDays', 'totalRetentionDays', 'planCapacity') { if ($Now[$k] -gt 0) { $out[$k] = $Now[$k] } }      # the log and the server. Left out the first time, and the template has the default
    foreach ($k in 'planSku', 'workspaceSettings', 'storageSettings', 'recordsSettings') { if ($Now[$k]) { $out[$k] = $Now[$k] } }
    $out
}

function Get-TdKeptText {
    <# What stays the way it is in Azure, in words. Nothing on a first run. #>
    param([Parameter(Mandatory)][hashtable]$Keep)
    if ($w = $Keep.workspaceSettings) { "Log workspace: $($w.retentionInDays) days, $($w.sku.name)$(if ($w.workspaceCapping) { ", at most $($w.workspaceCapping.dailyQuotaGb) GB a day" })" }
    if ($Keep.retentionDays) { "Touchdown's own log: $($Keep.retentionDays) days, and $($Keep.totalRetentionDays) with the archive" }
    foreach ($s in @('Storage', $Keep.storageSettings), @('Records storage', $Keep.recordsSettings)) { if ($s[1]) { "$($s[0]): $($s[1].sku), $(if ($s[1].publicNetworkAccess -ne 'Enabled' -or $s[1].networkAcls.defaultAction -eq 'Deny') { 'with your network limits' } else { 'no network limits' })" } }
    if ($Keep.planSku) { "Server: $($Keep.planSku)$(if ($Keep.planCapacity -gt 1) { ", $($Keep.planCapacity) of them" })" }
}

function Join-TdIntuneCa {
    <# The certificates from the file, plus the ones the relay trusts already. Without those, computers with another issuer would be refused after a second run. Extra: the ones that are not in the file. #>
    param([Parameter(Mandatory)][string]$Pem, [string]$Saved, [switch]$OnlyFile)
    $new = [Security.Cryptography.X509Certificates.X509Certificate2Collection]::new(); $new.ImportFromPem($Pem)
    $old = [Security.Cryptography.X509Certificates.X509Certificate2Collection]::new(); $bad = $false
    if ($Saved) { try { $old.ImportFromPem([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Saved))) } catch { $bad = $true }; if (-not $old.Count) { $bad = $true } }
    $extra = @($old | Where-Object Thumbprint -notin @($new.Thumbprint) | Sort-Object Thumbprint -Unique)
    $all = if ($OnlyFile -or -not $extra.Count) { $Pem } else { (@($Pem.TrimEnd()) + @($extra | ForEach-Object { $_.ExportCertificatePem() }) -join "`n") + "`n" }
    [pscustomobject]@{ Pem = $all; Extra = $extra; Damaged = $bad }
}

# ---------------------------------------------------------------- where it is
function Get-TdPlace {
    <# Name and region of everything of Touchdown that is in the resource group. #>
    param([Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][string]$Suffix)
    $ours = 'touchdown-plan', 'touchdown-logs', 'touchdown-events', "touchdown$Suffix", "touchdownrec$Suffix", "touchdown-$Suffix", "touchdown-relay-$Suffix", "touchdown-live-$Suffix", "touchdown-signalr-$Suffix"
    foreach ($x in Get-TdArmList "$Group/resources?api-version=2021-04-01") { if ($x.name -in $ours) { [pscustomobject]@{ Name = $x.name; Region = ("$($x.location)" -replace '\s').ToLowerInvariant() } } }
}

function Select-TdRegion {
    <# The region Touchdown is in already, else the one asked for, else southcentralus. Azure cannot move these things. #>
    param([object[]]$There, [string]$Given)
    $want = ($Given -replace '\s').ToLowerInvariant(); $in = @($There | Where-Object { $_ } | Group-Object Region | Sort-Object Count -Descending)
    if ($in.Count -gt 1) { throw "Touchdown has to be in one region, but it is in $($in.Count). Most of it is in $($in[0].Name). Somewhere else: $(($in | Select-Object -Skip 1 | ForEach-Object { $_.Group } | ForEach-Object { "$($_.Name) in $($_.Region)" }) -join ', '). Nothing was changed. Look in the Azure portal at what is in the wrong region and whether you still need it, and remove it there. Then run this again." }
    if (-not $in.Count) { return $(if ($want) { $want } else { 'southcentralus' }) }
    if ($want -and $want -ne $in[0].Name) { throw "Touchdown is in $($in[0].Name) already, and Azure cannot move it to $want. Nothing was changed. Leave out -Location to update it where it is. For a second Touchdown in $want, also give another -ResourceGroup." }
    $in[0].Name
}

# ---------------------------------------------------------------- a Key Vault that was deleted
function Get-TdDeletedVault {
    <# The deleted vault that still holds the name, or nothing. #>
    param([Parameter(Mandatory)][string]$Subscription, [Parameter(Mandatory)][string]$Name)
    try { Get-TdArmList "$Subscription/providers/Microsoft.KeyVault/deletedVaults?api-version=2023-07-01" | Where-Object name -eq $Name | Select-Object -First 1 }
    catch { if ($_.Exception.Message -notlike '*(403)*') { throw }; Write-Warning "You may not see deleted Key Vaults in this subscription. If the build says the name $Name is taken, ask an Owner of the subscription to look under Key vaults, Manage deleted vaults." }
}

function Confirm-TdVaultReturn {
    <# Asks before a deleted vault is brought back. Stops on no, because a new one cannot have the same name. #>
    param([Parameter(Mandatory)]$Vault)
    $day = { param($d) ([DateTime]$d).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) }; $until = & $day $Vault.properties.scheduledPurgeDate
    Write-Host "  The Key Vault $($Vault.name) was deleted on $(& $day $Vault.properties.deletionDate). Azure keeps it and its name until $until, so a new one cannot be made before that."
    if ((Read-Host 'Bring it back, with the alert links that were in it? (Y or N)') -match '^\s*y') { return }
    throw "The Key Vault $($Vault.name) is still deleted. Nothing was changed. $(if ($Vault.properties.purgeProtectionEnabled) { "It is protected, so the name only comes free on $until. Until then, run this again and say Y." } else { 'Run this again and say Y, or first remove it for good in the Azure portal: Key vaults, Manage deleted vaults, Purge. That cannot be undone.' }) Another -ResourceGroup also works, because it gets other names."
}

function Restore-TdVault {
    param([Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)]$Vault, [Parameter(Mandatory)][string]$Tenant, [int]$Tries = 24, [int]$Seconds = 5)
    $path = "$Group/providers/Microsoft.KeyVault/vaults/$($Vault.name)?api-version=2023-07-01"
    [void](Invoke-Arm PUT $path @{ location = $Vault.properties.location; properties = @{ tenantId = $Tenant; sku = @{ family = 'A'; name = 'standard' }; createMode = 'recover' } })
    for ($n = 1; (Get-TdArmProperty $path).provisioningState -ne 'Succeeded'; $n++) { if ($n -ge $Tries) { throw "Azure is still bringing back $($Vault.name). Run this again in a few minutes." }; Start-Sleep $Seconds }
}

# ---------------------------------------------------------------- who may do what in Azure
function Expand-TdCopy {
    <# A template entry with "copy" as separate entries, which mean the same. #>
    param([Parameter(Mandatory)]$Template, [Parameter(Mandatory)]$Entry)
    if (-not $Entry.copy) { return $Entry }
    $json = $Entry | ConvertTo-Json -Depth 40; $list = [regex]::Match($Entry.copy.count, "variables\('(\w+)'\)").Groups[1].Value
    foreach ($item in $Template.variables[$list]) {
        $one = [regex]::Replace($json, "variables\('$list'\)\[copyIndex\(\)\]\.(\w+)", { $v = [string]$item[$args[0].Groups[1].Value]; if ($v.StartsWith('[')) { $v.Substring(1, $v.Length - 2) } else { "'$v'" } }) | ConvertFrom-Json -Depth 40 -AsHashtable
        $one.Remove('copy'); $one
    }
}

function Get-TdLiteral {
    <# The fixed texts in a template expression, with its variables filled in. Joined, they are what concat gives. #>
    param([Parameter(Mandatory)]$Template, [Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][string]$Suffix)
    while ($Text -match "variables\('\w+'\)") { $Text = [regex]::Replace($Text, "variables\('(\w+)'\)", { $v = [string]$Template.variables[$args[0].Groups[1].Value]; if ($v.StartsWith('[')) { $v.Substring(1, $v.Length - 2) } else { "'$v'" } }) }
    [regex]::Matches($Text.Replace("parameters('suffix')", "'$Suffix'"), "'([^']*)'") | ForEach-Object { $_.Groups[1].Value }
}

function Set-TdRoleAssignment {
    <# Gets the role assignments in the template ready for what is in Azure now. Azure refuses a second one for the same person, role and place, and never gives an old name to a new identity.
       So one that is there already, with whatever name, is left out. It has to be exactly the same: person or app, role and place, and no condition.
       The others keep their usual name on a first run. After that they get a new name, because the usual one can belong to an app that was removed since. Old: what is left over from such an app. #>
    param([Parameter(Mandatory)]$Template, [Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][string]$Suffix, [Parameter(Mandatory)][string]$Deployer, [switch]$LiveUpdates)
    $id = @{ deployer = $Deployer }; foreach ($a in 'relay', 'live') { $id[$a] = [string](Get-TdArmThing "$Group/providers/Microsoft.Web/sites/touchdown-$a-${Suffix}?api-version=2023-12-01").identity.principalId }
    $custom = @{}; foreach ($r in Get-TdArmList "$Group/providers/Microsoft.Authorization/roleDefinitions?api-version=2022-04-01&`$filter=type eq 'CustomRole'") { $custom[[string]$r.properties.roleName] = $r.name }
    $role = @{}; foreach ($r in $Template.resources | Where-Object type -eq 'Microsoft.Authorization/roleDefinitions' | ForEach-Object { Expand-TdCopy $Template $_ }) { $role[@(Get-TdLiteral $Template $r.name $Suffix)[-1]] = $custom[@(Get-TdLiteral $Template $r.properties.roleName $Suffix) -join ''] }
    $want = @(foreach ($r in $Template.resources | Where-Object type -eq 'Microsoft.Authorization/roleAssignments' | ForEach-Object { Expand-TdCopy $Template $_ }) {
        if ($r.condition -and -not $LiveUpdates) { continue }
        $name = @(Get-TdLiteral $Template $r.properties.roleDefinitionId $Suffix)[-1]          # the ID of a role of Azure, or the short name of one of our own
        [pscustomobject]@{ Entry = $r; Who = $(if ($r.properties.principalId -match "variables\('(relay|live)'\)") { $Matches[1] } else { 'deployer' }); Place = "$Group/providers/$(@(Get-TdLiteral $Template $r.scope $Suffix) -join '')"; Role = $(if ($role.ContainsKey($name)) { $role[$name] } else { $name }) }
    })
    $now = @(foreach ($p in $want.Place | Select-Object -Unique) { Get-TdArmList "$p/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01&`$filter=atScope()" | Where-Object { $_.properties.scope -eq $p } })
    $there = 0; $old = @{}
    $add = @(foreach ($w in $want) {
        $like = @($now | Where-Object { $w.Role -and $_.properties.scope -eq $w.Place -and "$($_.properties.roleDefinitionId)" -like "*/$($w.Role)" })
        foreach ($x in $like) { if ($x.properties.principalType -eq 'ServicePrincipal' -and $x.properties.principalId -notin $id.Values) { $old[[string]$x.id] = $w.Who } }
        if ($id[$w.Who] -and @($like | Where-Object { $_.properties.principalId -eq $id[$w.Who] -and -not $_.properties.condition }).Count) { $there++; continue }
        if ($now.Count -and $w.Who -ne 'deployer') { $w.Entry.name = [guid]::NewGuid().ToString() }          # the name of one for a person has the person in it already
        $w.Entry
    })
    $Template.resources = @($Template.resources | Where-Object type -ne 'Microsoft.Authorization/roleAssignments') + $add
    [pscustomobject]@{ There = $there; Added = $add.Count; Old = $old.Count; OldRelay = @($old.Values) -contains 'relay' }
}

# ---------------------------------------------------------------- signing in
function Connect-TdAzure {
    <# Signs in to Azure, in the company that was asked for. Gives back who and where. Again: also when someone is signed in already. #>
    param([string]$Tenant, [switch]$Again)
    $c = Get-AzContext
    if ($Again -or -not $c -or ($Tenant -and "$($c.Tenant.Id)" -ne $Tenant)) { $a = @{}; if ($Tenant) { $a.Tenant = $Tenant }; Connect-AzAccount @a | Out-Null; $c = Get-AzContext }
    if ($Tenant -and "$($c.Tenant.Id)" -ne $Tenant) { throw "You signed in to another company ($($c.Tenant.Id)). Nothing was changed." }
    $c
}

function Get-TdCompanyText {
    <# The name of a company, or its ID when Azure does not say. #>
    param([Parameter(Mandatory)][string]$Tenant)
    $t = try { Get-TdArmList '/tenants?api-version=2021-04-01' | Where-Object tenantId -eq $Tenant | Select-Object -First 1 } catch { }
    if ($t.displayName) { "$($t.displayName)$(if ($t.defaultDomain) { " ($($t.defaultDomain))" })" } else { $Tenant }
}

function Assert-TdSameAccount {
    <# Azure and Entra have a sign-in each. They must be the same person in the same company, because the one from Entra gets the rights in Azure. #>
    param([Parameter(Mandatory)][string]$Tenant, [string]$GraphTenant, [Parameter(Mandatory)]$Me)
    $fix = 'Nothing was changed. Run Disconnect-MgGraph and Disconnect-AzAccount, then run this again and choose the same account both times.'
    if ($GraphTenant -ne $Tenant) { throw "Azure is signed in to one company ($Tenant) and Entra to another ($GraphTenant). $fix" }
    $r = Invoke-AzRestMethod -Method GET -Uri 'https://graph.microsoft.com/v1.0/me?$select=id,userPrincipalName'
    if ($r.StatusCode -ne 200) { throw "Could not see which person is signed in to Azure (HTTP $($r.StatusCode)). This script needs a person, not an app. $fix" }
    $az = $r.Content | ConvertFrom-Json
    if ($az.id -ne $Me.id) { throw "Azure is signed in as $($az.userPrincipalName) and Entra as $($Me.userPrincipalName). $fix" }
}

function Register-TdProvider {
    <# Asks Azure to switch on the services Touchdown needs that are still off, and waits until it has. A new subscription takes a minute or two. #>
    param([Parameter(Mandatory)][string]$Subscription, [Parameter(Mandatory)][string[]]$Name, [int]$Tries = 36, [int]$Seconds = 5)
    $state = { param($p) (Invoke-Arm GET "$Subscription/providers/${p}?api-version=2021-04-01").Data.registrationState }
    $off = @(foreach ($p in $Name) { $s = & $state $p; if ($s -ne 'Registered') { $p; if ($s -ne 'Registering') { [void](Invoke-Arm POST "$Subscription/providers/$p/register?api-version=2021-04-01") } } })
    foreach ($p in $off) {
        for ($n = 1; (& $state $p) -ne 'Registered'; $n++) {
            if ($n -ge $Tries) { throw "Azure is still switching on $p. Run this again in a few minutes." }
            Start-Sleep $Seconds
        }
    }
}

# ---------------------------------------------------------------- did the code arrive
function Wait-TdFunctionList {
    <# Azure can keep its old list of functions after an upload, and then the new ones never run. Gives back the ones still missing after about a minute, or nothing. #>
    param([Parameter(Mandatory)][string]$Site, [Parameter(Mandatory)][string]$Folder, [int]$Tries = 6, [int]$Seconds = 10)
    $want = @(Get-ChildItem -LiteralPath $Folder -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'function.json') } | ForEach-Object Name)
    for ($n = 1; ; $n++) {
        $have = @(try { (Invoke-Arm GET "$Site/functions?api-version=2023-12-01").Data.value | ForEach-Object { ($_.name -split '/')[-1] } } catch { })      # no answer yet counts as not listed
        $missing = @($want | Where-Object { $_ -notin $have })
        if (-not $missing.Count -or $n -ge $Tries) { return $missing }
        Start-Sleep $Seconds
        try { [void](Invoke-Arm POST "$Site/syncfunctiontriggers?api-version=2023-12-01") } catch { }              # the list above is what counts
    }
}

# ---------------------------------------------------------------- the rules for a checklist
function Copy-TdClientRule {
    <# Puts the code computers use to check a checklist next to the live page's own code, so the builder refuses exactly what a computer would. #>
    param([Parameter(Mandatory)][string]$Client, [Parameter(Mandatory)][string]$Module)
    $to = Join-Path $Module 'Client'; [void](New-Item -ItemType Directory $to -Force)
    foreach ($f in 'Touchdown.Checks.ps1', 'Touchdown.Config.ps1', 'touchdown.schema.json') { Copy-Item -LiteralPath (Join-Path $Client $f) $to }
    $own = Join-Path $Client 'Checks'; if (Test-Path -LiteralPath $own) { Copy-Item -LiteralPath $own $to -Recurse }      # your own check scripts. They never run there, but a checklist may only name one that exists
}

# ---------------------------------------------------------------- who is an admin
function Invoke-TdConfigFile {
    <# One request to the container with the checklist, as the person running the script. #>
    param([Parameter(Mandatory)][string]$StorageName, [Parameter(Mandatory)][securestring]$Token, [Parameter(Mandatory)][string]$Name, [hashtable]$Header = @{}, $Body)
    $a = @{ Method = 'Get'; Uri = "https://$StorageName.blob.core.windows.net/touchdown-config/$Name"; Authentication = 'Bearer'; Token = $Token; SkipHttpErrorCheck = $true; Headers = @{ 'x-ms-version' = '2020-12-06' } + $Header }
    if ($null -ne $Body) { $a.Method = 'Put'; $a.Body = [byte[]]$Body; $a.ContentType = 'application/json; charset=utf-8'; $a.Headers['x-ms-blob-type'] = 'BlockBlob' }
    Invoke-WebRequest @a
}

function Add-TdAdminEntry {
    <# The list with this person as an admin. Lines about somebody else stay as they are. Changed is false when there was nothing to do. #>
    param($Access, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][guid]$Id)
    $all = @(if ($Access) { $Access.people }); $mine = @($all | Where-Object { $_.kind -eq 'user' -and ($_.id -eq "$Id" -or $_.name -eq $Name) })
    $done = $mine.Count -eq 1 -and $mine[0].id -eq "$Id" -and $mine[0].name -eq $Name -and $mine[0].role -eq 'admin'
    $new = [pscustomobject][ordered]@{ name = $Name; id = "$Id"; kind = 'user'; role = 'admin' }
    [pscustomobject]@{ Changed = -not $done; Access = [pscustomobject]@{ people = @($all | Where-Object { $_ -notin $mine }) + $new } }
}

function Add-TdFirstAdmin {
    <# Makes the list of admins with one person on it, only when there is no list yet. $true when it was made, $false when there was one. Azure decides that, so an existing list is never replaced. #>
    param([Parameter(Mandatory)][string]$StorageName, [Parameter(Mandatory)][securestring]$Token, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][guid]$Id, [int]$Tries = 10, [int]$Seconds = 20)
    $bytes = [Text.Encoding]::UTF8.GetBytes(((Add-TdAdminEntry $null $Name $Id).Access | ConvertTo-Json -Depth 5))
    for ($n = 1; ; $n++) {
        $code = (Invoke-TdConfigFile $StorageName $Token 'access.json' @{ 'If-None-Match' = '*'; 'x-ms-meta-who' = "$Id" } $bytes).StatusCode
        if ($code -eq 201) { return $true }
        if ($code -in 409, 412) { return $false }
        if ($code -ne 403 -or $n -ge $Tries) { throw "The list of admins could not be made (HTTP $code)." }
        if ($n -eq 1) { Write-Host '  Waiting for the new permissions to start working' }
        Start-Sleep $Seconds
    }
}

# ---------------------------------------------------------------- sign-in for the live view
function New-TdSignInBody {
    <# What the sign-in app should look like. Addresses it already has stay, because another relay in this company can use the same app.
       ApplicationGroup: a sign-in says which groups the person is in, but only groups you added to this app. #>
    param($App, [Parameter(Mandatory)][string]$Address)
    $all = @(@($App.web.redirectUris) + $Address | Where-Object { $_ } | Select-Object -Unique)
    @{ displayName = 'Touchdown live view'; signInAudience = 'AzureADMyOrg'; groupMembershipClaims = 'ApplicationGroup'; web = @{ redirectUris = $all; implicitGrantSettings = @{ enableIdTokenIssuance = $true } } }
}

function Test-TdSignInApp {
    <# Is the sign-in app like that already? Then it is left alone, because only its owner or an administrator of apps may change it. #>
    param($App, [Parameter(Mandatory)][hashtable]$Body)
    $App.signInAudience -eq $Body.signInAudience -and $App.groupMembershipClaims -eq $Body.groupMembershipClaims -and $App.web.implicitGrantSettings.enableIdTokenIssuance -and -not @($Body.web.redirectUris | Where-Object { $_ -notin $App.web.redirectUris }).Count
}

function Add-TdLiveViewer {
    <# Lets one person open the live view. $true when they were added, $false when they already could. #>
    param([Parameter(Mandatory)][string]$Graph, [Parameter(Mandatory)][string]$AppId, [Parameter(Mandatory)][string]$UserId)
    $mine = (Invoke-MgGraphRequest GET "$Graph/users/$UserId/appRoleAssignments?`$filter=resourceId eq $AppId" -OutputType PSObject).value
    if ($mine) { return $false }
    Invoke-MgGraphRequest POST "$Graph/servicePrincipals/$AppId/appRoleAssignedTo" -Body (@{ principalId = $UserId; resourceId = $AppId; appRoleId = [guid]::Empty.ToString() } | ConvertTo-Json) -ContentType 'application/json' | Out-Null
    $true
}
