#Requires -Version 7.4
#Requires -Modules Az.Accounts, Microsoft.Graph.Authentication
<#
  Sets up Touchdown alerts. Run it and answer the questions. There are no IDs or addresses to copy.

      .\Azure\Add-TouchdownAlerts.ps1

  Teams: messages come from "Touchdown", its own bot, not from a person.
  Email: messages come from one mailbox you pick. Touchdown cannot send from any other.

  Who can run it
    Both:   Owner or Contributor on the Touchdown resource group, and Key Vault Secrets Officer (whoever installed Touchdown has it)
    Teams:  Teams Administrator, and an owner of the team. Without the admin role it makes a file for your Teams admin to upload
    Email:  Exchange Administrator
#>
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Touchdown.Deploy.ps1"; . "$PSScriptRoot\Touchdown.Alerts.ps1"
function Step($t) { Write-Host "`n$t" -ForegroundColor Cyan }

Step 'Signing in to Azure'
if (-not (Get-AzContext)) { Connect-AzAccount | Out-Null }
$c = Get-AzContext; Write-Host "  $($c.Account.Id)"
if (-not (Read-TdYes 'Is this the right account?')) { Connect-AzAccount | Out-Null; $c = Get-AzContext; Write-Host "  $($c.Account.Id)" }

Step 'Finding Touchdown'
$relays = @(Get-TdRelayApp)
if (-not $relays.Count) { throw 'There is no Touchdown in the subscriptions you can see. Run Deploy-TouchdownRelay.ps1 first, or sign in with another account.' }
$relay = if ($relays.Count -eq 1) { $relays[0] } else { Read-TdChoice 'Which Touchdown?' $relays { "$($_.Name) in $($_.Subscription)" } }
$set = Get-TdRelaySetting $relay; $vault = $set.TOUCHDOWN_VAULT; Write-Host "  $($relay.Name)"
$old = @(Get-TdAlert $vault); $entry = $null

$do = (Read-TdChoice 'What would you like to do?' @(@{ Do = 'teams'; Text = 'Send alerts to a Teams channel' }, @{ Do = 'email'; Text = 'Send alerts by email' }, @{ Do = 'test'; Text = 'Send a test to a place that is already set up' }) { $_.Text }).Do
if ($do -eq 'test') {
    if (-not $old.Count) { throw 'No alerts are set up yet.' }
    $name = (Read-TdChoice 'Which one?' $old { $_.name }).name
} else {
    $what = Read-TdChoice 'Which alerts?' @(
        @{ Text = 'Everything: start, finish, problems and policy answers'; Types = 'started', 'completed', 'overdue', 'failed', 'accepted', 'declined' }
        @{ Text = 'Start and finish'; Types = 'started', 'completed' }, @{ Text = 'Only problems'; Types = 'overdue', 'failed' }
        @{ Text = 'Start, finish and problems'; Types = 'started', 'completed', 'overdue', 'failed' }
        @{ Text = 'Policy answers, without technical details (for HR)'; Types = 'accepted', 'declined' }) { $_.Text }
    $entry = [ordered]@{ name = ''; kind = ''; types = @($what.Types); details = $what.Types -contains 'failed' -or $what.Types -contains 'started' }
}

