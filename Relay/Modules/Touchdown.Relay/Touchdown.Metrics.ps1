<#
  Touchdown.Metrics.ps1
  The numbers behind the Metrics page. Loaded by Touchdown.Relay.psm1.

  1. Update-TdStats      keeps a few times and app results on the run while its events come in (the column StatsJson)
  2. ConvertTo-TdMetric  turns one run into one line without a person, a computer, a serial number or an ID
  3. Get-TdMetricsText   all lines of a period, ready to send. The page adds them up, so it can pick a site without asking again

  Times are on the relay's clock. A new computer's clock can be hours off, and Windows corrects it halfway. Every report says
  what the computer thought the time was when it was sent, so the difference is taken off again.
#>
$script:SharedSeconds = 60                    # how long the older runs and the numbers are shared once they are ready
$script:QuietMinutes  = 10                    # the same as QUIET_MIN on the live page. Somebody who closed the window for later gets a day
$script:MaxStatApps   = 40                    # apps kept on one run
$script:MaxStageMinutes = 720                 # longer than half a day is waiting, for example a computer that was set up in advance, or a clock that jumped
$script:Stages        = 'ESP', 'Apps', 'Account setup', 'Desktop', 'Verification', 'Policy'

# ---------------------------------------------------------------- kept on the run
function Read-TdStats {
    <# times: when each part began or ended. late: items that were ever late. bad: ever overdue or failed. apps: name -> seconds, when the current try began, failed or not.
       net: the most network traffic seen at one moment, down and up, in Mbps. That is what setup used, not a speed test. #>
    param($Run)
    $s = @{ times = [ordered]@{}; late = @(); bad = @(); apps = [ordered]@{}; net = @{ d = $null; u = $null } }
    try {
        $json = [string](Get-TdProp $Run 'StatsJson'); if (-not $json) { return $s }
        $j = $json | ConvertFrom-Json -AsHashtable -DateKind String
        foreach ($k in @($j['times'].Keys)) { $s.times[$k] = $j['times'][$k] }
        $s.late = @($j['late'] | Where-Object { $_ }); $s.bad = @($j['bad'] | Where-Object { $_ })
        foreach ($a in @($j['apps'])) { if ($a) { $s.apps[[string]$a['n']] = @{ s = $a['s']; b = [string]$a['b']; f = [bool]$a['f'] } } }
        if ($j['net']) { $s.net = @{ d = [double]$j['net']['d']; u = [double]$j['net']['u'] } }
    } catch { Write-Warning 'The numbers kept on a run could not be read. They start again.'; $s = @{ times = [ordered]@{}; late = @(); bad = @(); apps = [ordered]@{}; net = @{ d = $null; u = $null } } }
    $s
}

function ConvertTo-TdStats {
    param([Parameter(Mandatory)][hashtable]$Stats)
    $names = @($Stats.apps.Keys)
    # Too many: the ones that are done, worked and were quick go first.
    if ($names.Count -gt $script:MaxStatApps) { $names = @($names | Sort-Object { -not $Stats.apps[$_].f }, { -not $Stats.apps[$_].b }, { -[int]$Stats.apps[$_].s } | Select-Object -First $script:MaxStatApps) }
    $apps = @(foreach ($n in $names) { $a = $Stats.apps[$n]; $o = [ordered]@{ n = $n; s = $a.s }; if ($a.b) { $o.b = $a.b }; if ($a.f) { $o.f = 1 }; $o })
    $o = [ordered]@{ times = $Stats.times; late = @($Stats.late); bad = @($Stats.bad); apps = $apps }; if ($null -ne $Stats.net.d) { $o.net = [ordered]@{ d = $Stats.net.d; u = $Stats.net.u } }
    ConvertTo-Json $o -Compress -Depth 4
}

function Get-TdClockShift {
    <# How far the computer's clock is behind the relay's, in seconds. 0 when the report does not say. #>
    param([string]$SentUtc, [Parameter(Mandatory)][string]$NowUtc)
    if (-not $SentUtc) { return 0 }
    ([DateTimeOffset]$NowUtc - [DateTimeOffset]$SentUtc).TotalSeconds
}

function ConvertTo-TdRelayTime {
    <# A time from the computer on the relay's clock. Never later than now, and always one that can be written down. #>
    param([Parameter(Mandatory)][string]$TimeUtc, [double]$Shift, [Parameter(Mandatory)][string]$NowUtc)
    try { $t = ([DateTimeOffset]$TimeUtc).AddSeconds($Shift) } catch [ArgumentOutOfRangeException] { return $NowUtc }
    if ($t -gt [DateTimeOffset]$NowUtc) { return $NowUtc }
    $t.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ')
}

