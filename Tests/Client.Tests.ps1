# Run with Windows PowerShell 5.1, the version the laptops use.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"; . "$root\Client\Touchdown.Checks.ps1"; . "$root\Client\Touchdown.Config.ps1"; . "$root\Client\Touchdown.Sender.ps1"; . "$root\Client\Touchdown.SetupLog.ps1"

function New-Box {
    $p = Get-TdPaths (Join-Path ([IO.Path]::GetTempPath()) "td-$([guid]::NewGuid())")
    foreach ($d in $p.Drop, $p.Queue, $p.Runs, $p.Logs) { [void](New-Item -ItemType Directory $d -Force) }
    $p
}
$json = '{"version":"1.0.0","relayUrl":"http://localhost:1","brand":{"company":"A & <B>"},"timing":{"overdueMinutes":120,"giveUpHours":48},"items":[
 {"id":"a","name":"Item A","required":true,"latch":true,"check":{"type":"process","name":"nope-nope"}},
 {"id":"b","name":"Item <B>","required":true,"timeoutMinutes":30,"check":{"type":"file","path":"%WINDIR%\\notepad.exe"}},
 {"id":"c","name":"Item C","required":false,"check":{"type":"service","name":"EventLog"}}]}'
$config = $json | ConvertFrom-Json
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
    It 'wants OneDrive both running and signed in' {
        $key = "HKCU:\Software\TouchdownTest-$PID"; $p = [Diagnostics.Process]::GetCurrentProcess().ProcessName
        try {
            [void](New-Item $key); Assert-Equal (Test-TdOneDrive $key $p).Ok $false 'not signed in'
            Set-ItemProperty $key UserEmail 'a@b.c'; Assert-Equal (Test-TdOneDrive $key $p).Ok $true
            Assert-Equal (Test-TdOneDrive $key 'nope-nope').Ok $false 'not running'
        } finally { Remove-Item $key -Recurse -Force }
    }
    It 'compares versions as numbers' {
        Assert-True (Test-TdVersion '10.2' '9.9'); Assert-True (-not (Test-TdVersion '1.2' '1.10')); Assert-True (-not (Test-TdVersion 'abc' '1.0'))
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
        Set-Content "$($p.Drop)\1.json" 'junk'; Set-Content "$($p.Drop)\2.json" ('x' * 20000)
        Set-Content "$($p.Drop)\3.json" "{`"schema`":1,`"runId`":`"$id`",`"startedUtc`":`"2026-01-01T00:00:00Z`",`"timeUtc`":`"2026-01-01T00:00:00Z`",`"type`":`"failed`"}"
        Set-Content "$($p.Drop)\4.json" "{`"schema`":1,`"runId`":`"..\\..\\x`",`"startedUtc`":`"2026-01-01T00:00:00Z`",`"timeUtc`":`"2026-01-01T00:00:00Z`",`"type`":`"started`"}"
        Assert-Equal @(Read-TdDrop $p $config | Where-Object { $_ }).Count 0; Assert-Equal @(Get-ChildItem $p.Drop).Count 0
        Remove-Item $p.Root -Recurse -Force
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
        Stop-TdOldRun $p $config ([DateTime]::UtcNow.AddHours(49)); Assert-Equal (Read-TdRun $p).result 'failed'
        $html = Get-Content (Get-ChildItem $p.Logs -Filter *.html).FullName -Raw
        Assert-True ($html -match 'Setup incomplete' -and $html -match 'Item &lt;B&gt;' -and $html -notmatch 'Item <B>')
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
        Assert-Equal (Format-TdDuration 0.4) 'less than a minute'; Assert-Equal (Format-TdDuration 12.9) '12 min'; Assert-Equal (Format-TdDuration 74) '1 hr 14 min'
        Assert-Equal (Format-TdDuration 120) '2 hr'; Assert-Equal (Format-TdDuration 5000) ''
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
        Assert-Equal (Get-TdAcceptNote $acc2 ([pscustomobject]@{ policyOpenedUtc = '2026-12-26T03:02:00Z' })) 'Opened the policy at 2026-12-26 03:02 UTC. Agreed: I agree'
        Assert-Equal (Get-TdAcceptNote $acc2 ([pscustomobject]@{})) 'Did not open the policy. Agreed: I agree'
        Assert-Equal (Get-TdAcceptNote $acc ([pscustomobject]@{})) 'Agreed: I agree'
        $big = [pscustomobject]@{ id='o'; name='O'; required=$true; help='Normal'; slowAfterMinutes=30; slowNote='Still going' }
        Assert-Equal (Get-TdRowView $big (& $s 'waiting') -Minutes 10).Note 'Normal'; Assert-Equal (Get-TdRowView $big (& $s 'waiting') -Minutes 31).Note 'Still going'
    }
    It 'goes from to-do to finished, in every theme' {
        foreach ($theme in 'Light', 'Dark', 'Contrast') {
            $st = New-TdState -Config $cfg; $v = New-TdWindow -Config $cfg -State $st -Theme $theme
            Update-TdWindow; Assert-Equal $v.Ui.YouTitle.Text 'For you to do'; Assert-Equal "$($v.Ui.DoneMark.Visibility)" 'Collapsed'
            foreach ($i in $cfg.items) { if ($i.required) { $st.items.($i.id).status = 'ok' } }; $st.result = 'completed'
            Update-TdWindow; Assert-Equal $v.Ui.Heading.Text $(if (Test-TdMustAnswer $cfg $st) { 'One last step' } else { $cfg.brand.doneTitle }); Assert-Equal "$($v.Ui.AutoArea.Visibility)" 'Visible' 'optional items still show'
            foreach ($i in $cfg.items) { $st.items.($i.id).status = 'ok' }
            Update-TdWindow; Assert-Equal "$($v.Ui.AutoArea.Visibility)" 'Collapsed' 'and go away when done'
            $v.Window.Close()
        }
    }
    It 'reports the policy link, the box and the button' {
        $c = $cfg | ConvertTo-Json -Depth 9 | ConvertFrom-Json; $c | Add-Member accept ([pscustomobject]@{ text = 'I agree'; linkUrl = 'rundll32.exe' }) -Force      # opens nothing
        $st = New-TdState -Config $c; $st.result = 'completed'; $v = New-TdWindow -Config $c -State $st -Theme 'Light'; $said = New-Object Collections.ArrayList
        $v.Report = { param($n) [void]$said.Add($n.type) }.GetNewClosure(); Update-TdWindow
        $click = { param($b) $b.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
        Assert-Equal $v.Ui.Accept.IsEnabled $false; & $click $v.Ui.AcceptLink; Assert-Equal $v.Ui.Accept.IsEnabled $true
        foreach ($on in $true, $false, $true) { $v.Ui.Accept.IsChecked = $on; Assert-Equal $v.Ui.Action.IsEnabled $on }
        & $click $v.Ui.Action; Assert-Equal ($said -join ',') 'policy,ticked,unticked,ticked'; Assert-Equal $v.Pressed $true; Assert-True ([bool]$st.acceptedUtc)
    }
    It 'gives IT what they need' {
        $ab = [pscustomobject]@{ Person = 'Jordan Lee'; Mail = 'j@x.com'; Rows = [ordered]@{ 'Serial number' = 'SN1' } }
        $x = Get-TdSupportText $cfg (New-TdState -Config $cfg) $ab; Assert-True ($x -match 'Serial number: SN1' -and $x -match 'Jordan Lee' -and $x -match 'Microsoft Teams')
    }
    It 'shows the person and computer on the left' {
        Assert-Equal (Get-TdInitials 'Jordan Lee') 'JL'; Assert-Equal (Get-TdInitials 'Lee, Jordan') 'JL'; Assert-Equal (Get-TdInitials 'jordan') 'J'; Assert-Equal (Get-TdInitials '') '?'
        $v = New-TdWindow -Config $cfg -State (New-TdState -Config $cfg) -Theme 'Light'
        Set-TdAbout ([pscustomobject]@{ Person = 'Jordan Lee'; Mail = ''; Rows = [ordered]@{ 'Computer name' = 'PC1'; 'Model' = '' } })
        Assert-Equal $v.Ui.PersonName.Text 'Jordan Lee'; Assert-Equal "$($v.Ui.PersonMail.Visibility)" 'Collapsed'
        Assert-Equal $v.Ui.AboutRows.Children.Count 4 'blank facts are left out'; $v.Window.Close()
    }
    It 'reads the facts from this computer' {
        $a = Get-TdAbout; Assert-True ([bool]$a.Person); Assert-Equal $a.Rows['Computer name'] $env:COMPUTERNAME; Assert-True ($a.Rows['Windows'] -match 'Windows 1\d' -and $a.Rows['Storage'] -match 'GB free')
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
    It 'a computer left on a shelf is not marked failed, and stays ready' {
        $b2 = New-Box; Start-TdSetupRun $b2 $config; Stop-TdOldRun $b2 $config ([DateTime]::UtcNow.AddHours(100)); Assert-Equal @(Read-TdRun $b2).Count 0
        Start-TdSetupRun $b2 $config; Assert-Equal @(Read-TdRun $b2).Count 0; Remove-Item $b2.Root -Recurse -Force
    }
    Remove-Item $box.Root -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'The detailed log' {
    $a1 = '11111111-2222-3333-4444-555555555555'; $a2 = 'aaaaaaaa-2222-3333-4444-555555555555'
    $named = '{"intuneNames":{"11111111-2222-3333-4444-555555555555":"Google Chrome"}}' | ConvertFrom-Json
    function script:Line { param($Text, $Time = [DateTime]::Now) "<![LOG[$Text]LOG]!><time=`"$($Time.ToString('HH:mm:ss.fffffff'))`" date=`"$($Time.ToString('M-d-yyyy'))`" component=`"AppWorkload`" context=`"`" type=`"1`" thread=`"5`" file=`"`">`r`n" }
    function script:NewLogs { $d = Join-Path ([IO.Path]::GetTempPath()) "td-$([guid]::NewGuid())"; [void](New-Item -ItemType Directory $d); $d }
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
    It 'says which file a line came from, how an app is installed, and never shows a secret' {
        $script:DesktopNews = @(); $b = New-Box; $d = NewLogs
        try {
            $list = '[Win32App] Get policies = [{"Id":"' + $a2 + '","Name":"Wazuh \"Agent\"","Version":1,"InstallCommandLine":"msiexec /i \"wazuh.msi\" /qn SERVER=wazuh.example.com REG_PASSWORD=\"my secret\" /l*v \"C:\\Logs\\wazuh one.log\"","UninstallCommandLine":"x"},{"Id":"' + $a1 + '","Name":"Chrome","InstallCommandLine":"setup.exe /quiet --token abc123"}]'
            [IO.File]::WriteAllText("$d\AppWorkload.log", (Line $list) + (Line "[Win32App][ExecutionActionHandler] Handler invoked with execution type: Install for policy with id: $a2.") + (Line '[Win32App] lpExitCode 1603') + (Line "[Win32App][ExecutionActionHandler] Handler invoked with execution type: Install for policy with id: $a1.") + (Line "[WinGetMessageProcessor] Processing Progress for app = $a1 and user = 0 - Operation Phase = Installing"))
            Start-TdSetupRun $b $config; Update-TdSetupLog $b $named $d { @{ 'win:System:7' = 'Windows updates need a restart.'; 'health:1' = 'Health: fine.' } }
            $e = @(Get-ChildItem $b.Queue -Recurse -Filter *.json | Sort-Object Name | ForEach-Object { (Get-Content $_.FullName -Raw | ConvertFrom-Json).detail }); $from = " (Log: $d\AppWorkload.log)"
            foreach ($want in "Wazuh `"Agent`" is installing.$from", "Wazuh `"Agent`" writes its own log here: C:\Logs\wazuh one.log$from", "Wazuh `"Agent`" installer ended with code 1603 (fatal error during the installation, see the installer log).$from", "Google Chrome install command: setup.exe /quiet --token ***$from", 'Windows updates need a restart. (Log: Event Viewer System)', 'Health: fine.') { Assert-True ($e -contains $want) "Missing: $want. Got: $($e -join ' | ')" }
            Assert-Equal @($e | Where-Object { $_ -match 'install command' }).Count 2 'each command once, and never its own name twice'
            Assert-True (($e -join ' ') -match 'SERVER=wazuh\.example\.com REG_PASSWORD=\*\*\*'); $kept = Get-Content (Join-Path (Split-Path $b.Runs) 'said.json') -Raw
            Assert-True ("$e $kept" -notmatch 'my secret|abc123') 'a secret got out'
            Assert-True ((Join-TdSource ('x' * 500) 'C:\a.log').Length -le 300); Assert-True ((Join-TdSource ('x' * 500) 'C:\a.log').EndsWith('(Log: C:\a.log)'))
        } finally { Remove-Item $b.Root, $d -Recurse -Force }
    }
    It 'hides passwords and keys in install commands' {
        foreach ($c in 'a.exe /password:hunter2', 'a.exe -Password hunter2', 'a.exe --api-key=hunter2', 'a.exe CLIENTSECRET="hunter2 x"', 'a.exe https://me:hunter2@example.com/x', "a.exe ACCESS_TOKEN='hunter2'", ('a.exe ' + 'hunter2' * 8), 'a.exe https://x.blob.core.windows.net/f?sv=1&sig=hunter2') { Assert-True ((Hide-TdSecret $c) -notmatch 'hunter2') (Hide-TdSecret $c) }
        Assert-Equal (Hide-TdSecret 'windowsdesktop-runtime-9.0.23-win-x64.exe /norestart /quiet') 'windowsdesktop-runtime-9.0.23-win-x64.exe /norestart /quiet'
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
            $l = @(Get-Content $b.Trace | ForEach-Object { if ($_ -notmatch $re) { throw "not CMTrace: $_" }; [pscustomobject]@{ Text = $Matches[1]; Time = "$($Matches[4]) $($Matches[2])"; Bias = [int]$Matches[3]; Part = $Matches[5]; Type = $Matches[6] } })
            Assert-Equal (($l | ForEach-Object { "$($_.Part) $($_.Type)" }) -join '|') 'App 3|Health 1|Person 1|Touchdown 1|App 1'; Assert-Equal $l[3].Text 'Sent 3 lines to the relay.'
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
            Assert-Equal ($x.Values -join '|') "Setup screen, device setup: Apps (1 of 4 installed).|Setup screen, device setup: finished.|Google Chrome is downloading or installing.|App aaaaaaaa FAILED to install (state 5000, error 1603).|Script 'Google Chrome' finished: Success.|Do Not Disturb is off."
            Assert-True (-not (& $go @{ "log:$a1" = 'yes' }).Contains("app:$a1")) 'the log file already covers this app'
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
            $e = & $said; Assert-Equal (($e | Select-Object -Skip 3 | ForEach-Object detail) -join '|') 'two|All 2 of 2 apps are installed. Device setup is done.'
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
                [void]$web.Seen.Add([pscustomobject]@{ Path = $path; Body = $body; Tag = $c.Request.Headers['If-None-Match'] })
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
    $c = Get-Content "$root\touchdown.test.json" -Raw | ConvertFrom-Json; $c.relayUrl = $Relay
    [IO.File]::WriteAllText("$($p.Root)\touchdown.json", ($c | ConvertTo-Json -Depth 20)); $p
}
$owners = @($script:SafeOwners) + [Security.Principal.WindowsIdentity]::GetCurrent().User.Value

Describe 'The online checklist' {
    $h = New-Home; $built = Read-TdConfig "$($h.Root)\touchdown.json"; $good = Get-Content "$root\touchdown.test.json" -Raw
    # Takes the good checklist, lets the test change it, and gives back what is wrong with it.
    function script:Problems { param([scriptblock]$Change, [string]$Text) if ($Change) { $c = ConvertFrom-Json -InputObject $good; . $Change; $Text = $c | ConvertTo-Json -Depth 20 }; $x = ConvertFrom-TdChecklist $Text $built $h.Root; if (-not $x.Config -and -not $x.Problems.Count) { throw 'refused without a reason' }; $x.Problems -join ' ' }
    function script:Refused { param([string]$Like, [scriptblock]$Change) $p = Problems $Change; if ($p -notmatch $Like) { throw "Wanted a problem like '$Like' for {$Change} but got '$p'" } }
    It 'is checked against the same schema that builds the package' {
        Assert-Equal (Get-FileHash "$root\Client\touchdown.schema.json").Hash (Get-FileHash "$root\touchdown.schema.json").Hash 'copy touchdown.schema.json into Client again'
        foreach ($f in 'touchdown.json', 'touchdown.test.json') { $t = Get-Content "$root\$f" -Raw; $b = ConvertFrom-Json -InputObject $t; Assert-Equal (@((ConvertFrom-TdChecklist $t $b $h.Root).Problems) -join ' ') '' $f }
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
        foreach ($n in 'psobject', 'equals', 'gettype') { Refused "can't be used" { $c.items[0].id = $n } }
        Refused 'too long' { $c.accept.text = 'x' * 20001 }; Refused 'too long' { $c.accept.mode = 'link'; $c.accept.text = 'x' * 201 }; Refused "'linkUrl' is missing" { $c.accept.mode = 'link'; $c.accept.text = 'x'; $c.accept.PSObject.Properties.Remove('linkUrl') }
        Refused 'one of text, link' { $c.accept.mode = 'Text' }; Refused 'true or false' { $c.accept.allowDecline = 'yes' }; Refused 'hidden' { $c.items[0].name = "a`nb" }; Refused 'hidden' { $c.accept.text = "a$([char]0)b" }
        Refused 'not allowed' { $c | Add-Member messages ([pscustomobject]@{ hello = [pscustomobject]@{ title = 'x' } }) }
        Refused 'one of the kinds' { $c.items[0].check.type = 'onedriv' }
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
    $c = Get-Content "$root\touchdown.test.json" -Raw | ConvertFrom-Json; $c.version = '2.0.0'; $c.brand.title = 'From Azure'; $c | Add-Member messages ([pscustomobject]@{ failed = [pscustomobject]@{ body = 'IT only' } })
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
        param([hashtable]$Accept, $State, [string]$Theme = 'Light')
        $c = $cfg | ConvertTo-Json -Depth 20 | ConvertFrom-Json; $c.accept = [pscustomobject]$Accept
        if (-not $State) { $State = New-TdState -Config $c; $State.result = 'completed' }
        $v = New-TdWindow -Config $c -State $State -Theme $Theme; $said = New-Object Collections.ArrayList; $v.Report = { param($n) [void]$said.Add($n.type) }.GetNewClosure()
        $v | Add-Member Said $said; $v.Window.ShowActivated = $false; $v.Window.ShowInTaskbar = $false; $v.Window.Tag = New-Object Windows.Point 0, 0; $v.Window.Left = -4000
        Update-TdWindow; $v.Window.Show(); $v.Window.UpdateLayout(); $v
    }
    It 'typed: locked until the end was on screen, in every theme' {
        foreach ($theme in 'Light', 'Dark', 'Contrast') {
            $v = Open-Policy @{ mode = 'text'; title = 'House rules'; text = $long; allowDecline = $true } -Theme $theme; $ui = $v.Ui
            Assert-Equal $ui.Accept.IsEnabled $false; Assert-Equal $ui.Action.Content 'Accept'; Assert-Equal $ui.Action.IsEnabled $false; Assert-Equal "$($ui.Decline.Visibility)" 'Visible'; Assert-Equal $ui.AcceptText.Text 'I have read and agree to: House rules'
            $ui.PolicyText.ScrollToVerticalOffset(100); $v.Window.UpdateLayout(); Assert-Equal $ui.Accept.IsEnabled $false 'halfway is not the end'
            $ui.PolicyText.ScrollToEnd(); $v.Window.UpdateLayout(); Assert-Equal $ui.Accept.IsEnabled $true; Assert-True ([bool]$v.State.policyOpenedUtc)
            $ui.Accept.IsChecked = $true; & $click $ui.Action; Assert-Equal ($v.Said -join ',') 'policy,ticked'
            $d = Get-TdPolicyDetail $v.Config $v.State; Assert-Equal $d.sha256 (Get-TdTextHash $long); Assert-Equal "$($d.name)|$($d.mode)|$($d.wording)|$($d.timesDeclined)|$($d.reason)|$($d.address)" 'House rules|text|I have read and agree to: House rules|0||'
            Assert-Equal $d.decidedUtc $v.State.acceptedUtc
        }
    }
    It 'must answer: nothing but an answer closes it, and it cannot be hidden' {
        $a = @{ mode = 'text'; title = 'House rules'; text = 'Be kind.'; allowDecline = $true; mustAnswer = $true }; $v = Open-Policy $a; $ui = $v.Ui
        try {
            Assert-Equal "$($ui.BarClose.Visibility)|$($ui.BarMin.Visibility)|$($ui.Action.Visibility)" 'Collapsed|Collapsed|Visible'; Assert-Equal $ui.Heading.Text 'One last step'; Assert-True ($ui.Subtitle.Text -notmatch 'close this window')
            $v.Window.Close(); $v.Window.Close(); Assert-Equal $v.Window.IsVisible $true 'the X or Alt+F4'; Assert-Equal @($v.Said | Where-Object { $_ -eq 'info' }).Count 1 'said once'
            $v.Window.WindowState = 'Minimized'; Update-TdWindow; Assert-Equal "$($v.Window.WindowState)" 'Normal'
            $ui.Accept.IsChecked = $true; & $click $ui.Action; Assert-Equal $v.Window.IsVisible $false 'accepting closes it'; Assert-True ([bool](Get-TdProp $v.State 'acceptedUtc'))
            $v = Open-Policy $a; & $click $v.Ui.Decline; & $click $v.Ui.DeclineYes; Assert-Equal "$($v.Window.IsVisible)|$($v.Declined)" 'False|True' 'so does declining'
            $c = $cfg | ConvertTo-Json -Depth 20 | ConvertFrom-Json; $c.accept = [pscustomobject]$a; $v = Open-Policy $a (New-TdState -Config $c); Assert-Equal "$($v.Ui.BarClose.Visibility)|$($v.Ui.BarMin.Visibility)|$($v.Ui.Action.Visibility)" 'Collapsed|Visible|Collapsed' 'while installing'
            $v.Window.Close(); Assert-Equal $v.Window.IsVisible $true
        } finally { $v.Answered = $true; $v.Window.Close() }
        $a.Remove('mustAnswer'); $v = Open-Policy $a; Assert-Equal $v.Ui.Heading.Text $cfg.brand.doneTitle; Assert-Equal "$($v.Ui.BarClose.Visibility)" 'Visible'; $v.Window.Close(); Assert-Equal $v.Window.IsVisible $false 'without the setting it closes as before'
    }
    It 'sign out: people are told first, and only when declining is allowed' {
        $a = @{ mode = 'text'; title = 'House rules'; text = 'Be kind.'; allowDecline = $true; signOutOnDecline = $true }; $v = Open-Policy $a
        Assert-True ($v.Ui.DeclineText.Text -match 'signed out' -and $v.Ui.DeclineText.Text -match 'save your work'); Assert-Equal $v.Ui.DeclineYes.Content 'Decline and sign out'; Assert-Equal (Test-TdSignOutOnDecline $v.Config) $true
        Assert-Equal (Get-TdDeclineNote $v.Config $v.State) 'Declined: House rules. They are being signed out. It comes back at the next sign-in.'; $v.Window.Close()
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
        Assert-Equal $peer.GetName() 'House rules'; Assert-True ($peer.GetHelpText() -match 'Control and End'); Assert-True ($b.Focusable -and $b.IsTabStop -and $b.IsReadOnly); Assert-True ([bool]$peer.GetPattern('Text')) 'a screen reader can read it'
        $b.CaretIndex = $b.Text.Length; $v.Window.UpdateLayout(); Assert-Equal $v.Ui.Accept.IsEnabled $true 'the cursor at the end counts'; $v.Window.Close()
        $v = Open-Policy @{ mode = 'text'; text = $long }; & $click $v.Ui.AcceptLink; $v.Window.UpdateLayout(); Assert-Equal $v.Ui.Accept.IsEnabled $true 'Go to the end'; $v.Window.Close()
    }
    It 'the fingerprint is of the exact text' { Assert-Equal (Get-TdTextHash "Caf$([char]0xE9)`n") (Get-TdTextHash ([Text.Encoding]::UTF8.GetString([byte[]](67, 97, 102, 0xC3, 0xA9, 10)))); Assert-Equal (Get-TdTextHash 'abc') 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad' }
    It 'decline asks first, can go back, and counts' {
        $a = @{ mode = 'text'; title = 'House rules'; text = $long; allowDecline = $true }; $v = Open-Policy $a; $ui = $v.Ui
        & $click $ui.Decline; Assert-Equal "$($ui.DeclineArea.Visibility)$($ui.PolicyArea.Visibility)$($ui.Action.Visibility)" 'VisibleCollapsedCollapsed'; Assert-Equal $v.Declined $false
        & $click $ui.DeclineBack; Assert-Equal "$($ui.DeclineArea.Visibility)$($ui.PolicyArea.Visibility)$($ui.Action.Visibility)" 'CollapsedVisibleVisible'; Assert-True (-not (Get-TdProp $v.State 'declinedUtc'))
        & $click $ui.Decline; Assert-Equal $ui.Reason.MaxLength 500; $ui.Reason.Text = ' Too strict '; & $click $ui.DeclineYes
        Assert-Equal "$($v.Declined)|$($v.Reason)|$($v.State.timesDeclined)|$($v.Window.IsVisible)" 'True|Too strict|1|False'; Assert-True (Test-TdNeedsAccept $v.Config $v.State) 'still open'
        $d = Get-TdPolicyDetail $v.Config $v.State $v.Reason; Assert-Equal "$($d.reason)|$($d.timesDeclined)" 'Too strict|1'; Assert-Equal $d.decidedUtc $v.State.declinedUtc
        Assert-Equal (Get-TdDeclineNote $v.Config $v.State) 'Declined: House rules. It comes back at the next sign-in.'
        Clear-TdPolicyOpened $v.State; $v2 = Open-Policy $a $v.State; Assert-Equal $v2.Ui.Accept.IsEnabled $false 'read again next time'; $v2.Ui.PolicyText.ScrollToEnd(); $v2.Window.UpdateLayout(); $v2.Ui.Accept.IsChecked = $true; & $click $v2.Ui.Action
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
        $v = Open-Policy @{ text = 'I agree' }; Assert-Equal "$($v.Ui.Action.Content)|$($v.Ui.Accept.IsEnabled)|$($v.Ui.Decline.Visibility)|$($v.Ui.PolicyText.Visibility)|$($v.Ui.PolicyTitle.Visibility)|$($v.Ui.AcceptText.Text)" 'Close|True|Collapsed|Collapsed|Collapsed|I agree'; $v.Window.Close()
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
    It 'a relay that does not know "declined" yet loses nothing' {
        $web = New-Web; $b = New-Box; $c2 = $ask | ConvertTo-Json -Depth 9 | ConvertFrom-Json; $c2.relayUrl = $web.Url; $web.Reply['/events'] = @{ Pick = 'param($b) @{ Code = $(if ($b -match ''"type":"(declined|junk)"'') { 400 } else { 200 }) }' }
        try {
            $a = [guid]::NewGuid().ToString(); foreach ($x in 'started', 'completed') { Add-TdEvent $b $c2 (Ev $a $x) }; Add-TdEvent $b $c2 (Ev $a declined $yes1)
            Assert-Equal (Send-TdQueue $b $c2) $false; Assert-Equal ((Queued $b | ForEach-Object type) -join ',') 'declined'; Assert-Equal (Test-TdUnsentDecision $b) $true
            $web.Reply['/events'] = @{ Code = 200 }; Assert-Equal (Send-TdQueue $b $c2) $true; Assert-Equal (Test-TdUnsentDecision $b) $false
        } finally { Stop-Web $web; Remove-Item $b.Root -Recurse -Force }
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
        for ($i = 0; $i -lt 30; $i++) { Go $b 'S-1-5-21-1-1-1-1' }; Assert-Equal @(Read-TdRun $b).Count 3; Assert-Equal @(Get-ChildItem $b.Queue -Directory).Count 3
        Assert-Equal @(Get-Content $b.Audit | Where-Object { $_ -match 'Too many new runs' }).Count 1 'said once'
        Go $b 'S-1-5-21-1-1-1-2'; Assert-Equal @(Read-TdRun $b).Count 4; $script:token = 'new'; Go $b 'S-1-5-21-1-1-1-1'; Assert-Equal @(Read-TdRun $b).Count 5
        foreach ($f in Get-ChildItem $b.Runs) { $r = Get-Content $f.FullName -Raw | ConvertFrom-Json; $r.firstSeenUtc = [DateTime]::UtcNow.AddHours(-25).ToString('o'); $r | ConvertTo-Json | Set-Content $f.FullName }
        Go $b 'S-1-5-21-1-1-1-1'; Assert-Equal @(Read-TdRun $b).Count 6 'a day later'; $script:token = ''; Remove-Item $b.Root -Recurse -Force
    }
    It 'cannot repeat the events that send messages' {
        $b = New-Box; $r = [guid]::NewGuid().ToString(); foreach ($x in 'started', 'started', 'overdue', 'overdue', 'completed', 'completed') { Go $b $me $x $r }
        $types = (Get-ChildItem "$($b.Queue)\$r" -Filter *.json | Sort-Object Name | ForEach-Object { (Get-Content $_.FullName -Raw | ConvertFrom-Json).type }) -join ','; Assert-Equal $types 'started,resumed,overdue,completed'
        for ($i = 0; $i -lt 40; $i++) { $e = [pscustomobject]@{ runId = $r; sid = $me; startedUtc = $t; timeUtc = $t; type = 'declined'; itemId = ''; status = ''; detail = ''; policy = (ConvertTo-TdPolicy ([pscustomobject]@{ decidedUtc = ([DateTime]'2026-12-26').AddMinutes($i).ToString('o') })) }; Add-TdEvent $b $config $e }
        Assert-Equal @((Read-TdRun $b).declines).Count 20; Remove-Item $b.Root -Recurse -Force
    }
    It 'is kept small, and only notes stay in it' {
        $b = New-Box; $s = New-TdState $config; [void](New-Item -ItemType Directory "$($b.Drop)\folder"); [IO.File]::WriteAllText("$($b.Drop)\big.txt", 'x' * 100KB)
        for ($i = 0; $i -lt 1100; $i++) { [IO.File]::WriteAllText(("$($b.Drop)\{0:D5}.json" -f $i), 'junk') }
        [void]@(Read-TdDrop $b $config); Assert-Equal @(Get-ChildItem $b.Drop -Force).Count 0 'the oldest 200 are read, the rest is thrown away'
        Assert-Equal @(Get-Content $b.Audit).Count 2 'and it does not fill the log'; Remove-Item $b.Root -Recurse -Force
    }
    It 'a file someone keeps open does not hold up the rest' {
        $b = New-Box; $hold = @(1..205 | ForEach-Object { [IO.File]::Open(("$($b.Drop)\0{0:D4}.json" -f $_), 'Create', 'Write', 'None') })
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
    $fix = { param($By) if (Test-Path $k) { Remove-Item $k -Recurse -Force }; [void](New-Item $k); Set-ItemProperty $k Version '1.0.0'; Set-ItemProperty $k Status 'failed'; if ($By) { Set-ItemProperty $k InstalledBy $By }; $say = & "$root\Remediation\Fix-Touchdown.ps1" -Key $k -Root $b.Root -Temp $b.Root; [pscustomobject]@{ Say = "$say"; Code = $LASTEXITCODE; Reg = Get-ItemProperty $k } }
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
        $b = New-Box; $r = [guid]::NewGuid().ToString(); Go2 $b $r started; Stop-TdOldRun $b $ask ([DateTime]::UtcNow.AddHours(49)); Assert-Equal (Read-TdRun $b).result 'failed'
        foreach ($x in 'started', 'overdue', 'info') { Go2 $b $r $x }; Assert-Equal (Said2 $b) 'started,failed' 'nothing else is added'
        Go2 $b $r check a; Go2 $b $r check b; Go2 $b $r completed; Go2 $b $r completed; Go2 $b $r accepted '' $t; Go2 $b $r done
        Assert-Equal (Said2 $b) 'started,failed,check,check,completed,accepted,done'; $x = Read-TdRun $b; Assert-Equal "$($x.result)|$($x.acceptedUtc)|$($x.closedUtc)" "completed|$t|$t"
        Assert-True ((Get-Content (Get-ChildItem $b.Logs -Filter *.html).FullName -Raw) -match 'Setup complete'); Remove-Item $b.Root -Recurse -Force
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
        $st = New-TdState -Config $cfg; $st.startedUtc = [DateTime]::UtcNow.AddMinutes(-121).ToString('o'); $all = @{}; foreach ($i in $cfg.items) { $all[$i.id] = $no }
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
    It 'still sends the answer, and signs out, when the progress cannot be saved' {
        # Runs the real closing code. The sign-out and the end of the window are taken out first: this is a person's own computer.
        $ast = [Management.Automation.Language.Parser]::ParseFile("$root\Client\Start-Touchdown.ps1", [ref]$null, [ref]$null)
        $save = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Save-Progress' }, $true).Extent.Text
        $code = $ast.Find({ param($n) $n -is [Management.Automation.Language.InvokeMemberExpressionAst] -and "$($n.Member)" -eq 'Add_Closed' }, $true).Arguments[0].ScriptBlock.EndBlock.Extent.Text
        $code = $code.Replace('Invoke-TdSignOut', '[void]$did.Add("sign out")').Replace('[Windows.Threading.Dispatcher]::CurrentDispatcher.BeginInvokeShutdown(''Background'')', '')
        if ("$save $code" -match 'SignOut\s*\}|Invoke-TdSignOut|Shutdown') { throw 'not safe to run here' }
        $block = Join-Path $TestDrive 'block'; Set-Content $block 'a file where the folder should be'
        $close = {
            param([bool]$Declined)
            $did = New-Object Collections.ArrayList; $config = $cfg; $StatePath = "$block\state.json"; $state = New-TdState -Config $config; $state.result = 'completed'; $signIn = 'x'; $DryRun = $false; $shared = @{}; $saved = @{ Ok = $true }; $takeLinkHash = { }
            $state | Add-Member $(if ($Declined) { 'declinedUtc' } else { 'acceptedUtc' }) ([DateTime]::UtcNow.ToString('o'))
            $view = [pscustomobject]@{ Declined = $Declined; Pressed = $true; Reason = 'r' }; $timer = [pscustomobject]@{}; $timer | Add-Member ScriptMethod Stop { }
            function Send-Note { param($Note) [void]$did.Add($Note.type) }
            . ([scriptblock]::Create($save)); . ([scriptblock]::Create($code)); "$($did -join ',')|$($saved.Ok)"
        }
        Assert-Equal (& $close $true) 'declined,sign out|False'; Assert-Equal (& $close $false) 'accepted,done|False'
        Assert-Equal ([regex]::Matches((Get-Content "$root\Client\Start-Touchdown.ps1" -Raw), 'Save-TdState ').Count) 1 'only Save-Progress saves'
    }
    It 'has a sign-out reason that Windows PowerShell can pass on' {
        Assert-Equal $script:PlannedSignOut 2147483648; Assert-True ($script:PlannedSignOut -is [uint32]); Assert-Equal $script:PlannedSignOut.ToString('X') '80000000'
        Assert-True ("$((Get-Command Invoke-TdSignOut).Definition)" -match 'ExitWindowsEx\(0, \$script:PlannedSignOut\)')
    }
}

Describe 'Updating Touchdown' {
    It 'asks again for a checklist that an older Touchdown refused' {
        $web = New-Web; $h = New-Home $web.Url
        try {
            $built = Read-TdConfig "$($h.Root)\touchdown.json"; $built.version = '1.0.0'; $c = Get-Content "$root\touchdown.test.json" -Raw | ConvertFrom-Json; $c.startTasks = @('New task'); $web.Reply['/api/config'] = @{ Code = 200; Body = ($c | ConvertTo-Json -Depth 20); ETag = '"v1"' }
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
    It 'the same version again does not close the window of the next person' {
        Fresh '1.0.9'; foreach ($x in 'Installed', 'completed', 'failed') { Assert-Equal (& $step $x '1.0.9') 'same' $x }; Assert-Equal (& $step 'completed' '1.0.9' $false) 'install'
        Set-Content "$here\Touchdown.xaml" 'changed'; Assert-Equal (& $step 'completed' '1.0.9') 'install'
        $t = Get-Content $src -Raw; $at = $t.IndexOf("if (`$step -eq 'same')"); Assert-True ($at -gt 0 -and $at -lt $t.IndexOf('    Remove-TdTask; Stop-TdProcess', $at)) 'decided before anything is stopped'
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
    Remove-Item $box -Recurse -Force -ErrorAction SilentlyContinue
}
