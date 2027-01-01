<#
  Touchdown.Sites.ps1
  Where a computer belongs and where it was set up. Loaded by Touchdown.Relay.psm1. Only the relay looks things up.

    GroupTag   the Autopilot group tag, from Intune. Never from what the computer says about itself
    TagUtc     when that was found out, for the one line about it in the log
    ImagedAt   the approximate place of the internet address the setup was reported from, like "Austin, Texas"

  Both are looked up once for each setup and kept with the run. '' means there is none. No column means not known yet.
  The address itself is only in memory. It is never saved, and never in a log line or an error.
  Nothing here may hold back or refuse a report: a look-up that fails is a warning, and is tried again later.
#>
$script:PlaceCache  = @{}                     # places by address, so an office with many new computers is looked up once
$script:LookSeconds = 3                       # how long one look-up may take
$script:LookAgainMinutes = 5
$script:TagHours    = 24                      # after this a setup keeps what is known
$script:PlaceMinutes = 60                     # shorter, because the computer may have gone somewhere else by then
$script:NoSerial    = '\A(0+|none|n/?a|unknown|invalid|not (specified|applicable|available)|default ?string|system serial number|to be filled.*)\z'      # the same as NO_SERIAL on the live page

# ---------------------------------------------------------------- not allowed: rest for a while
function Test-TdLookPaused { param([Parameter(Mandatory)][string]$What) $until = [AppDomain]::CurrentDomain.GetData("Touchdown.Pause.$What"); [bool]$until -and $until -gt [DateTime]::UtcNow }

function Set-TdLookPause {
    <# Something is not set up. The whole process remembers it for 10 minutes, because every request can have its own copy of this module. One line in the log, not one for each computer. #>
    param([Parameter(Mandatory)][string]$What, [Parameter(Mandatory)][string]$Why)
    [AppDomain]::CurrentDomain.SetData("Touchdown.Pause.$What", [DateTime]::UtcNow.AddMinutes(10))
    Write-Warning "$Why Trying again in 10 minutes. Reports are not affected." -WarningAction Continue
}

# ---------------------------------------------------------------- the group tag
function Get-TdGroupTag {
    <# The group tag of this Intune device, '' when it has none, or $null when that is not known now. Never throws. #>
    param([Parameter(Mandatory)]$Device)
    try {
        $serial = ([string](Get-TdProp $Device 'serialNumber')).Trim()
        if (-not $serial) { return $null }              # Intune can fill it in a little later
        if ($serial -match $script:NoSerial) { return '' }
        if (Test-TdLookPaused 'tag') { return $null }
        $status = 0; $find = [uri]::EscapeDataString("contains(serialNumber,'$($serial.Replace("'", "''"))')")
        $r = Invoke-RestMethod -Uri "https://graph.microsoft.com/v1.0/deviceManagement/windowsAutopilotDeviceIdentities?`$filter=$find" -Headers @{ Authorization = 'Bearer ' + (Get-TdToken 'https://graph.microsoft.com' -TimeoutSec 2) } -SkipHttpErrorCheck -StatusCodeVariable status -TimeoutSec $script:LookSeconds -OperationTimeoutSeconds $script:LookSeconds
        if ($status -eq 403) { Set-TdLookPause 'tag' 'Group tags cannot be read. The relay needs the Graph permission DeviceManagementServiceConfig.Read.All. Run Deploy-TouchdownRelay.ps1 again. A new permission can take a day to start working.'; return $null }
        if ($status -ne 200) { throw "HTTP $status" }
        if (-not $r.PSObject.Properties['value']) { throw 'not an answer from Graph' }
        # "contains" also finds longer serial numbers.
        $hits = @($r.value | Where-Object { [string]::Equals(([string](Get-TdProp $_ 'serialNumber')).Trim(), $serial, [StringComparison]::OrdinalIgnoreCase) })
        if (-not $hits.Count) { if (Get-TdProp $r '@odata.nextLink') { throw 'too many computers with a serial number like this' }; return '' }
        # Two computers can have the same serial number. managedDeviceId can be empty or old for the right one, so it only decides between several.
        $mine = @($hits | Where-Object { [string](Get-TdProp $_ 'managedDeviceId') -eq [string](Get-TdProp $Device 'id') }); if ($mine.Count) { $hits = $mine }
        $tags = @($hits | ForEach-Object { Limit-TdText (Get-TdProp $_ 'groupTag') 128 } | Sort-Object -Unique)
        if ($tags.Count -eq 1) { $tags[0] } else { '' }
    } catch { Write-Warning "A group tag could not be looked up. Trying again later. $($_.Exception.Message)" -WarningAction Continue; $null }
}

