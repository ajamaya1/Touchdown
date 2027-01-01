<#
  Touchdown.Metrics.ps1
  The numbers behind the Metrics page. Loaded by Touchdown.Relay.psm1.

  1. Update-TdStats      keeps a few times and app results on the run while its events come in (the column StatsJson)
  2. ConvertTo-TdMetric  turns one run into one line without a person, a computer, a serial number or an ID
  3. Get-TdMetricsData   all lines of a period, ready to send. The page adds them up, so it can pick a site without asking again

  Times are on the relay's clock. A new computer's clock can be hours off, and Windows corrects it halfway. Every report says
  what the computer thought the time was when it was sent, so the difference is taken off again.
#>
$script:SharedSeconds = 60                    # how long the older runs and the numbers are shared once they are ready
$script:MetricsAheadSeconds = 600             # another page has the numbers made ahead of time when the last ones are older than this
$script:MetricsLastHours = 72                 # a visit gets the last numbers at once, with their age, up to this old. That covers a weekend
$script:QuietMinutes  = 10                    # the same as QUIET_MIN on the live page. Somebody who closed the window for later gets a day
$script:MaxStatApps   = 40                    # apps kept on one run
$script:MaxStageMinutes = 720                 # longer than half a day is waiting, for example a computer that was set up in advance, or a clock that jumped
$script:MaxStatScripts = 60                   # setup scripts counted on one run
$script:WallSeconds   = 30                    # how long the totals of digital signage are shared
$script:FewComputers  = 3                     # digital signage names no site and no duration for fewer computers than this, and its one sentence needs as many with the same trouble
$script:PatternHours  = 2                     # that sentence is only about what happened this recently
$script:WallLines     = 500                   # computers in one answer. Only the ones that finished longest ago are left out. The counters still count them
$script:WallParts     = 60                    # different answers kept at the same time, each for one choice of site, names and people. So many for TVs, and so many for signed-in pages
# The words for a stage and a status. Where an alert means the same, it is the same word as in $script:TypeNames, and a test compares the two. The pages have their own copy, and a test compares it with Get-TdStageName and Get-TdStatusWord.
$script:StageNames    = 'Started', 'Device setup', 'Apps', 'Account setup', 'Desktop', 'Checklist', 'Policy', 'Finished'
$script:Stages        = $script:StageNames[1..6]          # the ones that take time
$script:StatusWords   = [ordered]@{ progress = 'In progress'; ready = 'Pre-provisioned'; paused = 'Window closed'; late = 'Running late'; quiet = 'No contact'; declined = 'Policy declined'; failed = 'Setup failed'; finished = $script:TypeNames.completed; replaced = 'Replaced' }
function Get-TdStageName { $script:StageNames }
function Get-TdStatusWord { $script:StatusWords }

# ---------------------------------------------------------------- kept on the run
function Read-TdStats {
    <# times: when each part began or ended. late: items that were ever late. bad: ever overdue or failed. apps: name -> seconds, when the current try began, failed or not, and what it is doing now (w), its percent (p) and why it failed (y).
       net: the most network traffic seen at one moment, down and up, and down the last time (n), in Mbps. That is what setup used, not a speed test. scripts: 1 when it worked. Not their names, only a short fingerprint to count each one once. #>
    param($Run)
    $new = { @{ times = [ordered]@{}; late = @(); bad = @(); apps = [ordered]@{}; scripts = [ordered]@{}; net = @{ d = $null; u = $null; n = $null } } }; $s = & $new
    try {
        $json = [string](Get-TdProp $Run 'StatsJson'); if (-not $json) { return $s }
        $j = $json | ConvertFrom-Json -AsHashtable -DateKind String
        foreach ($k in @($j['times'].Keys)) { $s.times[$k] = $j['times'][$k] }
        $s.late = @($j['late'] | Where-Object { $_ }); $s.bad = @($j['bad'] | Where-Object { $_ })
        foreach ($a in @($j['apps'])) { if ($a) { $s.apps[[string]$a['n']] = @{ s = $a['s']; b = [string]$a['b']; f = [bool]$a['f']; w = [string]$a['w']; p = $a['p']; y = [string]$a['y'] } } }
        if ($j['net']) { $s.net = @{ d = [double]$j['net']['d']; u = [double]$j['net']['u']; n = $j['net']['n'] } }
        if ($j['scripts']) { foreach ($k in @($j['scripts'].Keys)) { $s.scripts[$k] = [int]$j['scripts'][$k] } }
    } catch { Write-Warning 'The numbers kept on a run could not be read. They start again.'; $s = & $new }
    $s
}

