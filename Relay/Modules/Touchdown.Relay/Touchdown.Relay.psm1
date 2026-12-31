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
  Touchdown.Metrics.ps1 the numbers for the Metrics page,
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

$script:MaxBodyChars  = 60000
$script:MaxEvents     = 25
$script:LogColumns    = '', '2', '3', '4', '5', '6'      # one table cell holds about 32,000 characters, so a long log is spread over six. Two logs of six stay under the 1 MB a row may be
$script:MaxLiveLines  = 600                   # sent to the page on every refresh. Older health and progress lines go first. The download has everything
$script:MaxHealthLines = 20                   # a log that is too long keeps this many of its health lines. There is a new one every 30 seconds
$script:MaxLogLines   = 1000                  # kept per run and per part (device setup, desktop) for the live view. The full history is in Log Analytics
$script:UnfinishedRunDays = 365
$script:LiveSeconds    = 2.5                  # how long the prepared data for the live page is shared once it is ready
$script:EventTypes    = 'setup', 'started', 'check', 'paused', 'resumed', 'overdue', 'completed', 'failed', 'info', 'policy', 'ticked', 'unticked', 'accepted', 'declined', 'done'
$script:CheckStatuses = 'waiting', 'ok', 'late'
$script:MaxQueueBytes = 45000                 # a queue message holds 64 KB, and the encoding adds a third
$script:ClaimSeconds  = 120                   # how long one request may take to pass on its events before another one takes over
# What one computer may do in 24 hours. Policy answers have their own count. Over the last two limits it hears "try again later", keeps everything and sends it the next day.
$script:MaxRunsPerDay = 10                    # new runs that send messages. Later ones are saved and shown, but start quietly
$script:MaxSavedRunsPerDay = 200              # new runs that are saved at all. Nobody gets here by accident
$script:MaxMessagesPerDay = 30
$script:MaxDecisionMessagesPerDay = 10
$script:MaxRecordsPerDay = 40                 # policy records. Nobody can delete one, so a flood must stop before they are made
$script:MaxEventsPerDay = 5000                # the largest real setup so far had 642, and the computer itself stops at 2000 for each run
$script:TrustedCa     = $null

. (Join-Path $PSScriptRoot 'Touchdown.Records.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.PlaceRules.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.Messages.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.Builder.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.Places.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.Report.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.Metrics.ps1')
. (Join-Path $PSScriptRoot 'Touchdown.Sites.ps1')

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
    # Strips control characters and caps the length of anything a device sent us.
    param($Value, [int]$Max = 120)
    if ($null -eq $Value) { return '' }
    # Whole emoji stay. Hidden characters, such as the ones that turn text around, and broken halves go.
    $s = ([string]$Value -replace '[\p{Cc}\p{Cf}\p{Co}\p{Cn}]|[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]', ' ').Trim()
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
    if (-not $who.Ok) { Write-Warning "Refused: $($who.Reason)"; return $null }
    $device = Get-TdDevice $who.DeviceId
    if (-not $device) { Write-Warning "Refused: $($who.DeviceId) is not in this tenant's Intune."; return $null }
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
    [pscustomobject][ordered]@{
        name = Limit-TdText $Policy['name'] 120; mode = $(if ($Policy['mode'] -in 'text', 'link') { ([string]$Policy['mode']).ToLowerInvariant() } else { '' }); wording = Limit-TdText $Policy['wording'] 500
        sha256 = $(if ("$($Policy['sha256'])" -match '\A[0-9a-fA-F]{64}\z') { ([string]$Policy['sha256']).ToLowerInvariant() } else { '' })
        openedUtc = [string](ConvertTo-TdUtc $Policy['openedUtc']); decidedUtc = [string](ConvertTo-TdUtc $Policy['decidedUtc'])
        reason = Limit-TdText $Policy['reason'] 500; timesDeclined = [Math]::Clamp($n, 0, 9999)
        address = $(if ("$($Policy['address'])" -match '\Ahttps://\S{1,492}\z') { [string]$Policy['address'] } else { '' })          # the page the person opened, in link mode. https only, 500 characters at most, the same as the computer
    }
}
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
        [ordered]@{ id = (Limit-TdText $i['id'] 40); name = (Limit-TdText $i['name'] 60); required = [bool]$i['required']; setup = $i['setup'] -ne $false; group = $(if ($i['group'] -in 'app', 'person', 'security') { ([string]$i['group']).ToLowerInvariant() } else { '' }) }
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
            About  = $(if ($e['type'] -in 'setup', 'started') { ConvertFrom-TdAbout $e['about'] })
            Policy = $(if ($e['type'] -in 'accepted', 'declined') { ConvertFrom-TdPolicy $e['policy'] })
        }
    })

    [pscustomobject]@{
        RunId = $run.ToString(); StartedUtc = $started; SentUtc = [string](ConvertTo-TdUtc $j['sentUtc'])
        User = (Limit-TdText $j['user'] 120); DeviceName = (Limit-TdText $j['deviceName'] 64); Serial = (Limit-TdText $j['serial'] 64)
        OsBuild = (Limit-TdText $j['osBuild'] 40); AppVersion = (Limit-TdText $j['appVersion'] 20)
        Items = $items; Events = @($events | Sort-Object Seq)
    }
}

