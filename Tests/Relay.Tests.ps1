# Run with PowerShell 7.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"; . "$root\Dev\New-TestCertificate.ps1"; . "$root\Lib\Touchdown.Build.ps1"; . "$root\Lib\Wingman.Package.ps1"; . "$root\Lib\Wingman.AppModel.ps1"; . "$root\Lib\Wingman.Intune.ps1"
Set-StrictMode -Off
Import-Module "$root\Relay\Modules\Touchdown.Relay" -Force
$env:TOUCHDOWN_TIMEZONE = 'America/Chicago'
$good = New-TestIntunePki; $fake = New-TestIntunePki
$mod = Get-Module Touchdown.Relay
& $mod {
    $script:Sent = [Collections.Generic.List[object]]::new(); $script:Db = @{}; $script:Ours = $true
    function script:Get-TdDevice { param($DeviceId) if ($script:Ours) { [pscustomobject]@{ deviceName = 'LDRY-1'; serialNumber = 'SN1' } } }
    function script:Get-TdRun { param($DeviceId, $RunId) $script:Db["$DeviceId$RunId"] }
    function script:Save-TdRun { param($Run) $script:Db["$($Run.PartitionKey)$($Run.RowKey)"] = $Run }
    function script:Get-TdWebhook { [pscustomobject]@{ name = 'it'; kind = 'teams'; events = 'started', 'completed', 'failed' }; [pscustomobject]@{ name = 'desk'; kind = 'slack'; events = , 'failed' } }
    function script:Add-TdQueueMessage { param($Queue, $Message) $script:Sent.Add([pscustomobject]@{ Queue = $Queue; Message = $Message }) }
}
function Get-Sent { $r = @(& $mod { $script:Sent.ToArray(); $script:Sent.Clear() }); , $r }
$runId = [guid]::NewGuid().ToString()
function New-Report { param($Events, $Run = $runId) @{ schema = 1; runId = $Run; startedUtc = '2026-12-19T15:00:00Z'; user = 'jdoe@x.com'; deviceName = 'FAKE'; serial = 'FAKE'; items = @(@{ id = 'a'; name = 'Item A'; required = $true }); events = @($Events) } | ConvertTo-Json -Depth 5 }
function Ev { param($Seq, $Type, $Status, $Time = '2026-12-19T15:05:00Z') @{ seq = $Seq; type = $Type; timeUtc = $Time; itemId = $(if ($Type -eq 'check') { 'a' } else { '' }); status = $Status } }

