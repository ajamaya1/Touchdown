#Requires -Version 7.5
<#
  Touchdown.Relay.psm1
  The relay's brain. The Azure Functions are thin wrappers around this module.

  A report goes through these steps:
    1. Is the certificate one Intune issued, and still in date?
    2. Is that device in OUR Intune?
    3. Is the report well formed?
    4. Save a record of a policy decision, update the live status, then queue the history and the messages.
    5. If instant updates are on, tell the open live view pages. Nothing depends on this step.

  Touchdown.Records.ps1 has the checklist and the policy records, Touchdown.Messages.ps1 the messages,
  Touchdown.Places.ps1 the places alerts go to and Touchdown.PlaceRules.ps1 the rules for them,
  Touchdown.Builder.ps1 who may do what on the live page, and the page that changes the checklist,
  Touchdown.Metrics.ps1 the numbers for the Metrics page, Touchdown.List.ps1 the list behind Live,
  Touchdown.Sites.ps1 the group tag and the approximate place of a setup.

  The relay signs in to everything with its managed identity. No keys in code or settings.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Tokens      = @{}
$script:DeviceCache = @{}
$script:NotOurs     = @{}                     # computers Intune does not know, and until when to believe that
$script:BadTimeZone = ''
$script:HookCache   = $null
$script:PushPausedUntil = [DateTime]::MinValue

$script:MaxBodyChars  = 60000                 # a computer keeps each report under 50,000 (MaxReport in Touchdown.Sender.ps1), so there is room to spare
$script:MaxEvents     = 25
$script:LogColumns    = '', '2', '3', '4', '5', '6'      # one table cell holds about 32,000 characters, so a long log is spread over six. Two logs of six are 720 KB at most, and a row may be 1 MB
$script:MaxLiveLines  = 600                   # sent to the page on every refresh. Older health and progress lines go first. The download has everything
$script:MaxCellChars  = 30000
$script:RawLevels     = 'Critical', 'Error', 'Warning', 'Information'
$script:MaxHealthLines = 20                   # a log that is too long keeps this many of its health lines. There is a new one every 30 seconds
$script:MaxLogLines   = 1000                  # kept per run and per part (device setup, desktop) for the live view. The full history is in Log Analytics
$script:UnfinishedRunDays = 365
$script:LiveSeconds    = 2.5                  # how long the prepared data for the live page is shared once it is ready, at least. 0 shares nothing
$script:LiveTimes      = 5                    # and at least this many times as long as it took to make, so making it never takes more than a sixth of the time
$script:LiveMaxSeconds = 30                   # but no longer than this
$script:MaxOldSeconds  = 120                  # while a new list is made the others get the last one, unless the reading for that one began longer ago than this. So nobody sees older news
$script:WaitSeconds    = 10                   # how long a page waits for a list when there is no last one. Then it hears "try again"
$script:StuckSeconds   = 300                  # a list that is still not there after this long is not waited for any more, and somebody else may make it
$script:EventTypes    = 'setup', 'started', 'check', 'paused', 'resumed', 'overdue', 'completed', 'failed', 'info', 'policy', 'ticked', 'unticked', 'accepted', 'declined', 'done'
$script:CheckStatuses = 'waiting', 'ok', 'late'
$script:MaxQueueBytes = 45000                 # a queue message holds 64 KB, and the encoding adds a third
$script:ClaimSeconds  = 120                   # how long one request may take to pass on its events before another one takes over
# What one computer may do in 24 hours. Policy answers have their own count. Over the limit for events it hears "try again later", keeps everything and sends it the next day. Over the limit for policy records only the answer waits.
$script:MaxRunsPerDay = 10                    # new runs that send messages. Later ones are saved and shown, but start quietly
$script:MaxSavedRunsPerDay = 200              # new runs that are saved at all. Nobody gets here by accident
$script:MaxMessagesPerDay = 30
$script:MaxDecisionMessagesPerDay = 10          # after this many declines only an accept still gets an alert
$script:MaxRecordsPerDay = 25                 # policy records. Nobody can delete one, so a flood must stop before they are made. A computer allows 20 declines a day, and then there is the accept
$script:MaxEventsPerDay = 5000                # the largest real setup so far had 642, and the computer itself stops at 2000 for each run
$script:MaxBeatsPerDay = 3000                 # reports with nothing new in them. The computer sends one every 2 minutes, so 720. Counted in memory, because writing each one down would cost more than the report
$script:HealthSeconds  = 60                   # at most one save of the health row in this time, however many reports come in
$script:QuietAlertMinutes = 30                # longer than the 10 minutes on the live page: a restart or a big Windows update must not use up the one alert
$script:QuietAlertDays = 3                    # a setup that went silent longer ago than this gets no alert any more
$script:TrustedCa     = $null
# Every column of a run except its logs, which are by far the largest part.
$script:SmallColumns  = 'PartitionKey,RowKey,DeviceName,Serial,User,OsBuild,AppVersion,State,StartedUtc,FinishedUtc,AcceptedUtc,LastSeenUtc,SetupUtc,SignedInUtc,DeclinedUtc,DeclineCount,Decision,RecordId,PolicyName,AboutJson,SecurityJson,Account,StatsJson,NowJson,BeganUtc,EndedUtc,LastSeq,NewsSeq,HistorySeq,MessageSeq,StartSeq,DoneSeq,Provisioned,ProvisionedSeq,ProvisionedUtc,ContinuedSeq,AwayMinutes,PreJson,PreFailedSeq,Quiet,QuietOnPurpose,ClaimedUtc,ChecksJson,FirstSeenUtc,ChangedUtc,ChangeTimes,QuietAlert,QuietAlertUtc,ReadyTo,ToldRecord,Finish,ReadySeq,Tries,GroupTag,TagUtc,ImagedAt,LookedUtc'

. (Join-Path $PSScriptRoot 'Touchdown.Records.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.PlaceRules.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.Messages.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.Builder.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.Apps.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.Places.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.Report.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.ReportFile.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.Metrics.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.Sites.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.Tv.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.Signage.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.List.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.Warm.ps1')

# ---------------------------------------------------------------- plumbing
function Get-TdSetting {
    param([Parameter(Mandatory)][string]$Name, [string]$Default)
    $v = [Environment]::GetEnvironmentVariable($Name)
    if ($v) { return $v }
    if ($PSBoundParameters.ContainsKey('Default')) { return $Default }
    throw "The setting $Name is missing."
}

function Get-TdToken {
    param([Parameter(Mandatory)][string]$Resource, [int]$TimeoutSec = 15)
    $hit = $script:Tokens[$Resource]
    if ($hit -and $hit.Expires -gt [DateTimeOffset]::UtcNow.AddMinutes(5)) { return $hit.Token }
    $uri = '{0}?api-version=2019-08-01&resource={1}' -f (Get-TdSetting IDENTITY_ENDPOINT), [uri]::EscapeDataString($Resource)
    $r = Invoke-RestMethod -Uri $uri -Headers @{ 'X-IDENTITY-HEADER' = (Get-TdSetting IDENTITY_HEADER) } -TimeoutSec $TimeoutSec -OperationTimeoutSeconds $TimeoutSec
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
    # Strips control characters and caps the length of anything a device sent us. -Lines keeps the line breaks, each as one \n.
    param($Value, [int]$Max = 120, [switch]$Lines)
    if ($null -eq $Value) { return '' }
    # Whole emoji stay. Hidden characters, such as the ones that turn text around, and broken halves go.
    $s = if ($Lines) { [string]$Value -replace '\r\n?', "`n" } else { [string]$Value -replace '\n', ' ' }
    $s = ($s -replace '[\p{Cc}\p{Cf}\p{Co}\p{Cn}-[\n]]|[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]', ' ').Trim()
    Limit-TdLength $s $Max
}

function Limit-TdLength {
    param([string]$Text, [int]$Max)
    if ($Text.Length -le $Max) { return $Text }
    if ([char]::IsHighSurrogate($Text[$Max - 1])) { $Max-- }      # do not cut an emoji in half
    $Text.Substring(0, $Max)
}

function Get-TdProp {
    <# One value from an object or a table, or $null when it is not there. #>
    param($From, [Parameter(Mandatory)][string]$Name)
    if ($null -eq $From) { return $null }
    if ($From -is [Collections.IDictionary]) { return $From[$Name] }
    $p = $From.PSObject.Properties[$Name]
    if ($p) { $p.Value } else { $null }
}

function Get-TdSha256 {
    param([string]$Text)
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text))).ToLowerInvariant()
}

function Get-TdLocalTime {
    <# A time the way people read it, in the time zone from the relay's settings. #>
    param([string]$Utc, [string]$Format = 'MMM d, yyyy h:mm tt')
    if (-not $Utc) { return '' }
    $name = Get-TdSetting TOUCHDOWN_TIMEZONE 'UTC'; $tz = $null; $mark = ''
    if (-not [TimeZoneInfo]::TryFindSystemTimeZoneById($name, [ref]$tz)) {
        # A typing mistake in the settings must not stop messages and records. The time then says that it is UTC.
        $tz = [TimeZoneInfo]::Utc; $mark = ' UTC'
        if ($script:BadTimeZone -cne $name) { $script:BadTimeZone = $name; Write-Warning "The time zone '$name' in TOUCHDOWN_TIMEZONE is not known. Times are shown in UTC." }
    }
    [TimeZoneInfo]::ConvertTime([DateTimeOffset]$Utc, $tz).ToString($Format, [Globalization.CultureInfo]::InvariantCulture) + $mark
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

function Get-TdTrustedCa {
    <# The Intune certificates from the settings. Read once. #>
    if (-not $script:TrustedCa) {
        $script:TrustedCa = ConvertFrom-TdPem ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((Get-TdSetting TOUCHDOWN_INTUNE_CA ''))))
    }
    , $script:TrustedCa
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
        [pscustomobject]@{
            Ok = $true; DeviceId = $id.ToString(); Reason = ''
            Thumbprint = $cert.GetCertHashString('SHA256'); Issuer = (Limit-TdText $cert.Issuer 160); NotAfterUtc = $cert.NotAfter.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        }
    } finally { $chain.Dispose(); $cert.Dispose() }
}

function Get-TdDevice {
    <# Returns the Intune record, or $null when the device is not ours. #>
    param([Parameter(Mandatory)][string]$DeviceId, [switch]$Fresh)
    $hit = if (-not $Fresh) { $script:DeviceCache[$DeviceId] }
    if ($hit -and $hit.Expires -gt [DateTime]::UtcNow) { return $hit.Device }
    if (-not $Fresh -and $script:NotOurs[$DeviceId] -gt [DateTime]::UtcNow) { return $null }
    $uri = "https://graph.microsoft.com/v1.0/deviceManagement/managedDevices/$DeviceId`?`$select=id,deviceName,serialNumber,userPrincipalName"
    $status = 0
    $r = Invoke-RestMethod -Uri $uri -Headers @{ Authorization = 'Bearer ' + (Get-TdToken 'https://graph.microsoft.com') } -SkipHttpErrorCheck -StatusCodeVariable status -TimeoutSec 20
    if ($status -eq 404) {
        # Remembered for 3 minutes only, because a new computer can call before Intune knows it. Kept apart, so these never push out our own computers.
        $script:DeviceCache.Remove($DeviceId)
        if ($script:NotOurs.Count -ge 500) { $script:NotOurs = @{} }
        $script:NotOurs[$DeviceId] = [DateTime]::UtcNow.AddMinutes(3)
        return $null
    }
    if ($status -eq 400) { return $null }             # refused, but it could be a passing problem, so not remembered
    if ($status -ne 200) { throw "Intune lookup failed with HTTP $status." }
    $script:NotOurs.Remove($DeviceId)
    if ($script:DeviceCache.Count -gt 500) { $script:DeviceCache = @{} }
    $script:DeviceCache[$DeviceId] = @{ Device = $r; Expires = [DateTime]::UtcNow.AddMinutes(10) }
    $r
}

function Resolve-TdCaller {
    <# The certificate check and the Intune lookup, the same for every address a device can call. $null means refused. #>
    param([string]$CertificateHeader, [Parameter(Mandatory)]$TrustedCa)
    $who = Test-TdClientCertificate -Header $CertificateHeader -TrustedCa $TrustedCa
    if (-not $who.Ok) { Write-Warning "Refused: $($who.Reason)"; Add-TdHealth -Refused $who.Reason; return $null }
    $device = Get-TdDevice $who.DeviceId
    if (-not $device) { Write-Warning "Refused: $($who.DeviceId) is not in this tenant's Intune."; Add-TdHealth -Refused "The computer is not in this tenant's Intune."; return $null }
    [pscustomobject]@{ DeviceId = $who.DeviceId; Device = $device; Certificate = $who }
}

# ---------------------------------------------------------------- the report
function ConvertFrom-TdAbout {
    <# What a computer says about itself. Anything odd is dropped, never a reason to refuse the report. #>
    param($About)
    $out = [ordered]@{}
    if ($About -isnot [Collections.IDictionary]) { return $out }
    foreach ($f in @{ email = 120; deviceType = 30; manufacturer = 60; model = 80; windows = 60; build = 40; groupTag = 128; touchdownVersion = 20 }.GetEnumerator()) {
        $v = Limit-TdText $About[$f.Key] $f.Value; if ($v) { $out[$f.Key] = $v }
    }
    $out
}

function ConvertFrom-TdPolicy {
    <# The policy part of a decision. A bad value is left empty: refusing the report would lose the decision, because the device does not send a refused report again. #>
    param($Policy)
    if ($Policy -isnot [Collections.IDictionary]) { return $null }
    $n = 0; [void][int]::TryParse([string]$Policy['timesDeclined'], [ref]$n)
    $out = [ordered]@{
        name = Limit-TdText $Policy['name'] 120; mode = $(if ($Policy['mode'] -in 'text', 'link') { ([string]$Policy['mode']).ToLowerInvariant() } else { '' }); wording = Limit-TdText $Policy['wording'] 500
        sha256 = $(if ("$($Policy['sha256'])" -match '\A[0-9a-fA-F]{64}\z') { ([string]$Policy['sha256']).ToLowerInvariant() } else { '' })
        openedUtc = [string](ConvertTo-TdUtc $Policy['openedUtc']); decidedUtc = [string](ConvertTo-TdUtc $Policy['decidedUtc'])
        reason = Limit-TdText $Policy['reason'] 500; timesDeclined = [Math]::Clamp($n, 0, 9999)
        address = $(if ("$($Policy['address'])" -match '\Ahttps://\S{1,492}\z') { [string]$Policy['address'] } else { '' })          # the page the person opened, in link mode. https only, 500 characters at most, the same as the computer
    }
    # When SYSTEM on the computer picked the answer up. Only newer computers send it, and without it the record stays as it was.
    $picked = if ("$($Policy['collectedUtc'])" -match '\A\d{4}-\d\d-\d\dT[\d:.]+Z\z') { ConvertTo-TdUtc $Policy['collectedUtc'] }; if ($picked) { $out.collectedUtc = $picked }
    [pscustomobject]$out
}

function ConvertFrom-TdRaw {
    <# What the log on the computer itself said, for Microsoft support: which log, who wrote it, number, level, record number, Windows' own time (utc, exactly as it was sent) and the text. Anything odd is dropped, never a reason to refuse the report. $null when nothing is left. #>
    param($Raw)
    if ($Raw -isnot [Collections.IDictionary]) { return $null }
    $out = [ordered]@{}; $number = { param($v, $max) ($v -is [int] -or $v -is [long]) -and $v -ge 0 -and $v -le $max }
    foreach ($n in 'log', 'provider') { if ($Raw[$n] -is [string]) { $v = Limit-TdText $Raw[$n] 120; if ($v) { $out[$n] = $v } } }
    if (& $number $Raw['id'] ([int]::MaxValue)) { $out.id = $Raw['id'] }
    if ($Raw['level'] -is [string]) { $v = $script:RawLevels | Where-Object { $_ -eq $Raw['level'] }; if ($v) { $out.level = $v } }
    if (& $number $Raw['record'] ([long]::MaxValue)) { $out.record = $Raw['record'] }
    if ($Raw['utc'] -is [string] -and $Raw['utc'] -cmatch '\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d{1,7})?Z\z' -and (ConvertTo-TdUtc $Raw['utc'])) { $out.utc = $Raw['utc'] }
    if ($Raw['text'] -is [string]) { $v = Limit-TdText $Raw['text'] 1000 -Lines; if ($v) { $out.text = $v } }
    if ($out.Count) { $out } else { $null }
}