function ConvertTo-TdStats {
    param([Parameter(Mandatory)][hashtable]$Stats)
    $names = @($Stats.apps.Keys)
    # Too many: the ones that are done, worked and were quick go first.
    if ($names.Count -gt $script:MaxStatApps) { $names = @($names | Sort-Object { -not $Stats.apps[$_].f }, { -not $Stats.apps[$_].b }, { -[int]$Stats.apps[$_].s } | Select-Object -First $script:MaxStatApps) }
    $apps = @(foreach ($n in $names) { $a = $Stats.apps[$n]; $o = [ordered]@{ n = $n; s = $a.s }; if ($a.b) { $o.b = $a.b }; if ($a.f) { $o.f = 1 }; if ($a.w) { $o.w = $a.w }; if ($null -ne $a.p) { $o.p = $a.p }; if ($a.y) { $o.y = $a.y }; $o })
    $o = [ordered]@{ times = $Stats.times; late = @($Stats.late); bad = @($Stats.bad); apps = $apps }; if ($null -ne $Stats.net.d) { $o.net = [ordered]@{ d = $Stats.net.d; u = $Stats.net.u; n = $Stats.net.n } }
    if ($Stats.scripts.Count) { $o.scripts = $Stats.scripts }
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

function Test-TdAccountLine {
    <# True for a line that only comes when account setup really runs: it started or finished, or it counts the apps of the person. Other words are not enough, because Windows says "waiting" in its own language. #>
    param([string]$Text)
    (Remove-TdLogSource $Text) -cmatch '^Setup screen, account setup: (?:started|running|finished|.*\b\d+ of \d+\b.*)\.?$'
}

function Get-TdAppStep {
    <# What a line says about one app: wait, begin, loaded, end, skip or failed. Doing: installing or downloading, with Percent. Why: the reason it failed, as a sentence. The sentences come from Touchdown.SetupLog.ps1. Install commands and Touchdown's own problems are never looked at. #>
    param([string]$Text)
    if ((Test-TdOwnTrouble $Text) -or $Text -match ' (install command|writes its own log here): ' -or $Text -cmatch '^(Intune |Setup screen|Health|Script |Windows (Hello|Installer|update|says)|Program (started|ended|installed))') { return }
    if ($Text -cnotmatch '^(.+?) (is in line to install|is installing|is downloading(?: or installing|: \d+% of .+)?|has downloaded .+|finished installing|is installed and needs a restart|was found on the computer|does not apply to this computer, .+|FAILED to (?:install|download|unpack).*|took too long to install.*|failed earlier\. .+|installer ended with code (-?\d+).*)\.$') { return }
    $name = Limit-TdText $Matches[1] 60; $what = $Matches[2]; $code = [string]$Matches[3]; if (-not $name) { return }
    $step = switch -Regex -CaseSensitive ($what) {
        '^is in line' { 'wait'; break } '^has downloaded' { 'loaded'; break } '^is (installing|downloading)' { 'begin'; break } '^(finished|is installed|was found)' { 'end'; break } '^does not' { 'skip'; break }
        '^installer' { if ($code -in '0', '1707', '3010', '1641') { '' } else { 'failed' }; break } default { 'failed' }
    }
    if (-not $step) { return }
    $of = if ($what -match '^is downloading: (\d{1,3})%') { [Math]::Min(100, [int]$Matches[1]) } elseif ($step -eq 'loaded') { 100 }
    $why = if ($step -eq 'failed') { $t = if ($code) { "The $what" } else { $what.Substring(0, 1).ToUpperInvariant() + $what.Substring(1) -creplace '^FAILED', 'Failed' }; Limit-TdText "$t." 140 }
    [pscustomobject]@{ Name = $name; Step = $step; Doing = $(if ($null -ne $of -or $what -ceq 'is downloading') { 'downloading' } else { 'installing' }); Percent = $of; Why = [string]$why; Code = $code }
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
    $n = Get-TdNetFact $text; if ($n) { $Stats.net = @{ d = [Math]::Max([double]$Stats.net.d, $n.Down); u = [Math]::Max([double]$Stats.net.u, $n.Up); n = $n.Down }; return }
    if ($text -cmatch "^Script '(.+)' (?:finished: (.+)|ended with code (-?\d+)|started)\.$") {
        $said = [string]$Matches[2] + [string]$Matches[3]; $k = (Get-TdSha256 $Matches[1]).Substring(0, 8)
        # Started again says nothing about how it went before. The same rule as in the alerts.
        if ($Stats.scripts.Contains($k)) { if ($said) { $Stats.scripts[$k] = [int]($said -in '0', 'Success') } } elseif ($Stats.scripts.Count -lt $script:MaxStatScripts) { $Stats.scripts[$k] = [int]($said -in '0', 'Success') }
        return
    }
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
    if (-not $app) { if ($a.Step -notin 'begin', 'failed', 'wait') { return }; $app = $Stats.apps[$a.Name] = @{ s = $null; b = ''; f = $false; w = ''; p = $null; y = '' } }      # one that was already there took no time
    if ($a.Step -eq 'wait') { if (-not $app.b) { $app.w = 'waiting' }; return }
    if ($a.Step -eq 'loaded') { if ($app.b) { $app.w = 'downloading'; $app.p = 100 }; return }
    if ($a.Step -eq 'begin') {
        $app.w = $a.Doing; $app.p = $a.Percent
        if (-not $app.b) { $app.b = $At; $app.y = '' }                       # said twice for one install: at the start, and again after the download
        if (-not $Desk -and -not $t['apps']) { $t['apps'] = $At }
        return
    }
    if ($app.b -and $a.Step -ne 'skip') {
        $sec = [int]([DateTimeOffset]$At - [DateTimeOffset]$app.b).TotalSeconds
        if ($sec -ge 0 -and $sec -le 60 * $script:MaxStageMinutes) { $app.s = [int]$app.s + $sec }      # every try counts
    }
    $app.b = ''; $app.w = ''; $app.p = $null; if ($a.Step -ne 'skip') { $app.f = $a.Step -eq 'failed' }
    # The installer's own code says more than "failed to install", which comes right after it.
    if ($a.Step -ne 'failed') { $app.y = '' } elseif ($a.Code -or -not $app.y) { $app.y = $a.Why }
}

function Get-TdRunNow {
    <# What is going on at this moment, for a card on the live page whose log is not there. Made when a report is saved, never from the log. Small, whatever a computer sends. #>
    param([Parameter(Mandatory)][hashtable]$Stats, [string]$State, $Check)
    $out = [ordered]@{}; $open = $State -notin 'completed', 'failed'
    if ($null -ne $Stats.net.d) { $out.net = [ordered]@{ down = $Stats.net.n; peak = $Stats.net.d } }
    if ($Stats.scripts.Count) { $ok = 0; foreach ($v in $Stats.scripts.Values) { $ok += $v }; $out.scripts = [ordered]@{ done = $ok; total = $Stats.scripts.Count } }
    $wrong = [Collections.Generic.List[object]]::new(); $named = @{}
    foreach ($n in $Stats.apps.Keys) { $a = $Stats.apps[$n]; if ($a.f -and -not $a.b) { $named[(Get-TdBareName $n)] = 1; $wrong.Add([ordered]@{ name = $n; what = 'failed'; why = $a.y }) } }
    if ($open) {
        foreach ($c in $Check) {
            $bare = Get-TdBareName $c.name; if ($c.status -ne 'late' -or $named[$bare]) { continue }
            $named[$bare] = 1; $line = [ordered]@{ name = $c.name; what = 'late'; why = '' }
            foreach ($n in $Stats.apps.Keys) { if ($Stats.apps[$n].b -and (Get-TdBareName $n) -eq $bare) { $line.sinceUtc = $Stats.apps[$n].b; break } }
            $wrong.Add($line)
        }
    }
    # What is late is said once, under wrong.
    $doing = @(if ($open) { foreach ($w in 'installing', 'downloading', 'waiting') { foreach ($n in $Stats.apps.Keys) {
        $a = $Stats.apps[$n]; if ($a.w -ne $w -or $named[(Get-TdBareName $n)]) { continue }
        $line = [ordered]@{ name = $n; what = $w }; if ($null -ne $a.p) { $line.percent = $a.p }; if ($a.b) { $line.sinceUtc = $a.b }; $line
    } } })
    $out.doing = @($doing | Select-Object -First 3); $out.more = [Math]::Max(0, $doing.Count - 3); $out.wrong = @($wrong | Select-Object -First 3)
    $out
}

# ---------------------------------------------------------------- one run, without names
$script:NoSerial = '\A(0+|none|n/?a|unknown|invalid|not (specified|applicable|available)|default ?string|system serial number|to be filled.*)\z'          # says nothing about which computer it is
function Find-TdReplaced {
    <# The runs of a computer that was set up again later, each with the number of the newest one that took its place. The same rule as findReplaced on the live page: by the Intune device or the serial number, never by the name. #>
    param([object[]]$Row)
    $none = $script:NoSerial; $out = @{}; $when = @{}; $byId = @{}; $bySerial = @{}
    # Most computers were set up once. A device ID and a serial number that are there once replace nothing, so the slower part is only for the others.
    $times = @{}; $own = [object[]]::new($Row.Count); $i = 0
    foreach ($r in $Row) {
        if ($null -eq $r) { $own[$i++] = @('', ''); continue }
        $table = $r -is [Collections.IDictionary]; $sn = ([string]$(if ($table) { $r['Serial'] } else { $r.PSObject.Properties['Serial']?.Value })).Trim().ToLowerInvariant(); if ($sn -match $none) { $sn = '' }; $id = [string]$(if ($table) { $r['PartitionKey'] } else { $r.PSObject.Properties['PartitionKey']?.Value })
        $own[$i++] = @($id, $sn); if ($id) { $times["i$id"]++ }; if ($sn) { $times["s$sn"]++ }
    }
    $i = 0
    foreach ($r in $Row) {
        $id, $sn = $own[$i++]; if (-not ($id -and $times["i$id"] -gt 1) -and -not ($sn -and $times["s$sn"] -gt 1)) { continue }
        $seen = ConvertTo-TdUtc (Get-TdProp $r 'FirstSeenUtc'); if (-not $seen) { $seen = ConvertTo-TdUtc (Get-TdProp $r 'StartedUtc') }
        $x = @{ Run = [string]$r.RowKey; At = [string]$seen; Id = $id; User = [string](Get-TdProp $r 'User'); Setup = [bool](Get-TdProp $r 'SetupUtc') }
        if ($x.Id) { if (-not $byId[$x.Id]) { $byId[$x.Id] = [Collections.Generic.List[object]]::new() }; $byId[$x.Id].Add($x) }
        if ($sn) { if (-not $bySerial[$sn]) { $bySerial[$sn] = [Collections.Generic.List[object]]::new() }; $bySerial[$sn].Add($x) }
    }
    foreach ($same in $byId.Values) { if ($same.Count -lt 2) { continue }; foreach ($a in $same) { foreach ($b in $same) { if ($b.At -gt $a.At -and ($b.Setup -or $b.User -ceq $a.User) -and $b.At -gt [string]$when[$a.Run]) { $out[$a.Run] = $b.Run; $when[$a.Run] = $b.At } } } }
    foreach ($same in $bySerial.Values) { if ($same.Count -lt 2) { continue }; foreach ($a in $same) { foreach ($b in $same) { if ($b.At -gt $a.At -and -not ($a.Id -and $a.Id -ceq $b.Id) -and $b.At -gt [string]$when[$a.Run]) { $out[$a.Run] = $b.Run; $when[$a.Run] = $b.At } } } }
    $out
}

function Get-TdOffMinutes {
    <# How long a pre-provisioned computer was switched off in its box. 0 when that is not known. #>
    param([Parameter(Mandatory)]$Run)
    [Math]::Max(0, [int]((Get-TdProp $Run 'AwayMinutes') -as [int]))
}

function Get-TdMinutes {
    <# Minutes between two times, or $null when one is missing or the answer cannot be true. Less: minutes that do not count, because the computer was switched off in its box. #>
    param([string]$From, [string]$To, [double]$Max = $script:MaxStageMinutes, [int]$Less)
    if (-not $From -or -not $To) { return $null }
    $m = ([DateTimeOffset]$To - [DateTimeOffset]$From).TotalMinutes; if ($Less -gt 0 -and $m -ge 0) { $m = [Math]::Max([double]0, $m - $Less) }
    if ($m -lt 0 -or $m -gt $Max) { return $null }
    [Math]::Round($m, 1)
}

# Where a setup stands. The live page, the Metrics numbers and the quiet alert all ask these, so they cannot disagree.
$script:TouchedMinutes = 60                   # a prepared computer that its person has gets this long, also for the alert: people switch it off before they sign in
function Test-TdPersonKnown {
    <# True when somebody signed in to the setup of this computer. An email address alone also makes it 'person'. See Update-TdRun. Account setup after it was switched on again only runs for a person. #>
    param([Parameter(Mandatory)]$Run)
    [bool]((Get-TdProp $Run 'User') -or (Get-TdProp $Run 'Provisioned') -eq 'person' -or ([int](Get-TdProp $Run 'ContinuedSeq') -and (Get-TdProp $Run 'Account') -in 'running', 'done'))
}

function Test-TdHushRight {
    <# May this setup say that it stops reporting on purpose? Only while nobody is known for it, and when the relay, by its own clock, first heard of it so many hours before the last time. 24 at least, whatever the checklist says. #>
    param([Parameter(Mandatory)]$Run, [int]$Hours = 24)
    $first = [string](ConvertTo-TdUtc (Get-TdProp $Run 'FirstSeenUtc')); $last = [string](ConvertTo-TdUtc (Get-TdProp $Run 'LastSeenUtc'))
    $first -and $last -and -not (Test-TdPersonKnown $Run) -and ([DateTimeOffset]$last - [DateTimeOffset]$first).TotalHours -ge [Math]::Max(24, $Hours)
}

function Get-TdRunFact {
    <# Check: the items from ChecksJson. Quiet: not heard from for a while. Boxed: all its apps are there and nobody has signed in yet: it is pre-provisioned and perhaps still in its box. That is no trouble.
       When it was switched on again, that only holds for an hour without news. A laptop that stands at the sign-in page still sends every few minutes, so it stays Boxed. With a known person it is a setup in progress, and gets that hour too.
       A computer that said it stops sending on purpose (QuietOnPurpose) is not Quiet but Hush, when that can be believed: see Test-TdHushRight. Lacks: and it still misses an app it needs, so somebody has to look. Wait: after how many minutes without news it is.
       Must and MustOk: the apps that decide if device setup is done, which are the required ones, or all of them when none is required. Asked for every setup every few seconds, so it goes over the list once. #>
    param([Parameter(Mandatory)]$Run, [object[]]$Check, [Parameter(Mandatory)][DateTimeOffset]$Now, [double]$QuietMinutes = $script:QuietMinutes)
    $p = $Run.PSObject.Properties; $state = [string]$p['State']?.Value; $seen = [string](ConvertTo-TdUtc $p['LastSeenUtc']?.Value)
    $answer = [string]$p['Decision']?.Value; if (-not $answer -and $p['AcceptedUtc']?.Value) { $answer = 'accepted' }      # runs from before declining
    $all = $allOk = $can = $canOk = $must = $mustOk = 0; $late = $false
    foreach ($c in $Check) {
        if (-not $c) { continue }
        $ok = [int]($c.status -eq 'ok'); $all++; $allOk += $ok; if ($c.status -eq 'late') { $late = $true }
        if ($c.PSObject.Properties['setup']?.Value -ne $false) { $can++; $canOk += $ok; if ($c.required) { $must++; $mustOk += $ok } }
    }
    if (-not $must) { $must = $can; $mustOk = $canOk }; $ready = $must -gt 0 -and $mustOk -eq $must
    # When Windows itself says how pre-provisioning went, that counts, and not what the checklist makes of it. Once the computer is back on with its person, the checklist counts again.
    $pre = Read-TdPre $(if ($state -eq 'setup' -and $p['PreJson']?.Value) { $Run }); $boxed = $state -eq 'setup' -and $(if ($pre.by -and -not $pre.back) { [bool]$pre.done } else { $ready })
    $known = $boxed -and (Test-TdPersonKnown $Run); $held = $known -or ($boxed -and ($pre.back -or [int]$p['ContinuedSeq']?.Value -or ($pre.done -and -not $pre.reseal -and $pre.boot -gt $pre.done))); $wait = if ($state -eq 'paused') { 1440 } elseif ($held) { $script:TouchedMinutes } else { $QuietMinutes }
    $quiet = [bool]$seen -and ($Now - [DateTimeOffset]$seen).TotalMinutes -gt $wait; $hush = $state -eq 'setup' -and $p['QuietOnPurpose']?.Value -and (Test-TdHushRight $Run); if ($hush) { $quiet = $false }; if ($known -or ($held -and $quiet)) { $boxed = $false }
    [pscustomobject]@{
        State = $state; Seen = $seen; Answer = $answer; All = $all; AllOk = $allOk; Late = $late; Must = $must; MustOk = $mustOk; Ready = $ready; Boxed = $boxed; PreFailed = [bool]$pre.failed; PreWhy = [string]$pre.why
        Quiet = $quiet; Hush = [bool]$hush; Lacks = $hush -and $must -gt 0 -and -not $ready; Wait = $wait; Done = $state -eq 'completed' -and [bool](Test-TdRunDone $Run); Rough = $state -eq 'completed' -and $p['Finish']?.Value -eq 'problems'          # finished with problems, until everything is right
    }
}

function Get-TdRunStatus {
    <# One word: progress, late, quiet, paused, ready (pre-provisioned, and nobody signed in yet), failed, finished or replaced. Every row, counter, tab, bar and sentence goes by this word and by nothing else. A declined policy is still in progress: the person is asked again. See Test-TdNeedsAttention. #>
    param([Parameter(Mandatory)]$Fact, [bool]$Replaced)
    if ($Replaced) { return 'replaced' }
    if ($Fact.State -eq 'failed') { return 'failed' }
    if ($Fact.PreFailed) { return 'failed' }
    if ($Fact.Done) { return 'finished' }
    if ($Fact.State -eq 'overdue' -and -not $Fact.Quiet) { return 'late' }
    if ($Fact.State -eq 'completed' -and $Fact.Answer -eq 'declined') { return 'progress' }
    if ($Fact.Boxed) { return 'ready' }
    if ($Fact.Quiet -or $Fact.Lacks) { return 'quiet' }          # Lacks: the page says that it stopped on purpose
    if ($Fact.Late -and $Fact.State -ne 'completed') { return 'late' }
    if ($Fact.State -eq 'paused') { 'paused' } else { 'progress' }
}

function Test-TdNeedsAttention { param([Parameter(Mandatory)]$Fact, [Parameter(Mandatory)][string]$Status) $Status -in 'late', 'quiet', 'failed' -or ($Status -eq 'progress' -and $Fact.Answer -eq 'declined') -or ($Status -eq 'finished' -and $Fact.Rough) }          # finished with problems counts here, and never under finished

function Get-TdRunStage {
    <# The stage a setup is in, and how far it is on the whole way, in percent. Only the stages this company uses count. The same steps as journey on the live page.
       After a red screen it is the stage Windows named, and not further, also when the apps went on after it: the apps when they are the only step in the reason, otherwise device setup. With two steps, the page would show the first one as done. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)]$Fact, [bool]$HasPolicy = $true)
    if ($Fact.Done) { return [pscustomobject]@{ Name = 'Finished'; Percent = 100 } }
    $p = $Run.PSObject.Properties; $desk = $Fact.State -ne 'setup'; $done = $Fact.State -eq 'completed'; $setup = [bool]$p['SetupUtc']?.Value; $account = $p['Account']?.Value
    # Goes over the stages in order and stops at the first one that is not passed. Half of it counts as done when nobody can tell.
    $count = 1; $at = ''; $part = 0.5; $before = 0
    $red = if ($Fact.PreFailed) { if ($Fact.Must -and $Fact.PreWhy -match $(if ($Fact.PreWhy -match ' failed at ') { ' failed at the apps(?=,| \(|\z)' } else { '\bapps?\b' })) { 'Apps' } else { 'Device setup' } }
    if ($setup) { if (-not $at -and $(if ($red) { $red -eq 'Device setup' } else { -not ($desk -or $Fact.MustOk) })) { $at = 'Device setup'; $before = $count }; $count++ }
    if ($Fact.Must) { if (-not $at -and ($red -or -not ($desk -or $Fact.Ready))) { $at = 'Apps'; $before = $count; $part = $Fact.MustOk / $Fact.Must }; $count++ }
    if ($account) { if (-not $at -and -not ($desk -or $account -eq 'done')) { $at = 'Account setup'; $before = $count }; $count++ }
    elseif ($null -ne $account -and $setup) { if (-not $at -and -not ($desk -or $Fact.Ready -or -not $Fact.Must)) { $at = 'Account setup'; $before = $count }; $count++ }      # many companies skip it. A run from before this was kept has no such stage
    if (-not $at -and -not $desk) { $at = 'Desktop'; $before = $count }; $count++
    if ($Fact.All) { if (-not $at -and -not $done) { $at = 'Checklist'; $before = $count; $part = $Fact.AllOk / $Fact.All }; $count++ }
    if ($HasPolicy -or $Fact.Answer) { if (-not $at) { $at = 'Policy'; $before = $count }; $count++ }
    if (-not $at) { $at = 'Finished'; $before = $count }; $count++
    if ($at -in 'Apps', 'Checklist') { $part = [Math]::Max(0.12, [Math]::Min(0.92, $part)) }
    [pscustomobject]@{ Name = $at; Percent = [Math]::Min(99, [int][Math]::Floor(100 * ($before + $part) / $count)) }
}

