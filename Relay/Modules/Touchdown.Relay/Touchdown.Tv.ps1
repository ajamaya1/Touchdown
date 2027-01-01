<#
  Touchdown.Tv.ps1
  Digital signage on a TV without a Microsoft sign-in. Loaded by Touchdown.Relay.psm1. Only the web app uses it.

  An admin makes a code of 8 digits, somebody types it at /tv, and that TV gets a cookie of its own.
  These are the only pages of Touchdown that open without a sign-in, so:
    - /tv, /tv-code and /tv-data never look at who Azure says is asking. Anybody can write those headers there.
    - /tv is an empty page, /tv-code says yes or no, and /tv-data gives what the admin chose for that TV: see Get-TdTvPart and Touchdown.Signage.ps1. The user name of a person only when an admin turned that on for that TV. Never an email address, a policy answer, a line of a log or a place.
    - No address that needs a sign-in may begin with /tv. Microsoft does not write down how excludedPaths compares addresses.

  Everything is kept in the web app's own storage account, container touchdown-tv, so no new right is needed.
    tvs.json       the codes that wait and the TVs. Of a code only an HMAC with a key of its own, of a cookie only the SHA-256
    library.json   screens, playlists and groups: see Touchdown.Signage.ps1
    guesses.json   how many codes were tried this hour, in all and for each address, for all servers together, and the day of the last alert about it
#>
$script:TvContainer   = 'touchdown-tv'
$script:TvCookie      = '__Host-td-tv'      # a browser only takes this name with Secure, Path=/ and no domain, so no other site can set it
$script:TvCodeHours   = 1, 24                 # how long a code works. The admin chooses, and the last one is the default
$script:TvMaxCodes    = 5                     # waiting at the same time. More would make a guess easier
$script:TvMax         = 50
$script:TvDays        = 90                    # since a TV last asked for its numbers
$script:TvAccessDays  = 1, 7, 30, 90, 365     # how long a TV keeps access, counted from when it was added or extended. The admin chooses
$script:TvAccessUsual = 30
$script:TvMaxDays     = 365                   # for a TV from before the admin could choose, since it was added
$script:TvShows       = 'names', 'serials', 'counts'          # what a TV shows: computer names, serial numbers, or the counters only. One from before that has no choice, and keeps its totals
$script:TvCacheSeconds = 30                   # so a TV that was removed can go on for this long
$script:TvSeenMinutes = 5                     # how often "last seen" is written down
$script:TvAlive       = 8, 15                 # minutes since then: online, after the first number late, and after the second one offline
$script:TvTriesAddress = 5                    # an hour, for one internet address
$script:TvTriesAll    = 20                    # an hour, for everybody together. Both are in storage, so they also count after a restart and with more servers
$script:TvWrong       = 'That code does not work.'          # wrong, used and run out all say this
$script:TvOff         = 'TVs are switched off for this Touchdown.'

function Test-TdTvOn { (Get-TdSetting TOUCHDOWN_TV 'off') -eq 'on' }          # a deployment from before this has no setting, and then it is off

function Get-TdTvUtc { param([DateTime]$Time = [DateTime]::UtcNow) $Time.ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture) }

function Test-TdTvLate {
    <# Is this time over? One that cannot be read is over. #>
    param($Utc, [double]$Hours = 0)
    $t = [DateTimeOffset]::MinValue
    -not [DateTimeOffset]::TryParse([string]$Utc, [Globalization.CultureInfo]::InvariantCulture, 'AssumeUniversal', [ref]$t) -or $t.AddHours($Hours) -le [DateTimeOffset]::UtcNow
}

function Get-TdTvEnd {
    <# When the access of this TV ends, or '' when that cannot be read. Then it has ended. #>
    param([Parameter(Mandatory)]$Tv)
    if ($Tv.Contains('endsUtc')) { return [string]$Tv['endsUtc'] }
    $t = [DateTimeOffset]::MinValue; if ([DateTimeOffset]::TryParse([string]$Tv['addedUtc'], [Globalization.CultureInfo]::InvariantCulture, 'AssumeUniversal', [ref]$t)) { Get-TdTvUtc $t.UtcDateTime.AddDays($script:TvMaxDays) } else { '' }
}

function Test-TdTvOver { param([Parameter(Mandatory)]$Tv) (Test-TdTvLate $Tv['seenUtc'] ($script:TvDays * 24)) -or (Test-TdTvLate (Get-TdTvEnd $Tv)) }          # off for too long, or its time is over

function Get-TdTvAlive {
    <# online, late or offline. A time that cannot be read is offline. #>
    param([Parameter(Mandatory)]$Tv)
    if (Test-TdTvLate $Tv['seenUtc'] ($script:TvAlive[1] / 60)) { 'offline' } elseif (Test-TdTvLate $Tv['seenUtc'] ($script:TvAlive[0] / 60)) { 'late' } else { 'online' }
}

function Test-TdTvSoon {
    <# Is the end near? The last tenth of its time, and at most 3 days. Then the TV and the list both say so. #>
    param([Parameter(Mandatory)]$Tv)
    $days = if ($Tv['days']) { [int]$Tv['days'] } else { $script:TvMaxDays }; Test-TdTvLate (Get-TdTvEnd $Tv) (-24 * [Math]::Min(3.0, $days / 10))
}

# ---------------------------------------------------------------- storage
function Invoke-TdTvBlob {
    param([Parameter(Mandatory)][ValidateSet('tvs.json', 'library.json', 'guesses.json')][string]$Name, [hashtable]$Header = @{}, [byte[]]$Body)
    $a = @{ Uri = "https://$(Get-TdSetting AzureWebJobsStorage__accountName).blob.core.windows.net/$script:TvContainer/$Name"; Headers = (Get-TdStorageHeader) + $Header; SkipHttpErrorCheck = $true; TimeoutSec = 10 }
    if ($PSBoundParameters.ContainsKey('Body')) { $a.Method = 'Put'; $a.Body = $Body; $a.ContentType = 'application/json; charset=utf-8'; $a.Headers['x-ms-blob-type'] = 'BlockBlob' }
    $r = Invoke-WebRequest @a
    [pscustomobject]@{ Code = [int]$r.StatusCode; Bytes = $r.RawContentStream.ToArray(); ETag = [string]@($r.Headers['ETag'])[0] }
}