function Test-TdBodyTooLarge {
    <# From the length header, before the body is read. One character is 3 bytes at most, so this never refuses what ConvertFrom-TdReport would take. #>
    param($ContentLength)
    $n = [long]0; [long]::TryParse([string]@($ContentLength)[0], [ref]$n) -and $n -gt 3 * $script:MaxBodyChars
}

function ConvertFrom-TdReport {
    <# Turns the raw body into a clean object, or throws a message that is safe to send back.
       A computer deletes what gets a 400. So what a newer Touchdown says, and this one does not know, is never a 400:
       an unknown event is kept as an info line, and an unknown format is a NotSupportedException (409), which the computer tries again. #>
    param([string]$Body)
    if (-not $Body) { throw 'The report is empty.' }
    if ($Body.Length -gt $script:MaxBodyChars) { throw 'The report is too large.' }
    try { $j = $Body | ConvertFrom-Json -AsHashtable -Depth 64 -DateKind String } catch { throw 'The report is not valid JSON.' }
    if ($j -isnot [Collections.IDictionary] -or -not $j['schema']) { throw 'Unknown report format.' }
    if ([string]$j['schema'] -cne '1') { throw [NotSupportedException]::new('This relay does not know this report format yet. Update the relay.') }

    $run = [guid]::Empty
    if (-not [guid]::TryParse([string]$j['runId'], [ref]$run)) { throw 'runId is not valid.' }
    $started = ConvertTo-TdUtc $j['startedUtc']
    if (-not $started) { throw 'startedUtc is not valid.' }

    $items = @(foreach ($i in @($j['items'])) {
        if ($i -isnot [Collections.IDictionary] -or -not $i['id']) { throw 'An item is not valid.' }
        [ordered]@{ id = (Limit-TdText $i['id'] 40); name = (Limit-TdText $i['name'] 60); required = [bool]$i['required']; setup = $i['setup'] -ne $false; group = $(if ($i['group'] -in 'app', 'person', 'security') { ([string]$i['group']).ToLowerInvariant() } else { '' }) }
    })
    if ($items.Count -gt 30) { throw 'Too many items.' }

    $raw = @($j['events'] | Where-Object { $null -ne $_ })
    if ($raw.Count -gt $script:MaxEvents) { throw 'Too many events.' }
    $events = @(foreach ($e in $raw) {
        $seq = 0
        if ($e -isnot [Collections.IDictionary]) { throw 'An event is not valid.' }
        if (-not [int]::TryParse([string]$e['seq'], [ref]$seq) -or $seq -lt 1) { throw 'An event number is not valid.' }
        $type = $e['type']; $status = $e['status']; $detail = $e['detail']
        if ($type -isnot [string] -or -not $type.Trim()) { throw 'An event has no type.' }
        if ($type -notin $script:EventTypes) {
            if (-not $detail) { $detail = "This relay does not know the event '$(Limit-TdText $type 40)' yet." }
            $status = $type; $type = 'info'          # the status column keeps what it was called
        }
        $when = ConvertTo-TdUtc $e['timeUtc']
        if (-not $when) { throw 'An event time is not valid.' }
        if ($type -eq 'check' -and $status -notin $script:CheckStatuses) { $detail = "This relay does not know the status '$(Limit-TdText $status 20)' of '$(Limit-TdText $e['itemId'] 40)' yet. $detail"; $type = 'info' }
        [pscustomobject]@{
            Seq = $seq; Type = $type; TimeUtc = $when
            ItemId = (Limit-TdText $e['itemId'] 40); Status = (Limit-TdText $status 20); Detail = (Limit-TdText $detail 300)
            About  = $(if ($type -in 'setup', 'started') { ConvertFrom-TdAbout $e['about'] })
            Policy = $(if ($type -in 'accepted', 'declined') { ConvertFrom-TdPolicy $e['policy'] })
            Raw    = $(if ($type -notin 'accepted', 'declined') { ConvertFrom-TdRaw $e['raw'] })          # a policy answer comes from no log, and a viewer may not see why somebody declined
        }
    })

    [pscustomobject]@{
        RunId = $run.ToString(); StartedUtc = $started; SentUtc = [string](ConvertTo-TdUtc $j['sentUtc'])
        User = (Limit-TdText $j['user'] 120); DeviceName = (Limit-TdText $j['deviceName'] 64); Serial = (Limit-TdText $j['serial'] 64)
        OsBuild = (Limit-TdText $j['osBuild'] 40); AppVersion = (Limit-TdText $j['appVersion'] 20)
        Items = $items; Events = @($events | Sort-Object Seq)
    }
}

function Remove-TdRawText {
    <# A line of the log as text, without what the log on the computer itself said and without when the relay got it. Those two are always the last parts of a line, in this order: gotUtc, raw. A quote inside a value is written as \", so this can only be their start. #>
    param([Parameter(Mandatory)][string]$Text)
    $at = $Text.IndexOf(',"gotUtc":"', [StringComparison]::Ordinal); if ($at -lt 0) { $at = $Text.IndexOf(',"raw":{', [StringComparison]::Ordinal) }
    if ($at -lt 0) { $Text } else { $Text.Substring(0, $at) + '}' }
}

function Test-TdRawMatters {
    <# True for the lines Microsoft support needs most: the red screen, which is known by its mark because Windows calls it Information, and what the log itself calls Critical or Error. #>
    param([Parameter(Mandatory)][string]$Text)
    $at = $Text.IndexOf(',"raw":{', [StringComparison]::Ordinal); if ($at -lt 0) { return $false }
    $Text.Contains('"itemId":"win:pre:failed"') -or $Text.IndexOf('"level":"Error"', $at, [StringComparison]::Ordinal) -ge 0 -or $Text.IndexOf('"level":"Critical"', $at, [StringComparison]::Ordinal) -ge 0
}

function Test-TdLogFit {
    <# True when lines of these lengths fit in the cells. Filled from the newest to the oldest, the same as ConvertTo-TdLogColumn does. #>
    param([int[]]$Length)
    $cells = 1; $size = 2
    for ($i = $Length.Count - 1; $i -ge 0; $i--) { if ($size + $Length[$i] + 1 -gt $script:MaxCellChars) { $size = 2; if (++$cells -gt $script:LogColumns.Count) { return $false } }; $size += $Length[$i] + 1 }
    $true
}

function ConvertTo-TdLogColumn {
    <# Log lines in, table cells out. A line can be an object, or the text Read-TdLogText gave, which is not encoded again.
       When it does not all fit, raw and gotUtc of the oldest lines go first, as few as it takes. Then older health lines. Then raw of the lines that matter most (Test-TdRawMatters), and last the oldest lines.
       Too many lines is something else: then older health lines go, and then the oldest lines. #>
    param([Parameter(Mandatory)][string]$Name, [object[]]$Line)
    $part = [Collections.Generic.List[object]]::new(); $now = [Collections.Generic.List[string]]::new(); $size = 2
    $json = @(foreach ($l in $Line) { if (-not $l) { continue }; if ($l -isnot [string]) { $l = ConvertTo-Json $l -Compress -Depth 3 }; $l })
    $calm = {
        param([string[]]$All)
        # A quote inside a value is always written as \", so these can only be the type and the start of the detail.
        $health = @(for ($i = 0; $i -lt $All.Count; $i++) { if ($All[$i].Contains('"detail":"Health: ') -and $All[$i].Contains('"type":"info"')) { $i } })
        $drop = [Collections.Generic.HashSet[int]]::new([int[]]@($health | Select-Object -SkipLast $script:MaxHealthLines))
        for ($i = 0; $i -lt $All.Count; $i++) { if (-not $drop.Contains($i)) { $All[$i] } }
    }
    if ($json.Count -gt $script:MaxLogLines) { $json = @(& $calm $json | Select-Object -Last $script:MaxLogLines) }
    if (-not (Test-TdLogFit @($json.ForEach('Length')))) {
        foreach ($turn in 1, 2) {
            $bare = @(foreach ($l in $json) { Remove-TdRawText $l }); $full = [int[]]@($json.ForEach('Length')); $short = [int[]]@($bare.ForEach('Length'))
            # Who goes without first: the ordinary lines, and then the ones that matter most. Each from old to new.
            $last = [Collections.Generic.List[int]]::new(); $order = [Collections.Generic.List[int]]::new()
            for ($i = 0; $i -lt $json.Count; $i++) { if (Test-TdRawMatters $json[$i]) { $last.Add($i) } else { $order.Add($i) } }
            $try = [int[]]$full.Clone(); foreach ($i in $order) { $try[$i] = $short[$i] }
            if ($turn -eq 1 -and -not (Test-TdLogFit $try)) { $json = @(& $calm $json) } else { break }
        }
        $order.AddRange($last)
        # How many have to do without: the smallest number that fits, found by halving.
        $low = 0; $high = $order.Count
        while ($low -lt $high) {
            $half = [int][Math]::Floor(($low + $high) / 2); $try = [int[]]$full.Clone(); for ($i = 0; $i -lt $half; $i++) { $try[$order[$i]] = $short[$order[$i]] }
            if (Test-TdLogFit $try) { $high = $half } else { $low = $half + 1 }
        }
        for ($i = 0; $i -lt $high; $i++) { $json[$order[$i]] = $bare[$order[$i]] }
    }
    for ($i = $json.Count - 1; $i -ge 0; $i--) {
        if ($size + $json[$i].Length + 1 -gt $script:MaxCellChars) { $part.Insert(0, $now); $now = [Collections.Generic.List[string]]::new(); $size = 2; if ($part.Count -eq $script:LogColumns.Count) { break } }
        $now.Insert(0, $json[$i]); $size += $json[$i].Length + 1
    }
    if ($part.Count -lt $script:LogColumns.Count) { $part.Insert(0, $now) }
    $out = [ordered]@{}; for ($n = 0; $n -lt $script:LogColumns.Count; $n++) { $out[$Name + $script:LogColumns[$n]] = $(if ($n -lt $part.Count) { '[' + ($part[$n] -join ',') + ']' } else { '' }) }
    $out
}

function Write-TdDamaged {
    <# A column of a row that cannot be read may not hold back the report of that computer. Its part starts again. #>
    param($Run, [Parameter(Mandatory)][string]$Name)
    Write-Warning "$Name of setup $(Get-TdProp $Run 'RowKey') could not be read. That part starts again." -WarningAction Continue
}

function Read-TdLogCell {
    <# The lines in one cell of a log. None when it is damaged. #>
    param($Row, [Parameter(Mandatory)][string]$Name)
    $v = [string](Get-TdProp $Row $Name); if (-not $v) { return }
    try { $all = @($v | ConvertFrom-Json -DateKind String); foreach ($l in $all) { if ($l -isnot [Management.Automation.PSCustomObject] -or -not ([string](Get-TdProp $l 'seq') -as [int]) -or -not (ConvertTo-TdUtc (Get-TdProp $l 'timeUtc'))) { throw [FormatException]::new() } } } catch { Write-TdDamaged $Row $Name; return }
    $all
}

function Read-TdLogColumn {
    param($Row, [Parameter(Mandatory)][string]$Name)
    foreach ($c in $script:LogColumns) { Read-TdLogCell $Row "$Name$c" }
}

function Read-TdLogText {
    <# The stored lines as they are, each still JSON, without decoding them. A long log is read back with every report, and nothing in it changes any more. #>
    param($Row, [Parameter(Mandatory)][string]$Name)
    foreach ($c in $script:LogColumns) {
        $v = [string](Get-TdProp $Row "$Name$c"); if (-not $v -or $v -eq '[]') { continue }
        # Every line starts with its number. Inside a value the quotes would be \", so this can only be the start of a line.
        if ($v.StartsWith('[{"seq":', [StringComparison]::Ordinal) -and $v.EndsWith('}]', [StringComparison]::Ordinal)) { foreach ($l in $v.Substring(8, $v.Length - 10).Split('},{"seq":')) { '{"seq":' + $l + '}' } }
        else { foreach ($l in Read-TdLogCell $Row "$Name$c") { ConvertTo-Json $l -Compress -Depth 3 } }
    }
}

function Get-TdLogSeq {
    <# The number of a line from Read-TdLogText. #>
    param([Parameter(Mandatory)][string]$Text)
    if ($Text -match '\A\{"seq":"?(\d+)') { [int]$Matches[1] } else { [int]($(try { ($Text | ConvertFrom-Json).seq } catch { }) -as [int]) }
}