function Get-TdRunTime {
    <# When a setup began and ended, on the relay's clock. Ended is empty while it goes on. Began and Ended: what was kept while the events came in, corrected for a wrong clock on the computer.
       A row from before that only has the computer's own times. One the relay knows is impossible is not used: it first heard of this setup at FirstSeenUtc. The hour is for a first report that came late. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)]$Fact, $Began, $Ended)
    $p = $Run.PSObject.Properties; $first = [string](ConvertTo-TdUtc $p['FirstSeenUtc']?.Value); $low = if ($first) { ([DateTimeOffset]$first).AddHours(-1).UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ') } else { '' }; $pre = Read-TdPre $Run
    if ($first -and $pre.start) { $low = ([DateTimeOffset]$first).AddMinutes(-60 - $script:MaxEarlyMinutes).UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ') }          # Windows began before Touchdown was there
    $from = [string](ConvertTo-TdUtc $Began); if (-not $from) { $from = [string](ConvertTo-TdUtc $p['StartedUtc']?.Value) }
    if ($first -and ($from -lt $low -or $from -gt $first)) { $from = $first }
    $to = ''
    if ($Fact.State -eq 'completed' -or $Fact.State -eq 'failed') {
        $to = [string](ConvertTo-TdUtc $Ended); if (-not $to) { $to = [string](ConvertTo-TdUtc $p['FinishedUtc']?.Value) }
        if (-not $to -or $to -gt $Fact.Seen -or ($low -and $to -lt $low) -or $to -lt $from) { $to = $Fact.Seen }
    }
    elseif ($Fact.PreFailed) { $to = [string]$pre.failed; if ($to -gt $Fact.Seen -or $to -lt $from) { $to = $Fact.Seen } }          # the clock stops at the red screen
    [pscustomobject]@{ Began = $from; Ended = $to }
}

function Get-TdStageTime {
    <# When each stage began, on the relay's clock: the same times as the Metrics numbers. Started and Finished are on the run already. Time: the answer of Get-TdRunTime.
       Only what is known. A time from before this setup began, for example of a try before a red screen, is left out, and so is one that lies after the last report. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)]$Fact, [Parameter(Mandatory)]$Time)
    $t = (Read-TdStats $Run).times; $out = [ordered]@{}
    $from = [ordered]@{
        'Device setup' = $(if ($t['setup']) { $t['setup'] } else { $t['screen'] }); 'Apps' = $t['apps']; 'Account setup' = $t['account']
        'Desktop' = $(if ($t['accountEnd']) { $t['accountEnd'] } elseif (-not $t['account']) { $t['device'] }); 'Checklist' = $t['desk']; 'Policy' = $t['done']
    }
    foreach ($k in $from.Keys) { $at = [string](ConvertTo-TdUtc $from[$k]); if ($at -and $at -ge $Time.Began -and (-not $Fact.Seen -or $at -le $Fact.Seen)) { $out[$k] = $at } }
    $out
}