function Read-TdTvBlob {
    <# Json and ETag. Both empty when there is no file yet. A damaged file is an error, never an empty list. With Damaged, the answer says so instead. #>
    param([Parameter(Mandatory)][string]$Name, [switch]$Damaged)
    $r = Invoke-TdTvBlob $Name
    if ($r.Code -eq 404) { return @{ Json = @{}; ETag = '' } }
    if ($r.Code -ne 200) { throw "Reading $script:TvContainer failed (HTTP $($r.Code))." }
    $json = $null; try { $json = [Text.Encoding]::UTF8.GetString($r.Bytes) | ConvertFrom-Json -AsHashtable -Depth 10 -DateKind String } catch { }
    if ($json -isnot [Collections.IDictionary]) { if ($Damaged) { return @{ Json = @{}; ETag = $r.ETag; Damaged = $true } }; throw "$Name in $script:TvContainer is damaged." }
    @{ Json = $json; ETag = $r.ETag }
}

function Save-TdTvBlob {
    <# True when it was saved, false when somebody else was first. #>
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)]$Json, [string]$ETag)
    $r = Invoke-TdTvBlob $Name $(if ($ETag) { @{ 'If-Match' = $ETag } } else { @{ 'If-None-Match' = '*' } }) ([Text.Encoding]::UTF8.GetBytes((ConvertTo-Json $Json -Depth 10 -Compress)))
    if ($r.Code -in 409, 412) { return $false }
    if ($r.Code -ne 201) { throw "Saving to $script:TvContainer failed (HTTP $($r.Code))." }
    $true
}

function Read-TdTvState {
    <# The codes that still wait and the TVs that still count. What ran out is left out, and goes from the file with the next change. #>
    $b = Read-TdTvBlob 'tvs.json'
    @{
        ETag  = $b.ETag; Missing = -not $b.ETag          # there is no list at all: nobody made a code yet, or the file is gone
        Codes = @($b.Json['codes'] | Where-Object { $_ -and -not (Test-TdTvLate $_['untilUtc']) })
        Tvs   = @($b.Json['tvs'] | Where-Object { $_ -and -not (Test-TdTvOver $_) })
    }
}

function Edit-TdTvState {
    <# Reads the list, lets Change work on it, and saves it. When somebody else was first, all of that again. Change gives back what the caller wants to know, or $null: then nothing is saved. #>
    param([Parameter(Mandatory)][scriptblock]$Change)
    for ($tvTry = 0; $tvTry -lt 6; $tvTry++) {
        $tvState = Read-TdTvState; $tvGave = & $Change $tvState
        if ($null -eq $tvGave) { return $null }
        if (Save-TdTvBlob 'tvs.json' ([ordered]@{ codes = @($tvState.Codes); tvs = @($tvState.Tvs) }) $tvState.ETag) { (Get-TdStore 'Tvs').Data = $null; return $tvGave }
        Start-Sleep -Milliseconds (Get-Random -Minimum 20 -Maximum 150)
    }
    throw 'The list of TVs could not be saved, because others kept changing it.'
}

# ---------------------------------------------------------------- codes
function Get-TdTvMac { param([Parameter(Mandatory)][byte[]]$Key, [Parameter(Mandatory)][string]$Code) , [Security.Cryptography.HMACSHA256]::HashData($Key, [Text.Encoding]::ASCII.GetBytes($Code)) }

function Find-TdTvCode {
    <# The code that waits and is this one, or $null. Always the same number of steps, so the time it takes says nothing. #>
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][string]$Code)
    $hit = $null; $none = [byte[]]::new(32)
    for ($i = 0; $i -lt $script:TvMaxCodes; $i++) {
        $c = if ($i -lt $State.Codes.Count) { $State.Codes[$i] }; $key = $none; $want = $none
        if ($c) { $key = [Convert]::FromHexString($c['key']); $want = [Convert]::FromHexString($c['mac']) }
        $same = [Security.Cryptography.CryptographicOperations]::FixedTimeEquals((Get-TdTvMac $key $Code), $want)
        if ($same -and $c) { $hit = $c }
    }
    $hit
}

function Get-TdTvAddress {
    <# What one address is, for counting tries. Azure writes the last entry of X-Forwarded-For. Everything before it can be made up by the caller, so it is never used.
       An IPv6 network counts as one. When the last entry is not a public address, all of them share one count. #>
    param([string]$ForwardedFor)
    $ip = Get-TdPublicAddress ($ForwardedFor -split ',')[-1]; if (-not $ip) { return 'unknown' }
    if ($ip.Contains(':')) { [Convert]::ToHexString([Net.IPAddress]::Parse($ip).GetAddressBytes()[0..7]) } else { $ip }
}