function Update-TdRun {
    <# Pure: previous status + report = new status, plus which events are new. #>
    param($Previous, [Parameter(Mandatory)]$Report, [Parameter(Mandatory)]$Device, [Parameter(Mandatory)][string]$DeviceId, [Parameter(Mandatory)][string]$NowUtc, [int]$GiveUpHours = 48)
    $lastSeq = 0; $state = 'active'; $finished = ''; $accepted = ''; $checks = [ordered]@{}; $log = @(); $setupLog = @(); $desk = $false          # these two only get the new lines
    $began = [string](ConvertTo-TdUtc (Get-TdProp $Previous 'BeganUtc')); $endedAt = [string](ConvertTo-TdUtc (Get-TdProp $Previous 'EndedUtc'))      # the start and the end on the relay's clock, for the live page. Empty for a run from before they were kept
    $setupUtc = [string](Get-TdProp $Previous 'SetupUtc'); $signedIn = [string](Get-TdProp $Previous 'SignedInUtc'); $declined = [string](Get-TdProp $Previous 'DeclinedUtc'); $decision = [string](Get-TdProp $Previous 'Decision')
    $record = [string](Get-TdProp $Previous 'RecordId'); $declines = [int](Get-TdProp $Previous 'DeclineCount'); $policyName = [string](Get-TdProp $Previous 'PolicyName'); $about = [ordered]@{}
    $security = Read-TdSecurity $Previous      # kept apart from the log, because old log lines go when there are too many
    # For the Metrics page, and the account part of Windows' setup screen. A row from before these has no Account, and then stays without one until the computer says something about it.
    $stats = Read-TdStats $Previous; $shift = Get-TdClockShift ([string](Get-TdProp $Report 'SentUtc')) $NowUtc; $account = if ($Previous) { Get-TdProp $Previous 'Account' } else { '' }
    if (-not $Previous) { $began = $stats.times['start'] = ConvertTo-TdRelayTime $Report.StartedUtc $shift $NowUtc }
    $was = Get-TdProp $Previous 'AboutJson'; if ($was) { try { $j = $was | ConvertFrom-Json -DateKind String; if ($j -isnot [pscustomobject]) { throw [FormatException]::new() }; foreach ($p in $j.PSObject.Properties) { $about[$p.Name] = $p.Value } } catch { Write-TdDamaged $Previous 'AboutJson' } }; $lost = $false
    if ($Previous) {
        $lastSeq = [int]$Previous.LastSeq; $state = $Previous.State; $finished = $Previous.FinishedUtc; $accepted = [string](Get-TdProp $Previous 'AcceptedUtc')
        $desk = $state -ne 'setup'
        try { foreach ($c in @($Previous.ChecksJson | ConvertFrom-Json -DateKind String)) {
            $checks[$c.id] = [ordered]@{ id = $c.id; name = $c.name; required = [bool]$c.required; setup = -not ($c.PSObject.Properties['setup'] -and $c.setup -eq $false); group = [string](Get-TdProp $c 'group'); status = $c.status; timeUtc = $c.timeUtc }
        } } catch { Write-TdDamaged $Previous 'ChecksJson'; $checks = [ordered]@{}; $lost = $true }
    }
    if ($Report.Items.Count) {
        # A report has the whole checklist, so an item that was taken off it goes here too.
        $old = $checks; $checks = [ordered]@{}
        foreach ($i in $Report.Items) {
            $o = $old[$i.id]
            $checks[$i.id] = [ordered]@{ id = $i.id; name = $i.name; required = $i.required; setup = $i.setup; group = $i.group; status = $(if ($o) { $o.status } else { 'waiting' }); timeUtc = $(if ($o) { $o.timeUtc } else { '' }) }
        }
    }
    # The list could not be read from the row. The log still knows how far each item was, and the computer does not say that again.
    if ($lost) { foreach ($l in @(Read-TdLogColumn $Previous 'SetupLogJson') + @(Read-TdLogColumn $Previous 'LogJson')) { if ((Get-TdProp $l 'type') -eq 'check' -and $checks.Contains([string](Get-TdProp $l 'itemId'))) { $c = $checks[[string]$l.itemId]; $c.status = [string](Get-TdProp $l 'status'); $c.timeUtc = [string](Get-TdProp $l 'timeUtc') } } }
    # How far the queues got. A row from before these marks was only saved after everything was queued.
    $historySeq = [int]((Get-TdProp $Previous 'HistorySeq') ?? $lastSeq); $messageSeq = [int]((Get-TdProp $Previous 'MessageSeq') ?? $lastSeq)
    $newsSeq = Get-TdNewsSeq $Previous
    $startSeq = [int](Get-TdProp $Previous 'StartSeq'); $doneSeq = [int](Get-TdProp $Previous 'DoneSeq')      # which events the start and finish messages belong to. See Get-TdMessageType
    # The same for pre-provisioning, and which of its two lines came already. A run from before this has neither, so an old line never sends an alert.
    $provisioned = [string](Get-TdProp $Previous 'Provisioned'); $provisionedSeq = [int](Get-TdProp $Previous 'ProvisionedSeq'); $provisionedUtc = [string](ConvertTo-TdUtc (Get-TdProp $Previous 'ProvisionedUtc'))
    $continuedSeq = [int](Get-TdProp $Previous 'ContinuedSeq'); $awayMinutes = [int](Get-TdProp $Previous 'AwayMinutes')          # when it went on after that, and how long it was switched off
    $pre = Read-TdPre $Previous; $preFailedSeq = [int](Get-TdProp $Previous 'PreFailedSeq'); $tries = [string](Get-TdProp $Previous 'Tries')          # what Windows itself said about it, which counts more than those two lines
    $sent = [string](Get-TdProp $Report 'SentUtc'); if ($sent) { $moved = Move-TdPreClock $pre $shift; if ($moved) { $provisionedUtc = Move-TdPreTime $provisionedUtc $moved }; $sent = Move-TdPreTime $sent 120 }
    $hush = [bool](Get-TdProp $Previous 'QuietOnPurpose')          # it said that it stops sending, because nobody signs in. Anything new takes that away
    $new = @($Report.Events | Where-Object { $_.Seq -gt $lastSeq })
    # The newest time of any line so far, only while one of the two lines is missing. The newest and not the last, because a line can be about something that happened earlier.
    $heard = ''; if ($new.Count -and $provisioned -in 'apps', 'screens') { foreach ($l in Read-TdLogText $Previous 'SetupLogJson') { if ($l -match '"timeUtc":"([^"]+)"' -and $Matches[1] -gt $heard) { $heard = $Matches[1] } } }
    foreach ($e in $new) {
        $lastSeq = $e.Seq; if (-not (Test-TdHealthLine $e)) { $newsSeq = $e.Seq }
        if ($e.Type -eq 'setup') { $desk = $false } elseif ($e.Type -ne 'check' -and $e.Type -ne 'info') { $desk = $true }      # everything until the person's window starts is device setup
        $hush = $e.Type -eq 'info' -and -not $e.Status -and -not $desk -and $e.ItemId -ceq 'quiet-on-purpose'
        $line = [ordered]@{ seq = $e.Seq; timeUtc = $e.TimeUtc; type = $e.Type; itemId = $e.ItemId; status = $e.Status; detail = (Limit-TdText $e.Detail 300); phase = $(if ($desk) { 'desktop' } else { 'setup' }); gotUtc = $NowUtc }          # gotUtc: when this report came in, by the relay's clock
        $raw = Get-TdProp $e 'Raw'; if ($raw) { $line.raw = $raw }          # always last. See Remove-TdRawText
        if ($desk) { $log += $line } else { $setupLog += $line }
        if ($e.About) { foreach ($k in $e.About.Keys) { $about[$k] = $e.About[$k] } }
        if ($e.Type -eq 'info') { $s = Get-TdSecurityFact (Remove-TdLogSource $e.Detail); if ($s) { $security[$s.Name] = $s.Value } }
        $at = ConvertTo-TdRelayTime $e.TimeUtc $shift $NowUtc; Update-TdStats -Stats $stats -Event $e -At $at -Desk $desk
        if ($e.Type -in 'completed', 'failed') { $endedAt = $at } elseif ($e.Type -eq 'started') { $endedAt = '' }
        $settled = $e.Type -eq 'declined' -and $accepted -and $e.TimeUtc -lt (ConvertTo-TdUtc $accepted)          # a decline that had to wait, from before they accepted
        if ($e.Type -in 'accepted', 'declined' -and -not $settled) { $decision = $e.Type; $policyName = Limit-TdText (Get-TdProp $e.Policy 'name') 120; $record = Get-TdRecordId -DeviceId $DeviceId -RunId $Report.RunId -Seq $e.Seq -TimeUtc $e.TimeUtc }
        if ($e.Type -in 'setup', 'started' -and -not $startSeq -and -not $signedIn) { $startSeq = $e.Seq }
        if ($e.Type -eq 'done' -and $state -eq 'completed' -and -not $doneSeq) { $doneSeq = $e.Seq }
        # In a normal Autopilot the computer knows its person from the start.
        if ($Report.User -or $about['email']) { $provisioned = 'person' } elseif (-not $pre.by -and (Test-TdHalfStepOld $provisioned $heard $e.TimeUtc)) { $provisioned = "$provisioned late"; $awayMinutes = [int]([DateTimeOffset]$e.TimeUtc - [DateTimeOffset]$heard).TotalMinutes }
        if ($e.TimeUtc -gt $heard) { $heard = $e.TimeUtc }
        # Written before the clock was set right and sent after that: it lies in the future, and belongs as much earlier as the clock was moved.
        $w = $e; if ($sent -and $pre.jump -and $e.TimeUtc -gt $sent) { $w = $e.PSObject.Copy(); $w.TimeUtc = Move-TdPreTime $e.TimeUtc $pre.jump }
        # Windows' own word first. Then the two lines do not count any more. With a person from the start it is not pre-provisioning, whatever a mark says.
        if ($e.Type -eq 'info' -and -not $e.Status -and -not $desk -and -not $signedIn -and ($pre.by -or -not ($Report.User -or $about['email']))) {
            $red = $pre.failed; $start = $pre.start; $round = $pre.round; Step-TdWindowsPre $pre $w $Report.StartedUtc
            if ($pre.round -ne $round) {          # pre-provisioned once more: nothing of the time before counts, so it can be done and alert again
                $provisioned = ''; $provisionedSeq = $continuedSeq = $awayMinutes = 0; $provisionedUtc = $account = ''; $tries = @($tries -split ',' | Where-Object { $_ -and $_ -notlike 'pre:*' }) -join ','
                foreach ($k in 'screen', 'apps', 'device', 'account', 'accountEnd') { $stats.times.Remove($k) }
            }
            if ($pre.failed -and $pre.failed -ne $red) { $preFailedSeq = $e.Seq; $tries = Add-TdTry $tries pre $e.Seq }
            if ($pre.start -ne $start) { $began = $stats.times['start'] = $stats.times['setup'] = ConvertTo-TdRelayTime $pre.start $shift $NowUtc }
            if ($pre.done) { $provisionedUtc = $pre.done; if (-not $provisionedSeq) { $provisionedSeq = $e.Seq; $provisioned = 'done' } }
        }
        # Account setup only runs when a person is there, so such a line says that it was switched on again, also when the line about the restart is missing.
        $person = $provisionedSeq -and -not $continuedSeq -and $e.Seq -ne $provisionedSeq -and $e.Type -eq 'info' -and -not $e.Status -and -not $desk -and $w.TimeUtc -gt $provisionedUtc -and (Test-TdAccountLine $e.Detail)
        if ($pre.by -and $provisionedSeq -and -not $continuedSeq -and $e.Seq -ne $provisionedSeq -and ($pre.back -or $person -or $e.Type -eq 'started')) {
            $continuedSeq = $e.Seq; $gone = if ($pre.back) { [Math]::Round(([DateTimeOffset]$pre.back - [DateTimeOffset]$pre.reseal).TotalMinutes) } else { 0 }          # exact, when Windows said when Reseal was pressed
            $awayMinutes = if ($gone -gt 0) { [int]$gone } else { Get-TdAwayMinutes -Line (@(if ($Previous) { Read-TdLogColumn $Previous 'SetupLogJson' }) + $setupLog + $log) -From $provisionedSeq -To $e.Seq }
        }
        # Only while nobody signed in, and only a real info line: an event this relay does not know has a status.
        if ($pre.by) { }
        elseif ($e.Type -eq 'info' -and -not $e.Status -and -not $desk -and -not $signedIn -and -not $provisionedSeq) {
            $provisioned = Step-TdProvisioned $provisioned $e.Detail
            if ($provisioned -in 'done', 'done late') { $provisionedSeq = $e.Seq; $provisionedUtc = $w.TimeUtc }
        }
        # A restart from before it was done can come late. That is no sign that somebody has it.
        elseif ($provisionedSeq -and -not $continuedSeq -and ($person -or $e.Type -eq 'started' -or ($e.Type -eq 'info' -and -not $e.Status -and $e.Detail -clike 'The computer restarted at *' -and $w.TimeUtc -gt $provisionedUtc))) {
            $continuedSeq = $e.Seq; $gone = Get-TdAwayMinutes -Line (@(if ($Previous) { Read-TdLogColumn $Previous 'SetupLogJson' }) + $setupLog + $log) -From $provisionedSeq -To $e.Seq
            if ($gone -ge 10 -or -not $awayMinutes) { $awayMinutes = $gone }          # otherwise it was off just before that alert, and not after it
        }
        if ($e.Type -eq 'setup' -and -not $setupUtc) { $setupUtc = $e.TimeUtc }
        if ($e.Type -eq 'started' -and -not $signedIn) { $signedIn = $e.TimeUtc }
        switch ($e.Type) {
            'check'     { if ($checks.Contains($e.ItemId)) { $checks[$e.ItemId].status = $e.Status; $checks[$e.ItemId].timeUtc = $e.TimeUtc } }
            'setup'     { $state = 'setup' }                    # installed, but nobody has signed in yet
            # Overdue stays overdue until setup completes or fails, whatever the window does.
            'started'   { if ($state -ne 'overdue') { $state = 'active' }; $finished = '' }
            'resumed'   { if ($state -notin 'completed', 'overdue') { $state = 'active' } }      # finished stays finished, even if the policy still needs a yes
            'paused'    { if ($state -notin 'completed', 'overdue') { $state = 'paused' } }
            'overdue'   { $state = 'overdue' }
            'completed' { $state = 'completed'; $finished = $e.TimeUtc }
            'failed'    { $state = 'failed'; $finished = $e.TimeUtc; $tries = Add-TdTry $tries own $e.Seq }
            'accepted'  { $accepted = $e.TimeUtc }
            'declined'  { $declined = $e.TimeUtc; $declines++ }
        }
    }
    if ($stats.times['accountEnd']) { $account = 'done' } elseif ($stats.times['account']) { $account = 'running' }
    # Intune's own name and serial win over what the device says about itself.
    $name   = if ($Device.deviceName)   { $Device.deviceName }   else { $Report.DeviceName }
    $serial = if ($Device.serialNumber) { $Device.serialNumber } else { $Report.Serial }
    $run = [ordered]@{
        PartitionKey = $DeviceId; RowKey = $Report.RunId
        DeviceName = $name; Serial = $serial; User = $Report.User
        OsBuild = $Report.OsBuild; AppVersion = $Report.AppVersion
        State = $state; StartedUtc = $(if ($pre.start) { $pre.start } else { $Report.StartedUtc }); FinishedUtc = $finished; AcceptedUtc = $accepted; LastSeenUtc = $NowUtc
        SetupUtc = $setupUtc; SignedInUtc = $signedIn; DeclinedUtc = $declined; DeclineCount = $declines; Decision = $decision; RecordId = $record; PolicyName = $policyName; AboutJson = (ConvertTo-Json $about -Compress); SecurityJson = (ConvertTo-Json $security -Compress)
        Account = $account; StatsJson = (ConvertTo-TdStats $stats); NowJson = (ConvertTo-Json (Get-TdRunNow -Stats $stats -State $state -Check $checks.Values) -Compress -Depth 4); BeganUtc = $began; EndedUtc = $endedAt
        QuietAlert = [string](Get-TdProp $Previous 'QuietAlert'); QuietAlertUtc = [string](ConvertTo-TdUtc (Get-TdProp $Previous 'QuietAlertUtc')); ReadyTo = [string](Get-TdProp $Previous 'ReadyTo'); ToldRecord = [string](Get-TdProp $Previous 'ToldRecord')
        LastSeq = $lastSeq; NewsSeq = $newsSeq; HistorySeq = $historySeq; MessageSeq = $messageSeq; StartSeq = $startSeq; DoneSeq = $doneSeq; Provisioned = $provisioned; ProvisionedSeq = $provisionedSeq; ProvisionedUtc = $provisionedUtc; ContinuedSeq = $continuedSeq; AwayMinutes = $awayMinutes; PreJson = $(if ($pre.by -or $pre.boot -or ($provisionedSeq -and $pre.shift)) { ConvertTo-Json $pre -Compress } else { '' }); PreFailedSeq = $preFailedSeq; Tries = $tries; Quiet = [bool](Get-TdProp $Previous 'Quiet'); QuietOnPurpose = $hush; ClaimedUtc = ''; ChecksJson = (ConvertTo-Json @($checks.Values) -Compress -Depth 4)
    }
    # For the daily summary, by the relay's own clock: when it first heard of this run, and when the state or the policy answer last changed. Empty for runs from before this.
    $old = { param($n) [string](Get-TdProp $Previous $n) }; $calm = { param($s) if ($s -eq 'paused') { 'active' } else { $s } }      # closing the window is no news
    $run['FirstSeenUtc'] = if ($Previous) { [string](ConvertTo-TdUtc (& $old 'FirstSeenUtc')) } else { $NowUtc }
    $run['ChangedUtc'] = if (-not $Previous -or (& $calm $state) -ne (& $calm (& $old 'State')) -or $decision -ne (& $old 'Decision') -or [bool]$pre.failed -ne [bool](Read-TdPre $Previous).failed -or $declines -ne [int](Get-TdProp $Previous 'DeclineCount')) { $NowUtc } else { [string](ConvertTo-TdUtc (& $old 'ChangedUtc')) }
    $times = & $old 'ChangeTimes'; if (-not $times) { $times = & $old 'ChangedUtc' }          # one for each day, because a run can change again before the summary of the day before is made
    $run['ChangeTimes'] = Join-TdChangeTime $times $(if ($run['ChangedUtc'] -eq $NowUtc) { $NowUtc })
    foreach ($p in @{ Name = 'LogJson'; New = $log }, @{ Name = 'SetupLogJson'; New = $setupLog }) {
        # No new lines for this part: its cells stay as they are.
        if ($Previous -and -not $p.New.Count) { foreach ($c in $script:LogColumns) { $v = [string](Get-TdProp $Previous "$($p.Name)$c"); $run["$($p.Name)$c"] = if ($v -or $c) { $v } else { '[]' } }; continue }
        $cells = ConvertTo-TdLogColumn $p.Name (@(Read-TdLogText $Previous $p.Name) + $p.New); foreach ($k in $cells.Keys) { $run[$k] = $cells[$k] }
    }
    $run = [pscustomobject]$run; Update-TdFinish -Run $run -Previous $Previous -New $new
    # A computer that says it stops on purpose gets no "No contact". So its word alone is not enough: nobody may be known, and the relay itself must have seen it for that long. The hour is for a first report that came a little late.
    if ($run.QuietOnPurpose -and -not (Test-TdHushRight $run $(if ($new.Count) { $GiveUpHours - 1 } else { 24 }))) { $run.QuietOnPurpose = $false; if ($new.Count) { Write-Warning "Setup $($run.RowKey) said that it stops reporting on purpose. That is not believed, because somebody is known for it or it is too new." -WarningAction Continue } }
    [pscustomobject]@{ New = $new; Run = $run }
}
# ---------------------------------------------------------------- storage
function Get-TdRunUri {
    param([string]$DeviceId, [string]$RunId)
    "https://$(Get-TdSetting TOUCHDOWN_STORAGE).table.core.windows.net/Runs(PartitionKey='$DeviceId',RowKey='$RunId')"
}

