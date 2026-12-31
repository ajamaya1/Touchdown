#Requires -Version 7.5
#Requires -Modules Az.Accounts
<#
  Sets up Touchdown alerts. Run it and answer the questions. The only thing to copy is a link from Teams.

      .\Azure\Add-TouchdownAlerts.ps1
      .\Azure\Add-TouchdownAlerts.ps1 -TenantId <company>      stops when you sign in to another company

  Teams: messages go to a link you make in one channel. Touchdown gets no permissions in Teams and can only post there.
  Email: messages come from one mailbox you pick. Touchdown cannot send from any other.

  Who can run it
    Both:   Owner or Contributor on the Touchdown resource group, Key Vault Secrets Officer on its vault, and Storage Blob Data Contributor on the container touchdown-config (whoever installed Touchdown has them)
    Teams:  someone in the team who can add a workflow to the channel
    Email:  Exchange Administrator
#>
[CmdletBinding()]
param([guid]$TenantId)          # which company: test or production
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Touchdown.Deploy.ps1"; . "$PSScriptRoot\Touchdown.Alerts.ps1"
function Step($t) { Write-Host "`n$t" -ForegroundColor Cyan }

Step 'Signing in to Azure'
$c = Connect-TdAzure "$TenantId"; $show = { Write-Host "  $($c.Account.Id) in $(Get-TdCompanyText $c.Tenant.Id)" }; & $show
if (-not (Read-TdYes 'Is this the right account and company?')) {
    $c = Connect-TdAzure "$TenantId" -Again; & $show
    if (-not (Read-TdYes 'And now?')) { throw 'Nothing was changed. Run this again with -TenantId and the ID of the right company.' }
}

Step 'Finding Touchdown'
$relays = @(Get-TdRelayApp)
if (-not $relays.Count) { throw 'There is no Touchdown in the subscriptions you can see. Run Deploy-TouchdownRelay.ps1 first, or sign in with another account.' }
$relay = if ($relays.Count -eq 1) { $relays[0] } else { Read-TdChoice 'Which Touchdown?' $relays { "$($_.Name) in $($_.Subscription)" } }
$set = Get-TdRelaySetting $relay; $vault = $set.TOUCHDOWN_VAULT; $storage = $set.TOUCHDOWN_RECORDS; Write-Host "  $($relay.Name) in $($relay.Subscription)"
$old = @(Get-TdAlert $vault $storage); $entry = $null
$ok = '\A[^@\s,;<>"'']+@[^@\s,;<>"'']+\.[^@\s,;<>"'']+\z'          # an email address

$do = (Read-TdChoice 'What would you like to do?' @(@{ Do = 'teams'; Text = 'Send alerts to a Teams channel' }, @{ Do = 'email'; Text = 'Send alerts by email' }, @{ Do = 'test'; Text = 'Send a test to a place that is already set up' }) { $_.Text }).Do
if ($do -eq 'test') {
    if (-not $old.Count) { throw 'No alerts are set up yet.' }
    $key = Get-TdAlertKey (Read-TdChoice 'Which one?' $old { $_.name })
} else {
    $at = Get-TdHourText $set.TOUCHDOWN_REPORT_HOUR
    $what = Read-TdChoice 'Which alerts?' @(
        @{ Text = 'Everything: start, finish, problems and policy answers'; Types = 'started', 'completed', 'overdue', 'failed', 'accepted', 'declined' }
        @{ Text = 'Start and finish'; Types = 'started', 'completed' }, @{ Text = 'Only problems'; Types = 'overdue', 'failed' }
        @{ Text = 'Start, finish and problems'; Types = 'started', 'completed', 'overdue', 'failed' }
        @{ Text = 'Policy answers, without technical details (for HR)'; Types = 'accepted', 'declined' }
        if ($do -eq 'email') { @{ Text = "A daily summary at $at of all setups of the day before"; Types = , 'daily' } }) { $_.Text }
    $entry = [ordered]@{ name = ''; kind = ''; types = @($what.Types); details = $what.Types -contains 'failed' -or $what.Types -contains 'started' }
}