function Step-TdTvGuess {
    <# Counts one try, for this address and for everybody together, or takes one back. False when either had its tries for this hour.
       In storage, and counted before the code is looked at, so many tries at once cannot slip through. Throws when it cannot be counted: then no code is looked at.
       The hour only goes forward. A request that began in the hour before and arrives late is refused, so it can never start the count of the new hour again.
       Memory is only used to refuse sooner. Of an address only a short keyed fingerprint is kept, with a new key every hour. #>
    param([Parameter(Mandatory)][string]$Address, [Parameter(Mandatory)][string]$Hour, [int]$By = 1)
    $store = Get-TdStore 'TvTries'
    [Threading.Monitor]::Enter($store)
    try {
        if ($store.Data -and [string]::CompareOrdinal($store.Data.Hour, $Hour) -gt 0) { return $By -lt 0 }
        if (-not $store.Data -or $store.Data.Hour -cne $Hour) { $store.Data = [hashtable]::Synchronized(@{ Hour = $Hour; Full = @{} }) }
        $full = $store.Data.Full; if ($By -gt 0 -and ($full['all'] -or $full[$Address])) { return $false }
    } finally { [Threading.Monitor]::Exit($store) }
    for ($i = 0; $i -lt 8; $i++) {
        $b = Read-TdTvBlob 'guesses.json'; $j = $b.Json; $is = [string]::CompareOrdinal([string]$j['hour'], $Hour); if ($is -gt 0) { return $By -lt 0 }          # storage is in a newer hour already: no try, and nothing to give back
        if ($is -lt 0) { $j = @{ hour = $Hour; told = [string]$j['told']; tries = 0; key = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32)); from = @{} } }
        $who = [Convert]::ToHexString((Get-TdTvMac ([Convert]::FromHexString($j['key'])) $Address)).Substring(0, 24); $all = [int]$j['tries']; $own = [int]$j['from'][$who]
        if ($By -gt 0 -and $all -ge $script:TvTriesAll) { $full['all'] = $true; return $false }
        if ($By -gt 0 -and $own -ge $script:TvTriesAddress) { $full[$Address] = $true; return $false }
        $j['tries'] = [Math]::Max(0, $all + $By); $j['from'][$who] = [Math]::Max(0, $own + $By)
        $tell = $By -gt 0 -and $all + $By -ge $script:TvTriesAll -and [string]$j['told'] -cne $Hour.Substring(0, 8); if ($tell) { $j['told'] = $Hour.Substring(0, 8) }          # in the same save, so one server tells it, once a day
        if (Save-TdTvBlob 'guesses.json' $j $b.ETag) {
            if ($tell) { try { Add-TdQueueMessage -Queue touchdown-test -Message ([ordered]@{ about = 'tvLimit'; whenUtc = (Get-TdTvUtc) }) } catch { Write-Error -ErrorAction Continue "The alert about too many TV codes could not be queued ($($_.Exception.GetType().Name))." } }
            if ($By -lt 0) { $full.Remove('all'); $full.Remove($Address) }
            elseif ($all + $By -ge $script:TvTriesAll) { Write-TdAccessLine 'tv' 'tv-guess' "limit reached, $script:TvTriesAll tries this hour. No code is taken until the next hour. TVs that are on keep working" }
            elseif ($own + $By -ge $script:TvTriesAddress) { Write-TdAccessLine 'tv' 'tv-guess' "limit reached, $script:TvTriesAddress tries from one address this hour" }
            return $true
        }
        Start-Sleep -Milliseconds (Get-Random -Minimum 20 -Maximum 150)
    }
    throw 'The tries could not be counted.'
}

# ---------------------------------------------------------------- the alert about guessing. This part runs in the relay, because only the relay may send
function New-TdTvLimitMessage {
    <# Fixed words. Nothing from the web app or from the caller is in it. #>
    [pscustomobject]@{
        Title = 'Too many wrong TV codes'; Tone = 'attention'; Groups = @()
        Body  = "$script:TvTriesAll codes were tried in an hour on the page for TVs. A wrong code gives no access, and TVs that are on keep working. New codes are refused until the next hour. If nobody was adding a TV, an admin can turn the page off. Sent once a day at most."
    }
}

function Send-TdTvLimit {
    <# Queues the alert for every place that gets "Setup failed". Each place is tried again like any other alert. The web app says at most once a day that it is needed, and one that waited too long is dropped. #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Item)
    if (Test-TdTvLate $Item['whenUtc'] 24) { Write-Warning 'The alert about too many TV codes waited too long, so it was not sent.'; return }
    foreach ($h in @(Get-TdWebhook | Where-Object { Test-TdHookWants $_ 'failed' })) {
        try { Add-TdQueueMessage -Queue touchdown-notify -Message (New-TdPlaceMessage $h @{ Type = 'tvlimit' }) } catch { Write-Error -ErrorAction Continue "The alert about too many TV codes could not be queued for '$($h.name)': $($_.Exception.Message)" }
    }
}

# ---------------------------------------------------------------- the three open addresses
function New-TdTvAnswer {
    param([int]$Code, $Body)
    $a = New-TdAnswer $Code $Body; $a.Headers['Content-Security-Policy'] = "default-src 'none'; frame-ancestors 'none'"; $a.Headers['Referrer-Policy'] = 'same-origin'; $a
}

function Get-TdTvCookie {
    <# Only Invoke-TdTvData reads it. No Expires: its comma breaks some servers in between. #>
    param([string]$Token, [int]$Seconds = $script:TvDays * 86400)
    "$script:TvCookie=$Token; Max-Age=$Seconds; Path=/; Secure; HttpOnly; SameSite=Strict"
}

function Invoke-TdTvPage {
    <# The Digital signage page as it is, without any data. It sees by its address that it is a TV. It is the same for everybody, so it may be kept for five minutes, and then the browser asks if it changed. #>
    param([Parameter(Mandatory)][string]$Path, $Request)
    if (-not (Test-TdTvOn)) { $a = New-TdTvAnswer 404 $script:TvOff; $a.ContentType = 'text/plain; charset=utf-8'; return $a }
    # Not the rules of the other pages: those name the address of instant updates, and a stranger has no business with that.
    $rules = "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
    try {
        $page = Get-TdPagePack $Path $rules
    } catch { Write-Error -ErrorAction Continue "The page for a TV could not be put together: $($_.Exception.Message)"; return New-TdTvAnswer 500 @{ message = 'This page could not be shown.' } }
    $sent = @{}; if ($Request) { foreach ($k in $Request.Headers.Keys) { if ($k -in 'Accept-Encoding', 'If-None-Match') { $sent[$k] = "$($Request.Headers[$k])" } } }
    $a = New-TdAnswer 200 $page.Text 'text/html; charset=utf-8'
    $a.Headers['Content-Security-Policy'] = $rules; $a.Headers['Referrer-Policy'] = 'same-origin'; $a.Headers['Vary'] = 'Accept-Encoding'; $a.Headers['Cache-Control'] = "public, max-age=$script:PageSeconds"; $a.Headers['ETag'] = $page.ETag
    if ($sent['If-None-Match'] -and $sent['If-None-Match'].Contains($page.ETag.Substring(2))) { $a.StatusCode = 304; $a.Body = '' }
    elseif ($sent['Accept-Encoding'] -match '\bgzip\b') { $a.Body = [byte[]]$page.Gzip; $a.Headers['Content-Encoding'] = 'gzip' }
    $a
}