function ConvertTo-TdMetric {
    <# One run as plain facts, or nothing while it is still going well. Everything here comes from the row. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][DateTimeOffset]$Now, [bool]$HasPolicy = $true)
    $get = { param($n) [string](Get-TdProp $Run $n) }; $utc = { param($n) [string](ConvertTo-TdUtc (Get-TdProp $Run $n)) }
    $seen = & $utc 'LastSeenUtc'; if (-not $seen) { return }
    $stats = Read-TdStats $Run; $t = $stats.times; $checks = @((& $get 'ChecksJson') | ConvertFrom-Json -DateKind String)
    $fact = Get-TdRunFact -Run $Run -Check $checks -Now $Now; $state = $fact.State; $done = $state -eq 'completed'; $answer = $fact.Answer; $quiet = $fact.Quiet; $boxed = $fact.Boxed

    # What went wrong. An app that failed is not also called late.
    $issues = [Collections.Generic.List[string]]::new(); $failed = @($stats.apps.Keys | Where-Object { $stats.apps[$_].f }); $bare = @($failed | ForEach-Object { Get-TdBareName $_ })
    foreach ($a in $failed) { $issues.Add("$a did not install") }
    foreach ($c in $checks) { if (($c.status -eq 'late' -or $c.id -in $stats.late) -and (Get-TdBareName $c.name) -notin $bare) { $issues.Add("$($c.name) took too long") } }
    if ($state -eq 'failed') { $issues.Add('Setup failed') } elseif ($state -eq 'overdue' -or $stats.bad.Count) { $issues.Add('Running late') }
    elseif ($fact.PreFailed) { $issues.Add('Pre-provisioning failed') }
    if ($state -in 'setup', 'active', 'paused', 'overdue' -and $quiet -and -not $boxed -and -not $fact.PreFailed) { $issues.Add('No contact') }
    elseif ($fact.Lacks -and -not $boxed -and -not $fact.PreFailed) { $issues.Add('Stopped reporting before its apps were there') }
    if ($answer -eq 'declined') { $issues.Add('Policy declined') } elseif ($done -and $HasPolicy -and -not $answer -and $quiet -and -not $fact.Done) { $issues.Add('Policy was not answered') }
    if ($done -and (& $get 'Account') -eq 'running') { $issues.Add('Account setup did not finish') }
    if (-not $done -and ($boxed -or -not $issues.Count)) { return }          # still going, or waiting for its person

    # The relay's own clock says how long it can have taken at most. The hour is for a report that came late.
    $first = & $utc 'FirstSeenUtc'; $max = $script:MaxStageMinutes; if ($first) { $max = [Math]::Min($max, 60 + $(if ((Read-TdPre $Run).start) { $script:MaxEarlyMinutes } else { 0 }) + ([DateTimeOffset]$seen - [DateTimeOffset]$first).TotalMinutes) }
    $off = Get-TdOffMinutes $Run
    $total = if (-not $done) { $null } elseif ($t['start'] -and $t['done']) { Get-TdMinutes $t['start'] $t['done'] $max $off } else { Get-TdMinutes (& $utc 'StartedUtc') (& $utc 'FinishedUtc') $max $off }
    $stage = @(
        Get-TdMinutes $t['setup'] $(if ($t['apps']) { $t['apps'] } else { $t['device'] }) $max
        Get-TdMinutes $t['apps'] $t['device'] $max
        Get-TdMinutes $t['account'] $(if ($t['accountEnd']) { $t['accountEnd'] } else { $t['desk'] }) $max
        $(if ($t['accountEnd']) { Get-TdMinutes $t['accountEnd'] $t['desk'] $max } elseif (-not $t['account']) { Get-TdMinutes $t['device'] $t['desk'] $max $off })
        # Rows from before these times were kept still know when the last two parts were, on the computer's own clock.
        $(if ($t['desk'] -and $t['done']) { Get-TdMinutes $t['desk'] $t['done'] $max } elseif ($done) { Get-TdMinutes (& $utc 'SignedInUtc') (& $utc 'FinishedUtc') $max })
        $(if ($t['done'] -and $t['answer']) { Get-TdMinutes $t['done'] $t['answer'] $max } elseif ($done -and $answer -eq 'accepted' -and -not [int](Get-TdProp $Run 'DeclineCount')) { Get-TdMinutes (& $utc 'FinishedUtc') (& $utc 'AcceptedUtc') $max })
    )
    # The day it counts for: when it was done, or when it was last heard from.
    $when = if ($done) { (Get-TdRunTime -Run $Run -Fact $fact -Ended $t['done']).Ended } else { $seen }
    $aj = & $get 'AboutJson'; $about = if ($aj) { $aj | ConvertFrom-Json -DateKind String }
    [pscustomobject]@{
        When = [DateTimeOffset]$when; Site = Get-TdSite $Run; Maker = Limit-TdText (Get-TdProp $about 'manufacturer') 60; Model = Limit-TdText (Get-TdProp $about 'model') 80
        Down = $stats.net.d; Up = $stats.net.u; Done = $done; Problems = $fact.Done -and (Get-TdProp $Run 'Finish') -eq 'problems'; Minutes = $total; Stage = $stage; Answer = $(if ($answer -eq 'accepted') { 'a' } elseif ($answer -eq 'declined') { 'd' } elseif ($done -and $HasPolicy) { 'n' } else { '' })
        Issues = @($issues | Select-Object -Unique)
        Apps = @(foreach ($n in $stats.apps.Keys) { $a = $stats.apps[$n]; if ($null -ne $a.s -or $a.f) { [pscustomobject]@{ Name = $n; Minutes = $(if ($null -ne $a.s) { [Math]::Round($a.s / 60, 1) }); Failed = $a.f } } })
    }
}

