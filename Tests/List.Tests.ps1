# The list behind Live: kept in memory, and only what changed is read again. Run with PowerShell 7. The table is a pretend one that understands the questions the relay asks.
$root = Split-Path $PSScriptRoot; . "$PSScriptRoot\Assert.ps1"; Set-StrictMode -Off
Import-Module "$root\Relay\Modules\Touchdown.Relay" -Force; $mod = Get-Module Touchdown.Relay; $storage = $env:TOUCHDOWN_STORAGE; $env:TOUCHDOWN_STORAGE = 'pretend'
function New-Row { param([string]$Id, [double]$DaysAgo = 0, [hashtable]$More = @{})
    $t = [DateTime]::UtcNow.AddDays(-$DaysAgo); $u = { param($x) $x.ToString('yyyy-MM-ddTHH:mm:ssZ') }
    $r = [ordered]@{ PartitionKey = "pc-$Id"; RowKey = $Id; DeviceName = "PC-$Id"; Serial = "SN$Id"; User = 'pat@contoso.example'; State = 'completed'; StartedUtc = (& $u $t.AddHours(-1)); FirstSeenUtc = (& $u $t.AddHours(-1)); SetupUtc = (& $u $t.AddHours(-1)); FinishedUtc = (& $u $t); LastSeenUtc = (& $u $t); LastSeq = 5; NewsSeq = 5; DoneSeq = 5; OsBuild = '1'; ChecksJson = '[]'; Decision = 'accepted'; AcceptedUtc = (& $u $t); RecordId = "TD-202612-$Id"; LogJson = '[{"seq":1,"timeUtc":"2026-12-19T15:03:00Z","type":"info","itemId":"","status":"","detail":"never read for the list"}]' }
    foreach ($k in $More.Keys) { $r[$k] = $More[$k] }; $r }
