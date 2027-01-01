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
$script:MaxStatScripts = 60                   # setup scripts counted on one run
$script:WallSeconds   = 30                    # how long the totals of the wall display are shared
$script:FewComputers  = 3                     # the wall display names no site and no duration for fewer computers than this
# The words for a stage and a status. Where an alert means the same, it is the same word as in $script:TypeNames, and a test compares the two. The pages have their own copy, and a test compares it with Get-TdStageName and Get-TdStatusWord.
$script:StageNames    = 'Started', 'Device setup', 'Apps', 'Account setup', 'Desktop', 'Checklist', 'Policy', 'Finished'
$script:Stages        = $script:StageNames[1..6]          # the ones that take time
$script:StatusWords   = [ordered]@{ progress = 'In progress'; ready = 'Ready for its person'; paused = 'Window closed'; late = 'Running late'; quiet = 'No contact'; declined = 'Policy declined'; failed = 'Setup failed'; finished = $script:TypeNames.completed; replaced = 'Replaced' }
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
    foreach ($r in $Row) {
        $sn = ([string](Get-TdProp $r 'Serial')).Trim().ToLowerInvariant(); if ($sn -match $none) { $sn = '' }; $seen = ConvertTo-TdUtc (Get-TdProp $r 'FirstSeenUtc'); if (-not $seen) { $seen = ConvertTo-TdUtc (Get-TdProp $r 'StartedUtc') }
        $x = @{ Run = [string]$r.RowKey; At = [string]$seen; Id = [string](Get-TdProp $r 'PartitionKey'); User = [string](Get-TdProp $r 'User'); Setup = [bool](Get-TdProp $r 'SetupUtc') }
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
    $m = ([DateTimeOffset]$To - [DateTimeOffset]$From).TotalMinutes; if ($Less -gt 0 -and $m -ge 0) { $m = [Math]::Max(0, $m - $Less) }
    if ($m -lt 0 -or $m -gt $Max) { return $null }
    [Math]::Round($m, 1)
}

# Where a setup stands. The live page, the Metrics numbers and the quiet alert all ask these, so they cannot disagree.
function Get-TdRunFact {
    <# Check: the items from ChecksJson. Quiet: not heard from for a while. Boxed: all its apps are there and nobody has signed in yet, so perhaps it was set up in advance and is still in its box. That is no trouble.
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
    [pscustomobject]@{
        State = $state; Seen = $seen; Answer = $answer; All = $all; AllOk = $allOk; Late = $late; Must = $must; MustOk = $mustOk; Ready = $ready; Boxed = $boxed; PreFailed = [bool]$pre.failed; PreWhy = [string]$pre.why
        Quiet = [bool]$seen -and ($Now - [DateTimeOffset]$seen).TotalMinutes -gt $(if ($state -eq 'paused') { 1440 } else { $QuietMinutes }); Done = $state -eq 'completed' -and [bool](Test-TdRunDone $Run)
    }
}

function Get-TdRunStatus {
    <# One word: progress, late, quiet, paused, ready (for its person), failed, finished or replaced. A declined policy is still in progress: the person is asked again. See Test-TdNeedsAttention. #>
    param([Parameter(Mandatory)]$Fact, [bool]$Replaced)
    if ($Replaced) { return 'replaced' }
    if ($Fact.State -eq 'failed') { return 'failed' }
    if ($Fact.PreFailed) { return 'failed' }
    if ($Fact.Done) { return 'finished' }
    if ($Fact.State -eq 'overdue') { return 'late' }
    if ($Fact.State -eq 'completed' -and $Fact.Answer -eq 'declined') { return 'progress' }
    if ($Fact.Boxed) { return 'ready' }
    if ($Fact.Quiet) { return 'quiet' }
    if ($Fact.Late -and $Fact.State -ne 'completed') { return 'late' }
    if ($Fact.State -eq 'paused') { 'paused' } else { 'progress' }
}

function Test-TdNeedsAttention { param([Parameter(Mandatory)]$Fact, [Parameter(Mandatory)][string]$Status) $Status -in 'late', 'quiet', 'failed' -or ($Status -eq 'progress' -and $Fact.State -eq 'completed' -and $Fact.Answer -eq 'declined') }

function Test-TdPreProvisioned {
    <# True when all apps are there and nobody is known for this computer yet, so it can be handed out. Not when it was switched on again after that ("Setup resumed"): then its person has it.
       Live and Wall display both use this. An email address alone also makes it 'person'. See Update-TdRun. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][string]$Status)
    $Status -eq 'ready' -and -not (Get-TdProp $Run 'User') -and (Get-TdProp $Run 'Provisioned') -ne 'person' -and -not [int](Get-TdProp $Run 'ContinuedSeq')
}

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
    elseif ($state -in 'setup', 'active', 'paused' -and $quiet -and -not $boxed) { $issues.Add('No contact') }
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
    Get-TdLiveRow -Days $Days -Select '$select=PartitionKey,RowKey,Serial,User,State,StartedUtc,FinishedUtc,LastSeenUtc,FirstSeenUtc,SetupUtc,SignedInUtc,DoneSeq,Finish,ChecksJson,AcceptedUtc,DeclineCount,Decision,AboutJson,Account,StatsJson,GroupTag,ImagedAt,AwayMinutes,PreJson'
}

