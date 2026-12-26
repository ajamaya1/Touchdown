# Run with Windows PowerShell 5.1, the version the laptops use.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"; . "$root\Client\Touchdown.Checks.ps1"; . "$root\Client\Touchdown.Sender.ps1"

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
            Update-TdWindow; Assert-Equal $v.Ui.Heading.Text $cfg.brand.doneTitle; Assert-Equal "$($v.Ui.AutoArea.Visibility)" 'Visible' 'optional items still show'
            foreach ($i in $cfg.items) { $st.items.($i.id).status = 'ok' }
            Update-TdWindow; Assert-Equal "$($v.Ui.AutoArea.Visibility)" 'Collapsed' 'and go away when done'
            $v.Window.Close()
        }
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