function Set-Row { param($Row, $At) & $mod { param($r, $at) $r['Timestamp'] = $(if ($at) { $at } else { [DateTime]::UtcNow + $script:Skew }).ToString('yyyy-MM-ddTHH:mm:ss.fffffffZ'); $script:Table[$r.RowKey] = $r } $Row $At }
function Reset-Table { & $mod { $script:Table = @{}; $script:Asked = [Collections.Generic.List[string]]::new(); $script:Skew = [TimeSpan]::Zero; $script:Down = 0; $script:PolicyNow = $true; $script:Made = 0; $script:Box = @() } }
function Step-List { param($Last, $Role = 'admin') $d = & $mod { param($l, $r) New-TdList -Last $l -Role $r } $Last $Role; $d.FromUtc = $d.ReadyUtc = [DateTime]::UtcNow; $d }
function Get-Whole { param($Role = 'admin') $d = Step-List $null $Role; while ($d.Todo) { $d = Step-List $d $Role }; $d }
function Get-Words { param($List) (@($List.Known.Values | Sort-Object Id | ForEach-Object Json) -join "`n") }
function Get-Questions { & $mod { $script:Asked -join "`n"; $script:Asked.Clear() } }
& $mod {
    $script:LiveWas = ${function:script:ConvertTo-TdLiveRun}; function script:ConvertTo-TdLiveRun { param($Row, $LogRunId, [switch]$All, $Replaced, $HasPolicy, $Now) $script:Made++; & $script:LiveWas @PSBoundParameters }
    function script:Get-TdStorageHeader { @{} }; function script:Get-TdTrouble { }; function script:Get-TdWaitingRow { foreach ($i in $script:Box) { [pscustomobject]$script:Table[$i] } }; function script:Test-TdHasPolicy { param($Unknown) if ($null -eq $script:PolicyNow) { $Unknown } else { $script:PolicyNow } }
    function script:Get-TdRun { param($DeviceId, $RunId) $r = $script:Table[$RunId]; if ($r) { [pscustomobject]$r } }
    # Understands: and, or, ge, le, lt, eq, ne, on text and on the time of the table. Gives at most 3 rows at once, like a page of the table.
    function script:Invoke-RestMethod { param($Uri, $Headers, $ResponseHeadersVariable, $TimeoutSec)
        $script:Asked.Add([uri]::UnescapeDataString($Uri)); if ($script:Down -and -not --$script:Down) { throw 'the table is down' }
        $filter = [uri]::UnescapeDataString([regex]::Match($Uri, 'filter=([^&]+)').Groups[1].Value); $want = [regex]::Match($Uri, '\$select=([\w,]+)').Groups[1].Value -split ','; $skip = [int][regex]::Match($Uri, 'NextRowKey=(\d+)').Groups[1].Value
        $code = [regex]::Replace($filter, "(\w+) (ge|le|lt|eq|ne) (datetime)?'([^']*)'", { param($m) "([string]::CompareOrdinal([string]`$r['$($m.Groups[1].Value)'], '$($m.Groups[4].Value)') -$($m.Groups[2].Value) 0)" }) -replace '\band\b', '-and' -replace '\bor\b', '-or'
        $test = [scriptblock]::Create("param(`$r) $code"); $all = @($script:Table.Values | Sort-Object { $_.RowKey } | Where-Object { & $test $_ }); $h = @{ Date = @(([DateTime]::UtcNow + $script:Skew).ToString('R')) }
        if ($all.Count -gt $skip + 3) { $h['x-ms-continuation-NextPartitionKey'] = @('p'); $h['x-ms-continuation-NextRowKey'] = @("$($skip + 3)") }; Set-Variable $ResponseHeadersVariable $h -Scope 1
        [pscustomobject]@{ value = @($all | Select-Object -Skip $skip -First 3 | ForEach-Object { $x = [ordered]@{}; foreach ($n in $want) { if ($_.Contains($n)) { $x[$n] = $_[$n] } }; ConvertTo-Json $x | ConvertFrom-Json }) } }
}
$piece, $budget, $check = & $mod { $script:ListPiece; $script:ListBudgetSeconds; $script:ListCheckSeconds }
try {
Describe 'The list behind Live' {
    It 'begins with what is open and what is newest, and gets the older days piece by piece' {
        Reset-Table; & $mod { $script:ListPiece = 2; $script:ListBudgetSeconds = 0 }; $n = 0; foreach ($d in 0.1, 1, 2, 3, 4, 5) { Set-Row (New-Row "r$((++$n))" $d) ([DateTime]::UtcNow.AddDays(-$d)) }; Set-Row (New-Row 'old' 8); Set-Row (New-Row 'box' 6 @{ State = 'setup' }) ([DateTime]::UtcNow.AddDays(-6))
        try {
            $d = Step-List; Assert-Equal (($d.Known.Keys | Sort-Object) -join ',') 'box,r1,r2'; Assert-True ($d.More -match '"partial":true'); Assert-Equal $d.Hurry $true
            $d = Step-List $d; Assert-Equal (($d.Known.Keys | Sort-Object) -join ',') 'box,r1,r2,r3,r4'; $d = Step-List $d; $d = Step-List $d; Assert-Equal $d.Known.Count 7; Assert-True ($d.More -notmatch 'partial'); $d = Step-List $d; Assert-Equal $d.Hurry $false
        } finally { & $mod { param($p, $b) $script:ListPiece = $p; $script:ListBudgetSeconds = $b } $piece $budget }
    }
    It 'then reads and makes only what changed, and never asks for a log' {
        Reset-Table; foreach ($i in 1..9) { Set-Row (New-Row "r$i" 1) ([DateTime]::UtcNow.AddDays(-1)) }; $a = Get-Whole; [void](Get-Questions); & $mod { $script:Made = 0 }
        $r = New-Row 'r4' 0 @{ LastSeq = 6 }; Set-Row $r; $b = Step-List $a; Assert-Equal (& $mod { $script:Made }) 1; Assert-Equal $b.Rev ($a.Rev + 1); Assert-Equal ($b.Steps[-1].Ids -join ',') 'r4'; Assert-Equal ($b.Known['r4'].Json | ConvertFrom-Json).lastSeq 6
        Assert-Equal ($a.Known['r4'].Json | ConvertFrom-Json).lastSeq 5 'the last list is as it was'
        $c = Step-List $b; Assert-Equal (& $mod { $script:Made }) 1 'seen again because of the overlap, and not made again'; Assert-Equal $c.Rev $b.Rev; $q = Get-Questions; Assert-Equal @($q -split "`n").Count 2; Assert-True ($q -match "Timestamp ge datetime'"); Assert-True ($q -notmatch 'LogJson')
    }
    It 'goes by the clock of the table and finds a write that was late' {
        foreach ($skew in -20, 0, 20) {
            Reset-Table; & $mod { param($m) $script:Skew = [TimeSpan]::FromMinutes($m) } $skew; Set-Row (New-Row 'r1'); $a = Get-Whole
            Set-Row (New-Row 'late') ([DateTime]::UtcNow.AddMinutes($skew).AddSeconds(-40)); Set-Row (New-Row 'now'); $b = Step-List $a; Assert-Equal (($b.Known.Keys | Sort-Object) -join ',') 'late,now,r1' "$skew minutes"
        }
    }
    It 'reads the keys again now and then: removed rows go, and a missed one is found' {
        Reset-Table; foreach ($i in 1..4) { Set-Row (New-Row "r$i") }; $a = Get-Whole; Set-Row (New-Row 'missed') ([DateTime]::UtcNow.AddHours(-2)); $r = New-Row 'r3' 0 @{ LastSeq = 9 }; Set-Row $r ([DateTime]::UtcNow.AddHours(-1)); & $mod { $script:Table.Remove('r2') }; [void](Get-Questions)
        $b = Step-List $a; Assert-Equal $b.Known.Count 4 'not yet'; [void](Get-Questions); $b.CheckedUtc = $b.CheckedUtc.AddSeconds(-$check); $c = Step-List $b; Assert-Equal (($c.Known.Keys | Sort-Object) -join ',') 'missed,r1,r3,r4'; Assert-Equal ($c.Known['r3'].Json | ConvertFrom-Json).lastSeq 9
        Assert-Equal (($c.Steps[-1].Ids | Sort-Object) -join ',') 'missed,r2,r3'; Assert-True ((Get-Questions) -match '\$select=PartitionKey,RowKey,Timestamp,LastSeenUtc(\n|\z|&)'); Assert-Equal $c.Known.ContainsKey('r2') $false
    }
    It 'keeps a pre-provisioned computer that waits for weeks, until it waits no more' {
        Reset-Table; Set-Row (New-Row 'r1'); Set-Row (New-Row 'box' 20 @{ State = 'setup' }); & $mod { $script:Box = @('box') }; $a = Get-Whole; Assert-Equal $a.Known.Count 2; $b = Step-List $a; Assert-Equal $b.Rev $a.Rev 'not made again'
        $b.CheckedUtc = $b.CheckedUtc.AddHours(-1); $c = Step-List $b; Assert-Equal $c.Known.Count 2 'the keys of 7 days do not have it'; & $mod { $script:Box = @() }; $d = Step-List $c; Assert-Equal (($d.Known.Keys) -join ',') 'r1'; Assert-Equal ($d.Steps[-1].Ids -join ',') 'box'
        Set-Row (New-Row 'box'); Assert-Equal (Step-List $c).Known.Count 2 'back with its person'
    }
    It 'is at any time the same as a list that was read from the beginning' {
        Reset-Table; $dice = [Random]::new(11); $list = $null; $n = 0; $left = { @(& $mod { $script:Table.Keys } | Sort-Object) }
        foreach ($round in 1..40) {
            foreach ($i in 1..3) {
                $ids = & $left; $id = if ($ids) { $ids[$dice.Next($ids.Count)] }
                switch ($dice.Next(5)) {
                    0 { if ($id) { & $mod { param($i) $script:Table.Remove($i) } $id; if ($list) { $list.CheckedUtc = $list.CheckedUtc.AddHours(-1) } } }
                    1 { if ($id) { $r = New-Row $id ($dice.NextDouble() / 10); foreach ($k in 'Serial', 'PartitionKey') { $r[$k] = & $mod { param($i, $k) $script:Table[$i][$k] } $id $k }; $r.State = 'setup'; Set-Row $r } }
                    default { $n++; $r = New-Row "n$n" ($dice.NextDouble() * 5) @{ Serial = "S$($dice.Next(6))"; PartitionKey = "P$($dice.Next(8))" }; if ($dice.Next(3) -eq 0) { $r.Serial = 'System Serial Number' }; Set-Row $r }
                }
            }
            $list = Step-List $list; if (-not $list.Todo) { $new = Get-Whole; $new.Known.Count | Should Be $list.Known.Count; Assert-Equal (Get-Words $list) (Get-Words $new) "round $round" }
        }
        Assert-True ((Get-Words $list) -match '"status":"replaced"') 'some took the place of others'
    }
    It 'asks the table twice for setups after a start, however many there are' {
        Reset-Table; & $mod { $script:ListPiece = 2 }; foreach ($i in 1..9) { Set-Row (New-Row "r$i" ($i / 2)) ([DateTime]::UtcNow.AddDays(-$i / 2)) }
        try { $d = Step-List; Assert-Equal (($d.Known.Keys | Sort-Object) -join ',') 'r1,r2'; while ($d.Todo) { $d = Step-List $d }; Assert-Equal $d.Known.Count 9; $q = @((Get-Questions) -split "`n" | Where-Object { $_ -notmatch 'NextRowKey' }); Assert-Equal @($q -match "LastSeenUtc le '").Count 1; Assert-Equal @($q -match "ne 'completed'").Count 1 }
        finally { & $mod { param($p) $script:ListPiece = $p } $piece }
    }
    It 'takes the newest of a row that changed while the older ones waited for their turn' {
        Reset-Table; & $mod { $script:ListPiece = 2; $script:ListBudgetSeconds = 0 }; foreach ($i in 1..9) { Set-Row (New-Row "r$i" ($i / 2)) ([DateTime]::UtcNow.AddDays(-$i / 2)) }
        try { $d = Step-List (Step-List); Assert-Equal $d.Known.ContainsKey('r9') $false; Assert-True ($d.Todo[-1].Rows.RowKey -contains 'r9'); Set-Row (New-Row 'r9' 0 @{ LastSeq = 9 }); while ($d.Todo) { $d = Step-List $d }; Assert-Equal ($d.Known['r9'].Json | ConvertFrom-Json).lastSeq 9; Assert-Equal $d.Known.Count 9 }
        finally { & $mod { param($p, $b) $script:ListPiece = $p; $script:ListBudgetSeconds = $b } $piece $budget }
    }
    It 'never goes back to an older copy of a computer that waited, when its person starts it' {
        $box = @{ State = 'setup'; User = ''; Decision = ''; AcceptedUtc = '' }; $was = & $mod { ${function:script:Get-TdWaitingRow} }; & $mod { function script:Get-TdWaitingRow { $script:Stale } }
        try {
            foreach ($next in @{ State = 'active'; LastSeq = 9 }, @{ State = 'setup'; LastSeq = 9; ContinuedSeq = 9 }) {
                Reset-Table; Set-Row (New-Row 'r1'); Set-Row (New-Row 'box' 20 $box) ([DateTime]::UtcNow.AddDays(-20)); & $mod { $script:Stale = @([pscustomobject]([ordered]@{} + $script:Table['box'])) }
                $a = Get-Whole; Assert-Equal $a.Known.Count 2; Set-Row (New-Row 'box' 0 $next); $d = $a
                foreach ($i in 1..4) { if ($i -eq 3) { & $mod { $script:Table['box'].Timestamp = [DateTime]::UtcNow.AddMinutes(-5).ToString('yyyy-MM-ddTHH:mm:ss.fffffffZ') } }; $d = Step-List $d; Assert-Equal ($d.Known['box'].Json | ConvertFrom-Json).lastSeq 9 "step $i"; if ($i -gt 1) { Assert-Equal $d.Rev ($a.Rev + 1) 'changed once' } }          # from 3 on, the search does not find it any more
                & $mod { $script:Stale = @() }; $d = Step-List $d; Assert-Equal ($d.Known['box'].Json | ConvertFrom-Json).lastSeq 9 'and it stays when it waits no more'
            }
            # Set up again by another computer row: it is replaced at once, not after a minute.
            Reset-Table; Set-Row (New-Row 'box' 20 $box) ([DateTime]::UtcNow.AddDays(-20)); & $mod { $script:Stale = @([pscustomobject]([ordered]@{} + $script:Table['box'])) }; $a = Get-Whole; Set-Row (New-Row 'again' 0 @{ PartitionKey = 'pc-box'; Serial = 'SNbox' }); Assert-Equal (Step-List $a).Known['box'].By 'again'
        } finally { & $mod { param($w) Set-Item function:script:Get-TdWaitingRow $w } $was }
    }
    It 'sees that a computer is quiet, also when a list was made in the very second it happened, and by the clock of the relay' {
        $q = & $mod { $script:QuietMinutes }; $row = New-Row 'r1' 0 @{ State = 'active'; Decision = ''; AcceptedUtc = ''; LastSeenUtc = '2026-12-31T10:00:00Z' }; $flip = ([DateTimeOffset]'2026-12-31T10:00:00Z').AddMinutes($q)
        $x = & $mod { param($r, $n) New-TdListItem ([pscustomobject]$r) '1' '' admin $true $n } $row $flip; Assert-Equal $x.Until $flip; Assert-True $x.Row; Assert-Equal ($x.Json | ConvertFrom-Json).status 'progress'
        $x = & $mod { param($r, $n) New-TdListItem ([pscustomobject]$r) '1' '' admin $true $n } $row $flip.AddTicks(1); Assert-Equal ($x.Json | ConvertFrom-Json).status 'quiet'; Assert-Equal $x.Wall.Is 'needsAttention'; Assert-True ($null -eq $x.Row)
        foreach ($skew in -20, 20) {
            Reset-Table; & $mod { param($m) $script:Skew = [TimeSpan]::FromMinutes($m) } $skew; Set-Row (New-Row 'busy' 0 @{ State = 'active'; Decision = ''; AcceptedUtc = '' }); $l = New-Row 'still' ((3 + $q) / 1440) @{ State = 'active'; Decision = ''; AcceptedUtc = '' }; Set-Row $l
            $d = Step-List (Get-Whole); Assert-Equal "$(($d.Known['busy'].Json | ConvertFrom-Json).status) $(($d.Known['still'].Json | ConvertFrom-Json).status)" 'progress quiet' "$skew minutes"
        }
    }
    It 'sees after an hour that a prepared computer with a person went silent, and waits for nothing when nobody touched it' {
        $box = @{ State = 'setup'; Decision = ''; AcceptedUtc = ''; ChecksJson = '[{"id":"a","name":"A","required":true,"setup":true,"status":"ok"}]' }; $seen = [DateTimeOffset]'2026-12-31T10:00:00Z'; $make = { param($r, $n) & $mod { param($r, $n) New-TdListItem ([pscustomobject]$r) '1' '' admin $true $n } $r $n }
        $row = New-Row 'r1' 0 ($box + @{ LastSeenUtc = '2026-12-31T10:00:00Z' }); foreach ($min in 1, 11, 60) { $x = & $make $row $seen.AddMinutes($min); Assert-Equal "$(($x.Json | ConvertFrom-Json).status) $($x.Wall.Is)" 'progress inProgress' "$min"; Assert-Equal $x.Until $seen.AddMinutes(60); Assert-True $x.Row }
        $x = & $make $row $seen.AddMinutes(60).AddTicks(1); Assert-Equal "$(($x.Json | ConvertFrom-Json).status) $($x.Wall.Is)" 'quiet needsAttention'; Assert-True ($null -eq $x.Row)
        $row.User = ''; $x = & $make $row $seen.AddMinutes(61); Assert-Equal "$(($x.Json | ConvertFrom-Json).status) $($x.Wall.Is)" 'ready preProvisioned'; Assert-True ($null -eq $x.Row)
        $row.ContinuedSeq = 9; foreach ($t in @(60, 'ready preProvisioned'), @(61, 'quiet needsAttention')) { $x = & $make $row $seen.AddMinutes($t[0]); Assert-Equal "$(($x.Json | ConvertFrom-Json).status) $($x.Wall.Is)" $t[1] 'switched on again' }
        # Nothing new from the computer, only time.
        Reset-Table; Set-Row (New-Row 'r1' (30 / 1440) $box); $a = Get-Whole; Assert-Equal ($a.Known['r1'].Json | ConvertFrom-Json).status 'progress'; $x = $a.Known['r1']; $x.Until = [DateTimeOffset]::UtcNow.AddSeconds(-1); $x.Row.LastSeenUtc = [DateTime]::UtcNow.AddMinutes(-61); & $mod { $script:Table.r1.Timestamp = '2026-01-01T00:00:00.0000000Z' }
        $b = Step-List $a; Assert-Equal ($b.Known['r1'].Json | ConvertFrom-Json).status 'quiet'
    }
    It 'gets another mark when it was made without its turn' {
        Reset-Table; Set-Row (New-Row 'r1'); $clean = { & $mod { $s = Get-TdStore 'Live.viewer'; $s.Data = $null } }; & $clean; $a = & $mod { Get-TdLiveData viewer }; $s = & $mod { Get-TdStore 'Live.viewer' }; $w = & $mod { $script:WaitSeconds; $script:LiveSeconds }
        [void]$s.Gate.Wait(0); $s.MakingUtc = [DateTime]::UtcNow.AddHours(-1); $a.FromUtc = $a.ReadyUtc = [DateTime]::UtcNow.AddHours(-1)
        try { & $mod { $script:WaitSeconds = 0 }; $b = & $mod { Get-TdLiveData viewer }; Assert-True ($b.Epoch -match '\A[0-9a-f]{32}\z' -and $b.Epoch -ne $a.Epoch); Assert-Equal (& $mod { param($l, $m) Get-TdListChange $l $m } $b "$($a.Epoch).$($a.Rev)") $null }
        finally { & $mod { param($w) $script:WaitSeconds = $w } $w[0]; [void]$s.Gate.Release(); & $clean }
    }
    It 'fills one list at a time after a start' {
        Reset-Table; foreach ($i in 1..9) { Set-Row (New-Row "r$i" ($i / 2)) ([DateTime]::UtcNow.AddDays(-$i / 2)) }; $w = & $mod { $script:WaitSeconds; $script:LiveSeconds; $script:LiveTimes }; $clean = { & $mod { foreach ($n in 'Live.admin', 'Live.viewer', 'Older.admin', 'Wall', 'Fill') { $s = Get-TdStore $n; $s.Data = $null; $s.MakingUtc = $null } } }; & $clean
        $get = { param($r) & $mod { param($r) Get-TdLiveData $r } $r }; $why = { param([scriptblock]$Do) try { [void](& $Do); '' } catch { $_.Exception.GetType().Name } }; $fill = & $mod { Get-TdStore 'Fill' }
        & $mod { $script:ListPiece = 2; $script:ListBudgetSeconds = 0; $script:WaitSeconds = $script:LiveTimes = 0; $script:LiveSeconds = 0.001 }
        try {
            # Another one is at it: nobody reads anything, until that one has given no sign of life for 5 minutes.
            [void]$fill.Gate.Wait(0); $fill.MakingUtc = [DateTime]::UtcNow; [void](Get-Questions); Assert-Equal (& $why { & $get admin }) 'TimeoutException'; Assert-Equal "$(Get-Questions)" ''; [void]$fill.Gate.Release(); & $clean
            $a = & $get admin; Assert-Equal (& $mod { Get-TdListRole }) 'admin' 'the wall joins the one that is being filled'; Start-Sleep -Milliseconds 20; $v = & $get viewer; Assert-Equal "$($a.Known.Count) $($v.Known.Count)" '2 2' 'both have the newest'; Assert-Equal "$($a.Hurry) $($v.Hurry)" 'True False' 'the second one is in no hurry from its first list on'
            foreach ($i in 1..3) { Start-Sleep -Milliseconds 20; $v = & $get viewer }; Assert-Equal $v.Known.Count 2 'the second one leaves the rest'; Assert-Equal $v.Hurry $false; Set-Row (New-Row 'new'); Start-Sleep -Milliseconds 20; Assert-Equal (& $get viewer).Known.Count 3 'but sees what changed'
            Assert-Equal (& $why { & $mod { Get-TdLiveData admin -Older } }) 'TimeoutException' 'the 30 days wait too'; do { Start-Sleep -Milliseconds 20; $a = & $get admin } while ($a.Todo); Assert-Equal $a.Known.Count 10; Assert-Equal (& $mod { Get-TdListRole }) 'admin' 'the whole one'
            do { Start-Sleep -Milliseconds 20; $v = & $get viewer } while ($v.Todo); Assert-Equal $v.Known.Count 10; Assert-Equal $fill.Gate.CurrentCount 1 'given back'
            # Nobody asks for the first one any more: then the second one goes on.
            & $clean; [void](& $get admin); Start-Sleep -Milliseconds 20; [void](& $get viewer); $s = & $mod { Get-TdStore 'Live.admin' }; $s.Data.ReadyUtc = $s.MakingUtc = [DateTime]::UtcNow.AddMinutes(-2); Start-Sleep -Milliseconds 20; Assert-Equal (& $get viewer).Known.Count 4
            # The table fails in the middle: the turn is given back.
            & $clean; & $mod { $script:Down = 1 }; Assert-True (& $why { & $get admin }); Assert-Equal $fill.Gate.CurrentCount 1
        } finally { & $mod { param($p, $b, $w) $script:ListPiece = $p; $script:ListBudgetSeconds = $b; $script:WaitSeconds, $script:LiveSeconds, $script:LiveTimes = $w; $script:Down = 0 } $piece $budget $w; & $clean }
    }
    It 'writes a calm warning while the list is not ready, and an error for everything else' {
        $say = { param($e) @(& $mod { param($e) try { throw $e } catch { Write-TdLost $_ 'Live view'; (New-TdLostAnswer $_ 'Could not read the live status.').Body } } $e 2>&1 3>&1) }
        $x = & $say ([TimeoutException]::new('The list is still being made.')); Assert-Equal $x[0].GetType().Name 'WarningRecord'; Assert-True ("$($x[0])" -match '^Live view: the list is not ready yet\. That is normal' -and "$($x[0])" -notmatch 'failed'); Assert-Equal ($x[1] | ConvertFrom-Json).waiting $true
        foreach ($e in [Threading.Tasks.TaskCanceledException]::new('The request was canceled', [TimeoutException]::new('x')), [Exception]::new('the table is down')) { $x = & $say $e; Assert-Equal $x[0].GetType().Name 'ErrorRecord'; Assert-Equal "$($x[0])" "Live view failed: $($e.Message)"; Assert-Equal ($x[1] | ConvertFrom-Json).waiting $null }
        foreach ($n in 'Live', 'LiveOlder', 'WallData', 'MetricsData') { Assert-True ((Get-Content "$root\LiveView\$n\run.ps1" -Raw) -match 'Write-TdLost \$_') $n }
    }
    It 'is not begun a second time while the first one still works on it' {
        Reset-Table; Set-Row (New-Row 'r1'); $s = & $mod { Get-TdStore 'Live.admin' }; $was = [DateTime]::UtcNow.AddMinutes(-10); $s.MakingUtc = $was; [void](Step-List $null admin); Assert-True (([DateTime]::UtcNow - $s.MakingUtc).TotalSeconds -lt 5) 'each setup it makes is a sign of life'; $s.MakingUtc = $null
    }
    It 'writes in the log how long the search for what changed took: a slow one, and the slowest of each hour' {
        $say = { param($Last, $Sec, $Min) $o = @(& $mod { param($l, $s, $m) Get-TdListWatch $l $s ([DateTimeOffset]'2026-12-31T10:00:00Z').AddMinutes($m) admin } $Last $Sec $Min 3>&1 6>&1); @{ W = @($o | Where-Object { $_ -is [hashtable] })[0]; Text = @($o | Where-Object { $_ -isnot [hashtable] } | ForEach-Object { "$_" }) -join '|' } }
        $x = & $say $null 0.4 0; Assert-Equal $x.Text ''; $x = & $say $x.W 2.34 5; Assert-Equal $x.Text 'Live (admin): the search for what changed took 2.3 s.'; $x = & $say $x.W 1.5 10; Assert-Equal $x.Text '' 'not worse than before'
        $x = & $say $x.W 0.2 61; Assert-Equal $x.Text 'Live (admin): 3 searches for what changed since 2026-12-31T10:00:00Z, the slowest took 2.3 s.'; Assert-Equal "$($x.W.Times) $($x.W.Worst)" '1 0.2'
    }
    It 'gives digital signage the same totals as all rows added up, and no name' {
        Reset-Table; $dice = [Random]::new(5); $one = { param($from) $from[$dice.Next($from.Count)] }; $list = @{ admin = $null; viewer = $null }; $seen = @{}
        foreach ($round in 1..25) {
            foreach ($i in 1..6) {
                $id = "r$($dice.Next(60))"; $state = & $one @('setup', 'setup', 'active', 'paused', 'overdue', 'completed', 'completed', 'completed', 'failed'); $check = @(foreach ($c in 1..3) { @{ id = "a$c"; name = "SECRET app"; required = $c -lt 3; setup = $true; status = (& $one @('ok', 'ok', 'ok', 'waiting', 'late')) } })
                $days = $dice.NextDouble() * (& $one @(0.01, 0.1, 6)); if ($days -gt 0.005 -and $days -lt 0.0072) { $days = 0.008 }          # not one that gets quiet during the test
                Set-Row (New-Row $id $days @{ State = $state; Serial = "SECRET$($dice.Next(40))"; PartitionKey = "SECRET$($dice.Next(50))"; User = (& $one @('', 'SECRET@contoso.example')); DeviceName = 'SECRET'; Decision = (& $one @('', 'accepted', 'declined')); AcceptedUtc = ''
                    GroupTag = (& $one @('Austin', 'austin ', 'Lyon', 'SECRET,tag', 'SECRET@tag', "SECRET$($dice.Next(99))", '')); Account = (& $one @('', 'running', 'done')); AwayMinutes = (& $one @(0, 30)); ContinuedSeq = (& $one @(0, 0, 4)); ChecksJson = (ConvertTo-Json $check -Compress) })
            }
            foreach ($role in 'admin', 'viewer') {
                do { $list[$role] = Step-List $list[$role] $role } while ($list[$role].Todo)
                $both = & $mod { param($l) $now = [DateTimeOffset]::UtcNow; ConvertTo-Json (Get-TdWallTotal -Fact (Get-TdListFact $l) -Now $now) -Depth 5 -Compress; $sort = { $s = [Collections.Generic.SortedDictionary[string, object]]::new([StringComparer]::Ordinal); foreach ($r in $args[0]) { if ($r) { $s["$($r.PartitionKey)`0$($r.RowKey)"] = $r } }; $s.Values }; $rows = @(& $sort (Get-TdLiveRow -Days 7)); ConvertTo-Json (Get-TdWallTotal -Row $rows -Now $now) -Depth 5 -Compress } $list[$role]
                Assert-Equal $both[0] $both[1] "round $round, $role"; Assert-True ($both[0] -notmatch 'SECRET') $both[0]
            }
            $t = $both[0] | ConvertFrom-Json; foreach ($n in 'inProgress', 'needsAttention', 'finishedToday', 'typicalMinutes') { if ($t.$n) { $seen[$n] = 1 } }
        }
        Assert-Equal $seen.Count 4 'all kinds were there'; foreach ($x in $list.admin.Known.Values) { Assert-Equal ($x.Wall.PSObject.Properties.Name -join ',') 'Apps,Scripts,Windows,Items,Is,Wait,Minutes,Ended,Stage,Tag,Status,Declined,Pre,Problems,Percent,Began,Until,Off,Since,Name,Serial,Plain' 'no person in it' }
    }
    It 'says nothing on the wall while the list is still coming in, then everything' {
        Reset-Table; foreach ($i in 1..8) { Set-Row (New-Row "r$i" ($i / 2)) ([DateTime]::UtcNow.AddDays(-$i / 2)) }; $clean = { & $mod { foreach ($n in 'Wall', 'Live.admin', 'Live.viewer') { (Get-TdStore $n).Data = $null } } }; $w = & $mod { $script:WaitSeconds; $script:LiveSeconds }; & $clean
        & $mod { $script:ListPiece = 2; $script:ListBudgetSeconds = 0; $script:WaitSeconds = 0; $script:LiveSeconds = 0.01 }
        try { $e = ''; try { [void](& $mod { Get-TdWallText }) } catch { $e = $_.Exception.GetType().Name }; Assert-Equal $e 'TimeoutException'; & $mod { $script:WaitSeconds = 20 }; $t = (& $mod { Get-TdWallText }) | ConvertFrom-Json; Assert-Equal $t.typicalFrom 8 }
        finally { & $mod { param($p, $b, $w) $script:ListPiece = $p; $script:ListBudgetSeconds = $b; $script:WaitSeconds, $script:LiveSeconds = $w } $piece $budget $w; & $clean }
    }
    It 'leaves out a row that cannot be read everywhere, says how many and which, and shows the others' {
        $clean = { & $mod { foreach ($n in 'Live.admin', 'Live.viewer', 'Older.viewer', 'Wall', 'Fill') { $s = Get-TdStore $n; $s.Data = $s.MakingUtc = $null } } }; $ask = { param($h) & $mod { param($h) Get-TdLiveText viewer @h } $h }
        foreach ($more in @{ LastSeq = 'x' }, @{ AboutJson = '{"a' }, @{ NowJson = '{"a' }, @{ ChecksJson = '[{' }, @{ EndedUtc = 'x'; BeganUtc = 'x' }, @{ LastSeenUtc = '9999-12-31T23:59:59Z' }) {
            Reset-Table; & $clean; Set-Row (New-Row 'r1'); Set-Row (New-Row 'bad' 0 $more); $out = @(& $ask @{} 3>&1); $a = $out[-1] | ConvertFrom-Json; $shown = @($a.runs).Count; $n = "$($more.Keys)"
            if ($more.Contains('EndedUtc')) { Assert-Equal ($shown + [int]$a.skipped) 2 $n } else { Assert-Equal (@($a.runs).runId -join ',') 'r1' $n; Assert-Equal $a.skipped 1 $n; Assert-True ("$($out[0..($out.Count - 2)])" -match 'Setup bad is left out of Live and Digital signage') $n }
            Assert-Equal (& $mod { Get-TdWallText } 3>$null | ConvertFrom-Json).typicalFrom $(if ($shown -ge 3) { $shown } else { 0 }); Assert-Equal @(& $mod { Get-TdListFact (Get-TdLiveData viewer) } | Where-Object { $_ }).Count $shown "$n, the same on the wall"
        }
        # Opened by its number: the others are still there. Mended: it is back.
        $a = (& $ask @{ LogRunId = 'bad' } 3>$null) | ConvertFrom-Json; Assert-Equal (@($a.runs).runId -contains 'r1') $true
        Reset-Table; & $clean; Set-Row (New-Row 'r1'); Set-Row (New-Row 'bad' 0 @{ LastSeq = 'x' }); $out = @(& $ask @{ LogRunId = 'bad' } 3>&1); $a = $out[-1] | ConvertFrom-Json; Assert-Equal (@($a.runs).runId -join ',') 'r1'; Assert-True ("$out" -match 'Setup bad could not be opened')
        & $mod { (Get-TdStore 'Live.viewer').Data.ReadyUtc = [DateTime]::UtcNow.AddHours(-1) }; Set-Row (New-Row 'bad'); $a = (& $ask @{ Since = $a.rev }) | ConvertFrom-Json; Assert-Equal "$($a.delta) $(@($a.runs).runId) $($a.skipped)" 'True bad '
        # Good in the list, and broken by the time somebody opens it: it stays, without its log.
        & $mod { $script:Table['bad'].LastSeq = 'x' }; $a = (& $ask @{ LogRunId = 'bad' } 3>$null) | ConvertFrom-Json; Assert-Equal ((@($a.runs).runId | Sort-Object) -join ',') 'bad,r1'; Assert-True (-not (@($a.runs) | Where-Object runId -eq 'bad').PSObject.Properties['log'])
        # Older than 7 days too.
        Reset-Table; & $clean; Set-Row (New-Row 'o1' 9); Set-Row (New-Row 'o2' 9 @{ LastSeq = 'x' }); $a = (& $ask @{ Older = $true } 3>$null) | ConvertFrom-Json; Assert-Equal "$(@($a.runs).runId) $($a.skipped)" 'o1 1'; & $clean
        $html = Get-Content "$root\LiveView\Page\index.html" -Raw; Assert-True ($html -match "td\.plural\(bad, 'setup'\) \+ ' could not be read'" -and $html -match 'skipped = \+d\.skipped')
    }
    It 'keeps the last list when the table does not answer, also halfway' {
        Reset-Table; foreach ($i in 1..5) { Set-Row (New-Row "r$i") }; $a = Get-Whole; $was = Get-Words $a; foreach ($i in 1..5) { Set-Row (New-Row "r$i" 0 @{ LastSeq = 8 }) }
        foreach ($turn in 1, 2) { & $mod { param($t) $script:Down = $t } $turn; Assert-Throws { Step-List $a } '*the table is down*'; Assert-Equal (Get-Words $a) $was; Assert-Equal $a.Rev 1 }
        & $mod { $script:Down = 0 }; $b = Step-List $a; Assert-Equal $b.Steps[-1].Ids.Count 5
    }
    It 'sees that time alone changed a status' {
        Reset-Table; Set-Row (New-Row 'r1' 0 @{ State = 'active'; FinishedUtc = ''; AcceptedUtc = ''; Decision = ''; DoneSeq = 0 }); $a = Get-Whole; Assert-Equal ($a.Known['r1'].Json | ConvertFrom-Json).status 'progress'
        $x = $a.Known['r1']; $x.Until = [DateTimeOffset]::UtcNow.AddSeconds(-1); $x.Row.LastSeenUtc = [DateTime]::UtcNow.AddMinutes(-11); & $mod { $script:Table.r1.Timestamp = '2026-01-01T00:00:00.0000000Z' }; $b = Step-List $a; Assert-Equal ($b.Known['r1'].Json | ConvertFrom-Json).status 'quiet'; Assert-Equal $b.Known['r1'].Row $null 'nothing more to wait for'
    }
    It 'starts over when the policy comes or goes, or when nobody looked for hours, but not when that cannot be known' {
        Reset-Table; & $mod { $script:PolicyNow = $false }; Set-Row (New-Row 'r1'); $a = Get-Whole; & $mod { $script:PolicyNow = $null }; $b = Step-List $a; Assert-Equal $b.Epoch $a.Epoch; Assert-Equal $b.HasPolicy $false
        & $mod { $script:PolicyNow = $true }; Assert-True ((Step-List $b).Epoch -ne $a.Epoch); & $mod { $script:PolicyNow = $false }; $b.Since = $b.Since.AddHours(-7); Assert-True ((Step-List $b).Epoch -ne $a.Epoch)
    }
}
Describe 'What a page gets when it says what it has' {
    $set = { param([hashtable]$To) & $mod { param($t) foreach ($k in $t.Keys) { Set-Variable -Name $k -Value $t[$k] -Scope Script } } $To }; $clear = { foreach ($r in 'admin', 'viewer') { (& $mod { param($r) Get-TdLiveStore $r } $r).Data = $null } }
    $ask = { param($Role = 'viewer', $Since = '', $Log = '') & $mod { param($r, $s, $l) Get-TdLiveText -Role $r -Since $s -LogRunId $l } $Role $Since $Log | ConvertFrom-Json }; & $set @{ LiveSeconds = 0 }
    It 'is only what changed and what is gone' {
        Reset-Table; & $clear; foreach ($i in 1..4) { Set-Row (New-Row "r$i") }; $a = & $ask; Assert-Equal $a.runs.Count 4; Assert-Equal $a.delta $null
        $b = & $ask viewer $a.rev; Assert-Equal $b.delta $true; Assert-Equal @($b.runs).Count 0; Assert-Equal @($b.gone).Count 0; Set-Row (New-Row 'r2' 0 @{ LastSeq = 7 }); & $mod { $script:Table.Remove('r3') }; $s = & $mod { Get-TdLiveStore viewer }; $s.Data.CheckedUtc = $s.Data.CheckedUtc.AddHours(-1)
        $c = & $ask viewer $b.rev; Assert-Equal "$(@($c.runs).runId) $(@($c.runs).lastSeq) $($c.gone)" 'r2 7 r3'; $d = & $ask viewer $a.rev r1; Assert-Equal ((@($d.runs).runId | Sort-Object) -join ',') 'r1,r2' 'the open one is always there'; Assert-True ($null -ne (@($d.runs) | Where-Object runId -eq r1).log)
    }
    It 'is everything when the mark is old, made up, or from another copy of the app' {
        Reset-Table; & $clear; Set-Row (New-Row 'r1'); $a = & $ask; $epoch = ($a.rev -split '\.')[0]
        foreach ($bad in '', 'x', "$epoch.99", "$epoch.-1", "$epoch.1`n", "$('0' * 32).1", "$epoch.1' or '1") { $x = & $ask viewer $bad; Assert-Equal "$($x.delta) $(@($x.runs).Count)" ' 1' $bad }
        $s = & $mod { Get-TdLiveStore viewer }; $s.Data.Steps[0].Utc = [DateTimeOffset]::UtcNow.AddMinutes(-4); Set-Row (New-Row 'r2'); Assert-Equal (& $ask viewer "$epoch.0").delta $null 'away too long'; Assert-Equal (& $ask viewer $a.rev).delta $true 'this one missed nothing'
        & $clear; Assert-Equal (& $ask viewer $a.rev).delta $null 'after a restart'
    }
    It 'never gives a viewer what an admin gets, also not with the mark of an admin' {
        Reset-Table; & $clear; Set-Row (New-Row 'r1'); $a = & $ask admin; $v = & $ask viewer; Set-Row (New-Row 'r1' 0 @{ LastSeq = 9 })
        foreach ($m in $a.rev, $v.rev) { Assert-Equal @((& $ask admin $m).runs)[0].decision.recordId 'TD-202612-r1'; $x = @((& $ask viewer $m).runs)[0]; Assert-Equal "$($x.lastSeq) $($x.decision.recordId)" '9 ' }
        $x = @((& $ask viewer $a.rev r1).runs)[0]; Assert-Equal $x.decision.recordId ''
    }
    It 'is put together again on the page' {
        $node = (Get-Command node -ErrorAction SilentlyContinue).Source; if (-not $node) { return }
        $html = Get-Content "$root\LiveView\Page\index.html" -Raw; $code = [regex]::Match($html, '(?s)// <merge>.*?// </merge>').Value; Assert-True ($code -match 'function wholeList'); foreach ($x in "question\(openRun && 'log='", "question\('all=1'", 'base = wholeList\(base, d\)', 'base = null; runs = \[\]') { Assert-True ($html -match $x) $x }
        $said = @(($code + "`n" + @'
const R = (id, n, log) => ({ runId: id, n, startedUtc: id, ...(log && { log }) }), say = b => b.runs.map(r => r.runId + r.n + (r.log ? 'L' : '')).sort().join(',') + ' ' + b.rev;
let b = wholeList(null, { rev: 'a.1', runs: [R('1', 1), R('2', 1), R('3', 1)] }); const out = [say(b)];
b = wholeList(b, { rev: 'a.2', delta: true, gone: ['3'], runs: [R('2', 2), R('1', 2, [1])] }); out.push(say(b)); b = wholeList(b, { rev: 'a.2', delta: true, gone: [], runs: [] }); out.push(say(b));
b = wholeList(b, { rev: 'b.1', partial: true, runs: [R('2', 3)] }); out.push(say(b)); b = wholeList(b, { rev: 'b.2', partial: true, delta: true, gone: [], runs: [R('4', 1)] }); out.push(say(b)); b = wholeList(b, { rev: 'b.3', delta: true, gone: [], runs: [R('5', 1)] }); out.push(say(b));
b = wholeList(b, { runs: [R('9', 1)] }); out.push(say(b)); console.log(out.join('|'));
'@) | & $node -); Assert-Equal "$said" '11,21,31 a.1|12L,22 a.2|12,22 a.2|12,23 b.1|12,23,41 b.2|23,41,51 b.3|91 '
    }
    & $set @{ LiveSeconds = 2.5 }; & $clear
}
} finally { $env:TOUCHDOWN_STORAGE = $storage; Remove-Module Touchdown.Relay }