# ---------------------------------------------------------------- the approximate place
function Get-TdPublicAddress {
    <# The address a report came from, written out again by .NET, or '' when it is not a public one.
       Only the last entry of X-Forwarded-For counts, because Azure adds that one. Everything before it is what the caller says. #>
    param([string]$ForwardedFor)
    $t = ($ForwardedFor -split ',')[-1].Trim(); $ip = $null
    if ($t -match '\A\[([0-9A-Fa-f:.]+)\](:[0-9]{1,5})?\z' -or $t -match '\A([0-9.]+):[0-9]{1,5}\z') { $t = $Matches[1] }      # with a port
    if ($t.Length -gt 45 -or $t -notmatch '\A[0-9A-Fa-f:.]+\z' -or -not [Net.IPAddress]::TryParse($t, [ref]$ip)) { return '' }
    if (-not $t.Contains(':') -and $ip.ToString() -cne $t) { return '' }              # .NET also reads "1" and "010.1.1.1"
    if ($ip.IsIPv4MappedToIPv6) { $ip = $ip.MapToIPv4() }
    $b = $ip.GetAddressBytes()
    $inside = if ($b.Count -eq 4) {
        $b[0] -in 0, 10, 127 -or $b[0] -ge 224 -or ($b[0] -eq 100 -and ($b[1] -band 192) -eq 64) -or ($b[0] -eq 169 -and $b[1] -eq 254) -or ($b[0] -eq 172 -and ($b[1] -band 240) -eq 16) -or ($b[0] -eq 192 -and $b[1] -eq 168) -or ($b[0] -eq 198 -and ($b[1] -band 254) -eq 18)
    } else { ($b[0] -band 224) -ne 32 }              # public IPv6 is 2000::/3
    if ($inside) { '' } else { $ip.ToString() }
}

function ConvertTo-TdPlaceText {
    <# "City, State", or what there is of it. The coordinates are not used: for an answer with only a country they are the middle of that country. #>
    param($Answer)
    $city, $state, $country = foreach ($n in 'city', 'state', 'country') { $v = Get-TdProp $Answer $n; if ($v -is [string]) { Limit-TdText $v 60 } else { '' } }
    $parts = if ($city) { $city, $(if ($state) { $state } else { $country }) } elseif ($state) { $state, $country } else { $country }
    @($parts | Where-Object { $_ }) -join ', '
}

function Get-TdImagedAt {
    <# The place of one public address, '' when nobody knows it, or $null when it could not be asked now. Never throws.
       Azure answers this itself, from the log workspace Touchdown has already. Only give it what Get-TdPublicAddress gives. #>
    param([Parameter(Mandatory)][string]$Address)
    $hit = $script:PlaceCache[$Address]; if ($hit -and $hit.Expires -gt [DateTime]::UtcNow) { return $hit.Place }
    if (Test-TdLookPaused 'place') { return $null }
    $space = [guid]::Empty
    if (-not [guid]::TryParse((Get-TdSetting TOUCHDOWN_WORKSPACE ''), [ref]$space)) { Set-TdLookPause 'place' 'The location of a setup cannot be looked up, because the setting TOUCHDOWN_WORKSPACE is missing. Run Deploy-TouchdownRelay.ps1 again.'; return $null }
    try {
        $status = 0; $body = @{ query = "print p = geo_info_from_ip_address('$Address')" } | ConvertTo-Json -Compress
        $r = Invoke-RestMethod -Method Post -Uri "https://api.loganalytics.io/v1/workspaces/$space/query" -Headers @{ Authorization = 'Bearer ' + (Get-TdToken 'https://api.loganalytics.io' -TimeoutSec 2) } -Body $body -ContentType 'application/json' -SkipHttpErrorCheck -StatusCodeVariable status -TimeoutSec $script:LookSeconds -OperationTimeoutSeconds $script:LookSeconds
        if ($status -eq 403) { Set-TdLookPause 'place' "The location of a setup cannot be looked up. The relay needs the role 'Touchdown place lookup' on the Log Analytics workspace. Run Deploy-TouchdownRelay.ps1 again."; return $null }
        if ($status -ne 200) { Write-Warning "The location of a setup could not be looked up (HTTP $status). Trying again later." -WarningAction Continue; return $null }
        $p = $r.tables[0].rows[0][0]; if ($p -is [string]) { $p = $p | ConvertFrom-Json }
        $place = ConvertTo-TdPlaceText $p
    } catch { Write-Warning "The location of a setup could not be looked up ($($_.Exception.GetType().Name)). Trying again later." -WarningAction Continue; return $null }      # not the words of the error: those can repeat the query
    if ($script:PlaceCache.Count -ge 500) { $script:PlaceCache = @{} }
    $script:PlaceCache[$Address] = @{ Place = $place; Expires = [DateTime]::UtcNow.AddHours(12) }
    $place
}

