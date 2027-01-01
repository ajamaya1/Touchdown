<#
  Touchdown.Signage.ps1
  What a display shows: templates, screens, playlists and groups. Loaded by Touchdown.Relay.psm1. Only the web app uses it. Who may be a display is in Touchdown.Tv.ps1.

    Template   a ready-made screen, t:<name>. It is here in the code. Nobody can change or delete one
    Screen     a layout with widgets in its areas, made by an admin, s:<id>
    Playlist   screens and templates in an order, each for some seconds, p:<id>. Never another playlist
    Group      displays that all show the same. A display in a group shows what the group shows

  Two rules hold everywhere:
    - What is here only says how a display looks. Which computers it may show, and how (names, serial numbers, people, one site), stands on the display itself and is set for each one.
      So whoever changes a screen, a playlist or a group can never make a TV show more than was allowed for that TV. A widget can narrow to a site, never widen.
    - What cannot be read, is gone or is not known becomes the strictest thing: the four counters. Never nothing, and never more.

  Kept in library.json, next to the list of TVs: { screens, playlists, groups }. A file of its own, so a version that does not know it leaves it alone, and goes by "show" on the TV.
  A screen and a playlist have a live part and a draft. TVs only get the live one.
#>
$script:SignTemplates = [ordered]@{
    list    = @{ name = 'List'; layout = 'list'; areas = @(@{ kind = 'counters' }, @{ kind = 'list' }) }
    numbers = @{ name = 'Big numbers'; layout = 'one'; areas = @(, @{ kind = 'counters' }) }
    site    = @{ name = 'Site at a glance'; layout = 'two'; areas = @(@{ kind = 'ready' }, @{ kind = 'attention' }) }
    week    = @{ name = 'The week'; layout = 'two'; areas = @(@{ kind = 'week' }, @{ kind = 'days' }) }
}
$script:SignLayouts   = @{ one = 1; two = 2; four = 4; list = 2 }          # how many areas each has. list: a row of counters, and the rest of the screen
# Every widget: its group, name and one line for the page, the sizes it fits (whole screen, half, quarter, and the band of the layout "list"), and its settings.
# period: 1, 7 or 30 days. rows: how many at most. named: it names sites, so it needs a display that may. ask: an admin turns it on for that one display first.
$script:SignWidgets   = [ordered]@{
    counters   = @{ group = 'Now'; name = 'Four counters'; text = 'In progress, pre-provisioned, needs attention and finished today'; fits = 'whole', 'half', 'quarter', 'band'; set = @('site') }
    list       = @{ group = 'Now'; name = 'Computer list'; text = 'A line for each computer that is not finished, or finished today'; fits = 'whole', 'half'; set = @('site') }
    progress   = @{ group = 'Now'; name = 'In progress'; text = 'The setups that go on now, with their bars'; fits = 'whole', 'half', 'quarter'; set = @('site') }
    ready      = @{ group = 'Now'; name = 'Can be handed out'; text = 'The pre-provisioned computers that wait for their person'; fits = 'whole', 'half', 'quarter'; set = @('site') }
    attention  = @{ group = 'Now'; name = 'Needs attention'; text = 'The computers somebody has to look at'; fits = 'whole', 'half', 'quarter'; set = @('site') }
    steps      = @{ group = 'Now'; name = 'Where setups are now'; text = 'How many setups are at each step'; fits = 'half', 'quarter'; set = @('site') }
    installing = @{ group = 'Now'; name = 'Installing now'; text = 'The apps that are being installed, and on how many computers'; fits = 'half', 'quarter'; set = @('site', 'rows') }
    pattern    = @{ group = 'Now'; name = 'The same trouble'; text = 'One sentence when 3 or more computers have the same trouble in 2 hours'; fits = 'half', 'quarter', 'band'; set = @('site') }
    week       = @{ group = 'Results'; name = 'The last 7 days'; text = 'Finished, without problems, and the typical time'; fits = 'whole', 'half', 'band'; set = @('site') }
    days       = @{ group = 'Results'; name = 'Finished per day'; text = 'A column for each of the last 7 days'; fits = 'whole', 'half', 'quarter'; set = @('site') }
    typical    = @{ group = 'Results'; name = 'Typical time'; text = 'The middle one of all durations'; fits = , 'quarter'; set = @('site', 'period') }
    fine       = @{ group = 'Results'; name = 'Without problems'; text = 'How many of the finished ones had no problem'; fits = , 'quarter'; set = @('site', 'period') }
    times      = @{ group = 'Results'; name = 'Time for each step'; text = 'The average time of each step'; fits = 'half', 'quarter'; set = @('site', 'period') }
    failed     = @{ group = 'Apps and scripts'; name = 'Apps that failed most'; text = 'Each app, and on how many computers it failed'; fits = 'half', 'quarter'; set = @('site', 'period', 'rows') }
    slow       = @{ group = 'Apps and scripts'; name = 'Apps that take longest'; text = 'Each app, and its average time'; fits = 'half', 'quarter'; set = @('site', 'period', 'rows') }
    problems   = @{ group = 'Apps and scripts'; name = 'Most common problems'; text = 'What went wrong, and how often. Never an answer to the policy'; fits = 'half', 'quarter'; set = @('site', 'period', 'rows') }
    scripts    = @{ group = 'Apps and scripts'; name = 'Setup scripts'; text = 'How many worked, of how many'; fits = , 'quarter'; set = @('site') }
    checklist  = @{ group = 'Policy and OneDrive'; name = 'Checklist'; text = 'Each item, like OneDrive or BitLocker, and how many finished computers have it'; fits = 'half', 'quarter'; set = @('site', 'rows') }
    policy     = @{ group = 'Policy and OneDrive'; name = 'Policy answers'; text = 'Accepted, declined and not answered yet. Each display needs your permission for it first'; fits = 'half', 'quarter'; set = @('site', 'period'); ask = $true }
    sites      = @{ group = 'Computers and sites'; name = 'Sites'; text = 'How many setups each site had in 7 days'; fits = 'half', 'quarter'; set = , 'rows'; named = $true }
    models     = @{ group = 'Computers and sites'; name = 'Time by model'; text = 'Each model, and its typical time'; fits = 'half', 'quarter'; set = @('site', 'period', 'rows') }
    windows    = @{ group = 'Computers and sites'; name = 'Windows versions'; text = 'How many computers have each version'; fits = 'half', 'quarter'; set = @('site') }
    prepared   = @{ group = 'Computers and sites'; name = 'Pre-provisioning'; text = 'How many wait for their person, and how many failed in 7 days'; fits = 'half', 'quarter'; set = @('site') }
    speed      = @{ group = 'Network'; name = 'Network speed during setup'; text = 'The fastest each computer went, averaged for each site. Not a speed test'; fits = 'half', 'quarter'; set = , 'period'; named = $true }
    message    = @{ group = 'Message'; name = 'Message'; text = 'Your own words, 200 characters at most'; fits = 'whole', 'half', 'quarter', 'band'; set = , 'text' }
}
$script:SignTotals    = 'steps', 'installing', 'week', 'days', 'typical', 'fine', 'scripts', 'checklist', 'sites', 'windows', 'prepared'          # made from the list in memory, only numbers, never a computer
$script:SignNumbers   = 'times', 'failed', 'slow', 'problems', 'policy', 'models', 'speed'          # made from the numbers Metrics keeps, and never by reading setups for a display
$script:SignFits      = @{ one = , 'whole'; two = 'half', 'half'; four = 'quarter', 'quarter', 'quarter', 'quarter'; list = 'band', 'whole' }
$script:SignPeriods   = 1, 7, 30; $script:SignRows = 3, 5; $script:SignMaxText = 200; $script:SignMaxRows = 12
$script:SignFreshSeconds = 1800                                           # a display asks for new numbers of Metrics when the last ones are older than this
$script:SignLabels    = 'names', 'serials'                                # how a computer may be called on a display. Anything else: no computer at all
$script:SignThemes    = 'light', 'dark'                                   # anything else: the setting of the TV
$script:SignMax       = @{ screens = 30; playlists = 20; groups = 20 }
$script:SignMaxItems  = 10
$script:SignSeconds   = 10, 600                                           # the shortest and the longest time for one screen of a playlist
$script:SignMaxBytes  = 200KB

