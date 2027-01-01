<#
  Touchdown.Alerts.ps1
  The parts of Add-TouchdownAlerts.ps1 that decide something, so they can be tested without Azure or Teams. Loaded by the scripts here that have to do with alerts, after Touchdown.Deploy.ps1.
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

# ---------------------------------------------------------------- where alerts go
# alerts.json, next to the checklist, has every place. Each link is a secret of its own in Key Vault: alert-<id>.
# A setup from before that file has everything in one secret, touchdown-webhooks. It keeps working until Deploy-TouchdownRelay.ps1 moves it.
. "$PSScriptRoot\..\Relay\Modules\Touchdown.Relay\Touchdown.PlaceRules.ps1"          # the same rules as the page and the relay

function Invoke-TdVault {
    <# Reads one secret, or saves it. Gives back the HTTP code and the value. Never throws the real error, because it can hold a link.
       When a script called Start-TdRight, a missing right is given first: to save one, or to read, never both at once. #>
    param([Parameter(Mandatory)][string]$Vault, [Parameter(Mandatory)][string]$Secret, [string]$Value)
    $a = @{ Uri = "https://$Vault.vault.azure.net/secrets/${Secret}?api-version=7.4"; Authentication = 'Bearer'; Token = (Get-TdLogin 'https://vault.azure.net'); SkipHttpErrorCheck = $true }
    if ($PSBoundParameters.ContainsKey('Value')) { $a.Method = 'Put'; $a.ContentType = 'application/json; charset=utf-8'; $a.Body = [Text.Encoding]::UTF8.GetBytes((@{ value = $Value } | ConvertTo-Json)) }
    $r = Wait-TdRight $(if ($PSBoundParameters.ContainsKey('Value')) { 'link' } else { 'vault' }) { $status = 0; try { $r = Invoke-RestMethod @a -StatusCodeVariable status } catch { throw "Key Vault $Vault did not answer. Try again." }; [pscustomobject]@{ Code = $status; Net = "$($r.error.innererror.code)" -eq 'ForbiddenByFirewall'; Value = $(if ($status -eq 200) { [string]$r.value }) } }
    [pscustomobject]@{ Code = $r.Code; Value = $r.Value }
}

function Get-TdOldAlert {
    <# The list from before alerts.json. #>
    param([Parameter(Mandatory)][string]$Vault)
    $r = Invoke-TdVault $Vault 'touchdown-webhooks'
    if ($r.Code -notin 200, 404) { throw "Key Vault said no (HTTP $($r.Code)). You need Owner on the resource group of Touchdown, or the role Key Vault Secrets Officer on $Vault. A new role can take a few minutes to start working." }
    if ($r.Code -eq 200) { try { $r.Value | ConvertFrom-Json } catch { throw 'The list of alert places in Key Vault is damaged. Nothing was changed.' } }
}

function Get-TdOldType {
    <# What a place from before gets. Entries from before the six choices only have "events". There, completed also means accepted, and failed also means overdue. #>
    param([Parameter(Mandatory)]$Entry)
    if ($Entry.PSObject.Properties['types']) { $Entry.types } else { foreach ($e in $Entry.events) { $e; if ($e -eq 'completed') { 'accepted' } elseif ($e -eq 'failed') { 'overdue' } } }
}

function Get-TdAlertStore {
    <# Every place alerts go now, and which way they are kept. New: in alerts.json. #>
    param([Parameter(Mandatory)][string]$Vault, [Parameter(Mandatory)][string]$Storage)
    $r = Invoke-TdConfigFile $Storage (Get-TdLogin 'https://storage.azure.com/') 'alerts.json'
    if ($r.StatusCode -eq 404) { return [pscustomobject]@{ New = $false; ETag = ''; Places = @(Get-TdOldAlert $Vault) } }
    if ($r.StatusCode -eq 403) { throw 'Your account is not allowed to open the container touchdown-access (HTTP 403). You need Owner on the resource group of Touchdown, or Storage Blob Data Contributor on that container. Or the storage account does not let this network in. Nothing was changed.' }
    if ($r.StatusCode -ne 200) { throw "The list of alert places could not be read (HTTP $($r.StatusCode)). Nothing was changed." }
    $json = try { [Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray()).TrimStart([char]0xFEFF) | ConvertFrom-Json -AsHashtable -DateKind String } catch { }
    $x = ConvertFrom-TdPlaceList $json
    if ($x.Problems.Count) { throw "alerts.json is damaged. $($x.Problems -join ' ') Nothing was changed." }
    [pscustomobject]@{ New = $true; ETag = [string]@($r.Headers['ETag'])[0]; Places = @($x.Places | ForEach-Object { [pscustomobject]$_ }) }
}

