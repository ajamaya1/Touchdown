<#
  Touchdown.Deploy.ps1
  The parts of Deploy-TouchdownRelay.ps1 that decide something, so they can be tested without Azure. Loaded by that script.
#>
. "$PSScriptRoot\Touchdown.Graph.ps1"

function Invoke-Arm {
    param([string]$Method, [string]$Path, $Body, [int[]]$Allow = @())
    $a = @{ Method = $Method; Path = $Path }
    if ($null -ne $Body) { $a.Payload = $Body | ConvertTo-Json -Depth 60 -Compress }
    $r = Invoke-AzRestMethod @a
    if ($r.StatusCode -ge 400 -and $r.StatusCode -notin $Allow) { throw "Azure said no (HTTP $($r.StatusCode)).$(if ($r.StatusCode -eq 403) { ' Your account is not allowed to do this. You need Owner on the resource group of Touchdown. If your company uses PIM, switch the role on first.' }) Azure says: $($r.Content)" }
    $data = if ("$($r.Content)".Trim()) {
        try { $r.Content | ConvertFrom-Json -Depth 60 -ErrorAction Stop }
        catch { if ($r.StatusCode -lt 400) { throw "Azure answered in a form this script cannot read (HTTP $($r.StatusCode), $Method $(($Path -split '\?')[0]))." }; [string]$r.Content }          # a page that says an app is busy is often HTML
    }
    [pscustomobject]@{ Code = $r.StatusCode; Data = $data }
}

function Get-TdWebCode {
    <# The HTTP code of an address, without a sign-in or a certificate. 0: no answer. #>
    param([Parameter(Mandatory)][string]$Uri, [string]$Method = 'Get')
    try { $r = Invoke-WebRequest $Uri -Method $Method -MaximumRedirection 0 -SkipHttpErrorCheck -TimeoutSec 60 -ErrorAction SilentlyContinue; if ($r) { [int]$r.StatusCode } else { 302 } }
    catch { if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 } }
}

