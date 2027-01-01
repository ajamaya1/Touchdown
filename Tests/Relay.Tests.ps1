# Run with PowerShell 7.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"; . "$root\Dev\New-TestCertificate.ps1"; . "$root\Lib\Touchdown.Build.ps1"; . "$root\Lib\Wingman.Package.ps1"; . "$root\Lib\Wingman.AppModel.ps1"; . "$root\Lib\Wingman.Intune.ps1"
Set-StrictMode -Off
Import-Module "$root\Relay\Modules\Touchdown.Relay" -Force
$env:TOUCHDOWN_TIMEZONE = 'America/Chicago'; $env:TOUCHDOWN_RECORDS = 'recs'; $env:TOUCHDOWN_LIVE_URL = 'https://live.example'
$good = New-TestIntunePki; $fake = New-TestIntunePki
$mod = Get-Module Touchdown.Relay
& $mod {
    $script:RealGet = ${function:Get-TdRun}; $script:RealSave = ${function:Save-TdRun}; $script:RealDevice = ${function:Get-TdDevice}; $script:RealUsageGet = ${function:Get-TdUsage}; $script:RealUsageSave = ${function:Save-TdUsage}
    $script:Sent = [Collections.Generic.List[object]]::new(); $script:Db = @{}; $script:Ours = $true
    function script:Get-TdDevice { param($DeviceId) if ($script:Ours) { [pscustomobject]@{ deviceName = 'LDRY-1'; serialNumber = 'SN1' } } }
    $script:RealEdit = ${function:Edit-TdRun}; $script:Health = $null; $script:Edits = [Collections.Generic.List[object]]::new()
    function script:Get-TdRun { param($DeviceId, $RunId, [switch]$Small) if ($DeviceId -eq 'relay') { return $script:Health }; $script:Db["$DeviceId$RunId"] }
    function script:Save-TdRun { param($Run) if ($Run.PartitionKey -eq 'relay') { $script:Health = $Run; return }; $script:Db["$($Run.PartitionKey)$($Run.RowKey)"] = $Run }
    function script:Edit-TdRun { param($DeviceId, $RunId, $Change, $ETag) $r = $script:Db["$DeviceId$RunId"]; foreach ($k in $Change.Keys) { $r | Add-Member -NotePropertyName $k -NotePropertyValue $Change[$k] -Force }; $script:Edits.Add($Change) }
    function script:Get-TdGroupTag { param($Device) }              # never the real Graph. See Sites.Tests.ps1
    function script:Get-TdWebhook { [pscustomobject]@{ name = 'it'; kind = 'teams'; events = 'started', 'completed', 'failed' }; [pscustomobject]@{ name = 'desk'; kind = 'slack'; events = , 'failed' } }
    # A pretend Azure: blobs in a table, web posts in a list. Nothing leaves this computer.
    $script:Blobs = @{}; $script:Web = [Collections.Generic.List[object]]::new(); $script:PutAnswer = 0; $script:Usage = @{}; $script:Down = $false
    function script:Get-TdUsage { param($DeviceId) $script:Usage[$DeviceId] }
    function script:Save-TdUsage { param($Usage) $script:Usage[$Usage.PartitionKey] = $Usage }
    function script:Get-TdStorageHeader { @{} }
    function script:Invoke-WebRequest {
        param($Uri, $Method = 'Get', $Headers, $Body, $ContentType, $TimeoutSec, [switch]$SkipHttpErrorCheck)
        $script:Web.Add([pscustomobject]@{ Uri = $Uri; Method = $Method; Headers = $Headers; Body = $Body; Type = $ContentType })
        $say = { param($code, $bytes = @()) [pscustomobject]@{ StatusCode = $code; RawContentStream = [IO.MemoryStream]::new([byte[]]$bytes); Headers = @{} } }
        if ($Uri -notlike 'https://recs.blob.core.windows.net/*') { return & $say 200 }
        if ($Method -eq 'Put') {
            if ($Body -isnot [byte[]]) { throw 'A file must be sent as bytes. Anything else is saved as a row of numbers.' }
            if ($Headers['If-None-Match'] -ne '*') { throw 'A file must never be written without If-None-Match.' }
            if ($script:Blobs.ContainsKey($Uri)) { return & $say 403 }              # what an add-only role can get back for a file that exists
            if ($script:PutAnswer) { return & $say $script:PutAnswer }
            $script:Blobs[$Uri] = $Body; return & $say 201
        }
        if ($script:Down -and $Uri -like "*/touchdown-config/*") { throw 'no answer' }
        if ($Uri -match '^(https://[^/]+/[^/]+/)\?restype=container&comp=list&prefix=(.+)$') {
            $base = $Matches[1]; $pre = $base + [uri]::UnescapeDataString($Matches[2])
            $x = foreach ($k in $script:Blobs.Keys) { if ($k.StartsWith($pre)) { "<Blob><Name>$($k.Substring($base.Length))</Name><Properties><Content-Length>$($script:Blobs[$k].Length)</Content-Length></Properties></Blob>" } }
            return & $say 200 ([Text.Encoding]::UTF8.GetBytes([char]0xFEFF + "<?xml version=`"1.0`" encoding=`"utf-8`"?><EnumerationResults><Blobs>$x</Blobs><NextMarker /></EnumerationResults>"))
        }
        if ($script:Blobs.ContainsKey($Uri)) { & $say 200 $script:Blobs[$Uri] } else { & $say 404 }
    }
    function script:Add-TdQueueMessage { param($Queue, $Message) $script:Sent.Add([pscustomobject]@{ Queue = $Queue; Message = $Message }) }
    function script:Add-TdLateAlert { param($Item, $Seconds) $script:Sent.Add([pscustomobject]@{ Queue = 'touchdown-notify'; Message = [pscustomobject]$Item; Wait = $Seconds }) }
}
function Get-Sent { $r = @(& $mod { $script:Sent.ToArray(); $script:Sent.Clear() }); , $r }
$runId = [guid]::NewGuid().ToString()
# Emoji and symbols: arrows to dingbats, the variation selector, and everything outside the basic plane.
$marks = '[\u2190-\u2BFF\u3030\u303D\uFE0E\uFE0F\u200D\u20E3\uD800-\uDFFF]'
function Get-Group { param($Message, $Title) $g = $Message.Groups | Where-Object Title -eq $Title | Select-Object -First 1; if ($g) { $g.Rows } else { [ordered]@{} } }
function Get-Rows { param($Message) $all = [ordered]@{}; foreach ($g in $Message.Groups) { foreach ($k in $g.Rows.Keys) { $all["$($g.Title)/$k"] = $g.Rows[$k] } }; $all }      # every row, with its group in front
function Get-Line { param($Message, $Label) foreach ($g in $Message.Groups) { if (-not $g.Title -and $g.Rows.Contains($Label)) { $g.Rows[$Label] } } }      # one line of the short message
function Get-Lines { param($Message) @($Message.Groups | Where-Object { -not $_.Title } | ForEach-Object { $_.Rows.GetEnumerator() } | ForEach-Object { "$($_.Key): $($_.Value)" }) }
function Get-CardRow { param($Content) foreach ($g in $Content.body | Where-Object type -eq 'Container') { foreach ($r in $g.items | Where-Object type -eq 'ColumnSet') { "$($g.items[0].text)/$($r.columns[0].items[0].text)=$($r.columns[1].items[0].text)" } } }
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
    It 'keeps the log lines and sends them only for the run that is open' {
        $all = @(& $mod { $script:Db.Values }); $l = @(ConvertTo-TdLiveRun $all $runId)
        Assert-Equal (($l[0].log | ForEach-Object type) -join ',') 'started,check,overdue,completed'; Assert-Equal $l[0].log[1].status 'ok'; Assert-Equal $l[0].log[1].itemId 'a'
        Assert-True (-not @(ConvertTo-TdLiveRun $all)[0].Contains('log')) 'no log unless asked'
        $old = $all[0] | Select-Object * -ExcludeProperty LogJson; Assert-Equal @(@(ConvertTo-TdLiveRun @($old) $runId)[0].log).Count 0 'older runs have no log'
    }
    It 'keeps only the newest log lines, and carries on from a run that had none' {
        $r2 = [guid]::NewGuid().ToString()
        foreach ($n in 0..51) { [void](Invoke-TdIngest $good.DeviceHeader (New-Report @(1..20 | ForEach-Object { Ev ($n * 20 + $_) check ok }) $r2) $good.Ca) }
        $row = & $mod { param($r) $script:Db.Values | Where-Object RowKey -eq $r } $r2; $log = @(@(ConvertTo-TdLiveRun @($row) $r2)[0].log)
        Assert-Equal $log.Count 600 'the page gets the newest'; Assert-Equal $log[-1].seq 1040
        $log = @(@(ConvertTo-TdLiveRun @($row) $r2 -All)[0].log); Assert-Equal $log.Count 1020 '20 from device setup and the newest 1000 after it'; Assert-Equal $log[20].seq 41; Assert-Equal ($log.seq -join ',') ((@(1..20) + @(41..1040)) -join ',')
        foreach ($c in @($row.PSObject.Properties.Name -like '*LogJson*')) { $row.PSObject.Properties.Remove($c) }; [void](Invoke-TdIngest $good.DeviceHeader (New-Report (Ev 1041 completed) $r2) $good.Ca); [void](Get-Sent)
        $row = & $mod { param($r) $script:Db.Values | Where-Object RowKey -eq $r } $r2; Assert-Equal @(@(ConvertTo-TdLiveRun @($row) $r2)[0].log).Count 1
    }
    It 'drops old health lines from the page before anything else' {
        $lines = @(1..400 | ForEach-Object { [ordered]@{ seq = $_; timeUtc = '2026-12-26T15:00:00Z'; type = 'info'; itemId = ''; status = ''; detail = $(if ($_ % 2) { 'Health: processor 5%' } else { 'Chrome finished installing.' }); phase = 'setup' } })
        $row = [pscustomobject]@{ RowKey = 'x'; DeviceName = 'd'; Serial = 's'; User = ''; State = 'setup'; StartedUtc = '2026-12-26T15:00:00Z'; FinishedUtc = ''; LastSeenUtc = '2026-12-26T15:00:00Z'; OsBuild = ''; ChecksJson = '[]'; SetupLogJson = (ConvertTo-Json $lines -Compress) }
        $l = @(ConvertTo-TdLiveRun @($row) 'x')[0]; Assert-Equal $l.log.Count 350; Assert-Equal $l.logTotal 400; Assert-Equal $l.log[0].seq 2
    }
    It 'shows a computer that is still in Windows setup, and tells the channel once, right then' {
        $r3 = [guid]::NewGuid().ToString(); [void](Invoke-TdIngest $good.DeviceHeader (New-Report (Ev 1 setup) $r3) $good.Ca); Assert-Equal (@((Get-Sent) | Where-Object Queue -eq 'touchdown-notify' | ForEach-Object { $_.Message.Type }) -join ',') 'started'
        $row = & $mod { param($r) $script:Db.Values | Where-Object RowKey -eq $r } $r3; Assert-Equal $row.State 'setup'
        [void](Invoke-TdIngest $good.DeviceHeader (New-Report (Ev 2 started) $r3) $good.Ca); Assert-Equal @((Get-Sent) | Where-Object Queue -eq 'touchdown-notify').Count 0 'not again at the desktop'; $row = & $mod { param($r) $script:Db.Values | Where-Object RowKey -eq $r } $r3; Assert-Equal $row.State 'active'
    }
    It 'keeps device setup and the desktop apart, and an old run still shows both' {
        $r6 = [guid]::NewGuid().ToString(); $get = { & $mod { param($r) $script:Db.Values | Where-Object RowKey -eq $r } $r6 }
        [void](Invoke-TdIngest $good.DeviceHeader (New-Report @((Ev 1 setup), (Ev 2 info), (Ev 3 check ok)) $r6) $good.Ca)
        [void](Invoke-TdIngest $good.DeviceHeader (New-Report @((Ev 4 info), (Ev 5 started), (Ev 6 info)) $r6) $good.Ca); [void](Invoke-TdIngest $good.DeviceHeader (New-Report (Ev 7 info) $r6) $good.Ca); [void](Get-Sent)
        $row = & $get; $log = @(ConvertTo-TdLiveRun @($row) $r6)[0].log; Assert-Equal ($log.phase -join ',') 'setup,setup,setup,setup,desktop,desktop,desktop'; Assert-Equal ($log.seq -join ',') '1,2,3,4,5,6,7'
        $row.LogJson = ConvertTo-Json @($log | Select-Object seq, timeUtc, type, itemId, status, detail) -Compress; $row.PSObject.Properties.Remove('SetupLogJson')
        Assert-Equal (@(ConvertTo-TdLiveRun @($row) $r6)[0].log.phase -join ',') 'setup,setup,setup,setup,desktop,desktop,desktop'
    }
    It 'logs the policy clicks after setup, and finished stays finished' {
        $r4 = [guid]::NewGuid().ToString(); [void](Invoke-TdIngest $good.DeviceHeader (New-Report @((Ev 1 started), (Ev 2 completed)) $r4) $good.Ca); Assert-Equal (@((Get-Sent) | Where-Object Queue -eq 'touchdown-notify' | ForEach-Object { $_.Message.Type }) -join ',') 'started' 'the window is still open'
        Assert-Equal (Invoke-TdIngest $good.DeviceHeader (New-Report @((Ev 3 policy), (Ev 4 ticked), (Ev 5 unticked), (Ev 6 paused), (Ev 7 resumed), (Ev 8 accepted), (Ev 9 done)) $r4) $good.Ca).StatusCode 200
        Assert-Equal (@((Get-Sent) | Where-Object Queue -eq 'touchdown-notify' | ForEach-Object { $_.Message.Type }) -join ',') 'accepted,completed,completed' 'the agreement, and the finish once the window is closed, for both places because item A is still open'
        $row = & $mod { param($r) $script:Db.Values | Where-Object RowKey -eq $r } $r4; Assert-Equal $row.State 'completed'; Assert-True ([bool]$row.AcceptedUtc)
        Assert-Equal (@(ConvertTo-TdLiveRun @($row) $r4)[0].log.type -join ',') 'started,completed,policy,ticked,unticked,paused,resumed,accepted,done'
        Assert-Equal @(ConvertTo-TdLiveRun @($row))[0].closed $true; $open = $row | Select-Object *; $open.DoneSeq = 0; Assert-Equal @(ConvertTo-TdLiveRun @($open))[0].closed $false 'the window is still open'
        Assert-Equal @(ConvertTo-TdLiveRun @($row | Select-Object * -ExcludeProperty DoneSeq))[0].closed $true 'runs from before this mark'
        [void](Invoke-TdIngest $good.DeviceHeader (New-Report @((Ev 10 resumed), (Ev 11 done)) $r4) $good.Ca); Assert-Equal @((Get-Sent) | Where-Object Queue -eq 'touchdown-notify').Count 0 'and only once'
    }
    It 'keeps a very wordy log small enough to save' {
        $r5 = [guid]::NewGuid().ToString(); foreach ($n in 0..4) { [void](Invoke-TdIngest $good.DeviceHeader (New-Report @(1..20 | ForEach-Object { $e = Ev ($n * 20 + $_) info; $e.detail = '"' * 300; $e }) $r5) $good.Ca) }; [void](Get-Sent)
        $row = & $mod { param($r) $script:Db.Values | Where-Object RowKey -eq $r } $r5; foreach ($c in $row.PSObject.Properties | Where-Object Name -like '*LogJson*') { Assert-True ($c.Value.Length -le 30000) $c.Name }
        $log = @(@(ConvertTo-TdLiveRun @($row) $r5 -All)[0].log); Assert-Equal $log[-1].seq 100; Assert-Equal $log.Count 100 'it fits, spread over the columns'
    }
    It 'takes a heartbeat with no events' { Assert-Equal (Invoke-TdIngest $good.DeviceHeader (New-Report @()) $good.Ca).StatusCode 200; Assert-Equal (Get-Sent).Count 0 }
    It 'turns away bad reports' {
        foreach ($b in '', '[]', '{"schema":1}', '{bad', (New-Report (Ev 0 started)), (New-Report (Ev 9 '')), ('x' * 70000)) { Assert-Equal (Invoke-TdIngest $good.DeviceHeader $b $good.Ca).StatusCode 400 }
    }
}
Describe 'Messages' {
    It 'writes local time and escapes tricks in names' {
        $run = [pscustomobject]@{ DeviceName = 'PC'; Serial = 'S'; User = '[click](http://evil) <!channel>'; StartedUtc = '2026-12-19T15:00:00Z'; ChecksJson = '[{"id":"a","name":"Item A","required":true,"status":"waiting","timeUtc":""}]' }
        $m = Get-TdMessage $run 'failed' 'x' '2026-12-19T17:05:00Z'
        Assert-Equal ((Get-Lines $m) -join '|') 'Why: x|Still open: Item A|Do this: Restart the computer, then check it in Intune.|Apps: 0 of 1 installed'; Assert-Equal (Get-Line (Get-TdMessage $run 'failed' 'Not finished after 48 hours.' '2026-12-19T17:05:00Z') 'Why') 'Not finished after 2 h 5 min'
        Assert-True ((ConvertTo-TdTeamsBody $m | ConvertTo-Json -Depth 20).Contains('\\[click\\](http://evil)')) 'it is there, with the tricks taken out'
        Assert-True ((ConvertTo-TdTeamsBody $m | ConvertTo-Json -Depth 20) -notmatch '[^\\]\[click')
        $b = @((ConvertTo-TdSlackBody $m).blocks | Where-Object { "$($_.text.text)" -match 'click' }); Assert-Equal $b.Count 1; Assert-Equal $b[0].text.type 'plain_text'
    }
    It 'says a duration the same way everywhere' {
        $from = '2026-12-19T15:00:00Z'; foreach ($x in @('2026-12-19T15:00:20Z', 'less than 1 min'), @('2026-12-19T15:59:00Z', '59 min'), @('2026-12-19T17:00:00Z', '2 h 0 min'), @('2026-12-21T18:00:00Z', '2 d 3 h')) { Assert-Equal (Get-TdSpan $from $x[0]) $x[1] }
    }
    It 'does not repeat that the time was up, in any of the three ways a computer says it' {
        $run = [pscustomobject]@{ DeviceName = 'PC'; Serial = 'S'; User = 'u'; StartedUtc = '2026-12-19T15:00:00Z'; ChecksJson = '[]' }
        foreach ($type in 'failed', 'overdue') { foreach ($said in 'Not finished after 48 hours.', 'Not finished after 1 hour.', 'Not finished after the computer was on for 48 hours.', 'Not finished after 14 days.') { Assert-True (-not (Get-Line (Get-TdMessage $run $type $said '2026-12-21T15:00:00Z') 'Note')) "$type $said" } }
        foreach ($said in 'Not finished after lunch.', 'Not finished after 14 days. Disk full.') { Assert-Equal (Get-Line (Get-TdMessage $run failed $said '2026-12-21T15:00:00Z') 'Why') $said }
    }
    It 'says in one line that the name is not the primary user in Intune' {
        $run = [pscustomobject]@{ DeviceName = 'PC'; Serial = 'S'; User = 'u'; StartedUtc = '2026-12-19T15:00:00Z'; ChecksJson = '[]' }; $line = 'Not the primary user in Intune. That is normal on a shared computer.'
        foreach ($type in 'accepted', 'declined') { foreach ($d in $true, $false) { $m = Get-TdMessage $run $type '' '2026-12-19T17:00:00Z' -PersonDiffers $true -Details $d; Assert-Equal @(Get-Line $m 'Check the name').Count 1; Assert-Equal (Get-Line $m 'Check the name') $line; Assert-True (-not (Get-Line (Get-TdMessage $run $type '' '2026-12-19T17:00:00Z' -Details $d) 'Check the name')) } }
        Assert-True (-not (Get-Line (Get-TdMessage $run completed '' '2026-12-19T17:00:00Z' -PersonDiffers $true) 'Check the name')) 'that one stays as approved'
    }
    It 'says who agreed to the policy' {
        $run = [pscustomobject]@{ DeviceName = 'PC'; Serial = 'S'; User = 'u'; StartedUtc = '2026-12-19T15:00:00Z'; ChecksJson = '[]' }
        $m = Get-TdMessage $run 'accepted' 'Opened the policy at 2026-12-19 16:58 UTC. Agreed: I agree' '2026-12-19T17:00:00Z'
        Assert-Equal $m.Title 'Policy accepted: PC'; Assert-Equal ($m.Lines -join '|') 'u|serial S'; Assert-Equal $m.Tone 'good'; Assert-Equal ((Get-Lines $m) -join '|') 'Accepted: Dec 19, 11:00 AM|Note: Opened the policy at 2026-12-19 16:58 UTC. Agreed: I agree'
    }
    It 'shows the note of an old and a new Touchdown as it was sent' {
        $run = [pscustomobject]@{ DeviceName = 'PC'; Serial = 'S'; User = 'u'; StartedUtc = '2026-12-19T15:00:00Z'; ChecksJson = '[]' }
        foreach ($said in 'Agreed: I agree', 'Accepted: I agree') { Assert-Equal (Get-Line (Get-TdMessage $run accepted $said '2026-12-19T17:00:00Z') 'Note') $said }
        foreach ($said in 'Declined: the policy. They are being signed out. It comes back at the next sign-in.', 'Declined: the policy. The person is being signed out. The policy comes back at the next sign-in.') { Assert-Equal (Get-Line (Get-TdMessage $run declined $said '2026-12-19T17:00:00Z') 'Note') $said }
    }
    It 'skips webhook entries that are not https' { Assert-Equal @(ConvertFrom-TdWebhookList '[{"name":"a","kind":"teams","url":"http://x"},{"name":"b","kind":"slack","url":"https://x"}]').Count 1 }
}
function Reset-Fake { & $mod { $script:Blobs.Clear(); $script:Web.Clear(); $script:Usage.Clear(); $script:Sent.Clear(); $script:Checklist = $null; $script:PutAnswer = 0; $script:Down = $false; $script:PolicyTexts = @{}; $script:CopiesRead = @{} } }
function Get-Blob { param($Like) $b = & $mod { $script:Blobs }; foreach ($k in @($b.Keys | Sort-Object)) { if ($k -like $Like) { [Text.Encoding]::UTF8.GetString($b[$k]) } } }
function Set-Online { param($Text) & $mod { param($t) $script:Blobs['https://recs.blob.core.windows.net/touchdown-config/touchdown.json'] = [Text.Encoding]::UTF8.GetBytes($t); $script:Checklist = $null } $Text }
function Get-Row { param($Id) & $mod { param($r) $script:Db.Values | Where-Object RowKey -eq $r } $Id }
function Send-Report { param($Events, $Run, $More = @{}) $j = New-Report $Events $Run | ConvertFrom-Json -AsHashtable; foreach ($k in $More.Keys) { $j[$k] = $More[$k] }; Invoke-TdIngest $good.DeviceHeader ($j | ConvertTo-Json -Depth 8) $good.Ca }
function New-Answer { param($Seq, $Type, $Policy) $e = Ev $Seq $Type '' '2026-12-19T16:00:00Z'; if ($Policy) { $e.policy = $Policy }; $e }
$policy = @{ name = 'Computer use'; mode = 'text'; wording = 'I agree'; sha256 = 'AB' * 32; openedUtc = '2026-12-19T15:58:00Z'; decidedUtc = '2026-12-19T15:59:30Z'; reason = ''; timesDeclined = 0 }
$about = @{ email = 'jdoe@x.com'; deviceType = 'laptop'; manufacturer = 'Contoso'; model = 'Book 5'; windows = 'Windows 11 Pro 25H2'; build = '26200.1'; groupTag = 'STD'; touchdownVersion = '2.0.0' }

Describe 'The online checklist' {
    It 'asks for the same certificate as a report' {
        Reset-Fake; Set-Online '{"version":"1.0.0"}'
        foreach ($h in '', 'AAAA', $fake.DeviceHeader) { Assert-Equal (Invoke-TdConfig $h '' $good.Ca).StatusCode 403 }
        & $mod { $script:Ours = $false }; $c = Invoke-TdConfig $good.DeviceHeader '' $good.Ca; & $mod { $script:Ours = $true }; Assert-Equal $c.StatusCode 403; Assert-True ($c.Body -notmatch 'version')
    }
    It 'says 404 when nothing is uploaded' { Reset-Fake; $c = Invoke-TdConfig $good.DeviceHeader '' $good.Ca; Assert-Equal $c.StatusCode 404; Assert-Equal $c.ETag '' }
    It 'hands out the exact text, then 304 until it changes' {
        Reset-Fake; $text = "{`r`n  `"version`": `"1.0.0`", `"note`": `"caf$([char]0xE9)`"`r`n}"; Set-Online $text
        $c = Invoke-TdConfig $good.DeviceHeader '' $good.Ca; Assert-Equal $c.StatusCode 200; Assert-Equal $c.Body $text; Assert-True ($c.ETag -match '^"[0-9a-f]{64}"$')
        foreach ($m in $c.ETag, "W/$($c.ETag)", "`"old`", $($c.ETag)") { $n = Invoke-TdConfig $good.DeviceHeader $m $good.Ca; Assert-Equal $n.StatusCode 304; Assert-Equal $n.Body '' }
        Set-Online '{"version":"1.0.1"}'; Assert-Equal (Invoke-TdConfig $good.DeviceHeader $c.ETag $good.Ca).StatusCode 200
    }
    It 'does not hand out a broken file' { Reset-Fake; Set-Online '{bad'; Assert-Throws { Invoke-TdConfig $good.DeviceHeader '' $good.Ca } '*not valid JSON*' }
}
Describe 'Policy records' {
    It 'keeps one data copy and one page, and says who saw what' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $sent = [DateTime]::UtcNow.AddMinutes(-90).ToString('yyyy-MM-ddTHH:mm:ssZ')
        Assert-Equal (Send-Report @((Ev 1 started), (New-Answer 2 accepted $policy)) $id @{ sentUtc = $sent }).StatusCode 200
        Assert-Equal @(Get-Blob '*').Count 2; $j = Get-Blob '*/policy-records/2026/12/TD-202612-*.json' | ConvertFrom-Json -DateKind String; $h = Get-Blob '*.html'
        Assert-Equal $j.decision 'accepted'; Assert-Equal $j.seenByRelay.intuneDeviceId $good.DeviceId; Assert-True ($j.seenByRelay.certificateSha256 -match '^[0-9A-F]{64}$'); Assert-True ([bool]$j.seenByRelay.receivedUtc)
        Assert-Equal $j.fromIntune.serial 'SN1'; Assert-Equal $j.reportedByComputer.serial 'FAKE'; Assert-Equal $j.reportedByComputer.policy.sha256 ('ab' * 32); Assert-Equal $j.reportedByComputer.policy.wording 'I agree'
        Assert-True ([Math]::Abs($j.seenByRelay.computerClock.secondsBehind - 5400) -lt 30); Assert-True ($h -match 'About 90 minutes behind')
        Assert-True ($h -match 'Seen by the relay' -and $h -match 'Reported by the computer' -and $h.Contains($j.recordId)); Assert-Equal (Get-Row $id).RecordId $j.recordId
        Assert-True ((Get-TdRecordPage $j.recordId) -ceq $h); foreach ($bad in '', '../x', 'TD-202612-..', "$($j.recordId)/..", "$($j.recordId)`n") { Assert-Equal (Get-TdRecordPage $bad) '' }
    }
    It 'makes no second record when the same report comes again, even if the first try stopped halfway' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $e = New-Answer 1 declined ($policy + @{}); $e.policy.reason = 'First'; [void](Send-Report $e $id); $was = @(Get-Blob '*')
        [void](Send-Report $e $id); Assert-Equal @(Get-Blob '*').Count 2
        & $mod { param($r) $script:Db.Remove(@($script:Db.Keys | Where-Object { $_ -like "*$r" })[0]) } $id               # the status was never saved, so the relay thinks the report is new
        $e.policy.reason = 'Changed'; Assert-Equal (Send-Report $e $id).StatusCode 200; Assert-Equal (@(Get-Blob '*') -join '') ($was -join '')
        & $mod { param($r) $script:Db.Remove(@($script:Db.Keys | Where-Object { $_ -like "*$r" })[0]); $script:Blobs.Remove(@($script:Blobs.Keys | Where-Object { $_ -like '*.html' })[0]) } $id      # stopped between the two files
        [void](Send-Report $e $id); Assert-Equal (@(Get-Blob '*') -join '') ($was -join '') 'the page is made from the first data copy'
    }
    It 'asks the computer to try again when a record cannot be saved, and tells nobody yet' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); & $mod { $script:PutAnswer = 403 }
        Assert-Throws { Send-Report (New-Answer 1 accepted $policy) $id } '*Saving to policy-records failed*'; Assert-Equal (Get-Sent).Count 0; Assert-True (-not (Get-Row $id))
        & $mod { $script:PutAnswer = 0 }; [void](Send-Report (New-Answer 1 accepted $policy) $id); Assert-Equal @(Get-Blob '*').Count 2
    }
    It 'encodes hostile text from a computer' {
        Reset-Fake; $x = '<script>alert(1)</script>"''&<img src=x onerror=1>'; $bad = @{ name = $x; mode = $x; wording = $x; sha256 = $x; openedUtc = $x; decidedUtc = $x; reason = $x * 40; timesDeclined = $x }
        $e = New-Answer 1 declined $bad; $e.detail = $x; $id = [guid]::NewGuid().ToString(); Assert-Equal (Send-Report $e $id @{ user = $x; deviceName = $x; serial = $x; osBuild = $x; sentUtc = $x }).StatusCode 200
        $h = Get-Blob '*.html'; Assert-True ($h -notmatch '<script|<img|onerror=1>'); Assert-True ($h.Contains('&lt;script&gt;'))
        $j = Get-Blob '*.json' | ConvertFrom-Json; Assert-Equal $j.reportedByComputer.policy.sha256 ''; Assert-Equal $j.reportedByComputer.policy.mode ''; Assert-Equal $j.reportedByComputer.policy.reason.Length 500; Assert-Equal $j.reportedByComputer.policy.timesDeclined 0
    }
    It 'records an answer from an older Touchdown, and takes a policy part that makes no sense' {
        Reset-Fake; $old = New-Answer 1 accepted; $old.detail = 'Opened the policy. Agreed: I agree'; [void](Send-Report $old ([guid]::NewGuid().ToString()))
        Assert-True ((Get-Blob '*.html') -match 'older Touchdown'); Assert-True ((Get-Blob '*.html') -match 'Agreed: I agree'); Assert-True ((Get-Blob '*.json') -match 'did not say when')
        foreach ($odd in 'text', 5, @(1, 2)) { Assert-Equal (Send-Report (New-Answer 1 accepted $odd) ([guid]::NewGuid().ToString())).StatusCode 200 }; Assert-Equal @(Get-Blob '*.json').Count 4
    }
    It 'says when the computer itself picked the answer up, and leaves out what is not a time' {
        $page = { param($When) Reset-Fake; $p = $policy + @{}; if ($null -ne $When) { $p.collectedUtc = $When }; Assert-Equal (Send-Report (New-Answer 1 accepted $p) ([guid]::NewGuid().ToString())).StatusCode 200; Get-Blob '*.html' }
        $h = & $page '2026-12-19T15:59:34Z'; Assert-True ($h -match 'Received by the computer&#39;s own service</th><td>[^<]*2026-12-19T15:59:34Z'); Assert-Equal (Get-Blob '*.json' | ConvertFrom-Json -DateKind String).reportedByComputer.policy.collectedUtc '2026-12-19T15:59:34Z'
        foreach ($odd in $null, '', 'yesterday', '12', '10:00', '2026-13-45T10:00:00Z', '<b>2026-12-19T15:59:34Z', 5, @(1, 2), @{ a = 1 }) { $h = & $page $odd; Assert-True ($h -notmatch 'own service') "$odd"; Assert-True ((Get-Blob '*.json') -notmatch 'collectedUtc') "$odd" }
    }
    It 'puts the name next to the primary user in Intune, and never loses an answer over it' {
        $case = {
            param($Upn, $Fresh, $User) Reset-Fake
            & $mod { param($u, $f) $script:Upn = $u; $script:FreshUpn = $f; function script:Get-TdDevice { param($DeviceId, [switch]$Fresh) if ($Fresh) { if ($script:FreshUpn -eq 'fail') { throw 'Intune is down' }; $n = $script:FreshUpn } else { $n = $script:Upn }; [pscustomobject]@{ deviceName = 'LDRY-1'; serialNumber = 'SN1'; userPrincipalName = $n } } } $Upn $Fresh
            [void](Send-Report (New-Answer 1 accepted $policy) ([guid]::NewGuid().ToString()) @{ user = $User }); (Get-Blob '*.json' | ConvertFrom-Json).userCheck
        }
        $c = & $case 'JDoe@x.com' '' 'jdoe@x.com'; Assert-Equal $c.result 'match'; Assert-Equal $c.claimedByComputer 'jdoe@x.com'; Assert-Equal $c.primaryUserInIntune 'JDoe@x.com'
        Assert-Equal (& $case 'other@x.com' '' 'jdoe@x.com').result 'different'; Assert-True ((Get-Blob '*.html') -match 'No\. The name from the computer is not the primary user')
        Assert-Equal (& $case '' '' 'jdoe@x.com').result 'noPrimaryUser'; Assert-Equal (& $case '' 'jdoe@x.com' 'jdoe@x.com').result 'match' 'it asks again'
        Assert-Equal (& $case '' 'fail' 'jdoe@x.com').result 'lookupFailed'; Assert-Equal @(Get-Blob '*').Count 2; Assert-Equal (& $case 'a@x.com' '' 'PC\jdoe').result 'cannotCompare'
        & $mod { function script:Get-TdDevice { param($DeviceId) if ($script:Ours) { [pscustomobject]@{ deviceName = 'LDRY-1'; serialNumber = 'SN1' } } } }
    }
}
Describe 'The policy text in a record' {
    $words = "1. Be kind.`r`n2. Lock your screen. caf$([char]0xE9) $([char]::ConvertFromUtf32(0x1F512))`n`n  3. Ask IT."
    $sha = { param($x) if ($x -is [string]) { $x = [Text.Encoding]::UTF8.GetBytes($x) }; [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([byte[]]$x)).ToLowerInvariant() }
    $list = { param($x) @{ accept = @{ mode = 'text'; title = 'Computer use'; text = $x } } | ConvertTo-Json }
    $put = { param($Name, $Data) if ($Data -is [string]) { $Data = [Text.Encoding]::UTF8.GetBytes($Data) }; & $mod { param($n, $d) $script:Blobs["https://recs.blob.core.windows.net/$n"] = $d } $Name $Data }
    $answer = { param($Hash, $Mode = 'text', $Type = 'accepted') $p = $policy + @{}; $p.sha256 = $Hash; $p.mode = $Mode; Assert-Equal (Send-Report (New-Answer 1 $Type $p) ([guid]::NewGuid().ToString()) 3>$null).StatusCode 200; $all = @(Get-Blob '*/policy-records/2026/*.json'); Assert-Equal $all.Count 1; ($all[0] | ConvertFrom-Json -DateKind String).policyShown }
    $page = { [string](Get-Blob '*/policy-records/2026/*.html') }
    It 'comes from the current checklist, exactly' {
        foreach ($type in 'accepted', 'declined') {
            Reset-Fake; Set-Online (& $list $words); $s = & $answer (& $sha $words) 'text' $type; Assert-Equal $s.result 'matched'; Assert-True ($s.text -ceq $words); Assert-Equal $s.source 'touchdown.json'; Assert-Equal (& $sha $s.text) (& $sha $words)
            $text = [regex]::Match((& $page), '(?s)<div class="policy">(.*?)</div>').Groups[1].Value; Assert-True ([Net.WebUtility]::HtmlDecode($text) -ceq $words)
        }
    }
    It 'comes from an older copy when the checklist has changed since' {
        Reset-Fake; Set-Online (& $list 'New words'); & $put 'touchdown-config/history/touchdown-20261201-100000-aaaaaaaa.json' (& $list $words); & $put 'touchdown-config/history/touchdown-20261202-100000-bbbbbbbb.json' '{bad'; & $put 'touchdown-config/history/touchdown-20261203-100000-cccccccc.json' (& $list 'Other words')
        $s = & $answer (& $sha $words); Assert-Equal $s.result 'matched'; Assert-True ($s.text -ceq $words); Assert-Equal $s.source 'history/touchdown-20261201-100000-aaaaaaaa.json'
    }
    It 'says so when nothing matches, and never uses words from the computer' {
        Reset-Fake; Set-Online (& $list 'New words'); $s = & $answer (& $sha $words); Assert-Equal $s.result 'notMatched'; Assert-Equal $s.text ''; Assert-True ((& $page) -match 'could not be matched' -and (& $page).Contains((& $sha $words)) -and (& $page) -notmatch 'New words|class="policy"')
        Reset-Fake; Assert-Equal (& $answer (& $sha $words)).result 'notMatched'; Reset-Fake; Set-Online (& $list $words); Assert-Equal (& $answer 'junk').result 'notMatched'
        Reset-Fake; Set-Online (& $list $words); $e = New-Answer 1 accepted ($policy + @{ text = 'FORGED'; policyShown = @{ text = 'FORGED' } }); [void](Send-Report $e ([guid]::NewGuid().ToString())); Assert-True ((@(Get-Blob '*/policy-records/*') -join '') -notmatch 'FORGED')
    }
    It 'saves the answer when the checklist cannot be read' {
        foreach ($mode in 'text', 'link') { Reset-Fake; & $mod { $script:Down = $true }; $s = & $answer (& $sha $words) $mode; Assert-Equal $s.result 'notChecked'; Assert-Equal $s.text ''; Assert-True ((& $page) -match 'found by its fingerprint'); [void](Get-Sent) }
    }
    It 'stops looking after a few seconds' {
        Reset-Fake; & $put 'touchdown-config/history/a.json' (& $list $words); $f = Find-TdPolicyText (& $sha $words) -Seconds -1; Assert-Equal $f.Complete $false; Assert-True (-not $f.Hit)
    }
    It 'encodes hostile text in the policy' {
        Reset-Fake; $bad = "</div><script>alert(1)</script><img src=x onerror=alert(2)> & `"quotes`" `$(whoami)"; Set-Online (& $list $bad); $s = & $answer (& $sha $bad); Assert-True ($s.text -ceq $bad); Assert-True ((& $page) -notmatch '<script|<img'); Assert-True ((& $page).Contains('&lt;script&gt;alert(1)')); Assert-True ((& $page).Contains('$(whoami)'))
    }
    It 'keeps one copy of an uploaded document, and only when its fingerprint is right' {
        Reset-Fake; Set-Online '{"accept":{"mode":"link","text":"I agree","linkUrl":"https://example.com/p.pdf"}}'; $pdf = [byte[]](37, 80, 68, 70, 0, 255, 10); $h = & $sha $pdf; & $put "touchdown-config/policies/$h.pdf" $pdf
        $s = & $answer $h 'link'; Assert-Equal $s.result 'matched'; Assert-Equal $s.document "policies/$h.pdf"; Assert-Equal $s.address 'https://example.com/p.pdf'; Assert-Equal (& $sha (& $mod { param($k) , $script:Blobs[$k] } "https://recs.blob.core.windows.net/policy-records/policies/$h.pdf")) $h
        $p = $policy + @{}; $p.sha256 = $h; $p.mode = 'link'; [void](Send-Report (New-Answer 1 declined $p) ([guid]::NewGuid().ToString())); Assert-Equal @(& $mod { $script:Web.ToArray() } | Where-Object { $_.Method -eq 'Put' -and $_.Uri -like '*/policy-records/policies/*' }).Count 1; Assert-Equal @(Get-Blob '*/policy-records/policies/*').Count 1
        Reset-Fake; & $put "touchdown-config/policies/$h.pdf" 'something else'; Assert-Equal (& $answer $h 'link').result 'notChecked'; Assert-Equal @(Get-Blob '*/policy-records/policies/*').Count 0
    }
    It 'keeps the web address the computer says was opened, and nothing that is not one' {
        $of = { param($a) (& (Get-Module Touchdown.Relay) { param($p) ConvertFrom-TdPolicy $p } @{ name = 'x'; mode = 'link'; address = $a }).address }
        Assert-Equal (& $of 'https://example.com/policy?v=2') 'https://example.com/policy?v=2'
        foreach ($n in 498, 499, 500) { $long = 'https://example.com/'.PadRight($n, 'x'); Assert-Equal (& $of $long) $long "$n characters" }; Assert-Equal (& $of 'https://example.com/'.PadRight(501, 'x')) ''
        Assert-Equal (& $of 'http://example.com/policy') '' 'https only'
        foreach ($bad in 'javascript:alert(1)', 'https://example.com/a b', "https://example.com/`n", ('https://example.com/' + 'x' * 600), $null) { Assert-Equal (& $of $bad) '' }
    }
    It 'keeps only the address and fingerprint of a web page' {
        Reset-Fake; Set-Online '{"accept":{"text":"I agree","linkUrl":"https://example.com/policy"}}'; $s = & $answer (& $sha 'page') 'link'; Assert-Equal $s.result 'addressOnly'; Assert-Equal $s.address 'https://example.com/policy'; Assert-Equal "$($s.text)$($s.document)" ''; Assert-True ((& $page) -match 'example\.com/policy')
    }
}
Describe 'Settings and limits' {
    It 'keeps a group tag as long as the computer may send' { $tag = 'T' * 128; Assert-Equal (& $mod { param($a) ConvertFrom-TdAbout $a } @{ groupTag = $tag }).groupTag $tag; Assert-Equal (& $mod { param($a) ConvertFrom-TdAbout $a } @{ groupTag = 'T' * 200 }).groupTag.Length 128 }
    It 'shows times in UTC, and says so, when the time zone is mistyped' {
        $env:TOUCHDOWN_TIMEZONE = 'America/Chicgo'
        try {
            $say = $(Assert-Equal (Get-TdLocalTime '2026-12-19T17:05:00Z') 'Dec 19, 2026 5:05 PM UTC') 3>&1; Assert-True ("$say" -match 'America/Chicgo.*UTC'); Assert-Equal @(Get-TdLocalTime '2026-12-19T17:05:00Z' 3>&1).Count 1 'one warning is enough'
            Reset-Fake; $id = [guid]::NewGuid().ToString(); Assert-Equal (Send-Report @((Ev 1 started), (New-Answer 2 accepted $policy)) $id 3>$null).StatusCode 200; Assert-Equal @(Get-Blob '*.html').Count 1; Assert-Equal @((Get-Sent) | Where-Object Queue -eq 'touchdown-notify').Count 2
        } finally { $env:TOUCHDOWN_TIMEZONE = 'America/Chicago' }
        Assert-Equal (Get-TdLocalTime '2026-12-19T17:05:00Z') 'Dec 19, 2026 11:05 AM'
    }
}
Describe 'Looking a computer up in Intune' {
    & $mod {
        $script:DeviceWas = ${function:script:Get-TdDevice}; Set-Item function:script:Get-TdDevice $script:RealDevice
        $script:TokenWas = ${function:script:Get-TdToken}; function script:Get-TdToken { 'x' }
        $script:Code = 404; $script:Calls = 0
        function script:Invoke-RestMethod { param($Uri, $Headers, [switch]$SkipHttpErrorCheck, $StatusCodeVariable, $TimeoutSec) $script:Calls++; Set-Variable -Name $StatusCodeVariable -Value $script:Code -Scope 1; [pscustomobject]@{ deviceName = 'PC' } }
    }
    $ask = { param($Code, $Id = 'd1', [switch]$Fresh) & $mod { param($c, $i, $f) $script:Code = $c; $script:Calls = 0; Get-TdDevice $i -Fresh:$f } $Code $Id $Fresh }
    $calls = { & $mod { $script:Calls } }; $clear = { & $mod { $script:DeviceCache = @{}; $script:NotOurs = @{} } }
    It 'remembers "not ours" for 3 minutes, and then asks again' {
        & $clear; Assert-True (-not (& $ask 404)); Assert-Equal (& $calls) 1; Assert-True (-not (& $ask 404)); Assert-Equal (& $calls) 0 'no second lookup'
        $left = (& $mod { $script:NotOurs['d1'] }) - [DateTime]::UtcNow; Assert-True ($left.TotalMinutes -le 3 -and $left.TotalMinutes -gt 2) "$left"
        Assert-Equal (& $ask 200 -Fresh).deviceName 'PC' 'a fresh lookup does not use it'; Assert-Equal (& $ask 404).deviceName 'PC' 'found once, so no longer "not ours"'
        & $clear; [void](& $ask 404); & $mod { $script:NotOurs['d1'] = [DateTime]::UtcNow.AddSeconds(-1) }; Assert-Equal (& $ask 200).deviceName 'PC' 'just enrolled'
    }
    It 'never remembers a problem as "not ours"' {
        & $clear; foreach ($c in 401, 403, 429, 500, 503) { Assert-Throws { & $ask $c } "*HTTP $c*" }; Assert-True (-not (& $ask 400)); Assert-Equal (& $ask 200).deviceName 'PC'
    }
    It 'stays small, and strangers do not push out our own computers' {
        & $clear; [void](& $ask 200 'ours'); foreach ($n in 1..1100) { [void](& $ask 404 "x$n"); if ((& $mod { $script:NotOurs.Count }) -gt 500) { throw 'too many' } }
        [void](& $ask 200 'ours'); Assert-Equal (& $calls) 0
        [void](& $ask 404 'ours' -Fresh); Assert-True (-not (& $ask 200 'ours')) 'removed from Intune, so the old answer goes too'
    }
    & $clear; & $mod { Set-Item function:script:Get-TdDevice $script:DeviceWas; Set-Item function:script:Get-TdToken $script:TokenWas; Remove-Item function:script:Invoke-RestMethod }
}
Describe 'Who hears what' {
    It 'keeps older webhook entries as they were, and never sends them declined' {
        $old = [pscustomobject]@{ events = 'started', 'completed' }; Assert-Equal (@('started', 'completed', 'overdue', 'failed', 'accepted', 'declined' | Where-Object { Test-TdHookWants $old $_ }) -join ',') 'started,completed,accepted'
        Assert-Equal (@('started', 'completed', 'overdue', 'failed', 'accepted', 'declined' | Where-Object { Test-TdHookWants ([pscustomobject]@{ events = , 'failed' }) $_ }) -join ',') 'overdue,failed'
    }
    It 'sends the quiet alert only to a place that lists it' {
        foreach ($h in [pscustomobject]@{ events = 'started', 'completed', 'failed' }, [pscustomobject]@{ types = 'started', 'completed', 'overdue', 'failed', 'accepted', 'declined' }) { Assert-Equal (Test-TdHookWants $h quiet) $false }; Assert-Equal (Test-TdHookWants ([pscustomobject]@{ types = , 'quiet' }) quiet) $true
    }
    It 'gives new entries exactly the types they list' {
        foreach ($t in 'started', 'completed', 'overdue', 'failed', 'accepted', 'declined') { Assert-Equal (@('started', 'completed', 'overdue', 'failed', 'accepted', 'declined' | Where-Object { Test-TdHookWants ([pscustomobject]@{ types = , $t }) $_ }) -join ',') $t }
        Assert-Equal (Test-TdHookWants ([pscustomobject]@{ types = @(); events = , 'failed' }) 'failed') $false
    }
}
Describe 'The six messages' {
    $say = { param($Seq, $Text, $Time = '2026-12-19T15:10:00Z') @{ seq = $Seq; type = 'info'; timeUtc = $Time; itemId = ''; status = ''; detail = $Text } }
    $six = [guid]::NewGuid().ToString(); Reset-Fake
    $setup = Ev 1 setup '' '2026-12-19T15:00:00Z'; $setup.about = $about; $start = Ev 9 started '' '2026-12-19T15:30:00Z'; $start.about = @{ email = 'jdoe@x.com' }; $ok = Ev 11 check ok '2026-12-19T15:40:00Z'; $ok.detail = 'Version 4.5'
    [void](Send-Report @($setup, (& $say 2 'Chrome is installing.'), (& $say 3 'Chrome FAILED to install (state 5000, error -2147023293).'), (& $say 4 'Chrome is installing.'), (& $say 5 'Chrome installer ended with code 1603.' '2026-12-19T15:20:00Z'),
        (& $say 6 'Zoom version 6.1 is on the computer.'), (& $say 7 'Health: processor 5%, memory 41% used, 200 GB disk free, network 12.5 Mbps down and 3 Mbps up.'), (& $say 8 'Something else happened.'), $start, (& $say 10 'Last real line.')) $six)
    $rowOpen = Get-Row $six; [void](Send-Report $ok $six); $rowDone = Get-Row $six
    $make = { param($Type, $Details = $true, $Row = $rowDone, $Wording) $i = New-TdMessageInfo -Run $Row -Type $Type -Policy $(if ($Type -in 'accepted', 'declined') { [pscustomobject]($policy + @{} ) }) -RecordId $(if ($Type -in 'accepted', 'declined') { 'TD-202612-0123456789ABCDEF0123' } else { '' }); Get-TdMessage -Run $Row -Type $Type -TimeUtc '2026-12-19T16:00:00Z' -Info $i -Details $Details -Wording $Wording }
    It 'has the shared facts and a link in every one' {
        foreach ($t in 'overdue', 'failed', 'quiet', 'accepted', 'declined') {
            $m = & $make $t; Assert-True ($m.Title -like '?*: LDRY-1') $m.Title; Assert-Equal ($m.Lines -join '|') 'jdoe@x.com|Contoso Book 5, serial SN1, STD'; Assert-Equal @(Get-Lines $m | Where-Object { $_ -like 'Person:*' }).Count 0; Assert-Equal @($m.Groups | Where-Object Title).Count 0 'short lines only'
            Assert-Equal $m.Links['Live'] "https://live.example/live?run=$six"; Assert-Equal $m.Body ''; Assert-Equal @($m.Log).Count 0; Assert-True (($m | ConvertTo-Json -Depth 8) -notmatch '2\.0\.0') 'not the Touchdown version'
        }
    }
    It 'adds what each one needs' {
        $say2 = { param($m) (Get-Lines $m) -join '|' }
        $m = & $make started $true $rowOpen; Assert-Equal ($m.Lines -join '|') 'jdoe@x.com|Contoso Book 5, serial SN1, STD'; Assert-Equal (& $say2 $m) 'Started: Dec 19, 9:00 AM|Windows: 11 Pro 25H2 (26200.1)'
        $m = & $make started $false $rowOpen; Assert-Equal ($m.Lines -join '|') 'jdoe@x.com'; Assert-Equal (& $say2 $m) 'Started: Dec 19, 9:00 AM' 'without the technical parts'
        $early = $rowOpen | Select-Object *; $early.SignedInUtc = ''; $early.User = ''; $early.AboutJson = '{"model":"Virtual Machine","manufacturer":"Contoso","deviceType":"virtual machine"}'
        $m = & $make started $true $early; Assert-Equal $m.Lines[0] 'Contoso Virtual Machine, serial SN1'; Assert-Equal (Get-Line $m 'Person') 'Nobody signed in yet'
        $m = & $make completed; Assert-Equal ($m.Lines -join '|') 'jdoe@x.com|Contoso Book 5, serial SN1, STD'; Assert-Equal (& $say2 $m) 'Apps: 2 of 3 installed, Chrome failed|Do this: Restart the computer. If it fails again, look at the app''s install log.|Took: 1 h 0 min, started 9:00 AM' 'what is wrong comes first'; Assert-Equal "$($m.Title) $($m.Tone)" 'Finished with problems: LDRY-1 warning'; Assert-Equal $m.Links['Live'] "https://live.example/live?run=$six"
        $why = 'Why: Chrome did not install (error 1603), 2 tries'; $do = "Do this: Restart the computer. If it fails again, look at the app's install log."
        Assert-Equal (& $say2 (& $make failed $true $rowOpen)) "$why|Still open: Item A|$do|Apps: 1 of 3 installed"; Assert-Equal (& $make failed $true $rowOpen).Tone 'attention'
        $m = & $make overdue $true $rowOpen; Assert-Equal (& $say2 $m) "$why|Still open: Item A|Do this: It can still finish by itself. If it does not, check it in Intune.|Apps: 1 of 3 installed|So far: 1 h 0 min" 'Chrome is not on the checklist, so nothing waits for it'; Assert-Equal $m.Tone 'warning'
        $gone = $rowOpen | Select-Object *; $gone.LastSeenUtc = '2026-12-19T15:13:00Z'; $m = & $make quiet $true $gone; Assert-Equal $m.Title 'No contact: LDRY-1'
        Assert-Equal (& $say2 $m) 'Last heard: 9:13 AM, 47 min ago|Do this: Check that it is on and has internet. It reports again by itself.|Apps: 1 of 3 installed, Chrome failed, Item A still open'
        $m = & $make declined; Assert-Equal (& $say2 $m) 'Reason: None given|Do this: Talk to the person. The policy comes back at the next sign-in.' 'the wording and the fingerprint are in the record'
        Assert-Equal $m.Links['Record'] 'https://live.example/record/TD-202612-0123456789ABCDEF0123'; Assert-Equal (& $say2 (& $make accepted)) 'Policy: Computer use|Accepted: Dec 19, 9:59 AM'
    }
    It 'leaves the technical parts out for HR, also from their own wording' {
        foreach ($t in 'started', 'completed', 'overdue', 'failed', 'accepted', 'declined') {
            $m = & $make $t $false $rowOpen ([pscustomobject]@{ Title = '{user}'; Body = '{serial} {windows} {model} {deviceType} {error}' }); $m.Notice = ''; $all = $m | ConvertTo-Json -Depth 5
            Assert-True ($all -notmatch 'SN1|26200|Contoso|laptop|1603|200 GB|ABAB|Last real|intune\.microsoft|Scripts|Security|TPM|Chrome|Zoom|2\.0\.0|tries|failed|ProgramData|STD') "$t $all"; Assert-Equal @($m.Log).Count 0; Assert-Equal @($m.Lines)[0] $(if ($t -eq 'completed') { 'jdoe@x.com' } else { 'LDRY-1' }) 'their own title does not name the computer, and it is not used for a setup with problems'
        }
        Assert-Equal (& $make declined $false).Links.Count 1
    }
    It 'shows why a policy was declined only to a place that gets the details' {
        $p = [pscustomobject]($policy + @{}); $p.reason = 'PRIVATE'; $p.timesDeclined = 3; $say = [pscustomobject]@{ Title = ''; Body = 'Why: {reason}' }
        $it, $hr = $true, $false | ForEach-Object { Get-TdMessage -Run $rowDone -Type declined -Detail 'PRIVATE too' -TimeUtc '2026-12-19T16:00:00Z' -Info (New-TdMessageInfo -Run $rowDone -Type declined -Policy $p) -Wording $say -Details $_ }
        Assert-Equal (Get-Line $it 'Reason') 'PRIVATE'; Assert-Equal $it.Body 'Why: PRIVATE'; Assert-Equal (Get-Line $hr 'Times declined') '3'; Assert-Equal $hr.Body 'Why: (ask IT)'; Assert-True (($hr | ConvertTo-Json -Depth 8) -notmatch 'PRIVATE')
        $hr = Get-TdMessage -Run $rowDone -Type declined -Detail 'PRIVATE too' -TimeUtc '2026-12-19T16:00:00Z' -Details $false; Assert-True (($hr | ConvertTo-Json -Depth 8) -notmatch 'PRIVATE') 'also not from an older Touchdown'
    }
    It 'never puts more than 10 fields in a Slack section, for all six' {
        foreach ($t in 'started', 'completed', 'overdue', 'failed', 'accepted', 'declined') { foreach ($row in $rowOpen, $rowDone) {
            $m = & $make $t $true $row; $b = ConvertTo-TdSlackBody $m; $n = 0
            foreach ($s in $b.blocks) { if ($s.Contains('fields')) { Assert-True ($s.fields.Count -ge 1 -and $s.fields.Count -le 10) "$t $($s.fields.Count)"; $n += $s.fields.Count; foreach ($x in $s.fields) { Assert-True ($x.text.Length -le 2000) } } elseif ($s.type -eq 'section') { Assert-True ($s.text.text.Length -le 3000) } }
            Assert-Equal $($n + @(Get-Lines $m).Count) (Get-Rows $m).Count 'none are lost'; Assert-True ($b.blocks.Count -le 50)
        } }
    }
    It 'uses the owner''s wording and fills it safely' {
        $v = @{ user = '{reason} <b>'; reason = 'SECRET' }; Assert-Equal (ConvertTo-TdFilled 'Hi {user}, {nope} {USER}' $v) 'Hi {reason} <b>, {nope} {reason} <b>'; Assert-Equal (ConvertTo-TdFilled "One`r`nTwo {reason}" $v) "One`nTwo SECRET"; Assert-Equal (ConvertTo-TdFilled '$1 {reason}' @{ reason = '$0 $&' }) '$1 $0 $&'
        Reset-Fake; Set-Online '{"messages":{"declined":{"title":"{user} said no","body":"Policy {policy}: {reason}"},"failed":{"title":7,"body":["x"]}}}'
        $w = Get-TdWording declined; $m = & $make declined $true $rowDone $w; Assert-Equal $m.Title 'jdoe@x.com said no'; Assert-Equal $m.Body 'Policy Computer use: none given'
        Assert-True ((& $make failed $true $rowDone (Get-TdWording failed)).Title -ceq 'Setup failed: LDRY-1'); Assert-True ((& $make started $true $rowDone (Get-TdWording started)).Title -ceq 'Autopilot enrollment started: LDRY-1')
        Set-Online '{bad'; Assert-True (-not (Get-TdWording failed 3>$null)) 'a broken checklist must not stop a message'
    }
    It 'sends what was queued, the way Functions hands it over, with the right details' {
        Reset-Fake; Set-Online '{"messages":{"accepted":{"body":"Hello [link](http://evil) <!channel>"}}}'
        & $mod { $script:OldHook = ${function:script:Get-TdWebhook}; function script:Get-TdWebhook { [pscustomobject]@{ name = 'hr'; kind = 'slack'; url = 'https://hooks.slack.com/services/T0/B0/s'; types = 'accepted', 'declined'; details = $false }; [pscustomobject]@{ name = 'it'; kind = 'teams'; url = 'https://contoso.webhook.office.com/t'; types = , 'accepted' } } }
        [void](Send-Report @($start, (New-Answer 10 accepted $policy)) ([guid]::NewGuid().ToString()))
        $q = @((Get-Sent) | Where-Object Queue -eq 'touchdown-notify'); Assert-Equal (($q | ForEach-Object { $_.Message.Webhook }) -join ',') 'hr,it'
        foreach ($i in $q) { Assert-Equal (Send-TdNotification ($i.Message | ConvertTo-Json -Depth 6 | ConvertFrom-Json -AsHashtable)) $true }
        $web = @(& $mod { $script:Web.ToArray() } | Where-Object Uri -match '^https://(hooks\.slack\.com|contoso\.webhook)'); Assert-Equal $web.Count 2
        $s = [Text.Encoding]::UTF8.GetString($web[0].Body); $tm = [Text.Encoding]::UTF8.GetString($web[1].Body); Assert-True ($s -notmatch 'SN1' -and $s -match '/record/TD-202612-'); Assert-True ($tm -match 'SN1' -and $tm -match 'Action.OpenUrl'); Assert-True ($tm -notmatch '[^\\]\[link'); Assert-True ($s -notmatch 'mrkdwn[^}]*<!channel')
        & $mod { Set-Item function:script:Get-TdWebhook $script:OldHook }
    }
    It 'sends email from the one mailbox, with the relay''s own identity, and makes device text safe' {
        Reset-Fake; & $mod { $script:Web.Clear(); $script:Tokens['https://graph.microsoft.com'] = @{ Token = 'T1'; Expires = [DateTimeOffset]::UtcNow.AddHours(1) }; $script:OldHook = ${function:script:Get-TdWebhook}; function script:Get-TdWebhook { ConvertFrom-TdWebhookList '[{"name":"mail","kind":"email","from":"touchdown@x.com","to":["it@x.com","desk@x.com"],"types":["accepted"]}]' } }
        $item = @{ Webhook = 'mail'; Type = 'accepted'; Detail = '<img src=x>'; TimeUtc = '2026-12-19T16:00:00Z'; Run = @{ PartitionKey = 'd'; RowKey = 'r'; DeviceName = 'PC<b>'; Serial = 'S'; User = 'u'; OsBuild = '1'; AppVersion = '1'; State = 'completed'; StartedUtc = '2026-12-19T15:00:00Z'; ChecksJson = '[]'; LogJson = '[]' } }
        try {
        Assert-Equal (Send-TdNotification $item) $true; $w = @(& $mod { $script:Web.ToArray() })[-1]
        Assert-Equal $w.Uri 'https://graph.microsoft.com/v1.0/users/touchdown%40x.com/sendMail'; Assert-Equal $w.Headers.Authorization 'Bearer T1'; Assert-Equal $w.Method 'Post'
        $b = [Text.Encoding]::UTF8.GetString($w.Body) | ConvertFrom-Json; Assert-Equal (@($b.message.toRecipients | ForEach-Object { $_.emailAddress.address }) -join ',') 'it@x.com,desk@x.com'
        Assert-True ($b.message.subject -ceq 'PC<b>: Policy accepted') $b.message.subject; Assert-True ($b.message.body.content -notmatch 'PC<b>|<img' -and $b.message.body.content -match 'PC&lt;b&gt;')
        } finally { & $mod { Set-Item function:script:Get-TdWebhook $script:OldHook; $script:Tokens.Remove('https://graph.microsoft.com') } }
    }
    It 'mentions people in Teams by their email address, and nobody else' {
        $m = [pscustomobject]@{ Title = 'T'; Tone = 'good'; Groups = @([pscustomobject]@{ Title = 'G'; Rows = [ordered]@{ a = 'b' } }) }
        $c = (ConvertTo-TdTeamsBody $m @('sam.lee@x.com', '<at>all</at>', '', 'sam.lee@x.com') | ConvertTo-Json -Depth 20 | ConvertFrom-Json).attachments[0].content
        Assert-Equal @($c.msteams.entities).Count 1; Assert-Equal $c.msteams.entities[0].mentioned.id 'sam.lee@x.com'
        Assert-Equal $c.body[-1].text '<at>sam lee</at>'; Assert-Equal $c.msteams.entities[0].text $c.body[-1].text
        foreach ($none in $null, @(), @('')) { $c = (ConvertTo-TdTeamsBody $m $none).attachments[0].content; Assert-True (-not $c.Contains('msteams')); Assert-Equal @($c.body).Count 2 }
    }
    It 'sends Teams the same kind of card as the tools that do make a phone buzz' {
        $m = [pscustomobject]@{ Title = 'T'; Tone = 'good'; Groups = @([pscustomobject]@{ Title = 'G'; Rows = [ordered]@{ a = 'b' } }) }
        $j = ConvertTo-TdTeamsBody $m | ConvertTo-Json -Depth 20 -Compress; $c = ($j | ConvertFrom-Json).attachments[0].content
        Assert-True ($j.Contains('"contentType":"application/vnd.microsoft.card.adaptive","contentUrl":null,"content":{')) $j
        Assert-Equal $c.version '1.2'; Assert-Equal $c.body[0].size 'Large'; Assert-Equal $c.body[0].weight 'Bolder'
        Assert-True (-not $j.Contains('"msteams"')) 'nobody to mention'; Assert-Equal @($c.body).Count 2
    }
    It 'sends the test and the mention through the saved link' {
        Reset-Fake
        try {
            & $mod { $script:Web.Clear(); $script:OldHook = ${function:script:Get-TdWebhook}; function script:Get-TdWebhook { ConvertFrom-TdWebhookList '[{"name":"t","kind":"teams","url":"https://contoso.webhook.office.com/x","mention":["sam@x.com"],"types":["started"]}]' } }
            Assert-Equal (Send-TdNotification @{ Webhook = 't'; Type = 'test' }) $true; $w = @(& $mod { $script:Web.ToArray() })[-1]
            $c = ([Text.Encoding]::UTF8.GetString($w.Body) | ConvertFrom-Json).attachments[0].content
            Assert-Equal $w.Uri 'https://contoso.webhook.office.com/x'; Assert-True ($c.body[0].text -match 'alerts are working'); Assert-Equal $c.msteams.entities[0].mentioned.id 'sam@x.com'
        } finally { & $mod { Set-Item function:script:Get-TdWebhook $script:OldHook } }
    }
    It 'sends a past alert again, with the real details, only to the place that was named' {
        Reset-Fake; $id = [guid]::NewGuid().ToString()
        [void](Send-Report @((Ev 1 setup), (Ev 2 started '' '2026-12-19T15:30:00Z'), (Ev 3 check ok), (Ev 4 completed '' '2026-12-19T16:00:00Z'), (Ev 5 done '' '2026-12-19T16:00:00Z')) $id)
        $first = @((Get-Sent) | Where-Object Queue -eq 'touchdown-notify' | ForEach-Object Message); $row = Get-Row $id
        $again = { param($Type, $Place = 't', $Run = $id) @{ Webhook = $Place; Type = $Type; Again = @{ DeviceId = $row.PartitionKey; RunId = $Run } } }
        $web = { , @(& $mod { $script:Web.ToArray() } | Where-Object { $_.Uri -like 'https://contoso.webhook.office.com/*' }) }
        try {
            # Neither place asked for these types. The administrator named one, and that is enough.
            & $mod { $script:HookCache = @{ List = @() }; $script:OldHook = ${function:script:Get-TdWebhook}; function script:Get-TdWebhook { ConvertFrom-TdWebhookList '[{"name":"t","kind":"teams","url":"https://contoso.webhook.office.com/t","types":["failed"]},{"name":"u","kind":"teams","url":"https://contoso.webhook.office.com/u","types":["failed"]}]' } }
            foreach ($type in 'started', 'completed') {
                & $mod { $script:Web.Clear() }
                Assert-Equal (Send-TdNotification (& $again $type)) $true $type; $w = & $web; Assert-Equal $w.Count 1 $type; Assert-Equal $w[0].Uri 'https://contoso.webhook.office.com/t'
                $c = ([Text.Encoding]::UTF8.GetString($w[0].Body) | ConvertFrom-Json).attachments[0].content; $parts = { param($Card) @($Card.body | Where-Object { $_.text -like '`*`**' } | ForEach-Object text) }; $rows = @(& $parts $c)
                Assert-True ($c.body[0].text -like '*: LDRY-1') $c.body[0].text; Assert-Equal $c.body[1].text 'jdoe@x.com'
                Assert-Equal "$($c.body[-1].size): $($c.body[-1].text)" 'Small: Sent again by an admin.'
                # Everything above the note is what the first message said.
                $q = @($first | Where-Object Type -eq $type)[0]; $was = (Get-TdMessage -Run $q.Run -Type $type -Detail $q.Detail -TimeUtc $q.TimeUtc -Info $q.Info)
                $old = (ConvertTo-TdTeamsBody $was).attachments[0].content; Assert-True ($rows.Count -ge 1 -or $type -eq 'started') "$type has $($rows.Count) rows"; Assert-Equal (@($c.body | Where-Object type -eq 'Container') | ConvertTo-Json -Depth 20) (@($old.body | Where-Object type -eq 'Container') | ConvertTo-Json -Depth 20) "$type parts"; Assert-Equal ($rows -join '|') (@(& $parts $old) -join '|') $type; Assert-Equal (@($c.body | Where-Object type -eq 'TextBlock' | Select-Object -SkipLast 1 | ForEach-Object text) -join '|') (@($old.body | Where-Object type -eq 'TextBlock' | ForEach-Object text) -join '|') $type
            }
            Assert-True ($null -eq (& $mod { $script:HookCache })) 'the list of places is read again'
            $path = $env:PSModulePath; $env:PSModulePath = "$root\Relay\Modules;$path"; try { & "$root\Relay\Notify\run.ps1" -Item (& $again completed) } finally { $env:PSModulePath = $path }; Assert-Equal (& $web).Count 2; Assert-Equal (Get-Sent).Count 0 'no history for an alert that is sent again'
        } finally { & $mod { Set-Item function:script:Get-TdWebhook $script:OldHook } }
    }
    It 'sends nothing again for an unknown run, a type that is not allowed, or a place that does not exist' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); [void](Send-Report @((Ev 1 started), (Ev 2 completed), (Ev 3 done)) $id); [void](Get-Sent); $device = (Get-Row $id).PartitionKey
        try {
            & $mod { $script:Web.Clear(); $script:OldHook = ${function:script:Get-TdWebhook}; function script:Get-TdWebhook { ConvertFrom-TdWebhookList '[{"name":"t","kind":"teams","url":"https://contoso.webhook.office.com/t","types":["completed","failed"]}]' } }
            foreach ($x in @('t', 'completed', 'nope', '*was not found*'), @('t', 'completed', '', '*was not found*'), @('t', 'failed', $id, '*Only started and completed*'), @('t', 'test', $id, '*Only started and completed*'), @('gone', 'completed', $id, '*no longer exists*'), @('', 'completed', $id, '*needs the name*')) {
                $said = @(Send-TdNotification @{ Webhook = $x[0]; Type = $x[1]; Again = @{ DeviceId = $device; RunId = $x[2] } } 3>&1); $why = $x -join ' '
                Assert-Equal $said.Count 2 $why; Assert-True ("$($said[0])" -like $x[3]) "$why > $($said[0])"; Assert-True ($said[1] -is [bool] -and -not $said[1]) $why
            }
            Assert-Equal (& $mod { $script:Web.Count }) 0; Assert-Equal (Get-Sent).Count 0
        } finally { & $mod { Set-Item function:script:Get-TdWebhook $script:OldHook } }
    }
    It 'asks the relay to send an alert again the same way as the test' {
        . "$root\Azure\Touchdown.Alerts.ps1"; $asked = [Collections.Generic.List[object]]::new()
        function Invoke-Arm { param($Method, $Path, $Body) $asked.Add([pscustomobject]@{ To = "$Method $Path"; Message = $Body.input | ConvertFrom-Json }) }
        $relay = [pscustomobject]@{ Id = '/relay' }
        Send-TdTestAlert $relay t; Send-TdAlertAgain -Relay $relay -Name t -DeviceId d -RunId r; Send-TdAlertAgain -Relay $relay -Name t -DeviceId d -RunId r -Type started
        Assert-Equal $asked.Count 3; Assert-Equal @($asked.To | Select-Object -Unique).Count 1 'the same address'
        Assert-Equal (@($asked[1, 2].Message | ForEach-Object { "$($_.Webhook) $($_.Type) $($_.Again.DeviceId) $($_.Again.RunId)" }) -join ',') 't completed d r,t started d r'
        Assert-Throws { Send-TdAlertAgain -Relay $relay -Name t -DeviceId d -RunId r -Type failed }; Assert-Equal $asked.Count 3
    }
    It 'names a place, and keeps the other places alerts go' {
        . "$root\Azure\Touchdown.Alerts.ps1"
        Assert-Equal (New-TdAlertName teams 'IT & Ops - Touchdown!') 'teams-it-ops-touchdown'
        $all = Join-TdAlert @([pscustomobject]@{ name = 'a'; url = 'keep' }, [pscustomobject]@{ name = 'b'; kind = 'old' }) ([ordered]@{ name = 'b'; kind = 'teams' }); Assert-Equal (@($all | ForEach-Object { "$($_.name)$($_.kind)$($_.url)" }) -join ',') 'akeep,bteams'; Assert-Equal @(Join-TdAlert @() ([ordered]@{ name = 'b' })).Count 1
    }
    It 'only takes an email entry with real addresses' {
        $n = { param($j) @(& $mod { param($j) ConvertFrom-TdWebhookList $j } $j).Count }
        Assert-Equal (& $n '[{"name":"m","kind":"email","from":"a@x.com","to":["b@x.com"]}]') 1; Assert-Equal (& $n '[{"name":"m","kind":"email","from":"a@x.com","to":"b@x.com"}]') 1
        foreach ($bad in '"from":"a@x.com"', '"from":"a@x.com","to":[]', '"from":"a@x.com","to":["b@x.com","nope"]', '"from":"../me","to":["b@x.com"]', '"to":["b@x.com"]') { Assert-Equal (& $n "[{`"name`":`"m`",`"kind`":`"email`",$bad}]") 0 $bad }
    }
    It 'still sends a message that was queued by the version before' {
        $old = @{ Webhook = 'it'; Type = 'completed'; Detail = ''; TimeUtc = '2026-12-19T16:00:00Z'; Run = @{ PartitionKey = 'd'; RowKey = 'r'; DeviceName = 'PC'; Serial = 'S'; User = 'u'; OsBuild = '1'; AppVersion = '1'; State = 'completed'; StartedUtc = '2026-12-19T15:00:00Z'; ChecksJson = '[]'; LogJson = '[]' } }
        & $mod { $script:OldHook = ${function:script:Get-TdWebhook}; function script:Get-TdWebhook { [pscustomobject]@{ name = 'it'; kind = 'teams'; url = 'https://contoso.webhook.office.com/t'; events = , 'completed' } } }
        Assert-Equal (Send-TdNotification $old) $true; & $mod { Set-Item function:script:Get-TdWebhook $script:OldHook }
    }
    It 'shows the checks as they were at that moment, also when the message goes out late' {
        $two = @{ items = @(@{ id = 'a'; name = 'Item A'; required = $true }, @{ id = 'b'; name = 'Item B'; required = $true }) }; $b = { param($Seq, $Status) $e = Ev $Seq check $Status; $e.itemId = 'b'; $e }
        $alert = { param($Type) $q = @((Get-Sent) | Where-Object { $_.Queue -eq 'touchdown-notify' -and $_.Message.Type -eq $Type })[0].Message; (Get-TdMessage -Run $q.Run -Type $Type -TimeUtc $q.TimeUtc -Info $q.Info) }
        Reset-Fake; [void](Send-Report @((Ev 1 started), (Ev 2 check ok), (Ev 3 overdue), (& $b 4 ok)) ([guid]::NewGuid().ToString()) $two)
        $m = & $alert overdue; Assert-Equal (Get-Line $m 'Apps') '1 of 2 installed'; Assert-Equal (Get-Line $m 'Still open') 'Item B'
        Reset-Fake; [void](Send-Report @((Ev 1 started), (& $b 2 late), (Ev 3 check ok), (Ev 4 overdue), (Ev 5 check waiting), (& $b 6 ok), (Ev 7 completed), (Ev 8 done)) ([guid]::NewGuid().ToString()) $two)
        $q = Get-Sent; $i = @($q | Where-Object { $_.Message.Type -eq 'overdue' })[0].Message.Info; Assert-Equal ($i.checks.status -join ',') 'ok,late'; $i = @($q | Where-Object { $_.Message.Type -eq 'completed' })[0].Message.Info; Assert-Equal ($i.checks.status -join ',') 'waiting,ok'
    }
    It 'gets the checks right when the older lines are no longer kept' {
        $two = @{ items = @(@{ id = 'a'; name = 'Item A'; required = $true }, @{ id = 'b'; name = 'Item B'; required = $true }, @{ id = 'c'; name = 'Item C'; required = $true }) }; $x = { param($Id, $Seq, $Status) $e = Ev $Seq check $Status; $e.itemId = $Id; $e }
        Reset-Fake; $id = [guid]::NewGuid().ToString(); [void](Send-Report @((Ev 1 started), (& $x a 2 ok), (& $x b 3 ok)) $id $two)
        foreach ($n in 0..41) { [void](Send-Report @(1..25 | ForEach-Object { Ev ($n * 25 + $_ + 3) info }) $id $two) }; [void](Get-Sent)
        [void](Send-Report @((Ev 1054 overdue), (& $x b 1055 waiting), (& $x c 1056 ok)) $id $two); Assert-True ((Get-Row $id).LogJson -notmatch '"seq":2,') 'the old lines are gone'
        $i = @((Get-Sent) | Where-Object { $_.Message.Type -eq 'overdue' })[0].Message.Info; Assert-Equal ($i.checks.status -join ',') 'ok,ok,waiting'
    }
    It 'reads error codes the way people look them up' { Assert-Equal (Get-TdErrorCode 'X FAILED to install (state 5000, error -2016345060).') '0x87D1041C'; Assert-Equal (Get-TdErrorCode 'error 2147942512') '0x80070070'; Assert-Equal (Get-TdErrorCode 'X FAILED to download (ErrorDownloading).') 'ErrorDownloading'; Assert-Equal (Get-TdErrorCode 'code 0.') '' }
}
Describe 'How an alert is laid out' {
    & $mod { $script:HookBefore = ${function:script:Get-TdWebhook}; function script:Get-TdWebhook { [pscustomobject]@{ name = 'all'; kind = 'teams'; types = 'started', 'completed', 'overdue', 'failed', 'accepted', 'declined' } } }
    $say = { param($Seq, $Text, $Time = '2026-12-19T15:10:00Z') @{ seq = $Seq; type = 'info'; timeUtc = $Time; itemId = ''; status = ''; detail = "$Text (Log: C:\ProgramData\Example (1).log)" } }
    $five = @{ items = @('Company Portal', 'Google Chrome', 'Open Company Portal' | ForEach-Object { @{ id = $_.ToLower().Replace(' ', '-'); name = $_; required = $true } }) }
    $is = { param($Seq, $Id, $Status = 'ok', $Time = '2026-12-19T15:03:00Z') @{ seq = $Seq; type = 'check'; timeUtc = $Time; itemId = $Id; status = $Status; detail = 'Version 9.9' } }
    # Sends these events as one run and gives back what the relay queued for one kind of alert.
    $queued = { param($Events, $Type = 'completed', $More = $five) Reset-Fake; [void](Get-Sent); $script:Id = [guid]::NewGuid().ToString(); [void](Send-Report $Events $script:Id $More); @((Get-Sent) | Where-Object { $_.Queue -eq 'touchdown-notify' -and $_.Message.Type -eq $Type })[0].Message | ConvertTo-Json -Depth 8 | ConvertFrom-Json -DateKind String }
    $made = { param($Q, $Details = $true) Get-TdMessage -Run $Q.Run -Type $Q.Type -Detail $Q.Detail -TimeUtc $Q.TimeUtc -Info $Q.Info -Details $Details }
    $texts = { param($Texts, $Type = 'completed') $n = 1; $e = @(Ev 1 started '' '2026-12-19T15:00:00Z'); foreach ($x in $Texts) { $n++; $e += & $say $n $x }; if ($Type -eq 'completed') { $n++; $e += Ev $n completed }; $n++; & $made (& $queued ($e + (Ev $n $(if ($Type -eq 'completed') { 'done' } else { $Type }))) $Type) }
    $setup = Ev 1 setup '' '2026-12-19T15:00:00Z'; $setup.about = $about + @{}; $setup.about.windows = 'Windows 11 Pro 26H2'; $setup.about.build = '26300.10251'
    $whole = @($setup, (& $say 2 'Security chip (TPM): version 2.0, on.'), (& $say 3 'Secure Boot is on.'), (& $say 4 'Disk encryption (BitLocker): encrypting now.'), (& $say 5 'Company Portal (whole computer) version 11.2 is on the computer.'),
        (& $say 6 "Script 'Map drives' finished: Success."), (& $say 7 "Script 'Set wallpaper' finished: Success."), (& $is 8 'company-portal'), (& $is 9 'google-chrome'), (& $is 10 'open-company-portal'), (Ev 11 completed '' '2026-12-19T15:03:00Z'))
    $answer = New-Answer 12 accepted $policy; $late = Ev 13 done '' '2026-12-19T19:30:00Z'; $all = $whole + $answer + $late
    It 'has the approved groups, rows and order when a computer is finished, also when the window is closed hours later' {
        $m = & $made (& $queued $all); Assert-Equal $m.Title 'Ready to work: LDRY-1'; Assert-Equal ($m.Lines -join '|') 'jdoe@x.com|Contoso Book 5, serial SN1, STD'
        $record = (Get-Row $script:Id).RecordId; Assert-True ($record -like 'TD-202612-*')
        Assert-Equal ((Get-Lines $m) -join "`n") (@('Took: 3 min, started 9:00 AM', 'Apps: 3 of 3 installed', 'Scripts: 2 of 2', 'Security: TPM and Secure Boot on, BitLocker encrypting', 'Policy: Accepted by jdoe, 10:00 AM') -join "`n")
        Assert-Equal @($m.Groups | Where-Object Title).Count 0; Assert-Equal ($m.Groups.Key -join ',') 'overview,applications,scripts,security,policy'; Assert-Equal @($m.Log).Count 0
        Assert-Equal ($m.Links.Keys -join ',') 'Live,Intune,Record'; Assert-Equal $m.Links['Record'] "https://live.example/record/$record"
    }
    It 'says how many went well, and names what did not' {
        $m = & $texts @('Zoom is installing.', 'Zoom installer ended with code 1603.', 'Slack finished installing.', "Script 'A' finished: Failed.", "Script 'B' finished: Success.", "Script 'C' started.", 'Secure Boot is OFF.', 'Security chip (TPM): version 2.0, on.')
        Assert-Equal (Get-Line $m 'Apps') '1 of 5 installed, Zoom failed, Company Portal, Google Chrome and 1 more still open'; Assert-Equal (Get-Line $m 'Scripts') '1 of 3, A failed, C still running'; Assert-Equal (Get-Line $m 'Security') 'Secure Boot off, TPM on'
        Assert-Equal ($m.Groups.Key -join ',') 'attention,attention,attention,attention,overview' 'first, and a place cannot leave out what went wrong'
        $m = & $texts @(1..12 | ForEach-Object { "Script 'S$_' finished: Failed." }); Assert-Equal (Get-Line $m 'Scripts') '0 of 12, S1, S2 and 10 more failed'
        $m = & $texts @('Zoom is installing.', 'Zoom installer ended with code 1603.', 'Zoom is installing.', 'Zoom finished installing.'); Assert-True ((Get-Line $m 'Apps') -notmatch 'failed') 'it worked in the end'
    }
    It 'draws each part as one line in Teams, Slack and email' {
        $m = & $made (& $queued $all); $lines = Get-Lines $m; $c = (ConvertTo-TdTeamsBody $m).attachments[0].content; $said = @($c.body | Where-Object { $_.text -like '`*`**' } | ForEach-Object text)
        Assert-Equal (($said -replace '\*\*') -join '|') ($lines -join '|'); Assert-Equal $said[0] '**Took:** 3 min, started 9:00 AM'; Assert-Equal @($c.body | Where-Object type -eq 'Container').Count 0
        Assert-Equal @((ConvertTo-TdSlackBody $m).blocks | Where-Object { $_.type -eq 'section' })[1].text.text ($lines -join "`n")
        $mail = [Net.WebUtility]::HtmlDecode((ConvertTo-TdEmailBody $m @('it@x.com')).message.body.content) -replace '</?b>'; foreach ($l in $lines) { Assert-True ($mail.Contains(">$l</p>")) $l }
    }
    It 'says who it is once, also when a place leaves out the policy' {
        $m = & $made (& $queued $all); $m = & $mod { param($m) Hide-TdGroup $m @('policy', 'timing') } $m; Assert-Equal ($m.Lines -join '|') 'jdoe@x.com|Contoso Book 5, serial SN1, STD'; Assert-True (-not (Get-Line $m 'Policy'))
        $m = & $made (& $queued ($whole + $late)); $m = & $mod { param($m) Hide-TdGroup $m @('policy') } $m; Assert-Equal ($m.Lines -join '|') 'jdoe@x.com|Contoso Book 5, serial SN1, STD' 'and not twice'
    }
    It 'uses the time of the message when the run has no finish time' {
        $q = & $queued $all; $q.Run.FinishedUtc = ''; $m = & $made $q; Assert-Equal (Get-Line $m 'Took') '4 h 30 min, started 9:00 AM'
    }
    It 'keeps apps, steps after sign-in and security tools apart' {
        $mix = @{ items = @(@{ id = 'teams'; name = 'Microsoft Teams'; required = $true; setup = $true }, @{ id = 'late-app'; name = 'Big App'; required = $true; setup = $false }, @{ id = 'company-portal'; name = 'Company Portal'; required = $true; setup = $false }, @{ id = 'onedrive'; name = 'OneDrive'; required = $true; setup = $false }
            @{ id = 'edr'; name = 'Security protection'; required = $true; setup = $true }, @{ id = 'agent'; name = 'Agent X'; required = $false; setup = $true; group = 'security' }, @{ id = 'odd'; name = 'Odd'; required = $false; setup = $true; group = '<b>' }) }
        $c = { param($Seq, $Id, $Detail = '', $Status = 'ok') $e = Ev $Seq check $Status '2026-12-19T15:10:00Z'; $e.itemId = $Id; $e.detail = $Detail; $e }
        $e = @((Ev 1 started), (& $say 2 'Company Portal version 11.2 is on the computer.'), (& $c 3 teams 'Version 26.1'), (& $c 4 'late-app' 'Version 3'), (& $c 5 'company-portal'), (& $c 6 onedrive 'Signed in, Desktop, Documents and Pictures backed up, syncing.'), (& $c 7 edr), (& $c 8 agent), (Ev 9 completed), (Ev 10 done))
        $parts = 'Do this: Restart the computer, then check it in Intune.|Took: 5 min, started 9:00 AM|After sign-in: 2 of 2 done|Security: Security protection and Agent X in place'
        $q = & $queued $e completed $mix; Assert-Equal ((@(Get-Lines (& $made $q)) | Select-Object -Skip 1) -join '|') $parts
        $part = { param($m) @(Get-Lines $m | Where-Object { $_ -match '^(Apps|After sign-in|Security): ' }) -join '|' }
        $e = @($e[0..7]) + (Ev 9 failed); $q = & $queued $e failed $mix; Assert-Equal (& $part (& $made $q)) 'Apps: 3 of 4 installed' 'only what is not complete'
        $m = & $made $q $false; Assert-Equal (& $part $m) 'Apps: 4 of 5 installed' 'no security part without details'; Assert-True (($m | ConvertTo-Json -Depth 8) -notmatch '26\.1|11\.2')
        $e = @((Ev 1 started '' '2026-12-19T15:00:00Z'), (& $c 2 teams 'Version 26.1'), (& $c 3 'late-app' 'Not installed yet.' late), (& $c 4 onedrive 'OneDrive is running but nobody is signed in.' late), (& $c 5 'company-portal'), (& $c 6 edr), (Ev 7 overdue '' '2026-12-19T15:30:00Z'))
        $m = & $made (& $queued $e overdue $mix); Assert-Equal (Get-Line $m 'Do this') 'Ask the person to sign in to OneDrive. If the rest does not finish by itself, check it in Intune.'; Assert-Equal (Get-Line $m 'Still open') 'Big App and OneDrive sign-in'
        Assert-Equal (Get-Line $m 'Apps') '1 of 3 installed'; Assert-Equal (Get-Line $m 'So far') '30 min'
        $e[3].detail = 'OneDrive is signed in but not syncing yet. It has stopped.'; $m = & $made (& $queued $e overdue $mix); Assert-Equal (Get-Line $m 'Still open') 'Big App and OneDrive (signed in but not syncing yet)'; Assert-True ((Get-Line $m 'Do this') -like 'Ask the person to finish OneDrive. *')
    }
    It 'shows every line in Teams, Slack and email, for every kind of alert' {
        foreach ($type in 'overdue', 'failed', 'quiet', 'accepted', 'declined') {
            $no2 = New-Answer 12 declined $policy; $bad = @($whole | Select-Object -SkipLast 2) + (& $say 11 'Notepad++ installer ended with code 1603.')
            $m = & $made $(switch ($type) { 'declined' { & $queued ($whole + $no2) $_ } 'quiet' { $q = & $queued $bad started; $q.Run = Get-Row $script:Id; $q.Info = New-TdMessageInfo -Run $q.Run -Type quiet; $q.Type = 'quiet'; $q } { $_ -in 'overdue', 'failed' } { & $queued ($bad + (Ev 12 $_)) $_ } default { & $queued $all $_ } }); $m.Note = 'A small note'
            $lines = Get-Lines $m; Assert-True ($lines.Count -ge $(if ($type -in 'overdue', 'failed') { 4 } else { 2 })) "$type has $($lines.Count) lines"
            $teams = (ConvertTo-TdTeamsBody $m | ConvertTo-Json -Depth 20 | ConvertFrom-Json).attachments[0].content; $flat = @($teams.body | Where-Object { $_.text -match '^\*\*.+?:\*\* ' })
            Assert-Equal (($flat.text -replace '^\*\*(.+?):\*\*', '$1:' -replace '\\(.)', '$1') -join '|') ($lines -join '|') $type; Assert-Equal "$($flat[0].spacing) $($flat[1].spacing)" 'Medium Small'
            Assert-Equal "$($teams.version) $($teams.body[0].size) $($teams.body[0].weight) $($teams.body[0].color)" "1.2 Large Bolder $($m.Tone)"; Assert-Equal @($teams.body | Where-Object type -ne 'TextBlock').Count 0 'one look for all of them'
            $slack = ConvertTo-TdSlackBody $m | ConvertTo-Json -Depth 20 | ConvertFrom-Json; Assert-Equal @($slack.blocks | Where-Object type -eq 'section')[1].text.text ($lines -join "`n") $type; Assert-True (@($slack.blocks | Where-Object type -eq 'context')[0].elements[0].text -eq 'A small note')
            $mail = [Net.WebUtility]::HtmlDecode((ConvertTo-TdEmailBody $m @('it@x.com')).message.body.content) -replace '</?b>'; foreach ($l in @($m.Lines) + $lines) { Assert-True ($mail.Contains(">$l</p>")) "$type email $l" }
            Assert-Equal $teams.body[-1].text 'A small note'; Assert-True ($mail.Contains('A small note'))
        }
    }
    It 'shows every fact of "Autopilot enrollment started" in Teams, Slack and email' {
        $m = & $made (& $queued $all started); $facts = @($m.Groups | ForEach-Object { $_.Rows.Values }); Assert-Equal $facts.Count 2
        $teams = ConvertTo-TdTeamsBody $m | ConvertTo-Json -Depth 20; $slack = ConvertTo-TdSlackBody $m | ConvertTo-Json -Depth 20 | ConvertFrom-Json | ForEach-Object { $_.blocks | ConvertTo-Json -Depth 20 }; $mail = [Net.WebUtility]::HtmlDecode((ConvertTo-TdEmailBody $m @('it@x.com')).message.body.content)
        foreach ($f in @($m.Lines) + $facts) { Assert-True ($teams.Contains($f)) "Teams $f"; Assert-True ($slack.Contains($f)) "Slack $f"; Assert-True ($mail.Contains($f)) "email $f" }
    }
    It 'puts what went wrong first, with the reason' {
        $m = & $texts @('Notepad++ is installing.', 'Notepad++ installer ended with code 1603.', 'Zoom finished installing.', 'Secure Boot is OFF.') failed; $l = Get-Lines $m
        Assert-True ($l[0] -ceq 'Why: Notepad++ did not install (error 1603)') $l[0]; Assert-Equal (($l -replace ':.*') -join ',') 'Why,Still open,Do this,Apps,Security'
        Assert-Equal (Get-Line $m 'Security') 'Secure Boot off'; Assert-Equal @($m.Groups | Where-Object { $_.Key -eq 'attention' -and ($_.Rows.Contains('Why') -or $_.Rows.Contains('Security')) }).Count 2 'a place cannot leave these out'
        $m = & $texts @('Secure Boot is on.') overdue; Assert-True (-not (Get-Line $m 'Security')) 'only what is wrong'; Assert-Equal (Get-Line $m 'Do this') 'It can still finish by itself. If it does not, check it in Intune.'
        foreach ($x in @('took too long to install, so Intune stopped it.', ': it took too long, so Intune stopped it'), @('FAILED to download (ErrorDownloading).', ': the download did not work (error ErrorDownloading)'), @('FAILED to unpack.', ': the download could not be unpacked'), @('FAILED to install.', ''), @('installer ended with code 77.', ' (error 77)'), @('installer ended with code 1618.', ': another install was already running (error 1618)')) { Assert-Equal (Get-Line (& $texts @("Zoom $($x[0])") failed) 'Why') "Zoom did not install$($x[1])" }
        Assert-Equal (Get-Line (& $texts @('Zoom FAILED to install.') failed) 'Do this') 'Restart the computer, then check the app in Intune.'
    }
    It 'says in plain words how each check is doing' {
        $e = @((Ev 1 started), (& $is 2 'company-portal'), (& $is 3 'google-chrome' late), (& $say 4 'Google Chrome FAILED to install.'), (& $is 5 'open-company-portal' late), (Ev 6 overdue)); $e[4].detail = 'Installed but not running.'; $m = & $made (& $queued $e overdue)
        Assert-Equal (Get-Line $m 'Why') 'Google Chrome did not install'; Assert-Equal (Get-Line $m 'Still open') 'Open Company Portal (installed but not running)'; Assert-Equal (Get-Line $m 'Apps') '1 of 3 installed'
        $hr = & $made (& $queued $e overdue) $false; Assert-True (-not (Get-Line $hr 'Why')); Assert-Equal (Get-Line $hr 'Still open') 'Google Chrome and Open Company Portal'; Assert-Equal (Get-Line $hr 'Do this') 'Ask IT for the reason.'
    }
    It 'names the computer when the owner''s own title does not' {
        $q = & $queued $all; $own = { param($Title) Get-TdMessage -Run $q.Run -Type completed -TimeUtc $q.TimeUtc -Info $q.Info -Wording ([pscustomobject]@{ Title = $Title; Body = '' }) }
        Assert-Equal (& $own 'All done').Lines[0] 'LDRY-1'; Assert-Equal (& $own '{device} is done').Lines[0] 'jdoe@x.com'
    }
    It 'leaves out an app that only repeats a check, and counts the others' {
        $m = & $texts @('company portal (whole computer) version 11.2 is on the computer.', 'Google Chrome version 1.2 is on the computer.', 'Zoom (64-bit) version 6.1 is on the computer.', 'Slack finished installing.') failed
        Assert-Equal (Get-Line $m 'Apps') '2 of 5 installed' 'three checks, Slack and Zoom'
    }
    It 'keeps a long list short, and counts the rest' {
        $m = & $texts @(1..20 | ForEach-Object { "App $("$_".PadLeft(2, '0')) version 1.$_ is on the computer." }) failed; Assert-Equal (Get-Line $m 'Apps') '20 of 23 installed'; Assert-Equal (Get-Line $m 'Still open') 'Company Portal, Google Chrome and 1 more'
        $m = & $texts @(1..5 | ForEach-Object { "App $_ FAILED to install." }) failed; Assert-Equal (Get-Line $m 'Why') 'App 5 did not install. App 4 did not install. App 3 did not install. And 2 more'; Assert-Equal (Get-Line $m 'Apps') '0 of 8 installed'
    }
    It 'counts one normal install as one try, and a real second one as two' {
        $one = 'Wazuh Agent is installing.', 'Wazuh Agent has downloaded (6.9 MB).', 'Wazuh Agent is installing.', 'Wazuh Agent installer ended with code 0.', 'Wazuh Agent finished installing.'
        $bad = 'Wazuh Agent is installing.', 'Wazuh Agent is installing.', 'Wazuh Agent installer ended with code 1603.', 'Wazuh Agent FAILED to install.'
        $why = 'Wazuh Agent did not install (error 1603)'; Assert-Equal (Get-Line (& $texts $bad failed) 'Why') $why; Assert-Equal (Get-Line (& $texts ($bad + $bad) failed) 'Why') "$why, 2 tries"
        foreach ($good2 in $one, ($bad + $one)) { $m = & $texts $good2 failed; Assert-True ((Get-Line $m 'Why') -notmatch 'Wazuh') 'it worked in the end'; Assert-Equal (Get-Line $m 'Apps') '1 of 4 installed' }
        $tries = { param($Lines) $m = & $queued (@(Ev 1 started) + @($n = 1; foreach ($x in $Lines) { $n++; & $say $n $x }) + (Ev 90 failed)) failed; [int]$m.Info.others[0].tries }
        Assert-Equal (& $tries $one) 1; foreach ($end in 'took too long to install, so Intune stopped it.', 'FAILED to download (ErrorDownloading).', 'finished installing.', 'is installed and needs a restart.') { Assert-Equal (& $tries @('Zoom is installing.', "Zoom $end", 'Zoom is installing.', 'Zoom finished installing.')) 2 $end }
    }
    It 'counts each script once, by its last result, and names the ones that failed' {
        $m = & $texts @("Script 'It''s <b> A' started.", "Script 'It''s <b> A' ended with code 1.", "Script 'It''s <b> A' finished: Failed.", "Script 'B' finished: Failed.", "Script 'B' finished: Success.", "Script 'C' ended with code 0.", "Script 'C' started.", "Health script 'D': found a problem.") failed
        Assert-Equal (Get-Line $m 'Scripts') "2 of 3, It''s <b> A failed"
        Assert-Equal (Get-Line (& $texts @("Script 'A' finished: Success.", "Script 'B' started.") completed) 'Scripts') '1 of 2, B still running'
        Assert-Equal (Get-Line (& $texts @(1..12 | ForEach-Object { "Script 'S$_' finished: Failed." }) failed) 'Scripts') '0 of 12, S1, S2 and 10 more failed'
        Assert-True (-not (Get-Line (& $texts @('Zoom finished installing.') failed) 'Scripts'))
    }
    It 'shows the newest word on security, and nothing when nothing was said' {
        $b = 'Disk encryption (BitLocker): '; Assert-Equal (Get-Line (& $texts @("${b}done, protection is not on yet.", "${b}done, protection is on.") completed) 'Security') 'BitLocker on'
        Assert-Equal (Get-Line (& $texts @("${b}done, protection is on.", "${b}done, protection is not on yet.") completed) 'Security') 'BitLocker not on yet'
        Assert-True (-not (Get-Line (& $texts @("${b}something new, maybe on.") completed) 'Security')) 'nobody knows, so nothing is said'
        foreach ($x in @("${b}encrypting now.", 'BitLocker', 'encrypting'), @("${b}not encrypted yet.", 'BitLocker', 'not encrypted yet'), @("${b}paused.", 'BitLocker', 'paused'), @('Secure Boot is OFF.', 'Secure Boot', 'off'), @('Security chip (TPM): version 2.0, NOT ready.', 'TPM', 'not ready'), @('Security chip (TPM): NOT found.', 'TPM', 'not found')) {
            foreach ($type in 'failed', 'completed') { Assert-Equal "$(Get-Line (& $texts @($x[0]) $type) 'Security')" $(if ($x[2] -eq 'encrypting' -and $type -eq 'failed') { '' } else { "$($x[1]) $($x[2])" }) "$type $($x[0])" } }
        Assert-True (-not (Get-Line (& $texts @('Zoom finished installing.', 'Security update for Windows is ready.') failed) 'Security'))
    }
    It 'keeps the security words when the log line is gone, and reads the log of an older run' {
        [void](& $queued @((Ev 1 started), (& $say 2 'Secure Boot is on.'), (& $say 3 'Disk encryption (BitLocker): encrypting now.'))); $row = Get-Row $script:Id
        foreach ($c in 'LogJson', 'SetupLogJson') { $row.$c = '[]' }; [void](Send-Report (& $say 4 'Disk encryption (BitLocker): done, protection is on.') $script:Id $five)
        $row = Get-Row $script:Id; $s = (New-TdMessageInfo -Run $row -Type completed).security; Assert-Equal "$($s['Secure Boot']),$($s['BitLocker'])" 'on,on'
        [void](& $queued @((Ev 1 started), (& $say 2 'Secure Boot is on.'))); $row = Get-Row $script:Id; $row.PSObject.Properties.Remove('SecurityJson'); Assert-Equal (New-TdMessageInfo -Run $row -Type completed).security['Secure Boot'] 'on'
        [void](Send-Report (& $say 3 'Disk encryption (BitLocker): paused.') $script:Id $five); $s = (Get-Row $script:Id).SecurityJson | ConvertFrom-Json; Assert-Equal "$($s.'Secure Boot'),$($s.BitLocker)" 'on,paused' 'carried over from the older row'
    }
    It 'opens the computer in Intune, only when its number is real' {
        $q = & $queued $all; $id = '01234567-89ab-4cde-8f01-23456789abcd'; $q.Run.PartitionKey = $id
        Assert-Equal (& $made $q).Links['Intune'] "https://intune.microsoft.com/#view/Microsoft_Intune_Devices/DeviceSettingsMenuBlade/~/overview/mdmDeviceId/$id"
        foreach ($odd in '', 'd', 'not-a-guid', "$id/x", "{$id}") { $q.Run.PartitionKey = $odd; Assert-True (-not (& $made $q).Links.Contains('Intune')) $odd }
    }
    It 'says when the policy is not accepted yet, but never why or how often it was declined' {
        $p = $policy + @{}; $p.reason = 'PRIVATE'; $p.timesDeclined = 7; $no = New-Answer 12 declined $p; $q = & $queued ($whole + $no + $late); $m = & $made $q
        Assert-Equal @(Get-Lines $m)[0] 'Policy: Not accepted yet'; Assert-Equal $m.Lines[0] 'jdoe@x.com'; Assert-True (($m | ConvertTo-Json -Depth 8) -notmatch 'PRIVATE|declined|TD-2026|Times'); Assert-True (($q.Info | ConvertTo-Json -Depth 8) -notmatch 'PRIVATE')
        $yes2 = New-Answer 13 accepted $policy; $end = Ev 14 done; Assert-Equal (Get-Line (& $made (& $queued ($whole + $no + $yes2 + $end))) 'Policy') 'Accepted by jdoe, 10:00 AM'
        Assert-True (-not (Get-Line (& $made (& $queued ($whole + $late))) 'Policy')) 'nobody was asked'
    }
    It 'carries the policy name over, and does without it for an older run' {
        [void](& $queued ($whole + $answer)); [void](Send-Report (& $say 13 'Later.') $script:Id $five); Assert-Equal (Get-Row $script:Id).PolicyName 'Computer use'
        $q = & $queued $all; $q.Run.PSObject.Properties.Remove('PolicyName'); Assert-Equal (Get-Line (& $made $q) 'Policy') 'Accepted by jdoe, 10:00 AM'
        $q.Run.Decision = ''; Assert-Equal (Get-Line (& $made $q) 'Policy') 'Accepted by jdoe, 10:00 AM' 'from before declining'
    }
    It 'gives HR the finished computer without the technical parts' {
        $m = & $made (& $queued ($whole + $answer + $late)) $false; Assert-Equal ($m.Lines -join '|') 'jdoe@x.com'; Assert-Equal ((Get-Lines $m) -join '|') 'Took: 3 min, started 9:00 AM|Apps: 3 of 3 installed|Policy: Accepted by jdoe, 10:00 AM'
        Assert-Equal ($m.Links.Keys -join ',') 'Live,Record'
    }
    It 'names the computer in an email subject and a phone notification' {
        $m = & $made (& $queued $all); Assert-Equal (ConvertTo-TdEmailBody $m @('it@x.com')).message.subject 'LDRY-1: Ready to work'; Assert-Equal (ConvertTo-TdSlackBody $m).text 'LDRY-1: Ready to work' 'the computer first, so a phone cannot cut it off'; Assert-Equal $m.Title 'Ready to work: LDRY-1'
        $m.Title = 'LDRY-12 is next'; Assert-Equal (ConvertTo-TdSlackBody $m).text 'LDRY-12 is next - LDRY-1'
        $m.Title = 'x' * 300; $s = (ConvertTo-TdEmailBody $m @('it@x.com')).message.subject; Assert-Equal $s.Length 200; Assert-True ($s.EndsWith(' - LDRY-1'))
    }
    It 'keeps two apps with the same name apart, and text from a computer is safe as a label too' {
        $same = @{ items = @(@{ id = 'x'; name = '[a](http://evil)'; required = $false }, @{ id = 'y'; name = '[a](http://evil)'; required = $false }) }; $m = & $made (& $queued @((Ev 1 started), (Ev 2 failed)) failed $same)
        Assert-Equal (Get-Line $m 'Apps') '0 of 2 installed'
        $m = & $texts @('[a](http://evil) FAILED to install.') failed; Assert-Equal (Get-Line $m 'Why') '[a](http://evil) did not install'; Assert-True ((ConvertTo-TdTeamsBody $m | ConvertTo-Json -Depth 20) -notmatch '[^\\]\[a\]\(')
    }
    [void](Get-Sent); & $mod { Set-Item function:script:Get-TdWebhook $script:HookBefore }
}
Describe 'Pre-provisioning' {
    $apps = 'All 4 of 4 apps are installed. Device setup is done.'; $screens = 'Intune says the setup screens are finished. (Log: C:\ProgramData\Example (1).log)'
    $say = { param($Seq, $Text, $Time = '2026-12-19T15:23:00Z') @{ seq = $Seq; type = 'info'; timeUtc = $Time; itemId = ''; status = ''; detail = $Text } }
    # The about part as a computer sends it in pre-provisioning: everything but a person.
    $box = $about + @{}; $box.email = ''; $first = Ev 1 setup '' '2026-12-19T15:00:00Z'; $first.about = $box
    # Sends each report to a new run, or to the run given. Says which alerts went out, with the number of the last report they came with.
    $send = { param([object[]]$Reports, $User = '', $Run = [guid]::NewGuid().ToString())
        $n = 0; $out = foreach ($r in $Reports) { $n++; $a = Send-Report @($r) $Run @{ user = $User; startedUtc = '2026-12-19T15:00:00Z' }; if ($a.StatusCode -ne 200) { "HTTP $($a.StatusCode)" }; (Get-Sent) | Where-Object Queue -eq 'touchdown-notify' | ForEach-Object { $script:LastAlert = $_.Message; "$n $($_.Message.Type)" } }
        @($out) -join ',' }
    & $mod { $script:HookBefore = ${function:script:Get-TdWebhook}; function script:Get-TdWebhook { [pscustomobject]@{ name = 'all'; kind = 'teams'; types = $script:MessageTypes } } }
    It 'sends the alert with the last of the two lines, in any order, in one report or in two' {
        foreach ($two in @($apps, $screens), @($screens, $apps)) {
            Reset-Fake; Assert-Equal (& $send @(, @($first, (& $say 2 $two[0]), (& $say 3 $two[1] '2026-12-19T15:24:00Z')))) '1 started,1 provisioned'; Assert-Equal $script:LastAlert.TimeUtc '2026-12-19T15:24:00Z'
            Reset-Fake; Assert-Equal (& $send @($first, (& $say 2 $two[0]), @(), (& $say 3 $two[1]))) '1 started,4 provisioned' 'also with a report without news in between'
        }
    }
    It 'does not wait for Intune when the setup screen itself says that all apps are there' {
        $own = { param($Text) "Setup screen, device setup: $Text. (Log: Registry HKLM\SOFTWARE\Microsoft\Provisioning\AutopilotSettings)" }
        Reset-Fake; Assert-Equal (& $send @($first, (& $say 2 (& $own 'Apps (3 of 4 installed)')), (& $say 3 $apps), (& $say 4 (& $own 'Apps (4 of 4 installed)')), (& $say 5 $screens))) '1 started,4 provisioned' 'once, before the line of Intune'
        Assert-Equal (& $send @($first, (& $say 2 (& $own 'Apps (4 of 4 installed)')), (& $say 3 $apps))) '1 started,3 provisioned'; Assert-Equal (& $send @($first, (& $say 2 $apps), (& $say 3 (& $own 'finished')))) '1 started,3 provisioned'
        foreach ($no in 'Apps (1 of 11 installed)', 'Apps (11 of 1 installed)', 'Apps (0 of 0 installed)', 'Apps (Identifying)', 'FAILED', 'Security policies (1 of 1 applied)') { Assert-Equal (& $send @($first, (& $say 2 $apps), (& $say 3 (& $own $no)))) '1 started' $no }
        Assert-Equal (& $send @($first, (& $say 2 $apps), (& $say 3 'Setup screen, account setup: Apps (4 of 4 installed).'))) '1 started' 'the part of the person'
    }
    It 'sends it once, also when the same report or the same line comes again' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $all = @($first, (& $say 2 $apps), (& $say 3 $screens))
        Assert-Equal (& $send @($all, $all, (& $say 4 $screens), (& $say 5 $apps)) '' $id) '1 started,1 provisioned'; $r = Get-Row $id; Assert-Equal "$($r.Provisioned) $($r.ProvisionedSeq)" 'done 3'
        # The status was saved, but the queue did not get it: then the same report brings it once more.
        $r.MessageSeq = 1; Assert-Equal (& $send @($all, $all) '' $id) '1 provisioned'
    }
    It 'sends nothing when one of the two did not come' {
        Reset-Fake; Assert-Equal (& $send @($first, (& $say 2 $apps), (& $say 3 $apps))) '1 started'; Assert-Equal (& $send @($first, (& $say 2 $screens), (& $say 3 $screens))) '1 started'
        Assert-Equal (& $send @($first, (& $say 2 $screens), (& $say 3 'Intune is installing the apps for the computer.'), (& $say 4 $apps))) '1 started' 'the screens came back'
        Assert-Equal (& $send @($first, (& $say 2 $screens), (& $say 3 'Intune is installing the apps for the computer.'), (& $say 4 $apps), (& $say 5 $screens))) '1 started,5 provisioned'
    }
    It 'still sends it when the computer was off for a while with only one of the two lines, but not when somebody signed in' {
        Reset-Fake; $boot = 'The computer restarted at 08:00 (computer time).'; $own = 'Setup screen, device setup: Apps (4 of 4 installed).'; $d = '2026-12-22T14:0'
        # Days later the other line comes, or both do. Nobody has signed in yet.
        $id = [guid]::NewGuid().ToString(); Assert-Equal (& $send @($first, (& $say 2 $screens), @((& $say 3 $boot "${d}0:00Z"), (& $say 4 $own "${d}3:00Z"), (& $say 5 $apps "${d}5:00Z"))) '' $id) '1 started,3 provisioned'; $r = Get-Row $id; Assert-Equal "$($r.Provisioned) $($r.ProvisionedSeq) $($r.AwayMinutes)" 'done late 5 4237'
        # The days it was off are no part of the duration, and it may have been resealed already.
        $m = Get-TdMessage -Run $script:LastAlert.Run -Type provisioned -TimeUtc $script:LastAlert.TimeUtc -Info $script:LastAlert.Info; Assert-Equal (Get-Line $m 'Next') 'If the green screen is showing, press Reseal. Then hand it over.'; Assert-Equal (Get-Line $m 'Took') '28 min'
        Assert-Equal (& $send @((& $say 6 $screens "${d}6:00Z"), (& $say 7 $apps "${d}7:00Z")) '' $id) '' 'once'
        # Its person goes on without another restart: the time it was off stays known. After another restart the newest time counts.
        Assert-Equal (& $send @(, (Ev 8 started '' "${d}9:00Z")) 'jdoe@x.com' $id) '1 continued'; Assert-Equal (Get-Row $id).AwayMinutes 4237
        $id = [guid]::NewGuid().ToString(); Assert-Equal (& $send @($first, (& $say 2 $apps), (& $say 3 $own "${d}3:00Z"), (& $say 4 $boot '2026-12-22T15:03:00Z')) '' $id) '1 started,3 provisioned,4 continued'; Assert-Equal (Get-Row $id).AwayMinutes 60
        # Somebody signed in first. The computer sends the name from then on, or Intune says it.
        $id = [guid]::NewGuid().ToString(); [void](& $send @($first, (& $say 2 $screens)) '' $id); Assert-Equal (& $send @(, @((& $say 3 $boot "${d}0:00Z"), (& $say 4 $own "${d}3:00Z"), (& $say 5 $apps "${d}5:00Z"))) 'jdoe@x.com' $id) ''; Assert-Equal (Get-Row $id).Provisioned 'person'
        Assert-Equal (& $send @($first, (& $say 2 $screens), @((& $say 3 $boot "${d}0:00Z"), (& $say 4 'Intune is installing the apps for the person.' "${d}3:00Z"), (& $say 5 $apps "${d}5:00Z")))) '1 started'
        Assert-Equal (& $send @($first, (& $say 2 $apps), @((& $say 3 $boot "${d}0:00Z"), (& $say 4 $apps "${d}3:00Z")))) '1 started' 'the same line again is not the other one'
        Assert-Equal (& $send @($first, (& $say 2 $apps), @((& $say 3 $boot "${d}0:00Z"), (& $say 4 'Intune is installing the apps for the computer.' "${d}2:00Z"), (& $say 5 $own "${d}3:00Z")))) '1 started,3 provisioned'
        # The first line after it can be any kind, and can come before the one about the restart.
        Assert-Equal (& $send @($first, (& $say 2 $apps), @((Ev 3 check ok "${d}0:00Z"), (& $say 4 $own "${d}0:10Z"), (& $say 5 $boot "${d}0:20Z")))) '1 started,3 provisioned,3 continued'
        Assert-Equal (& $send @(, @($first, (& $say 2 $apps), (& $say 3 $own "${d}0:00Z")))) '1 started,1 provisioned' 'all in one report'
    }
    It 'still sends it after a restart in the middle of setup, and when the two lines are far apart' {
        Reset-Fake; $boot = 'The computer restarted at 08:00 (computer time).'; $own = 'Setup screen, device setup: Apps (4 of 4 installed).'
        # The computer says only once that all the apps are there, so that line does not come again.
        Assert-Equal (& $send @($first, (& $say 2 $apps), (& $say 3 $boot '2026-12-19T15:28:00Z'), (& $say 4 $own '2026-12-19T15:30:00Z'))) '1 started,4 provisioned'
        Assert-Equal (& $send @($first, (& $say 2 $screens), (& $say 3 $boot '2026-12-19T15:28:00Z'), (& $say 4 $own '2026-12-19T15:30:00Z'), (& $say 5 $apps '2026-12-19T15:31:00Z'))) '1 started,5 provisioned' 'both came again'
        Assert-Equal (& $send @($first, (& $say 2 $boot '2026-12-22T14:00:00Z'), (& $say 3 $apps '2026-12-22T14:05:00Z'), (& $say 4 $own '2026-12-22T14:06:00Z'))) '1 started,4 provisioned' 'off for days, but before either line'
        # Windows goes on for two hours with apps that are not on the checklist. The computer was on all the time.
        $busy = foreach ($n in 1..4) { & $say (2 + $n) 'Health: processor 5%' "2026-12-19T$(15 + [Math]::Floor((23 + 30 * $n) / 60)):$('{0:00}' -f ((23 + 30 * $n) % 60)):00Z" }
        Assert-Equal (& $send @($first, (& $say 2 $apps), $busy[0], $busy[1], @($busy[2], $busy[3]), (& $say 7 $own '2026-12-19T17:30:00Z'))) '1 started,6 provisioned'
        # A line about something from an hour ago is no silence.
        Assert-Equal (& $send @($first, (& $say 2 $apps), (& $say 3 'Windows update installed: Example.' '2026-12-19T14:20:00Z'), (& $say 4 $own '2026-12-19T15:25:00Z'))) '1 started,4 provisioned'
    }
    It 'sends nothing in a normal Autopilot, where the person is known' {
        Reset-Fake; $two = (& $say 2 $apps), (& $say 3 $screens); Assert-Equal (& $send @($first, $two) 'jdoe@x.com') '1 started'
        $known = Ev 1 setup; $known.about = $about; Assert-Equal (& $send @($known, $two)) '1 started' 'only the email is known'
        Assert-Equal (& $send @($first, (& $say 2 'Intune is installing the apps for the person.'), (& $say 3 $apps), (& $say 4 $screens))) '1 started' 'Intune has a person'
        $id = [guid]::NewGuid().ToString(); [void](& $send @($first, (& $say 2 $apps)) '' $id); Assert-Equal (& $send @((& $say 3 $screens), (& $say 4 $screens)) 'jdoe@x.com' $id) '' 'somebody came in between'
    }
    It 'sends nothing after someone signed in' {
        Reset-Fake; Assert-Equal (& $send @($first, (& $say 2 $apps), (Ev 3 started), (& $say 4 $screens))) '1 started'; Assert-Equal (& $send @((Ev 1 started), (& $say 2 $apps), (& $say 3 $screens))) '1 started'
    }
    It 'never sends an old alert for a run from before this' {
        Reset-Fake; $strip = { param($Id) $r = Get-Row $Id; foreach ($n in 'Provisioned', 'ProvisionedSeq') { $r.PSObject.Properties.Remove($n) } }
        $id = [guid]::NewGuid().ToString(); $all = @($first, (& $say 2 $apps), (& $say 3 $screens)); [void](& $send @(, $all) '' $id); & $strip $id
        Assert-Equal (& $send @(@(), $all, (& $say 4 'Chrome is installing.')) '' $id) ''; Assert-Equal (Get-Row $id).ProvisionedSeq 0
        $id = [guid]::NewGuid().ToString(); [void](& $send @(, @($first, (& $say 2 $apps))) '' $id); & $strip $id; Assert-Equal (& $send @(, (& $say 3 $screens)) '' $id) '' 'the first line came before the update'
        $id = [guid]::NewGuid().ToString(); [void](& $send @(, $first) '' $id); & $strip $id; Assert-Equal (& $send @((& $say 2 $apps), (& $say 3 $screens)) '' $id) '2 provisioned' 'both came after it'
    }
    It 'is not for a computer to ask for' {
        Reset-Fake; $ask = Ev 2 provisioned; $ask.detail = $apps; $ask2 = Ev 3 provisioned; $ask2.detail = $screens
        Assert-Equal (& $send @($first, $ask, $ask2)) '1 started'; Assert-True (-not (Get-TdMessageType ([pscustomobject]@{ StartSeq = 0; DoneSeq = 0 }) ([pscustomobject]@{ Seq = 2; Type = 'provisioned' })))
    }
    It 'says what is done and what to do next, in Teams, Slack and email' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $ok = Ev 2 check ok '2026-12-19T15:10:00Z'; $list = @{ id = 'a'; name = 'Item A'; required = $true }, @{ id = 'od'; name = 'OneDrive'; required = $true; setup = $false; group = 'person' }
        [void](Send-Report @($first, $ok, (& $say 3 "Script 'Printers' finished: Success."), (& $say 4 'Secure Boot is on.'), (& $say 5 $apps), (& $say 6 $screens '2026-12-19T15:24:00Z')) $id @{ user = ''; items = $list })
        $i = @((Get-Sent) | Where-Object { $_.Message.Type -eq 'provisioned' })[0].Message; Assert-Equal @($i.Run.PSObject.Properties.Name | Where-Object { $_ -in 'Provisioned', 'ProvisionedSeq', 'ContinuedSeq' }).Count 0; $m = Get-TdMessage -Run $i.Run -Type provisioned -TimeUtc $i.TimeUtc -Info $i.Info -Detail $i.Detail
        Assert-Equal $m.Title 'Pre-provisioning completed: LDRY-1'; Assert-Equal ($m.Lines -join '|') 'Contoso Book 5, serial SN1, STD'; Assert-Equal $m.Tone 'good'; Assert-Equal $m.Links.Count 2
        $want = 'Next: Press Reseal, then hand it over.|Took: 24 min|Apps: 1 of 1 installed|Scripts: 1 of 1|Security: Secure Boot on'; Assert-Equal ((Get-Lines $m) -join '|') $want
        $card = (ConvertTo-TdTeamsBody $m).attachments[0].content; Assert-Equal $card.body[0].color 'good'; Assert-Equal (@($card.body | Select-Object -Skip 2 | ForEach-Object { $_.text -replace '\*\*' }) -join '|') $want
        Assert-True ((ConvertTo-TdSlackBody $m | ConvertTo-Json -Depth 20).Contains('Next: Press Reseal, then hand it over.')); Assert-True ((ConvertTo-TdEmailBody $m @('it@x.com')).message.body.content.Contains('Press Reseal, then hand it over.'))
        $hr = Get-TdMessage -Run $i.Run -Type provisioned -TimeUtc $i.TimeUtc -Info $i.Info -Details $false; Assert-True (($hr | ConvertTo-Json -Depth 8) -notmatch 'SN1|Book 5|Scripts|Security')
    }
    It 'says when it goes on after that, with the time it was switched off' {
        # What a real laptop sent.
        $off = & $say 4 'A restart or shutdown was asked for by CloudExperienceHostBroker.exe. (Log: Event Viewer System)' '2026-12-19T18:26:22Z'; $boot = 'The computer restarted at 12:42 (computer time).'; $id = [guid]::NewGuid().ToString(); Reset-Fake
        $real = @($first, @((& $say 2 $apps '2026-12-19T18:23:51Z'), (& $say 3 $screens '2026-12-19T18:24:22Z')), $off, @((& $say 5 'Windows update started: Example.' '2026-12-19T18:43:01Z'), (& $say 6 $boot '2026-12-19T18:43:07Z')), (& $say 7 $boot '2026-12-19T18:50:00Z'), (Ev 8 started '' '2026-12-19T19:00:00Z'))
        Assert-Equal (& $send $real '' $id) '1 started,2 provisioned,4 continued'; $i = $script:LastAlert; Assert-Equal (Get-Row $id).ContinuedSeq 6; Assert-Equal (Get-Row $id).ProvisionedUtc '2026-12-19T18:24:22Z'
        $m = Get-TdMessage -Run $i.Run -Type continued -TimeUtc $i.TimeUtc -Info $i.Info -Detail $i.Detail; Assert-Equal $m.Title 'Setup resumed: LDRY-1'; Assert-Equal $m.Tone 'accent'; Assert-Equal ($m.Lines -join '|') 'Contoso Book 5, serial SN1, STD'
        $want = 'Switched off for: 17 min|Person: Nobody signed in yet'; Assert-Equal ((Get-Lines $m) -join '|') $want
        Assert-Equal (@((ConvertTo-TdTeamsBody $m).attachments[0].content.body | Select-Object -Skip 2 | ForEach-Object { $_.text -replace '\*\*' }) -join '|') $want; Assert-True ((ConvertTo-TdSlackBody $m | ConvertTo-Json -Depth 20).Contains('Switched off for: 17 min')); Assert-True ((ConvertTo-TdEmailBody $m @('it@x.com')).message.body.content.Contains('17 min'))
        $i.Run.User = 'jdoe@x.com'; Assert-Equal (Get-TdMessage -Run $i.Run -Type continued -TimeUtc $i.TimeUtc -Info $i.Info).Lines[0] 'jdoe@x.com'
    }
    It 'sends both in order when they come in one report, and each with its own times' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $all = @($first, (& $say 2 $apps '2026-12-19T15:20:00Z'), (& $say 3 $screens '2026-12-19T15:24:00Z'), (& $say 4 'The computer restarted at 08:00 (computer time).' '2026-12-22T14:00:00Z'), (Ev 5 started '' '2026-12-22T14:20:00Z'), (Ev 6 check ok '2026-12-22T14:30:00Z'), (Ev 7 completed '' '2026-12-22T14:30:00Z'), (Ev 8 done '' '2026-12-22T14:31:00Z'))
        [void](Send-Report $all $id @{ user = '' }); $s = @((Get-Sent) | Where-Object Queue -eq 'touchdown-notify' | ForEach-Object Message); Assert-Equal ($s.Type -join ',') 'started,provisioned,continued,completed'
        $l = foreach ($x in $s) { (Get-Lines (Get-TdMessage -Run $x.Run -Type $x.Type -TimeUtc $x.TimeUtc -Info $x.Info)) -join '|' }
        Assert-True ($l[1] -match 'Took: 24 min') $l[1]; Assert-True ($l[2] -match 'Switched off for: 2 d 22 h') $l[2]; Assert-True ($l[3] -match 'Took: 54 min, started Dec 19, 9:00 AM') "the days in the box do not count: $($l[3])"
        [void](Send-Report $all $id @{ user = '' }); Assert-Equal @((Get-Sent) | Where-Object Queue -eq 'touchdown-notify').Count 0
    }
    It 'goes on at the desktop when the line about the restart never came' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); Assert-Equal (& $send @($first, (& $say 2 $apps), (& $say 3 $screens '2026-12-19T15:24:00Z')) '' $id) '1 started,3 provisioned'
        Assert-Equal (& $send @((& $say 4 'Health: processor 5%'), (Ev 5 started '' '2026-12-19T17:24:00Z'), (& $say 6 'The computer restarted at 08:00 (computer time).')) 'jdoe@x.com' $id) '2 continued'
        Assert-Equal ((Get-Lines (Get-TdMessage -Run $script:LastAlert.Run -Type continued -TimeUtc $script:LastAlert.TimeUtc -Info $script:LastAlert.Info)) -join '|') 'Switched off for: 2 h 1 min'
    }
    It 'takes the time it was off from just before it came back, not from a hole in a long log' {
        $away = { param([object[]]$List) $n = 0; $l = foreach ($x in $List) { $n++; [pscustomobject]@{ seq = $(if ($x[2]) { $x[2] } else { $n }); type = $(if ($x[1]) { $x[1] } else { 'info' }); timeUtc = ([DateTimeOffset]'2026-12-19T15:00:00Z').AddMinutes($x[0]).ToString('yyyy-MM-ddTHH:mm:ssZ') } }; & $mod { param($l) Get-TdAwayMinutes $l 1 100000 } $l }
        # A night on the green screen: only the newest health lines are still there, and nothing is known about the hole.
        Assert-Equal (& $away @(@(0), @(470, 'info', 900), @(480, 'info', 901), @(500, 'info', 902))) 20
        Assert-Equal (& $away @(@(0), @(470, 'info', 900), @(480, 'info', 901), @(500, 'info', 902), @(500.5, 'info', 903))) 20 'Windows wrote a line before the one about the restart'
        Assert-Equal (& $away @(@(0), @(479.5, 'info', 900), @(480, 'info', 901), @(483, 'info', 902))) 3 'a short restart'
        # Asleep for a night first, and really off for 20 minutes after that.
        Assert-Equal (& $away @(@(0), @(480), @(490), @(510))) 20
        # Without a line about the restart: account setup goes on for half an hour before the desktop.
        Assert-Equal (& $away @(@(0), @(4000), @(4005), @(4010), @(4030.5), @(4031, 'started'))) 20; Assert-Equal (& $away @(@(0), @(4000), @(4005), @(4010), @(4015), @(4016, 'started'))) 4000
        Assert-Equal (& $away @(@(0), @(470, 'info', 900), @(475, 'info', 901), @(480, 'started', 902))) 5 'a hole is no silence'; Assert-Equal (& $away @(, @(0))) 0
        # The same with a log that the relay itself made shorter.
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $t = { param($Min) ([DateTimeOffset]'2026-12-19T15:24:00Z').AddMinutes($Min).ToString('yyyy-MM-ddTHH:mm:ssZ') }; $n = 3
        [void](& $send @(, @($first, (& $say 2 $apps '2026-12-19T15:23:00Z'), (& $say 3 $screens '2026-12-19T15:24:00Z'))) '' $id); $r = Get-Row $id
        $lines = @(& $mod { param($r) Read-TdLogText $r 'SetupLogJson' } $r) + @(1..1100 | ForEach-Object { $n++; [ordered]@{ seq = $n; timeUtc = (& $t ($_ / 2)); type = 'info'; itemId = ''; status = ''; detail = 'Health: processor 5%'; phase = 'setup' } })
        $cells = & $mod { param($l) ConvertTo-TdLogColumn 'SetupLogJson' $l } $lines; foreach ($k in $cells.Keys) { $r | Add-Member $k $cells[$k] -Force }; $r.LastSeq = $n
        Assert-Equal (& $send @(, @((& $say ($n + 1) 'The computer restarted at 08:00 (computer time).' (& $t 570)))) '' $id) '1 continued'; Assert-Equal (Get-Row $id).AwayMinutes 20
    }
    It 'stays pre-provisioned after it was switched on again until somebody signs in, on Live and on the wall' {
        Reset-Fake; $boot = 'The computer restarted at 08:00 (computer time).'; $now = [DateTimeOffset]::UtcNow
        $where = { param($Id) $r = Get-Row $Id; $l = @(ConvertTo-TdLiveRun @($r))[0]; $w = & $mod { param($r, $n) Get-TdWallTotal -Row $r -Now $n } $r $now; "$($l.status) $($l.preProvisioned) $($w.preProvisioned) $($w.inProgress)" }
        $id = [guid]::NewGuid().ToString(); [void](& $send @(, @($first, (Ev 2 check ok), (& $say 3 $apps), (& $say 4 $screens))) '' $id); Assert-Equal (& $where $id) 'ready True 1 0' 'in its box'
        Assert-Equal (& $send @(, (& $say 5 $boot '2026-12-22T14:00:00Z')) '' $id) '1 continued'; Assert-Equal (& $where $id) 'ready True 1 0' 'Setup resumed was sent, and nobody signed in yet'
        # Both go by the same thing when only Intune or only the email knows about a person.
        $id = [guid]::NewGuid().ToString(); [void](& $send @(, @($first, (Ev 2 check ok), (& $say 3 'Intune is installing the apps for the person.'))) '' $id); Assert-Equal (& $where $id) 'progress False 0 1'
        $known = Ev 1 setup; $known.about = $about; $id = [guid]::NewGuid().ToString(); [void](& $send @(, @($known, (Ev 2 check ok))) '' $id); Assert-Equal (& $where $id) 'progress False 0 1'
        $id = [guid]::NewGuid().ToString(); [void](& $send @(, @($first, (Ev 2 check ok), (& $say 3 $apps), (& $say 4 $screens))) '' $id); [void](& $send @(, (Ev 5 check ok)) 'jdoe@x.com' $id); Assert-Equal (& $where $id) 'progress False 0 1' 'the name came later'
        $id = [guid]::NewGuid().ToString(); [void](& $send @(, @($first, (Ev 2 check waiting))) '' $id); Assert-True ((& $where $id) -like '* False 0 *') 'an app is missing'
    }
    # Reports with the relay's own minute, and with a clock on the computer that can be wrong. Line: type, status, detail, mark and, when it is not now, its minute on that clock.
    $clock = [DateTimeOffset]'2026-12-30T10:00:00Z'; $utc = { param($Min) $clock.AddMinutes($Min).UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ') }; $sim = @{}
    $tell = { param($At, [object[]]$Line, $Ahead = 0)
        $list = @(foreach ($x in $Line) { $sim.Seq++; @{ seq = $sim.Seq; type = $x[0]; status = $x[1]; detail = $x[2]; itemId = $x[3]; timeUtc = (& $utc ($x[4] ?? ($At + $Ahead))) } })
        $sent = ConvertFrom-TdReport (@{ schema = 1; sentUtc = (& $utc ($At + $Ahead)); runId = $sim.Id; startedUtc = (& $utc $sim.Ahead); user = ''; deviceName = 'PC-0001'; serial = 'S1'; items = @(@{ id = 'a'; name = 'App A'; required = $true }); events = $list } | ConvertTo-Json -Depth 6)
        $sim.Row = (Update-TdRun -Previous $sim.Row -Report $sent -Device ([pscustomobject]@{ deviceName = 'PC-0001'; serialNumber = 'S1' }) -DeviceId 'd1' -NowUtc (& $utc $At)).Run }
    $begin = { param($Ahead = 0) $sim.Row = $null; $sim.Seq = 0; $sim.Id = [guid]::NewGuid().ToString(); $sim.Ahead = $Ahead; & $tell 0 @(, @('setup', '', '', '')) $Ahead }
    $stand = { param($At) $n = $clock.AddMinutes($At); "$(@(ConvertTo-TdLiveRun @($sim.Row) -Now $n)[0].status) $(& $mod { param($r, $n) Test-TdQuietDue $r $n } $sim.Row $n)" }
    $app = @('check', 'ok', '', 'a'); $boot = 'The computer restarted at 08:00 (computer time).'; $done = @('info', '', 'done', 'win:pre:done'); $reseal = @('info', '', 'Reseal was pressed.', 'win:pre:resealed')
    $ready = @($app, @('info', '', 'All 1 of 1 apps are installed. Device setup is done.', ''), @('info', '', 'Setup screen, device setup: finished.', ''))
    It 'does not take a late line about a restart from before it was done for a computer that somebody has' {
        & $begin; & $tell 30 $ready; & $tell 31 @(, @('info', '', $boot, '', 20)); Assert-Equal $sim.Row.ContinuedSeq 0; Assert-Equal (& $stand 200) 'ready False' 'in a report of its own'
        & $begin; & $tell 30 ($ready + , @('info', '', $boot, '', 20)); Assert-Equal (& $stand 200) 'ready False' 'in the same report'
        & $tell 300 @(, @('info', '', $boot, '')); Assert-Equal (& $stand 359) 'ready False'; Assert-Equal (& $stand 361) 'quiet True' 'a real one still counts'
    }
    It 'knows that it was switched on again without the line about Reseal, and without the one about the restart' {
        & $begin; & $tell 30 @($app, $done); Assert-Equal (& $stand 3000) 'ready False'; & $tell 3000 @(, @('info', '', $boot, '')); Assert-Equal (& $stand 3059) 'ready False'; Assert-Equal (& $stand 3061) 'quiet True' 'no Reseal line'
        foreach ($way in @($app, $done), @($app, $done, $reseal), $ready) { foreach ($said in 'started', 'finished', 'Apps (0 of 3 installed)') {
            & $begin; & $tell 30 $way; & $tell 3000 @(, @('info', '', "Setup screen, account setup: $said.", '')); Assert-Equal (& $stand 3059) 'progress False' $said; Assert-Equal (& $stand 3061) 'quiet True' $said
        } }
        foreach ($said in 'waiting', 'Identification en cours', 'Apps (Identifying)') { & $begin; & $tell 30 $ready; & $tell 32 @(, @('info', '', "Setup screen, account setup: $said.", '')); Assert-Equal (& $stand 3000) 'ready False' "no proof: $said" }
    }
    It 'compares on the clock of the relay when the clock of the computer is set right in between' {
        foreach ($off in 300, -300) { foreach ($way in @($app, $done, $reseal), $ready) {
            & $begin $off; & $tell 30 $way $off; Assert-Equal (& $stand 200) 'ready False'; & $tell 60 @(, @('info', '', $boot, '')); Assert-Equal (& $stand 119) 'ready False' $off; Assert-Equal (& $stand 121) 'quiet True' "$off minutes ahead"
            Assert-Equal $sim.Row.ProvisionedUtc (& $utc 30) 'the time on Live is right again'
        } }
        & $begin 300; & $tell 30 @($app, $done, $reseal) 300; & $tell 60 @(, @('info', '', $boot, '')); Assert-Equal $sim.Row.AwayMinutes 30
        # Reseal switches the computer off, so that line often comes after the next start, still with the time of the wrong clock.
        & $begin 300; & $tell 30 @($app, $done) 300; & $tell 60 @(@('info', '', $boot, ''), @('info', '', 'Reseal was pressed.', 'win:pre:resealed', 331)); Assert-Equal (& $stand 121) 'quiet True'; Assert-Equal ($sim.Row.PreJson | ConvertFrom-Json -DateKind String).reseal (& $utc 31)
        & $begin 300; & $tell 30 @($app, $done) 300; & $tell 60 @(, @('info', '', $boot, '', 320)); Assert-Equal (& $stand 200) 'ready False' 'a restart from before it was done'
    }
    It 'never says that a setup goes on when there was no pre-provisioning' {
        Reset-Fake; $boot = 'The computer restarted at 08:00 (computer time).'; Assert-Equal (& $send @($first, (& $say 2 $apps), (& $say 3 $screens), (& $say 4 $boot), (Ev 5 started)) 'jdoe@x.com') '1 started'
        Assert-Equal (& $send @($first, (& $say 2 $boot), (& $say 3 $apps), (& $say 4 $boot), (Ev 5 started))) '1 started' 'a restart in the middle of setup'
        $id = [guid]::NewGuid().ToString(); [void](& $send @(, @($first, (& $say 2 $apps), (& $say 3 $screens))) '' $id); $r = Get-Row $id; foreach ($n in 'Provisioned', 'ProvisionedSeq', 'ProvisionedUtc', 'ContinuedSeq', 'AwayMinutes') { $r.PSObject.Properties.Remove($n) }
        Assert-Equal (& $send @((& $say 4 $boot), (Ev 5 started)) '' $id) '' 'a run from before this'
        $ask = Ev 4 continued; $ask.detail = $boot; Assert-Equal (& $send @($first, (& $say 2 $apps), (& $say 3 $screens), $ask)) '1 started,3 provisioned' 'a computer cannot ask for it'
        Assert-True (-not (Get-TdMessageType ([pscustomobject]@{ StartSeq = 0; DoneSeq = 0 }) ([pscustomobject]@{ Seq = 2; Type = 'continued' })))
    }
    It 'keeps what it remembers in the small read too' {
        $c = & $mod { $script:SmallColumns -split ',' }; foreach ($n in 'Provisioned', 'ProvisionedSeq', 'ProvisionedUtc', 'ContinuedSeq', 'AwayMinutes', 'PreJson', 'PreFailedSeq') { Assert-True ($n -in $c) $n }
    }
    # The same story as Windows itself tells it. The mark counts, not the words.
    $win = { param($Seq, $What, $Time, $Text = 'x') $e = & $say $Seq $Text $Time; $e.itemId = "win:pre:$What"; $e }; $boot = 'The computer restarted at 08:00 (computer time).'; $red = 'Windows says pre-provisioning FAILED (red screen): Category DeviceSetupCategory failed (error 0x87D1041C). (Log: Event Viewer Microsoft-Windows-Shell-Core/Operational, event 62407)'
    $row = { param($Id) $r = Get-Row $Id; $r.LastSeenUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); $r }; $live = { param($Id) @(ConvertTo-TdLiveRun @(& $row $Id))[0] }
    It 'is done when Windows says so, at that time, and counts from when Windows began' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $d = '2026-12-19T1'
        # Both of the old lines come first, and a restart too. Neither means anything now.
        Assert-Equal (& $send @(@($first, (& $win 2 started "${d}4:53:31Z")), (& $say 3 $apps), (& $say 4 $screens), (& $say 5 $boot '2026-12-19T15:25:00Z'), (& $win 6 took '2026-12-19T15:26:00Z')) '' $id) '1 started'
        $r = Get-Row $id; Assert-Equal "$($r.StartedUtc) $($r.ProvisionedSeq) $($r.ContinuedSeq)" '2026-12-19T14:53:31Z 0 0'; Assert-Equal (& $live $id).status 'progress' 'all its apps are there, but Windows is not done'
        Assert-Equal (& $send @((& $win 7 done '2026-12-19T15:33:31Z'), (& $win 8 done '2026-12-19T15:34:00Z'), (& $say 9 $apps)) '' $id) '1 provisioned'; $i = $script:LastAlert; $r = Get-Row $id; Assert-Equal "$($r.ProvisionedUtc) $($r.ProvisionedSeq)" '2026-12-19T15:33:31Z 7'
        $m = Get-TdMessage -Run $i.Run -Type provisioned -TimeUtc $i.TimeUtc -Info $i.Info; Assert-Equal (Get-Line $m 'Took') '40 min' 'from the start of Windows, not of Touchdown'; Assert-Equal (Get-Line $m 'Next') 'Press Reseal, then hand it over.'
        Assert-Equal @($i.Run.PSObject.Properties.Name | Where-Object { $_ -in 'PreJson', 'PreFailedSeq' }).Count 0
        $l = & $live $id; Assert-Equal "$($l.status) $($l.preProvisioned) $($l.preBy) $($l.preparedAt) $($l.Contains('resealedAt'))" 'ready True windows 2026-12-19T15:33:31Z False'
        # A restart before Reseal is not its person. After Reseal the first start is, and the time it was off is exact.
        Assert-Equal (& $send @((& $say 10 $boot '2026-12-19T16:00:00Z'), (& $win 11 resealed '2026-12-19T16:10:00Z')) '' $id) ''; $l = & $live $id; Assert-Equal "$($l.preProvisioned) $($l.resealedAt)" 'True 2026-12-19T16:10:00Z'
        Assert-Equal (& $send @(@((& $say 12 'Health: processor 5%' '2026-12-22T14:09:00Z'), (& $say 13 $boot '2026-12-22T14:10:00Z')), (& $say 14 $boot '2026-12-22T15:00:00Z'), (Ev 15 started '' '2026-12-22T15:10:00Z')) '' $id) '1 continued'
        $r = Get-Row $id; Assert-Equal "$($r.ContinuedSeq) $($r.AwayMinutes)" "13 $(70 * 60)"; Assert-Equal (Get-Line (Get-TdMessage -Run $script:LastAlert.Run -Type continued -TimeUtc $script:LastAlert.TimeUtc -Info $script:LastAlert.Info) 'Switched off for') '2 d 22 h'
        Assert-Equal (& $send @((Ev 16 completed '' '2026-12-22T15:20:00Z'), (Ev 17 done '' '2026-12-22T15:21:00Z')) '' $id) '2 completed'; $i = $script:LastAlert
        Assert-Equal (Get-Line (Get-TdMessage -Run $i.Run -Type completed -TimeUtc $i.TimeUtc -Info $i.Info) 'Took') '2 h 26 min, started Dec 19, 8:53 AM' 'all of it, without the days it was off'
    }
    It 'takes Reseal for done when that line is missing, and can learn about Reseal after the next start' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); Assert-Equal (& $send @($first, (& $win 2 resealed '2026-12-19T15:40:00Z')) '' $id) '1 started,2 provisioned'; Assert-Equal (Get-Line (Get-TdMessage -Run $script:LastAlert.Run -Type provisioned -TimeUtc $script:LastAlert.TimeUtc -Info $script:LastAlert.Info) 'Next') 'Reseal was pressed already. Hand it over.'
        $id = [guid]::NewGuid().ToString(); Assert-Equal (& $send @($first, (& $win 2 done '2026-12-19T15:30:00Z'), (& $say 3 $boot '2026-12-19T18:00:00Z'), (& $win 4 resealed '2026-12-19T15:40:00Z')) '' $id) '1 started,2 provisioned,4 continued'; Assert-Equal (Get-Row $id).AwayMinutes 140
        $id = [guid]::NewGuid().ToString(); Assert-Equal (& $send @($first, (& $win 2 done '2026-12-19T15:30:00Z'), (Ev 3 started '' '2026-12-19T15:50:00Z')) '' $id) '1 started,2 provisioned,3 continued' 'no Reseal at all'; Assert-Equal (Get-Row $id).AwayMinutes 20 'then the old estimate'
    }
    It 'reads the reason of a red screen the same with and without an error code' {
        Assert-Equal (& $mod { ConvertTo-TdPreText (Get-TdPreWhy 'Windows says pre-provisioning FAILED (red screen): error 0x80070020, after 1 min 27 s. (Log: x)') }) 'Error 0x80070020, after 1 min' 'only a code'
        foreach ($code in '', ' (error 0x80070020)') {
            $why = "preparing the computer failed at enrolling in Intune$code, after 1 min 27 s"; $line = "Windows says pre-provisioning FAILED (red screen): $why. (Log: Event Viewer Microsoft-Windows-Shell-Core/Operational, event 62407)"; $id = [guid]::NewGuid().ToString()
            Reset-Fake; Assert-Equal (& $send @(@($first, (& $win 2 started '2026-12-19T14:55:00Z')), (& $win 3 failed '2026-12-19T14:56:27Z' $line)) '' $id) '1 started,2 failed'; $i = $script:LastAlert
            $m = Get-TdMessage -Run $i.Run -Type failed -TimeUtc $i.TimeUtc -Info $i.Info -Detail $i.Detail; Assert-Equal "$($m.Title)|$(Get-Line $m 'Why')" "Pre-provisioning failed: LDRY-1|Preparing the computer stopped at enrolling in Intune$code, after 1 min"; Assert-Equal (& $mod { param($t) ConvertTo-TdPreText $t } "device setup failed$code, after 1 min 27 s") "Device setup stopped$code, after 1 min" 'no step known'; Assert-Equal (Get-Line $m 'Do this') 'Look at the red screen on the computer. Then start pre-provisioning again.'
            $l = & $live $id; Assert-Equal "$($l.status) $($l.stage) $($l.preFailed)" "failed Device setup $why"
        }
    }
    It 'says that pre-provisioning failed, with the reason of Windows, and takes it back when a new try works' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); Assert-Equal (& $send @(@($first, (& $win 2 started '2026-12-19T14:55:00Z')), (& $say 3 $apps), (& $say 4 $screens), (& $win 5 failed '2026-12-19T15:55:00Z' $red)) '' $id) '1 started,4 failed'; $i = $script:LastAlert
        $m = Get-TdMessage -Run $i.Run -Type failed -TimeUtc $i.TimeUtc -Info $i.Info -Detail $i.Detail; Assert-Equal $m.Title 'Pre-provisioning failed: LDRY-1'; Assert-Equal $m.Tone 'attention'; Assert-Equal (Get-Line $m 'Why') 'Category DeviceSetupCategory failed (error 0x87D1041C)'; Assert-True (-not (Get-Line $m 'Try'))
        Assert-Equal (Get-Line $m 'Do this') 'Look at the red screen on the computer. Then start pre-provisioning again.'; Assert-Equal @(Get-Lines $m | Where-Object { $_ -match '^(Person|Note):' }).Count 0
        Assert-True ((Get-TdMessage -Run $i.Run -Type failed -TimeUtc $i.TimeUtc -Info $i.Info -Detail $i.Detail -Details $false | ConvertTo-Json -Depth 8) -notmatch '87D1041C')
        $l = & $live $id; Assert-Equal "$($l.status) $($l.needsAttention) $($l.preProvisioned) $($l.preFailed) $($l.state)" 'failed True False Category DeviceSetupCategory failed (error 0x87D1041C) setup'
        $r = & $row $id; Assert-Equal (& $mod { param($r) Get-TdReportGroup $r } $r) 'attention'; $r.LastSeenUtc = [DateTime]::UtcNow.AddHours(-3).ToString('o'); Assert-Equal (& $mod { param($r) Test-TdQuietDue $r ([DateTimeOffset]::UtcNow) } $r) $false 'told already'
        Assert-Equal (& $send @((& $win 6 started '2026-12-19T16:00:00Z'), (& $win 7 done '2026-12-19T16:30:00Z')) '' $id) '2 provisioned'; $l = & $live $id; Assert-Equal "$($l.status) $($l.Contains('preFailed'))" 'ready False'; Assert-Equal (Get-Row $id).StartedUtc '2026-12-19T14:55:00Z'
        Assert-Equal (& $send @(, (& $win 8 failed '2026-12-19T16:31:00Z' $red)) '' $id) '' 'the green screen was there'
    }
    It 'falls back to the two lines when the log of Windows cannot be read, and says so on Live' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); Assert-Equal (& $send @(@($first, (& $win 2 unread '2026-12-19T15:01:00Z')), (Ev 3 check ok), (& $say 4 $apps), (& $say 5 $screens)) '' $id) '1 started,4 provisioned'; $l = & $live $id; Assert-Equal "$($l.preBy) $((Get-Row $id).StartedUtc)" 'touchdown 2026-12-19T15:00:00Z'
        # Windows can be read after all: one alert is enough, with the right time on Live.
        Assert-Equal (& $send @(, (& $win 6 done '2026-12-19T15:29:00Z')) '' $id) ''; $l = & $live $id; Assert-Equal "$($l.preBy) $($l.preparedAt)" 'windows 2026-12-19T15:29:00Z'
    }
    It 'puts such a line in the instant update of that same report' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); [void](& $send @(@($first, (Ev 2 check ok), (& $win 3 done '2026-12-19T15:29:00Z')), (& $win 4 resealed '2026-12-19T15:40:00Z' 'Reseal was pressed.')) '' $id)
        $p = (& $mod { param($r) ConvertTo-TdLivePush $r 3 } (& $row $id)).arguments[0]; Assert-Equal (@($p.log | ForEach-Object detail) -join '|') 'Reseal was pressed.'; Assert-Equal "$($p.run.status) $($p.run.preBy) $($p.run.resealedAt)" 'ready windows 2026-12-19T15:40:00Z'
    }
    It 'does not believe a start from while the clock was wrong, or a mark from somebody at the desktop' {
        Reset-Fake; foreach ($t in '2026-12-19T09:00:00Z', '2026-12-19T15:10:00Z') { $id = [guid]::NewGuid().ToString(); [void](& $send @($first, (& $win 2 started $t)) '' $id); Assert-Equal (Get-Row $id).StartedUtc '2026-12-19T15:00:00Z' $t }
        $id = [guid]::NewGuid().ToString(); Assert-Equal (& $send @($first, (Ev 2 started), (& $win 3 done '2026-12-19T15:30:00Z'), (& $win 4 failed '2026-12-19T15:31:00Z' $red)) 'pat@contoso.example' $id) '1 started'
        # A report without news keeps what is known.
        $id = [guid]::NewGuid().ToString(); [void](& $send @(@($first, (& $win 2 started '2026-12-19T14:55:00Z')), @()) '' $id); $r = Get-Row $id; Assert-Equal $r.StartedUtc '2026-12-19T14:55:00Z'; Assert-True ($r.PreJson -match '"by":"windows"')
    }
    It 'still says that pre-provisioning failed when the new try is in the same report' {
        # Without a network the lines wait, and then come all at once.
        Reset-Fake; $id = [guid]::NewGuid().ToString(); [void](Send-Report @($first, (& $win 2 started '2026-12-19T14:55:00Z'), (& $win 3 failed '2026-12-19T15:20:00Z' $red), (& $win 4 started '2026-12-19T15:25:00Z'), (& $win 5 done '2026-12-19T15:50:00Z')) $id @{ user = ''; startedUtc = '2026-12-19T15:00:00Z' })
        $s = @((Get-Sent) | Where-Object Queue -eq 'touchdown-notify' | ForEach-Object Message); Assert-Equal ($s.Type -join ',') 'started,failed,provisioned'
        $m = Get-TdMessage -Run $s[1].Run -Type failed -TimeUtc $s[1].TimeUtc -Info $s[1].Info -Detail $s[1].Detail; Assert-Equal $m.Title 'Pre-provisioning failed: LDRY-1'; Assert-Equal (Get-Line $m 'Why') 'Category DeviceSetupCategory failed (error 0x87D1041C)'
        Assert-Equal (Get-TdMessage -Run $s[1].Run -Type failed -TimeUtc $s[1].TimeUtc -Info $s[1].Info -Detail $s[1].Detail -Wording ([pscustomobject]@{ Title = '{device}: {error}' })).Title 'LDRY-1: Category DeviceSetupCategory failed (error 0x87D1041C)' 'the text of the owner, without where the line came from'
        $l = & $live $id; Assert-Equal "$($l.status) $($l.Contains('preFailed'))" 'ready False'
    }
    It 'counts the same mark once, whatever comes again or late' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); Assert-Equal (& $send @($first, (& $win 2 started '2026-12-19T14:55:00Z'), (& $win 3 failed '2026-12-19T15:20:00Z' $red), (& $win 4 failed '2026-12-19T15:20:05Z' $red)) '' $id) '1 started,3 failed' 'one red screen'
        Assert-Equal (& $send @((& $win 5 started '2026-12-19T15:25:00Z'), (& $win 6 failed '2026-12-19T15:45:00Z' $red)) '' $id) '2 failed' 'a new try that fails is a new one'
        $id = [guid]::NewGuid().ToString(); [void](& $send @($first, (& $win 2 resealed '2026-12-19T15:40:00Z'), (& $win 3 done '2026-12-19T15:30:00Z'), (& $win 4 resealed '2026-12-19T15:45:00Z')) '' $id); $l = & $live $id; Assert-Equal "$($l.preparedAt) $($l.resealedAt)" '2026-12-19T15:30:00Z 2026-12-19T15:40:00Z' 'the green screen was before Reseal'
        # A line about a restart from before Reseal that comes after it is not the next start.
        Assert-Equal (& $send @(, (& $say 5 $boot '2026-12-19T15:10:00Z')) '' $id) ''; Assert-Equal (& $send @(, (& $say 6 $boot '2026-12-19T18:40:00Z')) '' $id) '1 continued'; Assert-Equal (Get-Row $id).AwayMinutes 180
    }
    It 'goes on after the red screen when the setup screen starts again, and keeps the failure in the log and the tries' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $again = 'The setup screen started again after the red screen. (Log: Event Viewer Microsoft-Windows-Shell-Core/Operational, event 62407)'
        Assert-Equal (& $send @(@($first, (& $win 2 started '2026-12-19T14:55:00Z')), (& $win 3 failed '2026-12-19T15:20:00Z' $red), (& $win 4 again '2026-12-19T15:25:00Z' $again)) '' $id) '1 started,2 failed'
        $l = & $live $id; Assert-Equal "$($l.status) $($l.needsAttention) $($l.Contains('preFailed')) $($l.preProvisioned)" 'progress False False False'; $r = Get-Row $id; Assert-Equal "$($r.Tries) $($r.StartedUtc)" 'pre:1:3 2026-12-19T14:55:00Z'; Assert-True ($r.SetupLogJson -match 'FAILED \(red screen\)')
        # An older mark that comes late changes nothing, and the next red screen is the second try.
        Assert-Equal (& $send @(@((& $win 5 failed '2026-12-19T15:45:00Z' $red), (& $win 6 again '2026-12-19T15:25:00Z' $again)), (& $win 7 again '2026-12-19T15:50:00Z' $again), (& $win 8 done '2026-12-19T16:10:00Z')) '' $id) '1 failed,3 provisioned'; Assert-Equal (Get-Row $id).Tries 'pre:1:3,pre:2:5'; Assert-Equal (& $live $id).status 'ready'
        $id = [guid]::NewGuid().ToString(); [void](& $send @($first, (& $win 2 again '2026-12-19T15:25:00Z' $again)) '' $id); Assert-Equal (Get-Row $id).PreJson '' 'without a red screen it says nothing'
    }
    It 'counts a second pre-provisioning after the green screen from its own start, and tells it again' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); Assert-Equal (& $send @(@($first, (& $win 2 started '2026-12-19T14:55:00Z'), (& $win 3 failed '2026-12-19T15:10:00Z' $red)), (& $win 4 started '2026-12-19T15:12:00Z'), (& $win 5 done '2026-12-19T15:30:00Z'), (& $win 6 resealed '2026-12-19T15:40:00Z'), (& $say 7 $boot '2026-12-20T09:00:00Z')) '' $id) '1 started,1 failed,3 provisioned,5 continued'
        Assert-Equal (& $send @(, (& $win 8 started '2026-12-20T09:30:00Z')) '' $id) ''; $l = & $live $id; $r = Get-Row $id
        Assert-Equal "$($l.status) $($l.preProvisioned) $($l.Contains('preparedAt')) $($l.Contains('resealedAt'))" 'progress False False False'; Assert-Equal "$($r.StartedUtc) $($r.ProvisionedSeq) $($r.ContinuedSeq) $($r.AwayMinutes) [$($r.ProvisionedUtc)] [$($r.Tries)]" '2026-12-20T09:30:00Z 0 0 0 [] []'
        # Lines of the time before come once more, and count for nothing.
        Assert-Equal (& $send @(, @((& $win 9 started '2026-12-19T15:12:00Z'), (& $win 10 done '2026-12-19T15:30:00Z'), (& $win 11 resealed '2026-12-19T15:40:00Z'))) '' $id) ''; Assert-Equal (& $live $id).status 'progress'
        Assert-Equal (& $send @((& $win 12 failed '2026-12-20T09:50:00Z' $red), (& $win 13 started '2026-12-20T09:55:00Z'), (& $win 14 done '2026-12-20T10:15:00Z')) '' $id) '1 failed,3 provisioned'; $i = $script:LastAlert; $m = Get-TdMessage -Run $i.Run -Type provisioned -TimeUtc $i.TimeUtc -Info $i.Info; Assert-Equal (Get-Line $m 'Took') '45 min' 'without the time before'
        Assert-Equal (Get-Row $id).Tries 'pre:1:12'; $l = & $live $id; Assert-Equal "$($l.status) $($l.preProvisioned) $($l.preparedAt)" 'ready True 2026-12-20T10:15:00Z'
        Assert-Equal (& $send @((& $win 15 resealed '2026-12-20T10:20:00Z'), (& $say 16 $boot '2026-12-22T10:20:00Z')) '' $id) '2 continued'; Assert-Equal (Get-Row $id).AwayMinutes 2880
        # Both in one report: one alert, for the second.
        $id = [guid]::NewGuid().ToString(); Assert-Equal (& $send @(, @($first, (& $win 2 started '2026-12-19T14:55:00Z'), (& $win 3 done '2026-12-19T15:30:00Z'), (& $win 4 started '2026-12-19T16:00:00Z'), (& $win 5 done '2026-12-19T16:30:00Z'))) '' $id) '1 started,1 provisioned'; Assert-Equal (Get-Row $id).ProvisionedSeq 5
    }
    It 'knows its own line about the apps with its new source, and never calls a waiting computer silent' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $own = "All 2 of 2 apps are installed. Device setup is done. (Log: Touchdown's own checklist, not Windows)"
        Assert-Equal (& $send @(@($first, (Ev 2 check ok), (& $say 3 $own)), (& $say 4 $screens)) '' $id) '1 started,2 provisioned'; Assert-True ((Get-Row $id).StatsJson -match '"device":'); Assert-Equal (& $mod { param($t) Step-TdProvisioned 'screens' $t } ($own -replace 'not Windows', 'not Windows, time estimated')) 'done'
        $r = & $row $id; $r.LastSeenUtc = [DateTime]::UtcNow.AddDays(-25).ToString('o'); Assert-Equal @(ConvertTo-TdLiveRun @($r))[0].status 'ready'; Assert-Equal (& $mod { param($r) Test-TdQuietDue $r ([DateTimeOffset]::UtcNow) } $r) $false
    }
    It 'ignores the marks in a setup where the person is known from the start' {
        Reset-Fake; $known = Ev 1 setup; $known.about = $about; $marks = (& $win 2 started '2026-12-19T14:00:00Z'), (& $win 3 failed '2026-12-19T15:20:00Z' $red), (& $win 4 done '2026-12-19T15:30:00Z'), (& $win 5 resealed '2026-12-19T15:40:00Z'), (& $say 6 $boot '2026-12-19T16:00:00Z')
        foreach ($x in @('jdoe@x.com', $first), @('', $known)) {
            $id = [guid]::NewGuid().ToString(); Assert-Equal (& $send @(, $x[1]) $x[0] $id) '1 started'
            foreach ($e in $marks) { Assert-Equal (& $send @(, $e) $x[0] $id) '' $e.itemId; Assert-Equal (& $live $id).status 'progress' $e.itemId }
            $r = Get-Row $id; Assert-Equal "$($r.StartedUtc) $($r.ProvisionedSeq) $($r.AwayMinutes) $($r.Provisioned)" '2026-12-19T15:00:00Z 0 0 person'
        }
        # The person of a pre-provisioned computer can be known by the time the last lines get through.
        $id = [guid]::NewGuid().ToString(); [void](& $send @($first, (& $win 2 done '2026-12-19T15:30:00Z')) '' $id); Assert-Equal (& $send @(, @((& $win 3 resealed '2026-12-19T15:40:00Z'), (& $say 4 $boot '2026-12-19T16:40:00Z'))) 'jdoe@x.com' $id) '1 continued'; Assert-Equal (Get-Row $id).AwayMinutes 60
    }
    It 'shows the failed step on Live and clears it with a new try or a later success' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $bad = 'Windows says pre-provisioning FAILED (red screen): device setup failed at the apps, 0 of 1 installed, after 8 min 10 s.'
        [void](& $send @(@($first, (& $win 2 started '2026-12-19T14:55:00Z')), (& $win 3 failed '2026-12-19T15:20:00Z' $bad), (Ev 4 check ok '2026-12-19T15:22:00Z')) '' $id)
        $l = & $live $id; Assert-Equal "$($l.status) $($l.stage) $($l.checks[0].status)" 'failed Apps ok' 'the app is there, and it is still the step that failed'; Assert-True ($l.stagePercent -lt 50) "$($l.stagePercent)"
        [void](& $send @(, (& $win 5 started '2026-12-19T15:30:00Z')) '' $id); $l = & $live $id; Assert-Equal "$($l.status) $($l.stage)" 'progress Desktop'
        [void](& $send @(, (& $win 6 done '2026-12-19T15:40:00Z')) '' $id); $l = & $live $id; Assert-Equal "$($l.status) $($l.stage)" 'ready Desktop'
    }
    It 'never reads the reason of Windows as news about an app' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); [void](& $send @($first, (& $win 2 started '2026-12-19T14:55:00Z'), (& $win 3 failed '2026-12-19T15:20:00Z' 'Windows says pre-provisioning FAILED (red screen): An app took too long to install.')) '' $id)
        Assert-Equal @((& $live $id).now.wrong).Count 0; Assert-Equal (& $live $id).preFailed 'An app took too long to install'
    }
    & $mod { Set-Item function:script:Get-TdWebhook $script:HookBefore }
}
Describe 'One look without marks' {
    $run = { param($Type, $Log = @()) $r = & $mod { param($t) New-TdSampleRun $t } $Type; if ($Log.Count) { $n = 0; $r.SetupLogJson = ConvertTo-Json @($Log | ForEach-Object { $n++; $e = @{ seq = $n; timeUtc = '2026-01-15T15:10:00Z'; type = 'info'; itemId = ''; status = ''; detail = 'x' }; foreach ($k in $_.Keys) { $e[$k] = $_[$k] }; $e }) -Compress }; $r }
    $three = { param($m) @(ConvertTo-TdTeamsBody $m; ConvertTo-TdSlackBody $m; ConvertTo-TdEmailBody $m @('it@x.com')) | ForEach-Object { [Net.WebUtility]::HtmlDecode(($_ | ConvertTo-Json -Depth 20)) } }
    It 'has no emoji or symbol in any alert, in any channel, also when things went wrong' {
        Assert-True ("$([char]0x2705)" -match $marks -and "$([char]0x26A0)" -match $marks -and "$([char]0x23F3)" -match $marks -and [char]::ConvertFromUtf32(0x1F680) -match $marks) 'the check itself works'
        $bad = @{ detail = 'Zoom FAILED to install.' }, @{ detail = "Script 'A' finished: Failed." }, @{ detail = "Script 'B' started." }; $n = 0
        foreach ($type in & $mod { $script:MessageTypes }) { foreach ($log in @(), $bad) { foreach ($safe in '{"TPM":"on","Secure Boot":"off","BitLocker":"encrypting now"}', '{}') { foreach ($details in $true, $false) {
            $r = & $run $type $log; $r.SecurityJson = $safe; if ($type -eq 'completed' -and $log.Count) { $r.Decision = 'declined' }; if ($type -eq 'failed' -and $log.Count) { $r | Add-Member PreFailed 'device setup failed at the apps, after 0 min 2 s' }
            foreach ($x in & $three (Get-TdMessage -Run $r -Type $type -TimeUtc '2026-01-15T16:10:00Z' -Details $details -PersonDiffers $true -LiveUrl 'https://live.example')) { $n++; Assert-True ($x -notmatch $marks) "$type $x"; Assert-True ($x -notmatch '"emoji": true') $type }
        } } } }
        Assert-Equal $n 216; foreach ($x in & $three (& $mod { New-TdTestMessage ([pscustomobject]@{ name = 'IT'; types = @($script:TypeNames.Keys) }) })) { Assert-True ($x -notmatch $marks) $x }
        foreach ($f in 'Messages', 'Report') { Assert-True ([IO.File]::ReadAllText("$root\Relay\Modules\Touchdown.Relay\Touchdown.$f.ps1") -notmatch "$marks|u\{2|u\{1F") "$f has none to send" }
    }
    It 'has one list of names, the same on the Settings page' {
        $names = & $mod { $script:TypeNames }; Assert-Equal ($names.Values -join '|') 'Autopilot enrollment started|Pre-provisioning completed|Setup resumed|Ready to work|Running late|Setup failed|No contact|Policy accepted|Policy declined|Daily summary'
        $page = [IO.File]::ReadAllText("$root\LiveView\Builder\index.html"); foreach ($k in $names.Keys) { Assert-True ($page.Contains("['$k', '$($names[$k])']")) $k }
    }
    It 'never has a person in what a phone shows first' {
        foreach ($own in $null, [pscustomobject]@{ Title = '{device} of {user}' }, [pscustomobject]@{ Title = 'Done, {email}' }) { foreach ($type in & $mod { $script:MessageTypes }) {
            $m = Get-TdMessage -Run (& $run $type) -Type $type -TimeUtc '2026-01-15T16:10:00Z' -Wording $own; $s = ConvertTo-TdSlackBody $m; Assert-True ("$($s.text) $((ConvertTo-TdEmailBody $m @('it@x.com')).message.subject)" -notmatch 'pat') "$type $($s.text)"; Assert-True ($s.text.Contains('CONTOSO-PC-01'))
            if ($own -and $type -eq 'failed') { Assert-True ($m.Title -match 'pat@contoso') 'the message itself still has the title of the owner' }
        } }
    }
    It 'says how often it failed, and that a try failed right away' {
        $new = @{ itemId = 'win:pre:started' }; $red = @{ itemId = 'win:pre:failed' }; $made = { param($Log, $Seq, $Why) $r = & $run failed $Log; if ($Why) { $r | Add-Member PreFailed $Why }; Get-TdMessage -Run $r -Type failed -TimeUtc '2026-01-15T16:10:00Z' -Info (New-TdMessageInfo -Run $r -Type failed -Seq $Seq) }
        $made = { param($Log, $Seq, $Why) $r = & $run failed $Log; $r | Add-Member Tries 'pre:1:2,pre:2:5,own:1:6'; if ($Why) { $r | Add-Member PreFailed $Why }; Get-TdMessage -Run $r -Type failed -TimeUtc '2026-01-15T16:10:00Z' -Info (New-TdMessageInfo -Run $r -Type failed -Seq $Seq) }
        $log = $new, $red, $red, $new, $red; $first = & $made $log 2 'device setup failed at the apps, 1 of 4 installed, after 7 min 56 s'; Assert-Equal (Get-Line $first 'Why') 'Device setup stopped at the apps, 1 of 4 installed, after 8 min'; Assert-True (-not (Get-Line $first 'Try')); Assert-Equal (Get-Line $first 'Do this') 'Check the apps in Intune, then start pre-provisioning again.'
        $m = & $made $log 5 'device setup failed at the apps, after 0 min 2 s'; Assert-Equal $m.Title 'Pre-provisioning failed: CONTOSO-PC-01'; Assert-Equal (Get-Lines $m)[0] 'Why: Device setup stopped at the apps, right away'; Assert-Equal (Get-Lines $m)[1] 'Try: 2' 'the same red screen twice is one try'
        Assert-True (-not (Get-Line (& $made @() 6) 'Try')) 'pre-provisioning is not a try of the setup after it'
    }
}
Describe '"Policy accepted" next to "Ready to work"' {
    & $mod { $script:HookBefore = ${function:script:Get-TdWebhook}; $script:RunBefore = ${function:script:Get-TdRun}
        function script:Get-TdWebhook { [pscustomobject]@{ name = 'both'; kind = 'teams'; url = 'https://contoso.webhook.office.com/both'; types = 'completed', 'accepted' }; [pscustomobject]@{ name = 'hr'; kind = 'slack'; url = 'https://hooks.slack.com/services/T0/B0/hr'; types = , 'accepted' } } }
    $new = { Reset-Fake; [void](Get-Sent); [guid]::NewGuid().ToString() }; $open = @((Ev 1 started), (Ev 2 check ok), (Ev 3 completed)); $yes = New-Answer 4 accepted $policy; $end = Ev 5 done
    $sent = { , @((Get-Sent) | Where-Object Queue -eq 'touchdown-notify') }; $say = { param($All) @($All | ForEach-Object { "$($_.Message.Webhook) $($_.Message.Type)$(if ($_.PSObject.Properties['Wait']) { ' waits' })" }) -join ', ' }
    $try = { param($M) Send-TdNotification ($M | ConvertTo-Json -Depth 8 | ConvertFrom-Json -AsHashtable) }; $held = { param($All) @($All | Where-Object { $_.PSObject.Properties['Wait'] })[0].Message }
    It 'leaves it out where the answer was told already, in one report or in two, and still tells HR' {
        foreach ($reports in @(, @($open + $yes + $end)), @(($open + $yes), @($end))) {
            $id = & $new; $q = @(foreach ($r in $reports) { [void](Send-Report $r $id); & $sent }) | ForEach-Object { $_ }; Assert-Equal (& $say $q) 'both accepted waits, hr accepted, both completed'; Assert-Equal @($q | Where-Object { $_.PSObject.Properties['Wait'] })[0].Wait 600
            Assert-Equal (& $try (& $held $q)) $false; Assert-Equal (& $try $q[1].Message) $true 'HR'; Assert-Equal (& $try $q[2].Message) $true
            [void](Send-Report (Ev 6 info) $id); Assert-Equal (& $try (& $held $q)) $false 'a later report keeps the mark'
        }
    }
    It 'leaves it out when the answer came after the finish in the same report, also when the computer sends that report again' {
        $late = New-Answer 5 accepted $policy; $id = & $new; [void](Send-Report ($open + (Ev 4 done) + $late) $id); $q = & $sent; Assert-Equal (& $say $q) 'both completed, both accepted waits, hr accepted'; Assert-Equal (& $try (& $held $q)) $false; Assert-Equal (& $try $q[2].Message) $true 'HR'
        $id = & $new; & $mod { $script:LateBefore = ${function:script:Add-TdLateAlert}; $script:QueueBefore = ${function:script:Add-TdQueueMessage}; function script:Add-TdLateAlert { throw 'the queue is down' }; function script:Add-TdQueueMessage { param($Queue, $Message) if ($Queue -eq 'touchdown-notify' -and $Message.Type -eq 'accepted') { throw 'the queue is down' }; $script:Sent.Add([pscustomobject]@{ Queue = $Queue; Message = $Message }) } }
        try { Assert-Throws { Send-Report ($open + (Ev 4 done) + $late) $id 3>$null } '*queue is down*' } finally { & $mod { Set-Item function:script:Add-TdLateAlert $script:LateBefore; Set-Item function:script:Add-TdQueueMessage $script:QueueBefore } }
        Assert-Equal (& $say (& $sent)) 'both completed'; [void](Send-Report ($open + (Ev 4 done) + $late) $id); $q = & $sent; Assert-Equal (& $say $q) 'both accepted waits, hr accepted'; Assert-Equal (& $try (& $held $q)) $false
    }
    It 'sends it when "Ready to work" does not come, or came before the answer' {
        $id = & $new; [void](Send-Report ($open + $yes) $id); $m = & $held (& $sent); Assert-Equal (& $try $m) $true 'the window is still open'
        $id = & $new; [void](Send-Report ($open + (Ev 4 done)) $id); Assert-Equal (& $say (& $sent)) 'both completed'; [void](Send-Report (New-Answer 5 accepted $policy) $id); Assert-Equal (& $say (& $sent)) 'both accepted, hr accepted' 'right away'
    }
    It 'sends it when anything is not sure' {
        $ready = { $id = & $new; [void](Send-Report ($open + $yes + $end) $id); $script:Ran = Get-Row $id; & $held (& $sent) }
        $m = & $ready; $script:Ran.ReadyTo = ''; Assert-Equal (& $try $m) $true 'no mark'; $m = & $ready; $script:Ran.ReadyTo = '["other"]'; Assert-Equal (& $try $m) $true 'another place'
        $m = & $ready; $script:Ran.Decision = 'declined'; Assert-Equal (& $try $m) $true 'the answer changed'; $m = & $ready; $script:Ran.ToldRecord = 'another'; Assert-Equal (& $try $m) $true 'another answer'; $m = & $ready; & $mod { $script:HookHere = ${function:script:Get-TdWebhook}; function script:Get-TdWebhook { [pscustomobject]@{ name = 'both'; kind = 'teams'; url = 'https://contoso.webhook.office.com/both'; types = 'completed', 'accepted'; hide = , 'policy' } } }; try { Assert-Equal (& $try $m) $true 'the place hides the policy by now' } finally { & $mod { Set-Item function:script:Get-TdWebhook $script:HookHere } }
        $m = & $ready; try { & $mod { function script:Get-TdRun { throw 'no answer' } }; Assert-Equal (& $try $m 3>$null) $true 'the table does not answer' } finally { & $mod { Set-Item function:script:Get-TdRun $script:RunBefore } }
        $m = & $ready; $m.Run.RowKey = [guid]::NewGuid().ToString(); Assert-Equal (& $try $m) $true 'no such run'
    }
    It 'loses neither when queueing "Ready to work" fails, and the computer sends it again' {
        $id = & $new; & $mod { $script:QueueBefore = ${function:script:Add-TdQueueMessage}; function script:Add-TdQueueMessage { param($Queue, $Message) if ($Queue -eq 'touchdown-notify' -and $Message.Type -eq 'completed') { throw 'the queue is down' }; $script:Sent.Add([pscustomobject]@{ Queue = $Queue; Message = $Message }) } }
        try { Assert-Throws { Send-Report ($open + $yes + $end) $id 3>$null } '*queue is down*' } finally { & $mod { Set-Item function:script:Add-TdQueueMessage $script:QueueBefore } }
        $m = & $held (& $sent); Assert-Equal (& $try $m) $true 'nobody was told yet'
        [void](Send-Report ($open + $yes + $end) $id); Assert-Equal (& $say (& $sent)) 'both completed'; Assert-Equal (& $try $m) $false
    }
    It 'does not wait at a place that hides the policy, or when the name is not the primary user' {
        & $mod { $script:HookHere = ${function:script:Get-TdWebhook}; function script:Get-TdWebhook { [pscustomobject]@{ name = 'both'; kind = 'teams'; types = 'completed', 'accepted'; hide = , 'policy' } } }
        try { $id = & $new; [void](Send-Report ($open + $yes) $id); Assert-Equal (& $say (& $sent)) 'both accepted' } finally { & $mod { Set-Item function:script:Get-TdWebhook $script:HookHere } }
        & $mod { $script:UserBefore = ${function:script:Compare-TdUser}; function script:Compare-TdUser { [ordered]@{ result = 'different'; note = 'No.'; claimedByComputer = 'jdoe@x.com'; primaryUserInIntune = 'sam@x.com' } } }
        try { $id = & $new; [void](Send-Report ($open + $yes) $id); Assert-Equal (& $say (& $sent)) 'both accepted, hr accepted' } finally { & $mod { Set-Item function:script:Compare-TdUser $script:UserBefore } }
    }
    It 'waits the same way when the list of places could not be read at first' {
        & $mod { $script:HookHere = ${function:script:Get-TdWebhook}; function script:Get-TdWebhook { throw 'no list' } }; $id = & $new
        try { [void](Send-Report ($open + $yes) $id 3>$null) } finally { & $mod { Set-Item function:script:Get-TdWebhook $script:HookHere } }
        $q = @((& $sent) | Where-Object { $_.Message.Type -eq 'accepted' }); Assert-Equal $q.Count 1; Assert-Equal (& $try $q[0].Message) $false; Assert-Equal (& $say (& $sent)) 'both accepted waits, hr accepted'
    }
    & $mod { Set-Item function:script:Get-TdWebhook $script:HookBefore }
}
Describe 'How a setup finished' {
    & $mod { $script:HookBefore = ${function:script:Get-TdWebhook}; $script:RunBefore = ${function:script:Get-TdRun}
        function script:Get-TdWebhook { [pscustomobject]@{ name = 'it'; kind = 'teams'; url = 'https://contoso.webhook.office.com/it'; types = 'completed', 'accepted' }; [pscustomobject]@{ name = 'bad'; kind = 'slack'; url = 'https://hooks.slack.com/services/T0/B0/bad'; types = 'overdue', 'failed' }; [pscustomobject]@{ name = 'hr'; kind = 'slack'; url = 'https://hooks.slack.com/services/T0/B0/hr'; types = , 'accepted' } } }
    $say = { param($Seq, $Text) @{ seq = $Seq; type = 'info'; timeUtc = '2026-12-19T15:04:00Z'; itemId = ''; status = ''; detail = $Text } }
    $two = @{ items = @(@{ id = 'a'; name = 'Item A'; required = $true; group = 'app' }, @{ id = 'b'; name = 'Zoom'; required = $false; group = 'app' }) }; $b = { param($Seq, $Status) $e = Ev $Seq check $Status; $e.itemId = 'b'; $e }
    $sent = { @((Get-Sent) | Where-Object Queue -eq 'touchdown-notify') }
    $who = { param($Q) @($Q | ForEach-Object { "$($_.Message.Webhook) $($_.Message.Type)$(if ($_.Message.Trouble) { '!' })" }) -join ', ' }
    $made = { param($Q, $Details = $true, $Wording) $x = @($Q | Where-Object { $_.Message.Type -eq 'completed' })[0].Message | ConvertTo-Json -Depth 8 | ConvertFrom-Json -DateKind String; Get-TdMessage -Run $x.Run -Type completed -Detail $x.Detail -TimeUtc $x.TimeUtc -Info $x.Info -Details $Details -Trouble $x.Trouble -Wording $Wording }
    # One setup that ends with these lines. Everything else went well.
    $end = { param($Lines = @(), $More = $two, $Zoom = 'ok', $Last = @()) Reset-Fake; [void](Get-Sent); $script:Id = [guid]::NewGuid().ToString(); $n = 3; $e = @((Ev 1 started), (Ev 2 check ok), (& $b 3 $Zoom)); foreach ($x in $Lines) { $n++; $e += & $say $n $x }; $e += Ev ($n + 1) completed; $n++; foreach ($x in $Last) { $n++; $x = $x + @{}; $x.seq = $n; $e += $x }; [void](Send-Report ($e + (Ev ($n + 1) done)) $script:Id $More); $script:N = $n + 1; & $sent }
    $live = { @(ConvertTo-TdLiveRun @(Get-Row $script:Id))[0] }
    It 'is ready only when nothing is wrong, and what nobody knows is not a problem' {
        $b2 = 'Disk encryption (BitLocker): '
        foreach ($good2 in @(), @("${b2}encrypting now."), @("${b2}done, protection is not on yet."), @("${b2}done, protection is on.", 'Secure Boot is on.', 'Security chip (TPM): version 2.0, on.'), @("${b2}something new."), @("Script 'A' started."), @("Script 'A' finished: Failed.", "Script 'A' finished: Success."), @('Slack installer ended with code 1603.', 'Slack finished installing.')) {
            $q = @(& $end $good2); Assert-Equal (& $who $q) 'it completed' "$good2"; $m = & $made $q; Assert-Equal "$($m.Title) $($m.Tone)" 'Ready to work: LDRY-1 good' "$good2"; Assert-True (-not (Get-Line $m 'Do this')); Assert-Equal (Get-Row $script:Id).Finish 'ready'; Assert-True (-not (& $live).Contains('problems'))
        }
        Assert-True (-not (Get-Line (& $made @(& $end @("${b2}something new."))) 'Security')) 'and it is not called fine'
        # Encrypted without its protection is no problem, but everybody can see it. Turned off is one.
        foreach ($x in @('done, protection is not on yet', 'BitLocker not on yet', 'ready', 0), @('encrypting now', 'BitLocker encrypting', 'ready', 0), @('paused', 'BitLocker paused', 'problems', 1), @('not encrypted yet', 'BitLocker not encrypted yet', 'problems', 1)) {
            Assert-Equal (Get-Line (& $made @(& $end @(, "$b2$($x[0])."))) 'Security') $x[1]; $r = Get-Row $script:Id; Assert-Equal "$($r.Finish) $([int](& $live).Contains('problems')) $([int](& $mod { param($r) ConvertTo-TdMetric -Run $r -Now ([DateTimeOffset]::UtcNow) } $r).Problems)" "$($x[2]) $($x[3]) $($x[3])" $x[0]
        }
        $q = @(& $end @("${b2}done, protection is not on yet.", 'Secure Boot is OFF.')); Assert-Equal (Get-Line (& $made $q) 'Security') 'Secure Boot off, BitLocker not on yet'; Assert-Equal (Get-Line (& $made $q) 'Do this') "Turn on Secure Boot in the computer's BIOS settings."
    }
    It 'says for each kind of problem what is wrong first, and what to do' {
        foreach ($x in @('Zoom installer ended with code 1603.', 'Apps: 1 of 2 installed, Zoom failed', "Restart the computer. If it fails again, look at the app's install log."), @('Slack FAILED to install.', 'Apps: 2 of 3 installed, Slack failed', 'Restart the computer, then check the app in Intune.'), @("Script 'Map drives' finished: Failed.", 'Scripts: 0 of 1, Map drives failed', 'Check the script in Intune.'),
            @('Secure Boot is OFF.', 'Security: Secure Boot off', "Turn on Secure Boot in the computer's BIOS settings."), @('Security chip (TPM): NOT found.', 'Security: TPM not found', "Turn on TPM in the computer's BIOS settings."), @('Disk encryption (BitLocker): not encrypted yet.', 'Security: BitLocker not encrypted yet', 'Check the disk encryption policy in Intune.'), @('Disk encryption (BitLocker): paused.', 'Security: BitLocker paused', 'Check the disk encryption policy in Intune.')) {
            $q = @(& $end @(, $x[0]) $two $(if ($x[0] -like 'Zoom*') { 'late' } else { 'ok' })); Assert-Equal (& $who $q) 'it completed!, bad completed!' $x[0]; $m = & $made $q; Assert-Equal "$($m.Title) $($m.Tone)" 'Finished with problems: LDRY-1 warning' $x[0]
            $l = Get-Lines $m; Assert-Equal $l[0] $x[1]; Assert-Equal $l[1] "Do this: $($x[2])"; Assert-Equal "$((Get-Row $script:Id).Finish) $((& $live).status) $((& $live).problems)" 'problems finished True'
            $hr = & $made $q $false; Assert-Equal $hr.Title $m.Title; Assert-Equal (Get-Line $hr 'Do this') 'Ask IT for the reason.'; Assert-True (($hr | ConvertTo-Json -Depth 8) -notmatch '1603|Map drives|Secure Boot|BitLocker|TPM|Slack') $x[0]
        }
    }
    It 'counts an optional app that is missing, and a step the person did not do' {
        foreach ($s in 'late', 'waiting') { $m = & $made @(& $end @() $two $s); Assert-Equal "$($m.Title)|$(@(Get-Lines $m)[0])" 'Finished with problems: LDRY-1|Apps: 1 of 2 installed, Zoom still open' $s }
        $step = @{ items = @(@{ id = 'a'; name = 'Item A'; required = $true; group = 'app' }, @{ id = 'b'; name = 'OneDrive'; required = $false; setup = $false; group = 'person' }) }; $m = & $made @(& $end @() $step late); Assert-Equal @(Get-Lines $m)[0] 'After sign-in: 0 of 1 done, OneDrive still open'; Assert-Equal (Get-Line $m 'Do this') 'Ask the person to finish OneDrive.'
    }
    It 'counts the policy only when it has to be answered' {
        $no = New-Answer 0 declined $policy
        foreach ($must in $true, $false) {
            & $mod { param($m) $script:MustWas = ${function:script:Get-TdChecklist}; $script:MustNow = $m; function script:Get-TdChecklist { [pscustomobject]@{ Json = [pscustomobject]@{ accept = [pscustomobject]@{ mustAnswer = $script:MustNow } } } } } $must
            try { foreach ($last in @(), @(, $no)) { $m = & $made @(& $end @() $two ok $last); Assert-Equal $m.Title "$(if ($must) { 'Finished with problems' } else { 'Ready to work' }): LDRY-1" "$must $($last.Count)"; Assert-Equal (Get-Line $m 'Policy') $(if ($must -or $last.Count) { 'Not accepted yet' }); if ($must) { Assert-Equal (Get-Line $m 'Do this') 'Talk to the person. The policy comes back at the next sign-in.' } } }
            finally { & $mod { Set-Item function:script:Get-TdChecklist $script:MustWas } }
        }
        & $mod { $script:MustWas = ${function:script:Get-TdChecklist}; function script:Get-TdChecklist { throw 'no answer' } }; try { Assert-Equal (& $made @(& $end 3>$null)).Title 'Ready to work: LDRY-1' 'nobody knows' } finally { & $mod { Set-Item function:script:Get-TdChecklist $script:MustWas } }
    }
    It 'sends "Ready to work" once when the answer was all that was missing, and then no "Policy accepted" there' {
        & $mod { $script:MustWas = ${function:script:Get-TdChecklist}; function script:Get-TdChecklist { [pscustomobject]@{ Json = [pscustomobject]@{ accept = [pscustomobject]@{ mustAnswer = $true } } } } }
        try {
            Assert-Equal (& $who @(& $end)) 'it completed!, bad completed!'; Assert-Equal (Get-Row $script:Id).ReadyTo '' 'that one had no answer in it'
            [void](Send-Report (New-Answer ($script:N + 1) accepted $policy) $script:Id $two); $q = @(& $sent); Assert-Equal ((& $who $q) -split ', ' | Sort-Object | Join-String -Separator ', ') 'bad completed, hr accepted, it accepted, it completed'
            $m = & $made $q; Assert-Equal $m.Title 'Ready to work: LDRY-1'; Assert-True ((Get-Line $m 'Policy') -like 'Accepted by jdoe*'); Assert-Equal "$((Get-Row $script:Id).Finish) $((Get-Row $script:Id).ReadyTo)" 'ready ["it","bad"]'
            foreach ($x in $q) { Assert-Equal (Send-TdNotification ($x.Message | ConvertTo-Json -Depth 8 | ConvertFrom-Json -AsHashtable)) ("$($x.Message.Webhook) $($x.Message.Type)" -ne 'it accepted') "$($x.Message.Webhook) $($x.Message.Type)" }
            [void](Get-Sent); [void](Send-Report (& $say ($script:N + 2) "Script 'A' finished: Failed.") $script:Id $two); [void](Send-Report (& $say ($script:N + 3) "Script 'A' finished: Success.") $script:Id $two); Assert-Equal (& $sent).Count 0 'never a third'
        } finally { & $mod { Set-Item function:script:Get-TdChecklist $script:MustWas } }
    }
    It 'does not send "Ready to work" twice when the "Policy accepted" of the same event could not be queued' {
        & $mod { $script:MustWas = ${function:script:Get-TdChecklist}; function script:Get-TdChecklist { [pscustomobject]@{ Json = [pscustomobject]@{ accept = [pscustomobject]@{ mustAnswer = $true } } } }; $script:QueueBefore = ${function:script:Add-TdQueueMessage}; $script:LateBefore = ${function:script:Add-TdLateAlert} }
        try {
            [void](& $end); $yes = New-Answer ($script:N + 1) accepted $policy
            & $mod { function script:Add-TdQueueMessage { param($Queue, $Message) if ($Queue -eq 'touchdown-notify' -and $Message.Type -eq 'accepted') { throw 'the queue is down' }; $script:Sent.Add([pscustomobject]@{ Queue = $Queue; Message = $Message }) }; function script:Add-TdLateAlert { throw 'the queue is down' } }
            Assert-Throws { Send-Report $yes $script:Id $two 3>$null } '*queue is down*'; Assert-Equal (& $who @(& $sent)) 'it completed, bad completed'; & $mod { Set-Item function:script:Add-TdQueueMessage $script:QueueBefore; Set-Item function:script:Add-TdLateAlert $script:LateBefore }
            [void](Send-Report $yes $script:Id $two); Assert-Equal (((& $who @(& $sent)) -split ', ' | Sort-Object) -join ', ') 'hr accepted, it accepted'
        } finally { & $mod { Set-Item function:script:Get-TdChecklist $script:MustWas; Set-Item function:script:Add-TdQueueMessage $script:QueueBefore; Set-Item function:script:Add-TdLateAlert $script:LateBefore } }
    }
    It 'sends "Ready to work" once when something else was put right later' {
        [void](& $end @(, "Script 'A' finished: Failed.")); [void](Send-Report (& $say ($script:N + 1) 'Nothing new.') $script:Id $two); Assert-Equal @(& $sent).Count 0
        [void](Send-Report (& $say ($script:N + 2) "Script 'A' finished: Success.") $script:Id $two); $q = @(& $sent); Assert-Equal (& $who $q) 'it completed, bad completed' 'the place that gets only problems hears that it is solved'; $m = & $made $q; Assert-Equal "$($m.Title)|$($m.Note)" 'Ready to work: LDRY-1|' 'without the line from the log'
        [void](Send-Report (& $say ($script:N + 3) "Script 'A' finished: Success.") $script:Id $two); Assert-Equal @(& $sent).Count 0
    }
    It 'sends it for whatever the computer still reports after the finish, in any order, and not before all is right' {
        $zoom = { param($Seq, $Status) & $b $Seq $Status }; $lock = 'Disk encryption (BitLocker): '
        foreach ($x in @(@(), 'waiting', @({ & $zoom $args[0] ok })), @(@(), 'waiting', @({ & $say $args[0] 'Zoom is installing.' }, { & $zoom $args[0] late }, { & $say $args[0] 'Zoom finished installing.' })), @(@(), 'late', @({ & $say $args[0] 'Zoom installer ended with code 1603.' }, { & $zoom $args[0] ok })),
            @(@('Secure Boot is OFF.', "${lock}not encrypted yet."), 'ok', @({ & $say $args[0] 'Secure Boot is on.' }, { & $say $args[0] "${lock}encrypting now." })), @(@('Slack FAILED to install (state 5000, error 1603).'), 'ok', @(, { & $say $args[0] 'Slack was skipped (state 3000).' })), @(@("${lock}paused."), 'ok', @(, { & $say $args[0] "${lock}done, protection is on." })), @(@("Script 'A' finished: Failed.", 'Slack FAILED to install.'), 'waiting', @({ & $say $args[0] 'Slack finished installing.' }, { & $zoom $args[0] ok }, { & $say $args[0] "Script 'A' finished: Success." }))) {
            Assert-Equal (& $who @(& $end $x[0] $two $x[1])) 'it completed!, bad completed!'; $n = $script:N; $steps = @($x[2])
            for ($i = 0; $i -lt $steps.Count; $i++) {
                $n++; [void](Send-Report (& $steps[$i] $n) $script:Id $two); $q = @(& $sent); $last = $i -eq $steps.Count - 1; Assert-Equal (& $who $q) $(if ($last) { 'it completed, bad completed' } else { '' }) "$($x[0]) $($x[1]) $i"
                Assert-Equal "$((Get-Row $script:Id).State) $((Get-Row $script:Id).Finish)" "completed $(if ($last) { 'ready' } else { 'problems' })"; Assert-Equal ((& $live).Contains('problems')) (-not $last)
            }
            $m = & $made $q; Assert-Equal "$($m.Title) $($m.Tone)" 'Ready to work: LDRY-1 good'; Assert-True (-not (Get-Line $m 'Do this')); Assert-Equal (Send-TdNotification (@($q | Where-Object { $_.Message.Webhook -eq 'bad' })[0].Message | ConvertTo-Json -Depth 8 | ConvertFrom-Json -AsHashtable)) $true
            [void](Send-Report @((& $zoom ($n + 1) late), (& $zoom ($n + 2) ok)) $script:Id $two); Assert-Equal @(& $sent).Count 0 'never a third'
        }
        # The computer's own last line decides nothing, whatever it says.
        [void](& $end @(, 'Secure Boot is OFF.') $two waiting); $n = $script:N; foreach ($t in 'Everything that was still open is right now: Zoom.', 'Still open 24 hours after the finish: Zoom. Touchdown stops checking.', "Not checked, because only the person's own window can see it: OneDrive.") { $n++; [void](Send-Report (& $say $n $t) $script:Id $two); Assert-Equal "$(@(& $sent).Count) $((Get-Row $script:Id).Finish)" '0 problems' $t }
    }
    It 'tells a place with only problems about the good end only when it heard of the bad one, also when the list is read later' {
        Assert-Equal (& $who @(& $end)) 'it completed'; $was = & $mod { ${function:script:Get-TdWebhook} }
        try {
            [void](& $end @(, 'Secure Boot is OFF.')); & $mod { function script:Get-TdWebhook { throw 'the vault does not answer' } }; [void](Send-Report (& $say ($script:N + 1) 'Secure Boot is on.') $script:Id $two 3>$null); $q = @(& $sent); Assert-Equal (& $who $q) ' completed'
            & $mod { param($w) Set-Item function:script:Get-TdWebhook $w } $was; Assert-Equal (Send-TdNotification ($q[0].Message | ConvertTo-Json -Depth 8 | ConvertFrom-Json -AsHashtable)) $false; Assert-Equal (& $who @(& $sent)) 'it completed, bad completed'
        } finally { & $mod { param($w) Set-Item function:script:Get-TdWebhook $w } $was }
    }
    It 'sends one when it is put right in the same report, or went wrong after it was ready' {
        Reset-Fake; $script:Id = [guid]::NewGuid().ToString(); [void](Send-Report @((Ev 1 started), (Ev 2 check ok), (& $b 3 ok), (& $say 4 "Script 'A' finished: Failed."), (Ev 5 completed), (Ev 6 done), (& $say 7 "Script 'A' finished: Success.")) $script:Id $two); Assert-Equal (& $who @(& $sent)) 'it completed'
        [void](Send-Report (& $say 8 "Script 'A' finished: Failed.") $script:Id $two); Assert-Equal @(& $sent).Count 0; Assert-Equal (Get-Row $script:Id).Finish 'ready' 'decided once, at the finish'
    }
    It 'keeps what the daily limit stopped open' {
        $max = & $mod { $script:MaxMessagesPerDay }; [void](& $end @(, "Script 'A' finished: Failed."))
        try { & $mod { $script:MaxMessagesPerDay = 0 }; [void](Send-Report (& $say ($script:N + 1) "Script 'A' finished: Success.") $script:Id $two 3>$null); Assert-Equal @(& $sent).Count 0; Assert-Equal (Get-Row $script:Id).ReadySeq 0 } finally { & $mod { param($m) $script:MaxMessagesPerDay = $m } $max }
        [void](Send-Report (& $say ($script:N + 2) 'Something else.') $script:Id $two); Assert-Equal (& $who @(& $sent)) 'it completed, bad completed'
    }
    It 'says nothing more about a setup that finished before this was kept' {
        [void](& $end @(, "Script 'A' finished: Failed.")); $row = Get-Row $script:Id; foreach ($c in 'Finish', 'ReadySeq') { $row.PSObject.Properties.Remove($c) }; [void](Send-Report (& $say ($script:N + 1) "Script 'A' finished: Success.") $script:Id $two); Assert-Equal @(& $sent).Count 0; Assert-True (-not (& $live).Contains('problems'))
    }
    It 'never uses the own words of the owner for a setup with problems' {
        $own = [pscustomobject]@{ Title = 'All good: {device}'; Body = 'Hand it over.' }; $m = & $made @(& $end @(, 'Secure Boot is OFF.')) $true $own; Assert-Equal "$($m.Title)|$($m.Body)" 'Finished with problems: LDRY-1|'; Assert-Equal (& $made @(& $end) $true $own).Title 'All good: LDRY-1'
    }
    It 'sends the same title again' {
        foreach ($x in @('Secure Boot is OFF.', 'Finished with problems'), @('Secure Boot is on.', 'Ready to work')) {
            [void](& $end @(, $x[0])); $r = Get-Row $script:Id; $r.SecurityJson = '{}'; & $mod { $script:Web.Clear() }
            Assert-Equal (Send-TdNotification @{ Webhook = 'it'; Type = 'completed'; Again = @{ DeviceId = $r.PartitionKey; RunId = $r.RowKey } }) $true; $t = [Text.Encoding]::UTF8.GetString(@(& $mod { $script:Web.ToArray() })[-1].Body); Assert-True ($t.Contains("$($x[1]): LDRY-1")) $t
        }
    }
    It 'finds the places later when the list could not be read, also one that only gets problems' {
        & $mod { $script:HookHere = ${function:script:Get-TdWebhook}; function script:Get-TdWebhook { throw 'no list' } }; try { $q = @(& $end @(, 'Secure Boot is OFF.') 3>$null) } finally { & $mod { Set-Item function:script:Get-TdWebhook $script:HookHere } }
        $q = @($q | Where-Object { $_.Message.Type -eq 'completed' }); Assert-Equal $q.Count 1; [void](Send-TdNotification ($q[0].Message | ConvertTo-Json -Depth 8 | ConvertFrom-Json -AsHashtable)); Assert-Equal (& $who @(& $sent)) 'it completed!, bad completed!'
    }
    It 'does not send it twice to the first place when the second one could not be queued' {
        & $mod { $script:QueueBefore = ${function:script:Add-TdQueueMessage}; $script:LateBefore = ${function:script:Add-TdLateAlert}; function script:Add-TdQueueMessage { param($Queue, $Message) if ($Queue -eq 'touchdown-notify' -and $Message.Webhook -eq 'bad') { throw 'the queue is down' }; $script:Sent.Add([pscustomobject]@{ Queue = $Queue; Message = $Message }) } }
        try { $q = @(& $end @(, 'Secure Boot is OFF.') 3>$null); Assert-Equal (& $who $q) 'it completed!,  completed!'; Assert-Equal ($q[1].Message.Places -join ',') 'bad' 'one more message, only for that place'
            & $mod { function script:Add-TdLateAlert { throw 'the queue is down' } }; Assert-Throws { & $end @(, 'Secure Boot is OFF.') 3>$null } '*queue is down*'; Assert-Equal (& $who @(& $sent)) 'it completed!'
        } finally { & $mod { Set-Item function:script:Add-TdQueueMessage $script:QueueBefore; Set-Item function:script:Add-TdLateAlert $script:LateBefore } }
        $e = @((Ev 1 started), (Ev 2 check ok), (& $b 3 ok), (& $say 4 'Secure Boot is OFF.'), (Ev 5 completed), (Ev 6 done)); [void](Send-Report $e $script:Id $two); Assert-Equal (& $who @(& $sent)) 'bad completed!' 'the computer sent it again'
    }
    It 'counts the tries on the setup itself, also when the log is gone' {
        & $mod { $script:HookHere = ${function:script:Get-TdWebhook}; function script:Get-TdWebhook { [pscustomobject]@{ name = 'bad'; kind = 'teams'; types = , 'failed' } } }
        try { Reset-Fake; $script:Id = [guid]::NewGuid().ToString(); [void](Send-Report @((Ev 1 started), (Ev 2 failed)) $script:Id); $r = Get-Row $script:Id; foreach ($c in 'LogJson', 'SetupLogJson') { $r.$c = '[]' }; [void](Get-Sent)
            [void](Send-Report @((Ev 3 started), (Ev 4 failed)) $script:Id); $q = @(& $sent); Assert-Equal $q[0].Message.Info.try 2; Assert-Equal (Get-Row $script:Id).Tries 'own:1:2,own:2:4'; Assert-True (-not $q[0].Message.Run.PSObject.Properties['Tries']) } finally { & $mod { Set-Item function:script:Get-TdWebhook $script:HookHere } }
    }
    It 'starts an email with a line that has no name and fills what a phone shows' {
        $x = @(& $end)[0].Message | ConvertTo-Json -Depth 8 | ConvertFrom-Json -DateKind String; $t = [Net.WebUtility]::HtmlDecode(((ConvertTo-TdEmailBody (Get-TdMessage -Run $x.Run -Type completed -TimeUtc $x.TimeUtc -Info $x.Info) @('it@x.com')).message.body.content -replace '<[^>]+>', ' ')).Trim(); Assert-True ($t.IndexOf('jdoe') -ge 180) "$($t.IndexOf('jdoe')) $t"
    }
    & $mod { Set-Item function:script:Get-TdWebhook $script:HookBefore }
}
Describe 'The name of a model' {
    It 'says the maker once' {
        foreach ($x in @('HP', 'HP EliteBook 840', 'HP EliteBook 840'), @('hp', 'HP EliteBook', 'HP EliteBook'), @('HP Inc.', 'HP EliteBook', 'HP EliteBook'), @('HP', 'HPE Server', 'HP HPE Server'), @('Contoso', 'Book 5', 'Contoso Book 5'), @('Contoso', 'Contoso', 'Contoso'), @('Contoso', '', 'Contoso'), @('', 'Book 5', 'Book 5'), @('', '', ''), @('A+ (B)', 'A+ (B) One', 'A+ (B) One')) { Assert-Equal (& $mod { param($a, $b) Get-TdModelName $a $b } $x[0] $x[1]) $x[2] "$($x[0]) + $($x[1])" }
    }
    It 'is used in alerts, records and the daily summary' {
        $r = [pscustomobject]@{ DeviceName = 'PC'; Serial = 'S'; User = ''; StartedUtc = '2026-12-19T15:00:00Z'; ChecksJson = '[]'; AboutJson = '{"manufacturer":"HP","model":"HP EliteBook 840"}' }
        Assert-Equal (Get-TdMessage -Run $r -Type started -TimeUtc '2026-12-19T15:00:00Z').Lines[0] 'HP EliteBook 840, serial S'
        foreach ($f in 'Messages', 'Records', 'Report') { Assert-True ([IO.File]::ReadAllText("$root\Relay\Modules\Touchdown.Relay\Touchdown.$f.ps1").Contains('Get-TdModelName ')) $f }
    }
}
Describe 'Size limits' {
    $encoded = { param($m) [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($m | ConvertTo-Json -Depth 6 -Compress))).Length + 60 }       # 60 for the wrapper around it
    It 'keeps a message small after a log of more than 1000 lines, with the worst text a computer can send' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $wide = [string][char]0x6F22; $items = @(1..30 | ForEach-Object { @{ id = "i$_"; name = $wide * 60; required = $true } })
        $more = @{ items = $items; user = $wide * 120; deviceName = $wide * 64; serial = $wide * 64 }
        foreach ($n in 0..43) { [void](Send-Report @(1..25 | ForEach-Object { $e = Ev ($n * 25 + $_) info; $e.detail = ('"' + $wide) * 150; $e }) $id $more) }
        $row = Get-Row $id; Assert-Equal $row.LastSeq 1100; [void](Get-Sent)
        $p2 = $policy + @{}; $p2.reason = $wide * 500; $p2.wording = '"' * 500; $p2.name = $wide * 120
        [void](Send-Report @((Ev 1101 started), (Ev 1102 overdue), (Ev 1103 failed), (Ev 1104 completed), (New-Answer 1105 accepted $p2), (Ev 1106 done)) $id $more)
        $q = @((Get-Sent) | Where-Object Queue -eq 'touchdown-notify'); Assert-Equal $q.Count 8 'the place that gets only problems also gets the finish'
        foreach ($m in $q) { $size = & $encoded $m.Message; Assert-True ($size -lt 65536) "$($m.Message.Type) is $size"; Assert-True (-not $m.Message.Run.PSObject.Properties['LogJson']) }
        $big = @($q | ForEach-Object { & $encoded $_.Message } | Sort-Object)[-1]; Write-Host "    largest message: $big of 65536"
        foreach ($m in $q) { $c = $m.Message; $card = ConvertTo-TdTeamsBody (Get-TdMessage -Run $c.Run -Type $c.Type -Detail $c.Detail -TimeUtc $c.TimeUtc -Info $c.Info) | ConvertTo-Json -Depth 20 -Compress; Assert-True ([Text.Encoding]::UTF8.GetByteCount($card) -le 28KB) "$($c.Type) card is $([Text.Encoding]::UTF8.GetByteCount($card))" }
    }
    It 'stays small with the longest lists of apps and scripts, and still counts every one' {
        $wide = [string][char]0x6F22; $name = { param($n) ($wide * 56) + "$n" }; $items = @(1..30 | ForEach-Object { @{ id = "i$_"; name = (& $name "c$_"); required = $true; setup = $_ -gt 10; group = $(if ($_ -gt 20) { 'security' }) } })
        $lines = @(1..25 | ForEach-Object { "$(& $name "a$_") version 1.0 is on the computer." }) + @(1..12 | ForEach-Object { "$(& $name "b$_") FAILED to install." }) + @(1..12 | ForEach-Object { "Script '$(& $name "s$_")' finished: Failed." }) + 'Secure Boot is OFF.'
        foreach ($type in 'failed', 'overdue') {
            Reset-Fake; [void](Get-Sent); $id = [guid]::NewGuid().ToString(); $more = @{ items = $items; user = $wide * 120; deviceName = $wide * 64 }; $n = 1; $status = if ($type -eq 'overdue') { 'late' } else { 'ok' }
            $events = @(Ev 1 started) + @(foreach ($i in 1..30) { $n++; $e = Ev $n check $status; $e.itemId = "i$i"; $e.detail = $wide * 300; $e }) + @(foreach ($l in $lines) { $n++; $e = Ev $n info; $e.detail = $l; $e }) + (Ev ($n + 1) $type)
            for ($i = 0; $i -lt $events.Count; $i += 25) { [void](Send-Report @($events[$i..([Math]::Min($i + 24, $events.Count - 1))]) $id $more) }
            $c = @((Get-Sent) | Where-Object { $_.Queue -eq 'touchdown-notify' -and $_.Message.Type -eq $type })[0].Message; $size = & $encoded $c; Assert-True ($size -lt 65536) "$type is $size"; Write-Host "    ${type}: $size of 65536"
            $m = Get-TdMessage -Run $c.Run -Type $type -TimeUtc $c.TimeUtc -Info $c.Info
            $want = if ($type -eq 'overdue') { '25 of 45' } else { '35 of 45' }; Assert-True ((Get-Line $m 'Apps') -eq "$want installed") (Get-Line $m 'Apps'); Assert-True ((Get-Line $m 'Scripts') -like '0 of 12,*')
            Assert-True ((Get-Lines $m).Count -le 16) "$((Get-Lines $m).Count) lines"
            $card = ConvertTo-TdTeamsBody $m @('sam@x.com'); $bytes = [Text.Encoding]::UTF8.GetByteCount(($card | ConvertTo-Json -Depth 20 -Compress)); Assert-True ($bytes -le 28KB) "$type card is $bytes"; Write-Host "    $type card: $bytes"
            Assert-Equal @($card.attachments[0].content.body | Where-Object { $_.text -like '`*`**' }).Count (Get-Lines $m).Count 'no line is lost'; Assert-True ((ConvertTo-TdSlackBody $m).blocks.Count -le 50)
        }
    }
    It 'splits a full report of history over several queue messages and loses nothing' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $wide = [string][char]0x6F22
        [void](Send-Report @(1..25 | ForEach-Object { $e = Ev $_ info; $e.detail = $wide * 300; $e }) $id @{ user = $wide * 120; deviceName = $wide * 64 })
        $h = @((Get-Sent) | Where-Object Queue -eq 'touchdown-history'); foreach ($m in $h) { Assert-True ((& $encoded $m.Message) -lt 65536) }
        Assert-Equal (@($h | ForEach-Object { $_.Message.rows } | ForEach-Object Seq) -join ',') ((1..25) -join ','); Assert-True ($h.Count -ge 1)
        & $mod { $script:WasMax = $script:MaxQueueBytes; $script:MaxQueueBytes = 5000 }; Add-TdHistoryMessage @(1..25 | ForEach-Object { [ordered]@{ Seq = $_; Detail = 'x' * 900 } }); & $mod { $script:MaxQueueBytes = $script:WasMax }
        $h = Get-Sent; Assert-True ($h.Count -ge 5); Assert-Equal (@($h | ForEach-Object { $_.Message.rows } | ForEach-Object Seq) -join ',') ((1..25) -join ',')
    }
}
Describe 'One computer cannot flood the channel' {
    It 'stops messages for new runs at the daily limit, but still saves the runs' {
        Reset-Fake; $ids = @(1..12 | ForEach-Object { [guid]::NewGuid().ToString() }); foreach ($id in $ids) { [void](Send-Report (Ev 1 started) $id 3>$null) }
        $s = Get-Sent; Assert-Equal @($s | Where-Object Queue -eq 'touchdown-notify').Count 10; Assert-Equal @($s | Where-Object Queue -eq 'touchdown-history').Count 12
        foreach ($id in $ids) { Assert-Equal (Get-Row $id).State 'active' }
        $id = [guid]::NewGuid().ToString(); [void](Send-Report @((Ev 1 started), (New-Answer 2 accepted $policy)) $id 3>$null); Assert-Equal (@((Get-Sent) | Where-Object Queue -eq 'touchdown-notify' | ForEach-Object { $_.Message.Type }) -join ',') 'accepted'; Assert-True ([bool](Get-Row $id))
        [void](Send-Report (Ev 2 failed) $ids[11] 3>$null); Assert-Equal @((Get-Sent) | Where-Object Queue -eq 'touchdown-notify').Count 2 'bad news about a quiet run still arrives'
    }
    It 'stays quiet when a run begins with device setup and the person starts later' {
        Reset-Fake; $ids = @(1..12 | ForEach-Object { [guid]::NewGuid().ToString() }); foreach ($id in $ids) { [void](Send-Report (Ev 1 setup) $id 3>$null) }; Assert-Equal @((Get-Sent) | Where-Object Queue -eq 'touchdown-notify').Count 10
        foreach ($id in $ids) { [void](Send-Report (Ev 2 started) $id 3>$null) }; Assert-Equal @((Get-Sent) | Where-Object Queue -eq 'touchdown-notify').Count 0
        [void](Send-Report @((Ev 3 completed), (Ev 4 done)) $ids[11] 3>$null); Assert-Equal (@((Get-Sent) | Where-Object Queue -eq 'touchdown-notify' | ForEach-Object { $_.Message.Type } | Select-Object -Unique) -join ',') 'completed' 'the result still arrives'
    }
    It 'does not count events that could not be saved' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); & $mod { $script:KeepSave = ${function:script:Save-TdRun}; function script:Save-TdRun { throw 'Saving the live status failed with HTTP 500.' } }
        try { foreach ($n in 1..3) { Assert-Throws { Send-Report @((Ev 1 started), (Ev 2 info)) $id 3>$null } '*HTTP 500*' } } finally { & $mod { Set-Item function:script:Save-TdRun $script:KeepSave } }
        $c = & $mod { param($d) $script:Usage[$d] } $good.DeviceId; Assert-Equal "$($c.RunCount) $($c.EventCount)" '0 0'
        Assert-Equal (Send-Report @((Ev 1 started), (Ev 2 info)) $id).StatusCode 200; $c = & $mod { param($d) $script:Usage[$d] } $good.DeviceId; Assert-Equal "$($c.RunCount) $($c.EventCount)" '1 2'
    }
    It 'drops new runs above the hard limit and says so, but keeps every policy answer' {
        Reset-Fake; Assert-True ((& $mod { $script:MaxSavedRunsPerDay }) -ge 100) 'much higher than the message limit'
        & $mod { param($d) $script:Usage[$d] = [pscustomobject]@{ PartitionKey = $d; RowKey = 'usage'; SinceUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); RunCount = $script:MaxSavedRunsPerDay - 1; MessageCount = 0; DecisionCount = 0 } } $good.DeviceId
        $id = [guid]::NewGuid().ToString(); [void](Send-Report (Ev 1 started) $id 3>$null); Assert-True ([bool](Get-Row $id)) 'the last one that fits'; [void](Get-Sent)
        $id = [guid]::NewGuid().ToString(); $say = $($r = Send-Report (Ev 1 started) $id) 2>&1; Assert-Equal $r.StatusCode 200; Assert-True ("$say" -match "DROPPED setup $id from LDRY-1.*200 setups"); Assert-True (-not (Get-Row $id)); Assert-Equal (Get-Sent).Count 0
        $id = [guid]::NewGuid().ToString(); Assert-Equal (Send-Report @((Ev 1 started), (New-Answer 2 accepted $policy)) $id 2>$null).StatusCode 200; $s = Get-Sent
        Assert-Equal @(Get-Blob '*.json').Count 1; Assert-Equal (@($s | Where-Object Queue -eq 'touchdown-notify' | ForEach-Object { $_.Message.Type }) -join ',') 'accepted'; Assert-Equal (@($s | Where-Object Queue -eq 'touchdown-history' | ForEach-Object { $_.Message.rows } | ForEach-Object EventType) -join ',') 'accepted'; Assert-True (-not (Get-Row $id))
        [void](Send-Report @((Ev 1 started), (New-Answer 2 accepted $policy)) $id 2>$null); Assert-Equal @(Get-Blob '*.json').Count 1 'still one record'
    }
    It 'limits messages inside one run, records every answer, and starts over after a day' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); foreach ($n in 0..1) { [void](Send-Report @(1..20 | ForEach-Object { Ev ($n * 20 + $_) failed }) $id 3>$null) }
        Assert-Equal @((Get-Sent) | Where-Object { $_.Queue -eq 'touchdown-notify' -and $_.Message.Webhook -eq 'it' }).Count 30
        $was = & $mod { $script:MaxRecordsPerDay; $script:MaxRecordsPerDay = 40 }; & $mod { $script:OldHook = ${function:script:Get-TdWebhook}; function script:Get-TdWebhook { [pscustomobject]@{ name = 'hr'; kind = 'slack'; types = 'accepted', 'declined' } } }
        try { [void](Send-Report @(41..55 | ForEach-Object { New-Answer $_ $(if ($_ -eq 55) { 'accepted' } else { 'declined' }) $policy }) $id 3>$null) } finally { & $mod { param($w) $script:MaxRecordsPerDay = $w; Set-Item function:script:Get-TdWebhook $script:OldHook } $was }
        Assert-Equal (@((Get-Sent) | Where-Object Queue -eq 'touchdown-notify' | Group-Object { $_.Message.Type } | Sort-Object Name | ForEach-Object { "$($_.Name) $($_.Count)" }) -join ', ') 'accepted 1, declined 10' 'after ten declines the accept still sends its alert'; Assert-Equal @(Get-Blob '*.json').Count 15
        & $mod { foreach ($u in $script:Usage.Values) { $u.SinceUtc = [DateTime]::UtcNow.AddHours(-25).ToString('yyyy-MM-ddTHH:mm:ssZ') } }; [void](Send-Report (Ev 56 failed) $id); Assert-Equal @((Get-Sent) | Where-Object { $_.Queue -eq 'touchdown-notify' -and $_.Message.Webhook -eq 'it' }).Count 1
    }
}
function Get-Queued { param($What) $s = Get-Sent; [pscustomobject]@{ History = @($s | Where-Object Queue -eq 'touchdown-history' | ForEach-Object { $_.Message.rows } | ForEach-Object { $_.Seq }) -join ','; Messages = @($s | Where-Object Queue -eq 'touchdown-notify' | ForEach-Object { "$($_.Message.Type)>$($_.Message.Webhook)" }) -join ',' } }
Describe 'One computer cannot fill the records or the log' {
    $usage = { & $mod { param($d) $script:Usage[$d] } $good.DeviceId }
    $limit = { param($Name, $Value) & $mod { param($n, $v) $was = Get-Variable $n -Scope Script -ValueOnly; Set-Variable $n $v -Scope Script; $was } $Name $Value }
    It 'a full day of declines and the accept fit, and over the limit only the answer waits' {
        $own = [int][regex]::Match((Get-Content "$root\Client\Touchdown.Sender.ps1" -Raw), 'MaxDeclinesPerDay = (\d+)').Groups[1].Value; Assert-True ((& $mod { $script:MaxRecordsPerDay }) -gt $own + 1) "a computer may decline $own times and then accept"
        # What a computer does, also version 1.1.9: after a 400 it sends the events one by one, sets the refused answer aside, and later sends it under a new number.
        Reset-Fake; $id = [guid]::NewGuid().ToString(); Assert-Equal (Send-Report @(1..21 | ForEach-Object { New-Answer $_ $(if ($_ -eq 21) { 'accepted' } else { 'declined' }) $policy }) $id 3>$null).StatusCode 200; Assert-Equal (Get-Row $id).Decision 'accepted'; Assert-Equal @(Get-Blob '*.json').Count 21; [void](Get-Sent)
        $id = [guid]::NewGuid().ToString(); [void](Send-Report @(1..4 | ForEach-Object { New-Answer $_ declined $policy }) $id 3>$null); [void](Get-Sent); $was = & $mod { $script:Health }; $three = (Ev 5 check ok), (New-Answer 6 accepted $policy), (Ev 7 completed)
        Assert-Equal (Send-Report $three $id 2>$null).StatusCode 400; Assert-Equal (Get-Row $id).LastSeq 4; Assert-Equal (Get-Sent).Count 0
        Assert-Equal (@(foreach ($e in $three) { (Send-Report $e $id 2>$null).StatusCode }) -join ',') '200,400,200'; $r = Get-Row $id; Assert-Equal "$($r.State)|$($r.LastSeq)|$($r.Decision)" 'completed|7|declined' 'the rest is saved'; Assert-Equal @(Get-Blob '*.json').Count 25
        (& $usage).SinceUtc = [DateTime]::UtcNow.AddHours(-25).ToString('yyyy-MM-ddTHH:mm:ssZ'); foreach ($n in 1..2) { Assert-Equal (Send-Report (New-Answer 8 accepted $policy) $id 3>$null).StatusCode 200 }; Assert-Equal @(Get-Blob '*.json').Count 26 'one record'; Assert-Equal (Get-Row $id).Decision 'accepted'; [void](Get-Sent)
    }
    It 'a decline that had to wait does not undo the accept after it' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $late = New-Answer 2 declined $policy; $late.timeUtc = '2026-12-19T15:59:00Z'; [void](Send-Report (New-Answer 1 accepted $policy) $id 3>$null); [void](Send-Report $late $id 3>$null)
        $r = Get-Row $id; Assert-Equal "$($r.Decision)|$($r.DeclineCount)" 'accepted|1'; Assert-Equal @(Get-Blob '*.json').Count 2 'it is a record'
        $new = New-Answer 3 declined $policy; $new.timeUtc = '2026-12-19T16:01:00Z'; [void](Send-Report $new $id 3>$null); Assert-Equal (Get-Row $id).Decision 'declined'; [void](Get-Sent)
    }
    It 'holds back an answer over the limit before it is a record, and takes it the next day' {
        Reset-Fake; $id = [guid]::NewGuid().ToString()
        foreach ($n in 0..4) { Assert-Equal (Send-Report @(1..5 | ForEach-Object { New-Answer ($n * 5 + $_) accepted $policy }) $id 3>$null).StatusCode 200 }; Assert-Equal @(Get-Blob '*.json').Count 25; [void](Get-Sent)
        $say = $($r = Send-Report (New-Answer 26 declined $policy) $id) 2>&1; Assert-Equal $r.StatusCode 400; Assert-True ("$say" -match 'HELD BACK policy answers from LDRY-1'); Assert-Equal @(Get-Blob '*.json').Count 25; Assert-Equal (Get-Row $id).LastSeq 25; Assert-Equal (Get-Sent).Count 0
        Assert-Equal (Send-Report (New-Answer 1 accepted $policy) ([guid]::NewGuid().ToString()) 2>$null).StatusCode 400 'another run does not help'; Assert-Equal (Send-Report @() $id).StatusCode 200 'still seen on the live page'
        (& $usage).SinceUtc = [DateTime]::UtcNow.AddHours(-25).ToString('yyyy-MM-ddTHH:mm:ssZ'); Assert-Equal (Send-Report (New-Answer 26 declined $policy) $id).StatusCode 200; Assert-Equal @(Get-Blob '*.json').Count 26; [void](Get-Sent)
    }
    It 'counts the same answer once, however often it is sent' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); & $mod { $script:PutAnswer = 500 }
        foreach ($n in 1..45) { Assert-Throws { Send-Report (New-Answer 1 accepted $policy) $id } '*Saving to policy-records failed*' }
        & $mod { $script:PutAnswer = 0 }; Assert-Equal (Send-Report (New-Answer 1 accepted $policy) $id).StatusCode 200; $c = & $usage; Assert-Equal @($c.Records -split ',').Count 1; Assert-Equal "$($c.RunCount) $($c.EventCount)" '1 1' 'a failed try does not use up the day'; [void](Get-Sent)
    }
    It 'holds back events over the limit and loses none, and a real setup never gets there' {
        Assert-Equal (& $mod { $script:MaxEventsPerDay }) 5000; Reset-Fake; $was = & $limit MaxEventsPerDay 50
        try {
            $id = [guid]::NewGuid().ToString(); foreach ($n in 0, 25) { [void](Send-Report @(1..25 | ForEach-Object { Ev ($n + $_) info }) $id) }; Assert-Equal (& $usage).EventCount 50; [void](Get-Sent)
            [void](Send-Report @(1..25 | ForEach-Object { Ev $_ info }) $id); Assert-Equal (& $usage).EventCount 50 'sent twice, counted once'
            $more = @((Ev 51 info), (New-Answer 52 accepted $policy)); $say = $($r = Send-Report $more $id) 2>&1; Assert-Equal $r.StatusCode 503; Assert-True ("$say" -match 'HELD BACK events'); Assert-Equal (Get-Sent).Count 0; Assert-Equal (Get-Row $id).LastSeq 50; Assert-Equal @(Get-Blob '*.json').Count 1 'the answer itself is safe'
            (& $usage).SinceUtc = [DateTime]::UtcNow.AddHours(-25).ToString('yyyy-MM-ddTHH:mm:ssZ'); Assert-Equal (Send-Report $more $id).StatusCode 200; Assert-Equal (Get-Queued).History '51,52'; Assert-Equal @(Get-Blob '*.json').Count 1
        } finally { [void](& $limit MaxEventsPerDay $was) }
    }
    It 'does not use up the message count while the queue is down' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); & $mod { $script:AddWas = ${function:script:Add-TdQueueMessage}; function script:Add-TdQueueMessage { param($Queue, $Message) if ($Queue -eq 'touchdown-notify') { throw 'the queue is down' } } }
        try { foreach ($n in 1..35) { Assert-Throws { Send-Report (Ev 1 started) $id } '*the queue is down*' } } finally { & $mod { Set-Item function:script:Add-TdQueueMessage $script:AddWas } }
        [void](Get-Sent); [void](Send-Report (Ev 1 started) $id); Assert-Equal (Get-Queued).Messages 'started>it'; Assert-Equal (& $usage).MessageCount 1
    }
}
Describe 'Live page data' {
    It 'shows the answer, the time and the new details' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $e = Ev 1 started; $e.about = $about; [void](Send-Report @($e, (New-Answer 2 declined $policy), (New-Answer 3 declined $policy)) $id)
        $l = @(ConvertTo-TdLiveRun @(Get-Row $id))[0]; Assert-Equal $l.decision.type 'declined'; Assert-Equal $l.decision.timeUtc '2026-12-19T16:00:00Z'; Assert-Equal $l.decision.timesDeclined 2; Assert-Equal $l.about.model 'Book 5'; Assert-Equal $l.about.groupTag 'STD'
        [void](Send-Report (New-Answer 4 accepted $policy) $id); $l = @(ConvertTo-TdLiveRun @(Get-Row $id))[0]; Assert-Equal $l.decision.type 'accepted'; Assert-True ($l.decision.recordId -match '^TD-')
    }
    It 'still shows runs saved by the version before' {
        $row = [pscustomobject]@{ RowKey = 'x'; DeviceName = 'd'; Serial = 's'; User = ''; State = 'completed'; StartedUtc = '2026-12-26T15:00:00Z'; FinishedUtc = ''; AcceptedUtc = '2026-12-26T16:00:00Z'; LastSeenUtc = '2026-12-26T15:00:00Z'; OsBuild = ''; ChecksJson = '[]' }
        $l = @(ConvertTo-TdLiveRun @($row))[0]; Assert-Equal $l.decision.type 'accepted'; Assert-Equal $l.about ''; $row.AcceptedUtc = ''; Assert-Equal @(ConvertTo-TdLiveRun @($row))[0].decision ''
    }
    It 'reports work that failed for good, and copes when it cannot tell' {
        & $mod { $script:Saved = $null; $script:RunWas = ${function:script:Get-TdRun}; $script:SaveWas = ${function:script:Save-TdRun}; $script:CountWas = ${function:script:Get-TdQueueCount}; function script:Get-TdQueueCount { param($Queue) if ($Queue -like '*history*') { 3 } else { 0 } }; function script:Save-TdRun { param($Run) $script:Saved = $Run }; function script:Get-TdRun { $script:Saved } }
        Update-TdTrouble 2>$null; $x = Get-TdTrouble; Assert-Equal $x.history 3; Assert-Equal $x.notify 0
        & $mod { function script:Get-TdRun { throw 'no' } }; Assert-True (-not (Get-TdTrouble 3>$null))
        & $mod { Set-Item function:script:Get-TdRun $script:RunWas; Set-Item function:script:Save-TdRun $script:SaveWas; Set-Item function:script:Get-TdQueueCount $script:CountWas }
    }
}
# The real table code against a pretend table that knows ETags. Meanwhile runs once, just before the next save, like another request that was faster.
function Use-Table { param([switch]$Off) & $mod { param($Off)
    if ($Off) { Set-Item function:script:Get-TdRun $script:GetWas; Set-Item function:script:Save-TdRun $script:SaveWas; Set-Item function:script:Edit-TdRun $script:EditWas; Remove-Item function:script:Invoke-RestMethod; return }
    $script:Rows = @{}; $script:TagNo = 0; $script:Meanwhile = $null; $script:SavesLeft = 1000; $script:Asked = ''; $script:List = $null; $env:TOUCHDOWN_STORAGE = 'store'
    $script:GetWas = ${function:script:Get-TdRun}; $script:SaveWas = ${function:script:Save-TdRun}; $script:EditWas = ${function:script:Edit-TdRun}; $script:Written = [Collections.Generic.List[object]]::new()
    (Get-TdStore 'Health').Data = @{ Last = ''; Count = 0; Why = ''; Dropped = 0; SavedAt = [DateTime]::UtcNow.AddDays(1) }          # the health row stays out of the way here. It has its own tests
    Set-Item function:script:Edit-TdRun $script:RealEdit; Set-Item function:script:Get-TdRun $script:RealGet; Set-Item function:script:Save-TdRun $script:RealSave
    function script:Invoke-RestMethod {
        param($Uri, $Method = 'Get', $CustomMethod, $Headers, $Body, $ContentType, $TimeoutSec, [switch]$SkipHttpErrorCheck, $StatusCodeVariable, $ResponseHeadersVariable)
        if ($CustomMethod) { $Method = $CustomMethod }
        $code = 204; $tag = ''; $script:Asked = $Uri; if ($Method -eq 'Get') { $script:AskedRow = $Uri }; $out = $null
        if ($Method -eq 'Get') {
            if ($Uri -like '*Runs()*') {
                if (-not $script:List) { return [pscustomobject]@{ value = @() } }
                # Two rows on a page, like Azure does with a thousand.
                $all = @($script:Rows.Keys | Sort-Object | ForEach-Object { $script:Rows[$_].Json | ConvertFrom-Json }); if ($Uri -match 'NextRowKey=([^&]+)') { $from = $Matches[1]; $all = @($all | Where-Object { $_.RowKey -ge $from }) }
                if ($all.Count -gt 2) { Set-Variable -Name $ResponseHeadersVariable -Value @{ 'x-ms-continuation-NextPartitionKey' = @('p'); 'x-ms-continuation-NextRowKey' = @($all[2].RowKey) } -Scope 1 }
                $want = if ([uri]::UnescapeDataString($Uri) -match '\$select=([\w,]+)') { $Matches[1] -split ',' } else { '*' }; return [pscustomobject]@{ value = @($all | Select-Object -First 2 | Select-Object $want) }          # only the columns that were asked for, like the real table
            }
            $key = [regex]::Match($Uri, "RowKey='([^']+)'").Groups[1].Value; $row = $script:Rows[$key]
            if ($row) { $code = 200; $tag = $row.Tag; $out = $row.Json | ConvertFrom-Json; if ($Uri -match '\$select=([\w,]+)') { $out = $out | Select-Object ($Matches[1] -split ',') } } else { $code = 404 }
        } else {
            if ($script:Meanwhile) { $m = $script:Meanwhile; $script:Meanwhile = $null; & $m }
            if ($script:SavesLeft-- -le 0) { throw 'the table is down' }
            if ($Method -eq 'Delete') {
                $key = [regex]::Match($Uri, "RowKey='([^']+)'").Groups[1].Value; if (-not $Headers['If-Match']) { throw 'Only remove what was read.' }
                $code = if (-not $script:Rows[$key]) { 404 } elseif ($script:Rows[$key].Tag -cne $Headers['If-Match']) { 412 } else { $script:Rows.Remove($key); 204 }
                Set-Variable -Name $StatusCodeVariable -Value $code -Scope 1; return
            }
            $json = [Text.Encoding]::UTF8.GetString($Body); $key = ($json | ConvertFrom-Json).RowKey; $row = $script:Rows[$key]
            if ($Method -eq 'Post' -and $Uri -notlike '*/Runs') { throw 'A new row goes to the table itself.' }
            $script:Written.Add([pscustomobject]@{ Method = "$Method"; Key = $key; Size = $Body.Length; Json = $json })
            if ($Method -eq 'Merge') {
                if (-not $Headers['If-Match']) { throw 'Without If-Match a merge makes a new row.' }
                if (-not $row) { $code = 404 } elseif ($Headers['If-Match'] -ne '*' -and $row.Tag -cne $Headers['If-Match']) { $code = 412 }
                else { $j = $row.Json | ConvertFrom-Json -AsHashtable -DateKind String; foreach ($p in ($json | ConvertFrom-Json -DateKind String).PSObject.Properties) { $j[$p.Name] = $p.Value }; $script:TagNo++; $tag = "W/`"$script:TagNo`""; $script:Rows[$key] = @{ Tag = $tag; Json = ($j | ConvertTo-Json -Compress) } }
            }
            elseif ($Method -eq 'Post' -and $row) { $code = 409 }
            elseif ($Method -eq 'Put' -and $Headers['If-Match'] -and (-not $row -or $row.Tag -cne $Headers['If-Match'])) { $code = 412 }
            else { $script:TagNo++; $tag = "W/`"$script:TagNo`""; $script:Rows[$key] = @{ Tag = $tag; Json = $json } }
        }
        Set-Variable -Name $StatusCodeVariable -Value $code -Scope 1; Set-Variable -Name $ResponseHeadersVariable -Value @{ ETag = @($tag) } -Scope 1; $out
    }
} $Off }
function Get-TableRow { param($Id) & $mod { param($r) $script:Rows[$r].Json | ConvertFrom-Json -DateKind String } $Id }
function Set-TableRow { param($Id, $Change) $r = Get-TableRow $Id; foreach ($k in $Change.Keys) { $r.$k = $Change[$k] }; & $mod { param($k, $j) $script:Rows[$k] = @{ Tag = 'W/"set"'; Json = $j } } $Id ($r | ConvertTo-Json) }
Describe 'Two requests at once' {
    Reset-Fake; Use-Table
    It 'refuses to save over a newer row, and the retry repeats nothing and loses nothing' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); [void](Send-Report (Ev 1 started) $id); [void](Get-Sent)
        $first = @((Ev 2 check ok), (New-Answer 3 accepted $policy)); $ahead = $first + @((Ev 4 completed), (Ev 5 done))
        & $mod { param($m) $script:Meanwhile = $m } { [void](Send-Report $ahead $id) }
        $slow = Send-Report $first $id 3>$null; Assert-Equal $slow.StatusCode 503
        $r = Get-TableRow $id; Assert-Equal $r.LastSeq 5; Assert-Equal $r.State 'completed' 'the late one must not undo this'
        $q = Get-Queued; Assert-Equal $q.History '2,3,4,5' 'only the fast one queued'; Assert-Equal $q.Messages 'accepted>it,completed>it'; Assert-Equal @(Get-Blob '*.json').Count 1
        Assert-Equal (Send-Report $first $id).StatusCode 200; $q = Get-Queued; Assert-Equal "$($q.History)$($q.Messages)" ''; Assert-Equal @(Get-Blob '*').Count 2; Assert-Equal (Get-TableRow $id).LastSeq 5
    }
    It 'lets only one request make a new row, and the other keeps its events' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); & $mod { param($m) $script:Meanwhile = $m } { [void](Send-Report (Ev 1 started) $id) }
        $both = @((Ev 1 started), (Ev 2 check ok)); Assert-Equal (Send-Report $both $id 3>$null).StatusCode 503; $q = Get-Queued; Assert-Equal $q.History '1'; Assert-Equal $q.Messages 'started>it'
        Assert-Equal (Send-Report $both $id).StatusCode 200; $q = Get-Queued; Assert-Equal $q.History '2'; Assert-Equal $q.Messages ''
        Assert-Equal (& $mod { param($d) $script:Usage[$d].RunCount } $good.DeviceId) 1 'one run is counted once'
    }
    It 'waits for a request that is still queueing, and takes over from one that stopped' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $e = Ev 1 started; [void](Send-Report $e $id); [void](Get-Sent)
        Set-TableRow $id @{ HistorySeq = 0; MessageSeq = 0; ClaimedUtc = [DateTime]::UtcNow.AddSeconds(-20).ToString('yyyy-MM-ddTHH:mm:ssZ') }
        Assert-Equal (Send-Report $e $id).StatusCode 503; Assert-Equal (Send-Report @() $id).StatusCode 200 'a heartbeat does not wait'; Assert-Equal (Get-Sent).Count 0
        Set-TableRow $id @{ ClaimedUtc = [DateTime]::UtcNow.AddMinutes(-3).ToString('yyyy-MM-ddTHH:mm:ssZ') }
        Assert-Equal (Send-Report $e $id).StatusCode 200; $q = Get-Queued; Assert-Equal $q.History '1'; Assert-Equal $q.Messages 'started>it'; Assert-Equal (Get-TableRow $id).ClaimedUtc ''
    }
    It 'does not repeat the history when only the messages could not be queued' {
        Reset-Fake; $id = [guid]::NewGuid().ToString()
        & $mod { $script:AddWas = ${function:script:Add-TdQueueMessage}; function script:Add-TdQueueMessage { param($Queue, $Message) if ($Queue -eq 'touchdown-notify') { throw 'the queue is down' }; $script:Sent.Add([pscustomobject]@{ Queue = $Queue; Message = $Message }) } }
        try { Assert-Throws { Send-Report @((Ev 1 started), (Ev 2 check ok)) $id } '*the queue is down*' } finally { & $mod { Set-Item function:script:Add-TdQueueMessage $script:AddWas } }
        Assert-Equal (Get-Queued).History '1,2'; Assert-Equal (Get-TableRow $id).LastSeq 2
        Assert-Equal (Send-Report @((Ev 1 started), (Ev 2 check ok), (Ev 3 info)) $id).StatusCode 200; $q = Get-Queued; Assert-Equal $q.History '3'; Assert-Equal $q.Messages 'started>it'
    }
    It 'does not ask for the events again when they are queued but the mark cannot be saved' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); & $mod { $script:SavesLeft = 1 }; $r = Send-Report (Ev 1 started) $id 3>$null; & $mod { $script:SavesLeft = 1000 }
        Assert-Equal $r.StatusCode 200; Assert-Equal (Get-Queued).Messages 'started>it'
        Set-TableRow $id @{ ClaimedUtc = '2026-12-19T15:00:00Z' }; [void](Send-Report @((Ev 2 completed), (Ev 3 done)) $id); $q = Get-Queued; Assert-Equal $q.History '2,3'; Assert-Equal $q.Messages 'completed>it,completed>desk' 'item A is still open, so the place that only gets problems hears it too'
    }
    It 'counts requests at the same moment one by one, so they cannot all pass the limit' {
        Reset-Fake; & $mod { $script:UGet = ${function:script:Get-TdUsage}; $script:USave = ${function:script:Save-TdUsage}; Set-Item function:script:Get-TdUsage $script:RealUsageGet; Set-Item function:script:Save-TdUsage $script:RealUsageSave; $script:Rows.Remove('usage'); $script:WasMax = $script:MaxRecordsPerDay; $script:MaxRecordsPerDay = 1 }
        try {
            $a = [guid]::NewGuid().ToString(); $b = [guid]::NewGuid().ToString(); & $mod { param($m) $script:Meanwhile = $m } { $script:FastOne = Send-Report (New-Answer 1 accepted $policy) $a }
            $slow = Send-Report (New-Answer 1 accepted $policy) $b 2>$null; Assert-Equal $script:FastOne.StatusCode 200; Assert-Equal $slow.StatusCode 400; Assert-Equal @(Get-Blob '*.json').Count 1; Assert-Equal @((Get-TableRow 'usage').Records -split ',').Count 1
            # The same with a row that is there already.
            & $mod { $script:MaxRecordsPerDay = 2 }; $c = [guid]::NewGuid().ToString(); & $mod { param($m) $script:Meanwhile = $m } { $script:FastOne = Send-Report (New-Answer 1 accepted $policy) $c }
            $slow = Send-Report (New-Answer 1 accepted $policy) $b 2>$null; Assert-Equal "$($script:FastOne.StatusCode) $($slow.StatusCode)" '200 400'; Assert-Equal @(Get-Blob '*.json').Count 2
            $u = Get-TableRow 'usage'; Assert-Equal "$($u.RunCount) $($u.EventCount) $($u.DecisionCount)" '2 2 2'; Assert-True (-not $u.PSObject.Properties['ETag'])
        } finally { & $mod { $script:MaxRecordsPerDay = $script:WasMax; Set-Item function:script:Get-TdUsage $script:UGet; Set-Item function:script:Save-TdUsage $script:USave; $script:Rows.Remove('usage') } }
    }
    It 'carries on from counts saved by the version before' {
        $n = & $mod { New-TdUsage -Previous ([pscustomobject]@{ SinceUtc = '2026-12-26T00:00:00Z'; RunCount = 3; MessageCount = 4; DecisionCount = 5; ETag = 't' }) -DeviceId d -NowUtc '2026-12-26T01:00:00Z' }; Assert-Equal "$($n.RunCount) $($n.MessageCount) $($n.DecisionCount) $($n.EventCount) [$($n.Records)] $($n.ETag)" '3 4 5 0 [] t'
        $n = & $mod { New-TdUsage -Previous ([pscustomobject]@{ SinceUtc = '2026-12-24T00:00:00Z'; RunCount = 3; MessageCount = 4; DecisionCount = 5; ETag = 't' }) -DeviceId d -NowUtc '2026-12-26T01:00:00Z' }; Assert-Equal "$($n.RunCount) $($n.ETag)" '0 t' 'a new day replaces the same row'
    }
    It 'takes over a row saved by the version before' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); [void](Send-Report @((Ev 1 started), (Ev 2 check ok)) $id); [void](Get-Sent)
        & $mod { param($k) $j = $script:Rows[$k].Json | ConvertFrom-Json -AsHashtable -DateKind String; foreach ($n in 'HistorySeq', 'MessageSeq', 'ClaimedUtc', 'StartSeq', 'DoneSeq') { $j.Remove($n) }; $script:Rows[$k].Json = $j | ConvertTo-Json } $id
        [void](Send-Report @((Ev 1 started), (Ev 2 check ok), (Ev 3 completed), (Ev 4 done)) $id); $q = Get-Queued; Assert-Equal $q.History '3,4'; Assert-Equal $q.Messages 'completed>it' 'no second start message'
        # One that was still in device setup never sent its start message, so it goes out at the desktop.
        $id = [guid]::NewGuid().ToString(); [void](Send-Report (Ev 1 setup) $id); [void](Get-Sent)
        & $mod { param($k) $j = $script:Rows[$k].Json | ConvertFrom-Json -AsHashtable -DateKind String; foreach ($n in 'StartSeq', 'DoneSeq') { $j.Remove($n) }; $script:Rows[$k].Json = $j | ConvertTo-Json } $id
        [void](Send-Report (Ev 2 started) $id); Assert-Equal (Get-Queued).Messages 'started>it'
    }
    It 'lists computers by when the relay last heard from them, and never the counting rows' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); [void](Send-Report (Ev 1 started) $id @{ startedUtc = '2020-01-01T00:00:00Z' }); [void](Get-Sent)
        [void](Get-TdLiveRow -Days 7); $filter = [uri]::UnescapeDataString([regex]::Match((& $mod { $script:Asked }), 'filter=([^&]+)').Groups[1].Value)
        Assert-True ($filter -match "\ALastSeenUtc ge '([^']+)'\z") $filter; $since = $Matches[1]; Assert-True ((Get-TableRow $id).LastSeenUtc -ge $since) 'a wrong clock must not hide it'
        & $mod { $script:CountWas = ${function:script:Get-TdQueueCount}; function script:Get-TdQueueCount { 0 }; Update-TdTrouble; Set-Item function:script:Get-TdQueueCount $script:CountWas }
        $u = & $mod { New-TdUsage -DeviceId 'd' -NowUtc '2026-12-26T00:00:00Z' }; foreach ($r in $u, (Get-TableRow 'trouble')) { Assert-True (-not $r.PSObject.Properties['LastSeenUtc']) }
        Assert-Equal @(& $mod { Update-TdTrouble 2>$null }).Count 0
    }
    It 'removes old runs in small batches, and nothing that is new, unsent or not a run' {
        Reset-Fake; & $mod { $script:Rows.Clear(); $script:List = $true }
        $add = { param($Id, $Days, $More = @{}) $r = @{ PartitionKey = $good.DeviceId; RowKey = $Id; LastSeenUtc = [DateTime]::UtcNow.AddDays(-$Days).ToString('yyyy-MM-ddTHH:mm:ssZ'); LastSeq = 5; HistorySeq = 5; MessageSeq = 5; ClaimedUtc = '' } + @{}; foreach ($k in $More.Keys) { $r[$k] = $More[$k] }; & $mod { param($k, $j) $script:Rows[$k] = @{ Tag = 'W/"1"'; Json = $j } } $Id ($r | ConvertTo-Json) }
        $old = @(1..5 | ForEach-Object { [guid]::NewGuid().ToString() }); foreach ($i in $old) { & $add $i 31 }; $before = [guid]::NewGuid().ToString(); & $add $before 31 @{ HistorySeq = $null; MessageSeq = $null; ClaimedUtc = $null }
        $keep = @(1..4 | ForEach-Object { [guid]::NewGuid().ToString() }); & $add $keep[0] 29; & $add $keep[1] 59 @{ HistorySeq = 4 }; & $add $keep[2] 59 @{ MessageSeq = 4 }; & $add $keep[3] 59 @{ ClaimedUtc = '2026-01-01T00:00:00Z' }; foreach ($m in @{ HistorySeq = 4 }, @{ ClaimedUtc = '2026-01-01T00:00:00Z' }) { $x = [guid]::NewGuid().ToString(); & $add $x 61 $m; Assert-Equal (& $mod { param($r, $s) Test-TdRunOld $r $s } (Get-TableRow $x) ([DateTime]::UtcNow.AddDays(-30).ToString('yyyy-MM-ddTHH:mm:ssZ'))) $true 'nothing is coming any more'; & $mod { param($k) $script:Rows.Remove($k) } $x }; & $add 'usage' 90; & $add 'trouble' 90
        & $mod { $script:Web.Clear() }; Assert-Equal (Remove-TdOldRun -Max 4) 4 'a small batch'; Assert-Equal (& $mod { $script:Rows.Count }) 8
        Assert-Equal (Remove-TdOldRun -Max 4) 2; Assert-Equal (Remove-TdOldRun) 0; Assert-Equal ((& $mod { $script:Rows.Keys } | Sort-Object) -join ',') ((@($keep) + 'usage', 'trouble' | Sort-Object) -join ',')
        Assert-Equal @(& $mod { $script:Web.ToArray() }).Count 0 'no policy record and no log is touched'
        & $mod { $script:List = $null }
    }
    It 'leaves a run alone when the computer comes back at that very moment' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); [void](Send-Report (Ev 1 started) $id); [void](Get-Sent); & $mod { param($k) foreach ($x in @($script:Rows.Keys)) { if ($x -ne $k) { $script:Rows.Remove($x) } }; $script:List = $true } $id
        Set-TableRow $id @{ State = 'completed'; DoneSeq = 1; LastSeenUtc = '2026-01-01T00:00:00Z' }; & $mod { param($m) $script:Meanwhile = $m } { [void](Send-Report (Ev 2 check ok) $id) }
        Assert-Equal (Remove-TdOldRun) 0; Assert-Equal (Get-TableRow $id).LastSeq 2; & $mod { $script:List = $null }
    }
    It 'keeps a computer that waits in its box for months, and removes it after a year' {
        $row = { param($State, $Days) [pscustomobject]@{ RowKey = [guid]::NewGuid().ToString(); State = $State; LastSeenUtc = [DateTime]::UtcNow.AddDays(-$Days).ToString('yyyy-MM-ddTHH:mm:ssZ'); LastSeq = 5; HistorySeq = 5; MessageSeq = 5; ClaimedUtc = '' } }
        $since = [DateTime]::UtcNow.AddDays(-30).ToString('yyyy-MM-ddTHH:mm:ssZ'); $old = { param($r) & $mod { param($r, $s) Test-TdRunOld $r $s } $r $since }
        foreach ($s in 'setup', 'active', 'paused', 'overdue') { Assert-Equal (& $old (& $row $s 90)) $false $s; Assert-Equal (& $old (& $row $s 370)) $true $s }
        foreach ($s in 'completed', 'failed') { Assert-Equal (& $old (& $row $s 31)) $true $s }
        # Completed, but the policy is still open or declined: not finished. Accepted, or no policy and the window closed: finished.
        foreach ($c in @(@{ Decision = ''; DoneSeq = 0 }, $false), @(@{ Decision = 'declined'; DoneSeq = 0 }, $false), @(@{ Decision = 'declined' }, $false), @(@{ Decision = 'accepted'; DoneSeq = 0 }, $true), @(@{ AcceptedUtc = '2026-12-01T10:00:00Z'; DoneSeq = 0 }, $true), @(@{ Decision = ''; DoneSeq = 9 }, $true)) {
            foreach ($d in 31, 370) { $r = & $row completed $d; foreach ($k in $c[0].Keys) { $r | Add-Member $k $c[0][$k] }; Assert-Equal (& $old $r) ($c[1] -or $d -gt 365) "$($c[0] | ConvertTo-Json -Compress) $d" }
        }
        $id = [guid]::NewGuid().ToString(); Reset-Fake; [void](Send-Report @((Ev 1 started), (Ev 2 completed), (New-Answer 3 declined $policy)) $id); [void](Get-Sent); Set-TableRow $id @{ LastSeenUtc = [DateTime]::UtcNow.AddDays(-60).ToString('yyyy-MM-ddTHH:mm:ssZ') }
        & $mod { $script:List = $true }; try { [void](Remove-TdOldRun); Assert-Equal (Get-TableRow $id).Decision 'declined' 'a real row stays' } finally { & $mod { $script:List = $null } }
        Assert-True ((Get-Content "$root\Relay\Modules\Touchdown.Relay\Touchdown.Relay.psm1" -Raw) -match 'select=PartitionKey,RowKey,State,Decision,AcceptedUtc,DoneSeq,') 'the state and the answer are read too'
    }
    It 'removes a waiting computer that was set up again before the setup that took its place' {
        Reset-Fake; & $mod { $script:Rows.Clear(); $script:List = $true }
        $add = { param($Id, $Days, $Serial, $State) $t = [DateTime]::UtcNow.AddDays(-$Days).ToString('yyyy-MM-ddTHH:mm:ssZ'); $r = @{ PartitionKey = $Id; RowKey = $Id; State = $State; DoneSeq = 5; Decision = ''; Serial = $Serial; StartedUtc = $t; FirstSeenUtc = $t; SetupUtc = $t; LastSeenUtc = $t; LastSeq = 5; HistorySeq = 5; MessageSeq = 5; ClaimedUtc = '' }; & $mod { param($k, $j) $script:Rows[$k] = @{ Tag = 'W/"1"'; Json = $j } } $Id ($r | ConvertTo-Json) }
        $a, $b, $c = 1..3 | ForEach-Object { [guid]::NewGuid().ToString() }; & $add $a 60 SAME setup; & $add $b 40 SAME completed; & $add $c 60 OTHER setup
        try {
            & $mod { param($k) $script:Rows[$k].Json = $script:Rows[$k].Json -replace '"HistorySeq": 5', '"HistorySeq": 4' } $a; Assert-Equal (Remove-TdOldRun) 0 'the first still has something to send, so both stay'
            & $mod { param($k) $script:Rows[$k].Json = $script:Rows[$k].Json -replace '"HistorySeq": 4', '"HistorySeq": 5' } $a; Assert-Equal (Remove-TdOldRun -Max 1) 1; Assert-Equal (& $mod { param($k) [bool]$script:Rows[$k] } $a) $false 'the old one first'
            Assert-Equal (Remove-TdOldRun) 1; Assert-Equal (& $mod { $script:Rows.Keys -join ',' }) $c 'nobody set this one up again'
        } finally { & $mod { $script:List = $null } }
    }
    It 'takes the number of days from the settings, and 30 when that makes no sense' {
        try { foreach ($c in @('', 30), @('45', 45), @('7', 7), @('0', 30), @('6', 30), @('-5', 30), @('soon', 30)) { $env:TOUCHDOWN_RUN_DAYS = $c[0]; Assert-Equal (& $mod { Get-TdRunDays 3>$null }) $c[1] $c[0] } } finally { $env:TOUCHDOWN_RUN_DAYS = $null }
    }
    Use-Table -Off
}
Describe 'When Key Vault does not answer' {
    & $mod { $script:OldHook = ${function:script:Get-TdWebhook}; function script:Get-TdWebhook { throw 'the vault is down' } }
    $id = [guid]::NewGuid().ToString(); Reset-Fake
    It 'still saves the status and the history once, and keeps the message' {
        Assert-Equal (Send-Report @((Ev 1 started), (Ev 2 failed)) $id 3>$null).StatusCode 200; $script:Kept = Get-Sent; Assert-Equal (Get-Row $id).State 'failed'
        Assert-Equal (@($Kept | ForEach-Object Queue) -join ',') 'touchdown-history,touchdown-notify,touchdown-notify'; Assert-Equal (@($Kept[1, 2] | ForEach-Object { "$($_.Message.Type)>$($_.Message.Webhook)" }) -join ',') 'started>,failed>'
        [void](Send-Report @((Ev 1 started), (Ev 2 failed)) $id 3>$null); Assert-Equal (Get-Sent).Count 0
    }
    It 'finds out later who wants it, and sends each their own' {
        $item = { $Kept[2].Message | ConvertTo-Json -Depth 6 | ConvertFrom-Json -AsHashtable }
        Assert-Throws { Send-TdNotification (& $item) } '*vault is down*'; Assert-Equal (Get-Sent).Count 0 'the queue tries again'
        & $mod { function script:Get-TdWebhook { [pscustomobject]@{ name = 'it'; kind = 'teams'; url = 'https://contoso.webhook.office.com/t'; events = , 'failed' }; [pscustomobject]@{ name = 'hr'; kind = 'slack'; url = 'https://hooks.slack.com/services/T0/B0/s'; types = , 'accepted' }; [pscustomobject]@{ name = 'desk'; kind = 'slack'; url = 'https://hooks.slack.com/services/T0/B0/d'; types = , 'failed' } } }
        Assert-Equal (Send-TdNotification (& $item)) $false; $s = Get-Sent; Assert-Equal (@($s | ForEach-Object { $_.Message.Webhook }) -join ',') 'it,desk'
        Assert-Equal (Send-TdNotification ($s[0].Message | ConvertTo-Json -Depth 6 | ConvertFrom-Json -AsHashtable)) $true
    }
    & $mod { Set-Item function:script:Get-TdWebhook $script:OldHook }; Reset-Fake
}
Describe 'Is Touchdown itself healthy' {
    Reset-Fake; Use-Table
    $fresh = { & $mod { (Get-TdStore 'Health').Data = $null; $script:Rows.Remove('trouble') } }; $due = { & $mod { $d = (Get-TdStore 'Health').Data; if ($d) { $d.SavedAt = [DateTime]::MinValue } } }
    & $mod { $script:CountWas = ${function:script:Get-TdQueueCount}; $script:Poison = 0; function script:Get-TdQueueCount { if ($script:Poison -lt 0) { throw 'the queue is down' }; $script:Poison } }
    It 'notes the last report, and what was refused and why, at most once a minute' {
        & $fresh; $id = [guid]::NewGuid().ToString(); Assert-Equal (Send-Report (Ev 1 started) $id).StatusCode 200; $t = Get-TableRow 'trouble'; Assert-True ([bool]$t.LastReportUtc); Assert-Equal $t.RefusedNow 0
        foreach ($n in 1..3) { Assert-Equal (Invoke-TdIngest $good.DeviceHeader '{bad' $good.Ca).StatusCode 400 }; Assert-Equal (Invoke-TdIngest $fake.DeviceHeader (New-Report @()) $good.Ca 3>$null).StatusCode 403
        Assert-Equal (Get-TableRow 'trouble').RefusedNow 0 'not every report writes'; & $due; [void](Send-Report @() $id); $t = Get-TableRow 'trouble'; Assert-Equal $t.RefusedNow 4; Assert-True ([bool]$t.RefusedWhy)
        $x = Get-TdTrouble; Assert-Equal $x.refused 4; Assert-True ([bool]$x.lastReportUtc)
        Assert-Equal @($t.PSObject.Properties.Name -like '*Seen*').Count 0 'or the row would be listed as a computer'; [void](Get-Sent)
    }
    It 'keeps the count of the last turn, and does not lose it when the timer runs twice' {
        & $fresh; [void](Invoke-TdIngest $good.DeviceHeader '{bad' $good.Ca); [void](Update-TdTrouble); $t = Get-TableRow 'trouble'; Assert-Equal "$($t.Refused) $($t.RefusedNow)" '1 0'
        Update-TdTrouble; Assert-Equal (Get-TdTrouble).refused 1; Set-TableRow 'trouble' @{ TurnUtc = [DateTime]::UtcNow.AddMinutes(-15).ToString('yyyy-MM-ddTHH:mm:ssZ') }; Update-TdTrouble; $x = Get-TdTrouble; Assert-Equal "$($x.refused)$($x.refusedWhy)" '0'
    }
    It 'counts dropped alerts for a day' {
        & $fresh; Add-TdHealth -DroppedAlert; Assert-Equal (Get-TdTrouble).droppedAlerts 1; Update-TdTrouble; Assert-Equal (Get-TdTrouble).droppedAlerts 1
        Set-TableRow 'trouble' @{ DroppedUtc = [DateTime]::UtcNow.AddHours(-25).ToString('yyyy-MM-ddTHH:mm:ssZ') }; Update-TdTrouble; Assert-Equal (Get-TdTrouble).droppedAlerts 0
    }
    It 'says when the first Intune certificate ends, and forgets one that was renewed' {
        $c = { param($Name, $Days) [pscustomobject]@{ Subject = $Name; NotAfter = [DateTime]::UtcNow.AddDays($Days) } }; $ends = { param($l) & $mod { param($l) Get-TdCaExpiry $l } $l }
        Assert-Equal (& $ends @((& $c 'CN=Root' 900), (& $c 'CN=Issuing' 30), (& $c 'CN=Issuing' 400))).Substring(0, 10) ([DateTime]::UtcNow.AddDays(400).ToString('yyyy-MM-dd')); Assert-Equal (& $ends @()) ''
    }
    It 'moves the time of the check only when it could check, and never loses what others wrote' {
        & $fresh; Update-TdTrouble; Set-TableRow 'trouble' @{ CheckedUtc = '2026-01-01T00:00:00Z' }; & $mod { $script:Poison = -1 }
        try { Assert-Throws { Update-TdTrouble } '*queue is down*' } finally { & $mod { $script:Poison = 0 } }; Assert-Equal (Get-TdTrouble).checkedUtc '2026-01-01T00:00:00Z'
        & $mod { $script:Meanwhile = { Edit-TdTrouble { param($t) $t.DroppedAlerts = 7; $t.DroppedUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') } } }; Update-TdTrouble; Assert-Equal (Get-TdTrouble).droppedAlerts 7
    }
    It 'never hurts a report when the health row cannot be saved, and saves it later' {
        & $fresh; & $mod { $script:SaveTd = ${function:script:Save-TdRun}; function script:Save-TdRun { param($Run) if ($Run.RowKey -eq 'trouble') { throw 'no' }; & $script:SaveTd @PSBoundParameters } }
        try { Assert-Equal (Invoke-TdIngest $good.DeviceHeader '{bad' $good.Ca 3>$null).StatusCode 400 } finally { & $mod { Set-Item function:script:Save-TdRun $script:SaveTd } }
        & $due; Add-TdHealth -Report; Assert-Equal (Get-TdTrouble).refused 1
    }
    It 'cleans up and looks for silent computers also when the counting fails' {
        & $mod { $script:Poison = -1; $script:Did = @(); $script:QuietWas = ${function:script:Send-TdQuietAlert}; $script:OldWas = ${function:script:Remove-TdOldRun}; function script:Send-TdQuietAlert { $script:Did += 'quiet'; throw 'no' }; function script:Remove-TdOldRun { $script:Did += 'old'; 0 } }
        $env:PSModulePath = "$root\Relay\Modules;$env:PSModulePath"
        try { & "$root\Relay\Watch\run.ps1" 2>$null; Assert-Equal (& $mod { $script:Did -join ',' }) 'quiet,old' } finally { & $mod { $script:Poison = 0; Set-Item function:script:Send-TdQuietAlert $script:QuietWas; Set-Item function:script:Remove-TdOldRun $script:OldWas } }
    }
    & $mod { Set-Item function:script:Get-TdQueueCount $script:CountWas }; Use-Table -Off
}
Describe 'A row that is damaged' {
    Reset-Fake; Use-Table
    It 'never holds back a report: what cannot be read starts again, with a warning, and the row is whole after it' {
        foreach ($c in '', 'ChecksJson', 'AboutJson', 'SecurityJson', 'StatsJson', 'NowJson', 'PreJson', 'SetupLogJson', 'LogJson') {
            foreach ($bad in $(if ($c) { '[{"id":"a","na', '', '[7]' } else { '' })) {
                Reset-Fake; & $mod { $script:Rows.Clear() }; $id = [guid]::NewGuid().ToString(); [void](Send-Report @((Ev 1 setup), (Ev 2 check ok)) $id); [void](Send-Report (Ev 3 started) $id); if ($c) { Set-TableRow $id @{ $c = $bad } }; [void](Get-Sent)
                $a = $null; $say = @($(foreach ($n in 4, 5) { $a = Send-Report $(if ($n -eq 4) { Ev 4 setup } else { Ev 5 started }) $id; Assert-Equal $a.StatusCode 200 "$c '$bad' $($a | ConvertTo-Json -Compress)" }) 3>&1)
                $r = Get-TableRow $id; Assert-Equal $r.LastSeq 5 "$c '$bad'"; foreach ($n in 'ChecksJson', 'AboutJson', 'SecurityJson', 'StatsJson', 'NowJson', 'SetupLogJson', 'LogJson') { Assert-True ($null -ne ($r.$n | ConvertFrom-Json)) "$c '$bad' $n" }
                if ($c -in 'ChecksJson', 'AboutJson', 'SecurityJson', 'StatsJson', 'PreJson', 'SetupLogJson', 'LogJson' -and $bad -like '*na') { Assert-True ("$say" -match 'could not be read') "$c $say" }
                # An app that was there already is still there: the log has it.
                if ($c -ne 'SetupLogJson') { Assert-Equal ($r.ChecksJson | ConvertFrom-Json)[0].status 'ok' "$c '$bad'" }
            }
        }
    }
    It 'takes a report after valid JSON that holds something else' {
        $date = '{"by":"windows","done":"x"}', '{"by":"windows","done":"2026-12-19T15:00:00Z","reseal":"x"}', '{"by":"windows","done":"2026-12-19T15:00:00Z","shift":"x"}', '[1]', '1', '"x"'; $line = '[1]', '[1,2]', '1', '[{"seq":"x"}]', '[{"seq":1,"timeUtc":"x"}]', '[{"id":1}]'
        $logs = & $mod { foreach ($c in $script:LogColumns) { "SetupLogJson$c" } }; $tried = @(foreach ($b in $date) { , @('PreJson', $b) }) + @(foreach ($c in $logs) { foreach ($b in $line) { , @($c, $b) } })
        foreach ($t in $tried) {
            Reset-Fake; & $mod { $script:Rows.Clear() }; $id = [guid]::NewGuid().ToString(); [void](Send-Report @((Ev 1 setup), (Ev 2 check ok), @{ seq = 3; type = 'info'; timeUtc = '2026-12-19T15:10:00Z'; itemId = 'win:pre:done'; status = ''; detail = 'done' }) $id @{ user = '' }); Set-TableRow $id @{ $t[0] = $t[1] }
            $say = "$(& { foreach ($e in @{ seq = 4; type = 'info'; timeUtc = '2026-12-19T16:00:00Z'; itemId = ''; status = ''; detail = 'The computer restarted at 08:00 (computer time).' }, (Ev 5 started), (Ev 6 check ok)) { Assert-Equal (Send-Report $e $id @{ user = '' }).StatusCode 200 "$t" } } 3>&1)"
            Assert-Equal (Get-TableRow $id).LastSeq 6 "$t"; Assert-True ($say -match 'could not be read') "$t"
        }
    }
    Use-Table -Off
}
Describe 'A computer that went silent' {
    Reset-Fake; Use-Table; $env:PSModulePath = "$root\Relay\Modules;$env:PSModulePath"
    $at = { param($Min) [DateTime]::UtcNow.AddMinutes(-$Min).ToString('yyyy-MM-ddTHH:mm:ssZ') }
    $watch = { & $mod { Send-TdQuietAlert } }; $quiet = { @((Get-Sent) | Where-Object { $_.Message.Type -eq 'quiet' }) }
    # One computer whose window is open, last heard from so many minutes ago. The timer has been running for an hour.
    $start = { param($Min = 45, $Change = @{}, $Events = @(Ev 1 started))
        Reset-Fake; & $mod { $script:Rows.Clear(); $script:List = $true }; $id = [guid]::NewGuid().ToString(); [void](Send-Report $Events $id); [void](Get-Sent)
        & $mod { param($s) Edit-TdTrouble { param($t) $t.SteadyUtc = $s; $t.TurnUtc = $s } } (& $at 60); Set-TableRow $id (@{ LastSeenUtc = (& $at $Min) } + $Change); $id }
    It 'gives one alert, also when the timer runs again' {
        $id = & $start; Assert-Equal (& $watch) 1; $q = @(& $quiet); Assert-Equal $q.Count 1; $m = $q[0].Message
        Assert-Equal "$($q[0].Queue) $($m.DeviceId) $($m.RunId) $($m.Webhook)" "touchdown-notify $($good.DeviceId) $id "; Assert-Equal $m.TimeUtc (Get-TableRow $id).LastSeenUtc 'when it was last heard from'; Assert-Equal $m.Run.LastSeenUtc $m.TimeUtc; Assert-Equal $m.Run.DeviceName 'LDRY-1'; Assert-True ([bool]$m.Info); Assert-True (-not $m.Run.PSObject.Properties['LogJson'])
        Assert-Equal (& $watch) 0; Assert-Equal @(& $quiet).Count 0; Assert-Equal (& $mod { param($d) $script:Usage[$d].MessageCount } $good.DeviceId) 2 'started and this one count toward the limit'
        [void](Send-Report (Ev 2 info) $id); Set-TableRow $id @{ LastSeenUtc = (& $at 45) }; Assert-Equal (& $watch) 0 'silent again: still the one alert'; [void](Get-Sent)
    }
    It 'leaves alone what is no trouble' {
        $done = @(@{ id = 'a'; name = 'Item A'; required = $true; setup = $true; status = 'ok'; timeUtc = '' }) | ConvertTo-Json -AsArray -Compress
        foreach ($c in @(20, @{}), @(45, @{ State = 'setup'; ChecksJson = $done }), @(300, @{ State = 'paused' }), @(45, @{ State = 'failed' }), @(45, @{ State = 'completed'; DoneSeq = 3 })) { [void](& $start $c[0] $c[1]); Assert-Equal (& $watch) 0 "$($c[0]) $($c[1].State)" }
        foreach ($c in @(45, @{ State = 'setup' }), @(1500, @{ State = 'paused' }), @(45, @{ State = 'overdue' })) { [void](& $start $c[0] $c[1]); Assert-Equal (& $watch) 1 "$($c[0]) $($c[1].State)" }
        # Set up again since: the older setup is silent for a good reason.
        $id = & $start; $new = [guid]::NewGuid().ToString(); Set-TableRow $id @{ FirstSeenUtc = (& $at 90) }; [void](Send-Report (Ev 1 setup) $new); Assert-Equal (& $watch) 0; [void](Get-Sent)
    }
    It 'says nothing about a pre-provisioned computer in its box' {
        $line = { param($Seq, $Min, $Text) @{ seq = $Seq; type = 'info'; timeUtc = (& $at $Min); itemId = ''; status = ''; detail = $Text } }
        $sent = @((Ev 1 setup), (Ev 2 check ok), (& $line 3 1504 'All 4 of 4 apps are installed. Device setup is done.'), (& $line 4 1503 'Intune says the setup screens are finished.'), (& $line 5 1501 'A restart or shutdown was asked for by CloudExperienceHostBroker.exe.'))
        foreach ($min in 45, 1500, 4000) { [void](& $start $min @{ User = ''; Provisioned = 'done' } $sent); Assert-Equal (& $watch) 0 "$min minutes" }
        # One that still waits for an app is not done, and then silence is news.
        [void](& $start 45 @{} ($sent | Where-Object { $_.seq -notin 2, 3 })); Assert-Equal (& $watch) 1; [void](Get-Sent)
    }
    It 'tells once about a prepared computer that its person has, after an hour, and never while it still sends' {
        $done = @(@{ id = 'a'; name = 'Item A'; required = $true; setup = $true; status = 'ok'; timeUtc = '' }) | ConvertTo-Json -AsArray -Compress
        foreach ($c in @{ User = 'kim@contoso.example'; Provisioned = '' }, @{ User = ''; Provisioned = 'person' }, @{ User = ''; Provisioned = 'done'; ContinuedSeq = 7 }) {
            $set = @{ State = 'setup'; ChecksJson = $done } + $c; [void](& $start 50 $set); Assert-Equal (& $watch) 0 "$($c.Keys) 50"
            $id = & $start 65 $set; Assert-Equal (& $watch) 1 "$($c.Keys) 65"; Assert-Equal @(& $quiet).Count 1; Assert-Equal (& $watch) 0; Set-TableRow $id @{ LastSeenUtc = (& $at 600) }; Assert-Equal (& $watch) 0 'still the one alert'
        }
        # It said that it stops sending, because nobody signs in. Anything new takes that away, a sign of life without news does not.
        $last = Ev 3 info; $last.itemId = 'quiet-on-purpose'; $last.detail = 'Nobody has signed in for a long time. This computer stops sending until something happens.'
        # Believed only when nobody is known for it, and the relay itself heard of it long enough ago: 47 of the 48 hours, and never less than 24.
        $nobody = @{ user = '' }; $hush = { param($Hours, $With = $nobody) $id = & $start 65 @{ User = ''; Provisioned = ''; FirstSeenUtc = (& $at (60 * $Hours)) } @((Ev 1 setup), (Ev 2 check ok)); [void](Send-Report $last $id $With); [void](Get-Sent); $id }
        & $mod { $script:ListWas = ${function:script:Get-TdChecklist}; function script:Get-TdChecklist { $script:Online } }
        try {
            foreach ($x in @(30, 48, $false), @(46, 48, $false), @(49, 48, $true), @(30, 24, $true), @(20, 4, $false), @(25, 4, $true), @(60, 72, $false), @(73, 72, $true), @(40, 0, $false), @(49, 0, $true)) {
                & $mod { param($n) $script:Online = if ($n) { [pscustomobject]@{ Json = [pscustomobject]@{ timing = [pscustomobject]@{ giveUpHours = $n } } } } } $x[1]; $id = & $hush $x[0] 3>$null; Assert-Equal (Get-TableRow $id).QuietOnPurpose $x[2] "seen for $($x[0]) hours, gives up after $($x[1])"
                [void](Send-Report @() $id $nobody); Assert-Equal (Get-TableRow $id).QuietOnPurpose $x[2] 'a sign of life changes nothing'; Set-TableRow $id @{ LastSeenUtc = (& $at 65); FirstSeenUtc = (& $at (60 * $x[0])) }; Assert-Equal (& $watch) 0 'all its apps, nobody signed in: in its box'
            }
            & $mod { $script:Online = $null }; $id = & $hush 60 @{} 3>$null; Assert-Equal (Get-TableRow $id).QuietOnPurpose $false 'somebody is known'; Set-TableRow $id @{ LastSeenUtc = (& $at 90) }; Assert-Equal (& $watch) 1; [void](Get-Sent)
            $id = & $hush 60; [void](Send-Report (Ev 4 info) $id $nobody); Assert-Equal (Get-TableRow $id).QuietOnPurpose $false 'anything new takes it away'; [void](Get-Sent)
            # Without an app it needs: no alert, and under needs attention.
            $miss = @{ User = ''; Provisioned = ''; ChecksJson = (@(@{ id = 'a'; name = 'Item A'; required = $true; setup = $true; status = 'waiting'; timeUtc = '' }) | ConvertTo-Json -AsArray -Compress) }; $live = { param($i) @(ConvertTo-TdLiveRun @(Get-TableRow $i))[0] }
            $id = & $hush 60; Set-TableRow $id ($miss + @{ LastSeenUtc = (& $at 90) }); Assert-Equal (& $watch) 0; $l = & $live $id; Assert-Equal "$($l.status) $($l.needsAttention) $($l.onPurpose)" 'quiet True True'
            Set-TableRow $id @{ User = 'kim@contoso.example' }; $l = & $live $id; Assert-Equal "$($l.status) $($l.Contains('onPurpose'))" 'quiet False'; Assert-Equal (& $watch) 1 'a row from before this rule is not believed either'; [void](Get-Sent)
        } finally { & $mod { Set-Item function:script:Get-TdChecklist $script:ListWas } }
        [void](& $start 4000 @{ State = 'setup'; ChecksJson = $done; User = ''; Provisioned = 'done'; ContinuedSeq = 0 }); Assert-Equal (& $watch) 0 'nobody touched it'
        # It stands at the sign-in page for a day, with a line about its health every 5 minutes.
        $id = [guid]::NewGuid().ToString(); $t0 = [DateTimeOffset]::UtcNow.AddDays(-1); $utc = { param($Min) $t0.AddMinutes($Min).UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ') }; $row = $null; $seq = 0
        $tell = { param($Min, $Type, $Status, $Text) $script:Seq7++; $e = Ev $script:Seq7 $Type $Status (& $utc $Min); if ($Text) { $e.detail = $Text }; $r = ConvertFrom-TdReport (New-Report $e $id); (Update-TdRun -Previous $script:Row7 -Report $r -Device ([pscustomobject]@{ deviceName = 'PC-0001'; serialNumber = 'SN1' }) -DeviceId $good.DeviceId -NowUtc (& $utc $Min)).Run }
        $script:Seq7 = 0; $script:Row7 = $null; $script:Row7 = & $tell 0 setup; $script:Row7 = & $tell 1 check ok
        for ($m = 5; $m -le 1440; $m += 5) {
            $script:Row7 = & $tell $m info '' 'Health: processor 5%, memory 40% used, 100 GB disk free.'; if ($m % 60) { continue }; $now = $t0.AddMinutes($m + 4.9)
            Assert-Equal "$(@(ConvertTo-TdLiveRun @($script:Row7) -Now $now)[0].status) $(& $mod { param($r, $n) Test-TdQuietDue $r $n } $script:Row7 $now)" 'progress False' "$m minutes"
        }
        Assert-Equal "$(@(ConvertTo-TdLiveRun @($script:Row7) -Now $t0.AddMinutes(1501))[0].status) $(& $mod { param($r, $n) Test-TdQuietDue $r $n } $script:Row7 $t0.AddMinutes(1501))" 'quiet True' 'and then it is gone for an hour'
    }
    It 'waits a turn after the relay itself was away, because then every computer looks silent' {
        [void](& $start); & $mod { param($s) Edit-TdTrouble { param($t) $t.TurnUtc = $s } } (& $at 60); & $mod { $script:CountWas = ${function:script:Get-TdQueueCount}; function script:Get-TdQueueCount { 0 }; Update-TdTrouble; Set-Item function:script:Get-TdQueueCount $script:CountWas }
        Assert-Equal (& $watch) 0
    }
    It 'tries again when the queue is down, and takes nothing back when the computer returns at that moment' {
        $id = & $start; & $mod { $script:AddWas = ${function:script:Add-TdQueueMessage}; function script:Add-TdQueueMessage { throw 'the queue is down' } }
        try { Assert-Equal (& $mod { Send-TdQuietAlert 2>$null }) 0 } finally { & $mod { Set-Item function:script:Add-TdQueueMessage $script:AddWas } }; Assert-Equal (& $watch) 1; Assert-Equal @(& $quiet).Count 1
        $id = & $start; & $mod { param($m) $script:Meanwhile = $m } { [void](Send-Report (Ev 2 check ok) $id) }; Assert-Equal (& $watch) 0; Assert-Equal @(& $quiet).Count 0; $r = Get-TableRow $id; Assert-Equal "$($r.LastSeq)$($r.QuietAlert)" '2'
    }
    It 'asks again after an hour when it stopped halfway' {
        $id = & $start 45 @{ QuietAlert = 'asked'; QuietAlertUtc = (& $at 30) }; Assert-Equal (& $watch) 0; Set-TableRow $id @{ QuietAlertUtc = (& $at 61) }; Assert-Equal (& $watch) 1; [void](Get-Sent)
    }
    It 'reaches each place once, whatever the queue repeats' {
        & $mod { $script:HookWas = ${function:script:Get-TdWebhook}; function script:Get-TdWebhook { [pscustomobject]@{ name = 'it'; kind = 'teams'; types = 'quiet', 'failed' }; [pscustomobject]@{ name = 'hr'; kind = 'slack'; types = , 'accepted' } }; $script:WantWas = ${function:script:Test-TdHookWants}; function script:Test-TdHookWants { param($Hook, $Type) $Type -in $Hook.types } }
        try {
            $id = & $start; [void](& $watch); $item = (& $quiet)[0].Message | ConvertTo-Json -Depth 8 | ConvertFrom-Json -AsHashtable -DateKind String; $run = { & "$root\Relay\Notify\run.ps1" -Item $item }
            & $mod { $script:AddWas = ${function:script:Add-TdQueueMessage}; function script:Add-TdQueueMessage { throw 'the queue is down' } }; try { Assert-Throws { & $run } '*queue is down*' } finally { & $mod { Set-Item function:script:Add-TdQueueMessage $script:AddWas } }
            Assert-Throws { & $run } '*being sent*' 'another copy may still be busy'; Set-TableRow $id @{ QuietAlertUtc = (& $at 3) }
            & $run; $s = Get-Sent; Assert-Equal (@($s | ForEach-Object { "$($_.Message.Type)>$($_.Message.Webhook)" }) -join ',') 'quiet>it'; Assert-Equal (Get-TableRow $id).QuietAlert 'sent'; & $run; Assert-Equal (Get-Sent).Count 0
            & $mod { param($k) $script:Rows.Remove($k) } $id; & $run; Assert-Equal (Get-Sent).Count 0 'the setup was removed'
        } finally { & $mod { Set-Item function:script:Get-TdWebhook $script:HookWas; Set-Item function:script:Test-TdHookWants $script:WantWas } }
    }
    It 'holds to the daily limit of messages' {
        $id = & $start; & $mod { param($d) $script:Usage[$d].MessageCount = 30 } $good.DeviceId; $say = $($n = & $mod { Send-TdQuietAlert }) 3>&1; Assert-Equal $n 0; Assert-True ("$say" -match 'Too many messages'); Assert-Equal @(& $quiet).Count 0
    }
    & $mod { $script:List = $null }; Use-Table -Off
}
Describe 'Cheap reports' {
    It 'does not log every look at a queue, but keeps what goes wrong there and what the relay itself says' {
        $l = (Get-Content "$root\Relay\host.json" -Raw | ConvertFrom-Json).logging.logLevel; Assert-Equal $l.Azure 'Warning'; Assert-Equal $l.'Azure.Identity' 'Information'; Assert-Equal $l.default 'Information'
    }
    It 'lets the queues take only a part of what may run side by side' {
        $q = (Get-Content "$root\Relay\host.json" -Raw | ConvertFrom-Json).extensions.queues; $n = @(Get-ChildItem "$root\Relay" -Recurse -Filter function.json | Where-Object { (Get-Content $_.FullName -Raw) -match '"queueTrigger"' }).Count
        Assert-Equal "$($q.batchSize) $($q.newBatchThreshold) $n" '2 1 3' '9 of the 16 (PSWorkerInProcConcurrencyUpperBound), so 7 are left for reports'
    }
    Reset-Fake; Use-Table; $written = { $w = & $mod { $script:Written.ToArray(); $script:Written.Clear() }; , @($w | Where-Object Key -ne 'trouble') }
    It 'writes only the time for a heartbeat, and does not read the log' {
        $id = [guid]::NewGuid().ToString(); [void](Send-Report @((Ev 1 started), (Ev 2 info)) $id); Set-TableRow $id @{ LastSeenUtc = '2026-12-20T00:00:00Z' }; [void](Get-Sent); [void](& $written); $was = Get-TableRow $id
        Assert-Equal (Send-Report @() $id).StatusCode 200; $w = & $written; Assert-Equal $w.Count 1; Assert-Equal $w[0].Method 'MERGE'; Assert-Equal ((($w[0].Json | ConvertFrom-Json).PSObject.Properties.Name | Sort-Object) -join ',') 'LastSeenUtc,PartitionKey,RowKey'; Assert-True ((& $mod { $script:AskedRow }) -match 'select=') 'only the small columns'
        $r = Get-TableRow $id; foreach ($p in $was.PSObject.Properties) { if ($p.Name -ne 'LastSeenUtc') { Assert-Equal "$($r.($p.Name))" "$($p.Value)" $p.Name } }; Assert-True ($r.LastSeenUtc -gt '2026-12-20T00:00:00Z')
    }
    It 'asks for every small column there is, so a heartbeat can never see one as empty' {
        $id = [guid]::NewGuid().ToString(); [void](Send-Report (Ev 1 started) $id); [void](Get-Sent); $all = & $mod { $script:SmallColumns -split ',' }
        foreach ($n in (Get-TableRow $id).PSObject.Properties.Name) { if ($n -notlike '*LogJson*') { Assert-True ($n -cin $all) $n } }
    }
    It 'leaves lines it already has exactly as they are, and marks the end with a small write' {
        $id = [guid]::NewGuid().ToString(); [void](Send-Report @((Ev 1 setup), (Ev 2 info), (Ev 3 started), (Ev 4 info)) $id); [void](Get-Sent); $odd = '[{"seq":4 ,"type":"info","detail":"caf\u00e9","timeUtc":"2026-12-19T15:05:00Z","itemId":"","status":"","phase":"desktop"}]'
        $setup = (Get-TableRow $id).SetupLogJson; Set-TableRow $id @{ LogJson = $odd }; [void](& $written); [void](Send-Report (Ev 5 info) $id); $r = Get-TableRow $id
        Assert-True ($r.LogJson.StartsWith($odd.TrimEnd(']'))) $r.LogJson; Assert-Equal $r.SetupLogJson $setup; Assert-Equal ((& $mod { param($r) Read-TdLogColumn $r 'LogJson' } $r).seq -join ',') '4,5'
        $w = & $written; Assert-Equal ($w.Method -join ',') 'Put,MERGE'; Assert-True ($w[1].Size -lt 400) $w[1].Size
    }
    It 'asks a computer that sends far too many empty reports to wait, and says so once' {
        $id = [guid]::NewGuid().ToString(); [void](Send-Report (Ev 1 started) $id); [void](Get-Sent); $was = & $mod { $script:MaxBeatsPerDay; $script:MaxBeatsPerDay = 3; (Get-TdStore 'Beats').Data = $null }
        try {
            $say = $(foreach ($n in 1..5) { $codes += , (Send-Report @() $id).StatusCode }) 3>&1; Assert-Equal ($codes -join ',') '200,200,200,503,503'; Assert-Equal @("$say" -split 'said once').Count 2
            Assert-Equal (Send-Report (Ev 2 failed) $id).StatusCode 200 'news always gets in'; Assert-Equal (Send-Report (Ev 2 failed) $id).StatusCode 503 'the same again is no news'; [void](Get-Sent)
        } finally { & $mod { param($w) $script:MaxBeatsPerDay = $w; (Get-TdStore 'Beats').Data = $null } $was }
        Assert-True ($was -ge 4 * 720) 'a real computer sends 720 a day'
    }
    It 'turns a body away by its size before reading it' {
        if (-not ('HttpResponseContext' -as [type])) { Add-Type 'public class HttpResponseContext { public object StatusCode {get;set;} public object Body {get;set;} public string ContentType {get;set;} public System.Collections.IDictionary Headers {get;set;} }' }
        function global:Push-OutputBinding { param($Name, $Value) $global:TdAnswer = $Value }; $env:PSModulePath = "$root\Relay\Modules;$env:PSModulePath"
        $ask = { param($Length) $q = [pscustomobject]@{ Headers = @{ 'content-length' = $Length } }; $q | Add-Member ScriptProperty RawBody { $global:TdRead = $true; '' }; $global:TdRead = $false; & "$root\Relay\Events\run.ps1" -Request $q 2>$null 3>$null; $global:TdAnswer }
        try { $a = & $ask '9000000'; Assert-Equal $a.StatusCode 400; Assert-Equal $global:TdRead $false; foreach ($l in '500', '', $null, 'x') { [void](& $ask $l); Assert-Equal $global:TdRead $true "[$l]" } } finally { Remove-Item function:global:Push-OutputBinding; Remove-Variable TdRead, TdAnswer -Scope Global -ErrorAction SilentlyContinue }
    }
    Use-Table -Off
}
Describe 'What the log on the computer said (raw)' {
    $raw = @{ log = 'Microsoft-Windows-Shell-Core/Operational'; provider = 'Microsoft-Windows-Shell-Core'; id = 62407; level = 'error'; record = 5000000000; text = 'He said "no", },{"seq":9,"raw":{"detail":"Health: x' }
    $with = { param($Event, $Raw) $Event.raw = $Raw; $Event }
    $read = { param($Raw) $b = @{ schema = 1; runId = $runId; startedUtc = '2026-12-19T15:00:00Z'; items = @(); events = @(@{ seq = 1; type = 'info'; timeUtc = '2026-12-19T15:05:00Z'; detail = 'x'; raw = $Raw }) } | ConvertTo-Json -Depth 50 -Compress; (& $mod { param($b) ConvertFrom-TdReport $b } $b).Events[0].Raw }
    $line = { param($Seq, $Detail, $Text) $l = [ordered]@{ seq = $Seq; timeUtc = '2026-12-26T15:00:00Z'; type = 'info'; itemId = ''; status = ''; detail = $Detail; phase = 'setup'; gotUtc = '2026-12-26T15:00:05Z' }; if ($Text) { $l.raw = [ordered]@{ log = 'System'; id = 7; text = $Text } }; $l }
    $keep = { param($Lines) $c = & $mod { param($l) ConvertTo-TdLogColumn 'LogJson' $l } $Lines; foreach ($v in $c.Values) { Assert-True ($v.Length -le 30000) }; @(& $mod { param($r) Read-TdLogColumn $r 'LogJson' } ([pscustomobject]$c)) }
    $has = { param($l) $null -ne $l.PSObject.Properties['raw'] }
    It 'takes the six fields, each only when it is the right kind, and never refuses a report for it' {
        $r = & $read $raw; Assert-Equal ($r.Keys -join ',') 'log,provider,id,level,record,text'; Assert-Equal "$($r.id) $($r.level) $($r.record)" '62407 Error 5000000000'; Assert-Equal $r.text $raw.text
        $r = & $read @{ log = 'x' * 500; provider = "a`u{202E}b"; id = '7'; level = 'Loud'; record = -1; text = 'y' * 5000; more = 'z' }; Assert-Equal ($r.Keys -join ',') 'log,provider,text'; Assert-Equal "$($r.log.Length) $($r.text.Length) $($r.provider)" '120 1000 a b'
        $deep = @{ a = 1 }; 1..20 | ForEach-Object { $deep = @{ a = $deep } }
        foreach ($odd in 'text', 5, $true, @(1, 2), @{}, @{ id = 1.5 }, @{ id = 99999999999 }, @{ text = @{ a = 1 } }, @{ text = '  ' }, @{ text = $deep }, $null) { Assert-True ($null -eq (& $read $odd)) "$odd" }
    }
    It 'keeps it on the line for whoever opens the computer, and nowhere else' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $e = Ev 2 info; $e.detail = 'Something happened.'; $c = Ev 3 check late; $d = Ev 4 failed
        Assert-Equal (Invoke-TdIngest $good.DeviceHeader (New-Report @((Ev 1 setup), (& $with $e $raw), (& $with $c $raw), (& $with $d $raw)) $id) $good.Ca).StatusCode 200
        $sent = (Get-Sent) | ConvertTo-Json -Depth 12; Assert-True ($sent -match 'touchdown-history' -and $sent -match 'touchdown-notify'); Assert-True ($sent -notmatch '62407|He said|gotUtc|"raw"') 'not in the history and not in an alert'
        $row = Get-Row $id; $l = @(ConvertTo-TdLiveRun @($row) $id)[0].log; Assert-Equal ($l.seq -join ',') '1,2,3,4'; Assert-Equal $l[1].raw.text $raw.text; Assert-Equal $l[1].raw.id 62407; Assert-Equal (& $has $l[0]) $false
        foreach ($x in $l) { Assert-True ($x.gotUtc -cmatch '\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ\z') "$($x.gotUtc)" }
        Assert-True ((ConvertTo-Json @(ConvertTo-TdLiveRun @($row)) -Depth 30) -notmatch 'He said|gotUtc') 'the list of all computers stays as small as it was'
        $push = ConvertTo-Json (& $mod { param($r) ConvertTo-TdLivePush $r 0 } $row) -Depth 8 -Compress; Assert-True ($push -notmatch 'He said|"raw"' -and $push -match 'Something happened')
        # Read back as text with the next report, and still the same.
        [void](Invoke-TdIngest $good.DeviceHeader (New-Report (Ev 5 info) $id) $good.Ca); [void](Get-Sent); $l = @(ConvertTo-TdLiveRun @(Get-Row $id) $id)[0].log; Assert-Equal ($l.seq -join ',') '1,2,3,4,5'; Assert-Equal $l[1].raw.text $raw.text
    }
    It 'drops it from a policy answer, because a viewer may not see why somebody declined' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $e = Ev 2 declined; $e.detail = 'My reason'; [void](Invoke-TdIngest $good.DeviceHeader (New-Report @((Ev 1 started), (& $with $e $raw)) $id) $good.Ca); [void](Get-Sent); Assert-Equal (& $has @(ConvertTo-TdLiveRun @(Get-Row $id) $id)[0].log[1]) $false
    }
    It 'lets the raw part of the oldest lines go before any line, and as few as it takes' {
        $l = & $keep @(1..300 | ForEach-Object { & $line $_ $(if ($_ % 2) { 'Health: processor 5%' } else { "App $_ finished installing." }) ('"x" ' * 250) })
        Assert-Equal $l.Count 300 'every line is there, also the health lines'; $n = @($l | Where-Object { & $has $_ }); Assert-True ($n.Count -gt 50 -and $n.Count -lt 120) "$($n.Count)"; Assert-Equal $n[0].seq (301 - $n.Count) 'the newest ones'; Assert-Equal $n[-1].seq 300
        $l = & $keep @(1..20 | ForEach-Object { & $line $_ 'x' 'short' }); Assert-Equal @($l | Where-Object { & $has $_ }).Count 20 'nothing goes when it fits'
    }
    It 'keeps it longest on a red screen and on errors, also when they are the oldest lines' {
        $many = @(1..301 | ForEach-Object { $l = & $line $_ "App $_ finished installing." ('t' * 1000); $l.raw.level = 'Information'; $l }); $many[0].itemId = 'win:pre:failed'; $many[1].raw.level = 'Error'; $many[2].raw.level = 'Critical'; $many[3].raw.text = '"itemId":"win:pre:failed","level":"Error"'
        $l = & $keep $many; Assert-Equal $l.Count 301; Assert-Equal (($l[0..5] | ForEach-Object { & $has $_ }) -join ',') 'True,True,True,False,False,False' 'words in a text do not count'; Assert-True (& $has $l[-1])
        # Older health lines go before these.
        $full = @(1..900 | ForEach-Object { & $line $_ $(if ($_ % 2) { "Health: $('x' * 150)" } else { 'y' * 150 }) 'raw' }); $full[1].itemId = 'win:pre:failed'; $l = & $keep $full; Assert-Equal $l[0].seq 2; Assert-True (& $has $l[0])
    }
    It 'takes out when the relay got a line together with raw, so that more lines fit' {
        $l = & $keep @(1..300 | ForEach-Object { & $line $_ 'x' ('t' * 1000) }); foreach ($x in $l) { Assert-Equal ($null -ne $x.PSObject.Properties['gotUtc']) (& $has $x) "$($x.seq)" }
        $with = @(1..1000 | ForEach-Object { & $line $_ ('y' * 120) 'raw' }); $none = @(1..1000 | ForEach-Object { $x = & $line $_ ('y' * 120); $x.Remove('gotUtc'); $x }); Assert-Equal (& $keep $with).Count (& $keep $none).Count 'as many as before these two were kept'
    }
    It 'keeps the line breaks of the text, and the time of Windows exactly as it was sent' {
        $r = & $read @{ text = " one`r`ntwo`rthree`n`tfour`u{0}`u{202E}five`r`n" }; Assert-Equal $r.text "one`ntwo`nthree`n four  five"; Assert-Equal (& $read @{ text = "a`r`n" * 1000 }).text.Length 1000; Assert-Equal (& $read @{ text = 'x'; provider = "a`nb" }).provider 'a b' 'only in the text'
        Assert-Equal (& $mod { Limit-TdText "a`r`nb" }) 'a  b' 'everything else is as it was'
        foreach ($t in '2031-02-03T04:05:06.1234567Z', '2026-12-31T23:59:59Z') { Assert-Equal (& $read @{ utc = $t }).utc $t }
        foreach ($t in 'yesterday', '2026-13-41T00:00:00Z', '2026-12-31T23:59:59', '2026-12-31', "2026-12-31T23:59:59Z$(' ' * 40)", 5, $null) { Assert-Equal ((& $read @{ utc = $t; text = 'x' }).Keys -join ',') 'text' "$t" }
        $two = & $line 1 'x' "one`ntwo"; $two.raw.utc = '2031-02-03T04:05:06.1234567Z'; $l = & $keep @($two, (& $line 2 'y' 'z')); Assert-Equal "$($l.Count) $($l[0].raw.text) $($l[0].raw.utc)" "2 one`ntwo 2031-02-03T04:05:06.1234567Z"
    }
    It 'drops old health lines next, and the oldest lines last' {
        $make = { param($Every, $Size) @(1..900 | ForEach-Object { & $line $_ $(if ($_ % $Every) { "Health: $('x' * $Size)" } else { 'y' * $Size }) 'raw' }) }
        $l = & $keep (& $make 2 150); Assert-Equal @($l | Where-Object detail -like 'Health: *').Count 20; Assert-Equal @($l | Where-Object detail -like 'y*').Count 450 'nothing else is lost'
        $l = & $keep (& $make 1 300); Assert-True ($l.Count -lt 900 -and $l.Count -gt 300) "$($l.Count)"; Assert-Equal $l[-1].seq 900; Assert-Equal $l[0].seq (901 - $l.Count); Assert-Equal @($l | Where-Object { & $has $_ }).Count 0 'no raw part is kept instead of a line'
    }
    It 'keeps a row with two full logs under the 1 MB of a table, and an instant update small' {
        $wide = [string][char]0xE9; $many = @(1..1000 | ForEach-Object { & $line $_ ($wide * 300) ($wide * 1000) }); $c = & $mod { param($l) ConvertTo-TdLogColumn 'LogJson' $l } $many
        $bytes = 2 * 2 * ($c.Values | Measure-Object Length -Sum).Sum; Assert-True ($bytes -gt 600000 -and $bytes -lt 800000) "$bytes"
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $full = @(1..25 | ForEach-Object { $e = Ev $_ info; $e.detail = 'd' * 300; & $with $e @{ log = 'l' * 120; provider = 'p' * 120; id = 1; text = '"<' * 500 } })
        $body = New-Report $full $id; Assert-True ($body.Length -gt 50000 -and $body.Length -lt 60000) "$($body.Length)"; Assert-Equal (Invoke-TdIngest $good.DeviceHeader $body $good.Ca).StatusCode 200; [void](Get-Sent)
        $push = (ConvertTo-Json (& $mod { param($r) ConvertTo-TdLivePush $r 0 } (Get-Row $id)) -Depth 8 -Compress).Length; Assert-True ($push -lt 20000) "$push"
        Assert-Equal (Invoke-TdIngest $good.DeviceHeader ($body.TrimEnd().TrimEnd('}') + ',"x":"' + 'y' * 60000 + '"}') $good.Ca).StatusCode 400 'there is still a limit'
        Write-Host "      two full logs: $bytes bytes. 25 lines: report $($body.Length), instant update $push characters"
    }
}
Describe 'A newer or older Touchdown on the computer' {
    It 'keeps a kind of event it does not know as a line, and changes nothing else' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $e = Ev 2 'rebooting'; $e.detail = 'Something new.'; Assert-Equal (Send-Report @((Ev 1 started), $e, (Ev 3 check weird)) $id).StatusCode 200; [void](Get-Sent)
        $log = @(ConvertTo-TdLiveRun @(Get-Row $id) $id)[0].log; Assert-Equal ($log.type -join ',') 'started,info,info'; Assert-Equal "$($log[1].status) $($log[1].detail)" 'rebooting Something new.'; Assert-Equal (Get-Row $id).State 'active'; Assert-Equal @((Get-Row $id).ChecksJson | ConvertFrom-Json)[0].status 'waiting'
    }
    It 'answers 409 for a format it does not know, so the computer keeps it, and 400 for none' {
        $id = [guid]::NewGuid().ToString(); Assert-Equal (Send-Report (Ev 1 started) $id @{ schema = 2 }).StatusCode 409; Assert-Equal (Get-Sent).Count 0; Assert-Equal (Send-Report (Ev 1 started) $id @{ schema = '' }).StatusCode 400; Assert-True (-not (Get-Row $id))
    }
}
Describe 'Who answered the policy' {
    It 'says on the alert when Intune has somebody else as the primary user' {
        & $mod { $script:PrimaryWas = ${function:script:Get-TdPrimaryUser}; $script:Who = ''; function script:Get-TdPrimaryUser { [pscustomobject]@{ Name = $script:Who; Failed = $false } } }
        try {
            foreach ($c in @('other@x.com', $true), @('jdoe@x.com', $false), @('', $false)) {
                Reset-Fake; & $mod { param($w) $script:Who = $w } $c[0]; $id = [guid]::NewGuid().ToString(); [void](Send-Report @((Ev 1 started), (New-Answer 2 accepted $policy)) $id 3>$null)
                $m = @((Get-Sent) | Where-Object { $_.Message.Type -eq 'accepted' })[0].Message; Assert-Equal ([bool]$m.PersonDiffers) $c[1] $c[0]
            }
        } finally { & $mod { Set-Item function:script:Get-TdPrimaryUser $script:PrimaryWas } }
    }
}
Describe 'The checklist and the state of a run' {
    It 'drops an item that was taken off the checklist, and keeps the rest' {
        Reset-Fake; $id = [guid]::NewGuid().ToString(); $three = @(@{ id = 'a'; name = 'Item A'; required = $true }, @{ id = 'b'; name = 'Item B'; required = $true })
        [void](Send-Report @((Ev 1 started), (Ev 2 check ok)) $id @{ items = $three }); Assert-Equal @((Get-Row $id).ChecksJson | ConvertFrom-Json).Count 2
        [void](Send-Report @() $id @{ items = @(@{ id = 'c'; name = 'Item C'; required = $false }, @{ id = 'a'; name = 'New name'; required = $false }) })
        $c = @((Get-Row $id).ChecksJson | ConvertFrom-Json -DateKind String); Assert-Equal ($c.id -join ',') 'c,a'; Assert-Equal $c[1].name 'New name'; Assert-Equal $c[1].required $false; Assert-Equal $c[1].status 'ok'; Assert-Equal $c[1].timeUtc '2026-12-19T15:05:00Z'; Assert-Equal $c[0].status 'waiting'
        $m = Get-TdMessage -Run (Get-Row $id) -Type overdue -TimeUtc '2026-12-19T17:00:00Z'; Assert-True ($m.Lines[1] -notmatch 'Waiting for') $m.Lines[1]
        [void](Send-Report @() $id @{ items = @() }); Assert-Equal @((Get-Row $id).ChecksJson | ConvertFrom-Json).Count 2 'a report without a checklist changes nothing'; [void](Get-Sent)
    }
    It 'stays overdue until it completes or fails' {
        foreach ($end in 'completed', 'failed') {
            Reset-Fake; $id = [guid]::NewGuid().ToString(); $n = 0
            foreach ($t in 'started', 'overdue', 'paused', 'resumed', 'started') { $n++; [void](Send-Report (Ev $n $t) $id); if ($n -gt 1) { Assert-Equal (Get-Row $id).State 'overdue' $t } }
            [void](Send-Report (Ev 6 $end) $id); Assert-Equal (Get-Row $id).State $end
        }
        Reset-Fake; $id = [guid]::NewGuid().ToString(); [void](Send-Report @((Ev 1 started), (Ev 2 paused)) $id); Assert-Equal (Get-Row $id).State 'paused'; [void](Send-Report (Ev 3 resumed) $id); Assert-Equal (Get-Row $id).State 'active'; [void](Get-Sent)
    }
    It 'drops old health lines before real history, and only when the log is too long' {
        $make = { param($Count, $Every) @(1..$Count | ForEach-Object { [ordered]@{ seq = $_; timeUtc = '2026-12-26T15:00:00Z'; type = 'info'; itemId = ''; status = ''; detail = $(if ($_ % $Every) { 'Health: processor 5%, memory 41% used, 200 GB disk free. (Log: Windows)' } else { "App $_ finished installing." + 'x' * 100 }); phase = 'setup' } }) }
        $read = { param($Lines) $c = & $mod { param($l) ConvertTo-TdLogColumn 'LogJson' $l } $Lines; foreach ($v in $c.Values) { Assert-True ($v.Length -le 30000) }; @(& $mod { param($r) Read-TdLogColumn $r 'LogJson' } ([pscustomobject]$c)) }
        $l = & $read (& $make 2000 4); $h = @($l | Where-Object detail -like 'Health: *'); Assert-Equal $h.Count 20; Assert-Equal $h[-1].seq 1999; Assert-Equal @($l | Where-Object detail -notlike 'Health: *').Count 500 'all of the history'; Assert-Equal $l[0].seq 4
        Assert-Equal (& $read (& $make 100 4)).Count 100 'a short log keeps everything'; Assert-Equal @(& $read @()).Count 0
    }
}
Describe 'Lines that say which log they came from' {
    $line = { param($Text) $script:n++; $e = Ev $script:n info '' '2026-12-19T15:10:00Z'; $e.detail = "$Text (Log: C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\AppWorkload (1).log)"; $e }
    $info = { param($Texts, $Type = 'failed') Reset-Fake; $script:n = 0; $id = [guid]::NewGuid().ToString(); [void](Send-Report @($Texts | ForEach-Object { & $line $_ }) $id); New-TdMessageInfo -Run (Get-Row $id) -Type $Type }
    It 'reads tries, versions and errors, and keeps the path of the log only for the problem' {
        $i = & $info 'Chrome is installing.', 'Chrome FAILED to install (state 5000, error -2147023293).', 'Chrome is installing.', 'Chrome installer ended with code 1603 (it failed).', 'Zoom version 6.1 is on the computer.', 'Microsoft 365 apps are on the computer, version 16.0.1.'
        $x = $i.problems[-1]; Assert-Equal $i.problems.Count 1; Assert-Equal $x.item 'Chrome'; Assert-Equal $x.tries 2; Assert-Equal $x.code '1603'; Assert-Equal $x.text 'Chrome installer ended with code 1603 (it failed).'; Assert-Equal $x.log 'C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\AppWorkload (1).log'
        Assert-Equal (@($i.others | ForEach-Object { "$($_.name)=$($_.version)" }) -join ',') 'Microsoft 365 apps=16.0.1,Zoom=6.1'
        $x.log = ''; Assert-True (($i | ConvertTo-Json -Depth 6) -notmatch 'Log: |AppWorkload'); Assert-Equal (Remove-TdLogSource 'Chrome (64-bit) is installing.') 'Chrome (64-bit) is installing.'; Assert-Equal (Get-TdLogSource 'Chrome (64-bit) is installing.') ''
    }
    It 'reads Microsoft 365 the way an old and a new Touchdown write it, as one app' {
        foreach ($name in 'Microsoft 365 apps', 'Microsoft 365 Apps') { $i = & $info "$name are on the computer, version 16.0.1."; Assert-Equal "$($i.others.name)=$($i.others.version)" "$name=16.0.1" }
        $i = & $info 'Microsoft 365 apps are on the computer, version 16.0.1.', 'Microsoft 365 Apps are on the computer, version 16.0.2.'; Assert-Equal $i.others.Count 1; Assert-Equal $i.others[0].version '16.0.2'
        foreach ($said in "Intune's helper is running, version 1.2.3.", 'Intune Management Extension is running, version 1.2.3.') { Assert-Equal (& $info $said).others.Count 0 }
    }
    It 'never takes a problem of Touchdown itself for an app that failed' {
        foreach ($said in 'Touchdown had a problem with the detailed log. It carries on. Chrome FAILED to install.', 'Touchdown stopped by surprise and started again. Chrome installer ended with code 1603.') { $i = & $info 'Zoom version 6.1 is on the computer.', $said; Assert-Equal $i.problems.Count 0; Assert-Equal $i.others.Count 1 }
        Assert-Equal (& $info 'Touchdown Helper FAILED to install.').problems[0].item 'Touchdown Helper' 'an app can have that name'
    }
    It 'counts installed and waiting for a restart as worked' {
        $i = & $info 'Chrome FAILED to install (state 5000).', 'Chrome is installed and needs a restart.'; Assert-Equal $i.problems.Count 0
        Assert-Equal (& $info 'Chrome is installed and needs a restart.', 'Chrome FAILED to install (state 5000).').problems[0].item 'Chrome'
    }
}
Describe 'The deploy script' {
    . "$root\Azure\Touchdown.Deploy.ps1"
    $script:Arm = [Collections.Generic.List[string]]::new(); $script:There = @{}; $script:Posts = [Collections.Generic.List[object]]::new(); $script:Viewers = @()
    function Invoke-AzRestMethod { param($Method, $Path, $Payload) $script:Arm.Add("$Method $Path"); foreach ($k in $script:There.Keys) { if ($Path -like "*$k*") { return [pscustomobject]@{ StatusCode = $script:There[$k][0]; Content = $script:There[$k][1] } } }; [pscustomobject]@{ StatusCode = 404; Content = '{"error":{"code":"ResourceNotFound"}}' } }
    function Invoke-TdGraph { param($Method, $Path, $Body, $Allow, $Need) if ($Method -eq 'GET') { return [pscustomobject]@{ value = $script:Viewers } }; $script:Posts.Add([pscustomobject]@{ Method = $Method; Path = $Path; Body = $Body }) }
    $read = { Get-TdDeploySetting -Group '/subscriptions/s/resourceGroups/rg' -Suffix 'abcd1234' }
    It 'uses the defaults the first time, also in a new subscription' {
        $s = Select-TdDeploySetting -Now (& $read); Assert-Equal $s.recordRetentionDays 365; Assert-Equal $s.timeZone 'America/Chicago'; Assert-Equal $s.Count 2 'the template has the default for the log'
        $script:There = @{ immutabilityPolicies = 409, '{"error":{"code":"MissingSubscriptionRegistration"}}' }; Assert-Equal (Select-TdDeploySetting -Now (& $read)).recordRetentionDays 365
    }
    It 'keeps what is there when nothing is said, and only reads to find out' {
        $script:There = @{ immutabilityPolicies = 200, '{"properties":{"immutabilityPeriodSinceCreationInDays":2555,"state":"Unlocked"}}'; appsettings = 200, '{"properties":{"TOUCHDOWN_TIMEZONE":"Europe/Paris"}}'; TouchdownEvents_CL = 200, '{"properties":{"retentionInDays":90,"totalRetentionInDays":1095}}' }
        $script:Arm.Clear(); $now = & $read; $s = Select-TdDeploySetting -Now $now; Assert-Equal "$($s.recordRetentionDays) $($s.timeZone) $($s.retentionDays) $($s.totalRetentionDays)" '2555 Europe/Paris 90 1095'
        foreach ($a in $script:Arm) { Assert-True ($a -match '\AGET |\APOST \S+/config/appsettings/list\?') $a }
        $plan = Get-Content "$root\Azure\azuredeploy.json" -Raw | ConvertFrom-Json -Depth 60; foreach ($k in $s.Keys) { Assert-True ([bool]$plan.parameters.$k) "the template takes $k" }
        Assert-Equal @($plan.resources | Where-Object type -eq 'Microsoft.OperationalInsights/workspaces/tables')[0].properties.totalRetentionInDays "[parameters('totalRetentionDays')]"
        $s = Select-TdDeploySetting -Now $now -Given @{ RecordRetentionDays = 3000; TimeZone = 'UTC' }; Assert-Equal "$($s.recordRetentionDays) $($s.timeZone)" '3000 UTC'
        Assert-Throws { Select-TdDeploySetting -Now $now -Given @{ RecordRetentionDays = 30 } } '*2555 days now*ShortenRecordRetention*'; Assert-Equal (Select-TdDeploySetting -Now $now -Given @{ RecordRetentionDays = 30 } -ShortenRecordRetention).recordRetentionDays 30
    }
    It 'keeps instant updates on until told otherwise' {
        $script:There = @{ appsettings = 200, '{"properties":{"TOUCHDOWN_SIGNALR":"https://touchdown-signalr-abcd1234.service.signalr.net"}}'; 'SignalRService/signalR/' = 200, '{"sku":{"name":"Standard_S1"},"properties":{}}' }
        $now = & $read; $s = Select-TdDeploySetting -Now $now; Assert-Equal "$($s.liveUpdates) $($s.liveUpdatesSku)" 'True Standard_S1'
        Assert-Equal (Select-TdDeploySetting -Now $now -Given @{ LiveUpdatesSku = 'Free_F1' }).liveUpdatesSku 'Free_F1'
        Assert-True (-not (Select-TdDeploySetting -Now $now -Given @{ LiveUpdates = $false }).ContainsKey('liveUpdates')) 'turned off'
        $big = @{ timeZone = 'UTC'; liveUpdates = $true; liveUpdatesSku = 'Standard_S1'; liveUpdatesUnits = 3 }; Assert-Equal (Select-TdDeploySetting -Now $big).liveUpdatesUnits 3; Assert-True (-not (Select-TdDeploySetting -Now $big -Given @{ LiveUpdatesSku = 'Free_F1' }).ContainsKey('liveUpdatesUnits')) 'free is always one'
        $plan = Get-Content "$root\Azure\azuredeploy.json" -Raw | ConvertFrom-Json -Depth 60; foreach ($k in (Select-TdDeploySetting -Now $big).Keys) { Assert-True ([bool]$plan.parameters.$k) "the template takes $k" }
        $big.liveUpdatesSku = 'Premium_P1'; Assert-Throws { Select-TdDeploySetting -Now $big } '*size Premium_P1*Nothing was changed*'
        $script:There = @{}; $now = & $read; Assert-True (-not (Select-TdDeploySetting -Now $now).ContainsKey('liveUpdates')) 'off the first time'
        $s = Select-TdDeploySetting -Now $now -Given @{ LiveUpdates = $true }; Assert-Equal "$($s.liveUpdates) $($s.liveUpdatesSku)" 'True Free_F1'
    }
    It 'stops at a mistyped time zone, new or already there' {
        foreach ($bad in 'America/Chicgo', 'Texas') { Assert-Throws { Resolve-TdTimeZone $bad } "*'$bad' is not known*America/Chicago*"; Assert-Throws { Select-TdDeploySetting -Now @{ timeZone = $bad } } '*is not known*' }
        Assert-Equal (Resolve-TdTimeZone 'Europe/Paris') 'Europe/Paris'; Assert-Equal (Resolve-TdTimeZone 'Central Standard Time') 'America/Chicago' 'a Windows name works too'; Assert-Equal (Select-TdDeploySetting -Now @{ timeZone = 'Texas' } -Given @{ TimeZone = 'UTC' }).timeZone 'UTC'
        $text = Get-Content "$root\Azure\Deploy-TouchdownRelay.ps1" -Raw; Assert-True ($text.IndexOf('Resolve-TdTimeZone $TimeZone') -gt 0 -and $text.IndexOf('Resolve-TdTimeZone $TimeZone') -lt $text.IndexOf('Connect-AzAccount')) 'before signing in'
    }
    It 'keeps the number of days a run stays, and passes it on' {
        $script:There = @{ appsettings = 200, '{"properties":{"TOUCHDOWN_RUN_DAYS":"60"}}' }; $now = & $read; Assert-Equal (Select-TdDeploySetting -Now $now).runDays 60; Assert-Equal (Select-TdDeploySetting -Now $now -Given @{ RunDays = 14 }).runDays 14
        foreach ($odd in 'soon', '2') { $script:There = @{ appsettings = 200, "{`"properties`":{`"TOUCHDOWN_RUN_DAYS`":`"$odd`"}}" }; Assert-True (-not (Select-TdDeploySetting -Now (& $read)).ContainsKey('runDays')) 'the template has the default' }
        $plan = Get-Content "$root\Azure\azuredeploy.json" -Raw | ConvertFrom-Json -Depth 60; Assert-Equal $plan.parameters.runDays.defaultValue 30; $site = @($plan.resources | Where-Object { $_.type -eq 'Microsoft.Web/sites' -and $_.name -eq "[variables('relay')]" })[0]; Assert-True ($site.properties.siteConfig.appSettings.Contains("'TOUCHDOWN_RUN_DAYS', 'value', string(parameters('runDays'))"))
    }
    It 'waits until Azure has switched on what a new subscription needs' {
        $script:Arm.Clear(); $script:There = @{ '/register?' = 200, '{}'; 'Microsoft.Web?' = 200, '{"registrationState":"Registered"}'; 'Microsoft.SignalRService?' = 200, '{"registrationState":"Registering"}' }
        Register-TdProvider -Subscription '/subscriptions/s' -Name 'Microsoft.Web' -Seconds 0; Assert-Equal ($script:Arm -join ',') 'GET /subscriptions/s/providers/Microsoft.Web?api-version=2021-04-01' 'it is on already'
        Assert-Throws { Register-TdProvider -Subscription '/subscriptions/s' -Name 'Microsoft.Web', 'Microsoft.SignalRService' -Tries 3 -Seconds 0 } '*still switching on Microsoft.SignalRService*'
    }
    It 'notices when Azure does not list every function after an upload' {
        $all = @(Get-ChildItem "$root\Relay" -Directory | Where-Object { Test-Path "$($_.FullName)\function.json" } | ForEach-Object Name); Assert-True ('Watch' -in $all -and 'Modules' -notin $all)
        $list = { param($Names) 200, (@{ value = @($Names | ForEach-Object { @{ name = "touchdown-relay-x/$_" } }) } | ConvertTo-Json -Depth 4) }
        $script:There = @{ '/functions?' = (& $list $all) }; $script:Arm.Clear(); Assert-Equal @(Wait-TdFunctionList -Site '/s/relay' -Folder "$root\Relay" -Seconds 0).Count 0; Assert-Equal $script:Arm.Count 1 'nothing to wait for'
        $script:There = @{ '/functions?' = (& $list @($all | Where-Object { $_ -notin 'Watch', 'Config' })) }; $script:Arm.Clear(); Assert-Equal (@(Wait-TdFunctionList -Site '/s/relay' -Folder "$root\Relay" -Tries 3 -Seconds 0) -join ',') 'Config,Watch'; Assert-Equal @($script:Arm -like 'GET *').Count 6 'the list of Azure and the one of the app, three times'; Assert-Equal @($script:Arm -like 'POST */syncfunctiontriggers*').Count 2
        $script:There = @{ '/functions?' = 503, '<html>busy</html>' }; Assert-Equal @(Wait-TdFunctionList -Site '/s/relay' -Folder "$root\Relay" -Tries 2 -Seconds 0).Count $all.Count 'no answer is not a yes'
        Assert-True ((Get-Content "$root\Azure\Deploy-TouchdownRelay.ps1" -Raw) -match '(?s)Wait-TdFunctionList.+Write-Warning.+Restart')
    }
    It 'asks for the PowerShell its own module needs' {
        $need = { param($File) [version][regex]::Match((Get-Content $File -Raw), '#Requires -Version ([\d.]+)').Groups[1].Value }
        Assert-Equal (& $need "$root\Azure\Set-TouchdownWebhook.ps1") (& $need "$root\Relay\Modules\Touchdown.Relay\Touchdown.Relay.psm1")
    }
    It 'stops when it cannot tell what is there' { foreach ($code in 403, 409, 500) { $script:There = @{ immutabilityPolicies = $code, '{"error":{"code":"Other","message":"no"}}' }; Assert-Throws { & $read } "*said no (HTTP $code)*" } }
    It 'has no default of its own that could win from what is there' {
        $bad = $null; $ast = [Management.Automation.Language.Parser]::ParseFile("$root\Azure\Deploy-TouchdownRelay.ps1", [ref]$null, [ref]$bad); Assert-Equal @($bad).Count 0
        foreach ($p in $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -in 'TimeZone', 'RecordRetentionDays' }) { Assert-True (-not $p.DefaultValue) $p.Name }
    }
    It 'adds its address to the sign-in app and keeps the others' {
        $mine = 'https://live-b.example/callback'; $app = [pscustomobject]@{ web = [pscustomobject]@{ redirectUris = @('https://live-a.example/callback') } }
        Assert-Equal ((New-TdSignInBody -App $app -Address $mine).web.redirectUris -join ',') "https://live-a.example/callback,$mine"
        $app.web.redirectUris += $mine; Assert-Equal (New-TdSignInBody -App $app -Address $mine).web.redirectUris.Count 2 'not twice'
        Assert-True ((New-TdSignInBody -App $null -Address $mine | ConvertTo-Json -Depth 5 -Compress).Contains("`"redirectUris`":[`"$mine`"]")) 'a list, also with one'
    }
    It 'adds the person deploying when an earlier run did not, and only then' {
        Assert-Equal (Add-TdLiveViewer -AppId 'sp1' -UserId 'me1') $true; Assert-Equal $script:Posts.Count 1; Assert-Equal $script:Posts[0].Path '/servicePrincipals/sp1/appRoleAssignedTo'; Assert-Equal $script:Posts[0].Body.principalId 'me1'
        $script:Viewers = @([pscustomobject]@{ id = 'x' }); Assert-Equal (Add-TdLiveViewer -AppId 'sp1' -UserId 'me1') $false; Assert-Equal $script:Posts.Count 1
        $text = Get-Content "$root\Azure\Deploy-TouchdownRelay.ps1" -Raw; Assert-True ($text -match '(?m)^if \(Add-TdLiveViewer ') 'on every run, not inside another if'
    }
}
Describe 'Azure plan' {
    $plan = Get-Content "$root\Azure\azuredeploy.json" -Raw | ConvertFrom-Json -Depth 60
    It 'keeps records behind an unlocked rule with the days as a setting' {
        $rule = @($plan.resources | Where-Object type -like '*immutabilityPolicies'); Assert-Equal $rule.Count 1; Assert-Equal $rule[0].properties.immutabilityPeriodSinceCreationInDays "[parameters('recordRetentionDays')]"
        Assert-True (($plan | ConvertTo-Json -Depth 60) -notmatch 'immutabilityPolicies/lock|"state": *"Locked"')
    }
    It 'gives the relay no right to change or delete a record' {
        $role = @($plan.resources | Where-Object type -like '*roleDefinitions')[0].properties.permissions[0]; Assert-Equal ($role.dataActions -join ',') 'Microsoft.Storage/storageAccounts/blobServices/containers/blobs/read,Microsoft.Storage/storageAccounts/blobServices/containers/blobs/add/action'; Assert-Equal @($role.actions).Count 0
        Assert-Equal @($plan.resources | Where-Object { $_.PSObject.Properties['scope'] -and $_.scope -eq "[variables('recordScope')]" }).Count 2
    }
    It 'still asks every device for its certificate' { $site = @($plan.resources | Where-Object { $_.type -eq 'Microsoft.Web/sites' -and $_.name -eq "[variables('relay')]" })[0]; Assert-Equal $site.properties.clientCertMode 'Required' }
}
Describe 'Packager' {
    $text = Get-Content "$root\touchdown.json" -Raw; $schema = "$root\touchdown.schema.json"
    $ready = Set-TdJsonText $text.Replace('CHANGE-ME', 'contoso') relayUrl 'https://relay.example'
    It 'accepts the checklist we ship once it has your addresses' {
        Assert-Equal @(Test-TdConfigText $ready $schema "$root\Client\Checks").Count 0
        Assert-True (@(Test-TdConfigText (Set-TdJsonText $text relayUrl 'https://CHANGE-ME.x') $schema "$root\Client\Checks") -match 'placeholder')
    }
    It 'refuses every address that is still the example, and names it' {
        $say = { param($t) @(Test-TdConfigText $t $schema "$root\Client\Checks") }
        Assert-Equal ((& $say $text | ForEach-Object { ($_ -split ' ')[0] }) -join ',') 'relayUrl,brand.ticketUrl,accept.linkUrl'
        foreach ($n in 'ticketUrl', 'linkUrl') { $p = @(& $say ($ready -replace "(`"$n`": `"https://)contoso", '$1change-me')); Assert-Equal $p.Count 1; Assert-True ($p[0] -match "^(brand|accept)\.$n is still an example address") $p[0] }
        $x = $ready | ConvertFrom-Json; $x.items[3] | Add-Member fix ([pscustomobject]@{ label = 'Open'; open = @('https://CHANGE-ME.example') }); $p = @(& $say ($x | ConvertTo-Json -Depth 20)); Assert-Equal $p.Count 1; Assert-True ($p[0] -match '^items\.teams\.fix\.open is still') $p[0]
    }
    It 'catches mistakes in the checklist' {
        foreach ($bad in $ready.Replace('"type": "onedrive"', '"type": "onedriv"'), $ready.Replace('"id": "teams"', '"id": "office"'), $ready.Replace('"required": true', '"required": false'), $ready.Replace('"checkSeconds": 5', '"checkSeconds": "5"'), ($ready + '}')) {
            Assert-True (@(Test-TdConfigText $bad $schema "$root\Client\Checks").Count -ge 1)
        }
    }
    It 'refuses at upload what every computer would refuse' {
        $online = { param($Text) , @(Test-TdConfigText $Text $schema "$root\Client\Checks" $ready) }; $link = $ready; $c = { $link | ConvertFrom-Json }
        Assert-Equal (& $online $link).Count 0 "$(& $online $link)"
        $x = & $c; $x.items[3] | Add-Member fix ([pscustomobject]@{ label = 'Open'; open = @('%WinDir%\System32\calc.exe') }); $x = $x | ConvertTo-Json -Depth 20
        Assert-Equal @(Test-TdConfigText $x $schema "$root\Client\Checks").Count 0 'fine in a new package'; $p = & $online $x; Assert-Equal $p.Count 1; Assert-True ($p[0] -match "^Every computer would refuse this: 'Microsoft Teams' wants to open something") $p[0]
        $x = & $c; $x.brand.subtitle = "One`nTwo"; $p = & $online ($x | ConvertTo-Json -Depth 20); Assert-Equal $p.Count 1; Assert-True ($p[0] -match 'brand\.subtitle: line breaks') $p[0]
        $x = & $c; $x.items[3] | Add-Member fix ([pscustomobject]@{ label = 'Open'; open = @('https://example.com/teams') }); Assert-Equal (& $online ($x | ConvertTo-Json -Depth 20)).Count 0 'a web link may be added'
        Assert-True ("$(Test-TdConfigText $link $schema "$root\Client\Checks" '{bad')" -match 'built-in checklist is not valid')
        $s = Get-Content "$root\Azure\Set-TouchdownChecklist.ps1" -Raw; Assert-True ($s -match 'Test-TdConfigText .+Get-TdBuiltInText' -and $s -match '\[string\]\$BuiltInPath')
    }
    It 'compares with what computers already have, not with the file being uploaded' {
        $o = Join-Path ([IO.Path]::GetTempPath()) "tdbuilt-$([guid]::NewGuid())"; [void](New-Item -ItemType Directory "$o\src", "$o\Output"); [IO.File]::WriteAllText("$o\touchdown.json", '{"new":1}'); [IO.File]::WriteAllText("$o\src\touchdown.json", '{"old":1}')
        try {
            $s = Select-TdBuiltInPath -Path "$o\touchdown.json" -Root $o; Assert-Equal $s.Same $true 'nothing built yet'; Assert-Equal (Get-TdBuiltInText $s.Path) '{"new":1}'
            [void](New-TdPlatformScript -SourceFolder "$o\src" -OutFile "$o\Output\Touchdown-PlatformScript.ps1" -Version '1.0.0'); $s = Select-TdBuiltInPath -Path "$o\touchdown.json" -Root $o; Assert-Equal $s.Same $false; Assert-Equal (Get-TdBuiltInText $s.Path) '{"old":1}'
            $s = Select-TdBuiltInPath -Path "$o\touchdown.json" -BuiltInPath "$o\src\touchdown.json" -Root $o; Assert-Equal (Get-TdBuiltInText $s.Path) '{"old":1}'
            [IO.File]::WriteAllText("$o\other.ps1", 'hello'); Assert-Throws { Get-TdBuiltInText "$o\other.ps1" } '*was not made by*'
        } finally { Remove-Item $o -Recurse -Force }
    }
    It 'says that a web page as policy gets no copy in a record' { foreach ($f in 'p.html', 'P.HTM') { Assert-True ((Get-TdPolicyFileNote $f) -match 'never make a fingerprint') }; foreach ($f in 'p.pdf', 'p.docx', 'p.txt') { Assert-True (-not (Get-TdPolicyFileNote $f)) }; Assert-True ((Get-Content "$root\Azure\Set-TouchdownChecklist.ps1" -Raw) -match 'Get-TdPolicyFileNote \$file\.Name.+Write-Warning') }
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
Describe 'Early install script' {
    $work = Join-Path ([IO.Path]::GetTempPath()) "td-test-$([guid]::NewGuid())"
    $made = New-TdPlatformScript -SourceFolder "$root\Client" -OutFile "$work\s.ps1" -Version '9.8.7'
    It 'unpacks the exact same files in Windows PowerShell' {
        powershell.exe -NoProfile -ExecutionPolicy Bypass -File $made.FullName -ExtractTo "$work\out" | Out-Null; Assert-Equal $LASTEXITCODE 0
        $want = @(Get-ChildItem "$root\Client" -Recurse -File); Assert-Equal @(Get-ChildItem "$work\out" -Recurse -File).Count $want.Count
        foreach ($f in $want) { Assert-Equal (Get-FileHash ($f.FullName.Replace("$root\Client", "$work\out"))).Hash (Get-FileHash $f.FullName).Hash $f.Name }
    }
    It 'refuses to run when the package inside is damaged' {
        $good9 = Get-Content $made.FullName -Raw; $i = $good9.IndexOf("`$data = '") + 500; $bad = $good9.Substring(0, $i) + $(if ($good9[$i] -ceq 'A') { 'B' } else { 'A' }) + $good9.Substring($i + 1); Assert-True ($bad -cne $good9) 'the test did not damage the file'; [IO.File]::WriteAllText("$work\bad.ps1", $bad)
        $say = powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$work\bad.ps1" -ExtractTo "$work\bad"; Assert-Equal $LASTEXITCODE 1; Assert-True ("$say" -match 'damaged'); Assert-True (-not (Test-Path "$work\bad"))
    }
    It 'fits what Intune allows' { Assert-True ($made.Length -lt 200KB); Assert-Equal $made.TooBig $false; Assert-Equal $made.Left (200KB - $made.Length) }
    It 'still fits when the scripts are signed, and gives back the exact signed files' {
        # Made-up signatures as big as real ones: about 9 KB of certificates that are the same in each, and 2.5 KB that is not.
        $rnd = [Random]::new(7); $new = { param($n) $b = [byte[]]::new($n); $rnd.NextBytes($b); , $b }; $chain = & $new 9000; $n = 0
        $block = { $b = [byte[]]((& $new (300 + $n)) + $chain + (& $new 2200)); "`r`n# SIG # Begin signature block`r`n" + ([Convert]::ToBase64String($b) -replace '.{1,64}', "# `$0`r`n") + "# SIG # End signature block`r`n" }
        $src = "$work\signed"; Copy-Item "$root\Client" $src -Recurse; Compress-TdClient $src; [void](New-Item -ItemType Directory "$src\Checks" -Force); [IO.File]::WriteAllText("$src\Checks\Mine.ps1", "'caf$([char]0xE9)'", [Text.UTF8Encoding]::new($true)); $all = 0
        foreach ($f in Get-TdToSign $src) { $n++; $s = & $block; $all += $s.Length; [IO.File]::AppendAllText($f.FullName, $s) }
        Assert-True ($all / $n -gt 15000) 'as big as a real one'
        [IO.File]::WriteAllText("$src\Checks\Odd.ps1", "'x'`n# SIG # Begin signature block`n# QUJD`n# SIG # End signature block`n")          # not written the way Windows does, so it stays as it is
        $want = @(Get-ChildItem $src -Recurse -File); $sum = ($want | Get-FileHash).Hash -join ','
        $m = New-TdPlatformScript -SourceFolder $src -OutFile "$work\big.ps1" -Version '9.8.7'
        Assert-True ($m.Left -gt 20KB) "$($m.Left) left, and the signature (16 KB) of the script itself still has to be added"; Assert-Equal (($want | Get-FileHash).Hash -join ',') $sum 'the source is not touched'
        powershell.exe -NoProfile -ExecutionPolicy Bypass -File $m.FullName -ExtractTo "$work\bigout" | Out-Null; Assert-Equal $LASTEXITCODE 0
        Assert-Equal @(Get-ChildItem "$work\bigout" -Recurse -File).Count $want.Count; foreach ($f in $want) { Assert-Equal (Get-FileHash $f.FullName.Replace($src, "$work\bigout")).Hash (Get-FileHash $f.FullName).Hash $f.Name }
    }
    It 'signs the script itself when there is a certificate' {
        function Set-TdSignature { param($Path, $Certificate, $TimestampServer) [IO.File]::AppendAllText($Path, "`r`n# $Certificate $TimestampServer") }
        $m = New-TdPlatformScript -SourceFolder "$root\Client" -OutFile "$work\cert.ps1" -Version '9.8.7' -Certificate 'cert' -TimestampServer 'time'; Assert-True ((Get-Content $m.FullName -Raw).EndsWith('# cert time')); Assert-Equal $m.Length (Get-Item $m.FullName).Length 'measured after signing'
    }
    It 'finishes the app package when the script is too big, and says so' {
        $r = "$work\repo"; [void](New-Item -ItemType Directory $r); Copy-Item "$root\Build-TouchdownPackage.ps1", "$root\touchdown.schema.json", "$root\Lib", "$root\Client" $r -Recurse
        [IO.File]::WriteAllText("$r\touchdown.json", [IO.File]::ReadAllText("$root\touchdown.json").Replace('CHANGE-ME', 'contoso')); $b = [byte[]]::new(90KB); [Random]::new(1).NextBytes($b); [IO.File]::WriteAllBytes("$r\Client\logo.png", $b)
        $say = "$(pwsh -NoProfile -File "$r\Build-TouchdownPackage.ps1" *>&1)"; Assert-Equal $LASTEXITCODE 0 $say
        Assert-True ($say -match 'too big for Intune: \d+ KB' -and $say -match 'Built Touchdown 1\.0\.1') $say; Assert-True (Test-Path "$r\Output\Touchdown.intunewin"); Assert-Equal (Get-Content "$r\touchdown.json" -Raw | ConvertFrom-Json).version '1.0.1'
    }
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}