function Get-TdAlert { param([Parameter(Mandatory)][string]$Vault, [Parameter(Mandatory)][string]$Storage) (Get-TdAlertStore $Vault $Storage).Places }
function Get-TdAlertKey { param([Parameter(Mandatory)]$Place) if ($Place.PSObject.Properties['id']) { $Place.id } else { $Place.name } }      # what the relay calls it
function Find-TdAlert { param([object[]]$In, [Parameter(Mandatory)][string]$Name) @(@($In | Where-Object { $_ -and $_.name -eq $Name }) + @($In | Where-Object { $_ -and $_.PSObject.Properties['id'] -and $_.id -eq $Name }))[0] }

function Select-TdAlertName {
    <# The name to save an alert place under. When there is one with that name already, it asks: replace it, or add another one with a number after its name? Nothing is replaced without that answer.
       Kind: a name that belongs to another kind can never be replaced, so then it only takes the next free one. #>
    param([object[]]$In, [Parameter(Mandatory)][string]$Name, [string]$Kind)
    $was = Find-TdAlert $In $Name; if (-not $was) { return $Name }
    for ($n = 2; ; $n++) { $end = "-$n"; $free = $Name.Substring(0, [Math]::Min(40 - $end.Length, $Name.Length)).TrimEnd('-') + $end; if (-not (Find-TdAlert $In $free)) { break } }
    if ($Kind -and $was.kind -ne $Kind) { return $free }
    $gets = @(Get-TdOldType $was) -join ', '; $to = @($was.to | Where-Object { $_ }) -join ', '
    $do = Read-TdChoice "There is an alert place called $($was.name) already. It gets: $gets$(if ($to) { ", to $to" })." @(@{ Do = 'add'; Text = "Keep it, and add this one as $free" }, @{ Do = 'replace'; Text = "Replace $($was.name) with this one" }) { $_.Text }
    if ($do.Do -eq 'replace') { $was.name } else { $free }
}

function Join-TdAlert {
    <# Adds one place, or replaces the one with the same name. The others stay as they are. #>
    param([object[]]$Now, [Parameter(Mandatory)]$Entry)
    @($Now | Where-Object { $_ -and $_.name -ne $Entry.name }) + [pscustomobject]$Entry
}

function Save-TdAlertFile {
    <# Puts the whole list online, only when nobody else changed it in the meantime. $false when somebody did. #>
    param([Parameter(Mandatory)][string]$Storage, [object[]]$Place, [Parameter(Mandatory)][hashtable]$Only)
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json ([ordered]@{ places = @($Place | Where-Object { $_ }) }) -Depth 5))
    $code = (Invoke-TdConfigFile $Storage (Get-TdLogin 'https://storage.azure.com/') 'alerts.json' $Only $bytes).StatusCode
    if ($code -in 409, 412) { return $false }
    if ($code -ne 201) { throw "The list of alert places could not be saved (HTTP $code)." }
    $true
}

function Save-TdOldAlert { param([Parameter(Mandatory)][string]$Vault, [object[]]$Place) $r = Invoke-TdVault $Vault 'touchdown-webhooks' -Value (ConvertTo-Json @($Place | Where-Object { $_ }) -Compress -Depth 5); if ($r.Code -ne 200) { throw "The list could not be saved in Key Vault (HTTP $($r.Code))." } }