function Get-TdRun {
    <# One row, or $null. Its ETag comes along, so that Save-TdRun can tell whether it changed since. -Small leaves out the logs. #>
    param([Parameter(Mandatory)][string]$DeviceId, [Parameter(Mandatory)][string]$RunId, [switch]$Small)
    $status = 0; $back = @{}
    $r = Invoke-RestMethod -Uri "$(Get-TdRunUri $DeviceId $RunId)$(if ($Small) { "?`$select=$script:SmallColumns" })" -Headers (Get-TdStorageHeader) -SkipHttpErrorCheck -StatusCodeVariable status -ResponseHeadersVariable back -TimeoutSec 15
    if ($status -eq 404) { return $null }
    if ($status -ne 200) { throw "Reading the live status failed with HTTP $status." }
    $r | Add-Member -NotePropertyName ETag -NotePropertyValue ([string]@($back['ETag'])[0]) -Force -PassThru
}

function Save-TdRun {
    <# -ETag: only when the row is still the one that was read. -New: only when there is no row yet. Neither: always. Returns the new ETag. #>
    param([Parameter(Mandatory)]$Run, [string]$ETag, [switch]$New)
    $body = [Text.Encoding]::UTF8.GetBytes(($Run | Select-Object * -ExcludeProperty ETag | ConvertTo-Json -Depth 4 -Compress))
    $method = 'Put'; $uri = Get-TdRunUri $Run.PartitionKey $Run.RowKey; $h = Get-TdStorageHeader; $status = 0; $back = @{}
    if ($New) { $method = 'Post'; $uri = $uri -replace '\(.*$', ''; $h['Prefer'] = 'return-no-content' }      # tables have no If-None-Match. A POST never replaces a row
    elseif ($ETag) { $h['If-Match'] = $ETag }
    [void](Invoke-RestMethod -Method $method -Uri $uri -Headers $h -Body $body -ContentType 'application/json' -SkipHttpErrorCheck -StatusCodeVariable status -ResponseHeadersVariable back -TimeoutSec 15)
    if ($status -in 409, 412) { throw [Data.DBConcurrencyException]::new('Another request saved the live status first.') }
    if ($status -notin 200, 201, 204) { throw "Saving the live status failed with HTTP $status." }
    [string]@($back['ETag'])[0]
}

function Edit-TdRun {
    <# Changes only these columns of a row and leaves the rest alone. -ETag: only when the row is still the one that was read. Returns the new ETag. #>
    param([Parameter(Mandatory)][string]$DeviceId, [Parameter(Mandatory)][string]$RunId, [Parameter(Mandatory)][Collections.IDictionary]$Change, [string]$ETag)
    $row = [ordered]@{ PartitionKey = $DeviceId; RowKey = $RunId }; foreach ($k in $Change.Keys) { $row[$k] = $Change[$k] }
    $h = Get-TdStorageHeader; $h['If-Match'] = $(if ($ETag) { $ETag } else { '*' }); $status = 0; $back = @{}          # without If-Match Azure would make a new row
    [void](Invoke-RestMethod -CustomMethod MERGE -Uri (Get-TdRunUri $DeviceId $RunId) -Headers $h -Body ([Text.Encoding]::UTF8.GetBytes((ConvertTo-Json $row -Depth 4 -Compress))) -ContentType 'application/json' -SkipHttpErrorCheck -StatusCodeVariable status -ResponseHeadersVariable back -TimeoutSec 15)
    if ($status -in 404, 409, 412) { throw [Data.DBConcurrencyException]::new('Another request saved the live status first.') }
    if ($status -notin 200, 204) { throw "Saving the live status failed with HTTP $status." }
    [string]@($back['ETag'])[0]
}

function Get-TdRunChange {
    <# What a report without new events can change on a row, and only what is different. Everything else on a run comes from its events. #>
    param([Parameter(Mandatory)]$Before, [Parameter(Mandatory)]$Run)
    $out = [ordered]@{}
    foreach ($n in 'DeviceName', 'Serial', 'User', 'OsBuild', 'AppVersion', 'StartedUtc', 'LastSeenUtc', 'ChecksJson', 'NowJson', 'GroupTag', 'TagUtc', 'ImagedAt', 'LookedUtc', 'ClaimedUtc') {
        $v = Get-TdProp $Run $n; if ($null -eq $v) { continue }
        $was = Get-TdProp $Before $n; if ($was -is [DateTime]) { $was = ConvertTo-TdUtc $was }          # a time from the table comes back as a date
        if ([string]$v -cne [string]$was) { $out[$n] = $v }
    }
    $out
}

function Test-TdRunBusy {
    <# True while another request is passing on events of this run. One that stopped halfway is not waited for. #>
    param($Run)
    $since = Get-TdProp $Run 'ClaimedUtc'
    [bool]$since -and ([DateTimeOffset]::UtcNow - [DateTimeOffset]$since).TotalSeconds -lt $script:ClaimSeconds
}

function Add-TdQueueMessage {
    param([Parameter(Mandatory)][ValidateSet('touchdown-history', 'touchdown-notify', 'touchdown-test')][string]$Queue, [Parameter(Mandatory)]$Message)
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($Message | ConvertTo-Json -Depth 6 -Compress)))
    $uri = "https://$(Get-TdSetting TOUCHDOWN_STORAGE).queue.core.windows.net/$Queue/messages"
    [void](Invoke-WebRequest -Method Post -Uri $uri -Headers (Get-TdStorageHeader) -Body "<QueueMessage><MessageText>$b64</MessageText></QueueMessage>" -ContentType 'application/xml' -TimeoutSec 15)
}

function Get-TdQueueSize {
    <# How many bytes a message takes before it is encoded. #>
    param([Parameter(Mandatory)]$Message)
    [Text.Encoding]::UTF8.GetByteCount(($Message | ConvertTo-Json -Depth 6 -Compress))
}

function Add-TdHistoryMessage {
    <# One report can carry more lines than a queue message holds, so they are split over as many as it takes. #>
    param([object[]]$Row)
    $now = [Collections.Generic.List[object]]::new(); $size = 0
    foreach ($r in $Row) {
        $n = 1 + (Get-TdQueueSize $r)
        if ($now.Count -and $size + $n -gt $script:MaxQueueBytes) { Add-TdQueueMessage -Queue touchdown-history -Message @{ rows = $now.ToArray() }; $now.Clear(); $size = 0 }
        $now.Add($r); $size += $n
    }
    if ($now.Count) { Add-TdQueueMessage -Queue touchdown-history -Message @{ rows = $now.ToArray() } }
}

# What one computer has done lately. The row sits next to its runs. It has no LastSeenUtc, so the live view never lists it.
function Get-TdUsage { param([Parameter(Mandatory)][string]$DeviceId) Get-TdRun $DeviceId 'usage' }
function Save-TdUsage { param([Parameter(Mandatory)]$Usage) $tag = [string](Get-TdProp $Usage 'ETag'); [void](Save-TdRun $Usage -ETag $tag -New:(-not $tag)) }      # only when nobody else saved it since it was read

function New-TdUsage {
    <# The counts so far, or fresh ones when the last 24 hours are over. #>
    param($Previous, [Parameter(Mandatory)][string]$DeviceId, [Parameter(Mandatory)][string]$NowUtc)
    $new = [pscustomobject]@{ PartitionKey = $DeviceId; RowKey = 'usage'; SinceUtc = $NowUtc; RunCount = 0; MessageCount = 0; DecisionCount = 0; EventCount = 0; Records = ''; ETag = [string](Get-TdProp $Previous 'ETag') }
    if ($Previous -and ([DateTimeOffset]$NowUtc - [DateTimeOffset]$Previous.SinceUtc).TotalHours -lt 24) {
        $new.SinceUtc = $Previous.SinceUtc; $new.Records = [string](Get-TdProp $Previous 'Records')
        foreach ($n in 'RunCount', 'MessageCount', 'DecisionCount', 'EventCount') { $new.$n = [int](Get-TdProp $Previous $n) }      # rows from the version before do not have them all
    }
    $new
}

function Update-TdUsage {
    <# Counts something BEFORE it is done. Change gets the counts and changes them, or returns $false when there is no room, and then nothing is saved.
       When another request saved the counts first, it is asked again with the new ones, so requests at the same moment cannot all slip through. #>
    param([Parameter(Mandatory)][string]$DeviceId, [Parameter(Mandatory)][string]$NowUtc, [Parameter(Mandatory)][scriptblock]$Change)
    for ($turn = 1; ; $turn++) {
        $usage = New-TdUsage -Previous (Get-TdUsage $DeviceId) -DeviceId $DeviceId -NowUtc $NowUtc
        $said = & $Change $usage
        if ($said -is [bool] -and -not $said) { return $false }
        try { Save-TdUsage $usage; return $said } catch [Data.DBConcurrencyException] { if ($turn -ge 8) { throw }; Start-Sleep -Milliseconds (Get-Random -Minimum 10 -Maximum (60 * $turn)) }
    }
}

# ---------------------------------------------------------------- reports with nothing new
function Test-TdBeatRoom {
    <# Counts a report without anything new. False when this computer sent far more of them today than a real one can. Only in the memory of this process: it protects the server, and needs no exact count. #>
    param([Parameter(Mandatory)][string]$DeviceId, [DateTime]$Now = [DateTime]::UtcNow)
    $s = Get-TdStore 'Beats'; [Threading.Monitor]::Enter($s.SyncRoot)
    try {
        if (-not $s.Data) { $s.Data = @{} }
        if ($s.Data.Count -ge 5000) { foreach ($k in @($s.Data.Keys)) { if (($Now - $s.Data[$k].Since).TotalHours -ge 24) { $s.Data.Remove($k) } } }
        $c = $s.Data[$DeviceId]; if (-not $c -or ($Now - $c.Since).TotalHours -ge 24) { $c = $s.Data[$DeviceId] = @{ Since = $Now; Count = 0 } }
        $c.Count++; if ($c.Count -eq $script:MaxBeatsPerDay + 1) { Write-Warning "$DeviceId sent more than $script:MaxBeatsPerDay reports with nothing new in 24 hours. It is asked to try again later. This is said once." }
        $c.Count -le $script:MaxBeatsPerDay
    } finally { [Threading.Monitor]::Exit($s.SyncRoot) }
}

# ---------------------------------------------------------------- is Touchdown itself healthy
# One row (relay/trouble) says so, and the live page shows it. The reports fill it as they come in, and the Watch timer every 15 minutes.
function Edit-TdTrouble {
    <# Changes the health row. Change gets the row as it is now. When somebody else saved it first, it is asked again with the new one. #>
    param([Parameter(Mandatory)][scriptblock]$Change)
    for ($turn = 1; ; $turn++) {
        $was = Get-TdRun 'relay' 'trouble'; $new = [pscustomobject]@{ PartitionKey = 'relay'; RowKey = 'trouble' }
        foreach ($n in 'HistoryCount', 'NotifyCount', 'Refused', 'RefusedNow', 'DroppedAlerts') { $new | Add-Member $n ([int](Get-TdProp $was $n)) }
        foreach ($n in 'CheckedUtc', 'TurnUtc', 'SteadyUtc', 'LastReportUtc', 'CaExpiresUtc', 'DroppedUtc') { $new | Add-Member $n ([string](ConvertTo-TdUtc (Get-TdProp $was $n))) }
        $new | Add-Member RefusedWhy ([string](Get-TdProp $was 'RefusedWhy'))
        & $Change $new
        try { [void](Save-TdRun $new -ETag ([string](Get-TdProp $was 'ETag')) -New:(-not $was)); return } catch [Data.DBConcurrencyException] { if ($turn -ge 5) { throw }; Start-Sleep -Milliseconds (Get-Random -Minimum 10 -Maximum (60 * $turn)) }
    }
}

function Add-TdHealth {
    <# Remembers that a report was accepted, that one was refused and why, or that an alert was dropped. Never throws and hardly ever waits: it is counted in memory and saved once a minute.
       -Now saves what there is. #>
    param([switch]$Report, [string]$Refused, [switch]$DroppedAlert, [switch]$Now)
    try {
        $time = [DateTime]::UtcNow; $utc = $time.ToString('yyyy-MM-ddTHH:mm:ssZ'); $s = Get-TdStore 'Health'
        [Threading.Monitor]::Enter($s.SyncRoot)
        try {
            if (-not $s.Data) { $s.Data = @{ Last = ''; Count = 0; Why = ''; Dropped = 0; SavedAt = [DateTime]::MinValue } }
            $d = $s.Data
            if ($Report) { $d.Last = $utc }; if ($Refused) { $d.Count++; $d.Why = Limit-TdText $Refused 300 }; if ($DroppedAlert) { $d.Dropped++ }
            if (-not ($d.Last -or $d.Count -or $d.Dropped) -or (-not $Now -and ($time - $d.SavedAt).TotalSeconds -lt $script:HealthSeconds)) { return }
            $mine = $d.Clone(); $d.SavedAt = $time; $d.Last = ''; $d.Count = 0; $d.Dropped = 0          # nobody else saves these now
        } finally { [Threading.Monitor]::Exit($s.SyncRoot) }
        try {
            Edit-TdTrouble {
                param($t) if ($mine.Last -gt $t.LastReportUtc) { $t.LastReportUtc = $mine.Last }
                if ($mine.Count) { $t.RefusedNow += $mine.Count; $t.RefusedWhy = $mine.Why }
                if ($mine.Dropped) { $t.DroppedAlerts += $mine.Dropped; $t.DroppedUtc = $utc }
            }
        } catch {
            # Not saved, so it goes along with the next one.
            [Threading.Monitor]::Enter($s.SyncRoot); try { $s.Data.Count += $mine.Count; $s.Data.Dropped += $mine.Dropped; if ($mine.Last -gt $s.Data.Last) { $s.Data.Last = $mine.Last } } finally { [Threading.Monitor]::Exit($s.SyncRoot) }
            throw
        }
    } catch { Write-Warning "The health of the relay could not be saved: $($_.Exception.Message)" -WarningAction Continue }
}

function Get-TdCaExpiry {
    <# When the first of the trusted Intune certificates ends, or ''. When one was renewed and both are in the list, only the newest of that name counts. #>
    param([Parameter(Mandatory)]$TrustedCa)
    $ends = @{}; foreach ($c in $TrustedCa) { $e = $c.NotAfter.ToUniversalTime(); if (-not $ends[$c.Subject] -or $e -gt $ends[$c.Subject]) { $ends[$c.Subject] = $e } }
    if ($ends.Count) { ($ends.Values | Sort-Object | Select-Object -First 1).ToString('yyyy-MM-ddTHH:mm:ssZ') } else { '' }
}

# After 8 tries Azure moves a queue message aside, into a queue nobody reads. A timer counts those and the live page shows the count.
function Get-TdQueueCount {
    param([Parameter(Mandatory)][string]$Queue)
    $r = Invoke-WebRequest -Uri "https://$(Get-TdSetting TOUCHDOWN_STORAGE).queue.core.windows.net/$Queue`?comp=metadata" -Headers (Get-TdStorageHeader) -SkipHttpErrorCheck -TimeoutSec 15
    if ($r.StatusCode -eq 404) { return 0 }                  # Azure makes it the first time something fails
    if ($r.StatusCode -ne 200) { throw "Counting $Queue failed with HTTP $($r.StatusCode)." }
    [int]@($r.Headers['x-ms-approximate-messages-count'])[0]
}

