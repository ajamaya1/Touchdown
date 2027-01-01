<#
  Touchdown.PlaceRules.ps1
  The rules for a place alerts go to, and for its link. One copy, for everyone who needs them:
  the live page app before it saves, the relay before it sends, and the scripts in the Azure folder.

  Only rules: nothing here asks Azure for anything. What is wrong is said in words that never repeat what was sent,
  because a link works like a password.
#>
$script:PlaceTypes  = 'started', 'provisioned', 'continued', 'completed', 'overdue', 'failed', 'quiet', 'accepted', 'declined', 'daily'
$script:PlaceGroups = 'applications', 'afterSignIn', 'scripts', 'security', 'policy', 'timing', 'computer'      # "Needs attention" is not here, so it can never be hidden
$script:PlaceFields = 'id', 'name', 'kind', 'types', 'details', 'hide', 'mention', 'from', 'to', 'report'
$script:ReportParts = 'person', 'reason', 'serial', 'model', 'windows', 'groupTag', 'policy'          # columns of the report that can be left out. The computer, its status and its times always stay
$script:PlaceId     = '\A[a-z0-9](?:[a-z0-9-]{0,38}[a-z0-9])?\z'
$script:MaxPlaces   = 20
$script:MaxLinkChars = 2000
$script:SlackHosts  = 'hooks.slack.com', 'hooks.slack-gov.com'
# Where a Teams workflow link can point. From Microsoft's "IP address configuration - Power Automate": public, then US government (GCC, GCC High, DoD).
$script:TeamsHosts  = '.api.powerplatform.com', '.logic.azure.com', '.logic.azure.us', '.api.gov.powerplatform.microsoft.us', '.api.high.powerplatform.microsoft.us', '.api.appsplatform.us'
$script:OldTeamsHost = '.webhook.office.com'      # Microsoft retired these in May 2026. A place that has one keeps it, but nobody can save a new one

function Test-TdMailAddress { param($Address) $Address -is [string] -and $Address.Length -le 254 -and $Address -match '\A[A-Za-z0-9.!#$%&''*+/=?^_`{|}~-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+\z' }

function Get-TdLinkProblem {
    <# Why alerts may not go to this link, in plain words that never repeat it. Nothing means fine. New: somebody is saving it now, so a kind that Microsoft has retired is refused too. #>
    param([Parameter(Mandatory)][string]$Kind, $Link, [switch]$New)
    if ($Link -isnot [string] -or -not $Link) { return 'Paste the link from Teams or Slack.' }
    if ($Link.Length -gt $script:MaxLinkChars) { return "The link is too long. At most $script:MaxLinkChars characters." }
    $u = $null
    if ($Link -match '[\s\p{C}\\]' -or -not [uri]::TryCreate($Link, 'Absolute', [ref]$u) -or $u.Scheme -cne 'https') { return 'That is not a link that starts with https.' }
    $name = $u.Host.ToLowerInvariant(); $ends = { param($List) [bool]@($List | Where-Object { $name.EndsWith($_, [StringComparison]::Ordinal) }).Count }
    if ($name -in 'teams.microsoft.com', 'teams.cloud.microsoft') { return 'That is the address of the channel, not a webhook link. In Teams, open the menu next to the channel, pick Workflows, then "Send webhook alerts to a channel".' }
    if ($Link -match '\Ahttps://[^/?#]*@' -or $u.Port -ne 443 -or $Link.Contains('#') -or $name -cnotmatch '\A[a-z0-9.-]+\z') { return 'The link is not written the way Teams and Slack write them. Copy it again.' }
    if ($Kind -ceq 'slack') {
        if ($name -cnotin $script:SlackHosts -or $u.AbsolutePath -cnotmatch '\A/(services|workflows|triggers)/.') { return 'That is not a webhook link from Slack. It starts with https://hooks.slack.com/' }
    }
    elseif ($Kind -ceq 'teams') {
        if (& $ends $script:OldTeamsHost) { if ($New) { return 'Microsoft has stopped this older kind of Teams link. Make a new one in the channel, with Workflows.' } }
        elseif (-not (& $ends $script:TeamsHosts)) { return 'That is not a webhook link from Teams. In Teams, open the menu next to the channel, pick Workflows, then "Send webhook alerts to a channel".' }
    }
    else { return 'Only Teams and Slack use a link.' }
}