# ---------------------------------------------------------------- the answer
function Get-TdMetricRow {
    <# Only the small columns. The filter goes by the relay's own clock. #>
    param([Parameter(Mandatory)][int]$Days)
    Get-TdLiveRow -Days $Days -Select '$select=PartitionKey,RowKey,Serial,User,State,StartedUtc,FinishedUtc,LastSeenUtc,FirstSeenUtc,SetupUtc,SignedInUtc,DoneSeq,Finish,ChecksJson,AcceptedUtc,DeclineCount,Decision,AboutJson,Account,StatsJson,GroupTag,ImagedAt,Provisioned,ContinuedSeq,QuietOnPurpose,AwayMinutes,PreJson,Timestamp'
}

function Get-TdMetricFact {
    <# The same as ConvertTo-TdMetric, which is the slow part, but a row that did not change is only worked out once. Known: what was worked out before, by RowKey.
       For a while after its last report time alone can still change the facts ("No contact"), so until then a row is worked out every time. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][hashtable]$Known, [Parameter(Mandatory)][DateTimeOffset]$Now, [bool]$HasPolicy)
    $id = [string]$Run.RowKey; $mark = "$(Get-TdRowMark $Run)|$HasPolicy"; $one = $Known[$id]
    if (-not $one -or $one.Mark -cne $mark -or -not ($one.Settled -or $one.At -eq $Now)) {
        $seen = [string](ConvertTo-TdUtc (Get-TdProp $Run 'LastSeenUtc')); $wait = if ([string](Get-TdProp $Run 'State') -eq 'paused') { 1440 } else { [Math]::Max($script:QuietMinutes, $script:TouchedMinutes) }          # the longest wait of Get-TdRunFact
        $one = @{ Fact = (ConvertTo-TdMetric -Run $Run -Now $Now -HasPolicy $HasPolicy); Mark = $mark; At = $Now; Settled = $seen -and ($Now - [DateTimeOffset]$seen).TotalMinutes -gt $wait }; $Known[$id] = $one
    }
    $one.Fact
}

function New-TdMetrics {
    <# Pure: rows in, the answer out. Names of sites, makers, models, apps and issues are said once, and each line has their numbers.
       Before: the rows go back twice as far, and the answer also has the totals of the period just before, for all sites and for each site by its number (-1 has none). Left out when there was nothing then.
       Known: the facts of rows that were read before, see Get-TdMetricFact. #>
    param([object[]]$Row, [Parameter(Mandatory)][int]$Days, [Parameter(Mandatory)][DateTimeOffset]$Now, [bool]$HasPolicy = $true, [switch]$Before, [hashtable]$Known = @{})
    $rows = @($Row | Where-Object { $_ }); $gone = Find-TdReplaced $rows; $zone = Get-TdReportZone; $since = $Now.AddDays(-$Days); $today = [TimeZoneInfo]::ConvertTime($Now, $zone).Date
    $lists = @{}; foreach ($n in 'sites', 'makers', 'models', 'apps', 'issues') { $lists[$n] = [Collections.Generic.Dictionary[string, int]]::new([StringComparer]::OrdinalIgnoreCase) }
    $no = { param($List, $Text) if (-not $Text) { return -1 }; $d = $lists[$List]; if (-not $d.ContainsKey($Text)) { $d[$Text] = $d.Count }; $d[$Text] }
    $old = 0; $earlier = [Collections.Generic.List[object]]::new(); $lines = @(foreach ($r in $rows) {
        try {
            if ($gone.Contains([string]$r.RowKey)) { if (-not $Before -or (ConvertTo-TdUtc $r.LastSeenUtc) -ge $since.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ')) { $old++ }; continue }
            $m = Get-TdMetricFact $r $Known $Now $HasPolicy; if (-not $m) { continue }
            if ($m.When -lt $since) { if ($Before -and $m.When -ge $since.AddDays(-$Days)) { $earlier.Add($m) }; continue }
            [ordered]@{
                day = [int]($today - [TimeZoneInfo]::ConvertTime($m.When, $zone).Date).TotalDays; done = [int]$m.Done; problems = [int]$m.Problems; site = (& $no 'sites' $m.Site); maker = (& $no 'makers' $m.Maker); model = (& $no 'models' $m.Model)
                min = $m.Minutes; down = $m.Down; up = $m.Up; stages = $m.Stage; answer = $m.Answer; issues = @($m.Issues | ForEach-Object { & $no 'issues' $_ }); apps = @($m.Apps | ForEach-Object { , @((& $no 'apps' $_.Name), $_.Minutes, [int]$_.Failed) })
            }
        } catch { Write-Warning "Run $(Get-TdProp $r 'RowKey') could not be read for the metrics: $($_.Exception.Message)" }
    })
    $out = [ordered]@{ days = $Days; today = $today.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture); policy = $HasPolicy; replaced = $old; stages = $script:Stages }
    foreach ($n in 'sites', 'makers', 'models', 'apps', 'issues') { $out[$n] = @($lists[$n].Keys) }
    if ($earlier.Count) {
        $sum = { param($List) $done = @($List | Where-Object Done); [ordered]@{ all = @($List).Count; finished = $done.Count; problems = @($done | Where-Object Problems).Count; minutes = (Get-TdMiddle @($done.Minutes)); average = $(if (($t = @($done.Minutes | Where-Object { $null -ne $_ })).Count) { [Math]::Round(($t | Measure-Object -Average).Average, 1) }); fine = @($done | Where-Object { -not $_.Issues.Count }).Count } }
        $out.before = & $sum $earlier; $out.before.sites = [ordered]@{}
        # A site that only had setups back then is not in the list of this period, and nobody can pick it.
        foreach ($g in $earlier | Group-Object Site) { $n = if ($g.Name) { if ($lists['sites'].ContainsKey($g.Name)) { $lists['sites'][$g.Name] } else { continue } } else { -1 }; $out.before.sites["$n"] = & $sum $g.Group }
    }
    $out.setups = @($lines | Sort-Object { $_.day }, { $_.model }, { $_.min })          # not in the order of the table, which follows the device IDs
    $out
}

function New-TdMetricsSet {
    <# The answers for 1, 7 and 30 days, made together: the table is read once, so another period costs nobody a wait. Only: one period, for somebody who waits. Known: see Get-TdMetricFact. Rows that are gone are forgotten. #>
    param([hashtable]$Known = @{}, [int]$Only)
    $now = [DateTimeOffset]::UtcNow; $policy = Test-TdHasPolicy; $kept = @{}; $text = @{}
    $rows = @(foreach ($r in Get-TdMetricRow $(if ($Only) { [Math]::Min(30, 2 * $Only) } else { 30 })) { if ($r) { $id = [string]$r.RowKey; if ($Known[$id]) { $kept[$id] = $Known[$id] }; @{ Row = $r; Seen = [string](ConvertTo-TdUtc $r.LastSeenUtc) } } })
    foreach ($days in $(if ($Only) { $Only } else { 1, 7, 30 })) {
        # The period before can only be compared when those rows are still there.
        $twice = 2 * $days; $before = $twice -le 30 -and $twice -le (Get-TdRunDays); $from = $now.UtcDateTime.AddDays(-$(if ($before) { $twice } else { $days })).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $text[$days] = ConvertTo-Json (New-TdMetrics -Row @(foreach ($x in $rows) { if ($x.Seen -ge $from) { $x.Row } }) -Days $days -Now $now -HasPolicy $policy -Before:$before -Known $kept) -Depth 8 -Compress
    }
    @{ Text = $text; Known = $kept }
}

function Test-TdMetricsReady {
    <# True when nobody has to make the numbers now: they are new enough, or somebody is making them. #>
    param([Parameter(Mandatory)][double]$Seconds)
    $store = Get-TdStore 'Metrics'; $now = [DateTime]::UtcNow
    ($store.Data -and ($now - $store.Data.FromUtc).TotalSeconds -le $Seconds) -or ($store.Gate.CurrentCount -eq 0 -and $store['MakingUtc'] -and ($now - $store.MakingUtc).TotalSeconds -le $script:StuckSeconds)
}

function Get-TdMetricsData {
    <# The numbers of all three periods. Everyone who may see the page gets the same, so they share them: all PowerShell workers of this process, see Get-TdStore.
       Without New the last ones are given at once, whatever their age up to MetricsLastHours. The page says how old they are, and asks again with New. Only that second question makes new ones, and the first visit after a start. So nothing is made while nobody looks.
       That first visit waits, so it gets its own period alone, which is less work. The page then has the rest made with ready=1. #>
    param([Parameter(Mandatory)][int]$Days, [switch]$New)
    $all = Get-TdStore 'Metrics'; $one = Get-TdStore 'Metrics.First'; $last = $all.Data
    if ($last -and ([DateTime]::UtcNow - $last.FromUtc).TotalHours -le $script:MetricsLastHours -and (-not $New -or (Test-TdMetricsReady $script:SharedSeconds))) { return $last }
    if (-not $last -and -not $New -and $all.Gate.CurrentCount) {
        $first = Get-TdSharedList 'Metrics.First' $script:SharedSeconds { New-TdMetricsSet -Only $Days }; if ($first.Text.ContainsKey($Days)) { return $first }          # somebody else was first, with another period
    }
    Get-TdSharedList 'Metrics' $script:SharedSeconds { $l = $all.Data ?? $one.Data; $set = New-TdMetricsSet -Known $(if ($l) { $l.Known } else { @{} }); $one.Data = $null; $set }
}

function Initialize-TdMetrics {
    <# Makes the numbers ahead of time, when somebody has opened another page or a display needs them. Seconds: not when the last ones are newer than this. False: not now, because the list of Live is still being filled and comes first. #>
    param([double]$Seconds = $script:MetricsAheadSeconds)
    if (Test-TdMetricsReady $Seconds) { return $true }
    foreach ($r in 'admin', 'viewer') { $s = Get-TdLiveStore $r; if ($s.Data ? $s.Data['Todo'].Count : $s.Gate.CurrentCount -eq 0) { return $false } }
    [void](Get-TdMetricsData 7 -New); $true
}

function Get-TdMetricsText {
    <# What /metrics/data answers. ageMs: how long ago the table was read for it, by the clock of the server alone, so the page can say the time. part: the other periods are not made yet. #>
    param([Parameter(Mandatory)][ValidateSet(1, 7, 30)][int]$Days, [switch]$New)
    $d = Get-TdMetricsData $Days -New:$New; '{"ageMs":' + [long][Math]::Max([double]0, ([DateTime]::UtcNow - $d.FromUtc).TotalMilliseconds) + $(if ($d.Text.Count -lt 3) { ',"part":true' }) + ',' + $d.Text[$Days].Substring(1)
}

function Get-TdMiddle {
    <# The middle value, or $null without any. One setup that took all night does not change it. #>
    param([object[]]$Value)
    $v = @($Value | Where-Object { $null -ne $_ } | Sort-Object); if (-not $v.Count) { return $null }
    $h = [Math]::Floor($v.Count / 2); if ($v.Count % 2) { $v[$h] } else { [Math]::Round(($v[$h - 1] + $v[$h]) / 2, 1) }
}

# ---------------------------------------------------------------- digital signage
function Get-TdPlainName {
    <# A name in small letters without accents, to compare it. Twice when there are two ways to write it, such as muller and mueller. #>
    param([string]$Text)
    $low = $Text.Normalize([Text.NormalizationForm]::FormC).ToLowerInvariant(); $long = $low -creplace '\u00e4', 'ae' -creplace '[\u00f6\u00f8]', 'oe' -creplace '\u00fc', 'ue' -creplace '\u00e5', 'aa'
    foreach ($x in @($low, $long) | Select-Object -Unique) { ($x -creplace '\u00df', 'ss' -creplace '\u00e6', 'ae' -creplace '\u0153', 'oe' -creplace '\u00f8', 'o' -creplace '\u0142', 'l' -creplace '[\u0111\u00f0]', 'd' -creplace '\u00fe', 'th' -creplace '\u0131', 'i').Normalize([Text.NormalizationForm]::FormD) -creplace '\p{M}' }
}

function Get-TdWallName {
    <# A computer name or a serial number as a screen without a sign-in may show it, or '' when it may not.
       Only letters, digits and a few signs, so never an address. Person: the user name and the email address of this setup. It is not shown when it has the user name in it, or one part of it (pat.smith: SMITH-LT), with or without accents.
       A short name or part only counts when it stands apart (PAT-LAPTOP), because three letters are in many words. Nobody can see here that a nickname or initials are a person, or anything while no user is known. #>
    param([string]$Text, [string[]]$Person)
    $t = Limit-TdText $Text 120; if ($t -notmatch '\A[\p{L}\p{M}\p{N} ._/#()+-]+\z') { return '' }
    $there = @(foreach ($x in Get-TdPlainName $t) { @{ Bare = $x -replace '[^\p{L}\p{N}]'; Parts = @($x -split '[^\p{L}\p{N}]+') + @($x -split '[^\p{L}]+') | Where-Object { $_ }; Last = ($x -split '[^\p{L}]+')[-1] } }); if (-not $there[0].Bare) { return '' }
    foreach ($p in $Person) {
        $p = Limit-TdText $p 320; if (-not $p) { continue }
        $local = ((($p -split '\\')[-1]) -split '@')[0] -creplace '(?<=\p{Ll})(?=\p{Lu})', '.'; $all = (Get-TdPlainName $p) -replace '[^\p{L}\p{N}]'
        foreach ($x in Get-TdPlainName $local) {
            $who = $x -replace '[^\p{L}\p{N}]'; if (-not $who) { continue }; $parts = @($x -split '[^\p{L}]+' | Where-Object Length -ge 2) + $who
            foreach ($i in $there) {
                if ($i.Bare -in $all -or $i.Bare -eq $who -or ($i.Bare.Length -ge 12 -and $who.StartsWith($i.Bare, [StringComparison]::Ordinal))) { return '' }
                foreach ($w in $parts) { if ($w -in $i.Parts -or ($w.Length -ge 4 -and ($i.Bare.Contains($w) -or ($t.Length -ge 15 -and $i.Last.Length -ge 4 -and $w.StartsWith($i.Last, [StringComparison]::Ordinal))))) { return '' } }          # a computer name stops after 15 characters
            }
        }
    }
    if ($t.Length -gt 24) { [char]0x2026 + $t.Substring($t.Length - 20) } else { $t }          # the long number of a virtual machine. Its end is what differs
}

function Get-TdWallSince {
    <# Since when a setup is in trouble, or '' when nobody wrote that down. Never a guess, because the sentence on digital signage counts what happened in the last hours.
       failed: the red screen, or the end of the setup. quiet: the last report. late: when the first item on the checklist that is late now became late. A setup that is only overdue has no time. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)]$Fact, [Parameter(Mandatory)][string]$Status, [object[]]$Check, [string]$Began)
    $at = switch ($Status) {
        'quiet' { return $Fact.Seen }
        'failed' { if ($Fact.State -eq 'failed') { Get-TdProp $Run 'EndedUtc' } else { (Read-TdPre $Run).failed } }
        'late' { $Check | Where-Object { $_ -and $_.status -eq 'late' } | ForEach-Object { [string](ConvertTo-TdUtc (Get-TdProp $_ 'timeUtc')) } | Where-Object { $_ } | Sort-Object | Select-Object -First 1 }
    }
    $at = [string](ConvertTo-TdUtc $at); if (-not $at -or -not $Fact.Seen -or $at -lt $Began) { return '' }
    if ($at -le $Fact.Seen) { $at } elseif (([DateTimeOffset]$at - [DateTimeOffset]$Fact.Seen).TotalMinutes -le 5) { $Fact.Seen } else { '' }          # a clock that is a little ahead. Further off, the time says nothing
}