# ---------------------------------------------------------------- storage
function Read-TdLibrary {
    <# Screens, playlists and groups. Without a file there are none. A damaged file gives none either, and says so: then the displays still work and can be looked after, and nothing is saved over it. Storage that does not answer is an error. #>
    $b = Read-TdTvBlob 'library.json' -Damaged; if ($b['Damaged']) { Write-Warning 'library.json is damaged. Displays that need it show the four counters.' -WarningAction Continue; return @{ ETag = $b.ETag; Damaged = $true; Screens = @(); Playlists = @(); Groups = @() } }
    $of = { param($k) , @($b.Json[$k] | Where-Object { $_ -is [Collections.IDictionary] -and $_['id'] }) }
    @{ ETag = $b.ETag; Screens = (& $of 'screens'); Playlists = (& $of 'playlists'); Groups = (& $of 'groups') }
}

function Get-TdSignRev {
    <# Which version of a thing this is. Anything but a sensible number is 0, so one bad value in a file stops nobody. #>
    param([Parameter(Mandatory)]$Of)
    $r = $Of['rev']; if (($r -is [int] -or $r -is [long]) -and $r -ge 0 -and $r -lt 1000000000) { [int]$r } else { 0 }
}

function Edit-TdLibrary {
    <# Like Edit-TdTvState. Change gives back @{ Why; Code } when it refuses: then nothing is saved. #>
    param([Parameter(Mandatory)][scriptblock]$Change)
    for ($libTry = 0; $libTry -lt 6; $libTry++) {
        $libNow = Read-TdLibrary; if ($libNow['Damaged']) { return @{ Code = 409; Why = 'The library is damaged, so nothing was saved. Somebody who may open the storage has to bring back or delete library.json first.' } }; $libGave = & $Change $libNow; if ($libGave['Why']) { return $libGave }
        $libJson = [ordered]@{ screens = @($libNow.Screens); playlists = @($libNow.Playlists); groups = @($libNow.Groups) }
        if ((ConvertTo-Json $libJson -Depth 10 -Compress).Length -gt $script:SignMaxBytes) { return @{ Code = 400; Why = 'There is too much in the library. Delete something first.' } }
        if (Save-TdTvBlob 'library.json' $libJson $libNow.ETag) { (Get-TdStore 'Library').Data = $null; $libGave.Library = $libNow; return $libGave }
        Start-Sleep -Milliseconds (Get-Random -Minimum 20 -Maximum 150)
    }
    throw 'The library could not be saved, because others kept changing it.'
}

# ---------------------------------------------------------------- what a display shows
function Find-TdSign {
    <# The screen, playlist or group with this id, or $null. #>
    param($List, [string]$Id)
    if ($Id) { $List | Where-Object { [string]$_['id'] -ceq $Id } | Select-Object -First 1 }
}

function Get-TdSignLabel {
    <# How a computer may be called on this display: names, serials, or '' for no computer at all. #>
    param([Parameter(Mandatory)]$Tv)
    $l = if ($Tv.Contains('label')) { $Tv['label'] } else { $Tv['show'] }; if ($l -is [string] -and $l -cin $script:SignLabels) { $l } else { '' }
}

function Get-TdSignRef {
    <# What this display shows: t:, s: or p: and the id. A group comes first. When the group is gone or cannot be read, nobody knows what it allowed, so that is the four counters, and never what the display had before. Library is only asked for when it is needed. #>
    param([Parameter(Mandatory)]$Tv, $Library)
    if ($Tv['group']) { $g = if ($Library) { Find-TdSign $Library.Groups ([string]$Tv['group']) }; return $(if ($g) { [string]$g['view'] } else { 't:numbers' }) }
    if ($Tv['view'] -is [string]) { return $Tv['view'] }
    if ((Get-TdSignLabel $Tv)) { 't:list' } else { 't:numbers' }          # from before there were screens
}

function Get-TdSignScreen {
    <# One template or screen as it is live, or $null when there is none. #>
    param([string]$Ref, $Library)
    if ($Ref -cmatch '\At:([a-z]{1,20})\z') { $script:SignTemplates[$Matches[1]] }
    elseif ($Ref -cmatch '\As:(.+)\z' -and $Library) { $s = Find-TdSign $Library.Screens $Matches[1]; if ($s -and $s['live'] -is [Collections.IDictionary]) { $s['live'] } }
}