function ConvertTo-TdLogColumn {
    <# Log lines in, table cells out. When it does not all fit, older health lines go first, then the oldest lines. #>
    param([Parameter(Mandatory)][string]$Name, [object[]]$Line)
    $part = [Collections.Generic.List[object]]::new(); $now = [Collections.Generic.List[string]]::new(); $size = 2
    $all = @($Line | Where-Object { $_ }); $json = @($all | ForEach-Object { ConvertTo-Json $_ -Compress -Depth 3 }); $total = 0; foreach ($j in $json) { $total += $j.Length + 1 }
    # 29,000 and not 30,000, because a line is never cut in two and leaves some room at the end of a cell.
    if ($json.Count -gt $script:MaxLogLines -or $total -gt 29000 * $script:LogColumns.Count) {
        $health = @(for ($i = 0; $i -lt $all.Count; $i++) { if ($all[$i].type -eq 'info' -and $all[$i].detail -like 'Health: *') { $i } })
        $drop = [Collections.Generic.HashSet[int]]::new([int[]]@($health | Select-Object -SkipLast $script:MaxHealthLines))
        $json = @(for ($i = 0; $i -lt $all.Count; $i++) { if (-not $drop.Contains($i)) { $json[$i] } }) | Select-Object -Last $script:MaxLogLines
    }
    $json = @($json)
    for ($i = $json.Count - 1; $i -ge 0; $i--) {
        if ($size + $json[$i].Length + 1 -gt 30000) { $part.Insert(0, $now); $now = [Collections.Generic.List[string]]::new(); $size = 2; if ($part.Count -eq $script:LogColumns.Count) { break } }
        $now.Insert(0, $json[$i]); $size += $json[$i].Length + 1
    }
    if ($part.Count -lt $script:LogColumns.Count) { $part.Insert(0, $now) }
    $out = [ordered]@{}; for ($n = 0; $n -lt $script:LogColumns.Count; $n++) { $out[$Name + $script:LogColumns[$n]] = $(if ($n -lt $part.Count) { '[' + ($part[$n] -join ',') + ']' } else { '' }) }
    $out
}

