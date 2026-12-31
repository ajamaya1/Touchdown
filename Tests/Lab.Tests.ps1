$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"; . "$root\Lib\Touchdown.Lab.ps1"; . "$root\Lib\VMPilot.Core.ps1"; . "$root\Lib\Touchdown.Screen.ps1"
Describe 'Lab' {
    It 'refuses the wrong tenant and the production tenant' {
        Assert-Throws { Assert-TdTestTenant 'a' 'b' '' } '*wrong tenant*'; Assert-Throws { Assert-TdTestTenant 'a' 'a' 'a' } '*production*'; Assert-TdTestTenant 'a' 'a' 'p'
    }
    It 'only accepts the exact serial' {
        $r = @([pscustomobject]@{ serialNumber = '1234-99' }, [pscustomobject]@{ serialNumber = '1234' })
        Assert-Equal (Select-TdAutopilotRecord $r '1234').serialNumber '1234'; Assert-True (-not (Select-TdAutopilotRecord $r '123'))
    }
    It 'walks hash, tag, profile, ready in order' {
        $f = { param($tag, $st) [pscustomobject]@{ groupTag = $tag; deploymentProfileAssignmentStatus = $st } }
        Assert-Equal (Get-TdClassicStep $null 'LAB') 'wait-for-hash'; Assert-Equal (Get-TdClassicStep (& $f 'OLD' 'assignedInSync') 'LAB') 'set-tag'
        Assert-Equal (Get-TdClassicStep (& $f 'LAB' 'pending') 'LAB') 'wait-for-profile'; Assert-Equal (Get-TdClassicStep (& $f 'LAB' 'notAssigned') 'LAB') 'wait-for-profile'
        Assert-Equal (Get-TdClassicStep (& $f 'LAB' 'assignedUnkownSyncState') 'LAB') 'ready'
        Assert-Throws { Get-TdClassicStep ([pscustomobject]@{ groupTag = 'LAB' }) 'LAB' } '*profile status*'
    }
    It 'says ready only when everything passed on this exact version' {
        $sc = @([pscustomobject]@{ id = 'r'; name = 'Restart' }); $run = { param($s, $v) [pscustomobject]@{ EventType = 'completed'; AppVersion = $v; Serial = $s } }
        $a = @{ Version = '1.0.1'; TestsPassed = $true; ConfigOk = $true; Signed = $true; RelayRefuses = $true; BoardLocked = $true; Scenarios = $sc; LabSerials = 'A 1', 'B' }
        $pass = [pscustomobject]@{ id = 'r'; version = '1.0.1'; result = 'pass'; date = ''; note = '' }
        $open = { param($g) @($g | Where-Object { -not $_.Pass }).Count }
        Assert-Equal (& $open (Get-TdGate @a -Runs @((& $run 'A1' '1.0.1'), (& $run 'B' '1.0.1')) -Results @($pass))) 0
        Assert-Equal (& $open (Get-TdGate @a -Runs @((& $run 'A1' '1.0.1'), (& $run 'B' '1.0.0')) -Results @($pass))) 1 'old version must not count'
        Assert-Equal (& $open (Get-TdGate @a -Runs @((& $run 'A1' '1.0.1'), (& $run 'A1' '1.0.1')) -Results @($pass))) 1 'same machine twice is one'
        Assert-Equal (& $open (Get-TdGate @a -Runs @((& $run 'A1' '1.0.1'), (& $run 'B' '1.0.1')) -Results @())) 1
    }
    It 'knows what each screen is asking, from words read off real ones' {
        $see = [ordered]@{
            'ask-tag' = 'Administrator OSD 26524 Config StartNet Scripts Autopilot Group Tag Selection 1. LAB Please select a Group Tag (1-1):'
            'ask-wipe' = 'Clear Local Disk Confirm Are you sure Performing the operation "Clean disk with DiskPart" on target "Disk 0 Hyper-V 43GB Microsoft Virtual Disk". [Y] Yes [A] Yes to All (default is "Y"):'
            'ask-email' = "Let's set things up for your work or school Microsoft Sign in someone@example.com Sign-in options Next"
            'need-next' = "Let's set things up for your work or school Microsoft Sign in test@contoso.com Sign-in options Next x"
            'need-pin' = 'Use Windows Hello with your account OK'; 'need-approve' = 'Approve sign in request Open your Authenticator app'
            'setup' = 'Setting up for work or school Device preparation Working on it... Device setup Waiting'
            'broken' = 'Hyper-V Install Windows The computer restarted unexpectedly or encountered an unexpected error.'
            'frozen' = 'Select Administrator OSD 26524 Downloading to: 11 6.14G'; 'other' = 'Hyper-V Getting ready'
        }
        foreach ($k in $see.Keys) { Assert-Equal (Get-TdScreenStep $see[$k]) $k }
        Assert-Equal (Get-TdScreenStep ($see['ask-email'] -replace 'someone', 'bomeone')) 'ask-email' 'the cursor sits on the first letter of the hint'
    }
    It 'does not answer a question again, and only lets a virtual disk be wiped' {
        Assert-Equal (Get-TdScreenStep 'Administrator Please select a Group Tag (1-1): 1 The OEM Activation Tool 3.0 Hardware Hash successfully retrieved') 'installing'
        Assert-Equal (Get-TdScreenStep 'Clean disk with DiskPart Microsoft Virtual Disk (default is "Y"): Y DiskPart succeeded in cleaning the disk.') 'installing'
        Assert-Equal (Get-TdScreenStep 'Performing the operation "Clean disk with DiskPart" on target "Disk 0 USB 2TB" [Y] Yes (default is "Y"):') 'installing'
    }
    It 'makes the pass and fail list from what a machine reported' {
        $e = { param($type, $detail, $sec = 0, $item = '', $st = '') [pscustomobject]@{ EventType = $type; Detail = $detail; EventTime = ([datetime]'2026-01-01').AddSeconds($sec).ToString('o'); ItemName = $item; ItemStatus = $st } }
        $good = @((& $e 'setup' 'x'), (& $e 'info' 'All 4 of 4 apps are installed. Device setup is done.'), (& $e 'info' 'The desktop appeared.' 10), (& $e 'info' 'The window is on screen.' 25), (& $e 'check' '' 30 'Open Company Portal' 'ok'), (& $e 'completed' ''), (& $e 'accepted' 'x'), (& $e 'done' ''))
        $r = @(Get-TdRunCheck $good); Assert-Equal @($r | Where-Object { -not $_.Pass }).Count 0; Assert-Equal ($r | Where-Object Check -Like 'Window*').Detail '15 seconds after the desktop'
        $r = @(Get-TdRunCheck ($good + (& $e 'info' 'Chrome FAILED to install (Error).'))); Assert-Equal (($r | Where-Object { -not $_.Pass }).Check -join '|') 'Nothing failed'
        Assert-Equal @(Get-TdRunCheck @() | Where-Object Pass).Count 1 'with no news only "Nothing failed" holds'
    }
    It 'measures from the first desktop to the window that followed it' {
        $e = { param($detail, $sec) [pscustomobject]@{ EventType = 'info'; Detail = $detail; EventTime = ([datetime]'2026-01-01').AddSeconds($sec).ToString('o'); ItemName = ''; ItemStatus = '' } }; $d = 'The desktop appeared.'; $w = 'The window is on screen.'
        $see = { param($ev) $c = Get-TdRunCheck $ev | Where-Object Check -Like 'Window*'; "$($c.Pass)|$($c.Detail)" }
        Assert-Equal (& $see @((& $e $d 900), (& $e $w 25), (& $e $d 10))) 'True|15 seconds after the desktop' 'the desktop came back later'
        Assert-Equal (& $see @((& $e $w 5), (& $e $d 10), (& $e $w 30), (& $e $w 99))) 'True|20 seconds after the desktop'
        Assert-Equal (& $see @((& $e $w 5), (& $e $d 10))) 'True|' 'no number is better than a wrong one'; Assert-Equal (& $see @(& $e $w 5)) 'True|'; Assert-Equal (& $see @(& $e $d 5)) 'False|'
    }
    It 'does not restart a machine someone may be using' {
        # Only the two deciding functions are taken out of the script. Nothing in it is run.
        $file = "$root\Lab\New-TouchdownLab.ps1"; $ast = [Management.Automation.Language.Parser]::ParseFile($file, [ref]$null, [ref]$null)
        foreach ($n in 'Select-TdLabMachine', 'Get-TdWindowsStep') { . ([scriptblock]::Create($ast.Find({ param($x) $x -is [Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $n }, $true).Extent.Text)) }
        Assert-Equal (Get-TdWindowsStep '' $false 5) 'early'; Assert-Equal (Get-TdWindowsStep 'MININT-1' $true 5) 'early'; Assert-Equal (Get-TdWindowsStep 'PC1' $false 5) 'wait'; Assert-Equal (Get-TdWindowsStep 'PC1' $false 60) 'restart'
        $lab = "$TestDrive\lab.json"; $m = [pscustomobject]@{ vmId = 'old'; state = 'created' }; $m | Add-Member early $true; Save-TdLab ([pscustomobject]@{ machines = @($m, [pscustomobject]@{ vmId = 'new'; state = 'created'; early = $false }) }) $lab; $all = (Read-TdLab $lab).machines
        Assert-Equal (Get-TdWindowsStep 'PC1' $all[0].early 600) 'ready' 'remembered after a stopped run'
        Assert-Equal ((Select-TdLabMachine $all @('new')).vmId -join ',') 'new' '-New leaves older machines alone'; Assert-Equal @(Select-TdLabMachine $all @()).Count 0; Assert-Equal ((Select-TdLabMachine $all $null).vmId -join ',') 'old,new' '-Resume takes them all'
        $t = Get-Content $file -Raw; Assert-True ($t -match "NotePropertyName early -NotePropertyValue \`$true -Force; Save-TdLab") 'saved right away'; Assert-Equal ([regex]::Matches($t, '@\(\$lab\.machines \| Where-Object \{').Count) 0 'the waiting goes through Select-TdLabMachine'
    }
    It 'takes a relative folder from where PowerShell is, after cd' {
        . "$root\Lib\Touchdown.Build.ps1"; $was = [Environment]::CurrentDirectory; $other = "$TestDrive\elsewhere"; [void](New-Item -ItemType Directory "$TestDrive\work\src", $other); Set-Content "$TestDrive\work\src\one.txt" 'x'
        $work = (Get-Item "$TestDrive\work").FullName; Push-Location $work
        try {
            [Environment]::CurrentDirectory = (Get-Item $other).FullName
            Assert-Equal (Resolve-TdPath '.\a\b.json') "$work\a\b.json"; Assert-Equal (Resolve-TdPath 'C:\x\y.json') 'C:\x\y.json'
            Assert-Equal (New-TdPlatformScript -SourceFolder 'src' -OutFile 'out\s.ps1' -Version '1.0.0').FullName "$work\out\s.ps1"; Assert-Equal @(Get-ChildItem $other).Count 0
        } finally { [Environment]::CurrentDirectory = $was; Pop-Location }
        $t = Get-Content "$root\Build-TouchdownPackage.ps1" -Raw; foreach ($n in 'ConfigPath', 'OutputFolder') { $at = $t.IndexOf("`$$n = Resolve-TdPath `$$n"); Assert-True ($at -gt 0 -and $at -lt $t.IndexOf('if ($Edit)')) "$n is made whole before it is used" }
    }
    It 'reads an empty lab list under strict mode' {
        # The readiness script runs strict, because Wingman.Package.ps1 turns that on. There, asking an empty list for .serial stops the script.
        & {
            Set-StrictMode -Version Latest
            $lab = Read-TdLab "$TestDrive\none.json"; $line = [regex]::Match((Get-Content "$root\Lab\Test-TouchdownReadiness.ps1" -Raw), '-LabSerials (@\(.+\))\)').Groups[1].Value; Assert-True $line 'the line was not found'
            Assert-Equal @(& ([scriptblock]::Create($line))).Count 0
            $lab.machines = @([pscustomobject]@{ serial = 'A' }, [pscustomobject]@{ serial = 'B' }); Assert-Equal ((& ([scriptblock]::Create($line))) -join ',') 'A,B'
        }
        foreach ($f in Get-ChildItem "$root\Lab", "$root\Lib" -Filter *.ps1) { Assert-True ((Get-Content $f.FullName -Raw) -notmatch '\.(machines|results)\.\w') "$($f.Name) asks a list that can be empty for a property" }
    }
    It 'waits for Enter after -Edit, not for Notepad to end' {
        $line = (Get-Content "$root\Build-TouchdownPackage.ps1" | Where-Object { $_ -match '^if \(\$Edit\)' }); $did = [Collections.ArrayList]@(); $Edit = $true; $ConfigPath = 'C:\a b\c.json'
        function Start-Process { [void]$did.Add("$args") }; function Read-Host { [void]$did.Add('enter') }
        . ([scriptblock]::Create($line)); Assert-Equal ($did -join '|') 'notepad.exe "C:\a b\c.json"|enter'
    }
    It 'every scenario explains how to test it' { foreach ($s in Get-Content "$root\Lab\scenarios.json" -Raw | ConvertFrom-Json) { Assert-True ($s.id -and $s.name -and $s.how) } }
}