function Get-TdScreenFact {
    <# What a line says about the device or account part of Windows' setup screen: running, done or failed. Nothing when that part has not begun or is not used. #>
    param([string]$Text)
    if ($Text -cnotmatch '^Setup screen, (device|account) setup: (.+?)\.?$') { return }
    $part = $Matches[1]; $said = $Matches[2]
    $state = switch -Regex ($said) { '^finished$' { 'done'; break } '^FAILED$' { 'failed'; break } '^(waiting|pending|skipped|disabled|no setup|not[ _-]?(yet |being )?(started|needed|required|applicable|used|configured))' { ''; break } default { 'running' } }
    if ($state) { [pscustomobject]@{ Part = $part; State = $state } }
}

function Get-TdAppStep {
    <# What a line says about one app: begin, end or failed. The sentences come from Touchdown.SetupLog.ps1. Install commands are never looked at. #>
    param([string]$Text)
    if ($Text -match ' (install command|writes its own log here): ' -or $Text -cmatch '^(Intune |Setup screen|Health|Script |Windows (Hello|Installer|update)|Program (started|ended|installed))') { return }
    if ($Text -cnotmatch '^(.+?) (is installing|is downloading(?: or installing|: \d+% of .+)?|finished installing|is installed and needs a restart|was found on the computer|does not apply to this computer, .+|FAILED to (?:install|download|unpack).*|took too long to install.*|failed earlier\. .+|installer ended with code (-?\d+).*)\.$') { return }
    $name = Limit-TdText $Matches[1] 60; $what = $Matches[2]; $code = [string]$Matches[3]; if (-not $name) { return }
    $step = switch -Regex -CaseSensitive ($what) {
        '^is (installing|downloading)' { 'begin'; break } '^(finished|is installed|was found)' { 'end'; break } '^does not' { 'skip'; break }
        '^installer' { if ($code -in '0', '1707', '3010', '1641') { '' } else { 'failed' }; break } default { 'failed' }
    }
    if ($step) { [pscustomobject]@{ Name = $name; Step = $step } }
}

function Get-TdNetFact {
    <# The network traffic in a health line, in Mbps, or nothing. The computer writes one decimal in its own language, like 1,234.5 or 1.234,5, so only the digits count. #>
    param([string]$Text)
    if ($Text -cnotmatch '^Health: .*, network (\d[^A-Za-z]*[.,]\d) Mbps down and (\d[^A-Za-z]*[.,]\d) Mbps up') { return }
    $n = foreach ($x in $Matches[1], $Matches[2]) { $d = $x -replace '[^0-9]'; if ($d.Length -gt 7) { return }; [int]$d / 10 }
    [pscustomobject]@{ Down = $n[0]; Up = $n[1] }
}

function Update-TdStats {
    <# One event in. The log on the run is no help here, because old lines drop out of it. At: when it happened, on the relay's clock. #>
    param([Parameter(Mandatory)][hashtable]$Stats, [Parameter(Mandatory)]$Event, [Parameter(Mandatory)][string]$At, [bool]$Desk)
    $t = $Stats.times
    switch ($Event.Type) {
        'setup'     { if (-not $t['setup']) { $t['setup'] = $At } }
        'started'   { if (-not $t['desk']) { $t['desk'] = $At }; if ($t['done']) { $t.Remove('done') } }
        'completed' { $t['done'] = $At }
        'overdue'   { if ('overdue' -notin $Stats.bad) { $Stats.bad += 'overdue' } }
        'failed'    { if ('failed' -notin $Stats.bad) { $Stats.bad += 'failed' } }
        { $_ -in 'accepted', 'declined' } { if (-not $t['answer']) { $t['answer'] = $At } }
        'check'     { if ($Event.Status -eq 'late' -and $Event.ItemId -notin $Stats.late -and $Stats.late.Count -lt 30) { $Stats.late += $Event.ItemId } }
    }
    if ($Event.Type -ne 'info') { return }
    $text = Remove-TdLogSource $Event.Detail
    $n = Get-TdNetFact $text; if ($n) { $Stats.net = @{ d = [Math]::Max([double]$Stats.net.d, $n.Down); u = [Math]::Max([double]$Stats.net.u, $n.Up) }; return }
    if ($text -cmatch '^All \d+ of \d+ apps are installed\. Device setup is done\.$' -and -not $t['device']) { $t['device'] = $At }
    $s = Get-TdScreenFact $text
    if ($s) {
        # Windows can still be busy after the last app, so its own word for the end wins.
        if ($s.Part -eq 'device') { if ($s.State -eq 'running') { if (-not $t['screen']) { $t['screen'] = $At } } elseif (-not $t['desk'] -and -not $t['account']) { $t['device'] = $At } }
        elseif ($s.State -eq 'done') { if (-not $t['accountEnd']) { $t['accountEnd'] = $At } }
        # Windows says "waiting" in its own language, so what it says about the account does not count while the device part is still busy.
        elseif (-not $t['account'] -and ($t['device'] -or $t['desk'] -or -not $t['screen'])) { $t['account'] = $At }
    }
    $a = Get-TdAppStep $text; if (-not $a) { return }
    $app = $Stats.apps[$a.Name]
    if (-not $app) { if ($a.Step -notin 'begin', 'failed') { return }; $app = $Stats.apps[$a.Name] = @{ s = $null; b = ''; f = $false } }      # one that was already there took no time
    if ($a.Step -eq 'begin') {
        if (-not $app.b) { $app.b = $At }                       # said twice for one install: at the start, and again after the download
        if (-not $Desk -and -not $t['apps']) { $t['apps'] = $At }
        return
    }
    if ($app.b -and $a.Step -ne 'skip') {
        $sec = [int]([DateTimeOffset]$At - [DateTimeOffset]$app.b).TotalSeconds
        if ($sec -ge 0 -and $sec -le 60 * $script:MaxStageMinutes) { $app.s = [int]$app.s + $sec }      # every try counts
    }
    $app.b = ''; if ($a.Step -ne 'skip') { $app.f = $a.Step -eq 'failed' }
}