function ConvertTo-TdWallFact {
    <# What digital signage needs of one setup. The list behind Live keeps this next to each setup, so digital signage does not have to read and work it out again. $null when it cannot be counted.
       Nothing about a person. Name and Serial are safe to show already: see Get-TdWallName. Only the time of day is left for later.
       Declined is not for a TV. Plain is: the same setup, worked out as if nobody had answered the policy yet, so a screen without a sign-in cannot tell the two apart, whatever happens later. Empty when there is no answer, and when it is finished. See Get-TdWallBoard. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][DateTimeOffset]$Now, [bool]$HasPolicy = $true)
    try {
        $r = $Run; $checks = @([string](Get-TdProp $r 'ChecksJson') | ConvertFrom-Json -DateKind String); $f = Get-TdRunFact -Run $r -Check $checks -Now $Now; $status = Get-TdRunStatus -Fact $f; $m = $ended = $null
        $t = Get-TdRunTime -Run $r -Fact $f -Began (Get-TdProp $r 'BeganUtc') -Ended (Get-TdProp $r 'EndedUtc'); $stage = Get-TdRunStage -Run $r -Fact $f -HasPolicy $HasPolicy; $help = Test-TdNeedsAttention $f $status; $prep = $status -eq 'ready'; $done = [string](ConvertTo-TdUtc (Get-TdProp $r 'ProvisionedUtc'))
        $is = if ($status -eq 'finished') {
            $m = Get-TdMinutes $t.Began $t.Ended -Less (Get-TdOffMinutes $r); if ($t.Ended) { $ended = [DateTimeOffset]$t.Ended }
            if ($help) { 'needsAttention' } else { 'finished' }
        } elseif ($help) { 'needsAttention' } elseif ($prep) { 'preProvisioned' } else { 'inProgress' }
        $who = @([string](Get-TdProp $r 'User'); if ([string](Get-TdProp $r 'AboutJson') -match '"email":\s*"([^"]+)"') { $Matches[1] })
        $plain = if ($f.Answer -and -not $f.Done) { $x = $r | Select-Object *; foreach ($n in 'Decision', 'AcceptedUtc', 'DeclinedUtc', 'DeclineCount') { $x | Add-Member $n '' -Force }; $x = ConvertTo-TdWallFact $x $Now $HasPolicy; if (-not $x) { return }; $x }
        # For the widgets that count. Names of apps and items, never of a person. See Get-TdSignTotal in Touchdown.Signage.ps1.
        $doing = [string](Get-TdProp $r 'NowJson'); $apps = @(if ($status -ne 'finished' -and $doing.Contains('"installing"')) { foreach ($d in ($doing | ConvertFrom-Json -DateKind String).doing) { if ($d.what -eq 'installing') { Limit-TdText $d.name 80 } } })
        [pscustomobject]@{
            Apps = $apps; Scripts = $(if ($doing -match '"scripts":\{"done":(\d{1,4}),"total":(\d{1,4})\}') { , @([int]$Matches[1], [int]$Matches[2]) }); Windows = $(if ([string](Get-TdProp $r 'AboutJson') -match '"windows":\s*"([^"\\]{1,60})"') { $Matches[1] })
            Items = @(if ($status -eq 'finished') { foreach ($c in $checks) { if ($c.name) { [pscustomobject]@{ Name = Limit-TdText $c.name 80; Ok = $c.status -eq 'ok' } } } })
            Is = $is; Wait = $f.Wait; Minutes = $m; Ended = $ended; Stage = $stage.Name; Tag = ([string](Get-TdProp $r 'GroupTag')).Trim()
            Status = $status; Declined = $help -and $status -eq 'progress'; Pre = if ($status -eq 'failed') { $f.State -ne 'failed' } else { $prep }; Problems = $status -eq 'finished' -and $f.Rough; Percent = $stage.Percent
            # How long it takes: the same rule as endOf on the live page. The clock stands still in the box, and stops at the end or at the last report.
            Began = $t.Began; Until = if ($prep -and $done -ge $t.Began) { $done } elseif ($t.Ended) { $t.Ended } elseif ($status -in 'quiet', 'failed') { $f.Seen } else { '' }; Off = Get-TdOffMinutes $r
            Since = if ($status -in 'failed', 'quiet', 'late') { Get-TdWallSince -Run $r -Fact $f -Status $status -Check $checks -Began $t.Began } elseif ($prep) { $done } elseif ($status -eq 'finished') { $t.Ended } else { '' }
            Name = Get-TdWallName (Get-TdProp $r 'DeviceName') $who; Serial = $(if (([string](Get-TdProp $r 'Serial')).Trim() -match $script:NoSerial) { '' } else { Get-TdWallName (Get-TdProp $r 'Serial') $who }); Plain = $plain
        }
    } catch { Write-Warning "Setup $($r.RowKey) could not be read for the totals ($($_.Exception.GetType().Name))." -WarningAction Continue }
}