function Get-TdSignShow {
    <# What to draw, in order: a layout, its areas, and for how many seconds. Only known words come out. Everything that is not known is the four counters, also a list on a display that may show no computer.
       May: what this display is allowed: Lines (computers), Sites (names of sites) and Policy (answers to the policy). #>
    param([string]$Ref, $Library, [Parameter(Mandatory)][hashtable]$May)
    $strict = { param($s, $strip) @{ seconds = $s; layout = 'one'; areas = @(, @{ kind = 'counters'; site = ''; period = 7; rows = 0; text = '' }); strip = $strip } }
    $items = if ($Ref -cmatch '\Ap:(.+)\z') {
        $p = if ($Library) { Find-TdSign $Library.Playlists $Matches[1] }; if ($p -and $p['live'] -is [Collections.IDictionary]) { @($p['live']['items'] | Where-Object { $_ -is [Collections.IDictionary] } | Select-Object -First $script:SignMaxItems) }
    } else { , @{ view = $Ref; seconds = 0 } }
    $out = @(foreach ($i in $items) {
        $s = Get-TdSignScreen ([string]$i['view']) $Library; $sec = [int]$(try { [Math]::Clamp([int]$i['seconds'], $script:SignSeconds[0], $script:SignSeconds[1]) } catch { $script:SignSeconds[0] })
        $n = if ($s -and $s['layout'] -is [string]) { $script:SignLayouts[$s['layout']] }; if (-not $n) { & $strict $sec ''; continue }
        $strip = ConvertTo-TdSignText $s['strip']
        $areas = @(foreach ($a in @($s['areas'] | Select-Object -First $n)) {
            $kind = if ($a -is [Collections.IDictionary] -and $a['kind'] -is [string] -and $a['kind'] -cin $script:SignWidgets.Keys) { $a['kind'] } else { 'counters' }; $w = $script:SignWidgets[$kind]
            if (($kind -eq 'list' -and -not $May.Lines) -or ($w['named'] -and -not $May.Sites) -or ($w['ask'] -and -not $May.Policy)) { $kind = 'counters' }; $a = if ($a -is [Collections.IDictionary]) { $a } else { @{} }
            @{ kind = $kind; site = $(if ($a['site'] -is [string]) { $a['site'] } else { '' }); period = $(if ($a['period'] -in $script:SignPeriods) { [int]$a['period'] } else { 7 }); rows = $(if ($a['rows'] -in $script:SignRows) { [int]$a['rows'] } else { 0 }); text = $(if ($kind -eq 'message') { ConvertTo-TdSignText $a['text'] } else { '' }) }
        })
        if ($areas.Count -ne $n -or -not @($areas | Where-Object { $_.kind -ne 'counters' -or $_.site }).Count) { & $strict $sec $strip } else { @{ seconds = $sec; layout = $s['layout']; areas = $areas; strip = $strip } }
    })
    if ($out.Count -eq 0) { $out = @(& $strict 0 '') }; if ($out.Count -eq 1) { $out[0].seconds = 0 }
    , $out
}

function ConvertTo-TdSignText {
    <# The words of an admin for a message: one line of plain text, at most 200 characters. The page puts it on the screen as text, never as HTML. #>
    param($Sent)
    if ($Sent -is [string]) { (Limit-TdText ($Sent -replace '\s+', ' ') $script:SignMaxText).Trim() } else { '' }
}

function Get-TdSignMetric {
    <# The numbers Metrics has now for 1, 7 or 30 days, or $null when there are none. A display never has them made here: see "more" in Get-TdTvPart. Read from text once, and kept until Metrics has new ones. #>
    param([Parameter(Mandatory)][int]$Days)
    $d = (Get-TdStore 'Metrics').Data; if (-not $d -or ([DateTime]::UtcNow - $d.FromUtc).TotalHours -gt $script:MetricsLastHours) { return $null }
    $own = Get-TdStore 'SignMetrics'; $kept = $own.Data; if (-not $kept -or $kept.FromUtc -ne $d.FromUtc) { $kept = @{ FromUtc = $d.FromUtc; Of = [hashtable]::Synchronized(@{}) }; $own.Data = $kept }
    if (-not $kept.Of[$Days]) { if (-not $d.Text.ContainsKey($Days)) { return $null }; $kept.Of[$Days] = $d.Text[$Days] | ConvertFrom-Json -AsHashtable -DateKind String }; $kept.Of[$Days]
}

function Get-TdSignNumber {
    <# One widget from the numbers of Metrics: only totals. An average, a typical time and the answers to the policy need 3 computers. What has to do with the policy is never in "problems", and how long people took to answer it is never in "times". wait: Metrics has no numbers yet. #>
    param([Parameter(Mandatory)][string]$Kind, [string]$Site, [Parameter(Mandatory)][int]$Days)
    $m = Get-TdSignMetric $Days; if (-not $m) { return @{ wait = $true } }
    $few = $script:FewComputers; $names = @($m.sites); $clean = { param($n) $t = Limit-TdText ([string]$n) 40; if ($t -notmatch '[@,]') { $t } else { '' } }; $setups = @($m.setups)
    if ($Site) { $at = @(for ($i = 0; $i -lt $names.Count; $i++) { if ((& $clean $names[$i]) -eq $Site) { $i } }); $setups = @($setups | Where-Object { $_.site -in $at }) }
    $sum = @{}; $add = { param($k, $v) if (-not $sum.ContainsKey($k)) { $sum[$k] = [Collections.Generic.List[double]]::new() }; $sum[$k].Add([double]$v) }; $mean = { param($l) [Math]::Round(($l | Measure-Object -Average).Average, 1) }
    $rows = { param([scriptblock]$Number, [int]$Least, [scriptblock]$Name) @(foreach ($k in $sum.Keys) { if ($sum[$k].Count -ge $Least) { $n = [string](& $Name $k); if ($n) { [ordered]@{ name = $n; n = (& $Number $sum[$k]) } } } }) | Sort-Object { -$_.n }, { $_.name } }
    switch ($Kind) {
        'times' {
            foreach ($s in $setups) { for ($i = 0; $i -lt @($s.stages).Count; $i++) { if ($null -ne $s.stages[$i]) { & $add $i $s.stages[$i] } } }
            return @{ rows = @(for ($i = 0; $i -lt @($m.stages).Count; $i++) { if ($m.stages[$i] -ne 'Policy' -and $sum.ContainsKey($i) -and $sum[$i].Count -ge $few) { [ordered]@{ name = $m.stages[$i]; n = (& $mean $sum[$i]) } } }) }
        }
        'failed' { foreach ($s in $setups) { foreach ($a in $s.apps) { if ($a[2]) { & $add $a[0] 1 } } }; return @{ rows = @(& $rows { param($l) $l.Count } 1 { param($k) $m.apps[$k] }) } }
        'slow' { foreach ($s in $setups) { foreach ($a in $s.apps) { if ($null -ne $a[1]) { & $add $a[0] $a[1] } } }; return @{ rows = @(& $rows $mean $few { param($k) $m.apps[$k] }) } }
        'problems' { foreach ($s in $setups) { foreach ($i in $s.issues) { if ($m.issues[$i] -notmatch '\APolicy (declined|was not answered)') { & $add $i 1 } } }; return @{ rows = @(& $rows { param($l) $l.Count } 1 { param($k) $m.issues[$k] }) } }
        'models' { foreach ($s in $setups) { if ($s.model -ge 0 -and $null -ne $s.min) { & $add "$($s.maker) $($s.model)" $s.min } }; return @{ rows = @(& $rows { param($l) Get-TdMiddle @($l) } $few { param($k) $x = -split $k; $model = $m.models[[int]$x[1]]; $maker = if ([int]$x[0] -ge 0) { $m.makers[[int]$x[0]] }; if (-not $maker -or $model.StartsWith($maker, 'OrdinalIgnoreCase')) { $model } else { "$maker $model" } }) } }
        'speed' { foreach ($s in $setups) { if ($s.site -ge 0 -and $null -ne $s.down) { & $add $s.site $s.down } }; return @{ rows = @(& $rows $mean $few { param($k) & $clean $names[$k] }) } }
        'policy' {
            $n = @{ a = 0; d = 0; n = 0 }; foreach ($s in $setups) { if ($n.ContainsKey([string]$s.answer)) { $n[[string]$s.answer]++ } }; if ($n.a + $n.d + $n.n -lt $few) { return @{ few = $true } }
            return @{ numbers = [ordered]@{ accepted = $n.a; declined = $n.d; open = $n.n } }
        }
        default {
            $done = @($setups | Where-Object { $_.done }); $took = @($done | ForEach-Object { $_.min } | Where-Object { $null -ne $_ }); $enough = $done.Count -ge $few; $time = $took.Count -ge $few
            return @{ numbers = [ordered]@{ finished = $done.Count; fine = $(if ($enough) { @($done | Where-Object { -not $_.problems }).Count } else { 0 }); all = $(if ($enough) { $done.Count } else { 0 }); minutes = $(if ($time) { [int][Math]::Round((Get-TdMiddle $took)) } else { 0 }); from = $(if ($time) { $took.Count } else { 0 }) } }
        }
    }
}