# ---------------------------------------------------------------- one run, without names
function Find-TdReplaced {
    <# The runs of a computer that was set up again later. The same rule as findReplaced on the live page: by the Intune device or the serial number, never by the name. #>
    param([object[]]$Row)
    $none = '\A(0+|none|n/?a|unknown|invalid|not (specified|applicable|available)|default ?string|system serial number|to be filled.*)\z'; $out = [Collections.Generic.HashSet[string]]::new(); $byId = @{}; $bySerial = @{}
    foreach ($r in $Row) {
        $sn = ([string](Get-TdProp $r 'Serial')).Trim().ToLowerInvariant(); if ($sn -match $none) { $sn = '' }; $seen = ConvertTo-TdUtc (Get-TdProp $r 'FirstSeenUtc'); if (-not $seen) { $seen = ConvertTo-TdUtc (Get-TdProp $r 'StartedUtc') }
        $x = @{ Run = [string]$r.RowKey; At = [string]$seen; Id = [string](Get-TdProp $r 'PartitionKey'); User = [string](Get-TdProp $r 'User'); Setup = [bool](Get-TdProp $r 'SetupUtc') }
        if ($x.Id) { if (-not $byId[$x.Id]) { $byId[$x.Id] = [Collections.Generic.List[object]]::new() }; $byId[$x.Id].Add($x) }
        if ($sn) { if (-not $bySerial[$sn]) { $bySerial[$sn] = [Collections.Generic.List[object]]::new() }; $bySerial[$sn].Add($x) }
    }
    foreach ($same in $byId.Values) { foreach ($a in $same) { foreach ($b in $same) { if ($b.At -gt $a.At -and ($b.Setup -or $b.User -ceq $a.User)) { [void]$out.Add($a.Run); break } } } }
    foreach ($same in $bySerial.Values) { foreach ($a in $same) { foreach ($b in $same) { if ($b.At -gt $a.At -and -not ($a.Id -and $a.Id -ceq $b.Id)) { [void]$out.Add($a.Run); break } } } }
    , $out
}

function Get-TdMinutes {
    <# Minutes between two times, or $null when one is missing or the answer cannot be true. #>
    param([string]$From, [string]$To, [double]$Max = $script:MaxStageMinutes)
    if (-not $From -or -not $To) { return $null }
    $m = ([DateTimeOffset]$To - [DateTimeOffset]$From).TotalMinutes
    if ($m -lt 0 -or $m -gt $Max) { return $null }
    [Math]::Round($m, 1)
}