function New-TdMetrics {
    <# Pure: rows in, the answer out. Names of sites, makers, models, apps and issues are said once, and each line has their numbers.
       Before: the rows go back twice as far, and the answer also has the totals of the period just before, for all sites and for each site by its number (-1 has none). Left out when there was nothing then. #>
    param([object[]]$Row, [Parameter(Mandatory)][int]$Days, [Parameter(Mandatory)][DateTimeOffset]$Now, [bool]$HasPolicy = $true, [switch]$Before)
    $rows = @($Row | Where-Object { $_ }); $gone = Find-TdReplaced $rows; $zone = Get-TdReportZone; $since = $Now.AddDays(-$Days); $today = [TimeZoneInfo]::ConvertTime($Now, $zone).Date
    $lists = @{}; foreach ($n in 'sites', 'makers', 'models', 'apps', 'issues') { $lists[$n] = [Collections.Generic.Dictionary[string, int]]::new([StringComparer]::OrdinalIgnoreCase) }
    $no = { param($List, $Text) if (-not $Text) { return -1 }; $d = $lists[$List]; if (-not $d.ContainsKey($Text)) { $d[$Text] = $d.Count }; $d[$Text] }
    $old = 0; $earlier = [Collections.Generic.List[object]]::new(); $lines = @(foreach ($r in $rows) {
        try {
            if ($gone.Contains([string]$r.RowKey)) { if (-not $Before -or (ConvertTo-TdUtc $r.LastSeenUtc) -ge $since.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ')) { $old++ }; continue }
            $m = ConvertTo-TdMetric -Run $r -Now $Now -HasPolicy $HasPolicy; if (-not $m) { continue }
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

function Get-TdMetricsText {
    <# What /metrics/data answers. Everyone who may see the page gets the same, so they share it. #>
    param([Parameter(Mandatory)][ValidateSet(1, 7, 30)][int]$Days)
    # The period before can only be compared when those rows are still there.
    $twice = 2 * $Days; $before = $twice -le 30 -and $twice -le (Get-TdRunDays)
    (Get-TdShared "Metrics.$Days" $script:SharedSeconds { @{ Text = (ConvertTo-Json (New-TdMetrics -Row @(Get-TdMetricRow $(if ($before) { $twice } else { $Days })) -Days $Days -Now ([DateTimeOffset]::UtcNow) -HasPolicy (Test-TdHasPolicy) -Before:$before) -Depth 8 -Compress) } }).Text
}

function Get-TdMiddle {
    <# The middle value, or $null without any. One setup that took all night does not change it. #>
    param([object[]]$Value)
    $v = @($Value | Where-Object { $null -ne $_ } | Sort-Object); if (-not $v.Count) { return $null }
    $h = [Math]::Floor($v.Count / 2); if ($v.Count % 2) { $v[$h] } else { [Math]::Round(($v[$h - 1] + $v[$h]) / 2, 1) }
}

# ---------------------------------------------------------------- the wall display
function ConvertTo-TdWallFact {
    <# What one setup adds to the totals. The list behind Live keeps this next to each setup, so the wall display does not have to read and work it out again. $null when it cannot be counted.
       Nothing about a person or a computer: what it is (Is), the minutes, when it ended, the stage and the group tag. Only the time of day is left for Get-TdWallTotal. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][DateTimeOffset]$Now, [bool]$HasPolicy = $true)
    try {
        $r = $Run; $f = Get-TdRunFact -Run $r -Check @([string](Get-TdProp $r 'ChecksJson') | ConvertFrom-Json -DateKind String) -Now $Now; $status = Get-TdRunStatus -Fact $f; $m = $ended = $stage = $null
        $is = if ($status -eq 'finished') {
            $t = Get-TdRunTime -Run $r -Fact $f -Began (Get-TdProp $r 'BeganUtc') -Ended (Get-TdProp $r 'EndedUtc'); $m = Get-TdMinutes $t.Began $t.Ended -Less (Get-TdOffMinutes $r); if ($t.Ended) { $ended = [DateTimeOffset]$t.Ended }
            'finished'
        } elseif (Test-TdNeedsAttention $f $status) { 'needsAttention' } elseif (Test-TdPreProvisioned $r $status) { 'preProvisioned' } else { $stage = (Get-TdRunStage -Run $r -Fact $f -HasPolicy $HasPolicy).Name; 'inProgress' }
        [pscustomobject]@{ Is = $is; Minutes = $m; Ended = $ended; Stage = $stage; Tag = ([string](Get-TdProp $r 'GroupTag')).Trim() }
    } catch { Write-Warning "Setup $($r.RowKey) could not be read for the totals ($($_.Exception.GetType().Name))." -WarningAction Continue }
}

function Get-TdWallTotal {
    <# Rows in, only totals out, for a screen that visitors can see. The answer is written out here field by field. Nothing from a row goes in it as text, with one exception:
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

function Get-TdWallText {
    <# What /wall-data and /tv-data answer: setups heard from in the last 7 days, and the pre-provisioned computers that wait longer than that.
       Counted from the list Live already keeps (Touchdown.List.ps1). That list has names, so only the facts for the wall are taken from it, and the answer is written out field by field in Get-TdWallTotal.
       After a start the list comes in piece by piece. Totals of a part would be wrong, so until then there are none ("waiting"). #>
    (Get-TdSharedList 'Wall' $script:WallSeconds {
        $role = Get-TdListRole
        $watch = [Diagnostics.Stopwatch]::StartNew(); while (($list = Get-TdLiveData $role).Todo) { if ($watch.Elapsed.TotalSeconds -gt $script:WaitSeconds) { throw [TimeoutException]::new('The list is still being made. Try again in a moment.') }; Start-Sleep -Milliseconds 200 }
        @{ Text = (ConvertTo-Json (Get-TdWallTotal -Fact (Get-TdListFact $list) -Now ([DateTimeOffset]::UtcNow)) -Depth 5 -Compress) }
    }).Text
}