function Update-TdTrouble {
    <# The timer's part of the health row. CheckedUtc only moves when everything could be checked, so an old time there means that something is wrong. #>
    Add-TdHealth -Now
    $lost = $unsent = 0; $failed = $null; $utc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); $ends = ''
    try { $lost = Get-TdQueueCount 'touchdown-history-poison'; $unsent = Get-TdQueueCount 'touchdown-notify-poison' } catch { $failed = $_ }
    if ($lost) { Write-Error -ErrorAction Continue "History lines could not be saved to the log (batches: $lost). They wait in touchdown-history-poison for up to 7 days." }
    if ($unsent) { Write-Error -ErrorAction Continue "Alerts could not be sent: $unsent. They wait in touchdown-notify-poison for up to 7 days." }
    try { $ends = Get-TdCaExpiry (Get-TdTrustedCa) } catch { Write-Warning "The Intune certificates in the settings could not be read: $($_.Exception.Message)" }
    Edit-TdTrouble {
        param($t) $gap = if ($t.TurnUtc) { ([DateTimeOffset]$utc - [DateTimeOffset]$t.TurnUtc).TotalMinutes } else { [double]::MaxValue }
        # A second run right after the first is not a new turn, or the count would be gone before anyone saw it.
        if ($gap -ge 10) { $t.Refused = $t.RefusedNow; $t.RefusedNow = 0; if (-not $t.Refused) { $t.RefusedWhy = '' }; $t.TurnUtc = $utc }
        if (-not $t.SteadyUtc -or $gap -gt 35) { $t.SteadyUtc = $utc }          # since when no turn was missed. See Send-TdQuietAlert
        if ($t.DroppedUtc -and ([DateTimeOffset]$utc - [DateTimeOffset]$t.DroppedUtc).TotalHours -ge 24) { $t.DroppedAlerts = 0; $t.DroppedUtc = '' }
        $t.CaExpiresUtc = $ends
        if (-not $failed) { $t.HistoryCount = $lost; $t.NotifyCount = $unsent; $t.CheckedUtc = $utc }
    }
    if ($failed) { throw $failed }
}

function Get-TdTrouble {
    <# For the live page. Not knowing must not take the page down. #>
    try { $t = Get-TdRun 'relay' 'trouble' } catch { Write-Warning $_.Exception.Message; return $null }
    if (-not $t) { return }
    $utc = { param($n) [string](ConvertTo-TdUtc (Get-TdProp $t $n)) }
    # refused: the last whole turn of the timer and the time since then, so it is there right away and does not flicker.
    [ordered]@{
        history = [int]$t.HistoryCount; notify = [int]$t.NotifyCount; droppedAlerts = [int](Get-TdProp $t 'DroppedAlerts')
        lastReportUtc = (& $utc 'LastReportUtc'); refused = [int](Get-TdProp $t 'Refused') + [int](Get-TdProp $t 'RefusedNow'); refusedWhy = [string](Get-TdProp $t 'RefusedWhy')
        caExpiresUtc = (& $utc 'CaExpiresUtc'); checkedUtc = (& $utc 'CheckedUtc')
    }
}

# ---------------------------------------------------------------- setups that went silent
# A computer that dies cannot say so. The Watch timer looks for it. One alert for each setup, ever.
#   asked    the timer put it in the queue, without a place
#   sending  Notify is making one message for each place that wants it
#   sent     done. A second copy of the same alert stops here
# If something stops halfway, the timer asks again after an hour.
function Test-TdQuietDue {
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][DateTimeOffset]$Now)
    $id = [guid]::Empty; $mark = [string](Get-TdProp $Run 'QuietAlert'); $at = ConvertTo-TdUtc (Get-TdProp $Run 'QuietAlertUtc')
    if ($mark -in 'sent', 'skipped' -or ($mark -and $at -and ($Now - [DateTimeOffset]$at).TotalMinutes -lt 60) -or -not [guid]::TryParse([string](Get-TdProp $Run 'RowKey'), [ref]$id)) { return $false }
    $f = Get-TdRunFact -Run $Run -Check @([string](Get-TdProp $Run 'ChecksJson') | ConvertFrom-Json -DateKind String) -Now $Now -QuietMinutes $script:QuietAlertMinutes
    $f.State -in 'setup', 'active', 'overdue', 'paused' -and $f.Quiet -and -not $f.Boxed -and -not $f.PreFailed          # a red screen was told already
}

