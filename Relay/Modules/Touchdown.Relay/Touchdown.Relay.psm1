#Requires -Version 7.5
<#
  Touchdown.Relay.psm1
  The relay's brain. The Azure Functions are thin wrappers around this module.

  A report goes through these steps:
    1. Is the certificate one Intune issued, and still in date?
    2. Is that device in OUR Intune?
    3. Is the report well formed?
    4. Queue the history and the Teams/Slack messages, then update the live status.

  The relay signs in to everything with its managed identity. No keys in code or settings.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Tokens      = @{}
$script:DeviceCache = @{}
$script:HookCache   = $null
$script:StyleCache  = $null

$script:MaxBodyChars  = 60000
$script:MaxEvents     = 25
$script:EventTypes    = 'started', 'check', 'paused', 'resumed', 'overdue', 'completed', 'failed', 'accepted'
$script:CheckStatuses = 'waiting', 'ok', 'late'

# ---------------------------------------------------------------- plumbing
function Get-TdSetting {
    param([Parameter(Mandatory)][string]$Name, [string]$Default)
    $v = [Environment]::GetEnvironmentVariable($Name)
    if ($v) { return $v }
    if ($PSBoundParameters.ContainsKey('Default')) { return $Default }
    throw "The setting $Name is missing."
}

function Get-TdToken {
    param([Parameter(Mandatory)][string]$Resource)
    $hit = $script:Tokens[$Resource]
    if ($hit -and $hit.Expires -gt [DateTimeOffset]::UtcNow.AddMinutes(5)) { return $hit.Token }
    $uri = '{0}?api-version=2019-08-01&resource={1}' -f (Get-TdSetting IDENTITY_ENDPOINT), [uri]::EscapeDataString($Resource)
    $r = Invoke-RestMethod -Uri $uri -Headers @{ 'X-IDENTITY-HEADER' = (Get-TdSetting IDENTITY_HEADER) } -TimeoutSec 15
    $script:Tokens[$Resource] = @{ Token = $r.access_token; Expires = [DateTimeOffset]::FromUnixTimeSeconds([long]$r.expires_on) }
    $r.access_token
}

function Get-TdStorageHeader {
    @{
        Authorization  = 'Bearer ' + (Get-TdToken 'https://storage.azure.com/')
        'x-ms-version' = '2020-12-06'
        'x-ms-date'    = [DateTime]::UtcNow.ToString('R')
        Accept         = 'application/json;odata=nometadata'
    }
}

function Limit-TdText {
    # Strips control characters and caps the length of anything a device sent us.
    param($Value, [int]$Max = 120)
    if ($null -eq $Value) { return '' }
    $s = ([string]$Value -replace '\p{C}', ' ').Trim()
    if ($s.Length -gt $Max) { $s.Substring(0, $Max) } else { $s }
}

function ConvertTo-TdUtc {
    param($Value)
    $d = [DateTimeOffset]::MinValue
    $style = [Globalization.DateTimeStyles]::AssumeUniversal
    if (-not [DateTimeOffset]::TryParse([string]$Value, [Globalization.CultureInfo]::InvariantCulture, $style, [ref]$d)) { return $null }
    $d.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ')
}

# ---------------------------------------------------------------- who is calling
function ConvertFrom-TdPem {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Pem)
    $all = [Security.Cryptography.X509Certificates.X509Certificate2Collection]::new()
    if ($Pem) { $all.ImportFromPem($Pem) }
    , $all
}