function Save-TdAlert {
    <# Adds a place, or replaces the one with the same name, the way this setup keeps them. Gives back what the relay calls it. #>
    param([Parameter(Mandatory)][string]$Vault, [Parameter(Mandatory)][string]$Storage, [Parameter(Mandatory)]$Entry)
    $now = Get-TdAlertStore $Vault $Storage
    if ($Entry.url) { $why = Get-TdLinkProblem $Entry.kind $Entry.url -New; if ($why) { throw "$why Nothing was changed." } }
    if (-not $now.New) { Save-TdOldAlert $Vault (Join-TdAlert $now.Places $Entry); return $Entry.name }
    $was = Find-TdAlert $now.Places $Entry.name
    if ($was -and $was.kind -ne $Entry.kind) { throw "$($was.name) is an alert place for $($was.kind) already. Choose another name, or remove that one first. Nothing was changed." }
    $id = if ($was) { $was.id } else { New-TdPlaceId $Entry.kind $Entry.name @($now.Places | ForEach-Object id) ([guid]::NewGuid().ToString('N').Substring(0, 6)) }
    $x = ConvertFrom-TdPlace @{ id = $id; name = $(if ($was) { $was.name } else { $Entry.name }); kind = $Entry.kind; types = @($Entry.types); details = [bool]($Entry.details ?? $true); hide = @(if ($was) { $was.hide }); mention = @($Entry.mention | Where-Object { $_ }); from = [string]$Entry.from; to = @($Entry.to | Where-Object { $_ }) }
    if ($was -and 'daily' -cin $x.Place.types -and $was.PSObject.Properties['report']) { $x.Place.report = $was.report }          # how the report comes is chosen in the Configurator
    if ($x.Problems.Count) { throw "$($x.Problems -join ' ') Nothing was changed." }
    if (-not $was -and $now.Places.Count -ge $script:MaxPlaces) { throw "There is room for $script:MaxPlaces alert places. Remove one first. Nothing was changed." }
    # The link first: a place without a link would lose alerts.
    if ($Entry.url) { $r = Invoke-TdVault $Vault "alert-$id" -Value $Entry.url; if ($r.Code -ne 200) { throw "The link could not be saved in Key Vault (HTTP $($r.Code)). Nothing was changed." } }
    $all = @(if ($was) { foreach ($o in $now.Places) { if ($o.id -eq $id) { $x.Place } else { $o } } } else { $now.Places; $x.Place })
    if (-not (Save-TdAlertFile $Storage $all @{ 'If-Match' = $now.ETag })) { throw 'Someone else changed the alerts just now. Run this again.' }
    $id
}

function Remove-TdAlert {
    <# Takes a place out of the list, then writes over its link. #>
    param([Parameter(Mandatory)][string]$Vault, [Parameter(Mandatory)][string]$Storage, [Parameter(Mandatory)][string]$Name)
    $now = Get-TdAlertStore $Vault $Storage; $was = Find-TdAlert $now.Places $Name; if (-not $was) { throw "There is no alert place called $Name. Nothing was changed." }
    if (-not $now.New) { return Save-TdOldAlert $Vault @($now.Places | Where-Object name -ne $Name) }
    if (-not (Save-TdAlertFile $Storage @($now.Places | Where-Object id -ne $was.id) @{ 'If-Match' = $now.ETag })) { throw 'Someone else changed the alerts just now. Run this again.' }
    if ($was.kind -ne 'email') { $r = Invoke-TdVault $Vault "alert-$($was.id)" -Value 'removed'; if ($r.Code -ne 200) { Write-Warning "The alert place is removed, but its link is still in Key Vault as alert-$($was.id) (HTTP $($r.Code))." } }
}

function Get-TdAlertLink {
    <# The link of one place, for a test from this computer. #>
    param([Parameter(Mandatory)][string]$Vault, [Parameter(Mandatory)]$Place)
    if (-not $Place.PSObject.Properties['id']) { return $Place.url }
    $r = Invoke-TdVault $Vault "alert-$($Place.id)"; if ($r.Code -ne 200 -or $r.Value -eq 'removed') { throw "There is no link for $($Place.name) (HTTP $($r.Code))." }
    $why = Get-TdLinkProblem $Place.kind $r.Value; if ($why) { throw $why }; $r.Value
}