function Read-TdLogColumn {
    param($Row, [Parameter(Mandatory)][string]$Name)
    foreach ($c in $script:LogColumns) { $p = $Row.PSObject.Properties["$Name$c"]; if ($p -and $p.Value) { $p.Value | ConvertFrom-Json -DateKind String } }
}
function Update-TdRun {
    <# Pure: previous status + report = new status, plus which events are new. #>
    param($Previous, [Parameter(Mandatory)]$Report, [Parameter(Mandatory)]$Device, [Parameter(Mandatory)][string]$DeviceId, [Parameter(Mandatory)][string]$NowUtc)
    $lastSeq = 0; $state = 'active'; $finished = ''; $accepted = ''; $checks = [ordered]@{}; $log = @(); $setupLog = @(); $desk = $false
    $setupUtc = [string](Get-TdProp $Previous 'SetupUtc'); $signedIn = [string](Get-TdProp $Previous 'SignedInUtc'); $declined = [string](Get-TdProp $Previous 'DeclinedUtc'); $decision = [string](Get-TdProp $Previous 'Decision')
    $record = [string](Get-TdProp $Previous 'RecordId'); $declines = [int](Get-TdProp $Previous 'DeclineCount'); $policyName = [string](Get-TdProp $Previous 'PolicyName'); $about = [ordered]@{}
    $security = Read-TdSecurity $Previous      # kept apart from the log, because old log lines go when there are too many
    # For the Metrics page, and the account part of Windows' setup screen. A row from before these has no Account, and then stays without one until the computer says something about it.
    $stats = Read-TdStats $Previous; $shift = Get-TdClockShift ([string](Get-TdProp $Report 'SentUtc')) $NowUtc; $account = if ($Previous) { Get-TdProp $Previous 'Account' } else { '' }
    if (-not $Previous) { $stats.times['start'] = ConvertTo-TdRelayTime $Report.StartedUtc $shift $NowUtc }
    $was = Get-TdProp $Previous 'AboutJson'; if ($was) { foreach ($p in ($was | ConvertFrom-Json -DateKind String).PSObject.Properties) { $about[$p.Name] = $p.Value } }
    if ($Previous) {
        $lastSeq = [int]$Previous.LastSeq; $state = $Previous.State; $finished = $Previous.FinishedUtc; $accepted = [string](Get-TdProp $Previous 'AcceptedUtc')
        $log = @(Read-TdLogColumn $Previous 'LogJson'); $setupLog = @(Read-TdLogColumn $Previous 'SetupLogJson')      # empty for runs from before the live log
        $desk = $state -ne 'setup'
        foreach ($c in @($Previous.ChecksJson | ConvertFrom-Json -DateKind String)) {
            $checks[$c.id] = [ordered]@{ id = $c.id; name = $c.name; required = [bool]$c.required; setup = -not ($c.PSObject.Properties['setup'] -and $c.setup -eq $false); group = [string](Get-TdProp $c 'group'); status = $c.status; timeUtc = $c.timeUtc }
        }
    }
    if ($Report.Items.Count) {
        # A report has the whole checklist, so an item that was taken off it goes here too.
        $old = $checks; $checks = [ordered]@{}
        foreach ($i in $Report.Items) {
            $o = $old[$i.id]
            $checks[$i.id] = [ordered]@{ id = $i.id; name = $i.name; required = $i.required; setup = $i.setup; group = $i.group; status = $(if ($o) { $o.status } else { 'waiting' }); timeUtc = $(if ($o) { $o.timeUtc } else { '' }) }
        }
    }
    # How far the queues got. A row from before these marks was only saved after everything was queued.
    $historySeq = [int]((Get-TdProp $Previous 'HistorySeq') ?? $lastSeq); $messageSeq = [int]((Get-TdProp $Previous 'MessageSeq') ?? $lastSeq)
    $newsSeq = Get-TdNewsSeq $Previous
    $startSeq = [int](Get-TdProp $Previous 'StartSeq'); $doneSeq = [int](Get-TdProp $Previous 'DoneSeq')      # which events the start and finish messages belong to. See Get-TdMessageType
    $new = @($Report.Events | Where-Object { $_.Seq -gt $lastSeq })
    foreach ($e in $new) {
        $lastSeq = $e.Seq; if (-not (Test-TdHealthLine $e)) { $newsSeq = $e.Seq }
        if ($e.Type -eq 'setup') { $desk = $false } elseif ($e.Type -ne 'check' -and $e.Type -ne 'info') { $desk = $true }      # everything until the person's window starts is device setup
        $line = [ordered]@{ seq = $e.Seq; timeUtc = $e.TimeUtc; type = $e.Type; itemId = $e.ItemId; status = $e.Status; detail = (Limit-TdText $e.Detail 300); phase = $(if ($desk) { 'desktop' } else { 'setup' }) }
        if ($desk) { $log += $line } else { $setupLog += $line }
        if ($e.About) { foreach ($k in $e.About.Keys) { $about[$k] = $e.About[$k] } }
        if ($e.Type -eq 'info') { $s = Get-TdSecurityFact (Remove-TdLogSource $e.Detail); if ($s) { $security[$s.Name] = $s.Value } }
        Update-TdStats -Stats $stats -Event $e -At (ConvertTo-TdRelayTime $e.TimeUtc $shift $NowUtc) -Desk $desk
        if ($e.Type -in 'accepted', 'declined') { $decision = $e.Type; $policyName = Limit-TdText (Get-TdProp $e.Policy 'name') 120; $record = Get-TdRecordId -DeviceId $DeviceId -RunId $Report.RunId -Seq $e.Seq -TimeUtc $e.TimeUtc }
        if ($e.Type -in 'setup', 'started' -and -not $startSeq -and -not $signedIn) { $startSeq = $e.Seq }
        if ($e.Type -eq 'done' -and $state -eq 'completed' -and -not $doneSeq) { $doneSeq = $e.Seq }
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
            'failed'    { $state = 'failed'; $finished = $e.TimeUtc }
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
        State = $state; StartedUtc = $Report.StartedUtc; FinishedUtc = $finished; AcceptedUtc = $accepted; LastSeenUtc = $NowUtc
        SetupUtc = $setupUtc; SignedInUtc = $signedIn; DeclinedUtc = $declined; DeclineCount = $declines; Decision = $decision; RecordId = $record; PolicyName = $policyName; AboutJson = (ConvertTo-Json $about -Compress); SecurityJson = (ConvertTo-Json $security -Compress)
        Account = $account; StatsJson = (ConvertTo-TdStats $stats)
        LastSeq = $lastSeq; NewsSeq = $newsSeq; HistorySeq = $historySeq; MessageSeq = $messageSeq; StartSeq = $startSeq; DoneSeq = $doneSeq; Quiet = [bool](Get-TdProp $Previous 'Quiet'); ClaimedUtc = ''; ChecksJson = (ConvertTo-Json @($checks.Values) -Compress -Depth 4)
    }
    # For the daily summary, by the relay's own clock: when it first heard of this run, and when the state or the policy answer last changed. Empty for runs from before this.
    $old = { param($n) [string](Get-TdProp $Previous $n) }; $calm = { param($s) if ($s -eq 'paused') { 'active' } else { $s } }      # closing the window is no news
    $run['FirstSeenUtc'] = if ($Previous) { [string](ConvertTo-TdUtc (& $old 'FirstSeenUtc')) } else { $NowUtc }
    $run['ChangedUtc'] = if (-not $Previous -or (& $calm $state) -ne (& $calm (& $old 'State')) -or $decision -ne (& $old 'Decision') -or $declines -ne [int](Get-TdProp $Previous 'DeclineCount')) { $NowUtc } else { [string](ConvertTo-TdUtc (& $old 'ChangedUtc')) }
    $times = & $old 'ChangeTimes'; if (-not $times) { $times = & $old 'ChangedUtc' }          # one for each day, because a run can change again before the summary of the day before is made
    $run['ChangeTimes'] = Join-TdChangeTime $times $(if ($run['ChangedUtc'] -eq $NowUtc) { $NowUtc })
    foreach ($c in (ConvertTo-TdLogColumn 'LogJson' $log), (ConvertTo-TdLogColumn 'SetupLogJson' $setupLog)) { foreach ($k in $c.Keys) { $run[$k] = $c[$k] } }
    [pscustomobject]@{ New = $new; Run = [pscustomobject]$run }
}
# ---------------------------------------------------------------- storage
function Get-TdRunUri {
    param([string]$DeviceId, [string]$RunId)
    "https://$(Get-TdSetting TOUCHDOWN_STORAGE).table.core.windows.net/Runs(PartitionKey='$DeviceId',RowKey='$RunId')"
}