function Get-TdSignPattern {
    <# The one sentence of Get-TdWallPattern in words, or ''. #>
    param($Pattern)
    if (-not $Pattern) { return '' }
    $where = if ($Pattern.at -eq 'pre') { ' during pre-provisioning' } elseif ($Pattern.at) { " at the step $($Pattern.at)" } else { '' }
    $what = @{ failed = "failed$where"; quiet = 'stopped reporting'; late = "are late$where" }[[string]$Pattern.what]
    "$($Pattern.count) computers $what in the last $($Pattern.hours) hours$(if ($Pattern.site) { if ($Pattern.atSite -eq $Pattern.count) { ", all in $($Pattern.site)" } else { ", $($Pattern.atSite) of them in $($Pattern.site)" } })."
}

function Get-TdSignTotal {
    <# The numbers of a widget that never has a computer: of the last 7 days, today included, in the time zone of the weekly report.
       With fewer than 3 computers there is no typical time and no share without problems, so nobody can tell how it went for one person. "all" is 0 then. #>
    param([Parameter(Mandatory)]$Wall, [Parameter(Mandatory)][string]$Kind, [string]$Site, [Parameter(Mandatory)][DateTimeOffset]$Now, [int]$Days = 7)
    $few = $script:FewComputers; $sum = [ordered]@{}; $of = @{}; $add = { param($k, $v) $sum[$k] = [int]$sum[$k] + $v }; $waits = $broke = 0
    # On a TV an answer to the policy changes nothing: see Plain in ConvertTo-TdWallFact.
    $facts = @(foreach ($f in $Wall.Fact) { if ($f -and (-not $Site -or (Limit-TdText $f.Tag 40) -eq $Site)) { if ($f.Plain) { $f.Plain } else { $f } } })
    $ranked = { param($Least) @(foreach ($k in $sum.Keys) { if ($sum[$k] -ge $Least) { [ordered]@{ name = $k; n = $sum[$k] } } }) | Sort-Object { -$_.n }, { $_.name } }
    switch ($Kind) {
        'steps' { foreach ($f in $facts) { if ($f.Is -eq 'inProgress') { & $add $f.Stage 1 } }; return @{ rows = @(foreach ($n in $script:StageNames) { if ($sum[$n]) { [ordered]@{ name = $n; n = $sum[$n] } } }) } }
        'installing' { foreach ($f in $facts) { foreach ($a in $f.Apps) { & $add $a 1 } }; return @{ rows = @(& $ranked 1) } }
        'scripts' { foreach ($f in $facts) { if ($f.Scripts) { & $add 'done' $f.Scripts[0]; & $add 'all' $f.Scripts[1] } }; if (-not $sum['all']) { return @{ few = $true } }; return @{ numbers = [ordered]@{ done = $sum['done']; all = $sum['all'] } } }
        'checklist' { foreach ($f in $facts) { foreach ($c in $f.Items) { & $add $c.Name ([int]$c.Ok); $of[$c.Name] = [int]$of[$c.Name] + 1 } }; return @{ rows = @(foreach ($k in $sum.Keys) { if ($of[$k] -ge $few) { [ordered]@{ name = $k; n = $sum[$k]; of = $of[$k] } } }) } }
        'sites' { foreach ($f in $facts) { $t = Limit-TdText $f.Tag 40; if ($t -and $t -notmatch '[@,]') { & $add $(if ($Wall.Sites.ContainsKey($t)) { $Wall.Sites[$t] } else { $t }) 1 } }; return @{ rows = @(& $ranked $few) } }
        'windows' { foreach ($f in $facts) { if ($f.Windows) { & $add $f.Windows 1 } }; return @{ rows = @(& $ranked $few) } }
        'prepared' { foreach ($f in $facts) { if ($f.Is -eq 'preProvisioned') { $waits++ } elseif ($f.Status -eq 'failed' -and $f.Pre) { $broke++ } }; return @{ numbers = [ordered]@{ waiting = $waits; failed = $broke } } }
    }
    $zone = Get-TdReportZone; $today = [TimeZoneInfo]::ConvertTime($Now, $zone).Date; $per = [ordered]@{}; foreach ($i in 6..0) { $per[$today.AddDays(-$i).ToString('yyyy-MM-dd')] = 0 }
    $n = $fine = 0; $took = [Collections.Generic.List[double]]::new()
    foreach ($f in $facts) {
        if ($f.Status -ne 'finished' -or $null -eq $f.Ended -or ($Days -eq 1 -and $f.Ended -lt $Now.AddDays(-1))) { continue }
        $day = [TimeZoneInfo]::ConvertTime($f.Ended, $zone).ToString('yyyy-MM-dd'); if (-not $per.Contains($day)) { continue }
        $per[$day]++; $n++; if (-not $f.Problems) { $fine++ }; if ($null -ne $f.Minutes) { $took.Add($f.Minutes) }
    }
    if ($Kind -eq 'days') { return @{ days = @(foreach ($d in $per.Keys) { [ordered]@{ day = $d; n = $per[$d] } }) } }
    $enough = $n -ge $script:FewComputers; $time = $took.Count -ge $script:FewComputers
    @{ numbers = [ordered]@{ finished = $n; fine = $(if ($enough) { $fine } else { 0 }); all = $(if ($enough) { $n } else { 0 }); minutes = $(if ($time) { [int][Math]::Round((Get-TdMiddle @($took))) } else { 0 }); from = $(if ($time) { $took.Count } else { 0 }) } }
}