function ConvertTo-TdMetric {
    <# One run as plain facts, or nothing while it is still going well. Everything here comes from the row. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][DateTimeOffset]$Now, [bool]$HasPolicy = $true)
    $get = { param($n) [string](Get-TdProp $Run $n) }; $utc = { param($n) [string](ConvertTo-TdUtc (Get-TdProp $Run $n)) }
    $state = & $get 'State'; $seen = & $utc 'LastSeenUtc'; if (-not $seen) { return }
    $stats = Read-TdStats $Run; $t = $stats.times; $checks = @((& $get 'ChecksJson') | ConvertFrom-Json -DateKind String); $done = $state -eq 'completed'
    $answer = & $get 'Decision'; if (-not $answer -and (& $get 'AcceptedUtc')) { $answer = 'accepted' }      # runs from before declining
    $quiet = ($Now - [DateTimeOffset]$seen).TotalMinutes -gt $(if ($state -eq 'paused') { 1440 } else { $script:QuietMinutes })
    # All its apps are there and nobody has signed in yet: perhaps set up in advance and still in its box. That is no trouble.
    $can = @($checks | Where-Object { (Get-TdProp $_ 'setup') -ne $false }); $must = @($can | Where-Object { $_.required }); if (-not $must.Count) { $must = $can }
    $boxed = $state -eq 'setup' -and $must.Count -and -not @($must | Where-Object { $_.status -ne 'ok' }).Count

    # What went wrong. An app that failed is not also called late.
    $issues = [Collections.Generic.List[string]]::new(); $failed = @($stats.apps.Keys | Where-Object { $stats.apps[$_].f }); $bare = @($failed | ForEach-Object { Get-TdBareName $_ })
    foreach ($a in $failed) { $issues.Add("$a did not install") }
    foreach ($c in $checks) { if (($c.status -eq 'late' -or $c.id -in $stats.late) -and (Get-TdBareName $c.name) -notin $bare) { $issues.Add("$($c.name) took too long") } }
    if ($state -eq 'failed') { $issues.Add('Setup did not finish') } elseif ($state -eq 'overdue' -or $stats.bad.Count) { $issues.Add('Setup took too long') }
    elseif ($state -in 'setup', 'active', 'paused' -and $quiet -and -not $boxed) { $issues.Add('Computer went quiet during setup') }
    if ($answer -eq 'declined') { $issues.Add('Policy declined') } elseif ($done -and $HasPolicy -and -not $answer -and $quiet -and -not (Test-TdRunDone $Run)) { $issues.Add('Policy was not answered') }
    if ($done -and (& $get 'Account') -eq 'running') { $issues.Add('Account setup did not finish') }
    if (-not $done -and ($boxed -or -not $issues.Count)) { return }          # still going, or waiting for its person

    # The relay's own clock says how long it can have taken at most. The hour is for a report that came late.
    $first = & $utc 'FirstSeenUtc'; $max = $script:MaxStageMinutes; if ($first) { $max = [Math]::Min($max, 60 + ([DateTimeOffset]$seen - [DateTimeOffset]$first).TotalMinutes) }
    $end = if ($t['done']) { $t['done'] } else { & $utc 'FinishedUtc' }
    $total = if (-not $done) { $null } elseif ($t['start'] -and $t['done']) { Get-TdMinutes $t['start'] $t['done'] $max } else { Get-TdMinutes (& $utc 'StartedUtc') (& $utc 'FinishedUtc') $max }
    $stage = @(
        Get-TdMinutes $t['setup'] $(if ($t['apps']) { $t['apps'] } else { $t['device'] }) $max
        Get-TdMinutes $t['apps'] $t['device'] $max
        Get-TdMinutes $t['account'] $(if ($t['accountEnd']) { $t['accountEnd'] } else { $t['desk'] }) $max
        Get-TdMinutes $(if ($t['accountEnd']) { $t['accountEnd'] } elseif (-not $t['account']) { $t['device'] }) $t['desk'] $max
        # Rows from before these times were kept still know when the last two parts were, on the computer's own clock.
        $(if ($t['desk'] -and $t['done']) { Get-TdMinutes $t['desk'] $t['done'] $max } elseif ($done) { Get-TdMinutes (& $utc 'SignedInUtc') (& $utc 'FinishedUtc') $max })
        $(if ($t['done'] -and $t['answer']) { Get-TdMinutes $t['done'] $t['answer'] $max } elseif ($done -and $answer -eq 'accepted' -and -not [int](Get-TdProp $Run 'DeclineCount')) { Get-TdMinutes (& $utc 'FinishedUtc') (& $utc 'AcceptedUtc') $max })
    )
    # The day it counts for: when it was done, or when it was last heard from. A time that the relay's clock says is impossible is not used.
    $when = if ($done -and $end -and $end -le $seen -and (-not $first -or [DateTimeOffset]$end -ge ([DateTimeOffset]$first).AddHours(-1))) { $end } else { $seen }
    $aj = & $get 'AboutJson'; $about = if ($aj) { $aj | ConvertFrom-Json -DateKind String }
    [pscustomobject]@{
        When = [DateTimeOffset]$when; Site = Get-TdSite $Run; Maker = Limit-TdText (Get-TdProp $about 'manufacturer') 60; Model = Limit-TdText (Get-TdProp $about 'model') 80
        Down = $stats.net.d; Up = $stats.net.u; Done = $done; Minutes = $total; Stage = $stage; Answer = $(if ($answer -eq 'accepted') { 'a' } elseif ($answer -eq 'declined') { 'd' } elseif ($done -and $HasPolicy) { 'n' } else { '' })
        Issues = @($issues | Select-Object -Unique)
        Apps = @(foreach ($n in $stats.apps.Keys) { $a = $stats.apps[$n]; if ($null -ne $a.s -or $a.f) { [pscustomobject]@{ Name = $n; Minutes = $(if ($null -ne $a.s) { [Math]::Round($a.s / 60, 1) }); Failed = $a.f } } })
    }
}