function Invoke-TdTvCode {
    <# Takes a code and gives this TV its cookie. Nothing about the code, the address or the caller goes to the log. #>
    param([Parameter(Mandatory)]$Request)
    if (-not (Test-TdTvOn)) { return New-TdTvAnswer 404 @{ message = $script:TvOff } }
    if (-not (Test-TdPost $Request)) { return New-TdTvAnswer 403 @{ message = 'This did not come from the Touchdown page.' } }
    $raw = [string]$Request.RawBody; $sent = $null
    if ($raw.Length -le 200) { try { $sent = $raw | ConvertFrom-Json -AsHashtable -Depth 2 } catch { } }
    $typed = if ($sent -is [Collections.IDictionary] -and $sent['code'] -is [string]) { $sent['code'] } else { '' }
    if ($typed -cnotmatch '\A[0-9]{8}\z') { return New-TdTvAnswer 403 @{ message = $script:TvWrong } }
    try {
        $hour = [DateTime]::UtcNow.ToString('yyyyMMddHH', [Globalization.CultureInfo]::InvariantCulture); $from = Get-TdTvAddress ([string]$Request.Headers['x-forwarded-for'])
        if (-not (Step-TdTvGuess $from $hour)) { return New-TdTvAnswer 429 @{ message = 'Too many codes were tried. Wait an hour, then try again.' } }
        $token = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32)).ToLowerInvariant()
        $tv = Edit-TdTvState {
            param($tvList)
            $c = Find-TdTvCode $tvList $typed; if (-not $c) { return $null }
            $now = Get-TdTvUtc; $new = [ordered]@{ id = $c['id']; name = $c['name']; site = $c['site']; names = [bool]$c['names']; people = $false; by = $c['by']; addedUtc = $now; seenUtc = $now; token = (Get-TdSha256 $token) }
            if ($c['show']) { $new.show = $c['show']; $new.days = [int]$c['days']; $new.endsUtc = Get-TdTvUtc ([DateTime]::UtcNow.AddDays([int]$c['days'])) }          # a code from before the update makes a TV like the ones from before
            foreach ($k in 'view', 'label', 'group', 'theme') { if ($c.Contains($k)) { $new[$k] = $c[$k] } }
            $tvList.Codes = @($tvList.Codes | Where-Object { $_['id'] -cne $c['id'] }); $tvList.Tvs = @($tvList.Tvs) + $new          # used once: the code is gone in the same save
            $new
        }
        if (-not $tv) { Write-TdAccessLine 'tv' 'tv-code' 'refused, a code that does not work'; return New-TdTvAnswer 403 @{ message = $script:TvWrong } }          # 20 of these lines an hour at most
        Write-TdAccessLine 'tv' 'tv-added' "done, TV `"$($tv.name)`" $($tv.id)"
        # A good code is no guess. Somebody who sets up ten TVs is not stopped after five.
        try { [void](Step-TdTvGuess $from $hour -By -1) } catch { Write-Warning 'A good code still counts as a try.' }
        $a = New-TdTvAnswer 200 @{ ok = $true }; $a.Headers['Set-Cookie'] = Get-TdTvCookie $token; $a
    } catch {
        Write-Error -ErrorAction Continue "A TV could not be added: $($_.Exception.GetType().Name), line $($_.InvocationInfo.ScriptLineNumber)."
        New-TdTvAnswer 503 @{ message = 'This does not work right now. Try again in a minute.' }
    }
}

function Find-TdTv {
    <# The TV with this cookie, or $null. Looks at all of them, in the same time for each. #>
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Tvs, [Parameter(Mandatory)][string]$Token)
    $is = [Text.Encoding]::ASCII.GetBytes((Get-TdSha256 $Token)); $hit = $null
    foreach ($t in $Tvs) { if ([Security.Cryptography.CryptographicOperations]::FixedTimeEquals($is, [Text.Encoding]::ASCII.GetBytes([string]$t['token']))) { $hit = $t } }
    $hit
}

function Get-TdTvText {
    <# The totals for a TV from before an admin could choose what it shows. What it got then, word for word, so an update never shows more. Only the end of its access is put in front when that is near: see Get-TdTvPart. Without Names the sites are left out. A TV for one site gets only the line of that site. #>
    param([string]$Site, [bool]$Names)
    $text = Get-TdWallText; if (-not $Site) { if ($Names) { return $text }; $all = $text | ConvertFrom-Json; $all.sites = @(); return (ConvertTo-Json $all -Depth 5 -Compress) }
    $mine = @(($text | ConvertFrom-Json).sites | Where-Object { $_.name -eq $Site } | Select-Object -First 1); $n = { param($k) if ($mine.Count) { [int]$mine[0].$k } else { 0 } }
    $three = [ordered]@{ inProgress = (& $n inProgress); needsAttention = (& $n needsAttention); finishedToday = (& $n finishedToday) }; $line = [ordered]@{ name = $Site }; foreach ($k in $three.Keys) { $line[$k] = $three[$k] }
    $three.preProvisioned = 0; $three.typicalMinutes = $null; $three.typicalFrom = 0; $three.stages = @(); $three.sites = @(if ($mine.Count) { $line }); $three.site = $Site
    ConvertTo-Json $three -Depth 5 -Compress
}

function Get-TdTvPart {
    <# What /tv-data answers for this TV. Only what stands on its entry decides, never anything the TV sends. One that cannot be read gets the least.
       people: the user names, only when an admin turned them on (Invoke-TdTvPeople). Anything but a real true is off, so also every TV from before that choice. Off, they are not in the answer at all.
       more: it shows numbers of Metrics, and they are older than half an hour. Then the page asks once with ready=1, and waits for nothing.
       theme: light or dark, when an admin chose that. Library: screens, playlists and groups, when this TV needs them. #>
    param([Parameter(Mandatory)]$Tv, $Library)
    $part = if (-not [string]$Tv['show']) { @{ Text = (Get-TdTvText ([string]$Tv['site']) ($Tv['names'] -eq $true)) } } else { Get-TdSignPart $Tv $Library }
    $soon = Test-TdTvSoon $Tv; $theme = if ($Tv['theme'] -is [string] -and $Tv['theme'] -cin $script:SignThemes) { $Tv['theme'] }; $more = $part['Numbers'] -and -not (Test-TdMetricsReady $script:SignFreshSeconds); if (-not $soon -and -not $theme -and -not $more -and $part['Gzip']) { return $part }
    $text = $part.Text; if ($theme) { $text = "{`"theme`":`"$theme`"," + $text.Substring(1) }; if ($more) { $text = '{"more":true,' + $text.Substring(1) }; if ($soon) { $text = "{`"accessEndsUtc`":`"$(Get-TdTvEnd $Tv)`"," + $text.Substring(1) }; @{ Text = $text; Gzip = (ConvertTo-TdGzip $text); Numbers = $part['Numbers'] }
}