function Get-TdSignSet {
    <# The data of one widget as text, and nothing that widget does not show. All displays with the same choice share it. Site: only these setups. Named: sites may be named on this display. Label '': a number and no computers.
       Own: this is the site of the display. The site of a widget only counts when a computer has it: any other word gives an empty widget and is never in the answer. #>
    param([Parameter(Mandatory)]$Wall, [Parameter(Mandatory)][string]$Kind, [string]$Site, [switch]$Own, [int]$Days = 7, [int]$Rows, [bool]$Names, [bool]$Named, [string]$Label, [bool]$People)
    $unknown = $false; if ($Site) { if ($Wall.Sites.ContainsKey($Site)) { $Site = $Wall.Sites[$Site] } elseif (-not $Own) { $Site = "`0"; $unknown = $true } }          # no group tag is this
    # Joined as JSON, so a site with any sign in its name is never taken for something else.
    $board = '3' + (ConvertTo-Json @('board', $People, $Names, $Named, $Label, $Site.ToLowerInvariant()) -Compress); $key = '3' + (ConvertTo-Json @('set', $People, $Names, $Named, $Label, $Site.ToLowerInvariant(), $Kind, $Days, $Rows) -Compress); if ($Wall.Parts[$key]) { return $Wall.Parts[$key] }
    $all = $Wall.Parts[$board]
    if (-not $all) {
        $a = @{ Fact = $Wall.Fact; Now = [DateTimeOffset]::UtcNow; Site = $Site; Names = $Names; Show = $(if ($Label) { $Label } else { 'counts' }) }; if ($People -and $Label) { $a.Person = $Wall.Person }
        $all = Get-TdWallBoard @a; if ($Site -and (-not $Named -or $unknown)) { $all.site = ''; if ($all['pattern']) { $all.pattern.site = ''; $all.pattern.atSite = 0 }; foreach ($c in @($all['computers'])) { if ($c) { $c.site = '' } } }
    }
    $out = [ordered]@{ kind = $Kind; site = $all.site }; $list = @($all['computers'] | Where-Object { $_ })
    switch ($Kind) {
        { $_ -cin $script:SignTotals -or $_ -cin $script:SignNumbers } {
            $more = if ($Kind -cin $script:SignNumbers -or ($Kind -cin 'typical', 'fine' -and $Days -eq 30)) { Get-TdSignNumber -Kind $Kind -Site $Site -Days $Days } else { Get-TdSignTotal -Wall $Wall -Kind $Kind -Site $Site -Now ([DateTimeOffset]::UtcNow) -Days $Days }
            # A name with one of these signs can be a person, an account or HTML. The page leaves it out too, but it must not even be sent.
            if ($more['rows']) { $more.rows = @($more.rows | Where-Object { [string]$_.name -notmatch '[@<>\\]' } | Select-Object -First $(if ($Rows) { $Rows } else { $script:SignMaxRows })) }; if ('period' -cin $script:SignWidgets[$Kind].set) { $out.period = $Days }; foreach ($k in $more.Keys) { $out[$k] = $more[$k] }; $list = @(); break
        }
        'pattern' { $out.text = Get-TdSignPattern $all.pattern; $list = @(); break }
        'progress' { $out.count = $all.inProgress; $list = @($list | Where-Object { $_.status -in 'progress', 'paused' }) }
        'ready' { $out.count = $all.preProvisioned; $list = @($list | Where-Object { $_.status -eq 'ready' }) }
        'attention' { $out.count = $all.needsAttention; $list = @($list | Where-Object { $_.status -in 'failed', 'late', 'quiet' -or ($_.status -eq 'finished' -and $_['problems']) }) }
        default { foreach ($k in 'inProgress', 'preProvisioned', 'needsAttention', 'finishedToday') { $out[$k] = $all[$k] }; if ($Kind -ne 'list') { $list = @() } }
    }
    if ($Label -and $Kind -cin 'list', 'progress', 'ready', 'attention') { $out.computers = $list }
    $text = ConvertTo-Json $out -Depth 5 -Compress; if (@($Wall.Parts.Keys -like '3*').Count -lt 4 * $script:WallParts) { $Wall.Parts[$board] = $all; $Wall.Parts[$key] = $text }; $text
}

function Get-TdSignPart {
    <# The answer for a display, as text and as gzip. One plain list or the counters alone is the same answer as always.
       Otherwise the counters, and next to them "screens" (what to draw) and "sets" (the data, once for each different widget). A page that does not know "screens" shows the counters. #>
    param([Parameter(Mandatory)]$Tv, $Library)
    $site = [string]$Tv['site']; $named = $Tv['names'] -eq $true; $label = Get-TdSignLabel $Tv; $people = [bool]$label -and $Tv['people'] -is [bool] -and $Tv['people']
    $show = Get-TdSignShow (Get-TdSignRef $Tv $Library) $Library @{ Lines = [bool]$label; Sites = $named -or [bool]$site; Policy = $Tv['policy'] -is [bool] -and $Tv['policy'] }; $first = $show[0]
    if ($show.Count -eq 1 -and -not $first.strip -and -not @($first.areas | Where-Object { $_.site }).Count) {
        if ($first.layout -eq 'one' -and $first.areas[0].kind -eq 'counters') { return Get-TdWallPart -Site $site -Names $named -Show counts }
        if ($first.layout -eq 'list' -and "$($first.areas.kind)" -eq 'counters list') { return Get-TdWallPart -Site $site -Names $named -Show $label -People:$people }
    }
    $wall = Get-TdWallData; $sets = [Collections.Generic.List[string]]::new(); $number = { param($text) $n = $sets.IndexOf($text); if ($n -lt 0) { $n = $sets.Count; $sets.Add($text) }; $n }; $words = { param($t) ConvertTo-Json ([ordered]@{ kind = 'message'; text = $t }) -Compress }
    $numbers = @($show.areas | Where-Object { $_.kind -cin $script:SignNumbers -or ($_.kind -cin 'typical', 'fine' -and $_.period -eq 30) }).Count -gt 0
    $screens = @(foreach ($s in $show) {
        $one = [ordered]@{ seconds = $s.seconds; layout = $s.layout; areas = @(foreach ($a in $s.areas) {
            # The site of the display always wins, so a widget for another site never brings that site here.
            $at = if ($site) { $site } else { $a.site }; $text = if ($a.kind -eq 'message') { & $words $a.text } else { Get-TdSignSet -Wall $wall -Kind $a.kind -Site $at -Own:([bool]$site) -Days $a.period -Rows $a.rows -Names $named -Named ([bool]$site -or $named) -Label $label -People $people }
            [ordered]@{ kind = $a.kind; set = (& $number $text) }
        }) }; if ($s.strip) { $one.strip = & $number (& $words $s.strip) }; $one
    })
    $text = "{`"screens`":$(ConvertTo-Json $screens -Depth 6 -Compress),`"sets`":[$($sets -join ',')]," + (Get-TdWallPart -Site $site -Names $named -Show counts).Text.Substring(1)
    $key = "2$(Get-TdSha256 $text)"; $part = $wall.Parts[$key]; if ($part) { return $part }
    $part = @{ Text = $text; Gzip = (ConvertTo-TdGzip $text); Numbers = $numbers }; if (@($wall.Parts.Keys -like '2*').Count -lt $script:WallParts) { $wall.Parts[$key] = $part }; $part
}

