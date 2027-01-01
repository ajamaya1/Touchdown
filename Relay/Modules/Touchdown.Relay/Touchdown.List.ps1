<#
  Touchdown.List.ps1
  The list behind Live. It stays in memory, and only what changed in the table is read and made again.
  - After a start: first the keys of the last 7 days (who and when, no more). Then the setups that are not finished and the newest ones, so the page has something soon. The rest is read at once, and made piece by piece.
  - After that: only rows the table says it changed (Timestamp, which the table sets itself) since the last reading, with some overlap for writes that were still under way.
  - Now and then the keys are read again. That finds rows that were removed or are too old by now, and anything that was missed.
  A list is never changed once it is there. The next one is a copy, so a page that is being answered sees one or the other, and after an error the last one is still right.
  Each role has a list of its own, and so has each copy of the app.
  After a start the small server is busy with everything at once. So only one list at a time is filled: the second role gets its newest setups, and the rest when the first one has everything.
#>
$script:ListPiece          = 500      # the newest setups, which come first. Also the most that are made before the time is looked at again
$script:ListBudgetSeconds  = 2        # no further piece is begun after this long, so somebody gets an answer
$script:ListOverlapSeconds = 60       # read again this far back, by the clock of the table
$script:ListCheckSeconds   = 300      # how often the keys are read again. A removed row can stay on the page this long
$script:ListStepSeconds    = 180      # a page that was last here this long ago, or less, gets only what changed since
$script:ListNewHours       = 6        # when nobody looked for longer than this, it starts over, newest first
$script:ListSlowSeconds    = 1        # a search for what changed that takes longer than this is written in the log
$script:ListKeys           = '$select=PartitionKey,RowKey,Timestamp,LastSeenUtc'

function Set-TdPulse {
    <# Says that a list is still being worked on. Nobody else begins with it then, however long it takes on a busy server. See StuckSeconds. #>
    param([object[]]$Store)
    foreach ($s in $Store) { if ($s) { $s.MakingUtc = [DateTime]::UtcNow } }
}

function Test-TdFillLater {
    <# True while the list of the other role is being filled and began earlier. Not when nobody asks for that one any more. #>
    param([Parameter(Mandatory)][string]$Role, [Parameter(Mandatory)][DateTimeOffset]$Born)
    $x = (Get-TdLiveStore $(if ($Role -ceq 'admin') { 'viewer' } else { 'admin' })); $d = $x.Data
    [bool]($d -and $d.Todo -and $d.Born -lt $Born -and ([DateTime]::UtcNow - $(if ($x['MakingUtc'] -gt $d.ReadyUtc) { $x.MakingUtc } else { $d.ReadyUtc })).TotalSeconds -le 60)
}

function Get-TdRowMark {
    <# Tells one version of a row from another. Without the time of the table (it is always there in Azure) every column counts. #>
    param([Parameter(Mandatory)]$Row)
    $t = $Row.PSObject.Properties['Timestamp']?.Value
    if ($t -is [DateTime]) { [string]$t.Ticks } elseif ($t) { [string]$t } else { @($Row.PSObject.Properties.Value) -join [char]0 }
}

function New-TdListItem {
    <# One setup as the page gets it, with what is needed to find the setup that took its place. The row itself is only kept while time alone can still change the status.
       A row that cannot be read is no reason to show nobody anything: its text stays empty, so the page does not get it, digital signage does not count it either, the page says how many there are (skipped), and the log says which one. #>
    param([Parameter(Mandatory)]$Row, [Parameter(Mandatory)][string]$Mark, [string]$By, [Parameter(Mandatory)][string]$Role, [bool]$HasPolicy, [Parameter(Mandatory)][DateTimeOffset]$Now)
    $wall = ConvertTo-TdWallFact $Row $Now $HasPolicy
    try { if (-not $wall) { throw [FormatException]::new() }; $r = ConvertTo-TdLiveRun $Row -Replaced @{ [string]$Row.RowKey = $By } -HasPolicy $HasPolicy -Now $Now | Select-Object -First 1; if ($Role -cne 'admin') { $r = Hide-TdPrivate $r }; $json = ConvertTo-Json $r -Depth 30 -Compress
        $flip = if ($r.lastSeenUtc) { ([DateTimeOffset]$r.lastSeenUtc).AddMinutes($wall.Wait) } else { [DateTimeOffset]::MinValue } }
    catch {
        Write-Warning "Setup $($Row.RowKey) is left out of Live and Digital signage: it could not be read ($($_.Exception.GetType().Name))." -WarningAction Continue; $json = ''; $wall = $null; $p = { param($n) [string](Get-TdProp $Row $n) }; $u = { param($n) [string](ConvertTo-TdUtc (Get-TdProp $Row $n)) }
        $r = [pscustomobject]@{ deviceId = (& $p PartitionKey); serial = (& $p Serial); user = (& $p User); state = (& $p State); startedUtc = (& $u StartedUtc); lastSeenUtc = (& $u LastSeenUtc); firstSeenUtc = (& $u FirstSeenUtc); fromSetup = [bool](Get-TdProp $Row 'SetupUtc') }
        $flip = try { ([DateTimeOffset]$r.lastSeenUtc).AddMinutes($script:QuietMinutes) } catch { [DateTimeOffset]::MinValue }
    }
    $open = $flip -ge $Now          # at that very second it is not late yet
    [pscustomobject]@{
        Id = [string]$Row.RowKey; Device = [string]$r.deviceId; By = $By; Mark = $Mark; Until = $(if ($open) { $flip } else { [DateTimeOffset]::MaxValue }); Row = $(if ($open) { $Row }); Json = $json; Wall = $wall
        RowKey = [string]$Row.RowKey; PartitionKey = [string]$r.deviceId; Serial = [string]$r.serial; User = [string]$r.user; StartedUtc = [string]$r.startedUtc; Seen = [string]$r.lastSeenUtc; FirstSeenUtc = $r.firstSeenUtc; SetupUtc = $r.fromSetup
    }
}