function Invoke-TdTvData {
    <# Digital signage for a TV that was added. Only its cookie counts, and its time is looked at with every request.
       A "no" never takes the cookie away. It is worth nothing once the TV is off the list, and when the list was lost and comes back, the TV goes on by itself. #>
    param([Parameter(Mandatory)]$Request)
    if (-not (Test-TdTvOn)) { return New-TdTvAnswer 404 @{ message = $script:TvOff } }
    $no = { New-TdTvAnswer 401 @{ message = 'This TV is not added.' } }; $lost = { New-TdTvAnswer 503 @{ message = 'Could not read digital signage.' } }
    if ([string]$Request.Headers['cookie'] -cnotmatch "(?:\A|;\s*)$script:TvCookie=([0-9a-f]{64})(?:;|\z)") { return & $no }
    $token = $Matches[1]
    try {
        $read = { $x = Read-TdTvState; @{ Tvs = $x.Tvs; Missing = $x.Missing } }; $again = $false
        $tv = Find-TdTv (Get-TdShared 'Tvs' $script:TvCacheSeconds $read).Tvs $token
        # Another server may have added it a moment ago. At most once in 2 seconds, so made-up cookies cost storage nothing.
        if (-not $tv) { $l = Get-TdShared 'Tvs' 2 $read; if ($l.Missing) { return & $lost }; $tv = Find-TdTv $l.Tvs $token }          # no file is trouble, not a "no"
        # Names of people and answers to the policy: the list from memory is not good enough, so turning them off on another server counts at once. When the list cannot be read, the TV goes on without them.
        if ($tv -and ($tv['people'] -or $tv['policy'])) {
            $l = try { Get-TdShared 'Tvs' 2 $read } catch { $null }
            if ($l -and -not $l.Missing) { $tv = Find-TdTv $l.Tvs $token } else { $less = @{}; foreach ($k in $tv.Keys) { $less[$k] = $tv[$k] }; $less.people = $less.policy = $false; $tv = $less }
        }
        if (-not $tv -or (Test-TdTvOver $tv)) { return & $no }
        if (Test-TdTvLate $tv['seenUtc'] ($script:TvSeenMinutes / 60)) {
            $gone = $false
            try { $gone = -not (Edit-TdTvState { param($tvList) if ($tvList.Missing) { throw 'The list is gone.' }; $t = Find-TdTv $tvList.Tvs $token; if ($t) { $t['seenUtc'] = Get-TdTvUtc; $true } }); $again = -not $gone } catch { Write-Warning "When a TV was last seen could not be saved ($($_.Exception.GetType().Name))." }
            if ($gone) { return & $no }
        }
        $lib = if ($tv['group'] -or [string]$tv['view'] -cmatch '\A[sp]:') { Get-TdShared 'Library' $script:TvCacheSeconds { Read-TdLibrary } }
        # Only a display that shows numbers of Metrics can have them made, and never more often than every half hour, however often it asks.
        if ($Request.Query -and [string]$Request.Query['ready'] -ceq '1') { return New-TdTvAnswer 200 @{ ready = [bool]((Get-TdTvPart $tv $lib)['Numbers'] -and (Initialize-TdMetrics $script:SignFreshSeconds)) } }
        $a = Set-TdWallBody (New-TdTvAnswer 200 '') (Get-TdTvPart $tv $lib) $Request.Headers; if ($again) { $a.Headers['Set-Cookie'] = Get-TdTvCookie $token }; $a          # the 90 days start again in the browser too
    } catch {
        Write-TdLost $_ 'Digital signage for a TV' "$($_.Exception.GetType().Name), line $($_.InvocationInfo.ScriptLineNumber)."
        New-TdTvAnswer 503 $(if ($_.Exception -is [TimeoutException]) { @{ message = 'Could not read digital signage.'; waiting = $true } } else { @{ message = 'Could not read digital signage.' } })          # waiting: the totals are still being made. See New-TdLostAnswer
    }
}