# ---------------------------------------------------------------- for admins, with the Microsoft sign-in
function Get-TdSignPreview {
    <# What each display shows now, and each template and screen, for the small pictures on the page. The same answers the TVs get, from the list in memory, so this reads no setups. Each different one is in it once: parts, and by number who has it.
       Names of people are never in it, also for a TV that shows them: nobody needs them to see how a display looks. Theme and the end of the access are not in it either. #>
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Library)
    $parts = [Collections.Generic.List[string]]::new()
    $no = { param($look, $from = $Library) $text = if ([string]$look['show']) { (Get-TdSignPart $look $from).Text } else { Get-TdTvText ([string]$look['site']) ($look['names'] -eq $true) }; $n = $parts.IndexOf($text); if ($n -lt 0) { $n = $parts.Count; $parts.Add($text) }; $n }
    $tvs = [ordered]@{}; foreach ($t in @($State.Tvs) + @($State.Codes)) { if (-not $t) { continue }; $look = @{}; foreach ($k in 'site', 'names', 'show', 'view', 'label', 'group', 'policy') { if ($t.Contains($k)) { $look[$k] = $t[$k] } }; $tvs[[string]$t['id']] = & $no $look }
    $views = [ordered]@{}; foreach ($r in @($script:SignTemplates.Keys | ForEach-Object { "t:$_" }) + @($Library.Screens | Where-Object { $_['live'] -is [Collections.IDictionary] } | ForEach-Object { "s:$($_['id'])" })) { $views[$r] = & $no @{ show = 'counts'; view = $r; label = 'serials'; site = ''; names = $true; policy = $true } }
    # A draft is only here, as d:<id>, and never on a display.
    $drafts = @{ Screens = @($Library.Screens | Where-Object { $_['draft'] -is [Collections.IDictionary] } | ForEach-Object { @{ id = $_['id']; live = $_['draft'] } }); Playlists = @(); Groups = @() }
    foreach ($s in $drafts.Screens) { $views["d:$($s.id)"] = & $no @{ show = 'counts'; view = "s:$($s.id)"; label = 'serials'; site = ''; names = $true; policy = $true } $drafts }
    "{`"tvs`":$(ConvertTo-Json $tvs -Compress),`"views`":$(ConvertTo-Json $views -Compress),`"parts`":[$($parts -join ',')]}"
}

function Get-TdSignView {
    <# The library for the page. #>
    param([Parameter(Mandatory)]$Library)
    $part = { param($x) if ($x -is [Collections.IDictionary]) { $x } }
    [ordered]@{
        templates = @(foreach ($k in $script:SignTemplates.Keys) { $t = $script:SignTemplates[$k]; [ordered]@{ ref = "t:$k"; name = $t.name; layout = $t.layout; areas = $t.areas } })
        screens   = @($Library.Screens | ForEach-Object { [ordered]@{ id = $_['id']; name = $_['name']; rev = (Get-TdSignRev $_); live = (& $part $_['live']); draft = (& $part $_['draft']) } })
        playlists = @($Library.Playlists | ForEach-Object { [ordered]@{ id = $_['id']; name = $_['name']; rev = (Get-TdSignRev $_); live = (& $part $_['live']); draft = (& $part $_['draft']) } })
        groups    = @($Library.Groups | ForEach-Object { [ordered]@{ id = $_['id']; name = $_['name']; rev = (Get-TdSignRev $_); view = $_['view'] } })
        damaged   = [bool]$Library['Damaged']
        seconds   = $script:SignSeconds; items = $script:SignMaxItems
        widgets   = @(foreach ($k in $script:SignWidgets.Keys) { $w = $script:SignWidgets[$k]; [ordered]@{ kind = $k; group = $w.group; name = $w.name; text = $w.text; fits = @($w.fits); set = @($w.set); ask = [bool]$w['ask']; named = [bool]$w['named'] } }); fits = $script:SignFits; periods = $script:SignPeriods; rows = $script:SignRows; letters = $script:SignMaxText
    }
}

function Test-TdSignRef {
    <# Can a display show this? With Screen: can it be in a playlist? Only what is live. #>
    param($Ref, [Parameter(Mandatory)]$Library, [switch]$Screen)
    if ($Ref -isnot [string]) { return $false }
    if ($Ref -cmatch '\Ap:(.+)\z') { if ($Screen) { return $false }; $p = Find-TdSign $Library.Playlists $Matches[1]; return [bool]($p -and $p['live'] -is [Collections.IDictionary]) }
    [bool](Get-TdSignScreen $Ref $Library)
}

function Get-TdSignName { param($Sent) if ($Sent -is [string]) { (Limit-TdText $Sent 200).Replace('"', "'") } else { '' } }

function ConvertTo-TdSignItem {
    <# The items of a playlist, only the known fields. A text when something is wrong with them. #>
    param($Sent, [Parameter(Mandatory)]$Library)
    if ($Sent -isnot [array] -or $Sent.Count -gt $script:SignMaxItems) { return "A playlist has at most $script:SignMaxItems screens." }
    $out = [Collections.Generic.List[object]]::new()
    foreach ($i in $Sent) {
        if ($i -isnot [Collections.IDictionary] -or -not (Test-TdSignRef $i['view'] $Library -Screen)) { return 'One of these screens is not there anymore. Take it out first.' }
        $s = $i['seconds']; if (($s -isnot [int] -and $s -isnot [long]) -or $s -lt $script:SignSeconds[0] -or $s -gt $script:SignSeconds[1]) { return "Show each screen for $($script:SignSeconds[0]) to $($script:SignSeconds[1]) seconds." }
        $out.Add([ordered]@{ view = $i['view']; seconds = [int]$s })
    }
    , $out.ToArray()
}

