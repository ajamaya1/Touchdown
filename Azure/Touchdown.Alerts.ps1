<#
  Touchdown.Alerts.ps1
  The parts of Add-TouchdownAlerts.ps1 that decide something, so they can be tested without Azure or Teams. Loaded by that script, after Touchdown.Deploy.ps1.
#>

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
    <# A short name nobody has to think of, such as teams-it-alerts. #>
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

function Send-TdTestAlert {
    <# Asks the relay, through Azure, to send one test message. The relay sends it, so this tests the real road. #>
    param([Parameter(Mandatory)]$Relay, [Parameter(Mandatory)][string]$Name)
    [void](Invoke-Arm POST "$($Relay.Id)/hostruntime/admin/functions/Notify?api-version=2023-12-01" @{ input = (@{ Webhook = $Name; Type = 'test' } | ConvertTo-Json -Compress) })
}

function Send-TdAlertAgain {
    <# Asks the relay, through Azure, to send a past alert again to one place, with the real details of one run. DeviceId and RunId are the PartitionKey and RowKey of the run in the Runs table. #>
    param([Parameter(Mandatory)]$Relay, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$DeviceId, [Parameter(Mandatory)][string]$RunId, [ValidateSet('started', 'completed')][string]$Type = 'completed')
    [void](Invoke-Arm POST "$($Relay.Id)/hostruntime/admin/functions/Notify?api-version=2023-12-01" @{ input = (@{ Webhook = $Name; Type = $Type; Again = @{ DeviceId = $DeviceId; RunId = $RunId } } | ConvertTo-Json -Compress) })
}

function Send-TdReportNow {
    <# Asks the relay, through Azure, to send the daily summary of one day to one email place now. No day means yesterday. The one of the next morning still comes. #>
    param([Parameter(Mandatory)]$Relay, [Parameter(Mandatory)][string]$Name, [string]$Day)
    [void](Invoke-Arm POST "$($Relay.Id)/hostruntime/admin/functions/Notify?api-version=2023-12-01" @{ input = (@{ Webhook = $Name; Type = 'daily'; Ask = $true; Day = $Day } | ConvertTo-Json -Compress) })
}

function Get-TdHourText {
    <# The hour of the daily summary the way people say it. #>
    param($Hour)
    $n = 7; if ("$Hour" -match '\A([01]?[0-9]|2[0-3])\z') { $n = [int]$Hour }
    [DateTime]::Today.AddHours($n).ToString('h tt', [Globalization.CultureInfo]::InvariantCulture)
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