# ---------------------------------------------------------------- moving the list from before, once
function ConvertFrom-TdOldAlert {
    <# Turns the list from before into places, each with its link. Problems: what cannot be moved without a change. Left: places that get no alerts today either. #>
    param([object[]]$Old)
    $out = [Collections.Generic.List[object]]::new(); $bad = [Collections.Generic.List[string]]::new(); $left = [Collections.Generic.List[string]]::new()
    $Old = @($Old | Where-Object { $_ }); $names = @($Old | ForEach-Object { [string]$_.name })
    foreach ($o in $Old) {
        $name = ConvertTo-TdPlaceName ([string]$o.name); $shown = if ($name) { "'$name'" } else { 'A place without a name' }
        $types = @(Get-TdOldType $o | Where-Object { $_ -in $script:PlaceTypes -and ($_ -ne 'daily' -or $o.kind -eq 'email') } | ForEach-Object { "$_".ToLowerInvariant() } | Select-Object -Unique)
        if (-not $types.Count) { $left.Add($shown); continue }
        if (@($names | Where-Object { $_ -eq [string]$o.name }).Count -gt 1) { $bad.Add("$shown is in the list more than once."); continue }
        # The old name stays the id when it can, so messages that wait in the queue still find their place. A new id is never the old name of another place.
        $id = if ([string]$o.name -cmatch $script:PlaceId) { [string]$o.name } else { New-TdPlaceId ([string]$o.kind) $name @($names; $out | ForEach-Object { $_.Place.id }) }
        $mail = $o.kind -eq 'email'
        $x = ConvertFrom-TdPlace @{ id = $id; name = $name; kind = "$($o.kind)".ToLowerInvariant(); types = $types; details = $o.details -ne $false; mention = @(if ($o.kind -eq 'teams') { $o.mention | Where-Object { $_ } }); from = $(if ($mail) { [string]$o.from } else { '' }); to = @(if ($mail) { $o.to | Where-Object { $_ } }) }
        $why = @($x.Problems) + @(if (-not $mail) { Get-TdLinkProblem "$($o.kind)".ToLowerInvariant() ([string]$o.url).Trim() }) | Where-Object { $_ }
        if ($why) { $bad.Add("${shown}: $($why -join ' ')") } else { $out.Add([pscustomobject]@{ Place = $x.Place; Link = $(if (-not $mail) { ([string]$o.url).Trim() }) }) }
    }
    if ($out.Count -gt $script:MaxPlaces) { $bad.Add("There are $($out.Count) alert places, and there is room for $script:MaxPlaces.") }
    [pscustomobject]@{ Items = $out.ToArray(); Problems = $bad.ToArray(); Left = $left.ToArray() }
}

function Move-TdAlert {
    <# Makes alerts.json from the list from before, once. Says how many places it moved, or nothing when the file is there already. The links go first and the file last, because the relay switches over the moment the file is there.
       All or nothing: when one place cannot be moved, everything stays the old way, so no alert is lost. The old secret stays as it is. #>
    param([Parameter(Mandatory)][string]$Vault, [Parameter(Mandatory)][string]$Storage, [int]$Tries = 10, [int]$Seconds = 20)
    $wait = {
        param([scriptblock]$Ask)
        for ($n = 1; ; $n++) { $r = & $Ask; if (($r.Code ?? $r.StatusCode) -ne 403 -or $n -ge $Tries) { return $r }; if ($n -eq 1) { Write-Host '  Waiting for the new permissions to start working.' }; Start-Sleep $Seconds }
    }
    $code = (& $wait { Invoke-TdConfigFile $Storage (Get-TdLogin 'https://storage.azure.com/') 'alerts.json' }).StatusCode
    if ($code -eq 200) { return }
    if ($code -ne 404) { throw "The list of alert places could not be read (HTTP $code)." }
    [void](& $wait { Invoke-TdVault $Vault 'touchdown-webhooks' })
    $x = ConvertFrom-TdOldAlert @(Get-TdOldAlert $Vault)
    if ($x.Problems.Count) { throw "These alert places cannot be moved: $($x.Problems -join ' ') Nothing was moved, and alerts keep working the way they did. Repair or remove them with Set-TouchdownWebhook.ps1, then run this again." }
    foreach ($i in $x.Items | Where-Object Link) { $r = Invoke-TdVault $Vault "alert-$($i.Place.id)" -Value $i.Link; if ($r.Code -ne 200) { throw "A link could not be saved in Key Vault (HTTP $($r.Code)). Nothing was moved, and alerts keep working the way they did." } }
    if (-not (Save-TdAlertFile $Storage @($x.Items | ForEach-Object Place) @{ 'If-None-Match' = '*' })) { return }          # someone else was first
    if ($x.Left.Count) { Write-Warning "Not moved, because no alerts were chosen for them: $($x.Left -join ', ')." }
    $x.Items.Count
}