function ConvertTo-TdSignScreen {
    <# A screen as it is saved, only the known fields. A text when something is wrong with it. Ready: also that nothing is left open, which Publish needs. #>
    param($Sent, [switch]$Ready)
    $n = if ($Sent -is [Collections.IDictionary] -and $Sent['layout'] -is [string] -and $script:SignLayouts.ContainsKey($Sent['layout'])) { $script:SignLayouts[$Sent['layout']] }; if (-not $n -or $Sent['areas'] -isnot [array] -or $Sent['areas'].Count -ne $n) { return 'Choose a layout.' }
    $words = { param($t) if ($null -eq $t -or ($t -is [string] -and $t.Length -le $script:SignMaxText)) { , (ConvertTo-TdSignText $t) } }; $long = "A message is text of $script:SignMaxText characters at most."
    $i = 0; $areas = [Collections.Generic.List[object]]::new()
    foreach ($a in $Sent['areas']) {
        $kind = if ($a -is [Collections.IDictionary] -and $a['kind'] -is [string] -and $a['kind'] -cin $script:SignWidgets.Keys) { $a['kind'] }; $size = $script:SignFits[$Sent['layout']][$i]; $i++
        if (-not $kind) { return 'Choose what each part of the screen shows.' }; $w = $script:SignWidgets[$kind]; if ($size -cnotin $w.fits) { return "$($w.name) does not fit there. Choose something else." }
        $o = [ordered]@{ kind = $kind }
        if ('site' -cin $w.set -and $null -ne $a['site'] -and $a['site'] -cne '') { if ($a['site'] -isnot [string] -or $a['site'].Length -gt 40 -or $a['site'] -match '[@,\p{C}]') { return 'This site cannot be used.' }; $o.site = $a['site'].Trim() }
        foreach ($k in 'period', 'rows') { if ($k -cin $w.set -and $null -ne $a[$k] -and $a[$k] -ne 0) { if (($a[$k] -isnot [int] -and $a[$k] -isnot [long]) -or $a[$k] -notin $(if ($k -eq 'period') { $script:SignPeriods } else { $script:SignRows })) { return 'This page is older than the server. Refresh it.' }; $o[$k] = [int]$a[$k] } }
        if ('text' -cin $w.set) { $t = & $words $a['text']; if ($null -eq $t) { return $long }; if ($Ready -and -not $t) { return 'Write the message first.' }; $o.text = $t }
        $areas.Add($o)
    }
    $strip = & $words $Sent['strip']; if ($null -eq $strip) { return $long }; $out = [ordered]@{ layout = $Sent['layout']; areas = $areas.ToArray() }; if ($strip) { $out.strip = $strip }; $out
}

function Get-TdSignUse {
    <# Who shows this now: displays and codes that wait (not by way of a group or a playlist), groups, and playlists, also their drafts. #>
    param([Parameter(Mandatory)][string]$Ref, [Parameter(Mandatory)]$Library, [Parameter(Mandatory)]$State)
    @{
        Tvs       = @(@($State.Tvs) + @($State.Codes) | Where-Object { $_ -and $_['view'] -ceq $Ref -and -not (Find-TdSign $Library.Groups $_['group']) })
        Groups    = @($Library.Groups | Where-Object { $_['view'] -ceq $Ref })
        Playlists = @($Library.Playlists | Where-Object { @(foreach ($k in 'live', 'draft') { if ($_[$k] -is [Collections.IDictionary]) { $_[$k]['items'] | Where-Object { $_ -and $_['view'] -ceq $Ref } } }).Count })
    }
}

function Get-TdSignReach {
    <# How many displays get this, also by way of a group or a playlist. #>
    param([Parameter(Mandatory)][string]$Ref, [Parameter(Mandatory)]$Library, [Parameter(Mandatory)]$State)
    @($State.Tvs | Where-Object { $r = Get-TdSignRef $_ $Library; $r -ceq $Ref -or ($r -cmatch '\Ap:(.+)\z' -and @((Find-TdSign $Library.Playlists $Matches[1])?['live']?['items'] | Where-Object { $_ -and $_['view'] -ceq $Ref }).Count) }).Count
}

function Set-TdSignView {
    <# Writes on a display what it shows. "show" is for a version from before there were screens: the plain list when it is that, and the counters for everything else. #>
    param([Parameter(Mandatory)]$Tv, [string]$View, [string]$Label, [string]$Group)
    $Tv['view'] = $View; $Tv['label'] = $Label; $Tv['group'] = $Group; $Tv['show'] = if ($View -ceq 't:list' -and $Label -and -not $Group) { $Label } else { 'counts' }
}

function Move-TdSignTv {
    <# Every display and waiting code that shows From gets To. With Group: those of that group leave it. Gives how many. #>
    param([string]$From, [string]$To, [string]$Group)
    $moved = @{ N = 0 }
    [void](Edit-TdTvState {
        param($tvList)
        $hit = @(@($tvList.Tvs) + @($tvList.Codes) | Where-Object { $_ -and $(if ($Group) { $_['group'] -ceq $Group } else { $_['view'] -ceq $From }) }); if (-not $hit.Count) { return $null }
        foreach ($t in $hit) { Set-TdSignView $t $To (Get-TdSignLabel $t) $(if ($Group) { '' } else { [string]$t['group'] }); $t['rev'] = (Get-TdSignRev $t) + 1 }
        $moved.N = $hit.Count; $true
    })
    $moved.N
}