function Get-TdWallTotal {
    <# What a TV from before the lines for each computer still gets, word for word. An update never shows more on a TV than its admin chose.
       Rows in, only totals out, for a screen that visitors can see. The answer is written out here field by field. Nothing from a row goes in it as text, with one exception:
       a group tag that at least 3 computers have. A tag with fewer, an approximate place and no tag at all are counted under Other, so nobody can be found by a rare one.
       Fact: the answers of ConvertTo-TdWallFact instead of rows, without setups that were replaced. #>
    param([object[]]$Row, [Parameter(Mandatory)][DateTimeOffset]$Now, [bool]$HasPolicy = $true, [object[]]$Fact)
    if ($Row) { $rows = @($Row | Where-Object { $_ }); $gone = Find-TdReplaced $rows; $Fact = @(foreach ($r in $rows) { if (-not $gone.Contains([string]$r.RowKey)) { ConvertTo-TdWallFact $r $Now $HasPolicy } }) }
    $zone = Get-TdReportZone; $today = [TimeZoneInfo]::ConvertTime($Now, $zone).Date
    $go = $help = $done = $box = 0; $took = [Collections.Generic.List[double]]::new(); $sites = @{}
    $stages = [ordered]@{}; foreach ($n in $script:StageNames) { $stages[$n] = 0 }
    foreach ($f in $Fact) {
        if (-not $f) { continue }; $kind = ''
        switch ($f.Is) {
            'finished' { if ($null -ne $f.Minutes) { $took.Add($f.Minutes) }; if ($null -ne $f.Ended -and [TimeZoneInfo]::ConvertTime($f.Ended, $zone).Date -eq $today) { $done++; $kind = 'finishedToday' } }
            'needsAttention' { $help++; $kind = $_ }
            'preProvisioned' { $box++ }
            default { $go++; $kind = $_; $stages[$f.Stage]++ }
        }
        if (-not $sites.ContainsKey($f.Tag)) { $sites[$f.Tag] = @{ all = 0; inProgress = 0; needsAttention = 0; finishedToday = 0 } }      # upper and lower case are the same
        $sites[$f.Tag].all++; if ($kind) { $sites[$f.Tag][$kind]++ }
    }
    $line = { param($Name, $From) [ordered]@{ name = $Name; inProgress = [int]$From.inProgress; needsAttention = [int]$From.needsAttention; finishedToday = [int]$From.finishedToday } }
    $other = @{ inProgress = 0; needsAttention = 0; finishedToday = 0 }; $named = [Collections.Generic.List[object]]::new()
    foreach ($tag in $sites.Keys | Sort-Object) {
        $s = $sites[$tag]; if ($tag -and $tag -notmatch '[@,]' -and $s.all -ge $script:FewComputers) { $named.Add((& $line (Limit-TdText $tag 40) $s)); continue }
        foreach ($k in @($other.Keys)) { $other[$k] += $s[$k] }
    }
    if ($other.inProgress + $other.needsAttention + $other.finishedToday) { $named.Add((& $line 'Other' $other)) }
    [ordered]@{
        inProgress = $go; needsAttention = $help; finishedToday = $done; preProvisioned = $box
        typicalMinutes = $(if ($took.Count -ge $script:FewComputers) { [int][Math]::Round((Get-TdMiddle @($took))) }); typicalFrom = $(if ($took.Count -ge $script:FewComputers) { $took.Count } else { 0 })
        stages = @(foreach ($n in $stages.Keys) { [ordered]@{ name = $n; count = $stages[$n] } }); sites = @($named)
    }
}

function Get-TdWallPattern {
    <# The one sentence at the top: several computers with the same trouble, or $null. Only facts go out, and the page has the words.
       Line: What (failed, quiet or late), At (the stage, or 'pre'), Since and Site. Each computer once, because setups that were replaced are not in the list.
       Said from 3 computers on, of the last 2 hours. In this order, and only the first: failed at the same step (pre-provisioning is one step), no contact, late at the same step. The largest group, then the newest.
       A site is named when at least 3 of them and at least half of them are there. What has no time of its own does not count. #>
    param([object[]]$Line, [Parameter(Mandatory)][DateTimeOffset]$Now)
    $to = $Now.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ'); $from = $Now.AddHours(-$script:PatternHours).UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ'); $near = @($Line | Where-Object { $_ -and $_.Since -and $_.Since -ge $from -and $_.Since -le $to })
    foreach ($what in 'failed', 'quiet', 'late') {
        $best = $near | Where-Object What -eq $what | Group-Object At | Where-Object Count -ge $script:FewComputers | Sort-Object Count, { ($_.Group.Since | Sort-Object)[-1] } -Descending | Select-Object -First 1; if (-not $best) { continue }
        $there = $best.Group | Where-Object Site | Group-Object Site | Sort-Object Count -Descending | Select-Object -First 1; $named = $there -and $there.Count -ge $script:FewComputers -and 2 * $there.Count -ge $best.Count
        return [ordered]@{ what = $what; at = $best.Name; count = $best.Count; hours = $script:PatternHours; site = $(if ($named) { $there.Group[0].Site } else { '' }); atSite = $(if ($named) { $there.Count } else { 0 }) }
    }
}