function Test-TdClientCertificate {
    <# Azure passes along the certificate but does NOT check who issued it. This does. #>
    param(
        [string]$Header,                              # base64, from X-ARR-ClientCert
        [Parameter(Mandatory)]$TrustedCa              # X509Certificate2Collection
    )
    $no = { param($why) [pscustomobject]@{ Ok = $false; DeviceId = $null; Reason = $why } }

    if (-not $Header) { return & $no 'No certificate was sent.' }
    if ($TrustedCa.Count -eq 0) { return & $no 'No trusted Intune certificates are configured, so everything is refused.' }
    try {
        $cert = [Security.Cryptography.X509Certificates.X509CertificateLoader]::LoadCertificate([Convert]::FromBase64String($Header))
    } catch { return & $no 'The certificate could not be read.' }

    $chain = [Security.Cryptography.X509Certificates.X509Chain]::new()
    try {
        $p = $chain.ChainPolicy
        $p.TrustMode = 'CustomRootTrust'
        $p.RevocationMode = 'NoCheck'                 # removed devices are caught by the Intune lookup
        $p.DisableCertificateDownloads = $true
        [void]$p.ApplicationPolicy.Add([Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.2'))   # client authentication
        foreach ($ca in $TrustedCa) {
            if ($ca.Subject -eq $ca.Issuer) { [void]$p.CustomTrustStore.Add($ca) } else { [void]$p.ExtraStore.Add($ca) }
        }
        if (-not $chain.Build($cert)) {
            $why = ($chain.ChainStatus | ForEach-Object Status | Select-Object -Unique) -join ', '
            return & $no "Not a certificate we trust ($why). Issuer: $(Limit-TdText $cert.Issuer 160)"
        }
        $id = [guid]::Empty
        $cn = $cert.GetNameInfo([Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
        if (-not [guid]::TryParse($cn, [ref]$id)) { return & $no 'The certificate does not name an Intune device.' }
        [pscustomobject]@{ Ok = $true; DeviceId = $id.ToString(); Reason = '' }
    } finally { $chain.Dispose(); $cert.Dispose() }
}

function Get-TdDevice {
    <# Returns the Intune record, or $null when the device is not ours. #>
    param([Parameter(Mandatory)][string]$DeviceId)
    $hit = $script:DeviceCache[$DeviceId]
    if ($hit -and $hit.Expires -gt [DateTime]::UtcNow) { return $hit.Device }
    $uri = "https://graph.microsoft.com/v1.0/deviceManagement/managedDevices/$DeviceId`?`$select=id,deviceName,serialNumber,userPrincipalName"
    $status = 0
    $r = Invoke-RestMethod -Uri $uri -Headers @{ Authorization = 'Bearer ' + (Get-TdToken 'https://graph.microsoft.com') } -SkipHttpErrorCheck -StatusCodeVariable status -TimeoutSec 20
    if ($status -eq 404 -or $status -eq 400) { return $null }
    if ($status -ne 200) { throw "Intune lookup failed with HTTP $status." }
    if ($script:DeviceCache.Count -gt 500) { $script:DeviceCache = @{} }
    $script:DeviceCache[$DeviceId] = @{ Device = $r; Expires = [DateTime]::UtcNow.AddMinutes(10) }
    $r
}

# ---------------------------------------------------------------- the report
function ConvertFrom-TdReport {
    <# Turns the raw body into a clean object, or throws a message that is safe to send back. #>
    param([string]$Body)
    if (-not $Body) { throw 'The report is empty.' }
    if ($Body.Length -gt $script:MaxBodyChars) { throw 'The report is too large.' }
    try { $j = $Body | ConvertFrom-Json -AsHashtable -Depth 8 -DateKind String } catch { throw 'The report is not valid JSON.' }
    if ($j -isnot [Collections.IDictionary] -or $j['schema'] -ne 1) { throw 'Unknown report format.' }

    $run = [guid]::Empty
    if (-not [guid]::TryParse([string]$j['runId'], [ref]$run)) { throw 'runId is not valid.' }
    $started = ConvertTo-TdUtc $j['startedUtc']
    if (-not $started) { throw 'startedUtc is not valid.' }

    $items = @(foreach ($i in @($j['items'])) {
        if ($i -isnot [Collections.IDictionary] -or -not $i['id']) { throw 'An item is not valid.' }
        [ordered]@{ id = (Limit-TdText $i['id'] 40); name = (Limit-TdText $i['name'] 60); required = [bool]$i['required'] }
    })
    if ($items.Count -gt 30) { throw 'Too many items.' }

    $raw = @($j['events'] | Where-Object { $null -ne $_ })
    if ($raw.Count -gt $script:MaxEvents) { throw 'Too many events.' }
    $events = @(foreach ($e in $raw) {
        $seq = 0
        if ($e -isnot [Collections.IDictionary]) { throw 'An event is not valid.' }
        if (-not [int]::TryParse([string]$e['seq'], [ref]$seq) -or $seq -lt 1) { throw 'An event number is not valid.' }
        if ($e['type'] -notin $script:EventTypes) { throw 'Unknown event type.' }
        $when = ConvertTo-TdUtc $e['timeUtc']
        if (-not $when) { throw 'An event time is not valid.' }
        if ($e['type'] -eq 'check' -and $e['status'] -notin $script:CheckStatuses) { throw 'Unknown check status.' }
        [pscustomobject]@{
            Seq = $seq; Type = [string]$e['type']; TimeUtc = $when
            ItemId = (Limit-TdText $e['itemId'] 40); Status = (Limit-TdText $e['status'] 20); Detail = (Limit-TdText $e['detail'] 300)
        }
    })

    [pscustomobject]@{
        RunId = $run.ToString(); StartedUtc = $started
        User = (Limit-TdText $j['user'] 120); DeviceName = (Limit-TdText $j['deviceName'] 64); Serial = (Limit-TdText $j['serial'] 64)
        OsBuild = (Limit-TdText $j['osBuild'] 40); AppVersion = (Limit-TdText $j['appVersion'] 20)
        Items = $items; Events = @($events | Sort-Object Seq)
    }
}

function Update-TdRun {
    <# Pure: previous status + report = new status, plus which events are new. #>
    param($Previous, [Parameter(Mandatory)]$Report, [Parameter(Mandatory)]$Device, [Parameter(Mandatory)][string]$DeviceId, [Parameter(Mandatory)][string]$NowUtc)
    $lastSeq = 0; $state = 'active'; $finished = ''; $accepted = ''; $checks = [ordered]@{}
    if ($Previous) {
        $lastSeq = [int]$Previous.LastSeq; $state = $Previous.State; $finished = $Previous.FinishedUtc; $accepted = [string]$Previous.PSObject.Properties['AcceptedUtc'].Value
        foreach ($c in @($Previous.ChecksJson | ConvertFrom-Json -DateKind String)) {
            $checks[$c.id] = [ordered]@{ id = $c.id; name = $c.name; required = [bool]$c.required; status = $c.status; timeUtc = $c.timeUtc }
        }
    }
    foreach ($i in $Report.Items) {
        if (-not $checks.Contains($i.id)) { $checks[$i.id] = [ordered]@{ id = $i.id; name = $i.name; required = $i.required; status = 'waiting'; timeUtc = '' } }
    }
    $new = @($Report.Events | Where-Object { $_.Seq -gt $lastSeq })
    foreach ($e in $new) {
        $lastSeq = $e.Seq
        switch ($e.Type) {
            'check'     { if ($checks.Contains($e.ItemId)) { $checks[$e.ItemId].status = $e.Status; $checks[$e.ItemId].timeUtc = $e.TimeUtc } }
            'started'   { $state = 'active'; $finished = '' }
            'resumed'   { $state = 'active' }
            'paused'    { $state = 'paused' }
            'overdue'   { $state = 'overdue' }
            'completed' { $state = 'completed'; $finished = $e.TimeUtc }
            'failed'    { $state = 'failed'; $finished = $e.TimeUtc }
            'accepted'  { $accepted = $e.TimeUtc }
        }
    }
    # Intune's own name and serial win over what the device says about itself.
    $name   = if ($Device.deviceName)   { $Device.deviceName }   else { $Report.DeviceName }
    $serial = if ($Device.serialNumber) { $Device.serialNumber } else { $Report.Serial }
    [pscustomobject]@{
        New = $new
        Run = [pscustomobject][ordered]@{
            PartitionKey = $DeviceId; RowKey = $Report.RunId
            DeviceName = $name; Serial = $serial; User = $Report.User
            OsBuild = $Report.OsBuild; AppVersion = $Report.AppVersion
            State = $state; StartedUtc = $Report.StartedUtc; FinishedUtc = $finished; AcceptedUtc = $accepted; LastSeenUtc = $NowUtc
            LastSeq = $lastSeq; ChecksJson = (ConvertTo-Json @($checks.Values) -Compress -Depth 4)
        }
    }
}

# ---------------------------------------------------------------- storage
function Get-TdRunUri {
    param([string]$DeviceId, [string]$RunId)
    "https://$(Get-TdSetting TOUCHDOWN_STORAGE).table.core.windows.net/Runs(PartitionKey='$DeviceId',RowKey='$RunId')"
}

function Get-TdRun {
    param([Parameter(Mandatory)][string]$DeviceId, [Parameter(Mandatory)][string]$RunId)
    $status = 0
    $r = Invoke-RestMethod -Uri (Get-TdRunUri $DeviceId $RunId) -Headers (Get-TdStorageHeader) -SkipHttpErrorCheck -StatusCodeVariable status -TimeoutSec 15
    if ($status -eq 404) { return $null }
    if ($status -ne 200) { throw "Reading the live status failed with HTTP $status." }
    $r
}

function Save-TdRun {
    param([Parameter(Mandatory)]$Run)
    $body = [Text.Encoding]::UTF8.GetBytes(($Run | ConvertTo-Json -Depth 4 -Compress))
    [void](Invoke-RestMethod -Method Put -Uri (Get-TdRunUri $Run.PartitionKey $Run.RowKey) -Headers (Get-TdStorageHeader) -Body $body -ContentType 'application/json' -TimeoutSec 15)
}

function Add-TdQueueMessage {
    param([Parameter(Mandatory)][ValidateSet('touchdown-history', 'touchdown-notify')][string]$Queue, [Parameter(Mandatory)]$Message)
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($Message | ConvertTo-Json -Depth 6 -Compress)))
    $uri = "https://$(Get-TdSetting TOUCHDOWN_STORAGE).queue.core.windows.net/$Queue/messages"
    [void](Invoke-WebRequest -Method Post -Uri $uri -Headers (Get-TdStorageHeader) -Body "<QueueMessage><MessageText>$b64</MessageText></QueueMessage>" -ContentType 'application/xml' -TimeoutSec 15)
}

# ---------------------------------------------------------------- history (Log Analytics)
function ConvertTo-TdHistoryRow {
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)]$Events, [Parameter(Mandatory)][string]$NowUtc)
    $names = @{}
    foreach ($c in @($Run.ChecksJson | ConvertFrom-Json -DateKind String)) { $names[$c.id] = $c.name }
    foreach ($e in $Events) {
        [ordered]@{
            TimeGenerated = $NowUtc; EventTime = $e.TimeUtc; RunId = $Run.RowKey; Seq = $e.Seq; EventType = $e.Type
            DeviceId = $Run.PartitionKey; DeviceName = $Run.DeviceName; Serial = $Run.Serial; UserName = $Run.User
            ItemId = $e.ItemId; ItemName = [string]$names[$e.ItemId]; ItemStatus = $e.Status; Detail = $e.Detail
            OsBuild = $Run.OsBuild; AppVersion = $Run.AppVersion
            MinutesSinceStart = [Math]::Round(([DateTimeOffset]$e.TimeUtc - [DateTimeOffset]$Run.StartedUtc).TotalMinutes, 1)
        }
    }
}