function Invoke-TdLibraryChange {
    <# One address for every change in the library. do: save, publish, discard, rename, clone or delete. kind: screen, playlist or group.
       rev: what the page had. When somebody else changed it in between, nothing is saved. Publish is the only way from a draft to a TV. Groups have no draft: what they show changes at once. #>
    param([Parameter(Mandatory)]$Request)
    Invoke-TdChange $Request 'signage' {
        param($me, $sent)
        $kind = [string]$sent['kind']; $do = [string]$sent['do']; $name = Get-TdSignName $sent['name']; $id = [string]$sent['id']; $what = @{ screen = 'Screens'; playlist = 'Playlists'; group = 'Groups' }[$kind]; $instead = $sent['instead']
        if (-not $what -or $do -cnotin 'save', 'publish', 'discard', 'rename', 'clone', 'delete' -or ($kind -eq 'group' -and $do -cin 'publish', 'discard', 'clone')) { return New-TdAnswer 400 @{ message = 'This page is older than the server. Refresh it.' } }
        $ref = "$(@{ screen = 's'; playlist = 'p'; group = 'g' }[$kind]):$id"; $state = Read-TdTvState
        # What a screen or a playlist has in it, only the known fields, or a text when something is wrong.
        $read = { param($from, $lib, $ready) if ($kind -eq 'screen') { ConvertTo-TdSignScreen $from -Ready:$ready } else { $i = ConvertTo-TdSignItem $from['items'] $lib; if ($i -is [string]) { $i } elseif ($ready -and -not $i.Count) { 'Add a screen first.' } else { [ordered]@{ items = @($i) } } } }
        $did = Edit-TdLibrary {
            param($lib)
            $no = { param($code, $why, $more) @{ Code = $code; Why = $why; More = $more } }; $list = @($lib[$what]); $x = Find-TdSign $list $id; $new = -not $id
            if (-not $new -and -not $x) { return & $no 404 'This is not here anymore.' }
            if ($new -and $do -cne 'save') { return & $no 404 'This is not here anymore.' }
            if (-not $new -and $do -cne 'clone' -and ($sent['rev'] -isnot [int] -and $sent['rev'] -isnot [long] -or $sent['rev'] -ne (Get-TdSignRev $x))) { return & $no 409 "Somebody else changed `"$($x['name'])`" in between. Look at it again." }
            if ($do -cin 'rename', 'clone' -or ($do -ceq 'save' -and ($new -or $kind -eq 'group'))) {
                if (-not $name -or $name.Length -gt 40) { return & $no 400 'Give it a name of 1 to 40 characters.' }
                if (@($list | Where-Object { $_['name'] -eq $name -and ($do -ceq 'clone' -or [string]$_['id'] -cne $id) }).Count) { return & $no 400 'This name is taken already.' }
            }
            if (($new -or $do -ceq 'clone') -and $list.Count -ge $script:SignMax[$what.ToLowerInvariant()]) { return & $no 400 "$($script:SignMax[$what.ToLowerInvariant()]) at most. Delete one first." }
            $said = ''
            switch -CaseSensitive ($do) {
                'save' {
                    if ($kind -eq 'group') {
                        if (-not (Test-TdSignRef $sent['view'] $lib)) { return & $no 400 'Choose what the displays show.' }
                        if ($new) { $x = [ordered]@{ id = [guid]::NewGuid().ToString('N'); rev = 0 }; $list += $x }; $x['name'] = $name; $x['view'] = $sent['view']; $said = "shows $($x['view'])"; break
                    }
                    $part = & $read $(if ($kind -eq 'screen') { $sent['screen'] } else { $sent }) $lib $false; if ($part -is [string]) { return & $no 400 $part }
                    if ($new) { $x = [ordered]@{ id = [guid]::NewGuid().ToString('N'); name = $name; rev = 0; live = $null }; $list += $x }
                    $was = if ($x['live'] -is [Collections.IDictionary]) { & $read $x['live'] $lib $false }; $same = $was -and $was -isnot [string] -and (ConvertTo-Json $was -Depth 6 -Compress) -ceq (ConvertTo-Json $part -Depth 6 -Compress)
                    $x['draft'] = if ($same) { $null } else { $part }; $said = if ($kind -eq 'screen') { "draft with $(@($part.areas.kind) -join ', ')" } else { "draft with $(@($part.items).Count) screens" }
                }
                'publish' {
                    if ($x['draft'] -isnot [Collections.IDictionary]) { return & $no 400 'There is nothing to publish.' }
                    $part = & $read $x['draft'] $lib $true; if ($part -is [string]) { return & $no 400 $part }
                    $x['live'] = $part; $x['draft'] = $null; $said = "published to $(Get-TdSignReach $ref $lib $state) displays"
                }
                'discard' { if ($x['live'] -isnot [Collections.IDictionary]) { return & $no 400 'This was never published. Delete it if you do not need it.' }; $x['draft'] = $null; $said = 'draft discarded' }
                'rename' { $x['name'] = $name; $said = 'renamed' }
                'clone' {
                    # What was published stays published, and a draft stays a draft.
                    $x = [ordered]@{ id = [guid]::NewGuid().ToString('N'); name = $name; rev = 0; live = $x['live']; draft = $x['draft'] }; $said = "copy of $id"; $list += $x
                }
                'delete' {
                    $use = if ($kind -ne 'group') { Get-TdSignUse $ref $lib $state } else { @{ Tvs = @(); Groups = @(); Playlists = @() } }
                    if ($use.Tvs.Count + $use.Groups.Count + $use.Playlists.Count) {
                        if ($null -eq $instead) { return & $no 409 "`"$($x['name'])`" is in use." @{ inUse = [ordered]@{ displays = @($use.Tvs | ForEach-Object { $_['name'] }); groups = @($use.Groups | ForEach-Object { $_['name'] }); playlists = @($use.Playlists | ForEach-Object { $_['name'] }) } } }
                        if ($instead -ceq $ref -or -not (Test-TdSignRef $instead $lib -Screen:([bool]$use.Playlists.Count))) { return & $no 400 'Choose what to show instead.' }
                        foreach ($g in $use.Groups) { $g['view'] = $instead; $g['rev'] = (Get-TdSignRev $g) + 1 }
                        foreach ($p in $use.Playlists) { foreach ($k in 'live', 'draft') { if ($p[$k] -is [Collections.IDictionary]) { foreach ($i in $p[$k]['items']) { if ($i['view'] -ceq $ref) { $i['view'] = $instead } } } }; $p['rev'] = (Get-TdSignRev $p) + 1 }; $said = "deleted, $instead instead"
                    } else { $said = 'deleted' }
                    $list = @($list | Where-Object { [string]$_['id'] -cne $id })
                }
            }
            $x['rev'] = (Get-TdSignRev $x) + 1; $lib[$what] = $list; @{ Said = "$kind `"$($x['name'])`" $($x['id']) $said"; Id = $x['id']; Was = $x }
        }
        if ($did['Why']) { $b = @{ message = $did.Why }; if ($did['More']) { foreach ($k in $did.More.Keys) { $b[$k] = $did.More[$k] } }; return New-TdAnswer $did.Code $b }
        # The displays come after the library. A display that shows something that is gone has the counters, so there is nothing to see in between.
        if ($do -ceq 'delete') { $n = if ($kind -eq 'group') { Move-TdSignTv -Group $id -To ([string]$did.Was['view']) } elseif ($null -ne $instead) { Move-TdSignTv -From $ref -To ([string]$instead) } else { 0 }; if ($n) { $did.Said += ", $n displays changed" } }
        $view = Get-TdTvView (Read-TdTvState) $me.Access; $view.library = Get-TdSignView $did.Library; $view.id = $did.Id; $a = New-TdAnswer 200 $view; $a.Audit = $did.Said; $a
    }
}
