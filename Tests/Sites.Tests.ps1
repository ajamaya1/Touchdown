# The group tag and the approximate place of a setup. Run with PowerShell 7. A pretend Graph and a pretend log workspace, never the real ones.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"; . "$root\Dev\New-TestCertificate.ps1"
Set-StrictMode -Off
$envWas = @{}; foreach ($k in 'TOUCHDOWN_LOCATION', 'TOUCHDOWN_WORKSPACE', 'TOUCHDOWN_SIGNALR', 'TOUCHDOWN_TIMEZONE') { $envWas[$k] = [Environment]::GetEnvironmentVariable($k) }
$oldPath = $env:PSModulePath; $env:PSModulePath = "$root\Relay\Modules;$oldPath"
Import-Module "$root\Relay\Modules\Touchdown.Relay" -Force
$env:TOUCHDOWN_TIMEZONE = 'UTC'; $env:TOUCHDOWN_SIGNALR = $null
$pki = New-TestIntunePki; $mod = Get-Module Touchdown.Relay; $space = '99999999-0000-0000-0000-000000000001'
& $mod {
    $script:Db = @{}; $script:Sent = [Collections.Generic.List[object]]::new(); $script:Asked = [Collections.Generic.List[object]]::new()
    function script:Get-TdDevice { param($DeviceId) [pscustomobject]@{ id = $DeviceId; deviceName = 'LT-1'; serialNumber = $script:Serial } }
    function script:Edit-TdRun { param($DeviceId, $RunId, $Change, $ETag) foreach ($k in $Change.Keys) { $script:Db[$RunId] | Add-Member -NotePropertyName $k -NotePropertyValue $Change[$k] -Force } }
    function script:Get-TdRun { param($DeviceId, $RunId, [switch]$Small) if ($DeviceId -ne 'relay' -and $script:Db[$RunId]) { $script:Db[$RunId] | ConvertTo-Json -Depth 5 | ConvertFrom-Json } }              # dates come back as dates, the way they do from Azure
    function script:Save-TdRun { param($Run) if ($Run.PartitionKey -ne 'relay') { $script:Db[$Run.RowKey] = $Run } }
    function script:Get-TdUsage { param($DeviceId) }
    function script:Save-TdUsage { param($Usage) }
    function script:Get-TdWebhook { [pscustomobject]@{ name = 'it'; kind = 'teams'; events = 'started', 'completed', 'failed' } }
    function script:Add-TdQueueMessage { param($Queue, $Message) $script:Sent.Add($Message) }
    function script:Get-TdToken { param($Resource, $TimeoutSec) if ($script:NoToken) { throw 'no sign-in' }; "token for $Resource" }
    function script:Invoke-RestMethod {
        param($Uri, $Method = 'Get', $Headers, $Body, $ContentType, $TimeoutSec, $OperationTimeoutSeconds, [switch]$SkipHttpErrorCheck, $StatusCodeVariable)
        $script:Asked.Add([pscustomobject]@{ Uri = "$Uri"; Body = "$Body"; Token = $Headers.Authorization; Wait = [Math]::Max($TimeoutSec, $OperationTimeoutSeconds) })
        $a = if ("$Uri" -like 'https://graph.microsoft.com/*') { $script:Graph } elseif ("$Uri" -like 'https://api.loganalytics.io/*') { $script:Logs } else { throw "Nobody pretends $Uri" }
        if ($a['Throw']) { throw [Threading.Tasks.TaskCanceledException]::new("$($a['Throw']) $Body") }
        if ($a['Slow']) { [Threading.Thread]::Sleep(60) }
        Set-Variable -Name $StatusCodeVariable -Value $a.Code -Scope 1
        $a.Body | ConvertFrom-Json
    }
}
function Set-Graph { param($Computer = @(), $Code = 200, $Throw, $More = @{}) $v = @{ Code = $Code; Throw = $Throw; Body = (@{ value = @($Computer) } + $More | ConvertTo-Json -Depth 5) }; & $mod { param($v) $script:Graph = $v } $v }
function Set-Logs { param($Place = '{"country":"United States","state":"Texas","city":"Austin","latitude":30.2,"longitude":-97.7}', $Code = 200, $Throw) $v = @{ Code = $Code; Throw = $Throw; Body = (@{ tables = @(@{ name = 'PrimaryResult'; columns = @(@{ name = 'p'; type = 'dynamic' }); rows = @(, @($Place)) }) } | ConvertTo-Json -Depth 8) }; & $mod { param($v) $script:Logs = $v } $v }
function New-Pilot { param($Serial, $Tag, $Id = [guid]::Empty) @{ id = "$([guid]::NewGuid())"; serialNumber = $Serial; groupTag = $Tag; managedDeviceId = "$Id" } }
function Reset-Pause { foreach ($w in 'tag', 'place') { [AppDomain]::CurrentDomain.SetData("Touchdown.Pause.$w", $null) } }
function Reset-All {
    Reset-Pause; $env:TOUCHDOWN_LOCATION = $null; $env:TOUCHDOWN_WORKSPACE = $space; Set-Graph; Set-Logs
    & $mod { $script:Db.Clear(); $script:Sent.Clear(); $script:Asked.Clear(); $script:PlaceCache = @{}; $script:Serial = 'SN-1'; $script:NoToken = $false; $script:LookSeconds = 3 }
}
function Get-Asked { param($Like = '*') , @(& $mod { $script:Asked.ToArray() } | Where-Object Uri -like $Like) }
$graph = 'https://graph.microsoft.com/*'; $logs = 'https://api.loganalytics.io/*'; $script:Seq = 0
function New-Run { [guid]::NewGuid().ToString() }
function Send-Report {
    <# One report through the front door. What it said in the log is in $script:Said. #>
    param($Run, $From = '203.0.113.7', $Type = 'info', [switch]$Quiet, [string]$Sent)
    $script:Seq++; $e = @(if (-not $Quiet) { @{ seq = $script:Seq; type = $Type; timeUtc = '2026-12-19T15:05:00Z'; itemId = ''; status = ''; detail = ''; about = @{ groupTag = 'SELF' } } })
    $json = @{ schema = 1; runId = $Run; startedUtc = '2026-12-19T15:00:00Z'; user = 'jordan.lee@contoso.example'; items = @(@{ id = 'a'; name = 'Item A'; required = $true }); events = $e; sentUtc = $Sent } | ConvertTo-Json -Depth 5
    $all = @(Invoke-TdIngest $pki.DeviceHeader $json $pki.Ca -ForwardedFor $From *>&1); $script:Said = ($all | Where-Object { -not $_.PSObject.Properties['StatusCode'] } | ForEach-Object { "$_" }) -join ' '; $all | Where-Object { $_.PSObject.Properties['StatusCode'] } | Select-Object -Last 1
}
function Get-Row { param($Run) & $mod { param($r) $script:Db[$r] } $Run }
function Get-Live { param($Run) @(ConvertTo-TdLiveRun @(Get-Row $Run))[0] }
function Move-Back { param($Run, [int]$Minutes, [int]$First = $Minutes) $r = Get-Row $Run; $r.LookedUtc = [DateTime]::UtcNow.AddMinutes(-$Minutes).ToString('yyyy-MM-ddTHH:mm:ssZ'); $r.FirstSeenUtc = [DateTime]::UtcNow.AddMinutes(-$First).ToString('yyyy-MM-ddTHH:mm:ssZ') }
function Get-Tag { param($Serial = 'SN-1', $Id = 'aaaaaaaa-0000-0000-0000-000000000001') Get-TdGroupTag ([pscustomobject]@{ id = $Id; serialNumber = $Serial }) 3>$null }