function Send-TdHistory {
    param([Parameter(Mandatory)][object[]]$Row)
    $uri = '{0}/dataCollectionRules/{1}/streams/Custom-TouchdownEvents_CL?api-version=2023-01-01' -f (Get-TdSetting TOUCHDOWN_DCR_ENDPOINT).TrimEnd('/'), (Get-TdSetting TOUCHDOWN_DCR_ID)
    $body = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json @($Row) -Depth 4 -Compress))
    [void](Invoke-RestMethod -Method Post -Uri $uri -Headers @{ Authorization = 'Bearer ' + (Get-TdToken 'https://monitor.azure.com') } -Body $body -ContentType 'application/json' -TimeoutSec 30)
}

# ---------------------------------------------------------------- Teams and Slack
function ConvertFrom-TdWebhookList {
    param([string]$Json)
    if (-not $Json) { return }
    foreach ($w in @($Json | ConvertFrom-Json)) {
        $u = $null
        if ($w.name -and $w.kind -in 'teams', 'slack' -and [uri]::TryCreate([string]$w.url, 'Absolute', [ref]$u) -and $u.Scheme -eq 'https') { $w }
    }
}

function Get-TdWebhook {
    <# The list lives in one Key Vault secret. Re-read every 5 minutes, so changes need no redeploy. #>
    if ($script:HookCache -and $script:HookCache.Expires -gt [DateTime]::UtcNow) { return $script:HookCache.List }
    $uri = 'https://{0}.vault.azure.net/secrets/touchdown-webhooks?api-version=7.4' -f (Get-TdSetting TOUCHDOWN_VAULT)
    $status = 0
    $r = Invoke-RestMethod -Uri $uri -Headers @{ Authorization = 'Bearer ' + (Get-TdToken 'https://vault.azure.net') } -SkipHttpErrorCheck -StatusCodeVariable status -TimeoutSec 15
    if ($status -eq 404) { $list = @() }                  # nobody has added a webhook yet
    elseif ($status -eq 200) { $list = @(ConvertFrom-TdWebhookList $r.value) }
    else { throw "Reading the webhook list failed with HTTP $status." }
    $script:HookCache = @{ List = $list; Expires = [DateTime]::UtcNow.AddMinutes(5) }
    $list
}