# ---------------------------------------------------------------- the run
function Add-TdRunSite {
    <# Keeps what is known about this setup, and looks up what is not. Best effort. Never throws. #>
    param([Parameter(Mandatory)]$Run, $Previous, [Parameter(Mandatory)]$Device, [string]$ForwardedFor, [Parameter(Mandatory)][string]$NowUtc, [string]$SentUtc)
    try {
        $set = { param($n, $v) $Run | Add-Member -NotePropertyName $n -NotePropertyValue ([string]$v) -Force }
        foreach ($n in 'GroupTag', 'ImagedAt') { $v = Get-TdProp $Previous $n; if ($null -ne $v) { & $set $n $v } }
        $told = ConvertTo-TdUtc (Get-TdProp $Previous 'TagUtc'); if ($told) { & $set 'TagUtc' $told }
        $last = ConvertTo-TdUtc (Get-TdProp $Previous 'LookedUtc'); if ($last) { & $set 'LookedUtc' $last }
        $first = ConvertTo-TdUtc (Get-TdProp $Run 'FirstSeenUtc'); if (-not $first) { return }              # from before this was kept, so nobody knows how old it is
        $since = { param($t) ([DateTimeOffset]$NowUtc - [DateTimeOffset]$t).TotalMinutes }; $age = & $since $first
        $tag = $null -eq (Get-TdProp $Run 'GroupTag') -and $age -lt $script:TagHours * 60
        $place = $null -eq (Get-TdProp $Run 'ImagedAt') -and $age -lt $script:PlaceMinutes -and (Get-TdSetting TOUCHDOWN_LOCATION 'on') -ne 'off'
        if (-not ($tag -or $place) -or ($last -and (& $since $last) -lt $script:LookAgainMinutes)) { return }
        & $set 'LookedUtc' $NowUtc; $watch = [Diagnostics.Stopwatch]::StartNew()
        if ($tag) { $v = Get-TdGroupTag $Device; if ($null -ne $v) { & $set 'GroupTag' $v; & $set 'TagUtc' $(if ($SentUtc) { $SentUtc } else { $NowUtc }) } }          # by the computer's clock, like every other line of its log
        if ($place -and $watch.Elapsed.TotalSeconds -lt $script:LookSeconds) {              # after a slow answer this one waits for a later report
            $from = Get-TdPublicAddress $ForwardedFor; if ($from) { $v = Get-TdImagedAt $from; if ($null -ne $v) { & $set 'ImagedAt' $v } }
        }
    } catch { Write-Warning "The site of a setup could not be worked out ($($_.Exception.GetType().Name))." -WarningAction Continue }
}

function Get-TdTagLine {
    <# The relay's own line in the log of a setup: which group tag it found, or that there is none. Made from the row each time it is read, so there is never a second one.
       Nothing for a setup whose tag is not known yet, or was found before TagUtc was kept. Number 0: a computer starts at 1. #>
    param([Parameter(Mandatory)]$Run)
    $at = ConvertTo-TdUtc (Get-TdProp $Run 'TagUtc'); if (-not $at) { return }
    $tag = [string](Get-TdProp $Run 'GroupTag'); $signed = ConvertTo-TdUtc (Get-TdProp $Run 'SignedInUtc')
    [pscustomobject][ordered]@{ seq = 0; timeUtc = $at; type = 'info'; itemId = ''; status = ''; detail = $(if ($tag) { "Group tag: $tag." } else { 'No group tag in Intune.' }); phase = $(if ($signed -and $at -ge $signed) { 'desktop' } else { 'setup' }) }
}

function Get-TdSite {
    <# Which site a row of the table belongs to: the group tag, or the place when there is no tag, or ''. Needs the columns GroupTag and ImagedAt. Worked out when it is read, so a tag that is found later still wins. #>
    param([Parameter(Mandatory)]$Run)
    $tag = [string](Get-TdProp $Run 'GroupTag'); if ($tag) { $tag } else { [string](Get-TdProp $Run 'ImagedAt') }
}