# ---------------------------------------------------------------- for admins, with the Microsoft sign-in
function Get-TdTvView {
    <# The list for the page. Never a code, a key or a cookie. #>
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Access)
    $who = { param($id) $p = $Access.people | Where-Object { $_.id -and $_.id -ceq $id } | Select-Object -First 1; if ($p) { $p.name } else { 'Somebody who is no longer on the list' } }
    $look = { param($x, $o) $o.view = [string]$(if ($x['view'] -is [string]) { $x['view'] } elseif ($x['show']) { Get-TdSignRef $x }); $o.label = Get-TdSignLabel $x; $o.group = [string]$x['group']; $o.theme = [string]$x['theme']; $o }          # view: what it shows itself. In a group, that of the group counts
    $show = { param($x) if ($x['show']) { [string]$x['show'] } else { 'totals' } }; $days = { param($x) if ($x['days']) { [int]$x['days'] } else { $script:TvMaxDays } }          # totals: from before an admin could choose
    [ordered]@{
        tvs   = @($State.Tvs | ForEach-Object { & $look $_ ([ordered]@{ id = $_['id']; rev = (Get-TdSignRev $_); name = $_['name']; site = $_['site']; names = [bool]$_['names']; people = ($_['people'] -is [bool] -and $_['people']); policy = ($_['policy'] -is [bool] -and $_['policy']); show = (& $show $_); days = (& $days $_); addedBy = (& $who $_['by']); addedUtc = $_['addedUtc']; seenUtc = $_['seenUtc']; endsUtc = (Get-TdTvEnd $_); soon = (Test-TdTvSoon $_); alive = (Get-TdTvAlive $_) }) })
        codes = @($State.Codes | ForEach-Object { & $look $_ ([ordered]@{ id = $_['id']; name = $_['name']; site = $_['site']; names = [bool]$_['names']; show = (& $show $_); days = (& $days $_); addedBy = (& $who $_['by']); madeUtc = $_['madeUtc']; untilUtc = $_['untilUtc'] }) })
    }
}

function Invoke-TdTvList {
    param([Parameter(Mandatory)]$Request)
    $me = Get-TdAdmin $Request
    if ($me.Code -ne 200) { return New-TdAnswer $me.Code @{ message = $me.Message } }
    # ?preview=1: what the displays show, for the small pictures. Apart from the list, so the page never waits for it.
    if ($Request.Query -and [string]$Request.Query['preview'] -ceq '1') {
        try { $text = Get-TdSignPreview (Read-TdTvState) (Read-TdLibrary); return Set-TdWallBody (New-TdAnswer 200 '') @{ Text = $text; Gzip = (ConvertTo-TdGzip $text) } $Request.Headers }
        catch { Write-TdLost $_ 'The pictures of the displays'; return New-TdLostAnswer $_ 'Could not read digital signage.' }
    }
    # Also while it is switched off, so an admin can see and remove TVs before anybody switches it on again.
    try {
        $out = Get-TdTvView (Read-TdTvState) $me.Access; $b = (Read-TdTvBlob 'guesses.json').Json; $now = [DateTime]::UtcNow
        # Without the library an admin can still see, change and revoke every display.
        $lib = try { Read-TdLibrary } catch { Write-Warning "The library could not be read ($($_.Exception.GetType().Name))." -WarningAction Continue; @{ Damaged = $true; Screens = @(); Playlists = @(); Groups = @() } }; $out.library = Get-TdSignView $lib
        $out.off = -not (Test-TdTvOn); $out.sites = @(try { Get-TdWallSite | Where-Object { $_ -ne 'Other' } } catch { })          # to choose from. No other site is taken
        $out.fullUntilUtc = if ([string]$b['hour'] -ceq $now.ToString('yyyyMMddHH', [Globalization.CultureInfo]::InvariantCulture) -and [int]$b['tries'] -ge $script:TvTriesAll) { Get-TdTvUtc $now.Date.AddHours($now.Hour + 1) } else { '' }
        New-TdAnswer 200 $out
    } catch {
        Write-Error -ErrorAction Continue "The list of TVs could not be read: $($_.Exception.Message)"
        New-TdAnswer 503 @{ message = 'Could not read the list of TVs. Try again later.' }
    }
}

$script:TvAccessWrong = "A TV can keep access for $($script:TvAccessDays[0..3] -join ', ') or $($script:TvAccessDays[-1]) days."
function Test-TdTvAccess { param($Days) ($Days -is [int] -or $Days -is [long]) -and $Days -in $script:TvAccessDays }

function Get-TdTvSite {
    <# The site as the server knows it, or why it cannot be taken. Only a site that is there, so a TV never shows a text somebody typed. One computer is enough: the page says that such a TV always shows its site. #>
    param($Sent)
    $site = if ($Sent -is [string]) { Limit-TdText $Sent 200 } else { '' }
    if ($site.Length -gt 40 -or $site -match '[@,]' -or $site -eq 'Other') { return @{ Code = 400; Why = 'That is not a group tag digital signage can show.' } }
    if (-not $site) { return @{ Site = '' } }
    $known = try { @(Get-TdWallSite) } catch { return @{ Code = 503; Why = 'The list of sites is not ready yet. Try again in a minute.' } }
    $hit = $known | Where-Object { $_ -eq $site } | Select-Object -First 1; if ($hit) { @{ Site = $hit } } else { @{ Code = 400; Why = 'No computer of the last 7 days has this group tag. Choose one from the list, or leave it empty for all sites.' } }
}

function Get-TdTvLook {
    <# What a page sent about what a display shows: view, label, group and theme. Only checked words come out, or Why. Now: what it has today, for what was not sent. #>
    param([Parameter(Mandatory)]$Sent, $Now)
    $lib = $null; $o = @{ View = $(if ($Now) { [string]$Now['view'] } else { 't:list' }); Label = $(if ($Now) { Get-TdSignLabel $Now } else { 'serials' }); Group = $(if ($Now) { [string]$Now['group'] } else { '' }); Theme = $(if ($Now) { [string]$Now['theme'] } else { '' }) }
    if ($Now -and -not $o.View) { $o.View = Get-TdSignRef $Now }
    if ($null -ne $Sent['view']) { $lib ??= Read-TdLibrary; if (-not (Test-TdSignRef $Sent['view'] $lib)) { return @{ Why = 'Choose what the display shows.' } }; $o.View = $Sent['view'] }
    if ($null -ne $Sent['group']) { $g = $Sent['group']; if ($g -isnot [string] -or ($g -and -not (Find-TdSign ($lib ??= Read-TdLibrary).Groups $g))) { return @{ Why = 'This group is not there anymore.' } }; $o.Group = $g }
    if ($null -ne $Sent['label']) { if ($Sent['label'] -isnot [string] -or ($Sent['label'] -and $Sent['label'] -cnotin $script:SignLabels)) { return @{ Why = 'Choose computer names, serial numbers or no computers.' } }; $o.Label = $Sent['label'] }
    if ($null -ne $Sent['theme']) { if ($Sent['theme'] -isnot [string] -or ($Sent['theme'] -and $Sent['theme'] -cnotin $script:SignThemes)) { return @{ Why = 'Choose light, dark or the setting of the TV.' } }; $o.Theme = $Sent['theme'] }
    $o
}