function Add-TdListRow {
    <# Puts new or changed rows in the list, and makes those again that were or are replaced by one of them. Known and Changed are filled. Gone: removed ones, which may have replaced another. Wait: the computers that wait for longer than 7 days. #>
    param([Parameter(Mandatory)][hashtable]$Known, [Parameter(Mandatory)][hashtable]$Changed, [object[]]$Row, [object[]]$Gone, [object[]]$Wait, [object[]]$Pulse, [Parameter(Mandatory)][string]$Role, [bool]$HasPolicy, [Parameter(Mandatory)][DateTimeOffset]$Now)
    $fact = { param($x) @(foreach ($n in 'PartitionKey', 'Serial', 'User') { [string](Get-TdProp $x $n) }) + @(foreach ($n in 'FirstSeenUtc', 'StartedUtc') { [string](ConvertTo-TdUtc (Get-TdProp $x $n)) }) + [bool](Get-TdProp $x 'SetupUtc') -join '|' }
    $new = @{}; $moved = [Collections.Generic.List[object]]::new(); foreach ($g in $Gone) { if ($g) { $moved.Add($g) } }
    foreach ($r in $Row) {
        $id = [string]$r.RowKey; $old = $Known[$id]; $mark = Get-TdRowMark $r; if ($old -and $old.Mark -ceq $mark) { continue }
        $new[$id] = @{ Row = $r; Mark = $mark }; if (-not $old) { $moved.Add($r) } elseif ((& $fact $old) -cne (& $fact $r)) { $moved.Add($old); $moved.Add($r) }
    }
    $by = @{}; $near = @{}
    if ($moved.Count) {
        # Only computers with the same Intune device or serial number can matter. Twice: the neighbours, and theirs, because one can have replaced a neighbour too.
        $seed = $moved
        foreach ($turn in 1, 2) {
            $pc = [Collections.Generic.HashSet[string]]::new(); $sn = [Collections.Generic.HashSet[string]]::new()
            foreach ($x in $seed) { [void]$pc.Add([string]$x.PartitionKey); $s = ([string](Get-TdProp $x 'Serial')).Trim().ToLowerInvariant(); if ($s -and $s -notmatch $script:NoSerial) { [void]$sn.Add($s) } }
            $seed = [Collections.Generic.List[object]]::new()
            foreach ($x in $Known.Values) { if (-not $new.ContainsKey($x.Id) -and ($pc.Contains($x.PartitionKey) -or ($x.Serial -and $sn.Contains($x.Serial.Trim().ToLowerInvariant())))) { $seed.Add($x); if ($turn -eq 1) { $near[$x.Id] = $x } } }
            foreach ($x in $new.Values) { $seed.Add($x.Row) }
        }
        $by = Find-TdReplaced $seed
    }
    foreach ($id in $new.Keys) { Set-TdPulse $Pulse; $x = $new[$id]; $Changed[$id] = $Known[$id] = New-TdListItem $x.Row $x.Mark $(if ($moved.Count) { [string]$by[$id] } else { $Known[$id].By }) $Role $HasPolicy $Now }
    foreach ($x in $near.Values) {
        if ([string]$by[$x.Id] -ceq $x.By) { continue }
        $r = if ($x.Row) { $x.Row } else { @(Get-TdLiveRow -Days 7 -Where "PartitionKey eq '$($x.PartitionKey.Replace("'", "''"))' and RowKey eq '$($x.Id.Replace("'", "''"))'" ) + @($Wait) | Where-Object { $_ -and [string]$_.RowKey -ceq $x.Id } | Select-Object -First 1 }          # one that waits for weeks is not in the 7 days
        if ($r) { $Changed[$x.Id] = $Known[$x.Id] = New-TdListItem $r (Get-TdRowMark $r) ([string]$by[$x.Id]) $Role $HasPolicy $Now }
    }
}

