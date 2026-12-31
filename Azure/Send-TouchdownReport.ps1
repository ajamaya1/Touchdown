#Requires -Version 7.5
#Requires -Modules Az.Accounts
<#
  Sends the daily summary of one day to one email place now, without waiting for the morning. The one of the next morning still comes.

      .\Azure\Send-TouchdownReport.ps1                                     yesterday. Asks which place when there is more than one
      .\Azure\Send-TouchdownReport.ps1 -Name daily-it-team -Day 2026-12-27

  The relay sends it, from its own mailbox and with its own identity, so this also tests the road the morning email takes.
  The place must be an email place that is already set up. Make one with Add-TouchdownAlerts.ps1.
  It also comes when there were no setups on that day. Then it says so.

  You need: Owner or Contributor on the Touchdown resource group, and what you need to read the alert places: Storage Blob Data Contributor on the container touchdown-config,
  and Key Vault Secrets Officer when they were never moved to alerts.json (whoever installed Touchdown has both)
#>
[CmdletBinding()]
param(
    [string]$Name,
    [string]$Day,         # like 2026-12-27, in the relay's time zone. Left out: yesterday. Today works too, and shows the day so far
    [guid]$TenantId       # which company: test or production. Stops when you sign in to another one
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Touchdown.Deploy.ps1"; . "$PSScriptRoot\Touchdown.Alerts.ps1"
if ($Day) { $d = [DateTime]::MinValue; if (-not [DateTime]::TryParseExact($Day, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$d)) { throw "'$Day' is not a day. Write it like 2026-12-27. Nothing was sent." } }

$c = Connect-TdAzure "$TenantId"; Write-Host "$($c.Account.Id) in $(Get-TdCompanyText $c.Tenant.Id)"
$relays = @(Get-TdRelayApp)
if (-not $relays.Count) { throw 'There is no Touchdown in the subscriptions you can see. Sign in with another account, using Connect-AzAccount.' }
$relay = if ($relays.Count -eq 1) { $relays[0] } else { Read-TdChoice 'Which Touchdown?' $relays { "$($_.Name) in $($_.Subscription)" } }
$set = Get-TdRelaySetting $relay; $places = @(Get-TdAlert $set.TOUCHDOWN_VAULT $set.TOUCHDOWN_RECORDS | Where-Object kind -eq 'email')
if (-not $places.Count) { throw 'No email place is set up yet. Run Add-TouchdownAlerts.ps1 first.' }
if ($Name) { $place = Find-TdAlert $places $Name; if (-not $place) { throw "There is no email place called '$Name'. There is: $($places.name -join ', '). Nothing was sent." } }
else { $place = if ($places.Count -eq 1) { $places[0] } else { Read-TdChoice 'Send it to which place?' $places { "$($_.name) ($($_.to -join ', '))" } } }

Send-TdReportNow -Relay $relay -Name (Get-TdAlertKey $place) -Day $Day
Write-Host "$($relay.Name) has it. The summary of $(if ($Day) { $Day } else { 'yesterday' }) goes to $($place.to -join ', ') and should arrive within a few minutes."
Write-Host 'If nothing comes: search FunctionAppLogs in touchdown-logs for "daily summary". It says why. A new mailbox permission can take 2 hours to work.'
