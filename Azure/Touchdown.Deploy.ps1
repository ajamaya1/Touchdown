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
function Get-TdArmProperty {
    <# The properties of one thing in Azure, or nothing when it is not there. Any other problem stops the script: guessing could shorten how long records are protected. #>
    param([string]$Path, [string]$Method = 'GET')
    $r = Invoke-Arm $Method $Path -Allow 404, 409
    if ($r.Code -eq 409 -and $r.Data.error.code -ne 'MissingSubscriptionRegistration') { throw "Azure said no (409): $($r.Data.error.message)" }      # that one means a new subscription, so nothing is there
    if ($r.Code -lt 400) { $r.Data.properties }
}

function Get-TdDeploySetting {
    <# What an earlier run, or a person since then, has set. Only reads. Empty for what is not there. #>
    param([Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][string]$Suffix)
    $rule  = Get-TdArmProperty "$Group/providers/Microsoft.Storage/storageAccounts/touchdownrec$Suffix/blobServices/default/containers/policy-records/immutabilityPolicies/default?api-version=2023-05-01"
    $app   = Get-TdArmProperty "$Group/providers/Microsoft.Web/sites/touchdown-relay-$Suffix/config/appsettings/list?api-version=2023-12-01" -Method POST      # Azure wants a POST to show settings
    $push  = Invoke-Arm GET "$Group/providers/Microsoft.SignalRService/signalR/touchdown-signalr-${Suffix}?api-version=2023-02-01" -Allow 400, 404, 409      # 400 and 409: never used in this subscription
    $table = Get-TdArmProperty "$Group/providers/Microsoft.OperationalInsights/workspaces/touchdown-logs/tables/TouchdownEvents_CL?api-version=2022-10-01"
    @{
        timeZone = [string]$app.TOUCHDOWN_TIMEZONE; runDays = $app.TOUCHDOWN_RUN_DAYS -as [int]; recordRetentionDays = [int]$rule.immutabilityPeriodSinceCreationInDays
        retentionDays = [int]$table.retentionInDays; totalRetentionDays = [int]$table.totalRetentionInDays
        reportHour = [string]$app.TOUCHDOWN_REPORT_HOUR; reportWhenQuiet = [string]$app.TOUCHDOWN_REPORT_QUIET -eq 'true'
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
    # Instant updates stay on once they are on. -LiveUpdates:$false turns them off.
    if ($(if ($Given.ContainsKey('LiveUpdates')) { $Given.LiveUpdates } else { $Now.liveUpdates })) {
        $out.liveUpdates = $true; $out.liveUpdatesSku = $(if ($Given.LiveUpdatesSku) { $Given.LiveUpdatesSku } elseif ($Now.liveUpdatesSku) { $Now.liveUpdatesSku } else { 'Free_F1' })
        if ($out.liveUpdatesSku -notin 'Free_F1', 'Standard_S1') { throw "SignalR has the size $($out.liveUpdatesSku) now, which this script does not know. Nothing was changed. Add -LiveUpdatesSku Standard_S1 or Free_F1 to change it." }
        if ($out.liveUpdatesSku -eq 'Standard_S1' -and $Now.liveUpdatesSku -eq 'Standard_S1' -and $Now.liveUpdatesUnits -gt 1) { $out.liveUpdatesUnits = $Now.liveUpdatesUnits }
    }
    foreach ($k in 'retentionDays', 'totalRetentionDays') { if ($Now[$k] -gt 0) { $out[$k] = $Now[$k] } }      # the log. Left out the first time, and the template has the default
    $out
}

function Register-TdProvider {
    <# Asks Azure to switch on the services Touchdown needs, and waits until it has. A new subscription takes a minute or two. #>
    param([Parameter(Mandatory)][string]$Subscription, [Parameter(Mandatory)][string[]]$Name, [int]$Tries = 36, [int]$Seconds = 5)
    foreach ($p in $Name) { [void](Invoke-Arm POST "$Subscription/providers/$p/register?api-version=2021-04-01") }
    foreach ($p in $Name) {
        for ($n = 1; (Invoke-Arm GET "$Subscription/providers/${p}?api-version=2021-04-01").Data.registrationState -ne 'Registered'; $n++) {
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

function Add-TdLiveViewer {
    <# Lets one person open the live view. $true when they were added, $false when they already could. #>
    param([Parameter(Mandatory)][string]$Graph, [Parameter(Mandatory)][string]$AppId, [Parameter(Mandatory)][string]$UserId)
    $mine = (Invoke-MgGraphRequest GET "$Graph/users/$UserId/appRoleAssignments?`$filter=resourceId eq $AppId" -OutputType PSObject).value
    if ($mine) { return $false }
    Invoke-MgGraphRequest POST "$Graph/servicePrincipals/$AppId/appRoleAssignedTo" -Body (@{ principalId = $UserId; resourceId = $AppId; appRoleId = [guid]::Empty.ToString() } | ConvertTo-Json) -ContentType 'application/json' | Out-Null
    $true
}