function Get-TdMessage {
    <# The words and facts, shared by Teams and Slack. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][string]$Type, [string]$Detail, [Parameter(Mandatory)][string]$TimeUtc)
    $checks = @($Run.ChecksJson | ConvertFrom-Json -DateKind String)
    $open   = @($checks | Where-Object { $_.required -and $_.status -ne 'ok' } | ForEach-Object name)
    $mins   = [int]([DateTimeOffset]$TimeUtc - [DateTimeOffset]$Run.StartedUtc).TotalMinutes
    $took   = if ($mins -ge 60) { '{0} h {1} min' -f [Math]::Floor($mins / 60), ($mins % 60) } else { "$mins min" }
    $tz     = [TimeZoneInfo]::FindSystemTimeZoneById((Get-TdSetting TOUCHDOWN_TIMEZONE 'UTC'))
    $local  = [TimeZoneInfo]::ConvertTime([DateTimeOffset]$TimeUtc, $tz).ToString('MMM d, yyyy h:mm tt', [Globalization.CultureInfo]::InvariantCulture)
    $title  = switch ($Type) {
        'started'   { "`u{1F6EB} Touchdown started: $($Run.DeviceName)" }
        'completed' { "`u{1F6EC} Touchdown complete: $($Run.DeviceName)" }
        'accepted'  { "`u{2705} Policy accepted: $($Run.DeviceName)" }
        'overdue'   { "`u{26A0}`u{FE0F} Touchdown is taking too long: $($Run.DeviceName)" }
        default     { "`u{26A0}`u{FE0F} Touchdown incomplete: $($Run.DeviceName)" }
    }
    $facts = [ordered]@{ User = $Run.User; Device = $Run.DeviceName; Serial = $Run.Serial; Time = $local }
    if ($Type -notin 'started', 'accepted') {
        $facts['Took'] = $took
        $facts['Checks'] = '{0} of {1} done' -f @($checks | Where-Object status -eq 'ok').Count, $checks.Count
    }
    if ($open.Count -and $Type -in 'overdue', 'failed') { $facts['Still open'] = $open -join ', ' }
    if ($Detail) { $facts['Note'] = $Detail }
    # Wording made in Tools\Message-Builder.html, if any, replaces the title and picks the facts.
    $own = Get-TdMessageStyle $Type
    if ($own -and $own.title) {
        $title = Limit-TdText (([string]$own.title).Replace('{device}', [string]$Run.DeviceName).Replace('{user}', [string]$Run.User).Replace('{serial}', [string]$Run.Serial)) 200
    }
    if ($own -and $null -ne $own.facts) {
        $keep = [ordered]@{}
        foreach ($k in @($own.facts)) { if ($facts.Contains([string]$k)) { $keep[[string]$k] = $facts[[string]$k] } }
        $facts = $keep
    }
    [pscustomobject]@{ Title = $title; Facts = $facts; Tone = $(switch ($Type) { { $_ -in 'completed', 'accepted' } { 'good' } 'started' { 'accent' } default { 'warning' } }) }
}