function Send-TdQuietAlert {
    <# Queues one alert for each setup that went silent and is not waiting in its box. Says how many. The select has every column that Get-TdRunFact and Test-TdPersonKnown read. #>
    param([int]$Max = 50, [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow)
    # After a stop of the relay every computer looks silent. They get at least one turn to come back.
    $steady = ConvertTo-TdUtc (Get-TdProp (Get-TdRun 'relay' 'trouble') 'SteadyUtc'); if (-not $steady -or ($Now - [DateTimeOffset]$steady).TotalMinutes -lt 10) { return 0 }
    $rows = @(Get-TdLiveRow -Days $script:QuietAlertDays -Select '$select=PartitionKey,RowKey,Serial,User,State,StartedUtc,LastSeenUtc,FirstSeenUtc,SetupUtc,DoneSeq,Decision,AcceptedUtc,ChecksJson,Account,Provisioned,ContinuedSeq,QuietOnPurpose,PreJson,QuietAlert,QuietAlertUtc'); $gone = Find-TdReplaced $rows; $count = 0
    foreach ($r in $rows) {
        if ($count -ge $Max) { break }
        try {
            if ($gone.Contains([string]$r.RowKey) -or -not (Test-TdQuietDue $r $Now)) { continue }
            # Read it once more, and only take it as it was then: the computer may be back.
            $run = Get-TdRun $r.PartitionKey $r.RowKey; if (-not $run -or -not (Test-TdQuietDue $run $Now)) { continue }
            $tag = [string](Get-TdProp $run 'ETag'); $utc = $Now.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ'); $id = [string]$run.PartitionKey
            $run = $run | ConvertTo-Json -Depth 4 | ConvertFrom-Json -DateKind String          # times as text, the same as in every other queued message
            if ((New-TdUsage -Previous (Get-TdUsage $id) -DeviceId $id -NowUtc $utc).MessageCount -ge $script:MaxMessagesPerDay) {
                Write-Warning "Too many messages from $id in 24 hours. Not sent: quiet."; [void](Edit-TdRun $id $run.RowKey @{ QuietAlert = 'skipped'; QuietAlertUtc = $utc } -ETag $tag); continue
            }
            $tag = Edit-TdRun $id $run.RowKey @{ QuietAlert = 'asked'; QuietAlertUtc = $utc } -ETag $tag
            $item = @{ Type = 'quiet'; DeviceId = $id; RunId = [string]$run.RowKey; Webhook = ''; Detail = ''; TimeUtc = [string](ConvertTo-TdUtc $run.LastSeenUtc); Run = (Get-TdMessageRun $run); Info = (New-TdMessageInfo -Run $run -Type 'quiet') }
            try { Add-TdQueueMessage -Queue touchdown-notify -Message $item }
            catch { $failed = $_; try { [void](Edit-TdRun $id $run.RowKey @{ QuietAlert = '' } -ETag $tag) } catch { Write-Warning "The mark for a quiet alert could not be put back: $($_.Exception.Message)" }; throw $failed }      # the next turn tries again
            $count++; try { [void](Update-TdUsage -DeviceId $id -NowUtc $utc -Change { param($c) $c.MessageCount++; $true }) } catch { Write-Warning "The daily count could not be saved: $($_.Exception.Message)" }
        }
        catch [Data.DBConcurrencyException] { continue }          # the computer is back, or another turn has it
        catch { Write-Error -ErrorAction Continue "The quiet alert for setup $(Get-TdProp $r 'RowKey') could not be queued: $($_.Exception.Message)" }
    }
    $count
}

function Send-TdQuietItem {
    <# Notify's part: one message for each place that wants it, unless that was already done. Throws, so the queue tries again. #>
    param([Parameter(Mandatory)]$Item)
    if (Get-TdProp $Item 'Places') { [void](Send-TdNotification -Item $Item); return }          # what was left of one that is already marked as sent
    $id = [string](Get-TdProp $Item 'DeviceId'); $no = [string](Get-TdProp $Item 'RunId'); $run = Get-TdRun $id $no -Small; $mark = [string](Get-TdProp $run 'QuietAlert'); $at = ConvertTo-TdUtc (Get-TdProp $run 'QuietAlertUtc')
    if (-not $run -or $mark -eq 'sent') { return }
    $utc = { [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') }
    if ($mark -eq 'sending' -and $at -and ([DateTimeOffset]::UtcNow - [DateTimeOffset]$at).TotalSeconds -lt 100) { throw 'Another copy of this quiet alert is being sent.' }      # the queue waits 2 minutes before it tries again
    [void](Edit-TdRun $id $no @{ QuietAlert = 'sending'; QuietAlertUtc = (& $utc) } -ETag ([string]$run.ETag))
    [void](Send-TdNotification -Item $Item)
    [void](Edit-TdRun $id $no @{ QuietAlert = 'sent'; QuietAlertUtc = (& $utc) })
}

# ---------------------------------------------------------------- old runs
# The live page reads through the whole table, so runs nobody has heard from in a long time are taken off it. Policy records and the history are kept somewhere else.
function Get-TdRunDays {
    <# How long a run stays. At least 7 days, because that is what the live page shows. #>
    $text = Get-TdSetting TOUCHDOWN_RUN_DAYS '30'; $n = 0
    if ([int]::TryParse($text, [ref]$n) -and $n -ge 7 -and $n -le 3650) { return $n }
    Write-Warning "TOUCHDOWN_RUN_DAYS is '$text'. It should be a number from 7 to 3650. Using 30."
    30
}

function Test-TdRunDone {
    <# True when a completed run is really finished: the policy is accepted, or there is none and the window was closed. The page has the same rule (ended). Runs from before the mark for a closed window count as closed. #>
    param($Run)
    $answer = [string](Get-TdProp $Run 'Decision'); $seq = Get-TdProp $Run 'DoneSeq'
    if ([string](Get-TdProp $Run 'State') -ne 'completed' -or $answer -eq 'declined') { return $false }
    $answer -or (Get-TdProp $Run 'AcceptedUtc') -or $null -eq $seq -or [int]$seq -gt 0
}

function Test-TdRunOld {
    <# True for a run that can go. Never for the usage and trouble rows, or while something still has to be sent. #>
    param($Run, [Parameter(Mandatory)][string]$SinceUtc, [switch]$Replaced)
    $id = [guid]::Empty; $seen = ConvertTo-TdUtc (Get-TdProp $Run 'LastSeenUtc')
    if (-not [guid]::TryParse([string](Get-TdProp $Run 'RowKey'), [ref]$id) -or -not $seen -or $seen -ge $SinceUtc) { return $false }
    # Not finished: perhaps set up in advance and still in its box, or the policy is still open or declined. Taking it away would lose what was done, so it stays a year. Unless the computer was set up again after it: then nobody waits for this one.
    $state = [string](Get-TdProp $Run 'State')
    if (-not $Replaced -and $state -and $state -ne 'failed' -and -not (Test-TdRunDone $Run) -and $seen -ge [DateTime]::UtcNow.AddDays(-$script:UnfinishedRunDays).ToString('yyyy-MM-ddTHH:mm:ssZ')) { return $false }
    # The last mark can fail to save, and then nobody ever puts it right. After twice the time nothing is coming any more.
    $from = [DateTimeOffset]$SinceUtc; if ([DateTimeOffset]$seen -lt $from - ([DateTimeOffset]::UtcNow - $from)) { return $true }
    if (Get-TdProp $Run 'ClaimedUtc') { return $false }
    foreach ($n in 'HistorySeq', 'MessageSeq') { $v = Get-TdProp $Run $n; if ($null -ne $v -and [int]$v -lt [int](Get-TdProp $Run 'LastSeq')) { return $false } }      # not there: a row from before these marks, with nothing left to send
    $true
}

function Remove-TdOldRun {
    <# Removes a small batch and says how many. The next turn of the timer does the rest. #>
    param([int]$Max = 100)
    $since = [DateTime]::UtcNow.AddDays(-(Get-TdRunDays)).ToString('yyyy-MM-ddTHH:mm:ssZ'); $gone = 0; $next = ''
    $base = "https://$(Get-TdSetting TOUCHDOWN_STORAGE).table.core.windows.net/Runs()?`$filter=" + [uri]::EscapeDataString("LastSeenUtc lt '$since'") + '&$select=PartitionKey,RowKey,State,Decision,AcceptedUtc,DoneSeq,LastSeenUtc,LastSeq,HistorySeq,MessageSeq,ClaimedUtc,Serial,User,StartedUtc,FirstSeenUtc,SetupUtc'; $rows = [Collections.Generic.List[object]]::new()
    do {
        $h = @{}; $page = Invoke-RestMethod -Uri ($base + $next) -Headers (Get-TdStorageHeader) -ResponseHeadersVariable h -TimeoutSec 20
        foreach ($r in $page.value) { $rows.Add($r) }
        $next = ''
        if ($h['x-ms-continuation-NextPartitionKey']) {
            $next = '&NextPartitionKey=' + [uri]::EscapeDataString($h['x-ms-continuation-NextPartitionKey'][0])
            if ($h['x-ms-continuation-NextRowKey']) { $next += '&NextRowKey=' + [uri]::EscapeDataString($h['x-ms-continuation-NextRowKey'][0]) }
        }
    } while ($next)
    # A setup that was replaced goes first. While it is there, the one that took its place stays too. Otherwise the old one would look like a computer that still waits for its person.
    $by = Find-TdReplaced $rows; $hold = @{}
    foreach ($r in $rows | Sort-Object -Stable { -not $by.Contains([string]$_.RowKey) }) {
        if ($gone -ge $Max) { return $gone }
        $old = [string]$by[[string]$r.RowKey]; if ($old) { $hold[$old] = 1 + [int]$hold[$old] }
        if ($hold[[string]$r.RowKey] -or -not (Test-TdRunOld $r $since -Replaced:([bool]$old))) { continue }
        # Read it once more, and only remove it as it was then: the computer may be back.
        $now = Get-TdRun $r.PartitionKey $r.RowKey
        if (-not $now -or -not $now.ETag -or -not (Test-TdRunOld $now $since -Replaced:([bool]$old))) { continue }
        $status = 0
        [void](Invoke-RestMethod -Method Delete -Uri (Get-TdRunUri $r.PartitionKey $r.RowKey) -Headers ((Get-TdStorageHeader) + @{ 'If-Match' = $now.ETag }) -SkipHttpErrorCheck -StatusCodeVariable status -TimeoutSec 15)
        if ($status -in 404, 412) { continue }
        if ($status -ne 204) { throw "Removing an old run failed with HTTP $status." }
        $gone++; if ($old) { $hold[$old]-- }
    }
    $gone
}

# ---------------------------------------------------------------- history (Log Analytics)
# Every event and every sent message passes through here, so this is also the place to copy them to a SIEM.
function ConvertTo-TdHistoryRow {
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)]$Events, [Parameter(Mandatory)][string]$NowUtc)
    $names = @{}
    foreach ($c in @($Run.ChecksJson | ConvertFrom-Json -DateKind String)) { $names[$c.id] = $c.name }
    foreach ($e in $Events) {
        $note = if ($e.Type -in 'accepted', 'declined') { "Record $(Get-TdRecordId -DeviceId $Run.PartitionKey -RunId $Run.RowKey -Seq $e.Seq -TimeUtc $e.TimeUtc). $($e.Detail)".Trim() } else { $e.Detail }
        [ordered]@{
            TimeGenerated = $NowUtc; EventTime = $e.TimeUtc; RunId = $Run.RowKey; Seq = $e.Seq; EventType = $e.Type
            DeviceId = $Run.PartitionKey; DeviceName = $Run.DeviceName; Serial = $Run.Serial; UserName = $Run.User
            ItemId = $e.ItemId; ItemName = [string]$names[$e.ItemId]; ItemStatus = $e.Status; Detail = $note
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

# ---------------------------------------------------------------- the places alerts go to
function Get-TdWebhook {
    <# The list is in alerts.json, and each link in a secret of its own, which Get-TdLink reads. A setup from before that file has everything in one Key Vault secret. Re-read every 5 minutes, so changes need no redeploy. #>
    if ($script:HookCache -and $script:HookCache.Expires -gt [DateTime]::UtcNow) { return $script:HookCache.List }
    $places = Get-TdPlaceList
    if ($null -ne $places) { $script:HookCache = @{ List = $places; Expires = [DateTime]::UtcNow.AddMinutes(5) }; return $places }
    $uri = 'https://{0}.vault.azure.net/secrets/touchdown-webhooks?api-version=7.4' -f (Get-TdSetting TOUCHDOWN_VAULT)
    $status = 0
    $r = Invoke-RestMethod -Uri $uri -Headers @{ Authorization = 'Bearer ' + (Get-TdToken 'https://vault.azure.net') } -SkipHttpErrorCheck -StatusCodeVariable status -TimeoutSec 15
    if ($status -eq 404) { $list = @() }                  # nobody has added a webhook yet
    elseif ($status -eq 200) { $list = @(ConvertFrom-TdWebhookList $r.value) }
    else { throw "The list of alert places could not be read (HTTP $status)." }
    $script:HookCache = @{ List = $list; Expires = [DateTime]::UtcNow.AddMinutes(5) }
    $list
}

# ---------------------------------------------------------------- instant updates (Azure SignalR, optional)
function Get-TdPushEndpoint {
    <# The SignalR address, or $null when instant updates are off. Plain http is only for the pretend service on this computer. #>
    $u = $null
    if (-not [uri]::TryCreate((Get-TdSetting TOUCHDOWN_SIGNALR ''), 'Absolute', [ref]$u)) { return $null }
    if (($u.Scheme -eq 'https' -and $u.Host -like '*.service.signalr.net') -or ($u.Scheme -eq 'http' -and $u.Host -eq 'localhost')) { return $u.GetLeftPart('Authority') }
    $null
}

function Test-TdHealthLine {
    <# There is one every 30 seconds. They are not sent instantly, or they would use up the free size. The page reads them from storage. #>
    param($Line)
    $Line.type -eq 'info' -and $Line.detail -like 'Health: *'
}

function Get-TdNewsSeq {
    <# The number of the last line that is not a health line. Rows from before this was kept only have LastSeq. #>
    param($Run)
    [int]((Get-TdProp $Run 'NewsSeq') ?? (Get-TdProp $Run 'LastSeq'))
}

function ConvertTo-TdLivePush {
    <# One change: the run without its log, plus only the new log lines, without their raw part: that would make the message several times as big, and the page reads it from /live. previousSeq is the news number before this one, so the page can notice a gap.
       Every open page gets the same message, also those of viewers. So no record number and nothing about a reason goes in it. An admin's page gets those from /live. #>
    param([Parameter(Mandatory)]$Run, [int]$PreviousSeq)
    $all = @(Read-TdLogText $Run 'SetupLogJson') + @(Read-TdLogText $Run 'LogJson')      # device setup and desktop. Only the new ones are decoded
    $live = @(ConvertTo-TdLiveRun @($Run))[0]; $live.logTotal = $all.Count
    $new = @($all | Where-Object { (Get-TdLogSeq $_) -gt $PreviousSeq } | ConvertFrom-Json -DateKind String | Where-Object { -not (Test-TdHealthLine $_) } | Sort-Object { [int]$_.seq }); foreach ($l in $new) { $l.PSObject.Properties.Remove('raw') }; $live = Hide-TdPrivate $live; [void](Hide-TdPrivate @{ log = $new })
    [ordered]@{ target = 'run'; arguments = @([ordered]@{ version = 1; previousSeq = $PreviousSeq; run = $live; log = $new }) }
}

function Send-TdLivePush {
    <# Best effort. Never throws and gives up after a few seconds. After a failure it rests for a minute, so an outage cannot slow every report. #>
    param([Parameter(Mandatory)]$Run, [int]$PreviousSeq)
    try {
        $to = Get-TdPushEndpoint
        if (-not $to -or $script:PushPausedUntil -gt [DateTime]::UtcNow) { return }
        if ((Get-TdNewsSeq $Run) -le $PreviousSeq) { return }      # nothing but health lines
        $body = [Text.Encoding]::UTF8.GetBytes((ConvertTo-TdLivePush -Run $Run -PreviousSeq $PreviousSeq | ConvertTo-Json -Depth 8 -Compress))
        $h = @{ Authorization = 'Bearer ' + (Get-TdToken 'https://signalr.azure.com' -TimeoutSec 2) }
        [void](Invoke-RestMethod -Method Post -Uri "$to/api/hubs/touchdown/:send?api-version=2022-11-01" -Headers $h -Body $body -ContentType 'application/json' -TimeoutSec 2 -OperationTimeoutSeconds 2)
    } catch {
        $script:PushPausedUntil = [DateTime]::UtcNow.AddSeconds(60)
        Write-Warning "Instant update not sent, trying again in a minute. The report itself is saved. $($_.Exception.Message)" -WarningAction Continue
    }
}

function Get-TdLiveTicket {
    <# Lets one signed-in browser listen. The ticket must be used within 5 minutes and cannot send anything. #>
    $to = Get-TdPushEndpoint
    if (-not $to) { return $null }
    $r = Invoke-RestMethod -Method Post -Uri "$to/api/hubs/touchdown/:generateToken?api-version=2022-11-01&minutesToExpire=5" -Headers @{ Authorization = 'Bearer ' + (Get-TdToken 'https://signalr.azure.com' -TimeoutSec 4) } -Body '' -ContentType 'application/json' -TimeoutSec 4      # without a content type the real service says 415
    [ordered]@{ url = "$to/client/?hub=touchdown"; accessToken = $r.token }
}

function Get-TdPageHeader {
    <# Security rules for the live view page. It may talk to its own site and, only when instant updates are on, to that one SignalR address. #>
    $to = Get-TdPushEndpoint
    $connect = if ($to) { "'self' $to $($to -replace '^http', 'ws')" } else { "'self'" }
    @{ 'Content-Security-Policy' = "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src $connect; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"; 'X-Content-Type-Options' = 'nosniff'; 'Referrer-Policy' = 'same-origin' }      # not no-referrer: the page's request for a ticket would then carry no origin, and Azure's sign-in answers 403
}

# ---------------------------------------------------------------- the entry points
function Get-TdMessageRun {
    <# The run as it goes in a queued message. The log does not fit, and the relay's own marks are nobody's business there. #>
    param([Parameter(Mandatory)]$Run)
    $out = $Run | Select-Object * -ExcludeProperty *LogJson*, ChecksJson, SecurityJson, StatsJson, NowJson, BeganUtc, EndedUtc, NewsSeq, HistorySeq, MessageSeq, StartSeq, DoneSeq, Finish, ReadySeq, Tries, Provisioned, ProvisionedSeq, ContinuedSeq, PreJson, PreFailedSeq, Quiet, QuietOnPurpose, QuietAlert, QuietAlertUtc, ReadyTo, ToldRecord, ClaimedUtc, ChangeTimes, TagUtc, ImagedAt, LookedUtc, ETag
    if ((Get-TdProp $Run 'Provisioned') -eq 'done late') { $out | Add-Member Late $true }          # the alert then says something else to do next
    $pre = Read-TdPre $Run; if ($pre.reseal) { $out | Add-Member ResealedUtc $pre.reseal }
    $out
}

function Invoke-TdIngest {
    param([string]$CertificateHeader, [string]$Body, [Parameter(Mandatory)]$TrustedCa, [string]$ForwardedFor)
    $answer = { param($code, $text, $seq = 0) if ($code -eq 200) { Add-TdHealth -Report } elseif ($code -in 400, 409) { Add-TdHealth -Refused $text }; [pscustomobject]@{ StatusCode = $code; Body = @{ message = $text; lastSeq = $seq } } }
    $crowded = { & $answer 503 'Too many reports today. Try again later.' }

    $now = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    $who = Resolve-TdCaller $CertificateHeader $TrustedCa
    if (-not $who) { return & $answer 403 'Not allowed.' }
    try { $report = ConvertFrom-TdReport $Body }
    catch [NotSupportedException] { return & $answer 409 $_.Exception.Message }          # a computer deletes what gets a 400, and tries again after anything else
    catch { return & $answer 400 $_.Exception.Message }

    $beat = -not $report.Events.Count
    if ($beat -and -not (Test-TdBeatRoom $who.DeviceId)) { return & $crowded }
    $before = Get-TdRun $who.DeviceId $report.RunId -Small:$beat
    if (Test-TdRunBusy $before) {
        # Another request is still passing on events of this run. Wait for it, or they would go out twice. A heartbeat has nothing to lose.
        if ($report.Events.Count) { return & $answer 503 'Try again later.' ([int]$before.LastSeq) }
        return & $answer 200 'OK' ([int]$before.LastSeq)
    }
    $u = Update-TdRun -Previous $before -Report $report -Device $who.Device -DeviceId $who.DeviceId -NowUtc $now -GiveUpHours $(if (@($report.Events | Where-Object { $_.ItemId -ceq 'quiet-on-purpose' }).Count) { Get-TdGiveUpHours } else { 48 })
    $answers = @($u.New | Where-Object Type -in 'accepted', 'declined')
    # Usually the same as the new events. More when an earlier try saved the status but could not queue everything.
    $due  = @($report.Events | Where-Object { $_.Seq -gt $u.Run.HistorySeq })
    $loud = @($report.Events | Where-Object { $_.Seq -gt $u.Run.MessageSeq -and (Get-TdMessageType $u.Run $_) })
    # The same events again, with nothing left to do. Now and then that is normal.
    if (-not $beat -and -not ($u.New.Count -or $due.Count -or $loud.Count) -and -not (Test-TdBeatRoom $who.DeviceId)) { return & $crowded }
    $primary = $null

    # Every answer becomes a record that nobody can delete, so they are counted first. They are counted by record number, so the same answer sent again is not counted twice.
    if ($answers.Count) {
        $ids = @($answers | ForEach-Object { Get-TdRecordId -DeviceId $who.DeviceId -RunId $report.RunId -Seq $_.Seq -TimeUtc $_.TimeUtc })
        $room = Update-TdUsage -DeviceId $who.DeviceId -NowUtc $now -Change {
            param($c) $all = @(@($c.Records -split ',') + $ids | Where-Object { $_ } | Select-Object -Unique)
            if ($all.Count -gt $script:MaxRecordsPerDay) { return $false }
            $c.Records = $all -join ','; $true
        }
        if (-not $room) {
            Write-Error -ErrorAction Continue "HELD BACK policy answers from $($u.Run.DeviceName) ($($who.DeviceId)): more than $script:MaxRecordsPerDay in 24 hours. The computer keeps them and tries again."
            # A 400, because a computer then sends its events one by one, sets only the answer aside and tries that again every hour, under a new number. A 503 would stop everything behind it.
            # Not a report that something is wrong with, so it is not counted as refused.
            return [pscustomobject]@{ StatusCode = 400; Body = @{ message = 'Too many policy answers today. Try again later.'; lastSeq = 0 } }
        }
    }

    # Policy records first, then the status, then the queues, and last a mark of how far the queues got.
    # The status is only saved when nobody else saved it since we read it. If somebody did, nothing has been
    # queued yet, and the device sends the events again. A record cannot repeat.
    # If we stop between the status and the mark, the device sends the events again too, and they are queued then.
    if ($answers.Count) {
        $primary = Get-TdPrimaryUser -DeviceId $who.DeviceId -Device $who.Device
        foreach ($e in $answers) { Save-TdPolicyRecord (New-TdPolicyRecord -Event $e -Report $report -Run $u.Run -Device $who.Device -Certificate $who.Certificate -Primary $primary -NowUtc $now) }
    }

    # Anyone using a computer can make it start new runs, so there are limits for each computer. Past the first, a new run is saved but
    # starts without a message. Past the second, which only a flood reaches, only policy answers are kept.
    # Past the limit for events nothing is dropped: the computer keeps them until there is room again.
    $quiet = $full = $false; $counted = $null
    if (-not $before -or $u.New.Count) {
        $counted = Update-TdUsage -DeviceId $who.DeviceId -NowUtc $now -Change {
            param($c) $r = @{ Runs = 0; Quiet = (-not $before -and $c.RunCount -ge $script:MaxRunsPerDay); Full = (-not $before -and $c.RunCount -ge $script:MaxSavedRunsPerDay) }
            $r.Events = if ($r.Full) { $answers.Count } else { $u.New.Count }
            if ($c.EventCount + $r.Events -gt $script:MaxEventsPerDay) { return $false }
            if (-not $before -and -not $r.Full) { $r.Runs = 1 }
            $c.EventCount += $r.Events; $c.RunCount += $r.Runs; $r
        }
        if (-not $counted) { Write-Error -ErrorAction Continue "HELD BACK events from $($u.Run.DeviceName) ($($who.DeviceId)): more than $script:MaxEventsPerDay in 24 hours. The computer keeps them and tries again."; return & $answer 503 'Too many events today. Try again later.' }
        $quiet = $counted.Quiet; $full = $counted.Full; if ($quiet) { $u.Run.Quiet = $true }      # remembered, because "started" can come in a later report
    }
    if ($full) { Write-Error -ErrorAction Continue "DROPPED setup $($report.RunId) from $($u.Run.DeviceName) ($($who.DeviceId)): it already started $script:MaxSavedRunsPerDay setups in 24 hours. Only policy answers are kept." }
    elseif ($quiet) { Write-Warning "$($who.DeviceId) started more than $script:MaxRunsPerDay runs in 24 hours. Run $($report.RunId) is saved, but starts without a message." }

    # Without the list we do not know who wants a message. It is queued without a name, and Send-TdNotification finds out later.
    $hooks = @(); $unread = $false
    if ($loud.Count) { try { $hooks = @(Get-TdWebhook) } catch { $unread = $true; Write-Warning "The list of alert places could not be read. The alerts wait in the queue. $($_.Exception.Message)" } }

    $work = $due.Count -or $loud.Count; $tag = ''
    if (-not $full) {
        Add-TdRunSite -Run $u.Run -Previous $before -Device $who.Device -ForwardedFor $ForwardedFor -NowUtc $now -SentUtc $report.SentUtc
        if ($work) { $u.Run.ClaimedUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') }
        try {
            $tag = [string](Get-TdProp $before 'ETag')
            if ($before -and -not $u.New.Count) { $change = Get-TdRunChange $before $u.Run; if ($change.Count) { $tag = Edit-TdRun $who.DeviceId $report.RunId $change -ETag $tag } }      # nothing new: only what changed, not the whole log again
            else { $tag = Save-TdRun $u.Run -ETag $tag -New:(-not $before) }
        }
        catch {
            $failed = $_; Write-Warning "$($failed.Exception.Message) Run $($report.RunId) is sent again."
            # These come again and are counted then.
            if ($counted) { try { [void](Update-TdUsage -DeviceId $who.DeviceId -NowUtc $now -Change { param($c) $c.RunCount = [Math]::Max(0, $c.RunCount - $counted.Runs); $c.EventCount = [Math]::Max(0, $c.EventCount - $counted.Events) }) } catch { Write-Warning "The daily count could not be put back: $($_.Exception.Message)" } }
            if ($failed.Exception -isnot [Data.DBConcurrencyException]) { throw $failed }
            return & $answer 503 'Try again later.'
        }
    }

    $problem = $null; $plan = @(); $planned = $false
    try {
        $rows = @(if ($full) { $due | Where-Object Type -in 'accepted', 'declined' } else { $due })
        if ($rows.Count) { Add-TdHistoryMessage -Row @(ConvertTo-TdHistoryRow -Run $u.Run -Events $rows -NowUtc $now) }
        if ($due.Count) { $u.Run.HistorySeq = $due[-1].Seq }
        $small = Get-TdMessageRun $u.Run
        # Who gets what, then the count, then the messages.
        $plan = @(foreach ($e in $loud) { foreach ($type in @(Get-TdMessageType $u.Run $e)) {
            $rough = $type -eq 'completed' -and $u.Run.Finish -eq 'problems'          # decided by Update-TdFinish
            # It was put right before the first alert could be queued: then one alert is enough.
            if ($type -eq 'completed' -and $e.Seq -eq $u.Run.DoneSeq -and $u.Run.ReadySeq -ne $e.Seq -and @($loud | Where-Object { $_.Seq -eq $u.Run.ReadySeq }).Count) { continue }
            # Put right after "Finished with problems": a place that gets only problems heard that one, so it hears this one too.
            $solved = $type -eq 'completed' -and -not $rough -and $e.Seq -ne $u.Run.DoneSeq -and -not @($loud | Where-Object { $_.Seq -eq $u.Run.DoneSeq }).Count
            $to = @(if ($unread) { [pscustomobject]@{ name = '' } } else { $hooks | Where-Object { Test-TdPlaceWants $_ $type ($rough -or $solved) } }); if (-not $to.Count) { continue }
            $answered = $type -in 'accepted', 'declined'
            if (($quiet -and -not $answered) -or ($u.Run.Quiet -and $type -eq 'started')) { continue }
            [pscustomobject]@{ Event = $e; Type = $type; To = $to; Trouble = $rough; Solved = $solved; Count = $(if ($answered) { 'DecisionCount' } else { 'MessageCount' }); Send = $false; Sent = $false }
        } })
        if ($plan.Count) {
            [void](Update-TdUsage -DeviceId $who.DeviceId -NowUtc $now -Change {
                param($c) foreach ($p in $plan) { $n = $p.Count; $p.Send = $c.$n -lt $(if ($p.Type -eq 'accepted') { $script:MaxRecordsPerDay } elseif ($n -eq 'DecisionCount') { $script:MaxDecisionMessagesPerDay } else { $script:MaxMessagesPerDay }); if ($p.Send) { $c.$n++ } }
            }); $planned = $true
        }
        foreach ($p in $plan) {
            $e = $p.Event; $to = $p.To; $answered = $p.Count -eq 'DecisionCount'
            if (-not $p.Send) {
                Write-Warning "Too many messages from $($who.DeviceId) in 24 hours. Not sent: $($p.Type)."
                if ($p.Type -eq 'completed' -and $e.Seq -eq $u.Run.ReadySeq) { $u.Run.ReadySeq = 0 }          # "Ready to work" did not go out, so it still can
                continue
            }
            $id = if ($answered) { Get-TdRecordId -DeviceId $who.DeviceId -RunId $report.RunId -Seq $e.Seq -TimeUtc $e.TimeUtc } else { '' }
            # How it finished is told as it is now, like the title, and not as it was at that event.
            $info = if ($p.Type -eq 'completed') { New-TdMessageInfo -Run $u.Run -Type completed } else { New-TdMessageInfo -Run $u.Run -Type $p.Type -Seq $e.Seq -Policy $e.Policy -RecordId $id }
            $item = @{ Type = $p.Type; Detail = $(if ($p.Type -eq 'completed' -and $e.Type -ne 'done') { '' } else { $e.Detail }); TimeUtc = $e.TimeUtc; Run = $small; Info = $info }
            if ($p.Type -eq 'completed') { $item.Trouble = $p.Trouble; $item.Solved = $p.Solved }          # the title, and for a list of places that is read later. See Split-TdNotification
            # The reason goes by this line and not by the run: a new try can have worked already when both come in one report.
            if ($p.Type -eq 'failed' -and $e.Type -eq 'info') { $why = Get-TdPreWhy $e.Detail; $item.Run = $small | Select-Object *; $item.Run | Add-Member PreFailed $(if ($why) { $why } else { 'Windows gave no reason.' }) }
            if ($answered) {
                # The computer says who answered. When Intune has somebody else for it, the alert says so.
                if (-not $primary) { $primary = Get-TdPrimaryUser -DeviceId $who.DeviceId -Device $who.Device }
                if ((Compare-TdUser $report.User $primary).result -eq 'different') { $item.PersonDiffers = $true }
                # "Ready to work" can still come and have this answer in it, or the alert at the finish just had it. Not when that one went out before the answer, and not when the alert has something to say that the other one does not. See Add-TdAlert.
                elseif ($e.Type -eq 'accepted' -and -not $full -and (-not $u.Run.DoneSeq -or $u.Run.DoneSeq -gt $e.Seq -or $u.Run.ReadySeq -eq $e.Seq -or $u.Run.ToldRecord -ceq $id)) { $item.AnswerSeq = $e.Seq }
            }
            $has = @(Add-TdAlertSet -Hook $to -Message $item -Key "$($who.DeviceId)|$($report.RunId)|$($e.Seq)|$($p.Type)" -Keep:([bool]@($plan | Where-Object { $_ -ne $p -and $_.Event.Seq -eq $e.Seq -and $_.Send -and -not $_.Sent }).Count))
            # Who surely gets the answer to the policy with it, and which answer. The second of the two alerts adds to this, unless it has a newer answer. See Test-TdAnswerTold.
            if ($p.Type -eq 'completed' -and -not $unread -and $u.Run.Decision -eq 'accepted') { if ($u.Run.ToldRecord -cne $u.Run.RecordId) { $u.Run.ToldRecord = $u.Run.RecordId; $u.Run.ReadyTo = '' }; $u.Run.ReadyTo = ConvertTo-Json @(@(if ($u.Run.ReadyTo) { $u.Run.ReadyTo | ConvertFrom-Json }) + $has | Select-Object -Unique) -Compress }
            $p.Sent = $true; if (-not @($plan | Where-Object { $_.Event.Seq -eq $e.Seq -and $_.Send -and -not $_.Sent }).Count) { $u.Run.MessageSeq = $e.Seq }          # one event can have two alerts
        }
        if ($report.Events.Count) { $u.Run.MessageSeq = [Math]::Max($u.Run.MessageSeq, $report.Events[-1].Seq) }
    } catch { $problem = $_ }

    $unsent = @($plan | Where-Object { $planned -and $_.Send -and -not $_.Sent })          # these come again and are counted then
    if ($unsent.Count) { try { [void](Update-TdUsage -DeviceId $who.DeviceId -NowUtc $now -Change { param($c) foreach ($p in $unsent) { $n = $p.Count; $c.$n = [Math]::Max(0, $c.$n - 1) } }) } catch { Write-Warning "The daily count could not be put back: $($_.Exception.Message)" } }
    if ($work -and -not $full) {
        # The events are on their way, so a problem here must not make the device send them again.
        $u.Run.ClaimedUtc = ''
        try { [void](Edit-TdRun $who.DeviceId $report.RunId ([ordered]@{ HistorySeq = $u.Run.HistorySeq; MessageSeq = $u.Run.MessageSeq; ReadyTo = $u.Run.ReadyTo; ToldRecord = $u.Run.ToldRecord; ReadySeq = $u.Run.ReadySeq; ClaimedUtc = '' }) -ETag $tag) } catch { Write-Warning "Queued, but could not mark it: $($_.Exception.Message)" }
    }
    # The relay's own line about the group tag, in the report where it was first found. The live log makes the same line from the row. It may not hold back a report, so a problem is only a warning.
    if (-not $full -and -not (Get-TdProp $before 'TagUtc') -and ($line = Get-TdTagLine $u.Run)) {
        try { Add-TdHistoryMessage -Row @(ConvertTo-TdHistoryRow -Run $u.Run -Events ([pscustomobject]@{ Seq = $line.seq; Type = $line.type; TimeUtc = $line.timeUtc; ItemId = ''; Status = ''; Detail = $line.detail }) -NowUtc $now) }
        catch { Write-Warning "The line about the group tag could not be put in the history: $($_.Exception.Message)" }
    }
    # Last, because everything that matters is saved and queued by now. Also when a queue failed: the status is saved, and the page shows that.
    if (-not $full -and $u.New.Count) { Send-TdLivePush -Run $u.Run -PreviousSeq (Get-TdNewsSeq $before) }
    if ($problem) { throw $problem }
    & $answer 200 'OK' $u.Run.LastSeq
}

function Invoke-TdConfig {
    <# Hands a device the checklist. Same check as a report. #>
    param([string]$CertificateHeader, [string]$IfNoneMatch, [Parameter(Mandatory)]$TrustedCa)
    $answer = { param($code, $body, $etag = '') [pscustomobject]@{ StatusCode = $code; Body = $body; ETag = $etag } }
    if (-not (Resolve-TdCaller $CertificateHeader $TrustedCa)) { return & $answer 403 '{"message":"Not allowed."}' }
    $c = Get-TdChecklist
    if (-not $c) { return & $answer 404 '{"message":"No checklist has been uploaded."}' }
    if (Test-TdETagMatch $IfNoneMatch $c.ETag) { return & $answer 304 '' $c.ETag }
    & $answer 200 $c.Text $c.ETag
}

function Get-TdLiveRow {
    <# Everything the live view shows: runs heard from in the last N days, without their logs. The relay's own clock decides, because a new computer's clock can be far off.
       Where: only some of them. At: a [ref] that gets the time of the table's first answer, by its own clock. #>
    param([ValidateRange(1, 30)][int]$Days = 7, [string]$Where, $At, [string]$Select = $script:LiveColumns)
    Read-TdRunRow "LastSeenUtc ge '$([DateTime]::UtcNow.AddDays(-$Days).ToString('yyyy-MM-ddTHH:mm:ssZ'))'$(if ($Where) { " and $Where" })" $Select $At
}

$script:LiveColumns = '$select=PartitionKey,RowKey,DeviceName,Serial,User,OsBuild,AppVersion,State,StartedUtc,FinishedUtc,BeganUtc,EndedUtc,LastSeenUtc,LastSeq,NewsSeq,DoneSeq,Finish,ChecksJson,AcceptedUtc,DeclinedUtc,DeclineCount,Decision,RecordId,AboutJson,SetupUtc,FirstSeenUtc,Account,NowJson,GroupTag,ImagedAt,Provisioned,ProvisionedUtc,ContinuedSeq,QuietOnPurpose,AwayMinutes,PreJson,Timestamp'

function Read-TdRunRow {
    <# All rows that fit the filter, page after page. At: see Get-TdLiveRow. #>
    param([Parameter(Mandatory)][string]$Filter, [Parameter(Mandatory)][string]$Select, $At)
    $base  = "https://$(Get-TdSetting TOUCHDOWN_STORAGE).table.core.windows.net/Runs()?`$filter=" + [uri]::EscapeDataString($Filter) + '&' + $Select
    $next = ''
    do {
        $h = @{}
        $r = Invoke-RestMethod -Uri ($base + $next) -Headers (Get-TdStorageHeader) -ResponseHeadersVariable h -TimeoutSec 20
        if ($At) { if ($h['Date']) { $At.Value = [DateTimeOffset]::Parse([string]@($h['Date'])[0], [cultureinfo]::InvariantCulture) }; $At = $null }
        $r.value
        $next = ''
        if ($h['x-ms-continuation-NextPartitionKey']) {
            $next = '&NextPartitionKey=' + [uri]::EscapeDataString($h['x-ms-continuation-NextPartitionKey'][0])
            if ($h['x-ms-continuation-NextRowKey']) { $next += '&NextRowKey=' + [uri]::EscapeDataString($h['x-ms-continuation-NextRowKey'][0]) }
        }
    } while ($next)
}

$script:WaitTold = [Collections.Concurrent.ConcurrentDictionary[string, bool]]::new()
function Get-TdWaitingRow {
    <# The pre-provisioned computers that wait for their person and were last heard from more than 7 days ago. They send nothing while they are off in their box, and that can take weeks.
       Shared for a minute by Live and Digital signage. When the table does not answer, the last ones are used. #>
    try {
        (Get-TdShared 'Waiting' $script:SharedSeconds {
            $ago = { param($Days) [DateTime]::UtcNow.AddDays(-$Days).ToString('yyyy-MM-ddTHH:mm:ssZ') }; $now = [DateTimeOffset]::UtcNow
            # A few minutes less than 7 days, so none is missing for a moment when it leaves the normal list.
            $rows = @(Read-TdRunRow "State eq 'setup' and LastSeenUtc ge '$(& $ago $script:UnfinishedRunDays)' and LastSeenUtc lt '$(& $ago 6.99)'" $script:LiveColumns | Where-Object {
                $r = $_
                try { (Get-TdRunStatus (Get-TdRunFact -Run $r -Check @([string](Get-TdProp $r 'ChecksJson') | ConvertFrom-Json -DateKind String) -Now $now)) -eq 'ready' }
                catch { if ($script:WaitTold.TryAdd([string]$r.RowKey, $true)) { Write-Warning "Setup $($r.RowKey) is not shown with the computers that wait for their person: it could not be read ($($_.Exception.GetType().Name))." -WarningAction Continue }; $false } })          # one damaged row may not hide the others. Said once, not every minute
            # Set up again after that: then it does not wait any more. That setup can be older than 7 days too.
            if ($rows.Count) {
                $own = @($rows.RowKey); $all = @(Read-TdRunRow "LastSeenUtc ge '$(& $ago (2 + [Math]::Max(30, (Get-TdRunDays))))'" '$select=PartitionKey,RowKey,Serial,User,StartedUtc,FirstSeenUtc,SetupUtc' | Where-Object { $_.RowKey -notin $own })
                $gone = Find-TdReplaced ($rows + $all); $rows = @($rows | Where-Object { -not $gone.Contains([string]$_.RowKey) })
            }
            @{ Rows = $rows }
        }).Rows
    } catch { Write-Warning "The computers that wait for their person could not be read: $($_.Exception.Message)" -WarningAction Continue; $last = (Get-TdStore 'Waiting').Data; if ($last) { $last.Rows } }
}

function Add-TdWaitingRow {
    <# The rows, and the waiting computers that are not in them. #>
    param([object[]]$Row)
    $have = @{}; foreach ($r in $Row) { if ($r) { $have[[string]$r.RowKey] = 1; $r } }
    $more = @(Get-TdWaitingRow | Where-Object { $_ -and -not $have[[string]$_.RowKey] }); if (-not $more.Count) { return }
    $gone = Find-TdReplaced (@($Row) + $more); $more | Where-Object { -not $gone.Contains([string]$_.RowKey) }
}

function Get-TdStore {
    <# Where something prepared is kept. Azure runs requests side by side, each with its own copy of this module, so it hangs on the process and not on the module. #>
    param([Parameter(Mandatory)][string]$Name)
    $process = [AppDomain]::CurrentDomain; [Threading.Monitor]::Enter($process)
    try {
        $s = $process.GetData("Touchdown.$Name")
        if (-not $s) { $s = [hashtable]::Synchronized(@{ Gate = [Threading.SemaphoreSlim]::new(1, 1); Data = $null }); $process.SetData("Touchdown.$Name", $s) }
        $s
    } finally { [Threading.Monitor]::Exit($process) }
}

function Get-TdLiveStore {
    <# Each role has its own. #>
    param([Parameter(Mandatory)][ValidateSet('admin', 'viewer')][string]$Role)
    Get-TdStore "Live.$Role"
}

function Get-TdShared {
    <# What Make gives, shared for so many seconds once it is ready. Only one request at a time makes it. An error is not kept. #>
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][double]$Seconds, [Parameter(Mandatory)][scriptblock]$Make)
    $from = [DateTime]::UtcNow.AddSeconds(-$Seconds); $store = Get-TdStore $Name
    $data = $store.Data; if ($data -and $data.ReadyUtc -ge $from) { return $data }
    $mine = $store.Gate.Wait(10000)          # after 10 seconds it reads for itself
    try {
        $data = $store.Data; if ($data -and $data.ReadyUtc -ge $from) { return $data }
        $start = [DateTime]::UtcNow; $data = & $Make
        $data.FromUtc = $start; $data.ReadyUtc = [DateTime]::UtcNow; $store.Data = $data; $data
    } finally { if ($mine) { [void]$store.Gate.Release() } }
}

function Get-TdSharedList {
    <# The same for the list of the live page, which is heavy to make. Only one request at a time makes it, and the others never do that themselves:
       they get the last list at once, or wait a moment when there is none that is new enough. Made slowly is shared longer. An error is not kept, and only the one who made it hears it.
       Not for anything that decides who may see what: a removed person or TV must be gone at once. #>
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][double]$Seconds, [Parameter(Mandatory)][scriptblock]$Make)
    $store = Get-TdStore $Name; $max = [Math]::Max($Seconds, $script:LiveMaxSeconds)
    $fresh = { param($d) $d -and $Seconds -gt 0 -and ([DateTime]::UtcNow - $d.ReadyUtc).TotalSeconds -le [Math]::Min($max, [Math]::Max($Seconds, $(if ($d['Hurry']) { 1 } else { $script:LiveTimes }) * ($d.ReadyUtc - $d.FromUtc).TotalSeconds)) }
    $data = $store.Data; if (& $fresh $data) { return $data }
    $mine = $store.Gate.Wait(0)
    if (-not $mine) {
        $data = $store.Data; if ($Seconds -gt 0 -and $data -and ([DateTime]::UtcNow - $data.FromUtc).TotalSeconds -le $script:MaxOldSeconds) { return $data }
        $mine = $store.Gate.Wait([int](1000 * $script:WaitSeconds))
        if (-not $mine) {
            $data = $store.Data; if (& $fresh $data) { return $data }
            $since = $store.MakingUtc; if (-not $since -or ([DateTime]::UtcNow - $since).TotalSeconds -le $script:StuckSeconds) { throw [TimeoutException]::new('The list is still being made. Try again in a moment.') }
        }
    }
    try {
        $data = $store.Data; if (& $fresh $data) { return $data }
        $start = $store.MakingUtc = [DateTime]::UtcNow; $data = & $Make
        if (-not $mine -and $data['Epoch']) { $data.Epoch = [guid]::NewGuid().ToString('N') }          # made without its turn: the one that hangs can still come with another list and the same mark. So every page gets everything once
        $data.FromUtc = $start; $data.ReadyUtc = [DateTime]::UtcNow; $store.Data = $data; $data
    } finally { if ($mine) { [void]$store.Gate.Release() } }
}

