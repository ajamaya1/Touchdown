<#
  Touchdown.Alerts.ps1
  The parts of Add-TouchdownAlerts.ps1 that decide something, so they can be tested without Azure or Teams. Loaded by that script, after Touchdown.Deploy.ps1.
#>
$script:BotVersion = '1.0.0'          # raise this when the Teams app itself changes

# ---------------------------------------------------------------- questions
function Read-TdChoice {
    <# A numbered list. Gives back what was picked. #>
    param([Parameter(Mandatory)][string]$Title, [Parameter(Mandatory)][object[]]$From, [scriptblock]$Show = { $_ })
    Write-Host "`n$Title" -ForegroundColor Cyan
    for ($i = 0; $i -lt $From.Count; $i++) { Write-Host ('  {0}. {1}' -f ($i + 1), ($From[$i] | ForEach-Object $Show)) }
    while ($true) {
        $n = 0; $said = Read-Host "Type a number, 1 to $($From.Count)"
        if ([int]::TryParse($said, [ref]$n) -and $n -ge 1 -and $n -le $From.Count) { return $From[$n - 1] }
        Write-Host '  That number is not in the list.'
    }
}

function Read-TdYes { param([Parameter(Mandatory)][string]$Question) (Read-Host "$Question (Y or N)") -match '^\s*y' }

