# Run with Windows PowerShell 5.1, the version the laptops use.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"; . "$root\Client\Touchdown.Checks.ps1"; . "$root\Client\Touchdown.Config.ps1"; . "$root\Client\Touchdown.Sender.ps1"; . "$root\Client\Touchdown.SetupLog.ps1"

function New-Box {
    $p = Get-TdPaths (Join-Path ([IO.Path]::GetTempPath()) "td-$([guid]::NewGuid())")
    foreach ($d in $p.Drop, $p.Queue, $p.Runs, $p.Logs) { [void](New-Item -ItemType Directory $d -Force) }
    $p
}
function Set-Used {
    # As if the computer has been on for this long during every run in the box, up to now.
    param($Box, [double]$Hours)
    foreach ($f in Get-ChildItem $Box.Runs -Filter *.json) { $r = Get-Content $f.FullName -Raw | ConvertFrom-Json; $r | Add-Member usedSeconds ($Hours * 3600) -Force; $r | Add-Member lookedUtc ([DateTime]::UtcNow.ToString('o')) -Force; $r | ConvertTo-Json -Depth 5 | Set-Content $f.FullName }
}
# The checklist of the test tenant is not in GitHub. Without it, one with the same parts is used.
$testList = "$root\touchdown.test.json"; if (-not (Test-Path $testList)) { $testList = "$PSScriptRoot\checklist.json" }
$json = '{"version":"1.0.0","relayUrl":"http://localhost:1","brand":{"company":"A & <B>"},"timing":{"overdueMinutes":120,"giveUpHours":48},"items":[
 {"id":"a","name":"Item A","required":true,"latch":true,"check":{"type":"process","name":"nope-nope"}},
 {"id":"b","name":"Item <B>","required":true,"timeoutMinutes":30,"check":{"type":"file","path":"%WINDIR%\\notepad.exe"}},
 {"id":"c","name":"Item C","required":false,"check":{"type":"service","name":"EventLog"}}]}'
$config = $json | ConvertFrom-Json
function NoteName { param([int]$N) '{0:D19}-{0:D6}-0000abcd.json' -f $N }          # named like the window does it
$yes = New-TdResult $true; $no = New-TdResult $false 'nope'
$me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value

Describe 'Checks' {
    It 'passes and fails each simple type correctly' {
        Assert-Equal (Test-TdItem $config.items[0]).Ok $false
        Assert-Equal (Test-TdItem $config.items[1]).Ok $true
        Assert-Equal (Test-TdItem $config.items[2]).Ok $true
        $me2 = [Diagnostics.Process]::GetCurrentProcess().ProcessName
        Assert-Equal (Test-TdItem ([pscustomobject]@{ check = [pscustomobject]@{ type = 'process'; name = $me2 } })).Ok $true
        Assert-Equal (Test-TdItem ([pscustomobject]@{ check = [pscustomobject]@{ type = 'app'; name = 'No such app 123' } })).Ok $false
        Assert-Equal (Test-TdItem ([pscustomobject]@{ check = [pscustomobject]@{ type = 'appx'; name = 'No.Such.App' } })).Ok $false
    }
    It 'does not count a program as open until its window has loaded' {
        $c = [pscustomobject]@{ check = [pscustomobject]@{ type = 'process'; name = 'sihost'; loaded = $true } }          # always running, never has a window
        Assert-Equal (Test-TdItem $c).Ok $false; Assert-Equal (Test-TdItem $c).Detail 'Opened, but not loaded yet.'
        $c.check.name = 'nope-nope'; Assert-Equal (Test-TdItem $c).Detail 'Not open yet.'
    }
    It 'reads registry values' {
        $k = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
        Assert-Equal (Test-TdRegistry ([pscustomobject]@{ path = $k })).Ok $true
        Assert-Equal (Test-TdRegistry ([pscustomobject]@{ path = $k; name = 'CurrentVersion'; equals = '6.3' })).Ok $true
        Assert-Equal (Test-TdRegistry ([pscustomobject]@{ path = $k; name = 'CurrentVersion'; equals = 'x' })).Ok $false
        Assert-Equal (Test-TdRegistry ([pscustomobject]@{ path = $k; name = 'NoSuchValue' })).Ok $false
    }
    It 'asks Windows about folders without failing, and quickly' {          # before the next one, whose pretend answers stay
        Assert-Equal (Add-TdCloudType) $true; Assert-Equal (Get-TdSyncStatus $env:WINDIR) $null 'not a cloud folder'; Assert-Equal (Get-TdCloudState $env:WINDIR) 0; Assert-Equal (Get-TdCloudState 'C:\nope-nope') $null
        Assert-Equal (Get-TdKnownFolder 'Desktop')[0] ([Environment]::GetFolderPath('Desktop')); Assert-Equal @(Get-TdKnownFolder 'Pictures').Count 2
        $t = (Measure-Command { 1..10 | ForEach-Object { [void](Test-TdOneDrive -Backup $true) } }).TotalSeconds; Assert-True ($t -lt 3) "took $t seconds"
        Mock Add-TdCloudType { $false }; Assert-Equal (Get-TdSyncStatus $env:WINDIR) $null; Assert-Equal (Get-TdCloudState $env:WINDIR) $null; Assert-Equal @(Get-TdKnownFolder 'Desktop').Count 1 'the registry is still there'
    }
    It 'wants OneDrive signed in, the folders inside it, and syncing' {
        $key = "HKCU:\Software\TouchdownTest-$PID"; $p = [Diagnostics.Process]::GetCurrentProcess().ProcessName; $od = Join-Path $TestDrive 'OneDrive - Contoso'; $out = Join-Path $TestDrive 'OneDrive - Contoso 2'
        foreach ($n in 'Desktop', 'Documents', 'Pictures') { [void](New-Item -ItemType Directory "$od\$n", "$out\$n" -Force) }
        $places = @{ Desktop = "$out\Desktop"; Documents = "$out\Documents"; Pictures = "$out\Pictures" }; $now = @{ Status = 1; State = 9 }
        Mock Get-TdKnownFolder { $places[$Name] }; Mock Get-TdSyncStatus { $now.Status }; Mock Get-TdCloudState { $now.State }
        $is = { param([bool]$Backup = $true) $r = Test-TdOneDrive $key $p $Backup; Assert-True ($r.Detail -notmatch '[\\:@]|Contoso') "a path or a name: $($r.Detail)"; "$($r.Ok) $($r.Detail)" }
        try {
            Assert-Equal (Test-TdOneDrive $key 'nope-nope').Detail 'OneDrive is not open yet. Sign in with your work account.'
            Assert-Equal (& $is) 'False Sign in with your work account.'
            [void](New-Item $key); Assert-Equal (& $is) 'False Sign in with your work account.'
            Set-ItemProperty $key UserEmail 'a@b.c'; Assert-Equal (& $is) 'False OneDrive is signed in, but its folder is not there yet.'
            Set-ItemProperty $key UserFolder "$od-gone"; Assert-Equal (& $is) 'False OneDrive is signed in, but its folder is not there yet.'
            Set-ItemProperty $key UserFolder "$od\"; Assert-Equal (& $is) 'False Your Desktop, Documents and Pictures folders are not backed up yet.' 'a folder whose name only starts the same is not inside'
            Assert-Equal (& $is $false) 'True Signed in. Syncing, nothing waiting (status 1).' 'without backup'
            $places.Desktop = "$od\Desktop"; Assert-Equal (& $is) 'False Your Documents and Pictures folders are not backed up yet.'
            $places.Documents = "$out\Documents", "$($od.ToUpper())\Documents"; Assert-Equal (& $is) 'False Your Pictures folder is not backed up yet.' 'the registry already knows the new place'
            $places.Pictures = "$od\Gone"; Assert-Equal (& $is) 'False Your Pictures folder is not backed up yet.' 'it has to exist'
            $places.Pictures = "$od\Pictures"; Assert-Equal (& $is) 'True Signed in. Desktop, Documents and Pictures are in OneDrive. Syncing, nothing waiting (status 1).'
            foreach ($s in 2, 4, 8, 16, 32, 17) { $now.Status = $s; Assert-Equal (& $is) "True Signed in. Desktop, Documents and Pictures are in OneDrive. Syncing now (status $s)." 'busy is working' }
            $no = 'False OneDrive is signed in but not syncing yet.'
            foreach ($x in @(64, 'It has lost its connection.'), @(80, 'It has lost its connection.'), @(-1073741823, 'It has stopped.'), @(-1073741822, 'It reports an error.')) { $now.Status = $x[0]; Assert-Equal (& $is) "$no $($x[1])" 'in sync marks do not hide a problem' }
            $now.Status = 1; $now.State = 0; Assert-Equal (& $is) "$no Your Desktop, Documents and Pictures folders are still being added."; $now.State = $null; Assert-True ((& $is) -like 'True*') 'OneDrive itself says it is fine'
            foreach ($s in 0, $null) {
                $now.Status = $s; $why = if ($null -eq $s) { "Windows can't tell yet if it works." } else { 'It is not connected yet.' }
                foreach ($bad in $null, 0, 1, 33) { $now.State = $bad; Assert-Equal (& $is) "$no $why" 'never green by guessing' }; Assert-Equal (& $is $false) "$no $why"
                $now.State = 9; Assert-Equal (& $is) 'True Signed in. Desktop, Documents and Pictures are in OneDrive. In sync with the cloud.'
            }
        } finally { Remove-Item $key -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'passes the backup setting on, and an older checklist has none' {
        Mock Test-TdOneDrive { New-TdResult $Backup }; $i = { param($c) (Test-TdItem ([pscustomobject]@{ check = [pscustomobject]$c })).Ok }
        Assert-Equal (& $i @{ type = 'onedrive' }) $false; Assert-Equal (& $i @{ type = 'onedrive'; backup = $false }) $false; Assert-Equal (& $i @{ type = 'onedrive'; backup = $true }) $true
    }
    It 'compares versions as numbers' {
        Assert-True (Test-TdVersion '10.2' '9.9'); Assert-True (-not (Test-TdVersion '1.2' '1.10')); Assert-True (-not (Test-TdVersion 'abc' '1.0'))
    }
    It 'takes versions with more, fewer or oddly written parts' {
        foreach ($x in @('16.0', '16.0.0'), @('16.0.0', '16.0'), @('5, 1, 0, 0', '5.1'), @('16', '16.0'), @('16.0', '16'), @('v7 build 19.00', '19.0.0.0'), @('1.2.3.4', '1.2.3')) { Assert-True (Test-TdVersion $x[0] $x[1]) "$x" }
        foreach ($x in @('15', '16.0'), @('5, 1, 0, 0', '5.1.1'), @('1.2.3', '1.2.3.1'), @('', '1.0'), @('99999999999', '1.0'), @('1.0', 'junk')) { Assert-True (-not (Test-TdVersion $x[0] $x[1])) "$x" }
        # A file counts by its numbers, not by the text beside them.
        $i = { param($a, $b, $c, $d, $t) [pscustomobject]@{ FileMajorPart = $a; FileMinorPart = $b; FileBuildPart = $c; FilePrivatePart = $d; FileVersion = $t; ProductVersion = 'Spring' } }
        Assert-Equal (Get-TdFileVersion (& $i 5 1 0 7 'five')) '5.1.0.7'; Assert-Equal (Get-TdFileVersion (& $i 0 0 0 0 '3, 2')) '3, 2'; Assert-Equal (Get-TdFileVersion (& $i 0 0 0 0 '')) 'Spring'
        $f = "$env:WINDIR\System32\kernel32.dll"; $v = (Get-Item $f).VersionInfo; $is = { param($m) (Test-TdFile ([pscustomobject]@{ path = $f; minVersion = $m })).Ok }
        Assert-Equal (& $is "$($v.FileMajorPart).$($v.FileMinorPart).$($v.FileBuildPart).$($v.FilePrivatePart)") $true; Assert-Equal (& $is "$($v.FileMajorPart + 1)") $false
        function Get-Item { param($LiteralPath, [switch]$Force) [pscustomobject]@{ VersionInfo = (& $i 1 0 0 0 '1.0') } }
        $i = { param($a, $b, $c, $d, $t) [pscustomobject]@{ FileMajorPart = $a; FileMinorPart = $b; FileBuildPart = $c; FilePrivatePart = $d; FileVersion = $t; ProductVersion = '24.2' } }; Assert-Equal (& $is '24.1') $true 'the version people know'; Assert-Equal (& $is '25') $false
    }
    It 'takes program and service names as they are, and never throws' {
        $mine = [Diagnostics.Process]::GetCurrentProcess().ProcessName
        Assert-Equal (Test-TdSessionProcess $mine) $true; Assert-Equal (Test-TdSessionProcess $mine.ToUpper()) $true
        foreach ($n in '[', '*', "$($mine.Substring(0, 3))*", '?', '', $null, ('x' * 5000)) { Assert-Equal (Test-TdSessionProcess $n) $false "$n"; Assert-Equal (Test-TdAppLoaded $n) $false "$n" }
        foreach ($n in '[', 'Event*', 'EventLo?') { $r = Test-TdItem ([pscustomobject]@{ check = [pscustomobject]@{ type = 'service'; name = $n } }); Assert-Equal "$($r.Ok)|$($r.Detail)" 'False|Not installed yet.' $n }
    }
    It 'finds an MSI by its product code' {
        $real = Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' | Where-Object { $_.PSChildName -match '^\{[0-9A-F-]{36}\}$' -and $_.GetValue('DisplayVersion') } | Select-Object -First 1
        Assert-True ([bool]$real) 'needs one MSI on this PC'
        $c = { param($code, $min) (Test-TdItem ([pscustomobject]@{ check = [pscustomobject]@{ type = 'msi'; code = $code; minVersion = $min } })).Ok }
        Assert-Equal (& $c $real.PSChildName '') $true; Assert-Equal (& $c $real.PSChildName '99999.0') $false; Assert-Equal (& $c '{00000000-0000-0000-0000-000000000000}' '') $false
    }
    It 'tells a brand-new computer from one already in use' {
        $now = [DateTime]::UtcNow; $u = { param($h) [pscustomobject]@{ Sid = 'x'; Since = $now.AddHours(-$h) } }
        Assert-Equal (Test-TdNewDevice @() $false $now) $true 'nobody has signed in'
        Assert-Equal (Test-TdNewDevice @() $true $now) $true 'nobody, even after a Windows upgrade'
        Assert-Equal (Test-TdNewDevice @(& $u 1) $false $now) $true 'first person just signed in'
        Assert-Equal (Test-TdNewDevice @(& $u 25) $false $now) $false 'in use since yesterday'
        Assert-Equal (Test-TdNewDevice @((& $u 1), (& $u 900)) $false $now) $false 'new person on an old computer'
        Assert-Equal (Test-TdNewDevice @(& $u 1) $true $now) $false 'old computer, just upgraded'
        Assert-Equal (Test-TdNewDevice) $false 'this PC is in use'
    }
    It 'runs script checks and stops stuck ones' {
        $d = (New-Box).Root
        Set-Content "$d\y.ps1" '$true'; Set-Content "$d\n.ps1" '"False"'; Set-Content "$d\slow.ps1" 'Start-Sleep 60; $true'
        Set-ExecutionPolicy -Scope Process Bypass -Force
        Assert-Equal (Test-TdScript 'y.ps1' $d).Ok $true
        Assert-Equal (Test-TdScript 'n.ps1' $d).Ok $false
        Assert-Equal (Test-TdScript 'slow.ps1' $d 2).Detail 'The check took too long.'
        Assert-Equal (Test-TdScript 'missing.ps1' $d).Ok $false
        Remove-Item $d -Recurse -Force
    }
}

Describe 'Progress' {
    It 'reports only changes, and finishes when required items are green' {
        $s = New-TdState $config
        Assert-Equal @(Update-TdState $s $config @{ a = $no; b = $no; c = $no }).Count 0
        $e = @(Update-TdState $s $config @{ a = $yes; b = $no; c = $no }); Assert-Equal $e.Count 1; Assert-Equal $e[0].itemId 'a'
        $e = @(Update-TdState $s $config @{ a = $yes; b = $yes; c = $no }); Assert-Equal $e[-1].type 'completed'
        Assert-Equal @(Update-TdState $s $config @{ a = $no; b = $no; c = $no }).Count 0 'nothing after finishing'
    }
    It 'keeps latched items green but not others' {
        $s = New-TdState $config
        [void]@(Update-TdState $s $config @{ a = $yes; b = $no; c = $yes }); [void]@(Update-TdState $s $config @{ a = $no; b = $no; c = $no })
        Assert-Equal $s.items.a.status 'ok'; Assert-Equal $s.items.c.status 'waiting'
    }
    It 'turns late items red, lets them recover, and says overdue once' {
        $s = New-TdState $config; $t = [DateTime]::UtcNow
        [void]@(Update-TdState $s $config @{ b = $no } $t.AddMinutes(31)); Assert-Equal $s.items.b.status 'late'
        [void]@(Update-TdState $s $config @{ b = $yes } $t.AddMinutes(32)); Assert-Equal $s.items.b.status 'ok'
        Assert-Equal @(Update-TdState $s $config @{ a = $no } $t.AddMinutes(121))[0].type 'overdue'
        Assert-Equal @(Update-TdState $s $config @{ a = $no } $t.AddMinutes(122)).Count 0
    }
    It 'survives a reboot, a damaged file and an IT reset' {
        $f = Join-Path (New-Box).Root 'u\state.json'
        $s = New-TdState $config; [void]@(Update-TdState $s $config @{ a = $yes }); Save-TdState $s $f
        $r = Read-TdState $f $config; Assert-Equal $r.runId $s.runId; Assert-Equal $r.items.a.status 'ok'
        Assert-True ((Read-TdState $f $config 'new-token').runId -ne $s.runId) 'reset should start over'
        Set-Content $f '{broken'; Assert-True ((Read-TdState $f $config).runId)
    }
}

Describe 'OneDrive progress' {
    . "$root\Client\Touchdown.Window.ps1"
    $c = '{"timing":{"overdueMinutes":120},"items":[{"id":"onedrive","name":"OneDrive","help":"Help.","required":true,"timeoutMinutes":60,"check":{"type":"onedrive","backup":true},"fix":{"label":"Sign in","open":["x"]}},{"id":"x","name":"X","required":true,"check":{"type":"app","name":"x"}}]}' | ConvertFrom-Json
    $say = { param($s, $r, $m = 1) @(Update-TdState $s $c @{ onedrive = $r } ([DateTimeOffset]$s.startedUtc).UtcDateTime.AddMinutes($m)) }
    It 'logs each missing part once, and the row says it too' {
        $s = New-TdState -Config $c; $row = { Get-TdRowView $c.items[0] $s.items.onedrive }; Assert-Equal (& $row).Note 'Help.' 'before the first look'
        $e = & $say $s (New-TdResult $false 'Part one.'); Assert-Equal "$($e.type)|$($e.detail)" 'info|OneDrive: Part one.'; Assert-Equal (& $row).Note 'Part one.'
        $e = & $say $s (New-TdResult $false 'Part two.'); Assert-Equal $e.detail 'OneDrive: Part two.'; Assert-Equal (& $row).Note 'Part two.'
        $s = $s | ConvertTo-Json -Depth 5 | ConvertFrom-Json; Assert-Equal @(& $say $s (New-TdResult $false 'Part one.')).Count 0 'also after a restart'
        $e = & $say $s (New-TdResult $false 'Part two.') 61; Assert-Equal "$($e.type)|$($e.status)|$($e.detail)" 'check|late|Part two.'; Assert-Equal (& $row).Note "Part two. Contact IT if it doesn't finish soon."; Assert-Equal (& $row).Button $true
    }
    It 'stays green once proven, also without latch in the checklist' {
        $s = New-TdState -Config $c; $e = & $say $s (New-TdResult $true 'Proof.'); Assert-Equal "$($e.status)|$($e.detail)" 'ok|Proof.'
        $lost = New-TdResult $false 'Lost.'; $lost | Add-Member Break $true; Assert-Equal @(& $say $s $lost).Count 0; Assert-Equal $s.items.onedrive.status 'ok'; Assert-Equal (Get-TdStatusWord $c.items[0] 'ok') 'Backed up'
        $c.items[0] | Add-Member latch $false; try { Assert-Equal (& $say $s $lost).status 'waiting' 'unless the checklist says so' } finally { $c.items[0].PSObject.Properties.Remove('latch') }
    }
}

Describe 'Sender' {
    It 'takes notes from the drop folder in order, under the real owner' {
        $p = New-Box; $s = New-TdState $config
        Write-TdDrop $p.Drop $s ([pscustomobject]@{ type = 'started' }); Write-TdDrop $p.Drop $s ([pscustomobject]@{ type = 'check'; itemId = 'a'; status = 'ok' })
        $e = @(Read-TdDrop $p $config); Assert-Equal (($e | ForEach-Object { $_.type }) -join ',') 'started,check'; Assert-True ($e[0].sid -like 'S-1-5-*')
        Assert-Equal @(Get-ChildItem $p.Drop).Count 0
        Remove-Item $p.Root -Recurse -Force
    }
    It 'throws away junk, oversized files and made-up events' {
        $p = New-Box; $id = [guid]::NewGuid()
        Set-Content "$($p.Drop)\$(NoteName 1)" 'junk'; Set-Content "$($p.Drop)\$(NoteName 2)" ('x' * 20000)
        Set-Content "$($p.Drop)\$(NoteName 3)" "{`"schema`":1,`"runId`":`"$id`",`"startedUtc`":`"2026-01-01T00:00:00Z`",`"timeUtc`":`"2026-01-01T00:00:00Z`",`"type`":`"failed`"}"
        Set-Content "$($p.Drop)\$(NoteName 4)" "{`"schema`":1,`"runId`":`"..\\..\\x`",`"startedUtc`":`"2026-01-01T00:00:00Z`",`"timeUtc`":`"2026-01-01T00:00:00Z`",`"type`":`"started`"}"
        Assert-Equal @(Read-TdDrop $p $config | Where-Object { $_ }).Count 0; Assert-Equal @(Get-ChildItem $p.Drop).Count 0
        Remove-Item $p.Root -Recurse -Force
    }
    It 'takes a note with an impossible date, and uses its own clock' {
        $p = New-Box; $id = [guid]::NewGuid().ToString(); $n = 0
        foreach ($type in 'started', 'completed', 'declined') { foreach ($when in @('0001-01-01T00:00:00Z', '9999-12-31T23:59:59Z'), @('9999-12-31T23:59:59Z', '0001-01-01T00:00:00Z')) { $n++; Set-Content "$($p.Drop)\$(NoteName $n)" (@{ schema = 1; runId = $id; startedUtc = $when[0]; timeUtc = $when[1]; type = $type; policy = @{ decidedUtc = $when[0] } } | ConvertTo-Json) } }
        [void](Receive-TdDrop $p $config); Assert-Equal @(Get-ChildItem $p.Drop).Count 0; $r = Read-TdRun $p; Assert-Equal $r.result 'completed'
        Assert-True ([Math]::Abs(([DateTime]::UtcNow - ([DateTimeOffset]$r.finishedUtc).UtcDateTime).TotalMinutes) -lt 2)
        # A run that an older version saved with such dates.
        $r.startedUtc = '0001-01-01T00:00:00Z'; $r.finishedUtc = '9999-12-31T23:59:59Z'; Assert-True ((Write-TdCertificate $p $r $config) -match '\.html$'); Remove-Item $p.Root -Recurse -Force
    }
    It 'credits a note of the Administrators group only when it is certain whose it is' {
        $a = 'S-1-5-21-1-2-3-1001'; $b = 'S-1-12-1-5-6-7-8'; $on = { param($s) [pscustomobject]@{ Sid = $s } }; $runs = @([pscustomobject]@{ runId = 'r1'; sid = $b; windowRunId = 'w1' }, [pscustomobject]@{ runId = 'r0'; sid = 'S-1-5-18' })
        Assert-Equal (Get-TdNotePerson 'x' $runs @((& $on $a), (& $on $a))) $a 'only one person is here'
        Assert-Equal (Get-TdNotePerson 'x' $runs @((& $on $a), (& $on $b))) '' 'two people'; Assert-Equal (Get-TdNotePerson 'x' $runs @((& $on $a), (& $on ''))) '' 'Windows does not say'; Assert-Equal (Get-TdNotePerson 'x' $runs @()) ''
        foreach ($id in 'r1', 'w1') { Assert-Equal (Get-TdNotePerson $id $runs @((& $on $a), (& $on $b))) $b 'their own run' }; Assert-Equal (Get-TdNotePerson 'r0' $runs @()) '' 'the computer is not a person'
        # Not certain at first: it does not take over the run of the computer. Later it is certain, and the run becomes theirs.
        $p = New-Box; Start-TdSetupRun $p $config; $id = [guid]::NewGuid().ToString(); $e = { param($s, $x) [pscustomobject]@{ runId = $id; sid = $s; startedUtc = '2026-12-26T19:00:00Z'; timeUtc = '2026-12-26T19:00:00Z'; type = $x; itemId = ''; status = ''; detail = '' } }
        Add-TdEvent $p $config (& $e 'S-1-5-32-544' 'started'); Assert-Equal @(Read-TdRun $p | Where-Object sid -eq 'S-1-5-18').Count 1
        Add-TdEvent $p $config (& $e $a 'completed'); $r = Read-TdRun $p | Where-Object runId -eq $id; Assert-Equal "$($r.sid)|$($r.result)" "$a|completed"; Remove-Item $p.Root -Recurse -Force
    }
    It 'does not let one person write into another person''s run' {
        $p = New-Box; $id = [guid]::NewGuid().ToString(); $t = '2026-01-01T00:00:00Z'
        Add-TdEvent $p $config ([pscustomobject]@{ runId = $id; sid = $me; startedUtc = $t; timeUtc = $t; type = 'started'; itemId = ''; status = ''; detail = '' })
        Add-TdEvent $p $config ([pscustomobject]@{ runId = $id; sid = 'S-1-5-21-1-1-1-1'; startedUtc = $t; timeUtc = $t; type = 'completed'; itemId = ''; status = ''; detail = '' })
        Assert-Equal (Read-TdRun $p).result ''; Remove-Item $p.Root -Recurse -Force
    }
    It 'keeps everything when offline, then gives up on a stale run and writes a safe certificate' {
        $p = New-Box; $id = [guid]::NewGuid().ToString(); $t = '2026-01-01T00:00:00Z'
        Add-TdEvent $p $config ([pscustomobject]@{ runId = $id; sid = $me; startedUtc = $t; timeUtc = $t; type = 'started'; itemId = ''; status = ''; detail = '' })
        Assert-Equal (Send-TdQueue $p $config) $false; Assert-Equal @(Get-ChildItem "$($p.Queue)\$id").Count 1
        Stop-TdOldRun $p $config; Assert-Equal (Read-TdRun $p).result ''
        Set-Used $p 49; Stop-TdOldRun $p $config; Assert-Equal (Read-TdRun $p).result 'failed'
        $html = Get-Content (Get-ChildItem $p.Logs -Filter *.html).FullName -Raw
        Assert-True ($html -match 'Setup not finished' -and $html -match 'Item &lt;B&gt;' -and $html -notmatch 'Item <B>')
        Assert-True (@(Get-Content $p.Audit | ForEach-Object { $_ | ConvertFrom-Json }).Count -ge 2)
        Remove-Item $p.Root -Recurse -Force
    }
}

Describe 'Window' {
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
    . "$PSScriptRoot\..\Client\Touchdown.Window.ps1"
    $cfg = Read-TdConfig "$PSScriptRoot\..\touchdown.json"
    It 'installs every file the window needs' {
        $list = Get-Content "$PSScriptRoot\..\Client\Install-Touchdown.ps1" -Raw
        foreach ($f in Get-ChildItem "$PSScriptRoot\..\Client" -File) { Assert-True ($list -match [regex]::Escape("'$($f.Name)'") -or $list -match [regex]::Escape("\$($f.Name)")) "$($f.Name) is not installed" }
    }
    It 'shows time in plain words' {
        Assert-Equal (Format-TdDuration 0.4) 'less than 1 min'; Assert-Equal (Format-TdDuration 12.9) '12 min'; Assert-Equal (Format-TdDuration 74) '1 h 14 min'
        Assert-Equal (Format-TdDuration 120) '2 h'; Assert-Equal (Format-TdDuration 5000) ''
    }
    It 'tells your jobs apart from things that install themselves' {
        $mine = [pscustomobject]@{ fix = 'x'; help = 'h' }; $auto = [pscustomobject]@{ help = 'h' }; $s = { param($x) [pscustomobject]@{ status = $x; detail = 'd' } }
        Assert-Equal (Get-TdRowView $mine (& $s 'waiting')).Mark 'todo'; Assert-Equal (Get-TdRowView $auto (& $s 'waiting')).Mark 'working'
        Assert-Equal (Get-TdRowView $auto (& $s 'waiting') $false).Mark 'still'; Assert-True (-not (Get-TdRowView $mine (& $s 'ok')).Button); Assert-True (Get-TdRowView $mine (& $s 'late')).Button
        $cfg = [pscustomobject]@{ items = @([pscustomobject]@{ id='a'; required=$true }, [pscustomobject]@{ id='b'; required=$true }, [pscustomobject]@{ id='c'; required=$false }) }
        $st = { param($a, $b, $c, $r) [pscustomobject]@{ result = $r; items = [pscustomobject]@{ a = [pscustomobject]@{ status=$a }; b = [pscustomobject]@{ status=$b }; c = [pscustomobject]@{ status=$c } } } }
        Assert-Equal (Get-TdOutcome $cfg (& $st 'ok' 'late' 'waiting' '')) 'stuck'
        Assert-Equal (Get-TdOutcome $cfg (& $st 'late' 'waiting' 'ok' '')) 'working'
        Assert-Equal (Get-TdOutcome $cfg (& $st 'ok' 'ok' 'late' 'completed')) 'done'
        $acc = [pscustomobject]@{ accept = [pscustomobject]@{ text = 'I agree' } }
        Assert-True (Test-TdNeedsAccept $acc ([pscustomobject]@{ result = 'completed' }))
        Assert-True (-not (Test-TdNeedsAccept $acc ([pscustomobject]@{ result = 'completed'; acceptedUtc = '2026-12-25T00:00:00Z' })))
        Assert-True (-not (Test-TdNeedsAccept ([pscustomobject]@{ items = @() }) ([pscustomobject]@{ result = 'completed' })))
        $acc2 = [pscustomobject]@{ accept = [pscustomobject]@{ text = 'I agree'; linkUrl = 'https://x' } }
        Assert-Equal (Get-TdAcceptNote $acc2 ([pscustomobject]@{ policyOpenedUtc = '2026-12-26T03:02:00Z' })) 'Opened the policy at 2026-12-26 03:02 UTC. Accepted: I agree'
        Assert-Equal (Get-TdAcceptNote $acc2 ([pscustomobject]@{})) 'Did not open the policy. Accepted: I agree'
        Assert-Equal (Get-TdAcceptNote $acc ([pscustomobject]@{})) 'Accepted: I agree'
        $big = [pscustomobject]@{ id='o'; name='O'; required=$true; help='Normal'; slowAfterMinutes=30; slowNote='Still going' }
        Assert-Equal (Get-TdRowView $big (& $s 'waiting') -Minutes 10).Note 'Normal'; Assert-Equal (Get-TdRowView $big (& $s 'waiting') -Minutes 31).Note 'Still going'
    }
    It 'goes from to-do to finished, in every theme' {
        foreach ($theme in 'Light', 'Dark', 'Contrast') {
            $st = New-TdState -Config $cfg; $v = New-TdWindow -Config $cfg -State $st -Theme $theme
            Update-TdWindow; Assert-Equal $v.Ui.YouTitle.Text 'For you to do'
            foreach ($i in $cfg.items) { if ($i.required) { $st.items.($i.id).status = 'ok' } }; $st.result = 'completed'
            Update-TdWindow; Assert-Equal $v.Ui.Heading.Text $(if (Test-TdMustAnswer $cfg $st) { 'One last step' } else { $cfg.brand.doneTitle }); Assert-Equal "$($v.Ui.AutoArea.Visibility)" 'Visible' 'optional items still show'
            foreach ($i in $cfg.items) { $st.items.($i.id).status = 'ok' }
            Update-TdWindow; Assert-Equal "$($v.Ui.AutoArea.Visibility)|$($v.Ui.AutoTitle.Text)" 'Visible|Installed for you' 'every step stays'
            foreach ($r in $v.Rows.Values) { Assert-Equal "$($r.Mark.Tag)|$($r.Border.Visibility)|$([bool]$r.Status.Text)" 'ok|Visible|True' }
            $v.Window.Close()
        }
    }
    It 'reports the policy link, the box and the button' {
        $c = $cfg | ConvertTo-Json -Depth 9 | ConvertFrom-Json; $c | Add-Member accept ([pscustomobject]@{ text = 'I agree'; linkUrl = 'rundll32.exe' }) -Force      # opens nothing
        $st = New-TdState -Config $c; $st.result = 'completed'; $v = New-TdWindow -Config $c -State $st -Theme 'Light'; $said = New-Object Collections.ArrayList
        $v.Report = { param($n) [void]$said.Add($n.type) }.GetNewClosure(); Update-TdWindow
        $click = { param($b) $b.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
        Assert-Equal $v.Ui.Accept.IsEnabled $false; & $click $v.Ui.AcceptLink; Assert-Equal $v.Ui.Accept.IsEnabled $true
        foreach ($on in $true, $false, $true) { $v.Ui.Accept.IsChecked = $on; Assert-Equal $v.Ui.Agree.IsEnabled $on }
        & $click $v.Ui.Agree; Assert-Equal ($said -join ',') 'policy,ticked,unticked,ticked'; Assert-True ([bool]$st.acceptedUtc)
        Assert-Equal "$($v.Pressed)|$($v.PolicyAs)|$($v.Ui.PolicyMark.Tag)|$($v.Ui.AcceptArea.Visibility)|$($v.Ui.Action.Content)" 'False|yes|ok|Collapsed|Close' 'the window stays and shows it green'; Assert-True ($v.Ui.PolicyStatus.Text -match '^Accepted \S')
    }
    It 'gives IT what they need' {
        $ab = [pscustomobject]@{ Person = 'Jordan Lee'; Mail = 'j@x.com'; Rows = [ordered]@{ 'Serial number' = 'SN1' } }
        $x = Get-TdSupportText $cfg (New-TdState -Config $cfg) $ab; Assert-True ($x -match 'Serial number: SN1' -and $x -match 'Jordan Lee' -and $x -match 'Microsoft Teams')
    }
    It 'copies again when another program holds the clipboard, and says why when it cannot' {
        $h = @{ N = 0; Text = '' }; $busy = { param($t) $h.N++; if ($h.N -lt 3) { throw 'busy' }; $h.Text = $t }.GetNewClosure()
        Assert-Equal (Copy-TdText 'abc' -Set $busy -Get { 'other' }) ''; Assert-Equal "$($h.N)|$($h.Text)" '3|abc'
        Assert-Equal (Copy-TdText 'abc' -Set { param($t) throw 'still busy' } -Get { 'other' }) 'still busy'
        Assert-Equal (Copy-TdText 'abc' -Set { param($t) throw 'late' } -Get { 'abc' }) '' 'the text was there after all'
    }
    It 'says on the button and in the log whether it copied' {
        $v = New-TdWindow -Config $cfg -State (New-TdState -Config $cfg) -Theme 'Light'; $said = New-Object Collections.ArrayList; $v.Report = { param($n) [void]$said.Add($n.detail) }.GetNewClosure()
        $press = { $v.Ui.Copy.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
        Mock Copy-TdText { '' }; & $press; Assert-Equal "$($v.Ui.Copy.Content)" 'Copied. You can paste it now.'; Assert-Equal $said[0] "Clicked 'Copy details'. It copied."
        Mock Copy-TdText { 'busy' }; & $press; Assert-Equal "$($v.Ui.Copy.Content)" "It didn't copy. Try again."; Assert-Equal $said[1] "Clicked 'Copy details'. It did NOT copy. Windows said: busy"
        $v.CopiedAt = [DateTime]::UtcNow.AddSeconds(-9); Update-TdWindow; Assert-Equal "$($v.Ui.Copy.Content)" 'Copy details'
    }
    It 'shows the person and computer on the left' {
        Assert-Equal (Get-TdInitials 'Jordan Lee') 'JL'; Assert-Equal (Get-TdInitials 'Lee, Jordan') 'JL'; Assert-Equal (Get-TdInitials 'jordan') 'J'; Assert-Equal (Get-TdInitials '') '?'
        $v = New-TdWindow -Config $cfg -State (New-TdState -Config $cfg) -Theme 'Light'
        Set-TdAbout ([pscustomobject]@{ Person = 'Jordan Lee'; Mail = ''; Rows = [ordered]@{ 'Computer name' = 'PC1'; 'Model' = '' } })
        Assert-Equal $v.Ui.PersonName.Text 'Jordan Lee'; Assert-Equal "$($v.Ui.PersonMail.Visibility)" 'Collapsed'
        Assert-Equal $v.Ui.AboutRows.Children.Count 4 'blank facts are left out'; $v.Window.Close()
    }
    It 'says in words that the Intune service is starting or stopping' {
        foreach ($c in @('StartPending', 'starting'), @('StopPending', 'stopping'), @('Running', 'running')) {
            function Get-Service { [pscustomobject]@{ Status = $c[0] } }
            try { Assert-Equal (Get-TdComputerFact)['imeservice'] "Intune Management Extension service: $($c[1])." } finally { Remove-Item function:Get-Service }
        }
    }
    It 'reads the facts from this computer' {
        $a = Get-TdAbout; Assert-True ([bool]$a.Person); Assert-Equal $a.Rows['Computer name'] $env:COMPUTERNAME; Assert-True ($a.Rows['Windows'] -match 'Windows 1\d' -and $a.Rows['Storage'] -match 'GB free')
    }
    It 'tells screen readers how each item is doing, and says only real news' {
        $said = New-Object Collections.ArrayList; function Send-TdSpoken { param($Element) [void]$said.Add($Element.Text) }
        $st = New-TdState -Config $cfg; $v = New-TdWindow -Config $cfg -State $st -Theme 'Light'; $read = { param($Id) [Windows.Automation.Peers.UIElementAutomationPeer]::CreatePeerForElement($v.Rows[$Id].Name).GetName() }
        Update-TdWindow; Assert-Equal "$(& $read 'onedrive')|$(& $read 'office')" 'OneDrive, To do|Microsoft 365 Apps, In progress'; Assert-Equal $said.Count 0 'the first look is not news'
        $st.items.office.status = 'late'; $st.items.onedrive.status = 'ok'; Update-TdWindow; Update-TdWindow
        Assert-Equal "$(& $read 'onedrive')|$(& $read 'office')" 'OneDrive|Microsoft 365 Apps, Needs attention' 'the note already says Done'; Assert-Equal ($said -join '|') '1 of 5 required steps done' 'once, not at every look'
        foreach ($i in $cfg.items) { $st.items.($i.id).status = 'ok' }; $st.result = 'completed'; Update-TdWindow; Update-TdWindow; Assert-Equal ($said -join '|') "1 of 5 required steps done|$($v.Ui.Heading.Text)" 'at the end only the heading'
        foreach ($n in 'Count', 'Heading') { Assert-Equal "$([Windows.Automation.AutomationProperties]::GetLiveSetting($v.Ui[$n]))" 'Polite' }
        $v.Answered = $true; $v.Window.Close()
    }
    It 'follows light, dark and high contrast while it is open' {
        $now = @{ Look = 'Light' }; function Get-TdTheme { $now.Look }; $colors = { param($x) (@($x.Window.Resources.Keys | Where-Object { $x.Window.Resources[$_] -is [Windows.Media.SolidColorBrush] } | Sort-Object | ForEach-Object { "$_ $($x.Window.Resources[$_].Color)" }) -join ',') }
        [xml]$x = Get-Content "$root\Client\Touchdown.xaml" -Raw; $plain = [pscustomobject]@{ Window = [Windows.Markup.XamlReader]::Load((New-Object Xml.XmlNodeReader $x)) }
        $c = $cfg | ConvertTo-Json -Depth 20 | ConvertFrom-Json; $c.brand.accent = '#0B5C6B'; $v = New-TdWindow -Config $c -State (New-TdState -Config $c); Update-TdWindow; $light = & $colors $v; Assert-Equal $light (& $colors $plain) 'the same colors as the xaml'
        $now.Look = 'Dark'; Update-TdWindow; Assert-Equal "$($v.Window.Background.Color)" '#FF1C2226'
        $now.Look = 'Contrast'; Update-TdWindow; Assert-Equal "$($v.Window.Background.Color)" "$([Windows.SystemColors]::WindowColor)"
        $now.Look = 'Light'; Update-TdWindow; Assert-Equal (& $colors $v) $light 'nothing is left behind'; $v.Answered = $true; $v.Window.Close()
        $v = New-TdWindow -Config $c -State (New-TdState -Config $c) -Theme 'Dark'; Update-TdWindow; Assert-Equal "$($v.Window.Background.Color)" '#FF1C2226' 'a look asked for by name stays'; $v.Answered = $true; $v.Window.Close()
    }
    function script:Show-Off {          # really laid out, but off screen
        param($Config, [double]$Width = 1920, [double]$Height = 1032, [scriptblock]$Set = { })
        $st = New-TdState -Config $Config; . $Set; $v = New-TdWindow -Config $Config -State $st -Theme 'Light' -Screen (New-Object Windows.Size $Width, $Height); $v.Window.ShowActivated = $false; $v.Window.ShowInTaskbar = $false; $v.Window.Tag = New-Object Windows.Point 0, 0; $v.Window.Left = -4000
        Update-TdWindow; $v.Window.Show(); $v.Window.UpdateLayout(); $v
    }
    function script:New-List {          # this many apps, with or without steps for the person and a policy
        param([int]$Apps, [bool]$You = $true, [bool]$Policy = $true, [string]$Name = 'App')
        $c = $cfg | ConvertTo-Json -Depth 20 | ConvertFrom-Json; $c.items = @($c.items | Where-Object { $You -and (Get-TdProp $_ 'fix') }) + @(for ($n = 1; $n -le $Apps; $n++) { [pscustomobject]@{ id = "a$n"; name = "$Name $n"; help = 'Installs by itself.'; required = $true; check = [pscustomobject]@{ type = 'app'; name = 'x' } } })
        if (-not $Policy) { $c.PSObject.Properties.Remove('accept') }; $c
    }
    It 'shows what the person does first, then the apps, then the policy, also for the keyboard and screen readers' {
        $v = Show-Off $cfg -Set { foreach ($i in $cfg.items) { if ($i.id -ne 'onedrive') { $st.items.($i.id).status = 'ok' } }; $st.items.onedrive.status = 'ok'; $st.result = 'completed' }; $ui = $v.Ui
        try {
            $y = { param($e) $e.TranslatePoint((New-Object Windows.Point 0, 0), $ui.Top).Y }; $order = @($v.Rows['company-portal'].Name, $v.Rows['onedrive'].Name, $ui.AutoTitle, $v.Rows['office'].Name, $ui.PolicyTitle)
            for ($n = 1; $n -lt $order.Count; $n++) { Assert-True ((& $y $order[$n]) -gt (& $y $order[$n - 1])) "$($order[$n].Text) is too high" }
            $names = New-Object Collections.ArrayList; $walk = { param($p) foreach ($k in @($p.GetChildren() | Where-Object { $_ })) { [void]$names.Add($k.GetName()); & $walk $k } }; & $walk ([Windows.Automation.Peers.UIElementAutomationPeer]::CreatePeerForElement($v.Window))
            $said = @($names | Where-Object { $_ -in 'Company Portal', 'OneDrive', 'Installed for you', 'Microsoft 365 Apps', "$($cfg.accept.title), To do" }); Assert-Equal ($said -join '|') "Company Portal|OneDrive|Installed for you|Microsoft 365 Apps|$($cfg.accept.title), To do"
            $next = $v.Rows['onedrive'].Button; $next.Visibility = 'Visible'; $v.Window.UpdateLayout(); Assert-True ($ui.PolicyRow.IsAncestorOf($next.PredictFocus('Down'))) 'the policy comes after the buttons'
        } finally { $v.Answered = $true; $v.Window.Close() }
    }
    It 'picks a width and columns that fit the screen and the number of apps' {
        $is = { param($w, $h, $n) $x = Get-TdLayout $w $h $n; "$($x.Side)|$($x.Columns)|$($x.Width)" }
        Assert-Equal (& $is 1920 1032 6) 'True|1|800'; Assert-Equal (& $is 1920 1032 7) 'True|2|980'; Assert-Equal (& $is 1920 1032 28) 'True|3|1280'
        Assert-Equal (& $is 1024 728 4) 'True|1|800'; Assert-Equal (& $is 1024 728 28) 'True|2|980'; Assert-Equal (& $is 1093 566 4) 'True|2|980' 'short, so two columns sooner'
        Assert-Equal (& $is 911 464 1) 'False|1|540'; Assert-Equal (& $is 819 542 12) 'False|2|740'; Assert-Equal (& $is 683 445 12) 'False|1|540'; Assert-Equal (& $is 500 400 12) 'False|1|468'
    }
    It 'fits every number of apps on every screen, with the button in view and nothing too small' {
        $sizes = [ordered]@{ '1024x768' = 1024, 728; '1024x768 125%' = 819, 574; '1024x768 150%' = 683, 472; '1366x768' = 1366, 720; '1366x768 125%' = 1093, 566; '1366x768 150%' = 911, 464; '1920x1080' = 1920, 1032; '1920x1080 125%' = 1536, 816; '1920x1080 150%' = 1280, 672 }
        $clip = { param($e) [Windows.Controls.Primitives.LayoutInformation]::GetLayoutClip($e) }; $zero = New-Object Windows.Point 0, 0
        $all = { param($e) $e; for ($n = 0; $n -lt [Windows.Media.VisualTreeHelper]::GetChildrenCount($e); $n++) { & $all ([Windows.Media.VisualTreeHelper]::GetChild($e, $n)) } }
        foreach ($s in $sizes.Keys) { foreach ($apps in 0, 1, 4, 12, 28) {
            $c = New-List $apps -Name $(if ($apps -eq 12) { 'W' * 57 } else { 'An app with a longer name than most' }); $c.accept.mustAnswer = $false; $v = Show-Off $c $sizes[$s][0] $sizes[$s][1]; $ui = $v.Ui; $where = "$s, $apps apps:"
            try {
                Assert-True ($v.Window.ActualWidth -le $sizes[$s][0] - 32 -and $v.Window.ActualHeight -le $sizes[$s][1] - 32) "$where the window is too big"
                $at = $ui.Action.TranslatePoint($zero, $ui.Page); Assert-True ($ui.Action.IsVisible -and $at.Y -ge 0 -and $at.Y + $ui.Action.ActualHeight -le $ui.Page.ActualHeight + 1) "$where the button is out of view"; Assert-Equal "$($ui.Main.ComputedHorizontalScrollBarVisibility)" 'Collapsed'
                if ($apps -le 4 -and $sizes[$s][1] -ge 720) { Assert-Equal $ui.Main.ScrollableHeight 0 "$where it fits without scrolling" }
                $done = @{}
                foreach ($r in $v.Rows.Values) {
                    foreach ($e in $r.Name, $r.Note, $r.Status) { Assert-Equal (& $clip $e) $null "$where '$($e.Text)' is cut" }
                    $p = $r.Border.TranslatePoint($zero, $ui.Main); Assert-True ($p.X -ge 0 -and $p.X + $r.Border.ActualWidth -le $ui.Main.ViewportWidth + 1) "$where a row is too wide"
                    $spot = "$([Math]::Round($p.X))|$([Math]::Round($p.Y))"; Assert-True (-not $done[$spot]) "$where two rows in one place"; $done[$spot] = $true
                }
                if ($s -eq '1024x768') {
                    foreach ($e in @(& $all $ui.Page | Where-Object { $_.IsVisible })) {
                        if ($e -is [Windows.Controls.TextBlock] -and $e.Text -and $e.FontFamily.Source -notmatch 'Icons') { Assert-True ($e.FontSize -ge 12) "$where '$($e.Text)' is $($e.FontSize)" }
                        if ($e -is [Windows.Controls.Button]) { Assert-True ($e.ActualHeight -ge 32) "$where the button '$($e.Content)' is $($e.ActualHeight) high" }
                    }
                }
            } finally { $v.Answered = $true; $v.Window.Close() }
        } }
    }
    It 'the policy buttons, link and box are big enough to click' {
        $v = Show-Off $cfg 1024 728 { $st.result = 'completed' }
        try { foreach ($n in 'Accept', 'AcceptLink', 'Agree', 'Decline') { Assert-True ($v.Ui[$n].IsVisible -and $v.Ui[$n].ActualHeight -ge 32) "$n is $($v.Ui[$n].ActualHeight) high" } } finally { $v.Answered = $true; $v.Window.Close() }
    }
    It 'leaves out a section with nothing in it' {
        $shown = { param($Config) $v = Show-Off $Config; "$($v.Ui.YouArea.Visibility)|$($v.Ui.AutoArea.Visibility)|$($v.Ui.PolicyRow.Visibility)"; $v.Answered = $true; $v.Window.Close() }
        Assert-Equal (& $shown (New-List 2)) 'Visible|Visible|Visible'; Assert-Equal (& $shown (New-List 0)) 'Visible|Collapsed|Visible'; Assert-Equal (& $shown (New-List 2 $false)) 'Collapsed|Visible|Visible'; Assert-Equal (& $shown (New-List 2 $false $false)) 'Collapsed|Visible|Collapsed'; Assert-Equal (& $shown (New-List 0 $true $false)) 'Visible|Collapsed|Collapsed'
    }
    It 'shows a long company name in full' {
        $c = $cfg | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        foreach ($name in 'Contoso International Holdings and Partners of North America', ('W' * 60)) {
            $c.brand.company = $name; $v = New-TdWindow -Config $c -State (New-TdState -Config $c) -Theme 'Light' -Screen (New-Object Windows.Size 1920, 1032); $v.Window.ShowActivated = $false; $v.Window.ShowInTaskbar = $false; $v.Window.Tag = New-Object Windows.Point 0, 0; $v.Window.Left = -4000
            Update-TdWindow; $v.Window.Show(); $v.Window.UpdateLayout(); $t = $v.Ui.Company
            Assert-True ($t.ActualHeight -gt 30) 'one line is not enough'; Assert-Equal ([Windows.Controls.Primitives.LayoutInformation]::GetLayoutClip($t)) ''; Assert-True ($t.TranslatePoint((New-Object Windows.Point $t.ActualWidth, 0), $v.Ui.Side).X -le 232); $v.Answered = $true; $v.Window.Close()
        }
    }
    It 'the demo shows "stuck" with any checklist' {
        # In its own process: the demo ends its dispatcher when it is done.
        $c = Get-Content "$root\touchdown.json" -Raw | ConvertFrom-Json; $c.items = @($c.items | Where-Object { $_.id -ne 'office' }); $f = Join-Path $TestDrive 'other.json'; [IO.File]::WriteAllText($f, ($c | ConvertTo-Json -Depth 20))
        $got = & "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -STA -ExecutionPolicy Bypass -Command (". '$root\Dev\Show-Window.ps1' -Stage stuck -Theme Light -ConfigPath '$f' -SaveAs '$TestDrive\stuck.png'; " + '[string]$view.Stuck')
        Assert-Equal @($got)[-1] 'True'
    }
    It 'the dev relay goes on after a browser leaves' {
        $pwsh = Get-Command pwsh -ErrorAction SilentlyContinue; if (-not $pwsh) { return }          # it needs PowerShell 7
        $l = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0; $l.Start(); $port = $l.LocalEndpoint.Port; $l.Stop()
        $p = Start-Process $pwsh.Source "-NoProfile -ExecutionPolicy Bypass -File `"$root\Dev\Start-DevRelay.ps1`" -Port $port -DataFolder `"$TestDrive\relay`"" -PassThru -WindowStyle Hidden
        $ask = { try { (Invoke-WebRequest "http://localhost:$port/live" -UseBasicParsing -TimeoutSec 5).StatusCode } catch { 0 } }
        try {
            for ($n = 0; $n -lt 60 -and (& $ask) -ne 200; $n++) { Start-Sleep -Milliseconds 500 }
            Assert-Equal (& $ask) 200 'it never started'
            foreach ($n in 1..15) {          # ask for the big page and hang up at once
                $b = New-Object Net.Sockets.TcpClient 'localhost', $port; $b.LingerState = New-Object Net.Sockets.LingerOption $true, 0
                $x = [Text.Encoding]::ASCII.GetBytes("GET /board HTTP/1.1`r`nHost: localhost:$port`r`n`r`n"); $b.GetStream().Write($x, 0, $x.Length); $b.Close()
            }
            Start-Sleep 1; Assert-Equal (& $ask) 200 'it ended'
        } finally { if (-not $p.HasExited) { $p.Kill(); $p.WaitForExit() } }
    }
}
Describe 'The look and words from the checklist' {
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase; . "$root\Client\Touchdown.Window.ps1"
    $cfg = Read-TdConfig "$root\touchdown.json"; $click = { param($b) $b.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
    # No logo.png or icon.png in here, whatever is in the Client folder.
    $bare = Join-Path $TestDrive 'bare'; [void](New-Item -ItemType Directory $bare)
    function script:New-Png {          # as bytes
        param([int]$Wide, [int]$High)
        $e = New-Object Windows.Media.Imaging.PngBitmapEncoder; $e.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create([Windows.Media.Imaging.BitmapSource]::Create($Wide, $High, 96, 96, [Windows.Media.PixelFormats]::Bgra32, $null, (New-Object byte[] ($Wide * $High * 4)), $Wide * 4)))
        $m = New-Object IO.MemoryStream; $e.Save($m); , $m.ToArray()
    }
    function script:ConvertTo-Url { param([byte[]]$Bytes) 'data:image/png;base64,' + [Convert]::ToBase64String($Bytes) }
    function script:New-Look {          # the sample checklist with these changes
        param([hashtable]$Brand = @{}, [hashtable]$Words, [hashtable]$Accept = @{})
        $c = $cfg | ConvertTo-Json -Depth 20 | ConvertFrom-Json; foreach ($k in $Brand.Keys) { $c.brand | Add-Member $k $Brand[$k] -Force }; foreach ($k in $Accept.Keys) { $c.accept | Add-Member $k $Accept[$k] -Force }
        if ($Words) { $c | Add-Member words ([pscustomobject]$Words) }; $c
    }
    function script:Open-Look {
        param($Config, [string]$Theme, [string]$Folder = $bare, $State = (New-TdState -Config $Config))
        $a = @{ Config = $Config; State = $State; Folder = $Folder }; if ($Theme) { $a.Theme = $Theme }; $v = New-TdWindow @a; Update-TdWindow; $v
    }
    function script:Stop-Look { param($View) $View.Answered = $true; $View.Window.Close() }
    $wide = ConvertTo-Url (New-Png 300 64); $dark = ConvertTo-Url (New-Png 200 64); $square = ConvertTo-Url (New-Png 64 64)
    $size = { param($v) "$($v.Ui.Logo.Source.PixelWidth)|$($v.Ui.Logo.Visibility)|$($v.Ui.Company.Visibility)" }

    It 'the logo takes the place of the company name, up to 32 high' {
        $c = New-Look @{ logo = $wide }; $v = Open-Look $c 'Light'; Assert-Equal (& $size $v) '300|Visible|Collapsed'
        Assert-Equal "$($v.Ui.Logo.MaxHeight)|$($v.Ui.Logo.MaxWidth)|$($v.Ui.Logo.Margin)" '32|180|0,10,0,10'; Assert-Equal ([Windows.Automation.AutomationProperties]::GetName($v.Ui.Logo)) $c.brand.company 'screen readers hear the company'; Stop-Look $v
    }
    It 'a logo or icon in the checklist wins over the files, and the files still work' {
        $dir = Join-Path $TestDrive 'files'; [void](New-Item -ItemType Directory $dir); [IO.File]::WriteAllBytes("$dir\logo.png", (New-Png 50 20)); [IO.File]::WriteAllBytes("$dir\icon.png", (New-Png 7 7))
        $v = Open-Look (New-Look @{ logo = $wide; icon = $square }) 'Light' $dir; Assert-Equal "$(& $size $v)|$($v.Window.Icon.PixelWidth)" '300|Visible|Collapsed|64'; Stop-Look $v
        $v = Open-Look $cfg 'Light' $dir; Assert-Equal "$(& $size $v)|$($v.Window.Icon.PixelWidth)" '50|Visible|Collapsed|7'; Assert-Equal "$($v.Ui.Logo.MaxHeight)|$($v.Ui.Logo.Margin)" '22|0,0,0,0' 'the same size as before'; Stop-Look $v
        $v = Open-Look (New-Look @{ logo = 'data:image/png;base64,AAAA'; icon = 'data:image/png;base64,AAAA' }) 'Light' $dir; Assert-Equal "$(& $size $v)|$($v.Window.Icon.PixelWidth)" '50|Visible|Collapsed|7' 'broken: the files again'; Stop-Look $v
    }
    It 'without any of it the window is as it was' {
        $v = Open-Look $cfg 'Light'; Assert-Equal (& $size $v) '|Collapsed|Visible'; Assert-Equal "$($v.Ui.Company.Text)|$($v.Window.Icon.PixelWidth)" "$($cfg.brand.company)|32"; Stop-Look $v
    }
    It 'the dark logo is used on dark, and else the normal one' {
        $v = Open-Look (New-Look @{ logo = $wide; logoDark = $dark }) 'Dark'; Assert-Equal (& $size $v) '200|Visible|Collapsed'; Stop-Look $v
        $v = Open-Look (New-Look @{ logo = $wide }) 'Dark'; Assert-Equal (& $size $v) '300|Visible|Collapsed' 'no dark one'; Stop-Look $v
        $v = Open-Look (New-Look @{ logo = $wide; logoDark = 'data:image/png;base64,AAAA' }) 'Dark'; Assert-Equal (& $size $v) '300|Visible|Collapsed' 'a broken dark one'; Stop-Look $v
        $black = [Windows.Media.Colors]::Black; $white = [Windows.Media.Colors]::White
        Assert-Equal "$(Test-TdDarkBack 'Dark' $white)|$(Test-TdDarkBack 'Light' $black)|$(Test-TdDarkBack 'Contrast' $black)|$(Test-TdDarkBack 'Contrast' $white)" 'True|False|True|False' 'high contrast can be dark or light'
    }
    It 'the logo changes with the theme while the window is open' {
        $now = @{ Look = 'Light' }; function Get-TdTheme { $now.Look }
        $v = Open-Look (New-Look @{ logo = $wide; logoDark = $dark }); Assert-Equal (& $size $v) '300|Visible|Collapsed'
        $now.Look = 'Dark'; Update-TdWindow; Assert-Equal (& $size $v) '200|Visible|Collapsed'; $now.Look = 'Light'; Update-TdWindow; Assert-Equal (& $size $v) '300|Visible|Collapsed'; Stop-Look $v
        $v = Open-Look (New-Look @{ logoDark = $dark }); Assert-Equal (& $size $v) '|Collapsed|Visible' 'only a dark one'; $now.Look = 'Dark'; Update-TdWindow; Assert-Equal (& $size $v) '200|Visible|Collapsed'
        $now.Look = 'Light'; Update-TdWindow; Assert-Equal (& $size $v) '|Collapsed|Visible' 'the name comes back'; Stop-Look $v
    }
    It 'always light or always dark, but high contrast wins, also while it is open' {
        $now = @{ Look = 'Light' }; function Get-TdTheme { $now.Look }; $back = { param($v) "$($v.Window.Background.Color)" }; $contrast = "$([Windows.SystemColors]::WindowColor)"
        $v = Open-Look (New-Look @{ theme = 'dark'; logo = $wide; logoDark = $dark }); Assert-Equal "$(& $back $v)|$($v.Ui.Logo.Source.PixelWidth)" '#FF1C2226|200' 'Windows is light'
        $now.Look = 'Contrast'; Update-TdWindow; Assert-Equal (& $back $v) $contrast; Assert-Equal ($v.Look.Split('|')[0]) 'Contrast'; $now.Look = 'Light'; Update-TdWindow; Assert-Equal (& $back $v) '#FF1C2226' 'and back to dark'; Stop-Look $v
        $now.Look = 'Contrast'; foreach ($t in 'light', 'dark', 'auto') { $v = Open-Look (New-Look @{ theme = $t }); Assert-Equal $v.Look.Split('|')[0] 'Contrast' $t; Stop-Look $v }
        $now.Look = 'Dark'; $v = Open-Look (New-Look @{ theme = 'light' }); Assert-Equal (& $back $v) '#FFFFFFFF' 'Windows is dark'; Stop-Look $v
        foreach ($t in 'auto', $null) { $now.Look = 'Dark'; $v = Open-Look (New-Look $(if ($t) { @{ theme = $t } } else { @{} })); Assert-Equal (& $back $v) '#FF1C2226'; $now.Look = 'Light'; Update-TdWindow; Assert-Equal (& $back $v) '#FFFFFFFF' 'follows Windows'; Stop-Look $v }
    }
    It 'a broken or too big picture is left out and never stops the window' {
        $fine = New-Png 30 10; $claim = { param([int]$At, [byte[]]$Four) $b = [byte[]]$fine.Clone(); for ($n = 0; $n -lt 4; $n++) { $b[$At + $n] = $Four[$n] }; ConvertTo-Url $b }
        $noise = [byte[]]$fine.Clone(); for ($n = 33; $n -lt $noise.Length; $n++) { $noise[$n] = 0xAA }
        $jpg = New-Object Windows.Media.Imaging.JpegBitmapEncoder; $jpg.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create((New-Object IO.MemoryStream (, $fine)))); $m = New-Object IO.MemoryStream; $jpg.Save($m)
        $bad = [ordered]@{ 'nothing' = ''; 'no data' = 'data:image/png;base64,'; 'not base64' = 'data:image/png;base64,A'; 'a few bytes' = 'data:image/png;base64,AAAA'; 'a web address' = 'https://contoso.example/logo.png'; 'a file' = 'C:\Windows\logo.png'
            'a jpg that says png' = (ConvertTo-Url $m.ToArray()); 'another kind' = (ConvertTo-Url $fine).Replace('image/png', 'image/gif'); 'only the start' = (ConvertTo-Url $fine[0..39]); 'noise' = (ConvertTo-Url $noise)
            '1001 wide' = (ConvertTo-Url (New-Png 1001 1)); '1001 high' = (ConvertTo-Url (New-Png 1 1001)); 'says it is huge' = (& $claim 16 @(0x7F, 0xFF, 0xFF, 0xFF)); 'says it is over the top' = (& $claim 20 @(0xFF, 0xFF, 0xFF, 0xFF)); 'says it has no width' = (& $claim 16 @(0, 0, 0, 0)); 'too long' = 'data:image/png;base64,' + 'A' * 40000 }
        foreach ($k in $bad.Keys) { Assert-True ($null -eq (Read-TdPictureText $bad[$k])) "$k was taken" }
        Assert-Equal (Read-TdPictureText (ConvertTo-Url (New-Png 1000 1000))).PixelWidth 1000 '1000 is still fine'
        foreach ($k in 'noise', '1001 wide', 'not base64') { $v = Open-Look (New-Look @{ logo = $bad[$k]; logoDark = $bad[$k]; icon = $bad[$k] }) 'Dark'; Assert-Equal "$(& $size $v)|$($v.Window.Icon.PixelWidth)" '|Collapsed|Visible|32' $k; Stop-Look $v }
    }

    $names = @((Get-Content "$root\touchdown.schema.json" -Raw | ConvertFrom-Json).properties.words.properties.PSObject.Properties.Name)
    It 'the schema and the window know the same words' { Assert-Equal (($names | Sort-Object) -join ',') ((@($script:OurWords.Keys) | Sort-Object) -join ',') }
    # Goes through everything the window can show, and gives back each text, tooltip and screen reader name on the way.
    function script:Get-Shown {
        param([hashtable]$Words)
        $seen = New-Object 'Collections.Generic.HashSet[string]'
        $look = {
            Update-TdWindow; $todo = New-Object Collections.Queue; $todo.Enqueue($v.Window)
            while ($todo.Count) {
                $e = $todo.Dequeue(); if ($e -isnot [Windows.DependencyObject]) { continue }
                foreach ($t in $e.Text, $e.Content, $e.ToolTip, [Windows.Automation.AutomationProperties]::GetName($e), [Windows.Automation.AutomationProperties]::GetHelpText($e)) { if ($t -is [string] -and $t) { [void]$seen.Add($t) } }
                foreach ($k in [Windows.LogicalTreeHelper]::GetChildren($e)) { $todo.Enqueue($k) }
            }
        }
        foreach ($out in $true, $false) {
            $c = New-Look -Words $Words -Accept @{ mustAnswer = $true; signOutOnDecline = $out; declineReasonMin = $(if ($out) { 20 } else { 0 }) }; $st = New-TdState -Config $c
            $c.items += '{"id":"p","name":"Program","required":true,"check":{"type":"process","name":"x"}}', '{"id":"s","name":"Script","required":true,"check":{"type":"script","file":"x.ps1"}}' | ConvertFrom-Json
            if (-not $out) { $c.items[1].check.backup = $false }; $st = New-TdState -Config $c; $v = Open-Look $c 'Light' -State $st; & $look
            foreach ($s in 'late', 'ok') { foreach ($i in $c.items) { $st.items.($i.id).status = $s }; if ($s -eq 'ok') { $st.items.zscaler.status = 'waiting'; $st.result = 'completed' }; & $look }
            $st.items.zscaler.status = 'ok'; & $look; $st | Add-Member acceptedUtc ([DateTime]::UtcNow.ToString('o')) -Force; & $look; $v.CopiedAt = [DateTime]::UtcNow.AddSeconds(-9); & $look; Stop-Look $v
        }
        @($seen)
    }
    It 'every word can be changed, and none of ours is left behind' {
        $mine = @{}; foreach ($n in $names) { $mine[$n] = "Mine-$n" }; $mine.reasonAsk = 'Mine-reasonAsk {n}/{n}'; $all = Get-Shown $mine
        foreach ($n in $names) { Assert-True ([bool]@($all | Where-Object { $_ -match "Mine-$n\b" }).Count) "$n is never shown" }
        foreach ($n in $names) { Assert-True (-not @($all | Where-Object { ($_ -split "`n")[0] -ceq $script:OurWords[$n] }).Count) "our own $n is still there" }
        Assert-True ($all -contains 'Mine-reasonAsk 20/20'); Assert-True (-not @($all | Where-Object { $_ -match '\{n\}' }).Count) 'the number is filled in'
        foreach ($say in 'Microsoft 365 Apps, Mine-inProgress', 'Mine-declineTitle Mine-reasonAsk 20/20', 'Mine-declineTitle Mine-reasonOptional') { Assert-True ($all -ccontains $say) "a screen reader does not hear: $say" }
    }
    It 'words left out, or empty, are ours, exactly as they were' {
        $all = Get-Shown; foreach ($n in $names | Where-Object { $_ -notin 'reasonAsk', 'declineText' }) { Assert-True ([bool]@($all | Where-Object { ($_ -split "`n")[0] -ceq $script:OurWords[$n] }).Count) "$n is missing" }
        foreach ($t in 'Why? Write at least 20 characters.', 'Are you sure you want to decline? Reason, at least 20 characters', 'Are you sure you want to decline? Reason, optional', "You can keep using your computer. We'll ask you again the next time you sign in. Your company will see that you declined.",
            "You'll be signed out of this computer right away, and anything you haven't saved will be lost. Save your work first. We'll ask you again the next time you sign in. Your company will see that you declined.") { Assert-True ($all -ccontains $t) "missing: $t" }
        $blank = @{}; foreach ($n in $names) { $blank[$n] = ' ' }; Assert-Equal ((Get-Shown $blank | Where-Object { $_ -notmatch '\d:\d' } | Sort-Object) -join '|') (($all | Where-Object { $_ -notmatch '\d:\d' } | Sort-Object) -join '|')
    }
    It 'the sign-out warning is always there, whatever the words are' {
        foreach ($own in 'Nothing will happen.', ' ', $null) {
            $v = Open-Look (New-Look -Words $(if ($null -ne $own) { @{ declineText = $own; declineSignOut = 'OK' } } else { @{} }) -Accept @{ signOutOnDecline = $true }) 'Light'
            foreach ($t in $v.Ui.DeclineText.Text, [Windows.Automation.AutomationProperties]::GetHelpText($v.Ui.Reason)) { Assert-True ($t.StartsWith("You'll be signed out of this computer right away, and anything you haven't saved will be lost. Save your work first. ")) "gone with '$own'" }; Stop-Look $v
        }
        $v = Open-Look (New-Look -Words @{ declineText = 'Talk to us first.' } -Accept @{ signOutOnDecline = $false }) 'Light'; Assert-Equal $v.Ui.DeclineText.Text 'Talk to us first.' 'no warning without the sign-out'; Stop-Look $v
    }
    It 'the log keeps our words' {
        $v = Open-Look (New-Look -Words @{ copy = 'Grab it'; ticket = 'Shout'; waiting = 'Hold on' }) 'Light'; $said = New-Object Collections.ArrayList; $v.Report = { param($n) [void]$said.Add($n.detail) }.GetNewClosure()
        Mock Copy-TdText { '' }; Mock Start-Process { }; & $click $v.Ui.Copy; & $click $v.Ui.Ticket; Assert-Equal ($said -join '|') "Clicked 'Copy details'. It copied.|Clicked 'Open a ticket'."
        $v.CopiedAt = [DateTime]::UtcNow.AddSeconds(-9); Update-TdWindow; Assert-Equal "$($v.Ui.Copy.Content)" 'Grab it' 'their word comes back'; Stop-Look $v
    }
    It 'the longest words fit on every screen' {
        $long = @{}; foreach ($n in $names) { $long[$n] = ('Longer words than anyone needs ' * 7).Substring(0, 199) + '.' }
        $c = New-Look @{ logo = $wide } $long @{ declineReasonMin = 20 }; $cut = { param($e) [Windows.Controls.Primitives.LayoutInformation]::GetLayoutClip($e) }
        foreach ($s in @(1920, 1032), @(1280, 672), @(911, 464)) { foreach ($phase in 'working', 'answer', 'decline', 'stuck') {
            $st = New-TdState -Config $c; if ($phase -eq 'stuck') { foreach ($i in $c.items) { $st.items.($i.id).status = 'late' } } elseif ($phase -ne 'working') { foreach ($i in $c.items) { $st.items.($i.id).status = 'ok' }; $st.result = 'completed' }
            $v = New-TdWindow -Config $c -State $st -Folder $bare -Theme 'Light' -Screen (New-Object Windows.Size $s[0], $s[1]); $w = $v.Window; $w.ShowActivated = $false; $w.ShowInTaskbar = $false; $w.Tag = New-Object Windows.Point 0, 0; $w.Left = -4000; $ui = $v.Ui
            try {
                Update-TdWindow; $w.Show(); if ($phase -eq 'decline') { Show-TdDecline $true }; $w.UpdateLayout(); $w.UpdateLayout()
                $look = @($ui.Heading, $ui.YouTitle, $ui.AutoTitle, $ui.Copy, $ui.PolicyStatus) + @(switch ($phase) { 'answer' { $ui.Decline, $ui.Agree, $ui.AcceptText } 'decline' { $ui.DeclineTitle, $ui.DeclineText, $ui.ReasonAsk, $ui.DeclineBack, $ui.DeclineYes } 'stuck' { $ui.Ticket, $ui.Action, $ui.Support } }) + @($v.Rows.Values | ForEach-Object { $_.Name, $_.Status })
                foreach ($e in $look | Where-Object { $_.IsVisible }) {
                    Assert-Equal (& $cut $e) '' "$($s[0]) $phase $($e.Name) is cut"; Assert-True ($e.ActualWidth -ge 40 -or -not $e.Text) "$($s[0]) $phase $($e.Name) $($e.Text) has no room"
                    Assert-True ($e.TranslatePoint((New-Object Windows.Point $e.ActualWidth, 0), $ui.Page).X -le $ui.Page.ActualWidth + 1) "$($s[0]) $phase $($e.Name) sticks out"
                }
                Assert-True ($ui.Main.ViewportHeight -ge 100) "$($s[0]) $phase the page has only $($ui.Main.ViewportHeight) left"
            } finally { Stop-Look $v }
        } }
    }
}
Describe 'Opening an app for the person' {
    It 'keeps trying after a failure, gives a started app time, and stops in the end' {
        Assert-Equal (Get-TdOpenWait 1 $false) 15; Assert-Equal (Get-TdOpenWait 40 $false) -1
        Assert-Equal (Get-TdOpenWait 1 $true) 60; Assert-Equal (Get-TdOpenWait 9 $true) 60; Assert-Equal (Get-TdOpenWait 10 $true) -1
    }
    It 'says why Windows could not open it' {
        Assert-Equal (Open-TdFix ([pscustomobject]@{ open = @('shell:AppsFolder\No.Such.App_8wekyb3d8bbwe!App') })) $false
        Assert-True ($script:OpenError -match '^0x8') "Got '$script:OpenError'"
    }
}

Describe 'Coming back in front' {
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase; . "$root\Client\Touchdown.Window.ps1"; $cfg = Read-TdConfig "$root\touchdown.json"
    $app = { param([bool]$Seen, [bool]$Theirs, [int]$Times) @{ Seen = $Seen; Theirs = $Theirs; Times = $Times } }
    It 'goes in front of an app that opened by itself, and stays behind what the person opened' {
        $a = & $app; Assert-Equal (Test-TdComeBack -Covers $a) $true; Assert-Equal "$($a.Times)|$($a.Theirs)" '1|False'
        Assert-Equal (Test-TdComeBack -Covers (& $app) -Picked $true) $true 'a click in Touchdown does not make a new window theirs'
        $a = & $app; Assert-Equal (Test-TdComeBack -Covers $a -Busy $true) $false 'they were just opening something'; Assert-Equal (Test-TdComeBack -Covers $a) $false 'and it stays theirs an hour later'
    }
    It 'leaves a window alone once the person picks it' {
        $a = & $app; [void](Test-TdComeBack -Covers $a); $a.Seen = $true; Assert-Equal (Test-TdComeBack -Covers $a -Picked $true) $false; Assert-Equal (Test-TdComeBack -Covers $a) $false
        Assert-Equal (Test-TdComeBack -Covers (& $app $true) -Picked $true) $false 'one that was behind Touchdown all along'
    }
    It 'gives up after 3 times against a window that keeps coming back' {
        $a = & $app; $got = 1..6 | ForEach-Object { Test-TdComeBack -Covers $a; $a.Seen = $true }; Assert-Equal ($got -join ',') 'True,True,True,False,False,False'
    }
    It 'never covers a Windows sign-in or permission window, or anything of theirs' {
        $a = & $app; Assert-Equal (Test-TdComeBack -Covers $a -Windows $true) $false; Assert-Equal $a.Theirs $false 'looked at again when that one is gone'; Assert-Equal (Test-TdComeBack -Covers $a) $true
        $a = & $app; Assert-Equal (Test-TdComeBack -Covers $a, (& $app $true $true)) $false; Assert-Equal $a.Times 0; Assert-Equal (Test-TdComeBack -Covers @()) $false 'nothing covers it'
    }
    It 'gives what a button opens a minute, and never takes the keyboard' {
        $v = New-TdWindow -Config $cfg -State (New-TdState -Config $cfg) -Theme 'Light'; Update-TdWindow; $v.Open = { $true }; Assert-True ($script:Front.Until -lt [DateTime]::UtcNow)
        $v.Rows['onedrive'].Button.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        $left = ($script:Front.Until - [DateTime]::UtcNow).TotalSeconds; Assert-True ($left -gt 50 -and $left -le 60) "Got $left"; Set-TdBusy 30; Assert-True (($script:Front.Until - [DateTime]::UtcNow).TotalSeconds -gt 40) 'never shorter'
        Update-TdFront; $v.Window.Close()          # not on screen: nothing to do
        Set-TdAppName; Assert-True ([bool]('Touchdown.App' -as [type])) 'the Windows calls compile'
        $code = Get-Content "$root\Client\Touchdown.Window.ps1" -Raw; Assert-True ($code -match 'after, 0, 0, 0, 0, 0x13\)') 'not moved, not sized, not activated'; Assert-True ("$((Get-Command Update-TdFront).Definition)" -notmatch 'Activate|Focus\(|Topmost')
        Assert-True ((Get-Content "$root\Client\Start-Touchdown.ps1" -Raw) -notmatch 'Topmost') 'it does not stay on top'
    }
}

Describe 'Someone reaches the desktop' {
    $names = @{ 1 = 'defaultuser0'; 2 = 'pat'; 3 = '' }
    $look = { param($Ids) Test-TdNewDesktop @($Ids | ForEach-Object { [pscustomobject]@{ Id = $_ } }) { param($Id) $names[$Id] } }
    It 'ignores the Windows setup account' { Assert-Equal (& $look 1) $false }
    It 'sees each person once' { Assert-Equal (& $look (1, 2)) $true; Assert-Equal (& $look (1, 2)) $false }
    It 'looks again if the desktop was still starting' { Assert-Equal (& $look 3) $false; $names[3] = 'sam'; Assert-Equal (& $look 3) $true }
    It 'does not take every explorer.exe for a new desktop' {
        $script:SeenDesktops = @{}; $script:MainDesktop = @{}; $script:DesktopNews = @()
        $ps = { param($Ids) @($Ids | ForEach-Object { [pscustomobject]@{ Id = $_; ProcessName = 'explorer'; SessionId = 1 } }) }; $pat = { 'pat' }
        Assert-Equal (Test-TdNewDesktop (& $ps 10) $pat) $true
        Assert-Equal (Test-TdNewDesktop (& $ps (10, 11)) $pat) $false          # opened through explorer.exe
        Assert-Equal (Test-TdNewDesktop (& $ps 12) $pat) $true                 # the desktop itself was restarted
        Assert-Equal $script:DesktopNews.Count 2; $script:DesktopNews = @()
    }
    It 'says once for each sign-in that the desktop appeared' {
        $script:SeenDesktops = @{}; $script:MainDesktop = @{}; $script:DesktopNews = @(); $b = New-Box; $d = Join-Path $TestDrive 'nologs'
        $see = { param($Id, $Session) [void](Test-TdNewDesktop @([pscustomobject]@{ Id = $Id; ProcessName = 'explorer'; SessionId = $Session }) { 'pat' }); Update-TdSetupLog $b $config $d { @{} } }
        $count = { @(Get-ChildItem $b.Queue -Recurse -Filter *.json | Where-Object { (Get-Content $_.FullName -Raw) -match 'The desktop appeared' }).Count }
        try {
            Start-TdSetupRun $b $config; & $see 10 1; Assert-Equal (& $count) 1; & $see 11 1; & $see 12 1; Assert-Equal (& $count) 1 'the desktop restarted'
            $script:SeenDesktops = @{}; $script:MainDesktop = @{}; & $see 12 1; Assert-Equal (& $count) 1 'the sender restarted'
            & $see 20 2; Assert-Equal (& $count) 2 'signed in again'
        } finally { $script:DesktopNews = @(); Remove-Item $b.Root -Recurse -Force }
    }
    It 'knows when the same files are already installed' {
        $a = Join-Path $TestDrive 'pkg'; $b = Join-Path $TestDrive 'here'; [void](New-Item -ItemType Directory "$a\Checks", $b -Force)
        Set-Content "$a\one.ps1" 'x'; Set-Content "$a\Checks\two.ps1" 'y'
        Assert-Equal (Test-TdSameFiles $a $b) $false
        Copy-Item "$a\*" $b -Recurse; Set-Content "$b\log.txt" 'z'; Assert-Equal (Test-TdSameFiles $a $b) $true
        Set-Content "$b\Checks\two.ps1" 'changed'; Assert-Equal (Test-TdSameFiles $a $b) $false
    }
    It 'reads a real desktop' { if (Get-Process explorer -ErrorAction SilentlyContinue) { $script:SeenDesktops = @{}; Assert-Equal (Test-TdNewDesktop) $true } }
}

Describe 'Before anyone signs in' {
    $me = 'S-1-5-21-1-2-3-1001'; $box = New-Box; $win = [guid]::NewGuid().ToString(); $t = '2026-12-26T19:00:00Z'
    function script:Note { param($Type, $Item = '', $Status = '', $Run = $win) [pscustomobject]@{ runId = $Run; sid = $me; startedUtc = $t; type = $Type; timeUtc = $t; itemId = $Item; status = $Status; detail = '' } }
    function script:Types { (Get-ChildItem $box.Queue -Recurse -Filter *.json | Sort-Object Name | ForEach-Object { $e = Get-Content $_.FullName -Raw | ConvertFrom-Json; "$($e.type)$($e.itemId)" }) -join ',' }
    It 'knows who signed in from the start of setup' {
        $k = "HKCU:\Software\TouchdownTest-$PID"
        $add = { param($n, $p, $u) [void](New-Item "$k\$n" -Force); Set-ItemProperty "$k\$n" ProviderID $p; Set-ItemProperty "$k\$n" UPN $u }
        try {
            Assert-Equal (Get-TdEnrolledUser "$k-none") ''
            & $add a 'Other' 'wrong@contoso.com'; & $add b 'MS DM Server' 'fooUser@contoso.com'; Assert-Equal (Get-TdEnrolledUser $k) ''
            & $add c 'MS DM Server' 'pat@contoso.com'; Assert-Equal (Get-TdEnrolledUser $k) 'pat@contoso.com'
        } finally { Remove-Item $k -Recurse -Force -ErrorAction SilentlyContinue }
        Mock Get-TdEnrolledUser { 'pat@contoso.com' }
        $b3 = New-Box; Start-TdSetupRun $b3 $config; Assert-Equal @(Read-TdRun $b3)[0].user 'pat@contoso.com'; Remove-Item $b3.Root -Recurse -Force
        # Pre-provisioned: nobody at first. The person signs in on the setup screen later, and that is said once, without the name in the line.
        Mock Get-TdEnrolledUser { '' }; $script:DesktopNews = @(); $script:Said = $null; $b4 = New-Box; $d = Join-Path $b4.Root 'none'; $look = { @{} }
        $said = { @(Get-ChildItem $b4.Queue -Recurse -Filter *.json | Sort-Object Name | ForEach-Object { Get-Content $_.FullName -Raw | ConvertFrom-Json } | Where-Object detail -like '*signed in*' | ForEach-Object detail) }
        Start-TdSetupRun $b4 $config; Update-TdSetupLog $b4 $config $d $look; Assert-Equal "$(@(Read-TdRun $b4)[0].user)|$((& $said).Count)" '|0'
        Mock Get-TdEnrolledUser { 'pat@contoso.com' }
        Update-TdSetupLog $b4 $config $d $look; Update-TdSetupLog $b4 $config $d $look; Assert-Equal "$(@(Read-TdRun $b4)[0].user)|$((& $said) -join '|')" 'pat@contoso.com|Somebody signed in to Windows setup.'
        Assert-Equal @(Get-ChildItem $b4.Queue -Recurse -Filter *.info | ForEach-Object { (Get-Content $_.FullName -Raw | ConvertFrom-Json).user })[-1] 'pat@contoso.com' 'the next report has the name'
        Remove-Item $b4.Root -Recurse -Force
        Mock Get-TdEnrolledUser { '' }      # the mock would otherwise carry into the tests below
    }
    It 'reports the computer once, with no person' {
        Start-TdSetupRun $box $config; Start-TdSetupRun $box $config
        $r = @(Read-TdRun $box); Assert-Equal $r.Count 1; Assert-Equal $r[0].user ''; Assert-Equal (Types) 'setup'
    }
    It 'reports apps as they finish, but not things only a person can do' { Update-TdSetupRun $box $config; Update-TdSetupRun $box $config; Assert-Equal (Types) 'setup,checkb,checkc' }
    It 'joins the first person to the same run, without repeating what is done' {
        Add-TdEvent $box $config (Note started); Add-TdEvent $box $config (Note check b ok); Add-TdEvent $box $config (Note check a ok); Add-TdEvent $box $config (Note completed)
        $r = @(Read-TdRun $box); Assert-Equal $r.Count 1; Assert-Equal $r[0].sid $me; Assert-Equal $r[0].result 'completed'; Assert-Equal (Types) 'setup,checkb,checkc,started,checka,completed'
    }
    It 'keeps logging the policy after setup is finished, and only then tidies up' {
        $yes = [pscustomobject]@{ accept = [pscustomobject]@{ text = 'I agree' } }; $no = [pscustomobject]@{ items = @() }; $run = { @(Read-TdRun $box)[0] }
        Assert-Equal (Test-TdRunClosed $yes (& $run)) $false; Assert-Equal (Test-TdRunClosed $no (& $run)) $false 'the window is still open'
        foreach ($x in 'policy', 'ticked', 'paused', 'resumed', 'check', 'accepted', 'accepted', 'info') { Add-TdEvent $box $config (Note $x) }
        Assert-True ((Types).EndsWith('completed,policy,ticked,paused,resumed,accepted,info')) (Types); Assert-Equal (Test-TdRunClosed $yes (& $run)) $false
        Add-TdEvent $box $config (Note done); Add-TdEvent $box $config (Note policy); Assert-True ((Types).EndsWith('accepted,info,done')) (Types)
        Assert-Equal (Test-TdRunClosed $yes (& $run)) $true; Assert-Equal (& $run).result 'completed'
        Assert-Equal (Test-TdRunClosed $yes ([pscustomobject]@{ result = 'completed'; closedUtc = $t })) $false 'closing is not agreeing'
        Assert-Equal (Test-TdRunClosed $yes ([pscustomobject]@{ result = 'failed' })) $true; Assert-Equal (Test-TdRunClosed $no ([pscustomobject]@{ result = '' })) $false
        foreach ($x in 'info', 'policy', 'ticked', 'unticked', 'done') { Assert-Equal (ConvertFrom-TdDrop (@{ schema = 1; runId = $win; startedUtc = $t; timeUtc = $t; type = $x } | ConvertTo-Json) $config).type $x }
    }
    It 'gives a second person their own run' { Add-TdEvent $box $config ([pscustomobject]@{ runId = [guid]::NewGuid().ToString(); sid = 'S-1-5-21-1-2-3-1002'; startedUtc = $t; type = 'started'; timeUtc = $t; itemId = ''; status = ''; detail = '' }); Assert-Equal @(Read-TdRun $box).Count 2 }
    It 'a computer left on a shelf is not marked failed, and keeps its run and what it knows for weeks' {
        $b2 = New-Box; $send = { param($Detail, $Item) Add-TdEvent $b2 $config ([pscustomobject]@{ runId = (& $one).runId; sid = (& $one).sid; startedUtc = (& $one).startedUtc; type = 'info'; timeUtc = [DateTime]::UtcNow.ToString('o'); itemId = $Item; status = ''; detail = $Detail }) }; $one = { @(Read-TdRun $b2)[0] }
        try {
            Start-TdSetupRun $b2 $config; & $send 'Reseal was pressed.' 'win:pre:resealed'; $id = (& $one).runId; $seq = (& $one).seq; Set-Used $b2 100; Stop-TdOldRun $b2 $config; Assert-Equal (Get-TdProp (& $one) 'waitingUtc' '') '' 'something moved a moment ago'
            foreach ($n in 1, 2) { Stop-TdOldRun $b2 $config ([DateTime]::UtcNow.AddHours(2)) }; Assert-True ([bool](Get-TdProp (& $one) 'waitingUtc')); Assert-Equal @(Get-Content $b2.Audit | Where-Object { $_ -match '"waiting"' }).Count 1 'said once'
            Stop-TdOldRun $b2 $config ([DateTime]::UtcNow.AddDays(40)); Start-TdSetupRun $b2 $config; Assert-Equal "$((& $one).runId)|$((& $one).result)|$((& $one).seq)|$(@(Read-TdRun $b2).Count)" "$id||$($seq + 1)|1" 'the same run, weeks later. One line more: that it stops reporting'
            $script:beats = 0; Mock Send-TdReport { $script:beats++ }; Send-TdHeartbeat $b2 $config $null; Assert-Equal $script:beats 0 'quiet while it waits'; & $send 'The computer woke up.' ''; Assert-Equal (Get-TdProp (& $one) 'waitingUtc' '') ''; Send-TdHeartbeat $b2 $config $null; Assert-Equal $script:beats 1 'there again'
            Add-TdEvent $b2 $config ([pscustomobject]@{ runId = [guid]::NewGuid().ToString(); sid = 'S-1-5-21-1-2-3-1001'; startedUtc = $t; type = 'started'; timeUtc = $t; itemId = ''; status = ''; detail = '' }); Assert-Equal "$((& $one).runId)|$((& $one).sid)|$(@(Read-TdRun $b2).Count)" "$id|S-1-5-21-1-2-3-1001|1" 'the person goes on with it'
        } finally { Remove-Item $b2.Root -Recurse -Force }
    }
    Remove-Item $box.Root -Recurse -Force -ErrorAction SilentlyContinue
}

function script:Line { param($Text, $Time = [DateTime]::Now) "<![LOG[$Text]LOG]!><time=`"$($Time.ToString('HH:mm:ss.fffffff'))`" date=`"$($Time.ToString('M-d-yyyy'))`" component=`"AppWorkload`" context=`"`" type=`"1`" thread=`"5`" file=`"`">`r`n" }
function script:NewLogs { $d = Join-Path ([IO.Path]::GetTempPath()) "td-$([guid]::NewGuid())"; [void](New-Item -ItemType Directory $d); $d }

Describe 'The detailed log' {
    $a1 = '11111111-2222-3333-4444-555555555555'; $a2 = 'aaaaaaaa-2222-3333-4444-555555555555'
    $named = '{"intuneNames":{"11111111-2222-3333-4444-555555555555":"Google Chrome"}}' | ConvertFrom-Json
    It 'turns Intune''s log into plain sentences, and says each thing once' {
        $d = NewLogs; $f = "$d\AppWorkload.log"; $seen = @{}
        try {
            $text = -join @(
                (Line "[Win32App][EspManager] In EspPhase: DeviceSetup. App $a2 has been registered in ESP. App name: Notepad++"), (Line '[Win32App] In EspPhase: DeviceSetup'),
                (Line "[Win32App][DetectionActionHandler] Detection for policy with id: $a1 resulted in action status: Success and detection state: NotDetected."),
                (Line "[StatusService] Downloading app (id = $a1, name Google Chrome) via DO, bytes 0/104857600 for user 0"), (Line "[StatusService] Downloading app (id = $a1, name Google Chrome) via DO, bytes 1048576/104857600 for user 0"),
                (Line "[StatusService] Downloading app (id = $a1, name Google Chrome) via DO, bytes 60000000/104857600 for user 0"),
                (Line "[Win32App][ExecutionActionHandler] Handler invoked with execution type: Install for policy with id: $a1."), (Line '[Win32App] lpExitCode 0'),
                (Line "[Win32App][ReportingManager] Execution state for app with id: $a1 has been updated. Report delta: {`"EnforcementState`":{`"OldValue`":`"InProgress`",`"NewValue`":`"Success`"}}"),
                (Line "[Win32App][ReportingManager] Execution state for app with id: $a2 has been updated. Report delta: {`"EnforcementState`":{`"OldValue`":`"InProgress`",`"NewValue`":`"Error`"}}"),
                (Line 'write output done. output = my-secret, error = '))
            [IO.File]::WriteAllText($f, $text)
            $n = @(Get-TdImeNews $named $seen $d | ForEach-Object Text)
            Assert-Equal ($n -join '|') ('Intune is installing the apps for the computer.|Google Chrome is not on the computer yet.|Google Chrome is downloading: 0% of 100.0 MB.|Google Chrome is downloading: 50% of 100.0 MB.|Google Chrome is installing.|Google Chrome installer ended with code 0.|Google Chrome finished installing.|Notepad++ FAILED to install (Error).')
            Assert-Equal @(Get-TdImeNews $named $seen $d).Count 0 'nothing new'
            [IO.File]::AppendAllText($f, (Line "[WinGetMessageProcessor] Processing Progress for app = $a2 and user = 0 - Operation Phase = Installing").TrimEnd()); Assert-Equal @(Get-TdImeNews $named $seen $d).Count 0 'half a line waits'
            [IO.File]::AppendAllText($f, "`r`n"); Assert-Equal @(Get-TdImeNews $named $seen $d)[0].Text 'Notepad++ is installing.'
        } finally { Remove-Item $d -Recurse -Force }
    }
    It 'gives each line the time it really happened, whatever time zone Intune writes in' {
        foreach ($zone in 0, -2, 5.5) {
            $script:DesktopNews = @(); $b = New-Box; $d = NewLogs; $was = [DateTime]::UtcNow.AddMinutes(-40)
            try {
                $log = [DateTime]::Now.AddHours($zone); [IO.File]::WriteAllText("$d\AppWorkload.log", (Line '[Win32App] In EspPhase: DeviceSetup' $log.AddMinutes(-20)) + (Line 'nothing to see' $log))
                $look = { $script:FactTime['x'] = [DateTime]::UtcNow.AddMinutes(-40); @{ x = 'restart'; y = 'no time known' } }
                Start-TdSetupRun $b $config; Update-TdSetupLog $b $config $d $look
                $e = @(Get-ChildItem $b.Queue -Recurse -Filter *.json | Sort-Object Name | ForEach-Object { Get-Content $_.FullName -Raw | ConvertFrom-Json } | Where-Object type -eq 'info')
                Assert-Equal (($e | ForEach-Object { "$([Math]::Round(([DateTime]::UtcNow - ([DateTimeOffset]$_.timeUtc).UtcDateTime).TotalMinutes)) $($_.detail -replace ' \(Log: .+\)$')" }) -join '|') '40 restart|20 Intune is installing the apps for the computer.|0 no time known' "zone $zone"
            } finally { Remove-Item $b.Root, $d -Recurse -Force }
        }
        $script:FactTime = @{}; $w = Get-TdWindowsFact ([DateTime]::UtcNow.AddDays(-30)); Assert-Equal @($w.Keys | Where-Object { -not $script:FactTime[$_] }).Count 0 'every Windows event has its own time'
    }
    It 'keeps the order of the file when the time zone changes between two lines' {
        $script:DesktopNews = @(); $now = [DateTime]::UtcNow; $go = { param($Id, $Done) if ($Done) { "[Win32App][ReportingManager] Execution state for app with id: $Id has been updated. Report delta: {`"EnforcementState`":{`"OldValue`":`"InProgress`",`"NewValue`":`"Success`"}}" } else { "[WinGetMessageProcessor] Processing Progress for app = $Id and user = 0 - Operation Phase = Downloading" } }
        # The clock goes 3 hours back between downloading and finished.
        $m = @(ConvertFrom-TdImeText ((Line (& $go $a1) $now.AddMinutes(-10)) + (Line (& $go $a1 $true) $now.AddHours(-3))) $now); Assert-True ($m[0].TimeUtc -le $m[1].TimeUtc); Assert-True (($m[1].TimeUtc - $m[0].TimeUtc).TotalMinutes -lt 16) 'moved by the zone, not just anywhere'
        $m = @(ConvertFrom-TdImeText ((Line 'a' $now.AddMinutes(-10)) + '<![LOG[b]LOG]!><time="1:00:00" date="99-99-2026"' + (Line 'c' $now)) $now); Assert-Equal (($m | ForEach-Object Message) -join '') 'abc'; Assert-Equal $m[1].TimeUtc $m[2].TimeUtc 'a line without a time'
        $b = New-Box; $d = NewLogs
        try {
            [IO.File]::WriteAllText("$d\AppWorkload.log", (Line (& $go $a1) $now.AddHours(-5)) + (Line (& $go $a1 $true) $now.AddHours(-3)) + (Line 'x' $now)); [IO.File]::WriteAllText("$d\IntuneManagementExtension.log", (Line (& $go $a2) $now.AddMinutes(-10)) + (Line (& $go $a2 $true) $now.AddHours(-2)))
            Start-TdSetupRun $b $config; Update-TdSetupLog $b $named $d { @{} }
            $e = @(Get-ChildItem $b.Queue -Recurse -Filter *.json | Sort-Object Name | ForEach-Object { (Get-Content $_.FullName -Raw | ConvertFrom-Json).detail -replace ' \(Log: .+\)$' })
            foreach ($n in 'Google Chrome', 'App aaaaaaaa') { $from = $e.IndexOf("$n is downloading."); Assert-True ($from -ge 0 -and $e.IndexOf("$n finished installing.") -gt $from) "$n : $($e -join '|')" }
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
    }
    It 'is not hours early when Windows moves to a later time zone during setup' {
        $now = [DateTime]::UtcNow; $mins = { param($x) (@($x | ForEach-Object { [Math]::Round(($now - $_.TimeUtc).TotalMinutes) }) -join ',') }
        # Two lines in Pacific time, then two in Central. Without help the first two look 2 hours too early.
        $text = (Line 'a' $now.AddMinutes(-126)) + (Line 'b' $now.AddMinutes(-124)) + (Line 'c' $now.AddMinutes(-3)) + (Line 'd' $now)
        Assert-Equal (& $mins @(ConvertFrom-TdImeText $text $now $now.AddMinutes(-7))) '6,4,3,0'
        Assert-Equal (& $mins @(ConvertFrom-TdImeText $text $now $now.AddMinutes(-130))) '126,124,3,0' 'a real quiet time stays'
        Assert-Equal (& $mins @(ConvertFrom-TdImeText $text $now $now.AddMinutes(60))) '126,124,3,0' 'a start time in the future is not trusted'
        # The same over two looks at a real file: the second look knows when the first one ended.
        $d = NewLogs; $f = "$d\IntuneManagementExtension.log"; $seen = @{}; $go = { param($Id) "[WinGetMessageProcessor] Processing Progress for app = $Id and user = 0 - Operation Phase = Installing" }
        try {
            [IO.File]::WriteAllText($f, (Line (& $go $a1) $now.AddMinutes(-126)) + (Line 'x' $now.AddMinutes(-125))); [IO.File]::SetCreationTimeUtc($f, $now.AddMinutes(-7)); [IO.File]::SetLastWriteTimeUtc($f, $now.AddMinutes(-5))
            Assert-Equal (& $mins @(Get-TdImeNews $named $seen $d)[0]) '6'
            [IO.File]::AppendAllText($f, (Line (& $go $a2) $now.AddMinutes(-124)) + (Line 'y' $now)); [IO.File]::SetLastWriteTimeUtc($f, $now)
            Assert-Equal (& $mins @(Get-TdImeNews $named $seen $d)[0]) '4'
        } finally { Remove-Item $d -Recurse -Force }
    }
    It 'says which file a line came from, how an app is installed, and never shows a secret' {
        $script:DesktopNews = @(); $b = New-Box; $d = NewLogs
        try {
            $list = '[Win32App] Get policies = [{"Id":"' + $a2 + '","Name":"Wazuh \"Agent\"","Version":1,"InstallCommandLine":"msiexec /i \"wazuh.msi\" /qn SERVER=wazuh.example.com REG_PASSWORD=\"my secret\" /l*v \"C:\\Logs\\wazuh one.log\"","UninstallCommandLine":"x"},{"Id":"' + $a1 + '","Name":"Chrome","InstallCommandLine":"setup.exe /quiet --token abc123"}]'
            [IO.File]::WriteAllText("$d\AppWorkload.log", (Line $list) + (Line "[Win32App][ExecutionActionHandler] Handler invoked with execution type: Install for policy with id: $a2.") + (Line '[Win32App] lpExitCode 1603') + (Line "[Win32App][ExecutionActionHandler] Handler invoked with execution type: Install for policy with id: $a1.") + (Line "[WinGetMessageProcessor] Processing Progress for app = $a1 and user = 0 - Operation Phase = Installing"))
            Start-TdSetupRun $b $config; Update-TdSetupLog $b $named $d { @{ 'win:System:7' = 'Windows updates need a restart.'; 'health:1' = 'Health: fine.' } }
            $e = @(Get-ChildItem $b.Queue -Recurse -Filter *.json | Sort-Object Name | ForEach-Object { (Get-Content $_.FullName -Raw | ConvertFrom-Json).detail }); $from = " (Log: $d\AppWorkload.log)"
            foreach ($want in "Wazuh `"Agent`" is installing.$from", "Wazuh `"Agent`" writes its own log here: C:\Logs\wazuh one.log$from", "Wazuh `"Agent`" installer ended with code 1603 (fatal error during the installation, see the installer log).$from", "Google Chrome install command: setup.exe /quiet --token ***$from", 'Windows updates need a restart. (Log: Event Viewer System)', 'Health: fine.') { Assert-True ($e -contains $want) "Missing: $want. Got: $($e -join ' | ')" }
            Assert-Equal @($e | Where-Object { $_ -match 'install command' }).Count 2 'each command once, and never its own name twice'
            Assert-True (($e -join ' ') -match 'install command: msiexec /i wazuh\.msi /qn SERVER=\*\*\* REG_PASSWORD=\*\*\* /l\*v \*\*\*'); $kept = Get-Content (Join-Path (Split-Path $b.Runs) 'said.json') -Raw
            Assert-True ("$e $kept" -notmatch 'my secret|abc123') 'a secret got out'
            Assert-True ((Join-TdSource ('x' * 500) 'C:\a.log').Length -le 300); Assert-True ((Join-TdSource ('x' * 500) 'C:\a.log').EndsWith('(Log: C:\a.log)'))
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
    }
    It 'hides passwords and keys in install commands' {
        foreach ($c in 'a.exe /password:hunter2', 'a.exe -Password hunter2', 'a.exe --api-key=hunter2', 'a.exe CLIENTSECRET="hunter2 x"', 'a.exe https://me:hunter2@example.com/x', "a.exe ACCESS_TOKEN='hunter2'", ('a.exe ' + 'hunter2' * 8), 'a.exe https://x.blob.core.windows.net/f?sv=1&sig=hunter2') { Assert-True ((Hide-TdSecret $c) -notmatch 'hunter2') (Hide-TdSecret $c) }
        Assert-Equal (Hide-TdSecret 'windowsdesktop-runtime-9.0.23-win-x64.exe /norestart /quiet') 'windowsdesktop-runtime-9.0.23-win-x64.exe /norestart /quiet'
    }
    $leaky = 'a.exe PASS=hunter2', 'a.exe /pass:hunter2', 'a.exe -p hunter2', 'a.exe -Pw hunter2', 'a.exe "--password" "hunter2"', 'a.exe PIN=hunter2', 'a.exe SERIAL=hunter2', 'a.exe LICENSE=hunter2', 'a.exe ACTIVATION_CODE=hunter2', 'a.exe OTP=hunter2', 'a.exe PSK=hunter2',
        'net use z: \\srv\x hunter2 /user:bob', 'net.exe use \\srv\x /user:bob hunter2', 'WindowsSensor.exe /install /quiet CID=hunter2-AB', 'a.exe PASS=ab"hunter2 x"', 'a.exe /password "hunter2', 'a.exe --license-key hunter2', 'a.exe https://hunter2@example.com/x'
    It 'hides more kinds of secrets in any line, and leaves normal words alone' {
        foreach ($c in $leaky) { Assert-True ((Hide-TdSecret $c) -notmatch 'hunter2') "$c gave $(Hide-TdSecret $c)" }
        Assert-True ((Hide-TdSecret 'Password: hunter2') -notmatch 'hunter2'); Assert-Equal (Hide-TdSecret 'key is aB3dE5gH7jK9mN1pQ3rS5tU7vW9xY1zA here') 'key is *** here'
        foreach ($ok in 'Windows Hello: the PIN is ready on this computer.', 'Windows Hello: Windows will ask for a PIN.', 'Security chip (TPM): version 2.0, on.', 'Health: processor 5%, memory 40% used, 100 GB disk free, network 1.0 Mbps down and 0.1 Mbps up, busiest program KeyManager (12%).', 'Program started by Intune: KeyManager.exe.',
            'Program installed: 1Password 8.10.54.', 'A setting was not accepted by Windows: ./Device/Vendor/MSFT/Policy/Config/ADMX_MicrosoftDefenderAntivirus/Scan_DisablePackedExeScanning2 (0x86000011).', 'A setting was not accepted by Windows: ./Vendor/MSFT/PassportForWork/11111111-2222-3333-4444-555555555555/Policies/PINComplexity/MinimumPINLength.',
            'The net use of memory is fine.', 'Google Chrome installer ended with code 1603 (fatal error during the installation, see the installer log).', "Wazuh writes its own log here: C:\Windows\Temp\a-long-name-of-an-installer-with-many-words-2026.log", 'Intune could not sign in as the person yet. It keeps trying.', 'msiexec /p patch.msp /passive /norestart') { Assert-Equal (Hide-TdSecret $ok) $ok }
    }
    It 'sends only names from an install command, never a value' {
        foreach ($c in $leaky + 'a.exe /Shunter2', 'a.exe -phunter2', 'a.exe -pSecrethunter', 'a.exe /v"/qn PASS=hunter2"', "powershell.exe -Command `"& { x 'hunter2' }`"", 'a.exe hunter2', 'a.exe -Password /hunter2', 'a.exe -k aHVudGVyMg==', 'cmd /c "set X=hunter2&& a.exe"', 'PASS=hunter2 a.exe', 'X=C:\hunter2 a.exe') { Assert-True ((ConvertTo-TdSafeCommand $c) -notmatch 'hunter|aHVud') "$c gave $(ConvertTo-TdSafeCommand $c)" }
        foreach ($x in @('"C:\Program Files\My App\setup.exe" /S /D=C:\x', 'setup.exe /S /D=***'), @('C:\Program Files\My App\setup.exe /quiet', 'setup.exe /quiet'), @('msiexec /i "My App.msi" /qn TRANSFORMS=a.mst', 'msiexec /i "My App.msi" /qn TRANSFORMS=***'), @('msiexec.exe /p fix.msp /passive /norestart', 'msiexec.exe /p fix.msp /passive /norestart'),
            @('%WINDIR%\Sysnative\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Install.ps1 -Mode Fast', 'powershell.exe -NoProfile -ExecutionPolicy *** -File Install.ps1 -Mode ***'), @('WindowsSensor.exe /install /quiet /norestart CID=AB-12', 'WindowsSensor.exe /install /quiet /norestart CID=***'),
            @('net use z: \\srv\x pw /user:bob', 'net *** /user:***'), @('runtime-9.0.23-win-x64.exe /quiet', 'runtime-9.0.23-win-x64.exe /quiet'), @('', '')) { Assert-Equal (ConvertTo-TdSafeCommand $x[0]) $x[1] }
        Assert-Equal (Get-TdOwnLog 'msiexec /i a.msi /l*v "C:\Logs\a one.log"') 'C:\Logs\a one.log'; Assert-Equal (Get-TdOwnLog 'a.exe /log=%TEMP%\a.log') '%TEMP%\a.log'
        foreach ($c in 'a.exe /license "AB-12"', 'a.exe /login "corp\pat"', 'a.exe /log "hunter2"', 'a.exe /quiet') { Assert-True (-not (Get-TdOwnLog $c)) $c }
    }
    It 'cuts a setting address before a Wi-Fi, VPN or account name' {
        foreach ($x in @('./Vendor/MSFT/WiFi/Profile/Home%20Net/WlanXml', './Vendor/MSFT/WiFi/Profile/...'), @('./Vendor/MSFT/VPNv2/Secret%20Site/ProfileXML', './Vendor/MSFT/VPNv2/...'), @('./Device/Vendor/MSFT/Accounts/Users/bob/Password', './Device/Vendor/MSFT/Accounts/Users/...'), @('./User/Vendor/MSFT/VPN/Site', './User/Vendor/MSFT/VPN/...'),
            @('./Device/Vendor/MSFT/Policy/Config/WiFi/AllowWiFi', './Device/Vendor/MSFT/Policy/Config/WiFi/...'), @('./Device/Vendor/MSFT/Policy/Config/Browser/AllowPopups', './Device/Vendor/MSFT/Policy/Config/Browser/AllowPopups')) { Assert-Equal (Get-TdSafeSetting $x[0]) $x[1] }
        # A German Windows: another sentence, the same parts in the same places.
        $script:FactTime = @{}; Mock Get-WinEvent { [pscustomobject]@{ Id = 404; LogName = 'x'; RecordId = 1; TimeCreated = [DateTime]::Now; Properties = @('id', 'name', 'who', [uint32]2, './Device/Vendor/MSFT/Policy/Config/Browser/AllowX', -2046820334 | ForEach-Object { [pscustomobject]@{ Value = $_ } }); Message = 'Fehlerstatus des Befehls. CSP-URI: "x"' } } -ParameterFilter { $FilterHashtable.Id -contains 404 }
        Assert-Equal (@((Get-TdWindowsFact ([DateTime]::UtcNow.AddHours(-1))).Values | Where-Object { $_ -match '^A setting' }) -join '|') "A setting was not accepted by Windows: $(Get-TdSafeSetting './Device/Vendor/MSFT/Policy/Config/Browser/AllowX') (error 0x86000012)."
        $script:FactTime = @{}; Mock Get-WinEvent { [pscustomobject]@{ Id = 404; LogName = 'x'; RecordId = 1; TimeCreated = [DateTime]::Now; Properties = @(); Message = 'CSP URI: (./Vendor/MSFT/WiFi/Profile/Home (5G)/WlanXml), Result: (Not found).' } } -ParameterFilter { $FilterHashtable.Id -contains 404 }
        Mock Get-WinEvent { }; Assert-Equal (@((Get-TdWindowsFact ([DateTime]::UtcNow)).Values) -join '|') 'A setting was not accepted by Windows: ./Vendor/MSFT/WiFi/Profile/... (Not found).'
    }
    It 'takes a changed clock for what it is, and a restart for a restart' {
        $t = [DateTime]::UtcNow.AddHours(-2); $s = @{}; $look = { param($Boot, [bool]$New = $true) if ($New) { $script:BootKnown = $false }; Test-TdRestart $s $Boot }
        Assert-Equal (& $look $t) $false 'nothing to compare with yet'; Assert-Equal (& $look $t.AddMinutes(2)) $false 'the clock was set a little'; Assert-Equal (& $look $t.AddHours(1)) $true 'started again'
        Assert-Equal (& $look $t.AddHours(5) $false) $false 'this program still runs, so it was the clock'; Assert-Equal (& $look $t.AddHours(5)) $false 'and that is remembered'; Assert-Equal (& $look $t) $false 'the clock went back'
        $script:BootKnown = $false; $seen = @{}; Assert-True (-not (Get-TdSetupFact $named 'S-1' ([DateTime]::UtcNow) $seen).Contains('boot')); $seen['bootUtc'] = [DateTime]::UtcNow.AddDays(-900).ToString('o'); $script:BootKnown = $false
        Assert-True ((Get-TdSetupFact $named 'S-1' ([DateTime]::UtcNow) $seen)['boot'] -match '^The computer restarted at \d\d:\d\d \(computer time\)\.( It was off for about \d+ (minutes|hours|days)\.)?$')
    }
    It 'says how long the computer was off, only when it is sure' {
        $t = [DateTime]::Now; $ev = { param($Id, $Minutes) [pscustomobject]@{ Id = $Id; TimeCreated = $t.AddMinutes(-$Minutes) } }
        foreach ($c in @(@(8, ' It was off for about 8 minutes.'), @(1, ''), @(300, ' It was off for about 5 hours.'), @(8640, ' It was off for about 6 days.'))) { $script:evs = @((& $ev 12 0), (& $ev 13 $c[0])); Mock Get-WinEvent { $script:evs }; Assert-Equal (Get-TdOffWords) $c[1] }
        $script:evs = @((& $ev 12 0), (& $ev 12 500)); Assert-Equal (Get-TdOffWords) '' 'the power went out'; Mock Get-WinEvent { throw 'no log' }; Assert-Equal (Get-TdOffWords) ''
    }
    It 'does not call an update failed while it waits for another install' {
        $script:n = 0; $ev = { param($Id, $Code, $Name) $script:n++; [pscustomobject]@{ Id = $Id; LogName = 'System'; RecordId = $script:n; TimeCreated = [DateTime]::Now.AddSeconds($script:n); Message = ''; Properties = @($(if ($Id -eq 20) { [pscustomobject]@{ Value = $Code } }), [pscustomobject]@{ Value = $Name } | Where-Object { $_ }) } }
        $script:evs = @((& $ev 20 -2145124330 'Example Driver 1'), (& $ev 20 -2145124330 'Example Driver 1'), (& $ev 20 ([uint32]2149842966) 'Example Driver 2'), (& $ev 19 '' 'Example Driver 1'), (& $ev 20 -2145116147 'Example Driver 2'))
        $script:FactTime = @{}; Mock Get-WinEvent { if ($FilterHashtable.ProviderName -like '*WindowsUpdateClient') { $script:evs } }
        Assert-Equal (@((Get-TdWindowsFact ([DateTime]::UtcNow) @('System')).Values) -join '|') 'Windows update waits for another install to finish: Example Driver 1.|Windows update waits for another install to finish: Example Driver 2.|Windows update installed: Example Driver 1.|Windows update FAILED: Example Driver 2 (0x8024200D).'
    }
    It 'stops the health lines once setup is finished, but still says it is here' {
        $script:DesktopNews = @(); $b = New-Box; $d = NewLogs; $n = @{ I = 0 }; $look = { $n.I++; @{ "health:$($n.I)" = "Health: $($n.I)."; "x$($n.I)" = "news $($n.I)" } }.GetNewClosure(); $script:beats = 0; Mock Send-TdReport { $script:beats++ }
        $c2 = $json.Replace('"items":[', '"accept":{"text":"T"},"items":[') | ConvertFrom-Json; $id = [guid]::NewGuid().ToString()
        $e = { param($x) Add-TdEvent $b $c2 ([pscustomobject]@{ runId = $id; sid = $me; startedUtc = '2026-12-26T19:00:00Z'; timeUtc = '2026-12-26T19:00:00Z'; type = $x; itemId = ''; status = ''; detail = '' }) }
        try {
            & $e started; Update-TdSetupLog $b $c2 $d $look; & $e completed; Update-TdSetupLog $b $c2 $d $look; Update-TdSetupLog $b $c2 $d $look
            $t = @(Get-ChildItem $b.Queue -Recurse -Filter *.json | ForEach-Object { (Get-Content $_.FullName -Raw | ConvertFrom-Json).detail }); Assert-Equal @($t | Where-Object { $_ -like 'Health:*' }).Count 1; Assert-Equal @($t | Where-Object { $_ -like 'news*' }).Count 3
            Send-TdHeartbeat $b $c2; Assert-Equal $script:beats 1 'the policy is still open'; & $e accepted; & $e done; Send-TdHeartbeat $b $c2; Assert-Equal $script:beats 1 'closed'
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
    }
    It 'understands scripts, health checks, retries, versions and downloads' {
        $seen = @{ current = $a1 }; $s = { param($m) (ConvertFrom-TdImeMessage $m $named $seen).Text }
        Assert-Equal (& $s "Script file C:\Program Files (x86)\Microsoft Intune Management Extension\Policies\Scripts\00000000-0000-0000-0000-000000000000_$a1.ps1 is generated") "Script 'Google Chrome' started."
        Assert-Equal (& $s "[HS] the pre-remdiation detection script compliance result for $a1 is False") "Health script 'Google Chrome': found a problem."
        Assert-Equal (& $s "[HS] the post detection script result for $a1 is True") "Health script 'Google Chrome': fixed the problem."
        Assert-Equal (& $s '[Win32App] ===Step=== Execute retry 0') $null; Assert-Equal (& $s '[Win32App] ===Step=== Execute retry 1') 'Google Chrome is being tried again (try 2).'
        Assert-Equal (& $s "[Win32App][ReportingManager] Detection state for app with id: $a1 has been updated. Report delta: {`"DetectedIdentityVersion`":{`"OldValue`":null,`"NewValue`":`"144.0.1`"}}") 'Google Chrome version 144.0.1 is on the computer.'
        Assert-Equal (& $s "[DO TEL] = {`"FileId`":`"intunewin-bin_${a1}_1`",`"FileSize`":104857600,`"BytesFromPeers`":26214400}") 'Google Chrome download: 100.0 MB, 25% from nearby computers.'
        Assert-Equal (& $s '[HS] std output = my-secret') $null 'script output is never sent'
    }
    It 'describes this computer without private details, and reads its event logs' {
        $x = Get-TdComputerFact; $took = (Measure-Command { $y = Get-TdComputerFact -Again }).TotalSeconds; Assert-True ($took -lt 3) "asking again took $took s, which holds up the live log"; Assert-True (-not $y.Contains('hardware'))
        foreach ($k in 'windows', 'hardware', 'network', 'disk', 'secureboot', 'timezone', 'admins') { Assert-True ([bool]$x[$k]) "$k is missing" }
        $h1 = Get-TdHealthFact ([DateTime]::UtcNow.AddMinutes(-1)); $h2 = Get-TdHealthFact; Assert-True ("$($h1.Values)" -match '^Health: processor \d+%, memory \d+% used, \d+ GB disk free\.$') "$($h1.Values)"; Assert-True ("$($h2.Values)" -match ', network [\d.,]+ Mbps down and [\d.,]+ Mbps up') "$($h2.Values)"
        $all = @($x.Values) + @($h2.Values) -join ' '; Assert-True ($all -notmatch '\b\d{1,3}(\.\d{1,3}){3}\b(?<!build.*)' -or $all -notmatch 'gateway') $all; Assert-True ($all -notmatch [regex]::Escape($env:USERNAME)) 'no account names'
        $w = Get-TdWindowsFact ([DateTime]::UtcNow.AddDays(-30)); Assert-True ($w.Count -gt 0) '30 days without one update or restart is not likely'; Assert-Equal @($w.Values | Where-Object { -not $_ -or $_ -match ': \.$' }).Count 0
    }
    It 'gives the exit code of a script, and the speed of a download every 10%' {
        $seen = @{}; $t = [DateTime]::UtcNow; $s = { param($m, $at = 0) (ConvertFrom-TdImeMessage $m $named $seen $t.AddSeconds($at)).Text }
        [void](& $s "Script file C:\x\Policies\Scripts\00000000-0000-0000-0000-000000000000_$a1.ps1 is generated"); Assert-Equal (& $s 'Powershell execution is done, exitCode = 1') "Script 'Google Chrome' ended with code 1."
        $d = { param($mb, $at) & $s "[StatusService] Downloading app (id = $a1, name Google Chrome) via DO, bytes $($mb * 1MB)/104857600 for user 0" $at }; $script:Pace = @{}
        Assert-Equal (& $d 0 0) 'Google Chrome is downloading: 0% of 100.0 MB.'; Assert-Equal (& $d 5 2) $null; Assert-Equal (& $d 40 10) 'Google Chrome is downloading: 40% of 100.0 MB at 4.0 MB/s.'; Assert-Equal (& $d 100 20) 'Google Chrome has downloaded (100.0 MB).'
    }
    It 'gives an exit code only to the script of the same log file' {
        $d = NewLogs; $seen = @{}; $done = { param($c) Line "Powershell execution is done, exitCode = $c" }
        try {
            [IO.File]::WriteAllText("$d\IntuneManagementExtension.log", (Line "Script file C:\x\Policies\Scripts\00000000-0000-0000-0000-000000000000_$a1.ps1 is generated" ([DateTime]::Now.AddSeconds(-5))) + (& $done 0)); [IO.File]::WriteAllText("$d\HealthScripts.log", (& $done 1) + (& $done 0) + (& $done 1))
            Assert-Equal (@(Get-TdImeNews $named $seen $d | ForEach-Object Text) -join '|') "Script 'Google Chrome' started.|Script 'Google Chrome' ended with code 0."
            [IO.File]::AppendAllText("$d\IntuneManagementExtension.log", (& $done 7)); Assert-Equal @(Get-TdImeNews $named $seen $d).Count 0 'not known which script, so nothing is named'
        } finally { Remove-Item $d -Recurse -Force }
    }
    It 'follows the programs Intune starts, by name only, and lists new programs' {
        $t = [DateTime]::Now.AddSeconds(-30); $p = { param($i, $up, $n, $add = 0) [pscustomobject]@{ ProcessId = $i; ParentProcessId = $up; Name = $n; CreationDate = $t.AddSeconds($add) } }; $script:Running = @{}; $script:FactTime = @{}
        $ime = & $p 10 1 'Microsoft.Management.Services.IntuneWindowsAgent.exe'; $all = @($ime, (& $p 11 10 'powershell.exe' 1), (& $p 12 11 'ChromeSetup.exe' 2), (& $p 13 10 'old.exe' -900), (& $p 14 1 'notepad.exe' 1))
        Assert-Equal ((Get-TdInstallerFact $all).Values -join '|') 'Program started by Intune: ChromeSetup.exe.'
        Assert-True (((Get-TdInstallerFact @($ime)).Values -join '|') -match '^Program ended: ChromeSetup\.exe, after about (2[6-9]|3\d) seconds\.$'); Assert-Equal (Get-TdInstallerFact @($ime)).Count 0
        [void](Get-TdInstallerFact); Assert-True ((Get-TdProgramFact).Count -gt 0) 'this PC has programs'
    }
    It 'writes a log that CMTrace can read' {
        $b = New-Box; $re = '^<!\[LOG\[(.*?)\]LOG\]!><time="(\d\d:\d\d:\d\d\.\d{3})([+-]\d{3})" date="(\d\d-\d\d-\d{4})" component="([^"]+)" context="" type="([123])" thread="\d+" file="">$'
        try {
            $b | Add-Member Trace "$($b.Root)\Touchdown.log" -Force; $at = [DateTime]::UtcNow.AddMinutes(-5)
            Write-TdAudit $b 'info' @{ detail = 'Google Chrome FAILED to install (Error).' } $at; Write-TdAudit $b 'info' @{ detail = 'Health: processor 5%.' }; Write-TdAudit $b 'started'; Write-TdAudit $b 'sent' @{ events = 3 }; Write-TdAudit $b 'info' @{ detail = 'odd ]LOG]!> text' }
            foreach ($t in 'A setting was not accepted by Windows: ./Device/x (HRESULT 0x80070032).', '12 settings were not accepted by Windows, in Policy (HRESULT 0x80070032). First: One.') { Write-TdAudit $b 'info' @{ detail = $t } }
            $l = @(Get-Content $b.Trace | ForEach-Object { if ($_ -notmatch $re) { throw "not CMTrace: $_" }; [pscustomobject]@{ Text = $Matches[1]; Time = "$($Matches[4]) $($Matches[2])"; Bias = [int]$Matches[3]; Part = $Matches[5]; Type = $Matches[6] } })
            Assert-Equal (($l | ForEach-Object { "$($_.Part) $($_.Type)" }) -join '|') 'App 3|Health 1|Person 1|Touchdown 1|App 1|Intune 2|Intune 2'; Assert-Equal $l[3].Text 'Sent 3 lines to the relay.'
            $utc = [DateTime]::ParseExact($l[0].Time, 'MM-dd-yyyy HH:mm:ss.fff', [Globalization.CultureInfo]::InvariantCulture).AddMinutes($l[0].Bias); Assert-True ([Math]::Abs(($utc - $at).TotalSeconds) -lt 1) 'local time plus the bias is the real time'
        } finally { Remove-Item $b.Root -Recurse -Force }
    }
    It 'keeps apps that come later out of device setup' {
        $app = '{"check":{"type":"app","name":"x"}}' | ConvertFrom-Json; Assert-Equal (Test-TdSetupItem $app) $true
        $app | Add-Member when desktop; Assert-Equal (Test-TdSetupItem $app) $false; Assert-Equal (Test-TdSetupItem $config.items[0]) $false 'a program only a person can open'
    }
    It 'says once when setup goes quiet, and again only after something moved' {
        $script:DesktopNews = @(); $b = New-Box; $d = NewLogs; $state = @{ x = 'one' }; $look = { $state }.GetNewClosure(); $f = "$($b.Root)\Private\said.json"
        $old = { $j = Get-Content $f -Raw | ConvertFrom-Json; $j.heard = [DateTime]::UtcNow.AddMinutes(-16).ToString('o'); $j | ConvertTo-Json | Set-Content $f }
        $count = { @(Get-ChildItem $b.Queue -Recurse -Filter *.json | Where-Object { (Get-Content $_.FullName -Raw) -match 'Nothing has moved' }).Count }
        try {
            Start-TdSetupRun $b $config; Update-TdSetupLog $b $config $d $look; Assert-Equal (& $count) 0
            & $old; Update-TdSetupLog $b $config $d $look; & $old; Update-TdSetupLog $b $config $d $look; Assert-Equal (& $count) 1
            $state.x = 'two'; Update-TdSetupLog $b $config $d $look; & $old; Update-TdSetupLog $b $config $d $look; Assert-Equal (& $count) 2
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
    }
    It 'waits for the person instead of calling setup stuck once device setup is done' {
        $script:DesktopNews = @(); $b = New-Box; $d = NewLogs; $look = { @{ x = 'one' } }; $f = "$($b.Root)\Private\said.json"
        $old = { $j = Get-Content $f -Raw | ConvertFrom-Json; $j.heard = [DateTime]::UtcNow.AddMinutes(-16).ToString('o'); $j | Add-Member all 'yes' -Force; $j | ConvertTo-Json | Set-Content $f }
        $all = { @(Get-ChildItem $b.Queue -Recurse -Filter *.json | ForEach-Object { (Get-Content $_.FullName -Raw | ConvertFrom-Json).detail } | Where-Object { $_ -match 'Nothing has moved|Nobody has signed in' }) -join '|' }
        Mock Get-TdEnrolledUser { '' }
        try {
            Start-TdSetupRun $b $config; Update-TdSetupLog $b $config $d $look; & $old; $was = (Read-TdRun $b).activeUtc; Update-TdSetupLog $b $config $d $look; & $old; Update-TdSetupLog $b $config $d $look
            Assert-Equal (& $all) 'All apps on the checklist are installed. Nobody has signed in yet.'; Assert-Equal (Read-TdRun $b).activeUtc $was 'waiting is no activity'
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
    }
    It 'leaves out Intune''s dry run, and what makes no sense while nobody has signed in' {
        $say = { param($Seen, $Message) @(ConvertFrom-TdImeMessage $Message $named $Seen | ForEach-Object Text) -join '|' }
        $dry = "[Win32App][SimulatedExecutionActionHandler] Handler invoked with execution type: Install for policy with id: $a1."; $seen = @{}
        Assert-Equal (& $say $seen $dry) ''; Assert-Equal ([string]$seen['current']) '' 'a later exit code is not about this app'; Assert-Equal (& $say $seen ($dry -replace 'Simulated')) 'Google Chrome is installing.'
        foreach ($m in 'Failed to get AAD token, will retry', '[Win32App] Completed user session 0') { Assert-Equal (& $say @{ nobody = 'yes' } $m) '' $m; Assert-True ((& $say @{ nobody = '' } $m) -match 'person') $m }
        $phase = { param($p) "[Win32App][EspHelper] Returning device and account setup state: EspPhase: $p" }
        Assert-Equal (& $say @{ all = 'yes' } (& $phase DeviceSetup)) ''; Assert-Equal (& $say @{} (& $phase DeviceSetup)) 'Intune is installing the apps for the computer.'
        Assert-Equal (& $say @{ all = 'yes' } (& $phase NotInEsp)) 'Intune says the setup screens are finished.'; Assert-Equal (& $say @{ all = 'yes'; nobody = 'yes' } (& $phase AccountSetup)) 'Intune is installing the apps for the person.'
    }
    It 'says who asked for a restart or a shutdown in plain words' {
        foreach ($x in @('CloudExperienceHostBroker.exe', 'power off', 'A shutdown was asked for by Windows setup.'), @('CloudExperienceHostBroker.exe', 'restart', 'A restart was asked for by Windows setup.'), @('winlogon.exe', 'Neustart', 'A restart or shutdown was asked for by Windows.'), @('shutdown.exe', $null, 'A restart or shutdown was asked for by shutdown.exe.')) { Assert-Equal (Get-TdStopWords $x[0] $x[1]) $x[2] }
    }
    It 'sends a health line only every 5 minutes while a finished computer waits for its person' {
        $script:DesktopNews = @(); $b = New-Box; $d = NewLogs; $f = "$($b.Root)\Private\said.json"; $n = @{ I = 0 }; $look = { $n.I++; @{ x = 'one'; "health:$($n.I)" = "Health: $($n.I)." } }.GetNewClosure()
        $back = { param($Heard, $Health, $All = 'yes') $j = Get-Content $f -Raw | ConvertFrom-Json; $at = { param($m) [DateTime]::UtcNow.AddMinutes(-$m).ToString('o') }; foreach ($p in @{ heard = (& $at $Heard); healthat = (& $at $Health); all = $All }.GetEnumerator()) { $j | Add-Member $p.Key $p.Value -Force }; $j | ConvertTo-Json | Set-Content $f; Update-TdSetupLog $b $config $d $look; & $count }
        $count = { @(Get-ChildItem $b.Queue -Recurse -Filter *.json | ForEach-Object { (Get-Content $_.FullName -Raw | ConvertFrom-Json).detail } | Where-Object { $_ -like 'Health:*' }).Count }
        $who = @{ Name = '' }; Mock Get-TdEnrolledUser { $who.Name }
        try {
            Start-TdSetupRun $b $config; Update-TdSetupLog $b $config $d $look; Assert-Equal (& $count) 1
            Assert-Equal (& $back 1 1) 2 'something just happened'; Assert-Equal (& $back 4 1) 2 'quiet, and there was one a minute ago'; Assert-Equal (& $back 9 6) 3 'after 5 minutes'; Assert-Equal (& $back 9 1 '') 4 'apps are still missing'
            $who.Name = 'jdoe@contoso.example'; Assert-Equal (& $back 9 1) 4; Assert-Equal (& $back 9 1) 5 'somebody signed in'
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
    }
    It 'carries on when Intune starts a new log file, and while it is writing' {
        $d = NewLogs; $f = "$d\AppWorkload.log"; $seen = @{}
        try {
            [IO.File]::WriteAllText($f, (Line ('x' * 900))); [void]@(Get-TdImeNews $named $seen $d)
            [IO.File]::AppendAllText($f, (Line "[Win32App][ExecutionActionHandler] Handler invoked with execution type: Install for policy with id: $a1."))
            Move-Item $f "$d\AppWorkload-20261226-150000.log"
            $w = New-Object IO.FileStream $f, 'Create', 'Write', 'ReadWrite'; $b = [Text.Encoding]::UTF8.GetBytes((Line '[Win32App] lpExitCode 1603')); $w.Write($b, 0, $b.Length); $w.Flush()
            try { Assert-Equal (@(Get-TdImeNews $named $seen $d | ForEach-Object Text) -join '|') 'Google Chrome is installing.|Google Chrome installer ended with code 1603 (fatal error during the installation, see the installer log).' } finally { $w.Dispose() }
        } finally { Remove-Item $d -Recurse -Force }
    }
    It 'reads the setup screen, app states, scripts and Do Not Disturb from the registry' {
        $k = "HKCU:\Software\TouchdownTest-$PID"
        try {
            foreach ($x in "$k\Esp\1", "$k\Ime\Win32Apps\0\${a2}_1\EnforcementStateMessage", "$k\Ime\Policies\0\$a1", "$k\Screen", "$k\Hive\Software\AutopilotDND") { [void](New-Item $x -Force) }
            Set-ItemProperty "$k\Esp\1" "./Device/x/Win32App_${a1}_1" 2; Set-ItemProperty "$k\Ime\Win32Apps\0\${a2}_1\EnforcementStateMessage" EnforcementStateMessage '{"EnforcementState":5000,"ErrorCode":1603}'
            Set-ItemProperty "$k\Ime\Policies\0\$a1" Result Success; Set-ItemProperty "$k\Hive\Software\AutopilotDND" Status ProfileOff
            Set-ItemProperty "$k\Screen" DeviceSetupCategory.Status '{"AppsSubcategory":{"subcategoryState":"inProgress","subcategoryStatusText":"Apps (1 of 4 installed)"},"categorySucceeded":true}'
            $go = { param($s) Get-TdSetupFact $named 'S-1' ([DateTime]::UtcNow) $s "$k\Esp" "$k\Ime" "$k\Screen" "$k\Hive" -NoEvents }; $x = & $go @{}
            Assert-Equal ($x.Values -join '|') "Setup screen, device setup: Apps (1 of 4 installed).|Setup screen, device setup: finished.|Google Chrome is downloading or installing.|App aaaaaaaa FAILED to install (state 5000, error 1603).|Script 'Google Chrome' finished: Success.|Do not disturb is off."
            Assert-True (-not (& $go @{ "log:$a1" = 'yes' }).Contains("app:$a1")) 'the log file already covers this app'
            # Its result is known now. A later exit code in the same file is from something else, like a health script.
            $seen = @{ 'lastscript:ime.log' = $a1; 'lastscript:other.log' = $a2 }; [void](& $go $seen); Assert-Equal $seen['lastscript:ime.log'] ''; Assert-Equal $seen['lastscript:other.log'] $a2
            Assert-Equal @(ConvertFrom-TdImeMessage 'Powershell execution is done, exitCode = 1' $named $seen ([DateTime]::UtcNow) 'ime.log').Count 0 'a finished script is not blamed'
        } finally { Remove-Item $k -Recurse -Force -ErrorAction SilentlyContinue }
        [void](Get-TdSetupFact $named 'S-1' ([DateTime]::UtcNow.AddHours(-1)))      # the real places on this PC: must not throw
    }
    It 'says when all apps are in, does not repeat after a restart, and uses safe times' {
        $script:DesktopNews = @('Signed in to Windows.', 'Signed in to Windows.'); $b = New-Box; $d = NewLogs; $state = @{ x = 'one' }; $look = { $state }.GetNewClosure()
        $said = { @(Get-ChildItem $b.Queue -Recurse -Filter *.json | Sort-Object Name | ForEach-Object { Get-Content $_.FullName -Raw | ConvertFrom-Json } | Where-Object type -eq 'info') }
        try {
            [IO.File]::WriteAllText("$d\AppWorkload.log", (Line '[Win32App] In EspPhase: DeviceSetup' ([DateTime]::Now.AddHours(-5))))
            Start-TdSetupRun $b $config; Update-TdSetupLog $b $config $d $look; Update-TdSetupLog $b $config $d $look
            $e = & $said; Assert-Equal (($e | ForEach-Object { $_.detail -replace ' \(Log: .+\)$' }) -join '|') 'Intune is installing the apps for the computer.|Signed in to Windows.|one'
            Assert-True (([DateTime]::UtcNow - ([DateTimeOffset]$e[0].timeUtc).UtcDateTime).TotalMinutes -lt 2) 'an old clock is not trusted'
            Update-TdSetupRun $b $config; $state.x = 'two'; Update-TdSetupLog $b $config $d $look; Update-TdSetupLog $b $config $d $look
            $e = & $said; Assert-Equal (($e | Select-Object -Skip 3 | ForEach-Object detail) -join '|') "two|All 2 of 2 apps are installed. Device setup is done. (Log: Touchdown's own checklist, not Windows)"
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
    }
}

# A small web server on this computer. $web.Reply says what to answer for each address, $web.Seen keeps what was asked.
function New-Web {
    $probe = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0; $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop()
    $web = [hashtable]::Synchronized(@{ Url = "http://localhost:$port"; Reply = [hashtable]::Synchronized(@{}); Seen = [Collections.ArrayList]::Synchronized((New-Object Collections.ArrayList)); Listener = (New-Object Net.HttpListener) })
    $web.Listener.Prefixes.Add("$($web.Url)/"); $web.Listener.Start()
    $web.Ps = [PowerShell]::Create()
    [void]$web.Ps.AddScript({ param($web)
        while ($web.Listener.IsListening) {
            try {
                $c = $web.Listener.GetContext(); $path = $c.Request.Url.AbsolutePath
                $body = (New-Object IO.StreamReader $c.Request.InputStream, ([Text.Encoding]::UTF8)).ReadToEnd()
                [void]$web.Seen.Add([pscustomobject]@{ At = [DateTime]::UtcNow; Path = $path; Body = $body; Tag = $c.Request.Headers['If-None-Match'] })
                $a = $web.Reply[$path]; if (-not $a) { $a = @{ Code = 404 } }; if ($a.Pick) { $a = & ([scriptblock]::Create($a.Pick)) $body }
                if ($a.ETag -and $c.Request.Headers['If-None-Match'] -eq $a.ETag) { $a = @{ Code = 304; ETag = $a.ETag } }
                $c.Response.StatusCode = $a.Code; if ($a.ETag) { $c.Response.Headers['ETag'] = $a.ETag }; if ($a.Type) { $c.Response.ContentType = $a.Type }; if ($a.Location) { $c.Response.Headers['Location'] = $a.Location }
                if ($a.Body) { $b = if ($a.Body -is [byte[]]) { $a.Body } else { [Text.Encoding]::UTF8.GetBytes($a.Body) }; $c.Response.OutputStream.Write($b, 0, $b.Length) }
                $c.Response.Close()
            } catch { }
        }
    }).AddArgument($web)
    [void]$web.Ps.BeginInvoke(); $web
}
function Stop-Web { param($Web) $Web.Listener.Stop(); $Web.Listener.Close(); $Web.Ps.Dispose() }
function New-Home {
    # A folder like the real one: the built-in checklist, the schema and one installed check script.
    param([string]$Relay = 'http://localhost:1')
    $p = New-Box; [void](New-Item -ItemType Directory "$($p.Root)\Checks"); Set-Content "$($p.Root)\Checks\vpn.ps1" '$true'
    Copy-Item "$root\Client\touchdown.schema.json" $p.Root
    $c = Get-Content $testList -Raw | ConvertFrom-Json; $c.relayUrl = $Relay
    [IO.File]::WriteAllText("$($p.Root)\touchdown.json", ($c | ConvertTo-Json -Depth 20)); $p
}
$owners = @($script:SafeOwners) + [Security.Principal.WindowsIdentity]::GetCurrent().User.Value

Describe 'Log lines that go out soon' {
    $go = { param($Id, $Done) "[WinGetMessageProcessor] Processing Progress for app = $Id and user = 0 - Operation Phase = $(if ($Done) { 'Installing' } else { 'Downloading' })" }
    $id = { param($n) '{0:x8}-2222-3333-4444-555555555555' -f (0x10000000 + $n) }
    $info = { param($b) @(Get-ChildItem $b.Queue -Recurse -Filter *.json | Sort-Object Name | ForEach-Object { Get-Content $_.FullName -Raw | ConvertFrom-Json } | Where-Object type -eq 'info' | ForEach-Object { $_.detail -replace ' \(Log: .+\)$' }) }
    It 'sees a longer log and a new note without reading them' {
        $script:DesktopNews = @(); $b = New-Box; $d = NewLogs; $f = "$d\AppWorkload.log"; $seen = @{}
        try {
            [IO.File]::WriteAllText($f, (Line 'x')); Assert-Equal (Test-TdLogNews -Folder $d) $true; [void]@(Get-TdImeNews $config $seen $d); Assert-Equal (Test-TdLogNews -Folder $d) $false
            $w = New-Object IO.FileStream $f, 'Append', 'Write', 'ReadWrite'
            try { $x = [Text.Encoding]::UTF8.GetBytes((Line (& $go (& $id 1)))); $w.Write($x, 0, $x.Length); $w.Flush(); Assert-Equal (Test-TdLogNews -Folder $d) $true 'also while Intune keeps the file open' } finally { $w.Dispose() }
            Assert-Equal @(Get-TdImeNews $config $seen $d).Count 1; Assert-Equal (Test-TdLogNews -Folder $d) $false; $script:DesktopNews = @('Signed in to Windows.'); Assert-Equal (Test-TdLogNews -Folder $d) $true
            Assert-Equal (Test-TdNewNote $b) $false; Write-TdDrop $b.Drop (New-TdState $config) ([pscustomobject]@{ type = 'started' }); Assert-Equal (Test-TdNewNote $b) $true
            $n = (Get-ChildItem $b.Drop).FullName; $script:NoteTries[$n] = 1; Assert-Equal (Test-TdNewNote $b) $false 'one that failed keeps its own pace'; $script:NoteTries.Remove($n)
        } finally { $script:DesktopNews = @(); Remove-Item $b.Root, $d -Recurse -Force }
    }
    It 'reads only Intune''s logs in a quick look, and repeats nothing after a restart' {
        $script:DesktopNews = @(); $b = New-Box; $d = NewLogs; $f = "$d\AppWorkload.log"; $said = "$($b.Root)\Private\said.json"; $n = @{ I = 0; Part = '' }; $look = { $n.I++; $n.Part = $args[4]; @{ x = 'one' } }.GetNewClosure()
        try {
            Start-TdSetupRun $b $config; Update-TdSetupLog $b $config $d $look -Part ime; Assert-Equal "$($n.I) $($n.Part)" '1 all' 'the first look is always a full one'
            [IO.File]::WriteAllText($f, (Line (& $go (& $id 1)))); Update-TdSetupLog $b $config $d $look -Part ime; Assert-Equal $n.I 1
            Update-TdSetupLog $b $config $d $look -Part events; Assert-Equal "$($n.I) $($n.Part)" '2 events'
            # Lines that mean nothing are not written down at once. After a restart they are read again, and still mean nothing.
            $was = [IO.File]::ReadAllText($said); [IO.File]::AppendAllText($f, (Line 'nothing')); Update-TdSetupLog $b $config $d $look -Part ime; Assert-Equal ([IO.File]::ReadAllText($said)) $was
            $script:Said = $null; [IO.File]::AppendAllText($f, (Line (& $go (& $id 1) $true))); Update-TdSetupLog $b $config $d $look -Part ime; $script:Said = $null; Update-TdSetupLog $b $config $d $look
            Assert-Equal ((& $info $b) -join '|') 'one|App 10000001 is downloading.|App 10000001 is installing.'
            # A look that breaks off is done again in full.
            [IO.File]::AppendAllText($f, (Line (& $go (& $id 2)))); $bad = try { Update-TdSetupLog $b $config $d { throw 'x' }; '' } catch { 'broke' }; Assert-Equal $bad 'broke'; $script:EventFrom = 'x'
            Update-TdSetupLog $b $config $d $look -Part ime; Update-TdSetupLog $b $config $d $look; Assert-Equal ((& $info $b)[-1]) 'App 10000002 is downloading.'; Assert-Equal (& $info $b).Count 4; Assert-Equal $script:EventFrom '' 'and the event logs are searched again'
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
    }
    It 'names the maker once, by the same rules as the relay' {
        foreach ($x in @('HP', 'HP EliteBook 840', 'HP EliteBook 840'), @('HP Inc.', 'HP EliteBook', 'HP EliteBook'), @('HP', 'HPE Server', 'HP HPE Server'), @('Contoso', 'Book 5', 'Contoso Book 5'), @('Contoso', '', 'Contoso'), @('', 'Book 5', 'Book 5'), @($null, $null, ''), @('A+ (B)', 'A+ (B) One', 'A+ (B) One')) { Assert-Equal (Get-TdModelName $x[0] $x[1]) $x[2] "$($x[0]) + $($x[1])" }
        $code = { param($f) $t = [IO.File]::ReadAllText("$root\$f"); $i = $t.IndexOf('function Get-TdModelName'); $t.Substring($t.IndexOf('param(', $i), $t.IndexOf("`n}", $i) - $t.IndexOf('param(', $i)).Replace("`r", '') }
        Assert-Equal (& $code 'Client\Touchdown.SetupLog.ps1') (& $code 'Relay\Modules\Touchdown.Relay\Touchdown.Messages.ps1') 'change both'
        Mock Get-CimInstance { [pscustomobject]@{ Manufacturer = 'HP'; Model = 'HP EliteBook'; TotalPhysicalMemory = 16GB } } -ParameterFilter { $ClassName -eq 'Win32_ComputerSystem' }
        Assert-True ((Get-TdComputerFact)['hardware'] -match '^Computer: HP EliteBook, 16 GB memory, .+\.$') 'the line itself'
    }
    It 'reads back from the newest event' {
        $i = [Diagnostics.Eventing.Reader.EventLogSession]::GlobalSession.GetLogInformation('Application', 'LogName'); $last = $i.OldestRecordNumber + $i.RecordCount - 1; $was = $script:EventIds['Application']
        try { $script:EventIds['Application'] = @(-1); Assert-Equal (Test-TdEventSince 'Application' ($last - 5)) $false; Assert-Equal (Test-TdEventSince 'Application' ($last - 5000)) $true 'too many to look at'; $script:EventIds['Application'] = 0..65535; Assert-Equal (Test-TdEventSince 'Application' ($last - 5)) $true } finally { $script:EventIds['Application'] = $was }
        Assert-Equal @(Get-TdKey 'HKLM:\SOFTWARE\nope\x' 2).Count 0; Assert-Equal (Get-TdKey 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').GetValue('CurrentBuildNumber') "$((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').CurrentBuildNumber)"
    }
    It 'searches an event log only when something we care about came in' {
        $script:EventMark = @{}; $script:EventFrom = ''; Assert-Equal @(Get-TdEventLogNews 'a').Count $script:EventLogs.Count 'the first time all of them'
        Mock Test-TdEventSince { $script:hit }; $script:hit = $false; Assert-Equal @(Get-TdEventLogNews 'a').Count 0
        $script:EventMark['System'] -= 1; $script:hit = $true; Assert-Equal (@(Get-TdEventLogNews -Peek) -contains 'System') $true; Assert-Equal (@(Get-TdEventLogNews 'a') -contains 'System') $true 'looking is not searching'
        $script:EventMark['System'] += 100000; Assert-Equal (@(Get-TdEventLogNews 'a') -contains 'System') $true 'a log that was cleared'; Assert-Equal @(Get-TdEventLogNews 'b').Count $script:EventLogs.Count 'another run looks back again'; $script:NextAllEvents = 0; Assert-Equal @(Get-TdEventLogNews 'b').Count $script:EventLogs.Count 'every 5 minutes'
        $script:FactTime = @{}; $script:asked = @(); Mock Get-WinEvent { $script:asked += $FilterHashtable.LogName }; [void](Get-TdWindowsFact ([DateTime]::UtcNow) @('Application')); [void](Get-TdHelloFact ([DateTime]::UtcNow) @{} @('Application')); Assert-Equal ($script:asked -join '|') 'Application'
    }
    It 'hears about a new event from Windows itself, without asking the log' {
        # Starting PowerShell makes Windows write event 400, so no made-up event goes into a log.
        $was = $script:EventIds, $script:EventLogs, $script:ShellLog, $script:ShellIds, $script:ShellNames, $script:EventMark, $script:EventFrom, $script:NextAllEvents; $l = 'Windows PowerShell'
        $start = { & "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -Command 1 | Out-Null }; $wait = { $w = [Diagnostics.Stopwatch]::StartNew(); while ($w.Elapsed.TotalSeconds -lt 10 -and -not (Test-TdEventTold)) { Start-Sleep -Milliseconds 20 } }
        try {
            $script:EventIds = [ordered]@{ $l = @(400); 'No such log of Contoso' = @(1) }; $script:EventLogs = @($script:EventIds.Keys); $script:ShellLog = $l; $script:ShellIds = @(400); $script:ShellNames = [ordered]@{ '^Available$' = 'done' }
            Start-TdEventWatch; Assert-Equal ($script:EventWatch.Keys -join ',') $l 'a log that is not there is no problem'; [void](& $wait); $script:EventTold = @{}
            & $start; & $wait; Assert-Equal (Test-TdEventTold -Shell) $true; Assert-Equal (Test-TdEventTold) $true 'until it is read'
            $script:EventMark = @{ $l = 999999999; 'No such log of Contoso' = -1 }; $script:EventFrom = 'a'; $script:NextAllEvents = 1e9; Assert-Equal @(Get-TdEventLogNews -Peek).Count 1 'looking is not reading'; Assert-Equal (Test-TdEventTold) $true; Assert-Equal @(Get-TdEventLogNews 'a').Count 1; Assert-Equal (Test-TdEventTold) $false
            # A name that means nothing wakes nobody.
            $script:ShellNames = [ordered]@{ '^Nothing$' = 'done' }; & $start; Start-Sleep 1; Assert-Equal (Test-TdEventTold) $false; Assert-Equal @(Get-Event | Where-Object { $_.SourceIdentifier -like 'TdLog:*' }).Count 0 'nothing piles up'
        } finally {
            foreach ($k in @($script:EventWatch.Keys)) { Unregister-Event "TdLog:$k"; $script:EventWatch[$k].Dispose() }; $script:EventWatch = @{}; $script:EventTold = @{}
            $script:EventIds, $script:EventLogs, $script:ShellLog, $script:ShellIds, $script:ShellNames, $script:EventMark, $script:EventFrom, $script:NextAllEvents = $was
        }
    }
    # How long the computer was held up between two moments: what each piece of work took longer than the best one.
    $holdup = { param($Held, $From, $To) $best = @($Held | ForEach-Object { $_[1] } | Sort-Object)[0]; $sum = 0.0; foreach ($h in $Held) { if ($h[0] -ge $From -and $h[0] -le $To) { $sum += $h[1] - $best } }; [Math]::Round([Math]::Min($sum, ($To - $From).TotalSeconds), 2) }
    It 'knows when the computer itself was slow, and does not excuse us when it was not' {
        $t = [DateTime]::UtcNow; $calm = 0..39 | ForEach-Object { , @($t.AddSeconds($_ * 0.06), 0.06) }; Assert-Equal (& $holdup $calm $t $t.AddSeconds(2.4)) 0
        $busy = @($calm[0..9]) + @(, @($t.AddSeconds(0.6), 0.86)) + @($calm[24..39]); Assert-Equal (& $holdup $busy $t $t.AddSeconds(2.4)) 0.8; Assert-Equal (& $holdup $busy $t.AddSeconds(1.5) $t.AddSeconds(2.4)) 0 'at another moment'
    }
    It 'has a new event of the setup screens on its way within 2 seconds, also right after another report' {
        # The real loop and a real log of Windows. Only the log is another one: starting PowerShell makes Windows write event 400.
        $web = New-Web; $h = New-Home $web.Url; $box = $h.Root; $d = "$box\ime"; [void](New-Item -ItemType Directory $d); Copy-Item "$root\Client\*.ps1" $box; $web.Reply['/events'] = @{ Code = 200 }
        $x = [IO.File]::ReadAllText("$box\Send-Touchdown.ps1"); $at = '. "$PSScriptRoot\Touchdown.SetupLog.ps1"'
        $fake = '$script:TestFrom = [DateTime]::UtcNow; $script:ImeLogFolder = "$PSScriptRoot\ime"; $script:ShellLog = "Windows PowerShell"; $script:ShellIds = @(400); $script:EventIds[$script:ShellLog] = @(400); $script:EventLogs = @($script:EventIds.Keys); $script:ShellNames = [ordered]@{ "^Available$" = "x" }; function Get-TdShellFact { param($Seen, $Only) $f = [ordered]@{}; if ($script:ShellLog -notin $Only) { return $f }; $r = Read-TdShellEvent ([long]$Seen["shellat"]); $Seen["shellat"] = $r.Last; foreach ($e in $r.Events | Where-Object { $_.TimeUtc -ge $script:TestFrom }) { $k = "win:pre:x:$($e.RecordId)"; $f[$k] = "Seen $($e.RecordId)."; $script:FactTime[$k] = $e.TimeUtc; $script:FactExact[$k] = $true }; $f }; function Test-TdNewDesktop { if (Test-Path "$PSScriptRoot\desk.txt") { Remove-Item "$PSScriptRoot\desk.txt"; $true } }; function Start-ScheduledTask { [IO.File]::WriteAllText("$PSScriptRoot\opened.txt", "x") }; function Enable-ScheduledTask { }; function Save-TdProblem { }; function Set-ItemProperty { }; function Write-TdEventLog { }; function Get-TdDeviceCertificate { }'
        [IO.File]::WriteAllText("$box\Send-Touchdown.ps1", $x.Replace($at, "$at; $fake"))
        $p = Start-Process "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$box\Send-Touchdown.ps1`" -NoCleanup" -PassThru -WindowStyle Hidden
        # Watches the computer itself: the same small piece of work again and again. What it takes longer than its best time is time that the computer had for nobody here.
        $held = [Collections.ArrayList]::Synchronized((New-Object Collections.ArrayList)); $stop = @{ Now = $false }; $watch = [PowerShell]::Create(); [void]$watch.AddScript({ param($Held, $Stop) while (-not $Stop.Now) { $at = [DateTime]::UtcNow; $w = [Diagnostics.Stopwatch]::StartNew(); [Threading.Thread]::Sleep(50); for ($i = 0; $i -lt 5000; $i++) { }; [void]$Held.Add(@($at, $w.Elapsed.TotalSeconds)) } }).AddArgument($held).AddArgument($stop); $job = $watch.BeginInvoke()
        try {
            $w = [Diagnostics.Stopwatch]::StartNew(); while ($w.Elapsed.TotalSeconds -lt 60 -and -not (Test-Path "$box\Private\said.json")) { Start-Sleep -Milliseconds 200 }; Start-Sleep 6; $from = [DateTime]::UtcNow
            foreach ($n in 1..10) { [IO.File]::AppendAllText("$d\AppWorkload.log", (Line (& $go (& $id $n)))); Start-Sleep -Milliseconds (300 * ($n % 4)); & "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -Command 1 | Out-Null; Start-Sleep -Milliseconds 900 }; Start-Sleep 4
            $late = @(foreach ($r in $web.Seen.ToArray() | Where-Object Path -eq '/events') { foreach ($e in ($r.Body | ConvertFrom-Json).events) { if ($e.detail -match '^Seen (\d+)\.') { $t = (New-Object Diagnostics.Eventing.Reader.EventLogReader (New-Object Diagnostics.Eventing.Reader.EventLogQuery 'Windows PowerShell', 'LogName', "*[System[EventRecordID=$($Matches[1])]]")).ReadEvent(); if ($t -and ($t = $t.TimeCreated.ToUniversalTime()) -ge $from) { [pscustomobject]@{ From = $t; To = $r.At; Took = [Math]::Round(($r.At - $t).TotalSeconds, 2) } } } } }) | Sort-Object Took
            Write-Host "     from event to relay, in seconds: $(@($late | ForEach-Object Took) -join ' ')"; Assert-True ($late.Count -ge 10) "$($late.Count) events"; $middle = $late[[Math]::Floor($late.Count / 2)].Took; Assert-True ($middle -lt 2) "the middle one took $middle seconds"
            $slow = @($late | Where-Object { $_.Took -ge 2 }); Assert-True ($slow.Count -le 1) "$($slow.Count) took 2 seconds or more"
            if ($slow.Count) { $lost = & $holdup $held.ToArray() $slow[0].From $slow[0].To; Write-Host "     one took $($slow[0].Took) seconds, and the computer itself was held up for $lost of them"; Assert-True ($slow[0].Took - $lost -lt 2) "one took $($slow[0].Took) seconds, and the computer was held up for only $lost of them" }
            # A relay that thinks for 15 seconds. Meanwhile a new event is read and saved, and nothing else is sent.
            $ps = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"; $lines = { [regex]::Matches((Get-Content "$box\Logs\touchdown-audit.jsonl" -Raw), '"detail":"Seen \d+\.').Count }; $sent = { @($web.Seen.ToArray() | Where-Object Path -eq '/events').Count }
            $web.Reply['/events'] = @{ Pick = 'Start-Sleep 15; @{ Code = 200 }' }; $posts = & $sent; $w = [Diagnostics.Stopwatch]::StartNew(); & $ps -NoProfile -Command 1 | Out-Null; while ($w.Elapsed.TotalSeconds -lt 20 -and (& $sent) -eq $posts) { Start-Sleep -Milliseconds 100 }; Assert-Equal (& $sent) ($posts + 1) 'the relay has it'; Start-Sleep 4
            [IO.File]::WriteAllText("$box\desk.txt", 'x'); $had = & $lines; $w.Restart(); & $ps -NoProfile -Command 1 | Out-Null; while ($w.Elapsed.TotalSeconds -lt 9 -and (& $lines) -eq $had) { Start-Sleep -Milliseconds 100 }; Write-Host "     saved after $([Math]::Round($w.Elapsed.TotalSeconds, 2)) seconds, while the relay was thinking"; Assert-True ((& $lines) -gt $had) 'saved'; while ($w.Elapsed.TotalSeconds -lt 9 -and -not (Test-Path "$box\opened.txt")) { Start-Sleep -Milliseconds 100 }; Assert-True (Test-Path "$box\opened.txt") 'the window opens'; Assert-Equal (& $sent) ($posts + 1) 'the relay is still thinking'
        } finally { $stop.Now = $true; [void]$watch.EndInvoke($job); $watch.Dispose(); if (-not $p.HasExited) { $p.Kill(); [void]$p.WaitForExit(5000) }; Stop-Web $web; Remove-Item $box -Recurse -Force -ErrorAction SilentlyContinue }
    }
    # Events shaped like the real ones of a pre-provisioned laptop that was switched on again. Every name, number and ID is made up.
    $apLog = 'Microsoft-Windows-ModernDeployment-Diagnostics-Provider/Autopilot'; $mdmLog = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin'; $aadLog = 'Microsoft-Windows-AAD/Operational'; $regLog = 'Microsoft-Windows-User Device Registration/Admin'
    $tenant = '99999999-8888-7777-6666-555555555555'; $ask = 'aaaaaaaa-2222-3333-4444-555555555555'; $cv = 'aB3dEfGhIjKlMnOpQrStUv.1.2'
    $troubleT = [DateTime]::UtcNow.AddMinutes(-40); $troubleT = $troubleT.AddTicks(-($troubleT.Ticks % 10000000))
    $bad = { param([long]$Record, [int]$Id, [int]$Level, $Values, $Message, [double]$Minutes = 0, $Log = $apLog) [pscustomobject]@{ RecordId = $Record; LogName = $Log; ProviderName = ($Log -replace '/.*$'); TimeUtc = $troubleT.AddMinutes($Minutes); Id = $Id; Level = $Level; Values = @($Values); Message = $Message } }
    $link = '{"ErrorCode":"PreassociationNotFound","ErrorMessage":"No preassociations found","Who":"pat@contoso.example"}'
    $link826 = { param($Record = 11, $Minutes = 0) & $bad $Record 826 2 @($cv, '2026-12-31T21:57:01Z', $link, 404) "Autopilot device link url request failed. Status code: 404. MS-CV: $cv, server datetime: 2026-12-31T21:57:01Z.`n Response: $link" $Minutes }
    $link817 = { param($Record = 12, $Minutes = 0.1) & $bad $Record 817 2 @(-2130460659, 'DeviceLinkManager.AcquireEnrollmentDiscoveryEndpoint_End_Error') 'DeviceLinkManager.AcquireEnrollmentDiscoveryEndpoint_End_Error. HRESULT: 0x8103C00D' $Minutes }
    $fromLog = { param($Log, $After) $e = @($script:trouble | Where-Object { $_.LogName -eq $Log -and $_.RecordId -gt $After }); [pscustomobject]@{ Last = [long](@($After) + @($e | ForEach-Object RecordId) | Measure-Object -Maximum).Maximum; Events = $e } }
    $queued = { param($Box) @(Get-ChildItem $Box.Queue -Recurse -Filter *.json | Sort-Object Name | ForEach-Object { Get-Content $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } | Where-Object type -eq 'info') }
    It 'says every warning and error in plain words, with what Microsoft support asks for' {
        $say = { param($Log, $E) (Get-TdTroubleLine $Log $E).Text }
        Assert-Equal (& $say $apLog (& $link826)) "Autopilot: Windows did not get a device link address (error, PreassociationNotFound, status 404, MS-CV $cv). This can also come in a setup that goes well. No preassociations found."
        Assert-Equal (& $say $apLog (& $link817)) 'Autopilot wrote an error (HRESULT 0x8103C00D). This can also come in a setup that goes well. DeviceLinkManager.AcquireEnrollmentDiscoveryEndpoint_End_Error.'
        Assert-Equal (& $say $apLog (& $bad 1 165 3 @() 'x')) 'Autopilot: waiting for the internet (warning).'; Assert-True ((& $say $apLog (& $bad 1 9999 1 @() 'Something new.')) -eq 'Autopilot reported a critical error: Something new.') 'a number nobody knows yet counts too'
        $cut = Join-TdSource (Hide-TdSecret (& $say $apLog (& $link826))) "Event Viewer $apLog, event 826"; Assert-True ($cut.Length -le 300) "$($cut.Length)"; Assert-True ($cut.Contains($cv) -and $cut.EndsWith("(Log: Event Viewer $apLog, event 826)")) $cut
        if ([Globalization.CultureInfo]::CurrentUICulture.TwoLetterISOLanguageName -ne 'en') { return }
        $e = & $bad 1 1097 3 @([uint32]3400073220, 'x') "Error: 0xCAA90004 Getting token by refresh token failed.`nLogged at RefreshTokenRequest.cpp, line: 149.`n`nRequest: authority: https://login.microsoftonline.com/$tenant, client: $tenant, resource: , correlation ID (request): $ask" 0 $aadLog
        Assert-Equal (& $say $aadLog $e) "Microsoft Entra sign-in reported a warning (code 0xCAA90004, correlation ID $ask): Getting token by refresh token failed."
        Assert-Equal (& $say $regLog (& $bad 1 304 2 @(-2145647630) "Automatic registration failed at join phase. `r`nExit code: Unknown HResult Error code: 0x801c03f2 `r`nServer error: `r`nTenant type: Managed" 0 $regLog)) 'Joining Microsoft Entra ID FAILED (error, code 0x801C03F2).'
    }
    It 'takes names, companies and settings out of Windows'' own words, and keeps the codes' {
        $c = { param($Text, $Area) Get-TdRawText $Text $Area $true }
        $x = & $c "Get token failed. Status: 0xC000006D User: CONTOSO\pat, Tenant Name: contoso.example, by pat@contoso.example S-1-12-1-1-2-3-4 C:\Users\Pat Example\x.log https://login.microsoftonline.com/$tenant/oauth2 https://intranet.contoso.example/a contoso.onmicrosoft.com $tenant Correlation ID: $ask" 'Microsoft Entra sign-in'
        Assert-True ($x -notmatch "(?i)contoso|\bpat\b|S-1-12|$tenant") $x; Assert-True ($x.Contains($ask) -and $x.Contains('0xC000006D') -and $x.Contains('https://login.microsoftonline.com/***')) $x
        $x = & $c "Join failed.`r`nExit code: 0x801c03f2`r`nUser email: pat@contoso.example`r`nAuth token: abc`r`nIDP domain: contoso`r`nDebug Output: pat`r`nServer error: not found" 'Device registration'
        Assert-Equal ($x -replace '\s+', ' ') 'Join failed. Exit code: 0x801c03f2 Server error: not found' 'only lines that are known to be safe'
        $x = & $c 'MDM PolicyManager: Policy: (DeviceLock), Area: (X), string value: (my (secret) thing) Result:(0x86000011) Bad.' 'Device management'; Assert-True ($x -notmatch 'secret|thing' -and $x -match 'DeviceLock.+0x86000011') $x
        Assert-Equal (Get-TdRawText 'Benutzer: pat' 'Microsoft Entra sign-in' $false) '' 'another language: nothing rather than a guess'; Assert-Equal (Get-TdRawText 'Update installiert' '' $false) 'Update installiert'
        $r = New-TdRaw 'a log' ('word ' * 400) 'p' 5 2 77; Assert-Equal "$($r.text.Length -le 1000)|$($r.text.Length -gt 990)|$($r.level)|$($r.record)|$($r.id)" 'True|True|Error|77|5'; Assert-Equal ((New-TdRaw 'C:\x.log' 'password=abc').Keys -join ',') 'log,text'; Assert-Equal (New-TdRaw 'x' 'password=abc').text 'password=***'
    }
    It 'listens for every warning and error, and stops cleanly' {
        foreach ($l in $script:ErrorLogs.Keys) { Assert-True ((Get-TdEventFilter $l) -match 'Level=1 or Level=2 or Level=3') $l }; Assert-Equal (Get-TdEventFilter 'Application') '*[System[(EventID=1033 or EventID=1034)]]'
        Start-TdEventWatch; Assert-True ($script:EventWatch.Count -ge 7) "$($script:EventWatch.Count)"; Stop-TdEventWatch; Assert-Equal "$($script:EventWatch.Count) $(@(Get-EventSubscriber | Where-Object SourceIdentifier -like 'TdLog:*').Count)" '0 0'; $script:EventTold = @{}
        $r = Read-TdTrouble $aadLog 0 ([DateTime]::UtcNow.AddDays(-365)); Assert-Equal @($r.Events | Where-Object { $_.Level -notin 1, 2, 3 }).Count 0 'the real log of this computer'
    }
    It 'reads back what Windows wrote before Touchdown started and while the computer was off, once, with Windows'' own time' {
        Mock Read-TdTrouble { $script:troubleAsk += "$After"; & $fromLog $Log $After }; $script:troubleAsk = @(); $script:trouble = @((& $link826), (& $link817))
        $b = New-Box; $d = NewLogs; $script:DesktopNews = @(); $script:Said = $null; $script:EventMark = @{}; $script:SendNow = $false
        $look = { param($c, $s, $t, $seen) Get-TdTroubleFact ([DateTime]::UtcNow.AddHours(-4)) $seen @($apLog) }
        try {
            Start-TdSetupRun $b $config; Update-TdSetupLog $b $config $d $look; $e = @(& $queued $b); Assert-Equal $e.Count 2
            Assert-Equal (@($e | ForEach-Object { ([DateTimeOffset]$_.timeUtc).UtcDateTime }) -join '|') (@($troubleT, $troubleT.AddSeconds(6)) -join '|')
            Assert-Equal "$($e[0].raw.log)|$($e[0].raw.provider)|$($e[0].raw.id)|$($e[0].raw.level)|$($e[0].raw.record)" "$apLog|$($apLog -replace '/.*$')|826|Error|11"; Assert-True ($e[0].raw.text -match 'Status code: 404' -and $e[0].raw.text.Contains($cv) -and $e[0].raw.text -notmatch 'pat@') $e[0].raw.text
            # Off, and on again days later: only what is newer, and its time is still the one Windows wrote.
            $script:Said = $null; $script:EventMark = @{}; $late = & $bad 13 185 2 @(-2147024891) 'x' -4000; $script:trouble += $late; Update-TdSetupLog $b $config $d $look; Update-TdSetupLog $b $config $d $look
            $e = @(& $queued $b); Assert-Equal $e.Count 3; Assert-Equal ([DateTimeOffset]$e[2].timeUtc).UtcDateTime $late.TimeUtc; Assert-True ($e[2].detail -match '^Autopilot: could NOT get its settings \(error, HRESULT 0x80070005\)\.') $e[2].detail; Assert-Equal ($script:troubleAsk -join ',') '0,12,13'
            Assert-Equal $script:SendNow $false 'these wait for the normal pause between reports'
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
    }
    It 'counts an error that repeats itself instead of filling the log' {
        Mock Read-TdTrouble { & $fromLog $Log $After }; $script:EventMark = @{}; $s = @{}; $since = $troubleT.AddHours(-1); $go = { param($Minutes) @((Get-TdTroubleFact $since $s @($apLog) $troubleT.AddMinutes($Minutes)).Values) }
        $script:trouble = @(& $link826 1 0); Assert-Equal @(& $go 0.1).Count 1
        $script:trouble += 2..12 | ForEach-Object { & $link826 $_ ($_ / 10) }; Assert-Equal @(& $go 2).Count 0 'not yet'
        $x = @(& $go 6); Assert-Equal $x.Count 1; Assert-Equal $x[0] "Seen 12 times since $($troubleT.ToLocalTime().ToString($(if ($troubleT.ToLocalTime().Date -eq $troubleT.AddMinutes(6).ToLocalTime().Date) { 'HH:mm' } else { 'yyyy-MM-dd HH:mm' }))) (computer time): Autopilot: Windows did not get a device link address (error, PreassociationNotFound, status 404, MS-CV $cv). This can also come in a setup that goes well. No preassociations found."
        Assert-Equal @(& $go 30).Count 0 'nothing new'; $script:trouble += & $link826 13 31; Assert-Equal @(& $go 31).Count 0 'the next time is at 100'; $script:trouble += 14..100 | ForEach-Object { & $link826 $_ 32 }; $x = @(& $go 40); Assert-Equal $x.Count 1; Assert-True ($x[0] -match '^Seen 100 times since ') $x[0]
        $script:trouble += & $link817 115 53; Assert-Equal @(& $go 53).Count 1 'something else is said at once'
    }
    It 'names every policy that failed, and counts only what is really the same' {
        Mock Read-TdTrouble { & $fromLog $Log $After }; $script:EventMark = @{}; $n = 20
        $one = { param($Policy, $Code, $Minutes) $script:n826++; & $bad $script:n826 826 2 @($Policy, 'Area', $Code) "MDM PolicyManager: SLAPI data not found, Policy: ($Policy), Area: (Area), Result:($Code) The system cannot find the file specified." $Minutes $mdmLog }; $script:n826 = 20
        $script:trouble = @((& $one 'AllowCamera' '0x80070002' 0), (& $one 'AllowCortana' '0x80070002' 1), (& $one 'DeviceLock' '0x80070002' 2), (& $one 'AllowCamera' '0x80070002' 3)); $s = @{}
        $x = @((Get-TdTroubleFact $troubleT.AddHours(-1) $s @($mdmLog) $troubleT.AddMinutes(4)).Values); Assert-Equal $x.Count 3; foreach ($p in 'AllowCamera', 'AllowCortana', 'DeviceLock') { Assert-Equal @($x -match $p).Count 1 $p }
        $x = @((Get-TdTroubleFact $troubleT.AddHours(-1) $s @($mdmLog) $troubleT.AddMinutes(9)).Values); Assert-Equal $x.Count 0 'twice is no news'
    }
    $cmd = { param([long]$Record, $Csp, $Uri, $Code, [double]$Minutes = 0, $How = 'Add: from Replace or Add') & $bad $Record 454 2 @() "MDM ConfigurationManager: Command failure status. Configuraton Source ID: ($tenant), Enrollment Type: (MDMDeviceWithAAD), CSP Name: ($Csp), Command Type: ($How),$(if ($Uri) { " CSP URI: ($Uri)," }) Result: (Unknown Win32 Error code: $Code)." $Minutes $mdmLog }
    Context 'real amounts of events' {
    It 'says which setting was not accepted, and a dozen of them in one line' {
        if ([Globalization.CultureInfo]::CurrentUICulture.TwoLetterISOLanguageName -ne 'en') { return }
        $say = { param($E) (Get-TdTroubleLine $mdmLog $E).Text }; $pre = './Device/Vendor/MSFT/LAPS/Policies'
        Assert-Equal (& $say (& $cmd 1 'LAPS' "$pre/BackupDirectory" '0x86000011')) "A setting was not accepted by Windows: $pre/BackupDirectory (HRESULT 0x86000011)."
        Assert-Equal (& $say (& $cmd 1 'LAPS' '' '0x86000011')) 'A setting was not accepted by Windows: LAPS, no path given (HRESULT 0x86000011).'
        $e = & $cmd 1 'LAPS' ("$pre/" + 'x' * 30 + '/' + 'y' * 40) '0x80070032'; $e.Values = @(-2147024846); $e.Message = $e.Message -replace 'Unknown Win32 Error code: 0x80070032', 'The request is not supported.'; $x = & $say $e; Assert-Equal $x "A setting was not accepted by Windows: .../$('x' * 30)/$('y' * 40) (HRESULT 0x80070032, The request is not supported)."
        Assert-Equal (& $say (& $cmd 1 'DMClient' './Device/Vendor/MSFT/DMClient/Provider' '0x82AA0002')) 'A setting was not accepted by Windows: ./Device/Vendor/MSFT/DMClient/Provider (HRESULT 0x82AA0002). This can also come in a setup that goes well.'
        Mock Read-TdTrouble { & $fromLog $Log $After }; $script:EventMark = @{}; $s = @{}; $go = { param($Minutes) $script:FactRaw = @{}; @((Get-TdTroubleFact $troubleT.AddHours(-1) $s @($mdmLog) $troubleT.AddMinutes($Minutes)).Values) }
        $script:trouble = @(& $cmd 1 'Defender' "$pre/Name1" '0x86000011'); Assert-Equal @(& $go 0.02).Count 0 'more can come in the same second'
        $script:trouble += 2..12 | ForEach-Object { & $cmd $_ $(if ($_ -eq 12) { 'Policy' } else { 'Defender' }) "$pre/Name$_" '0x86000011' 0.01 }; Assert-Equal @(& $go 0.05).Count 0
        $s = [hashtable](& { $h = @{}; ($s | ConvertTo-Json -Depth 5 | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $h[$_.Name] = $_.Value }; $h })          # a restart in between
        $x = @(& $go 0.2); Assert-Equal ($x -join '|') '12 settings were not accepted by Windows, in Defender, Policy (HRESULT 0x86000011). First: Name1, Name2, Name3, Name4 and more.'
        $raw = @($script:FactRaw.Values)[0]; Assert-Equal $raw.record 1; foreach ($n in 2..12) { Assert-True ($raw.text -match "record $n \./Device/Vendor/MSFT/LAPS/Policies/Name$n\b") "$n $($raw.text)" }; Assert-Equal @($s.Keys -like 'rep:*').Count 12 'each one is counted by itself'
        $s2 = @{}; $script:trouble = @($script:trouble); Assert-Equal @((Get-TdTroubleFact $troubleT.AddHours(-1) $s2 @($mdmLog) $troubleT.AddMinutes(0.02)).Values).Count 0; Assert-Equal @((Get-TdTroubleFact $troubleT.AddHours(-1) $s2 @() $troubleT.AddMinutes(0.02) -Now).Values).Count 1 'setup is over, so it does not wait'; Assert-Equal @($s2.Keys -like 'grp:*').Count 0
        $script:trouble += & $cmd 13 'LAPS' "$pre/Name13" '0x80070032' 0.3; Assert-Equal (@(& $go 1) -join '|') "A setting was not accepted by Windows: $pre/Name13 (HRESULT 0x80070032)." 'another code is another line'
        $script:trouble += 1..9 | ForEach-Object { $r = $_; 1..12 | ForEach-Object { & $cmd ($r * 100 + $_) $(if ($_ -eq 12) { 'Policy' } else { 'Defender' }) "$pre/Name$_" '0x86000011' 2 } }
        $x = @(& $go 6); Assert-Equal $x.Count 1 'all of them ten times is one line too'; Assert-True ($x[0] -match '^Seen 10 times since [^()]* \(computer time\): 12 settings were not accepted') $x[0]; Assert-Equal @(& $go 7).Count 0
    }
    It 'puts events that differ only in one quoted name in one line, and leaves one alone as it was' {
        $dg = 'Microsoft-Windows-ModernDeployment-Diagnostics-Provider/Diagnostics'; $script:EventMark = @{}; $s = @{}; $script:askLog = $dg; Mock Read-TdTrouble { & $fromLog $Log $After }
        $one = { param([long]$Record, $Name, [double]$Minutes = 0) & $bad $Record 1508 3 @($Name) "Expected EtwProcessingData entry corresponding to event '$Name' could not be found." $Minutes $dg }
        $go = { param($Minutes) $script:FactRaw = @{}; @((Get-TdTroubleFact $troubleT.AddHours(-1) $s @($script:askLog) $troubleT.AddMinutes($Minutes)).Values) }
        $names = @('hasInternetAccess_override', 'hasInternetAccess_networkCheck', 'IsNetworkConnected_WebAppActivityStarted', 'NetworkConnectivityLevel_WebAppActivityStarted') + @(foreach ($a in [char[]](97..121)) { "Event_$a"; "Other_$a"; "Third_$a" })[0..70]
        $script:trouble = @(& $one 1 $names[0]); Assert-Equal @(& $go 0.02).Count 0 'more can come in the same second'
        $i = 1; $script:trouble = @(foreach ($x in $names) { & $one $i $x; $i++ }); $x = @(& $go 0.2)
        Assert-Equal ($x -join '|') "Autopilot's own diagnosis in Windows did not know 75 events that it looked at (warning). This is only about that diagnosis, not about a step of the setup. First: $($names[0..3] -join ', ') and more."
        $raw = @($script:FactRaw.Values)[0]; Assert-Equal $raw.id 1508; Assert-True ($raw.text -match "^Expected EtwProcessingData entry corresponding to event 'hasInternetAccess_override'" -and $raw.text -match 'record 2 hasInternetAccess_networkCheck') $raw.text
        $s = @{}; $script:trouble = @(& $one 1 $names[0]); Assert-Equal (@(& $go 0.2) -join '|') "Autopilot reported a warning: Expected EtwProcessingData entry corresponding to event '$($names[0])' could not be found."
        # Any other event of any other log works the same way. Another code is another line.
        $s = @{}; $script:askLog = $mdmLog; $any = { param([long]$Record, $Name, [int]$Code) & $bad $Record 9999 2 @($Code) "The thing '$Name' was not there." 0 $mdmLog }
        $script:trouble = @((& $any 1 'One' -2147024894), (& $any 2 'Two' -2147024894), (& $any 3 'Three' -2147024891)); $x = @(& $go 0.2 | Sort-Object)
        Assert-Equal ($x -join '|') "Device management reported an error (HRESULT 0x80070002) 2 times, each with another name. First: One, Two. The thing '...' was not there.|Device management reported an error (HRESULT 0x80070005): The thing 'Three' was not there."
        $s = @{}; $script:trouble = 1..3 | ForEach-Object { & $any $_ "Agent$_" -2147024894 }; Assert-Equal (@(& $go 0.2) -join '|') "Device management reported an error (HRESULT 0x80070002) 3 times, each with another name. First: Agent1, Agent2, Agent3. The thing '...' was not there." 'a number in the name counts'
        foreach ($t in "It can't find what the user's tool needs.", "The thing 'A1' and the thing 'B1' were not there.", "The thing 'One' was not there. Correlation ID: 11111111-2222-3333-4444-555555555555") { Assert-Equal (Get-TdTroubleLine $mdmLog (& $bad 1 9999 2 @() $t 0 $mdmLog)).Set $null $t }
    }
    It 'calls an event harmless only when the number, the code and the words fit' {
        $is = { param($Key, $Codes, $Text, $Seen = @{}) Test-TdNormalTrouble $Key $Codes $Text $Seen }; $aad = 'The cache has been partitioned successfully.'
        foreach ($x in @('AP801', '0x800700CB', ''), @('AP817', '0x8103C00D', ''), @('AP826', 'PreassociationNotFound', ''), @('MS1005', '0x8007029C', ''), @('MS1005', '0x8103C001', ''), @('AP100', @(), 'Autopilot policy [DnsDeviceName] not found.'), @('AAD1097', '0x8AA500DB', $aad), @('REG204', '0x801C03F2', ''), @('ENR4022', '0x80070002', 'Failed to enroll MMP-C'), @('OP2545', '0x80004005', 'MDM Declared Configuration: x'), @('MDM454', '0x86000002', 'CSP Name: (NodeCache)')) {
            Assert-Equal (& $is $x[0] $x[1] $x[2]) $true $x[0]; Assert-Equal (& $is $x[0] '0x80070005' $x[2]) $false "$($x[0]) with another code"; if ($x[1]) { Assert-Equal (& $is $x[0] @($x[1], '0x80070005') $x[2]) $false "$($x[0]) with one more code" }
        }
        $uri = { param($Csp, $Path) "CSP Name: ($Csp), Command Type: (Add: from Replace or Add), CSP URI: (./Device/Vendor/MSFT/$Path), Result: (x)." }
        foreach ($x in @('0x82AA0002', 'Policy', 'Policy/Config/System/AllowOOBEUpdates', $true), @('0x86000009', 'Policy', 'Policy/ConfigOperations/ADMXInstall', $true), @('0x82AA0002', 'WindowsAdvancedThreatProtection', 'WindowsAdvancedThreatProtection/Configuration/AadDeviceId', $true), @('0x82AA0002', 'DMClient', 'DMClient/Provider/x/EntDMID', $true),
            @('0x82AA0002', 'Policy', 'Policy/Config/Defender/AllowRealtimeMonitoring', $false), @('0x86000009', 'Policy', 'Policy/Config/Defender/AllowRealtimeMonitoring', $false), @('0x82AA0002', 'Policy', 'Policy/Config/DeviceLock/DevicePasswordEnabled', $false), @('0x82AA0002', 'WindowsAdvancedThreatProtection', 'WindowsAdvancedThreatProtection/Onboarding', $false),
            @('0x86000009', 'Policy', 'Policy/ConfigOperations/ADMXInstall/Browser/Policy/x', $false), @('0x82AA0002', 'Policy', 'Policy/Config/System/AllowOOBEUpdates2', $false), @('0x86000009', 'Policy', 'Policy/Config/System/AllowOOBEUpdates', $false)) { Assert-Equal (& $is 'MDM454' $x[0] (& $uri $x[1] $x[2])) $x[3] "$($x[0]) $($x[2])" }
        foreach ($x in @('MDM806', '0x80070534', 'Area: (LocalUsersAndGroups)'), @('MDM821', '0x800705B9', 'Area: (LocalUsersAndGroups)'), @('MDM454', '0x86000011', 'CSP Name: (LAPS)'), @('MDM404', '0x80070032', 'ConfigureRecoveryPasswordRotation'), @('MDM454', '0x86000009', 'CSP Name: (Policy), ./x/LocalUsersAndGroups'), @('AAD1097', '0x8AA500DB', 'It failed.')) { Assert-Equal (& $is $x[0] $x[1] $x[2]) $false "$($x[0]) $($x[1])" }
        Assert-Equal (& $is 'SYN224' '0xCAA10001' '' @{ nobody = 'yes' }) $true; Assert-Equal (& $is 'SYN224' '0xCAA10001' '' @{ nobody = '' }) $false 'somebody signed in'
        $disk = 'BitLocker CSP: OS Drive not protected.'; Assert-Equal (& $is 'MDM2914' @() $disk @{ bitlocker = 'Disk encryption (BitLocker): encrypting now.' }) $true; Assert-Equal (& $is 'MDM2914' @() $disk @{ bitlocker = 'Disk encryption (BitLocker): done, protection is on.' }) $false 'it was protected already'
    }
    It 'reads and cleans an event only once, however often it looks' {
        $script:EventMark = @{ System = 50 }; $script:WinKnown = @{}; $script:asked = 0; $now = [DateTime]::UtcNow
        Mock Get-WinEvent { $script:asked++; if ($FilterHashtable.ProviderName -eq 'User32') { [pscustomobject]@{ Id = 1074; LogName = 'System'; RecordId = 50; TimeCreated = [DateTime]::Now; Level = 4; ProviderName = 'User32'; Message = 'x'; Properties = @('C:\x\a.exe', 'PC', 'b', '0x0', 'restart' | ForEach-Object { [pscustomobject]@{ Value = $_ } }) } } }
        $a = Get-TdWindowsFact $now @('System'); $n = $script:asked; Assert-True ($n -gt 0 -and $a.Count -eq 1); $script:cleaned = 0; $raw = ${function:New-TdEventRaw}; Mock New-TdEventRaw { $script:cleaned++ }; $script:FactTime = @{}; $script:FactRaw = @{}
        $script:EventMark['System'] = 900000000; $script:WinKnown['windows']['at:System'] = [long]900000000; $b = Get-TdWindowsFact $now @('System'); Assert-Equal "$($script:asked) $($script:cleaned) $(@($b.Values) -join '|')" "$n 0 $(@($a.Values) -join '|')"; Assert-Equal $script:FactTime.Count 1 'with its time'; Assert-Equal @($script:FactRaw.Values)[0].record 50
        $script:EventMark['System'] = 3; [void](Get-TdWindowsFact $now @('System')); Assert-Equal $script:asked ($n * 2) 'the log was cleared'; [void](Get-TdWindowsFact $now.AddHours(1) @('System')); Assert-Equal $script:asked ($n * 3) 'another setup'
    }
    It 'takes only the new events from the real log of this computer' {
        $i = [Diagnostics.Eventing.Reader.EventLogSession]::GlobalSession.GetLogInformation('System', 'LogName'); $top = $i.OldestRecordNumber + $i.RecordCount - 1; $script:EventMark = @{ System = $top }; $k = @{ 'at:System' = [long]($top - 20) }
        $x = @(Read-TdNewEvent 'System' @(@{ Id = 0..65535; Most = 9 }) ([DateTime]::Now) $k); Assert-True ($x.Count -ge 20 -and $x.Count -lt 200) "$($x.Count)"; Assert-Equal @($x | Where-Object { $_.RecordId -le $top - 20 }).Count 0; Assert-True ($k['at:System'] -ge $top); Assert-True ([bool]@($x | Where-Object { $_.Message }).Count)
        $k = @{ 'at:Nope' = [long]5 }; Assert-Equal @(Read-TdNewEvent 'Nope' @(@{ Id = @(1); Most = 9 }) ([DateTime]::Now) $k).Count 0; Assert-Equal $k['at:Nope'] 5 'not read, so it starts there again'
    }
    It 'says once that the LAPS settings wait for joining, and calls the same error after joining an error' {
        if ([Globalization.CultureInfo]::CurrentUICulture.TwoLetterISOLanguageName -ne 'en') { return }
        Mock Read-TdTrouble { & $fromLog $Log $After }; $script:EventMark = @{}; $s = @{ nobody = 'yes' }; $pre = './Device/Vendor/MSFT/LAPS/Policies'; $ev = { param($Id, $Minutes) [pscustomobject]@{ Id = $Id; TimeCreated = $troubleT.AddMinutes($Minutes).ToLocalTime() } }
        $go = { param($Minutes) $script:LapsSaid = $null; @((Get-TdTroubleFact $troubleT.AddHours(-1) $s @($mdmLog) $troubleT.AddMinutes($Minutes)).Values) }; $script:lapsEvent = & $ev 20000 0; Mock Get-WinEvent { $x = @($script:lapsEvent | Where-Object { $_ -and $_.Id -in $FilterHashtable.Id } | Sort-Object TimeCreated -Descending:(-not $Oldest)); if ($x.Count) { $x[0] } }
        $script:trouble = @(1..12 | ForEach-Object { & $cmd $_ 'LAPS' "$pre/Name$_" '0x86000011' 0 }); Assert-Equal (@(& $go 1) -join '|') 'The local administrator password settings (LAPS) wait until the computer is joined to Microsoft Entra ID.'
        $script:trouble += 13..144 | ForEach-Object { & $cmd $_ 'LAPS' "$pre/Name$($_ % 12)" '0x86000011' 5 }; Assert-Equal @(& $go 20).Count 0 'never counted'
        $script:trouble += & $cmd 145 'LAPS' "$pre/Name1" '0x80070005' 21; Assert-Equal (@(& $go 22) -join '|') "A setting was not accepted by Windows: $pre/Name1 (HRESULT 0x80070005)." 'another code is an error'
        $script:lapsEvent = & $ev 10068 25; $script:trouble += 1..2 | ForEach-Object { & $cmd (145 + $_) 'LAPS' "$pre/Name$_" '0x86000011' 26 }; Assert-Equal (@(& $go 27) -join '|') '2 settings were not accepted by Windows, in LAPS (HRESULT 0x86000011). First: Name1, Name2.'
        # Both read late, in one look: what came before joining was waiting, what came after is an error.
        $s = @{ nobody = '' }; $script:EventMark = @{}; $script:lapsEvent = @((& $ev 10068 25), (& $ev 20000 0)); $script:trouble = @((& $cmd 1 'LAPS' "$pre/Name1" '0x86000011' 0), (& $cmd 2 'LAPS' "$pre/Name2" '0x86000011' 20), (& $cmd 3 'LAPS' "$pre/Name3" '0x86000011' 26)); Assert-Equal (@(& $go 300) -join '|') "The local administrator password settings (LAPS) wait until the computer is joined to Microsoft Entra ID.|A setting was not accepted by Windows: $pre/Name3 (HRESULT 0x86000011)."
        # Windows writes again that it is joined. Only the first time says something about an error.
        $script:lapsEvent = @((& $ev 10068 60), (& $ev 10068 25), (& $ev 20000 0)); $script:LapsSaid = $null; Assert-Equal (Test-TdLapsWait $troubleT.AddMinutes(24)) $true; Assert-Equal (Test-TdLapsWait $troubleT.AddMinutes(40)) $false 'between the first and the second'
        $script:lapsEvent = @((& $ev 10070 1)); $script:LapsSaid = $null; Assert-Equal (Test-TdLapsWait $troubleT) $true 'joined to Active Directory, and the refusal is gone from the log'
        $script:lapsEvent = & $ev 20000 0; $script:LapsSaid = $null; Assert-Equal (Test-TdLapsWait $troubleT.AddHours(3)) $false 'what Windows said hours ago'
        $script:lapsEvent = $null; $script:LapsSaid = $null; Assert-Equal (Test-TdLapsWait $troubleT 'HKCU:\Software\TdNope') $true; Assert-Equal (Test-TdLapsWait $troubleT 'HKCU:\Software') $false
    }
    It 'says whether the LAPS settings are there and the password was saved, and never a name' {
        $k = "HKCU:\Software\TdLaps-$PID"; Assert-Equal (Get-TdLapsPolicy $k) $null; [void](New-Item $k)
        try {
            Assert-Equal (Get-TdLapsPolicy $k) $null 'an empty key'; Set-ItemProperty $k AdministratorAccountName 'pat'; Assert-True ((Get-TdLapsPolicy $k) -match 'not saved anywhere')
            foreach ($x in @(1, 'Microsoft Entra ID'), @(2, 'Active Directory')) { Set-ItemProperty $k BackupDirectory $x[0] -Type DWord; Assert-Equal (Get-TdLapsPolicy $k) "LAPS settings are in place. The password of the local administrator is set to go to $($x[1])." }
        } finally { Remove-Item $k -Recurse }
        $script:lapsPolicy = $null; Mock Get-TdLapsPolicy { $script:lapsPolicy }; Assert-Equal (Get-TdMachineFact @{} -Again)['laps'] $null 'a company without LAPS'; Assert-Equal (Get-TdMachineFact @{ lapswait = 'yes'; nobody = 'yes' } -Again)['laps'] $null 'nobody signed in yet'
        Assert-Equal (Get-TdMachineFact @{ lapswait = 'yes' } -Again)['laps'] 'LAPS settings are not in place yet.'; $script:lapsPolicy = 'in place'; Assert-Equal (Get-TdMachineFact @{} -Again)['laps'] 'in place'
        $lapsLog = 'Microsoft-Windows-LAPS/Operational'; $n = 0; $script:lapsEvents = foreach ($x in @(10028, @(-2147012889)), @(10013, @('pat', -2147023584)), @(10005, @(-2147024846)), @(10019, @('pat', 500, -2147024891)), @(10025, @(-2147012889)), @(10026, @(-2147012889)), @(10029, @())) { $n++; [pscustomobject]@{ Id = $x[0]; LogName = $lapsLog; RecordId = $n; Level = 4; ProviderName = 'x'; TimeCreated = [DateTime]::Now.AddSeconds($n); Message = 'Account name: pat'; Properties = @($x[1] | ForEach-Object { [pscustomobject]@{ Value = $_ } }) } }
        $script:EventMark = @{}; $script:FactRaw = @{}; Mock Get-WinEvent { if ($FilterHashtable.LogName -like '*LAPS*') { $script:lapsEvents } }; $f = Get-TdWindowsFact ([DateTime]::UtcNow) @($lapsLog)
        Assert-Equal (@($f.Values) -join '|') 'LAPS: the password of the local administrator could NOT be saved in Microsoft Entra ID (error 0x80072EE7).|LAPS: the local administrator account was NOT found (error 0x80070520).|LAPS: Windows could NOT carry out the settings (error 0x80070032).|LAPS: the new password could NOT be set on the local administrator account (error 0x80070005).|LAPS: Microsoft Entra ID could NOT be found (error 0x80072EE7).|LAPS: the computer could NOT sign in to Microsoft Entra ID (error 0x80072EE7).|LAPS: the password of the local administrator was saved in Microsoft Entra ID.'
        Assert-True (-not (@($script:FactRaw.Values | ForEach-Object { $_.text }) -match '\bpat\b')) 'no name'
    }
    It 'does not read the logs of Intune again when nothing was written, and does after a look that broke off' {
        $d = NewLogs; $f = "$d\AppWorkload.log"; $script:reads = 0; $real = ${function:Read-TdNewText}; Mock Read-TdNewText { $script:reads++; & $real $File $Seen }
        try {
            [IO.File]::WriteAllText($f, (Line '[Win32App] In EspPhase: DeviceSetup')); $s = @{}; $old = $s.Clone(); Assert-Equal @(Get-TdImeNews $named $s $d).Count 1; $n = $script:reads
            Assert-Equal @(Get-TdImeNews $named $s $d).Count 0; Assert-Equal $script:reads $n 'not read again'; Assert-Equal @(Get-TdImeNews $named $old $d).Count 1 'nothing was saved, so it is read again'
            [void]@(Get-TdImeNews $named $s $d); [IO.File]::AppendAllText($f, (Line '[Win32App] In EspPhase: AccountSetup')); $n = $script:reads; [void]@(Get-TdImeNews $named $s $d); Assert-True ($script:reads -gt $n) 'something new'
        } finally { Remove-Item $d -Recurse -Force }
    }
    It 'looks up the names of people once a minute, not for every line' {
        Mock Get-TdEnrolledUser { $script:lookups++; 'pat@contoso.example' }; $script:lookups = 0; $script:PersonWords = $null; 1..20 | ForEach-Object { [void](Hide-TdPerson 'a line') }; Assert-Equal $script:lookups 1; Assert-True (@(Get-TdPersonWord) -contains 'contoso'); $script:PersonWords = $null
    }
    }
    It 'hides account names, VPN names and domains, and leaves paths alone' {
        $c = { param($Text, $Area = 'Device management') Get-TdRawText $Text $Area $true }
        $x = & $c 'UserRights account add failed. UserRight: SeDenyLogon, account name: CONTOSO\pat.example, SID: S-1-5-21-1-2-3-4, Name resolution type: 1. Result:(0x80070534) No mapping.'; Assert-True ($x -notmatch '(?i)contoso|pat\.example|S-1-5-21' -and $x -match 'SeDenyLogon.+0x80070534') $x
        $x = & $c 'Offline Domain Join: Failed to connect VPN: (Contoso Head Office VPN).Result: (0x80070035).'; Assert-True ($x -notmatch '(?i)contoso|head office' -and $x -match '^Offline Domain Join: Failed.+0x80070035') $x
        $x = & $c 'Settings. CloudAssignedTenantDomain: contoso.example' 'Autopilot'; Assert-True ($x -notmatch '(?i)contoso' -and $x -match '^Settings\.') $x
        $x = & $c 'Logon failed for CONTOSO\pat.example with 0x5, and for contoso\pat too.' 'Autopilot'; Assert-True ($x -notmatch '(?i)contoso|\bpat\b' -and $x.Contains('0x5')) $x
        foreach ($p in 'HKLM\SOFTWARE\Microsoft\Enrollments', 'SOFTWARE\Microsoft\Windows', 'C:\Windows\System32\drivers\x.sys', 'C:\ProgramData\Microsoft\IntuneManagementExtension\Logs', 'SYSTEM32\config.exe', 'NT AUTHORITY\SYSTEM', './Device/Vendor/MSFT/Policy') { Assert-Equal (Hide-TdPerson "Error at $p now") "Error at $p now" }
        $l = (Get-TdTroubleLine $mdmLog (& $bad 1 4101 2 @() 'UserRights account add failed. UserRight: SeDenyLogon, account name: CONTOSO\pat.example, SID: S-1-5-21-1-2-3-4, Name resolution type: 1. Result:(0x80070534) No mapping.' 0 $mdmLog)).Text; Assert-True ($l -notmatch '(?i)contoso|pat\.example') $l
    }
    It 'takes out folders, shares and names however they are written' {
        $w = 'contoso.example', 'contoso', 'pat.example', 'Pat Example'; $c = { param($Text) Hide-TdPerson $Text $w }
        foreach ($x in 'C:\\Users\\pat\\AppData', 'C:/Users/pat/AppData', 'D:\Profiles\pat\x', '\\srv01\home$\pat\x.log', '\\\\srv01\\home$\\pat\\x.log', '//srv01/home$/pat/x', 'C:\x\OneDrive - Fabrikam\a', '"UserDisplayName":"Pat Smith"', '\"UserDisplayName\":\"Pat Smith\"', 'EnrolledUser = pat', 'EnrolledUser: Pat Smith', '<UserDisplayName>Pat Smith</UserDisplayName>', 'contoso\pat failed', 'Contoso\\pat.smith failed', 'by pat.example now', 'PAT EXAMPLE signed in', 'joined contoso.example today') {
            $y = & $c $x; Assert-True ($y -notmatch '(?i)\bpat\b|smith|srv01|contoso|fabrikam') "$x gave $y"
        }
        foreach ($x in '\\?\C:\Windows\x.dll is missing', '\\.\pipe\x', 'C:\\Windows\\System32\\x.dll', 'contoso-like words', './Device/Vendor/MSFT/Policy/Config', 'path C:\Program Files\x') { Assert-Equal (& $c $x) $x }
        Assert-Equal (& $c 'Open C:\Users\pat\x.log now') 'Open C:\Users\***\x.log now'; Assert-Equal (Get-TdOwnLog 'msiexec /l*v "C:\Users\pat\x.log"') 'C:\Users\***\x.log'
        $k = "HKCU:\Software\TouchdownTest-$PID"; try {
            [void](New-Item "$k\People\S-1-12-1-1-2-3-4" -Force); Set-ItemProperty $k LastLoggedOnUser 'AzureAD\PatExample'; Set-ItemProperty $k LastLoggedOnDisplayName 'Pat Example'; Set-ItemProperty $k Domain 'corp.contoso.example'; Set-ItemProperty "$k\People\S-1-12-1-1-2-3-4" ProfileImagePath 'C:\Users\pat.e'
            Assert-Equal ((Get-TdPersonWord $k $k "$k\People" 'pat.smith@fabrikam.example' -Fresh | Sort-Object) -join '|') ((@('Pat Example', 'PatExample', 'corp.contoso.example', 'corp', 'pat.e', 'pat.smith', 'fabrikam.example', 'fabrikam') | Sort-Object) -join '|')
            Set-ItemProperty $k LastLoggedOnUser '.\Administrator'; Set-ItemProperty $k LastLoggedOnDisplayName 'ab'; Set-ItemProperty $k Domain 'localdomain'; Assert-Equal @(Get-TdPersonWord $k $k "$k\nope" '' -Fresh).Count 0 'a name that Windows uses too, or a very short one, would spoil every line'
        } finally { Remove-Item $k -Recurse -Force; $script:PersonWords = $null }
    }
    $fresh = { $script:DesktopNews = @(); $script:Said = $null; $script:EventMark = @{}; $script:PendingRun = '?'; $script:PendingSince = $null; $script:PendingLate = $false }
    It 'sends nothing of a run while earlier lines still wait for their place, and not for good' {
        & $fresh; $web = New-Web; $b = New-Box; $c = $config | ConvertTo-Json -Depth 8 | ConvertFrom-Json; $c.relayUrl = $web.Url; $d = NewLogs; $web.Reply['/events'] = @{ Code = 200 }; $state = [ordered]@{ one = 'One.'; two = 'Two.'; three = 'Three.' }; $look = { $state }.GetNewClosure()
        $went = { @($web.Seen.ToArray() | Where-Object Path -eq '/events' | ForEach-Object { ($_.Body | ConvertFrom-Json).events }) }; $safe = ${function:Save-TdSafely}; $add = { Add-TdEvent $b $c ([pscustomobject]@{ runId = @(Read-TdRun $b)[0].runId; sid = $script:SetupSid; startedUtc = ''; type = 'check'; timeUtc = [DateTime]::UtcNow.ToString('o'); itemId = 'a'; status = 'ok'; detail = 'x' }) }
        $full = { param($Do, [int]$After) $script:left = $After; & { function Save-TdSafely { param([string]$Path, [string]$Text, [switch]$Quick) if ($Path -like '*\Queue\*' -and $script:left-- -le 0) { throw 'disk full' }; & $safe $Path $Text -Quick:$Quick }; & $Do } }
        try {
            Start-TdSetupRun $b $c; & $full { try { Update-TdSetupLog $b $c $d $look } catch { } } 1; & $add
            & $full { Assert-Equal (Send-TdQueue $b $c $null) $false } 0; Assert-Equal @(& $went).Count 0 'the check has a higher number, so it waits'
            Assert-Equal (Send-TdQueue $b $c $null) $true; Assert-Equal ((& $went | ForEach-Object { "$($_.type)$($_.detail)" }) -join '|') "setup$(@(& $went)[0].detail)|infoOne.|infoTwo.|infoThree.|checkx"; $q = @(& $went | ForEach-Object seq); Assert-Equal ($q -join ',') (($q | Sort-Object) -join ',')
            Update-TdSetupLog $b $c $d $look; Assert-Equal (Send-TdQueue $b $c $null) $true; Assert-Equal @(& $went).Count 5 'nothing twice'

            # Five minutes later the disk still has no room for them. The rest goes on, and they get new numbers.
            $state.one = 'Four.'; $state.two = 'Five.'; & $full { try { Update-TdSetupLog $b $c $d $look } catch { } } 1; & $full { [void](Send-TdQueue $b $c $null) } 0; $script:PendingSince = $script:Clock.Elapsed.TotalSeconds - 301; $e = [pscustomobject]@{ runId = @(Read-TdRun $b)[0].runId; sid = $script:SetupSid; startedUtc = ''; type = 'check'; timeUtc = [DateTime]::UtcNow.ToString('o'); itemId = 'b'; status = 'ok'; detail = 'y' }; Add-TdEvent $b $c $e
            & $full { [void](Send-TdQueue $b $c $null) } 0; Assert-Equal (@(& $went)[-1].detail) 'y' 'the rest no longer waits'
            Update-TdSetupLog $b $c $d $look; Assert-Equal (Send-TdQueue $b $c $null) $true; $all = @(& $went); Assert-Equal (($all | Select-Object -Skip 5 | ForEach-Object detail) -join '|') 'y|Four.|Five.'; $q = @($all | ForEach-Object seq); Assert-Equal ($q -join ',') (($q | Sort-Object -Unique) -join ',') 'always a higher number'
        } finally { Stop-Web $web; Remove-Item $b.Root, $d -Recurse -Force; & $fresh }
    }
    It 'takes a list of what was said that is only locked for what it is, and only a damaged one for empty' {
        & $fresh; $b = New-Box; $d = NewLogs; $f = "$($b.Root)\Private\said.json"; $state = @{ x = 'One.' }; $look = { $state }.GetNewClosure()
        try {
            Start-TdSetupRun $b $config; Update-TdSetupLog $b $config $d $look; Assert-Equal @(& $queued $b).Count 1; & $fresh; $script:DesktopNews = @('The desktop appeared.')
            $lock = [IO.File]::Open($f, 'Open', 'ReadWrite', 'None'); $threw = $false; try { Update-TdSetupLog $b $config $d $look } catch { $threw = $true } finally { $lock.Dispose() }
            Assert-Equal $threw $true; Assert-Equal @(& $queued $b).Count 1; Update-TdSetupLog $b $config $d $look; Assert-Equal ((& $queued $b | ForEach-Object detail) -join '|') 'One.|The desktop appeared.' 'nothing was said again'
            & $fresh; [IO.File]::WriteAllText($f, '{"x":'); Update-TdSetupLog $b $config $d $look; Assert-Equal @(& $queued $b).Count 3 'damaged: it starts from empty'
        } finally { Remove-Item $b.Root, $d -Recurse -Force; & $fresh }
    }
    It 'still says the restart and the sign-in when the first look could not be saved' {
        & $fresh; $b = New-Box; $d = NewLogs; $f = "$($b.Root)\Private\said.json"; $safe = ${function:Save-TdSafely}; $was = $script:BootKnown; $boot = [DateTime]::UtcNow.AddMinutes(-2)
        $look = { param($c, $s, $t, $seen) $x = [ordered]@{ x = 'One.' }; if (Test-TdRestart $seen $boot) { $x.boot = 'The computer restarted.' }; $x }
        try {
            Start-TdSetupRun $b $config; $script:BootKnown = $false; Update-TdSetupLog $b $config $d $look; $j = Get-Content $f -Raw | ConvertFrom-Json; $j.bootUtc = $boot.AddHours(-1).ToString('o'); $j | ConvertTo-Json | Set-Content $f
            & $fresh; $script:BootKnown = $false; $script:DesktopNews = @([pscustomobject]@{ Key = 'k'; Text = 'Signed in to Windows.' })
            $threw = $false; & { function Save-TdSafely { param([string]$Path, [string]$Text, [switch]$Quick) if ($Path -eq $f) { throw 'disk full' }; & $safe $Path $Text -Quick:$Quick }; try { Update-TdSetupLog $b $config $d $look } catch { $script:threw = $true } }; Assert-Equal $script:threw $true
            foreach ($n in 1, 2) { Update-TdSetupLog $b $config $d $look }; $t = @(& $queued $b | ForEach-Object detail); foreach ($x in 'The computer restarted.', 'Signed in to Windows.') { Assert-Equal @($t -eq $x).Count 1 $x }
        } finally { $script:BootKnown = $was; Remove-Item $b.Root, $d -Recurse -Force; & $fresh }
    }
    It 'reads on in the logs after a full look that never answered, also when nothing was said yet' {
        & $fresh; $b = New-Box; $d = NewLogs; $n = @{ Part = @() }; $look = { $n.Part += $args[4]; $x = [ordered]@{ 'win:pre:failed:1' = 'Red.' }; if ($args[4] -eq 'all') { $x['prog:a'] = 'Program A is on the computer.' }; $x }.GetNewClosure()
        try {
            Start-TdSetupRun $b $config; Update-TdSetupLog $b $config $d $look -NoFull; Update-TdSetupLog $b $config $d $look -NoFull; Assert-Equal ($n.Part -join ',') 'events,events'; Assert-Equal ((& $queued $b | ForEach-Object { $_.detail -replace ' \(Log: .*' }) -join '|') 'Red.'
            Update-TdSetupLog $b $config $d $look; Assert-Equal $n.Part[-1] 'all'; Assert-Equal @(& $queued $b).Count 1 'what was there at the first full look is not news'
        } finally { Remove-Item $b.Root, $d -Recurse -Force; & $fresh }
        # The real loop.
        $web = New-Web; $h = New-Home $web.Url; $box = $h.Root; $d = "$box\ime"; [void](New-Item -ItemType Directory $d, "$box\Logs" -Force); Copy-Item "$root\Client\*.ps1" $box; $web.Reply['/events'] = @{ Code = 200 }; [IO.File]::WriteAllText("$box\Logs\sender-error.txt", '2026-12-31T08:00:00Z No answer for 10 minutes from: the detailed log.')
        $x = [IO.File]::ReadAllText("$box\Send-Touchdown.ps1"); $at = '. "$PSScriptRoot\Touchdown.SetupLog.ps1"'; $fake = '$script:ImeLogFolder = "$PSScriptRoot\ime"; function Get-TdSetupFact { [IO.File]::WriteAllText("$PSScriptRoot\full.txt", "x"); @{} }'
        [IO.File]::WriteAllText("$box\Send-Touchdown.ps1", $x.Replace($at, "$at; $fake"))
        $p = Start-Process "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$box\Send-Touchdown.ps1`" -NoCleanup" -PassThru -WindowStyle Hidden
        try {
            $w = [Diagnostics.Stopwatch]::StartNew(); while ($w.Elapsed.TotalSeconds -lt 60 -and -not (Test-Path "$box\Private\said.json")) { Start-Sleep -Milliseconds 200 }
            [IO.File]::AppendAllText("$d\AppWorkload.log", (Line "[Win32App][ExecutionActionHandler] Handler invoked with execution type: Install for policy with id: 11111111-2222-3333-4444-555555555555.")); $w.Restart(); $got = $false
            while ($w.Elapsed.TotalSeconds -lt 40 -and -not $got) { Start-Sleep -Milliseconds 300; $got = [bool]@($web.Seen.ToArray() | Where-Object { $_.Body -match 'App 11111111 is installing' }).Count }
            Assert-Equal $got $true; Assert-Equal (Test-Path "$box\full.txt") $false 'the part that hung is left out for now'
        } finally { if (-not $p.HasExited) { $p.Kill(); [void]$p.WaitForExit(5000) }; Stop-Web $web; Remove-Item $box -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'loses no line and repeats none when the computer stops while they are being queued' {
        Mock Read-TdTrouble { & $fromLog $Log $After }; $script:trouble = @(1..40 | ForEach-Object { & $bad $_ (900 + $_) 2 @() "Problem with part $([char](65 + $_ % 26))$([char][int](65 + [Math]::Floor($_ / 26)))." ($_ / 10) })
        $look = { param($c, $s, $t, $seen) Get-TdTroubleFact ([DateTime]::UtcNow.AddHours(-4)) $seen @($apLog) }; $safe = ${function:Save-TdSafely}
        foreach ($case in 'before the numbers', 'before the first line', 'after 10 lines', 'after the last line') {
            $b = New-Box; $d = NewLogs; $script:DesktopNews = @(); $script:Said = $null; $script:EventMark = @{}; Start-TdSetupRun $b $config; $at = @{ 'before the numbers' = 0; 'before the first line' = 0; 'after 10 lines' = 10; 'after the last line' = 40 }[$case]
            try {
                $script:left = $at
                & { if ($case -eq 'before the numbers') { function Save-TdRunFile { throw 'power cut' } } elseif ($at -eq 40) { function Write-TdAudit { throw 'power cut' } } else { function Save-TdSafely { param([string]$Path, [string]$Text, [switch]$Quick) if ($Path -like '*\Queue\*' -and $script:left-- -le 0) { throw 'power cut' }; & $safe $Path $Text -Quick:$Quick } }
                    $threw = $false; try { Update-TdSetupLog $b $config $d $look } catch { $threw = $true }; Assert-Equal $threw $true $case }
                Assert-Equal @(& $queued $b).Count $at $case; if ($at -eq 10) { Add-TdEvent $b $config ([pscustomobject]@{ runId = @(Read-TdRun $b)[0].runId; sid = $script:SetupSid; startedUtc = ''; type = 'check'; timeUtc = [DateTime]::UtcNow.ToString('o'); itemId = 'a'; status = 'ok'; detail = 'x' }) }          # something else can come first, and gets another number
                $script:Said = $null; $script:EventMark = @{}; foreach ($n in 1, 2) { Update-TdSetupLog $b $config $d $look }          # the computer is on again
                $e = @(& $queued $b); Assert-Equal (($e | ForEach-Object { $_.raw.record }) -join ',') ((1..40) -join ',') $case; Assert-Equal (($e.seq | Select-Object -Unique).Count) 40 $case
                Assert-Equal @(Get-ChildItem $b.Queue -Recurse -Filter *.json).Count $(if ($at -eq 10) { 42 } else { 41 }) 'with the setup line, and no number used twice'
            } finally { Remove-Item $b.Root, $d -Recurse -Force }
        }
    }
    It 'does not take an error that repeats itself, or a fact about the computer, for progress' {
        Mock Read-TdTrouble { & $fromLog $Log $After }; $b = New-Box; $d = NewLogs; $script:DesktopNews = @(); $script:Said = $null; $script:EventMark = @{}; $script:trouble = @(& $link826 1 0)
        $look = { param($c, $s, $t, $seen) Get-TdTroubleFact ([DateTime]::UtcNow.AddHours(-4)) $seen @($apLog) }; $file = Join-Path (Split-Path $b.Runs) 'said.json'
        try {
            Start-TdSetupRun $b $config; Update-TdSetupLog $b $config $d $look; $old = [DateTime]::UtcNow.AddMinutes(-16).ToString('o')
            $s = Get-Content $file -Raw | ConvertFrom-Json; $s.heard = $old; $s | ConvertTo-Json -Depth 5 | Set-Content $file; $r = @(Read-TdRun $b)[0]; $r | Add-Member activeUtc $old -Force; Save-TdRunFile $b $r; $script:Said = $null
            $script:trouble += & $link817 2 1; Update-TdSetupLog $b $config $d $look; Assert-Equal @(& $info $b | Where-Object { $_ -match 'DeviceLinkManager' }).Count 1 'the error is said'
            Assert-Equal @(& $info $b | Where-Object { $_ -like 'Nothing has moved for 15 minutes*' }).Count 1 'and the setup still counts as stuck'; Assert-Equal @(Read-TdRun $b)[0].activeUtc $old
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
    }
    It 'sends the Windows logs first, and then one old Intune file in each look, two for each log at most' {
        $d = NewLogs; $s = @{}; $m = { param($n) & $go (& $id $n) }
        try {
            foreach ($n in 1..8) { $f = "$d\AppWorkload-$n.log"; [IO.File]::WriteAllText($f, ((Line 'nothing we use') * 50) + (Line (& $m $n) ([DateTime]::Now.AddMinutes($n - 20))) + (Line 'nothing we use' ([DateTime]::Now.AddMinutes($n - 20)))); (Get-Item $f).LastWriteTimeUtc = [DateTime]::UtcNow.AddMinutes($n - 20) }
            [IO.File]::WriteAllText("$d\AppWorkload.log", (Line (& $m 9)))
            $got = @(foreach ($n in 1..5) { $x = @(Get-TdImeNews $config $s $d | ForEach-Object { $_.Text.Substring(4, 8) }); "$($x -join '+')/$(Test-TdLogNews -Folder $d)" }); Assert-Equal ($got -join ' ') '/True 10000007/True 10000008/True 10000009/False /False'
            $keep = Select-TdImeText ([IO.File]::ReadAllText("$d\AppWorkload-7.log")); Assert-Equal ([regex]::Matches($keep, '<!\[LOG\[').Count) 2 'only what we have words for, and the last one'
        } finally { $script:ImeStamp = ''; Remove-Item $d -Recurse -Force }
    }
    It 'marks a time it had to estimate, and keeps the one of Windows' {
        $b = New-Box; $d = NewLogs; $script:DesktopNews = @(); $script:Said = $null; $script:EventMark = @{}; $ahead = [DateTime]::UtcNow.AddDays(3); $ahead = $ahead.AddTicks(-($ahead.Ticks % 10000000))
        $script:one = { $script:FactTime['x:1'] = $ahead; $script:FactExact['x:1'] = $true; $script:FactSource['x:1'] = 'Event Viewer System, event 5'; $script:FactRaw['x:1'] = New-TdEventRaw ([pscustomobject]@{ Id = 5; RecordId = 7; LogName = 'System'; TimeUtc = $ahead }) 'words'; @{ 'x:1' = 'Ahead.'; 'x:2' = 'Normal.' } }
        try {
            Start-TdSetupRun $b $config; Update-TdSetupLog $b $config $d { & $script:one }; $e = @(& $queued $b | Where-Object detail -like 'Ahead.*')[0]
            Assert-Equal $e.detail 'Ahead. (Log: Event Viewer System, event 5, time estimated)'; Assert-True (([DateTimeOffset]$e.timeUtc).UtcDateTime -le [DateTime]::UtcNow); Assert-Equal "$(([DateTimeOffset]$e.raw.utc).UtcDateTime -eq $ahead)|$($e.raw.text)" 'True|words'
            Assert-True (@(& $queued $b | Where-Object detail -like 'Normal.*')[0].detail -notmatch 'estimated')
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
    }
    It 'says once when the oldest events of a log were gone before it read them' {
        $script:EventLost = @{ $apLog = [long]40; 'Application' = [long]9 }; $f = Get-TdLostFact; Assert-Equal ($f.Keys -join ',') "lost:${apLog}:40"; Assert-Equal @($f.Values)[0] 'The log where Windows writes about this no longer had its oldest events when it was read: Autopilot. Something can be missing here.'; Assert-Equal (Get-TdLostFact).Count 0
        $l = 'Windows PowerShell'; $i = [Diagnostics.Eventing.Reader.EventLogSession]::GlobalSession.GetLogInformation($l, 'LogName'); if ($i.OldestRecordNumber -lt 3) { return }
        $was = $script:EventLogs; try { $script:EventLogs = @($l); $script:EventMark = @{ $l = [long]1 }; $script:EventLost = @{}; [void]@(Get-TdEventLogNews); Assert-Equal $script:EventLost[$l] $i.OldestRecordNumber 'a real log'; $script:EventLost = @{}; [void]@(Get-TdEventLogNews); Assert-Equal $script:EventLost.Count 0 } finally { $script:EventLogs = $was; $script:EventMark = @{}; $script:EventLost = @{} }
    }
    It 'reads the sleep of newer laptops, and leaves out a screen that only went off' {
        $t0 = [DateTime]::Now.AddHours(-2); $script:sleep = foreach ($x in @(1, 506, 0), @(2, 507, 1), @(3, 506, 10), @(4, 507, 55)) { [pscustomobject]@{ Id = $x[1]; RecordId = $x[0]; TimeCreated = $t0.AddMinutes($x[2]); LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Level = 4; Message = 'x'; Properties = @() } }
        Mock Get-WinEvent { if ($FilterHashtable.Id -contains 506) { $script:sleep } }; $f = Get-TdWindowsFact $t0.AddHours(-1).ToUniversalTime() @('System'); Assert-Equal (@($f.Values) -join '|') 'The computer went into standby.|The computer woke up from standby after about 45 minutes.'
    }
    It 'says where "everything is installed" comes from, and claims device setup only when Windows said so' {
        $list = '{"version":"1.0.0","relayUrl":"http://localhost:1","brand":{"company":"A"},"timing":{"overdueMinutes":120,"giveUpHours":48},"items":[{"id":"b","name":"B","required":true,"check":{"type":"file","path":"%WINDIR%\\notepad.exe"}}]}' | ConvertFrom-Json
        foreach ($state in '', 'done') {
            $b = New-Box; $d = NewLogs; $script:DesktopNews = @(); $script:Said = $null; $script:EventMark = @{}; $file = Join-Path (Split-Path $b.Runs) 'said.json'
            try {
                Start-TdSetupRun $b $list; $r = @(Read-TdRun $b)[0]; $r.checks.b = 'ok'; Save-TdRunFile $b $r; Update-TdSetupLog $b $list $d { @{} }
                Assert-Equal @(& $queued $b)[-1].detail "All 1 of 1 apps are installed. Device setup is done. (Log: Touchdown's own checklist, not Windows)"
                $s = Get-Content $file -Raw | ConvertFrom-Json; $s.heard = [DateTime]::UtcNow.AddMinutes(-16).ToString('o'); $s | Add-Member shellstate $state -Force; $s | ConvertTo-Json -Depth 5 | Set-Content $file; $script:Said = $null; Update-TdSetupLog $b $list $d { @{} }
                Assert-Equal @(& $info $b)[-1] "$(if ($state) { 'Device setup is done' } else { 'All apps on the checklist are installed' }). Nobody has signed in yet."
            } finally { Remove-Item $b.Root, $d -Recurse -Force }
        }
    }
    Context 'after a red screen' {
    It 'never calls device setup done while Windows shows its red screen' {
        $list = '{"version":"1.0.0","relayUrl":"http://localhost:1","brand":{"company":"A"},"timing":{"overdueMinutes":120,"giveUpHours":48},"items":[{"id":"b","name":"B","required":true,"check":{"type":"file","path":"%WINDIR%\\notepad.exe"}}]}' | ConvertFrom-Json
        $b = New-Box; $d = NewLogs; $script:DesktopNews = @(); $script:Said = $null; $script:EventMark = @{}; $script:shellNow = @{ shellstate = 'started'; 'why:fail' = '9 1 screen' }
        $look = { param($c, $s, $t, $seen) foreach ($k in $script:shellNow.Keys) { $seen[$k] = $script:shellNow[$k] }; if (-not $script:shellNow['why:fail']) { $seen.Remove('why:fail') }; @{} }; $go = { param($Now) $script:shellNow = $Now; $n = @(& $info $b).Count; Update-TdSetupLog $b $list $d $look; @(& $info $b | Select-Object -Skip $n) -join '|' }
        try {
            Start-TdSetupRun $b $list; $r = @(Read-TdRun $b)[0]; $r.checks.b = 'ok'; Save-TdRunFile $b $r
            Assert-Equal (& $go $script:shellNow) '' 'the red line comes first'
            Assert-Equal (& $go @{ shellstate = 'failed'; wasred = 'yes' }) "All 1 of 1 apps are installed. Windows still shows its red screen."; Assert-Equal (Test-TdPrepared) $false; Assert-Equal (& $go @{ shellstate = 'failed'; 'screen:DeviceSetupCategory.Status' = 'Setup screen, device setup: finished.' }) '' 'once'
            Assert-Equal (& $go @{ shellstate = 'again'; 'screen:DeviceSetupCategory.Status' = '' }) '' 'the next try is not over'
            $script:Said.Data.shellstate = 'failed'; $script:Said.Data.all = 'yes'; Assert-Equal (Test-TdPrepared) $false 'red again, after all was there'; $script:Said.Data.Remove('all')
            Assert-Equal (& $go @{ shellstate = 'done' }) "All 1 of 1 apps are installed. Device setup is done."; Assert-Equal (Test-TdPrepared) $true
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
        # An app is missing at the red screen and comes in the next try. The events are read the real way.
        $b = New-Box; $d = NewLogs; $script:DesktopNews = @(); $script:Said = $null; $script:EventMark = @{}; $script:n = 0; $ev = { param($Name, $Value) $script:n++; [pscustomobject]@{ RecordId = $script:n; TimeUtc = [DateTime]::UtcNow; Name = $Name; Value = $Value } }; $script:ev = @()
        Mock Read-TdShellEvent { [pscustomobject]@{ Last = [long]$script:n; Events = $script:ev } }; $result = 'AutopilotWhiteGlove: QR code result'
        $look = { param($c, $s, $t, $seen) Get-TdShellFact $seen @($script:ShellLog) }; $go = { param($Events) $script:ev = @($Events); $n = @(& $info $b).Count; Update-TdSetupLog $b $list $d $look; @(& $info $b | Select-Object -Skip $n) -join '|' }
        try {
            Start-TdSetupRun $b $list; $r = @(Read-TdRun $b)[0]; $r.checks.b = 'waiting'; Save-TdRunFile $b $r
            $red = & $go @(& $ev $result '{"Result":"Failure","ElapsedTimeMilliseconds":61000}'); Assert-True ($red -match '^Windows says pre-provisioning FAILED') $red; Assert-Equal $script:Said.Data.shellstate 'failed'
            $x = & $go @(& $ev 'CommercialOOBE_ESPProgress_Category_Started' '{"message":"BootstrapStatus: Starting category DeviceSetupCategory.","errorCode":0}'); Assert-Equal $script:Said.Data.shellstate 'again' $x
            $r = @(Read-TdRun $b)[0]; $r.checks.b = 'ok'; Save-TdRunFile $b $r; Assert-Equal (& $go @()) '' 'Windows did not say it'; Assert-Equal (Test-TdPrepared) $false
            $red = & $go @(& $ev $result '{"Result":"Failure","ElapsedTimeMilliseconds":2000}'); Assert-True ($red -match 'FAILED \(red screen\).*\|All 1 of 1 apps are installed\. Windows still shows its red screen\.$') $red; Assert-Equal (Test-TdPrepared) $false
            $green = & $go @(& $ev $result '{"Result":"Success","ElapsedTimeMilliseconds":61000}'); Assert-True ($green -match 'green screen.*\|All 1 of 1 apps are installed\. Device setup is done\.$') $green; Assert-Equal (Test-TdPrepared) $true
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
        $m = '[Win32App][EspHelper] Returning device and account setup state: EspPhase: NotInEsp'; $say = { param($Seen) (ConvertFrom-TdImeMessage $m $list $Seen ([DateTime]::UtcNow) 'AppWorkload.log').Text }
        foreach ($x in 'failed', 'started', 'again', 'done') { Assert-Equal (& $say @{ shellstate = $x }) $(if ($x -eq 'failed') { 'Intune says it left the setup screens. Windows still shows its red screen.' } else { 'Intune says the setup screens are finished.' }) $x }
    }
    }
    It 'keeps an app that failed in front of the red screen when one look finds both' {          # the alert names only what came before the red screen
        $b = New-Box; $d = NewLogs; $script:DesktopNews = @(); $script:Said = $null; $script:EventMark = @{}; $script:SendNow = $false; $script:t0 = [DateTime]::UtcNow.AddMinutes(-2)
        $look = { $f = [ordered]@{ 'win:pre:failed:7' = 'Windows says pre-provisioning FAILED (red screen).'; 'app:x' = 'Google Chrome FAILED to install (state 5000, error 1603).' }; $n = 5; foreach ($k in $f.Keys) { $script:FactTime[$k] = $script:t0.AddSeconds($n); $script:FactExact[$k] = $true; $n -= 5 }; $f }
        try {
            Start-TdSetupRun $b $config; Update-TdSetupLog $b $config $d $look; $e = @(& $queued $b | Where-Object type -eq 'info' | Sort-Object seq)
            Assert-Equal (@($e | ForEach-Object { $_.detail -replace ' \(Log: .+$' }) -join '|') 'Google Chrome FAILED to install (state 5000, error 1603).|Windows says pre-provisioning FAILED (red screen).'; Assert-Equal $e[1].itemId 'win:pre:failed'; Assert-Equal $script:SendNow $true
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
    }
    It 'keeps room for a restart and a failed setup screen, but only from our own log reader' {
        $run = [pscustomobject]@{ seq = $script:MaxEventsPerRun + 5; result = ''; checks = [pscustomobject]@{} }; Mock Test-TdStillCounts { $true }
        $try = { param($Text, $Key) $e = [pscustomobject]@{ type = 'info'; timeUtc = [DateTime]::UtcNow.ToString('o'); itemId = ''; status = ''; detail = $Text }; if ($Key) { $e | Add-Member key $Key }; [bool](Step-TdRun $config $run $e) }
        Assert-Equal "$(& $try 'The computer restarted at 10:00.' 'boot') $(& $try 'Setup screen, device setup: FAILED.' 'screen:DeviceSetupCategory.Status') $(& $try 'Setup screen, device setup: FAILED.') $(& $try 'Something else.' 'boot')" 'True True False False'
    }
    It 'says so when a log cannot be read twice in a row, and when it can again, but not for a log this Windows does not have' {
        $script:broken = $true; Mock Read-TdTrouble { if ($script:broken) { throw 'no' }; [pscustomobject]@{ Last = 0; Events = @() } }; $s = @{}; $script:EventMark = @{}; Assert-Equal (Get-TdTroubleFact ([DateTime]::UtcNow) $s).Count 0 'once can be bad luck'; $f = Get-TdTroubleFact ([DateTime]::UtcNow) $s; Assert-Equal $f.Count 4; Assert-Equal @($f.Values | Where-Object { $_ -notmatch '^The log where Windows .+ could NOT be read: ' }).Count 0
        $script:broken = $false; $g = Get-TdTroubleFact ([DateTime]::UtcNow) $s; Assert-Equal ($g.Keys -join ',') ($f.Keys -join ',') 'and when it works again'; Assert-Equal @($g.Values | Where-Object { $_ -notmatch ' can be read again: ' }).Count 0; Assert-Equal (Get-TdTroubleFact ([DateTime]::UtcNow) $s).Count 0
    }
    It 'says when the Intune Management Extension cannot get a token, also before anyone signed in' {
        $m = "Failed to get AAD token. len = 0 using client id $ask and resource id $ask, errorCode = 3399548929"
        Assert-Equal (ConvertFrom-TdImeMessage $m $config @{ nobody = 'yes' }).Text 'Intune Management Extension could not get a sign-in token (error 0xCAA10001, written as 3399548929). Nobody has signed in yet.'
        Assert-Equal (ConvertFrom-TdImeMessage $m $config @{ nobody = '' }).Text 'Intune Management Extension could not get a sign-in token (error 0xCAA10001, written as 3399548929).'
        $d = NewLogs; try {
            [IO.File]::WriteAllText("$d\IntuneManagementExtension-20261231-210000.log", (Line $m ([DateTime]::Now.AddMinutes(-20)))); [IO.File]::WriteAllText("$d\IntuneManagementExtension.log", (Line "Policies\Scripts\${tenant}_$ask.ps1 is generated, password=abc"))
            $s = @{}; Assert-Equal @(Get-TdImeNews $config $s $d).Count 0 'the logs of Windows go first'; $x = @(Get-TdImeNews $config $s $d) + @(Get-TdImeNews $config $s $d); Assert-Equal $x.Count 2 'also the file Intune put aside before we came'; Assert-True ($x[0].Text -like 'Intune Management Extension could not*'); Assert-Equal "$($x[1].Raw.log)|$($x[1].Raw.text)" "$d\IntuneManagementExtension.log|Policies\Scripts\***_$ask.ps1 is generated, password: ***"
            Assert-Equal @(Get-TdImeNews $config $s $d).Count 0
        } finally { Remove-Item $d -Recurse -Force }
    }
    It 'sends the raw fields only with lines that have them, in reports the relay can take' {
        $b = New-Box; $web = New-Web; $c2 = $config | ConvertTo-Json -Depth 9 | ConvertFrom-Json; $c2.relayUrl = $web.Url; $web.Reply['/events'] = @{ Code = 200 }
        try {
            Start-TdSetupRun $b $c2; $run = @(Read-TdRun $b)[0]; $e = { param($Text, $Raw) Add-TdEvent $b $c2 ([pscustomobject]@{ runId = $run.runId; sid = $run.sid; startedUtc = $run.startedUtc; type = 'info'; timeUtc = '2026-12-31T21:57:00Z'; itemId = ''; status = ''; detail = $Text; raw = $Raw }) }
            & $e 'Health: fine.'; foreach ($n in 1..60) { & $e "line $n" (New-TdRaw $apLog ("<'>& " * 300) 'p' 826 2 $n) }
            $q = @(& $queued $b); Assert-Equal @($q | Where-Object { $_.PSObject.Properties['raw'] }).Count 60; Assert-Equal $q[0].PSObject.Properties['raw'] $null
            Assert-Equal (Send-TdQueue $b $c2) $true; $bodies = @($web.Seen.ToArray() | Where-Object Path -eq '/events' | ForEach-Object Body)
            Assert-True (($bodies | Measure-Object Length -Maximum).Maximum -le $script:MaxReport) 'small enough'; $got = @($bodies | ForEach-Object { ($_ | ConvertFrom-Json).events } | Where-Object { $_.detail -like 'line *' })
            Assert-Equal ($got.raw.record -join ',') ((1..60) -join ',') 'all of them, in order'
        } finally { Stop-Web $web; Remove-Item $b.Root -Recurse -Force }
        $note = @{ schema = 1; runId = [guid]::NewGuid().ToString(); startedUtc = '2026-12-31T21:57:00Z'; timeUtc = '2026-12-31T21:57:00Z'; type = 'info'; raw = @{ log = 'x' } } | ConvertTo-Json; Assert-Equal (ConvertFrom-TdDrop $note $config).PSObject.Properties['raw'] $null 'never from the window'
    }
    It 'reads the facts of the computer, and how the setup screen and the profile are set up' {
        $script:AdapterSaid = $script:PowerSaid = ''; $x = Get-TdMachineFact @{}; $took = (Measure-Command { $y = Get-TdMachineFact @{} -Again }).TotalSeconds; Assert-True ($took -lt 2) "asking again took $took s"
        foreach ($k in 'started', 'hellopolicy') { Assert-True ([bool]$x[$k]) "$k is missing" }; Assert-True (-not $y.Contains('adapters') -and -not $y.Contains('memory')) 'only when it changed'; Assert-True ("$($x.Values)" -notmatch [regex]::Escape($env:USERNAME)) 'no account names'
        Assert-Equal (Get-TdMachineFact @{ restartwait = 'x' } -Again).Contains('restartwait') $true
        $k = "HKCU:\Software\TouchdownTest-$PID"; $r = "Registry::HKEY_CURRENT_USER\Software\TouchdownTest-$PID"; $set = { param($Path, $Name, $Value) if (-not (Test-Path "$k\$Path")) { [void](New-Item "$k\$Path" -Force) }; Set-ItemProperty "$k\$Path" $Name $Value }
        try {
            [void](New-Item $k -Force); Assert-Equal (Get-TdHelloPolicy "$r\hello" "$r\gpo") 'Windows Hello for Business policy: not set.'; Assert-Equal (Get-TdScreenSetting "$r\enroll") $null; Assert-Equal (Get-TdProfileSetting "$r\profile" 'C:\nope.json') $null
            & $set "hello\$tenant\Device\Policies" UsePassportForWork 0; Assert-Equal (Get-TdHelloPolicy "$r\hello" "$r\gpo") 'Windows Hello for Business policy: off (Intune device policy).'
            & $set 'gpo' Enabled 1; Assert-Equal (Get-TdHelloPolicy "$r\hello" "$r\gpo") 'Windows Hello for Business policy: off (Intune device policy), on (group policy).'
            & $set "enroll\$tenant\FirstSync" SkipDeviceStatusPage 0; & $set "enroll\$tenant\FirstSync" SkipUserStatusPage -1; & $set "enroll\$tenant\FirstSync" SyncFailureTimeout 5; & $set "enroll\$tenant\FirstSync" BlockInStatusPage 3
            Assert-Equal (Get-TdScreenSetting "$r\enroll") 'Setup screen settings: device part shown, user part skipped, time limit 5 minutes, the computer is blocked until it is done, buttons after a failure: reset, try again.'
            [IO.File]::WriteAllText("$TestDrive\zt.json", '{"CloudAssignedOobeConfig":1308,"CloudAssignedDomainJoinMethod":0,"CloudAssignedTenantDomain":"contoso.example","CloudAssignedTenantUpn":"pat@contoso.example","DnsDeviceName":"PC-0001"}'); & $set 'profile' CloudAssignedOobeConfig 1308; $x = Get-TdProfileSetting "$r\profile" "$TestDrive\zt.json"; Assert-Equal $x 'Autopilot profile settings: classic Autopilot, joins Microsoft Entra ID, the person becomes a local administrator, no template for the computer name, CloudAssignedOobeConfig 1308.' 'the join method is only in the file'
            & $set 'profile' CloudAssignedOobeConfig 30; & $set 'profile' CloudAssignedDomainJoinMethod 0; & $set 'profile' CloudAssignedDeviceName 'CONTOSO-%SERIAL%'; & $set 'profile' CloudAssignedTenantDomain 'contoso.example'
            Assert-Equal (Get-TdProfileSetting "$r\profile" 'C:\nope.json') 'Autopilot profile settings: classic Autopilot, joins Microsoft Entra ID, the person becomes a standard user, the computer name comes from a template, CloudAssignedOobeConfig 30.'
        } finally { Remove-Item $k -Recurse -Force -ErrorAction SilentlyContinue }
        $script:SeenDesktops = @{}; $script:MainDesktop = @{}; $script:DesktopNews = @()
        Assert-Equal (Test-TdNewDesktop @([pscustomobject]@{ Id = 1; ProcessName = 'explorer'; SessionId = 1 }) { 'defaultuser0' }) $false; Assert-Equal "$($script:DesktopNews.Text)" "There is a desktop, but it belongs to Windows' own setup account (defaultuser0), not to a person."; $script:DesktopNews = @()
    }
    It 'reads the real log of this computer' {
        $r = Read-TdShellEvent 0; Assert-True ($r.Last -ge 0); Assert-Equal @($r.Events | Where-Object { -not (Get-TdShellWhat $_.Name) }).Count 0
    }
    # What Windows' setup screens wrote during a real pre-provisioning, in its own words. Only the numbers that name the computer are made up.
    $shellT = [DateTime]::UtcNow.AddHours(-2); $shellT = $shellT.AddTicks(-($shellT.Ticks % 10000000)); $ghost = '01234567-89ab-cdef-0123-456789abcdef'; $esp = 'CommercialOOBE_ESPProgress'
    $shellGood = {
        $n = 100; foreach ($x in @(
            @(0, 'AutopilotWhiteGlove: QR code result', "{`"data`":`"{\`"Version\`":\`"1.0.0\`",\`"Id\`":\`"$ghost\`",\`"ZtdId\`":\`"$ghost\`",\`"PKID\`":\`"\`",\`"SerialNumber\`":\`"\`",\`"SequenceBlockNumber\`":1,\`"TotalBlocks\`":1}`"}"),
            @(6, 'CommercialOOBE_WhiteGlove_TechnicianFlow_Started', '{"message":"White glove page starting technician flow.","errorCode":0}'),
            @(7, "${esp}_GetBlockingValueBitMask_Failed", '{"message":"BootstrapStatus: checkBlockingValueAsync failed","errorCode":0}'),
            @(8, "${esp}_CheckShowLogsSetting_Failed", '{"message":"BootstrapStatus: checkShowLogsSettingAsync failed","errorCode":0}'),
            @(8, "${esp}_CheckWhiteGloveMode_Failed", '{"message":"BootstrapStatus: checkForWhiteGloveModeAsync failed","errorCode":0}'),
            @(8, "${esp}_ESPTimeOutValueRetrieval_Failed", '{"message":"BootstrapStatus: retrieval failed","errorCode":0}'),
            @(8, "${esp}_ESPTimeOutValue_Applied", '{"message":"BootstrapStatus: Applying the ESP Timeout value: 60 minutes.","errorCode":0}'),
            @(8, "${esp}_Category_Started", '{"message":"BootstrapStatus: Starting category DevicePreparationCategory...","errorCode":0}'),
            @(8, 'CommercialOOBE_ESPDevicePreparation_WhiteGlove_Started', '{"message":"x","errorCode":0}'),
            @(190, "${esp}_Category_Success", '{"message":"BootstrapStatus: Category DevicePreparationCategory succeeded.","errorCode":0}'),
            @(190, "${esp}_Category_Started", '{"message":"BootstrapStatus: Starting category DeviceSetupCategory...","errorCode":0}'),
            @(578, "${esp}_Category_Success", '{"message":"BootstrapStatus: Category DeviceSetupCategory succeeded.","errorCode":0}'),
            @(583, "${esp}_WhiteGlove_Success", '{"message":"BootstrapStatus: Exiting page due to White Glove success.","errorCode":0}'),
            @(586, 'CommercialOOBE_WhiteGlove_ShowDiagnosticsHyperlinkPolicy_Succeeded', '{"message":"x","errorCode":0}'),
            @(586, 'Autopilot white glove success', 'AutopilotWhiteGlove: Showing success page because AutopilotWhiteGloveSuccess was marked as success.'),
            @(586, 'CommercialOOBE_WhiteGlove_TechnicianFlow_Succeeded', '{"message":"White glove technician flow succeeded.","errorCode":0}'),
            @(586, 'AutopilotWhiteGlove: QR code result', "{`"Version`":`"1.0.0`",`"Id`":`"$ghost`",`"ZtdId`":`"$ghost`",`"PKID`":`"`",`"SerialNumber`":`"`",`"SequenceBlockNumber`":1,`"TotalBlocks`":1,`"Result`":`"Success`",`"ElapsedTimeMilliseconds`":572119}"),
            @(608, 'White glove reseal started', ''), @(608, 'White glove shut down initiated', ''))) { $n++; [pscustomobject]@{ RecordId = $n; TimeUtc = $shellT.AddSeconds($x[0]); Name = $x[1]; Value = $x[2] } }
    }
    $shellBad = { param($Name, $Value, [switch]$Cold) $script:FactTime = @{}; $script:FactExact = @{}; $script:shell = @(& $shellGood)[1..10] + [pscustomobject]@{ RecordId = 200; TimeUtc = $shellT.AddSeconds(900); Name = $Name; Value = $Value }; if ($Cold) { $script:shell = @($script:shell[-1]) }; Get-TdShellFact @{} }
    It 'takes pre-provisioning from what Windows itself wrote, each thing once and with its own time' {
        $script:shell = @(& $shellGood); $script:shellAsk = @()
        Mock Read-TdShellEvent { $script:shellAsk += $After; $e = @($script:shell | Where-Object { $_.RecordId -gt $After -and (Get-TdShellWhat $_.Name) }); [pscustomobject]@{ Last = [long](@($After) + @($e | ForEach-Object RecordId) | Measure-Object -Maximum).Maximum; Events = $e } }
        $b = New-Box; $d = NewLogs; $script:DesktopNews = @(); $script:Said = $null; $script:EventMark = @{}; $script:SendNow = $false
        $look = { param($c, $s, $t, $seen) $x = [ordered]@{ 'screen:DeviceSetupCategory.Status' = 'Setup screen, device setup: finished.' }; $m = Get-TdShellFact $seen; foreach ($k in $m.Keys) { $x[$k] = $m[$k] }; $x }
        $sent = { @(Get-ChildItem $b.Queue -Recurse -Filter *.json | Sort-Object Name | ForEach-Object { Get-Content $_.FullName -Raw | ConvertFrom-Json } | Where-Object type -eq 'info') }
        try {
            Start-TdSetupRun $b $config; Update-TdSetupLog $b $config $d $look; $e = @(& $sent)
            $want = '6 win:pre:started Pre-provisioning started.|8  Setup screen, preparing the computer: started.|190  Setup screen, preparing the computer: finished.|190  Setup screen, device setup: started.|578  Setup screen, device setup: finished.|583 win:pre:done Windows says pre-provisioning succeeded (green screen).|586 win:pre:took Windows measured 9 min 32 s for pre-provisioning.|608 win:pre:resealed Reseal was pressed.'
            Assert-Equal (@($e | ForEach-Object { "$([Math]::Round((([DateTimeOffset]$_.timeUtc).UtcDateTime - $shellT).TotalSeconds)) $($_.itemId) $($_.detail -replace ' \(Log: .+\)$')" }) -join '|') $want
            Assert-Equal @($e | Where-Object { $_.detail -notmatch '\(Log: Event Viewer Microsoft-Windows-Shell-Core/Operational, event 6240[67]\)$' }).Count 0; Assert-True ($e[-1].detail -match 'event 62406\)$')
            Assert-Equal "$($e[5].raw.log)|$($e[5].raw.text)" "$script:ShellLog|${esp}_WhiteGlove_Success | Exiting page due to White Glove success"; Assert-Equal $e[6].raw.text 'AutopilotWhiteGlove: QR code result | Result Success' 'never the whole value'
            $all = (Get-ChildItem $b.Root -Recurse -File | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join "`n"; Assert-True ($all -notmatch "$ghost|ZtdId|SequenceBlock|_Failed") 'nothing else of the events, in any file'
            Assert-True $script:SendNow 'sent at once'
            # The same program again, and after a restart of it: nothing twice, and it asks only for what is newer.
            Update-TdSetupLog $b $config $d $look; $script:Said = $null; $script:EventMark = @{}; Update-TdSetupLog $b $config $d $look
            Assert-Equal @(& $sent).Count 8 'nothing twice'; Assert-Equal ($script:shellAsk -join ',') '0,118,118'
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
    }
    It 'waits a moment for the event before it believes the registry' {
        $b = New-Box; $d = NewLogs; $script:DesktopNews = @(); $script:Said = $null; $key = 'screen:DeviceSetupCategory.Status'; $script:reg = @{}; $look = { $script:reg }
        try {
            Start-TdSetupRun $b $config; Update-TdSetupLog $b $config $d $look; $script:EventWatch = @{ $script:ShellLog = 'x' }; $script:ScreenSince = @{}; $script:reg = @{ $key = 'Setup screen, device setup: finished.' }
            $count = { @(& $info $b | Where-Object { $_ -eq 'Setup screen, device setup: finished.' }).Count }
            Update-TdSetupLog $b $config $d $look; Assert-Equal (& $count) 0; $script:ScreenSince[$key] -= 11; Update-TdSetupLog $b $config $d $look; Update-TdSetupLog $b $config $d $look; Assert-Equal (& $count) 1 'the event never came'
        } finally { $script:EventWatch = @{}; Remove-Item $b.Root, $d -Recurse -Force }
    }
    It 'says when Reseal was pressed, also when it finds out days later' {
        $script:shell = @([pscustomobject]@{ RecordId = 5; TimeUtc = [DateTime]::UtcNow.AddDays(-3); Name = 'White glove reseal started'; Value = '' })
        Mock Read-TdShellEvent { [pscustomobject]@{ Last = 5; Events = $script:shell } }; Mock Get-TdEventLogNews { $script:ShellLog }; Mock Get-TdHelloFact { @{} }; Mock Get-TdWindowsFact { @{} }
        $b = New-Box; $d = NewLogs; $script:DesktopNews = @(); $script:Said = $null
        try {
            Start-TdSetupRun $b $config; Update-TdSetupLog $b $config $d -Part events; $e = @(Get-ChildItem $b.Queue -Recurse -Filter *.json | ForEach-Object { Get-Content $_.FullName -Raw | ConvertFrom-Json } | Where-Object itemId -eq 'win:pre:resealed')
            Assert-Equal $e.Count 1; Assert-Equal ([Math]::Round(([DateTime]::UtcNow - ([DateTimeOffset]$e[0].timeUtc).UtcDateTime).TotalDays)) 3
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
    }
    # What they wrote when it failed: device setup ran out of time at the apps, and the technician saw the red screen.
    $shellRed = { param([int]$From = 200, [DateTime]$At = $shellT, [int]$Until = 999)
        $s = 'CommercialOOBE_BootstrapStatusCategory'; $n = $From; $k = 0; foreach ($x in @(
            @(0, 'CommercialOOBE_WhiteGlove_TechnicianFlow_Started', '{"message":"White glove page starting technician flow.","errorCode":0}'),
            @(2, "${esp}_ESPTimeOutValue_Applied", '{"message":"BootstrapStatus: Applying the ESP Timeout value: 60 minutes.","errorCode":0}'),
            @(2, "${esp}_Category_Started", '{"message":"BootstrapStatus: Starting category DevicePreparationCategory...","errorCode":0}'),
            @(174, "${esp}_Category_Success", '{"message":"BootstrapStatus: Category DevicePreparationCategory succeeded.","errorCode":0}'),
            @(174, "${esp}_Category_Started", '{"message":"BootstrapStatus: Starting category DeviceSetupCategory...","errorCode":0}'),
            @(476, 'BootstrapStatus: Monitoring apps from management server failed. Expected 4 items provisioned, but got only 1.', ''),
            @(476, "${s}_SubcategoryProcessing_Success", '{"message":"BootstrapStatus: Subcategory ID = DeviceSetup.SecurityPoliciesSubcategory; state = succeeded.","errorCode":0}'),
            @(476, "${s}_SubcategoryProcessing_Failed", '{"message":"BootstrapStatus: Subcategory ID = DeviceSetup.AppsSubcategory; state = failed.","errorCode":0}'),
            @(476, "${s}_BatchProcessing_Failed", '{"message":"BootstrapStatus: Parallelizable batch of 4 subcategories failed","errorCode":0}'),
            @(476, "${esp}_Category_Failed", '{"message":"BootstrapStatus: Category DeviceSetupCategory failed.","errorCode":0}'),
            @(481, "${esp}_WhiteGlove_Failed", '{"message":"BootstrapStatus: Exiting page due to White Glove failure.","errorCode":0}'),
            @(484, 'CommercialOOBE_WhiteGlove_ShowDiagnosticsHyperlinkPolicy_Succeeded', '{"message":"x","errorCode":0}'),
            @(484, 'Autopilot white glove error', 'AutopilotWhiteGlove: Showing failure page because AutopilotWhiteGloveSuccess was marked as an error.'),
            @(484, 'AutopilotWhiteGlove: QR code result', "{`"Version`":`"1.0.0`",`"Id`":`"$ghost`",`"ZtdId`":`"$ghost`",`"PKID`":`"`",`"SerialNumber`":`"`",`"SequenceBlockNumber`":1,`"TotalBlocks`":1,`"Result`":`"Failure`",`"ElapsedTimeMilliseconds`":476356}"))) { $n++; $k++; if ($k -le $Until) { [pscustomobject]@{ RecordId = $n; TimeUtc = $At.AddSeconds($x[0]); Name = $x[1]; Value = $x[2] } } }
    }
    $why = 'Windows says pre-provisioning FAILED (red screen): device setup failed at the apps, 1 of 4 installed, after 7 min 56 s.'
    $redLines = { param($f) @($f.Keys | Where-Object { $_ -like 'win:pre:failed*' } | ForEach-Object { $f[$_] }) -join '|' }
    $shellAsk = { param($Seen) $script:FactTime = @{}; $script:FactExact = @{}; Get-TdShellFact $Seen }
    $shellMock = { $e = @($script:shell | Where-Object { $_.RecordId -gt $After -and (Get-TdShellWhat $_.Name) }); [pscustomobject]@{ Last = [long](@($After) + @($e | ForEach-Object RecordId) | Measure-Object -Maximum).Maximum; Events = $e } }
    It 'says once that pre-provisioning failed, with the part, the step, the count and the time of Windows' {
        Mock Read-TdShellEvent $shellMock; $script:shell = @(& $shellRed)
        # All at once, like after a restart.
        $seen = @{}; $f = & $shellAsk $seen; Assert-Equal (& $redLines $f) $why; Assert-Equal $script:FactTime['win:pre:failed:211'] $shellT.AddSeconds(481); Assert-Equal $f['screen:DeviceSetupCategory.Status'] 'Setup screen, device setup: FAILED.'; Assert-Equal $script:FactTime['screen:DeviceSetupCategory.Status'] $shellT.AddSeconds(476)
        Assert-Equal (& $shellAsk $seen).Count 0; Assert-Equal @($seen.Keys -like 'why:*').Count 0; Assert-True (($f.Values -join '|') -notmatch "$ghost|60 minutes|0x0") 'no IDs, no wrong limit, no empty code'
        # Event by event, like live: nothing before the red screen, and then one line, whichever events came together.
        $seen = @{}; $all = $script:shell; $got = @(foreach ($n in 1..$all.Count) { $script:shell = @($all[0..($n - 1)]); foreach ($x in $script:shell) { $x.TimeUtc = [DateTime]::UtcNow }; $f = & $shellAsk $seen; if (& $redLines $f) { "$n $(& $redLines $f)" } }); Assert-Equal ($got -join '#') "14 $why"
        # Names that only sound like it.
        foreach ($n in "${esp}_GetBlockingValueBitMask_Failed", "${esp}_CheckShowLogsSetting_Failed", "${esp}_CheckWhiteGloveMode_Failed", "${esp}_ESPTimeOutValueRetrieval_Failed", 'CommercialOOBE_WhiteGlove_ShowDiagnosticsHyperlinkPolicy_Failed', 'CommercialOOBE_AutopilotWhiteGloveLanding_ToggleSingleViewVisibilityOn_Failed', "${esp}_ESPTimeOutValue_Applied") { Assert-Equal (Get-TdShellWhat $n) '' $n }
        Assert-Equal (& $redLines (& $shellBad 'Autopilot white glove error' 'QR blob generation error {"number":"80004005"}')) '' 'trouble with something small has the same name'
        # The setup screen of a normal Autopilot, and trouble after the green screen.
        $f = & $shellBad "${esp}_Category_Failed" '{"message":"BootstrapStatus: Category DeviceSetupCategory failed.","errorCode":0}' -Cold; Assert-Equal (& $redLines $f) ''; Assert-Equal $f['screen:DeviceSetupCategory.Status'] 'Setup screen, device setup: FAILED.'
        $script:shell = @(& $shellGood)[0..15] + @(& $shellRed 300)[10]; Assert-Equal (& $redLines (& $shellAsk @{})) ''
        # The clock was set in the middle, so what Windows measured is nonsense. The green screen still counts.
        foreach ($ms in '-3600000', '63072000000', '99999999999999') { $f = & $shellBad 'AutopilotWhiteGlove: QR code result' "{`"Result`":`"Success`",`"ElapsedTimeMilliseconds`":$ms}"; Assert-Equal (@($f.Keys | Where-Object { $_ -match 'took|done' }) -join ',') 'win:pre:done:200' $ms }
    }
    It 'waits a few seconds for the rest of a red screen, and not longer' {
        Mock Read-TdShellEvent $shellMock; $script:EventTold = @{}; $script:EventMark = @{}
        try {
            foreach ($c in @(@(10, 10), @(11, 6))) {          # up to Category_Failed, and up to WhiteGlove_Failed
                $script:ShellHold = 0; $script:ShellDue = @{ For = ''; At = 0 }; $seen = @{}; $script:shell = @(& $shellRed 200 ([DateTime]::UtcNow.AddSeconds(-$(if ($c[0] -eq 10) { 476 } else { 481 }))) $c[0])
                Assert-Equal (& $redLines (& $shellAsk $seen)) '' "$($c[0])"; $left = $script:ShellHold - $script:Clock.Elapsed.TotalSeconds; Assert-True ($left -gt $c[1] - 2 -and $left -le $c[1]) "$left of $($c[1])"; Assert-Equal (Test-TdEventTold -Shell) $false
                $script:ShellHold = 0.001; $script:ShellDue.At = 0; Assert-Equal (Test-TdEventTold -Shell) $true 'nothing came, so it looks by itself'; $script:EventTold = @{}; Assert-Equal (Test-TdEventTold -Shell) $false 'once'
                Assert-Equal (& $redLines (& $shellAsk $seen)) 'Windows says pre-provisioning FAILED (red screen): device setup failed at the apps, 1 of 4 installed.'
                $script:shell += @(& $shellRed 200)[$c[0]..13]; Assert-Equal (& $redLines (& $shellAsk $seen)) '' 'the rest came late'
            }
        } finally { $script:ShellHold = 0; $script:EventTold = @{} }
    }
    It 'counts Retry on the red screen as a new try' {
        Mock Read-TdShellEvent $shellMock; $marks = { param($f) @($f.Keys | Where-Object { $_ -match '^win:pre:(started|again|failed|done)' }) -join ',' }
        # Found later, all together: two red screens and then a green one.
        $script:shell = @(& $shellRed 200) + @(& $shellRed 300 $shellT.AddSeconds(600)) + @(& $shellGood | ForEach-Object { $_.RecordId += 400; $_ }); Assert-Equal (& $marks (& $shellAsk @{})) 'win:pre:started:201,win:pre:failed:211,win:pre:started:301,win:pre:failed:311,win:pre:started:502,win:pre:done:513'
        # Also when only a part starts again, or the result of the first try never came.
        $script:shell = @(& $shellRed 200) + @(& $shellRed 300)[4..13]; Assert-Equal (& $marks (& $shellAsk @{})) 'win:pre:started:201,win:pre:failed:211,win:pre:again:305,win:pre:failed:311' 'only Windows itself can say that pre-provisioning started'
        $script:shell = @(& $shellRed 200 $shellT 11) + @(& $shellRed 300); Assert-Equal (& $marks (& $shellAsk @{})) 'win:pre:started:201,win:pre:failed:211,win:pre:started:301,win:pre:failed:311'
        # The whole way, live: the parts are said again, and what the registry still holds of the first try is not.
        $b = New-Box; $d = NewLogs; $script:DesktopNews = @(); $script:Said = $null; $script:EventMark = @{}; $script:reg = 'FAILED'
        $look = { param($c, $s, $t, $seen) $x = [ordered]@{ 'screen:DeviceSetupCategory.Status' = "Setup screen, device setup: $script:reg." }; $m = Get-TdShellFact $seen; foreach ($k in $m.Keys) { $x[$k] = $m[$k] }; $x }
        $count = { param($What) @(& $info $b | Where-Object { $_ -like "$What*" }).Count }
        try {
            Start-TdSetupRun $b $config; $script:shell = @(& $shellRed 200); Update-TdSetupLog $b $config $d $look; Assert-Equal "$(& $count 'Setup screen, device setup: FAILED')$(& $count 'Windows says pre-provisioning FAILED')" '11'
            $script:shell += @(& $shellRed 300 $shellT.AddSeconds(600) 5); foreach ($n in 1, 2) { Update-TdSetupLog $b $config $d $look }; Assert-Equal "$(& $count 'Pre-provisioning started')$(& $count 'Setup screen, device setup: started')$(& $count 'Setup screen, device setup: FAILED')" '221'
            $script:shell += @(& $shellRed 300 $shellT.AddSeconds(600))[5..13]; foreach ($n in 1, 2) { Update-TdSetupLog $b $config $d $look }; Assert-Equal "$(& $count 'Setup screen, device setup: FAILED')$(& $count 'Windows says pre-provisioning FAILED')" '22'
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
    }
    It 'says why with the other names that are in the setup pages of Windows' {          # not seen in a log yet
        Mock Read-TdShellEvent $shellMock; $say = 'Windows says pre-provisioning FAILED (red screen)'; $s = 'CommercialOOBE_BootstrapStatusCategory_SubcategoryProcessing_Failed'
        $one = { param($Name, $Value, $Id = 300) [pscustomobject]@{ RecordId = $Id; TimeUtc = $shellT; Name = $Name; Value = $Value } }
        $script:shell = @(& $one 'CommercialOOBE_WhiteGlove_TechnicianFlow_FailedDueToNoNetwork' "{`"message`":`"Could not retrieve the profile of $ghost for pat@contoso.example.`",`"errorCode`":2148270083}"); Assert-Equal (& $redLines (& $shellAsk @{})) "${say}: Could not retrieve the profile of *** for *** (error 0x800C0003)."
        $script:shell = @(& $one "${esp}_WhiteGlove_Failed" '{"message":"BootstrapStatus: Exiting page due to White Glove failure.","errorCode":0}'); Assert-Equal (& $redLines (& $shellAsk @{})) "$say."
        $script:shell += & $one 'AutopilotWhiteGlove: QR code result' '{"Result":"Failure","ElapsedTimeMilliseconds":61000}' 301; Assert-Equal (& $redLines (& $shellAsk @{})) "$say after 1 min 1 s."
        $script:shell = @(& $shellRed 200 $shellT 3) + @((& $one 'CommercialOOBE_ESPDevicePreparation_DeviceEnrollment_WhiteGloveMdmEnrollmentError' '{"message":"BootstrapStatus: Device enrollment results: 5, 0x80180014","errorCode":-2145910764}' 301), (& $one $s '{"message":"BootstrapStatus: Subcategory ID = DevicePreparation.MdmEnrollmentSubcategory; state = failed.","errorCode":0}' 302),
            (& $one $s '{"message":"BootstrapStatus: Subcategory ID = DevicePreparation.EspProviderInstallationSubcategory; state = failedFromPreviousSubcategory.","errorCode":0}' 303), (& $one "${esp}_Category_Failed" '{"message":"BootstrapStatus: Category DevicePreparationCategory failed.","errorCode":0}' 304), (& $one "${esp}_Category_Started" '{"message":"BootstrapStatus: Starting category DeviceSetupCategory...","errorCode":0}' 305),
            (& $one "${esp}_Category_Failed" '{"message":"BootstrapStatus: Category DeviceSetupCategory failed.","errorCode":0}' 306), (& $one "${esp}_WhiteGlove_Failed" '{"message":"x","errorCode":0}' 307))
        $f = & $shellAsk @{}; Assert-Equal (& $redLines $f) "${say}: preparing the computer failed at enrolling in Intune (error 0x80180014)."; Assert-Equal @($f.Keys -like 'win:pre:started*').Count 1 'the next part is not a new try'
    }
    It 'gives the code of the step that failed in this try, and never one of another try or another part' {
        Mock Read-TdShellEvent $shellMock; $say = 'Windows says pre-provisioning FAILED (red screen): preparing the computer failed at enrolling in Intune'
        $one = { param([int]$Id, [double]$Sec, $Name, $Text, $More = '"errorCode":0') [pscustomobject]@{ RecordId = $Id; TimeUtc = $shellT.AddSeconds($Sec); Name = $Name; Value = "{`"message`":`"BootstrapStatus: $Text`",$More}" } }
        $try = { param([int]$Id, [double]$Sec, $Code, [int]$Ms, $Part = 'DevicePreparation')
            & $one $Id $Sec 'CommercialOOBE_WhiteGlove_TechnicianFlow_Started' 'x'; & $one ($Id + 1) $Sec "${esp}_Category_Started" 'Starting category DevicePreparationCategory...'
            if ($Code) { & $one ($Id + 2) ($Sec + 80) 'CommercialOOBE_ESPDevicePreparation_DeviceEnrollment_Failed' 'performDeviceEnrollmentAsync failed.' "`"errorCode`":$Code" }
            if ($Part -eq 'DeviceSetup') { & $one ($Id + 3) ($Sec + 81) "${esp}_Category_Success" 'Category DevicePreparationCategory succeeded.' }
            & $one ($Id + 4) ($Sec + 82) 'CommercialOOBE_BootstrapStatusCategory_SubcategoryProcessing_Failed' "Subcategory ID = $Part.$(if ($Part -eq 'DeviceSetup') { 'Apps' } else { 'MdmEnrollment' })Subcategory; state = failed."
            & $one ($Id + 5) ($Sec + 82) "${esp}_Category_Failed" "Category ${Part}Category failed."; & $one ($Id + 6) ($Sec + 87) "${esp}_WhiteGlove_Failed" 'Exiting page due to White Glove failure.'
            [pscustomobject]@{ RecordId = $Id + 7; TimeUtc = $shellT.AddSeconds($Sec + 88); Name = 'AutopilotWhiteGlove: QR code result'; Value = "{`"Result`":`"Failure`",`"ElapsedTimeMilliseconds`":$Ms}" } }
        $first = @(& $try 200 0 '-2147024864' 87400); $again = @(& $try 300 400 '' 2100)
        # One look at a time, with a restart of Touchdown in between, and both tries in one look.
        $script:shell = $first; $seen = @{}; Assert-Equal (& $redLines (& $shellAsk $seen)) "$say (error 0x80070020), after 1 min 27 s."; $script:shell += $again; Assert-Equal (& $redLines (& $shellAsk $seen)) "$say, after 0 min 2 s." 'Retry without a code of its own'
        Assert-Equal (& $redLines (& $shellAsk @{})) "$say (error 0x80070020), after 1 min 27 s.|$say, after 0 min 2 s."
        foreach ($cut in 1..3) { $seen = @{}; $script:shell = @($first[0..$cut]); $a = & $redLines (& $shellAsk $seen); $script:shell = $first; Assert-Equal "$a$(& $redLines (& $shellAsk $seen))" "$say (error 0x80070020), after 1 min 27 s." "read up to $cut first" }
        # Retry without Windows' own start: only the part begins again.
        $script:shell = $first + @($again | Select-Object -Skip 1); Assert-Equal (& $redLines (& $shellAsk @{})) "$say (error 0x80070020), after 1 min 27 s.|$say, after 0 min 2 s."
        $script:shell = @(& $try 200 0 '-2147024864' 87400 DeviceSetup); Assert-Equal (& $redLines (& $shellAsk @{})) 'Windows says pre-provisioning FAILED (red screen): device setup failed at the apps, after 1 min 27 s.' 'enrolling went on, so it was not that'
        $script:shell = @(& $try 200 0 '' 87400); $script:shell = @($script:shell[0..4]) + (& $one 205 83 'CommercialOOBE_ESPDeviceSetup_AppInstallation_Failed' 'x' '"errorCode":-2147024891') + @($script:shell[5..6] | ForEach-Object { $_.RecordId++; $_ }); Assert-Equal (& $redLines (& $shellAsk @{})) "$say, after 1 min 27 s." 'the code of a later part'
        $script:shell = @(& $try 200 0 0 87400); Assert-Equal (& $redLines (& $shellAsk @{})) "$say, after 1 min 27 s." 'no code is no code'
    }
    It 'keeps each code with its own step, and nothing of a part that finished or a try before' {
        Mock Read-TdShellEvent $shellMock; $say = 'Windows says pre-provisioning FAILED (red screen)'; $n = @{ Id = 200 }; $sub = 'CommercialOOBE_BootstrapStatusCategory_SubcategoryProcessing_Failed'
        $one = { param($Name, $Text = 'x', $Code = 0) $n.Id++; [pscustomobject]@{ RecordId = $n.Id; TimeUtc = $shellT.AddSeconds($n.Id); Name = $Name; Value = "{`"message`":`"BootstrapStatus: $Text`",`"errorCode`":$Code}" } }
        $begin = { param($Part = 'DeviceSetup') & $one 'CommercialOOBE_WhiteGlove_TechnicianFlow_Started'; & $one "${esp}_Category_Started" "Starting category ${Part}Category..." }; $step = { param($Name) & $one $sub "Subcategory ID = $Name; state = failed." }
        $code = { param($Name, $Code) & $one "CommercialOOBE_ESP$Name" 'x' $Code }; $end = { param($Part = 'DeviceSetup') if ($Part) { & $one "${esp}_Category_Failed" "Category ${Part}Category failed." }; & $one "${esp}_WhiteGlove_Failed" }; $line = { param($Events) $script:shell = @($Events); & $redLines (& $shellAsk @{}) }
        $count = { $x = & $one 'BootstrapStatus: Monitoring apps from management server failed. Expected 4 items provisioned, but got only 1.'; $x.Value = ''; $x }; $cert = { & $code 'DeviceSetup_CertificatesInstallation_Failed' -2147024891 }; $app = { & $code 'DeviceSetup_ApplicationsInstallation_Failed' -2016345060 }
        # Steps run side by side, so the codes come in any order.
        $want = "${say}: device setup failed at the certificates (error 0x80070005) and the apps (error 0x87D1041C), 1 of 4 installed."
        Assert-Equal (& $line @((& $begin), (& $cert), (& $app), (& $count), (& $step 'DeviceSetup.AppsSubcategory'), (& $step 'DeviceSetup.CertificatesSubcategory'), (& $end) | ForEach-Object { $_ })) $want
        Assert-Equal (& $line @((& $begin), (& $app), (& $step 'DeviceSetup.CertificatesSubcategory'), (& $step 'DeviceSetup.AppsSubcategory'), (& $end) | ForEach-Object { $_ })) "${say}: device setup failed at the certificates and the apps (error 0x87D1041C)."
        Assert-Equal (& $line @((& $begin), (& $app), (& $step 'DeviceSetup.CertificatesSubcategory'), (& $end) | ForEach-Object { $_ })) "${say}: device setup failed at the certificates." 'the apps did not fail as a step'
        foreach ($x in @('DeviceSetup_PoliciesInstallation_Failed', 'DeviceSetup.SecurityPolicies', 'the security policies'), @('DeviceSetup_NetworkProfilesInstallation_Failed', 'DeviceSetup.NetworkConnections', 'the network profiles')) { Assert-Equal (& $line @((& $begin), (& $code $x[0] -2147024891), (& $step "$($x[1])Subcategory"), (& $end) | ForEach-Object { $_ })) "${say}: device setup failed at $($x[2]) (error 0x80070005)." }
        foreach ($x in @('PolicyProvidersInstallation_Failed', 'EspProviderInstallation', 'preparing device management'), @('PolicyProvidersInstallation_TimedOut', 'EspProviderInstallation', 'preparing device management'), @('DeviceEnrollment_WhiteGloveAadJoinError', 'MdmEnrollment', 'enrolling in Intune')) { Assert-Equal (& $line @((& $begin DevicePreparation), (& $code "DevicePreparation_$($x[0])" -2147024891), (& $step "DevicePreparation.$($x[1])Subcategory"), (& $end DevicePreparation) | ForEach-Object { $_ })) "${say}: preparing the computer failed at $($x[2]) (error 0x80070005)." $x[0] }
        # No step known: one code is clear, two are not. The relay needs the colon.
        Assert-Equal (& $line @((& $begin), (& $app), (& $end) | ForEach-Object { $_ })) "${say}: device setup failed (error 0x87D1041C)."; Assert-Equal (& $line @((& $begin), (& $app), (& $cert), (& $end) | ForEach-Object { $_ })) "${say}: device setup failed."
        $took = { $x = & $one 'AutopilotWhiteGlove: QR code result'; $x.Value = '{"Result":"Failure","ElapsedTimeMilliseconds":87400}'; $x }; Assert-Equal (& $line @((& $begin), (& $app), (& $end ''), (& $took) | ForEach-Object { $_ })) "${say}: error 0x87D1041C, after 1 min 27 s."; Assert-Equal (& $line @((& $begin), (& $app), (& $cert), (& $end '') | ForEach-Object { $_ })) "$say."
        # A part that finished after all takes its steps and count along. One that finished after another failed does not.
        $done = { & $one "${esp}_Category_Success" 'Category DevicePreparationCategory succeeded.' }
        Assert-Equal (& $line @((& $begin DevicePreparation), (& $code 'DevicePreparation_DeviceEnrollment_Failed' -2147024864), (& $step 'DevicePreparation.MdmEnrollmentSubcategory'), (& $count), (& $done), (& $cert), (& $step 'DeviceSetup.CertificatesSubcategory'), (& $end) | ForEach-Object { $_ })) "${say}: device setup failed at the certificates (error 0x80070005)."
        $a = @((& $begin), (& $cert), (& $step 'DeviceSetup.CertificatesSubcategory'), (& $end) | ForEach-Object { $_ }); Assert-Equal (& $line (@($a[0..4]) + (& $done) + (& $one "${esp}_WhiteGlove_Failed"))) "${say}: device setup failed at the certificates (error 0x80070005)."
        # Windows starts again without a red screen in between, after a restart for one.
        Assert-Equal (& $line @((& $begin), (& $app), (& $step 'DeviceSetup.AppsSubcategory'), (& $count), (& $begin), (& $step 'DeviceSetup.CertificatesSubcategory'), (& $end) | ForEach-Object { $_ })) "${say}: device setup failed at the certificates."
        # The same start read twice loses nothing, and is no new try. Also when Touchdown was restarted in between.
        $a = @((& $begin), (& $app), (& $step 'DeviceSetup.AppsSubcategory'), (& $end) | ForEach-Object { $_ }); $script:shell = @($a[0..3]); $seen = @{}; [void](& $shellAsk $seen); $back = @{}; ($seen | ConvertTo-Json -Depth 5 | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $back[$_.Name] = $_.Value }
        $b = $a[0].PSObject.Copy(); Mock Read-TdShellEvent { [pscustomobject]@{ Last = 999; Events = $script:again } }; $script:again = @($b) + $a[4..5]; $f = & $shellAsk $back; Assert-Equal (& $redLines $f) "${say}: device setup failed at the apps (error 0x87D1041C)."; Assert-Equal @($f.Keys -like 'win:pre:started*').Count 0
        $script:again = @($b); $f = & $shellAsk $back; Assert-Equal "$($f.Count) $($back['shellstate'])" '0 failed' 'not after the red screen either'
    }
    It 'says once when the log of Windows cannot be read, and keeps its marks for itself' {
        $t = [DateTime]::UtcNow.ToString('o'); $win = '11111111-1111-4111-8111-111111111111'
        Mock Read-TdShellEvent { throw 'no' }; $f = Get-TdShellFact @{}; Assert-Equal ($f.Keys -join ',') 'win:pre:unread'; Assert-True ($f['win:pre:unread'] -match 'could NOT be read')
        Assert-Equal (Get-TdShellFact @{} @('System')).Count 0 'nothing new in that log'
        # The window of the person cannot pretend to be Windows.
        $n = ConvertFrom-TdDrop (@{ schema = 1; runId = $win; startedUtc = $t; timeUtc = $t; type = 'info'; itemId = 'win:pre:done'; detail = 'x' } | ConvertTo-Json) $config; Assert-Equal "$($n.type)|$($n.itemId)|$($n.detail)" 'info||x'
        # No room left for a wordy log, and still room for these.
        $run = [pscustomobject]@{ seq = $script:MaxEventsPerRun + 5; result = ''; checks = [pscustomobject]@{} }; Mock Test-TdStillCounts { $true }
        foreach ($i in '', 'win:pre:done') { Assert-Equal ([bool](Step-TdRun $config $run ([pscustomobject]@{ type = 'info'; timeUtc = $t; itemId = $i; status = ''; detail = 'x' }))) ([bool]$i) "room for $i" }
    }
    It 'says a line about pre-provisioning after a power cut between the queue and the save, and never twice' {
        Mock Read-TdShellEvent $shellMock; $look = { param($c, $s, $t, $seen) Get-TdShellFact $seen }; $real = ${function:Save-TdSafely}
        $b = New-Box; $d = NewLogs; $script:DesktopNews = @(); $script:Said = $null; $script:EventMark = @{}; $file = Join-Path (Split-Path $b.Runs) 'said.json'
        try {
            Start-TdSetupRun $b $config; $script:shell = @(& $shellGood)[0..10]; Update-TdSetupLog $b $config $d $look; $script:shell = @(& $shellGood)
            # The file was written as .tmp, and the power went before it took the place of the old one. Once with the old one still there, and once without.
            & { function Save-TdSafely { param([string]$Path, [string]$Text, [switch]$Quick) if ($Path -eq $file) { [IO.File]::WriteAllText("$Path.tmp", $Text); [IO.File]::Delete($Path); throw 'power cut' }; & $real $Path $Text -Quick:$Quick }; try { Update-TdSetupLog $b $config $d $look } catch { } }
            $script:Said = $null; $script:EventMark = @{}; foreach ($n in 1, 2) { Update-TdSetupLog $b $config $d $look }
            $ids = @(& $queued $b | Where-Object itemId | ForEach-Object itemId); Assert-Equal ($ids -join ',') 'win:pre:started,win:pre:done,win:pre:took,win:pre:resealed'; Assert-True (Test-Path $file)
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
    }
    It 'takes in events from six hours before the first look, whatever the clock said' {
        $e = { param($Record, $Hours) [pscustomobject]@{ RecordId = [long]$Record; TimeUtc = $troubleT.AddHours($Hours) } }; $ids = { param($x) @($x | ForEach-Object RecordId) -join ',' }; $seen = $troubleT
        # Installed now, by a wrong clock: the day before still counts. Installed 6 days ago: all of it since then.
        $unix = { param($At) [long]($At - (New-Object DateTime 1970, 1, 1, 0, 0, 0, ([DateTimeKind]::Utc))).TotalSeconds }
        Assert-Equal ([Math]::Round(($seen - (Get-TdSetupStart $seen (& $unix $seen))).TotalHours)) 28; Assert-Equal ([Math]::Round(($seen - (Get-TdSetupStart $seen (& $unix $seen.AddDays(-6)))).TotalDays)) 7; Assert-Equal ([Math]::Round(($seen - (Get-TdSetupStart $seen 'x')).TotalHours)) 28
        $from = Get-TdSetupStart $seen (& $unix $seen); Assert-Equal (& $ids (Select-TdFromStart @((& $e 3 -6), (& $e 2 -6.1), (& $e 1 -300)) $from)) '2,3' 'six hours before, and not what was there before the setup'
        Assert-Equal (& $ids (Select-TdFromStart @((& $e 2 -6), (& $e 3 -200), (& $e 4 0)) $from)) '2,3,4' 'a clock that was set back hides nothing'; Assert-Equal (& $ids (Select-TdFromStart @((& $e 1 -900), (& $e 2 -899)) $from)) '1,2' 'the clock was wrong all the time'
        # What the setup screens wrote has no limit at all.
        Mock Read-TdShellEvent $shellMock; $script:shell = @(& $shellGood | ForEach-Object { $_.TimeUtc = $_.TimeUtc.AddDays(-30); $_ }); $script:FactTime = @{}; $f = Get-TdShellFact @{}; Assert-Equal (@($f.Keys -match '^win:pre:(started|done|resealed)') -join ',') 'win:pre:started:102,win:pre:done:113,win:pre:resealed:118'
    }
    It 'sends every line once and in order, with a pause between reports, also when the relay fails now and then' {
        # The real loop, in its own program. Everything that would touch this computer is taken out.
        $web = New-Web; $h = New-Home $web.Url; $box = $h.Root; $d = "$box\ime"; [void](New-Item -ItemType Directory $d); Copy-Item "$root\Client\*.ps1" $box; $web.Reply['/events'] = @{ Code = 200 }
        $x = [IO.File]::ReadAllText("$box\Send-Touchdown.ps1"); $at = '. "$PSScriptRoot\Touchdown.SetupLog.ps1"'; Assert-True $x.Contains($at)
        [IO.File]::WriteAllText("$box\Send-Touchdown.ps1", $x.Replace($at, "$at; $('$script:ImeLogFolder = "$PSScriptRoot\ime"; function Start-ScheduledTask { }; function Enable-ScheduledTask { }; function Save-TdProblem { }; function Set-ItemProperty { }; function Write-TdEventLog { }; function Get-TdDeviceCertificate { }')"))
        $p = Start-Process "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$box\Send-Touchdown.ps1`" -NoCleanup" -PassThru -WindowStyle Hidden
        try {
            $got = { @($web.Seen.ToArray() | Where-Object Path -eq '/events' | ForEach-Object { $_.Body | ConvertFrom-Json }) }; $wait = { param($Until, $Max) $w = [Diagnostics.Stopwatch]::StartNew(); while ($w.Elapsed.TotalSeconds -lt $Max -and -not (& $Until)) { Start-Sleep -Milliseconds 200 }; $w.Elapsed.TotalSeconds }
            [void](& $wait { Test-Path "$box\Private\said.json" } 60); [void](& $wait { (& $got).Count } 60); Assert-True ((& $got).Count -gt 0) 'it never reported'
            foreach ($n in 1..12) { [IO.File]::AppendAllText("$d\AppWorkload.log", (Line (& $go (& $id $n)))); if ($n -eq 5) { $web.Reply['/events'] = @{ Code = 503 } }; if ($n -eq 9) { $web.Reply['/events'] = @{ Code = 200 } }; Start-Sleep -Milliseconds 700 }
            [void](& $wait { "$((& $got)[-1].events | ForEach-Object detail)" -match 'App 1000000c' } 60); Start-Sleep 3
            $all = & $got; $lines = @{}; foreach ($e in $all | ForEach-Object { $_.events }) { if ($lines[[int]$e.seq]) { Assert-Equal $lines[[int]$e.seq] $e.detail 'a number never changes its line' }; $lines[[int]$e.seq] = $e.detail }
            $mine = @($lines.Keys | Sort-Object | ForEach-Object { $lines[$_] } | Where-Object { $_ -match '^App (1000000\w) is downloading' } | ForEach-Object { $Matches[1] }); Assert-Equal ($mine -join ',') ((1..12 | ForEach-Object { (& $id $_).Substring(0, 8) }) -join ',')
            Assert-Equal @($lines.Keys | Sort-Object)[-1] $lines.Count 'no number is missing'
            # What was there before Touchdown started can be too much for one report. Only right after a full report the next one may come sooner: 25 lines, or no room for one more.
            $r = @($all | Where-Object { $_.events.Count }); $t = @($r | ForEach-Object { ([DateTimeOffset]$_.sentUtc).UtcDateTime }); for ($i = 1; $i -lt $t.Count; $i++) { $full = $r[$i - 1].events.Count -ge 25 -or ($r[$i - 1] | ConvertTo-Json -Compress -Depth 6).Length + ($r[$i].events[0] | ConvertTo-Json -Compress -Depth 6).Length -gt $script:MaxReport; Assert-True ($full -or ($t[$i] - $t[$i - 1]).TotalSeconds -gt 1.8) "reports $($i - 1) and $i are too close" }
        } finally { if (-not $p.HasExited) { $p.Kill(); [void]$p.WaitForExit(5000) }; Stop-Web $web; Remove-Item $box -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'The online checklist' {
    $h = New-Home; $built = Read-TdConfig "$($h.Root)\touchdown.json"; $good = Get-Content $testList -Raw
    # Takes the good checklist, lets the test change it, and gives back what is wrong with it.
    function script:Problems { param([scriptblock]$Change, [string]$Text) if ($Change) { $c = ConvertFrom-Json -InputObject $good; . $Change; $Text = $c | ConvertTo-Json -Depth 20 }; $x = ConvertFrom-TdChecklist $Text $built $h.Root; if (-not $x.Config -and -not $x.Problems.Count) { throw 'refused without a reason' }; $x.Problems -join ' ' }
    function script:Refused { param([string]$Like, [scriptblock]$Change) $p = Problems $Change; if ($p -notmatch $Like) { throw "Wanted a problem like '$Like' for {$Change} but got '$p'" } }
    It 'is checked against the same schema that builds the package' {
        Assert-Equal (Get-FileHash "$root\Client\touchdown.schema.json").Hash (Get-FileHash "$root\touchdown.schema.json").Hash 'copy touchdown.schema.json into Client again'
        foreach ($f in "$root\touchdown.json", $testList, "$PSScriptRoot\checklist.json") { $t = Get-Content $f -Raw; $b = ConvertFrom-Json -InputObject $t; Assert-Equal (@((ConvertFrom-TdChecklist $t $b $h.Root).Problems) -join ' ') '' $f }
    }
    It 'takes words, links, timing and new apps, but never the relay address or version' {
        $c = ConvertFrom-Json -InputObject $good; $c.relayUrl = 'https://evil.example'; $c.version = '9.9.9'; $c.brand.title = 'New title'; $c.timing.overdueMinutes = 90
        $c | Add-Member messages ([pscustomobject]@{ declined = [pscustomobject]@{ title = 'x'; body = '{user}' } })
        $c.items += '{"id":"new-app","name":"New","required":false,"check":{"type":"file","path":"%ProgramFiles%\\New\\new.exe"},"fix":{"label":"Get it","open":["https://contoso.com/new?a=1"]}}' | ConvertFrom-Json
        $x = ConvertFrom-TdChecklist ($c | ConvertTo-Json -Depth 20) $built $h.Root
        Assert-Equal ($x.Problems -join ' ') ''; Assert-Equal $x.Config.relayUrl 'http://localhost:1'; Assert-Equal $x.Config.version $built.version; Assert-Equal $x.Version '9.9.9'
        Assert-Equal $x.Config.brand.title 'New title'; Assert-Equal $x.Config.items[-1].id 'new-app'
        $c.relayUrl = 7; Assert-True ([bool](ConvertFrom-TdChecklist ($c | ConvertTo-Json -Depth 20) $built $h.Root).Config) 'a broken relay address is ignored too'
    }
    It 'takes a logo, an icon, a theme and words, and refuses bad ones' {
        $png = 'data:image/png;base64,iVBORw0KGgo='
        Assert-Equal (Problems { foreach ($n in 'logo', 'logoDark', 'icon') { $c.brand | Add-Member $n $png }; $c.brand | Add-Member theme 'dark'; $c | Add-Member words ([pscustomobject]@{ accept = 'I agree'; reasonAsk = 'Tell us why, in {n} characters.'; declineText = 'w' * 200 }) }) ''
        foreach ($t in 'auto', 'light') { Assert-Equal (Problems { $c.brand | Add-Member theme $t }) '' }; Assert-Equal (Problems { $c.brand | Add-Member logo ('data:image/png;base64,' + 'A' * 39978) }) '' 'the longest one'
        foreach ($bad in 'https://contoso.example/logo.png', 'C:\logo.png', 'data:image/svg+xml;base64,AAAA', 'DATA:image/png;base64,AAAA', 'data:image/png;base64,', 'data:image/png;base64,AA=A', 'data:image/png;base64,AAAA===', 'data:image/png;base64,A A', '') { foreach ($n in 'logo', 'logoDark', 'icon') { Refused "brand, $n`: not written the right way" { $c.brand | Add-Member $n $bad } } }
        Refused 'brand, icon: too long' { $c.brand | Add-Member icon ('data:image/png;base64,' + 'A' * 39979) }; Refused 'hidden characters' { $c.brand | Add-Member logo "$png`n" }; Refused 'brand, logo: this should be text' { $c.brand | Add-Member logo 7 }
        foreach ($bad in 'Dark', 'contrast', '', $true) { Refused 'brand, theme: must be one of auto, light, dark' { $c.brand | Add-Member theme $bad } }
        Refused 'words: this should be a group' { $c | Add-Member words 'x' }; Refused 'words, warning: Touchdown does not know this setting' { $c | Add-Member words ([pscustomobject]@{ warning = 'x' }) }; Refused 'words, Accept: Touchdown does not know' { $c | Add-Member words ([pscustomobject]@{ Accept = 'x' }) }
        Refused 'words, close: this is empty' { $c | Add-Member words ([pscustomobject]@{ close = '' }) }; Refused 'words, close: too long, 200' { $c | Add-Member words ([pscustomobject]@{ close = 'x' * 201 }) }; Refused 'words, close: this should be text' { $c | Add-Member words ([pscustomobject]@{ close = 5 }) }; Refused 'hidden characters' { $c | Add-Member words ([pscustomobject]@{ close = "a`nb" }) }
    }
    It 'cannot open a program, a Store app or anything with arguments that is not built in' {
        $fix = { param($o, $a) $f = [pscustomobject]@{ label = 'Open'; open = @($o) }; if ($a) { $f | Add-Member arguments $a }; $f }
        foreach ($bad in 'C:\Windows\System32\cmd.exe', '%WINDIR%\System32\WindowsPowerShell\v1.0\powershell.exe', '\\evil\share\x.exe', 'shell:AppsFolder\Microsoft.WindowsTerminal_8wekyb3d8bbwe!App', 'shell:Startup', 'ms-settings:privacy',
            'file:///C:/x.exe', 'http://contoso.com', 'https:\\evil', 'https://user:pw@contoso.com', 'https://', 'https://contoso.com/a b', 'HTTPS://contoso.com" calc', 'javascript:alert(1)', 'search-ms:query=x', 'SHELL:AppsFolder\Microsoft.CompanyPortal_8wekyb3d8bbwe!App') {
            Refused 'built-in checklist does not open' { $c.items[0] | Add-Member fix (& $fix $bad) }
        }
        Refused 'does not open' { $c.items[1].fix.open = @('https://contoso.com', 'calc.exe'); $c.items[1].PSObject.Properties.Remove('autoOpen') }
        Refused 'does not open' { $c.items[1].fix | Add-Member arguments '-x' }                          # built in, but without arguments
        Refused 'does not open' { $c.items[0] | Add-Member fix (& $fix 'https://contoso.com' '-x') }
        Assert-Equal (Problems { $c.items[0] | Add-Member fix (& $fix 'https://contoso.com') }) ''
        # The other way round: built in with arguments, online without or with others.
        $was = $built.items[1].fix; $built.items[1].fix = & $fix 'C:\Tools\a.exe' '-quiet'
        try {
            foreach ($i in $built.items) { $i.PSObject.Properties.Remove('autoOpen') }
            $try = { param($a) Problems { $c.items[1].PSObject.Properties.Remove('autoOpen'); $c.items[1].fix = & $fix 'C:\Tools\a.exe' $a } }
            Assert-Equal (& $try '-quiet') ''; Assert-True ((& $try '') -match 'does not open'); Assert-True ((& $try '-QUIET') -match 'does not open'); Assert-True ((& $try '-quiet -x') -match 'does not open')
        } finally { $script:built = Read-TdConfig "$($h.Root)\touchdown.json"; Set-Variable built $script:built -Scope 1 }
    }
    It 'cannot make anything open by itself, or start a task, that is not built in' {
        $built = Read-TdConfig "$($h.Root)\touchdown.json"
        Assert-Equal (Problems { }) ''
        Refused 'open by itself' { $c.items[1].autoOpen = 'Microsoft.WindowsTerminal' }
        Refused 'open by itself' { $c.items[1].fix.open = @('https://contoso.com') }                      # the same app, now with another button
        Refused 'open by itself' { $c.items[0] | Add-Member fix ([pscustomobject]@{ label = 'x'; open = @('https://contoso.com') }); $c.items[0] | Add-Member autoOpen 'Microsoft.CompanyPortal' }
        Refused 'no button' { $c.items[0] | Add-Member autoOpen 'Microsoft.CompanyPortal' }
        foreach ($t in 'Evil', '..\Microsoft\Windows\x', 'Autopilot - Disable Do Not Disturb Once2', 'autopilot - disable do not disturb once', '*') { Refused 'not in the built-in' { $c.startTasks = @($t) } }
        Assert-Equal (Problems { $c.PSObject.Properties.Remove('startTasks') }) ''
    }
    It 'cannot lock the window or sign people out unless the built-in checklist does' {
        $built = Read-TdConfig "$($h.Root)\touchdown.json"; $shipped = Read-TdConfig "$root\touchdown.json"; Assert-Equal "$($shipped.accept.mustAnswer)|$($shipped.accept.signOutOnDecline)" 'True|True' 'both on in the one we ship: the owner wants an answer, and a sign-out when somebody declines'
        foreach ($n in 'mustAnswer', 'signOutOnDecline') {
            $on = { param($v) $c.accept | Add-Member allowDecline $true -Force; $c.accept | Add-Member $n $v -Force }
            foreach ($off in $false, $null) {
                $built.accept.PSObject.Properties.Remove($n); if ($null -ne $off) { $built.accept | Add-Member $n $off }
                Refused "$n\) cannot be turned on here.*touchdown\.json, build the package again" { & $on $true }; Assert-Equal (Problems { & $on $false }) '' 'off is fine'
            }
            $built.accept | Add-Member $n $true -Force; Assert-Equal (Problems { & $on $true }) ''; Assert-Equal (Problems { & $on $false }) '' 'turning it off is always fine'
        }
        $built.PSObject.Properties.Remove('accept'); Refused 'mustAnswer' { $c.accept | Add-Member mustAnswer $true -Force }
    }
    It 'adds links only to the sites the built-in checklist names' {
        $built = Read-TdConfig "$($h.Root)\touchdown.json"; $button = { param($u) $c.items[0] | Add-Member fix ([pscustomobject]@{ label = 'Go'; open = @($u) }) -Force }
        Assert-Equal (Problems { & $button 'https://anywhere.example/x' }) '' 'no list: every https site, as before'
        $built | Add-Member linkSites @('contoso.com'); $built.brand | Add-Member ticketUrl 'https://help.fabrikam.example/new' -Force
        Assert-Equal (Problems { $c.brand | Add-Member ticketUrl 'https://help.fabrikam.example/new' -Force; $c.accept = $built.accept }) '' 'what is built in is always fine'
        $fine = { $c.accept = $built.accept; $c.brand.PSObject.Properties.Remove('ticketUrl') }
        foreach ($u in 'https://contoso.com/a', 'https://HELP.Contoso.com/a', 'https://a.b.contoso.com:8443/') { Assert-Equal (Problems { . $fine; & $button $u }) '' $u }
        foreach ($u in 'https://evil.example/contoso.com', 'https://contoso.com.evil.example', 'https://evilcontoso.com', 'https://help.fabrikam.example/other') {
            Refused "The button of '.*' goes to .*allows only links to contoso\.com" { . $fine; & $button $u }; Refused 'The help desk link goes to' { . $fine; $c.brand | Add-Member ticketUrl $u -Force }
            Refused 'The policy link goes to' { . $fine; $c.accept = [pscustomobject]@{ mode = 'link'; text = 'x'; linkUrl = $u } }
        }
        # A name with a letter of another alphabet that looks the same, or that becomes a plain one, or a letter nobody sees.
        foreach ($n in "c$([char]0x043E)ntoso.com", "contos$([char]0x043E).contoso.com", "contoso$([char]0x3002)com", "con$([char]0x200D)toso.com", "x$([char]0x212A).contoso.com") { Assert-True (-not (Test-TdWebLink "https://$n/a")) $n; Assert-True (-not (Test-TdLinkSite "https://$n/a" 'contoso.com')) $n; Refused 'not written the right way|goes to|Only https links' { . $fine; $c.brand | Add-Member ticketUrl "https://$n/a" -Force } }
        foreach ($u in 'https://xn--contso-dua.com/a', 'https://contoso.com', 'https://contoso.com?x=1', "https://contoso.com/$([char]0xFC)ber") { Assert-True (Test-TdWebLink $u) $u }; foreach ($u in 'https://a@contoso.com/', 'https://contoso.com\.evil.example/', 'https://contoso.com:x/') { Assert-True (-not (Test-TdWebLink $u)) $u }
        Refused 'evil' { . $fine; $c | Add-Member linkSites @('evil.example'); & $button 'https://evil.example/x' }          # its own list does not count
        $x = ConvertFrom-Json -InputObject $good; $x.accept = $built.accept; $x.brand.PSObject.Properties.Remove('ticketUrl'); $x | Add-Member linkSites 7; $x = ConvertFrom-TdChecklist ($x | ConvertTo-Json -Depth 20) $built $h.Root; Assert-Equal "$($x.Problems)|$($x.Config.linkSites)" '|contoso.com'
    }
    It 'cannot run a check script that is not installed' {
        Assert-Equal (Problems { $c.items[0].check = [pscustomobject]@{ type = 'script'; file = 'vpn.ps1' } }) ''
        foreach ($f in 'other.ps1') { Refused 'not in Client' { $c.items[0].check = [pscustomobject]@{ type = 'script'; file = $f } } }
        foreach ($f in '..\..\x.ps1', 'C:\x.ps1', '\\evil\x.ps1', 'vpn.ps1:x', 'vpn.ps1; calc', 'vpn.exe') { Refused 'number 1, check' { $c.items[0].check = [pscustomobject]@{ type = 'script'; file = $f } } }
    }
    It 'cannot point file, registry or web fields somewhere unsafe' {
        foreach ($p in '\\evil\share\x.exe', '//evil/share/x', '\\?\C:\x', '\\.\pipe\x', 'C:\a\..\b', '%TEMP%\x', '%USERDOMAIN%\x', 'C:x', 'C:\x:stream', '%ProgramFiles%\\evil\x', 'relative\x', 'C:\a*') { Refused 'own drives' { $c.items[0].check = [pscustomobject]@{ type = 'file'; path = $p } } }
        foreach ($p in 'C:\Program Files\A\a.exe', '%ProgramFiles(x86)%\A\a.exe') { Assert-Equal (Problems { $c.items[0].check = [pscustomobject]@{ type = 'file'; path = $p } }) '' $p }
        foreach ($p in 'C:\x', 'HKCR:\x', 'Cert:\x', 'Microsoft.PowerShell.Core\FileSystem::\\evil\x') { Refused 'number 1, check' { $c.items[0].check = [pscustomobject]@{ type = 'registry'; path = $p } } }
        foreach ($p in 'HKLM:\..\x', 'HKLM:\SOFTWARE\*', 'HKLM:\\evil\x') { Refused 'registry path' { $c.items[0].check = [pscustomobject]@{ type = 'registry'; path = $p } } }
        foreach ($u in 'http://x.com', 'file://x', 'javascript:x') { Refused 'ticketUrl' { $c.brand.ticketUrl = $u } }
        foreach ($u in 'https://a@b.com', 'https://x" calc', 'https://\\evil') { Refused 'web link' { $c.brand.ticketUrl = $u } }
        Refused 'web link' { $c.accept = [pscustomobject]@{ mode = 'link'; text = 'x'; linkUrl = 'https://a:b@c.com' } }
    }
    It 'refuses anything invalid, misspelled, oversized or hidden' {
        foreach ($t in '', 'junk', '[]', '"x"', 'null', '{', '{}', ($good + '}')) { Assert-True ((Problems -Text $t).Length -gt 5) "took '$t'" }
        Assert-True ((Problems -Text (' ' * 300KB)) -match 'too big')
        Refused 'does not know' { $c | Add-Member surprise 1 }; Refused 'does not know' { $c.items[0] | Add-Member run 'calc' }; Refused 'does not know' { $c.items[0].check | Add-Member path 'x' }
        Refused "'items' is missing" { $x = $c.items; $c.PSObject.Properties.Remove('items'); $c | Add-Member Items $x }
        Refused 'number' { $c.timing.checkSeconds = '5' }; Refused 'at least 2' { $c.timing.checkSeconds = 0 }; Refused 'at most' { $c.timing.giveUpHours = 99999 }; Refused 'number' { $c.timing.checkSeconds = 2.5 }
        Refused 'at most' { $c.items = @(1..31 | ForEach-Object { [pscustomobject]@{ id = "i$_"; name = 'x'; required = $true; check = [pscustomobject]@{ type = 'onedrive' } } }) }
        Refused 'must be required' { foreach ($i in $c.items) { $i.required = $false } }; Refused 'share the id' { $c.items[1].id = $c.items[0].id }
        foreach ($n in 'psobject', 'equals', 'gettype') { Refused 'cannot be used' { $c.items[0].id = $n } }
        Refused 'too long' { $c.accept.text = 'x' * 20001 }; Refused 'too long' { $c.accept.mode = 'link'; $c.accept.text = 'x' * 201 }; Refused "'linkUrl' is missing" { $c.accept.mode = 'link'; $c.accept.text = 'x'; $c.accept.PSObject.Properties.Remove('linkUrl') }
        Refused 'one of text, link' { $c.accept.mode = 'Text' }; Refused 'true or false' { $c.accept.allowDecline = 'yes' }; Refused 'number' { $c.accept.declineReasonMin = '20' }; Refused 'at most' { $c.accept.declineReasonMin = 201 }; Refused 'hidden' { $c.items[0].name = "a`nb" }; Refused 'hidden' { $c.accept.text = "a$([char]0)b" }
        Refused 'not allowed' { $c | Add-Member messages ([pscustomobject]@{ hello = [pscustomobject]@{ title = 'x' } }) }
        Refused 'one of the kinds' { $c.items[0].check.type = 'onedriv' }
        # The backup setting of the OneDrive check: on, off or left out, and nothing else.
        foreach ($b in $true, $false) { Assert-Equal (Problems { $c.items[0].check = [pscustomobject]@{ type = 'onedrive'; backup = $b } }) '' }; Assert-Equal (Problems { $c.items[0].check = [pscustomobject]@{ type = 'onedrive' } }) '' 'an older checklist'
        foreach ($b in 'true', 1) { Refused 'true or false' { $c.items[0].check = [pscustomobject]@{ type = 'onedrive'; backup = $b } } }
        Refused 'does not know' { $c.items[0].check = [pscustomobject]@{ type = 'onedrive'; folder = 'C:\x' } }; Refused 'does not know' { $c.items[0].check = [pscustomobject]@{ type = 'service'; name = 'x'; backup = $true } }
    }
    It 'takes only plain program and service names' {
        foreach ($n in '[', '*', 'Company*', 'a?', 'a/b', '..\x', "a`"b", ('x' * 101)) { Refused 'waitForProcess' { $c.timing.waitForProcess = $n }; foreach ($t in 'process', 'service') { Refused 'number 1, check' { $c.items[0].check = [pscustomobject]@{ type = $t; name = $n } } } }
        foreach ($n in 'CompanyPortal', 'ms-teams', 'MSSQL$SQLEXPRESS', 'My App 2.0') { Assert-Equal (Problems { $c.timing.waitForProcess = $n; $c.items[0].check = [pscustomobject]@{ type = 'service'; name = $n } }) '' $n }
        Assert-Equal (Problems { $c.timing.waitForProcess = '' }) ''; Assert-Equal (Problems { $c.items[0].check = [pscustomobject]@{ type = 'appx'; name = 'Microsoft.*' } }) '' 'a Store app may still be a pattern'
        Assert-Equal (Problems { $c.items[0].check = [pscustomobject]@{ type = 'app'; name = 'x'; minVersion = '16' } }) ''
    }
    It 'is checked quickly' { $t = (Measure-Command { [void](ConvertFrom-TdChecklist $good $built $h.Root) }).TotalSeconds; Assert-True ($t -lt 2) "took $t seconds" }
    It 'is not taken from a file an ordinary person made, or changed into something bad' {
        $f = "$($h.Root)\touchdown.online.json"; $c = ConvertFrom-Json -InputObject $good; $c.brand.title = 'Planted'; [IO.File]::WriteAllText($f, ($c | ConvertTo-Json -Depth 20))
        $who = (Get-Item $f).GetAccessControl().GetOwner([Security.Principal.SecurityIdentifier]).Value
        Assert-Equal (Get-TdActiveConfig $h.Root @('S-1-5-18')).brand.title $built.brand.title 'only SYSTEM may write it'
        Assert-Equal (Get-TdActiveConfig $h.Root @($who)).brand.title 'Planted'
        $c.startTasks = @('Evil'); [IO.File]::WriteAllText($f, ($c | ConvertTo-Json -Depth 20)); Assert-Equal (Get-TdActiveConfig $h.Root @($who)).brand.title $built.brand.title 'checked again when it is read'
        [IO.File]::WriteAllText($f, 'x' * 1MB); Assert-Equal (Get-TdActiveConfig $h.Root @($who)).brand.title $built.brand.title
        Assert-Equal ($script:SafeOwners -join ',') 'S-1-5-18,S-1-5-32-544'; Remove-Item $f
    }
    Remove-Item $h.Root -Recurse -Force
}

Describe 'Getting the online checklist' {
    $web = New-Web; $h = New-Home $web.Url; $built = Read-TdConfig "$($h.Root)\touchdown.json"; $f = "$($h.Root)\touchdown.online.json"
    $c = Get-Content $testList -Raw | ConvertFrom-Json; $c.version = '2.0.0'; $c.brand.title = 'From Azure'; $c | Add-Member messages ([pscustomobject]@{ failed = [pscustomobject]@{ body = 'IT only' } })
    $serve = { param($Tag, $Body, $Code = 200) $web.Reply['/api/config'] = @{ Code = $Code; Body = $Body; ETag = $Tag; Type = 'application/json' } }
    $get = { Update-TdOnlineChecklist $h $built $null $owners }
    try {
        It 'uses the built-in one when nothing is uploaded, or the relay is away' {
            $x = & $get; Assert-Equal $x.Ok $true; Assert-Equal "$($x.Config)$($x.Say)" ''; Assert-Equal (($web.Seen | ForEach-Object Path) -join ',') '/api/config,/config' 'both addresses are tried'
            $away = Read-TdConfig "$($h.Root)\touchdown.json"; $away.relayUrl = 'http://localhost:1'; $x = Update-TdOnlineChecklist $h $away $null $owners; Assert-Equal $x.Ok $false; Assert-True ([bool]$script:LastConfigError)
            Assert-True (-not (Test-Path $f))
        }
        It 'keeps a good one, and asks only for changes after that' {
            & $serve '"v1"' ($c | ConvertTo-Json -Depth 20); $x = & $get
            Assert-Equal $x.Say 'Using the online checklist, version 2.0.0.'; Assert-Equal $x.Config.brand.title 'From Azure'; Assert-Equal (Get-TdActiveConfig $h.Root $owners).brand.title 'From Azure'
            $kept = Get-Content $f -Raw; Assert-True ($kept -notmatch 'IT only|relayUrl') 'message wording is not left where everyone can read it'
            $x = & $get; Assert-Equal "$($x.Ok)$($x.Config)$($x.Say)" 'True'; Assert-Equal $web.Seen[-1].Tag '"v1"'
        }
        It 'keeps the last good one when the next is bad, too big, moved or gone, and says so once' {
            $evil = $c | ConvertTo-Json -Depth 20 | ConvertFrom-Json; $evil.startTasks = @('Evil')
            & $serve '"v2"' ($evil | ConvertTo-Json -Depth 20); $x = & $get; Assert-True ($x.Say -match 'NOT used.*Evil') $x.Say; Assert-Equal "$($x.Config)" ''
            Assert-Equal (& $get).Say ''; Assert-Equal $web.Seen[-1].Tag '"v2"' 'a bad one is not downloaded again and again'
            & $serve '"v3"' ('{"x":"' + ('y' * 400KB) + '"}'); Assert-True ((& $get).Say -match 'too big')
            & $serve '"v4"' ([byte[]](0x7B, 0xFF, 0xFE, 0x7D)); Assert-True ((& $get).Say -match 'UTF-8')
            $web.Reply['/api/config'] = @{ Code = 302; Location = "$($web.Url)/other" }; $web.Reply['/other'] = @{ Code = 200; Body = ($c | ConvertTo-Json -Depth 20) }
            Assert-Equal (& $get).Ok $false; Assert-True (@($web.Seen | ForEach-Object Path) -notcontains '/other') 'never sent somewhere else'
            foreach ($code in 401, 500) { & $serve '' 'x' $code; Assert-Equal (& $get).Ok $false }; $web.Reply.Clear(); Assert-Equal (& $get).Ok $true
            Assert-Equal (Get-TdActiveConfig $h.Root $owners).brand.title 'From Azure'
        }
        It 'throws away a kept copy that was changed, and gets a fresh one' {
            & $serve '"v1"' ($c | ConvertTo-Json -Depth 20); [void](& $get); [IO.File]::WriteAllText($f, (Get-Content $f -Raw).Replace('From Azure', 'Changed'))
            $x = & $get; Assert-Equal $web.Seen[-1].Tag ''; Assert-Equal $x.Config.brand.title 'From Azure'; Assert-Equal (Get-TdActiveConfig $h.Root $owners).brand.title 'From Azure'
        }
        It 'reads the fingerprint of a policy file, but not of a web page' {
            $web.Reply['/p.pdf'] = @{ Code = 200; Body = 'abc'; Type = 'application/pdf' }; $web.Reply['/signin'] = @{ Code = 200; Body = 'abc'; Type = 'text/html; charset=utf-8' }; $web.Reply['/go'] = @{ Code = 302; Location = "$($web.Url)/signin" }
            Assert-Equal (Get-TdLinkHash "$($web.Url)/p.pdf") 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
            foreach ($u in "$($web.Url)/signin", "$($web.Url)/go", "$($web.Url)/none", 'http://example.com/x', 'file:///C:/Windows/win.ini', 'junk') { Assert-Equal (Get-TdLinkHash $u) '' $u }
            Assert-Equal (Get-TdLinkHash "$($web.Url)/p.pdf" -MaxBytes 2) ''
        }
        It 'the real sender fetches it and sends the time and the about details' {
            $box = Join-Path ([IO.Path]::GetTempPath()) "td-$([guid]::NewGuid())"; [void](New-Item -ItemType Directory $box); Copy-Item "$root\Client\*" $box -Recurse; Copy-Item "$($h.Root)\touchdown.json" $box
            $web.Reply['/events'] = @{ Code = 200; Body = '{}' }; $from = $web.Seen.Count
            try {
                $p = Start-Process "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$box\Send-Touchdown.ps1`" -Once -NoCleanup" -Wait -PassThru -WindowStyle Hidden
                Assert-Equal $p.ExitCode 0; Assert-True (Test-Path "$box\touchdown.online.json")
                $b = @($web.Seen | Select-Object -Skip $from | Where-Object Path -eq '/events' | ForEach-Object { $_.Body | ConvertFrom-Json }); $e = @($b | ForEach-Object { $_.events })
                Assert-Equal $e[0].type 'setup'; Assert-True ([bool]$e[0].about.windows -and [bool]$e[0].about.build); Assert-True (@($e | Where-Object { $_.detail -eq 'Using the online checklist, version 2.0.0.' }).Count -eq 1)
                Assert-Equal $b[0].appVersion $built.version; Assert-True ([Math]::Abs(([DateTime]::UtcNow - ([DateTimeOffset]$b[0].sentUtc).UtcDateTime).TotalMinutes) -lt 2)
            } finally { Remove-Item $box -Recurse -Force }
        }
    } finally { Stop-Web $web; Remove-Item $h.Root -Recurse -Force }
}

Describe 'Accept and decline' {
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase; . "$root\Client\Touchdown.Window.ps1"
    $cfg = Read-TdConfig "$root\touchdown.json"; $long = (1..80 | ForEach-Object { "Rule $_. Be kind to this computer." }) -join "`n"
    $click = { param($b) $b.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
    # A finished window with this policy, really laid out but off screen.
    function script:Open-Policy {
        param([hashtable]$Accept, $State, [string]$Theme = 'Light', [Windows.Size]$Screen = (New-Object Windows.Size 1920, 1032))
        $c = $cfg | ConvertTo-Json -Depth 20 | ConvertFrom-Json; $c.accept = [pscustomobject]$Accept
        if (-not $State) { $State = New-TdState -Config $c; $State.result = 'completed' }
        $v = New-TdWindow -Config $c -State $State -Theme $Theme -Screen $Screen; $said = New-Object Collections.ArrayList; $v.Report = { param($n) [void]$said.Add($n.type) }.GetNewClosure()
        $v | Add-Member Said $said; $v.Window.ShowActivated = $false; $v.Window.ShowInTaskbar = $false; $v.Window.Tag = New-Object Windows.Point 0, 0; $v.Window.Left = -4000
        Update-TdWindow; $v.Window.Show(); $v.Window.UpdateLayout(); $v
    }
    It 'typed: locked until the end was on screen, in every theme' {
        foreach ($theme in 'Light', 'Dark', 'Contrast') {
            $v = Open-Policy @{ mode = 'text'; title = 'House rules'; text = $long; allowDecline = $true } -Theme $theme; $ui = $v.Ui
            Assert-Equal $ui.Accept.IsEnabled $false; Assert-Equal $ui.Agree.Content 'Accept'; Assert-Equal $ui.Agree.IsEnabled $false; Assert-Equal "$($ui.Decline.Visibility)" 'Visible'; Assert-Equal $ui.AcceptText.Text 'I have read and agree to: House rules'
            $ui.PolicyText.ScrollToVerticalOffset(100); $v.Window.UpdateLayout(); Assert-Equal $ui.Accept.IsEnabled $false 'halfway is not the end'
            $ui.PolicyText.ScrollToEnd(); $v.Window.UpdateLayout(); Assert-Equal $ui.Accept.IsEnabled $true; Assert-True ([bool]$v.State.policyOpenedUtc)
            $ui.Accept.IsChecked = $true; & $click $ui.Agree; Assert-Equal ($v.Said -join ',') 'policy,ticked'; $v.Window.Close()
            $d = Get-TdPolicyDetail $v.Config $v.State; Assert-Equal $d.sha256 (Get-TdTextHash $long); Assert-Equal "$($d.name)|$($d.mode)|$($d.wording)|$($d.timesDeclined)|$($d.reason)|$($d.address)" 'House rules|text|I have read and agree to: House rules|0||'
            Assert-Equal $d.decidedUtc $v.State.acceptedUtc
        }
    }
    It 'everything can be reached on every screen size' {
        $sizes = [ordered]@{ '1080p 100%' = 1920, 1032; '1080p 150%' = 1280, 672; '1080p 200%' = 960, 492; '768p 100%' = 1366, 720; '768p 125%' = 1093, 566; '768p 150%' = 911, 464 }
        $sample = [IO.File]::ReadAllText("$root\Dev\sample-policy.txt"); $link = @{ mode = 'link'; title = 'House rules'; text = 'I agree'; linkUrl = 'rundll32.exe'; linkLabel = ('Read the policy ' * 4).Substring(0, 60) }
        $kinds = [ordered]@{ typed = @{ mode = 'text'; title = 'House rules'; text = $sample }; 'typed, longest' = @{ mode = 'text'; title = ('Long title ' * 8).Substring(0, 80); text = 'word ' * 4000 }; link = $link; 'link, longest' = $link.Clone() }
        $kinds['link, longest'].text = 'word ' * 4000; $zero = New-Object Windows.Point 0, 0
        $reach = {
            param($Names, [string]$Where)
            foreach ($n in $Names) {
                $e = $v.Ui[$n]; $e.BringIntoView(); $v.Window.UpdateLayout(); $v.Window.UpdateLayout(); $in = $v.Ui.Main
                Assert-True $e.IsVisible "$Where $n is hidden"; Assert-Equal ([Windows.Controls.Primitives.LayoutInformation]::GetLayoutClip($e)) '' "$Where $n is cut"
                $box = if ($in.IsAncestorOf($e)) { $in } else { $v.Ui.Page }; $high = if ($box -eq $in) { $in.ViewportHeight } else { $box.ActualHeight }; $wide = if ($box -eq $in) { $in.ViewportWidth } else { $box.ActualWidth }; $at = $e.TranslatePoint($zero, $box)
                Assert-True ($at.X -ge -1 -and $at.X + $e.ActualWidth -le $wide + 1) "$Where $n is too wide"
                if ($e.ActualHeight -le $high) { Assert-True ($at.Y -ge -1 -and $at.Y + $e.ActualHeight -le $high + 1) "$Where $n is out of view: $($at.Y) to $($at.Y + $e.ActualHeight) of $high" }
                else { Assert-True ("$($in.VerticalScrollBarVisibility)" -eq 'Auto' -and $at.Y + $in.VerticalOffset + $e.ActualHeight -le $in.ExtentHeight + 1) "$Where $n cannot be scrolled to its end" }
            }
        }
        foreach ($s in $sizes.Keys) { foreach ($k in $kinds.Keys) { foreach ($rows in 'done', 'waiting') {
            $a = $kinds[$k].Clone(); $a.allowDecline = $true; $a.mustAnswer = $true; $a.signOutOnDecline = $true; $a.declineReasonMin = 20
            $st = New-TdState -Config $cfg; $st.result = 'completed'; if ($rows -eq 'done') { foreach ($i in $cfg.items) { $st.items.($i.id).status = 'ok' } }
            $v = Open-Policy $a $st -Screen (New-Object Windows.Size $sizes[$s][0], $sizes[$s][1]); $where = "$s, $k, rows $rows`:"
            try {
                Assert-True ($v.Window.ActualHeight -le $sizes[$s][1] - 32) "$where too tall"
                & $reach (@('Heading', 'Subtitle', 'PolicyTitle', 'Accept', 'AcceptLink', 'AcceptHint', 'Decline', 'Agree', 'Support') + $(if ($a.mode -eq 'text') { 'PolicyText' })) $where
                if ($s -eq '1080p 100%' -and $k -in 'typed', 'link') { Assert-Equal $v.Ui.Main.ScrollableHeight 0 "$where all of it fits without scrolling" }
                & $click $v.Ui.Decline; $v.Window.UpdateLayout(); $y = $v.Ui.DeclineTitle.TranslatePoint($zero, $v.Ui.Main).Y; Assert-True ($y -ge -1 -and $y -le $v.Ui.Main.ViewportHeight - 24) "$where the question is not in view"
                & $reach ('DeclineTitle', 'DeclineText', 'ReasonAsk', 'ReasonLeft', 'Reason', 'DeclineBack', 'DeclineYes') "$where decline,"
            } finally { $v.Answered = $true; $v.Window.Close() }
        } } }
    }
    It 'on a short screen the keyboard and the wheel move the page, and the policy only counts as read when it was in view' {
        $a = @{ mode = 'text'; title = 'House rules'; text = 'Be kind.'; allowDecline = $true }; $small = New-Object Windows.Size 960, 340; $v = Open-Policy $a -Screen $small; $ui = $v.Ui; $m = $ui.Main; $settle = { $v.Window.UpdateLayout(); $v.Window.UpdateLayout() }
        Assert-Equal "$($m.VerticalScrollBarVisibility)|$($ui.Accept.IsEnabled)" 'Auto|False' 'the policy is still below the edge'
        $wheel = { param($On, $Delta) $e = New-Object Windows.Input.MouseWheelEventArgs ([Windows.Input.Mouse]::PrimaryDevice), 0, $Delta; $e.RoutedEvent = [Windows.UIElement]::PreviewMouseWheelEvent; $On.RaiseEvent($e); & $settle }
        1..20 | ForEach-Object { & $wheel $ui.PolicyText -120 }; Assert-True ($m.ScrollableHeight -gt 40 -and $m.VerticalOffset -ge $m.ScrollableHeight - 1) 'the wheel over the policy'
        Assert-Equal $ui.Accept.IsEnabled $true 'it was in view on the way'; & $wheel $ui.AutoRows 2400; Assert-Equal $m.VerticalOffset 0 'the wheel over the rows'
        # What WPF does when the Tab key gets somewhere. Really taking the keyboard would disturb whoever sits here.
        $tab = { param($On) $e = New-Object Windows.Input.KeyboardFocusChangedEventArgs ([Windows.Input.Keyboard]::PrimaryDevice), 0, $null, $On; $e.RoutedEvent = [Windows.Input.Keyboard]::GotKeyboardFocusEvent; $On.RaiseEvent($e); & $settle }
        foreach ($n in 'Accept', 'PolicyText') { $m.ScrollToHome(); & $settle; & $tab $ui[$n]; $y = $ui[$n].TranslatePoint((New-Object Windows.Point 0, 0), $m).Y; Assert-True ($y -ge -1 -and $y + $ui[$n].ActualHeight -le $m.ViewportHeight + 1) "$n is out of view after Tab"; Assert-True $ui[$n].IsTabStop }
        Set-TdSize 1920 1032; & $settle; Assert-Equal "$($m.ScrollableHeight)|$($v.Window.ActualHeight -gt 400)" '0|True' 'a bigger screen puts it back'; $v.Window.Close()
        $v = Open-Policy @{ mode = 'text'; text = $long } -Screen $small; $ui = $v.Ui; & $wheel $ui.PolicyText -120; Assert-Equal $ui.Main.VerticalOffset 0 'the policy keeps the wheel until its end'
        & $click $ui.AcceptLink; & $settle; & $settle; Assert-Equal $ui.Accept.IsEnabled $true 'Go to the end brings it into view'; $v.Window.Close()
    }
    It 'a long link does not push the hint off the window' {
        $v = Open-Policy @{ mode = 'link'; title = 'House rules'; text = 'I agree'; linkUrl = 'rundll32.exe'; linkLabel = 'W' * 60 } -Screen (New-Object Windows.Size 911, 464)
        foreach ($n in 'AcceptLink', 'AcceptHint') { $e = $v.Ui[$n]; Assert-True ($e.IsVisible -and $e.ActualHeight -gt 10); Assert-Equal ([Windows.Controls.Primitives.LayoutInformation]::GetLayoutClip($e)) '' $n; Assert-True ($e.TranslatePoint((New-Object Windows.Point $e.ActualWidth, 0), $v.Ui.PolicyArea).X -le $v.Ui.PolicyArea.ActualWidth + 1) "$n is too wide" }
        $v.Window.Close()
    }
    It 'must answer: nothing but an answer closes it, and it cannot be hidden' {
        $a = @{ mode = 'text'; title = 'House rules'; text = 'Be kind.'; allowDecline = $true; mustAnswer = $true }; $v = Open-Policy $a; $ui = $v.Ui
        try {
            Assert-Equal "$($ui.BarClose.Visibility)|$($ui.BarMin.Visibility)|$($ui.Action.Visibility)" 'Collapsed|Collapsed|Collapsed'; Assert-Equal $ui.Heading.Text 'One last step'; Assert-True ($ui.Subtitle.Text -notmatch 'close this window')
            $v.Window.Close(); $v.Window.Close(); Assert-Equal $v.Window.IsVisible $true 'the X or Alt+F4'; Assert-Equal @($v.Said | Where-Object { $_ -eq 'info' }).Count 1 'said once'
            $v.Window.WindowState = 'Minimized'; Update-TdWindow; Assert-Equal "$($v.Window.WindowState)" 'Normal'
            $ui.Accept.IsChecked = $true; & $click $ui.Agree; Assert-Equal "$($v.Window.IsVisible)|$($ui.BarClose.Visibility)|$($ui.Heading.Text)" "True|Visible|$($cfg.brand.doneTitle)" 'accepting keeps the list, and lets go'; Assert-True ([bool](Get-TdProp $v.State 'acceptedUtc'))
            & $click $ui.Action; Assert-Equal "$($v.Window.IsVisible)|$($v.Pressed)" 'False|True'
            $v = Open-Policy $a; & $click $v.Ui.Decline; & $click $v.Ui.DeclineYes; Assert-Equal "$($v.Window.IsVisible)|$($v.Declined)" 'False|True' 'so does declining'
            $c = $cfg | ConvertTo-Json -Depth 20 | ConvertFrom-Json; $c.accept = [pscustomobject]$a; $v = Open-Policy $a (New-TdState -Config $c); Assert-Equal "$($v.Ui.BarClose.Visibility)|$($v.Ui.BarMin.Visibility)|$($v.Ui.Action.Visibility)" 'Collapsed|Visible|Collapsed' 'while installing'
            $v.Window.Close(); Assert-Equal $v.Window.IsVisible $true
        } finally { $v.Answered = $true; $v.Window.Close() }
        $a.Remove('mustAnswer'); $v = Open-Policy $a; Assert-Equal $v.Ui.Heading.Text $cfg.brand.doneTitle; Assert-Equal "$($v.Ui.BarClose.Visibility)" 'Visible'; $v.Window.Close(); Assert-Equal $v.Window.IsVisible $false 'without the setting it closes as before'
    }
    It 'the taskbar shows Touchdown and not PowerShell, with your own icon if there is one' {
        Set-TdAppName; $id = ''; [void][Touchdown.App]::GetCurrentProcessExplicitAppUserModelID([ref]$id); Assert-Equal $id 'Touchdown.Checklist'
        $dir = Join-Path ([IO.Path]::GetTempPath()) "td-icon-$([guid]::NewGuid())"; Copy-Item "$PSScriptRoot\..\Client" $dir -Recurse; Remove-Item "$dir\icon.png" -ErrorAction SilentlyContinue
        try {
            $icon = { $v = New-TdWindow -Config $cfg -State (New-TdState -Config $cfg) -Folder $dir -Theme Light; $v.Window.Icon; $v.Window.Close() }
            $drawn = & $icon; Assert-True ($drawn -and $drawn.PixelWidth -ne 7) 'the check mark'
            $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder; $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create([Windows.Media.Imaging.BitmapSource]::Create(7, 7, 96, 96, [Windows.Media.PixelFormats]::Gray8, $null, (New-Object byte[] 49), 7)))
            $f = [IO.File]::Create("$dir\icon.png"); $enc.Save($f); $f.Dispose(); Assert-Equal (& $icon).PixelWidth 7 'your own'
            [IO.File]::WriteAllText("$dir\icon.png", 'not a picture'); Assert-Equal (& $icon).PixelWidth $drawn.PixelWidth 'a broken one is left out'
        } finally { Remove-Item -LiteralPath $dir -Recurse -Force }
    }
    It 'a reason for declining can need a minimum length' {
        $a = @{ mode = 'text'; title = 'House rules'; text = 'Be kind.'; allowDecline = $true; mustAnswer = $true; declineReasonMin = 20 }; $v = Open-Policy $a; $ui = $v.Ui
        try {
            & $click $ui.Decline; Assert-Equal "$($ui.DeclineYes.IsEnabled)|$($ui.ReasonAsk.Text)|$($ui.ReasonLeft.Text)" 'False|Why? Write at least 20 characters.|20 more to go'
            $ui.Reason.Text = 'I do not'; Assert-Equal "$($ui.DeclineYes.IsEnabled)|$($ui.ReasonLeft.Text)" 'False|12 more to go'
            $ui.Reason.Text = 'no' + (' ' * 30) + "`r`n" * 5 + 'no'; Assert-Equal "$($ui.DeclineYes.IsEnabled)|$($ui.ReasonLeft.Text)" 'False|15 more to go' 'spaces and empty lines do not count'
            & $click $ui.DeclineYes; Assert-Equal "$($v.Window.IsVisible)|$($v.Declined)" 'True|False' 'too short is not taken, however it was clicked'
            & $click $ui.DeclineBack; $ui.Accept.IsEnabled = $true; $ui.Accept.IsChecked = $true; Assert-Equal $ui.Agree.IsEnabled $true 'accepting needs no reason'; & $click $ui.Decline
            $ui.Reason.Text = 'I want to ask HR first.'; Assert-Equal "$($ui.DeclineYes.IsEnabled)|$($ui.ReasonLeft.Text)" 'True|Thank you'
            & $click $ui.DeclineYes; Assert-Equal "$($v.Window.IsVisible)|$($v.Declined)|$($v.Reason)" 'False|True|I want to ask HR first.'
        } finally { $v.Answered = $true; $v.Window.Close() }
        $a.Remove('declineReasonMin'); $v = Open-Policy $a; & $click $v.Ui.Decline; Assert-Equal "$($v.Ui.DeclineYes.IsEnabled)|$($v.Ui.ReasonLeft.Visibility)" 'True|Collapsed' 'without the setting a reason is optional'; & $click $v.Ui.DeclineYes; Assert-Equal $v.Declined $true
    }
    It 'sign out: people are told first, and only when declining is allowed' {
        $a = @{ mode = 'text'; title = 'House rules'; text = 'Be kind.'; allowDecline = $true; signOutOnDecline = $true }; $v = Open-Policy $a
        Assert-True ($v.Ui.DeclineText.Text -match 'signed out' -and $v.Ui.DeclineText.Text -match 'save your work' -and $v.Ui.DeclineText.Text -match 'will be lost'); Assert-Equal $v.Ui.DeclineYes.Content 'Decline and sign out'; Assert-Equal (Test-TdSignOutOnDecline $v.Config) $true
        Assert-Equal (Get-TdDeclineNote $v.Config $v.State) 'Declined: House rules. The person is being signed out. The policy comes back at the next sign-in.'; $v.Window.Close()
        $a.allowDecline = $false; $v = Open-Policy $a; Assert-Equal (Test-TdSignOutOnDecline $v.Config) $false; $v.Window.Close()
    }
    It 'brings the window back when it was ended, but never while it is open or after an answer' {
        $c = [pscustomobject]@{ accept = [pscustomobject]@{ text = 'T'; allowDecline = $true; mustAnswer = $true; signOutOnDecline = $true } }; $run = { param($x) [pscustomobject](@{ result = 'completed' } + $x) }
        $desk = [pscustomobject]@{ Name = 'explorer.exe'; CommandLine = 'explorer.exe' }; $win = [pscustomobject]@{ Name = 'powershell.exe'; CommandLine = 'powershell.exe -File "C:\x\Start-Touchdown.ps1"' }
        Assert-Equal (Test-TdWindowMissing $c @(& $run @{}) { $desk }) $true; Assert-Equal (Test-TdWindowMissing $c @(& $run @{}) { $desk, $win }) $false 'it is open'
        Assert-Equal (Test-TdWindowMissing $c @(& $run @{}) { }) $false 'nobody is signed in'; Assert-Equal (Test-TdWindowMissing $c @(& $run @{ acceptedUtc = 'x' }) { $desk }) $false 'accepted'
        Assert-Equal (Test-TdWindowMissing $c @(& $run @{ declines = @('x') }) { $desk }) $true 'the sign-out was stopped'; $c.accept.signOutOnDecline = $false; Assert-Equal (Test-TdWindowMissing $c @(& $run @{ declines = @('x') }) { $desk }) $false 'declined, stays signed in'
        $c.accept.mustAnswer = $false; Assert-Equal (Test-TdWindowMissing $c @(& $run @{}) { $desk }) $false
    }
    It 'typed: short text needs no scrolling' { $v = Open-Policy @{ mode = 'text'; text = 'Be kind.' }; Assert-Equal $v.Ui.Accept.IsEnabled $true; Assert-Equal "$($v.Ui.Decline.Visibility)" 'Collapsed' 'only when allowed'; $v.Window.Close() }
    It 'typed: works from the keyboard and for screen readers' {
        $v = Open-Policy @{ mode = 'text'; title = 'House rules'; text = $long }; $b = $v.Ui.PolicyText; $peer = [Windows.Automation.Peers.UIElementAutomationPeer]::CreatePeerForElement($b)
        Assert-Equal $peer.GetName() 'House rules'; Assert-True ($peer.GetHelpText() -match 'Ctrl\+End'); Assert-True ($b.Focusable -and $b.IsTabStop -and $b.IsReadOnly); Assert-True ([bool]$peer.GetPattern('Text')) 'a screen reader can read it'
        $b.CaretIndex = $b.Text.Length; $v.Window.UpdateLayout(); Assert-Equal $v.Ui.Accept.IsEnabled $true 'the cursor at the end counts'; $v.Window.Close()
        $v = Open-Policy @{ mode = 'text'; text = $long }; & $click $v.Ui.AcceptLink; $v.Window.UpdateLayout(); Assert-Equal $v.Ui.Accept.IsEnabled $true 'Go to the end'; $v.Window.Close()
    }
    It 'the fingerprint is of the exact text' { Assert-Equal (Get-TdTextHash "Caf$([char]0xE9)`n") (Get-TdTextHash ([Text.Encoding]::UTF8.GetString([byte[]](67, 97, 102, 0xC3, 0xA9, 10)))); Assert-Equal (Get-TdTextHash 'abc') 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad' }
    It 'decline asks first, can go back, and counts' {
        $a = @{ mode = 'text'; title = 'House rules'; text = $long; allowDecline = $true }; $v = Open-Policy $a; $ui = $v.Ui
        & $click $ui.Decline; Assert-Equal "$($ui.DeclineArea.Visibility)$($ui.PolicyArea.Visibility)" 'VisibleCollapsed'; Assert-Equal $v.Declined $false
        & $click $ui.DeclineBack; Assert-Equal "$($ui.DeclineArea.Visibility)$($ui.PolicyArea.Visibility)" 'CollapsedVisible'; Assert-True (-not (Get-TdProp $v.State 'declinedUtc'))
        & $click $ui.Decline; Assert-Equal $ui.Reason.MaxLength 500; $ui.Reason.Text = ' Too strict '; & $click $ui.DeclineYes
        Assert-Equal "$($v.Declined)|$($v.Reason)|$($v.State.timesDeclined)|$($v.Window.IsVisible)" 'True|Too strict|1|False'; Assert-True (Test-TdNeedsAccept $v.Config $v.State) 'still open'
        $d = Get-TdPolicyDetail $v.Config $v.State $v.Reason; Assert-Equal "$($d.reason)|$($d.timesDeclined)" 'Too strict|1'; Assert-Equal $d.decidedUtc $v.State.declinedUtc
        Assert-Equal (Get-TdDeclineNote $v.Config $v.State) 'Declined: House rules. The policy comes back at the next sign-in.'
        Clear-TdPolicyOpened $v.State; $v2 = Open-Policy $a $v.State; Assert-Equal $v2.Ui.Accept.IsEnabled $false 'read again next time'; $v2.Ui.PolicyText.ScrollToEnd(); $v2.Window.UpdateLayout(); $v2.Ui.Accept.IsChecked = $true; & $click $v2.Ui.Agree; $v2.Window.Close()
        Assert-Equal (Get-TdPolicyDetail $v2.Config $v2.State).timesDeclined 1; Assert-True (-not (Test-TdNeedsAccept $v2.Config $v2.State))
    }
    It 'link: opens first, and a different link starts over' {
        $a = @{ mode = 'link'; title = 'House rules'; text = 'I agree'; linkUrl = 'rundll32.exe'; allowDecline = $true }; $v = Open-Policy $a; $got = New-Object Collections.ArrayList; $v.LinkOpened = { param($u) [void]$got.Add($u) }.GetNewClosure()
        Assert-Equal (Get-TdPolicyDetail $v.Config $v.State).address '' 'not opened yet'; Assert-Equal $v.Ui.Accept.IsEnabled $false; & $click $v.Ui.AcceptLink; Assert-Equal $v.Ui.Accept.IsEnabled $true; Assert-Equal (Get-TdPolicyDetail $v.Config $v.State).address 'rundll32.exe'; Assert-Equal ($got -join ',') 'rundll32.exe'
        $v.State | Add-Member policySha256 'aa' -Force; Assert-Equal (Get-TdPolicyDetail $v.Config $v.State).sha256 'aa'; $v.Window.Close()
        $same = Open-Policy $a $v.State; Assert-Equal $same.Ui.Accept.IsEnabled $true; $same.Window.Close()
        $a.linkUrl = 'other.exe'; $new = Open-Policy $a $v.State; Assert-Equal $new.Ui.Accept.IsEnabled $false; Assert-Equal (Get-TdPolicyDetail $new.Config $new.State).sha256 ''; $new.Window.Close()
    }
    It 'older checklists look and work the same' {
        $v = Open-Policy @{ text = 'I agree' }; Assert-Equal "$($v.Ui.Agree.Content)|$($v.Ui.Accept.IsEnabled)|$($v.Ui.Decline.Visibility)|$($v.Ui.PolicyText.Visibility)|$($v.Ui.PolicyTitle.Visibility)|$($v.Ui.AcceptText.Text)" 'Accept|True|Collapsed|Collapsed|Visible|I agree'; $v.Window.Close()
        Assert-Equal (Get-TdPolicyDetail $v.Config $v.State).mode 'text'
    }
    It 'asks once per sign-in' {
        $now = Get-TdSignIn; Assert-True ($now -match '^S-1-5-5-'); $s = [pscustomobject]@{ askedSignIn = $now }
        Assert-Equal (Test-TdAskedAlready $s) $true; Assert-Equal (Test-TdAskedAlready $s 'S-1-5-5-0-1 x') $false; Assert-Equal (Test-TdAskedAlready ([pscustomobject]@{})) $false; Assert-Equal (Test-TdAskedAlready ([pscustomobject]@{ askedSignIn = '' }) '') $false 'when unsure, ask'
    }
}

Describe 'Never losing an answer' {
    $t = '2026-12-26T19:00:00Z'; $sid = 'S-1-5-21-1-2-3-1001'; Mock Get-TdResetToken { '' }
    $ask = $json.Replace('"items":[', '"accept":{"mode":"text","title":"P","text":"T","allowDecline":true},"items":[') | ConvertFrom-Json
    function script:Ev { param($Run, $Type, $Policy, $Who = $sid, $Item = '') $e = [pscustomobject]@{ runId = $Run; sid = $Who; startedUtc = $t; type = $Type; timeUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); itemId = $Item; status = 'ok'; detail = '' }; if ($Policy) { $e | Add-Member policy (ConvertTo-TdPolicy ([pscustomobject]$Policy)) }; $e }
    function script:Queued { param($Box) @(Get-ChildItem $Box.Queue -Recurse -Filter *.json | Sort-Object Name | ForEach-Object { Get-Content $_.FullName -Raw | ConvertFrom-Json }) }
    $yes1 = @{ name = 'P'; mode = 'text'; wording = 'W'; sha256 = 'a' * 64; openedUtc = $t; decidedUtc = '2026-12-26T19:01:00Z' }
    It 'takes the details from the window, cleaned, and counts the declines itself' {
        $b = New-Box; $s = New-TdState $ask; $id = $s.runId
        Write-TdDrop $b.Drop $s ([pscustomobject]@{ type = 'declined'; detail = 'd'; policy = [pscustomobject]@{ name = 'P' * 200; mode = 'evil'; wording = "W`nW"; sha256 = 'nope'; openedUtc = 'junk'; decidedUtc = $t; reason = 'r' * 900; timesDeclined = 77; extra = 'x' } })
        $e = @(Read-TdDrop $b $ask); Assert-Equal $e.Count 1; Assert-Equal @(Get-ChildItem $b.Drop).Count 1 'kept until it is queued'
        Add-TdEvent $b $ask $e[0]; Complete-TdDrop $e[0]; Assert-Equal @(Get-ChildItem $b.Drop).Count 0; $p = (Queued $b)[-1].policy
        Assert-Equal "$($p.name.Length)|$($p.mode)|$($p.wording)|$($p.sha256)|$($p.openedUtc)|$($p.decidedUtc)|$($p.reason.Length)|$($p.timesDeclined)|$($p.extra)" "80||W W|||$t|500|1|"
        Add-TdEvent $b $ask $e[0]; Assert-Equal @(Queued $b).Count 1 'the same answer twice is one answer'
        Add-TdEvent $b $ask (Ev $id declined @{ decidedUtc = '2026-12-27T19:00:00Z' } $me); Assert-Equal (Queued $b)[-1].policy.timesDeclined 2
        Add-TdEvent $b $ask (Ev $id accepted @{ decidedUtc = '2026-12-28T19:00:00Z' } $me); Add-TdEvent $b $ask (Ev $id declined @{ decidedUtc = '2026-12-29T19:00:00Z' } $me)
        Assert-Equal ((Queued $b | ForEach-Object type) -join ',') 'declined,declined,accepted'; Assert-Equal (Queued $b)[-1].policy.timesDeclined 2; Assert-Equal (Read-TdRun $b).seq 3
        Assert-True ((Get-Content $b.Audit -Raw) -notmatch 'rrrr') 'the reason is not in the log everyone can read'; Remove-Item $b.Root -Recurse -Force
    }
    It 'a note with an answer always fits, whatever the person types and whatever the checklist holds' {
        . "$root\Client\Touchdown.Window.ps1"; $bad = "'<&>`"\" * 4000
        foreach ($text in $bad, ("$([char]0x4E2D)" * 9000), ("  " + ("$([char]7)a b'" * 5000)), (('x' * 299) + ' ' + ('y' * 20000))) {
            $c = ConvertFrom-Json '{"accept":{"mode":"link","title":"","text":"","linkUrl":"https://contoso.com/p","allowDecline":true}}'; $c.accept.text = $text; $c.accept.title = $text; $c | Add-Member items $ask.items
            foreach ($type in 'accepted', 'declined') {
                $b = New-Box; $s = New-TdState $c; $s | Add-Member "${type}Utc" $t; $s | Add-Member policyOpenedUtc $t; $s | Add-Member policyOpenedUrl 'https://contoso.com/p'
                try {
                    [void](Add-TdAnswer $s $type $(if ($type -eq 'accepted') { Get-TdAcceptNote $c $s } else { Get-TdDeclineNote $c $s }) (Get-TdPolicyDetail $c $s $text)); Assert-Equal (Send-TdAnswer $s $b.Drop) $true
                    $size = (Get-ChildItem $b.Drop).Length; Assert-True ($size -le 16KB) "$size bytes"; [void](Receive-TdDrop $b $c); $x = Get-ChildItem $b.Queue -Recurse -Filter *.json | ForEach-Object { Get-Content $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json }
                    Assert-Equal "$(@($x).Count)|$($x.type)|$($x.policy.address)" "1|$type|https://contoso.com/p"; Assert-True ($x.policy.wording.Length -in 295..300 -and $x.policy.reason.Length -gt 490); Assert-True ($x.policy.name -notlike 'Not confirmed*') 'still the policy of the checklist'
                } finally { Remove-Item $b.Root -Recurse -Force }
            }
        }
        $b = New-Box; Write-TdDrop $b.Drop (New-TdState $ask) ([pscustomobject]@{ type = 'accepted'; policy = [pscustomobject]@{ mode = 'link'; address = 'https://contoso.com/' + 'a' * 30000; sha256 = 'a' * 30000; decidedUtc = $t; more = 'x' * 30000 } })
        [void](Receive-TdDrop $b $ask); $p = (Queued $b).policy; Assert-Equal "$($p.address)|$($p.sha256)" '|' 'cut off is not a real one'; Remove-Item $b.Root -Recurse -Force
    }
    It 'a decline without a usable time does not stop the ones after it' {
        $b = New-Box; $s = New-TdState $ask; $drop = { param($When, $Type = 'declined') Write-TdDrop $b.Drop $s ([pscustomobject]@{ type = $Type; policy = [pscustomobject]@{ name = 'P'; decidedUtc = $When } }); [void](Receive-TdDrop $b $ask) }
        & $drop 'junk'; $r = Read-TdRun $b; Assert-Equal @($r.declines).Count 1; Assert-True ([bool](ConvertTo-TdTime $r.declines[0])) 'the time of the note itself'
        foreach ($x in '0001-01-01T00:00:00Z', '9999-12-31T23:59:59Z') { Start-Sleep -Milliseconds 1100; & $drop $x }; & $drop '2026-12-27T19:00:00Z'; Assert-Equal @(Get-ChildItem $b.Drop).Count 0; Assert-Equal (Queued $b)[-1].policy.timesDeclined 4
        # A run that an older Touchdown damaged.
        foreach ($bad in @(''), @('', '2026-12-26T19:00:00Z', 'junk'), @($null)) {
            $r = Read-TdRun $b; $r.declines = $bad; $r | ConvertTo-Json -Depth 5 | Set-Content "$($b.Runs)\$($r.runId).json"; Start-Sleep -Milliseconds 1100; & $drop ''
            $r = Read-TdRun $b; Assert-Equal @($r.declines | Where-Object { -not (ConvertTo-TdTime $_) }).Count 0 'cleaned up'; Assert-Equal @(Get-ChildItem $b.Drop).Count 0
        }
        & $drop '2026-12-29T19:00:00Z' accepted; Assert-True ([bool](Read-TdRun $b).acceptedUtc); Assert-True ((Get-Content $b.Audit -Raw) -notmatch 'could not be handled'); Remove-Item $b.Root -Recurse -Force
    }
    It 'takes the policy words from the checklist, and marks an answer that does not fit' {
        . "$root\Client\Touchdown.Window.ps1"
        $link = ConvertFrom-Json '{"accept":{"mode":"link","title":"L","text":"I agree","linkUrl":"https://contoso.com/p"}}'; $old = ConvertFrom-Json '{"accept":{"text":"I agree"}}'
        foreach ($c in $ask, $link, $old, (ConvertFrom-Json '{"accept":{"text":"I agree","linkUrl":"https://contoso.com/p"}}'), (ConvertFrom-Json '{"accept":{"mode":"text","text":"T"}}')) {
            $w = Get-TdPolicyDetail $c ([pscustomobject]@{ policyOpenedUrl = (Get-TdProp $c.accept 'linkUrl' '') }); $k = Get-TdPolicyFact $c.accept
            Assert-Equal "$($k.name)|$($k.mode)|$($k.wording)|$($k.address)" "$($w.name)|$($w.mode)|$($w.wording)|$($w.address)" 'the window and the sender agree'; if ($k.mode -eq 'text') { Assert-Equal $k.sha256 $w.sha256 }
        }
        $b = New-Box; $send = { param($Policy, $Config = $ask, $Type = 'accepted') $s = New-TdState $Config; Write-TdDrop $b.Drop $s ([pscustomobject]@{ type = $Type; detail = 'Agreed: whatever I like'; policy = $Policy }); [void](Receive-TdDrop $b $Config); $script:Told = @{}; $x = (Queued $b)[-1]; Remove-Item "$($b.Runs)\*", "$($b.Queue)\*" -Recurse; $x }
        $real = { param($Config, $Change = @{}) $p = Get-TdPolicyDetail $Config ([pscustomobject]@{ policyOpenedUtc = $t; policyOpenedUrl = [string](Get-TdProp $Config.accept 'linkUrl' ''); acceptedUtc = $t }); foreach ($n in $Change.Keys) { $p.$n = $Change[$n] }; $p }
        $x = & $send (& $real $ask); Assert-Equal "$($x.policy.name)|$($x.policy.mode)|$($x.policy.wording)" 'P|text|I have read and agree to: P'; Assert-Equal $x.detail 'Opened the policy at 2026-12-26 19:00 UTC. Accepted: I have read and agree to: P' 'and not the sentence of the note'
        foreach ($bad in @{ sha256 = 'a' * 64 }, @{ wording = 'I agree to nothing' }, @{ name = 'Other' }, @{ mode = 'link' }, @{ sha256 = '' }) { $x = & $send (& $real $ask $bad); Assert-True ($x.policy.name -like 'Not confirmed: *' -and $x.detail -like 'NOT confirmed: *') "$($bad.Keys)"; foreach ($n in $bad.Keys) { Assert-True ($x.policy.$n -like "*$($bad[$n])") 'what the window said stays visible' } }
        Assert-True ((& $send (& $real $link @{ address = 'https://evil.example/p' }) $link).policy.name -like 'Not confirmed: *'); Assert-Equal (& $send (& $real $link) $link).policy.name 'L'; Assert-Equal (& $send (& $real $link @{ address = '' }) $link declined).detail 'Declined: L. The policy comes back at the next sign-in.'
        # The checklist changed while the window was open. The record says what they really saw.
        Save-TdKnownPolicy $b $ask; Save-TdKnownPolicy $b $ask, $link; Assert-Equal @(Get-TdKnownPolicy $b $null).Count 2
        $x = & $send (& $real $ask) $link; Assert-Equal "$($x.policy.name)|$($x.policy.sha256)" "P|$(Get-TdTextHash 'T')"; Assert-True ($x.detail -like 'The checklist has another policy now. *'); Remove-Item $b.Root -Recurse -Force
    }
    It 'sends the address they opened, only for a link and only a real web address' {
        $u = 'https://contoso.com/policy?v=2'; $long = 'https://contoso.com/' + 'a' * 480
        foreach ($x in @('link', $u, $u), @('link', $long, $long), @('link', "${long}a", ''), @('text', $u, ''), @('link', 'javascript:alert(1)', ''), @('link', 'http://contoso.com', ''), @('link', '', '')) { Assert-Equal (ConvertTo-TdPolicy ([pscustomobject]@{ mode = $x[0]; address = $x[1] })).address $x[2] "$x" }
        Assert-Equal (ConvertTo-TdPolicy ([pscustomobject]@{ mode = 'link' })).address '' 'an older window'
        foreach ($type in 'accepted', 'declined') {
            $b = New-Box; $s = New-TdState $ask; Write-TdDrop $b.Drop $s ([pscustomobject]@{ type = $type; policy = [pscustomobject]@{ mode = 'link'; address = $u; decidedUtc = $t } })
            $e = @(Read-TdDrop $b $ask); Add-TdEvent $b $ask $e[0]; Assert-Equal (Queued $b)[-1].policy.address $u $type; Remove-Item $b.Root -Recurse -Force
        }
    }
    It 'sends what is waiting even after the run was reset or removed' {
        $web = New-Web; $b = New-Box; $c2 = $ask | ConvertTo-Json -Depth 9 | ConvertFrom-Json; $c2.relayUrl = $web.Url; $web.Reply['/events'] = @{ Code = 200; Body = '{}' }
        try {
            $a = [guid]::NewGuid().ToString(); $o = [guid]::NewGuid().ToString(); Add-TdEvent $b $c2 (Ev $a completed); Add-TdEvent $b $c2 (Ev $a accepted $yes1); Add-TdEvent $b $c2 (Ev $o started $null 'S-1-5-21-1-2-3-1002')
            Remove-Item "$($b.Runs)\*.json"; Remove-Item "$($b.Queue)\$o.info"; Assert-Equal (Send-TdQueue $b $c2) $true
            $got = @($web.Seen | ForEach-Object { $_.Body | ConvertFrom-Json }); $r = $got | Where-Object runId -eq $a
            Assert-Equal (($r.events | ForEach-Object type) -join ',') 'completed,accepted'; Assert-Equal $r.events[1].policy.wording 'W'; Assert-True ([bool]$r.user); Assert-Equal @($got | Where-Object runId -eq $o).Count 1 'also one queued by an older version'
            Assert-Equal @(Get-ChildItem $b.Queue).Count 0
        } finally { Stop-Web $web; Remove-Item $b.Root -Recurse -Force }
    }
    It 'puts a fresh sending time on every try' {
        $web = New-Web; $b = New-Box; $c2 = $ask | ConvertTo-Json -Depth 9 | ConvertFrom-Json; $c2.relayUrl = $web.Url; $web.Reply['/events'] = @{ Code = 500 }
        try {
            $e = Ev ([guid]::NewGuid().ToString()) started; $e.timeUtc = $t; Add-TdEvent $b $c2 $e; Assert-Equal (Send-TdQueue $b $c2) $false; Start-Sleep -Milliseconds 1100; $web.Reply['/events'] = @{ Code = 200 }; Assert-Equal (Send-TdQueue $b $c2) $true
            $x = @($web.Seen | ForEach-Object { $_.Body | ConvertFrom-Json }); Assert-Equal $x.Count 2; Assert-Equal $x[1].events[0].timeUtc $t 'the event keeps its own time'
            Assert-True ((([DateTimeOffset]$x[1].sentUtc) - ([DateTimeOffset]$x[0].sentUtc)).TotalSeconds -ge 1); Assert-True ([Math]::Abs(([DateTimeOffset]::UtcNow - [DateTimeOffset]$x[1].sentUtc).TotalSeconds) -lt 20)
        } finally { Stop-Web $web; Remove-Item $b.Root -Recurse -Force }
    }
    It 'looks for the relay without sending anything, and gives up quickly' {          # before the next one, whose pretend answers stay
        $l = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0; $l.Start(); $url = "http://127.0.0.1:$($l.LocalEndpoint.Port)/api"
        try { Assert-Equal (Test-TdReach $url) $true; Assert-True $l.Pending(); $s = $l.AcceptTcpClient(); Assert-Equal $s.GetStream().ReadByte() (-1) 'closed, and not one byte'; $s.Close() } finally { $l.Stop() }
        foreach ($u in $url, 'https://192.0.2.1', 'https://relay.invalid', 'not an address', '') { $w = [Diagnostics.Stopwatch]::StartNew(); Assert-Equal (Test-TdReach $u) $false $u; Assert-True ($w.Elapsed.TotalSeconds -lt 3) "$u took $($w.Elapsed.TotalSeconds) seconds" }
    }
    It 'notices once that the network is back, and never hurries a relay that answers' {
        $script:reach = $false; $script:asked = 0; Mock Test-TdReach { $script:asked++; $script:reach }; $now = 1000; $script:NetCut = $false; $script:NextReach = 0
        try {
            $script:LastSendError = 'Unable to connect to the remote server'
            Assert-Equal (Test-TdNetBack 'x' $now) $false; $script:reach = $true; Assert-Equal (Test-TdNetBack 'x' ($now + 14)) $false; Assert-Equal $script:asked 1 'not asked again within 15 seconds'
            Assert-Equal (Test-TdNetBack 'x' ($now + 20)) $true 'it is back'; Assert-Equal (Test-TdNetBack 'x' ($now + 40)) $false 'only once: the network works, so the relay has the problem'; Assert-Equal $script:asked 3
            $script:reach = $false; [void](Test-TdNetBack 'x' ($now + 60)); $script:reach = $true
            foreach ($no in 'HTTP 503', 'HTTP 429', 'HTTP 400, many times in a row', '') { $script:LastSendError = $no; Assert-Equal (Test-TdNetBack 'x' ($now + 500)) $false $no }; Assert-Equal $script:asked 4 'an answer is not a cut network'
            $script:LastSendError = 'timed out'; Assert-Equal (Test-TdNetBack 'x' ($now + 600)) $false 'the cut from before that answer is forgotten'
        } finally { $script:LastSendError = ''; $script:NetCut = $false; $script:NextReach = 0 }
    }
    It 'sends soon after the network is back, not after the whole wait' {
        # The real loop, in its own program, with the longest wait from the start. Nothing listens at the relay's address at first.
        $web = New-Web; $web.Reply['/events'] = @{ Code = 200 }; $web.Listener.Stop(); $h = New-Box; $d = $h.Root; Copy-Item "$root\Client\*.ps1", "$root\Client\touchdown.schema.json" $d; [void](New-Item -ItemType Directory "$d\ime"); $again = $null
        $c2 = $config | ConvertTo-Json -Depth 9 | ConvertFrom-Json; $c2.relayUrl = $web.Url; [IO.File]::WriteAllText("$d\touchdown.json", ($c2 | ConvertTo-Json -Depth 9))
        $x = [IO.File]::ReadAllText("$d\Send-Touchdown.ps1"); $at = '. "$PSScriptRoot\Touchdown.SetupLog.ps1"'; $long = '$wait       = 5'; Assert-True ($x.Contains($at) -and $x.Contains($long))
        [IO.File]::WriteAllText("$d\Send-Touchdown.ps1", $x.Replace($long, '$wait = 300').Replace($at, "$at; $('$script:ImeLogFolder = "$PSScriptRoot\ime"; function Start-ScheduledTask { }; function Enable-ScheduledTask { }; function Save-TdProblem { }; function Set-ItemProperty { }; function Write-TdEventLog { }; function Get-TdDeviceCertificate { }')"))
        $p = Start-Process "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$d\Send-Touchdown.ps1`" -NoCleanup" -PassThru -WindowStyle Hidden
        try {
            for ($i = 0; $i -lt 240 -and -not ((Test-Path $h.Audit) -and (Get-Content $h.Audit -Raw) -match 'send-delayed'); $i++) { Start-Sleep -Milliseconds 250 }; Assert-True ((Get-Content $h.Audit -Raw) -match 'send-delayed') 'the first try has to fail'
            Start-Sleep 8; $again = New-Object Net.HttpListener; $again.Prefixes.Add("$($web.Url)/"); $again.Start(); $ask = $again.BeginGetContext($null, $null); $w = [Diagnostics.Stopwatch]::StartNew(); $path = ''
            while ($w.Elapsed.TotalSeconds -lt 60 -and $path -ne '/events') { if ($ask.AsyncWaitHandle.WaitOne(500)) { $c = $again.EndGetContext($ask); $path = $c.Request.Url.AbsolutePath; $c.Response.StatusCode = $(if ($path -eq '/events') { 200 } else { 404 }); $c.Response.Close(); $ask = $again.BeginGetContext($null, $null) } }
            Assert-Equal $path '/events' 'still waiting after a minute'
        } finally { if (-not $p.HasExited) { $p.Kill(); $p.WaitForExit() }; if ($again) { $again.Close() }; Stop-Web $web; Remove-Item $d -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'goes on with the events of Windows while the relay thinks, and gives up in the end' {
        $l = New-Object Net.HttpListener; $probe = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0; $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop(); $l.Prefixes.Add("http://localhost:$port/"); $l.Start(); $url = "http://localhost:$port"; $box = New-Box; $b = $box; $c2 = $config | ConvertTo-Json -Depth 9 | ConvertFrom-Json; $c2.relayUrl = $url; $was = $script:AnswerSeconds; Assert-Equal $was 100
        try {
            $a = [guid]::NewGuid().ToString(); Add-TdEvent $b $c2 (Ev $a started); $script:seen = @(); $script:turn = 0
            # While the relay has the first report, a new line is saved. It goes out right after it, with the next number.
            $script:Meanwhile = { $script:turn++; if ($script:turn -eq 2) { $script:first = $l.GetContext(); $script:agent = $script:first.Request.UserAgent; Add-TdEvent $box $c2 (Ev $a info) } elseif ($script:turn -eq 5) { $script:first.Response.StatusCode = 200; $script:first.Response.Close(); $script:ask = $l.BeginGetContext($null, $null) } elseif ($script:turn -gt 5 -and $script:ask.IsCompleted) { $x = $l.EndGetContext($script:ask); $script:seen += (New-Object IO.StreamReader $x.Request.InputStream).ReadToEnd(); $x.Response.Close(); $script:ask = $l.BeginGetContext($null, $null) } }
            Assert-Equal (Send-TdQueue $b $c2) $true; Assert-Equal ((($script:seen | ConvertFrom-Json).events | ForEach-Object { "$($_.type) $($_.seq)" }) -join '|') 'info 2'
            # A look that broke off while the relay was thinking: its lines have the lower numbers, so nothing may go before them.
            $script:turn = 0; Add-TdEvent $b $c2 (Ev $a info); $script:Meanwhile = { if (++$script:turn -eq 2) { $script:PendingRun = $a; Add-TdEvent $box $c2 (Ev $a info); $x = $l.EndGetContext($script:ask); $x.Response.Close(); $script:ask = $l.BeginGetContext($null, $null) } }
            Assert-Equal (Send-TdQueue $b $c2) $false; Assert-Equal @(Get-ChildItem $b.Queue -Recurse -Filter *.json).Count 1 'it waits for its turn'; $script:PendingRun = ''
            Assert-Equal $script:agent 'Touchdown' 'a name, and nothing about this computer'
            # Reseal while a slow report is out: not the whole 100 seconds more. The mark stays for the loop, so it is sent again at once.
            Assert-Equal $script:HurrySeconds 30; $script:HurrySeconds = 1; $script:turn = 0; $script:Meanwhile = { if (++$script:turn -eq 5) { $script:SendNow = $true } }; $w = [Diagnostics.Stopwatch]::StartNew(); $r = Send-TdReport $url '{}'; Assert-Equal $r.Result 'retry'; Assert-True ($r.Why -match '^No answer in [12] seconds\.$' -and $w.Elapsed.TotalSeconds -lt 4) "$($r.Why) $($w.Elapsed.TotalSeconds)"; Assert-Equal $script:SendNow $true; $script:SendNow = $false; $script:HurrySeconds = 30
            $script:AnswerSeconds = 2; $script:turn = 0; $script:Meanwhile = { $script:turn++ }; $w = [Diagnostics.Stopwatch]::StartNew(); $r = Send-TdReport $url '{}'; Assert-Equal "$($r.Result) $($r.Why)" 'retry No answer in 2 seconds.'; Assert-True ($w.Elapsed.TotalSeconds -lt 4 -and $script:turn -gt 10) "$($w.Elapsed.TotalSeconds) $($script:turn)"
        } finally { $script:Meanwhile = $null; $script:AnswerSeconds = $was; $script:HurrySeconds = 30; $script:SendNow = $false; $script:PendingRun = ''; $l.Close(); Remove-Item $b.Root -Recurse -Force }
    }
    It 'looks while a report waits only when that is safe, and says what it was doing' {
        $ast = [Management.Automation.Language.Parser]::ParseFile("$root\Client\Send-Touchdown.ps1", [ref]$null, [ref]$null); $of = { param($Name) ($ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq $Name }, $true)).Right.Extent.Text }
        $do = Invoke-Expression (& $of '$script:Meanwhile'); $crashed = Invoke-Expression (& $of '$crashed'); $was = $script:Said, $script:Beat.At; $atDesktop = { }; $tick = { 50 }; $nextDesktop = 0; $nextTold = 0; $watch = $true; $step = ''; $paths = 'x'; $config = 'x'
        Mock Test-TdEventTold { $true }; Mock Update-TdSetupLog { $script:did += "$Part $NoFull $($script:Beat.At)"; if ($script:breaks) { throw 'x' } }
        $ask = { param($Part, $Said) $crash = [pscustomobject]@{ Part = $Part }; $script:Said = $Said; $script:Beat.At = 'sending the reports'; $script:did = @(); $nextTold = 0; & $do; "$($script:did -join '|'), $($script:Beat.At)" }
        try {
            $script:breaks = $false; $good = 'events True the new log lines, sending the reports'; Assert-Equal (& $ask '' @{}) $good; Assert-Equal (& $ask 'sending the reports' @{}) $good; Assert-Equal (& $ask 'the new log lines' @{}) ', sending the reports' 'it hung there last time'; $tick = { 700 }; Assert-Equal (& $ask 'the new log lines' @{}) $good 'after 10 minutes again'
            Assert-Equal (& $ask '' $null) ', sending the reports' 'the first look is not for here'; $script:breaks = $true; Assert-Equal (& $ask '' @{}) $good 'also when it breaks off'
        } finally { $script:Said = $was[0]; $script:Beat.At = $was[1]; $script:EventTold = @{}; $script:breaks = $false }
    }
    It 'comes by less often only while a finished computer waits for its person and all is sent' {
        $x = [IO.File]::ReadAllText("$root\Client\Send-Touchdown.ps1"); $m = [regex]::Match($x, '\$most = (if \(\$sent -and \(Test-TdPrepared\)[^\r\n]*)'); Assert-True $m.Success; $do = [scriptblock]::Create($m.Groups[1].Value); $script:ready = $true; Mock Test-TdPrepared { $script:ready }; $tries = $script:NoteTries; $bad = $script:DropBad
        try { $script:NoteTries = @{}; $script:DropBad = $false; $sent = $true; Assert-Equal (& $do) 18; $sent = $false; Assert-Equal (& $do) 6 'something still has to go out'; $sent = $true; $script:ready = $false; Assert-Equal (& $do) 6 'a setup is going on'; $script:ready = $true; $script:NoteTries = @{ a = 1 }; Assert-Equal (& $do) 6 } finally { $script:NoteTries = $tries; $script:DropBad = $bad }
        Assert-True $x.Contains('$n -le $most -and -not $script:SendNow') 'a line that cannot wait ends the pause'
    }
    It 'tries again within a minute when the relay is starting, and after 15 minutes as before' {
        # The very lines of the loop, with a clock of our own.
        $x = [IO.File]::ReadAllText("$root\Client\Send-Touchdown.ps1"); $m = [regex]::Match($x, '(?s)\$now = & \$tick; if \(-not \$slow\).*?\$wait = \[Math\]::Min\(\$wait \* 2, 300\)'); Assert-True $m.Success; $do = [scriptblock]::Create($m.Value)
        $try = { param($Why, $Minutes) $script:LastSendError = $Why; $script:at = 0.0; $tick = { $script:at }; $slow = 0; $wait = 5; $script:at = 10.0; $gaps = @(); while ($script:at -lt $Minutes * 60) { . $do; $gaps += $nextSend - $now; $script:at = $nextSend }; $gaps }
        try {
            foreach ($why in 'HTTP 502', 'HTTP 503', 'HTTP 504', 'No answer in 100 seconds.') { $g = @(& $try $why 15); $top = ($g | Measure-Object -Maximum).Maximum; Assert-True ($top -le 60 -and $top -gt 47) "$why $top"; Assert-True (@($g | Select-Object -Last 8 | ForEach-Object { [Math]::Round($_, 3) } | Select-Object -Unique).Count -gt 4) 'not all computers at once'; Assert-True ((@(& $try $why 40) | Measure-Object -Maximum).Maximum -gt 239) 'then as before' }
            foreach ($why in 'HTTP 500', 'HTTP 403', 'Unable to connect to the remote server') { Assert-True ((@(& $try $why 15) | Measure-Object -Maximum).Maximum -gt 239) $why }
        } finally { $script:LastSendError = '' }
    }
    It 'finds an answer that waits in a full queue without taking every file apart' {
        $b = New-Box; $a = [guid]::NewGuid().ToString(); Add-TdEvent $b $ask (Ev $a started); $e = Ev $a info; $e.detail = 'Somebody wrote "type":"accepted" here.'; Add-TdEvent $b $ask $e; Assert-Equal (Test-TdUnsentDecision $b) $false 'only words in a line'
        Add-TdEvent $b $ask (Ev $a completed); Add-TdEvent $b $ask (Ev $a accepted $yes1); Assert-Equal (Test-TdUnsentDecision $b) $true; Remove-Item $b.Root -Recurse -Force
    }
    It 'a relay that does not know "declined" yet loses nothing' {
        $web = New-Web; $b = New-Box; $c2 = $ask | ConvertTo-Json -Depth 9 | ConvertFrom-Json; $c2.relayUrl = $web.Url; $web.Reply['/events'] = @{ Pick = 'param($b) @{ Code = $(if ($b -match ''"type":"(declined|junk)"'') { 400 } else { 200 }) }' }
        try {
            $a = [guid]::NewGuid().ToString(); foreach ($x in 'started', 'completed') { Add-TdEvent $b $c2 (Ev $a $x) }; Add-TdEvent $b $c2 (Ev $a declined $yes1)
            Assert-Equal (Send-TdQueue $b $c2) $false; Assert-Equal ((Queued $b | ForEach-Object type) -join ',') 'declined'; Assert-Equal (Test-TdUnsentDecision $b) $true
            $web.Reply['/events'] = @{ Code = 200 }; Assert-Equal (Send-TdQueue $b $c2) $true; Assert-Equal (Test-TdUnsentDecision $b) $false
        } finally { Stop-Web $web; Remove-Item $b.Root -Recurse -Force }
    }
    It 'a refused answer does not hold up the rest, and goes out later with a number the relay still takes' {
        $web = New-Web; $b = New-Box; $c2 = $ask | ConvertTo-Json -Depth 9 | ConvertFrom-Json; $c2.relayUrl = $web.Url; $no = @{ Pick = 'param($b) @{ Code = $(if ($b -match ''"type":"declined"'') { 400 } else { 200 }) }' }; $web.Reply['/events'] = $no; $script:HeldTries = @{}
        $got = { @($web.Seen | ForEach-Object { ($_.Body | ConvertFrom-Json).events }) }
        try {
            $a = [guid]::NewGuid().ToString(); $o = [guid]::NewGuid().ToString(); foreach ($x in 'started', 'completed') { Add-TdEvent $b $c2 (Ev $a $x) }; Add-TdEvent $b $c2 (Ev $a declined $yes1); Add-TdEvent $b $c2 (Ev $a info); Add-TdEvent $b $c2 (Ev $o started $null 'S-1-5-21-1-2-3-1002')
            Assert-Equal (Send-TdQueue $b $c2) $false; Assert-Equal $script:OnlyHeld $true; Assert-Equal ((Queued $b | ForEach-Object type) -join ',') 'declined' 'the rest is out, also of the other run'
            [void](Send-TdQueue $b $c2); $n = $web.Seen.Count; Add-TdEvent $b $c2 (Ev $a info); [void](Send-TdQueue $b $c2); Assert-Equal $web.Seen.Count ($n + 1) 'only the new line: the answer is tried slowly'
            $script:HeldTries = @{}; Add-TdEvent $b $c2 (Ev $a info); [void](Send-TdQueue $b $c2); Assert-Equal $web.Seen.Count ($n + 2) 'also after the sender started again'; $script:HeldTries[$a] = @{ Count = 1; Next = [DateTime]::MaxValue }
            Assert-Equal @(Get-Content $b.Audit | Where-Object { $_ -match 'answer-held' }).Count 1 'said once'; Assert-Equal (Test-TdUnsentDecision $b) $true 'so nothing is tidied up'
            $script:HeldTries[$a].Next = [DateTime]::MinValue; $web.Reply['/events'] = @{ Code = 500 }; Assert-Equal (Send-TdQueue $b $c2) $false; Assert-Equal $script:OnlyHeld $false 'no answer at all: everything waits, in order'
            $from = @(& $got).Count; Add-TdEvent $b $c2 (Ev $a info); $web.Reply['/events'] = @{ Code = 200 }; Assert-Equal (Send-TdQueue $b $c2) $true; $e = @(& $got | Select-Object -Skip $from); Assert-Equal (($e | ForEach-Object type) -join ',') 'declined,info'
            $top = (& $got | Select-Object -First $from | Where-Object type -ne 'declined' | Measure-Object seq -Maximum).Maximum; Assert-True ($e[0].seq -gt $top -and $e[1].seq -gt $e[0].seq) 'the relay skips older numbers'; Assert-Equal $e[0].policy.wording 'W'; Assert-Equal @(Get-ChildItem $b.Queue).Count 0
            # The run was removed by the fix script while an answer was set aside.
            $web.Reply['/events'] = $no; Add-TdEvent $b $c2 (Ev $a declined @{ decidedUtc = '2026-12-28T19:00:00Z' }); [void](Send-TdQueue $b $c2); $was = (Read-TdRun $b | Where-Object runId -eq $a).seq; Remove-Item "$($b.Runs)\*.json"; $web.Reply['/events'] = @{ Code = 200 }
            Assert-Equal (Send-TdQueue $b $c2) $true; Assert-True ((& $got)[-1].seq -gt $was)
        } finally { Stop-Web $web; Remove-Item $b.Root -Recurse -Force }
    }
    It 'keeps every refused event that says how the setup is doing, and never sends old news over newer' {
        $web = New-Web; $b = New-Box; $c2 = $ask | ConvertTo-Json -Depth 9 | ConvertFrom-Json; $c2.relayUrl = $web.Url; $script:HeldTries = @{}; $script:Told = @{}
        $got = { @($web.Seen | Where-Object { $_.Code -ne 400 } | ForEach-Object { ($_.Body | ConvertFrom-Json).events }) }; $types = { (Queued $b | ForEach-Object type) -join ',' }; $no = { param($What) $web.Reply['/events'] = @{ Pick = "param(`$b) @{ Code = `$(if (`$b -match '$What') { 400 } else { 200 }) }" } }
        try {
            $a = [guid]::NewGuid().ToString(); & $no '"type":"(started|completed)"'; foreach ($x in 'started', 'info', 'completed') { Add-TdEvent $b $c2 (Ev $a $x) }
            Assert-Equal (Send-TdQueue $b $c2) $false; Assert-Equal "$(& $types)|$script:OnlyHeld" 'started,completed|True' 'the line in between is out'; Assert-True ((Get-Content $b.Audit -Raw) -match 'did not take .{0,8}completed.{0,8}\. It is kept')
            $r = Read-TdRun $b; $r | Add-Member acceptedUtc $t -Force; $r | Add-Member closedUtc $t -Force; Assert-Equal (Get-TdNextStep $b $c2 @($r) $true) 'wait' 'nothing is tidied up'; Assert-Equal (Get-TdNextStep $b $c2 @($r) $true ([DateTime]::UtcNow.AddDays(8))) 'giveup' 'but not forever'
            $script:HeldTries = @{}; $web.Reply['/events'] = @{ Code = 200 }; $from = $web.Seen.Count; Assert-Equal (Send-TdQueue $b $c2) $true
            $e = @($web.Seen | Select-Object -Skip $from | ForEach-Object { ($_.Body | ConvertFrom-Json).events }); Assert-Equal (($e | ForEach-Object type) -join ',') 'started,completed' 'in order'; Assert-True ($e[0].seq -gt 3 -and $e[1].seq -gt $e[0].seq); Assert-Equal @(Get-ChildItem $b.Queue).Count 0
            # Held, and overtaken: the relay already heard that it is waiting again, and that the setup is finished.
            $c = [guid]::NewGuid().ToString(); $who = 'S-1-5-21-1-2-3-1002'; & $no '"status":"ok"|"type":"started"'; Add-TdEvent $b $c2 (Ev $c started $null $who); Add-TdEvent $b $c2 (Ev $c check $null $who 'a'); Add-TdEvent $b $c2 (Ev $c check $null $who 'b'); [void](Send-TdQueue $b $c2)
            $w = Ev $c check $null $who 'a'; $w.status = 'waiting'; Add-TdEvent $b $c2 $w; [void](Send-TdQueue $b $c2); Assert-Equal (& $types) 'started,check,check'
            $script:HeldTries = @{}; $n = "$($b.Queue)\$c\Held\tries.txt"; $x = Get-Content $n -Raw | ConvertFrom-Json; $x.next = 0; $x | ConvertTo-Json | Set-Content $n; $web.Reply['/events'] = @{ Code = 200 }; $from = $web.Seen.Count; Assert-Equal (Send-TdQueue $b $c2) $true
            $e = @($web.Seen | Select-Object -Skip $from | ForEach-Object { ($_.Body | ConvertFrom-Json).events }); Assert-Equal (($e | ForEach-Object { "$($_.type)$($_.itemId)" }) -join ',') 'started,checkb' 'also after the sender started again'
            Assert-Equal (Test-TdOldNews ([pscustomobject]@{ type = 'started'; seq = 5 }) @{ result = 6 }) $true; Assert-Equal (Test-TdOldNews ([pscustomobject]@{ type = 'started'; seq = 5 }) @{ phase = 6 }) $false; Assert-Equal (Test-TdOldNews ([pscustomobject]@{ type = 'accepted'; seq = 5 }) @{ result = 6 }) $false; Assert-Equal (Test-TdOldNews ([pscustomobject]@{ type = 'completed'; seq = 90; was = 5 }) @{ result = 6 }) $true
        } finally { $script:HeldTries = @{}; $script:Told = @{}; Stop-Web $web; Remove-Item $b.Root -Recurse -Force }
    }
    It 'waits when something says no to everything, and then sends it all in order' {
        $web = New-Web; $b = New-Box; $c2 = $ask | ConvertTo-Json -Depth 9 | ConvertFrom-Json; $c2.relayUrl = $web.Url; $web.Reply['/events'] = @{ Code = 400 }; $script:HeldTries = @{}; $a = [guid]::NewGuid().ToString()
        try {
            foreach ($x in 'started', 'overdue', 'completed') { Add-TdEvent $b $c2 (Ev $a $x) }; 1..30 | ForEach-Object { Add-TdEvent $b $c2 (Ev $a info) }
            Assert-Equal (Send-TdQueue $b $c2) $false; Assert-Equal $script:OnlyHeld $false 'so the sender waits longer each time'; Assert-Equal $script:LastSendError 'HTTP 400 for everything'; Assert-Equal @(Queued $b).Count 33 'nothing is lost'
            $web.Reply['/events'] = @{ Code = 200 }; $from = $web.Seen.Count; Assert-Equal (Send-TdQueue $b $c2) $true
            $e = @($web.Seen | Select-Object -Skip $from | ForEach-Object { ($_.Body | ConvertFrom-Json).events }); Assert-Equal (($e | Where-Object type -ne 'info' | ForEach-Object type) -join ',') 'started,overdue,completed'
        } finally { $script:HeldTries = @{}; Stop-Web $web; Remove-Item $b.Root -Recurse -Force }
    }
    It 'writes down when SYSTEM picked an answer up, by its own clock, and keeps that time' {
        $b = New-Box; $s = New-TdState $ask; $now = { [DateTime]::UtcNow }
        Write-TdDrop $b.Drop $s ([pscustomobject]@{ type = 'accepted'; policy = [pscustomobject]@{ name = 'P'; mode = 'text'; decidedUtc = '2020-01-01T00:00:00Z'; collectedUtc = '2020-01-01T00:00:00Z' } })
        try {
            $e = @(Read-TdDrop $b $ask)[0]; $at = $e.policy.collectedUtc; Assert-True ([Math]::Abs(((& $now) - ([DateTimeOffset]$at).UtcDateTime).TotalSeconds) -lt 20) "$at"; Assert-Equal $e.policy.decidedUtc '2020-01-01T00:00:00Z'
            Start-Sleep -Milliseconds 1100; Assert-Equal @(Read-TdDrop $b $ask)[0].policy.collectedUtc $at 'the first time counts, also when it had to be tried again'
            [void](Receive-TdDrop $b $ask); Assert-Equal (Queued $b)[-1].policy.collectedUtc $at; Assert-Equal @(Get-Content $b.Audit | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object action -eq 'accepted')[0].collectedUtc $at; Assert-Equal @($script:NotePicked.Keys | Where-Object { $_ -like "$($b.Root)*" }).Count 0
        } finally { Remove-Item $b.Root -Recurse -Force }
    }
    It 'refuses a note that has a second name' {
        $b = New-Box; $s = New-TdState $ask; $far = Join-Path $TestDrive 'far.json'; Write-TdDrop $b.Drop $s ([pscustomobject]@{ type = 'started' }); Move-Item (Get-ChildItem $b.Drop).FullName $far
        try {
            [void](New-Item -ItemType HardLink "$($b.Drop)\$(NoteName 1)" -Target $far); Write-TdDrop $b.Drop $s ([pscustomobject]@{ type = 'completed' })
            Assert-Equal (@(Read-TdDrop $b $ask | ForEach-Object type) -join ',') 'completed'; Assert-Equal @(Get-ChildItem $b.Drop).Count 0; Assert-True (Test-Path $far) 'only the link is gone'; Assert-True ((Get-Content $b.Audit -Raw) -match 'links to another file: 1')
        } finally { Remove-Item $b.Root -Recurse -Force }
    }
    It 'never follows a redirect with the report or the certificate' {
        $web = New-Web; $web.Reply['/other'] = @{ Code = 200 }
        try { foreach ($code in 301, 302, 303, 307, 308) { $web.Reply['/events'] = @{ Code = $code; Location = "$($web.Url)/other" }; Assert-Equal (Send-TdReport $web.Url '{}').Result 'retry' "$code" }; Assert-Equal (($web.Seen | ForEach-Object Path | Select-Object -Unique) -join ',') '/events'; $web.Reply['/events'] = @{ Code = 200 }; Assert-Equal (Send-TdReport $web.Url '{}').Result 'ok' } finally { Stop-Web $web }
    }
    It 'never tidies up before the policy is answered and the answer is sent' {
        $b = New-Box; $now = [DateTime]::UtcNow; $done = { param($Days, $More) $r = @{ sid = $sid; result = 'completed'; finishedUtc = $now.AddDays(-$Days).ToString('o') }; if ($More) { foreach ($k in $More.Keys) { $r[$k] = $More[$k] } }; [pscustomobject]$r }
        $step = { param($r, $sent = $true, $c = $ask) Get-TdNextStep $b $c @($r) $sent $now }
        Assert-Equal (& $step (& $done 1)) 'stay'; Assert-Equal (& $step (& $done 8)) 'rest' 'never answered'; Assert-Equal (& $step (& $done 400)) 'rest'
        Assert-Equal (& $step (& $done 1 @{ declines = @($t) })) 'rest' 'declined'; Assert-Equal (& $step (& $done 90 @{ declines = @($t) })) 'rest'
        $ok = @{ acceptedUtc = $t; closedUtc = $t }; Assert-Equal (& $step (& $done 1 $ok)) 'tidy'; Assert-Equal (& $step (& $done 1 $ok) $false) 'wait'; Assert-Equal (& $step (& $done 8 $ok) $false) 'giveup'
        Assert-Equal (& $step (& $done 8 @{ acceptedUtc = $t })) 'tidy' 'accepted, and the last note got lost'; Assert-Equal (& $step (& $done 1) $true $config) 'stay' 'no policy: as before'; Assert-Equal (& $step (& $done 8) $true $config) 'tidy'
        $other = & $done 1 $ok; $other.sid = 'S-1-5-21-1-2-3-1002'; Assert-Equal (& $step @((& $done 9), $other)) 'rest' 'someone else finishing does not settle it'
        Add-TdEvent $b $ask (Ev ([guid]::NewGuid().ToString()) accepted $yes1); Assert-Equal (& $step (& $done 30 $ok) $false) 'wait' 'an answer that was not sent stays'; Remove-Item $b.Root -Recurse -Force
    }
}

Describe 'Someone filling the drop folder' {
    $t = '2026-12-26T19:00:00Z'; $script:token = ''; Mock Get-TdResetToken { $script:token }
    function script:Go { param($Box, $Who, $Type = 'started', $Run = [guid]::NewGuid().ToString()) Add-TdEvent $Box $config ([pscustomobject]@{ runId = $Run; sid = $Who; startedUtc = $t; timeUtc = $t; type = $Type; itemId = ''; status = ''; detail = '' }) }
    It 'cannot start endless setups, while a second person and a reset still can' {
        $b = New-Box; $script:Told = @{}
        for ($i = 0; $i -lt 30; $i++) { Go $b 'S-1-5-21-1-1-1-1' }; Assert-Equal @(Read-TdRun $b).Count 1 'one person, one run'
        for ($i = 0; $i -lt 30; $i++) { Go $b 'S-1-5-32-544' }; Assert-Equal @(Read-TdRun $b).Count 4 'nobody knows who this is'; Assert-Equal @(Get-ChildItem $b.Queue -Directory).Count 4
        Assert-Equal @(Get-Content $b.Audit | Where-Object { $_ -match 'Too many new runs' }).Count 1 'said once'
        Go $b 'S-1-5-21-1-1-1-2'; Assert-Equal @(Read-TdRun $b).Count 5; $script:token = 'new'; Go $b 'S-1-5-21-1-1-1-1'; Go $b 'S-1-5-32-544'; Assert-Equal @(Read-TdRun $b).Count 7; Go $b 'S-1-5-32-544'; Go $b 'S-1-5-32-544'; Go $b 'S-1-5-32-544'; Assert-Equal @(Read-TdRun $b).Count 9
        foreach ($f in Get-ChildItem $b.Runs) { $r = Get-Content $f.FullName -Raw | ConvertFrom-Json; $r.firstSeenUtc = [DateTime]::UtcNow.AddHours(-25).ToString('o'); $r | ConvertTo-Json | Set-Content $f.FullName }
        Go $b 'S-1-5-32-544'; Assert-Equal @(Read-TdRun $b).Count 10 'a day later'; $script:token = ''; Remove-Item $b.Root -Recurse -Force
    }
    It 'cannot repeat the events that send messages' {
        $b = New-Box; $r = [guid]::NewGuid().ToString(); foreach ($x in 'started', 'started', 'overdue', 'overdue', 'completed', 'completed') { Go $b $me $x $r }
        $types = (Get-ChildItem "$($b.Queue)\$r" -Filter *.json | Sort-Object Name | ForEach-Object { (Get-Content $_.FullName -Raw | ConvertFrom-Json).type }) -join ','; Assert-Equal $types 'started,resumed,overdue,completed'
        for ($i = 0; $i -lt 40; $i++) { $e = [pscustomobject]@{ runId = $r; sid = $me; startedUtc = $t; timeUtc = $t; type = 'declined'; itemId = ''; status = ''; detail = ''; policy = (ConvertTo-TdPolicy ([pscustomobject]@{ decidedUtc = ([DateTime]'2026-12-26').AddMinutes($i).ToString('o') })) }; Add-TdEvent $b $config $e }
        Assert-Equal @((Read-TdRun $b).declines).Count 20; Remove-Item $b.Root -Recurse -Force
    }
    It 'is kept small, and only notes are ever deleted in it' {
        $b = New-Box; $s = New-TdState $config; [void](New-Item -ItemType Directory "$($b.Drop)\folder"); [IO.File]::WriteAllText("$($b.Drop)\big.txt", 'x' * 100KB)
        for ($i = 0; $i -lt 1100; $i++) { [IO.File]::WriteAllText("$($b.Drop)\$(NoteName $i)", 'junk') }
        [void]@(Read-TdDrop $b $config); Assert-Equal (@(Get-ChildItem $b.Drop -Force | Sort-Object Name | ForEach-Object Name) -join ',') 'big.txt,folder' 'the oldest 200 are read, the other notes are thrown away, and what is not a note is never touched'
        [void]@(Read-TdDrop $b $config); Assert-Equal @(Get-Content $b.Audit).Count 3 'and it does not fill the log'; Remove-Item $b.Root -Recurse -Force
    }
    It 'counts the 200 for each person, so nobody has to wait for someone else' {
        $b = New-Box; $s = New-TdState $config; $was = $script:MaxDropsPerPass; $script:MaxDropsPerPass = 3
        try {
            for ($i = 0; $i -lt 6; $i++) { Write-TdDrop $b.Drop $s ([pscustomobject]@{ type = 'info' }) }; for ($i = 0; $i -lt 2; $i++) { Write-TdDrop $b.Drop $s ([pscustomobject]@{ type = 'paused' }) }
            Mock Get-TdNoteOwner { $n = [int]([IO.Path]::GetFileName($Stream.Name).Split('-')[1]); if ($n -gt $script:TdLate) { 'S-1-5-21-1-1-1-2' } else { 'S-1-5-21-1-1-1-1' } }
            $script:TdLate = [int](@(Get-ChildItem $b.Drop | Sort-Object Name)[5].Name.Split('-')[1])          # the last two are of someone else
            $x = @(Read-TdDrop $b $config); Assert-Equal (($x | ForEach-Object type) -join ',') 'info,info,info,paused,paused' 'the second person is not behind the first'
            Assert-Equal (($x | ForEach-Object { $_.sid[-1] }) -join '') '11122'; Assert-Equal @(Read-TdDrop $b $config).Count 3 'the rest comes next time'
        } finally { $script:MaxDropsPerPass = $was; Remove-Item $b.Root -Recurse -Force }
    }
    It 'never goes through a link, and leaves a folder of someone else alone' {
        $b = New-Box; $far = Join-Path ([IO.Path]::GetTempPath()) "td-$([guid]::NewGuid())"; [void](New-Item -ItemType Directory $far); $script:Told = @{}; $script:DropBad = $false
        try {
            Set-Content "$far\$(NoteName 1)" 'keep'; [IO.Directory]::Delete($b.Drop); [void](New-Item -ItemType Junction $b.Drop -Target $far)
            Assert-Equal (Receive-TdDrop $b $config) 0; Assert-Equal (Get-Content "$far\$(NoteName 1)") 'keep' 'what the link pointed to is still there'; Assert-Equal (Test-TdNewNote $b) $false
            Assert-True (-not ((Get-Item $b.Drop -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) 'a real folder again'; Write-TdDrop $b.Drop (New-TdState $config) ([pscustomobject]@{ type = 'started' }); Assert-Equal (Receive-TdDrop $b $config) 1 'and it works'
            Write-TdDrop $b.Drop (New-TdState $config) ([pscustomobject]@{ type = 'started' }); Assert-Equal (Open-TdDrop $b @('S-1-5-18')) $null 'it belongs to someone else'; Assert-Equal (Test-TdNewNote $b) $false; Assert-Equal @(Get-ChildItem $b.Drop).Count 1
            Assert-Equal @(Get-Content $b.Audit | Where-Object { $_ -match 'drop folder was not safe' }).Count 2 'each reason once'
            # Somebody keeps the folder open, so that nobody else can read it. IT hears about it once, after 2 minutes.
            & { function Open-TdDrop { $script:DropBad = $true; $script:DropWhy = 'It could not be opened.'; if ($null -eq $script:DropSince) { $script:DropSince = $script:Clock.Elapsed.TotalSeconds } }
                $r = [guid]::NewGuid().ToString(); Add-TdEvent $b $config ([pscustomobject]@{ runId = $r; sid = $me; startedUtc = ''; type = 'started'; timeUtc = [DateTime]::UtcNow.ToString('o'); itemId = ''; status = ''; detail = '' }); $said = { @(Get-ChildItem $b.Queue -Recurse -Filter *.json | Where-Object { (Get-Content $_.FullName -Raw) -match 'could not be read for 2 minutes. They wait' }).Count }
                $script:DropSince = $null; [void](Receive-TdDrop $b $config); Assert-Equal (& $said) 0; $script:DropSince = $script:Clock.Elapsed.TotalSeconds - 121; foreach ($n in 1, 2) { [void](Receive-TdDrop $b $config) }; Assert-Equal (& $said) 1 }
            $open = Open-TdDrop $b; Assert-Equal $script:DropSince $null; $open.Dispose()
            $open = Open-TdDrop $b; try { $moved = $true; try { [IO.Directory]::Move($b.Drop, "$($b.Drop)2") } catch { $moved = $false }; Assert-Equal $moved $false 'nobody can move it while it is used'; Write-TdDrop $b.Drop (New-TdState $config) ([pscustomobject]@{ type = 'started' }); Assert-Equal @(Get-ChildItem $b.Drop).Count 2 'and notes still come in' } finally { $open.Dispose() }
        } finally { $script:DropBad = $false; Remove-Item $b.Root, $far -Recurse -Force }
    }
    It 'believes a note only when Windows says that it has one name' {
        $b = New-Box; $script:Told = @{}; Write-TdDrop $b.Drop (New-TdState $config) ([pscustomobject]@{ type = 'started' })
        try { $script:names = -1; Mock Get-TdLinkCount { $script:names }; foreach ($n in 1, 2) { Assert-Equal (Receive-TdDrop $b $config) 0 }; Assert-Equal @(Get-ChildItem $b.Drop).Count 1 'it waits'; Assert-Equal (Test-TdNewNote $b) $false; Assert-Equal @(Get-Content $b.Audit).Count 1; $script:names = 1; Assert-Equal (Receive-TdDrop $b $config) 1 } finally { Remove-Item $b.Root -Recurse -Force }
    }
    It 'a file someone keeps open does not hold up the rest' {
        $b = New-Box; $hold = @(1..205 | ForEach-Object { [IO.File]::Open("$($b.Drop)\$(NoteName $_)", 'Create', 'Write', 'None') })
        try { Write-TdDrop $b.Drop (New-TdState $config) ([pscustomobject]@{ type = 'started' }); Assert-Equal @(Read-TdDrop $b $config).Count 1 } finally { $hold | ForEach-Object { $_.Dispose() }; Remove-Item $b.Root -Recurse -Force }
    }
}

Describe 'The about details' {
    It 'names the kind of computer' {
        Assert-Equal (Get-TdDeviceType 'Dell Inc.' 'Latitude 5450' @(10) 2) 'laptop'; Assert-Equal (Get-TdDeviceType 'LENOVO' '21HM' @(31) 0) 'laptop'; Assert-Equal (Get-TdDeviceType 'HP' 'EliteDesk' @(35) 1) 'desktop'
        Assert-Equal (Get-TdDeviceType 'Microsoft Corporation' 'Virtual Machine' @(3) 1) 'virtual machine'; Assert-Equal (Get-TdDeviceType 'VMware, Inc.' 'VMware7,1' @(1) 0) 'virtual machine'; Assert-Equal (Get-TdDeviceType 'Microsoft Corporation' 'Surface Laptop 7' @(9) 2) 'laptop'; Assert-Equal (Get-TdDeviceType '' '' @() 0) ''
    }
    It 'reads this computer, and an email only when it is one' {
        $a = Get-TdAboutDevice $config ([pscustomobject]@{ user = 'pat@contoso.com' }); Assert-Equal (@($a.Keys) -join ',') 'email,deviceType,manufacturer,model,windows,build,groupTag,touchdownVersion'; Assert-Equal $a.email 'pat@contoso.com'; Assert-True ($a.windows -match '^Windows 1\d'); Assert-Equal $a.touchdownVersion '1.0.0'; Assert-True ([bool]$a.deviceType)
        foreach ($u in 'CONTOSO\pat', '', 'S-1-5-21-1') { Assert-Equal (Get-TdAboutDevice $config ([pscustomobject]@{ user = $u })).email '' }
    }
    It 'finds a group tag only where there is one' {
        $f = [IO.Path]::GetTempFileName(); try { Set-Content $f '{"CloudAssignedTenantId":"x"}'; Assert-Equal (Get-TdGroupTag $f 'HKCU:\none') ''; Set-Content $f '{"GroupTag":"Sales-Laptops"}'; Assert-Equal (Get-TdGroupTag $f 'HKCU:\none') 'Sales-Laptops' } finally { Remove-Item $f }
    }
    It 'goes out with setup and started, and nothing else' {
        $b = New-Box; Start-TdSetupRun $b $config; $r = [guid]::NewGuid().ToString(); foreach ($x in 'started', 'info') { Add-TdEvent $b $config ([pscustomobject]@{ runId = $r; sid = $me; startedUtc = '2026-12-26T19:00:00Z'; timeUtc = '2026-12-26T19:00:00Z'; type = $x; itemId = ''; status = ''; detail = '' }) }
        $e = @(Get-ChildItem $b.Queue -Recurse -Filter *.json | Sort-Object Name | ForEach-Object { Get-Content $_.FullName -Raw | ConvertFrom-Json }); Assert-Equal (($e | ForEach-Object { "$($_.type):$([bool](Get-TdProp $_ 'about'))" }) -join ',') 'setup:True,started:True,info:False'; Remove-Item $b.Root -Recurse -Force
    }
}

Describe 'The Intune fix script' {
    # Everything that would touch this computer is replaced. It works on a pretend folder and registry key.
    $k = "HKCU:\Software\TouchdownTest-fix-$PID"; $b = New-Box; $global:TdTestTasks = 2; $global:TdTestStarted = 0
    function script:Get-ScheduledTask { [CmdletBinding()] param($TaskPath, $TaskName) for ($i = 0; $i -lt $global:TdTestTasks; $i++) { [pscustomobject]@{ TaskName = "t$i" } } }
    function script:Start-ScheduledTask { [CmdletBinding()] param([Parameter(ValueFromPipeline)]$InputObject) process { $global:TdTestStarted++ } }
    function script:Stop-Process { throw 'nothing to stop here' }
    $fix = { param($By) if (Test-Path $k) { Remove-Item $k -Recurse -Force }; [void](New-Item $k); Set-ItemProperty $k Version '1.0.0'; Set-ItemProperty $k Status 'failed'; if ($By) { Set-ItemProperty $k InstalledBy $By }; $say = & "$root\Remediation\Fix-Touchdown.ps1" -Key $k -Root $b.Root -Temp $b.Root -Owners $me; [pscustomobject]@{ Say = "$say"; Code = $LASTEXITCODE; Reg = Get-ItemProperty $k } }
    try {
        It 'says clearly when nothing would bring Touchdown back' {
            $x = & $fix 'app'; Assert-Equal $x.Code 0; Assert-True ($x.Say -match '^Marked for reinstall'); Assert-Equal (Get-TdProp $x.Reg 'Version') ''
            foreach ($by in 'script', '') { $x = & $fix $by; Assert-Equal $x.Code 1; Assert-True ($x.Say -match '^NOT fixed.*platform script.*Assign the Touchdown app') $x.Say }
        }
        It 'restarts without losing an answer that was not sent' {
            foreach ($n in 'Install-Touchdown.ps1', 'Start-Touchdown.ps1', 'Send-Touchdown.ps1', 'touchdown.json') { Set-Content "$($b.Root)\$n" 'x' }
            $r = [guid]::NewGuid().ToString(); Add-TdEvent $b $config ([pscustomobject]@{ runId = $r; sid = $me; startedUtc = '2026-12-26T19:00:00Z'; timeUtc = '2026-12-26T19:00:00Z'; type = 'accepted'; itemId = ''; status = ''; detail = '' })
            $x = & $fix 'script'; Assert-Equal "$($x.Say)|$($x.Code)|$($global:TdTestStarted)" 'Restarted.|0|2'; Assert-True ([bool]$x.Reg.ResetToken); Assert-Equal @(Read-TdRun $b).Count 0
            $web = New-Web; try { $web.Reply['/events'] = @{ Code = 200 }; $c2 = $config | ConvertTo-Json -Depth 9 | ConvertFrom-Json; $c2.relayUrl = $web.Url; Assert-Equal (Send-TdQueue $b $c2) $true; Assert-Equal ($web.Seen[0].Body | ConvertFrom-Json).events[0].type 'accepted' } finally { Stop-Web $web }
        }
        # A run of a person, as the sender keeps it. Hours: since they signed in. Quiet: minutes since something moved.
        $run = { param($Hours, $Quiet, $More = @{}) Remove-Item "$($b.Runs)\*.json"; $r = @{ runId = 'r'; sid = 'S-1-5-21-1-2-3-1001'; result = ''; firstSeenUtc = [DateTime]::UtcNow.AddHours(-$Hours).ToString('o'); activeUtc = [DateTime]::UtcNow.AddMinutes(-$Quiet).ToString('o') }; foreach ($n in $More.Keys) { $r[$n] = $More[$n] }; $r | ConvertTo-Json | Set-Content "$($b.Runs)\r.json" }
        $mark = { param($Status) if (Test-Path $k) { Remove-Item $k -Recurse -Force }; [void](New-Item $k); Set-ItemProperty $k Status $Status; Set-ItemProperty $k Version '1.0.0'; Set-ItemProperty $k InstalledUtc ([DateTime]::UtcNow.AddDays(-9).ToString('o')) }
        It 'counts from the sign-in of that person, not from the install, and leaves a busy setup alone' {
            $see = { param($Status = 'Installed') & $mark $Status; $say = & "$root\Remediation\Detect-Touchdown.ps1" -Key $k -Root $b.Root -PersonHours $here; "$LASTEXITCODE $say" }; $here = 0
            Remove-Item "$($b.Runs)\*.json" -ErrorAction SilentlyContinue; Assert-Equal (& $see) '0 Nobody has signed in yet.'; & $run 90 90 @{ sid = 'S-1-5-18' }; Assert-Equal (& $see) '0 Nobody has signed in yet.' 'on a shelf for days'
            $here = 3; Assert-Equal (& $see) '0 Nobody has signed in yet.' 'just started'; $here = 9.5; Assert-Equal (& $see) '1 Someone signed in 9 hours ago, but their checklist never started.'; $here = 0
            & $run 1 0; Assert-Equal (& $see) '0 Someone is being set up right now.'; & $run 9 10; Assert-Equal (& $see) '0 Someone is being set up right now.'; Assert-Equal (& $see 'failed') '0 Someone is being set up right now.'
            & $run 3 100; Assert-Equal (& $see) '0 In progress.'; & $run 9 100; Assert-Equal (& $see) '1 Not finished after 9 hours.'; & $run 9 100 @{ result = 'failed' }; Assert-True ((& $see 'failed') -like '1 Not finished. Gave up*'); Assert-True ((& $see 'completed') -like '0 Finished*')
            $global:TdTestTasks = 1; try { Assert-Equal (& $see) '1 A scheduled task is missing.' } finally { $global:TdTestTasks = 2 }
        }
        It 'does nothing in the middle of a setup, or before anyone signed in' {
            $go = { param($Status = 'Installed', $Who = $me) & $mark $Status; $say = & "$root\Remediation\Fix-Touchdown.ps1" -Key $k -Root $b.Root -Temp $b.Root -Owners $Who -PersonHours $here; "$LASTEXITCODE $say|$(Get-TdProp (Get-ItemProperty $k) 'ResetToken' 'same')|$(@(Get-ChildItem $b.Runs -Filter *.json).Count)" }
            $here = 0; & $run 9 10; Assert-Equal (& $go) '0 Someone is being set up right now. Nothing was changed.|same|1'; & $run 9 100 @{ sid = 'S-1-5-18' }; Assert-Equal (& $go) '0 Nobody has signed in yet. Nothing was changed.|same|1'
            $here = 9; Assert-True ((& $go) -match '^0 Restarted\.') 'signed in for hours, but the checklist never started'; $here = 0
            & $run 9 100; Assert-True ((& $go) -match '^0 Restarted\.\|[0-9a-f-]{36}\|0$')
        }
        It 'throws away waiting notes of the old progress, but not an answer to the policy' {
            $s = New-TdState $config; foreach ($x in 'started', 'accepted', 'declined', 'completed') { Write-TdDrop $b.Drop $s ([pscustomobject]@{ type = $x }) }; Set-Content "$($b.Drop)\junk.json" 'x'; & $run 9 100; & $mark 'failed'
            Assert-Equal "$(& "$root\Remediation\Fix-Touchdown.ps1" -Key $k -Root $b.Root -Temp $b.Root -Owners $me)" 'Restarted.'; Assert-Equal (@(Get-ChildItem $b.Drop | Sort-Object Name | ForEach-Object { (Get-Content $_.FullName -Raw | ConvertFrom-Json).type }) -join ',') 'accepted,declined'; Remove-Item "$($b.Drop)\*.json"
        }
        It 'uses nothing from a folder, a file or a link that someone else made' {
            $go = { param($Who = $me) & $mark 'failed'; "$(& "$root\Remediation\Fix-Touchdown.ps1" -Key $k -Root $b.Root -Temp $b.Root -Owners $Who)" }; & $run 9 100
            Assert-True ((& $go 'S-1-5-18') -match '^NOT fixed\. The Touchdown files are gone'); Assert-Equal @(Get-ChildItem $b.Runs -Filter *.json).Count 1 'nothing in it was touched'
            $far = Join-Path $TestDrive 'far'; [void](New-Item -ItemType Directory $far -Force); Set-Content "$far\keep.json" 'x'
            [void](New-Item -ItemType Junction "$($b.Root)\Checks" -Target $far); try { Assert-True ((& $go) -match '^NOT fixed') 'a link among the files' } finally { [IO.Directory]::Delete("$($b.Root)\Checks") }
            Remove-Item $b.Runs -Recurse -Force; [void](New-Item -ItemType Junction $b.Runs -Target $far); try { Assert-True ((& $go) -match '^NOT fixed'); Assert-True (Test-Path "$far\keep.json") 'nothing behind the link was removed' } finally { [IO.Directory]::Delete($b.Runs); [void](New-Item -ItemType Directory $b.Runs) }
            Assert-Equal (& $go) 'Restarted.'
        }
        It 'the sender notes when something last moved, but not for health lines' {
            $x = New-Box; $id = [guid]::NewGuid().ToString(); $e = { param($Type, $Detail = '') Add-TdEvent $x $config ([pscustomobject]@{ runId = $id; sid = $me; startedUtc = '2026-12-26T19:00:00Z'; timeUtc = '2026-12-26T19:00:00Z'; type = $Type; itemId = ''; status = ''; detail = $Detail }) }
            & $e started; $r = Read-TdRun $x; Assert-True ([bool]$r.activeUtc); $was = $r.activeUtc; Start-Sleep -Milliseconds 30; & $e info 'Health: fine.'; & $e info 'Nothing has moved for 15 minutes.'; Assert-Equal (Read-TdRun $x).activeUtc $was; & $e info 'Google Chrome is installing.'; Assert-True ((Read-TdRun $x).activeUtc -ne $was); Remove-Item $x.Root -Recurse -Force
        }
        It 'installs again from its own files when only the tasks are missing, and the package says where it came from' {
            $t = Get-Content "$root\Remediation\Fix-Touchdown.ps1" -Raw; Assert-True ($t -match 'Install-Touchdown\.ps1" -InstalledBy'); Assert-True ((Get-Content "$root\Lib\Touchdown.Build.ps1" -Raw) -match 'Install-Touchdown\.ps1" -InstalledBy script'); Assert-True ((Get-Content "$root\Client\Install-Touchdown.ps1" -Raw) -match 'Name InstalledBy -Value')
        }
    } finally { Remove-Item $k -Recurse -Force -ErrorAction SilentlyContinue; Remove-Item $b.Root -Recurse -Force -ErrorAction SilentlyContinue; foreach ($n in 'Get-ScheduledTask', 'Start-ScheduledTask', 'Stop-Process') { Remove-Item "function:script:$n" -ErrorAction SilentlyContinue }; Remove-Variable TdTestTasks, TdTestStarted -Scope Global }
}

Describe 'Late, second and stuck people' {
    $t = '2026-12-26T19:00:00Z'; $sid = 'S-1-5-21-1-2-3-1001'; $two = 'S-1-5-21-1-2-3-1002'; Mock Get-TdResetToken { '' }
    $ask = $json.Replace('"items":[', '"accept":{"mode":"text","title":"P","text":"T","allowDecline":true},"items":[') | ConvertFrom-Json
    function script:Go2 { param($Box, $Run, $Type, $Item = '', $Decided, $When = $t) $e = [pscustomobject]@{ runId = $Run; sid = $sid; startedUtc = $t; type = $Type; timeUtc = $When; itemId = $Item; status = 'ok'; detail = '' }; if ($Decided) { $e | Add-Member policy (ConvertTo-TdPolicy ([pscustomobject]@{ name = 'P'; mode = 'text'; decidedUtc = $Decided })) }; Add-TdEvent $Box $ask $e }
    function script:Said2 { param($Box) @(Get-ChildItem $Box.Queue -Recurse -Filter *.json | Sort-Object Name | ForEach-Object { (Get-Content $_.FullName -Raw | ConvertFrom-Json).type }) -join ',' }
    It 'takes an answer to a policy that came after the window closed as done, once' {
        $b = New-Box; $r = [guid]::NewGuid().ToString(); foreach ($x in 'started', 'completed', 'done', 'done', 'info') { Go2 $b $r $x }; Assert-Equal (Said2 $b) 'started,completed,done'
        Go2 $b $r declined '' '2026-12-27T19:00:00Z'; Go2 $b $r declined '' '2026-12-27T19:00:00Z'
        Go2 $b $r accepted '' '2026-12-28T19:00:00Z'; Assert-Equal (Test-TdRunClosed $ask (Read-TdRun $b)) $false 'the window is still open'
        Go2 $b $r accepted '' '2026-12-28T19:00:00Z'; foreach ($x in 'done', 'done', 'completed', 'info') { Go2 $b $r $x }
        Assert-Equal (Said2 $b) 'started,completed,done,declined,accepted,done'; Assert-Equal (Test-TdRunClosed $ask (Read-TdRun $b)) $true; Remove-Item $b.Root -Recurse -Force
    }
    It 'a run we gave up on can still be finished and answered' {
        $b = New-Box; $r = [guid]::NewGuid().ToString(); Go2 $b $r started; Set-Used $b 49; Stop-TdOldRun $b $ask; Assert-Equal (Read-TdRun $b).result 'failed'
        foreach ($x in 'started', 'overdue', 'info') { Go2 $b $r $x }; Assert-Equal (Said2 $b) 'started,failed' 'nothing else is added'
        Go2 $b $r check a; Go2 $b $r check b; Go2 $b $r completed; Go2 $b $r completed; Go2 $b $r accepted '' $t; Go2 $b $r done
        Assert-Equal (Said2 $b) 'started,failed,check,check,completed,accepted,done'; $x = Read-TdRun $b; Assert-Equal "$($x.result)|$($x.acceptedUtc)|$($x.closedUtc)" "completed|$t|$t"
        Assert-True ((Get-Content (Get-ChildItem $b.Logs -Filter *.html).FullName -Raw) -match 'Setup finished'); Remove-Item $b.Root -Recurse -Force
    }
    It 'does not tidy up under an open window, but not forever' {
        $b = New-Box; $now = [DateTime]::UtcNow; $bad = { param($Days) [pscustomobject]@{ sid = $sid; result = 'failed'; finishedUtc = $now.AddDays(-$Days).ToString('o') } }
        $step = { param($Days, $Open) Get-TdNextStep $b $ask @(& $bad $Days) $true $now -Windows $Open }
        Assert-Equal (& $step 1 @($sid)) 'stay'; Assert-Equal (& $step 1 @()) 'tidy' 'closed'; Assert-Equal (& $step 1 @($two)) 'tidy' 'the window of someone else'; Assert-Equal (& $step 8 @($sid)) 'tidy' 'after 7 days'
        Write-TdDrop $b.Drop (New-TdState $ask) ([pscustomobject]@{ type = 'accepted' }); Assert-Equal (& $step 1 @()) 'wait' 'an answer is still in the drop folder'; Remove-Item $b.Root -Recurse -Force
        $win = { [pscustomobject]@{ Name = 'powershell.exe'; CommandLine = 'powershell.exe -File "C:\x\Start-Touchdown.ps1"'; Sid = $sid }; [pscustomobject]@{ Name = 'explorer.exe'; CommandLine = ''; Sid = $two } }; $runs = @([pscustomobject]@{ sid = $sid }, [pscustomobject]@{ sid = $two })
        Assert-Equal (@(Get-TdWindowOwner $runs $win) -join ',') $sid; Assert-Equal @(Get-TdWindowOwner $runs { throw 'x' }).Count 2 'when unsure, it is open'; Assert-Equal @(Get-TdWindowOwner @() { throw 'not asked' }).Count 0
    }
    It 'does not tidy up while a second person is still being set up' {
        $b = New-Box; $now = [DateTime]::UtcNow; $ok = [pscustomobject]@{ sid = $sid; result = 'completed'; finishedUtc = $now.AddDays(-1).ToString('o'); acceptedUtc = $t; closedUtc = $t }; $on = { param($Who) [pscustomobject]@{ sid = $Who; result = '' } }
        $step = { param($Active, $Sent = $true) Get-TdNextStep $b $ask @($ok) $Sent $now -Active $Active }
        Assert-Equal (& $step @()) 'tidy'; Assert-Equal (& $step @(& $on $two)) 'stay'; Assert-Equal (& $step @(& $on 'S-1-12-1-5-6-7-8') $false) 'stay'
        Assert-Equal (& $step @(& $on 'S-1-5-18')) 'tidy' 'the computer itself is not a person'; Assert-Equal (& $step @(& $on $sid)) 'tidy' 'a left-over run of the same person'; Remove-Item $b.Root -Recurse -Force
    }
    It 'only brings a window back for the person who is signed in' {
        $c = [pscustomobject]@{ accept = [pscustomobject]@{ text = 'T'; mustAnswer = $true } }; $run = @([pscustomobject]@{ sid = $sid; result = 'completed' })
        $desk = { param($Who) [pscustomobject]@{ Name = 'explorer.exe'; CommandLine = 'explorer.exe'; Sid = $Who } }; $win = { param($Who) [pscustomobject]@{ Name = 'powershell.exe'; CommandLine = 'powershell.exe -File "C:\x\Start-Touchdown.ps1"'; Sid = $Who } }
        Assert-Equal (Test-TdWindowMissing $c $run { & $desk $two }) $false 'someone else is at the desktop'; Assert-Equal (Test-TdWindowMissing $c $run { & $desk $sid }) $true
        Assert-Equal (Test-TdWindowMissing $c $run { & $desk $sid; & $desk $two; & $win $two }) $true 'the open window belongs to someone else'; Assert-Equal (Test-TdWindowMissing $c $run { & $desk $sid; & $win $sid }) $false
        if (Get-Process explorer -ErrorAction SilentlyContinue) { Assert-True (@(Get-TdPersonProcess | Where-Object Name -eq 'explorer.exe' | ForEach-Object Sid) -contains $me) 'reads the real desktop' }
    }
}

Describe 'Notes that cannot be handled' {
    It 'a locked log does not stop anything, and its lines are written later' {
        $b = New-Box; $s = New-TdState $config; Write-TdAudit $b 'started'; $lock = [IO.File]::Open($b.Audit, 'Open', 'Read', 'None')
        try { Write-TdDrop $b.Drop $s ([pscustomobject]@{ type = 'completed' }); Assert-Equal (Receive-TdDrop $b $config) 1; Assert-Equal (Read-TdRun $b).result 'completed'; Assert-Equal @(Get-ChildItem $b.Drop).Count 0 } finally { $lock.Dispose() }
        Write-TdAudit $b 'sent'; Assert-Equal ((Get-Content $b.Audit | ForEach-Object { ($_ | ConvertFrom-Json).action }) -join ',') 'started,completed,sent'; Remove-Item $b.Root -Recurse -Force
    }
    It 'sorts its own lines the way the live page does' {
        $of = { param($Text) (Get-TdTraceWords 'info' @{ detail = $Text }).Component }
        foreach ($x in 'Joining Microsoft Entra ID FAILED.', 'Signing in to Microsoft Entra ID for the computer FAILED.', 'The computer is joined to Microsoft Entra ID.', 'Joining Microsoft Entra FAILED.') { Assert-Equal (& $of $x) 'Computer' $x }
        foreach ($x in 'Do not disturb is off.', 'Do Not Disturb is off.', 'Turning off Do not disturb.', 'Signed in to Windows.') { Assert-Equal (& $of $x) 'Person' $x }
        foreach ($x in 'Intune Management Extension is running, version 1.2.', 'Intune Management Extension service: running.') { Assert-Equal (& $of $x) 'Intune' $x }; Assert-Equal (& $of 'Microsoft 365 Apps are on the computer, version 16.0.') 'App'
        Assert-Equal (Get-TdTraceWords 'completed' @{}).Text 'Apps and sign-ins are done.'; Assert-Equal (Get-TdTraceWords 'policy' @{}).Text 'Policy opened.'; Assert-Equal (Get-TdTraceWords 'send-delayed' @{ reason = 'HTTP 500' }).Text 'Could not reach the relay. Trying again. HTTP 500'
    }
    It 'keeps a note until it is handled, in order, and one bad note does not hold up the rest forever' {
        $b = New-Box; $a = New-TdState $config; $o = New-TdState $config; $script:did = @(); $script:bad = 'info'
        Mock Add-TdEvent { if ($Event.type -eq $script:bad) { throw 'the disk is full' }; $script:did += $Event.type }
        try {
            foreach ($x in 'info', 'completed') { Write-TdDrop $b.Drop $a ([pscustomobject]@{ type = $x }) }; Write-TdDrop $b.Drop $o ([pscustomobject]@{ type = 'started' })
            Assert-Equal (Receive-TdDrop $b $config) 1; Assert-Equal ($script:did -join ',') 'started' 'another run goes on, the same run waits'; Assert-Equal @(Get-ChildItem $b.Drop).Count 2
            for ($i = 0; $i -lt 20; $i++) { [void](Receive-TdDrop $b $config) }; Assert-Equal ($script:did -join ',') 'started,completed'; Assert-Equal @(Get-ChildItem $b.Drop).Count 1 'the bad one is still there'
            Assert-Equal @(Get-Content $b.Audit | Where-Object { $_ -match 'could not be handled' }).Count 1 'said once'
            (Get-ChildItem $b.Drop).LastWriteTimeUtc = [DateTime]::UtcNow.AddDays(-2); [void](Receive-TdDrop $b $config); Assert-Equal @(Get-ChildItem $b.Drop).Count 0 'thrown away after a day'
            $script:did = @(); $script:bad = 'completed'; foreach ($x in 'completed', 'accepted', 'done') { Write-TdDrop $b.Drop $a ([pscustomobject]@{ type = $x }) }
            [void](Receive-TdDrop $b $config); Assert-Equal $script:did.Count 0; $script:bad = ''; Assert-Equal (Receive-TdDrop $b $config) 3; Assert-Equal ($script:did -join ',') 'completed,accepted,done'; Assert-Equal @(Get-ChildItem $b.Drop).Count 0
        } finally { Remove-Item $b.Root -Recurse -Force }
    }
}

Describe 'The window when things go wrong' {
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase; . "$root\Client\Touchdown.Window.ps1"; $cfg = Read-TdConfig "$root\touchdown.json"
    It 'counts a required item without a limit as stuck in the end, so the window can be closed' {
        $s = New-TdState $config; $now = [DateTime]::UtcNow; $r = @{ a = $no; b = $yes; c = $no }
        [void]@(Update-TdState $s $config $r $now.AddMinutes(119)); Assert-Equal (Get-TdOutcome $config $s) 'working'
        $e = @(Update-TdState $s $config $r $now.AddMinutes(121)); Assert-Equal (($e | ForEach-Object { "$($_.type)$(Get-TdProp $_ 'itemId')" }) -join ',') 'overdue,checka'; Assert-Equal (Get-TdOutcome $config $s) 'stuck'; Assert-Equal $s.items.c.status 'waiting' 'optional items have no limit'
        $cfg.accept.mustAnswer = $true; $st = New-TdState -Config $cfg; $st.startedUtc = [DateTime]::UtcNow.AddMinutes(-121).ToString('o'); $all = @{}; foreach ($i in $cfg.items) { $all[$i.id] = $no }
        $v = New-TdWindow -Config $cfg -State $st -Theme 'Light'; Update-TdWindow; Assert-Equal "$($v.Ui.BarClose.Visibility)" 'Collapsed'
        [void]@(Update-TdState $st $cfg $all); Update-TdWindow; Assert-Equal "$($v.Stuck)|$($v.Ui.BarClose.Visibility)|$($v.Ui.Action.Content)" 'True|Visible|Close for now'; $v.Window.Close()
    }
    It 'says so when something else is still opening, and takes it back after' {
        $v = New-TdWindow -Config $cfg -State (New-TdState -Config $cfg) -Theme 'Light'; Update-TdWindow; $v.Open = { $false }; $v.Opening = 'onedrive'
        $click = { param($Id) $b = $v.Rows[$Id].Button; $b.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }; $note = { $v.Rows['company-portal'].Note.Text }; $was = & $note
        & $click 'company-portal'; & $click 'company-portal'; Assert-Equal (& $note) 'One moment, still opening something else.'
        & $click 'onedrive'; Assert-Equal $v.Rows['onedrive'].Note.Text 'Opening. This can take a minute.' 'it is this one that is opening'
        Clear-TdBusyNote; Assert-Equal (& $note) $was; $v.Window.Close()
    }
    # The real work of the timer, taken out of Start-Touchdown.ps1 so it can run here without the rest.
    $ast = [Management.Automation.Language.Parser]::ParseFile("$root\Client\Start-Touchdown.ps1", [ref]$null, [ref]$null)
    $timerCode = (@($ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Save-Error' }, $true)) + @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and "$($n.Left)" -in '$safely', '$tick' }, $false)) | ForEach-Object { $_.Extent.Text }) -join "`n"
    if ($timerCode -match 'SignOut|Shutdown') { throw 'not safe to run here' }
    It 'a failing part of the timer does not end the window, is told once, and the answer still works' {
        $sent = New-Object Collections.ArrayList; function Send-Note { param($Note) [void]$sent.Add($Note.detail) }; function Save-Progress { }; function Test-TdSessionProcess { throw 'boom' }; function Test-TdDesktop { $true }
        $config = $cfg | ConvertTo-Json -Depth 20 | ConvertFrom-Json; $config.accept = [pscustomobject]@{ text = 'I agree'; mustAnswer = $true }; $config.timing.waitForProcess = 'x'; $state = New-TdState -Config $config; $state.result = 'completed'
        $view = New-TdWindow -Config $config -State $state -Theme 'Light'; $w = [pscustomobject]@{ Topmost = $false; Shown = 0 }; $w | Add-Member ScriptMethod Show { $this.Shown++ }; $Force = $false
        $clock = @{ Job = $null; Tries = @{}; Link = $null; Front = $null; Net = $null; Looked = $false; Opened = $false; Seen = $null; Desk = $null; Begin = [DateTime]::UtcNow }; $shared = @{}; $saved = @{ Ok = $true }; $takeLinkHash = { throw 'bang' }; $startChecks = { }; $only = $false; $failed = @{}; $inARow = @{}
        $home0 = $env:LOCALAPPDATA; $env:LOCALAPPDATA = "$TestDrive\local"          # the error file goes there, not to the person running this
        try {
            . ([scriptblock]::Create($timerCode)); 1..5 | ForEach-Object { & $tick }
            Assert-Equal @($sent | Where-Object { $_ -match 'the program it waits for.*boom' }).Count 1 'said once'; Assert-Equal @($sent | Where-Object { $_ -match 'the policy file.*bang' }).Count 1; Assert-Equal $sent.Count 2
            $log = Get-Content "$env:LOCALAPPDATA\Touchdown\error.txt" -Raw; Assert-Equal "$([regex]::Matches($log, '(?m)^\d{4}-\S+Z ').Count)|$($log -match 'boom' -and $log -match 'bang')" '2|True' 'both are in the file, once'
            Assert-Equal $w.Shown 0; $clock.Desk = [DateTime]::UtcNow.AddHours(-1); & $tick; & $tick; Assert-Equal $w.Shown 1 'it still opens in the end'
            # It cannot be shown at all: tried again each time, and after 20 times it ends, so that a fresh one can start.
            $clock.Opened = $false; $w | Add-Member ScriptMethod Show { throw 'no screen' } -Force; 1..19 | ForEach-Object { & $tick }; Assert-Equal $clock.Opened $false; Assert-Throws { & $tick } '*no screen*'; $clock.Opened = $true
        } finally { $env:LOCALAPPDATA = $home0 }
        $view.Ui.Accept.IsChecked = $true; $view.Ui.Agree.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent))); Assert-True ([bool](Get-TdProp $state 'acceptedUtc'))
    }
    It 'comes back without waiting when only the policy is left, and sends the yes once while the window stays open' {
        $sent = New-Object Collections.ArrayList; function Send-Note { param($Note) [void]$sent.Add($Note.type) }; function Send-Answer { [void]$sent.Add(@($state.unsentAnswers)[-1].type); $state.unsentAnswers = @() }; function Save-Progress { }; function Test-TdSessionProcess { $false }; function Test-TdDesktop { $true }
        $config = $cfg | ConvertTo-Json -Depth 20 | ConvertFrom-Json; $config.accept = [pscustomobject]@{ text = 'I agree'; mustAnswer = $true }; $config.timing.waitForProcess = 'x'; $config.timing.openDelaySeconds = 60; $state = New-TdState -Config $config; $state.result = 'completed'
        $view = New-TdWindow -Config $config -State $state -Theme 'Light'; $w = [pscustomobject]@{ Topmost = $false; Shown = 0 }; $w | Add-Member ScriptMethod Show { $this.Shown++ }; $Force = $false; $shared = @{}; $saved = @{ Ok = $true }; $takeLinkHash = { }; $failed = @{}; $inARow = @{}
        $clock = @{ Tries = @{}; Begin = [DateTime]::UtcNow }; $order = New-Object Collections.ArrayList; $startChecks = { [void]$order.Add($w.Shown) }
        . ([scriptblock]::Create($timerCode)); . ([scriptblock]::Create((@($ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Send-Accepted' }, $true)) | ForEach-Object { $_.Extent.Text }) -join "`n"))
        $only = $false; & $tick; Assert-Equal $w.Shown 0 'the first time it waits'; $only = $true; & $tick; Assert-Equal "$($w.Shown)|$($order -join ',')" '1|1' 'at once, and the checks start after it'
        $view.Ui.Accept.IsChecked = $true; $view.Ui.Agree.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        $clock.Link = 'busy'; & $tick; Assert-Equal @($sent | Where-Object { $_ -eq 'accepted' }).Count 0 'waits for the fingerprint'; $clock.Link = $null; & $tick; & $tick; Assert-Equal @($sent | Where-Object { $_ -eq 'accepted' }).Count 1; Assert-Equal $failed.Count 0
        $view.Window.Close()
    }
    It 'says why something did not install, until it does' {
        $say = { param($x) $p = Get-TdProblemWord $x; if ($p) { "$($p.Name)=$($p.Say)" } }
        Assert-Equal (& $say 'Google Chrome installer ended with code 1603 (fatal error).') 'Google Chrome=The installer stopped with code 1603.'; Assert-Equal (& $say 'Google Chrome installer ended with code 3010 (worked, needs a restart).') 'Google Chrome='
        Assert-Equal (& $say 'Wazuh FAILED to download (Error).') "Wazuh=It couldn't be downloaded."; Assert-Equal (& $say 'Wazuh finished installing.') 'Wazuh='; Assert-Equal (& $say 'Wazuh is downloading.') $null
        $home0 = 'HKCU:\Software\TouchdownTest'; $key = "$home0\Problems"; $i = [pscustomobject]@{ name = 'Notepad++'; check = [pscustomobject]@{ type = 'app'; name = 'Notepad++*' }; required = $true; help = 'h' }
        try {
            Save-TdProblem 'Notepad++ installer ended with code 5.' $key; Assert-Equal (Test-Path $home0) $false 'only where Touchdown is installed'; [void](New-Item $home0)
            Save-TdProblem 'Notepad++ (x64) installer ended with code 5.' $key; Assert-Equal (Get-TdItemProblem $i $key) 'The installer stopped with code 5.' 'also under the name Intune has for it'; Save-TdProblem 'Notepad++ (x64) finished installing.' $key; Assert-Equal (Get-TdItemProblem $i $key) ''; Save-TdProblem 'Notepad++ installer ended with code 5.' $key; Assert-Equal (Get-TdItemProblem $i $key) 'The installer stopped with code 5.'
            Assert-Equal (Get-TdRowView $i ([pscustomobject]@{ status = 'late'; detail = '' }) -Problem (Get-TdItemProblem $i $key)).Note "The installer stopped with code 5. Contact IT if it doesn't finish soon."
            Save-TdProblem 'Notepad++ finished installing.' $key; Assert-Equal (Get-TdItemProblem $i $key) ''
        } finally { Remove-Item $home0 -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'says it keeps trying only when it does' {
        $sent = New-Object Collections.ArrayList; function Send-Note { param($Note) [void]$sent.Add($Note.detail) }; function Save-Progress { }
        $config = $cfg; $state = New-TdState -Config $config; $view = New-TdWindow -Config $config -State $state -Theme 'Light'; $w = [pscustomobject]@{ Topmost = $false }; $Force = $false; $shared = @{}; $saved = @{ Ok = $true }; $takeLinkHash = { }; $startChecks = { }; $only = $false; $failed = @{}; $inARow = @{}; $item = @($config.items | Where-Object { $_.id -eq 'onedrive' })[0]
        . ([scriptblock]::Create($timerCode)); Update-TdWindow
        $press = {
            param([int]$Tries, [int]$Minutes = 0)
            $sent.Clear(); $space = [RunspaceFactory]::CreateRunspace(); $space.Open(); $ps = [PowerShell]::Create(); $ps.Runspace = $space; [void]$ps.AddScript($(if ($Minutes) { 'Start-Sleep 60' } else { '[pscustomobject]@{ Ok = $false; Error = "" }' })); $h = $ps.BeginInvoke(); if (-not $Minutes) { [void]$h.AsyncWaitHandle.WaitOne(20000) }
            $clock = @{ Tries = @{}; Opened = $true; Job = @{ Ps = $ps; Space = $space; Item = $item; ByHand = $true; Since = [DateTime]::UtcNow.AddMinutes(-$Minutes); Slow = $true; Handle = $h } }; if ($Tries) { $clock.Tries.onedrive = @{ Count = $Tries; Next = [DateTime]::MinValue; Said = '' } }
            & $tick; Assert-Equal $failed.Count 0; "$($view.Rows['onedrive'].Note.Text)|$($sent -join ',')"
        }
        $not = "This isn't on your computer yet. Give it a few minutes and try again.|OneDrive did NOT work. It is not on the computer yet."
        Assert-Equal (& $press 0) $not; Assert-Equal (& $press 40) $not 'it gave up'; Assert-Equal (& $press 1) "It didn't open. Touchdown keeps trying.|OneDrive did NOT work. It is not on the computer yet. Trying again."
        Assert-Equal (& $press 0 4) "It didn't open. Give it a few minutes and try again.|OneDrive did NOT work. Windows did not answer for 3 minutes."; $view.Answered = $true; $view.Window.Close()
    }
    It 'still sends the answer, and signs out, when the progress cannot be saved' {
        # Runs the real closing code. The sign-out and the end of the window are taken out first: this is a person's own computer.
        $ast = [Management.Automation.Language.Parser]::ParseFile("$root\Client\Start-Touchdown.ps1", [ref]$null, [ref]$null)
        $save = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in 'Save-Progress', 'Send-Accepted', 'Send-Done' }, $true) | ForEach-Object { $_.Extent.Text }) -join "`n"
        $code = $ast.Find({ param($n) $n -is [Management.Automation.Language.InvokeMemberExpressionAst] -and "$($n.Member)" -eq 'Add_Closed' }, $true).Arguments[0].ScriptBlock.EndBlock.Extent.Text
        $code = $code.Replace('Invoke-TdSignOut', '[void]$did.Add("sign out")').Replace('[Windows.Threading.Dispatcher]::CurrentDispatcher.BeginInvokeShutdown(''Background'')', '')
        if ("$save $code" -match 'SignOut\s*\}|Invoke-TdSignOut|Shutdown') { throw 'not safe to run here' }
        $block = Join-Path $TestDrive 'block'; Set-Content $block 'a file where the folder should be'
        $close = {
            param([bool]$Declined)
            $did = New-Object Collections.ArrayList; $config = $cfg; $config.accept.signOutOnDecline = $true; $StatePath = "$block\state.json"; $state = New-TdState -Config $config; $state.result = 'completed'; $signIn = 'x'; $DryRun = $false; $shared = @{}; $saved = @{ Ok = $true }; $takeLinkHash = { }
            $state | Add-Member $(if ($Declined) { 'declinedUtc' } else { 'acceptedUtc' }) ([DateTime]::UtcNow.ToString('o'))
            $view = [pscustomobject]@{ Declined = $Declined; Pressed = $true; Reason = 'r' }; $timer = [pscustomobject]@{}; $timer | Add-Member ScriptMethod Stop { }
            function Send-Note { param($Note) [void]$did.Add($Note.type) }; function Send-Answer { [void]$did.Add(@($state.unsentAnswers)[-1].type); $state.unsentAnswers = @() }
            . ([scriptblock]::Create($save)); . ([scriptblock]::Create($code)); "$($did -join ',')|$($saved.Ok)"
        }
        Assert-Equal (& $close $true) 'declined,sign out|False'; Assert-Equal (& $close $false) 'accepted,done|False'
        Assert-Equal ([regex]::Matches((Get-Content "$root\Client\Start-Touchdown.ps1" -Raw), 'Save-TdState ').Count) 1 'only Save-Progress saves'
    }
    It 'has a sign-out reason that Windows PowerShell can pass on' {
        Assert-Equal $script:PlannedSignOut 2147483648; Assert-True ($script:PlannedSignOut -is [uint32]); Assert-Equal $script:PlannedSignOut.ToString('X') '80000000'
        Assert-True ("$((Get-Command Invoke-TdSignOut).Definition)" -match 'ExitWindowsEx\(\$script:ForcedSignOut, \$script:PlannedSignOut\)') 'forced'; Assert-Equal $script:ForcedSignOut 4; Assert-True ($script:ForcedSignOut -is [uint32]); Assert-True ("$((Get-Command Invoke-TdSignOut).Definition)" -match '/l /f')
    }
}

Describe 'Time that the computer was off' {
    $t = '2026-12-26T19:00:00Z'; $sid = 'S-1-5-21-1-2-3-1001'; Mock Get-TdResetToken { '' }
    function script:Go3 { param($Box, $Type, $Run) Add-TdEvent $Box $config ([pscustomobject]@{ runId = $Run; sid = $sid; startedUtc = $t; type = $Type; timeUtc = $t; itemId = ''; status = ''; detail = '' }) }
    It 'does not count for the limits in the window, and a restart or a sleep loses nothing' {
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase; . "$root\Client\Touchdown.Window.ps1"; $cfg = Read-TdConfig "$root\touchdown.json"
        $cfg.accept.mustAnswer = $true; $s = New-TdState $cfg; Add-TdUsedTime $s 5000 -Opened; Assert-True ($s.usedSeconds -lt 5) 'a new one starts at zero'; $s.usedSeconds = 0
        Add-TdUsedTime $s 5060; Assert-Equal $s.usedSeconds 60; Add-TdUsedTime $s 45000; Assert-Equal $s.usedSeconds 360 'we were not running, so 5 minutes at most'
        $s = $s | ConvertTo-Json -Depth 5 | ConvertFrom-Json; Add-TdUsedTime $s 45600 -Opened; Assert-Equal $s.usedSeconds 960 'closed for 10 minutes'; Add-TdUsedTime $s 120 -Opened; Assert-Equal $s.usedSeconds 1080 'restarted 2 minutes ago'
        $s.startedUtc = [DateTime]::UtcNow.AddHours(-62).ToString('o'); $all = @{}; foreach ($i in $cfg.items) { $all[$i.id] = $no }          # Friday to Monday
        $news = { @(Update-TdState $s $cfg $all | Where-Object type -ne 'info').Count }; Assert-Equal (& $news) 0 'nothing late, no alert'; Assert-Equal $s.overdueSent $false
        $v = New-TdWindow -Config $cfg -State $s -Theme 'Light'; Update-TdWindow; Assert-Equal "$($v.Ui.BarClose.Visibility)|$($v.Ui.Elapsed.Text)|$($v.Rows['office'].Note.Text)" 'Collapsed|18 min|Word, Excel and Outlook. This can take a while.'
        $s.usedSeconds = 31 * 60; Update-TdWindow; Assert-True ($v.Rows['office'].Note.Text -match '^Still installing') 'the calm note after 30 minutes'; Assert-Equal (& $news) 0
        $s.usedSeconds = 119 * 60; [void]@(Update-TdState $s $cfg $all); Assert-Equal $s.items.office.status 'waiting'; $s.usedSeconds = 121 * 60; $e = @(Update-TdState $s $cfg $all); Assert-Equal $e[0].type 'overdue'; Assert-Equal $s.items.office.status 'late'; $v.Window.Close()
        $old = New-TdState $cfg; $old.startedUtc = [DateTime]::UtcNow.AddHours(-62).ToString('o'); Add-TdUsedTime $old 600 -Opened; Assert-Equal $old.usedSeconds 600 'progress from an older Touchdown: since the computer started, at most'
    }
    It 'asks Windows how long the computer was awake' {
        $a = Get-TdAwakeSeconds; Start-Sleep -Milliseconds 300; $b = Get-TdAwakeSeconds; Assert-True ('Touchdown.Awake' -as [type]) 'Windows did not answer'; Assert-True ($a -gt 0 -and $b - $a -ge 0.2 -and $b - $a -lt 30) "$a $b"
        $code = Get-Content "$root\Client\Start-Touchdown.ps1" -Raw; Assert-True ($code -match 'Add-TdUsedTime \$state -Opened' -and $code -match '(?m)^            Add-TdUsedTime \$state\r?$') 'the window counts'
    }
    It 'does not fail a run at startup, but it still ends' {
        $b = New-Box; $r = [guid]::NewGuid().ToString(); Go3 $b started $r; $now = [DateTime]::UtcNow
        try {
            Stop-TdOldRun $b $config $now; for ($i = 1; $i -le 10; $i++) { Stop-TdOldRun $b $config $now.AddMinutes($i) }; Assert-Equal ([Math]::Round((Read-TdRun $b).usedSeconds)) 600
            Stop-TdOldRun $b $config $now.AddHours(62); $x = Read-TdRun $b; Assert-Equal "$($x.result)|$([Math]::Round($x.usedSeconds))" '|900' 'a weekend counts 5 minutes'
            Stop-TdOldRun $b $config $now.AddHours(61); Assert-Equal ([Math]::Round((Read-TdRun $b).usedSeconds)) 900 'the clock was put back'; Stop-TdOldRun $b $config $now.AddHours(61).AddMinutes(1); Assert-Equal ([Math]::Round((Read-TdRun $b).usedSeconds)) 960
            $back = $now.AddDays(20); Stop-TdOldRun $b $config $back; Assert-Equal (Read-TdRun $b).result '' 'back from a holiday: not failed while it starts'
            for ($i = 5; $i -lt 60; $i += 5) { Stop-TdOldRun $b $config $back.AddMinutes($i) }; Assert-Equal (Read-TdRun $b).result ''
            Stop-TdOldRun $b $config $back.AddMinutes(60); Assert-Equal (Read-TdRun $b).result 'failed'; Assert-True ((Get-Content $b.Audit -Raw) -match 'Not finished after 14 days')
        } finally { Remove-Item $b.Root -Recurse -Force }
    }
    It 'the first person gets the full time, however long the computer was being prepared' {
        $b = New-Box; Start-TdSetupRun $b $config; Set-Used $b 47; Go3 $b started ([guid]::NewGuid().ToString()); Stop-TdOldRun $b $config ([DateTime]::UtcNow.AddMinutes(2))
        $x = Read-TdRun $b; Assert-Equal $x.sid $sid; Assert-True ($x.usedSeconds -lt 300) "$($x.usedSeconds)"; Remove-Item $b.Root -Recurse -Force
    }
    It 'does not say that nothing moved while it was asleep' {
        $script:DesktopNews = @(); $b = New-Box; $d = Join-Path $TestDrive 'nologs'; [void](New-Item -ItemType Directory $d -Force); $state = @{ x = 'one' }; $look = { $state }.GetNewClosure(); $f = "$($b.Root)\Private\said.json"
        try {
            Start-TdSetupRun $b $config; Update-TdSetupLog $b $config $d $look; $j = Get-Content $f -Raw | ConvertFrom-Json; foreach ($n in 'heard', 'looked') { $j.$n = [DateTime]::UtcNow.AddHours(-9).ToString('o') }; $j | ConvertTo-Json | Set-Content $f
            Update-TdSetupLog $b $config $d $look; Assert-Equal @(Get-ChildItem $b.Queue -Recurse -Filter *.json | Where-Object { (Get-Content $_.FullName -Raw) -match 'Nothing has moved' }).Count 0
        } finally { Remove-Item $b.Root -Recurse -Force }
    }
}

Describe 'Limits after the result, and in the Intune scripts' {
    $sid = 'S-1-5-21-1-2-3-1001'; Mock Get-TdResetToken { '' }
    It 'a week in a drawer is not a week of trying to reach the relay' {
        $b = New-Box; $r = [guid]::NewGuid().ToString(); $t = Format-TdTime ([DateTime]::UtcNow); $step = { param($At) $x = Read-TdRun $b; Get-TdNextStep $b $config @($x) $false $At }
        try {
            foreach ($x in 'started', 'completed', 'done') { Add-TdEvent $b $config ([pscustomobject]@{ runId = $r; sid = $sid; startedUtc = $t; type = $x; timeUtc = $t; itemId = ''; status = ''; detail = '' }) }; Set-Used $b 40
            $now = [DateTime]::UtcNow; Stop-TdOldRun $b $config $now.AddMinutes(1); $back = $now.AddDays(9); Stop-TdOldRun $b $config $back; Assert-Equal (& $step $back) 'wait' 'just switched on again'
            Assert-Equal ([Math]::Round((Read-TdRun $b).usedSeconds / 60)) 2406 'one minute, and five for the time away'; Set-Used $b 47.99; $r2 = Read-TdRun $b; $r2.lookedUtc = $back.ToString('o'); Save-TdRunFile $b $r2; Assert-Equal (& $step $back) 'wait'
            Stop-TdOldRun $b $config $back.AddMinutes(2); Assert-Equal (& $step $back.AddMinutes(2)) 'giveup'; Assert-Equal (& $step $now.AddDays(6)) 'wait' 'both have to be over'
            $was = (Read-TdRun $b).usedSeconds; Stop-TdOldRun $b $config $back.AddMinutes(9); Assert-Equal (Read-TdRun $b).usedSeconds $was 'long enough: it stops counting'; Assert-Equal (Read-TdRun $b).result 'completed'
        } finally { Remove-Item $b.Root -Recurse -Force }
    }
    It 'starts counting again at the result, so the time of the setup is not in it' {
        $b = New-Box; $r = [guid]::NewGuid().ToString(); $t = '2026-12-26T19:00:00Z'; $e = { param($x) Add-TdEvent $b $config ([pscustomobject]@{ runId = $r; sid = $sid; startedUtc = $t; type = $x; timeUtc = $t; itemId = ''; status = ''; detail = '' }) }
        & $e started; Set-Used $b 47; & $e completed; Assert-Equal (Get-TdProp (Read-TdRun $b) 'usedSeconds') $null; Stop-TdOldRun $b $config; Assert-Equal (Read-TdRun $b).usedSeconds 0; Remove-Item $b.Root -Recurse -Force
    }
    It 'the Intune scripts do not call a computer stuck because it was switched off, and still see one where the sender stopped' {
        $k = "HKCU:\Software\TouchdownTest-off-$PID"; $b = New-Box; $ago = { param($Hours) [DateTime]::UtcNow.AddHours(-$Hours).ToString('o') }; $global:TdTestSender = 'Running'
        function script:Get-ScheduledTask { [CmdletBinding()] param($TaskPath, $TaskName) foreach ($n in 'Window', 'Sender') { [pscustomobject]@{ TaskName = "Touchdown $n"; State = $(if ($n -eq 'Sender') { $global:TdTestSender } else { 'Ready' }) } } }
        function script:Start-ScheduledTask { [CmdletBinding()] param([Parameter(ValueFromPipeline)]$InputObject) process { } }; function script:Stop-Process { throw 'nothing to stop here' }
        $run = { param($Used, $Looked, $Back, $Active = 60) @{ runId = 'r'; sid = $sid; result = ''; firstSeenUtc = (& $ago 62); activeUtc = (& $ago $Active); usedSeconds = $Used * 3600; lookedUtc = (& $ago $Looked); backUtc = (& $ago $Back) } | ConvertTo-Json | Set-Content "$($b.Runs)\r.json" }
        $see = { param($Up = 500) $say = & "$root\Remediation\Detect-Touchdown.ps1" -Key $k -Root $b.Root -PersonHours 0 -UpHours $Up; "$LASTEXITCODE $say" }
        try {
            [void](New-Item $k); Set-ItemProperty $k Status 'Installed'; Set-ItemProperty $k Version '1.0.0'; foreach ($n in 'Install-Touchdown.ps1', 'Start-Touchdown.ps1', 'Send-Touchdown.ps1', 'touchdown.json') { Set-Content "$($b.Root)\$n" 'x' }
            & $run 2 0 2; Assert-Equal (& $see) '0 In progress.' 'a weekend off'; & $run 5 0 0.2; Assert-Equal (& $see) '0 Someone is being set up right now.' 'it just came back'; & $run 5 0 2; Assert-Equal (& $see) '1 Not finished after 5 hours.'
            & $run 2 12.1 14; Assert-Equal (& $see) '0 In progress.' 'just awake: the sender has not looked yet'; $global:TdTestSender = 'Ready'; Assert-Equal (& $see) '1 Not finished after 14 hours.' 'the sender does not run'; Assert-Equal (& $see 0.1) '0 In progress.' 'just started: it has not run yet'
            $fix = { "$(& "$root\Remediation\Fix-Touchdown.ps1" -Key $k -Root $b.Root -Temp $b.Root -Owners $me)" }; & $run 5 0 0.2; Assert-Equal (& $fix) 'Someone is being set up right now. Nothing was changed.'
            & $run 5 0 2; foreach ($x in 'bak', 'tmp', 'damaged') { Set-Content "$($b.Runs)\r.json.$x" 'x' }; Assert-Equal (& $fix) 'Restarted.'; Assert-Equal @(Get-ChildItem $b.Runs).Count 0 'the copy is gone too'
        } finally { Remove-Item $k -Recurse -Force -ErrorAction SilentlyContinue; Remove-Item $b.Root -Recurse -Force; foreach ($n in 'Get-ScheduledTask', 'Start-ScheduledTask', 'Stop-Process') { Remove-Item "function:script:$n" -ErrorAction SilentlyContinue }; Remove-Variable TdTestSender -Scope Global }
    }
}

Describe 'Answers and endings that did not get out' {
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase; . "$root\Client\Touchdown.Window.ps1"; Mock Get-TdResetToken { '' }; Mock Write-EventLog { }
    $ask = $json.Replace('"items":[', '"accept":{"mode":"text","title":"P","text":"T","allowDecline":true},"items":[') | ConvertFrom-Json; $plain = $config
    # The real functions of the window, without its window.
    $ast = [Management.Automation.Language.Parser]::ParseFile("$root\Client\Start-Touchdown.ps1", [ref]$null, [ref]$null)
    $real = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in 'Send-Note', 'Save-Progress', 'Send-Answer', 'Send-Accepted', 'Send-Done', 'Send-Leftover' }, $true) | ForEach-Object { $_.Extent.Text }) -join "`r`n"
    $as = { param($config, $state, $drop, $StatePath, [string]$Do) $DryRun = $false; $saved = @{ Ok = $true; Note = $true }; . ([scriptblock]::Create($real)); . ([scriptblock]::Create($Do)) }
    $types = { param($Box) @(Get-ChildItem $Box.Queue -Recurse -Filter *.json | Sort-Object Name | ForEach-Object { (Get-Content $_.FullName -Raw | ConvertFrom-Json).type }) -join ',' }
    It 'keeps an answer until the sender has its note, and it counts once' {
        foreach ($type in 'accepted', 'declined') {
            $b = New-Box; $f = "$($b.Root)\u\state.json"; $s = New-TdState $ask; $s.result = 'completed'; $s | Add-Member "${type}Utc" ([DateTime]::UtcNow.ToString('o'))
            try {
                Write-TdDrop $b.Drop $s ([pscustomobject]@{ type = 'completed' })
                & $as $ask $s "$($b.Root)\nowhere" $f "[void](Add-TdAnswer `$state '$type' 'd' (Get-TdPolicyDetail `$config `$state 'why')); Send-Answer"
                $x = Read-TdState $f $ask; Assert-Equal @($x.unsentAnswers).Count 1 "$type is not marked as sent"; Assert-Equal @(Get-ChildItem $b.Drop).Count 1
                Assert-Equal @((Read-TdState $f $ask 'reset').unsentAnswers).Count 1 'a reset does not lose it'
                if ($type -eq 'accepted') { $x | Add-Member acceptSent $true }
                & $as $ask $x $b.Drop $f 'Send-Leftover'; Assert-Equal @((Read-TdState $f $ask).unsentAnswers | Where-Object { $_ }).Count 0; [void](Receive-TdDrop $b $ask)
                Assert-Equal (& $types $b) $(if ($type -eq 'accepted') { 'completed,accepted,done' } else { 'completed,declined' })
                $p = (Get-ChildItem $b.Queue -Recurse -Filter *.json | ForEach-Object { Get-Content $_.FullName -Raw | ConvertFrom-Json } | Where-Object type -eq $type); Assert-Equal $p.policy.reason 'why'; Assert-Equal $p.policy.decidedUtc (Format-TdTime ([DateTimeOffset]$s."${type}Utc").UtcDateTime)
                # The note got there but the progress file could not be updated: the same answer comes again.
                Send-TdAnswer $s $b.Drop | Out-Null; [void](Receive-TdDrop $b $ask); Assert-Equal @((& $types $b) -split ',' | Where-Object { $_ -eq $type }).Count 1 'one answer'
            } finally { Remove-Item $b.Root -Recurse -Force }
        }
    }
    It 'tries again while the window is open, and only says done when everything is handed over' {
        $b = New-Box; $f = "$($b.Root)\u\state.json"; $s = New-TdState $ask; $s.result = 'completed'; $s | Add-Member acceptedUtc '2026-12-26T19:00:00Z'; $s | Add-Member finishUnsent '2026-12-26T18:59:00Z'
        try {
            & $as $ask $s "$($b.Root)\nowhere" $f 'Send-Accepted; Send-Done'; $x = Read-TdState $f $ask; Assert-Equal "$(@($x.unsentAnswers).Count)|$(Get-TdProp $x 'doneSent')|$(Get-TdProp $x 'finishUnsent')" '1||2026-12-26T18:59:00Z'
            & $as $ask $s $b.Drop $f 'Send-Answer; Send-Done'; $x = Read-TdState $f $ask; Assert-Equal "$(@(Get-TdProp $x 'unsentAnswers' @()).Count)|$($x.doneSent)|$(Get-TdProp $x 'finishUnsent')" '0|True|'
            $timer = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and "$($n.Left)" -eq '$tick' }, $false))[0].Extent.Text; Assert-True ($timer -match '\$clock\.Yes = \$true; Save-Progress' -and $timer -match '\$clock\.Again = .*; Send-Answer') 'the timer does both'
        } finally { Remove-Item $b.Root -Recurse -Force }
    }
    It 'also finds an answer that was saved but never got as far as a note' {
        $b = New-Box; $f = "$($b.Root)\u\state.json"; $s = New-TdState $ask; $s.result = 'completed'; $s | Add-Member acceptedUtc '2026-12-26T19:00:00Z'
        & $as $ask $s $b.Drop $f 'Send-Leftover; Send-Leftover'; [void](Receive-TdDrop $b $ask); Assert-Equal (& $types $b) 'accepted,done' 'and only once'; Remove-Item $b.Root -Recurse -Force
    }
    It 'the sender counts an answer once when its own files cannot be saved, and never throws one away' {
        $b = New-Box; $s = New-TdState $ask; $s | Add-Member acceptedUtc '2026-12-26T19:00:00Z'; [void](Add-TdAnswer $s 'accepted' 'd' (Get-TdPolicyDetail $ask $s)); [void](Send-TdAnswer $s $b.Drop)
        $script:full = $true; Mock Save-TdRunFile { throw 'the disk is full' } -ParameterFilter { $script:full }
        try {
            for ($i = 0; $i -lt 25; $i++) { [void](Receive-TdDrop $b $ask) }; Assert-Equal (& $types $b) '' 'nothing goes out under a number that is not saved'
            (Get-ChildItem $b.Drop).LastWriteTimeUtc = [DateTime]::UtcNow.AddDays(-3); [void](Receive-TdDrop $b $ask); Assert-Equal @(Get-ChildItem $b.Drop).Count 1 'kept'
            $script:full = $false; [void](Receive-TdDrop $b $ask); Assert-Equal (& $types $b) 'accepted'; Assert-Equal @(Get-ChildItem $b.Drop).Count 0
        } finally { $script:full = $false; Remove-Item $b.Root -Recurse -Force }
    }
    It 'signing out with the finished window open still ends the setup' {
        $b = New-Box; $f = "$($b.Root)\u\state.json"; $s = New-TdState $plain; Write-TdDrop $b.Drop $s ([pscustomobject]@{ type = 'started' }); $s.result = 'completed'; $s | Add-Member finishUnsent '2026-12-26T19:30:00.0000000Z'; Save-TdState $s $f
        try {
            [void](Receive-TdDrop $b $plain); & $as $plain (Read-TdState $f $plain) $b.Drop $f 'Send-Leftover'; [void](Receive-TdDrop $b $plain); Assert-Equal (& $types $b) 'started,completed,done'
            $r = Read-TdRun $b; Assert-Equal "$($r.result)|$($r.finishedUtc)|$(Test-TdRunClosed $plain $r)" 'completed|2026-12-26T19:30:00Z|True'
            & $as $plain (Read-TdState $f $plain) $b.Drop $f 'Send-Leftover'; Assert-Equal @(Get-ChildItem $b.Drop).Count 0 'only once'
            $o = New-TdState $plain; $o.result = 'completed'; & $as $plain $o $b.Drop $f 'Send-Leftover'; Assert-Equal @(Get-ChildItem $b.Drop).Count 0 'finished under an older Touchdown: nothing new'
            $code = Get-Content "$root\Client\Start-Touchdown.ps1" -Raw; $at = $code.IndexOf("`nSend-Leftover"); Assert-True ($at -gt 0 -and $at -lt $code.IndexOf('if (-not $Force) { return }') -and $code -match "'completed' \}\)\.Count\) \{ \`$state \| Add-Member -NotePropertyName finishUnsent") 'before the window decides that there is nothing to do'
        } finally { Remove-Item $b.Root -Recurse -Force }
    }
}

Describe 'Windows in another language' {
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase; . "$root\Client\Touchdown.Window.ps1"
    It 'sends and stores the same times and numbers' {
        $was = [Threading.Thread]::CurrentThread.CurrentCulture; $me3 = 'S-1-5-21-1-2-3-1001'; Mock Get-TdResetToken { '' }; $z = '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$'; $app = '11111111-2222-3333-4444-555555555555'
        foreach ($c in 'fi-FI', 'th-TH', 'ar-SA', 'de-DE') {
            $b = New-Box
            try {
                [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo($c); $year = [DateTime]::UtcNow.Year.ToString()
                Start-TdSetupRun $b $config; Update-TdSetupRun $b $config; $s = New-TdState $config
                Write-TdDrop $b.Drop $s ([pscustomobject]@{ type = 'started' }); Write-TdDrop $b.Drop $s ([pscustomobject]@{ type = 'declined'; policy = [pscustomobject]@{ decidedUtc = '2026-12-26T19:01:02Z'; openedUtc = '2026-12-26T19:00:02Z' } }); Assert-Equal (Receive-TdDrop $b $config) 2
                Set-Used $b 49; Stop-TdOldRun $b $config
                $e = @(Get-ChildItem $b.Queue -Recurse -Filter *.json | ForEach-Object { Get-Content $_.FullName -Raw | ConvertFrom-Json }); Assert-Equal @($e | Where-Object type -eq 'failed').Count 1 $c
                foreach ($x in $e) { Assert-True ($x.timeUtc -match $z -and $x.timeUtc.StartsWith($year)) "$c $($x.type) $($x.timeUtc)" }; Assert-Equal @($e | Where-Object type -eq 'declined')[0].policy.decidedUtc '2026-12-26T19:01:02Z' $c
                $r = Read-TdRun $b; Assert-True ($r.startedUtc -match $z) $r.startedUtc; $body = New-TdReportBody $config $r | ConvertFrom-Json; Assert-True ($body.sentUtc -match '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$' -and $body.sentUtc.StartsWith($year)) "$c $($body.sentUtc)"
                Assert-Equal (Get-TdAcceptNote ([pscustomobject]@{ accept = [pscustomobject]@{ text = 'I agree' } }) ([pscustomobject]@{ policyOpenedUtc = '2026-12-26T03:02:00Z' })) 'Opened the policy at 2026-12-26 03:02 UTC. Accepted: I agree' $c
                Assert-Equal (ConvertFrom-TdImeMessage "[DO TEL] = {`"FileId`":`"intunewin-bin_${app}_1`",`"FileSize`":1572864000,`"BytesFromPeers`":0}" $config @{}).Text 'App 11111111 download: 1,500.0 MB, 0% from nearby computers.' $c
                $script:Pace = @{}; $seen = @{}; $at = [DateTime]::UtcNow; $dl = { param($mb, $sec) (ConvertFrom-TdImeMessage "[StatusService] Downloading app (id = $app, name X) via DO, bytes $($mb * 1MB)/104857600 for user 0" $config $seen $at.AddSeconds($sec)).Text }
                [void](& $dl 0 0); Assert-Equal (& $dl 45 10) 'App 11111111 is downloading: 40% of 100.0 MB at 4.5 MB/s.' $c; Assert-Equal (& $dl 100 20) 'App 11111111 has downloaded (100.0 MB).' $c
                $script:HealthLast = $null; $script:HealthSlot = ''; [void](Get-TdHealthFact $at.AddMinutes(-1)); $h = Get-TdHealthFact $at; Assert-True ("$($h.Keys)" -match "^health:$year") "$($h.Keys)"; Assert-True ("$($h.Values)" -match 'network [\d,]+\.\d Mbps down and [\d,]+\.\d Mbps up') "$c $($h.Values)"
            } finally { [Threading.Thread]::CurrentThread.CurrentCulture = $was; Remove-Item $b.Root -Recurse -Force }
        }
        $left = @(foreach ($f in Get-ChildItem "$root\Client" -Filter *.ps1) { Select-String -Path $f.FullName -Pattern "ToString\('(yyyy|HH)[^']*'\)|-Format yyyy|\{\d:N\d\}.*' -f " }); Assert-Equal $left.Count 0 "$left"
    }
}

Describe 'Damaged progress files' {
    $t = '2026-12-26T19:00:00Z'; $sid = 'S-1-5-21-1-2-3-1001'; $script:token2 = ''; Mock Get-TdResetToken { $script:token2 }
    function script:Go4 { param($Box, $Run, $Type, $Item = '') Add-TdEvent $Box $config ([pscustomobject]@{ runId = $Run; sid = $sid; startedUtc = $t; type = $Type; timeUtc = $t; itemId = $Item; status = 'ok'; detail = '' }) }
    $spoil = { param($File) [IO.File]::WriteAllBytes($File, (New-Object byte[] 300)) }          # what a power cut leaves behind
    $seqs = { param($Box) @(Get-ChildItem $Box.Queue -Recurse -Filter *.json | Sort-Object Name | ForEach-Object { $e = Get-Content $_.FullName -Raw | ConvertFrom-Json; "$($e.seq)$($e.type)" }) -join ',' }
    It 'swaps a file in one go, and leaves the old one when that fails' {
        $f = Join-Path $TestDrive 'swap.json'; Save-TdSafely $f 'one'; Save-TdSafely $f 'two'; Assert-Equal ([IO.File]::ReadAllText($f)) 'two'; Assert-Equal (Test-Path "$f.tmp") $false
        $hold = [IO.File]::Open($f, 'Open', 'Read', 'Read'); try { Assert-Throws { Save-TdSafely $f 'three' }; Assert-Equal (Test-Path $f) $true } finally { $hold.Dispose() }; Assert-Equal ([IO.File]::ReadAllText($f)) 'two'
        foreach ($n in 'Save-TdRunFile', 'Save-TdState') { $d = "$((Get-Command $n).Definition)"; Assert-True ($d -match 'Save-TdWithCopy' -and $d -notmatch 'Move-Item') $n }
    }
    It 'a damaged run goes on from its copy, without using a number twice' {
        $b = New-Box; $r = [guid]::NewGuid().ToString(); $f = "$($b.Runs)\$r.json"; foreach ($x in 'started', 'completed') { Go4 $b $r $x }
        $old = [IO.File]::ReadAllText("$f.bak"); Go4 $b $r policy; [IO.File]::WriteAllText("$f.bak", $old); & $spoil $f          # the copy is one step behind
        Assert-Equal (Read-TdRun $b).result 'completed'; Go4 $b $r done; Assert-Equal (& $seqs $b) '1started,2completed,3policy,14done'; Assert-Equal (Get-Content $f -Raw | ConvertFrom-Json).seq 14 'the file is good again'
        Assert-Equal @(Get-Content $b.Audit | Where-Object { $_ -match '"repaired"' }).Count 1; Remove-Item $b.Root -Recurse -Force
    }
    It 'goes on after the computer stopped in the middle of a save' {
        $b = New-Box; $r = [guid]::NewGuid().ToString(); $f = "$($b.Runs)\$r.json"; foreach ($x in 'started', 'completed') { Go4 $b $r $x }; Move-Item $f "$f.tmp"
        Go4 $b $r done; Assert-Equal "$((Read-TdRun $b).result)|$(& $seqs $b)" 'completed|1started,2completed,13done'; Assert-Equal (Test-Path $f) $true
        Move-Item $f "$f.tmp"; $script:token2 = 'new'; Assert-Equal @(Read-TdRun $b).Count 0 'not after a reset by IT'; $script:token2 = ''; Remove-Item $b.Root -Recurse -Force
        $f = Join-Path $TestDrive 'x\state.json'; $s = New-TdState $config; $s.result = 'completed'; Save-TdState $s $f; Move-Item $f "$f.tmp"; Assert-Equal (Read-TdState $f $config).runId $s.runId
    }
    It 'a file that is only locked is not called damaged' {
        $b = New-Box; $r = [guid]::NewGuid().ToString(); $f = "$($b.Runs)\$r.json"; Go4 $b $r started; $hold = [IO.File]::Open($f, 'Open', 'Read', 'None')
        try { Assert-Equal @(Read-TdRun $b).Count 0; Assert-Throws { Go4 $b $r completed } } finally { $hold.Dispose() }
        Go4 $b $r completed; Assert-Equal (& $seqs $b) '1started,2completed'; Assert-True ((Get-Content $b.Audit -Raw) -notmatch 'damaged'); Remove-Item $b.Root -Recurse -Force
    }
    It 'with both files damaged, a finished setup stays finished' {
        $b = New-Box; $win = [guid]::NewGuid().ToString(); Start-TdSetupRun $b $config; foreach ($x in 'started', 'completed', 'accepted') { Go4 $b $win $x }; $r = (Read-TdRun $b).runId; $f = "$($b.Runs)\$r.json"
        & $spoil $f; & $spoil "$f.bak"; Assert-Equal @(Read-TdRun $b).Count 0; foreach ($x in 'started', 'accepted', 'done') { Go4 $b $win $x }
        $x = Read-TdRun $b; Assert-Equal "$($x.runId)|$($x.result)|$([bool]$x.acceptedUtc)|$([bool]$x.closedUtc)" "$r|completed|True|True"; Assert-Equal @(Get-ChildItem $b.Queue -Directory).Count 1 'no second run'; Assert-Equal (& $seqs $b) '1setup,2started,3completed,4accepted,15done'
        & $spoil $f; & $spoil "$f.bak"; [void](Read-TdRun $b); $script:token2 = 'new'; Go4 $b ([guid]::NewGuid().ToString()) started; Assert-Equal (Read-TdRun $b).result '' 'after a reset by IT it does start over'; $script:token2 = ''; Remove-Item $b.Root -Recurse -Force
    }
    It 'a finished run with both files damaged comes back by itself, so it is tidied up' {
        $b = New-Box; $win = [guid]::NewGuid().ToString(); $script:Told = @{}; Start-TdSetupRun $b $config; foreach ($x in 'started', 'completed', 'done') { Go4 $b $win $x }; $was = Read-TdRun $b; $f = "$($b.Runs)\$($was.runId).json"
        try {
            & $spoil $f; & $spoil "$f.bak"; Assert-Equal @(Read-TdRun $b).Count 0; Assert-Equal (Restore-TdRun $b $config) $true
            $x = Read-TdRun $b; Assert-Equal "$($x.sid)|$($x.windowRunId)|$($x.startedUtc)|$($x.result)|$($x.seq)" "$sid|$win|$($was.startedUtc)|completed|14"; Assert-Equal (Test-TdRunClosed $config $x) $true; Assert-Equal (Get-TdNextStep $b $config @($x) $false) 'wait'
            Get-ChildItem $b.Queue -Recurse -Filter *.json | Remove-Item; Assert-Equal (Get-TdNextStep $b $config @($x) $true) 'tidy'; Assert-Equal @(Get-ChildItem $b.Runs -Filter *.damaged).Count 0; Assert-Equal (Restore-TdRun $b $config) $false 'nothing left to do'
            # A log of an older Touchdown does not say whose run it is. Then only that person's next event brings it back.
            & $spoil $f; & $spoil "$f.bak"; [void](Read-TdRun $b); $log = Get-Content $b.Audit | ForEach-Object { $j = $_ | ConvertFrom-Json; foreach ($n in 'sid', 'startedUtc', 'windowRunId', 'seq') { $j.PSObject.Properties.Remove($n) }; $j | ConvertTo-Json -Compress }; [IO.File]::WriteAllLines($b.Audit, [string[]]$log)
            Assert-Equal (Restore-TdRun $b $config) $false; $other = [pscustomobject]@{ runId = $win; sid = 'S-1-5-21-1-2-3-1002'; startedUtc = $t }; Assert-Equal (Restore-TdRun $b $config $other) $false 'someone else'; $other.sid = $sid; Assert-Equal (Restore-TdRun $b $config $other) $true; Assert-Equal "$((Read-TdRun $b).sid)|$((Read-TdRun $b).result)" "$sid|completed"
            Assert-True ((Get-Content "$root\Client\Send-Touchdown.ps1" -Raw) -match 'while \(\$true\) \{\s+& \$repair') 'the sender does it in every round'
        } finally { $script:Told = @{}; Remove-Item $b.Root -Recurse -Force }
    }
    It 'works out a step without touching a file' {
        $at = [DateTime]'2026-12-26T20:00:00Z'; $run = [pscustomobject]@{ runId = 'r'; seq = 4; result = ''; finishedUtc = ''; usedSeconds = 9; checks = [pscustomobject]@{ a = 'waiting' } }
        $go = { param($Type, $Item = '', $Status = '', $Detail = '') $e = [pscustomobject]@{ type = $Type; timeUtc = $t; itemId = $Item; status = $Status; detail = $Detail }; "$(Step-TdRun $config $run $e $at)|$($run.seq)|$($e.type)" }
        Assert-Equal (& $go started) 'True|5|started'; Assert-Equal (& $go started) 'True|6|resumed'; Assert-Equal (& $go check a ok) 'True|7|check'; Assert-Equal (& $go check a ok) 'False|7|check'; Assert-Equal $run.checks.a 'ok'
        Assert-Equal (& $go overdue) 'True|8|overdue'; Assert-Equal (& $go overdue) 'False|8|overdue'; $was = $run.activeUtc; Assert-Equal (& $go info '' '' 'Health: fine.') 'True|9|info'; Assert-Equal $run.activeUtc $was
        Assert-Equal (& $go completed) 'True|10|completed'; Assert-Equal "$($run.result)|$($run.finishedUtc)|$(Get-TdProp $run 'usedSeconds' 'gone')" "completed|$t|gone"; Assert-Equal (& $go failed) 'False|10|failed'; Assert-Equal (& $go done) 'True|11|done'; Assert-Equal (& $go info) 'False|11|info' 'closed'
    }
    # The window and the sender together: real notes, through the drop folder.
    $note = { param($Box, $State, $Type, $Item) Write-TdDrop $Box.Drop $State ([pscustomobject]@{ type = $Type; itemId = $Item; status = $(if ($Item) { 'ok' } else { '' }) }) }; $all = { param($Box) @(Get-ChildItem $Box.Queue -Recurse -Filter *.json | Sort-Object DirectoryName, Name | ForEach-Object { $e = Get-Content $_.FullName -Raw | ConvertFrom-Json; "$($e.type)$($e.itemId)" }) -join ',' }
    It 'a run whose file is gone is put together again, from the log or from what the window says' {
        foreach ($log in $true, $false) {
            $b = New-Box; $script:Told = @{}; $s = New-TdState $config; $s.items.a.status = 'ok'; $s.items.b.status = 'ok'
            try {
                & $note $b $s started; & $note $b $s check a; & $note $b $s check b; [void](Receive-TdDrop $b $config); Remove-Item "$($b.Runs)\*" -Force; Remove-Item "$($b.Queue)\*" -Recurse -Force; if (-not $log) { Remove-Item $b.Audit }
                & $note $b $s resumed; [void](Receive-TdDrop $b $config); $r = Read-TdRun $b; Assert-Equal "$($r.runId)|$($r.checks.a)|$($r.checks.b)|$($r.checks.c)" "$($s.runId)|ok|ok|waiting" "log $log"
                if ($log) { Assert-Equal (& $all $b) 'resumed' 'the relay has the rest'; Assert-True ($r.seq -gt 13) 'no number twice' } else { Assert-Equal (& $all $b) 'resumed,checka,checkb' }
                Remove-Item "$($b.Runs)\*" -Force; if (-not $log) { Remove-Item $b.Audit }; $s.result = 'completed'; & $note $b $s resumed; [void](Receive-TdDrop $b $config); Assert-Equal (Read-TdRun $b).result 'completed' 'a finished setup is not a failed one'
            } finally { $script:Told = @{}; Remove-Item $b.Root -Recurse -Force }
        }
    }
    It 'a window that lost its own progress goes on with the same run' {
        $b = New-Box; $one = New-TdState $config; $two = New-TdState $config
        try {
            & $note $b $one started; & $note $b $one check a; [void](Receive-TdDrop $b $config); & $note $b $two started; & $note $b $two check a; & $note $b $two check b; & $note $b $two completed; & $note $b $two done; [void](Receive-TdDrop $b $config)
            $r = @(Read-TdRun $b); Assert-Equal "$($r.Count)|$($r[0].runId)|$($r[0].windowRunId)|$($r[0].result)" "1|$($one.runId)|$($two.runId)|completed" 'no second run that ends as failed'; Assert-Equal (& $all $b) 'started,checka,resumed,checkb,completed,done'
        } finally { Remove-Item $b.Root -Recurse -Force }
    }
    It 'notes from before a start over bring nothing back, but an answer to the policy still goes out' {
        $b = New-Box; $web = New-Web; $script:token2 = 'one'; $s = New-TdState $config 'one'
        try {
            & $note $b $s started; [void](Receive-TdDrop $b $config); $seq = (Read-TdRun $b).seq; & $note $b $s check a; [void](Add-TdAnswer $s 'accepted' 'd' ([pscustomobject]@{ name = 'P'; mode = 'text'; decidedUtc = $t })); [void](Send-TdAnswer $s $b.Drop)
            Remove-Item "$($b.Runs)\*" -Force; Remove-Item "$($b.Queue)\*" -Recurse -Force; $script:token2 = 'two'          # what the fix script does, after everything was sent
            [void](Receive-TdDrop $b $config); Assert-Equal @(Read-TdRun $b).Count 0 'no run that nobody finishes'; Assert-Equal (& $all $b) 'accepted'; Assert-True ([int](Get-ChildItem $b.Queue -Recurse -Filter *.json).BaseName -gt $seq) 'a number the relay has not seen'
            Assert-Equal @(Get-Content $b.Audit | Where-Object { $_ -match 'started over: 1\.' }).Count 1; $c2 = $config | ConvertTo-Json -Depth 9 | ConvertFrom-Json; $c2.relayUrl = $web.Url; $web.Reply['/events'] = @{ Code = 200 }; Assert-Equal (Send-TdQueue $b $c2) $true; $x = $web.Seen[-1].Body | ConvertFrom-Json; Assert-Equal "$($x.runId)|$($x.events[0].type)" "$($s.runId)|accepted"
            [void](Add-TdAnswer $s 'accepted' 'd' ([pscustomobject]@{ name = 'P'; mode = 'text'; decidedUtc = $t })); [void](Send-TdAnswer $s $b.Drop); [void](Receive-TdDrop $b $config); Assert-Equal (& $all $b) '' 'the same answer again'
            $n = New-TdState $config 'two'; & $note $b $n started; [void](Receive-TdDrop $b $config); Assert-Equal (Read-TdRun $b).runId $n.runId 'the new start is a new run'
            # A note of an older window does not say which start it belongs to. It counts, as before.
            $j = '{"schema":1,"runId":"' + $n.runId + '","startedUtc":"' + $t + '","timeUtc":"' + $t + '","type":"check","itemId":"a","status":"ok"}'; Set-Content "$($b.Drop)\$(NoteName 1)" $j; [void](Receive-TdDrop $b $config); Assert-Equal (Read-TdRun $b).checks.a 'ok'
        } finally { $script:token2 = ''; Stop-Web $web; Remove-Item $b.Root -Recurse -Force }
    }
    It 'late answers for the same old run get rising numbers, also when the log, the queue and the sender are gone' {
        foreach ($log in $true, $false) {
            $b = New-Box; $web = New-Web; $script:token2 = 'one'; $s = New-TdState $config 'one'; $c2 = $config | ConvertTo-Json -Depth 9 | ConvertFrom-Json; $c2.relayUrl = $web.Url; $web.Reply['/events'] = @{ Code = 200 }; $script:HeldTries = @{}; $script:Told = @{}
            $send = { param($Type, $When) [void](Add-TdAnswer $s $Type 'd' ([pscustomobject]@{ name = 'P'; mode = 'text'; decidedUtc = $When })); [void](Send-TdAnswer $s $b.Drop); [void](Receive-TdDrop $b $config); [void](Send-TdQueue $b $c2) }; $sent = { @($web.Seen | ForEach-Object { ($_.Body | ConvertFrom-Json).events } | Where-Object type -in 'accepted', 'declined') }
            $forget = { Remove-Item "$($b.Runs)\*" -Force; if (-not $log) { Remove-Item $b.Audit -ErrorAction SilentlyContinue }; $script:HeldTries = @{}; $script:Told = @{} }
            try {
                & $note $b $s started; [void](Receive-TdDrop $b $config)
                # Refused a few times before it goes out, so its number is far above the one in the log. Then IT starts the person over.
                $web.Reply['/events'] = @{ Pick = 'param($b) @{ Code = $(if ($b -match ''"type":"declined"'') { 400 } else { 200 }) }' }; & $send declined '2026-12-26T19:00:00Z'
                foreach ($n in 1..15) { $script:HeldTries = @{}; Remove-Item "$($b.Queue)\*\Held\tries.txt" -ErrorAction SilentlyContinue; [void](Send-TdQueue $b $c2) }; $web.Reply['/events'] = @{ Code = 200 }; $script:HeldTries = @{}; Remove-Item "$($b.Queue)\*\Held\tries.txt" -ErrorAction SilentlyContinue; Assert-Equal (Send-TdQueue $b $c2) $true
                $top = (& $sent)[-1].seq; Assert-True ($top -gt 15); $script:token2 = 'two'; & $forget
                foreach ($at in '2026-12-26T20:00:00Z', '2026-12-26T21:00:00Z') { & $send declined $at; $x = (& $sent)[-1]; Assert-Equal $x.policy.decidedUtc $at; Assert-True ($x.seq -gt $top) "log $($log): $($x.seq) after $top"; $top = $x.seq; Assert-Equal @(Get-ChildItem $b.Queue).Count 0; & $forget }
                $n = @(& $sent).Count; & $send declined '2026-12-26T21:00:00Z'; Assert-Equal @(& $sent).Count $n 'the same answer again'; & $forget
                # The file itself is damaged: its copy is used.
                & $spoil "$($b.Root)\Private\late.json"; & $send accepted '2026-12-26T22:00:00Z'; $x = (& $sent)[-1]; Assert-Equal $x.type 'accepted'; Assert-True ($x.seq -gt $top) "$($x.seq) after $top"
            } finally { $script:token2 = ''; $script:HeldTries = @{}; $script:Told = @{}; Stop-Web $web; Remove-Item $b.Root -Recurse -Force }
        }
    }
    It 'the window goes on from its copy too' {
        $f = Join-Path $TestDrive 'w\state.json'; $s = New-TdState $config; $s.result = 'completed'; Save-TdState $s $f; & $spoil $f; $x = Read-TdState $f $config; Assert-Equal "$($x.runId)|$($x.result)" "$($s.runId)|completed"
        Remove-Item $f; Assert-Equal (Read-TdState $f $config).result '' 'removed on purpose: start over'
    }
}

Describe 'What stays in the log and in the status' {
    $sid = 'S-1-5-21-1-2-3-1001'; $two = 'S-1-5-21-1-2-3-1002'; Mock Get-TdResetToken { '' }
    $go = { param($Box, $Who, $Run, $Type, $Detail = '') Add-TdEvent $Box $config ([pscustomobject]@{ runId = $Run; sid = $Who; startedUtc = '2026-12-26T19:00:00Z'; type = $Type; timeUtc = (Format-TdTime ([DateTime]::UtcNow)); itemId = ''; status = ''; detail = $Detail }) }
    It 'a second person who never finishes does not undo a finished setup' {
        $b = New-Box; $r1 = [guid]::NewGuid().ToString(); $r2 = [guid]::NewGuid().ToString(); foreach ($x in 'started', 'completed') { & $go $b $sid $r1 $x }; & $go $b $two $r2 started; Set-Used $b 49; Stop-TdOldRun $b $config ([DateTime]::UtcNow.AddMinutes(1))
        $all = @(Read-TdRun $b); Assert-Equal (($all | ForEach-Object result | Sort-Object) -join ',') 'completed,failed'; Assert-Equal (Get-TdMainRun $all).runId $r1
        Assert-True ((Get-Content (Get-ChildItem $b.Logs -Filter *.html).FullName -Raw) -match 'Setup finished') 'and the page stays'
        Assert-Equal (Get-TdMainRun @($all | Where-Object result -eq 'failed')).runId $r2; Assert-Equal (Get-TdMainRun @()) $null
        $code = Get-Content "$root\Client\Send-Touchdown.ps1" -Raw; Assert-True ($code -match '\$last\s+= Get-TdMainRun \$finished' -and $code -notmatch '\$finished\[-1\]') 'the registry gets this one'; Remove-Item $b.Root -Recurse -Force
    }
    It 'health lines leave room for what matters, for days' {
        $run = [pscustomobject]@{ seq = 0 }; $t0 = [DateTime]::UtcNow; $kept = @(for ($i = 0; $i -lt 5760; $i++) { if (Test-TdLogRoom $run 'Health: processor 5%, memory 40% used, 100 GB disk free.' $t0.AddSeconds(30 * $i)) { $i / 120 } })
        Assert-Equal @($kept | Where-Object { $_ -lt 2 }).Count 240 'everything at first'; Assert-True ($kept.Count -le 500 -and $kept[-1] -gt 47) "$($kept.Count) lines, the last after $($kept[-1]) hours"
        $n = 0; for ($i = 0; $i -lt 1000; $i++) { if (Test-TdLogRoom $run 'Google Chrome is downloading: 40% of 100.0 MB.') { $n++ } }; Assert-Equal $n 400; Assert-Equal (Test-TdLogRoom $run 'Google Chrome is installing.') $true
        $b = New-Box; $r = [guid]::NewGuid().ToString(); & $go $b $sid $r started; $f = "$($b.Runs)\$r.json"; $x = Get-Content $f -Raw | ConvertFrom-Json; $x | Add-Member healthLines 500; $x | ConvertTo-Json -Depth 5 | Set-Content $f
        & $go $b $sid $r info 'Health: processor 5%, memory 40% used, 100 GB disk free.'; & $go $b $sid $r info 'Google Chrome FAILED to install.'; Assert-Equal (Read-TdRun $b).seq 2 'the health line took no number'
        $x = Read-TdRun $b; $x.healthLines = 3; Save-TdRunFile $b $x; & $go $b $sid $r info 'Health: processor 6%, memory 40% used, 100 GB disk free.'; Assert-Equal "$((Read-TdRun $b).seq)|$((Read-TdRun $b).healthLines)" '3|4'; Remove-Item $b.Root -Recurse -Force
    }
}

Describe 'Updating Touchdown' {
    It 'asks again for a checklist that an older Touchdown refused' {
        $web = New-Web; $h = New-Home $web.Url
        try {
            $built = Read-TdConfig "$($h.Root)\touchdown.json"; $built.version = '1.0.0'; $c = Get-Content $testList -Raw | ConvertFrom-Json; $c.startTasks = @('New task'); $web.Reply['/api/config'] = @{ Code = 200; Body = ($c | ConvertTo-Json -Depth 20); ETag = '"v1"' }
            Assert-True ((Update-TdOnlineChecklist $h $built $null $owners).Say -match 'NOT used'); Assert-Equal (Update-TdOnlineChecklist $h $built $null $owners).Say ''; Assert-Equal $web.Seen[-1].Tag '"v1"' 'the same Touchdown does not download it again'
            $built.version = '1.0.1'; Assert-Equal (Update-TdOnlineChecklist $h $built $null $owners).Say '' 'still refused, and not said twice'; Assert-Equal $web.Seen[-1].Tag ''; [void](Update-TdOnlineChecklist $h $built $null $owners); Assert-Equal $web.Seen[-1].Tag '"v1"'
            $built.version = '1.0.2'; $built.startTasks = @('New task'); $x = Update-TdOnlineChecklist $h $built $null $owners; Assert-Equal $web.Seen[-1].Tag ''; Assert-True ([bool]$x.Config) 'the new one takes it'
        } finally { Stop-Web $web; Remove-Item $h.Root -Recurse -Force }
    }
    $src = "$root\Client\Install-Touchdown.ps1"; $files = @(Get-ChildItem "$root\Client" -File | ForEach-Object Name) + 'touchdown.json'
    $from = Join-Path $TestDrive 'from'; $here = Join-Path $TestDrive 'installed'
    function script:Fresh { param([string]$Version) if (Test-Path $here) { Remove-Item $here -Recurse -Force }; foreach ($d in $from, $here) { [void](New-Item -ItemType Directory $d -Force); Copy-Item "$root\Client\*" $d -Recurse -Force; Set-Content "$d\touchdown.json" ((Get-Content "$root\touchdown.json" -Raw).Replace('"version": "1.0.0"', "`"version`": `"$(if ($d -eq $here) { $Version } else { '1.0.9' })`"")) } }
    $step = { param($Status, $Version, $Tasks = $true) Get-TdInstallStep ([pscustomobject]@{ Status = $Status; Version = $Version }) '1.0.9' $Tasks $from $here $files }
    It 'leaves a newer Touchdown alone, but repairs a broken one' {
        Fresh '1.0.10'; foreach ($x in 'Installed', 'completed', 'failed') { Assert-Equal (& $step $x '1.0.10') 'newer' $x }
        Assert-Equal (& $step 'Installed' '1.0.10' $false) 'install' 'a task is missing'; Assert-Equal (& $step '' '1.0.10') 'install'; Assert-Equal (& $step 'Installed' '1.0.11') 'install' 'the files are not that version'
        Set-Content "$here\Send-Touchdown.ps1" 'if ('; Assert-Equal (& $step 'Installed' '1.0.10') 'install' 'half a script'; Remove-Item "$here\Send-Touchdown.ps1"; Assert-Equal (& $step 'Installed' '1.0.10') 'install' 'a file is missing'
        Fresh '1.0.8'; Assert-Equal (& $step 'Installed' '1.0.8') 'install' 'an update still goes on'; Assert-Equal (Get-TdInstallStep $null '1.0.9' $false $from $here $files) 'install' 'nothing here yet'
        Assert-Equal (Test-TdNewer '1.0.10' '1.0.9') $true; Assert-Equal (Test-TdNewer '1.0.9' '1.0.9') $false; Assert-Equal (Test-TdNewer '' '1.0.9') $false
        $t = Get-Content $src -Raw; Assert-True ($t.IndexOf("if (`$step -eq 'newer')") -gt 0 -and $t.IndexOf("if (`$step -eq 'newer')") -lt $t.IndexOf('-Name InstalledBy')) 'decided before anything is written'
    }
    $ast = [Management.Automation.Language.Parser]::ParseFile($src, [ref]$null, [ref]$null)
    foreach ($n in 'Test-TdFollowing', 'Test-TdFinished', 'Test-TdFirstTime', 'Get-TdSignProblem') { . ([scriptblock]::Create($ast.Find({ param($x) $x -is [Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $n }, $true).Extent.Text)) }
    It 'also updates a computer where only the policy is left' {
        $r = Join-Path $TestDrive 'policy left'; $one = [pscustomobject]@{ runFor = 'firstUser' }; $was = [pscustomobject]@{ Status = 'completed' }; [void](New-Item -ItemType Directory "$r\Logs" -Force)
        Assert-Equal (Test-TdFinished $one $was $r) $true 'tidied up: only the version is noted'; [void](New-Item -ItemType Directory "$r\Private\Runs"); Set-Content "$r\Send-Touchdown.ps1" 'x'; Assert-Equal (Test-TdFinished $one $was $r) $true 'a file that stayed behind is not a setup'
        Set-Content "$r\Private\Runs\a.json" '{}'; Assert-Equal (Test-TdFinished $one $was $r) $false 'the policy is still open'; Remove-Item "$r\Send-Touchdown.ps1"; Assert-Equal (Test-TdFinished $one $was $r) $true
        # Closed for good, and only looked at now and then: an update does not start all over.
        Set-Content "$r\Send-Touchdown.ps1" 'x'; $run = { param($File, $Sid, $Result, $Closed, $Accepted, $Seen = '2026-12-31T10:00:00Z') [IO.File]::WriteAllText("$r\Private\Runs\$File.json", ([pscustomobject]@{ sid = $Sid; result = $Result; closedUtc = $Closed; acceptedUtc = $Accepted; firstSeenUtc = $Seen } | ConvertTo-Json)) }; $at = '2026-12-31T11:00:00Z'
        [IO.File]::WriteAllText("$r\touchdown.json", '{"accept":{"mustAnswer":true}}'); & $run 'a' 'S-1-12-1-1' 'completed' $at $at; Assert-Equal (Test-TdFinished $one $was $r) $true 'only being followed'
        & $run 'c' 'S-1-5-18' '' '' ''; Assert-Equal (Test-TdFinished $one $was $r) $true 'the computer itself is nobody'; & $run 'a' 'S-1-12-1-1' 'completed' $at ''; Assert-Equal (Test-TdFinished $one $was $r) $false 'the policy has no answer'
        [IO.File]::WriteAllText("$r\touchdown.online.json", '{"version":"2"}'); Assert-Equal (Test-TdFinished $one $was $r) $true 'the checklist in use has no policy'; & $run 'a' 'S-1-12-1-1' 'completed' '' $at; Assert-Equal (Test-TdFinished $one $was $r) $false 'the window is still open'
        & $run 'a' 'S-1-12-1-1' 'completed' $at $at; & $run 'b' 'S-1-12-1-2' '' '' ''; Assert-Equal (Test-TdFinished $one $was $r) $false 'somebody else is being set up'; & $run 'b' 'S-1-12-1-1' '' '' '' '2026-12-31T12:00:00Z'; Assert-Equal (Test-TdFinished $one $was $r) $false 'started over'
        Set-Content "$r\Private\Runs\b.json" '{broken'; Assert-Equal (Test-TdFinished $one $was $r) $false 'not sure'; Remove-Item "$r\Private\Runs\*.json", "$r\Send-Touchdown.ps1"
        foreach ($s in 'Installed', 'failed') { Assert-Equal (Test-TdFinished $one ([pscustomobject]@{ Status = $s }) $r) $false }; Assert-Equal (Test-TdFinished $one $null $r) $false; Assert-Equal (Test-TdFinished ([pscustomobject]@{ runFor = 'everyUser' }) $was $r) $false
        Assert-True ((Get-Content $src -Raw) -match 'if \(Test-TdFinished \$config \$was \$root\)')
    }
    It 'after an uninstall the same person gets the window again, and an update starts nobody over' {
        foreach ($w in $null, [pscustomobject]@{ Status = 'skipped' }) { Assert-Equal (Test-TdFirstTime $w) $true }
        foreach ($w in 'Installed', 'completed', 'failed') { Assert-Equal (Test-TdFirstTime ([pscustomobject]@{ Status = $w })) $false $w }; Assert-Equal (Test-TdFirstTime ([pscustomobject]@{ ResetToken = 'x' })) $false 'marked by the fix script'
        $f = Join-Path $TestDrive 'again\state.json'; $s = New-TdState $config ''; $s.result = 'completed'; Save-TdState $s $f; Assert-Equal (Read-TdState $f $config '').result 'completed'; Assert-Equal (Read-TdState $f $config 'new').result ''
        $t = Get-Content $src -Raw; $at = $t.IndexOf('if (Test-TdFirstTime $was)'); Assert-True ($at -gt 0 -and $at -lt $t.IndexOf('Register-ScheduledTask @window') -and $t.Substring($at, 120) -match 'Name ResetToken')
    }
    It 'stops with a reason when this computer does not trust the one who signed' {
        $signed = @(Get-ChildItem "$env:WINDIR\System32\WindowsPowerShell\v1.0\Modules" -Recurse -Include *.psm1, *.ps1 | Where-Object { (Get-AuthenticodeSignature $_.FullName).Status -eq 'Valid' })[0].FullName; $by = (Get-AuthenticodeSignature $signed).SignerCertificate.Thumbprint
        Assert-True ((Get-TdSignProblem $signed @('AA')) -match "signed by 'Microsoft.*does not trust that publisher.*Trusted Publishers"); Assert-Equal (Get-TdSignProblem $signed @('AA', $by)) ''; Assert-Equal (Get-TdSignProblem $src @()) '' 'not signed'
        $t = Get-Content $src -Raw; $at = $t.IndexOf('if ($bad) { throw $bad }'); Assert-True ($at -gt 0 -and $at -lt $t.IndexOf('    Remove-TdTask; Stop-TdProcess', $at) -and $t.IndexOf('    Remove-TdTask; Stop-TdProcess', $at) - $at -lt 200) 'before the old one is stopped'
    }
    It 'the same version again does not close the window of the next person' {
        Fresh '1.0.9'; foreach ($x in 'Installed', 'completed', 'failed') { Assert-Equal (& $step $x '1.0.9') 'same' $x }; Assert-Equal (& $step 'completed' '1.0.9' $false) 'install'
        Set-Content "$here\Touchdown.xaml" 'changed'; Assert-Equal (& $step 'completed' '1.0.9') 'install'
        $t = Get-Content $src -Raw; $at = $t.IndexOf("if (`$step -eq 'same')"); Assert-True ($at -gt 0 -and $at -lt $t.IndexOf('    Remove-TdTask; Stop-TdProcess', $at)) 'decided before anything is stopped'
    }
}

Describe 'The folders the installer makes' {
    # Only its functions, in a temp folder. Administrators becomes this person, because a normal user can't give files away.
    $ast = [Management.Automation.Language.Parser]::ParseFile("$root\Client\Install-Touchdown.ps1", [ref]$null, [ref]$null)
    foreach ($n in 'New-TdAcl', 'Get-TdTrust', 'Move-TdForeign', 'Protect-TdFolder', 'Clear-TdForeign', 'Protect-TdRoot', 'Protect-TdLogs') { . ([scriptblock]::Create($ast.Find({ param($x) $x -is [Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $n }, $true).Extent.Text.Replace("'S-1-5-32-544'", "'$me'"))) }
    $can = { param($Path) @((Get-Item $Path -Force).GetAccessControl().GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | ForEach-Object { $_.IdentityReference.Value }) -contains 'S-1-5-32-545' }
    It 'gives every folder its permissions, and keeps runs, reports and logs' {
        $r = Join-Path $TestDrive 'T1'; Protect-TdRoot $r $me; foreach ($x in 'Private\Runs\a.json', 'Private\Queue\r1\00000001.json', 'Private\said.json', 'Logs\Touchdown.log', 'Drop\n.json') { [void](New-Item -ItemType Directory (Split-Path "$r\$x") -Force); Set-Content "$r\$x" 'x' }
        Protect-TdRoot $r $me; foreach ($x in 'Private\Runs\a.json', 'Private\Queue\r1\00000001.json', 'Private\said.json', 'Logs\Touchdown.log', 'Drop\n.json') { Assert-True (Test-Path "$r\$x") $x }
        Assert-Equal (& $can $r) $true; Assert-Equal (& $can "$r\Drop") $true; foreach ($x in 'Logs', 'Logs\Touchdown.log', 'Private', 'Private\Runs', 'Private\Queue', 'Private\Runs\a.json') { Assert-Equal (& $can "$r\$x") $false $x }
        Assert-Equal @(Get-ChildItem $TestDrive -Filter 'T1.untrusted*').Count 0
    }
    It 'closes off logs that an older version left readable' {
        $r = Join-Path $TestDrive 'T2'; $acl = New-TdAcl @(, @('S-1-5-32-545', 'ReadAndExecute', 'All')); [void][IO.Directory]::CreateDirectory("$r\Logs"); [IO.Directory]::SetAccessControl("$r\Logs", $acl); Set-Content "$r\Logs\touchdown-audit.jsonl" 'x'; Assert-Equal (& $can "$r\Logs\touchdown-audit.jsonl") $true
        Protect-TdLogs $r $me; Assert-Equal (& $can "$r\Logs") $false; Assert-Equal (& $can "$r\Logs\touchdown-audit.jsonl") $false; Assert-Equal (Get-Content "$r\Logs\touchdown-audit.jsonl") 'x'; Protect-TdLogs (Join-Path $TestDrive 'none') $me
        $t = Get-Content "$root\Client\Install-Touchdown.ps1" -Raw; Assert-True ($t.IndexOf('Protect-TdLogs $root }') -gt 0 -and $t.IndexOf('Protect-TdLogs $root }') -lt $t.IndexOf('# Already done here')) 'also when setup was finished before'
        foreach ($f in 'Start-Touchdown.ps1', 'Touchdown.Window.ps1', 'Touchdown.Checks.ps1') { Assert-True ((Get-Content "$root\Client\$f" -Raw) -notmatch '\\Logs\b|\.Logs\b') "$f runs as the person and can't open the logs" }
    }
    It 'takes away what someone else planted, and never goes through a link' {
        $far = Join-Path $TestDrive 'far2'; [void](New-Item -ItemType Directory $far); Set-Content "$far\keep.txt" 'x'; $r = Join-Path $TestDrive 'T3'; [void](New-Item -ItemType Directory "$r\Private\Runs", "$r\Private\Queue\r1" -Force)
        Set-Content "$r\Private\Runs\evil.json" 'x'; Set-Content "$r\Private\Queue\r1\00000001.json" 'ours'; [void](New-Item -ItemType Junction "$r\Logs" -Target $far); [void](New-Item -ItemType Junction "$r\Private\Queue\r2" -Target $far)
        # Stands in for another owner: whatever has evil.json in it, and that file.
        $trust = ${function:Get-TdTrust}; function Get-TdTrust { param([string]$Path, [string[]]$Owners) if ($Path -like '*evil.json' -or (Test-Path "$Path\evil.json")) { 'foreign' } else { & $trust $Path $Owners } }
        Protect-TdRoot $r $me; Assert-Equal @(Get-ChildItem "$r\Private\Runs").Count 0 'a new folder'; Assert-Equal @(Get-ChildItem $TestDrive -Filter 'T3.untrusted*').Count 1 'the old one is beside it'
        Assert-True (Test-Path "$far\keep.txt"); Assert-Equal (& $trust "$r\Logs" $me) 'ok'; Assert-True (-not (Test-Path "$r\Private\Queue\r2")); Assert-Equal (Get-Content "$r\Private\Queue\r1\00000001.json") 'ours'
        Set-Content "$r\Private\Queue\r1\evil.json" 'x'; Clear-TdForeign "$r\Private" $r $me; Assert-True (-not (Test-Path "$r\Private\Queue\r1")) 'also deeper down'
        function Move-TdForeign { }; Set-Content "$r\Drop\evil.json" 'x'; $threw = $false; try { Protect-TdFolder "$r\Drop" @() $r $me } catch { $threw = $true }; Assert-Equal $threw $true 'it stops when it can not be made safe'
    }
    It 'takes away only its own folder, and never goes through a link' {
        foreach ($n in 'Remove-TdTree', 'Remove-TdRoot') { . ([scriptblock]::Create($ast.Find({ param($x) $x -is [Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $n }, $true).Extent.Text)) }
        $far = Join-Path $TestDrive 'far4'; [void](New-Item -ItemType Directory $far); Set-Content "$far\keep.txt" 'x'; $make = { param($r) Protect-TdRoot $r $me; Set-Content "$r\Private\Runs\a.json" 'x'; Set-Content "$r\Logs\a.log" 'x'; Set-Content "$r\Drop\$(NoteName 1)" 'x'; [void](New-Item -ItemType Junction "$r\Private\Runs\far" -Target $far) }
        $r = Join-Path $TestDrive 'U1'; & $make $r; Assert-Equal (Remove-TdRoot $r $me -KeepLogs) $null; Assert-Equal (@(Get-ChildItem $r).Name -join ',') 'Logs'; & $make $r; Assert-Equal (Remove-TdRoot $r $me) $null; Assert-Equal (Test-Path $r) $false
        & $make $r; Set-Content "$r\Drop\other.txt" 'x'; Assert-Equal (Remove-TdRoot $r $me) "Left in ${r}: Drop."; Assert-Equal (@(Get-ChildItem $r).Name -join ',') 'Drop'; Assert-Equal (Get-Content "$r\Drop\other.txt") 'x' 'not ours'
        Assert-True ((Remove-TdRoot $r @('S-1-5-18')) -match 'left alone'); Assert-True (Test-Path "$r\Drop\other.txt"); $l = Join-Path $TestDrive 'U2'; [void](New-Item -ItemType Junction $l -Target $far); Assert-True ((Remove-TdRoot $l $me) -match 'Only the link'); Assert-Equal (Test-Path $l) $false; Assert-Equal (Get-Content "$far\keep.txt") 'x'
    }
    It 'lets a second install wait, but not forever' {
        . ([scriptblock]::Create($ast.Find({ param($x) $x -is [Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Get-TdInstallLock' }, $true).Extent.Text)); $name = "Local\TdTest-$PID"; $m = Get-TdInstallLock $name 1
        try { Assert-True ([bool]$m); $ps = [PowerShell]::Create(); [void]$ps.AddScript("function Get-TdInstallLock { ${function:Get-TdInstallLock} }; [string][bool](Get-TdInstallLock '$name' 1)"); Assert-Equal $ps.Invoke()[0] 'False' 'it goes on after the wait'; $ps.Dispose() } finally { $m.ReleaseMutex(); $m.Dispose() }
        $main = [string]$ast.Extent.Text; Assert-True ($main.IndexOf('$lock = Get-TdInstallLock ') -gt 0 -and $main.IndexOf('$lock = Get-TdInstallLock ') -lt $main.LastIndexOf('if ($Cleanup) {')) 'tidying up waits for an install too'
        Assert-True ((Get-Content "$root\Client\Install-Touchdown.ps1" -Raw) -match '-Once -At \(Get-Date\)\.AddDays\(-1\) -RepetitionInterval') 'a clock that is set back does not stop the 15 minutes'
    }
}

Describe 'The test pass script' {
    It 'checks the tenant the same way as the lab, before it changes anything' {
        $t = Get-Content "$root\Lab\New-TestPass.ps1" -Raw; $at = $t.IndexOf('Assert-TdTestTenant (Get-MgContext).TenantId $TenantId $(if ($ProductionTenantId'); Assert-True ($at -gt $t.IndexOf('Touchdown.Lab.ps1"') -and $at -lt $t.IndexOf('Invoke-MgGraphRequest')); Assert-True ($t -match '\[guid\]\$ProductionTenantId')
    }
}

Describe 'Starting the way the scheduled tasks do' {
    # No -Root on purpose. The tasks do not pass it.
    $box = Join-Path ([IO.Path]::GetTempPath()) "td-$([guid]::NewGuid())"
    [void](New-Item -ItemType Directory $box); Copy-Item "$root\Client\*" $box -Recurse
    Copy-Item "$root\touchdown.json" $box
    [IO.File]::WriteAllText("$box\touchdown.json", (Get-Content "$box\touchdown.json" -Raw).Replace('https://CHANGE-ME.azurewebsites.net', 'http://localhost:1'))
    $ps = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
    It 'the sender finds its own folder' {
        $p = Start-Process $ps "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$box\Send-Touchdown.ps1`" -Once -NoCleanup" -Wait -PassThru -WindowStyle Hidden
        Assert-Equal $p.ExitCode 0; Assert-True (Test-Path "$box\Private\Queue") 'the sender did not set up its folders'
    }
    It 'the window finds its own folder and keeps running' {
        $p = Start-Process $ps "-NoProfile -STA -ExecutionPolicy Bypass -File `"$box\Start-Touchdown.ps1`" -DryRun -StatePath `"$box\state.json`"" -PassThru -WindowStyle Hidden
        try {
            for ($i = 0; $i -lt 40 -and -not (Test-Path "$box\state.json") -and -not $p.HasExited; $i++) { Start-Sleep -Milliseconds 250 }
            Start-Sleep 3; Assert-True (Test-Path "$box\state.json") 'it never started'; Assert-True (-not $p.HasExited) 'it quit right away'
        } finally { if (-not $p.HasExited) { $p.Kill(); $p.WaitForExit() } }
    }
    It 'the window keeps running when the progress cannot be saved' {
        Set-Content "$box\block" 'a file where the folder should be'
        $p = Start-Process $ps "-NoProfile -STA -ExecutionPolicy Bypass -File `"$box\Start-Touchdown.ps1`" -DryRun -StatePath `"$box\block\state.json`"" -PassThru -WindowStyle Hidden
        try { Assert-True (-not $p.WaitForExit(9000)) 'it quit' } finally { if (-not $p.HasExited) { $p.Kill(); $p.WaitForExit() } }
    }
    It 'a check that never answers does not stop the others, or the time limits' {
        [void](New-Item -ItemType Directory "$box\Drop" -Force); $lib = [IO.File]::ReadAllText("$box\Touchdown.Checks.ps1"); $f = "$box\state3.json"
        [IO.File]::WriteAllText("$box\Touchdown.Checks.ps1", $lib + "`r`n`$script:HangSeconds = 2; function Test-TdItem { param(`$Item, [string]`$ScriptFolder) if (`$Item.id -eq 'onedrive') { [Threading.Thread]::Sleep(600000) }; New-TdResult (`$Item.id -ne 'office') 'Not yet.' }")
        $s = New-TdState (Read-TdConfig "$box\touchdown.json") (Get-TdResetToken); $s | Add-Member usedSeconds 7300; $s | Add-Member awakeMark (Get-TdAwakeSeconds); Save-TdState $s $f
        $p = Start-Process $ps "-NoProfile -STA -ExecutionPolicy Bypass -File `"$box\Start-Touchdown.ps1`" -StatePath `"$f`"" -PassThru -WindowStyle Hidden
        try {
            $got = { @(Get-ChildItem "$box\Drop" -Filter *.json | Sort-Object Name | ForEach-Object { try { Get-Content $_.FullName -Raw | ConvertFrom-Json } catch { } }) }; $hung = { @(& $got | Where-Object { (Get-TdProp $_ 'detail') -match 'OneDrive gave no answer' }) }
            for ($i = 0; $i -lt 160 -and (& $hung).Count -lt 3; $i++) { Start-Sleep -Milliseconds 250 }; $e = & $got; $say = @($e | ForEach-Object { "$($_.type) $(Get-TdProp $_ 'itemId') $(Get-TdProp $_ 'status')".Trim() })
            Assert-Equal (& $hung)[0].detail 'Touchdown had a problem with the checks. It carries on. OneDrive gave no answer for 1 minutes.'; foreach ($x in 'check teams ok', 'check office late', 'check onedrive late', 'overdue') { Assert-True ($say -contains $x) "$x is missing: $($say -join ', ')" }
            Start-Sleep 5; Assert-Equal (& $hung).Count 3 'asked three times, then no more'; Assert-True (-not $p.HasExited)
        } finally { if (-not $p.HasExited) { $p.Kill(); $p.WaitForExit() }; [IO.File]::WriteAllText("$box\Touchdown.Checks.ps1", $lib) }
    }
    It 'the sender carries on when parts of its work fail, and says so once' {
        $web = New-Web; $web.Reply['/events'] = @{ Code = 200 }; $h = New-Home $web.Url; $d = $h.Root; Copy-Item "$root\Client\*.ps1" $d; foreach ($x in 'Logs', 'ime') { [void](New-Item -ItemType Directory "$d\$x" -Force) }
        [IO.File]::WriteAllText("$d\Logs\sender-error.txt", "2026-12-26T19:00:00.0000000Z The disk was full.`r`nAt line 1"); $x = [IO.File]::ReadAllText("$d\Send-Touchdown.ps1"); $at = '. "$PSScriptRoot\Touchdown.SetupLog.ps1"'
        [IO.File]::WriteAllText("$d\Send-Touchdown.ps1", $x.Replace($at, "$at; $('$script:ImeLogFolder = "$PSScriptRoot\ime"; function Start-ScheduledTask { }; function Enable-ScheduledTask { }; function Save-TdProblem { }; function Set-ItemProperty { }; function Write-TdEventLog { }; function Get-TdDeviceCertificate { }; function Stop-TdOldRun { throw "no time" }; function Update-TdSetupRun { throw "no apps" }; function Test-TdNewDesktop { throw "no desktop" }')"))
        $p = Start-Process $ps "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$d\Send-Touchdown.ps1`" -NoCleanup" -PassThru -WindowStyle Hidden
        try {
            $got = { @($web.Seen.ToArray() | Where-Object Path -eq '/events' | ForEach-Object { ($_.Body | ConvertFrom-Json).events } | Where-Object { $_.detail -match '^Touchdown (had|stopped)' } | ForEach-Object detail) }
            for ($i = 0; $i -lt 160 -and @(& $got).Count -lt 4; $i++) { Start-Sleep -Milliseconds 250 }; Start-Sleep 5; Assert-True (-not $p.HasExited) 'it stopped'
            Assert-Equal ((@(& $got) | Sort-Object) -join '|') 'Touchdown had a problem with checking the apps. It carries on. no apps|Touchdown had a problem with starting the window. It carries on. no desktop|Touchdown had a problem with the time limits. It carries on. no time|Touchdown stopped by surprise and started again. The disk was full.'
            Assert-Equal (Test-Path "$d\Logs\sender-error.txt") $false 'told once'; Assert-True (Test-Path "$d\Logs\sender-error.old.txt")
        } finally { if (-not $p.HasExited) { $p.Kill(); $p.WaitForExit() }; Stop-Web $web; Remove-Item $d -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'the sender ends when a part of its work never answers, and does that part last the next time' {
        $f = "$box\Logs\sender-error.txt"; [void](New-Item -ItemType Directory "$box\Logs" -Force)
        $go = { param($Work) Start-Process $ps "-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command `"`$Root='$box'; . '$box\Touchdown.Checks.ps1'; . '$box\Touchdown.Sender.ps1'; `$script:Beat.At = 'the detailed log'; [void](Start-TdWatch `$script:Beat '$f' 1 3); $Work`"" -PassThru -WindowStyle Hidden }
        $p = & $go '1..16 | ForEach-Object { $script:Beat.N++; Start-Sleep -Milliseconds 500 }; exit 7'; Assert-True ($p.WaitForExit(40000)); Assert-Equal "$($p.ExitCode)|$(Test-Path $f)" '7|False' 'work that goes on is left alone'
        $p = & $go '[Threading.Thread]::Sleep(120000)'; try { Assert-True ($p.WaitForExit(40000)) 'still stuck' } finally { if (-not $p.HasExited) { $p.Kill() } }
        $c = Read-TdCrash (Get-TdPaths $box); Assert-Equal "$($c.Text)|$($c.Part)" 'No answer for 0 minutes from: the detailed log.|the detailed log'; Assert-Equal "$((Read-TdCrash (Get-TdPaths $box)).Text)" ''
    }
    It 'waits by a clock nobody can set back, and never forever for Windows' {
        Assert-True ((Get-Content "$root\Client\Send-Touchdown.ps1" -Raw).Split('}', 2)[1] -notmatch '\$(next|idle)\w+\s*=\s*\[DateTime\]|\[DateTime\]::UtcNow -ge'); Assert-True ((Get-Content "$root\Client\Touchdown.SetupLog.ps1" -Raw) -notmatch 'NextComputerLook = \[DateTime\]')
        foreach ($c in 'Get-CimInstance', 'Invoke-CimMethod') { Assert-Equal $PSDefaultParameterValues["${c}:OperationTimeoutSec"] 30 }
        foreach ($f in Get-ChildItem "$root\Client\*.ps1", "$root\Remediation\*.ps1") { $x = Get-Content $f.FullName -Raw; $at = $x.IndexOf('-Cim'); if ($at -ge 0 -and $f.Name -notin 'Touchdown.Sender.ps1', 'Touchdown.SetupLog.ps1', 'Touchdown.Window.ps1') { $set = $x.IndexOf("'Get-CimInstance:OperationTimeoutSec'"); Assert-True ($set -ge 0 -and $set -lt $x.IndexOf('Get-CimInstance ')) "$($f.Name) has no limit" } }
    }
    It 'the window keeps running when looking for a program fails' {
        Add-Content "$box\Touchdown.Checks.ps1" "`r`nfunction Test-TdSessionProcess { throw 'boom' }"; $home0 = $env:LOCALAPPDATA; $env:LOCALAPPDATA = "$box\local"          # its error file goes there, not to the person running this
        try { $p = Start-Process $ps "-NoProfile -STA -ExecutionPolicy Bypass -File `"$box\Start-Touchdown.ps1`" -DryRun -StatePath `"$box\state2.json`"" -PassThru -WindowStyle Hidden } finally { $env:LOCALAPPDATA = $home0 }
        try {
            $log = "$box\local\Touchdown\error.txt"; for ($i = 0; $i -lt 60 -and -not (Test-Path $log) -and -not $p.HasExited; $i++) { Start-Sleep -Milliseconds 250 }
            Start-Sleep 1; $size = (Get-Item $log).Length; Assert-True (-not $p.WaitForExit(3000)) 'it quit'; Assert-Equal (Get-Item $log).Length $size 'logged at every tick'
        } finally { if (-not $p.HasExited) { $p.Kill(); $p.WaitForExit() } }
    }
    Remove-Item $box -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'What was still open at the finish' {
    $list = $config | ConvertTo-Json -Depth 8 | ConvertFrom-Json; $list.items = @($list.items) + ('[{"id":"od","name":"OneDrive","required":false,"check":{"type":"onedrive"}},{"id":"z","name":"Zoom","required":false,"check":{"type":"app","name":"Zoom*"}}]' | ConvertFrom-Json)
    $g1 = '11111111-2222-3333-4444-555555555555'; $g2 = 'aaaaaaaa-2222-3333-4444-555555555555'; $on = 'Disk encryption (BitLocker): done, protection is on.'
    $finish = { param([string[]]$Waiting = @(), [hashtable]$Said = @{}, [string]$Result = 'completed')
        $b = New-Box; $id = [guid]::NewGuid().ToString(); $script:FollowLooked = @{}; $ev = { param($Type, $Item = '', $Status = '') Add-TdEvent $b $list ([pscustomobject]@{ runId = $id; sid = 'S-1-12-1-1-2-3-4'; startedUtc = [DateTime]::UtcNow.ToString('o'); type = $Type; timeUtc = [DateTime]::UtcNow.ToString('o'); itemId = $Item; status = $Status; detail = '' }) }
        & $ev 'started'; foreach ($i in $list.items) { if ($i.id -notin $Waiting) { & $ev 'check' $i.id 'ok' } }; & $ev $Result; & $ev 'done'; $Said.x = 'x'; [IO.File]::WriteAllText("$($b.Root)\Private\said.json", ($Said | ConvertTo-Json -Depth 5)); Get-ChildItem $b.Queue -Recurse -Filter *.json | Remove-Item; $b }
    $new = { param($Box) @(Get-ChildItem $Box.Queue -Recurse -Filter *.json | Sort-Object Name | ForEach-Object { $e = Get-Content $_.FullName -Raw | ConvertFrom-Json; Remove-Item $_.FullName; $rest = if ($e.type -eq 'check') { " $($e.status)" } else { $e.detail -replace ' \(Log: .*' }; "$($e.type) $($e.itemId)$rest" }) -join '|' }
    $state = @{ Facts = @{}; Items = @{}; Looks = 0 }; $look = { $state.Looks++; $state.Facts }; $item = { param($i, $s) [pscustomobject]@{ Look = $(if ($i.id -eq 'od') { 'unseen' } elseif ($state.Items[$i.id]) { 'ok' } else { 'open' }); Detail = '' } }
    $go = { param($Box, [double]$Minutes = -1) if ($Minutes -ge 0) { Set-Used $Box ($Minutes / 60) }; Update-TdFollowUp $Box $list $look $item }
    $fresh = { param($Facts = @{}) $state.Facts = $Facts; $state.Items = @{}; $state.Looks = 0 }
    It 'changes nothing when all was right, or when the setup failed' {
        & $fresh @{ bitlocker = $on; "app:$g1" = 'Zoom finished installing.'; "script:$g2" = "Script 'X' finished: Success." }
        $b = & $finish; Assert-Equal (& $go $b) $false; Assert-Equal (& $new $b) ''; Assert-Equal (Get-TdNextStep $b $list @(Read-TdRun $b) $true) 'tidy'; [void](& $go $b 5); Assert-Equal $state.Looks 1 'looked once'; Remove-Item $b.Root -Recurse -Force
        $b = & $finish @('a') @{} 'failed'; Assert-Equal (& $go $b) $false; Assert-Equal (& $new $b) ''; Remove-Item $b.Root -Recurse -Force
    }
    It 'sends only what changed, then one line that all is right, and stops' {
        & $fresh @{ bitlocker = 'Disk encryption (BitLocker): encrypting now.'; "app:$g1" = 'App 11111111 FAILED to install (state 5000, error 1603).'; "script:$g2" = "Script 'Script aaaaaaaa' finished: Failed." }
        $b = & $finish @('c') @{ bitlocker = 'Disk encryption (BitLocker): encrypting now.'; "app:$g1" = 'App 11111111 FAILED to install.'; "log:$g1" = 'yes'; "script:$g2" = "Script 'Script aaaaaaaa' finished: Failed." }
        Assert-Equal (& $go $b) $true; Assert-Equal (& $new $b) '' 'IT heard all of it before the finish'; Assert-Equal (Get-TdNextStep $b $list @(Read-TdRun $b) $true) 'follow'
        [void](& $go $b 2); Assert-Equal (& $new $b) ''; $state.Facts["app:$g1"] = 'App 11111111 is downloading or installing.'; [void](& $go $b 4); Assert-Equal (& $new $b) '' 'trying again is no news'
        $state.Facts["app:$g1"] = 'App 11111111 finished installing.'; $state.Items.c = $true; Assert-Equal (& $go $b 6) $true; Assert-Equal (& $new $b) 'check c ok|info App 11111111 finished installing.'
        $state.Facts["app:$g2"] = 'App aaaaaaaa finished installing.'; $state.Facts["script:$g2"] = "Script 'Script aaaaaaaa' finished: Success."; [void](& $go $b 8); Assert-Equal (& $new $b) "info Script 'Script aaaaaaaa' finished: Success." 'an app that was never a problem is no news'
        $state.Facts.Remove('bitlocker'); Assert-Equal (& $go $b 10) $true 'no answer is not a yes'; Assert-Equal (& $new $b) ''
        $state.Facts.bitlocker = $on; Assert-Equal (& $go $b 12) $false; Assert-Equal (& $new $b) "info $on|info Everything that was still open is right now: $(@($list.items | Where-Object id -eq 'c')[0].name), App 11111111, Script aaaaaaaa and BitLocker."
        Assert-Equal (Get-TdNextStep $b $list @(Read-TdRun $b) $true) 'tidy'; [void](& $go $b 20); Assert-Equal (& $new $b) ''; Remove-Item $b.Root -Recurse -Force
    }
    It 'says an app that failed only after the finish, once' {
        & $fresh @{ "app:$g1" = 'App 11111111 is downloading or installing.' }; $b = & $finish @() @{ "app:$g1" = 'App 11111111 is installing.' }; Assert-Equal (& $go $b) $true; Assert-Equal (& $new $b) ''
        $state.Facts["app:$g1"] = 'App 11111111 FAILED to install (state 5000, error 1).'; [void](& $go $b 2); $state.Facts["app:$g1"] = 'App 11111111 FAILED to install (state 5000, error 2).'; [void](& $go $b 4); Assert-Equal (& $new $b) 'info App 11111111 FAILED to install (state 5000, error 1).'; Remove-Item $b.Root -Recurse -Force
    }
    It 'looks every minute, then every 5, then every 30, and stops after 24 hours with the computer on' {
        & $fresh; $b = & $finish @('a', 'od') @{ secureboot = 'Secure Boot is OFF.' }; [void](& $go $b)
        $at = foreach ($m in 1..1439) { if ($m -gt 130 -and $m % 10) { continue }; $n = $state.Looks; [void](& $go $b $m); if ($state.Looks -gt $n) { $m } }
        Assert-Equal (($at | Where-Object { $_ -lt 15 }) -join ',') ((1..14) -join ','); Assert-Equal (($at | Where-Object { $_ -ge 15 -and $_ -lt 120 }) -join ',') ((@(19..119) | Where-Object { $_ % 5 -eq 4 }) -join ','); $late = @($at | Where-Object { $_ -gt 180 }); Assert-Equal @(1..($late.Count - 1) | Where-Object { $late[$_] - $late[$_ - 1] -ne 30 }).Count 0 'every half hour'; Assert-Equal (& $new $b) '' 'quiet all day'
        Assert-Equal (& $go $b 1441) $false; Assert-Equal (& $new $b) "info Still open 24 hours after the finish: Item A. Touchdown stops checking. Not checked, because only the person's own window can see it: OneDrive. Secure Boot is OFF."; Assert-Equal (Get-TdNextStep $b $list @(Read-TdRun $b) $true) 'tidy'; Remove-Item $b.Root -Recurse -Force
    }
    It 'says at once what nobody can see without the person, and does not guess' {
        & $fresh; $b = & $finish @('od'); Assert-Equal (& $go $b) $false; Assert-Equal (& $new $b) "info Not checked, because only the person's own window can see it: OneDrive."; Remove-Item $b.Root -Recurse -Force
        $see = { param($Check, $Owner = @()) (Test-TdLateItem ([pscustomobject]@{ check = ($Check | ConvertFrom-Json) }) $me { $Owner }.GetNewClosure()).Look }
        foreach ($x in '{"type":"onedrive"}', '{"type":"script","file":"a.ps1"}', '{"type":"process","name":"a","loaded":true}', '{"type":"file","path":"%LOCALAPPDATA%\\a"}', '{"type":"file","path":"%UserProfile%\\a"}') { Assert-Equal (& $see $x) 'unseen' $x }
        Assert-Equal (& $see '{"type":"process","name":"a"}' $me) 'ok'; Assert-Equal (& $see '{"type":"process","name":"a"}' 'S-1-5-18') 'open' 'somebody else has it open'; Assert-Equal (& $see '{"type":"file","path":"%WINDIR%\\notepad.exe"}') 'ok'; Assert-Equal (& $see '{"type":"service","name":"EventLog"}') 'ok'; Assert-Equal (& $see '{"type":"app","name":"No such app 123"}') 'open'
        $k = "TouchdownTest-$PID"; try { [void](New-Item "HKCU:\Software\$k"); Assert-Equal (& $see ('{"type":"registry","path":"HKCU:\\Software\\KEY"}'.Replace('KEY', $k))) 'ok' 'in their own part of the registry'; Assert-Equal (Test-TdLateItem ([pscustomobject]@{ check = [pscustomobject]@{ type = 'registry'; path = "HKCU:\Software\$k" } }) 'S-1-12-1-9-9-9-9').Look 'open' } finally { Remove-Item "HKCU:\Software\$k" }
        $p = [Diagnostics.Process]::GetCurrentProcess().ProcessName; Assert-Equal (Test-TdLateItem ([pscustomobject]@{ check = [pscustomobject]@{ type = 'process'; name = $p } }) $me).Look 'ok' 'the real question to Windows'
    }
    It 'takes these lines only from ourselves, also in a full log, and counts the time after giveUpHours too' {
        & $fresh; $b = & $finish @('a'); [void](& $go $b); $r = Read-TdRun $b; $note = { param($Json) ConvertFrom-TdDrop $Json $list }
        $e = & $note "{`"schema`":1,`"runId`":`"$($r.runId)`",`"timeUtc`":`"2026-12-31T10:00:00Z`",`"startedUtc`":`"2026-12-31T10:00:00Z`",`"type`":`"check`",`"itemId`":`"a`",`"status`":`"ok`",`"follow`":true}"; $e | Add-Member sid $r.sid; Add-TdEvent $b $list $e; Assert-Equal (& $new $b) '' 'the window cannot say it'
        $r.seq = 5000; Save-TdRunFile $b $r; $state.Items.a = $true; [void](& $go $b 2); Assert-Equal (& $new $b) 'check a ok|info Everything that was still open is right now: Item A.'; Remove-Item $b.Root -Recurse -Force
        $b = & $finish @('a'); $state.Items = @{}; [void](& $go $b); Set-Used $b 50; $r = Read-TdRun $b; $r.lookedUtc = [DateTime]::UtcNow.AddMinutes(-2).ToString('o'); Save-TdRunFile $b $r; Stop-TdOldRun $b $list; Assert-True ((Read-TdRun $b).usedSeconds -gt 180000); Assert-Equal (Read-TdRun $b).result 'completed'; Remove-Item $b.Root -Recurse -Force
    }
    It 'stops after one try when the last look never answers' {
        & $fresh; $b = & $finish @('a'); [void](& $go $b); Set-Used $b 25; try { [void](Update-TdFollowUp $b $list { throw 'hung' } $item) } catch { }; Assert-Equal (& $new $b) ''; $script:FollowLooked = @{}
        Assert-Equal (Update-TdFollowUp $b $list { throw 'hung' } $item) $false; Assert-Equal (& $new $b) 'info Still open 24 hours after the finish: Item A. Touchdown stops checking.'; Remove-Item $b.Root -Recurse -Force
    }
    It 'sends a group of settings that still waited when the window closed, once' {
        $raw = @{ log = 'x'; id = 454; record = 1; text = 'the event' }; $said = { @{ 'grp:G' = @(@{ t = [string][DateTime]::UtcNow.AddSeconds(-1).Ticks; n = 1; p = './Device/A/One'; a = 'Policy'; raw = $raw }, @{ t = [string][DateTime]::UtcNow.Ticks; n = 2; p = './Device/A/Two'; a = 'Policy'; raw = $null }); 'howgrp:G' = @('MDM454', 'error', '0x80070005', '', '0', 'a log'); 'sincegrp:G' = [string][DateTime]::UtcNow.Ticks } }; $line = '2 settings were not accepted by Windows, in Policy (HRESULT 0x80070005). First: One, Two.'
        foreach ($waiting in @(), @('a')) {
            & $fresh; $b = & $finish $waiting (& $said); $script:Said = $null; [void](& $go $b); $q = @(Get-ChildItem $b.Queue -Recurse -Filter *.json)[0]; $x = Get-Content $q.FullName -Raw | ConvertFrom-Json; Assert-Equal $x.raw.record 1; Assert-True ($x.raw.text -match 'record 2 \./Device/A/Two') $x.raw.text
            Assert-Equal (& $new $b) "info $line"; $f = Read-TdSaid "$($b.Root)\Private\said.json"; Assert-Equal @($f.Keys -like 'grp:*').Count 0; Assert-Equal $f.x 'x' 'the rest is still there'; [void](& $go $b 5); Assert-Equal (& $new $b) '' 'once'; Remove-Item $b.Root -Recurse -Force
        }
        # What is only in memory yet counts too.
        & $fresh; $b = & $finish; $script:Said = @{ Stamp = "$($b.Root)\Private\said.json 1 1"; Next = 0; Data = (& $said) }; [void](& $go $b); Assert-Equal (& $new $b) "info $line"; $script:Said = $null; Remove-Item $b.Root -Recurse -Force
    }
    It 'leaves a closed window to the later looks, also when the policy is still open' {
        & $fresh; $b = New-Box; $c = $list | ConvertTo-Json -Depth 8 | ConvertFrom-Json; $c | Add-Member accept ([pscustomobject]@{ title = 'x' }) -Force; $id = [guid]::NewGuid().ToString(); $script:FollowLooked = @{}; $script:Said = $null; $script:looked = 0
        $ev = { param($Type, $Item = '', $Status = '') Add-TdEvent $b $c ([pscustomobject]@{ runId = $id; sid = 'S-1-12-1-1-2-3-4'; startedUtc = [DateTime]::UtcNow.ToString('o'); type = $Type; timeUtc = [DateTime]::UtcNow.ToString('o'); itemId = $Item; status = $Status; detail = '' }) }
        & $ev 'started'; foreach ($i in $c.items) { & $ev 'check' $i.id 'ok' }; & $ev 'completed'; $k = "app:$g1"; $bad = 'App 11111111 FAILED to install (state 5000, error 1).'; $d = "$($b.Root)\ime"; [void](New-Item -ItemType Directory $d)
        Update-TdSetupLog $b $c $d { $script:looked++; @{} }; Assert-Equal $script:looked 1 'the window is still open'; & $ev 'done'; Get-ChildItem $b.Queue -Recurse -Filter *.json | Remove-Item; Assert-Equal (Test-TdRunClosed $c (Read-TdRun $b)) $false 'the policy is open'
        $script:Said = $null; Update-TdSetupLog $b $c $d { $script:looked++; @{ $k = $bad } }; Assert-Equal $script:looked 1 'not looked'; $state.Facts = @{ $k = $bad }; [void](Update-TdFollowUp $b $c $look $item); Assert-Equal (& $new $b) "info $bad" 'so IT hears it'; Remove-Item $b.Root -Recurse -Force
    }
    It 'switches the task of the window on again before it starts it' {
        $x = [IO.File]::ReadAllText("$root\Client\Send-Touchdown.ps1"); $all = [Management.Automation.Language.Parser]::ParseInput($x, [ref]$null, [ref]$null).FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] -and $n.GetCommandName() -like '*-ScheduledTask' -and $n.Extent.Text -match 'Touchdown Window' }, $true) | ForEach-Object { $_.GetCommandName() }
        Assert-Equal (($all | Where-Object { $_ -ne 'Disable-ScheduledTask' }) -join ' ') 'Enable-ScheduledTask Start-ScheduledTask'; Assert-Equal ([regex]::Matches($x, '\. \$window\b').Count) 2 'both ways go through there'
        # The real loop after IT started over: no runs, and somebody at the desktop.
        $h = New-Home; $d = $h.Root; Copy-Item "$root\Client\*.ps1" $d; [void](New-Item -ItemType Directory "$d\ime"); $at = '. "$PSScriptRoot\Touchdown.SetupLog.ps1"'; $note = 'function NAME { [IO.File]::AppendAllText("$PSScriptRoot\calls.txt", "NAME ") }; '
        $fake = '$script:ImeLogFolder = "$PSScriptRoot\ime"; function Test-TdNewDesktop { $true }; function Save-TdProblem { }; function Set-ItemProperty { }; function Write-TdEventLog { }; function Get-TdDeviceCertificate { }; ' + $note.Replace('NAME', 'Start-ScheduledTask') + $note.Replace('NAME', 'Enable-ScheduledTask')
        [IO.File]::WriteAllText("$d\Send-Touchdown.ps1", $x.Replace($at, "$at; $fake")); $p = Start-Process "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$d\Send-Touchdown.ps1`" -NoCleanup" -PassThru -WindowStyle Hidden
        try { $w = [Diagnostics.Stopwatch]::StartNew(); $did = ''; while ($w.Elapsed.TotalSeconds -lt 60 -and $did -notmatch 'Start-') { Start-Sleep -Milliseconds 300; $did = try { [IO.File]::ReadAllText("$d\calls.txt") } catch { '' } }; Assert-True $did.StartsWith('Enable-ScheduledTask Start-ScheduledTask ') $did } finally { if (-not $p.HasExited) { $p.Kill(); [void]$p.WaitForExit(5000) }; Remove-Item $d -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'goes on after a restart without a window, a heartbeat or a clean-up, and then tidies up' {
        # The real loop. Everything that would touch this computer is a stand-in, also the installer.
        & $fresh; $web = New-Web; $b = & $finish @('b'); $d = $b.Root; $web.Reply['/events'] = @{ Code = 200 }; Copy-Item "$root\Client\*.ps1", "$root\Client\touchdown.schema.json" $d; [void](New-Item -ItemType Directory "$d\ime"); [IO.File]::WriteAllText("$d\Install-Touchdown.ps1", 'param([switch]$Cleanup) [IO.File]::WriteAllText("$PSScriptRoot\cleaned.txt", "$Cleanup")')
        $c = $config | ConvertTo-Json -Depth 8 | ConvertFrom-Json; $c.relayUrl = $web.Url; $c | Add-Member runFor firstUser; $c.items[1].check.path = "$d\late.txt"; [IO.File]::WriteAllText("$d\touchdown.json", ($c | ConvertTo-Json -Depth 8))
        $x = [IO.File]::ReadAllText("$d\Send-Touchdown.ps1"); $at = '. "$PSScriptRoot\Touchdown.SetupLog.ps1"'; Assert-True $x.Contains($at); $note = 'function NAME { [IO.File]::AppendAllText("$PSScriptRoot\calls.txt", "NAME ") }; '
        $fake = '$script:ImeLogFolder = "$PSScriptRoot\ime"; function Save-TdProblem { }; function Set-ItemProperty { }; function Write-TdEventLog { }; function Get-TdDeviceCertificate { }; function Get-TdSetupFact { @{} }; function Get-TdDiskFact { }; ' + $note.Replace('NAME', 'Start-ScheduledTask') + $note.Replace('NAME', 'Disable-ScheduledTask') + 'function Enable-ScheduledTask { }; '
        [IO.File]::WriteAllText("$d\Send-Touchdown.ps1", $x.Replace($at, "$at; $fake").Replace("'HKLM:\SOFTWARE\Touchdown'", "'HKLM:\SOFTWARE\Touchdown-not-here'"))
        $start = { Start-Process "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$d\Send-Touchdown.ps1`"" -PassThru -WindowStyle Hidden }; $wait = { param($What) $w = [Diagnostics.Stopwatch]::StartNew(); while ($w.Elapsed.TotalSeconds -lt 60 -and -not (& $What)) { Start-Sleep -Milliseconds 300 }; [bool](& $What) }; $p = $null
        try {
            $p = & $start; Assert-Equal (& $wait { (Test-Path "$d\calls.txt") -and [IO.File]::ReadAllText("$d\calls.txt") -match 'Disable' }) $true 'it follows'; Start-Sleep 5; Assert-Equal $p.HasExited $false; Assert-True ([IO.File]::ReadAllText("$d\calls.txt").EndsWith('Disable-ScheduledTask ')) 'no window from here on'; Assert-Equal (Test-Path "$d\cleaned.txt") $false; Assert-Equal @($web.Seen.ToArray() | Where-Object Path -eq '/events').Count 0 'nothing to say, so nothing is sent'
            $cpu = $p.TotalProcessorTime.TotalSeconds; Start-Sleep 20; $p.Refresh(); $used = $p.TotalProcessorTime.TotalSeconds - $cpu; Write-Host "     processor time in 20 seconds of waiting: $([Math]::Round($used, 2))"; Assert-True ($used -lt 1.5) "$used"
            $p.Kill(); [void]$p.WaitForExit(5000); [IO.File]::WriteAllText("$d\late.txt", 'x'); Remove-Item "$d\calls.txt"; $p = & $start; Assert-Equal (& $wait { Test-Path "$d\cleaned.txt" }) $true 'tidied up'; Assert-Equal ([IO.File]::ReadAllText("$d\cleaned.txt")) 'True'; Assert-Equal ([bool]((Test-Path "$d\calls.txt") -and [IO.File]::ReadAllText("$d\calls.txt") -match 'Start')) $false 'no window after a restart'; Assert-Equal $p.WaitForExit(25000) $true 'the watcher looks every 15 seconds'
            $e = @($web.Seen.ToArray() | Where-Object Path -eq '/events' | ForEach-Object { ($_.Body | ConvertFrom-Json).events }); Assert-Equal (($e | ForEach-Object { "$($_.type) $($_.itemId)$($_.status)$($_.detail)" }) -join '|') 'check bok|info Everything that was still open is right now: Item <B>.'
        } finally { if ($p -and -not $p.HasExited) { $p.Kill(); [void]$p.WaitForExit(5000) }; Stop-Web $web; Remove-Item $d -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Secrets and names on every road out' {
    $dm = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin'; $mark = 'Hunter2Wifi'
    $road = { param([int]$Id, [string]$Message, [object[]]$Values = @(), [string]$Log = $dm)          # what goes out for one event: the line and the raw text
        $e = [pscustomobject]@{ Id = $Id; RecordId = 9; ProviderName = 'p'; TimeUtc = [DateTime]::UtcNow; Level = 2; LogName = $Log; Values = $Values; Message = $Message }
        $l = Get-TdTroubleLine $Log $e @{}; $text = if (@((Get-Command Get-TdRawText).Parameters.Keys) -contains 'Id') { Get-TdRawText $Message $script:ErrorLogs[$Log].Area $true -Id $Id } else { Get-TdRawText $Message $script:ErrorLogs[$Log].Area $true }
        "$(Hide-TdSecret "$($l.Text)") || $((New-TdEventRaw $e $text).text)"
    }
    $set = 'MDM PolicyManager: Set policy string, Policy: (WiFiKey), Area: (Custom), EnrollmentID requesting set: (11111111-2222-3333-4444-555555555555), Current User: (Device), String: (VALUE), Enrollment Type: (0x6), Scope: (0x0), Result:(0x80070057) The parameter is incorrect.'
    It 'never sends what a setting is set to, whatever is in it, and keeps which setting and the error' {
        foreach ($v in $mark, "my (big) $mark) x", "$mark), Enrollment Type: (0x6), Result: ($mark) $mark", "line one`r`n$mark`r`nline three", "<a>$mark</a>", "Result: (0x0) $mark", '') { $x = & $road 810 $set.Replace('VALUE', $v); Assert-True ($x -notmatch $mark -and $x -notmatch 'line (one|three)') "$v gave $x"; Assert-Equal ([regex]::Matches($x, 'WiFiKey\).+?0x80070057|0x80070057\).+?WiFiKey').Count -ge 1) $true $x }
        foreach ($n in 30, 8) { $cut = $set.Replace('VALUE', $mark * 5); $x = & $road 810 $cut.Substring(0, $cut.IndexOf($mark) + $n); Assert-True ($x -notmatch 'Hunter2' -and $x -match 'WiFiKey') "cut off: $x" }
        foreach ($x in (& $road 809 $set.Replace('string', 'int').Replace('String', 'Int').Replace('VALUE', '-2147467259') @('WiFiKey', -2147467259)), (& $road 4504 'MDM Registry Provider: Set value with failure, URI: (./Vendor/MSFT/Registry/HKLM/Software/Contoso/X), Data Type: (4), Int: (2147500037), Enrollment ID: (z), Result: (0x80070005).' @(2147500037))) { Assert-True ($x -notmatch '2147|80004005' -and $x -match '0x8007') $x }
        $x = & $road 4505 "MDM Registry Provider: Set value with failure, URI: (./Vendor/MSFT/Registry/HKLM/Software/Contoso/VpnPsk), Data Type: (1), String: ({`"message`":`"$mark`"}), Enrollment ID: (z), Result: (0x80070005)" @("{`"message`":`"$mark`"}"); Assert-True ($x -notmatch $mark -and $x -match 'VpnPsk' -and $x -match '0x80070005') $x
    }
    It 'sends nothing of such an event in another language but its code' {
        $de = "MDM-Richtlinien-Manager: Zeichenfolge festlegen, Richtlinie: (WLAN), Bereich: (X), Zeichenfolge: ($mark), Typ: (0x6), Ergebnis: (0x80070005)"
        Assert-Equal (Get-TdRawText $de 'Device management' $false) ''; $e = [pscustomobject]@{ Id = 810; RecordId = 9; ProviderName = 'p'; TimeUtc = [DateTime]::UtcNow; Level = 2; LogName = $dm; Values = @("{`"message`":`"$mark`"}", -2147467259); Message = $de }
        $x = (Get-TdTroubleLine $dm $e @{}).Text; Assert-True ($x -notmatch "$mark|80004005" -and $x -match '80070005') $x
        $x = & $road 810 $de; Assert-True ($x -notmatch $mark) "an unknown label in an event that has a value: $x"
    }
    It 'takes the value out of every text Windows itself has for these events' {
        $all = try { @((Get-WinEvent -ListProvider 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider' -ErrorAction Stop).Events | Where-Object { $_.Description }) } catch { @() }
        if ($all.Count -and [Globalization.CultureInfo]::CurrentUICulture.TwoLetterISOLanguageName -eq 'en') {
            $n = 0; foreach ($e in $all) {
                $text = [regex]::Replace($e.Description, '(?i)\b((?:string|int|binary|value|data|payload) *: *\(|command: \(setup\.exe |command: \()%\d+', "`${1}setup.exe $mark=$mark"); if ($text -eq $e.Description) { continue }
                $n++; $x = & $road $e.Id $text; Assert-True ($x -notmatch "=$mark") "$($e.Id): $x"
            }
            Assert-True ($n -ge 20) "only $n texts looked at"
        }
    }
    It 'keeps only the names of an install command in an event' {
        foreach ($i in @(1924, 'Install command'), @(1925, 'Uninstall command'), @(1926, 'Command')) {
            $x = & $road $i[0] "EnterpriseDesktopAppManagement CSP: It failed. $($i[1]): (`"C:\Windows\system32\msiexec.exe`" /i `"C:\a (1).msi`" /qn JOINCODE=$mark SITE=`"($mark)`"), MSI ProductCode: {x}, User SID: (S-1-5-18), Result: (0x80070643)."
            Assert-True ($x -notmatch $mark -and $x -match 'msiexec\.exe' -and $x -match 'JOINCODE=\*\*\*') "$($i[0]): $x"
        }
    }
    It 'hides tokens, tags, keys and spoken passwords in any line' {
        $jwt = 'eyJhbGciOiJSUzI1NiJ9.eyJzdWIiOiJodW50ZXIyIn0.c2lnbmF0dXJl'; $pem = "-----BEGIN PRIVATE KEY-----`nhunter2"
        foreach ($c in 'Authorization: Bearer hunter2abc', 'Authorization: Basic hunter2abc==', 'Bearer hunter2abcdefgh', '<Password>hunter2</Password>', '<wsse:Password Type="x">hunter2</wsse:Password>', '&lt;password&gt;hunter2&lt;/password&gt;', '<keyMaterial>hunter2', '<add key="ApiKey" value="hunter2"/>', '{\"password\":\"hunter2\"}', '{"password":"a\"hunter2"}',
            'password is hunter2', 'The password hunter2 was wrong', 'Password "hunter2 x" refused', 'passcode hunter2', 'net user admin hunter2 /add', 'net1 user "the admin" "hunter2 x" /add', 'schtasks /create /ru bob /rp hunter2', 'setup.exe -uninstallpw hunter2', 'setup.exe -phunter2', 'PASSWORD :hunter2', 'Kennwort: hunter2', 'passphrase: one hunter2 three', $pem) { Assert-True ((Hide-TdSecret $c) -notmatch 'hunter2') "$c gave $(Hide-TdSecret $c)" }
        foreach ($c in "got $jwt back", "token=$jwt", "cut off: $($jwt.Substring(0, 40))") { Assert-True ((Hide-TdSecret $c) -notmatch 'eyJ') "$c gave $(Hide-TdSecret $c)" }
        foreach ($c in 'Product key AB1CD-EF2GH-IJ3KL-MN4OP-QR5ST refused', 'slmgr /ipk AB1CD-EF2GH-IJ3KL-MN4OP-QR5ST', 'Recovery 111111-222222-333333-444444-555555-666666-777777-888888') { Assert-True ((Hide-TdSecret $c) -notmatch 'EF2GH|222222') (Hide-TdSecret $c) }
    }
    It 'leaves ordinary sentences as they are' {
        foreach ($ok in 'The password is wrong.', 'The password is not set.', 'The user name or password is incorrect.', 'Your password has expired.', 'Bearer token is missing.', 'Basic authentication is turned off.', 'The token was refused (0x80070005).', 'The secret is saved in Windows.', 'Windows PowerShell 5.1.26300.1 is installed.', 'Policy key HKLM\Software\Contoso was made.',
            'The password of the local administrator is set to go to Microsoft Entra.', 'App 11111111-2222-3333-4444-555555555555 is installing.', 'install.ps1 -path C:\x1 -port 8080', 'Time zone: W. Europe Standard Time.') { Assert-Equal (Hide-TdSecret $ok) $ok }
    }
    It 'hides the name of a person however it is written' {
        foreach ($c in 'Display Name: Jane Smith', 'Display Name Jane Smith', '{"displayName":"Jane Smith"}', '<DisplayName>Jane Smith</DisplayName>', 'Given name: Jane, Surname: Smith', '"family_name": "Smith"', 'Signed in as jsmith', 'logged on as Jane Smith', 'CN=Jane Smith,OU=HR,DC=contoso', 'ldap://dc01/CN=Jane Smith,OU=x', 'mail jsmith%40contoso.example') { $x = Hide-TdPerson $c; Assert-True ($x -notmatch '(?i)jane|smith|contoso') "$c gave $x" }
        foreach ($ok in 'Issued by CN=Microsoft Intune MDM Device CA', 'The app is signed in as the system account.', 'The display name is missing.') { Assert-Equal (Hide-TdPerson $ok) $ok }
    }
    It 'cleans what the window and Windows'' own errors add, in the queue and in the logs on the computer' {
        $b = New-Box
        try {
            Start-TdSetupRun $b $config; $r = @(Read-TdRun $b)[0]; Add-TdNews $b $config 'It broke. Authorization: Bearer hunter2abc'; Write-TdAudit $b 'send-delayed' @{ reason = 'No. password is hunter2' }
            Add-TdEvent $b $config ([pscustomobject]@{ runId = $r.runId; sid = $r.sid; startedUtc = $r.startedUtc; type = 'info'; timeUtc = [DateTime]::UtcNow.ToString('o'); itemId = ''; status = ''; detail = 'Said <Password>hunter2</Password>' })
            $n = 0; foreach ($f in Get-ChildItem $b.Root -Recurse -File) { $n++; Assert-True ([IO.File]::ReadAllText($f.FullName) -notmatch 'hunter2') $f.Name }; Assert-True ($n -ge 4) "$n files"
        } finally { Remove-Item $b.Root -Recurse -Force }
    }
    It 'stays quick, also with long and odd lines' {
        $w = [Diagnostics.Stopwatch]::StartNew(); foreach ($i in 1..2000) { [void](Hide-TdSecret 'Google Chrome is downloading: 40% of 120 MB. (Log: C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\AppWorkload.log)') }; Assert-True ($w.Elapsed.TotalSeconds -lt 20) "2000 lines took $($w.Elapsed.TotalSeconds) seconds"
        foreach ($t in ('password ' * 450), ('<password ' * 400), ('a' * 4000), ('key-' * 1000), ('"' * 4000), ('CN=' * 1300), ('value: (' * 500), ('eyJ.' * 1000), ('\' * 4000), ('command: (' * 400), ('name ' * 800)) { $w.Restart(); [void](Hide-TdSecret $t); [void](Hide-TdPerson $t); [void](& $road 810 $t); Assert-True ($w.Elapsed.TotalSeconds -lt 2) "$($t.Substring(0, 12)) took $($w.Elapsed.TotalSeconds) seconds" }
    }
}

Describe 'Second look at the client' {
    $t = '2026-12-26T19:00:00Z'; $sid = 'S-1-5-21-1-2-3-1001'; Mock Get-TdResetToken { '' }
    $ask = $json.Replace('"items":[', '"accept":{"mode":"text","title":"P","text":"T","allowDecline":true},"items":[') | ConvertFrom-Json
    $ev = { param($Run, $Type, $Policy) $e = [pscustomobject]@{ runId = $Run; sid = $sid; startedUtc = $t; type = $Type; timeUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); itemId = ''; status = 'ok'; detail = '' }; if ($Policy) { $e | Add-Member policy (ConvertTo-TdPolicy ([pscustomobject]$Policy)) }; $e }
    $queued = { param($Box) @(Get-ChildItem $Box.Queue -Recurse -Filter *.json | Sort-Object Name | ForEach-Object { Get-Content $_.FullName -Raw | ConvertFrom-Json }) }
    Context 'OneDrive' {
        It 'is not green any more once the person signed out, so setup does not finish' {
            $c = '{"timing":{"overdueMinutes":120},"items":[{"id":"onedrive","name":"OneDrive","required":true,"latch":true,"check":{"type":"onedrive","backup":true}},{"id":"x","name":"X","required":true,"check":{"type":"app","name":"x"}}]}' | ConvertFrom-Json
            $script:sync = 1; Mock Get-TdSyncStatus { $script:sync }; Mock Get-TdCloudState { 9 }; $at = [DateTime]::UtcNow
            $s = New-TdState -Config $c; $say = { param($R, $X = $false) @(Update-TdState $s $c @{ onedrive = $R; x = (New-TdResult $X) } $at) }
            [void](& $say (Get-TdSyncAnswer 'C:\x' 'C:\x')); Assert-Equal $s.items.onedrive.status 'ok'
            foreach ($bad in 64, 0, $null, -1073741823) { $script:sync = $bad; Mock Get-TdCloudState { 0 }; [void](& $say (Get-TdSyncAnswer 'C:\x' @())); Assert-Equal $s.items.onedrive.status 'ok' "a break in syncing ($bad)" }
            [void](& $say (New-TdResult $false 'Sign in with your work account.') $true); Assert-Equal "$($s.items.onedrive.status)|$($s.result)" 'waiting|' 'signed out'
            $script:sync = 64; [void](& $say (Get-TdSyncAnswer 'C:\x' @()) $true); Assert-Equal "$($s.items.onedrive.status)|$($s.result)" 'waiting|' 'it has to be proven again'
            $script:sync = 1; [void](& $say (Get-TdSyncAnswer 'C:\x' @()) $true); Assert-Equal "$($s.items.onedrive.status)|$($s.result)" 'ok|completed'
        }
        It 'waits for every folder, also while it is busy, and says which one' {
            $script:at = @{ 'C:\a' = 9; 'C:\b' = 0; 'C:\c' = 9 }; Mock Get-TdCloudState { $script:at[$Path] }; Mock Get-TdSyncStatus { 2 }; $f = 'C:\a', 'C:\b', 'C:\c'
            $r = Get-TdSyncAnswer 'C:\x' $f; Assert-Equal "$($r.Ok)|$($r.Detail)" 'False|OneDrive is signed in but not syncing yet. Your Documents folder is still being added.'; Assert-Equal (Get-TdProp $r 'Break') $null
            $script:at['C:\c'] = 0; Assert-Equal (Get-TdSyncAnswer 'C:\x' $f).Detail 'OneDrive is signed in but not syncing yet. Your Documents and Pictures folders are still being added.'
            $script:at['C:\b'] = $script:at['C:\c'] = 1; Assert-Equal (Get-TdSyncAnswer 'C:\x' $f).Detail 'Syncing now (status 2).'
        }
    }
    It 'a closed policy does not come back in the same sign-in when the clock is set right' {
        $is = { param($Was, $Now) Test-TdAskedAlready ([pscustomobject]@{ askedSignIn = $Was }) $Now }
        Assert-Equal (& $is 'S-1-5-5-0-7 20261226185958' 'S-1-5-5-0-7 20261226190003') $true 'five seconds, in the next hour'; Assert-Equal (& $is 'S-1-5-5-0-7 2026122618' 'S-1-5-5-0-7 20261226185958') $true 'saved by an older Touchdown'
        Assert-Equal (& $is 'S-1-5-5-0-7 20261226185958' 'S-1-5-5-0-8 20261226185958') $false 'another sign-in'; Assert-Equal (& $is 'S-1-5-5-0-7 20261226185958' 'S-1-5-5-0-7 20261227090000') $false 'the same number after a restart'
        Assert-Equal (& $is '' '') $false; Assert-Equal (& $is 'S-1-5-5-0-7 20261226185958' '') $false
    }
    It 'does not wait during device setup for a file in the folder of a person' {
        $i = { param($Path, $When) $x = [pscustomobject]@{ check = [pscustomobject]@{ type = 'file'; path = $Path } }; if ($When) { $x | Add-Member when $When }; Test-TdSetupItem $x }
        foreach ($p in '%USERPROFILE%\a.txt', '%LOCALAPPDATA%\a', '%APPDATA%\a', '%TEMP%\a', '%OneDriveCommercial%\a') { Assert-Equal (& $i $p) $false $p }
        foreach ($p in '%WINDIR%\a', '%ProgramData%\a', 'C:\a') { Assert-Equal (& $i $p) $true $p }; Assert-Equal (& $i 'C:\a' 'desktop') $false
    }
    It 'says that Intune removes an app, and not that it is installed' {
        $a = '11111111-2222-3333-4444-555555555555'; $n = '{"intuneNames":{"11111111-2222-3333-4444-555555555555":"Google Chrome"}}' | ConvertFrom-Json; $seen = @{}
        $say = { param($Message) @(ConvertFrom-TdImeMessage $Message $n $seen | ForEach-Object Text) -join '|' }; $do = { param($Kind) "[Win32App][ExecutionActionHandler] Handler invoked with execution type: $Kind for policy with id: $a." }
        $look = { param($Found) "[Win32App][DetectionActionHandler] Detection for policy with id: $a resulted in action status: Success and detection state: $Found." }
        Assert-Equal (& $say (& $do 'Uninstall')) 'Google Chrome is being removed.'; Assert-Equal (& $say '[Win32App] lpExitCode 0') 'Google Chrome uninstaller ended with code 0.'; Assert-Equal (& $say (& $look 'NotDetected')) 'Google Chrome is no longer on the computer.'
        Assert-Equal (& $say (& $do 'Install')) 'Google Chrome is installing.'; Assert-Equal (& $say '[Win32App] lpExitCode 0') 'Google Chrome installer ended with code 0.'
    }
    It 'deletes nothing while the relay says no to everything' {
        $web = New-Web; $b = New-Box; $c2 = $ask | ConvertTo-Json -Depth 9 | ConvertFrom-Json; $c2.relayUrl = $web.Url; $script:HeldTries = @{}; $a = [guid]::NewGuid().ToString(); $web.Reply['/events'] = @{ Code = 400 }
        try {
            Add-TdEvent $b $c2 (& $ev $a started); 1..12 | ForEach-Object { $x = & $ev $a info; $x.detail = "line $_"; Add-TdEvent $b $c2 $x }
            foreach ($n in 1..3) { Assert-Equal (Send-TdQueue $b $c2) $false; Assert-Equal @(& $queued $b).Count 13 "try $n" }; Assert-Equal $script:LastSendError 'HTTP 400 for everything'
            $web.Reply['/events'] = @{ Pick = 'param($b) @{ Code = $(if ($b -match "line 5\b") { 400 } else { 200 }) }' }; Assert-Equal (Send-TdQueue $b $c2) $true; Assert-Equal @(& $queued $b).Count 0 'only one line is at fault: that one goes, the rest is sent'
            $got = @($web.Seen | Select-Object -Last 14 | ForEach-Object { ($_.Body | ConvertFrom-Json).events } | ForEach-Object detail); Assert-True ($got -contains 'line 12'); Assert-Equal @(Get-Content $b.Audit | Where-Object { $_ -match '"refused' }).Count 1
        } finally { $script:HeldTries = @{}; Stop-Web $web; Remove-Item $b.Root -Recurse -Force }
    }
    It 'makes a damaged waiting report again from the log, or says which one is lost' {
        $web = New-Web; $b = New-Box; $c2 = $ask | ConvertTo-Json -Depth 9 | ConvertFrom-Json; $c2.relayUrl = $web.Url; $web.Reply['/events'] = @{ Code = 200 }; $script:HeldTries = @{}; $a = [guid]::NewGuid().ToString()
        try {
            Add-TdEvent $b $c2 (& $ev $a started); Add-TdEvent $b $c2 (& $ev $a completed); Add-TdEvent $b $c2 (& $ev $a accepted @{ name = 'Policy P'; mode = 'text'; wording = 'W'; sha256 = 'a' * 64; openedUtc = $t; decidedUtc = '2026-12-26T19:01:00Z' }); Add-TdEvent $b $c2 (& $ev $a info)
            $was = & $queued $b; $f = @(Get-ChildItem $b.Queue -Recurse -Filter *.json | Sort-Object Name); [IO.File]::WriteAllText($f[1].FullName, ''); [IO.File]::WriteAllText($f[2].FullName, '{"seq":3,"ty'); [IO.File]::WriteAllText($f[3].FullName, 'x')
            [IO.File]::WriteAllLines($b.Audit, @(Get-Content $b.Audit | Where-Object { $_ -notmatch '"seq":4\b' }))
            Assert-Equal (Send-TdQueue $b $c2) $true; $e = @($web.Seen | ForEach-Object { ($_.Body | ConvertFrom-Json).events } | Sort-Object seq); Assert-Equal (($e | ForEach-Object { "$($_.seq)$($_.type)" }) -join ',') '1started,2completed,3accepted,4info'
            Assert-Equal "$($e[2].policy.name)|$($e[2].policy.sha256)|$($e[2].policy.decidedUtc)|$($e[1].timeUtc)" "Policy P|$('a' * 64)|2026-12-26T19:01:00Z|$($was[1].timeUtc)"; Assert-Equal $e[3].detail 'Report number 4 of this setup was damaged on the computer and is lost.'
        } finally { $script:HeldTries = @{}; Stop-Web $web; Remove-Item $b.Root -Recurse -Force }
    }
    It 'a clock that was weeks behind and is set right does not end a setup' {
        $b = New-Box; $a = [guid]::NewGuid().ToString(); $now = [DateTime]::UtcNow
        try {
            Add-TdEvent $b $config (& $ev $a started); $r = Read-TdRun $b; $r.firstSeenUtc = $now.AddDays(-20).ToString('o'); Save-TdRunFile $b $r
            $script:ClockMark = $null; Move-TdRunClock $b $now.AddDays(-20).AddMinutes(1) "0:01:00"; Move-TdRunClock $b $now "0:01:05"; Stop-TdOldRun $b $config $now; Stop-TdOldRun $b $config $now.AddMinutes(61); $r = Read-TdRun $b; Assert-Equal $r.result ''
            Assert-True ([Math]::Abs((([DateTimeOffset]$r.firstSeenUtc).UtcDateTime - $now).TotalMinutes) -lt 3) $r.firstSeenUtc; Assert-True ((Get-Content $b.Audit -Raw) -match 'forward by 20 days')
            $was = $r.firstSeenUtc; Move-TdRunClock $b $now.AddDays(3) "3.00:01:05"; Assert-Equal (Read-TdRun $b).firstSeenUtc $was 'three days of sleep are real days'; Move-TdRunClock $b $now.AddDays(3).AddHours(5) "3.00:01:05"; Assert-Equal (Read-TdRun $b).firstSeenUtc $was 'less than a day'
        } finally { $script:ClockMark = $null; Remove-Item $b.Root -Recurse -Force }
    }
    It 'says one last line when it stops on purpose, and reports again when somebody signs in' {
        $b = New-Box; Mock Get-TdEnrolledUser { '' }; $one = { @(Read-TdRun $b)[0] }; $last = { @(& $queued $b | Where-Object itemId -eq 'quiet-on-purpose') }; $script:beats = 0; Mock Send-TdReport { $script:beats++; [pscustomobject]@{ Result = 'ok'; Why = '' } }
        try {
            Start-TdSetupRun $b $config; $id = (& $one).runId; Stop-TdOldRun $b $config ([DateTime]::UtcNow.AddHours(2)); Assert-Equal @(& $last).Count 0 'not before the limit'; Set-Used $b 49
            foreach ($n in 2, 3, 30) { Stop-TdOldRun $b $config ([DateTime]::UtcNow.AddHours($n)) }; $x = @(& $last); Assert-Equal $x.Count 1 'once'; Assert-Equal "$($x[0].type)|$($x[0].detail)" 'info|Nobody has signed in for 48 hours with the computer on. This computer stops reporting until somebody does.'
            Assert-True ([bool](Get-TdProp (& $one) 'waitingUtc')); Assert-Equal (& $one).result ''; Send-TdHeartbeat $b $config $null; Assert-Equal $script:beats 0
            Add-TdEvent $b $config (& $ev ([guid]::NewGuid().ToString()) started); Assert-Equal "$((& $one).runId)|$(Get-TdProp (& $one) 'waitingUtc' '')|$(@(& $queued $b)[-1].type)" "$id||started" 'the same run, and it is sent'; Send-TdHeartbeat $b $config $null; Assert-Equal $script:beats 1
        } finally { Remove-Item $b.Root -Recurse -Force }
        $b = New-Box
        try {
            Start-TdSetupRun $b $config; $r = & $one; $r.firstSeenUtc = [DateTime]::UtcNow.AddDays(-15).ToString('o'); $r.seq = $script:MaxEventsPerRun + 5; Save-TdRunFile $b $r
            foreach ($n in 0..18) { Stop-TdOldRun $b $config ([DateTime]::UtcNow.AddMinutes(4 * $n)) }; Assert-Equal @(& $last)[0].detail 'Nobody has signed in for 14 days. This computer stops reporting until somebody does.' 'also when the log is full'
        } finally { Remove-Item $b.Root -Recurse -Force }
    }
    It 'takes the mark of that last line out of a note from the window' {
        foreach ($i in 'quiet-on-purpose', 'QUIET-on-purpose', 'win:pre:done') { $e = ConvertFrom-TdDrop (@{ schema = 1; runId = [guid]::NewGuid().ToString(); startedUtc = $t; timeUtc = $t; type = 'info'; itemId = $i; detail = 'x'; quiet = $true } | ConvertTo-Json) $config; Assert-Equal "$($e.itemId)|$(Get-TdProp $e 'quiet')|$($e.detail)" '||x' $i }
    }
    It 'reports again as soon as Windows knows who signed in, before the window opens' {
        $b = New-Box; $d = NewLogs; $script:who = ''; Mock Get-TdEnrolledUser { $script:who }; $one = { @(Read-TdRun $b)[0] }; $look = { @{} }
        try {
            Start-TdSetupRun $b $config; Update-TdSetupLog $b $config $d $look; Set-Used $b 49; Stop-TdOldRun $b $config ([DateTime]::UtcNow.AddHours(2)); Assert-True ([bool](Get-TdProp (& $one) 'waitingUtc'))
            $script:who = 'sam'; Update-TdSetupLog $b $config $d $look; Assert-Equal (Get-TdProp (& $one) 'waitingUtc' '') ''; Assert-True (@(& $queued $b | ForEach-Object detail) -match 'Somebody signed in to Windows setup')
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
    }
}