function Get-TdMessageStyle {
    <# Reads the TOUCHDOWN_MESSAGES app setting: {"started":{"title":"...","facts":["User","Device"]}, ...}. Bad JSON is ignored. #>
    param([Parameter(Mandatory)][string]$Type)
    $raw = Get-TdSetting TOUCHDOWN_MESSAGES ''
    if (-not $raw) { return }
    if ($script:StyleCache -and $script:StyleCache.Raw -eq $raw) { $all = $script:StyleCache.All }
    else {
        try { $all = $raw | ConvertFrom-Json -AsHashtable } catch { Write-Warning 'TOUCHDOWN_MESSAGES is not valid JSON. Using the built-in wording.'; $all = @{} }
        $script:StyleCache = @{ Raw = $raw; All = $all }
    }
    if ($all -is [hashtable] -and $all[$Type] -is [hashtable]) { [pscustomobject]$all[$Type] }
}

function ConvertTo-TdTeamsBody {
    param([Parameter(Mandatory)]$Message)
    # Teams reads markdown in cards, so text from devices is escaped.
    $esc = { param($t) [string]$t -replace '([\\*_\[\]~`#<>])', '\$1' }
    [ordered]@{
        type = 'message'
        attachments = @(@{
            contentType = 'application/vnd.microsoft.card.adaptive'
            content = [ordered]@{
                '$schema' = 'http://adaptivecards.io/schemas/adaptive-card.json'; type = 'AdaptiveCard'; version = '1.4'
                body = @(
                    @{ type = 'TextBlock'; text = (& $esc $Message.Title); weight = 'Bolder'; size = 'Medium'; wrap = $true; color = $Message.Tone }
                    @{ type = 'FactSet'; facts = @($Message.Facts.GetEnumerator() | ForEach-Object { @{ title = $_.Key; value = (& $esc $_.Value) } }) }
                )
            }
        })
    }
}