function New-TdAlertName {
    <# A short name nobody has to think of, such as bot-it-alerts. #>
    param([Parameter(Mandatory)][string]$Kind, [Parameter(Mandatory)][string]$Text)
    $n = ("$Kind-$Text".ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
    $n.Substring(0, [Math]::Min(40, $n.Length)).Trim('-')
}

# ---------------------------------------------------------------- the relay in Azure
function Get-TdRelayApp {
    <# Every Touchdown relay this person can see in Azure. #>
    foreach ($s in (Invoke-Arm GET '/subscriptions?api-version=2022-12-01').Data.value | Where-Object state -eq 'Enabled') {
        foreach ($x in (Invoke-Arm GET "$($s.id)/resources?`$filter=resourceType eq 'Microsoft.Web/sites'&api-version=2021-04-01").Data.value | Where-Object name -match '^touchdown-relay-[a-z0-9]+$') {
            [pscustomobject]@{ Id = $x.id; Name = $x.name; Suffix = $x.name -replace '^touchdown-relay-'; Group = $x.id -replace '/providers/.*$'; Location = $x.location; Subscription = $s.displayName }
        }
    }
}

function Get-TdRelaySetting { param([Parameter(Mandatory)]$Relay) (Invoke-Arm POST "$($Relay.Id)/config/appsettings/list?api-version=2023-12-01").Data.properties }

function Install-TdBot {
    <# Makes the bot and gives it to the relay. Safe to run again. No password: the bot is an identity that Azure looks after, and only the relay can use it. #>
    param([Parameter(Mandatory)]$Relay)
    $name = "touchdown-bot-$($Relay.Suffix)"
    $idPath = "$($Relay.Group)/providers/Microsoft.ManagedIdentity/userAssignedIdentities/$name"; $bot = "$($Relay.Group)/providers/Microsoft.BotService/botServices/$name"
    Register-TdProvider -Subscription ($Relay.Id -replace '/resourceGroups/.*$') -Name 'Microsoft.ManagedIdentity', 'Microsoft.BotService'
    $id = (Invoke-Arm PUT "${idPath}?api-version=2023-01-31" @{ location = $Relay.Location }).Data.properties
    [void](Invoke-Arm PUT "${bot}?api-version=2022-09-15" @{
        location = 'global'; kind = 'azurebot'; sku = @{ name = 'F0' }          # F0 is the free size
        properties = @{ displayName = 'Touchdown'; endpoint = ''; msaAppId = $id.clientId; msaAppType = 'UserAssignedMSI'; msaAppMSIResourceId = $idPath; msaAppTenantId = $id.tenantId; disableLocalAuth = $true }
    })
    [void](Invoke-Arm PUT "$bot/channels/MsTeamsChannel?api-version=2022-09-15" @{ location = 'global'; properties = @{ channelName = 'MsTeamsChannel'; properties = @{ isEnabled = $true } } })
    # Give it to the relay. Identities the relay already has stay.
    $have = @((Invoke-Arm GET "$($Relay.Id)?api-version=2023-12-01").Data.identity.userAssignedIdentities.PSObject.Properties.Name | Where-Object { $_ })
    if ($idPath -notin $have) {
        $all = @{ $idPath = @{} }; foreach ($h in $have) { $all[$h] = @{} }
        [void](Invoke-Arm PATCH "$($Relay.Id)?api-version=2023-12-01" @{ identity = @{ type = 'SystemAssigned, UserAssigned'; userAssignedIdentities = $all } })
    }
    $now = Get-TdRelaySetting $Relay
    if ($now.TOUCHDOWN_BOT_ID -ne $id.clientId -or $now.TOUCHDOWN_BOT_TENANT -ne $id.tenantId) {
        $all = @{}; foreach ($p in $now.PSObject.Properties) { $all[$p.Name] = $p.Value }          # Azure replaces the whole list, so all of it goes back
        $all.TOUCHDOWN_BOT_ID = $id.clientId; $all.TOUCHDOWN_BOT_TENANT = $id.tenantId
        [void](Invoke-Arm PUT "$($Relay.Id)/config/appsettings?api-version=2023-12-01" @{ properties = $all })
    }
    [string]$id.clientId
}

function Send-TdTestAlert {
    <# Asks the relay, through Azure, to send one test message. The relay sends it, so this tests the real road. #>
    param([Parameter(Mandatory)]$Relay, [Parameter(Mandatory)][string]$Name)
    [void](Invoke-Arm POST "$($Relay.Id)/hostruntime/admin/functions/Notify?api-version=2023-12-01" @{ input = (@{ Webhook = $Name; Type = 'test' } | ConvertTo-Json -Compress) })
}

# ---------------------------------------------------------------- the Teams app
function New-TdTeamsManifest {
    <# The small Teams app that carries the bot. It can only post. Nobody can chat with it, and it cannot read messages. #>
    param([Parameter(Mandatory)][guid]$BotId, [Parameter(Mandatory)][string]$Site)
    [ordered]@{
        '$schema' = 'https://developer.microsoft.com/json-schemas/teams/v1.17/MicrosoftTeams.schema.json'; manifestVersion = '1.17'; version = $script:BotVersion; id = "$BotId"
        developer = [ordered]@{ name = 'Touchdown'; websiteUrl = $Site; privacyUrl = $Site; termsOfUseUrl = $Site }
        name = [ordered]@{ short = 'Touchdown'; full = 'Touchdown setup alerts' }
        description = [ordered]@{ short = 'Tells IT when a new computer starts and finishes setup.'; full = 'Touchdown posts a message in this channel when a new computer starts its setup, finishes, or needs help. It only posts. It cannot read your messages.' }
        icons = [ordered]@{ color = 'color.png'; outline = 'outline.png' }; accentColor = '#0B5C6B'
        bots = @([ordered]@{ botId = "$BotId"; scopes = @('team'); isNotificationOnly = $true; supportsFiles = $false })
    }
}

function New-TdTeamsPackage {
    param([Parameter(Mandatory)][guid]$BotId, [Parameter(Mandatory)][string]$Site, [Parameter(Mandatory)][string]$Path)
    $work = Join-Path ([IO.Path]::GetTempPath()) "touchdown-app-$([guid]::NewGuid())"; [void](New-Item -ItemType Directory $work)
    try {
        New-TdTeamsManifest $BotId $Site | ConvertTo-Json -Depth 6 | Set-Content "$work\manifest.json" -Encoding utf8NoBOM
        Copy-Item "$PSScriptRoot\Teams\color.png", "$PSScriptRoot\Teams\outline.png" $work
        Compress-Archive "$work\*" $Path -Force
    } finally { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }
}

function Publish-TdTeamsApp {
    <# Puts the app in the company's own Teams app list and gives back its number. Nothing when this person may not: then a Teams admin uploads the file. #>
    param([Parameter(Mandatory)][guid]$BotId, [Parameter(Mandatory)][string]$Package)
    $g = 'https://graph.microsoft.com/v1.0/appCatalogs/teamsApps'
    $have = (Invoke-MgGraphRequest GET "$g`?`$filter=externalId eq '$BotId' and distributionMethod eq 'organization'&`$expand=appDefinitions" -OutputType PSObject).value | Select-Object -First 1
    if ($have -and $script:BotVersion -in @($have.appDefinitions.version)) { return $have.id }
    $status = 0
    $r = Invoke-MgGraphRequest POST $(if ($have) { "$g/$($have.id)/appDefinitions" } else { $g }) -InputFilePath $Package -ContentType 'application/zip' -OutputType PSObject -SkipHttpErrorCheck -StatusCodeVariable status
    if ($status -in 401, 403) { return }
    if ($status -ge 400) { throw "Teams did not take the app (HTTP $status): $($r.error.message)" }
    if ($have) { $have.id } else { $r.id }
}

function Add-TdTeamApp {
    <# Adds the app to one team. $false when it was already there. #>
    param([Parameter(Mandatory)][string]$TeamId, [Parameter(Mandatory)][string]$AppId)
    $u = "https://graph.microsoft.com/v1.0/teams/$TeamId/installedApps"
    if (@((Invoke-MgGraphRequest GET "$u`?`$expand=teamsApp&`$filter=teamsApp/id eq '$AppId'" -OutputType PSObject).value).Count) { return $false }
    [void](Invoke-MgGraphRequest POST $u -Body (@{ 'teamsApp@odata.bind' = "https://graph.microsoft.com/v1.0/appCatalogs/teamsApps/$AppId" } | ConvertTo-Json) -ContentType 'application/json')
    $true
}

# ---------------------------------------------------------------- where alerts go, kept in Key Vault
function Get-TdVaultLogin { $t = (Get-AzAccessToken -ResourceUrl 'https://vault.azure.net').Token; if ($t -isnot [securestring]) { $t = ConvertTo-SecureString $t -AsPlainText -Force }; @{ Authentication = 'Bearer'; Token = $t } }

function Get-TdAlert {
    <# Every place alerts go now. #>
    param([Parameter(Mandatory)][string]$Vault)
    $login = Get-TdVaultLogin; $status = 0
    $r = Invoke-RestMethod "https://$Vault.vault.azure.net/secrets/touchdown-webhooks?api-version=7.4" @login -SkipHttpErrorCheck -StatusCodeVariable status
    if ($status -notin 200, 404) { throw "Key Vault said no (HTTP $status). You need the role Key Vault Secrets Officer on $Vault." }
    if ($status -eq 200) { $r.value | ConvertFrom-Json }
}

function Join-TdAlert {
    <# Adds one place, or replaces the one with the same name. The others stay as they are. #>
    param([object[]]$Now, [Parameter(Mandatory)]$Entry)
    @($Now | Where-Object { $_ -and $_.name -ne $Entry.name }) + [pscustomobject]$Entry
}

function Save-TdAlert {
    param([Parameter(Mandatory)][string]$Vault, [Parameter(Mandatory)]$Entry)
    $all = @(Join-TdAlert @(Get-TdAlert $Vault) $Entry); $login = Get-TdVaultLogin
    [void](Invoke-RestMethod "https://$Vault.vault.azure.net/secrets/touchdown-webhooks?api-version=7.4" -Method Put @login -ContentType 'application/json' -Body (@{ value = (ConvertTo-Json $all -Compress -Depth 5) } | ConvertTo-Json))
}