function Get-TdListWatch {
    <# How long the searches for what changed took, for the log: a line when one is slow and the slowest of its hour so far, and one line for each hour. The table has no index on Timestamp, so this grows with everything that is kept. #>
    param($Last, [Parameter(Mandatory)][double]$Seconds, [Parameter(Mandatory)][DateTimeOffset]$Now, [Parameter(Mandatory)][string]$Role)
    $say = { param($x) $x.ToString('0.0', [cultureinfo]::InvariantCulture) }; $w = if ($Last) { $Last.Clone() }
    if (-not $w -or ($Now - $w.From).TotalHours -ge 1) {
        if ($w) { $line = "Live ($Role): $($w.Times) searches for what changed since $($w.From.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ')), the slowest took $(& $say $w.Worst) s."; if ($w.Worst -gt $script:ListSlowSeconds) { Write-Warning $line -WarningAction Continue } else { Write-Host $line } }
        $w = @{ From = $Now; Times = 0; Worst = 0.0 }
    }
    $w.Times++; if ($Seconds -gt $w.Worst) { $w.Worst = $Seconds; if ($Seconds -gt $script:ListSlowSeconds) { Write-Warning "Live ($Role): the search for what changed took $(& $say $Seconds) s." -WarningAction Continue } }; $w
}

function New-TdList {
    <# The next list, made from the last one. #>
    param($Last, [Parameter(Mandatory)][ValidateSet('admin', 'viewer')][string]$Role)
    $now = [DateTimeOffset]::UtcNow; $watch = [Diagnostics.Stopwatch]::StartNew(); $policy = Test-TdHasPolicy -Unknown $(if ($Last) { $Last.HasPolicy } else { $true })
    if ($Last -and ($Last.HasPolicy -ne $policy -or ($now - $Last.Since).TotalHours -gt $script:ListNewHours)) { $Last = $null }
    # Filling: one at a time. The first time it waits for its turn. Later it leaves the rest for the next list, and only looks at what changed.
    $fill = Get-TdStore 'Fill'; $born = if ($Last) { $Last.Born } else { $now }; $turn = $false; $pulse = @(Get-TdLiveStore $Role); $later = $Last -and $Last.Todo -and (Test-TdFillLater $Role $born)
    if (-not $Last -or ($Last.Todo -and -not $later)) {
        $turn = $fill.Gate.Wait([int](1000 * $(if ($Last) { 0 } else { $script:WaitSeconds })))
        if (-not $turn -and $fill['MakingUtc'] -and ([DateTime]::UtcNow - $fill.MakingUtc).TotalSeconds -le $script:StuckSeconds) { if ($Last) { $later = $true } else { throw [TimeoutException]::new('Another list is being made. Try again in a moment.') } }
        if (-not $later) { $pulse += $fill }; Set-TdPulse $pulse
    }
    try {
    $known = if ($Last) { $Last.Known.Clone() } else { @{} }; $todo = [Collections.Generic.Queue[object]]::new(); if ($Last) { foreach ($x in $Last.Todo) { $todo.Enqueue($x) } }
    $wait = @(Get-TdWaitingRow | Where-Object { $_ }); $waits = [Collections.Generic.HashSet[string]]::new(); foreach ($r in $wait) { [void]$waits.Add([string]$r.RowKey) }          # pre-provisioned computers last heard from before these 7 days
    # That list is shared for a minute, so it can be older than what is here. Once its person has started a computer, the old row must not come back.
    $older = { param($r) $x = $known[[string]$r.RowKey]; if (-not $x) { return $false }; $a = 0L; $b = 0L; $x.Seen -gt [string](ConvertTo-TdUtc $r.LastSeenUtc) -or ([long]::TryParse($x.Mark, [ref]$a) -and [long]::TryParse((Get-TdRowMark $r), [ref]$b) -and $a -gt $b) }
    $since = if ($Last) { $Last.Since }; $checked = if ($Last) { $Last.CheckedUtc }; $changed = @{}; $gone = [Collections.Generic.List[object]]::new(); $table = $now; $at = [ref]$table          # the clock of the table, apart from our own
    if (-not $Last) {
        $keys = @(Get-TdLiveRow -Days 7 -Select $script:ListKeys -At $at | Sort-Object { ConvertTo-TdUtc $_.LastSeenUtc } -Descending); $since = $at.Value.AddSeconds(-$script:ListOverlapSeconds); $checked = $now
        if ($keys.Count) { $todo.Enqueue(@{ From = (ConvertTo-TdUtc $keys[[Math]::Min($script:ListPiece, $keys.Count) - 1].LastSeenUtc) }) }
        if ($keys.Count -gt $script:ListPiece) { $todo.Enqueue(@{ To = $todo.Peek().From }) }
    } elseif (-not $todo.Count -and ($now - $checked).TotalSeconds -ge $script:ListCheckSeconds) {
        $there = [Collections.Generic.HashSet[string]]::new()
        foreach ($k in Get-TdLiveRow -Days 7 -Select $script:ListKeys) {
            [void]$there.Add([string]$k.RowKey); $t = $k.PSObject.Properties['Timestamp']?.Value; $old = $known[[string]$k.RowKey]
            if ($t -and (-not $old -or $old.Mark -cne (Get-TdRowMark $k))) { $t = [DateTimeOffset]$t; if ($t -lt $since) { $since = $t } }          # missed: read from there on
        }
        foreach ($x in @($known.Values)) { if (-not $there.Contains($x.Id) -and -not $waits.Contains($x.Id)) { $gone.Add($x); $known.Remove($x.Id) } }; $checked = $now
    }
    if ($Last) { $week = $now.AddDays(-7).ToString('yyyy-MM-ddTHH:mm:ssZ'); foreach ($i in $Last.Waits) { $x = $known[$i]; if ($x -and -not $waits.Contains($i) -and $x.Seen -lt $week) { $gone.Add($x); $known.Remove($i) } } }          # waits no more, and did not come back either
    $at.Value = $now; $first = $true; $filling = $todo.Count -gt 0 -and -not $later; $slow = $null
    while ($true) {
        if ($first) {
            $piece = if (-not $Last -and $todo.Count) { $todo.Dequeue() }; $took = [Diagnostics.Stopwatch]::StartNew()
            $where = @("Timestamp ge datetime'$($since.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ss.fffffffZ'))'"; if (-not $Last) { "(State ne 'completed' and State ne 'failed')"; if ($piece) { "LastSeenUtc ge '$($piece.From)'" } }) -join ' or '
            $rows = @(Get-TdLiveRow -Days 7 -Where "($where)" -At $at); if ($Last) { $slow = Get-TdListWatch $Last.Slow $took.Elapsed.TotalSeconds $now $Role }
            $have = [Collections.Generic.HashSet[string]]::new(); foreach ($r in $rows) { [void]$have.Add([string]$r.RowKey) }; $rows += @(foreach ($r in $wait) { if (-not $have.Contains([string]$r.RowKey) -and -not (& $older $r)) { $r } })
        } else {
            $piece = $todo.Dequeue(); $new = { param($from) foreach ($r in $from) { if (-not $known.ContainsKey([string]$r.RowKey)) { $r } } }          # one that is here already is as new, or newer
            if ($piece.ContainsKey('To')) {
                # All the rest at once, because each search goes over the whole table. The rows wait here for their turn.
                $rest = @(& $new (Get-TdLiveRow -Days 7 -Where "LastSeenUtc le '$($piece.To)'") | Sort-Object { ConvertTo-TdUtc $_.LastSeenUtc } -Descending)
                for ($i = 0; $i -lt $rest.Count; $i += $script:ListPiece) { $todo.Enqueue(@{ Rows = $rest[$i..([Math]::Min($i + $script:ListPiece, $rest.Count) - 1)] }) }
                $piece = if ($todo.Count) { $todo.Dequeue() } else { @{ Rows = @() } }
            }
            $rows = @(& $new $piece.Rows)
        }
        Add-TdListRow -Known $known -Changed $changed -Row $rows -Gone $(if ($first) { $gone.ToArray() }) -Wait $wait -Pulse $pulse -Role $Role -HasPolicy $policy -Now $now
        if (-not $Last -or $later -or -not $todo.Count -or (-not $first -and $watch.Elapsed.TotalSeconds -ge $script:ListBudgetSeconds)) { break }; $first = $false          # the very first time it stops here, so the page has something
    }
    foreach ($x in @($known.Values)) { if ($x.Until -lt $now) { $changed[$x.Id] = $known[$x.Id] = New-TdListItem $x.Row $x.Mark $x.By $Role $policy $now } }          # not heard from for a while
    # What changed, for the pages that have the rest already.
    $epoch, $rev, $floor = if ($Last) { $Last.Epoch, $Last.Rev, $Last.Floor } else { [guid]::NewGuid().ToString('N'), 0, 0 }
    $steps = [Collections.Generic.List[object]]::new(); if ($Last) { foreach ($s in $Last.Steps) { if (($now - $s.Utc).TotalSeconds -le $script:ListStepSeconds) { $steps.Add($s) } else { $floor = $s.Rev } } }
    $left = @(foreach ($x in $gone) { if (-not $known.ContainsKey($x.Id)) { $x.Id } })
    if ($changed.Count -or $left.Count) { $rev++; $steps.Add(@{ Rev = $rev; Utc = $now; Ids = @($changed.Keys) + $left }) }
    $more = [ordered]@{ version = Get-TdSetting TOUCHDOWN_VERSION ''; trouble = Get-TdTrouble }; if (-not $policy) { $more.noPolicy = $true }; if ($todo.Count) { $more.partial = $true }
    $bad = 0; foreach ($x in $known.Values) { if (-not $x.Json) { $bad++ } }; if ($bad) { $more.skipped = $bad }
    if ($filling -and $todo.Count -and (Test-TdFillLater $Role $born)) { $filling = $false }          # it leaves the rest to the other one, so there is no hurry to make the next list. Also true for its very first list
    @{ Known = $known; Waits = $waits; HasPolicy = $policy; Since = $at.Value.AddSeconds(-$script:ListOverlapSeconds); CheckedUtc = $checked; Todo = $todo.ToArray(); Slow = $slow; Hurry = $filling; Born = $born; Epoch = $epoch; Rev = $rev; Floor = $floor; Steps = $steps.ToArray(); More = (ConvertTo-Json $more -Depth 5 -Compress) }
    } finally { if ($turn) { [void]$fill.Gate.Release() } }
}