function ConvertTo-TdPlaceName {
    <# A name people read: no hidden characters, at most 60 long. #>
    param([string]$Name)
    $n = ($Name -replace '[\p{Cc}\p{Cf}\p{Co}\p{Cn}]|[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]', ' ').Trim()
    if ($n.Length -gt 60) { $n = $n.Substring(0, $(if ([char]::IsHighSurrogate($n[59])) { 59 } else { 60 })).Trim() }
    $n
}

function New-TdPlaceId {
    <# A short id from the kind and the name, that no other place has. Extra: a few letters behind it, so a new place never gets the id of one that was removed. #>
    param([Parameter(Mandatory)][string]$Kind, [string]$Name, [string[]]$Taken, [string]$Extra)
    $tail = if ($Extra) { "-$Extra" } else { '' }
    $base = ("$Kind-$Name".ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
    for ($n = 1; ; $n++) {
        $end = $(if ($n -gt 1) { "-$n" } else { '' }) + $tail
        $id = $base.Substring(0, [Math]::Min($base.Length, 40 - $end.Length)).Trim('-') + $end
        if ($id -cnotin $Taken) { return $id }
    }
}

function ConvertFrom-TdReportPlan {
    <# How a place gets its report: every 'day', 'week' or 'month' (on the 1st), on which weekday for a week (1 is Monday, 7 is Sunday), at which hour, in which format and without which columns. Gives back a clean one, and what is wrong with it. #>
    param($Json)
    $bad = [Collections.Generic.List[string]]::new()
    if ($Json -isnot [Collections.IDictionary] -or @($Json.Keys | Where-Object { $_ -cnotin 'every', 'day', 'hour', 'format', 'leaveOut' }).Count) { return [pscustomobject]@{ Plan = $null; Problems = @('The report is not written the right way.') } }
    $whole = { param($k, $Low, $High, $Else) $v = $Json[$k] ?? $Else; if (($v -is [long] -or $v -is [int]) -and $v -ge $Low -and $v -le $High) { [int]$v } else { $null } }
    $every = $Json['every'] ?? 'week'; $format = $Json['format'] ?? 'html'; $day = & $whole 'day' 1 7 1; $hour = & $whole 'hour' 0 23 7; $out = @($Json['leaveOut'] | Where-Object { $null -ne $_ })
    if ($every -cnotin 'day', 'week', 'month') { $bad.Add('The report can come every day, every week or every month.') }
    if ($null -eq $day) { $bad.Add('Choose a day of the week for the report.') }; if ($null -eq $hour) { $bad.Add('Choose an hour for the report.') }
    if ($format -cnotin 'csv', 'xlsx', 'pdf', 'html') { $bad.Add('The report can be CSV, Excel, PDF or HTML.') }
    if (@($out | Where-Object { $_ -cnotin $script:ReportParts }).Count) { $bad.Add('There is a column here that cannot be left out of the report.') }
    [pscustomobject]@{ Plan = [ordered]@{ every = $every; day = $day; hour = $hour; format = $format; leaveOut = @($script:ReportParts | Where-Object { $_ -cin $out }) }; Problems = $bad.ToArray() }
}

function ConvertFrom-TdPlace {
    <# Turns one place into a clean one, and says what is wrong with it. #>
    param($Json)
    $bad = [Collections.Generic.List[string]]::new()
    if ($Json -isnot [Collections.IDictionary]) { return [pscustomobject]@{ Place = $null; Problems = @('This place is not written the right way.') } }
    if (@($Json.GetEnumerator() | Where-Object { $_.Key -cnotin $script:PlaceFields }).Count) { $bad.Add('This place has a setting Touchdown does not know.') }
    $text = { param($k) if ($null -eq $Json[$k]) { '' } elseif ($Json[$k] -is [string]) { $Json[$k].Trim() } else { $bad.Add("The setting '$k' is not written the right way."); '' } }
    $list = { param($k) if ($null -eq $Json[$k]) { return }; if ($Json[$k] -isnot [array] -or @($Json[$k] | Where-Object { $_ -isnot [string] }).Count) { $bad.Add("The setting '$k' is not written the right way."); return }; $Json[$k] | Select-Object -Unique }
    $id = & $text 'id'; $name = & $text 'name'; $kind = & $text 'kind'; $from = & $text 'from'
    $types = @(& $list 'types'); $hide = @(& $list 'hide'); $mention = @(& $list 'mention'); $to = @(& $list 'to'); $details = $Json['details'] ?? $true
    if ($id -and $id -cnotmatch $script:PlaceId) { $bad.Add('The id of this place is not written the right way.') }
    if (-not $name -or $name -cne (ConvertTo-TdPlaceName $name)) { $bad.Add('Give it a name of 1 to 60 characters.') }
    if ($kind -cnotin 'teams', 'slack', 'email') { $bad.Add('Choose Teams or Slack.') }
    if (@($types | Where-Object { $_ -cnotin $script:PlaceTypes }).Count) { $bad.Add('There is an alert here Touchdown does not know.') } elseif (-not $types.Count) { $bad.Add('Choose at least one alert.') }
    if ('daily' -cin $types -and $kind -cne 'email') { $bad.Add('The daily summary only goes by email.') }
    if ($details -isnot [bool]) { $bad.Add('Technical details can only be on or off.') }
    if (@($hide | Where-Object { $_ -cnotin $script:PlaceGroups }).Count) { $bad.Add('There is a part here that cannot be hidden.') }
    if ($mention.Count -gt 10) { $bad.Add('Teams can alert at most 10 people by name.') }
    if (@($mention | Where-Object { -not (Test-TdMailAddress $_) }).Count) { $bad.Add('Someone to alert by name does not have a real email address.') }
    if ($mention.Count -and $kind -cne 'teams') { $bad.Add('Only Teams can alert people by name.') }
    if ($kind -ceq 'email') {
        if (-not (Test-TdMailAddress $from)) { $bad.Add('The mailbox alerts come from is not a real email address.') }
        if ($to.Count -lt 1 -or $to.Count -gt 20) { $bad.Add('Email needs 1 to 20 people to send to.') }
        if (@($to | Where-Object { -not (Test-TdMailAddress $_) }).Count) { $bad.Add('Someone to send to does not have a real email address.') }
    }
    elseif ($from -or $to.Count) { $bad.Add('Only email has a mailbox and people to send to.') }
    $place = [ordered]@{ id = $id; name = $name; kind = $kind; types = @($script:PlaceTypes | Where-Object { $_ -cin $types }); details = $details; hide = @($script:PlaceGroups | Where-Object { $_ -cin $hide }); mention = $mention; from = $from; to = $to }
    # Without this an email place that gets the report still gets the daily summary from before.
    if ($null -ne $Json['report']) {
        if ($kind -cne 'email') { $bad.Add('The report only goes by email.') }
        elseif ('daily' -cin $types) { $r = ConvertFrom-TdReportPlan $Json['report']; foreach ($b in $r.Problems) { $bad.Add($b) }; $place.report = $r.Plan }
    }
    [pscustomobject]@{ Place = $place; Problems = $bad.ToArray() }
}

function ConvertFrom-TdPlaceList {
    <# The places in alerts.json that can be used, and what is wrong with the others. Damaged: the file is not a list at all, so nobody can tell which places there are. #>
    param($Json)
    $good = [Collections.Generic.List[object]]::new(); $bad = [Collections.Generic.List[string]]::new()
    if ($Json -isnot [Collections.IDictionary] -or $Json['places'] -isnot [array]) { return [pscustomobject]@{ Places = @(); Problems = @('The list of places is missing.'); Damaged = $true } }
    $n = 0
    foreach ($p in $Json['places']) {
        $n++; $x = ConvertFrom-TdPlace $p; $why = @($x.Problems)
        if (-not $why.Count -and -not $x.Place.id) { $why = @('It has no id.') }
        elseif (-not $why.Count -and $x.Place.id -cin @($good | ForEach-Object { $_.id })) { $why = @('Another place has the same id.') }
        elseif (-not $why.Count -and $good.Count -ge $script:MaxPlaces) { $why = @("At most $script:MaxPlaces places fit.") }
        if ($why.Count) { $bad.Add("Place ${n}: $($why -join ' ')") } else { $good.Add($x.Place) }
    }
    [pscustomobject]@{ Places = $good.ToArray(); Problems = $bad.ToArray(); Damaged = $false }
}