if ($do -eq 'teams') {
    Write-Host "`nYou need a link from Teams. To make one:" -ForegroundColor Cyan
    Write-Host '  1. In Teams, open the menu (...) next to the channel, then Workflows.'
    Write-Host '  2. Pick "Send webhook alerts to a channel" and follow the steps.'
    Write-Host '  3. Copy the link it gives you.'
    do {
        $link = "$(ConvertFrom-SecureString (Read-Host 'Paste the link here (it stays hidden)' -AsSecureString) -AsPlainText)".Trim()
        $why = Get-TdLinkProblem teams $link -New; if ($why) { Write-Host "  $why" }
    } until (-not $why)
    do { $label = New-TdAlertName teams (Read-Host 'What should we call this channel? For example IT alerts') } until ($label -ne 'teams')
    do { $who = @("$(Read-Host 'Who should Teams alert by name? Email addresses with a comma between, or press Enter for nobody')" -split ',' | ForEach-Object Trim | Where-Object { $_ }) } until (-not @($who | Where-Object { $_ -notmatch $ok }).Count)
    $entry.name = $label; $entry.kind = 'teams'; $entry.url = $link; $entry.mention = $who
}
if ($do -eq 'email') {
    do { $from = "$(Read-Host "`nWhich mailbox should alerts come from? For example touchdown@yourcompany.com. If it does not exist, it can be made for you")".Trim() } until ($from -match $ok)
    do { $to = @("$(Read-Host 'Who should get them? Put a comma between addresses')" -split ',' | ForEach-Object Trim | Where-Object { $_ }) } until ($to.Count -and -not @($to | Where-Object { $_ -notmatch $ok }).Count)
    $oid = (Invoke-Arm GET "$($relay.Id)?api-version=2023-12-01").Data.identity.principalId
    $ask = { param($path) $r = Invoke-AzRestMethod -Method GET -Uri "https://graph.microsoft.com/v1.0/servicePrincipals/$oid$path"; if ($r.StatusCode -ne 200) { throw "Could not read the relay's identity in Entra (HTTP $($r.StatusCode)). Nothing was changed." }; $r.Content | ConvertFrom-Json }
    $appId = (& $ask '?$select=appId').appId
    # Mail.Send in Entra would let the relay send as anyone in the company, whatever Exchange says.
    if (@((& $ask '/appRoleAssignments').value | Where-Object appRoleId -eq 'b633e1c5-b582-4048-a93e-9f11b44c7e96').Count) { throw 'The relay has Mail.Send in Entra, so it could send as anyone. Take that away first. Nothing was changed.' }
    Step 'Signing in to Exchange, to let Touchdown send from that mailbox only'
    # A separate PowerShell, because the Exchange and Azure modules can get in each other's way.
    & (Get-Process -Id $PID).Path -NoProfile -File "$PSScriptRoot\Set-TouchdownMailbox.ps1" -Mailbox $from -RelayAppId $appId -RelayObjectId $oid -TenantId $c.Tenant.Id
    if ($LASTEXITCODE) { throw 'The mailbox is not ready, so no email alert was saved. The reason is above.' }
    if ($entry.types -contains 'daily') {
        $entry.details = Read-TdYes 'Include technical details: serial, model, Windows version and app errors?'
        do { $label = New-TdAlertName daily (Read-Host 'What should we call this summary? For example IT team') } until ($label -ne 'daily')      # its own name, so it does not take the place of other alerts to the same person
    } else { $label = New-TdAlertName email ($to[0] -split '@')[0] }
    $entry.name = $label; $entry.kind = 'email'; $entry.from = $from; $entry.to = $to
}

if ($entry) { $name = $entry.name; $key = Save-TdAlert $vault $storage $entry; Write-Host "`nSaved as $name." }

Step 'Sending a test'
for ($n = 1; ; $n++) { try { Send-TdTestAlert $relay $key; break } catch { if ($n -ge 6) { throw }; Write-Host '  The relay is still starting. Trying again.'; Start-Sleep 20 } }
Write-Host '  The relay has the test. It should show up within a minute.'
if ($do -eq 'email') { Write-Host '  The first time, Exchange can take up to 2 hours to allow it. If nothing comes, run this again later and pick the test.' }
if ($entry -and $entry.types -contains 'daily') { Write-Host "  The first summary comes at the next $at. To get yesterday's now: .\Azure\Send-TouchdownReport.ps1 -Name $name" }