# ---------------------------------------------------------------- the answer
function Get-TdMetricRow {
    <# Only the small columns. The filter goes by the relay's own clock. #>
    param([Parameter(Mandatory)][int]$Days)
    Get-TdLiveRow -Days $Days -Select '$select=PartitionKey,RowKey,Serial,User,State,StartedUtc,FinishedUtc,LastSeenUtc,FirstSeenUtc,SetupUtc,SignedInUtc,DoneSeq,ChecksJson,AcceptedUtc,DeclineCount,Decision,AboutJson,Account,StatsJson,GroupTag,ImagedAt'
}

function New-TdMetrics {
    <# Pure: rows in, the answer out. Names of sites, makers, models, apps and issues are said once, and each line has their numbers. #>
    param([object[]]$Row, [Parameter(Mandatory)][int]$Days, [Parameter(Mandatory)][DateTimeOffset]$Now, [bool]$HasPolicy = $true)
    $rows = @($Row | Where-Object { $_ }); $gone = Find-TdReplaced $rows; $zone = Get-TdReportZone; $since = $Now.AddDays(-$Days); $today = [TimeZoneInfo]::ConvertTime($Now, $zone).Date
    $lists = @{}; foreach ($n in 'sites', 'makers', 'models', 'apps', 'issues') { $lists[$n] = [Collections.Generic.Dictionary[string, int]]::new([StringComparer]::OrdinalIgnoreCase) }
    $no = { param($List, $Text) if (-not $Text) { return -1 }; $d = $lists[$List]; if (-not $d.ContainsKey($Text)) { $d[$Text] = $d.Count }; $d[$Text] }
    $old = 0; $lines = @(foreach ($r in $rows) {
        try {
            if ($gone.Contains([string]$r.RowKey)) { $old++; continue }
            $m = ConvertTo-TdMetric -Run $r -Now $Now -HasPolicy $HasPolicy; if (-not $m -or $m.When -lt $since) { continue }
            [ordered]@{
                day = [int]($today - [TimeZoneInfo]::ConvertTime($m.When, $zone).Date).TotalDays; done = [int]$m.Done; site = (& $no 'sites' $m.Site); maker = (& $no 'makers' $m.Maker); model = (& $no 'models' $m.Model)
                min = $m.Minutes; down = $m.Down; up = $m.Up; stages = $m.Stage; answer = $m.Answer; issues = @($m.Issues | ForEach-Object { & $no 'issues' $_ }); apps = @($m.Apps | ForEach-Object { , @((& $no 'apps' $_.Name), $_.Minutes, [int]$_.Failed) })
            }
        } catch { Write-Warning "Run $(Get-TdProp $r 'RowKey') could not be read for the metrics: $($_.Exception.Message)" }
    })
    $out = [ordered]@{ days = $Days; today = $today.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture); policy = $HasPolicy; replaced = $old; stages = $script:Stages }
    foreach ($n in 'sites', 'makers', 'models', 'apps', 'issues') { $out[$n] = @($lists[$n].Keys) }
    $out.setups = @($lines | Sort-Object { $_.day }, { $_.model }, { $_.min })          # not in the order of the table, which follows the device IDs
    $out
}

function Get-TdMetricsText {
    <# What /metrics/data answers. Everyone who may see the page gets the same, so they share it. #>
    param([Parameter(Mandatory)][ValidateSet(1, 7, 30)][int]$Days)
    (Get-TdShared "Metrics.$Days" $script:SharedSeconds { @{ Text = (ConvertTo-Json (New-TdMetrics -Row @(Get-TdMetricRow $Days) -Days $Days -Now ([DateTimeOffset]::UtcNow) -HasPolicy (Test-TdHasPolicy)) -Depth 8 -Compress) } }).Text
}