function ConvertTo-TdSlackBody {
    param([Parameter(Mandatory)]$Message)
    $esc = { param($t) ([string]$t).Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;') }
    [ordered]@{
        text   = (& $esc $Message.Title)
        blocks = @(
            @{ type = 'header'; text = @{ type = 'plain_text'; text = (Limit-TdText $Message.Title 150); emoji = $true } }
            @{ type = 'section'; fields = @($Message.Facts.GetEnumerator() | ForEach-Object { @{ type = 'plain_text'; text = "$($_.Key)`n$($_.Value)"; emoji = $false } }) }
        )
    }
}

function Send-TdNotification {
    <# Throws on failure so the queue tries again. #>
    param([Parameter(Mandatory)]$Item)
    $hook = @(Get-TdWebhook | Where-Object name -eq $Item.Webhook)[0]
    if (-not $hook) { Write-Warning "Webhook '$($Item.Webhook)' no longer exists. Message dropped."; return $false }
    $m = Get-TdMessage -Run $Item.Run -Type $Item.Type -Detail $Item.Detail -TimeUtc $Item.TimeUtc
    $b = if ($hook.kind -eq 'slack') { ConvertTo-TdSlackBody $m } else { ConvertTo-TdTeamsBody $m }
    try {
        [void](Invoke-WebRequest -Method Post -Uri $hook.url -Body ([Text.Encoding]::UTF8.GetBytes(($b | ConvertTo-Json -Depth 12 -Compress))) -ContentType 'application/json; charset=utf-8' -TimeoutSec 20)
    } catch {
        # The raw error can contain the webhook address, so it is not logged.
        $code = if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 'no answer' }
        throw "Posting to webhook '$($hook.name)' failed ($code)."
    }
    $true
}