function Get-TdRun {
    <# One row, or $null. Its ETag comes along, so that Save-TdRun can tell whether it changed since. #>
    param([Parameter(Mandatory)][string]$DeviceId, [Parameter(Mandatory)][string]$RunId)
    $status = 0; $back = @{}
    $r = Invoke-RestMethod -Uri (Get-TdRunUri $DeviceId $RunId) -Headers (Get-TdStorageHeader) -SkipHttpErrorCheck -StatusCodeVariable status -ResponseHeadersVariable back -TimeoutSec 15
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

# ---------------------------------------------------------------- work that could not be done
# After 8 tries Azure moves a queue message aside, into a queue nobody reads. A timer counts those and the live page shows the count.
function Get-TdQueueCount {
    param([Parameter(Mandatory)][string]$Queue)
    $r = Invoke-WebRequest -Uri "https://$(Get-TdSetting TOUCHDOWN_STORAGE).queue.core.windows.net/$Queue`?comp=metadata" -Headers (Get-TdStorageHeader) -SkipHttpErrorCheck -TimeoutSec 15
    if ($r.StatusCode -eq 404) { return 0 }                  # Azure makes it the first time something fails
    if ($r.StatusCode -ne 200) { throw "Counting $Queue failed with HTTP $($r.StatusCode)." }
    [int]@($r.Headers['x-ms-approximate-messages-count'])[0]
}

function Update-TdTrouble {
    $h = Get-TdQueueCount 'touchdown-history-poison'; $n = Get-TdQueueCount 'touchdown-notify-poison'
    if ($h) { Write-Error -ErrorAction Continue "$h set(s) of history lines could not be saved to the log. They wait in touchdown-history-poison for up to 7 days." }
    if ($n) { Write-Error -ErrorAction Continue "$n message(s) could not be sent. They wait in touchdown-notify-poison for up to 7 days." }
    [void](Save-TdRun ([pscustomobject]@{ PartitionKey = 'relay'; RowKey = 'trouble'; HistoryCount = $h; NotifyCount = $n; CheckedUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') }))
}

function Get-TdTrouble {
    <# For the live page. Not knowing must not take the page down. #>
    try { $t = Get-TdRun 'relay' 'trouble' } catch { Write-Warning $_.Exception.Message; return $null }
    if ($t) { [ordered]@{ history = [int]$t.HistoryCount; notify = [int]$t.NotifyCount; checkedUtc = (ConvertTo-TdUtc $t.CheckedUtc) } }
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
    param($Run, [Parameter(Mandatory)][string]$SinceUtc)
    $id = [guid]::Empty; $seen = ConvertTo-TdUtc (Get-TdProp $Run 'LastSeenUtc')
    if (-not [guid]::TryParse([string](Get-TdProp $Run 'RowKey'), [ref]$id) -or -not $seen -or $seen -ge $SinceUtc) { return $false }
    # Not finished: perhaps set up in advance and still in its box, or the policy is still open or declined. Taking it away would lose what was done, so it stays a year.
    $state = [string](Get-TdProp $Run 'State')
    if ($state -and $state -ne 'failed' -and -not (Test-TdRunDone $Run) -and $seen -ge [DateTime]::UtcNow.AddDays(-$script:UnfinishedRunDays).ToString('yyyy-MM-ddTHH:mm:ssZ')) { return $false }
    if (Get-TdProp $Run 'ClaimedUtc') { return $false }
    foreach ($n in 'HistorySeq', 'MessageSeq') { $v = Get-TdProp $Run $n; if ($null -ne $v -and [int]$v -lt [int](Get-TdProp $Run 'LastSeq')) { return $false } }      # not there: a row from before these marks, with nothing left to send
    $true
}

function Remove-TdOldRun {
    <# Removes a small batch and says how many. The next turn of the timer does the rest. #>
    param([int]$Max = 100)
    $since = [DateTime]::UtcNow.AddDays(-(Get-TdRunDays)).ToString('yyyy-MM-ddTHH:mm:ssZ'); $gone = 0; $next = ''
    $base = "https://$(Get-TdSetting TOUCHDOWN_STORAGE).table.core.windows.net/Runs()?`$filter=" + [uri]::EscapeDataString("LastSeenUtc lt '$since'") + '&$select=PartitionKey,RowKey,State,Decision,AcceptedUtc,DoneSeq,LastSeenUtc,LastSeq,HistorySeq,MessageSeq,ClaimedUtc'
    do {
        $h = @{}; $page = Invoke-RestMethod -Uri ($base + $next) -Headers (Get-TdStorageHeader) -ResponseHeadersVariable h -TimeoutSec 20
        foreach ($r in $page.value) {
            if ($gone -ge $Max) { return $gone }
            if (-not (Test-TdRunOld $r $since)) { continue }
            # Read it once more, and only remove it as it was then: the computer may be back.
            $now = Get-TdRun $r.PartitionKey $r.RowKey
            if (-not $now -or -not $now.ETag -or -not (Test-TdRunOld $now $since)) { continue }
            $status = 0
            [void](Invoke-RestMethod -Method Delete -Uri (Get-TdRunUri $r.PartitionKey $r.RowKey) -Headers ((Get-TdStorageHeader) + @{ 'If-Match' = $now.ETag }) -SkipHttpErrorCheck -StatusCodeVariable status -TimeoutSec 15)
            if ($status -in 404, 412) { continue }
            if ($status -ne 204) { throw "Removing an old run failed with HTTP $status." }
            $gone++
        }
        $next = ''
        if ($h['x-ms-continuation-NextPartitionKey']) {
            $next = '&NextPartitionKey=' + [uri]::EscapeDataString($h['x-ms-continuation-NextPartitionKey'][0])
            if ($h['x-ms-continuation-NextRowKey']) { $next += '&NextRowKey=' + [uri]::EscapeDataString($h['x-ms-continuation-NextRowKey'][0]) }
        }
    } while ($next)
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
    else { throw "Reading the webhook list failed with HTTP $status." }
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
    <# One change: the run without its log, plus only the new log lines. previousSeq is the news number before this one, so the page can notice a gap.
       Every open page gets the same message, also those of viewers. So no record number and nothing about a reason goes in it. An admin's page gets those from /live. #>
    param([Parameter(Mandatory)]$Run, [int]$PreviousSeq)
    $all = @(Read-TdLogColumn $Run 'SetupLogJson') + @(Read-TdLogColumn $Run 'LogJson')      # device setup and desktop
    $live = @(ConvertTo-TdLiveRun @($Run))[0]; $live.logTotal = $all.Count
    $new = @($all | Where-Object { $_.seq -gt $PreviousSeq -and -not (Test-TdHealthLine $_) } | Sort-Object { [int]$_.seq }); $live = Hide-TdPrivate $live; [void](Hide-TdPrivate @{ log = $new })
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
function Invoke-TdIngest {
    param([string]$CertificateHeader, [string]$Body, [Parameter(Mandatory)]$TrustedCa, [string]$ForwardedFor)
    $answer = { param($code, $text, $seq = 0) [pscustomobject]@{ StatusCode = $code; Body = @{ message = $text; lastSeq = $seq } } }

    $now = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    $who = Resolve-TdCaller $CertificateHeader $TrustedCa
    if (-not $who) { return & $answer 403 'Not allowed.' }
    try { $report = ConvertFrom-TdReport $Body } catch { return & $answer 400 $_.Exception.Message }

    $before = Get-TdRun $who.DeviceId $report.RunId
    if (Test-TdRunBusy $before) {
        # Another request is still passing on events of this run. Wait for it, or they would go out twice. A heartbeat has nothing to lose.
        if ($report.Events.Count) { return & $answer 503 'Try again later.' ([int]$before.LastSeq) }
        return & $answer 200 'OK' ([int]$before.LastSeq)
    }
    $u = Update-TdRun -Previous $before -Report $report -Device $who.Device -DeviceId $who.DeviceId -NowUtc $now
    $answers = @($u.New | Where-Object Type -in 'accepted', 'declined')
    # Usually the same as the new events. More when an earlier try saved the status but could not queue everything.
    $due  = @($report.Events | Where-Object { $_.Seq -gt $u.Run.HistorySeq })
    $loud = @($report.Events | Where-Object { $_.Seq -gt $u.Run.MessageSeq -and (Get-TdMessageType $u.Run $_) })

    # Every answer becomes a record that nobody can delete, so they are counted first. They are counted by record number, so the same answer sent again is not counted twice.
    if ($answers.Count) {
        $ids = @($answers | ForEach-Object { Get-TdRecordId -DeviceId $who.DeviceId -RunId $report.RunId -Seq $_.Seq -TimeUtc $_.TimeUtc })
        $room = Update-TdUsage -DeviceId $who.DeviceId -NowUtc $now -Change {
            param($c) $all = @(@($c.Records -split ',') + $ids | Where-Object { $_ } | Select-Object -Unique)
            if ($all.Count -gt $script:MaxRecordsPerDay) { return $false }
            $c.Records = $all -join ','; $true
        }
        if (-not $room) { Write-Error -ErrorAction Continue "HELD BACK policy answers from $($u.Run.DeviceName) ($($who.DeviceId)): more than $script:MaxRecordsPerDay in 24 hours. The computer keeps them and tries again."; return & $answer 503 'Too many policy answers today. Try again later.' }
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
    if ($full) { Write-Error -ErrorAction Continue "DROPPED run $($report.RunId) from $($u.Run.DeviceName) ($($who.DeviceId)): it already started $script:MaxSavedRunsPerDay runs in 24 hours. Only policy answers are kept." }
    elseif ($quiet) { Write-Warning "$($who.DeviceId) started more than $script:MaxRunsPerDay runs in 24 hours. Run $($report.RunId) is saved, but starts without a message." }

    # Without the list we do not know who wants a message. It is queued without a name, and Send-TdNotification finds out later.
    $hooks = @(); $unread = $false
    if ($loud.Count) { try { $hooks = @(Get-TdWebhook) } catch { $unread = $true; Write-Warning "The webhook list could not be read. The messages wait in the queue. $($_.Exception.Message)" } }

    $work = $due.Count -or $loud.Count; $tag = ''
    if (-not $full) {
        Add-TdRunSite -Run $u.Run -Previous $before -Device $who.Device -ForwardedFor $ForwardedFor -NowUtc $now
        if ($work) { $u.Run.ClaimedUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') }
        try { $tag = Save-TdRun $u.Run -ETag ([string](Get-TdProp $before 'ETag')) -New:(-not $before) }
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
        $small = $u.Run | Select-Object * -ExcludeProperty *LogJson*, ChecksJson, SecurityJson, StatsJson, NewsSeq, HistorySeq, MessageSeq, StartSeq, DoneSeq, Quiet, ClaimedUtc, ChangeTimes, GroupTag, ImagedAt, LookedUtc      # the log does not fit in a queue message
        # Who gets what, then the count, then the messages.
        $plan = @(foreach ($e in $loud) {
            $type = Get-TdMessageType $u.Run $e
            $to = @(if ($unread) { [pscustomobject]@{ name = '' } } else { $hooks | Where-Object { Test-TdHookWants $_ $type } }); if (-not $to.Count) { continue }
            $answered = $e.Type -in 'accepted', 'declined'
            if (($quiet -and -not $answered) -or ($u.Run.Quiet -and $type -eq 'started')) { continue }
            [pscustomobject]@{ Event = $e; Type = $type; To = $to; Count = $(if ($answered) { 'DecisionCount' } else { 'MessageCount' }); Send = $false; Sent = $false }
        })
        if ($plan.Count) {
            [void](Update-TdUsage -DeviceId $who.DeviceId -NowUtc $now -Change {
                param($c) foreach ($p in $plan) { $n = $p.Count; $p.Send = $c.$n -lt $(if ($n -eq 'DecisionCount') { $script:MaxDecisionMessagesPerDay } else { $script:MaxMessagesPerDay }); if ($p.Send) { $c.$n++ } }
            }); $planned = $true
        }
        foreach ($p in $plan) {
            $e = $p.Event; $to = $p.To; $answered = $p.Count -eq 'DecisionCount'
            if (-not $p.Send) { Write-Warning "Too many messages from $($who.DeviceId) in 24 hours. Not sent: $($p.Type)."; continue }
            $id = if ($answered) { Get-TdRecordId -DeviceId $who.DeviceId -RunId $report.RunId -Seq $e.Seq -TimeUtc $e.TimeUtc } else { '' }
            $info = New-TdMessageInfo -Run $u.Run -Type $p.Type -Seq $e.Seq -Policy $e.Policy -RecordId $id
            foreach ($place in $to) { Add-TdQueueMessage -Queue touchdown-notify -Message (New-TdPlaceMessage $place @{ Type = $p.Type; Detail = $e.Detail; TimeUtc = $e.TimeUtc; Run = $small; Info = $info }) }
            $u.Run.MessageSeq = $e.Seq; $p.Sent = $true
        }
        if ($report.Events.Count) { $u.Run.MessageSeq = [Math]::Max($u.Run.MessageSeq, $report.Events[-1].Seq) }
    } catch { $problem = $_ }

    $unsent = @($plan | Where-Object { $planned -and $_.Send -and -not $_.Sent })          # these come again and are counted then
    if ($unsent.Count) { try { [void](Update-TdUsage -DeviceId $who.DeviceId -NowUtc $now -Change { param($c) foreach ($p in $unsent) { $n = $p.Count; $c.$n = [Math]::Max(0, $c.$n - 1) } }) } catch { Write-Warning "The daily count could not be put back: $($_.Exception.Message)" } }
    if ($work -and -not $full) {
        # The events are on their way, so a problem here must not make the device send them again.
        $u.Run.ClaimedUtc = ''
        try { [void](Save-TdRun $u.Run -ETag $tag) } catch { Write-Warning "Queued, but could not mark it: $($_.Exception.Message)" }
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
       NotIn: leaves out the ones heard from in the last so many days. #>
    param([ValidateRange(1, 30)][int]$Days = 7, [int]$NotIn, [string]$Select = '$select=PartitionKey,RowKey,DeviceName,Serial,User,OsBuild,AppVersion,State,StartedUtc,FinishedUtc,LastSeenUtc,LastSeq,NewsSeq,DoneSeq,ChecksJson,AcceptedUtc,DeclinedUtc,DeclineCount,Decision,RecordId,AboutJson,SetupUtc,FirstSeenUtc,Account,GroupTag,ImagedAt')
    $at = { param($Ago) [DateTime]::UtcNow.AddDays(-$Ago).ToString('yyyy-MM-ddTHH:mm:ssZ') }; $filter = "LastSeenUtc ge '$(& $at $Days)'"; if ($NotIn) { $filter += " and LastSeenUtc lt '$(& $at $NotIn)'" }
    $base  = "https://$(Get-TdSetting TOUCHDOWN_STORAGE).table.core.windows.net/Runs()?`$filter=" + [uri]::EscapeDataString($filter) + '&' + $Select
    $next = ''
    do {
        $h = @{}
        $r = Invoke-RestMethod -Uri ($base + $next) -Headers (Get-TdStorageHeader) -ResponseHeadersVariable h -TimeoutSec 20
        $r.value
        $next = ''
        if ($h['x-ms-continuation-NextPartitionKey']) {
            $next = '&NextPartitionKey=' + [uri]::EscapeDataString($h['x-ms-continuation-NextPartitionKey'][0])
            if ($h['x-ms-continuation-NextRowKey']) { $next += '&NextRowKey=' + [uri]::EscapeDataString($h['x-ms-continuation-NextRowKey'][0]) }
        }
    } while ($next)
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

function Get-TdLiveData {
    <# Every run as text, ready to send. All pages with the same role share it. FromUtc is when the reading began. The page gets its age, because an instant update can be newer.
       Older: the runs last heard from 7 to 30 days ago instead. #>
    param([Parameter(Mandatory)][ValidateSet('admin', 'viewer')][string]$Role, [switch]$Older)
    $name = if ($Older) { "Older.$Role" } else { "Live.$Role" }; $range = if ($Older) { @{ Days = 30; NotIn = 7 } } else { @{ Days = 7 } }
    Get-TdShared $name $(if ($Older) { $script:SharedSeconds } else { $script:LiveSeconds }) {
        $runs = @(foreach ($r in ConvertTo-TdLiveRun @(Get-TdLiveRow @range)) { if ($Role -cne 'admin') { $r = Hide-TdPrivate $r }; @{ Id = $r.runId; Device = $r.deviceId; Json = (ConvertTo-Json $r -Depth 30 -Compress) } })
        $more = [ordered]@{ trouble = Get-TdTrouble }; if (-not (Test-TdHasPolicy)) { $more.noPolicy = $true }
        @{ Runs = $runs; More = (ConvertTo-Json $more -Depth 5 -Compress) }
    }
}

function Get-TdLiveText {
    <# What /live answers. Logs are big, so only the open one is in it. That one is read for each request and never shared. #>
    param([Parameter(Mandatory)][ValidateSet('admin', 'viewer')][string]$Role, [string]$LogRunId, [switch]$All, [switch]$Older)
    $data = Get-TdLiveData $Role -Older:$Older; $list = $data.Runs
    # An open run from before the last 7 days is added on its own. Only one that is in the older list, so a made-up number asks the table for nothing.
    if ($LogRunId -and -not $Older -and -not @($list | Where-Object { $_.Id -eq $LogRunId }).Count) {
        try { $list = @($list) + @((Get-TdLiveData $Role -Older).Runs | Where-Object { $_.Id -eq $LogRunId } | Select-Object -First 1) }
        catch { Write-Warning "The older setups could not be read: $($_.Exception.Message)" }          # the live page itself goes on
    }
    $runs = foreach ($r in $list) {
        if (-not $LogRunId -or $r.Id -ne $LogRunId) { $r.Json; continue }
        $one = ConvertTo-TdLiveRun @(Get-TdRun $r.Device $r.Id) $LogRunId -All:$All | Select-Object -First 1
        if ($one) { if ($Role -cne 'admin') { $one = Hide-TdPrivate $one }; ConvertTo-Json $one -Depth 30 -Compress }
    }
    $push = if (Get-TdPushEndpoint) { '"push":true,' }          # tells the page it can ask for instant updates
    $now = [DateTime]::UtcNow
    "{`"serverUtc`":`"$($now.ToString('yyyy-MM-ddTHH:mm:ssZ'))`",`"ageMs`":$([Math]::Max(0, [int]($now - $data.FromUtc).TotalMilliseconds)),$push$($data.More.Substring(1, $data.More.Length - 2)),`"runs`":[$($runs -join ',')]}"
}

function ConvertTo-TdLiveRun {
    <# LogRunId: the one run whose log lines are included. Sending every log each time would be slow. #>
    param([object[]]$Row, [string]$LogRunId, [switch]$All)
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
        if ($LogRunId -and $_.RowKey -eq $LogRunId) {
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
        }
        $out
    })
}

Export-ModuleMember -Function *-Td*