if ($do -eq 'teams') {
    Step 'Signing in to Teams'
    Connect-MgGraph -TenantId $c.Tenant.Id -NoWelcome -Scopes 'Team.ReadBasic.All', 'Channel.ReadBasic.All', 'AppCatalog.ReadWrite.All', 'TeamsAppInstallation.ReadWriteForTeam', 'User.ReadBasic.All'
    $g = 'https://graph.microsoft.com/v1.0'
    $teams = @((Invoke-MgGraphRequest GET "$g/me/joinedTeams?`$select=id,displayName" -OutputType PSObject).value | Sort-Object displayName)
    if (-not $teams.Count) { throw 'You are not in any team. Ask to be added to the team first.' }
    $team = Read-TdChoice 'Which team?' $teams { $_.displayName }
    # Private and shared channels have extra rules for bots, so they are not in the list.
    $channels = @((Invoke-MgGraphRequest GET "$g/teams/$($team.id)/channels?`$select=id,displayName,membershipType" -OutputType PSObject).value | Where-Object membershipType -eq 'standard' | Sort-Object displayName)
    $channel = Read-TdChoice 'Which channel? (private and shared channels are not in this list)' $channels { $_.displayName }
    $who = @()
    while ($mail = "$(Read-Host "`nWho should be mentioned by name, so Teams alerts them? Type an email address, or press Enter to go on")".Trim()) {
        $status = 0; $u = Invoke-MgGraphRequest GET "$g/users/$([uri]::EscapeDataString($mail))?`$select=id,displayName" -OutputType PSObject -SkipHttpErrorCheck -StatusCodeVariable status
        if ($status -eq 200) { $who += [ordered]@{ id = $u.id; name = $u.displayName }; Write-Host "  Added $($u.displayName)" } else { Write-Host '  Nobody here has that address.' }
    }

    Step 'Making the Touchdown bot (free)'
    $bot = Install-TdBot $relay
    $zip = Join-Path $PWD 'Touchdown-Teams-app.zip'; New-TdTeamsPackage -BotId $bot -Site $set.TOUCHDOWN_LIVE_URL -Path $zip
    Step 'Adding the Touchdown app to your team'
    $app = Publish-TdTeamsApp -BotId $bot -Package $zip
    if (-not $app) {
        Write-Warning "This one step needs a Teams Administrator. Send them this file: $zip"
        Write-Host '  In the Teams admin center they open Teams apps, Manage apps, Upload new app, and pick the file. Then run this again.'; return
    }
    [void](Add-TdTeamApp -TeamId $team.id -AppId $app); Remove-Item $zip -ErrorAction SilentlyContinue
    $entry.name = New-TdAlertName bot "$($team.displayName)-$($channel.displayName)"; $entry.kind = 'bot'; $entry.channel = $channel.id; $entry.mention = $who
}

if ($do -eq 'email') {
    $ok = '\A[^@\s,;<>"'']+@[^@\s,;<>"'']+\.[^@\s,;<>"'']+\z'
    do { $from = "$(Read-Host "`nWhich mailbox should alerts come from? For example touchdown@yourcompany.com. If it does not exist, it can be made for you")".Trim() } until ($from -match $ok)
    do { $to = @("$(Read-Host 'Who should get them? Put a comma between addresses')" -split ',' | ForEach-Object Trim | Where-Object { $_ }) } until ($to.Count -and -not @($to | Where-Object { $_ -notmatch $ok }).Count)
    $oid = (Invoke-Arm GET "$($relay.Id)?api-version=2023-12-01").Data.identity.principalId
    $ask = { param($path) $r = Invoke-AzRestMethod -Method GET -Uri "https://graph.microsoft.com/v1.0/servicePrincipals/$oid$path"; if ($r.StatusCode -ne 200) { throw "Could not read the relay's identity in Entra (HTTP $($r.StatusCode)). Nothing was changed." }; $r.Content | ConvertFrom-Json }
    $appId = (& $ask '?$select=appId').appId
    # Mail.Send in Entra would let the relay send as anyone in the company, whatever Exchange says.
    if (@((& $ask '/appRoleAssignments').value | Where-Object appRoleId -eq 'b633e1c5-b582-4048-a93e-9f11b44c7e96').Count) { throw 'The relay has Mail.Send in Entra, so it could send as anyone. Take that away first. Nothing was changed.' }
    Step 'Signing in to Exchange, to let Touchdown send from that mailbox only'
    # A separate PowerShell, because the Exchange and Azure modules can get in each other's way.
    & (Get-Process -Id $PID).Path -NoProfile -File "$PSScriptRoot\Set-TouchdownMailbox.ps1" -Mailbox $from -RelayAppId $appId -RelayObjectId $oid
    if ($LASTEXITCODE) { throw 'The mailbox is not ready, so no email alert was saved. The reason is above.' }
    $entry.name = New-TdAlertName email ($to[0] -split '@')[0]; $entry.kind = 'email'; $entry.from = $from; $entry.to = $to
}

if ($entry) { Save-TdAlert $vault $entry; $name = $entry.name; Write-Host "`nSaved as $name." }

Step 'Sending a test'
for ($n = 1; ; $n++) { try { Send-TdTestAlert $relay $name; break } catch { if ($n -ge 6) { throw }; Write-Host '  The relay is still starting. Trying again.'; Start-Sleep 20 } }
Write-Host '  The relay has the test. It should show up within a minute.'
if ($do -eq 'email') { Write-Host '  The first time, Exchange can take up to 2 hours to allow it. If nothing comes, run this again later and pick the test.' }