# ---------------------------------------------------------------- the two entry points
function Invoke-TdIngest {
    param([string]$CertificateHeader, [string]$Body, [Parameter(Mandatory)]$TrustedCa)
    $answer = { param($code, $text, $seq = 0) [pscustomobject]@{ StatusCode = $code; Body = @{ message = $text; lastSeq = $seq } } }

    $who = Test-TdClientCertificate -Header $CertificateHeader -TrustedCa $TrustedCa
    if (-not $who.Ok) { Write-Warning "Refused: $($who.Reason)"; return & $answer 403 'Not allowed.' }
    $device = Get-TdDevice $who.DeviceId
    if (-not $device) { Write-Warning "Refused: $($who.DeviceId) is not in this tenant's Intune."; return & $answer 403 'Not allowed.' }
    try { $report = ConvertFrom-TdReport $Body } catch { return & $answer 400 $_.Exception.Message }

    $now = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    $u = Update-TdRun -Previous (Get-TdRun $who.DeviceId $report.RunId) -Report $report -Device $device -DeviceId $who.DeviceId -NowUtc $now

    # Queue first, status last. If we crash between them the device sends the
    # events again, so the worst case is a repeated message, never a lost one.
    if ($u.New.Count) {
        Add-TdQueueMessage -Queue touchdown-history -Message @{ rows = @(ConvertTo-TdHistoryRow -Run $u.Run -Events $u.New -NowUtc $now) }
        $loud = @($u.New | Where-Object Type -in 'started', 'overdue', 'completed', 'failed', 'accepted')
        if ($loud.Count) {
            $hooks = @(Get-TdWebhook)
            foreach ($e in $loud) {
                $topic = switch ($e.Type) { 'overdue' { 'failed' } 'accepted' { 'completed' } default { $e.Type } }      # whoever hears about finishes hears about agreements
                foreach ($h in $hooks | Where-Object { $topic -in $_.events }) {
                    Add-TdQueueMessage -Queue touchdown-notify -Message @{ Webhook = $h.name; Type = $e.Type; Detail = $e.Detail; TimeUtc = $e.TimeUtc; Run = $u.Run }
                }
            }
        }
    }
    Save-TdRun $u.Run
    & $answer 200 'OK' $u.Run.LastSeq
}

function Get-TdLiveRun {
    <# Everything the live view shows: runs started in the last N days, newest first. #>
    param([ValidateRange(1, 30)][int]$Days = 7)
    $since = [DateTime]::UtcNow.AddDays(-$Days).ToString('yyyy-MM-ddTHH:mm:ssZ')
    $base  = "https://$(Get-TdSetting TOUCHDOWN_STORAGE).table.core.windows.net/Runs()?`$filter=" + [uri]::EscapeDataString("StartedUtc ge '$since'")
    $next = ''; $rows = [Collections.Generic.List[object]]::new()
    do {
        $h = @{}
        $r = Invoke-RestMethod -Uri ($base + $next) -Headers (Get-TdStorageHeader) -ResponseHeadersVariable h -TimeoutSec 20
        foreach ($v in $r.value) { $rows.Add($v) }
        $next = ''
        if ($h['x-ms-continuation-NextPartitionKey']) {
            $next = '&NextPartitionKey=' + [uri]::EscapeDataString($h['x-ms-continuation-NextPartitionKey'][0])
            if ($h['x-ms-continuation-NextRowKey']) { $next += '&NextRowKey=' + [uri]::EscapeDataString($h['x-ms-continuation-NextRowKey'][0]) }
        }
    } while ($next)
    ConvertTo-TdLiveRun $rows
}

function ConvertTo-TdLiveRun {
    param([object[]]$Row)
    @($Row | Where-Object { $_ } | Sort-Object StartedUtc -Descending | ForEach-Object {
        [ordered]@{
            runId = $_.RowKey; device = $_.DeviceName; serial = $_.Serial; user = $_.User; state = $_.State
            startedUtc = (ConvertTo-TdUtc $_.StartedUtc); finishedUtc = $_.FinishedUtc; lastSeenUtc = (ConvertTo-TdUtc $_.LastSeenUtc)
            osBuild = $_.OsBuild; checks = @($_.ChecksJson | ConvertFrom-Json -DateKind String)
        }
    })
}

Export-ModuleMember -Function *-Td*
