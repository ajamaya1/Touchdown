$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"; . "$root\Lib\Touchdown.Lab.ps1"; . "$root\Lib\VMPilot.Core.ps1"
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
    It 'every scenario explains how to test it' { foreach ($s in Get-Content "$root\Lab\scenarios.json" -Raw | ConvertFrom-Json) { Assert-True ($s.id -and $s.name -and $s.how) } }
}