function Get-TdLiveData {
    <# Every run as text, ready to send. All pages with the same role share it. FromUtc is when the reading began. The page gets its age, because an instant update can be newer.
       The last 7 days are kept up to date, see Touchdown.List.ps1. Older: the runs last heard from 7 to 30 days ago instead, read anew each time. #>
    param([Parameter(Mandatory)][ValidateSet('admin', 'viewer')][string]$Role, [switch]$Older)
    $name = if ($Older) { "Older.$Role" } else { "Live.$Role" }
    Get-TdSharedList $name $(if ($Older) { $script:SharedSeconds } else { $script:LiveSeconds }) {
        if (-not $Older) { New-TdList -Last (Get-TdStore $name).Data -Role $Role; return }
        foreach ($r in 'admin', 'viewer') { $d = (Get-TdLiveStore $r).Data; if ($d -and $d.Todo -and ([DateTime]::UtcNow - $d.ReadyUtc).TotalSeconds -le 60) { throw [TimeoutException]::new('The newer setups come first. Try again in a moment.') } }
        # Read together with the new ones, because the setup that replaced one is usually newer.
        $rows = @(Get-TdLiveRow -Days 30); $gone = Find-TdReplaced $rows; $policy = Test-TdHasPolicy; $week = [DateTime]::UtcNow.AddDays(-7).ToString('yyyy-MM-ddTHH:mm:ssZ'); $wait = @(Get-TdWaitingRow | ForEach-Object { [string]$_.RowKey })
        $last = (Get-TdStore $name).Data; $known = if ($last) { $last.Known } else { @{} }; $now = [DateTimeOffset]::UtcNow; $keep = @{}
        foreach ($row in $rows) {
            if ((ConvertTo-TdUtc $row.LastSeenUtc) -ge $week -or [string]$row.RowKey -in $wait) { continue }          # those are in the normal list
            # Most are the same as last time. Their text is used again.
            $id = [string]$row.RowKey; $by = [string]$gone[$id]; $mark = "$(Get-TdRowMark $row)|$policy"; $one = $known[$id]
            $keep[$id] = if ($one -and $one.Mark -ceq $mark -and $one.By -ceq $by -and $now -lt $one.Until) { $one } else { New-TdListItem $row $mark $by $Role $policy $now }
        }
        $more = [ordered]@{ version = Get-TdSetting TOUCHDOWN_VERSION ''; trouble = Get-TdTrouble }; if (-not $policy) { $more.noPolicy = $true }
        $bad = 0; foreach ($x in $keep.Values) { if (-not $x.Json) { $bad++ } }; if ($bad) { $more.skipped = $bad }
        @{ Known = $keep; HasPolicy = $policy; More = (ConvertTo-Json $more -Depth 5 -Compress) }
    }
}