function Invoke-TdTvAdd {
    <# Makes a code. This answer is the only place it is ever in. #>
    param([Parameter(Mandatory)]$Request)
    Invoke-TdChange $Request 'tv-code' {
        param($me, $sent)
        if (-not (Test-TdTvOn)) { return New-TdAnswer 404 @{ message = $script:TvOff } }
        $bad = { param($t) New-TdAnswer 400 @{ message = $t } }
        $name = if ($sent['name'] -is [string]) { (Limit-TdText $sent['name'] 200).Replace('"', "'") } else { '' }; 
        if (-not $name -or $name.Length -gt 40) { return & $bad 'Give the TV a name of 1 to 40 characters.' }
        $site = Get-TdTvSite $sent['site']; if ($site['Why']) { return New-TdAnswer $site.Code @{ message = $site.Why } }; $site = $site.Site
        $hours = if ($null -eq $sent['hours']) { $script:TvCodeHours[-1] } else { $sent['hours'] }; if (($hours -isnot [int] -and $hours -isnot [long]) -or $hours -notin $script:TvCodeHours) { return & $bad "A code works for $($script:TvCodeHours -join ' or ') hours." }
        $days = if ($null -eq $sent['days']) { $script:TvAccessUsual } else { $sent['days'] }; if (-not (Test-TdTvAccess $days)) { return & $bad $script:TvAccessWrong }
        $show = if ($null -eq $sent['show']) { 'counts' } else { $sent['show'] }; if ($show -isnot [string] -or $show -cnotin $script:TvShows) { return & $bad 'Choose computer names, serial numbers or counters only.' }          # a page from before the choice said "totals only"
        $look = if ($null -ne $sent['view']) { Get-TdTvLook $sent }; if ($look -and $look['Why']) { return & $bad $look.Why }          # a page from before there were screens only sends show
        $typed = ''; $key = [Security.Cryptography.RandomNumberGenerator]::GetBytes(32); $tvId = [guid]::NewGuid().ToString('N'); $until = Get-TdTvUtc ([DateTime]::UtcNow.AddHours($hours)); $tvWhy = ''
        do { $typed = [Security.Cryptography.RandomNumberGenerator]::GetInt32(0, 100000000).ToString('D8', [Globalization.CultureInfo]::InvariantCulture) } while (Find-TdTvCode (Read-TdTvState) $typed)          # two that wait are never the same
        $made = Edit-TdTvState {
            param($tvList)
            if ($tvList.Codes.Count -ge $script:TvMaxCodes) { return @{ Why = "$script:TvMaxCodes codes wait already. Cancel one first, or wait until one is used." } }
            if ($tvList.Codes.Count + $tvList.Tvs.Count -ge $script:TvMax) { return @{ Why = "$script:TvMax TVs at most. Remove one first." } }
            if (@(@($tvList.Codes) + @($tvList.Tvs) | Where-Object { $_['name'] -eq $name }).Count) { return @{ Why = 'There is a TV or a code with this name already. Remove it first if that TV never started, or choose another name.' } }
            $new = [ordered]@{ id = $tvId; name = $name; site = $site; names = ($sent['names'] -is [bool] -and $sent['names']); show = $show; days = [int]$days; by = $me.Id; madeUtc = (Get-TdTvUtc); untilUtc = $until; key = [Convert]::ToHexString($key); mac = [Convert]::ToHexString((Get-TdTvMac $key $typed)) }
            if ($look) { Set-TdSignView $new $look.View $look.Label $look.Group; $new.theme = $look.Theme }
            $tvList.Codes = @($tvList.Codes) + $new
            @{ View = (Get-TdTvView $tvList $me.Access) }
        }
        if ($made['Why']) { return & $bad $made['Why'] }
        $a = New-TdAnswer 200 ([ordered]@{ code = $typed; name = $name; untilUtc = $until; days = [int]$days; tvs = $made.View.tvs; codes = $made.View.codes }); $a.Audit = "code made for TV `"$name`" $tvId, shows $(if ($look) { "$($look.View), computers: $(if ($look.Label) { $look.Label } else { 'none' })" } else { $show }), access for $days days"; $a
    }
}

function Invoke-TdTvExtend {
    <# The TV keeps access for so many days from now. That can also be shorter than it was. What it shows does not change. #>
    param([Parameter(Mandatory)]$Request)
    Invoke-TdChange $Request 'tv-extend' {
        param($me, $sent)
        if (-not (Test-TdTvAccess $sent['days'])) { return New-TdAnswer 400 @{ message = $script:TvAccessWrong } }
        $tvId = [string]$sent['id']; $tvEnds = Get-TdTvUtc ([DateTime]::UtcNow.AddDays($sent['days']))
        $did = Edit-TdTvState {
            param($tvList)
            $t = $tvList.Tvs | Where-Object { $_['id'] -ceq $tvId } | Select-Object -First 1; if (-not $t) { return $null }
            $t['days'] = [int]$sent['days']; $t['endsUtc'] = $tvEnds
            @{ Said = "TV `"$($t['name'])`" $tvId keeps access until $tvEnds"; View = (Get-TdTvView $tvList $me.Access) }
        }
        if (-not $did) { return New-TdAnswer 404 @{ message = 'This TV is not on the list anymore.' } }
        $a = New-TdAnswer 200 $did.View; $a.Audit = $did.Said; $a
    }
}