function Get-TdWallBoard {
    <# Digital signage: four counters, the sentence, and a line for each computer. Every line is written out here from a list of allowed fields, so something new on a setup never reaches a TV by itself.
       Fact: the answers of ConvertTo-TdWallFact, without setups that were replaced. Show: names, serials, or counts for no lines at all. Names: whether sites are named. Site: only the setups with this group tag.
       SignedIn: for /wall, behind the Microsoft sign-in. Only there a declined policy is called that. On a TV an answer to the policy changes nothing until the setup is finished: see Plain in ConvertTo-TdWallFact. Person: the user names in the same order as Fact. Only given for /wall when somebody asked for them, and for a TV when an admin turned them on for that TV. Without it, no line has that field.
       A group tag is named from 3 computers on, and never one with an @ (a person) or a comma (an approximate place). With Site it is always named, also for one computer, because somebody asked for that site. #>
    param([object[]]$Fact, [Parameter(Mandatory)][DateTimeOffset]$Now, [string]$Site, [bool]$Names, [ValidateSet('names', 'serials', 'counts')][string]$Show = 'counts', [switch]$SignedIn, [string[]]$Person)
    if ($null -eq $Fact) { $Fact = @() }; $zone = Get-TdReportZone; $today = [TimeZoneInfo]::ConvertTime($Now, $zone).Date; $n = @{ inProgress = 0; preProvisioned = 0; needsAttention = 0; finished = 0; failed = 0; today = 0 }; $each = $Show -ne 'counts'
    $tags = @{}; $label = @{}; if ($Names -and -not $Site) { foreach ($f in $Fact) { if ($f -and $f.Tag) { $tags[$f.Tag]++; if (-not $label.ContainsKey($f.Tag)) { $label[$f.Tag] = if ($f.Tag -match '[@,]') { '' } else { Limit-TdText $f.Tag 40 } } } } }
    $busy = @{}; $trouble = [Collections.Generic.List[object]]::new(); $lines = [Collections.Generic.List[object]]::new(); $old = [Collections.Generic.List[object]]::new()
    for ($i = 0; $i -lt $Fact.Count; $i++) {
        $f = $Fact[$i]; if (-not $f -or ($Site -and (Limit-TdText $f.Tag 40) -ne $Site)) { continue }
        if (-not $SignedIn -and $f.Plain) { $f = $f.Plain }; $is = $f.Is; $status = if ($f.Declined) { 'declined' } else { $f.Status }
        $where = if ($Site) { $Site } elseif ($f.Tag -and $tags[$f.Tag] -ge $script:FewComputers) { $label[$f.Tag] } else { '' }
        $n[$is]++; if ($status -eq 'failed') { $n.failed++ } elseif ($is -eq 'finished' -and $null -ne $f.Ended -and [TimeZoneInfo]::ConvertTime($f.Ended, $zone).Date -eq $today) { $n.today++ }
        if ($is -eq 'inProgress' -and $where) { $busy[$where]++ }
        if ($status -in 'failed', 'quiet', 'late') { $trouble.Add([pscustomobject]@{ What = $status; At = $(if ($status -eq 'quiet') { '' } elseif ($status -eq 'failed' -and $f.Pre) { 'pre' } else { $f.Stage }); Since = $f.Since; Site = $where }) }
        if (-not $each) { continue }
        $minutes = 0; if ($f.Began) { $to = if ($f.Until) { [DateTimeOffset]$f.Until } else { $Now }; $minutes = [int][Math]::Min([double]999999, [Math]::Max([double]0, [Math]::Round(($to - [DateTimeOffset]$f.Began).TotalMinutes) - $f.Off)) }
        $line = [ordered]@{ name = $(if ($Show -eq 'names' -and $f.Name) { $f.Name } else { $f.Serial }); site = $where; status = $status; pre = [bool]$f.Pre; stage = $f.Stage; percent = [int]$f.Percent; minutes = $minutes; sinceUtc = $f.Since }
        if ($f.Problems) { $line.problems = $true }; if ($Person -and $Person[$i]) { $line.person = $Person[$i] }
        if ($is -eq 'finished') { $old.Add($line) } else { $lines.Add($line) }
    }
    $most = if ($Names -and -not $Site) { $busy.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1 | Where-Object { $_.Value -ge $script:FewComputers -and 2 * $_.Value -ge $n.inProgress } }
    $out = [ordered]@{
        inProgress = $n.inProgress; preProvisioned = $n.preProvisioned; needsAttention = $n.needsAttention; failed = $n.failed; finished = $n.finished; finishedToday = $n.today; site = $Site
        most = $(if ($most) { [ordered]@{ site = $most.Key; count = $most.Value } }); pattern = (Get-TdWallPattern -Line $trouble.ToArray() -Now $Now)
    }
    if ($each) {
        $room = [Math]::Max(0, $script:WallLines - $lines.Count); if ($old.Count -gt $room) { $old = @($old | Sort-Object { $_.sinceUtc } -Descending | Select-Object -First $room) }
        $out.computers = @($lines) + @($old)
    }
    $out
}

function Get-TdWallPart {
    <# The answer for one choice, as text and as gzip. TVs with the same choice share it, and it is made from the list that is in memory, so more TVs cost next to nothing.
       A site that no computer has is answered, and not kept: anybody who is signed in can write any word in the address. TVs and signed-in pages have room of their own, so one cannot fill that of the other. #>
    param([string]$Site, [bool]$Names, [string]$Show = 'counts', [switch]$SignedIn, [switch]$People)
    $wall = Get-TdWallData; $known = -not $Site -or $wall.Sites.ContainsKey($Site); if ($Site -and $known) { $Site = $wall.Sites[$Site] }; $key = "$([int][bool]$SignedIn)$([int][bool]$People)$([int]$Names)|$Show|$($Site.ToLowerInvariant())"; $part = $wall.Parts[$key]; if ($part) { return $part }
    $a = @{ Fact = $wall.Fact; Now = [DateTimeOffset]::UtcNow; Site = $Site; Names = $Names; Show = $Show; SignedIn = $SignedIn }; if ($People) { $a.Person = $wall.Person }
    $text = ConvertTo-Json (Get-TdWallBoard @a) -Depth 5 -Compress; $part = @{ Text = $text; Gzip = (ConvertTo-TdGzip $text) }
    if ($known -and @($wall.Parts.Keys -like "$($key[0])*").Count -lt $script:WallParts) { $wall.Parts[$key] = $part }; $part
}

function Get-TdWallSite {
    <# The sites there are: every group tag in the list that may be shown, also of one computer. For an admin who adds a TV. #>
    @((Get-TdWallData).Sites.Values | Sort-Object)
}

function ConvertTo-TdGzip {
    param([Parameter(Mandatory)][string]$Text)
    $out = [IO.MemoryStream]::new(); $zip = [IO.Compression.GZipStream]::new($out, [IO.Compression.CompressionLevel]::Fastest); $raw = [Text.Encoding]::UTF8.GetBytes($Text); $zip.Write($raw, 0, $raw.Length); $zip.Dispose(); , $out.ToArray()
}

function Set-TdWallBody {
    <# Puts the answer in, made smaller for a browser that can read that. It goes out every 15 seconds to every screen. #>
    param([Parameter(Mandatory)]$Answer, [Parameter(Mandatory)]$Part, $Headers)
    $accept = foreach ($k in $Headers.Keys) { if ($k -eq 'Accept-Encoding') { $Headers[$k] } }
    if ("$accept" -match '\bgzip\b' -and $Part.Text.Length -gt 4000) { $Answer.Body = [byte[]]$Part.Gzip; $Answer.Headers['Content-Encoding'] = 'gzip'; $Answer.Headers['Vary'] = 'Accept-Encoding' } else { $Answer.Body = $Part.Text }
    $Answer
}

function Get-TdWallText {
    <# The totals alone, for a TV from before the lines for each computer, and for the names of sites. #>
    (Get-TdWallData).Text
}

function Get-TdWallData {
    <# What digital signage is made from: setups heard from in the last 7 days, and the pre-provisioned computers that wait longer than that.
       Made from the list Live already keeps (Touchdown.List.ps1), so a screen on the wall reads nothing from storage by itself. Fact: what may be shown, see ConvertTo-TdWallFact. Person: the user names, apart from that: see Get-TdWallBoard. Never an email address or a domain. Sites: the group tags that may be shown, each as it is written first. Parts: the answers that were made from it.
       After a start the list comes in piece by piece. Totals of a part would be wrong, so until then there are none ("waiting"). #>
    Get-TdSharedList 'Wall' $script:WallSeconds {
        $role = Get-TdListRole
        $watch = [Diagnostics.Stopwatch]::StartNew(); while (($list = Get-TdLiveData $role).Todo) { if ($watch.Elapsed.TotalSeconds -gt $script:WaitSeconds) { throw [TimeoutException]::new('The list is still being made. Try again in a moment.') }; Start-Sleep -Milliseconds 200 }
        $items = @(Get-TdListFact $list -Item | Where-Object Wall); $fact = @(foreach ($x in $items) { $x.Wall })
        $sites = @{}; foreach ($f in $fact) { $s = Limit-TdText $f.Tag 40; if ($s -and $s -notmatch '[@,]' -and -not $sites.ContainsKey($s)) { $sites[$s] = $s } }
        @{ Sites = $sites; Fact = $fact; Person = [string[]]@(foreach ($x in $items) { Limit-TdText (($x.User -split '@')[0] -split '\\')[-1] 60 }); Parts = [hashtable]::Synchronized(@{}); Text = (ConvertTo-Json (Get-TdWallTotal -Fact $fact -Now ([DateTimeOffset]::UtcNow)) -Depth 5 -Compress) }
    }
}