function Get-TdLivePart {
    <# What /live answers, in pieces, because the whole can be big. Logs are big too, so only the open one is in it. That one is read for each request and never shared.
       Since: the mark (rev) from the last answer this page got. Then only what changed after it is in the answer, with the numbers of what is gone, and "delta" says so. #>
    param([Parameter(Mandatory)][ValidateSet('admin', 'viewer')][string]$Role, [string]$LogRunId, [switch]$All, [switch]$Older, [string]$Since)
    $data = Get-TdLiveData $Role -Older:$Older; $known = $data.Known; $open = if ($LogRunId) { $known[$LogRunId] }
    # An open run from before the last 7 days is added on its own. Only one that is in the older list, so a made-up number asks the table for nothing. Not while the newer days are still coming in.
    if ($LogRunId -and -not $Older -and -not $open -and -not $data.Todo) {
        try { $open = (Get-TdLiveData $Role -Older).Known[$LogRunId] }
        catch { Write-Warning "The older setups could not be read: $($_.Exception.Message)" }          # the live page itself goes on
    }
    $ids = if (-not $Older) { Get-TdListChange $data $Since }; $gone = @()
    $runs = [Collections.Generic.List[string]]::new()
    if ($null -ne $ids) {
        $gone = @(foreach ($i in $ids) { if (-not $known.ContainsKey($i) -or -not $known[$i].Json) { $i } }); foreach ($i in $ids) { $x = $known[$i]; if ($x -and $x.Json -and $i -cne $LogRunId) { $runs.Add($x.Json) } }
    } else { foreach ($x in $known.Values | Sort-Object StartedUtc -Descending) { if ($x.Json -and (-not $open -or $x.Id -cne $open.Id)) { $runs.Add($x.Json) } } }
    if ($open) {
        $row = @(Get-TdRun $open.Device $open.Id)
        # One setup that cannot be read must not take the whole list away from who opened it. Then it is there without its log, or not at all when the list does not have it either.
        try {
            $one = ConvertTo-TdLiveRun $row $open.Id -All:$All -Replaced @{ $open.Id = $open.By } -HasPolicy $data.HasPolicy | Select-Object -First 1
            if ($one) { if ($Role -cne 'admin') { $one = Hide-TdPrivate $one }; $runs.Add((ConvertTo-Json $one -Depth 30 -Compress)) }
        } catch { Write-Warning "Setup $($open.Id) could not be opened: it could not be read ($($_.Exception.GetType().Name))." -WarningAction Continue; if ($open.Json) { $runs.Add($open.Json) } }
    }
    $push = if (Get-TdPushEndpoint) { '"push":true,' }          # tells the page it can ask for instant updates
    $mark = if ($data['Epoch']) { "`"rev`":`"$($data.Epoch).$($data.Rev)`"," }; if ($null -ne $ids) { $mark += "`"delta`":true,`"gone`":$(ConvertTo-Json $gone -Compress)," }
    $now = [DateTime]::UtcNow; $out = [Collections.Generic.List[string]]::new()
    $out.Add("{`"serverUtc`":`"$($now.ToString('yyyy-MM-ddTHH:mm:ssZ'))`",`"ageMs`":$([Math]::Max(0, [int]($now - $data.FromUtc).TotalMilliseconds)),$push$mark$($data.More.Substring(1, $data.More.Length - 2)),`"runs`":[")
    $comma = ''; foreach ($r in $runs) { if ($comma) { $out.Add($comma) }; $out.Add($r); $comma = ',' }; $out.Add(']}'); , $out
}

function Get-TdLiveText {
    <# The same as one text. #>
    param([Parameter(Mandatory)][ValidateSet('admin', 'viewer')][string]$Role, [string]$LogRunId, [switch]$All, [switch]$Older, [string]$Since)
    -join (Get-TdLivePart @PSBoundParameters)
}

function ConvertTo-TdLiveRun {
    <# LogRunId: the one run whose log lines are included. Sending every log each time would be slow.
       status, stage and the corrected times come from the same functions as the Metrics numbers. state is what the computer last said, for pages from before status.
       Replaced: the answer of Find-TdReplaced, when these are not all the runs there are. #>
    param([object[]]$Row, [string]$LogRunId, [switch]$All, $Replaced, [bool]$HasPolicy = $true, [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow)
    if ($null -eq $Replaced) { $Replaced = Find-TdReplaced @($Row | Where-Object { $_ }) }
    @($Row | Where-Object { $_ } | Sort-Object StartedUtc -Descending | ForEach-Object {
        $out = [ordered]@{
            runId = $_.RowKey; deviceId = [string](Get-TdProp $_ 'PartitionKey'); device = $_.DeviceName; serial = $_.Serial; user = $_.User; state = $_.State
            startedUtc = (ConvertTo-TdUtc $_.StartedUtc); finishedUtc = $_.FinishedUtc; lastSeenUtc = (ConvertTo-TdUtc $_.LastSeenUtc)
            lastSeq = [int](Get-TdProp $_ 'LastSeq'); newsSeq = (Get-TdNewsSeq $_); osBuild = $_.OsBuild; checks = @($_.ChecksJson | ConvertFrom-Json -DateKind String)
        }
        $r = $_; $what = [string](Get-TdProp $r 'Decision'); if (-not $what -and (Get-TdProp $r 'AcceptedUtc')) { $what = 'accepted' }      # runs from before declining
        $out.decision = if ($what) { [ordered]@{ type = $what; timeUtc = [string](ConvertTo-TdUtc (Get-TdProp $r $(if ($what -eq 'accepted') { 'AcceptedUtc' } else { 'DeclinedUtc' }))); recordId = [string](Get-TdProp $r 'RecordId'); timesDeclined = [int](Get-TdProp $r 'DeclineCount') } }
        $seq = Get-TdProp $r 'DoneSeq'; $out.closed = $_.State -eq 'completed' -and ($null -eq $seq -or [int]$seq -gt 0)      # the person closed the window at the end. Runs from before this mark count as closed
        # A computer that was set up again has a new run. The page finds the older ones with these.
        $out.firstSeenUtc = [string](ConvertTo-TdUtc (Get-TdProp $r 'FirstSeenUtc')); $out.fromSetup = [bool](Get-TdProp $r 'SetupUtc')
        $part = Get-TdProp $r 'Account'; if ($null -ne $part) { $out.account = [string]$part }      # running, done, or empty: nothing heard of it. Left out for a row from before this was kept
        $about = Get-TdProp $r 'AboutJson'; $out.about = if ($about) { $about | ConvertFrom-Json -DateKind String }
        $site = Get-TdSite $r; if ($site) { $out.site = $site }; $place = [string](Get-TdProp $r 'ImagedAt'); if ($place) { $out.imagedAt = $place }
        $f = Get-TdRunFact -Run $r -Check $out.checks -Now $Now; $s = Get-TdRunStage -Run $r -Fact $f -HasPolicy $HasPolicy; $t = Get-TdRunTime -Run $r -Fact $f -Began (Get-TdProp $r 'BeganUtc') -Ended (Get-TdProp $r 'EndedUtc')
        $out.replacedBy = [string]$Replaced[[string]$r.RowKey]; $out.status = Get-TdRunStatus -Fact $f -Replaced ([bool]$out.replacedBy); if ($out.status -eq 'finished' -and (Get-TdProp $r 'Finish') -eq 'problems') { $out.problems = $true }          # the page then says "Finished with problems"
        $out.needsAttention = Test-TdNeedsAttention $f $out.status; $out.preProvisioned = $out.status -eq 'ready'; if ($f.Hush) { $out.onPurpose = $true }          # it said that it stops reporting, because nobody signs in
        $out.stage = $s.Name; $out.stagePercent = $s.Percent; $out.startedAt = $t.Began; $out.endedAt = $t.Ended
        $off = Get-TdOffMinutes $r; if ($off) { $out.awayMinutes = $off }; if ($out.preProvisioned) { $out.preparedAt = [string](ConvertTo-TdUtc (Get-TdProp $r 'ProvisionedUtc')) }      # the page leaves the time in the box out of the duration
        # What the page says about pre-provisioning: whether Windows said that it is done or Touchdown worked it out, when Reseal was pressed, and why it failed.
        $pre = Read-TdPre $r; if ($f.PreFailed) { $out.preFailed = if ($pre.why) { $pre.why } else { 'Windows gave no reason.' } }
        if ($out.preProvisioned) { $out.preBy = if ($pre.by) { 'windows' } elseif ($out.preparedAt) { 'touchdown' } else { '' }; if ($pre.reseal) { $out.resealedAt = $pre.reseal } }
        $busy = [string](Get-TdProp $r 'NowJson'); if ($busy) { $out.now = $busy | ConvertFrom-Json -DateKind String }      # left out for a row from before this was kept
        if ($LogRunId -and $_.RowKey -eq $LogRunId) {
            $out.stageTimes = Get-TdStageTime -Run $r -Fact $f -Time $t          # only for the open computer. An instant update has none, to stay small
            $seen = $false
            $lines = @(Read-TdLogColumn $r 'SetupLogJson') + @(Read-TdLogColumn $r 'LogJson')
            $out.logTotal = $lines.Count
            $out.log = @(foreach ($e in @($lines | Sort-Object { [int]$_.seq })) {
                if ($e.type -eq 'started') { $seen = $true }
                if (-not $e.PSObject.Properties['phase']) { $e | Add-Member phase $(if ($seen) { 'desktop' } else { 'setup' }) }      # runs from before the split
                $e
            })
            if (-not $All) {
                $n = 0; $old = $out.log.Count - 300
                $out.log = @($out.log | Where-Object { $n++; $n -gt $old -or $_.detail -notmatch '^Health: |is downloading: \d+%' } | Select-Object -Last $script:MaxLiveLines)
            }
            # Not in logTotal: that is about the lines the computer sent.
            $tagLine = Get-TdTagLine $r; if ($tagLine) { $out.log = @($tagLine) + $out.log }
        }
        $out
    })
}

# One set of tokens for the whole process. Otherwise each of the copies of this module that run side by side asks for its own.
$tokenStore = Get-TdStore 'Tokens'; [Threading.Monitor]::Enter($tokenStore)
try { if (-not $tokenStore.Data) { $tokenStore.Data = [hashtable]::Synchronized(@{}) }; $script:Tokens = $tokenStore.Data } finally { [Threading.Monitor]::Exit($tokenStore) }

Export-ModuleMember -Function *-Td*