function Invoke-TdTvChange {
    <# Another name, site or look for a display that is on. The TV needs no new code. Names of people are not here: they have their own question. rev: what the page had. #>
    param([Parameter(Mandatory)]$Request)
    Invoke-TdChange $Request 'tv-change' {
        param($me, $sent)
        $bad = { param($t) New-TdAnswer 400 @{ message = $t } }; $tvId = [string]$sent['id']; $keys = @('name', 'site', 'names', 'policy', 'view', 'label', 'group', 'theme' | Where-Object { $null -ne $sent[$_] }); if (-not $keys.Count) { return & $bad 'There is nothing to change.' }
        $name = Get-TdSignName $sent['name']; if ('name' -in $keys -and (-not $name -or $name.Length -gt 40)) { return & $bad 'Give the TV a name of 1 to 40 characters.' }
        if (@('names', 'policy' | Where-Object { $_ -in $keys -and $sent[$_] -isnot [bool] }).Count) { return & $bad 'Choose on or off.' }
        $site = Get-TdTvSite $sent['site']; if ($site['Why']) { return New-TdAnswer $site.Code @{ message = $site.Why } }
        $did = Edit-TdTvState {
            param($tvList)
            $t = Find-TdSign $tvList.Tvs $tvId; if (-not $t) { return $null }
            if (($sent['rev'] -isnot [int] -and $sent['rev'] -isnot [long]) -or $sent['rev'] -ne (Get-TdSignRev $t)) { return @{ Code = 409; Why = "Somebody else changed `"$($t['name'])`" in between. Look at it again." } }
            if ('name' -in $keys) { if (@(@($tvList.Codes) + @($tvList.Tvs) | Where-Object { $_ -and $_['name'] -eq $name -and $_['id'] -cne $tvId }).Count) { return @{ Code = 400; Why = 'There is a TV or a code with this name already.' } }; $t['name'] = $name }
            if ('site' -in $keys) { $t['site'] = $site.Site }; if ('names' -in $keys) { $t['names'] = $sent['names'] }; if ('policy' -in $keys) { $t['policy'] = $sent['policy'] }
            $look = Get-TdTvLook $sent $t; if ($look['Why']) { return @{ Code = 400; Why = $look.Why } }; $t['theme'] = $look.Theme
            # A TV that has its totals from before an admin could choose keeps them until somebody chooses.
            if (@($keys | Where-Object { $_ -in 'view', 'label', 'group' }).Count) { Set-TdSignView $t $look.View $look.Label $look.Group; if (-not $look.Label) { $t['people'] = $false } }
            $t['rev'] = (Get-TdSignRev $t) + 1
            @{ Said = "TV `"$($t['name'])`" $tvId changed: $($keys -join ', ')$(if ('label' -in $keys) { ", computers: $(if ($look.Label) { $look.Label } else { 'none' })" })$(if ('view' -in $keys) { ", shows $($look.View)" })$(if ('policy' -in $keys) { ", policy answers $(if ($t['policy']) { 'on' } else { 'off' })" })"; View = (Get-TdTvView $tvList $me.Access) }
        }
        if (-not $did) { return New-TdAnswer 404 @{ message = 'This TV is not on the list anymore.' } }
        if ($did['Why']) { return New-TdAnswer $did.Code @{ message = $did.Why } }
        $a = New-TdAnswer 200 $did.View; $a.Audit = $did.Said; $a
    }
}

function Invoke-TdTvPeople {
    <# Turns the names of people on one TV on or off. Off for every TV until an admin does this. Also while the page for TVs is off. #>
    param([Parameter(Mandatory)]$Request)
    Invoke-TdChange $Request 'tv-people' {
        param($me, $sent)
        $on = $sent['on']; if ($on -isnot [bool]) { return New-TdAnswer 400 @{ message = 'Choose on or off.' } }
        $tvId = [string]$sent['id']
        $did = Edit-TdTvState {
            param($tvList)
            $t = $tvList.Tvs | Where-Object { $_['id'] -ceq $tvId } | Select-Object -First 1; if (-not $t) { return $null }
            if ($on -and -not (Get-TdSignLabel $t)) { return @{ Why = 'This TV has no line for each computer, so there is no place for a name. Let it show computer names or serial numbers first.' } }
            $t['people'] = $on
            @{ Said = "TV `"$($t['name'])`" $tvId $(if ($on) { 'shows names of people' } else { 'shows no names of people' })"; View = (Get-TdTvView $tvList $me.Access) }
        }
        if (-not $did) { return New-TdAnswer 404 @{ message = 'This TV is not on the list anymore.' } }
        if ($did['Why']) { return New-TdAnswer 400 @{ message = $did.Why } }
        $a = New-TdAnswer 200 $did.View; $a.Audit = $did.Said; $a
    }
}

function Invoke-TdTvRemove {
    <# Removes a TV, or cancels a code that waits. #>
    param([Parameter(Mandatory)]$Request)
    Invoke-TdChange $Request 'tv-remove' {
        param($me, $sent)
        $tvId = [string]$sent['id']
        $did = Edit-TdTvState {
            param($tvList)
            $t = @($tvList.Tvs | Where-Object { $_['id'] -ceq $tvId }); $c = @($tvList.Codes | Where-Object { $_['id'] -ceq $tvId }); if (-not ($t.Count + $c.Count)) { return $null }
            $tvList.Tvs = @($tvList.Tvs | Where-Object { $_['id'] -cne $tvId }); $tvList.Codes = @($tvList.Codes | Where-Object { $_['id'] -cne $tvId })
            @{ Said = $(if ($t.Count) { "TV `"$($t[0]['name'])`" $tvId removed" } else { "code for TV `"$($c[0]['name'])`" $tvId cancelled" }); View = (Get-TdTvView $tvList $me.Access) }
        }
        if (-not $did) { return New-TdAnswer 404 @{ message = 'This is not on the list anymore.' } }
        $a = New-TdAnswer 200 $did.View; $a.Audit = $did.Said; $a
    }
}