try {
Describe 'The site of a setup' {
    It 'is the group tag, and the place is kept next to it' {
        Reset-All; Set-Graph (New-Pilot 'sn-1 ' 'AUS'); $r = New-Run; Assert-Equal (Send-Report $r).StatusCode 200; $l = Get-Live $r
        Assert-Equal "$($l.site)|$($l.imagedAt)" 'AUS|Austin, Texas'; Assert-Equal "$((Get-Row $r).GroupTag)|$((Get-Row $r).ImagedAt)" 'AUS|Austin, Texas'
    }
    It 'is the place without a tag, and nothing without either' {
        Reset-All; $r = New-Run; [void](Send-Report $r); $l = Get-Live $r; Assert-Equal "$($l.site)|$($l.imagedAt)" 'Austin, Texas|Austin, Texas'; Assert-Equal (Get-Row $r).GroupTag ''
        Reset-All; Set-Logs '{}'; $r = New-Run; [void](Send-Report $r); $l = Get-Live $r; Assert-True (-not $l.Contains('site') -and -not $l.Contains('imagedAt'))
    }
    It 'never comes from what the computer says' { Reset-All; Set-Logs '{}'; $r = New-Run; [void](Send-Report $r -Type started); Assert-Equal (Get-Live $r).about.groupTag 'SELF'; Assert-True (-not (Get-Live $r).Contains('site')) }
    It 'changes from the place to the tag when the tag is found later' {
        Reset-All; Set-Graph -Code 500; $r = New-Run; [void](Send-Report $r); Assert-Equal (Get-Live $r).site 'Austin, Texas'; Assert-True ($null -eq (Get-Row $r).PSObject.Properties['GroupTag']) 'not known is not the same as none'
        Set-Graph (New-Pilot 'SN-1' 'AUS'); [void](Send-Report $r); Assert-Equal (Get-Live $r).site 'Austin, Texas' 'too soon'
        Move-Back $r 6; [void](Send-Report $r -Quiet); Assert-Equal "$((Get-Live $r).site)|$((Get-Live $r).imagedAt)" 'AUS|Austin, Texas' 'also with a report without events'
    }
    It 'is asked once, and stays when the computer goes somewhere else' {
        Reset-All; Set-Graph (New-Pilot 'SN-1' 'AUS'); $r = New-Run; [void](Send-Report $r); $n = (Get-Asked).Count; Assert-Equal $n 2
        Set-Logs '{"country":"France","city":"Paris"}'; Set-Graph (New-Pilot 'SN-1' 'PAR'); Move-Back $r 6; [void](Send-Report $r -From '198.51.100.9'); Assert-Equal (Get-Asked).Count $n; Assert-Equal "$((Get-Live $r).site)|$((Get-Live $r).imagedAt)" 'AUS|Austin, Texas'
    }
    It 'is worked out from a row alone, for everyone who asks' { foreach ($c in @(@{ GroupTag = 'AUS'; ImagedAt = 'Paris, France' }, 'AUS'), @(@{ GroupTag = ''; ImagedAt = 'Paris, France' }, 'Paris, France'), @(@{ ImagedAt = 'Paris, France' }, 'Paris, France'), @(@{ RowKey = 'old' }, '')) { $s = Get-TdSite ([pscustomobject]$c[0]); Assert-True ($s -is [string]); Assert-Equal $s $c[1] } }
    It 'is in instant updates, and both roles see it' {
        Reset-All; Set-Graph (New-Pilot 'SN-1' 'AUS'); $r = New-Run; [void](Send-Report $r); $p = (ConvertTo-TdLivePush -Run (Get-Row $r) -PreviousSeq 0).arguments[0].run; Assert-Equal "$($p.site)|$($p.imagedAt)" 'AUS|Austin, Texas'
        $v = Hide-TdPrivate (Get-Live $r); Assert-Equal "$($v.site)|$($v.imagedAt)" 'AUS|Austin, Texas'
        Assert-True ((Get-Content "$root\Relay\Modules\Touchdown.Relay\Touchdown.Relay.psm1" -Raw) -match '\$select=PartitionKey,RowKey,DeviceName[\w,]*,GroupTag,ImagedAt\b') 'the page gets the columns'
    }
    It 'goes into messages as the group tag only, never as a place' { Reset-All; Set-Graph (New-Pilot 'SN-1' 'AUS'); [void](Send-Report (New-Run) -Type started); $m = & $mod { ConvertTo-Json $script:Sent -Depth 10 }; Assert-True ($m -match 'LT-1'); Assert-True ($m -notmatch 'ImagedAt|LookedUtc|TagUtc|Austin|203\.0\.113' -and $m -match '"GroupTag":\s*"AUS"') $m }
    It 'leaves runs from before alone, and fills in one that just began' {
        Reset-All; Set-Graph (New-Pilot 'SN-1' 'AUS'); $r = New-Run; [void](Send-Report $r); $row = Get-Row $r; foreach ($n in 'GroupTag', 'ImagedAt', 'LookedUtc') { $row.PSObject.Properties.Remove($n) }
        $l = Get-Live $r; Assert-True (-not $l.Contains('site')); $row.FirstSeenUtc = ''; & $mod { $script:Asked.Clear() }; Assert-Equal (Send-Report $r).StatusCode 200; Assert-Equal (Get-Asked).Count 0
        (Get-Row $r).FirstSeenUtc = [DateTime]::UtcNow.AddHours(-2).ToString('yyyy-MM-ddTHH:mm:ssZ'); [void](Send-Report $r); Assert-Equal (Get-Live $r).site 'AUS'; Assert-Equal (Get-Asked $logs).Count 0 'two hours later it can be anywhere'
    }
}
Describe 'The group tag' {
    It 'takes only the exact serial number' {
        Reset-All; Set-Graph @((New-Pilot 'SN-10' 'NO'), (New-Pilot 'XSN-1' 'NO'), (New-Pilot 'sn-1' 'YES')); Assert-Equal (Get-Tag) 'YES'
        Set-Graph (New-Pilot 'SN-10' 'NO'); Assert-Equal (Get-Tag) ''; Assert-True ($null -ne (Get-Tag)) 'an answer'; Set-Graph (New-Pilot 'SN-10' 'NO') -More @{ '@odata.nextLink' = 'https://graph.microsoft.com/more' }; Assert-True ($null -eq (Get-Tag)) 'there is more, so nobody knows'
    }
    It 'chooses between several with the same number, or takes none' {
        Reset-All; $id = 'aaaaaaaa-0000-0000-0000-000000000001'; Set-Graph @((New-Pilot 'SN-1' 'ONE'), (New-Pilot 'SN-1' 'TWO' $id)); Assert-Equal (Get-Tag) 'TWO'
        Set-Graph @((New-Pilot 'SN-1' 'ONE'), (New-Pilot 'SN-1' 'TWO')); Assert-Equal (Get-Tag) ''; Set-Graph @((New-Pilot 'SN-1' 'ONE'), (New-Pilot 'SN-1' 'ONE')); Assert-Equal (Get-Tag) 'ONE'
        Set-Graph (New-Pilot 'SN-1' 'ONE' 'bbbbbbbb-0000-0000-0000-000000000001'); Assert-Equal (Get-Tag) 'ONE' 'an old id does not matter'
    }
    It 'puts a serial number in the question safely' {
        Reset-All; [void](Get-Tag "A'B&c=d#e/1 +%"); $u = (Get-Asked)[0].Uri; $q = $u.Substring($u.IndexOf('?') + 1); Assert-True ($q -cmatch '\A\$filter=[A-Za-z0-9%._~()''-]+\z' -and $q -notmatch '&|#') $q
        Assert-Equal ([uri]::UnescapeDataString($q)) "`$filter=contains(serialNumber,'A''B&c=d#e/1 +%')"; Assert-Equal (Get-Asked)[0].Token 'Bearer token for https://graph.microsoft.com'
    }
    It 'does not ask about a serial number that is none' { Reset-All; foreach ($s in 'None', '0000', 'Default string', 'To be filled by O.E.M.', 'System Serial Number') { Assert-Equal (Get-Tag $s) '' $s; Assert-True ($null -ne (Get-Tag $s)) }; Assert-True ($null -eq (Get-Tag ' ')) 'Intune can still get it'; Assert-Equal (Get-Asked).Count 0 }
    It 'stops asking after a day' { Reset-All; Set-Graph -Code 500; $r = New-Run; [void](Send-Report $r); Move-Back $r 6 1430; [void](Send-Report $r); Assert-Equal (Get-Asked $graph).Count 2; Move-Back $r 6 1441; [void](Send-Report $r); Assert-Equal (Get-Asked $graph).Count 2 }
    It 'rests ten minutes for everyone when it is not allowed, with one line in the log' {
        Reset-All; Set-Graph -Code 403; [void](Send-Report (New-Run)); Assert-Equal ([regex]::Matches($script:Said, 'DeviceManagementServiceConfig\.Read\.All').Count) 1 $script:Said
        Assert-Equal (Send-Report (New-Run)).StatusCode 200; Assert-True ($script:Said -notmatch 'group tag') $script:Said; Assert-Equal (Get-Asked $graph).Count 1
        [AppDomain]::CurrentDomain.SetData('Touchdown.Pause.tag', [DateTime]::UtcNow.AddSeconds(-1)); [void](Send-Report (New-Run)); Assert-Equal (Get-Asked $graph).Count 2
    }
}
Describe 'The group tag in an alert' {
    $kinds = @(& $mod { $script:MessageTypes }); $base = @{ PartitionKey = 'd'; RowKey = 'r'; DeviceName = 'LT-1'; Serial = 'SN-1'; User = 'jordan.lee@contoso.example'; StartedUtc = '2026-12-19T15:00:00Z'; LastSeenUtc = '2026-12-19T15:30:00Z'; ChecksJson = '[]'; LogJson = '[]' }
    function New-Alert { param($Type, $Intune, $Own, [bool]$Details = $true) $r = [pscustomobject]($base + @{ AboutJson = (@{ manufacturer = 'Contoso'; model = 'Book 5'; groupTag = $Own } | ConvertTo-Json) }); if ($null -ne $Intune) { $r | Add-Member GroupTag $Intune }; Get-TdMessage -Run $r -Type $Type -TimeUtc '2026-12-19T16:00:00Z' -Details $Details }
    function Get-Where { param($Message) @($Message.Lines | Where-Object { $_ -like 'Contoso Book 5*' }) + @($Message.Groups | ForEach-Object { $_.Rows['Group tag'] } | Where-Object { $_ }) -join '|' }
    It 'is the one from Intune, in every kind' {
        Assert-Equal $kinds.Count 9
        foreach ($t in $kinds) { Assert-Equal (Get-Where (New-Alert $t 'Austin-STD' 'SELF')) $(if ($t -eq 'started') { 'Austin-STD' } else { 'Contoso Book 5, serial SN-1, group tag Austin-STD' }) $t }
    }
    It 'is what the computer said when Intune has none or is not known yet' { foreach ($t in $kinds) { foreach ($none in '', $null) { Assert-Equal (Get-Where (New-Alert $t $none 'SELF')) $(if ($t -eq 'started') { 'SELF' } else { 'Contoso Book 5, serial SN-1, group tag SELF' }) $t } } }
    It 'is left out without empty words when nobody knows it' { foreach ($t in $kinds) { foreach ($none in '', $null) { $m = New-Alert $t $none ''; Assert-Equal (Get-Where $m) $(if ($t -ne 'started') { 'Contoso Book 5, serial SN-1' }) $t; Assert-True (($m | ConvertTo-Json -Depth 8) -notmatch 'group tag') $t } } }
    It 'is not there for a place without details' { foreach ($t in $kinds) { Assert-True ((New-Alert $t 'Austin-STD' 'SELF' $false | ConvertTo-Json -Depth 8) -cnotmatch '[Gg]roup tag|Austin|SELF') $t } }
    It 'reaches Teams, Slack and email, made safe' {
        foreach ($t in 'started', 'completed') {
            $m = New-Alert $t '<b>Austin_STD' ''; Assert-True ((ConvertTo-TdTeamsBody $m | ConvertTo-Json -Depth 20 | ConvertFrom-Json | ConvertTo-Json -Depth 20 -EscapeHandling Default).Contains('\\<b\\>Austin\\_STD')) $t
            Assert-True ((ConvertTo-TdSlackBody $m | ConvertTo-Json -Depth 20).Contains('Austin_STD')) $t; $h = (ConvertTo-TdEmailBody $m @('it@contoso.example')).message.body.content; Assert-True ($h.Contains('&lt;b&gt;Austin_STD') -and -not $h.Contains('<b>Austin')) $t
        }
    }
    It 'is looked up before the started alert is queued, and that alert goes out whatever Graph does' {
        $start = { @(& $mod { $script:Sent.ToArray() } | Where-Object { $_.Type -eq 'started' }) }
        Reset-All; Set-Graph (New-Pilot 'SN-1' 'AUS'); [void](Send-Report (New-Run) -Type started); $q = @(& $start); Assert-Equal $q.Count 1; Assert-Equal $q[0].Run.GroupTag 'AUS'
        foreach ($how in { Set-Graph -Code 500 }, { Set-Graph -Code 403 }, { Set-Graph -Throw 'timeout' }) { Reset-All; & $how; Assert-Equal (Send-Report (New-Run) -Type started).StatusCode 200; $q = @(& $start); Assert-Equal $q.Count 1; Assert-True ($null -eq $q[0].Run.PSObject.Properties['GroupTag']) }
    }
}
Describe 'The group tag in the log' {
    function Get-History { , @(& $mod { $script:Sent.ToArray() } | Where-Object { $_.rows } | ForEach-Object { $_.rows } | Where-Object { $_.Detail -match 'group tag' }) }
    function Get-Log { param($Run) , @(@(ConvertTo-TdLiveRun @(& $mod { param($r) Get-TdRun 'x' $r } $Run) $Run)[0].log | Where-Object { $_.detail -match 'group tag' }) }
    It 'is one line, once for each setup, on Live and in the history' {
        foreach ($c in @('AUS', 'Group tag: AUS.'), @('', 'No group tag in Intune.')) {
            Reset-All; if ($c[0]) { Set-Graph (New-Pilot 'SN-1' $c[0]) }; $r = New-Run; [void](Send-Report $r -Sent '2026-12-19T15:06:00Z'); [void](Send-Report $r -Type started); Move-Back $r 6; [void](Send-Report $r -Quiet); [void](Send-Report $r)
            $h = Get-History; Assert-Equal $h.Count 1 $c[1]; Assert-Equal "$($h[0].Detail)|$($h[0].EventType)|$($h[0].EventTime)|$($h[0].RunId)|$($h[0].DeviceName)" "$($c[1])|info|2026-12-19T15:06:00Z|$r|LT-1"
            $l = Get-Log $r; Assert-Equal $l.Count 1 $c[1]; Assert-Equal "$($l[0].detail)|$($l[0].type)|$($l[0].timeUtc)|$($l[0].seq)" "$($c[1])|info|2026-12-19T15:06:00Z|0"
        }
    }
    It 'comes when the tag is found, also with a report without events, and not before' {
        Reset-All; Set-Graph -Code 500; $r = New-Run; [void](Send-Report $r); Assert-Equal (Get-History).Count 0; Assert-Equal (Get-Log $r).Count 0
        Set-Graph (New-Pilot 'SN-1' 'AUS'); Move-Back $r 6; [void](Send-Report $r -Quiet); Assert-Equal (Get-History).Count 1; Assert-Equal (Get-Log $r)[0].detail 'Group tag: AUS.'; [void](Send-Report $r -Quiet); Assert-Equal (Get-History).Count 1
    }
    It 'does not come late for a setup whose tag was known before this line existed' { Reset-All; Set-Graph (New-Pilot 'SN-1' 'AUS'); $r = New-Run; [void](Send-Report $r); (Get-Row $r).PSObject.Properties.Remove('TagUtc'); & $mod { $script:Sent.Clear() }; Move-Back $r 6; [void](Send-Report $r); Assert-Equal (Get-History).Count 0; Assert-Equal (Get-Log $r).Count 0 }
    It 'changes nothing else about the log' {
        Reset-All; Set-Graph (New-Pilot 'SN-1' 'AUS'); $r = New-Run; [void](Send-Report $r); [void](Send-Report $r); $l = @(ConvertTo-TdLiveRun @(Get-Row $r) $r)[0]; Assert-Equal "$($l.logTotal) $($l.log.Count)" '2 3' 'the total is about the lines of the computer'
        Assert-True ((Get-Row $r).SetupLogJson -notmatch 'roup tag' -and (Get-Row $r).LogJson -notmatch 'roup tag'); Assert-Equal @((Hide-TdPrivate $l).log | Where-Object { $_.detail -eq 'Group tag: AUS.' }).Count 1 'a viewer sees it too'
    }
    It 'never holds up a report' {
        Reset-All; Set-Graph (New-Pilot 'SN-1' 'AUS'); & $mod { $script:OldQueue = ${function:script:Add-TdQueueMessage}; function script:Add-TdQueueMessage { param($Queue, $Message) if ($Queue -eq 'touchdown-history' -and ($Message | ConvertTo-Json -Depth 6) -match '"Group tag: ') { throw 'queue down' }; $script:Sent.Add($Message) } }
        try { $r = New-Run; Assert-Equal (Send-Report $r -Type started).StatusCode 200; Assert-True ($script:Said -match 'could not be put in the history') $script:Said; Assert-Equal (Get-Log $r).Count 1 } finally { & $mod { Set-Item function:script:Add-TdQueueMessage $script:OldQueue } }
    }
}
Describe 'The address' {
    It 'is the last entry only, whatever the caller puts in front' {
        foreach ($c in @('203.0.113.7', '203.0.113.7'), @('198.51.100.1, 203.0.113.7:4711', '203.0.113.7'), @('203.0.113.7, 10.0.0.4', ''), @('203.0.113.7,', ''), @('[2001:db8:12::7]:443', '2001:db8:12::7'), @('2001:0DB8:0012:0:0:0:0:7', '2001:db8:12::7'), @('::ffff:203.0.113.7', '203.0.113.7'), @('[::ffff:10.0.0.4]:443', ''), @('', '')) { Assert-Equal (Get-TdPublicAddress $c[0]) $c[1] $c[0] }
    }
    It 'is not one that is inside a network' { foreach ($a in '10.1.2.3', '172.16.0.1', '172.31.255.1', '192.168.1.1', '127.0.0.1', '169.254.1.1', '100.64.0.1', '100.127.0.1', '0.0.0.0', '224.0.0.1', '255.255.255.255', '198.18.0.1', '::1', '::', 'fe80::1', 'fd00::1', 'ff02::1') { Assert-Equal (Get-TdPublicAddress $a) '' $a }; foreach ($a in '172.32.0.1', '100.128.0.1', '192.169.0.1', '198.20.0.1') { Assert-Equal (Get-TdPublicAddress $a) $a } }
    It 'is refused when it is not written like one' { foreach ($a in 'unknown', '1', '1.2.3', '010.1.1.1', '0x7f.0.0.1', '256.1.1.1', '203.0.113.7/24', 'fe80::1%eth0', '203.0.113.7 x', "203.0.113.7')", "x') | union TouchdownEvents_CL //", "`u{0661}.1.1.1", ('1' * 5000)) { Assert-Equal (Get-TdPublicAddress $a) '' $a } }
    It 'is the only thing of the header that gets into the query' {
        foreach ($bad in "x') | union * //", "203.0.113.7') | take 1 //", '192.168.1.1') { Reset-All; Assert-Equal (Send-Report (New-Run) -From $bad).StatusCode 200; Assert-Equal (Get-Asked $logs).Count 0 $bad }
        Reset-All; [void](Send-Report (New-Run) -From "x') | union * //, 2001:0DB8::0007"); $a = (Get-Asked $logs)[0]; Assert-Equal ($a.Body | ConvertFrom-Json).query "print p = geo_info_from_ip_address('2001:db8::7')"
        Assert-Equal $a.Uri "https://api.loganalytics.io/v1/workspaces/$space/query"; Assert-Equal $a.Token 'Bearer token for https://api.loganalytics.io'
    }
    It 'is never in the row, the log, the answer or the live data' {
        foreach ($how in { }, { Set-Logs -Code 400 }, { Set-Logs -Code 403 }, { Set-Logs -Throw 'timeout' }, { Set-Logs 'not json' }) {
            Reset-All; & $how; $r = New-Run; $a = Send-Report $r -From '198.51.100.1, 203.0.113.7'; Assert-Equal $a.StatusCode 200
            $all = "$($script:Said) $($a | ConvertTo-Json -Depth 5) $(Get-Row $r | ConvertTo-Json -Depth 5) $(Get-Live $r | ConvertTo-Json -Depth 8) $(& $mod { ConvertTo-Json $script:Sent -Depth 10 })"; Assert-True ($all -notmatch '203\.0\.113|198\.51\.100') "$how $all"
        }
    }
    It 'comes from the header Azure adds to' { Assert-True ((Get-Content "$root\Relay\Events\run.ps1" -Raw) -match "-ForwardedFor \`$Request\.Headers\['x-forwarded-for'\]") }
}
Describe 'The approximate place' {
    It 'is written the way people say it' {
        foreach ($c in @(@{ city = 'Austin'; state = 'Texas'; country = 'United States' }, 'Austin, Texas'), @(@{ city = 'Monaco'; state = ''; country = 'Monaco B' }, 'Monaco, Monaco B'), @(@{ state = 'Texas'; country = 'United States' }, 'Texas, United States'), @(@{ country = 'France'; latitude = 46.2; longitude = 2.2 }, 'France'), @(@{ latitude = 1 }, ''), @(@{ city = 5; country = $true }, ''), @($null, '')) { Assert-Equal (ConvertTo-TdPlaceText $c[0]) $c[1] }
        $t = ConvertTo-TdPlaceText @{ city = "<b>`u{202E}$('x' * 500)"; country = 'y' * 500 }; Assert-True ($t.Length -le 122 -and $t -notmatch "`u{202E}") $t
        Assert-True ((Get-Content "$root\LiveView\Page\index.html" -Raw) -match "if \(r\.imagedAt\) add\('Imaged at \(approximate\)', r\.imagedAt\)")
    }
    It 'also reads an answer that is not packed in text' { Reset-All; Set-Logs @{ country = 'France'; city = 'Paris' }; Assert-Equal (Get-TdImagedAt '203.0.113.7') 'Paris, France' }
    It 'is asked once for an office, not for each computer' { Reset-All; foreach ($n in 1..3) { [void](Send-Report (New-Run)) }; Assert-Equal (Get-Asked $logs).Count 1; [void](Send-Report (New-Run) -From '203.0.113.8'); Assert-Equal (Get-Asked $logs).Count 2 }
    It 'is final when Azure knows no place' { Reset-All; Set-Logs '{}'; $r = New-Run; [void](Send-Report $r); Assert-Equal (Get-Row $r).ImagedAt ''; Set-Logs; & $mod { $script:PlaceCache = @{} }; Move-Back $r 6; [void](Send-Report $r); Assert-Equal (Get-Asked $logs).Count 1 }
    It 'is tried again after five minutes, for the first hour' {
        Reset-All; Set-Logs -Code 500; $r = New-Run; [void](Send-Report $r); [void](Send-Report $r); Assert-Equal (Get-Asked $logs).Count 1; Move-Back $r 6 59; [void](Send-Report $r); Assert-Equal (Get-Asked $logs).Count 2
        Move-Back $r 6 61; Set-Logs; [void](Send-Report $r); Assert-Equal (Get-Asked $logs).Count 2; Assert-True ($null -eq (Get-Row $r).PSObject.Properties['ImagedAt'])
    }
    It 'rests ten minutes for everyone when it is not allowed or not set up, with one line in the log' {
        foreach ($c in { Set-Logs -Code 403 }, { $env:TOUCHDOWN_WORKSPACE = $null }, { $env:TOUCHDOWN_WORKSPACE = 'x/../y' }) {
            Reset-All; & $c; [void](Send-Report (New-Run)); Assert-Equal ([regex]::Matches($script:Said, 'Run Deploy-TouchdownRelay').Count) 1 $script:Said; $n = (Get-Asked $logs).Count
            Assert-Equal (Send-Report (New-Run)).StatusCode 200; Assert-True ($script:Said -notmatch 'place') $script:Said; Assert-Equal (Get-Asked $logs).Count $n
        }
    }
    It 'is not looked up at all when it is turned off' { foreach ($v in 'off', 'Off') { Reset-All; $env:TOUCHDOWN_LOCATION = $v; Set-Graph (New-Pilot 'SN-1' 'AUS'); $r = New-Run; [void](Send-Report $r); Assert-Equal (Get-Asked $logs).Count 0; Assert-Equal (Get-Live $r).site 'AUS'; Assert-True (-not (Get-Live $r).Contains('imagedAt')) } }
}
Describe 'A report' {
    It 'gets the same answer whatever Graph and the log workspace do' {
        foreach ($c in 403, 404, 429, 500, 503, 'timeout', 'junk', 'sign-in') {
            Reset-All
            switch ($c) { 'timeout' { Set-Graph -Throw 'timeout'; Set-Logs -Throw 'timeout' } 'junk' { & $mod { $script:Graph = @{ Code = 200; Body = '"hello"' }; $script:Logs = @{ Code = 200; Body = '{}' } } } 'sign-in' { & $mod { $script:NoToken = $true } } default { Set-Graph -Code $c; Set-Logs -Code $c } }
            $r = New-Run; $a = Send-Report $r; Assert-Equal "$($a.StatusCode) $($a.Body.message) $($a.Body.lastSeq)" "200 OK $($script:Seq)" "$c"; Assert-True (Get-Row $r) 'saved'; Assert-True (-not (Get-Live $r).Contains('site')) "$c"
        }
    }
    It 'waits a few seconds at most' {
        Reset-All; [void](Send-Report (New-Run)); foreach ($a in Get-Asked) { Assert-True ($a.Wait -gt 0 -and $a.Wait -le 3) $a.Uri }
        Reset-All; & $mod { $script:LookSeconds = 0.05; $script:Graph['Slow'] = $true }; $r = New-Run; [void](Send-Report $r); Assert-Equal (Get-Asked $logs).Count 0 'not two slow ones in a row'
    }
}
Describe 'The Azure plan' {
    $plan = Get-Content "$root\Azure\azuredeploy.json" -Raw | ConvertFrom-Json -Depth 60
    It 'lets the relay run a query in this one workspace, and nothing more' {
        $role = @($plan.resources | Where-Object { $_.type -like '*roleDefinitions' -and $_.name -match 'place-lookup' }); Assert-Equal $role.Count 1; $p = $role[0].properties.permissions; Assert-Equal @($p).Count 1
        Assert-Equal ($p[0].actions -join ',') 'Microsoft.OperationalInsights/workspaces/query/read'; Assert-Equal @($p[0].dataActions).Count 0
        $to = @($plan.resources | Where-Object { $_.type -like '*roleAssignments' -and $_.scope -match 'workspaces' }); Assert-Equal $to.Count 1; Assert-True ($to[0].properties.principalId -match "variables\('relay'\)" -and $to[0].properties.roleDefinitionId -match 'place-lookup')
        Assert-True (($plan | ConvertTo-Json -Depth 60) -notmatch '73c42c96-874c-492b-b04d-ab87d138a893|92aaf0da-9dab-42b6-94a3-d43ce8d16293') 'not Log Analytics Reader or Contributor'
    }
    It 'gives the settings to the relay only' {
        Assert-Equal "$($plan.variables.placeSettings[0].name) $($plan.variables.placeSettings[0].value)" "TOUCHDOWN_LOCATION [if(parameters('imagedAt'), 'on', 'off')]"
        $sites = @($plan.resources | Where-Object { $_.type -eq 'Microsoft.Web/sites' -and $_.properties.siteConfig.appSettings -match 'placeSettings|TOUCHDOWN_WORKSPACE' }); Assert-Equal ($sites.name -join ',') "[variables('relay')]"; Assert-True ($sites[0].properties.siteConfig.appSettings -match "'TOUCHDOWN_WORKSPACE', 'value', reference\(.+\)\.customerId\)")
    }
}
} finally { Reset-Pause; $env:PSModulePath = $oldPath; foreach ($k in $envWas.Keys) { [Environment]::SetEnvironmentVariable($k, $envWas[$k]) } }