function Get-TdListRole {
    <# The role whose list digital signage counts. Both have the same facts. One that is whole costs the least, then the one that is being filled already, so a screen on the wall never begins a second one. #>
    $best = 'viewer'; $top = -1
    foreach ($r in 'viewer', 'admin') {
        $s = Get-TdLiveStore $r; $d = $s.Data; $n = if ($d -and ([DateTimeOffset]::UtcNow - $d.Since).TotalHours -lt $script:ListNewHours) { if (-not $d.Todo) { 3 } elseif (Test-TdFillLater $r $d.Born) { 1 } else { 2 } } elseif (-not $d -and $s['MakingUtc']) { 2 } else { 0 }
        if ($n -gt $top) { $best = $r; $top = $n }
    }
    $best
}

function Get-TdListFact {
    <# What digital signage counts: the facts of the setups that were not replaced, in the order of the table, because the first one decides how a group tag is written.
       A setup that is too old by now can stay in the list for some minutes. It does not count, unless it waits for its person. Item: the whole entry of the list, which also has the person. #>
    param([Parameter(Mandatory)][hashtable]$List, [switch]$Item)
    $week = [DateTime]::UtcNow.AddDays(-7).ToString('yyyy-MM-ddTHH:mm:ssZ'); $fact = [Collections.Generic.SortedDictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($x in $List.Known.Values) { $old = [string]::CompareOrdinal($x.Seen, $week) -lt 0; if (-not $x.By -and (-not $old -or $List.Waits.Contains($x.Id))) { $fact["$([int]$old)$($x.PartitionKey)`0$($x.Id)"] = if ($Item) { $x } else { $x.Wall } } }
    $fact.Values
}

function Get-TdListChange {
    <# The numbers of the setups that changed after this mark, or $null when the page has to get everything: it has nothing yet, was away for too long, or has it from another copy of the app. #>
    param([Parameter(Mandatory)][hashtable]$List, [string]$Since)
    if ($Since -cnotmatch '\A([0-9a-f]{32})\.(\d{1,9})\z' -or $Matches[1] -cne $List.Epoch) { return $null }
    $rev = [int]$Matches[2]; if ($rev -lt $List.Floor -or $rev -gt $List.Rev) { return $null }
    $ids = [Collections.Generic.HashSet[string]]::new(); foreach ($s in $List.Steps) { if ($s.Rev -gt $rev) { foreach ($i in $s.Ids) { [void]$ids.Add($i) } } }
    , $ids
}