# ---------------------------------------------------------------- settings that must survive a second run
function Get-TdArmThing {
    <# One thing in Azure, or nothing when it is not there. Any other problem stops the script: guessing could shorten how long records are protected. #>
    param([string]$Path, [string]$Method = 'GET')
    $r = Invoke-Arm $Method $Path -Allow 404, 409
    if ($r.Code -eq 409 -and $r.Data.error.code -ne 'MissingSubscriptionRegistration') { throw "Azure said no (HTTP 409). Azure says: $($r.Data.error.message)" }      # that one means a new subscription, so nothing is there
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

function Get-TdBlobSetting {
    <# How a storage account keeps old and deleted files. What somebody chose stays, and the days only go up: Touchdown wants 30. Nothing when the account is not there. #>
    param([Parameter(Mandatory)][string]$Path, [int]$Days = 30)
    $p = Get-TdArmProperty "$Path/blobServices/default?api-version=2023-05-01"; if (-not $p) { return }
    $out = @{ isVersioningEnabled = $true }
    foreach ($k in 'deleteRetentionPolicy', 'containerDeleteRetentionPolicy') { $out[$k] = @{ enabled = $true; days = [Math]::Max($Days, $(if ($p.$k.enabled) { [int]$p.$k.days } else { 0 })) } }
    foreach ($k in 'changeFeed', 'cors', 'defaultServiceVersion') { if ($p.$k) { $out[$k] = $p.$k } }          # Azure sets back what a template leaves out
    if ($p.lastAccessTimeTrackingPolicy.enable) { $out.lastAccessTimeTrackingPolicy = $p.lastAccessTimeTrackingPolicy }
    $out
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

# What an update adds when somebody got the email about trouble already. It costs money, so it is said before anything changes.
$script:TdAlarmText = 'A third alarm for the email about trouble is added: when an alert could not be sent. That costs about $0.50 a month more.'
function Get-TdRecordBox { param([Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][string]$Suffix) "$Group/providers/Microsoft.Storage/storageAccounts/touchdownrec$Suffix/blobServices/default/containers/policy-records" }
function Get-TdRecordLock { param([Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][string]$Suffix) $box = Get-TdRecordBox $Group $Suffix; Get-TdArmList "$box/providers/Microsoft.Authorization/locks?api-version=2020-05-01" | Where-Object { "$($_.id)" -like "$box/*" } }          # not the ones from above it

function Get-TdDeploySetting {
    <# What an earlier run, or a person since then, has set. Only reads. Empty for what is not there. #>
    param([Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][string]$Suffix)
    $rule  = Get-TdArmProperty "$Group/providers/Microsoft.Storage/storageAccounts/touchdownrec$Suffix/blobServices/default/containers/policy-records/immutabilityPolicies/default?api-version=2023-05-01"
    $app   = Get-TdArmProperty "$Group/providers/Microsoft.Web/sites/touchdown-relay-$Suffix/config/appsettings/list?api-version=2023-12-01" -Method POST      # Azure wants a POST to show settings
    $push  = Invoke-Arm GET "$Group/providers/Microsoft.SignalRService/signalR/touchdown-signalr-${Suffix}?api-version=2023-02-01" -Allow 400, 404, 409      # 400 and 409: never used in this subscription
    $table = Get-TdArmProperty "$Group/providers/Microsoft.OperationalInsights/workspaces/touchdown-logs/tables/TouchdownEvents_CL?api-version=2022-10-01"
    $plan  = Get-TdArmThing "$Group/providers/Microsoft.Web/serverfarms/touchdown-plan?api-version=2023-12-01"
    $page  = Get-TdArmProperty "$Group/providers/Microsoft.Web/sites/touchdown-live-$Suffix/config/appsettings/list?api-version=2023-12-01" -Method POST
    $mail  = Get-TdArmProperty "$Group/providers/Microsoft.Insights/actionGroups/touchdown-trouble?api-version=2023-01-01"
    $last  = if ($mail) { Get-TdArmThing "$Group/providers/Microsoft.Insights/scheduledQueryRules/touchdown-alerts-unsent?api-version=2022-06-15" }          # the third alarm, newer than the other two
    $main  = Get-TdStorageSetting "$Group/providers/Microsoft.Storage/storageAccounts/touchdown$Suffix"
    $own   = Get-TdStorageSetting "$Group/providers/Microsoft.Storage/storageAccounts/touchdownlive$Suffix"
    $names = { param($Set) @($Set.PSObject.Properties | Where-Object { $_ } | ForEach-Object Name) }
    @{
        version = [string]$app.TOUCHDOWN_VERSION; recordRuleLocked = [string]$rule.state -eq 'Locked'; troubleEmail = [string]@($mail.emailReceivers)[0].emailAddress; troubleAlarmNew = [bool]$mail -and -not $last
        settingNames = @{ "touchdown-relay-$Suffix" = @(& $names $app); "touchdown-live-$Suffix" = @(& $names $page) }          # only the names. A value can be a secret
        liveStorageSettings = $own ?? $main          # the first time, the network limits of the other one
        liveStorageThere = [bool]$own; recordsBlobSettings = Get-TdBlobSetting "$Group/providers/Microsoft.Storage/storageAccounts/touchdownrec$Suffix"
        intuneCa = [string]$app.TOUCHDOWN_INTUNE_CA; planSku = [string]$plan.sku.name; planCapacity = [int]$plan.sku.capacity
        workspaceSettings = Get-TdWorkspaceSetting "$Group/providers/Microsoft.OperationalInsights/workspaces/touchdown-logs"
        storageSettings = $main; recordsSettings = Get-TdStorageSetting "$Group/providers/Microsoft.Storage/storageAccounts/touchdownrec$Suffix"
        timeZone = [string]$app.TOUCHDOWN_TIMEZONE; runDays = $app.TOUCHDOWN_RUN_DAYS -as [int]; recordRetentionDays = [int]$rule.immutabilityPeriodSinceCreationInDays
        retentionDays = [int]$table.retentionInDays; totalRetentionDays = [int]$table.totalRetentionInDays
        reportHour = [string]$app.TOUCHDOWN_REPORT_HOUR; reportWhenQuiet = [string]$app.TOUCHDOWN_REPORT_QUIET -eq 'true'; imagedAtOff = [string]$app.TOUCHDOWN_LOCATION -eq 'off'; wallTvOn = [string]$app.TOUCHDOWN_TV -eq 'on'
        liveHost = [string]$page.TOUCHDOWN_LIVE_HOST; recordsLock = [bool]@(Get-TdRecordLock $Group $Suffix | Where-Object name -eq 'touchdown-records').Count
        liveUpdates = [bool]$app.TOUCHDOWN_SIGNALR; liveUpdatesSku = [string]$(if ($push.Code -eq 200) { $push.Data.sku.name }); liveUpdatesUnits = [int]$(if ($push.Code -eq 200) { $push.Data.sku.capacity })
    }
}

function Resolve-TdTimeZone {
    <# The time zone by the name that works everywhere, or an error in plain words. A wrong one would put wrong times on every message and record. #>
    param([Parameter(Mandatory)][string]$Name)
    $tz = $null; $iana = ''
    if (-not [TimeZoneInfo]::TryFindSystemTimeZoneById($Name, [ref]$tz)) { throw "The time zone '$Name' is not known. Nothing was changed. Use a name like America/Chicago or Europe/Paris, with the same capitalization, after -TimeZone." }
    if (-not $tz.HasIanaId -and [TimeZoneInfo]::TryConvertWindowsIdToIanaId($tz.Id, [ref]$iana)) { $iana } else { $tz.Id }
}

function Select-TdDeploySetting {
    <# What was asked for, else what is there now, else the default for a first run. #>
    param([Parameter(Mandatory)][hashtable]$Now, [hashtable]$Given = @{}, [switch]$ShortenRecordRetention)
    $days = if ($Given.RecordRetentionDays) { [int]$Given.RecordRetentionDays } elseif ($Now.recordRetentionDays) { $Now.recordRetentionDays } else { 365 }
    if ($Now.recordRuleLocked -and $days -ne $Now.recordRetentionDays) {
        throw "Policy records are protected for $($Now.recordRetentionDays) days, and somebody in your company locked that rule. Azure never lets anyone shorten or remove it. It can only be made longer, in the Azure portal: the storage account that starts with touchdownrec, Containers, policy-records, Access policy. Nothing was changed. Leave out -RecordRetentionDays and run this again."
    }
    if ($days -lt $Now.recordRetentionDays -and -not $ShortenRecordRetention) {
        throw "Policy records are protected for $($Now.recordRetentionDays) days now. $days days is shorter, so nothing was changed. Add -ShortenRecordRetention if you are sure."
    }
    $out = @{ recordRetentionDays = $days; timeZone = $(if ($Given.TimeZone) { $Given.TimeZone } elseif ($Now.timeZone) { $Now.timeZone } else { 'America/Chicago' }) }
    $out.timeZone = Resolve-TdTimeZone $out.timeZone
    if ($Given.RunDays) { $out.runDays = [int]$Given.RunDays } elseif ($Now.runDays -ge 7 -and $Now.runDays -le 3650) { $out.runDays = $Now.runDays }      # left out otherwise, and the template has the default
    if ($Given.ContainsKey('ReportHour')) { $out.reportHour = [int]$Given.ReportHour } elseif ($Now.reportHour -match '\A([01]?[0-9]|2[0-3])\z') { $out.reportHour = [int]$Now.reportHour }      # 0 is midnight, so it counts
    if ($(if ($Given.ContainsKey('ReportWhenQuiet')) { $Given.ReportWhenQuiet } else { $Now.reportWhenQuiet })) { $out.reportWhenQuiet = $true }
    if ($(if ($Given.ContainsKey('ImagedAt')) { -not $Given.ImagedAt } else { $Now.imagedAtOff })) { $out.imagedAt = $false }          # on unless somebody turned it off
    if ($(if ($Given.ContainsKey('WallTv')) { $Given.WallTv } else { $Now['wallTvOn'] })) { $out.wallTv = $true }          # off unless somebody asked for it: it opens three addresses without a sign-in
    if ($(if ($Given.ContainsKey('RecordsLock')) { $Given.RecordsLock } else { $Now['recordsLock'] })) { $out.recordsLock = $true }
    $own = if ($Given.ContainsKey('CustomDomain')) { [string]$Given.CustomDomain } else { [string]$Now['liveHost'] }; if ($own -and $own -ne 'off') { $out.liveHost = $own }
    # Instant updates stay on once they are on. -LiveUpdates:$false turns them off.
    if ($(if ($Given.ContainsKey('LiveUpdates')) { $Given.LiveUpdates } else { $Now.liveUpdates })) {
        $out.liveUpdates = $true; $out.liveUpdatesSku = $(if ($Given.LiveUpdatesSku) { $Given.LiveUpdatesSku } elseif ($Now.liveUpdatesSku) { $Now.liveUpdatesSku } else { 'Free_F1' })
        if ($out.liveUpdatesSku -notin 'Free_F1', 'Standard_S1') { throw "SignalR has the size $($out.liveUpdatesSku) now, which this script does not know. Nothing was changed. Add -LiveUpdatesSku Standard_S1 or Free_F1 to change it." }
        if ($out.liveUpdatesSku -eq 'Standard_S1' -and $Now.liveUpdatesSku -eq 'Standard_S1' -and $Now.liveUpdatesUnits -gt 1) { $out.liveUpdatesUnits = $Now.liveUpdatesUnits }
    }
    foreach ($k in 'retentionDays', 'totalRetentionDays', 'planCapacity') { if ($Now[$k] -gt 0) { $out[$k] = $Now[$k] } }      # the log and the server. Left out the first time, and the template has the default
    foreach ($k in 'planSku', 'workspaceSettings', 'storageSettings', 'liveStorageSettings', 'recordsSettings', 'recordsBlobSettings') { if ($Now[$k]) { $out[$k] = $Now[$k] } }
    $mail = if ($Given.ContainsKey('TroubleEmail')) { [string]$Given.TroubleEmail } else { [string]$Now.troubleEmail }
    if ($mail -and $mail -ne 'off') { $out.troubleEmail = $mail }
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

function Get-TdUnknownSetting {
    <# App settings in Azure that are not in the template, as "name (app)". A template replaces the whole list, so these would be gone. #>
    param([Parameter(Mandatory)][string]$TemplateText, [Parameter(Mandatory)][hashtable]$Name)
    foreach ($app in $Name.Keys | Sort-Object) { foreach ($n in $Name[$app] | Sort-Object) { if (-not $TemplateText.Contains("`"name`": `"$n`"") -and -not $TemplateText.Contains("'name', '$n'")) { "$n ($app)" } } }
}

# ---------------------------------------------------------------- where it is
function Get-TdPlace {
    <# Name and region of everything of Touchdown that is in the resource group. #>
    param([Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][string]$Suffix)
    $ours = 'touchdown-plan', 'touchdown-logs', 'touchdown-events', "touchdown$Suffix", "touchdownlive$Suffix", "touchdownrec$Suffix", "touchdown-$Suffix", "touchdown-relay-$Suffix", "touchdown-live-$Suffix", "touchdown-signalr-$Suffix"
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

# ---------------------------------------------------------------- a mark on the resource group
# The tag touchdown-setup. started: Setup began a first setup and did not finish it. removing: somebody began to remove Touchdown. It is only a help: when a tag is not allowed, everything still works.
function Get-TdGroupMark { param([Parameter(Mandatory)][string]$Group) try { [string](Get-TdArmThing "${Group}?api-version=2021-04-01").tags.'touchdown-setup' } catch { '' } }
function Set-TdGroupMark {
    <# Sets the mark, or takes it away. Other tags stay as they are. #>
    param([Parameter(Mandatory)][string]$Group, [ValidateSet('started', 'removing', '')][string]$Mark)
    $was = Get-TdGroupMark $Group; if ($was -eq $Mark) { return }
    try { [void](Invoke-Arm PATCH "$Group/providers/Microsoft.Resources/tags/default?api-version=2021-04-01" @{ operation = $(if ($Mark) { 'Merge' } else { 'Delete' }); properties = @{ tags = @{ 'touchdown-setup' = $(if ($Mark) { $Mark } else { $was }) } } }) } catch { }
}

# ---------------------------------------------------------------- a Key Vault that was deleted
function Get-TdDeletedVault {
    <# The deleted vault that still holds the name, or nothing. #>
    param([Parameter(Mandatory)][string]$Subscription, [Parameter(Mandatory)][string]$Name)
    try { Get-TdArmList "$Subscription/providers/Microsoft.KeyVault/deletedVaults?api-version=2023-07-01" | Where-Object name -eq $Name | Select-Object -First 1 }
    catch { if ($_.Exception.Message -notlike '*(HTTP 403)*') { throw }; Write-Warning "You are not allowed to see deleted Key Vaults in this subscription. If the build says the name $Name is taken, ask an Owner of the subscription to look under Key vaults, Manage deleted vaults." }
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
    <# Gets the role assignments in the template ready for what is in Azure now. Azure refuses a second one for the same app, role and place, and never gives an old name to a new identity.
       So one that is there already, with whatever name, is left out. It has to be exactly the same: app, role and place, and no condition.
       The others keep their usual name on a first run. After that they get a new name, because the usual one can belong to an app that was removed since. Old: what is left over from such an app. #>
    param([Parameter(Mandatory)]$Template, [Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][string]$Suffix, [switch]$LiveUpdates)
    $id = @{}; foreach ($a in 'relay', 'live') { $id[$a] = [string](Get-TdArmThing "$Group/providers/Microsoft.Web/sites/touchdown-$a-${Suffix}?api-version=2023-12-01").identity.principalId }
    $custom = @{}; foreach ($r in Get-TdArmList "$Group/providers/Microsoft.Authorization/roleDefinitions?api-version=2022-04-01&`$filter=type eq 'CustomRole'") { $custom[[string]$r.properties.roleName] = $r.name }
    $role = @{}; foreach ($r in $Template.resources | Where-Object type -eq 'Microsoft.Authorization/roleDefinitions' | ForEach-Object { Expand-TdCopy $Template $_ }) { $role[@(Get-TdLiteral $Template $r.name $Suffix)[-1]] = $custom[@(Get-TdLiteral $Template $r.properties.roleName $Suffix) -join ''] }
    $want = @(foreach ($r in $Template.resources | Where-Object type -eq 'Microsoft.Authorization/roleAssignments' | ForEach-Object { Expand-TdCopy $Template $_ }) {
        if ($r.condition -and -not $LiveUpdates) { continue }
        $name = @(Get-TdLiteral $Template $r.properties.roleDefinitionId $Suffix)[-1]          # the ID of a role of Azure, or the short name of one of our own
        [pscustomobject]@{ Entry = $r; Who = [regex]::Match($r.properties.principalId, "variables\('(relay|live)'\)").Groups[1].Value; Place = "$Group/providers/$(@(Get-TdLiteral $Template $r.scope $Suffix) -join '')"; Role = $(if ($role.ContainsKey($name)) { $role[$name] } else { $name }) }
    })
    $now = @(foreach ($p in $want.Place | Select-Object -Unique) { Get-TdArmList "$p/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01&`$filter=atScope()" | Where-Object { $_.properties.scope -eq $p } })
    $there = 0; $old = @{}
    $add = @(foreach ($w in $want) {
        $like = @($now | Where-Object { $w.Role -and $_.properties.scope -eq $w.Place -and "$($_.properties.roleDefinitionId)" -like "*/$($w.Role)" })
        foreach ($x in $like) { if ($x.properties.principalType -eq 'ServicePrincipal' -and $x.properties.principalId -notin $id.Values) { $old[[string]$x.id] = $w.Who } }
        if ($id[$w.Who] -and @($like | Where-Object { $_.properties.principalId -eq $id[$w.Who] -and -not $_.properties.condition }).Count) { $there++; continue }
        if ($now.Count) { $w.Entry.name = [guid]::NewGuid().ToString() }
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

function Assert-TdAzureRole {
    <# Stops when Azure says the person cannot give rights, because the build needs that. When Azure does not say, it goes on. Path: the resource group, or the subscription when there is no group yet. #>
    param([Parameter(Mandatory)][string[]]$Path)
    $may = $null
    foreach ($p in $Path) { try { $may = @(Get-TdArmList "$p/providers/Microsoft.Authorization/permissions?api-version=2022-04-01") } catch { return }; if ($may.Count) { break } }
    if (-not $may.Count) { return }
    $where = "the $(if ($Path[0] -match '/resourceGroups/') { 'resource group' } else { 'subscription' }) $(($Path[0] -split '/')[-1])"
    foreach ($do in 'Microsoft.Authorization/roleAssignments/write', 'Microsoft.Authorization/roleDefinitions/write') {
        if (-not @($may | Where-Object { @($_.actions | Where-Object { $do -like $_ }).Count -and -not @($_.notActions | Where-Object { $do -like $_ }).Count }).Count) {
            throw "Azure: you need Owner on $where. Contributor is not enough, because this gives the relay its rights. If your company uses PIM, switch the role on first, run Disconnect-AzAccount, then run this again. Nothing was changed."
        }
    }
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
function Get-TdMissingFunction {
    <# The functions in this folder that an app does not have, or nothing.
       There are two lists: the one Azure keeps, and the one of the app itself. The first can stay behind for a long time while everything runs, so a function in either one counts.
       No answer counts as not listed. With -MustAnswer it stops when neither list could be read, because that says nothing about the code. #>
    param([Parameter(Mandatory)][string]$Site, [Parameter(Mandatory)][string]$Folder, [switch]$MustAnswer)
    $want = @(Get-ChildItem -LiteralPath $Folder -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'function.json') } | ForEach-Object Name); $no = $null; $got = $false
    $have = @(try { (Invoke-Arm GET "$Site/functions?api-version=2023-12-01").Data.value | ForEach-Object { ($_.name -split '/')[-1] }; $got = $true } catch { $no = $_ })
    $missing = @($want | Where-Object { $_ -notin $have })
    if ($missing.Count) {
        $run = @(try { (Invoke-Arm GET "$Site/hostruntime/admin/functions?api-version=2023-12-01").Data | ForEach-Object { $_ } | Where-Object { $_.name } | ForEach-Object name; $got = $true } catch { $no = $_ })
        $missing = @($missing | Where-Object { $_ -notin $run })
    }
    if ($MustAnswer -and -not $got) { throw $no }
    $missing
}

function Wait-TdFunctionList {
    <# After an upload: waits until every function is there. A small server with many new functions can need several minutes. Gives back the ones still missing when the time is over, or nothing. #>
    param([Parameter(Mandatory)][string]$Site, [Parameter(Mandatory)][string]$Folder, [double]$Minutes = 12, [int]$Seconds = 10, [int]$Tries = [int][Math]::Ceiling($Minutes * 60 / [Math]::Max(1, $Seconds)))
    $end = [DateTime]::UtcNow.AddMinutes($Minutes)
    for ($n = 1; ; $n++) {
        $missing = @(Get-TdMissingFunction $Site $Folder)
        if (-not $missing.Count -or $n -ge $Tries -or [DateTime]::UtcNow -ge $end) { return $missing }
        if ($n -eq 3) { Write-Host '  Azure does not list all of the new code yet. On a small server that can take up to 10 minutes.' }
        Start-Sleep $Seconds
        if ($n -le 5 -or $n % 6 -eq 0) { try { [void](Invoke-Arm POST "$Site/syncfunctiontriggers?api-version=2023-12-01") } catch { } }              # the lists above are what counts
    }
}

function Send-TdCode {
    <# Uploads one package to an app. A new app needs a minute before it takes one. Gives back what Wait-TdNewCopy needs to know a new copy: when this upload began and ended, by Azure's clock, and which code ran before. #>
    param([Parameter(Mandatory)][string]$Site, [Parameter(Mandatory)][string]$Zip, [int]$Tries = 6, [int]$Seconds = 20)
    $uri = "https://$(($Site -split '/')[-1]).scm.azurewebsites.net/api/zipdeploy?isAsync=false"
    $was = try { [string]@(Get-TdCopyLine (Get-TdContainerLog $Site) | Where-Object Code | Sort-Object At -Stable)[-1].Code } catch { '' }
    for ($n = 1; ; $n++) {
        $from = Get-TdAzureTime $Site
        try { Invoke-WebRequest -Method Post -Uri $uri -InFile $Zip -ContentType 'application/zip' -Authentication Bearer -Token (Get-TdLogin 'https://management.azure.com') -TimeoutSec 300 | Out-Null; break }
        catch { if ($n -ge $Tries) { throw }; Write-Host "  Not ready yet. Trying again in $Seconds seconds."; Start-Sleep $Seconds }
    }
    $to = Get-TdAzureTime $Site
    [void](Invoke-Arm POST "$Site/syncfunctiontriggers?api-version=2023-12-01" -Allow 400, 409, 502, 503)
    [pscustomobject]@{ From = $from; To = $to; Was = $was }
}

function Get-TdAzureTime {
    <# What time it is by Azure's own clock, from its answer, because the clock of this computer can be wrong. Nothing when Azure does not say. #>
    param([Parameter(Mandatory)][string]$Site)
    try {
        $d = (Invoke-AzRestMethod -Method GET -Path "${Site}?api-version=2023-12-01").Headers.Date
        if ($d -is [DateTimeOffset]) { $d.UtcDateTime } elseif ($d) { [DateTimeOffset]::Parse("$d", [Globalization.CultureInfo]::InvariantCulture).UtcDateTime }
    } catch { }
}

function Get-TdCopyLine {
    <# The lines in Azure's log that say a copy of the app was made, which code it runs (Code) and that it started, by time. Only whole lines of their own: the lines with "State:" repeat old errors for hours. #>
    param([string]$Log)
    foreach ($m in [regex]::Matches($Log, '(?m)^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,7})?)\d*Z (?:(Creating container\.)|Site is running with deployment version: (\S+)|(Site started\.))[ \t]*\r?$')) {
        [pscustomobject]@{ At = [DateTimeOffset]::Parse("$($m.Groups[1].Value)Z", [Globalization.CultureInfo]::InvariantCulture).UtcDateTime; Made = $m.Groups[2].Success; Code = $m.Groups[3].Value; Started = $m.Groups[4].Success }
    }
}

function Get-TdCopyState {
    <# Did a copy with the uploaded code start? 'new': yes. 'same': a copy started, but it cannot be told whether it has the new code. Nothing: no copy started yet.
       A new setting starts a copy too. Such a copy can be made before the upload and be ready after it, with the old code in it. So the time of "Site started." alone proves nothing. #>
    param([string]$Log, [Parameter(Mandatory)]$Upload)
    $made = $null; $code = ''; $out = ''; $was = $Upload.Was
    foreach ($x in @(Get-TdCopyLine $Log | Sort-Object At -Stable)) {
        if ($x.Made) { if ($x.At -ge $Upload.From) { $made = $x.At }; continue }
        if ($x.Code) { $code = $x.Code; if (-not $was -and $x.At -lt $Upload.From) { $was = $code }; continue }
        if ($x.Started -and $x.At -ge $Upload.From) {
            if ($code -and $was) { if ($code -cne $was) { return 'new' } } elseif ($made -and $made -ge $Upload.To) { return 'new' }
            if ($made) { $out = 'same' }
        }
        $code = ''
    }
    $out
}

function Wait-TdNewCopy {
    <# After an upload: waits until the copy of the app with the new code has started. Until then Azure lets the old copy answer, so an answer proves nothing.
       Gives back 'new', 'old' (the time is over, and the log shows no new copy) or 'unknown' (the log cannot tell). It only says 'old' when it saw a "Site started." of some copy: without one, Azure may have changed its words, and then an update must go on. First: a first installation has no old version, so it never says 'old'.
       Azure's log can be away for some minutes after an upload. When it cannot be read, or has no line this knows, for 5 minutes in a row, this stops waiting for it. #>
    param([Parameter(Mandatory)][string]$Site, $Upload, [switch]$First, [double]$Minutes = 12, [double]$BlindMinutes = 5, [int]$Seconds = 10)
    $name = ($Site -split '/')[-1]; if (-not $Upload.From -or -not $Upload.To) { return 'unknown' }
    $end = [DateTime]::UtcNow.AddMinutes($Minutes); $step = [Math]::Max(1, $Seconds); $max = [Math]::Ceiling($Minutes * 60 / $step); $blindMax = [Math]::Ceiling($BlindMinutes * 60 / $step); $blind = 0; $said = $false; $seen = $false
    Write-Host "  Waiting until the new copy of $name has started. On a small server that can take up to 10 minutes."
    for ($n = 1; ; $n++) {
        $log = try { Get-TdContainerLog $Site } catch { if ($_.Exception.Message -match 'HTTP 403') { return 'unknown' }; '' }
        $lines = @(Get-TdCopyLine $log); if ($lines.Started -contains $true) { $seen = $true }
        if ($lines.Count) { $blind = 0 } elseif (++$blind -ge $blindMax) { return 'unknown' }
        $state = Get-TdCopyState $log $Upload; if ($state -eq 'new') { return 'new' }
        if ($log -and -not $said -and @(Get-TdBrokenStart $log $Upload.From).Count) { $said = $true; Write-Host "  Azure broke off a start of $name and tries again by itself. That happens on a small server. Still waiting." }
        if ($n -ge $max -or [DateTime]::UtcNow -ge $end) { break }
        Start-Sleep $Seconds
    }
    if ($First -or $state -eq 'same' -or $blind -or -not $seen) { 'unknown' } else { 'old' }
}

function Test-TdAnswer {
    <# Does this app really answer? An upload that worked says nothing about that. Azure itself refuses a request without a certificate or a sign-in, also when our code does not run. So Azure is asked too if the app is running. #>
    param([Parameter(Mandatory)][string]$Site)
    $name = ($Site -split '/')[-1]; $at = "https://$name.azurewebsites.net"
    if ($name -like 'touchdown-relay-*') { if ((Get-TdWebCode "$at/events" Post) -ne 403) { return $false } }
    else { foreach ($p in '/live', '/live/data') { if ((Get-TdWebCode "$at$p") -notin 301, 302, 401, 403) { return $false } } }
    $state = try { [string](Invoke-Arm GET "$Site/hostruntime/admin/host/status?api-version=2023-12-01").Data.state } catch { '' }
    $state -eq 'Running'
}

function Wait-TdAnswer {
    <# Waits until these apps answer. Gives back the names of the ones that still do not when the time is over, or nothing. #>
    param([Parameter(Mandatory)][string[]]$Site, [double]$Minutes = 12, [int]$Seconds = 10)
    $left = @($Site); $end = [DateTime]::UtcNow.AddMinutes($Minutes); $max = [int][Math]::Ceiling($Minutes * 60 / [Math]::Max(1, $Seconds))
    for ($n = 1; ; $n++) {
        $left = @($left | Where-Object { -not (Test-TdAnswer $_) }); if (-not $left.Count -or $n -ge $max -or [DateTime]::UtcNow -ge $end) { break }
        if ($n -eq 1) { Write-Host '  Not all of it answers yet. After a build that can take up to 10 minutes.' }
        Start-Sleep $Seconds
    }
    $left | ForEach-Object { ($_ -split '/')[-1] }
}

function Assert-TdNewPage {
    <# The new pages have to be there before the relay gets its new code, because alerts of the new relay link to /live, and because two apps that start at once can be too much for a small server. Stops when they are not. The old relay then goes on, with links to /board that both versions of the pages know.
       Azure asks for a sign-in before our code runs, also when the old code is still there. So the answer of /live alone proves nothing: Missing has the new functions Azure does not list yet, and Azure's log says whether the new copy started.
       Upload: from Send-TdCode. Gives back 'new', or 'unknown' when the log could not tell. #>
    param([Parameter(Mandatory)][string]$Site, [string[]]$Missing = @(), $Upload, [switch]$First)
    $name = ($Site -split '/')[-1]; $miss = @($Missing | Where-Object { $_ }); $clock = [Diagnostics.Stopwatch]::StartNew(); $state = ''; $not = @()
    if (-not $miss.Count) {
        $state = Wait-TdNewCopy $Site $Upload -First:$First
        if ($state -ne 'old') {
            if ($state -eq 'unknown') { Write-Warning (Get-TdUnsureText $name) }
            Write-Host '  Waiting until the new pages answer, before the relay gets its new code.'; $not = @(Wait-TdAnswer $Site -Minutes ([Math]::Max(1, 12 - $clock.Elapsed.TotalMinutes)))
            if (-not $not.Count) { return $state }
        }
    }
    $why = if ($miss.Count) { "after 12 minutes Azure still does not list all of the new pages: $($miss -join ', ')" } elseif ($state -eq 'old') { 'its new copy did not start within 12 minutes, so the old version is still there' } else { '/live did not answer within 12 minutes' }
    throw "The live view did not start with its new code ($why). So the relay did not get new code. Computers can go on reporting to it, and alerts go on. Restart $name in the Azure portal, wait 5 minutes, then run this again."
}

function Test-TdLaterBreak {
    <# Did Azure break off a start after the last copy that started? Then the new copy fell over after all, although it said "Site started." #>
    param([Parameter(Mandatory)][string]$Site, $Upload)
    try {
        $log = Get-TdContainerLog $Site; $last = @(Get-TdCopyLine $log | Where-Object Started | Sort-Object At)[-1]; if (-not $last -or $last.At -lt $Upload.From) { return $false }
        [bool]@(Get-TdBrokenStart $log $last.At).Count
    } catch { $false }
}

function Get-TdUnsureText { param([Parameter(Mandatory)][string]$Name) "It could not be confirmed that the new code runs in $Name, because Azure's log does not say it. The code is uploaded, and the old version can go on answering for some minutes." }

function Show-TdAnswer {
    <# The end of a run: waits, and says honestly whether everything answers, and with which code. $true when it is done. State: for each app what Wait-TdNewCopy said. Upload: for each app what Send-TdCode said, to look once more at one that was late. #>
    param([Parameter(Mandatory)][string[]]$Site, [hashtable]$State = @{}, [hashtable]$Upload = @{})
    Write-Host "`nWaiting until the relay and the live view answer" -ForegroundColor Cyan
    $not = @(Wait-TdAnswer $Site)
    if ($not.Count) {
        Write-Host "`nBuilt, but not everything answers yet" -ForegroundColor Cyan
        Write-Warning "$($not -join ' and ') did not answer within 12 minutes. Restart it in the Azure portal, wait 5 minutes, then start Setup and choose Check if everything works. Computers keep their reports until the relay answers."
        return $false
    }
    $old = @(foreach ($s in $Site) { if ($State[$s] -eq 'old' -and (Wait-TdNewCopy $s $Upload[$s] -Minutes 0 6>$null) -ne 'new') { ($s -split '/')[-1] } }); $unsure = @(foreach ($s in $Site) { if ($State[$s] -eq 'unknown') { ($s -split '/')[-1] } })
    if ($old.Count) {
        Write-Host "`nBuilt, but the new code does not run everywhere yet" -ForegroundColor Cyan
        Write-Warning "$($old -join ' and ') still answers with the old version, because its new copy did not start in time. Nothing is lost: computers can go on reporting, and Azure goes on trying. Look in the Azure portal at that app, under Log stream. When it does not say `"Site started.`" within 15 minutes, restart the app there. Then run this again to finish."
        return $false
    }
    $broke = @(foreach ($s in $Site) { if ($State[$s] -eq 'new' -and (Test-TdLaterBreak $s $Upload[$s])) { ($s -split '/')[-1] } })
    if ($broke.Count) {
        Write-Host "`nBuilt, but a new copy did not stay up" -ForegroundColor Cyan
        Write-Warning "$($broke -join ' and ') started with the new code, but after that Azure broke off a start. Azure tries again by itself. Wait 15 minutes, then start Setup and choose Check if everything works. Computers keep their reports until the relay answers."
        return $false
    }
    if ($unsure.Count) { Write-Host '  Both answer.'; Write-Warning (Get-TdUnsureText ($unsure -join ' and ')) } else { Write-Host "  Both answer$(if ($State.Count) { ', with the new code' })." }
    Write-Host "`nDone" -ForegroundColor Cyan; $true
}

function Close-TdTv {
    <# Switches digital signage on a TV off in a running Touchdown: first the three addresses ask for a sign-in again, then both apps hear it. #>
    param([Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][string]$Suffix)
    $live = "$Group/providers/Microsoft.Web/sites/touchdown-live-$Suffix"
    $set = (Invoke-Arm GET "$live/config/authsettingsV2/list?api-version=2023-12-01").Data.properties; if (-not $set.globalValidation) { throw 'Azure did not give the sign-in settings of the live view.' }
    $set.globalValidation | Add-Member -NotePropertyName excludedPaths -NotePropertyValue @() -Force
    [void](Invoke-Arm PUT "$live/config/authsettingsV2?api-version=2023-12-01" @{ properties = $set })
    foreach ($s in $live, "$Group/providers/Microsoft.Web/sites/touchdown-relay-$Suffix") { Set-TdAppSetting -Site $s -Name 'TOUCHDOWN_TV' -Value 'off' }
}

function Confirm-TdOpenPage {
    <# After a deploy with digital signage on a TV: may it stay on? Only when the check proves that nothing else is open. Otherwise it is switched off here, and the script says so. $true when it stays on. #>
    param([Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][string]$Suffix, [int]$Tries = 4, [int]$Seconds = 15)
    Write-Host "`nChecking that only digital signage for TVs opens without a sign-in" -ForegroundColor Cyan
    $look = { param($On) try { Get-TdOpenHealth "touchdown-live-$Suffix.azurewebsites.net" $On } catch { New-TdFinding WARN "It could not be checked. $($_.Exception.Message)" } }
    for ($n = 1; ; $n++) { $f = & $look $true; if ($f.Mark -ne 'WARN' -or $n -ge $Tries) { break }; Start-Sleep $Seconds }
    if ($f.Mark -eq 'OK') { Write-Host "  $($f.Text)"; return $true }
    Write-Warning "$($f.Text) So digital signage on a TV is being switched off again."
    try { Close-TdTv $Group $Suffix } catch { Write-Warning "It could not be switched off. Run Deploy-TouchdownRelay.ps1 with -WallTv:`$false now. $($_.Exception.Message)"; return $false }
    for ($n = 1; ; $n++) { $f = & $look $false; if ($f.Mark -eq 'OK' -or $n -ge $Tries) { break }; Start-Sleep $Seconds }
    if ($f.Mark -eq 'OK') { Write-Warning 'Digital signage on a TV is off. Every page asks for the Microsoft sign-in, and the rest of Touchdown works.' } else { Write-Warning "Digital signage on a TV is off, but this is still not right: $($f.Text) Start Setup and choose Check if everything works." }
    $false
}

# ---------------------------------------------------------------- versions
function Get-TdVersion {
    <# The version of the files in this folder, like 1.3.0. #>
    param([Parameter(Mandatory)][string]$Root)
    $f = Join-Path $Root 'VERSION'; $v = if (Test-Path -LiteralPath $f) { "$(Get-Content -LiteralPath $f -TotalCount 1)".Trim() }
    if ($v -notmatch '\A\d{1,4}\.\d{1,4}\.\d{1,4}\z') { throw "The file VERSION is missing or damaged. Unpack the whole ZIP into a new folder and run this from there. Nothing was changed." }
    $v
}

function Save-TdPackage {
    <# Keeps the two uploaded packages, so they can be put back with -Package, in a folder with the version and the time: 1.3.0_2026-12-31_142530. Gives back the folder.
       The last three stay, and always the newest one of another version, so that repairing a few times does not push out the way back. #>
    param([Parameter(Mandatory)][string]$Relay, [Parameter(Mandatory)][string]$LiveView, [Parameter(Mandatory)][string]$Version, [Parameter(Mandatory)][string]$Under)
    $c = [Globalization.CultureInfo]::InvariantCulture; $now = [DateTime]::UtcNow; $name = "${Version}_$($now.ToLocalTime().ToString('yyyy-MM-dd_HHmmss', $c))"
    $to = Join-Path $Under $name; for ($n = 2; Test-Path -LiteralPath $to; $n++) { $to = Join-Path $Under "$name-$n" }; $new = "$to.new"
    try {
        [void](New-Item -ItemType Directory $new -Force); $hash = [ordered]@{}
        foreach ($f in @('Relay.zip', $Relay), @('LiveView.zip', $LiveView)) { Copy-Item -LiteralPath $f[1] (Join-Path $new $f[0]); $hash[$f[0]] = (Get-FileHash -LiteralPath (Join-Path $new $f[0])).Hash }
        [IO.File]::WriteAllText((Join-Path $new 'package.json'), ([ordered]@{ version = $Version; savedUtc = $now.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', $c); files = $hash } | ConvertTo-Json))
        Rename-Item -LiteralPath $new (Split-Path $to -Leaf)
    } catch { Remove-Item -LiteralPath $new -Recurse -Force -ErrorAction SilentlyContinue; throw }
    # Only folders this script made. Names from before had no time in them: 1.2.0 and 1.2.0-before.
    $all = @(foreach ($d in Get-ChildItem -LiteralPath $Under -Directory | Where-Object Name -match '\A\d+\.\d+\.\d+(-before|_\d{4}-\d\d-\d\d_\d{6}(-\d+)?)?\z') {
        $x = try { Get-Content -LiteralPath (Join-Path $d.FullName 'package.json') -Raw -ErrorAction Stop | ConvertFrom-Json } catch { }
        if ($x.version -and $x.savedUtc) { [pscustomobject]@{ Path = $d.FullName; Version = $x.version; Utc = ([DateTime]$x.savedUtc).ToUniversalTime() } }
    }) | Sort-Object Utc -Descending
    $stay = @($all | Select-Object -First 3) + @($all | Where-Object Version -ne $Version | Select-Object -First 1)
    foreach ($d in $all) { if ($d.Path -notin $stay.Path -and $d.Path -ne $to) { Remove-Item -LiteralPath $d.Path -Recurse -Force -ErrorAction SilentlyContinue } }
    $to
}

function Read-TdPackage {
    <# A pair that was saved earlier, checked: both files have to be exactly what was uploaded then. #>
    param([Parameter(Mandatory)][string]$Folder)
    $why = 'Nothing was changed. Choose a folder under Output\Deployed that this script made.'
    $f = Join-Path $Folder 'package.json'; if (-not (Test-Path -LiteralPath $f)) { throw "There is no saved package in $Folder. $why" }
    $x = try { Get-Content -LiteralPath $f -Raw | ConvertFrom-Json } catch { }
    if ("$($x.version)" -notmatch '\A\d{1,4}\.\d{1,4}\.\d{1,4}\z') { throw "The saved package in $Folder is damaged. $why" }
    $out = [ordered]@{ Version = $x.version }
    foreach ($n in 'Relay.zip', 'LiveView.zip') {
        $z = Join-Path $Folder $n; if (-not (Test-Path -LiteralPath $z) -or (Get-FileHash -LiteralPath $z).Hash -ne $x.files.$n) { throw "$n in $Folder is missing or was changed. $why" }
        $out[$n -replace '\.zip'] = (Resolve-Path -LiteralPath $z).ProviderPath
    }
    [pscustomobject]$out
}

function Set-TdAppSetting {
    <# Changes one app setting and leaves the others as they are. #>
    param([Parameter(Mandatory)][string]$Site, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Value)
    $now = (Invoke-Arm POST "$Site/config/appsettings/list?api-version=2023-12-01").Data.properties; $all = @{}; foreach ($p in $now.PSObject.Properties) { $all[$p.Name] = $p.Value }
    if (-not $all.Count) { throw "Azure did not give the settings of $(($Site -split '/')[-1]), so nothing was changed there." }      # writing now would empty the list
    if ($all[$Name] -ceq $Value) { return }
    $all[$Name] = $Value; [void](Invoke-Arm PUT "$Site/config/appsettings?api-version=2023-12-01" @{ properties = $all })
}

# ---------------------------------------------------------------- what goes into a package
function New-TdStage {
    <# Puts everything one app needs in a folder: all of its own folders, also the ones without a function, such as LiveView\Shared, and the code both apps use.
       The live view also gets the rules for a checklist, and the starter checklist that the Configurator begins with. #>
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][ValidateSet('Relay', 'LiveView')][string]$App, [Parameter(Mandatory)][string]$To)
    [void](New-Item -ItemType Directory $To -Force)
    Copy-Item "$Root\$App\*" $To -Recurse
    if (-not (Test-Path -LiteralPath "$To\Modules")) { Copy-Item "$Root\Relay\Modules" $To -Recurse }
    if (Test-Path -LiteralPath "$Root\VERSION") { Copy-Item -LiteralPath "$Root\VERSION" "$To\Modules\Touchdown.Relay" }          # so the running code knows its own version, see Get-TdCodeText
    if ($App -ne 'LiveView') { return }
    Copy-TdClientRule -Client "$Root\Client" -Module "$To\Modules\Touchdown.Relay"
}

function Copy-TdClientRule {
    <# Puts the code computers use to check a checklist next to the live page's own code, so the Configurator refuses exactly what a computer would. Also the starter checklist, which the page shows before anything is online. #>
    param([Parameter(Mandatory)][string]$Client, [Parameter(Mandatory)][string]$Module)
    $to = Join-Path $Module 'Client'; [void](New-Item -ItemType Directory $to -Force)
    foreach ($f in 'Touchdown.Checks.ps1', 'Touchdown.Config.ps1', 'touchdown.schema.json') { Copy-Item -LiteralPath (Join-Path $Client $f) $to }
    $own = Join-Path $Client 'Checks'; if (Test-Path -LiteralPath $own) { Copy-Item -LiteralPath $own $to -Recurse }      # your own check scripts. They never run there, but a checklist may only name one that exists
    $start = Join-Path (Split-Path (Resolve-Path -LiteralPath $Client).ProviderPath) 'touchdown.starter.json'; if (Test-Path -LiteralPath $start) { Copy-Item -LiteralPath $start $to }
}

# ---------------------------------------------------------------- access for the person, only while a script runs
# Being Owner in Azure does not open files, queues or secrets. A script that needs one of those gives the person that right, waits until it works, and takes it away at the end.
# Nothing here happens before a script calls Start-TdRight, and then only when Azure really says no.
$script:RightNote = 'Touchdown: only while a script runs. You can remove this.'
$script:RightFor = $null
$script:RightHours = 4          # an older one is left over. Only Setup can be open for longer, while it waits for an answer, and then Add-TdRight gives it again
$script:LeftLooked = @{}

function Start-TdRight {
    <# From now on, a "no" from storage or Key Vault can be solved by a right for this person. Suffix: the end of the names. Group: left out, it is looked up when needed. Always call Stop-TdRight in "finally". #>
    param([Parameter(Mandatory)][string]$Suffix, [string]$Group, [string]$UserId)
    $script:RightFor = @{ Suffix = $Suffix; Group = $Group; UserId = $UserId; Made = [Collections.Generic.List[string]]::new(); Tried = @{}; Given = @{}; Shared = @{} }
    # What a script left that was stopped hard. Once for each run, and never a reason to stop.
    if ($script:LeftLooked.ContainsKey($Suffix)) { return }; $script:LeftLooked[$Suffix] = $true
    try { if (Get-TdRightGroup) { Remove-TdLeftRight $script:RightFor.Group $Suffix -AtStart } } catch { }
}

function Get-TdRightGroup {
    <# The resource group of the Touchdown that Start-TdRight was called for. Looked up once. #>
    $c = $script:RightFor; if (-not $c.Group) { $c.Group = [string]@(Get-TdRelayApp | Where-Object Suffix -eq $c.Suffix)[0].Group }
    $c.Group
}

function Get-TdOwnRole {
    <# The ID of a role that the template made for Touchdown, or nothing: a setup from before that role. #>
    param([Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][string]$RoleName)
    [string]@(Get-TdArmList "$Group/providers/Microsoft.Authorization/roleDefinitions?api-version=2022-04-01&`$filter=type eq 'CustomRole'" | Where-Object { $_.properties.roleName -eq $RoleName })[0].name
}

function Add-TdRight {
    <# Gives the person one right, once, and never a wider one than needed. $true when it is worth waiting for. $false when nothing can be done, so the caller says what is wrong.
       access, config: read and write the files there, not delete. records: read. link: save an alert link, not read one. vault: read one, for a test from here and for the list from before alerts.json.
       queue: read, add and delete messages in the one queue called Queue. queue-look: only look at them. #>
    param([Parameter(Mandatory)][ValidateSet('access', 'config', 'records', 'link', 'vault', 'queue', 'queue-look')][string]$Kind, [string]$Queue)
    $c = $script:RightFor; if (-not $c) { return $false }; $key = "$Kind $Queue".Trim()
    # Given hours ago, and Azure says no again? Setup can wait that long for an answer, and then another script takes the right for a leftover. So it is given again.
    if ($c.Tried[$key] -and $c.Given[$key] -and $c.Given[$key] -lt [DateTime]::UtcNow.AddHours(1 - $script:RightHours)) { $c.Tried.Remove($key); $c.Given.Remove($key) }
    if ($c.Tried.ContainsKey($key)) { return $c.Tried[$key] }
    $c.Tried[$key] = $false
    try {
        if (-not (Get-TdRightGroup)) { return $false }
        if (-not $c.UserId) { $c.UserId = [string](Invoke-TdGraph GET '/me?$select=id').id }
        $files = "$($c.Group)/providers/Microsoft.Storage/storageAccounts/touchdownrec$($c.Suffix)/blobServices/default/containers"
        $vault = "$($c.Group)/providers/Microsoft.KeyVault/vaults/touchdown-$($c.Suffix)"; $line = "$($c.Group)/providers/Microsoft.Storage/storageAccounts/touchdown$($c.Suffix)/queueServices/default/queues/$Queue"
        if ($Kind -like 'queue*' -and -not $Queue) { return $false }          # never the whole storage account
        # Own: a role of the template. Without it, in a setup from before that role, the nearest one of Azure.
        $where, $role, $own = switch ($Kind) {
            'access'     { "$files/touchdown-access", 'ba92f5b4-2d11-453d-a403-e96b0029c9fe', 'checklist writer' }          # or Storage Blob Data Contributor
            'config'     { "$files/touchdown-config", 'ba92f5b4-2d11-453d-a403-e96b0029c9fe', 'checklist writer' }
            'records'    { "$files/policy-records", '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1' }          # Storage Blob Data Reader
            'link'       { $vault, 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7', 'alert link writer' }          # or Key Vault Secrets Officer
            'vault'      { $vault, '4633458b-17de-408a-b874-0445c86b69e6' }          # Key Vault Secrets User
            'queue'      { $line, '974c5e8b-45b9-4653-ba55-5f855dd0fb88' }          # Storage Queue Data Contributor
            'queue-look' { $line, '19e7f393-937e-4f77-808e-94535e297925' }          # Storage Queue Data Reader
        }
        if ($own) { $id = Get-TdOwnRole $c.Group "Touchdown $own $($c.Suffix)"; if ($id) { $role = $id } else { $own = '' } }
        $at = "$where/providers/Microsoft.Authorization/roleAssignments/$([guid]::NewGuid())"; $sub = ($c.Group -split '/')[2]
        $c.Made.Add($at)          # before the call, so it is also taken away when the answer never comes
        for ($n = 1; ; $n++) {
            $r = Invoke-Arm PUT "${at}?api-version=2022-04-01" @{ properties = @{ roleDefinitionId = "/subscriptions/$sub/providers/Microsoft.Authorization/roleDefinitions/$role"; principalId = $c.UserId; principalType = 'User'; description = $script:RightNote } } -Allow 400, 403, 404, 409
            if ($r.Code -ne 404 -or -not $own -or $n -ge 6) { break }; Start-Sleep 10          # right after the first build, Azure does not know the new role everywhere yet
        }
        if ($r.Code -ge 400) { [void]$c.Made.Remove($at) }
        if ($r.Code -eq 409) {
            # The person has this role here already, but it does not work yet. Whose is it?
            $x = Get-TdArmList "$where/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01&`$filter=atScope()" | Where-Object { $_.properties.scope -eq $where -and $_.properties.principalId -eq $c.UserId -and $_.properties.description -eq $script:RightNote -and ("$($_.properties.roleDefinitionId)" -split '/')[-1] -eq $role } | Select-Object -First 1
            if (-not $x) { $c.Tried[$key] = $true; return $true }          # the person's own, so it stays
            if ([string]$x.id -notin $c.Made) {
                $made = Get-TdRightTime $x
                if (-not $made) { Write-Host "  Your account has access to $(($where -split '/')[-1]) from a Touchdown script, but Azure does not say since when. It stays. Remove it in the Azure portal, under Access control (IAM), when no script runs."; $c.Tried[$key] = $true; return $true }
                if ($made -ge [DateTime]::UtcNow.AddHours(-$script:RightHours)) {
                    # Another script of this person can still be using it, so that one takes it away. When it does, Wait-TdRight asks here again, and then this script gets its own.
                    if (-not $c.Shared[$key]) { Write-Host '  Another Touchdown script gave your account access to this a short time ago. This script uses it too, and leaves it there.' }
                    $c.Shared[$key] = $true; $c.Tried.Remove($key); return $true
                }
                $c.Made.Add([string]$x.id); $c.Given[$key] = $made; $c.Shared.Remove($key); $c.Tried[$key] = $true; return $true          # left over from a script that was stopped, so it goes away at the end as well. With its old date: when yet another script takes it away first, the next no gives a new one
            }
        }
        elseif ($r.Code -eq 404) { $c.Tried.Remove($key); return $false }          # not made yet, so a later try can work
        elseif ($r.Code -ge 400) { return $false }
        if (-not $c.Said) { $c.Said = $true; Write-Host '  Azure is giving your account access to this. That can take a few minutes. It is taken away again at the end.' }
        $c.Shared.Remove($key); $c.Given[$key] = [DateTime]::UtcNow; $c.Tried[$key] = $true; $true
    } catch { $false }
}

function Wait-TdRight {
    <# Does a request. When Azure says no because a right is missing, it gives the right and tries again for up to ten minutes. Ask gives back something with Code, and Net when it is the network that says no. #>
    param([Parameter(Mandatory)][string]$Kind, [Parameter(Mandatory)][scriptblock]$Ask, [int]$Tries = 40, [int]$Seconds = 15, [string]$Queue)
    $r = & $Ask
    if ($r.Code -ne 403 -or $r.Net -or -not (Add-TdRight $Kind $Queue)) { return $r }
    $key = "$Kind $Queue".Trim()
    for ($n = 1; $r.Code -eq 403 -and $n -lt $Tries; $n++) { if ($script:RightFor.Shared[$key]) { [void](Add-TdRight $Kind $Queue) }; Start-Sleep $Seconds; $r = & $Ask }
    if ($r.Code -eq 403) { $script:RightFor.Tried[$key] = $false }          # waiting once is enough
    $r
}

function Stop-TdRight {
    <# Takes away what Add-TdRight gave. Never throws, so it does not hide a real problem. #>
    $c = $script:RightFor; $script:RightFor = $null; if (-not $c) { return }
    foreach ($at in $c.Made) {
        for ($n = 1; ; $n++) {
            try { [void](Invoke-Arm DELETE "${at}?api-version=2022-04-01" -Allow 404); break }
            catch { if ($n -ge 3) { Write-Warning "Your account still has access to $((($at -split '/providers/Microsoft.Authorization/')[0] -split '/')[-1]). Remove it in the Azure portal, under Access control (IAM). Its description starts with 'Touchdown: only while a script runs'."; break }; Start-Sleep 5 }
        }
    }
}

function Get-TdRightTime { param([Parameter(Mandatory)]$Right) if ($Right.properties.createdOn) { ([DateTime]$Right.properties.createdOn).ToUniversalTime() } }          # nothing when Azure does not say it

function Get-TdLeftRight {
    <# Every right a script gave that is still there. "finally" takes them away, but a window that is closed or a computer that stops never gets there. Id, Place, Who and Made (UTC, or nothing when Azure does not say it). #>
    param([Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][string]$Suffix)
    $rec = "$Group/providers/Microsoft.Storage/storageAccounts/touchdownrec$Suffix/blobServices/default/containers"
    $store = "$Group/providers/Microsoft.Storage/storageAccounts/touchdown$Suffix"
    # Only where a script gives one. The whole storage account: that is what version 1.4 and older did for the queues.
    $places = @($store, "$Group/providers/Microsoft.KeyVault/vaults/touchdown-$Suffix", "$rec/touchdown-access", "$rec/touchdown-config", "$rec/policy-records") + @('touchdown-notify', 'touchdown-history' | ForEach-Object { "$store/queueServices/default/queues/$_"; "$store/queueServices/default/queues/$_-poison" })
    foreach ($x in Get-TdArmList "$Group/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01") {          # without a filter, Azure also gives what is below the group
        if ($x.properties.scope -notin $places -or $x.properties.description -ne $script:RightNote) { continue }
        [pscustomobject]@{ Id = [string]$x.id; Place = ("$($x.properties.scope)" -split '/')[-1]; Who = [string]$x.properties.principalId; Made = (Get-TdRightTime $x) }
    }
}

function Remove-TdLeftRight {
    <# Takes away what a stopped script left. Only what is too old to belong to a script that runs now. Without a date nobody knows that, so then it stays and the person hears it. Never throws, because it runs in "finally".
       AtStart: says when there is a newer one, and is silent when this person may not look. #>
    param([Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][string]$Suffix, [DateTime]$NowUtc = [DateTime]::UtcNow, [switch]$AtStart)
    try {
        $all = @(try { Get-TdLeftRight $Group $Suffix } catch { if (-not $AtStart) { throw } }); $odd = @($all | Where-Object { -not $_.Made }); $old = @($all | Where-Object { $_.Made -and $_.Made -lt $NowUtc.AddHours(-$script:RightHours) }); $new = @($all | Where-Object { $_.Made -and $_ -notin $old })
        if ($odd.Count) { Write-Host "  A Touchdown script left access to $(@($odd.Place | Select-Object -Unique) -join ', '), but Azure does not say since when. It stays. Remove it in the Azure portal, under Access control (IAM), when no script runs." }
        if ($AtStart -and $new.Count) { Write-Host "  Another Touchdown script has access now ($(@($new.Place | Select-Object -Unique) -join ', ')). Was it stopped halfway? Then the next script that starts after $((@($new.Made | Sort-Object)[-1]).AddHours($script:RightHours).ToString('HH:mm', [Globalization.CultureInfo]::InvariantCulture)) UTC takes that access away." }
        if (-not $old.Count) { return }
        foreach ($x in $old) { [void](Invoke-Arm DELETE "$($x.Id)?api-version=2022-04-01" -Allow 404) }
        Write-Host "  Access that was left over from a script that stopped early is taken away ($(@($old.Place | Select-Object -Unique) -join ', '))."
    } catch { Write-Warning "Could not take away access that a stopped script left. Run this script again later. $($_.Exception.Message)" }
}

# ---------------------------------------------------------------- the files next to the checklist
function Get-TdConfigPlace {
    <# Who is an admin and where alerts go are in a container of their own, so somebody who may publish a checklist cannot change those. #>
    param([Parameter(Mandatory)][string]$Name)
    if ($Name -match '\A(access\.json|alerts\.json|access-old/|alerts-old/)') { 'touchdown-access' } else { 'touchdown-config' }
}

function Invoke-TdStoreFile {
    <# One request to one container, as the person running the script. #>
    param([Parameter(Mandatory)][string]$StorageName, [Parameter(Mandatory)][securestring]$Token, [Parameter(Mandatory)][string]$Container, [Parameter(Mandatory)][string]$Name, [hashtable]$Header = @{}, $Body)
    $a = @{ Method = 'Get'; Uri = "https://$StorageName.blob.core.windows.net/$Container/$Name"; Authentication = 'Bearer'; Token = $Token; SkipHttpErrorCheck = $true; Headers = @{ 'x-ms-version' = '2020-12-06' } + $Header }
    if ($null -ne $Body) { $a.Method = 'Put'; $a.Body = [byte[]]$Body; $a.ContentType = 'application/json; charset=utf-8'; $a.Headers['x-ms-blob-type'] = 'BlockBlob' }
    # AuthorizationFailure is the network limit of the account. No right helps against that.
    (Wait-TdRight $(if ($Container -eq 'touchdown-access') { 'access' } else { 'config' }) { $r = Invoke-WebRequest @a; [pscustomobject]@{ Code = [int]$r.StatusCode; Net = (Get-TdStoreError $r) -eq 'AuthorizationFailure'; Answer = $r } }).Answer
}

function Get-TdStoreError { param($Response) if ($Response.Headers) { [string]@($Response.Headers['x-ms-error-code'])[0] } else { '' } }

function Test-TdMoved {
    <# Is the move of this list complete? Then the old place never counts again, whatever is in it: people who may only write checklists can write there. Complete-TdOldFile leaves this note in the new place, where they cannot. #>
    param([Parameter(Mandatory)][string]$StorageName, [Parameter(Mandatory)][securestring]$Token, [Parameter(Mandatory)][string]$Name)
    $r = Invoke-TdStoreFile $StorageName $Token 'touchdown-access' "moved/$Name"
    if ($r.StatusCode -notin 200, 404) { throw "Could not see if $Name was moved (HTTP $($r.StatusCode))." }
    $r.StatusCode -eq 200
}

function Copy-TdOldFile {
    <# Before version 1.2, these two lists were next to the checklist. This copies one to its own container, for as long as the move is not complete. See Complete-TdOldFile.
       The copy remembers which old one it was made from. When the old one changed after that, and nobody changed the copy, it is copied again: an update that was stopped halfway loses nothing.
       Gives back true when something was copied, false when there was nothing to do. #>
    param([Parameter(Mandatory)][string]$StorageName, [Parameter(Mandatory)][securestring]$Token, [Parameter(Mandatory)][ValidateSet('access.json', 'alerts.json')][string]$Name)
    $new = Invoke-TdStoreFile $StorageName $Token 'touchdown-access' $Name
    if ($new.StatusCode -notin 200, 404) { throw "The file $Name could not be read (HTTP $($new.StatusCode))." }
    if ((Get-TdStoreError $new) -eq 'ContainerNotFound') { return $false }
    $from = if ($new.StatusCode -eq 200) { [string]@($new.Headers['x-ms-meta-copiedfrom'])[0] } else { '' }
    if ($new.StatusCode -eq 200 -and -not $from) { return $false }          # somebody changed it since, or it was never a copy
    if (Test-TdMoved $StorageName $Token $Name) { return $false }
    $old = Invoke-TdStoreFile $StorageName $Token 'touchdown-config' $Name
    if ($old.StatusCode -eq 404) { return $false }
    if ($old.StatusCode -ne 200) { throw "The file $Name could not be moved (HTTP $($old.StatusCode))." }
    $tag = ([string]@($old.Headers['ETag'])[0]).Trim('"'); if ($from -and $from -eq $tag) { return $false }
    $head = @{ 'x-ms-meta-copiedfrom' = $tag }; if ($from) { $head['If-Match'] = [string]@($new.Headers['ETag'])[0] } else { $head['If-None-Match'] = '*' }
    $who = [string]@($old.Headers['x-ms-meta-who'])[0]; if ($who) { $head['x-ms-meta-who'] = $who }
    $r = Invoke-TdStoreFile $StorageName $Token 'touchdown-access' $Name $head $old.RawContentStream.ToArray()
    if ($r.StatusCode -in 409, 412) { return $false }          # somebody else was first
    if ($r.StatusCode -ne 201) { throw "The file $Name could not be moved (HTTP $($r.StatusCode))." }
    $true
}

function Complete-TdOldFile {
    <# Ends the move of one list, when the new code is there and nothing uses the old place any more. In this order, so it can stop anywhere and run again:
       the copy loses its mark, so it is never copied again; the old list is made empty; and a note in the new place says it is complete.
       What somebody changed on the old page until the very last moment is taken along, because the old list is only emptied while it is still the one that was copied. #>
    param([Parameter(Mandatory)][string]$StorageName, [Parameter(Mandatory)][securestring]$Token, [Parameter(Mandatory)][ValidateSet('access.json', 'alerts.json')][string]$Name)
    $put = { param($Where, $To, $Head, $Bytes, [int[]]$Fine) $r = Invoke-TdStoreFile $StorageName $Token $Where $To $Head $Bytes; if ($r.StatusCode -ne 201 -and $r.StatusCode -notin $Fine) { throw "Moving $Name could not be finished (HTTP $($r.StatusCode))." }; $r }
    $one = { param($Answer, $Key) [string]@($Answer.Headers[$Key])[0] }
    $empty = [Text.Encoding]::UTF8.GetBytes($(if ($Name -eq 'access.json') { '{"people":[]}' } else { '{"places":[]}' }))
    $done = Test-TdMoved $StorageName $Token $Name; $from = ''; $mine = ''
    for ($n = 1; ; $n++) {
        $new = Invoke-TdStoreFile $StorageName $Token 'touchdown-access' $Name
        if ((Get-TdStoreError $new) -eq 'ContainerNotFound') { return }
        if ($new.StatusCode -notin 200, 404) { throw "The file $Name could not be read (HTTP $($new.StatusCode))." }
        $none = $new.StatusCode -eq 404; if ($none -or -not (& $one $new 'x-ms-meta-copiedfrom')) { break }          # there is none, or it is not a copy (any more)
        $h = @{ 'If-Match' = (& $one $new 'ETag') }; $who = & $one $new 'x-ms-meta-who'; if ($who) { $h['x-ms-meta-who'] = $who }
        $r = & $put 'touchdown-access' $Name $h $new.RawContentStream.ToArray() 412
        if ($r.StatusCode -eq 201) { if (-not $done) { $from = & $one $new 'x-ms-meta-copiedfrom'; $mine = & $one $r 'ETag' }; break }
        if ($n -ge 5) { throw "The file $Name keeps changing, so moving it could not be finished." }
    }
    for ($n = 1; ; $n++) {
        $old = Invoke-TdStoreFile $StorageName $Token 'touchdown-config' $Name; if ($old.StatusCode -eq 404) { break }
        if ($old.StatusCode -ne 200) { throw "The old file $Name could not be read (HTTP $($old.StatusCode))." }
        $bytes = [byte[]]$old.RawContentStream.ToArray(); $tag = & $one $old 'ETag'; $who = & $one $old 'x-ms-meta-who'; $by = @{}; if ($who) { $by['x-ms-meta-who'] = $who }
        if ($from -and $tag.Trim('"') -ne $from) {
            # Changed on the old page after it was copied. It only goes over our own copy, never over what somebody changed in the new place.
            $r = & $put 'touchdown-access' $Name (@{ 'If-Match' = $mine } + $by) $bytes 412
            if ($r.StatusCode -eq 201) { $from = $tag.Trim('"'); $mine = & $one $r 'ETag' } else { $from = '' }
        }
        if ([Convert]::ToBase64String($bytes) -ceq [Convert]::ToBase64String($empty)) { break }
        if ($none -and -not $done) { throw "The old file $Name is not copied yet." }          # it came right after the copying, so nothing else has it
        # A copy for people who want to look back, readable by the same people as before. Nothing ever reads a list from there.
        $copy = "history/$($Name -replace '\.json\z')-$([DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss', [Globalization.CultureInfo]::InvariantCulture))-$([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).Substring(0, 8).ToLowerInvariant()).json"
        [void](& $put 'touchdown-config' $copy (@{ 'If-None-Match' = '*' } + $by) $bytes (409, 412))
        if ((& $put 'touchdown-config' $Name @{ 'If-Match' = $tag } $empty 412).StatusCode -eq 201) { break }
        if ($n -ge 5) { throw "The old file $Name keeps changing, so moving it could not be finished." }
    }
    if (-not $done) { [void](& $put 'touchdown-access' "moved/$Name" @{ 'If-None-Match' = '*' } ([Text.Encoding]::UTF8.GetBytes('{"moved":true}')) (409, 412)) }
}

function Invoke-TdConfigFile {
    <# One request for a file of the online settings. It knows in which container each file is, also in a setup from before version 1.2. #>
    param([Parameter(Mandatory)][string]$StorageName, [Parameter(Mandatory)][securestring]$Token, [Parameter(Mandatory)][string]$Name, [hashtable]$Header = @{}, $Body)
    $in = Get-TdConfigPlace $Name; $ask = { param($Where) Invoke-TdStoreFile $StorageName $Token $Where $Name $Header $Body }
    if ($in -eq 'touchdown-config') { return & $ask $in }
    # A new file must not hide an old list, so making one looks at the old place first.
    if ($null -ne $Body -and $Header['If-None-Match'] -and $Name -in 'access.json', 'alerts.json') { [void](Copy-TdOldFile $StorageName $Token $Name) }
    $r = & $ask $in
    if ($r.StatusCode -ne 404) { return $r }
    if ((Get-TdStoreError $r) -eq 'ContainerNotFound') { return & $ask 'touchdown-config' }          # not updated yet, so the apps still look there
    if ($null -eq $Body -and $Name -in 'access.json', 'alerts.json') {
        if (Test-TdMoved $StorageName $Token $Name) { return $r }
        $old = & $ask 'touchdown-config'; if ($old.StatusCode -eq 404) { return $r }; if ($old.StatusCode -ne 200) { return $old }
        [void](Copy-TdOldFile $StorageName $Token $Name); return & $ask $in
    }
    $r
}

function Remove-TdOldRight {
    <# After an update: takes away the rights that version 1.2 does not need any more. Only exactly these: the app of the live view on the storage of the relay, and this person on the Key Vault and the checklist. Gives back what it did, in words.
       A right that somebody gave on purpose stays. The ones for a person that an older template made have a name that Azure works out from the group and the person. Azure gives those names back after the build: Made.
       What a script gave for a moment is for Remove-TdLeftRight. Anything else is not touched, also when it is the same role in the same place. #>
    param([Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][string]$Suffix, [Parameter(Mandatory)][string]$UserId, [string[]]$Made = @())
    $page = [string](Get-TdArmThing "$Group/providers/Microsoft.Web/sites/touchdown-live-${Suffix}?api-version=2023-12-01").identity.principalId
    $store = "$Group/providers/Microsoft.Storage/storageAccounts/touchdown$Suffix"; $rec = "$Group/providers/Microsoft.Storage/storageAccounts/touchdownrec$Suffix/blobServices/default/containers"; $vault = "$Group/providers/Microsoft.KeyVault/vaults/touchdown-$Suffix"
    $others = 0; $done = @{ page = 0; you = 0 }
    foreach ($place in $store, $vault, "$rec/touchdown-access", "$rec/touchdown-config", "$rec/policy-records") {
        foreach ($x in Get-TdArmList "$place/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01&`$filter=atScope()") {
            $p = $x.properties; if ($p.scope -ne $place) { continue }
            $role = ("$($p.roleDefinitionId)" -split '/')[-1]; $why = ''
            if ($place -eq $store -and $page -and $p.principalId -eq $page -and $role -in 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b', '76199698-9eea-4c19-bc75-cec21354c6b6') { $why = 'page' }
            elseif ($p.description -eq $script:RightNote) { continue }
            elseif ($place -eq "$rec/touchdown-config" -and $role -eq 'ba92f5b4-2d11-453d-a403-e96b0029c9fe' -and $p.principalId -eq $UserId -and $x.name -in $Made) { $why = 'you' }
            elseif ($place -eq $vault -and $role -eq 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7' -and $p.principalType -eq 'User') { if ($p.principalId -eq $UserId -and $x.name -in $Made) { $why = 'you' } elseif ($p.principalId -ne $UserId) { $others++ } }
            if ($why) { [void](Invoke-Arm DELETE "$($x.id)?api-version=2022-04-01" -Allow 404); $done[$why]++ }
        }
    }
    if ($done.page) { 'The live view no longer has access to the storage of the relay. It has its own now.' }
    if ($done.you) { 'Your account no longer has standing access to the alert links and the checklist. The scripts ask for it when they need it.' }
    if ($others) { "Other people still have standing access to the alert links in Key Vault (people: $others). Do they need it? Look in the Azure portal: touchdown-$Suffix, Access control (IAM)." }
}

# ---------------------------------------------------------------- who is an admin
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
        if ($n -eq 1) { Write-Host '  Waiting for the new permissions to start working.' }
        Start-Sleep $Seconds
    }
}

# ---------------------------------------------------------------- sign-in for the live view
function New-TdSignInBody {
    <# What the sign-in app should look like. Addresses it already has stay, because another relay in this company can use the same app.
       Drop: the address of an own name that is not used any more. ApplicationGroup: a sign-in says which groups the person is in, but only groups you added to this app. #>
    param($App, [Parameter(Mandatory)][string[]]$Address, [string[]]$Drop = @())
    $all = @(@($App.web.redirectUris) + $Address | Where-Object { $_ -and $_ -notin $Drop } | Select-Object -Unique)
    @{ displayName = 'Touchdown live view'; signInAudience = 'AzureADMyOrg'; groupMembershipClaims = 'ApplicationGroup'; web = @{ redirectUris = $all; implicitGrantSettings = @{ enableIdTokenIssuance = $true } } }
}

function Test-TdSignInApp {
    <# Is the sign-in app like that already? Then it is left alone, because only its owner or an administrator of apps may change it. #>
    param($App, [Parameter(Mandatory)][hashtable]$Body)
    $App.signInAudience -eq $Body.signInAudience -and $App.groupMembershipClaims -eq $Body.groupMembershipClaims -and $App.web.implicitGrantSettings.enableIdTokenIssuance -and -not @($Body.web.redirectUris | Where-Object { $_ -notin $App.web.redirectUris }).Count -and -not @($App.web.redirectUris | Where-Object { $_ -and $_ -notin $Body.web.redirectUris }).Count
}

function Get-TdSignInAddress { param([Parameter(Mandatory)][string]$Server) "https://$Server/.auth/login/aad/callback" }

function Find-TdSignInApp {
    <# The sign-in app of this live view, or nothing when there is none yet. By its client ID once the live view has one, because anybody who may register apps can make one with the same name.
       Stops when it is not certain which app is ours, or when the app would send sign-ins to an address nobody knows. Only reads. Id: the client ID the person gave, and then an address that is left over is only a warning. #>
    param([Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][string]$Suffix, [string]$Id, [string]$UserId, [string[]]$Own = @())
    $page = "$Group/providers/Microsoft.Web/sites/touchdown-live-$Suffix"; $known = $Id; $app = $null
    if (-not $known) { $known = [string](Get-TdArmProperty "$page/config/authsettingsV2/list?api-version=2023-12-01").identityProviders.azureActiveDirectory.registration.clientId }
    if ($known) {
        $app = @((Invoke-TdGraph GET "/applications?`$filter=appId eq '$known'").value | Where-Object { $_ })[0]
        if (-not $app -and $Id) { throw "There is no sign-in app with the client ID $Id in your Entra. Nothing was changed." }
    }
    $sure = [bool]$app
    if (-not $app) {
        $all = @((Invoke-TdGraph GET "/applications?`$filter=displayName eq 'Touchdown live view'").value | Where-Object { $_ })
        if ($all.Count -gt 1) { throw "Entra has $($all.Count) apps called 'Touchdown live view', with the client IDs $($all.appId -join ' and '). Look in Entra, under App registrations, which one is yours. Delete the other one, or run this again with -SignInAppId and the client ID. Nothing was changed." }
        $app = $all[0]
    }
    if (-not $app) { return }
    if (-not $sure -and (@($app.passwordCredentials | Where-Object { $_ }).Count + @($app.keyCredentials | Where-Object { $_ }).Count)) { throw "The app 'Touchdown live view' in Entra (client ID $($app.appId)) has a secret or a certificate. Touchdown never makes one, so somebody else can use this app. Find out who made it. If it is yours, run this again with -SignInAppId $($app.appId). Nothing was changed." }
    if (-not $sure -and $UserId) {
        $who = @(try { (Invoke-TdGraph GET "/applications/$($app.id)/owners?`$select=id").value | Where-Object { $_ -and $_.id -ne $UserId } } catch { })
        if ($who.Count) { Write-Warning "Somebody else also owns the app 'Touchdown live view' in Entra, so they can change it. Look under App registrations, Owners, if that is right." }
    }
    # Every Touchdown in this company may use the same app, so their addresses are fine.
    $fine = [Collections.Generic.List[string]]::new(); foreach ($n in @("touchdown-live-$Suffix.azurewebsites.net") + $Own) { if ($n) { $fine.Add((Get-TdSignInAddress $n)) } }
    $have = @(@($app.web.redirectUris) + @($app.spa.redirectUris) + @($app.publicClient.redirectUris) | Where-Object { $_ }); $left = @($have | Where-Object { $_ -notin $fine })
    if ($left.Count) {
        foreach ($r in @(try { Get-TdRelayApp } catch { })) { $fine.Add((Get-TdSignInAddress "touchdown-live-$($r.Suffix).azurewebsites.net")); try { $u = [string](Get-TdRelaySetting $r).TOUCHDOWN_LIVE_URL; if ($u) { $fine.Add((Get-TdSignInAddress ([uri]$u).Host)) } } catch { } }
        $left = @($have | Where-Object { $_ -notin $fine })
    }
    if ($left.Count) {
        $say = "The app 'Touchdown live view' in Entra still has reply addresses that belong to no Touchdown you can see: $($left -join ', '). Whoever gets such an address can receive sign-ins."
        if (-not $Id) { throw "$say Remove them in Entra: App registrations, Touchdown live view, Authentication. If they are right, run this again with -SignInAppId $($app.appId). Nothing was changed." }; Write-Warning $say
    }
    $app
}

# ---------------------------------------------------------------- what the apps may do in Microsoft Graph
$script:RelayGraph = 'DeviceManagementManagedDevices.Read.All', 'DeviceManagementServiceConfig.Read.All'
$script:LiveGraph = 'DeviceManagementApps.Read.All'          # only when an admin chose to look up apps in Intune from the Configurator. The live view has no other right
function Get-TdAppSearchRight {
    <# The assignments that let the live view read apps in Intune. Nothing when it is off. #>
    param([Parameter(Mandatory)][string]$LiveId, [Parameter(Mandatory)]$Graph, [object[]]$Have = @((Invoke-TdGraph GET "/servicePrincipals/$LiveId/appRoleAssignments").value))
    $role = @($Graph.appRoles | Where-Object value -eq $script:LiveGraph)[0]; if (-not $role) { return }
    $Have | Where-Object { $_ -and $_.resourceId -eq $Graph.id -and $_.appRoleId -eq $role.id }
}

function Test-TdAppSearch {
    <# May the live view read apps in Intune? $null when Azure or Entra does not say. Changes nothing. #>
    param([Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][string]$Suffix)
    try {
        $id = [string](Invoke-Arm GET "$Group/providers/Microsoft.Web/sites/touchdown-live-${Suffix}?api-version=2023-12-01").Data.identity.principalId; if (-not $id) { return $null }
        $graph = @((Invoke-TdGraph GET "/servicePrincipals?`$filter=appId eq '00000003-0000-0000-c000-000000000000'").value)[0]; [bool]@(Get-TdAppSearchRight $id $graph).Count
    } catch { $null }
}

function Set-TdAppSearch {
    <# Gives the live view the one right to read apps in Intune, or takes it away. Gives back what it did: given, there, taken or none. Every other right stays as it is. #>
    param([Parameter(Mandatory)][string]$LiveId, [Parameter(Mandatory)]$Graph, [Parameter(Mandatory)][bool]$On)
    $now = @(Get-TdAppSearchRight $LiveId $Graph); $need = 'Privileged Role Administrator'
    if (-not $On) {
        foreach ($a in $now) { [void](Invoke-TdGraph DELETE "/servicePrincipals/$LiveId/appRoleAssignments/$($a.id)" -Allow 404 -Need $need) }
        return $(if ($now.Count) { 'taken' } else { 'none' })
    }
    if ($now.Count) { return 'there' }
    $role = @($Graph.appRoles | Where-Object { $_.value -eq $script:LiveGraph -and $_.allowedMemberTypes -contains 'Application' })[0]; if (-not $role) { throw "Microsoft Graph has no permission called $script:LiveGraph." }
    [void](Invoke-TdGraph POST "/servicePrincipals/$LiveId/appRoleAssignments" @{ principalId = $LiveId; resourceId = $Graph.id; appRoleId = $role.id } -Need $need); 'given'
}

function Get-TdExtraRight {
    <# Names of the rights an app has in Entra beyond the ones Touchdown gives. Have: its appRoleAssignments. Graph: the service principal of Microsoft Graph, with its appRoles. #>
    param([object[]]$Have, [Parameter(Mandatory)]$Graph, [string[]]$Allowed = @())
    foreach ($h in $Have | Where-Object { $_ }) {
        if ($h.resourceId -ne $Graph.id) { "a right in $(if ($h.resourceDisplayName) { $h.resourceDisplayName } else { $h.resourceId })"; continue }
        $name = [string]@($Graph.appRoles | Where-Object id -eq $h.appRoleId)[0].value; if (-not $name) { $name = [string]$h.appRoleId }; if ($name -notin $Allowed) { $name }
    }
}

function Add-TdLiveViewer {
    <# Lets one person open the live view. $true when they were added, $false when they already could. AppId: the ID of the enterprise application. #>
    param([Parameter(Mandatory)][string]$AppId, [Parameter(Mandatory)][string]$UserId)
    if (@((Invoke-TdGraph GET "/users/$UserId/appRoleAssignments?`$filter=resourceId eq $AppId").value | Where-Object { $_ }).Count) { return $false }
    [void](Invoke-TdGraph POST "/servicePrincipals/$AppId/appRoleAssignedTo" @{ principalId = $UserId; resourceId = $AppId; appRoleId = [guid]::Empty.ToString() } -Need 'Cloud Application Administrator')
    $true
}