Describe 'Who is allowed in' {
    It 'accepts a device certificate from the trusted Intune root' { $r = Test-TdClientCertificate $good.DeviceHeader $good.Ca; Assert-Equal $r.Ok $true $r.Reason; Assert-Equal $r.DeviceId $good.DeviceId }
    It 'refuses a copy with the same names but a different root' { Assert-Equal (Test-TdClientCertificate $fake.DeviceHeader $good.Ca).Ok $false }
    It 'refuses no certificate, junk, and an empty trust list' {
        Assert-Equal (Test-TdClientCertificate '' $good.Ca).Ok $false; Assert-Equal (Test-TdClientCertificate 'AAAA' $good.Ca).Ok $false
        Assert-Equal (Test-TdClientCertificate $good.DeviceHeader (ConvertFrom-TdPem '')).Ok $false
    }
    It 'refuses an expired certificate, the wrong purpose, and a name that is not a device' {
        foreach ($p in (New-TestIntunePki -DeviceDays -1), (New-TestIntunePki -Eku '1.3.6.1.5.5.7.3.1'), (New-TestIntunePki -DeviceId 'someone')) { Assert-Equal (Test-TdClientCertificate $p.DeviceHeader $p.Ca).Ok $false }
    }
    It 'refuses a real Intune device that is not ours' {
        & $mod { $script:Ours = $false }; $r = Invoke-TdIngest $good.DeviceHeader (New-Report (Ev 1 started)) $good.Ca; & $mod { $script:Ours = $true }
        Assert-Equal $r.StatusCode 403; Assert-Equal (Get-Sent).Count 0
    }
}
Describe 'Reports' {
    It 'logs the start, tells the right channel, and trusts Intune for the name' {
        Assert-Equal (Invoke-TdIngest $good.DeviceHeader (New-Report (Ev 1 started)) $good.Ca).StatusCode 200
        $s = Get-Sent; Assert-Equal (($s | ForEach-Object Queue) -join ',') 'touchdown-history,touchdown-notify'
        Assert-Equal $s[1].Message.Webhook 'it'; Assert-Equal $s[1].Message.Run.DeviceName 'LDRY-1'
    }
    It 'ignores the same events sent twice' { [void](Invoke-TdIngest $good.DeviceHeader (New-Report (Ev 1 started)) $good.Ca); Assert-Equal (Get-Sent).Count 0 }
    It 'does not post every check to the channel' { [void](Invoke-TdIngest $good.DeviceHeader (New-Report (Ev 2 check ok)) $good.Ca); Assert-Equal (Get-Sent).Count 1 }
    It 'sends failures to both channels' { [void](Invoke-TdIngest $good.DeviceHeader (New-Report (Ev 3 overdue)) $good.Ca); Assert-Equal @((Get-Sent) | Where-Object Queue -eq 'touchdown-notify').Count 2 }
    It 'finishes the run and shows it in the live view' {
        [void](Invoke-TdIngest $good.DeviceHeader (New-Report (Ev 4 completed)) $good.Ca); [void](Get-Sent)
        $l = @(ConvertTo-TdLiveRun @(& $mod { $script:Db.Values })); Assert-Equal $l[0].state 'completed'; Assert-Equal $l[0].checks[0].status 'ok'; Assert-Equal $l[0].finishedUtc '2026-12-19T15:05:00Z'
    }
    It 'takes a heartbeat with no events' { Assert-Equal (Invoke-TdIngest $good.DeviceHeader (New-Report @()) $good.Ca).StatusCode 200; Assert-Equal (Get-Sent).Count 0 }
    It 'turns away bad reports' {
        foreach ($b in '', '[]', '{"schema":1}', '{bad', (New-Report (Ev 0 started)), (New-Report (Ev 9 hacked)), (New-Report (Ev 9 check weird)), ('x' * 70000)) { Assert-Equal (Invoke-TdIngest $good.DeviceHeader $b $good.Ca).StatusCode 400 }
    }
}
Describe 'Messages' {
    It 'writes local time and escapes tricks in names' {
        $run = [pscustomobject]@{ DeviceName = 'PC'; Serial = 'S'; User = '[click](http://evil) <!channel>'; StartedUtc = '2026-12-19T15:00:00Z'; ChecksJson = '[{"id":"a","name":"Item A","required":true,"status":"waiting","timeUtc":""}]' }
        $m = Get-TdMessage $run 'failed' 'x' '2026-12-19T17:05:00Z'
        Assert-Equal $m.Facts['Time'] 'Dec 19, 2026 11:05 AM'; Assert-Equal $m.Facts['Took'] '2 h 5 min'; Assert-Equal $m.Facts['Still open'] 'Item A'
        Assert-True ((ConvertTo-TdTeamsBody $m | ConvertTo-Json -Depth 12) -notmatch '"\[click\]\(')
        Assert-Equal (ConvertTo-TdSlackBody $m).blocks[1].fields[0].type 'plain_text'
    }
    It 'says who agreed to the policy' {
        $run = [pscustomobject]@{ DeviceName = 'PC'; Serial = 'S'; User = 'u'; StartedUtc = '2026-12-19T15:00:00Z'; ChecksJson = '[]' }
        $m = Get-TdMessage $run 'accepted' 'Opened the policy at 2026-12-19 16:58 UTC. Agreed: I agree' '2026-12-19T17:00:00Z'
        Assert-True ($m.Title -match 'Policy accepted: PC'); Assert-Equal $m.Tone 'good'; Assert-True (-not $m.Facts.Contains('Took')); Assert-True ($m.Facts['Note'] -match 'Opened the policy')
    }
    It 'uses the wording made in the message builder' {
        $run = [pscustomobject]@{ DeviceName = 'PC'; Serial = 'S'; User = 'u@x'; StartedUtc = '2026-12-19T15:00:00Z'; ChecksJson = '[]' }
        $env:TOUCHDOWN_MESSAGES = '{"completed":{"title":"Ready: {device} for {user}","facts":["Device","Took","Nope"]}}'
        try {
            $m = Get-TdMessage $run 'completed' '' '2026-12-19T15:30:00Z'
            Assert-Equal $m.Title 'Ready: PC for u@x'; Assert-Equal (@($m.Facts.Keys) -join ',') 'Device,Took'
            Assert-True ((Get-TdMessage $run 'started' '' '2026-12-19T15:30:00Z').Title -match 'Touchdown started: PC')
            $env:TOUCHDOWN_MESSAGES = '{bad'; Assert-True ((Get-TdMessage $run 'completed' '' '2026-12-19T15:30:00Z').Title -match 'Touchdown complete: PC')
        } finally { Remove-Item env:TOUCHDOWN_MESSAGES }
    }
    It 'skips webhook entries that are not https' { Assert-Equal @(ConvertFrom-TdWebhookList '[{"name":"a","kind":"teams","url":"http://x"},{"name":"b","kind":"slack","url":"https://x"}]').Count 1 }
}
Describe 'Packager' {
    $text = Get-Content "$root\touchdown.json" -Raw; $schema = "$root\touchdown.schema.json"
    $ready = Set-TdJsonText $text relayUrl 'https://relay.example'
    It 'accepts the checklist we ship once it has a relay address' {
        Assert-Equal @(Test-TdConfigText $ready $schema "$root\Client\Checks").Count 0
        Assert-True (@(Test-TdConfigText (Set-TdJsonText $text relayUrl 'https://CHANGE-ME.x') $schema "$root\Client\Checks") -match 'placeholder')
    }
    It 'catches mistakes in the checklist' {
        foreach ($bad in $ready.Replace('"type": "onedrive"', '"type": "onedriv"'), $ready.Replace('"id": "teams"', '"id": "office"'), $ready.Replace('"required": true', '"required": false'), $ready.Replace('"checkSeconds": 5', '"checkSeconds": "5"'), ($ready + '}')) {
            Assert-True (@(Test-TdConfigText $bad $schema "$root\Client\Checks").Count -ge 1)
        }
    }
    It 'raises versions' { Assert-Equal (Get-TdNextVersion 1.2.9 Patch) '1.2.10'; Assert-Equal (Get-TdNextVersion 1.2.9 Minor) '1.3.0'; Assert-Equal (Get-TdNextVersion 1.2.9 None) '1.2.9' }
    It 'describes the app the way Intune wants it' {
        $b = New-TdAppBody '1.2.3'; Assert-Equal $b.detectionRules[0].detectionValue '1.2.3'; Assert-Equal $b.detectionRules[0].detectionType 'version'; Assert-Equal $b.installExperience.runAsAccount 'system'
    }
    It 'builds a package that opens again' {
        $o = Join-Path ([IO.Path]::GetTempPath()) "tdpkg-$([guid]::NewGuid())"
        $p = New-WingmanIntuneWin -SourceFolder "$root\Client" -SetupFile 'Install-Touchdown.ps1' -OutputFolder $o -PackageName T
        $m = Read-WingmanIntuneWin $p.Path; Assert-Equal $m.SetupFile 'Install-Touchdown.ps1'
        [void](Export-WingmanIntuneWinContent $p.Path "$o\e.bin"); [void](Unprotect-WingmanFile "$o\e.bin" "$o\z.zip" $m.Encryption.EncryptionKey $m.Encryption.MacKey)
        Expand-Archive "$o\z.zip" "$o\x"; Assert-True (Test-Path "$o\x\Start-Touchdown.ps1"); Remove-Item $o -Recurse -Force
    }
}
