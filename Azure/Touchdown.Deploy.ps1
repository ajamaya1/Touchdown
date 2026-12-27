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
    $table = Get-TdArmProperty "$Group/providers/Microsoft.OperationalInsights/workspaces/touchdown-logs/tables/TouchdownEvents_CL?api-version=2022-10-01"
    @{
        timeZone = [string]$app.TOUCHDOWN_TIMEZONE; recordRetentionDays = [int]$rule.immutabilityPeriodSinceCreationInDays
        retentionDays = [int]$table.retentionInDays; totalRetentionDays = [int]$table.totalRetentionInDays
    }
}

function Select-TdDeploySetting {
    <# What was asked for, else what is there now, else the default for a first run. #>
    param([Parameter(Mandatory)][hashtable]$Now, [hashtable]$Given = @{}, [switch]$ShortenRecordRetention)
    $days = if ($Given.RecordRetentionDays) { [int]$Given.RecordRetentionDays } elseif ($Now.recordRetentionDays) { $Now.recordRetentionDays } else { 365 }
    if ($days -lt $Now.recordRetentionDays -and -not $ShortenRecordRetention) {
        throw "Policy records are protected for $($Now.recordRetentionDays) days now. $days days is shorter, so nothing was changed. Add -ShortenRecordRetention if you are sure."
    }
    $out = @{ recordRetentionDays = $days; timeZone = $(if ($Given.TimeZone) { $Given.TimeZone } elseif ($Now.timeZone) { $Now.timeZone } else { 'America/Chicago' }) }
    foreach ($k in 'retentionDays', 'totalRetentionDays') { if ($Now[$k] -gt 0) { $out[$k] = $Now[$k] } }      # the log. Left out the first time, and the template has the default
    $out
}

# ---------------------------------------------------------------- sign-in for the live view
function New-TdSignInBody {
    <# What the sign-in app should look like. Addresses it already has stay, because another relay in this company can use the same app. #>
    param($App, [Parameter(Mandatory)][string]$Address)
    $all = @(@($App.web.redirectUris) + $Address | Where-Object { $_ } | Select-Object -Unique)
    @{ displayName = 'Touchdown live view'; signInAudience = 'AzureADMyOrg'; web = @{ redirectUris = $all; implicitGrantSettings = @{ enableIdTokenIssuance = $true } } }
}

function Add-TdLiveViewer {
    <# Lets one person open the live view. $true when they were added, $false when they already could. #>
    param([Parameter(Mandatory)][string]$Graph, [Parameter(Mandatory)][string]$AppId, [Parameter(Mandatory)][string]$UserId)
    $mine = (Invoke-MgGraphRequest GET "$Graph/users/$UserId/appRoleAssignments?`$filter=resourceId eq $AppId" -OutputType PSObject).value
    if ($mine) { return $false }
    Invoke-MgGraphRequest POST "$Graph/servicePrincipals/$AppId/appRoleAssignedTo" -Body (@{ principalId = $UserId; resourceId = $AppId; appRoleId = [guid]::Empty.ToString() } | ConvertTo-Json) -ContentType 'application/json' | Out-Null
    $true
}
