# Digital signage on a TV with an 8-digit code: the only pages that open without a Microsoft sign-in. Run with PowerShell 7. A pretend storage, never the real one.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"
Set-StrictMode -Off
$oldPath = $env:PSModulePath; $env:PSModulePath = "$root\Relay\Modules;$oldPath"
Import-Module "$root\Relay\Modules\Touchdown.Relay" -Force
$mod = Get-Module Touchdown.Relay
$keepEnv = @{}; foreach ($k in 'WEBSITE_AUTH_ENABLED', 'WEBSITE_HOSTNAME', 'TOUCHDOWN_RECORDS', 'TOUCHDOWN_STORAGE', 'TOUCHDOWN_SIGNALR', 'TOUCHDOWN_TV', 'AzureWebJobsStorage__accountName') { $keepEnv[$k] = [Environment]::GetEnvironmentVariable($k) }
$env:WEBSITE_AUTH_ENABLED = 'True'; $env:WEBSITE_HOSTNAME = 'touchdown-live-ab12.azurewebsites.net'; $env:TOUCHDOWN_RECORDS = 'recs'; $env:TOUCHDOWN_STORAGE = 'work'; $env:TOUCHDOWN_SIGNALR = ''; $env:AzureWebJobsStorage__accountName = 'liveacc'

& $mod {
    $script:Blobs = @{}; $script:Tag = 0; $script:Down = $false; $script:Race = ''; $script:Asked = 0; $script:LibRace = ''; $script:Rows = @()
    function script:Get-TdStorageHeader { @{} }
    function script:Get-TdLiveRow { foreach ($r in $script:Rows) { foreach ($n in $script:SmallColumns -split ',') { if (-not $r.PSObject.Properties[$n]) { $r | Add-Member $n $null } }; $r } }
    function script:Get-TdWaitingRow { }
    function script:Get-TdTrouble { }          # the live page shows it. It is one row in the table
    function script:Invoke-RestMethod { param($Uri) throw "Nothing may be asked from $Uri" }
    function script:Test-TdHasPolicy { $true }
    function script:Start-Sleep { }
    function script:Set-Fake { param($Uri, [byte[]]$Bytes) $script:Tag++; $script:Blobs[$Uri] = @{ Bytes = $Bytes; ETag = "`"0x$($script:Tag)`"" } }
    function script:Invoke-WebRequest {
        param($Uri, $Method = 'Get', $Headers, $Body, $ContentType, $TimeoutSec, [switch]$SkipHttpErrorCheck)
        $script:Asked++; if ($script:Down) { throw 'no answer from storage' }
        if ($Uri -match '^https://work\.queue\.core\.windows\.net/(touchdown-(?:test|notify))/messages$' -and $Method -eq 'Post') { $script:Queue += "$($Matches[1]) $([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(($Body -replace '<[^>]+>'))))"; return }
        if ($Uri -notin 'https://liveacc.blob.core.windows.net/touchdown-tv/tvs.json', 'https://liveacc.blob.core.windows.net/touchdown-tv/guesses.json', 'https://liveacc.blob.core.windows.net/touchdown-tv/library.json', 'https://recs.blob.core.windows.net/touchdown-access/access.json') { throw "Nothing may be asked from $Uri" }
        $say = { param($code, $bytes = @(), $h = @{}) [pscustomobject]@{ StatusCode = $code; RawContentStream = [IO.MemoryStream]::new([byte[]]$bytes); Headers = $h } }
        if ($Method -eq 'Put') {
            if ($Uri -notlike '*touchdown-tv*') { throw 'Only its own container.' }
            if (-not $Headers['If-Match'] -and $Headers['If-None-Match'] -ne '*') { throw 'A file must never be written without a condition.' }
            if ($script:Race -and $Uri -like '*/tvs.json') { Set-Fake $Uri ([Text.Encoding]::UTF8.GetBytes($script:Race)); $script:Race = '' }          # another server was first
            if ($script:LibRace -and $Uri -like '*/library.json') { Set-Fake $Uri ([Text.Encoding]::UTF8.GetBytes($script:LibRace)); $script:LibRace = '' }
            $b = $script:Blobs[$Uri]; if (($Headers['If-None-Match'] -and $b) -or ($Headers['If-Match'] -and $b.ETag -cne $Headers['If-Match'])) { return & $say 412 }
            Set-Fake $Uri $Body; return & $say 201 @() @{ ETag = @($script:Blobs[$Uri].ETag) }
        }
        $b = $script:Blobs[$Uri]; if (-not $b) { return & $say 404 }; & $say 200 $b.Bytes @{ ETag = @($b.ETag); 'Last-Modified' = @('Thu, 31 Dec 2026 10:00:00 GMT') }
    }
}

$sam = '11111111-1111-1111-1111-111111111111'; $kim = '22222222-2222-2222-2222-222222222222'; $tvs = 'https://liveacc.blob.core.windows.net/touchdown-tv/tvs.json'; $guesses = 'https://liveacc.blob.core.windows.net/touchdown-tv/guesses.json'; $library = 'https://liveacc.blob.core.windows.net/touchdown-tv/library.json'
$page = @{ 'x-touchdown' = '1'; 'content-type' = 'application/json'; origin = 'https://touchdown-live-ab12.azurewebsites.net' }
function Get-File { param($Uri) & $mod { param($u) if ($script:Blobs[$u]) { [Text.Encoding]::UTF8.GetString($script:Blobs[$u].Bytes) } } $Uri }
function Set-File { param($Uri, $Text) & $mod { param($u, $t) Set-Fake $u ([Text.Encoding]::UTF8.GetBytes($t)) } $Uri $Text }
# Another server: nothing in memory, the same storage.
function Clear-Memory { & $mod { foreach ($n in 'Tvs', 'Library', 'Metrics', 'SignMetrics', 'TvTries', 'Wall', 'Live.admin', 'Live.viewer') { (Get-TdStore $n).Data = $null }; $script:AccessCache = $null } }
function New-Row { param($Tag, $n) $t = { param($m) [DateTime]::UtcNow.AddMinutes(-$m).ToString('yyyy-MM-ddTHH:mm:ssZ') }; [pscustomobject]@{ PartitionKey = "PRIVATE-dev$Tag$n"; RowKey = "PRIVATE-run$Tag$n"; DeviceName = 'PRIVATE-PC-0001'; Serial = "PRIVATE-$Tag$n"; User = 'PRIVATE@contoso.example'; State = 'setup'; StartedUtc = (& $t 60); SetupUtc = (& $t 60); FirstSeenUtc = (& $t 60); LastSeenUtc = (& $t 1); FinishedUtc = ''; AcceptedUtc = ''; Decision = ''; ChecksJson = '[{"id":"PRIVATE","name":"PRIVATE","required":true,"setup":true,"status":"waiting"}]'; GroupTag = $Tag; ImagedAt = 'PRIVATE, Texas' } }
function Reset-All {
    & $mod { $script:Blobs = @{}; $script:Down = $false; $script:Race = ''; $script:Asked = 0; $script:LibRace = ''; $script:Queue = @() }; Clear-Memory; $env:TOUCHDOWN_TV = 'on'; $env:WEBSITE_AUTH_ENABLED = 'True'
    Set-File 'https://recs.blob.core.windows.net/touchdown-access/access.json' (@{ people = @(@{ name = 'sam@contoso.example'; id = $sam; kind = 'user'; role = 'admin' }, @{ name = 'kim@contoso.example'; id = $kim; kind = 'user'; role = 'viewer' }) } | ConvertTo-Json -Depth 5)
    & $mod { param($r) $script:Rows = $r } @((1..4 | ForEach-Object { New-Row 'Austin' $_ }) + (1..3 | ForEach-Object { New-Row 'Lyon' $_ }) + (New-Row 'PRIVATE-Pat' 1) + (1..3 | ForEach-Object { New-Row 'PRIVATE@contoso.example' $_ }) + (1..3 | ForEach-Object { New-Row 'PRIVATE, Texas' $_ }))
}
function New-SignIn { param($Id = $sam) $c = @{ auth_typ = 'aad'; claims = @(@{ typ = 'oid'; val = $Id }) } | ConvertTo-Json -Depth 4; @{ 'x-ms-client-principal-id' = $Id; 'x-ms-client-principal' = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($c)) } }
if (-not ('HttpResponseContext' -as [type])) { Add-Type 'public class HttpResponseContext { public object StatusCode {get;set;} public object Body {get;set;} public string ContentType {get;set;} public System.Collections.IDictionary Headers {get;set;} }' }
function global:Push-OutputBinding { param($Name, $Value) $global:TdAnswer = $Value }
$script:AllLog = ''
function Invoke-Function {
    param($Name, $Headers = @{}, $Body, $Query = @{})
    $global:TdAnswer = $null; $h = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase); foreach ($k in $Headers.Keys) { $h[$k] = $Headers[$k] }
    $script:Log = (& "$root\LiveView\$Name\run.ps1" -Request ([pscustomobject]@{ Headers = $h; Query = $Query; Params = @{}; RawBody = $Body }) *>&1 | ForEach-Object { "$_" }) -join "`n"; $script:AllLog += "`n$($script:Log)"
    if ($global:TdAnswer.ContentType -like 'application/json*') { $global:TdAnswer | Add-Member -NotePropertyName Json -NotePropertyValue ($global:TdAnswer.Body | ConvertFrom-Json -DateKind String) -Force }
    $global:TdAnswer
}
function Send-Admin { param($Name, $Sent, $Headers = (New-SignIn)) $h = $Headers.Clone(); foreach ($k in $page.Keys) { $h[$k] = $page[$k] }; Invoke-Function $Name $h ($Sent | ConvertTo-Json) }
function New-Code { param($Name = 'Front desk', $Site = '', $Names = $true, $Show = 'names', $Days = 30) $a = Send-Admin WallTvAdd @{ name = $Name; site = $Site; names = $Names; show = $Show; days = $Days }; Assert-Equal $a.StatusCode 200 $a.Body; $a.Json.code }
function Send-Code { param($Code, $From = '203.0.113.7', $More = @{}) $h = $page.Clone(); $h['x-forwarded-for'] = $From; foreach ($k in $More.Keys) { $h[$k] = $More[$k] }; Invoke-Function TvCode $h (@{ code = $Code } | ConvertTo-Json) }
function Get-Cookie { param($Answer) if ("$($Answer.Headers['Set-Cookie'])" -match '\A(__Host-td-tv=[0-9a-f]{64});') { $Matches[1] } }
function Get-Data { param($Cookie, $More = @{}) $h = @{}; if ($Cookie) { $h.cookie = $Cookie }; foreach ($k in $More.Keys) { $h[$k] = $More[$k] }; Invoke-Function TvData $h }
function Add-Tv { param($Name = 'Front desk', $Site = '', $Names = $true, $Show = 'names', $Days = 30) $c = Get-Cookie (Send-Code (New-Code $Name $Site $Names $Show $Days)); Assert-True $c 'a cookie'; $c }
function Get-Wrong { param($Not) do { $n = (Get-Random -Maximum 100000000).ToString('D8') } while ($n -in $Not); $n }
function Edit-Tvs { param([scriptblock]$Do) $j = Get-File $tvs | ConvertFrom-Json -AsHashtable -DateKind String; & $Do $j; Set-File $tvs ($j | ConvertTo-Json -Depth 6); Clear-Memory }
# A TV or a code as the version before this one wrote it: no choice of what it shows, and no end.
function Set-Old { Edit-Tvs { param($j) foreach ($x in @($j.tvs) + @($j.codes)) { if ($x) { foreach ($k in 'show', 'days', 'endsUtc') { $x.Remove($k) } } } } }
# A setup like a real one. Every value that is private has a mark in it, and may never come out.
function New-Setup { param([string]$Id, [hashtable]$More = @{}) $r = New-Row 'Austin' $Id; $h = @{ PartitionKey = "dev-$Id"; RowKey = "run-$Id"; DeviceName = "PC-$Id"; Serial = "SN$Id"; User = ''; BeganUtc = $r.StartedUtc }; foreach ($k in $More.Keys) { $h[$k] = $More[$k] }; foreach ($k in $h.Keys) { $r | Add-Member $k $h[$k] -Force }; $r }
function Set-Rows { param([object[]]$Rows) & $mod { param($r) $script:Rows = $r } $Rows; Clear-Memory }
function Ago { param([double]$Hours) [DateTime]::UtcNow.AddHours(-$Hours).ToString('yyyy-MM-ddTHH:mm:ssZ') }

try {
Describe 'A code for a TV' {
    It 'is made by an admin, has 8 digits, and is nowhere but in that one answer' {
        Reset-All; $script:AllLog = ''; $a = Send-Admin WallTvAdd @{ name = 'Front desk'; site = 'Austin' }; $code = $a.Json.code; Assert-True ($code -cmatch '\A[0-9]{8}\z') $code; Assert-Equal $a.Headers['Cache-Control'] 'no-store'
        $left = ([DateTimeOffset]$a.Json.untilUtc - [DateTimeOffset]::UtcNow).TotalHours; Assert-True ($left -gt 23.9 -and $left -le 24) "$left"
        Assert-True ($script:Log -match "AUDIT \S+ $sam tv-code done, code made for TV `"Front desk`" [0-9a-f]{32}, shows counts, access for 30 days") $script:Log
        $f = Get-File $tvs; Assert-True ($f -notmatch $code); $c = ($f | ConvertFrom-Json).codes[0]; Assert-Equal "$($c.key.Length) $($c.mac.Length) $($c.by)" "64 64 $sam"
        $l = Invoke-Function WallTvList (New-SignIn); Assert-True ($l.Body -notmatch "$code|$($c.key)|$($c.mac)"); Assert-Equal "$($l.Json.codes[0].name) $($l.Json.codes[0].site) $($l.Json.codes[0].addedBy)" 'Front desk Austin sam@contoso.example'; Assert-Equal ($l.Json.sites -join ',') 'Austin,Lyon,PRIVATE-Pat' 'every site there is, and no person or place'
        [void](Send-Code $code); [void](Send-Code $code); Assert-True ($script:AllLog -notmatch $code) 'not in the log'
    }
    It 'is not for viewers, strangers or another website' {
        Reset-All; foreach ($f in 'WallTvAdd', 'WallTvRemove', 'WallTvExtend', 'WallTvPeople', 'WallTvChange', 'WallLibrary') {
            Assert-Equal (Send-Admin $f @{ name = 'x'; id = 'x' } (New-SignIn $kim)).StatusCode 403 $f; Assert-Equal (Send-Admin $f @{ name = 'x' } @{}).StatusCode 401 $f; Assert-Equal (Invoke-Function $f (New-SignIn) '{"name":"x"}').StatusCode 403 "$f, not our page"
        }
        Assert-Equal (Invoke-Function WallTvList (New-SignIn $kim)).StatusCode 403; Assert-Equal (Invoke-Function WallTvList).StatusCode 401; $a = Invoke-Function WallTvs (New-SignIn $kim); Assert-Equal "$($a.StatusCode) $($a.Headers.Location)" '302 /live'; Assert-Equal (Invoke-Function WallTvs (New-SignIn)).StatusCode 200
        Assert-True (-not (Get-File $tvs))
    }
    It 'needs a name, and a site digital signage can show' {
        Reset-All; foreach ($bad in @{ name = '' }, @{ name = ' ' }, @{ name = 'x' * 41 }, @{ name = 4 }, @{ name = 'a'; site = 'pat@contoso.example' }, @{ name = 'a'; site = 'Austin, Texas' }, @{ name = 'a'; site = 'Other' }, @{ name = 'a'; site = 'Nowhere' }, @{ name = 'a'; site = 'Call this number' }) { Assert-Equal (Send-Admin WallTvAdd $bad).StatusCode 400 ($bad | ConvertTo-Json) }
        Assert-Equal (Send-Admin WallTvAdd @{ name = 'a'; site = 'lyon' }).Json.codes[0].site 'Lyon' 'written as the server knows it'; Reset-All
        & $mod { function script:Get-TdWallSite { throw [TimeoutException]::new() } }; try { Assert-Equal (Send-Admin WallTvAdd @{ name = 'b'; site = 'Lyon' }).StatusCode 503; Assert-Equal (Send-Admin WallTvAdd @{ name = 'b' }).StatusCode 200 'all sites needs no list' } finally { & $mod { function script:Get-TdWallSite { @((Get-TdWallData).Sites.Values | Sort-Object) } } }; Reset-All
        [void](New-Code 'Hall'); $a = Send-Admin WallTvAdd @{ name = 'hall' }; Assert-Equal $a.StatusCode 400; Assert-True ($a.Body -match 'this name already')
        $a = Send-Admin WallTvAdd @{ name = "Two`r`nAUDIT lines `"x`"" }; Assert-Equal @($script:Log -split "`n").Count 1 $script:Log; Assert-True ($script:Log -notmatch 'lines "x"') $script:Log
    }
    It 'waits with at most 5' { Reset-All; 1..5 | ForEach-Object { [void](New-Code "TV $_") }; $a = Send-Admin WallTvAdd @{ name = 'TV 6' }; Assert-Equal $a.StatusCode 400; Assert-True ($a.Body -match '5 codes wait'); Assert-Equal @((Get-File $tvs | ConvertFrom-Json).codes).Count 5 }
    It 'works once' {
        Reset-All; $code = New-Code; $a = Send-Code $code; Assert-Equal $a.StatusCode 200; Assert-Equal $a.Body '{"ok":true}'; Assert-True ($script:Log -match '^AUDIT \S+ tv tv-added done, TV "Front desk" [0-9a-f]{32}$') $script:Log
        $b = Send-Code $code; Assert-Equal $b.StatusCode 403; Assert-True (-not $b.Headers['Set-Cookie']); Assert-True ($script:Log -match 'tv-code refused'); $f = Get-File $tvs | ConvertFrom-Json; Assert-Equal "$(@($f.codes).Count) $(@($f.tvs).Count)" '0 1'
    }
    It 'works once when two TVs send it at the same moment' {
        Reset-All; $code = New-Code; & $mod { $script:Race = '{"codes":[],"tvs":[]}' }          # between reading and saving, another server used the code
        $a = Send-Code $code; Assert-Equal $a.StatusCode 403; Assert-True (-not $a.Headers['Set-Cookie']); Assert-Equal @((Get-File $tvs | ConvertFrom-Json).tvs).Count 0
    }
    It 'gives the same answer when it is wrong, used, run out or not a code' {
        Reset-All; $used = New-Code 'A'; [void](Send-Code $used); $old = New-Code 'B'; Edit-Tvs { param($j) $j.codes[0].untilUtc = Ago 0.01 }; $n = 0
        $all = @(foreach ($c in $used, $old, (Get-Wrong $used, $old), '1234', 'abcdefgh', "12345678`n", ([string][char]0x0661 * 8), @('1'), $null) { $n++; $a = Send-Code $c "198.51.100.$n"; "$($a.StatusCode) $($a.Body) $($a.Headers.Keys | Sort-Object)" }); Assert-Equal @($all | Select-Object -Unique).Count 1 ($all -join "`n"); Assert-True ($all[0] -match '^403 ')
        $n = & $mod { $real = ${function:Get-TdTvMac}; function script:Get-TdTvMac { param([byte[]]$Key, [string]$Code) $script:Macs++; , [byte[]]::new(32) }; foreach ($m in 0, 1, 5) { $script:Macs = 0; $c = @(for ($i = 0; $i -lt $m; $i++) { @{ key = 'AA' * 32; mac = 'BB' * 32 } }); [void](Find-TdTvCode @{ Codes = $c } '12345678'); $script:Macs }; Set-Item function:script:Get-TdTvMac $real }; Assert-Equal ($n -join ',') '5,5,5' 'as much work, however many wait'
    }
    It 'works for 1 hour or 24 hours, and nothing else' {
        Reset-All; $a = Send-Admin WallTvAdd @{ name = 'Short'; hours = 1 }; $left = ([DateTimeOffset]$a.Json.untilUtc - [DateTimeOffset]::UtcNow).TotalMinutes; Assert-True ($left -gt 58 -and $left -le 60) "$left"
        foreach ($bad in 0, 2, 25, -1, 1.5, '1', $true, @(1, 24)) { Assert-Equal (Send-Admin WallTvAdd @{ name = 'Other'; hours = $bad }).StatusCode 400 "$bad" }
        Edit-Tvs { param($j) $j.codes[0].untilUtc = Ago 0.01 }; Assert-Equal (Send-Code $a.Json.code).StatusCode 403
    }
    It 'can be cancelled' {
        Reset-All; $code = New-Code; $id = (Invoke-Function WallTvList (New-SignIn)).Json.codes[0].id; Assert-Equal (Send-Admin WallTvRemove @{ id = $id }).StatusCode 200; Assert-True ($script:Log -match "AUDIT \S+ $sam tv-remove done, code for TV `"Front desk`" $id cancelled") $script:Log
        Assert-Equal (Send-Code $code).StatusCode 403; Assert-Equal (Send-Admin WallTvRemove @{ id = $id }).StatusCode 404
    }
    It 'is only taken from our own page' { Reset-All; $code = New-Code; foreach ($h in @{ origin = 'https://evil.example' }, @{ 'x-touchdown' = '' }, @{ 'content-type' = 'text/plain' }) { Assert-Equal (Send-Code $code -More $h).StatusCode 403 "$($h.Keys)" }; Assert-Equal (Send-Code $code).StatusCode 200 'and it still works after that' }
}
Describe 'Guessing' {
    It 'stops one address at the 6th try, also after a restart, and not another one' {
        Reset-All; $script:AllLog = ''; $code = New-Code; 1..5 | ForEach-Object { Clear-Memory; Assert-Equal (Send-Code (Get-Wrong $code)).StatusCode 403 }; Assert-True ($script:Log -match 'AUDIT \S+ tv tv-guess limit reached, 5 tries from one address') $script:Log
        Clear-Memory; Assert-Equal (Send-Code $code).StatusCode 429 'also the right one'; Assert-Equal $script:Log '' 'said once'; Assert-True ("$($script:AllLog) $(Get-File $guesses)" -notmatch '203\.0\.113') 'no address is kept'
        Assert-Equal (Send-Code $code '203.0.113.8').StatusCode 200
    }
    It 'goes by the address Azure wrote, not by what the caller wrote before it' {
        foreach ($c in @('198.51.100.1, 8.8.4.4', '8.8.4.4'), @('1.1.1.1,8.8.4.4:4711', '8.8.4.4'), @('8.8.4.4, 10.0.0.4', 'unknown'), @('8.8.4.4, 100.64.0.9', 'unknown'), @('8.8.4.4, fe80::1', 'unknown'), @('8.8.4.4,', 'unknown'), @('', 'unknown'), @('x', 'unknown')) { Assert-Equal (& $mod { param($x) Get-TdTvAddress $x } $c[0]) $c[1] $c[0] }
        Assert-Equal (& $mod { Get-TdTvAddress '2600:1:1:2:aaaa::1' }) (& $mod { Get-TdTvAddress '2600:1:1:2:bbbb::9' }) 'one IPv6 network is one address'
    }
    It 'stops everybody after 20 in an hour, also after a restart and on another server' {
        Reset-All; $tv = Add-Tv 'Working'; $code = New-Code; 1..20 | ForEach-Object { Clear-Memory; Assert-Equal (Send-Code (Get-Wrong $code) "8.8.4.$_").StatusCode 403 "$_" }; Assert-True ($script:Log -match 'tv-guess limit reached, 20 tries this hour') $script:Log
        Clear-Memory; Assert-Equal (Send-Code $code '8.8.8.1').StatusCode 429; $n = & $mod { $script:Asked }; Assert-Equal (Send-Code $code '8.8.8.2').StatusCode 429; Assert-Equal (& $mod { $script:Asked }) $n 'storage is not asked again'
        Assert-Equal (Get-Data $tv).StatusCode 200 'a TV that was added keeps working'; Assert-True (Invoke-Function WallTvList (New-SignIn)).Json.fullUntilUtc 'an admin can see it'
        Set-File $guesses ((Get-File $guesses) -replace '"hour":"\d+"', '"hour":"2026010100"'); Clear-Memory; Assert-Equal (Send-Code $code '8.8.8.1').StatusCode 200 'the next hour'
    }
    It 'never goes back to the hour before when a request arrives late' {
        foreach ($other in $false, $true) {
            Reset-All; $n = & $mod { param($other) $late = { if ($other) { (Get-TdStore 'TvTries').Data = $null } }; $a = @(1..20 | ForEach-Object { Step-TdTvGuess "8.8.4.$_" '2026123111' }) -eq $true; & $late
                "$($a.Count) $(Step-TdTvGuess '8.8.5.1' '2026123110')"; & $late; [void](Step-TdTvGuess '8.8.4.1' '2026123110' -By -1); & $late; "$(Step-TdTvGuess '8.8.5.1' '2026123111') $(Step-TdTvGuess '8.8.5.1' '2026123112')" } $other 6>$null
            Assert-Equal ($n -join ', ') '20 False, False True' "another server: $other"; Assert-Equal (Get-File $guesses | ConvertFrom-Json).hour '2026123112'
        }
    }
    It 'allows 40 tries and no more when two hours meet' {
        Reset-All; $n = @(& $mod { 1..240 | ForEach-Object { if ($_ % 7 -eq 0) { (Get-TdStore 'TvTries').Data = $null }; Step-TdTvGuess "8.8.1.$_" $(if ($_ % 2) { '2026123110' } else { '2026123111' }) } } 6>$null); Assert-True (@($n -eq $true).Count -in 20..40) "$(@($n -eq $true).Count)"
    }
    It 'sends one alert a day when everybody is stopped, in fixed words, to the places that get "Setup failed"' {
        Reset-All; & $mod { foreach ($h in '2026123110', '2026123111', '2027010100') { 1..25 | ForEach-Object { (Get-TdStore 'TvTries').Data = $null; [void](Step-TdTvGuess "8.8.4.$_" $h) } } } 6>$null
        $q = @(& $mod { $script:Queue }); Assert-Equal $q.Count 2 ($q -join "`n"); Assert-True ($q[0] -cmatch '\Atouchdown-test \{"about":"tvLimit","whenUtc":"[0-9TZ:-]{20}"\}\z') $q[0]
        & $mod { $script:Queue = @(); $script:HookCache = @{ Expires = [DateTime]::UtcNow.AddHours(1); List = @([pscustomobject]@{ id = 'aaaa1111'; name = 'IT'; types = @('failed') }, [pscustomobject]@{ id = 'bbbb2222'; name = 'HR'; types = @('started') }) } }
        try { $now = Ago 0; & $mod { param($t) Send-TdPlaceTest @{ about = 'tvLimit'; whenUtc = $t; title = 'FREE WORDS' } } $now; $q = @(& $mod { $script:Queue }); Assert-Equal $q.Count 1 ($q -join "`n"); Assert-True ($q[0] -match '\Atouchdown-notify .*"tvlimit"' -and $q[0] -notmatch 'FREE|bbbb') $q[0]
            & $mod { param($t) $script:Queue = @(); Send-TdPlaceTest @{ about = 'tvLimit'; whenUtc = $t } } (Ago 25) 3>$null; Assert-Equal @(& $mod { $script:Queue }).Count 0 'a day late'
        } finally { & $mod { $script:HookCache = $null } }
        $m = & $mod { New-TdTvLimitMessage }; Assert-Equal $m.Title 'Too many wrong TV codes'; Assert-True ("$($m.Title)$($m.Body)" -cmatch '\A[ -~]+\z') 'no emoji'; Assert-True ((Get-Content "$root\Relay\Notify\run.ps1" -Raw) -match "-notin 'test', 'tvlimit'") 'no line about a computer'
    }
    It 'still takes codes when the alert cannot be queued' { Reset-All; $r = & $mod { function script:Add-TdQueueMessage { throw 'SECRET' }; try { 1..20 | ForEach-Object { Step-TdTvGuess "8.8.4.$_" '2026123111' } } finally { Remove-Item function:script:Add-TdQueueMessage } } 2>&1 6>$null; Assert-Equal @($r | Where-Object { $_ -is [bool] -and $_ }).Count 20; Assert-True ("$r" -notmatch 'SECRET') }
    It 'does not count good codes, so ten TVs in one office are fine' { Reset-All; 1..10 | ForEach-Object { [void](Add-Tv "TV $_") }; Assert-Equal (Get-File $guesses | ConvertFrom-Json).tries 0 }
    It 'looks at no code when it cannot count' {
        Reset-All; $code = New-Code; Set-File $guesses 'damaged'; Assert-Equal (Send-Code $code).StatusCode 503; Assert-Equal @((Get-File $tvs | ConvertFrom-Json).codes).Count 1; Assert-True ($script:Log -notmatch $code)
        Reset-All; $code = New-Code; & $mod { $script:Down = $true }; $a = Send-Code $code; Assert-Equal $a.StatusCode 503; Assert-True ($a.Body -notmatch 'storage')
    }
}
Describe 'A TV that was added' {
    It 'has a cookie that no script and no other site can use, and of which only the fingerprint is kept' {
        Reset-All; $script:AllLog = ''; $a = Send-Code (New-Code); $c = $a.Headers['Set-Cookie']; Assert-True ($c -cmatch '\A__Host-td-tv=[0-9a-f]{64}; Max-Age=7776000; Path=/; Secure; HttpOnly; SameSite=Strict\z') $c
        $token = (Get-Cookie $a) -replace '.*='; $f = Get-File $tvs; Assert-True ($f -notmatch $token); Assert-Equal ($f | ConvertFrom-Json).tvs[0].token (& $mod { param($t) Get-TdSha256 $t } $token); Assert-True ($script:AllLog -notmatch $token); Assert-True ((Invoke-Function WallTvList (New-SignIn)).Body -notmatch 'token')
    }
    It 'from before an admin could choose gets the same totals as then, word for word' {
        Reset-All; $c = Add-Tv; Set-Old; $a = Get-Data $c; Assert-Equal $a.StatusCode 200; Assert-Equal $a.Body (& $mod { ConvertTo-Json (Get-TdWallTotal -Row (Get-TdLiveRow) -Now ([DateTimeOffset]::UtcNow)) -Depth 5 -Compress }) 'word for word'; Assert-Equal ($a.Json.PSObject.Properties.Name -join ',') 'inProgress,needsAttention,finishedToday,preProvisioned,typicalMinutes,typicalFrom,stages,sites'; Assert-True ($a.Body -notmatch 'PRIVATE|@') $a.Body; Assert-True ($a.Body -match 'Austin'); Assert-Equal $a.Headers['Cache-Control'] 'no-store'; Assert-True ($a.Headers['Content-Security-Policy'] -match "default-src 'none'; frame-ancestors 'none'")
    }
    It 'shows no name of a site unless the admin turned that on for this TV' {
        Reset-All; $c = Add-Tv 'Quiet' '' $false; $a = Get-Data $c; Assert-Equal "$($a.Json.inProgress) $($a.Json.most) $($a.Json.computers.Count) $(($a.Json.computers.site | Select-Object -Unique) -join ',')" '14  14 '; Assert-True ($a.Body -notmatch 'Austin|Lyon|PRIVATE') $a.Body; Set-Old; $a = Get-Data $c; Assert-Equal "$($a.Json.inProgress) $(@($a.Json.sites).Count)" '14 0'; Assert-True ($a.Body -notmatch 'Austin|Lyon|PRIVATE') $a.Body
        [void](Send-Admin WallTvAdd @{ name = 'B'; names = 'yes' }); Assert-Equal (Get-File $tvs | ConvertFrom-Json).codes[0].names $false 'only a real yes counts'
    }
    It 'for one site gets only that site' {
        Reset-All; $a = Get-Data (Add-Tv 'IT room' 'austin'); Assert-True ($a.Body -notmatch 'Lyon|PRIVATE') $a.Body; Assert-Equal "$($a.Json.inProgress) $($a.Json.site) $($a.Json.computers.Count) $(($a.Json.computers.site | Select-Object -Unique) -join ',')" '4 Austin 4 Austin'
        # Its computers are gone: the TV stays and shows nothing. With one computer it shows that one, and the page says so.
        $c = Add-Tv 'Two' 'Lyon'; Set-Rows @(New-Setup '1' @{ GroupTag = 'Paris' }); $a = Get-Data $c; Assert-Equal "$($a.Json.inProgress) $(@($a.Json.computers).Count) $($a.Json.site)" '0 0 Lyon'; $a = Get-Data (Add-Tv 'Three' 'Paris'); Assert-Equal "$($a.Json.inProgress) $($a.Json.computers[0].name) $($a.Json.computers[0].site)" '1 PC-1 Paris'
    }
    It 'for one site and from before the update gets only the line of that site' {
        Reset-All; $c = Add-Tv 'IT room' 'austin'; Set-Old; $a = Get-Data $c; Assert-True ($a.Body -notmatch 'Lyon|PRIVATE') $a.Body; Assert-Equal "$($a.Json.inProgress) $(@($a.Json.sites).Count) $($a.Json.sites[0].inProgress) $($a.Json.site)" '4 1 4 Austin'
        Assert-Equal ($a.Json.PSObject.Properties.Name -join ' ') 'inProgress needsAttention finishedToday preProvisioned typicalMinutes typicalFrom stages sites site'
        $c = Add-Tv 'Small' 'PRIVATE-Pat'; Set-Old; $a = Get-Data $c; Assert-Equal "$($a.Json.inProgress) $(@($a.Json.sites).Count)" '0 0' 'a tag of fewer than 3 computers gives no number'
    }
    It 'is refused without its cookie, and with a made-up one' {
        Reset-All; $c = Add-Tv; foreach ($bad in '', '__Host-td-tv=', "__Host-td-tv=$('0' * 64)", ($c -replace '=', '=0'), $c.ToUpper(), "x$c", ($c -replace 'Host', 'x')) { $a = Get-Data $bad; Assert-Equal $a.StatusCode 401 $bad; Assert-True ($a.Body -notmatch 'inProgress') }
        Assert-Equal (Get-Data "a=b; $c; d=e").StatusCode 200; Clear-Memory; $n = & $mod { $script:Asked }; 1..30 | ForEach-Object { [void](Get-Data "__Host-td-tv=$('{0:x64}' -f $_)") }; Assert-True ((& $mod { $script:Asked }) - $n -le 4) 'made-up cookies cost storage nothing'
    }
    It 'opens nothing else with its cookie' {
        Reset-All; $c = Add-Tv; $n = 0
        foreach ($d in Get-ChildItem "$root\LiveView\*\function.json") { $f = $d.Directory.Name; if ($f -in 'Tv', 'TvCode', 'TvData') { continue }; $h = $page.Clone(); $h.cookie = $c; $a = Invoke-Function $f $h '{}'; $n++; if ($f -in 'Board', 'Home', 'Settings') { Assert-Equal "$($a.StatusCode) $($a.Headers['Location']) $($a.Body)" "302 $(if ($f -eq 'Settings') { '/builder' } else { '/live' }) " $f } else { Assert-True ($a.StatusCode -in 401, 403) "$f says $($a.StatusCode)" } }; Assert-True ($n -ge 20) "$n"
    }
    It 'stops when an admin removes it, and another server sees that within a minute' {
        Reset-All; $c = Add-Tv; Assert-Equal (Get-Data $c).StatusCode 200; $id = (Invoke-Function WallTvList (New-SignIn)).Json.tvs[0].id; Assert-Equal (Send-Admin WallTvRemove @{ id = $id }).StatusCode 200; Assert-True ($script:Log -match "AUDIT \S+ $sam tv-remove done, TV `"Front desk`" $id removed") $script:Log
        $a = Get-Data $c; Assert-Equal $a.StatusCode 401; Assert-True (-not $a.Headers['Set-Cookie']) 'a no never takes the cookie away'; Assert-True ((& $mod { $script:TvCacheSeconds }) -le 30)
    }
    It 'counts 90 days from the last time it was used' {
        Reset-All; $c = Add-Tv; Edit-Tvs { param($j) $j.tvs[0].seenUtc = Ago (24 * 89) }; $a = Get-Data $c; Assert-Equal $a.StatusCode 200; Assert-True ($a.Headers['Set-Cookie'] -match [regex]::Escape($c)) 'the browser keeps it longer too'; Assert-True (-not (& $mod { param($s) Test-TdTvLate $s 0.05 } (Get-File $tvs | ConvertFrom-Json -DateKind String).tvs[0].seenUtc))
        Assert-True (-not (Get-Data $c).Headers['Set-Cookie']) 'written down every 5 minutes, not every time'; Edit-Tvs { param($j) $j.tvs[0].seenUtc = Ago (24 * 90.01) }; Assert-Equal (Get-Data $c).StatusCode 401; Assert-Equal @((Invoke-Function WallTvList (New-SignIn)).Json.tvs).Count 0
    }
    It 'from before the update ends a year after it was added, also when it was used every day' {
        Reset-All; $c = Add-Tv; Set-Old; Edit-Tvs { param($j) $j.tvs[0].addedUtc = Ago (24 * 364.9) }; Assert-Equal (Get-Data $c).StatusCode 200; $t = (Invoke-Function WallTvList (New-SignIn)).Json.tvs[0]; $left = ([DateTimeOffset]$t.endsUtc - [DateTimeOffset]::UtcNow).TotalHours; Assert-True ($left -gt 1 -and $left -lt 4) "$left"
        Edit-Tvs { param($j) $j.tvs[0].addedUtc = Ago (24 * 365.01) }; Assert-Equal (Get-Data $c).StatusCode 401; Assert-Equal @((Invoke-Function WallTvList (New-SignIn)).Json.tvs).Count 0
    }
    It 'is online, late or offline by when it was last seen, and offline when that cannot be read' {
        Reset-All; [void](Add-Tv); foreach ($x in @(0, 'online'), @(7.5, 'online'), @(8.5, 'late'), @(14.5, 'late'), @(15.5, 'offline'), @(3000, 'offline')) { Edit-Tvs { param($j) $j.tvs[0].seenUtc = Ago ($x[0] / 60) }; Assert-Equal (Invoke-Function WallTvList (New-SignIn)).Json.tvs[0].alive $x[1] "$($x[0]) minutes" }
        Assert-Equal (& $mod { Get-TdTvAlive @{ seenUtc = 'x' } }) 'offline'; Assert-True (& $mod { $script:TvSeenMinutes -lt $script:TvAlive[0] }) 'one report that was missed says nothing'
    }
    It 'goes on by itself when the list was lost and comes back' {
        Reset-All; $c = Add-Tv; $list = Get-File $tvs; foreach ($seen in $list, ($list -replace '(?<="seenUtc":")[^"]+', (Ago 2))) { Set-File $tvs $seen; Clear-Memory; [void](Get-Data $c); & $mod { param($u) $script:Blobs.Remove($u) } $tvs; Clear-Memory; $a = Get-Data $c; Assert-Equal "$($a.StatusCode) $($a.Headers['Set-Cookie'])" '503 '; Assert-True (-not (Get-File $tvs)) 'no empty list is written'; Set-File $tvs $list; Clear-Memory; Assert-Equal (Get-Data $c).StatusCode 200 }
    }
    It 'can be added again when the good answer got lost' { Reset-All; [void](Add-Tv 'Hall'); $a = Send-Admin WallTvAdd @{ name = 'Hall' }; Assert-Equal $a.StatusCode 400; Assert-True ($a.Body -match 'Remove it first if that TV never started') $a.Body; $id = (Invoke-Function WallTvList (New-SignIn)).Json.tvs[0].id; [void](Send-Admin WallTvRemove @{ id = $id }); Assert-Equal (Send-Admin WallTvAdd @{ name = 'Hall' }).StatusCode 200 }
    It 'hears that the totals are still being made, and nothing like that for a real error' {
        Reset-All; $c = Add-Tv; & $mod { $script:TextWas = ${function:script:Get-TdWallPart}; function script:Get-TdWallPart { throw [TimeoutException]::new('private words') } }
        try { $a = Get-Data $c; Assert-Equal $a.StatusCode 503; Assert-Equal ($a.Body | ConvertFrom-Json).waiting $true; Assert-True ($a.Body -notmatch 'private'); & $mod { function script:Get-TdWallPart { throw 'broken' } }; $a = Get-Data $c; Assert-Equal $a.StatusCode 503; Assert-True ($a.Body -notmatch 'waiting') }
        finally { & $mod { Set-Item function:script:Get-TdWallPart $script:TextWas } }
    }
    It 'is not told it was removed when storage is down' { Reset-All; $c = Add-Tv; Clear-Memory; & $mod { $script:Down = $true }; $a = Get-Data $c; Assert-Equal $a.StatusCode 503; Assert-True (-not $a.Headers['Set-Cookie']); Assert-True ($a.Body -notmatch 'storage') }
}
Describe 'How long a TV keeps access' {
    It 'is chosen by the admin, and is 30 days when nothing is chosen' {
        Reset-All; $a = Send-Admin WallTvAdd @{ name = 'A' }; Assert-Equal "$($a.StatusCode) $($a.Json.days) $($a.Json.codes[0].days) $($a.Json.codes[0].show)" '200 30 30 counts' 'a page from before the update said totals only, so it never gets names'
        foreach ($d in 1, 7, 30, 90, 365) {
            Reset-All; $c = Add-Tv 'A' '' $true 'names' $d; $t = (Get-File $tvs | ConvertFrom-Json -DateKind String).tvs[0]; $left = ([DateTimeOffset]$t.endsUtc - [DateTimeOffset]::UtcNow).TotalDays; Assert-True ($left -gt $d - 0.01 -and $left -le $d) "$d $left"
            $l = (Invoke-Function WallTvList (New-SignIn)).Json.tvs[0]; Assert-Equal "$($l.days) $($l.endsUtc) $($l.show) $($l.soon)" "$d $($t.endsUtc) names False"
            Edit-Tvs { param($j) $j.tvs[0].endsUtc = Ago -0.01 }; Assert-Equal (Get-Data $c).StatusCode 200 "$d, just before"; Edit-Tvs { param($j) $j.tvs[0].endsUtc = Ago 0.001 }; $a = Get-Data $c; Assert-Equal "$($a.StatusCode) $($a.Headers['Set-Cookie'])" '401 ' "$d, just after"; Assert-True ($a.Body -notmatch 'inProgress|PC-'); Assert-Equal @((Invoke-Function WallTvList (New-SignIn)).Json.tvs).Count 0
        }
    }
    It 'is one of the five, whatever the page sends' {
        Reset-All; $c = Add-Tv; $id = (Get-File $tvs | ConvertFrom-Json).tvs[0].id; $was = Get-File $tvs
        foreach ($bad in 0, 2, 31, 366, 3650, -1, 1.5, '30', $true, @(30, 90)) { Assert-Equal (Send-Admin WallTvAdd @{ name = 'B'; days = $bad }).StatusCode 400 "add $bad"; Assert-Equal (Send-Admin WallTvExtend @{ id = $id; days = $bad }).StatusCode 400 "extend $bad" }
        Assert-Equal (Send-Admin WallTvExtend @{ id = $id }).StatusCode 400; Assert-Equal (Get-File $tvs) $was; foreach ($bad in 'all', 'totals', 'Names', 1, $true, @('names', 'counts')) { Assert-Equal (Send-Admin WallTvAdd @{ name = 'B'; show = $bad }).StatusCode 400 "show $bad" }
    }
    It 'is looked at with every request, also while the list is still in memory' {
        Reset-All; $c = Add-Tv; Edit-Tvs { param($j) $j.tvs[0].endsUtc = [DateTime]::UtcNow.AddSeconds(3).ToString('yyyy-MM-ddTHH:mm:ssZ') }; Assert-Equal (Get-Data $c).StatusCode 200; $n = & $mod { $script:Asked }; [Threading.Thread]::Sleep(3200); Assert-Equal (Get-Data $c).StatusCode 401; Assert-True ((& $mod { $script:Asked }) - $n -le 1)
    }
    It 'has ended when the end cannot be read' { Reset-All; $c = Add-Tv; foreach ($bad in '', 'x', $null, '2099-99-99') { Edit-Tvs { param($j) $j.tvs[0].endsUtc = $bad }; Assert-Equal (Get-Data $c).StatusCode 401 "[$bad]"; Edit-Tvs { param($j) $j }; $c = Add-Tv "N$([guid]::NewGuid().ToString('N').Substring(0, 5))" } }
    It 'can be made longer or shorter by an admin, with a line in the log, and the TV needs no new code' {
        Reset-All; $c = Add-Tv 'Hall' '' $true 'serials' 7; $id = (Get-File $tvs | ConvertFrom-Json).tvs[0].id; $was = (Get-Data $c).Body
        foreach ($d in 365, 1, 90) { $a = Send-Admin WallTvExtend @{ id = $id; days = $d }; Assert-Equal $a.StatusCode 200; Assert-True ($script:Log -match "AUDIT \S+ $sam tv-extend done, TV `"Hall`" $id keeps access until [0-9TZ:-]{20}") $script:Log; $left = ([DateTimeOffset]$a.Json.tvs[0].endsUtc - [DateTimeOffset]::UtcNow).TotalDays; Assert-True ($left -gt $d - 0.01 -and $left -le $d) "$d $left"; Assert-Equal $a.Json.tvs[0].show 'serials' 'what it shows stays'; Assert-Equal (Get-Data $c).StatusCode 200 }
        Assert-Equal (Send-Admin WallTvExtend @{ id = ('0' * 32); days = 7 }).StatusCode 404; $code = New-Code 'B'; $wait = (Get-File $tvs | ConvertFrom-Json).codes[0].id; Assert-Equal (Send-Admin WallTvExtend @{ id = $wait; days = 7 }).StatusCode 404 'a code is not a TV'
        Edit-Tvs { param($j) $j.tvs[0].endsUtc = Ago 1 }; Assert-Equal (Send-Admin WallTvExtend @{ id = $id; days = 7 }).StatusCode 404 'one that ended needs a new code'
    }
    It 'is said on the TV when the end is near: the last tenth, and 3 days at most' {
        foreach ($x in @(1, 2.5, $false), @(1, 2.3, $true), @(7, 17, $false), @(7, 16, $true), @(30, 73, $false), @(30, 71, $true), @(365, 73, $false), @(365, 71, $true)) { Reset-All; $c = Add-Tv 'A' '' $true 'counts' $x[0]; Edit-Tvs { param($j) $j.tvs[0].endsUtc = Ago (-$x[1]) }; $a = Get-Data $c; $t = (Invoke-Function WallTvList (New-SignIn)).Json.tvs[0]; Assert-Equal "$([bool]$a.Json.accessEndsUtc) $($t.soon)" "$($x[2]) $($x[2])" "$x"; if ($x[2]) { Assert-Equal $a.Json.accessEndsUtc $t.endsUtc } }
    }
}
Describe 'A TV after the update' {
    It 'shows no more than before: totals, its own choice about sites, and a year' {
        foreach ($sites in $true, $false) {
            Reset-All; $c = Add-Tv 'Old' '' $sites; Set-Old; $a = Get-Data $c; Assert-True ($a.Body -cnotmatch 'PC-|PRIVATE|computers|pattern|"failed"|"finished"|most') $a.Body; Assert-Equal ([bool]@($a.Json.sites).Count) $sites
            $t = (Invoke-Function WallTvList (New-SignIn)).Json.tvs[0]; Assert-Equal "$($t.show) $($t.days) $($t.names) $($t.soon)" "totals 365 $sites False"; $left = ([DateTimeOffset]$t.endsUtc - [DateTimeOffset]::UtcNow).TotalDays; Assert-True ($left -gt 364.9 -and $left -le 365) "$left"
            # Seen again, and extended: still totals.
            Edit-Tvs { param($j) $j.tvs[0].seenUtc = Ago 1 }; Assert-Equal (Get-Data $c).Body $a.Body; $f = (Get-File $tvs | ConvertFrom-Json).tvs[0]; Assert-True (-not $f.PSObject.Properties['show']); Assert-Equal (Send-Admin WallTvExtend @{ id = $t.id; days = 30 }).StatusCode 200; Assert-Equal (Get-Data $c).Body $a.Body; Assert-Equal (Invoke-Function WallTvList (New-SignIn)).Json.tvs[0].show 'totals'
        }
    }
    It 'is the same for a code that was made before the update and used after it' { Reset-All; $code = New-Code 'Old'; Set-Old; $c = Get-Cookie (Send-Code $code); $a = Get-Data $c; Assert-True ($a.Body -notmatch 'PC-|computers'); $t = (Invoke-Function WallTvList (New-SignIn)).Json.tvs[0]; Assert-Equal "$($t.show) $($t.days)" 'totals 365' }
    It 'gets the least when its entry has a word nobody knows' { Reset-All; $c = Add-Tv; Edit-Tvs { param($j) $j.tvs[0].show = 'everything' }; $a = Get-Data $c; Assert-Equal $a.StatusCode 200; Assert-True (-not $a.Json.PSObject.Properties['computers']) }
}
# Every column there is, filled with something private. Only the fields a TV may have get a value that may come out.
$fill = {
    param($More = @{}) $r = New-Setup '0001'; $all = (& $mod { $script:SmallColumns -split ',' }) + 'LogJson', 'SetupLogJson', 'Timestamp'; foreach ($n in $all) { if (-not $r.PSObject.Properties[$n] -or $n -in 'PolicyName', 'RecordId', 'ImagedAt') { $r | Add-Member $n "PRIVATE $n" -Force } }
    $h = @{ User = 'PRIVATEname@contoso.example'; AboutJson = '{"email":"PRIVATEmail@contoso.example","manufacturer":"PRIVATE","model":"PRIVATE","groupTag":"PRIVATE"}'; NowJson = '{"wrong":[{"name":"PRIVATE","what":"failed","why":"PRIVATE"}],"doing":[]}'; SecurityJson = '{"x":"PRIVATE"}'; LastSeq = 5; NewsSeq = 5; DoneSeq = 5; DeclineCount = 1; ContinuedSeq = 0; AwayMinutes = 0; Decision = ''; DeclinedUtc = ''; AcceptedUtc = ''; ProvisionedUtc = ''; Provisioned = ''; EndedUtc = (Ago 0.1); FinishedUtc = (Ago 0.1); PreJson = ''; StatsJson = ''; Finish = ''; Account = ''; ChecksJson = '[{"id":"PRIVATE","name":"PRIVATE app","required":true,"setup":true,"status":"late","timeUtc":"PRIVATE"}]' }
    foreach ($k in $More.Keys) { $h[$k] = $More[$k] }; foreach ($k in $h.Keys) { $r | Add-Member $k $h[$k] -Force }; $r
}
Describe 'Names of people on a TV' {
    $rows = { Set-Rows @((New-Setup '1' @{ User = 'jordan.lee@contoso.example'; AboutJson = '{"email":"SECRETmail@contoso.example"}' }), (New-Setup '2' @{ User = 'CONTOSO\pat' }), (New-Setup '3')) }; $idOf = { param($Name) ((Get-File $tvs | ConvertFrom-Json).tvs | Where-Object name -eq $Name).id }
    $say = { param($Name, $On, $Who = (New-SignIn)) Send-Admin WallTvPeople @{ id = (& $idOf $Name); on = $On } $Who }; $who = { param($a) ($a.Json.computers | Sort-Object name | ForEach-Object { if ($_.PSObject.Properties['person']) { $_.person } else { '-' } }) -join ',' }
    It 'are off at first, and the field is not even in the answer' {
        foreach ($s in 'names', 'serials') { Reset-All; & $rows; $c = Add-Tv 'A' '' $true $s; Assert-Equal (Get-File $tvs | ConvertFrom-Json).tvs[0].people $false; Assert-Equal (Invoke-Function WallTvList (New-SignIn)).Json.tvs[0].people $false; $a = Get-Data $c; Assert-Equal $a.Json.computers.Count 3; Assert-True ($a.Body -notmatch 'person|jordan|contoso') $a.Body }
    }
    It 'are off for a TV from before this choice, and for any word that is not a real yes' {
        Reset-All; & $rows; $c = Add-Tv 'A'; Edit-Tvs { param($j) $j.tvs[0].Remove('people') }; Assert-True ((Get-Data $c).Body -notmatch 'person|jordan'); Assert-Equal (Invoke-Function WallTvList (New-SignIn)).Json.tvs[0].people $false
        foreach ($odd in 'true', 1, 'false', @($true)) { Edit-Tvs { param($j) $j.tvs[0].people = $odd }; Assert-True ((Get-Data $c).Body -notmatch 'person|jordan') "$odd" }
        # Totals only, from before the lines: no place for a name, and the answer stays as it was.
        Reset-All; & $rows; $c = Add-Tv 'Old'; Set-Old; $was = (Get-Data $c).Body; $a = & $say 'Old' $true; Assert-Equal $a.StatusCode 400; Assert-True ($a.Body -match 'no line for each computer'); Edit-Tvs { param($j) $j.tvs[0].people = $true }; Assert-Equal (Get-Data $c).Body $was
        Reset-All; & $rows; $c = Add-Tv 'Few' '' $true 'counts'; Assert-Equal (& $say 'Few' $true).StatusCode 400; Edit-Tvs { param($j) $j.tvs[0].people = $true }; Assert-True ((Get-Data $c).Body -notmatch 'person|jordan')
    }
    It 'come on for that one TV, and go with the next answer when an admin turns them off, without a new code' {
        Reset-All; & $rows; $c = Add-Tv 'A'; $d = Add-Tv 'B'; $was = (Get-Data $c).Body; $a = & $say 'A' $true; Assert-Equal $a.StatusCode 200 $a.Body; Assert-Equal (($a.Json.tvs | Where-Object name -eq 'A').people) $true; Assert-True ($script:Log -match "AUDIT \S+ $sam tv-people done, TV `"A`" $(& $idOf 'A') shows names of people") $script:Log
        $a = Get-Data $c; Assert-Equal (& $who $a) 'jordan.lee,pat,-' 'only the name, and nothing when nobody is known'; Assert-True ($a.Body -notmatch '@|contoso|SECRET|SN\d|email|user') $a.Body; Assert-True ((Get-Data $d).Body -notmatch 'person|jordan') 'the other TV'
        Assert-Equal (& $say 'A' $false).StatusCode 200; Assert-True ($script:Log -match 'tv-people done, .* shows no names of people'); Assert-True ((Get-Data $c).Body -notmatch 'person|jordan'); Assert-Equal ((Get-Data $c).Json.computers[0].PSObject.Properties.Name -join ',') (($was | ConvertFrom-Json).computers[0].PSObject.Properties.Name -join ',')
    }
    It 'go at once when another server turned them off, and when the list of TVs cannot be read' {
        Reset-All; & $rows; $c = Add-Tv 'A'; [void](& $say 'A' $true); Assert-Equal (& $who (Get-Data $c)) 'jordan.lee,pat,-'; $on = Get-File $tvs
        $old = { & $mod { $s = (Get-TdStore 'Tvs').Data; $s.ReadyUtc = [DateTime]::UtcNow.AddSeconds(-5) } }          # 5 seconds old: still good for a TV without names
        Set-File $tvs ($on -replace '"people":true', '"people":false'); & $old; Assert-True ((Get-Data $c).Body -notmatch 'person|jordan') 'another server'
        Set-File $tvs $on; Clear-Memory; Assert-Equal (& $who (Get-Data $c)) 'jordan.lee,pat,-'; & $old; & $mod { $script:Down = $true }; $a = Get-Data $c; & $mod { $script:Down = $false }; Assert-Equal $a.StatusCode 200 $a.Body; Assert-True ($a.Body -notmatch 'person|jordan') 'not sure, so no names'
    }
    It 'are only for an admin to change, and never for the TV itself' {
        Reset-All; & $rows; $c = Add-Tv 'A'; $id = & $idOf 'A'; $was = Get-File $tvs; Assert-Equal (& $say 'A' $true (New-SignIn $kim)).StatusCode 403 'a viewer'; Assert-Equal (& $say 'A' $true @{}).StatusCode 401; Assert-Equal (& $say 'A' $true @{ cookie = $c }).StatusCode 401 'the cookie of the TV'
        foreach ($odd in 'true', 1, $null) { Assert-Equal (& $say 'A' $odd).StatusCode 400 "$odd" }; Assert-Equal (Send-Admin WallTvPeople @{ id = ('0' * 32); on = $true }).StatusCode 404; Assert-Equal (Get-File $tvs) $was
        $h = [Collections.Generic.Dictionary[string, string]]::new(); $h['cookie'] = $c; & "$root\LiveView\TvData\run.ps1" -Request ([pscustomobject]@{ Headers = $h; Query = @{ people = '1' }; Params = @{}; RawBody = '{"people":true}' }); Assert-True ($global:TdAnswer.Body -notmatch 'person|jordan')
        # A code cannot ask for it either: a new TV always starts without names.
        $code = (Send-Admin WallTvAdd @{ name = 'B'; show = 'names'; people = $true }).Json.code; Assert-True ((Get-Data (Get-Cookie (Send-Code $code))).Body -notmatch 'person|jordan')
    }
    It 'stay without an email address, a policy answer or anything else that is private' {
        foreach ($no in '', 'declined') { Reset-All; Set-Rows @(& $fill @{ State = 'completed'; Decision = $no; DoneSeq = 0; User = 'jordan@contoso.example'; DeclinedUtc = $(if ($no) { Ago 0.1 }) }); $c = Add-Tv 'A'; [void](& $say 'A' $true); $a = Get-Data $c; Assert-Equal $a.Json.computers[0].person 'jordan'; Assert-True ($a.Body -notmatch 'PRIVATE|@|contoso|declin|accept') $a.Body; if ($no) { Assert-Equal $a.Body $was } else { $was = $a.Body } }
    }
    It 'come with one plain sentence on the page, before they go on' { $html = Get-Content "$root\LiveView\WallTvs\index.html" -Raw; Assert-True ($html -match "on && !await td\.confirm\([^)]*'Everybody who can see this screen can read who gets which computer\.'") }
}
Describe 'What a TV never shows' {
    It 'is a person, an email address, a policy answer, a line of a log or a place, in any state' {
        foreach ($show in 'names', 'serials', 'counts') { foreach ($state in 'setup', 'active', 'paused', 'overdue', 'completed', 'failed', 'PRIVATE') { foreach ($no in '', 'accepted', 'declined') {
            Reset-All; Set-Rows @(& $fill @{ State = $state; Decision = $no; AcceptedUtc = $(if ($no -eq 'accepted') { Ago 0.1 }); DeclinedUtc = $(if ($no -eq 'declined') { Ago 0.1 }) }); $a = Get-Data (Add-Tv 'A' '' $true $show); $at = "$show $state $no $($a.Body)"
            Assert-Equal $a.StatusCode 200 $at; Assert-True ($a.Body -notmatch 'PRIVATE|@|contoso|declin|accept|polic[a-z]*"?:|person|user') $at; Assert-Equal ($a.Json.inProgress + $a.Json.needsAttention + $a.Json.finished + $a.Json.preProvisioned) 1 $at
            Assert-Equal ($a.Json.PSObject.Properties.Name -join ',') $(if ($show -eq 'counts') { 'inProgress,preProvisioned,needsAttention,failed,finished,finishedToday,site,most,pattern' } else { 'inProgress,preProvisioned,needsAttention,failed,finished,finishedToday,site,most,pattern,computers' })
            if ($show -ne 'counts') { Assert-Equal ($a.Json.computers[0].PSObject.Properties.Name -join ',') 'name,site,status,pre,stage,percent,minutes,sinceUtc' $at; Assert-Equal $a.Json.computers[0].name $(if ($show -eq 'names') { 'PC-0001' } else { 'SN0001' }) }
        } } }
    }
    It 'is that somebody declined the policy: it looks like one that waits for an answer' {
        $got = foreach ($no in '', 'declined') { Reset-All; Set-Rows @(& $fill @{ State = 'completed'; Decision = $no; DoneSeq = 0; ChecksJson = '[{"id":"a","name":"A","required":true,"setup":true,"status":"ok"}]'; DeclinedUtc = $(if ($no) { Ago 0.1 }) }); $script:Cookie = Add-Tv; (Get-Data $script:Cookie).Body }; Assert-Equal $got[0] $got[1]; Assert-Equal (($got[1] | ConvertFrom-Json).computers[0].stage) 'Policy'; Assert-Equal (($got[1] | ConvertFrom-Json).needsAttention) 0
        $w = (Invoke-Function WallData (New-SignIn)).Json; Assert-Equal "$($w.needsAttention) $($w.computers[0].status)" '1 declined' 'behind the sign-in it is called that'
    }
    It 'is an answer to the policy, at any age and in any state: the whole answer is the same with and without it' {
        $ok = '[{"id":"a","name":"A","required":true,"setup":true,"status":"ok"}]'; $late = '[{"id":"a","name":"A","required":true,"setup":true,"status":"ok"},{"id":"b","name":"B","required":true,"setup":true,"status":"late","timeUtc":"' + (Ago 0.5) + '"}]'; $now = [DateTimeOffset]::UtcNow; $t = { param($m) $now.AddMinutes(-$m).UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ') }; $seen = @{}
        $states = @{ all = @{ State = 'completed' }; done = @{ State = 'completed'; DoneSeq = 5 }; old = @{ State = 'completed'; DoneSeq = $null }; late = @{ State = 'overdue'; ChecksJson = $late }; failed = @{ State = 'failed' }; closed = @{ State = 'paused' }; busy = @{ State = 'active'; ChecksJson = $late } }
        foreach ($policy in $true, $false) { foreach ($age in 1, 9, 11, 24, 180, 1800) { foreach ($s in $states.Keys) {
            $three = foreach ($no in '', 'declined', 'accepted') {
                if ($no -eq 'accepted' -and $s -in 'all', 'done', 'old') { continue }          # everything done and accepted is finished, and digital signage is there to say so
                $rows = @(foreach ($i in 1..3) { $h = @{ DoneSeq = 0; ChecksJson = $ok; Account = 'done'; User = 'u1234@contoso.example'; StartedUtc = (& $t 1900); BeganUtc = (& $t 1900); SetupUtc = (& $t 1900); FirstSeenUtc = (& $t 1900); FinishedUtc = (& $t ($age + 5)); EndedUtc = (& $t ($age + 5)); LastSeenUtc = (& $t $age); Decision = ($i -le 2 ? $no : ''); AcceptedUtc = $(if ($i -le 2 -and $no -eq 'accepted') { & $t ($age + 1) }); DeclinedUtc = $(if ($i -le 2 -and $no -eq 'declined') { & $t ($age + 1) }); DeclineCount = [int]($no -eq 'declined') }; foreach ($k in $states[$s].Keys) { $h[$k] = $states[$s][$k] }; New-Setup "$i" $h })
                & $mod { param($r, $n, $p) $f = @($r | ForEach-Object { ConvertTo-TdWallFact $_ $n $p }); foreach ($show in 'names', 'serials', 'counts') { foreach ($site in '', 'Austin') { ConvertTo-Json (Get-TdWallBoard -Fact $f -Now $n -Site $site -Names $true -Show $show) -Depth 5 -Compress } } } $rows $now $policy | Join-String -Separator '|'
            }
            Assert-Equal @($three | Select-Object -Unique).Count 1 "$s, $age minutes, policy ${policy}: $($three -join ' <> ')"; $seen[($three[0] | Select-String '"status":"(\w+)"').Matches[0].Groups[1].Value] = 1
        } } }
        Assert-Equal (($seen.Keys | Sort-Object) -join ',') 'failed,finished,late,paused,progress,quiet' 'all of them were there'
        # The same through the real addresses, after the computer went silent. Behind the sign-in it is still called that.
        $got = foreach ($no in '', 'declined') { Reset-All; Set-Rows @(New-Setup '1' @{ State = 'completed'; DoneSeq = 0; ChecksJson = $ok; LastSeenUtc = (& $t 30); BeganUtc = (& $t 90); EndedUtc = (& $t 40); Decision = $no }); (Get-Data (Add-Tv)).Body }; Assert-Equal $got[0] $got[1]; Assert-True ($got[1] -match '"needsAttention":1.*"status":"quiet"'); Assert-Equal (Invoke-Function WallData (New-SignIn)).Json.computers[0].status 'declined'
    }
    It 'is a computer name with a part of the user name in it' {
        $acute = [string][char]0xE9; $uml = [string][char]0xFC
        foreach ($x in @('SMITH-LT', 'pat.smith@contoso.example', 'SN1'), @('LT-PSMITH', 'pat.smith@contoso.example', 'SN1'), @('PAT-LT', 'pat.smith@contoso.example', 'SN1'), @('PAT-LAPTOP', 'pat@contoso.example', 'SN1'), @('PAT01', 'pat@contoso.example', 'SN1'), @('LT_KIM', 'kim@contoso.example', 'SN1'), @('JOSE-PC', "jos$acute@contoso.example", 'SN1'), @("JOS$($acute.ToUpperInvariant())-PC", 'jose@contoso.example', 'SN1'), @("Jose$([char]0x301)-PC", 'jose@contoso.example', 'SN1'), @('MUELLER-PC', "m$($uml)ller@contoso.example", 'SN1'), @('MULLER-PC', "m$($uml)ller@contoso.example", 'SN1'), @('SMITH-LT', 'AzureAD\PatSmith', 'SN1'), @('SMITH-LT', 'pat_smith2@contoso.example', 'SN1'), @('LT-CHRISTOPHERS', 'sam.christopherson@contoso.example', 'SN1'),
            @('PATTERN-01', 'pat@contoso.example', 'PATTERN-01'), @('DESKTOP-AB12', 'pat@contoso.example', 'DESKTOP-AB12'), @('CONTOSO-0001', 'CONTOSO\pat.smith', 'CONTOSO-0001'), @('CONTOSO-0001', 'pat.smith@contoso.example', 'CONTOSO-0001'), @('PC-0001', 'p.c@contoso.example', 'SN1')) {
            Assert-Equal (& $mod { param($x) (ConvertTo-TdWallFact $x ([DateTimeOffset]::UtcNow)) | ForEach-Object { if ($_.Name) { $_.Name } else { $_.Serial } } } (New-Setup '1' @{ DeviceName = $x[0]; User = $x[1] })) $x[2] ($x[0..1] -join ' | ')
        }
        Assert-Equal (& $mod { param($x) (ConvertTo-TdWallFact $x ([DateTimeOffset]::UtcNow)).Name } (New-Setup '1' @{ DeviceName = 'PC-0001'; User = "x$([char]0xD800)y" })) 'PC-0001' 'half a sign in a user name breaks nothing'
    }
    It 'is a computer name with a person in it. Then it is the serial number' {
        $u = 'jordan.lee@contoso.example'
        foreach ($x in @('PC-0001', $u, 'PC-0001'), @('jordan.lee@contoso', $u, 'SN1'), @('JORDAN-LEE', $u, 'SN1'), @('jordanlee', $u, 'SN1'), @('LT-JORDANLEE', $u, 'SN1'), @('CHRISTOPHERJOHN', 'christopher.johnson@contoso.example', 'SN1'), @('jordan.lee', 'CONTOSO\jordan.lee', 'SN1'), @('bo', 'bo@contoso.example', 'SN1'), @('LT-BOARD1', 'bo@contoso.example', 'LT-BOARD1'), @('Austin, Texas', '', 'SN1'), @('<b>x</b>', '', 'SN1'), @('', $u, 'SN1'), @('PC-0001', '', 'PC-0001')) {
            Reset-All; Set-Rows @(New-Setup '1' @{ DeviceName = $x[0]; User = $x[1] }); $a = Get-Data (Add-Tv); Assert-Equal $a.Json.computers[0].name $x[2] "$($x -join ' | ')"; Assert-Equal (Get-Data (Add-Tv 'S' '' $true 'serials')).Json.computers[0].name 'SN1'
        }
        # The same by the email address, and a serial number that is a person, or no number at all.
        Reset-All; Set-Rows @(New-Setup '1' @{ DeviceName = 'jordan-lee'; AboutJson = '{"email":"jordan.lee@contoso.example"}' }); Assert-Equal (Get-Data (Add-Tv)).Json.computers[0].name 'SN1'
        foreach ($sn in 'jordan.lee@contoso.example', 'jordanlee', 'To be filled by O.E.M.', '0000000') { Reset-All; Set-Rows @(New-Setup '1' @{ DeviceName = 'jordanlee'; User = $u; Serial = $sn }); $a = Get-Data (Add-Tv); Assert-Equal $a.Json.computers[0].name '' $sn; Assert-True ($a.Body -notmatch 'jordan') }
    }
    It 'is a group tag with an @ or a comma, or one that fewer than 3 computers have' {
        foreach ($t in @('jordan@contoso.example', ''), @('Austin, Texas', ''), @('Lyon', 'Lyon')) { Reset-All; Set-Rows @(1..3 | ForEach-Object { New-Setup "$_" @{ GroupTag = $t[0] } }); $a = Get-Data (Add-Tv); Assert-Equal (($a.Json.computers.site | Select-Object -Unique) -join ',') $t[1] $t[0]; Assert-Equal "$($a.Json.most.site)" $t[1]; Assert-True ($a.Body -notmatch 'jordan|Texas') }
        Reset-All; Set-Rows @(1..2 | ForEach-Object { New-Setup "$_" @{ GroupTag = 'JordanLee' } }); Assert-True ((Get-Data (Add-Tv)).Body -notmatch 'JordanLee')
    }
    It 'is anything that a TV asks for' { Reset-All; Set-Rows @(New-Setup '1' @{ User = 'jordan@contoso.example' }); $c = Add-Tv; $was = (Get-Data $c).Body; $h = [Collections.Generic.Dictionary[string, string]]::new(); $h['cookie'] = $c; & "$root\LiveView\TvData\run.ps1" -Request ([pscustomobject]@{ Headers = $h; Query = @{ people = '1'; site = 'Austin'; names = '1' }; Params = @{}; RawBody = '{"people":"1"}' }); Assert-Equal $global:TdAnswer.Body $was; Assert-True ($was -notmatch 'jordan') }
}
Describe 'Digital signage with many computers' {
    It 'answers for 50 and for 500, and asks storage nothing more for each TV' {
        foreach ($many in 50, 500) {
            Reset-All; $tags = 'Austin', 'Lyon', 'Chicago'; Set-Rows @(1..$many | ForEach-Object { $i = $_; $done = $i % 2; New-Setup ('{0:0000}' -f $i) @{ GroupTag = $tags[$i % 3]; State = $(if ($done) { 'completed' } else { 'active' }); EndedUtc = $(if ($done) { Ago 0.1 } else { '' }); FinishedUtc = $(if ($done) { Ago 0.1 } else { '' }); Decision = $(if ($done) { 'accepted' } else { '' }); DoneSeq = 5 } })
            $c = Add-Tv 'A'; $d = Add-Tv 'B' 'Lyon' $true 'serials'; [void](Get-Data $c); $n = & $mod { $script:Asked }; $read = & $mod { $script:Reads = 0; $script:RowWas = ${function:script:Get-TdLiveRow}; function script:Get-TdLiveRow { $script:Reads++; & $script:RowWas @args } }
            try { $w = [Diagnostics.Stopwatch]::StartNew(); $a = Get-Data $d; $ms = $w.ElapsedMilliseconds; $b = Get-Data $c } finally { & $mod { Set-Item function:script:Get-TdLiveRow $script:RowWas } }
            Assert-Equal @($b.Json.computers).Count $many; Assert-Equal @($a.Json.computers).Count @(1..$many | Where-Object { $_ % 3 -eq 1 }).Count; Assert-Equal "$(& $mod { $script:Reads }) $((& $mod { $script:Asked }) - $n)" '0 0' 'the list in memory is enough'; Assert-True ($ms -lt 3000) "$many took $ms ms"; Assert-Equal (@($b.Json.computers.name | Select-Object -Unique)).Count $many
        }
        # Smaller on the way for a browser that can read it.
        $z = Get-Data $c @{ 'accept-encoding' = 'gzip, br' }; Assert-Equal $z.Headers['Content-Encoding'] 'gzip'; Assert-True ($z.Body.Length -lt $b.Body.Length / 5) "$($z.Body.Length) of $($b.Body.Length)"; Assert-Equal ([IO.StreamReader]::new([IO.Compression.GZipStream]::new([IO.MemoryStream]::new([byte[]]$z.Body), [IO.Compression.CompressionMode]::Decompress)).ReadToEnd()) $b.Body
    }
}
Describe 'The open addresses' {
    It 'never read a sign-in header' {
        Reset-All; $admin = New-SignIn; Assert-Equal (Get-Data '' $admin).StatusCode 401 'an admin without a cookie is nobody here'; Assert-Equal (Send-Code '11112222' -More $admin).StatusCode 403
        $c = Add-Tv; $plain = (Get-Data $c).Body; Assert-Equal (Get-Data $c $admin).Body $plain
        # Everything the three handlers can reach inside the module is followed: none of it knows who is signed in.
        $seen = & $mod { $todo = [Collections.Generic.Queue[string]]::new(); $seen = @{}; 'Invoke-TdTvPage', 'Invoke-TdTvCode', 'Invoke-TdTvData' | ForEach-Object { $todo.Enqueue($_) }
            while ($todo.Count) { $n = $todo.Dequeue(); if ($seen[$n]) { continue }; $f = Get-Item "function:$n" -ErrorAction SilentlyContinue; if (-not $f) { continue }; $seen[$n] = $f.ScriptBlock.ToString(); $f.ScriptBlock.Ast.FindAll({ $args[0] -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { if ($_.GetCommandName() -match '-Td') { $todo.Enqueue($_.GetCommandName()) } } }; $seen }
        Assert-True ($seen.Count -ge 15) "$($seen.Keys)"
        foreach ($n in $seen.Keys) { Assert-True ($n -notin 'Get-TdCaller', 'Get-TdSignedIn', 'Get-TdAdmin', 'Get-TdAccess', 'Get-TdRole', 'Invoke-TdChange') "$n is reached"; Assert-True ($seen[$n] -notmatch '(?i)x-ms-client|x-ms-token') $n }
        foreach ($f in 'Tv', 'TvCode', 'TvData') { $r = Get-Content "$root\LiveView\$f\run.ps1" -Raw; Assert-True ($r -match 'Invoke-TdTv(Page|Code|Data)') $f; Assert-True ($r -notmatch '(?i)x-ms-|Get-TdCaller|Get-TdAdmin') $f }
    }
    It 'give an empty page with the strict rules, without the address of instant updates' {
        Reset-All; $env:TOUCHDOWN_SIGNALR = 'https://x.service.signalr.net'; try { $a = Invoke-Function Tv } finally { $env:TOUCHDOWN_SIGNALR = '' }; Assert-Equal $a.StatusCode 200; $p = $a.Headers['Content-Security-Policy']; Assert-True ($p -match "default-src 'none'" -and $p -match "connect-src 'self';" -and $p -match "frame-ancestors 'none'" -and $p -match "form-action 'none'") $p
        Assert-True ("$($a.Body) $p" -notmatch 'service\.signalr\.net|PRIVATE|contoso|Austin|azurewebsites'); Assert-Equal $a.Headers['X-Content-Type-Options'] 'nosniff'; Assert-Equal (& $mod { $script:Asked }) 0 'storage is not asked'
    }
    It 'are all closed with one setting, and when there is no setting' {
        Reset-All; $c = Add-Tv; $code = New-Code 'B'; foreach ($v in 'off', '', $null, 'x') { $env:TOUCHDOWN_TV = $v; Assert-Equal (Invoke-Function Tv).StatusCode 404; Assert-Equal (Send-Code $code).StatusCode 404; Assert-Equal (Get-Data $c).StatusCode 404; Assert-Equal (Send-Admin WallTvAdd @{ name = 'C' }).StatusCode 404 }
        $l = Invoke-Function WallTvList (New-SignIn); Assert-Equal "$($l.StatusCode) $($l.Json.off) $($l.Json.tvs.Count)" '200 True 1' 'an admin still sees them'; Assert-Equal (Send-Admin WallTvRemove @{ id = $l.Json.tvs[0].id }).StatusCode 200; $env:TOUCHDOWN_TV = 'on'; Assert-Equal (Get-Data $c).StatusCode 401
    }
    It 'send the page small, and it may be kept for five minutes' {
        Reset-All; $a = Invoke-Function Tv @{ 'accept-encoding' = 'gzip, br' }; Assert-Equal "$($a.Headers['Content-Encoding']) $($a.Headers['Cache-Control']) $($a.Headers['Vary'])" 'gzip public, max-age=300 Accept-Encoding'; $t = [IO.StreamReader]::new([IO.Compression.GZipStream]::new([IO.MemoryStream]::new([byte[]]$a.Body), [IO.Compression.CompressionMode]::Decompress)).ReadToEnd(); Assert-Equal $t (Invoke-Function Tv).Body
        $b = Invoke-Function Tv @{ 'If-None-Match' = $a.Headers['ETag'] }; Assert-Equal "$($b.StatusCode) $($b.Body)" '304 '; $env:TOUCHDOWN_TV = 'off'; Assert-Equal (Invoke-Function Tv).Headers['Cache-Control'] 'no-store'
    }
    It 'do not fill the log, and the lines about codes still arrive' {
        # A level counts for every name that begins with it, and the longest one wins. So Function.Tv would also silence Function.TvCode, which writes AUDIT lines.
        $hostFile = Get-Content "$root\LiveView\host.json" -Raw | ConvertFrom-Json; $lv = $hostFile.logging.logLevel; Assert-Equal $hostFile.extensions.http.maxConcurrentRequests 20
        foreach ($d in Get-ChildItem "$root\LiveView\*\function.json") { $n = "Function.$($d.Directory.Name).User"; $hit = $lv.PSObject.Properties.Name | Where-Object { $n.StartsWith($_) } | Sort-Object Length -Descending | Select-Object -First 1; $is = if ($hit) { $lv.$hit } else { $lv.default }; Assert-Equal $is $(if ($d.Directory.Name -in 'Tv', 'TvData') { 'Warning' } else { 'Information' }) $n }
    }
}
# Another server wrote the library, or an admin by hand.
function Set-Library { param([object[]]$Screens = @(), [object[]]$Playlists = @(), [object[]]$Groups = @()) Set-File $library (@{ screens = $Screens; playlists = $Playlists; groups = $Groups } | ConvertTo-Json -Depth 10); Clear-Memory }
function Send-Library { param([hashtable]$Sent) Send-Admin2 WallLibrary $Sent }
function Send-Admin2 { param($Name, $Sent) $h = New-SignIn; foreach ($k in $page.Keys) { $h[$k] = $page[$k] }; Invoke-Function $Name $h ($Sent | ConvertTo-Json -Depth 8) }
function Get-Tv1 { param($n = 0) (Invoke-Function WallTvList (New-SignIn)).Json.tvs[$n] }
function Set-Look { param([hashtable]$More, $n = 0) $t = Get-Tv1 $n; $a = Send-Admin2 WallTvChange (@{ id = $t.id; rev = $t.rev } + $More); Assert-Equal $a.StatusCode 200 $a.Body; Clear-Memory }
Describe 'Screens of their own' {
    $two = { param($a = 'ready', $b = 'attention') @{ layout = 'two'; areas = @(@{ kind = $a }, @{ kind = $b }) } }
    function New-Screen { param($Name = 'Door', $Screen = (& $two), [switch]$Draft) $a = Send-Library @{ kind = 'screen'; do = 'save'; name = $Name; screen = $Screen }; Assert-Equal $a.StatusCode 200 $a.Body; if (-not $Draft) { $b = Send-Library @{ kind = 'screen'; do = 'publish'; id = $a.Json.id; rev = 1 }; Assert-Equal $b.StatusCode 200 $b.Body }; $a.Json.id }
    function Get-Screen { param($Id) (Invoke-Function WallTvList (New-SignIn)).Json.library.screens | Where-Object id -eq $Id }
    It 'are saved as a draft, and a TV only gets what was published' {
        Reset-All; $c = Add-Tv; $id = New-Screen -Draft; $t = Get-Tv1; Assert-Equal (Send-Admin2 WallTvChange @{ id = $t.id; rev = $t.rev; view = "s:$id" }).StatusCode 400 'not published'; Assert-Equal (Send-Library @{ kind = 'screen'; do = 'publish'; id = $id; rev = 1 }).StatusCode 200; Set-Look @{ view = "s:$id" }; Assert-Equal "$((Get-Data $c).Json.screens[0].areas.kind)" 'ready attention'
        Assert-Equal (Send-Library @{ kind = 'screen'; do = 'save'; id = $id; rev = 2; screen = (& $two 'days' 'week') }).StatusCode 200; Clear-Memory; Assert-Equal "$((Get-Data $c).Json.screens[0].areas.kind)" 'ready attention' 'only a draft'
        $p = (Invoke-Function WallTvList (New-SignIn) '' @{ preview = '1' }).Json; Assert-Equal "$($p.parts[$p.views."d:$id"].screens[0].areas.kind) $($p.parts[$p.views."s:$id"].screens[0].areas.kind)" 'days week ready attention'
        $a = Send-Library @{ kind = 'screen'; do = 'publish'; id = $id; rev = 3 }; Assert-Equal $a.StatusCode 200; Assert-True ($script:AllLog -match "signage done, screen .Door. $id published to 1 displays"); Clear-Memory; Assert-Equal "$((Get-Data $c).Json.screens[0].areas.kind)" 'days week'
        Assert-Equal (Send-Library @{ kind = 'screen'; do = 'save'; id = $id; rev = 4; screen = (& $two 'days' 'week') }).StatusCode 200; Assert-True ($null -eq (Get-Screen $id).draft) 'nothing is different'
    }
    It 'take only known fields' {
        Reset-All; $id = New-Screen 'A' @{ layout = 'four'; evil = 1; strip = ' Door  4 '; areas = @(@{ kind = 'failed'; site = 'Austin'; period = 30; rows = 3; text = 'no'; people = $true; label = 'names' }, @{ kind = 'message'; text = 'Hi'; site = 'Austin' }, @{ kind = 'sites'; site = 'Austin' }, @{ kind = 'counters' }) }
        Assert-Equal ((Get-Screen $id).live | ConvertTo-Json -Depth 5 -Compress) '{"layout":"four","areas":[{"kind":"failed","site":"Austin","period":30,"rows":3},{"kind":"message","text":"Hi"},{"kind":"sites"},{"kind":"counters"}],"strip":"Door 4"}'
        $f = Get-File $library; foreach ($bad in $null, 'x', @{}, @{ layout = 'five'; areas = @() }, @{ layout = 'two'; areas = @(@{ kind = 'ready' }) }, (& $two 'nothing'), (& $two 'typical'), (& $two 7), @{ layout = 'one'; areas = @(@{ kind = 'steps' }) }, @{ layout = 'list'; areas = @(@{ kind = 'list' }, @{ kind = 'list' }) }, @{ layout = 'two'; areas = @(@{ kind = 'ready'; site = 'pat@contoso.example' }, @{ kind = 'ready' }) }, @{ layout = 'two'; areas = @(@{ kind = 'failed'; period = 8 }, @{ kind = 'ready' }) }, @{ layout = 'two'; areas = @(@{ kind = 'failed'; rows = '3' }, @{ kind = 'ready' }) }, ((& $two) + @{ strip = 'x' * 201 }), ((& $two) + @{ strip = 5 })) { $a = Send-Library @{ kind = 'screen'; do = 'save'; name = 'B'; screen = $bad }; Assert-Equal $a.StatusCode 400 "$($bad | ConvertTo-Json -Depth 5 -Compress)" }; Assert-Equal (Get-File $library) $f
        $m = New-Screen 'C' @{ layout = 'two'; areas = @(@{ kind = 'message' }, @{ kind = 'ready' }) } -Draft; $a = Send-Library @{ kind = 'screen'; do = 'publish'; id = $m; rev = 1 }; Assert-Equal "$($a.StatusCode) $($a.Json.message)" '400 Write the message first.'
    }
    It 'stay a draft in a copy, and keep what was published' { Reset-All; $id = New-Screen; Assert-Equal (Send-Library @{ kind = 'screen'; do = 'save'; id = $id; rev = 2; screen = (& $two 'days' 'week') }).StatusCode 200; $a = Send-Library @{ kind = 'screen'; do = 'clone'; id = $id; name = 'Copy' }; $s = Get-Screen $a.Json.id; Assert-Equal "$($s.live.areas.kind) | $($s.draft.areas.kind)" 'ready attention | days week' }
    It 'can be copied and renamed, and deleted only when something else takes their place' {
        Reset-All; $c = Add-Tv; $id = New-Screen; $a = Send-Library @{ kind = 'screen'; do = 'clone'; id = $id; name = 'Door 2' }; Assert-Equal $a.StatusCode 200; Assert-Equal "$((Get-Screen $a.Json.id).live.areas.kind)" 'ready attention'; Assert-Equal (Send-Library @{ kind = 'screen'; do = 'rename'; id = $id; rev = 2; name = 'Gate' }).StatusCode 200
        $p = (Send-Library @{ kind = 'playlist'; do = 'save'; name = 'P'; items = @(@{ view = "s:$id"; seconds = 20 }, @{ view = 't:list'; seconds = 20 }) }).Json.id; Assert-Equal (Send-Library @{ kind = 'playlist'; do = 'publish'; id = $p; rev = 1 }).StatusCode 200; Set-Look @{ view = "s:$id" }
        $a = Send-Library @{ kind = 'screen'; do = 'delete'; id = $id; rev = 3 }; Assert-Equal "$($a.StatusCode) $($a.Json.inUse.displays) $($a.Json.inUse.playlists)" '409 Front desk P'; Assert-Equal (Send-Library @{ kind = 'screen'; do = 'delete'; id = $id; rev = 3; instead = "p:$p" }).StatusCode 400 'no playlist in a playlist'
        Assert-Equal (Send-Library @{ kind = 'screen'; do = 'delete'; id = $id; rev = 3; instead = 't:site' }).StatusCode 200; Clear-Memory; $l = (Invoke-Function WallTvList (New-SignIn)).Json; Assert-Equal "$($l.tvs[0].view) $($l.library.playlists[0].live.items.view) $(@($l.library.screens).Count)" 't:site t:site t:list 1'
    }
    It 'are 30 at most' { Reset-All; Set-Library @(1..30 | ForEach-Object { @{ id = "i$_"; name = "n$_"; rev = 1; live = (& $two) } }); Assert-Equal (Send-Library @{ kind = 'screen'; do = 'save'; name = 'more'; screen = (& $two) }).StatusCode 400 }
    It 'have every widget on the page that this version knows' {
        $js = Get-Content "$root\LiveView\Shared\sign.js" -Raw; $names = [regex]::Match($js, '(?s)const WIDGETS = \{(.*?)\n\};').Groups[1].Value; $known = @(& $mod { $script:SignWidgets.Keys }); foreach ($k in $known) { Assert-True ($names -match "\b$k\: \{") $k }; Assert-Equal $known.Count 25
        foreach ($l in & $mod { $script:SignFits.Keys }) { Assert-Equal @(& $mod { param($x) $script:SignFits[$x] } $l).Count (& $mod { param($x) $script:SignLayouts[$x] } $l) $l }
    }
}
Describe 'What a display shows' {
    # Three in progress, two pre-provisioned, one failed. Nobody signed in to the pre-provisioned ones.
    $mixed = { Set-Rows (@((1..3 | ForEach-Object { New-Setup "P$_" @{ User = "person$_@contoso.example" } }) + (1..2 | ForEach-Object { New-Setup "R$_" @{ ChecksJson = '[{"id":"a","name":"A","required":true,"setup":true,"status":"ok"}]' } }) + (New-Setup 'F1' @{ State = 'failed'; User = 'bad1@contoso.example' }) + (New-Setup 'L1' @{ GroupTag = 'Lyon' }))) }
    It 'is the same answer as before for the list and for the counters, whichever way it was chosen' {
        foreach ($x in @('names', 't:list', 'names'), @('serials', 't:list', 'serials'), @('counts', 't:numbers', 'serials'), @('counts', 't:list', '')) {
            Reset-All; & $mixed; $old = (Get-Data (Add-Tv 'Old' '' $true $x[0])).Body; $c = Add-Tv 'New' '' $true 'counts'; Set-Look @{ view = $x[1]; label = $x[2] } 1; Assert-Equal (Get-Data $c).Body $old "$x"
        }
    }
    It 'sends each widget only what it shows' {
        Reset-All; & $mixed; $c = Add-Tv; Set-Look @{ view = 't:site'; label = 'serials' }; $a = (Get-Data $c).Json; Assert-Equal "$($a.screens.Count) $($a.screens[0].layout) $($a.screens[0].areas.kind) $($a.sets.Count)" '1 two ready attention 2'
        $r = $a.sets[0]; $n = $a.sets[1]; Assert-Equal "$($r.count) $(@($r.computers.name | Sort-Object) -join ',')" '2 SNR1,SNR2'; Assert-Equal "$($n.count) $($n.computers.name)" '1 SNF1'; Assert-True ((Get-Data $c).Body -notmatch 'SNP|PC-|person|bad1') 'nothing of the others, no computer name and no person'
        Assert-Equal "$($a.inProgress) $($a.PSObject.Properties['computers'])" '4 ' 'and the counters for a page that does not know this'
        Set-Look @{ label = '' }; $b = (Get-Data $c).Body; Assert-True ($b -notmatch 'SN|PC-|computers') $b; Assert-True ($b -match '"kind":"ready","site":"","count":2')
    }
    It 'has pictures for an admin: what each display gets, each answer once, and never a person' {
        Reset-All; & $mixed; $c = Add-Tv 'A'; $d = Add-Tv 'B'; $e = Add-Tv 'C' '' $true 'counts'; Set-Look @{ view = 't:site' }; foreach ($t in @(Get-Tv1; Get-Tv1 1)) { Assert-Equal (Send-Admin2 WallTvPeople @{ id = $t.id; on = $true }).StatusCode 200 }; $code = New-Code 'Waits'
        $ask = { param($h) Invoke-Function WallTvList $h '' @{ preview = '1' } }; $a = & $ask (New-SignIn); Assert-Equal $a.StatusCode 200 $a.Body; Assert-Equal (($a.Json.PSObject.Properties.Name) -join ' ') 'tvs views parts'; Assert-Equal (($a.Json.views.PSObject.Properties.Name) -join ' ') 't:list t:numbers t:site t:week'
        Assert-True ($a.Body -notmatch "person|bad1|contoso|$code") 'no person, no code'; $id = { param($n) $a.Json.parts[$a.Json.tvs.((Get-Tv1 $n).id)] }; Assert-Equal @($a.Json.tvs.PSObject.Properties).Count 4; Assert-Equal @($a.Json.parts | ForEach-Object { $_ | ConvertTo-Json -Depth 9 -Compress } | Sort-Object -Unique).Count @($a.Json.parts).Count 'each once'
        Assert-Equal "$((& $id 0).screens[0].layout)" 'two'; Assert-Equal @((& $id 1).computers).Count 7; Assert-Equal ((& $id 2) | ConvertTo-Json -Depth 9 -Compress) ((Get-Data $e).Json | ConvertTo-Json -Depth 9 -Compress) 'the same as on that TV'; Assert-True (($a.Json.parts[$a.Json.views.'t:list'].computers.name -join ' ') -notmatch 'PC-') 'a template shows serial numbers'
        Assert-Equal (& $ask (New-SignIn $kim)).StatusCode 403; Assert-Equal (& $ask @{}).StatusCode 401
    }
    It 'shows the week as numbers only, and no share or time of fewer than 3 computers' {
        $day = { param($d) [DateTime]::UtcNow.AddDays(-$d).ToString('yyyy-MM-ddTHH:mm:ssZ') }; $fin = { param($i, $d, $tag, $rough) New-Setup $i @{ State = 'completed'; GroupTag = $tag; User = "who$i@contoso.example"; StartedUtc = [DateTime]::UtcNow.AddDays(-$d).AddMinutes(-40).ToString('yyyy-MM-ddTHH:mm:ssZ'); SetupUtc = ''; FirstSeenUtc = [DateTime]::UtcNow.AddDays(-$d).AddMinutes(-40).ToString('yyyy-MM-ddTHH:mm:ssZ'); CompletedUtc = (& $day $d); EndedUtc = (& $day $d); BeganUtc = [DateTime]::UtcNow.AddDays(-$d).AddMinutes(-40).ToString('yyyy-MM-ddTHH:mm:ssZ'); LastSeenUtc = (& $day $d) } }
        Reset-All; Set-Rows @((& $fin 'A1' 0 'Austin'), (& $fin 'A2' 0 'Austin'), (& $fin 'A3' 2 'Austin'), (& $fin 'L1' 1 'Lyon'), (New-Setup 'P1')); $c = Add-Tv; Set-Look @{ view = 't:week'; label = 'names' }; [void](Send-Admin2 WallTvPeople @{ id = (Get-Tv1).id; on = $true }); $b = Get-Data $c; $a = $b.Json
        Assert-True ($b.Body -notmatch 'computers|SN[ALP]|PC-|who') $b.Body; Assert-Equal "$($a.screens[0].layout) $($a.sets.kind)" 'two week days'; $n = $a.sets[0].numbers; Assert-Equal "$($n.finished) $($n.fine) $($n.all) $($n.from)" '4 4 4 4'; Assert-Equal @($a.sets[1].days).Count 7; Assert-Equal "$(($a.sets[1].days.n | Measure-Object -Sum).Sum)" '4'
        Set-Look @{ site = 'Lyon' }; $n = (Get-Data $c).Json.sets[0].numbers; Assert-Equal "$($n.finished) $($n.fine) $($n.all) $($n.minutes) $($n.from)" '1 0 0 0 0' 'one computer: no time and no share'
    }
    # What Metrics keeps: four setups in Austin, one in Lyon, and a place of somebody at home.
    function Set-Metrics { param($Age = 0) $one = { param($site, $min, $answer, $issues, $f = 0) @{ day = 0; done = 1; problems = 0; site = $site; maker = 0; model = 0; min = $min; down = 100; up = 10; stages = @(5, 20, $null, 1, 1, $null); answer = $answer; issues = @($issues); apps = @(, @(0, 9.5, $f)) } }
        $m = @{ policy = $true; stages = @('Device setup', 'Apps', 'Account setup', 'Desktop', 'Checklist', 'Policy'); sites = @('Austin', 'Lyon', 'Lyon, France'); makers = @('Contoso'); models = @('Book 5'); apps = @('Big App'); issues = @('Policy declined', 'Big App did not install', 'Policy was not answered'); setups = @((& $one 0 30 'a' @() 1), (& $one 0 40 'd' @(0)), (& $one 0 50 'a' @(1)), (& $one 0 60 'n' @(2)), (& $one 1 99 'd' @(0)), (& $one 2 10 'a' @()), (& $one 2 10 'a' @()), (& $one 2 10 'a' @())) } | ConvertTo-Json -Depth 8 -Compress
        & $mod { param($t, $a) (Get-TdStore 'Metrics').Data = @{ FromUtc = [DateTime]::UtcNow.AddSeconds(-$a); Text = @{ 1 = $t; 7 = $t; 30 = $t }; Known = @{} }; $w = Get-TdStore 'Wall'; $w.Data = $null } $m $Age }
    function Set-Screen { param($Kind, [hashtable]$More = @{}) Set-Library @(@{ id = 'a1'; name = 'Mine'; rev = 1; live = @{ layout = 'four'; areas = @((@{ kind = $Kind } + $More), @{ kind = 'ready' }, @{ kind = 'counters' }, @{ kind = 'counters' }) } }) }
    function Get-Set1 { param($Cookie) & $mod { (Get-TdStore 'Wall').Data = $null }; $a = Get-Data $Cookie; Assert-Equal $a.StatusCode 200 $a.Body; $a.Json.sets[0] }
    It 'makes the numbers of Metrics into widgets: only totals, nothing of fewer than 3, no place and no answer to the policy among the problems' {
        Reset-All; $c = Add-Tv; Set-Screen 'times'; Set-Look @{ view = 's:a1'; names = $true }; $s = Get-Set1 $c; Assert-Equal "$($s.kind) $($s.wait) $($s.PSObject.Properties['rows'])" 'times True ' 'nothing there yet'
        $row = { param($k, $m = @{}) Set-Screen $k $m; Set-Metrics; $s = Get-Set1 $c; "$k=" + ((@($s.rows) | Where-Object { $_ } | ForEach-Object { "$($_.name):$($_.n)" }) -join '|') }
        Assert-Equal (& $row 'times') 'times=Apps:20|Device setup:5|Desktop:1|Checklist:1'.Replace('Apps:20|Device setup:5', 'Device setup:5|Apps:20'); Assert-Equal (& $row 'failed') 'failed=Big App:1'; Assert-Equal (& $row 'slow') 'slow=Big App:9.5'; Assert-Equal (& $row 'problems') 'problems=Big App did not install:1'; Assert-Equal (& $row 'models') 'models=Contoso Book 5:35'; Assert-Equal (& $row 'speed') 'speed=Austin:100'
        Assert-Equal (& $row 'models' @{ site = 'Lyon' }) 'models=' 'one computer'; Assert-Equal (& $row 'failed' @{ site = 'Nowhere' }) 'failed='
        Set-Screen 'typical' @{ period = 30; site = 'Austin' }; Set-Metrics; $s = Get-Set1 $c; Assert-Equal "$($s.numbers.minutes) $($s.numbers.from) $($s.period)" '45 4 30'; Assert-True ((Get-Data $c).Body -notmatch 'France')
    }
    It 'shows answers to the policy only where an admin allowed it for that display, and not for fewer than 3' {
        Reset-All; $c = Add-Tv; Set-Screen 'policy'; Set-Look @{ view = 's:a1' }; Set-Metrics; $s = Get-Set1 $c; Assert-Equal $s.kind 'counters'; Assert-True ((Get-Data $c).Body -notmatch 'accepted|policy')
        $t = Get-Tv1; foreach ($bad in 1, 'true') { Assert-Equal (Send-Admin2 WallTvChange @{ id = $t.id; rev = $t.rev; policy = $bad }).StatusCode 400 }
        Set-Look @{ policy = $true }; Assert-True ($script:AllLog -match 'AUDIT \S+ \S+ tv-change done, .*policy answers on'); Set-Metrics; $s = Get-Set1 $c; Assert-Equal "$($s.numbers.accepted) $($s.numbers.declined) $($s.numbers.open)" '5 2 1'
        Set-Screen 'policy' @{ site = 'Lyon' }; Set-Metrics; $s = Get-Set1 $c; Assert-Equal "$($s.few) $($s.PSObject.Properties['numbers'])" 'True ' 'one answer'
        # Off counts on another server at once, and without the list it is off.
        Set-Screen 'policy'; Set-Metrics; [void](Get-Set1 $c); & $mod { $script:Down = $true; (Get-TdStore 'Tvs').Data.ReadyUtc = [DateTime]::UtcNow.AddSeconds(-5) }; $b = Get-Data $c; & $mod { $script:Down = $false }; Assert-True ($b.Body -notmatch 'accepted') $b.Body
    }
    It 'counts from the list in memory, without a name of anybody' {
        $now = '{"doing":[{"name":"Big App","what":"installing"},{"name":"Small App","what":"waiting"}],"scripts":{"done":2,"total":3}}'.Replace('"scripts"', '"more":0,"wrong":[],"scripts"'); $about = '{"email":"who@contoso.example","windows":"Windows 11 Pro 25H2","build":"26200.1"}'
        Reset-All; Set-Rows @((1..3 | ForEach-Object { New-Setup "P$_" @{ NowJson = $now; AboutJson = $about; User = "who$_@contoso.example" } }) + (1..2 | ForEach-Object { New-Setup "R$_" @{ GroupTag = 'Lyon'; ChecksJson = '[{"id":"a","name":"A","required":true,"setup":true,"status":"ok"}]' } })); $c = Add-Tv; Set-Look @{ names = $true; view = 't:list' }
        $one = { param($k, $m = @{}) Set-Screen $k $m; Set-Look @{ view = 's:a1' }; $s = Get-Set1 $c; $b = (Get-Data $c).Body; Assert-True ($b -notmatch 'who|contoso') $b; $s }
        Assert-Equal "$((& $one 'installing').rows | ForEach-Object { "$($_.name):$($_.n)" })" 'Big App:3'; $s = & $one 'scripts'; Assert-Equal "$($s.numbers.done) $($s.numbers.all)" '6 9'; Assert-Equal "$((& $one 'windows').rows | ForEach-Object { "$($_.name):$($_.n)" })" 'Windows 11 Pro 25H2:3'; Assert-Equal "$((& $one 'sites').rows.name)" 'Austin' 'Lyon has two'
        Assert-Equal "$((& $one 'steps').rows | ForEach-Object { $_.n } | Measure-Object -Sum | ForEach-Object Sum)" '3'; Assert-Equal (& $one 'prepared').numbers.waiting 2; Assert-Equal (& $one 'pattern').text ''; Assert-Equal @((& $one 'progress').computers).Count 3
        # Names of sites are not allowed there: no widget that names them.
        Set-Look @{ names = $false }; Assert-Equal (& $one 'sites').kind 'counters'; Assert-Equal (& $one 'speed').kind 'counters'
    }
    It 'says the same trouble in one sentence' {
        Assert-Equal (& $mod { Get-TdSignPattern @{ what = 'failed'; at = 'Apps'; count = 4; hours = 2; site = 'Austin'; atSite = 3 } }) '4 computers failed at the step Apps in the last 2 hours, 3 of them in Austin.'; Assert-Equal (& $mod { Get-TdSignPattern @{ what = 'quiet'; at = ''; count = 3; hours = 2; site = ''; atSite = 0 } }) '3 computers stopped reporting in the last 2 hours.'; Assert-Equal (& $mod { Get-TdSignPattern @{ what = 'failed'; at = 'pre'; count = 3; hours = 2; site = 'Lyon'; atSite = 3 } }) '3 computers failed during pre-provisioning in the last 2 hours, all in Lyon.'
    }
    It 'names no site in that sentence on a display that may not name sites' {
        Reset-All; & $mixed; $c = Add-Tv; Set-Screen 'pattern' @{ site = 'Austin' }; Set-Look @{ view = 's:a1'; names = $true }
        & $mod { $script:RealPattern = ${function:Get-TdWallPattern}; function script:Get-TdWallPattern { param($Line, $Now) $at = @($Line | Where-Object { $_.Site }).Count -gt 0; [ordered]@{ what = 'failed'; at = 'Apps'; count = 3; hours = 2; site = $(if ($at) { 'Austin' } else { '' }); atSite = $(if ($at) { 3 } else { 0 }) } } }
        try { Assert-Equal (Get-Set1 $c).text '3 computers failed at the step Apps in the last 2 hours, all in Austin.'; Set-Look @{ names = $false }; Assert-Equal (Get-Set1 $c).text '3 computers failed at the step Apps in the last 2 hours.'; Assert-True ((Get-Data $c).Body -notmatch 'Austin') }
        finally { & $mod { Set-Item function:script:Get-TdWallPattern $script:RealPattern } }
    }
    It 'never says how long people took to answer the policy, and sends no name with a sign of an account or of HTML' {
        Reset-All; $c = Add-Tv; Set-Look @{ names = $true }; $three = { param($t) $t.Replace('"stages":[5,20,null,1,1,null]', '"stages":[5,20,null,1,1,7]').Replace('Big App', 'pat@contoso.example tool') }
        foreach ($k in 'times', 'slow', 'failed') {
            Set-Screen $k; Set-Look @{ view = 's:a1' }; Set-Metrics; & $mod { param($f) $d = (Get-TdStore 'Metrics').Data; foreach ($x in 1, 7, 30) { $d.Text[$x] = & $f $d.Text[$x] } } $three
            $s = Get-Set1 $c; Assert-True ((Get-Data $c).Body -notmatch 'contoso|Policy') $k; Assert-Equal @($s.rows | Where-Object { $_ }).Count $(if ($k -eq 'times') { 4 } else { 0 }) $k
        }
    }
    It 'has new numbers of Metrics made for a display at most every half hour, and only when it shows some' {
        Reset-All; $c = Add-Tv; Set-Screen 'failed'; Set-Look @{ view = 's:a1' }; $h = @{ cookie = $c }; $more = { [void](Get-Set1 $c); "$((Get-Data $c).Json.PSObject.Properties['more'].Value)" }
        foreach ($x in @(60, ''), @(1700, ''), @(1900, 'True')) { Set-Metrics $x[0]; Assert-Equal (& $more) $x[1] "$($x[0])" }
        & $mod { $script:Made = 0; $script:RealInit = ${function:Initialize-TdMetrics}; function script:Initialize-TdMetrics { param([double]$Seconds) $script:Made++; $script:MadeFor = $Seconds; $true } }
        try { Assert-Equal (Invoke-Function TvData $h '' @{ ready = '1' }).Body '{"ready":true}'; Assert-Equal (& $mod { "$Made $MadeFor" }) '1 1800'; Assert-Equal (Invoke-Function TvData @{} '' @{ ready = '1' }).StatusCode 401; Set-Look @{ view = 't:week' }; Assert-Equal (Invoke-Function TvData $h '' @{ ready = '1' }).Body '{"ready":false}'; Assert-Equal (& $mod { $script:Made }) 1 }
        finally { & $mod { Set-Item function:script:Initialize-TdMetrics $script:RealInit } }
    }
    It 'shows a message as plain text, in an area and at the bottom, and never more than 200 characters' {
        Reset-All; $c = Add-Tv; $long = 'x' * 500; Set-Library @(@{ id = 'a1'; name = 'M'; rev = 1; live = @{ layout = 'two'; areas = @(@{ kind = 'message'; text = "Hello `n <b>you</b>" }, @{ kind = 'message'; text = $long }); strip = 'Door 4' } }); Set-Look @{ view = 's:a1' }; $a = (Get-Data $c).Json
        Assert-Equal $a.sets[0].text 'Hello <b>you</b>'; Assert-True ($a.sets[1].text.Length -le 200); Assert-Equal $a.sets[$a.screens[0].strip].text 'Door 4'; Assert-Equal "$($a.screens[0].areas.kind)" 'message message'
    }
    It 'goes on without a damaged library: the page lists and changes displays, and those that need it have the counters' {
        foreach ($bad in '{"screens": [', '"x"', '') {
            Reset-All; & $mixed; $c = Add-Tv 'A' '' $true 'names'; $d = Add-Tv 'B' '' $true 'names'; $g = (Send-Library @{ kind = 'group'; do = 'save'; name = 'G'; view = 't:list' }).Json.id; Set-Look @{ group = $g } 1; Set-File $library $bad; Clear-Memory
            $l = Invoke-Function WallTvList (New-SignIn); Assert-Equal $l.StatusCode 200 $l.Body; Assert-Equal "$($l.Json.tvs.name) $($l.Json.library.damaged) $(@($l.Json.library.templates).Count -ge 3)" 'A B True True' $bad
            $a = Get-Data $d; Assert-Equal $a.StatusCode 200 $a.Body; Assert-True ($a.Body -notmatch 'computers|PC-'); Assert-True ((Get-Data $c).Body -match 'computers') 'one that does not need it'
            Assert-Equal (Send-Library @{ kind = 'group'; do = 'save'; name = 'H'; view = 't:list' }).StatusCode 409; Assert-Equal (Get-File $library) $bad 'nothing is saved over it'; Set-Look @{ group = '' } 1; Assert-True ((Get-Data $d).Body -match 'computers') 'out of the group'; Set-Look @{ site = '' }; Assert-Equal (Send-Admin2 WallTvRemove @{ id = $l.Json.tvs[1].id }).StatusCode 200
        }
        Assert-True ((Get-Content "$root\LiveView\WallTvs\index.html" -Raw).Contains('The library cannot be read'))
    }
    It 'takes a bad version number for 0' {
        Reset-All; [void](Add-Tv); foreach ($bad in 'abc', -4, 99999999999, 1.5, @{}) { Set-Library @() @(@{ id = 'p1'; name = 'P'; rev = $bad; live = @{ items = @(@{ view = 't:list'; seconds = 20 }) } }) @(@{ id = 'g1'; name = 'G'; rev = $bad; view = 't:list' }); $l = Invoke-Function WallTvList (New-SignIn); Assert-Equal "$($l.StatusCode) $($l.Json.library.playlists[0].rev) $($l.Json.library.groups[0].rev)" '200 0 0' "$bad" }
        Assert-Equal (Send-Library @{ kind = 'playlist'; do = 'rename'; id = 'p1'; rev = 0; name = 'Q' }).StatusCode 200; Assert-Equal (Invoke-Function WallTvList (New-SignIn)).Json.library.playlists[0].rev 1
    }
    It 'shows the counters when its group is gone, and not what it had before' {
        Reset-All; & $mixed; $c = Add-Tv; Set-Library @() @() @(@{ id = 'g1'; name = 'G'; rev = 1; view = 't:numbers' }); Set-Look @{ view = 't:list'; label = 'names'; group = 'g1' }; Assert-True ((Get-Data $c).Body -notmatch 'computers'); Set-Library; $b = Get-Data $c; Assert-Equal $b.StatusCode 200; Assert-True ($b.Body -notmatch 'computers|PC-') $b.Body
        Set-Look @{ group = '' }; Assert-True ((Get-Data $c).Body -match 'computers') 'until an admin takes it out of the group'
    }
    It 'takes the site of a widget only when a computer has it' {
        Reset-All; & $mixed; $c = Add-Tv; $put = { param($s) Set-Library @(@{ id = 'a1'; name = 'x'; rev = 1; live = @{ layout = 'two'; areas = @(@{ kind = 'attention'; site = $s }, @{ kind = 'counters'; site = $s }) } }) }; & $put 'Made-up words'; Set-Look @{ view = 's:a1' }; $a = Get-Data $c; Assert-True ($a.Body -notmatch 'Made-up|\\u0000') $a.Body; Assert-Equal "$($a.Json.sets[0].count) $($a.Json.sets[1].inProgress) $($a.Json.sets[0].site)" '0 0 ' 'and not all sites instead'
        & $put 'lyon'; Assert-Equal (Get-Data $c).Json.sets[1].site 'Lyon'
    }
    It 'never takes one site for another, whatever signs are in a tag' {
        Reset-All; Set-Rows @((1..3 | ForEach-Object { New-Setup "A$_" @{ GroupTag = 'a' } }) + (1..4 | ForEach-Object { New-Setup "B$_" @{ GroupTag = 'a|counters' } })); $c = Add-Tv
        $ask = { param($s) Set-Library @(@{ id = 'a1'; name = 'x'; rev = 1; live = @{ layout = 'two'; areas = @(@{ kind = 'counters'; site = $s[0] }, @{ kind = 'counters'; site = $s[1] }) } }); Set-Look @{ view = 's:a1' }; $a = Get-Data $c; Assert-Equal $a.StatusCode 200 $a.Body; "$($a.Json.sets.site) $($a.Json.sets.inProgress)" }
        Assert-Equal (& $ask @('a', 'a|counters')) 'a a|counters 3 4'; Assert-Equal (& $ask @('a|counters', 'a')) 'a|counters a 4 3'
    }
    It 'gives names of people only on a display where an admin turned them on, in every widget' {
        Reset-All; & $mixed; $c = Add-Tv; Set-Look @{ view = 't:site' }; Assert-True ((Get-Data $c).Body -notmatch 'bad1'); Assert-Equal (Send-Admin2 WallTvPeople @{ id = (Get-Tv1).id; on = $true }).StatusCode 200; $b = (Get-Data $c).Body; Assert-True ($b -match '"person":"bad1"' -and $b -notmatch 'person1|contoso') $b
        Set-Look @{ label = '' }; Assert-Equal (Get-Tv1).people $false 'no computers, so the permission goes too'; Set-Look @{ label = 'serials' }; Assert-True ((Get-Data $c).Body -notmatch 'person') 'and does not come back by itself'
    }
    It 'becomes the counters alone for everything that is not known or gone' {
        $i = '0' * 32; $one = { param($live) @{ id = $i; name = 'x'; rev = 1; live = $live } }
        foreach ($x in @('t:week9', @()), @("s:$i", @()), @('p:x', @()), @('everything', @()), @('', @()), @("s:$i", @((& $one $null))), @("s:$i", @((& $one 'x'))), @("s:$i", @((& $one @{ layout = 'nine'; areas = @(@{ kind = 'list' }) }))), @("s:$i", @((& $one @{ layout = 'one'; areas = @(@{ kind = 'people' }) }))), @("s:$i", @((& $one @{ layout = 'four'; areas = @(@{ kind = 'list' }) }))), @("s:$i", @((& $one @{ layout = 'two'; areas = 'list' })))) {
            Reset-All; & $mixed; $c = Add-Tv; Set-Library $x[1]; Edit-Tvs { param($j) $j.tvs[0].view = $x[0]; $j.tvs[0].label = 'names' }; $a = Get-Data $c; Assert-Equal $a.StatusCode 200 "$($x[0])"; Assert-True ($a.Body -notmatch 'computers|SN|PC-|screens') "$($x[0]) $($a.Body)"; Assert-Equal $a.Json.inProgress 4
        }
        # One widget that is not known does not take the others away, and shows no more than counters itself.
        Reset-All; & $mixed; $c = Add-Tv; Set-Library @((& $one @{ layout = 'two'; areas = @(@{ kind = 'ready' }, @{ kind = 'secret'; text = 'PRIVATE' }); strip = @{ kind = 'message'; text = 'PRIVATE' } })); Edit-Tvs { param($j) $j.tvs[0].view = "s:$i" }; $a = Get-Data $c; Assert-Equal "$($a.Json.screens[0].areas.kind)" 'ready counters'; Assert-True ($a.Body -notmatch 'PRIVATE|secret') $a.Body
        foreach ($l in 'people', 'NAMES', $true, 1) { Edit-Tvs { param($j) $j.tvs[0].label = $l }; Assert-True ((Get-Data $c).Body -notmatch 'computers') "$l" }
    }
    It 'narrows to a site and never widens' {
        $i = '0' * 32; $s = @(@{ id = $i; name = 'x'; rev = 1; live = @{ layout = 'two'; areas = @(@{ kind = 'list'; site = 'Lyon' }, @{ kind = 'attention' }) } })
        Reset-All; & $mixed; $c = Add-Tv 'All' '' $true 'serials'; Set-Library $s; Edit-Tvs { param($j) $j.tvs[0].view = "s:$i"; $j.tvs[0].label = 'serials' }; $a = (Get-Data $c).Json; Assert-Equal "$($a.sets[0].site) $($a.sets[0].computers.name)" 'Lyon SNL1'
        Edit-Tvs { param($j) $j.tvs[0].names = $false }; $b = (Get-Data $c).Body; Assert-True ($b -notmatch 'Lyon' -and $b -match 'SNL1') 'a display without names of sites names none'
        Edit-Tvs { param($j) $j.tvs[0].site = 'Austin' }; $b = (Get-Data $c).Body; Assert-True ($b -notmatch 'Lyon|SNL1' -and $b -match 'SNP1') 'the site of the display wins'
    }
    It 'takes turns, and a playlist inside a playlist is not followed' {
        $i = '0' * 32; $j2 = '1' * 32; Reset-All; & $mixed; $c = Add-Tv 'All' '' $true 'serials'
        Set-Library @() @(@{ id = $i; name = 'x'; rev = 1; draft = @{ items = @(@{ view = 't:list'; seconds = 99 }) }; live = @{ items = @(@{ view = 't:numbers'; seconds = 20 }, @{ view = 't:site'; seconds = 99999 }, @{ view = "p:$j2"; seconds = 'x' }, 'x') } }, @{ id = $j2; name = 'y'; rev = 1; live = @{ items = @(@{ view = 't:list'; seconds = 30 }) } }); Edit-Tvs { param($j) $j.tvs[0].view = "p:$i"; $j.tvs[0].label = 'serials' }
        $a = (Get-Data $c).Json; Assert-Equal (($a.screens | ForEach-Object { "$($_.seconds) $($_.layout) $($_.areas.kind)" }) -join ', ') '20 one counters, 600 two ready attention, 10 one counters'; Assert-Equal $a.sets.Count 3 'the same widget is sent once'; Assert-True ((Get-Data $c).Body -notmatch 'SNP') 'nothing of a draft'
    }
    It 'says the look of light or dark, and nothing else there' { Reset-All; $c = Add-Tv; Set-Look @{ theme = 'dark' }; $a = Get-Data $c; Assert-Equal $a.Json.theme 'dark'; Edit-Tvs { param($j) $j.tvs[0].theme = 'PRIVATE"' }; Assert-True ((Get-Data $c).Body -notmatch 'theme') }
    It 'goes back to an older version with the strictest thing, and keeps the library' {
        Reset-All; $c = Add-Tv; $show = { ((Get-File $tvs) | ConvertFrom-Json).tvs[0].show }; Set-Look @{ view = 't:list'; label = 'serials' }; Assert-Equal (& $show) 'serials'
        $g = (Send-Library @{ kind = 'group'; do = 'save'; name = 'G'; view = 't:list' }).Json.id; foreach ($x in @{ view = 't:site' }, @{ view = 't:list'; label = '' }, @{ label = 'names'; group = $g }) { Set-Look $x; Assert-Equal (& $show) 'counts' "$($x.Keys)" }
        Assert-True (-not ((Get-File $tvs) | ConvertFrom-Json).PSObject.Properties['groups']) 'in a file of its own, because the older one writes only what it knows'
    }
    It 'says it cannot be read when storage does not answer for the library, and does not need it for a template' {
        Reset-All; $c = Add-Tv; $down = { param($v) Clear-Memory; [void](Get-Data $c); & $mod { param($on) (Get-TdStore 'Library').Data = $null; $script:Down = $on } $true; $n = (Get-Data $c).StatusCode; & $mod { $script:Down = $false }; $n }; Assert-Equal (& $down) 200; Edit-Tvs { param($j) $j.tvs[0].view = 'p:1' }; Assert-Equal (& $down) 503
    }
}
Describe 'Changing a display' {
    It 'changes what was sent and nothing else, with one line in the log' {
        Reset-All; $c = Add-Tv; $t = Get-Tv1; $a = Send-Admin2 WallTvChange @{ id = $t.id; rev = 0; name = 'Hall'; site = 'lyon' }; Assert-Equal $a.StatusCode 200 $a.Body; Assert-True ($script:Log -match "AUDIT \S+ $sam tv-change done, TV `"Hall`" $($t.id) changed: name, site") $script:Log
        Clear-Memory; $n = Get-Tv1; Assert-Equal "$($n.name) $($n.site) $($n.rev) $($n.view) $($n.label) $($n.show) $($n.names)" 'Hall Lyon 1 t:list names names True'; Assert-Equal (Get-Data $c).Json.site 'Lyon'
        Set-Look @{ view = 't:site'; label = '' }; Assert-True ($script:AllLog -match 'changed: view, label, computers: none, shows t:site')
    }
    It 'refuses when somebody else was first' { Reset-All; [void](Add-Tv); Set-Look @{ name = 'A' }; $t = Get-Tv1; foreach ($r in 0, 2, '1', $null, $true) { $a = Send-Admin2 WallTvChange @{ id = $t.id; rev = $r; name = 'B' }; Assert-Equal $a.StatusCode 409 "$r" }; Assert-Equal (Get-Tv1).name 'A'; Assert-True ($script:AllLog -match 'tv-change refused, somebody else was first') }
    It 'takes only what it knows' {
        Reset-All; [void](Add-Tv); [void](Add-Tv 'Two'); $t = Get-Tv1; $was = Get-File $tvs
        foreach ($bad in @{}, @{ name = '' }, @{ name = 'two' }, @{ site = 'Nowhere' }, @{ site = 'pat@contoso.example' }, @{ view = 't:x' }, @{ view = 'p:1' }, @{ view = 1 }, @{ label = 'people' }, @{ label = $true }, @{ theme = 'red' }, @{ group = '1' }, @{ names = 'yes' }, @{ people = $true }) { Assert-Equal (Send-Admin2 WallTvChange (@{ id = $t.id; rev = 0 } + $bad)).StatusCode 400 ($bad | ConvertTo-Json -Compress) }
        Assert-Equal (Get-File $tvs) $was; Assert-Equal (Send-Admin2 WallTvChange @{ id = 'x'; rev = 0; name = 'B' }).StatusCode 404
    }
    It 'keeps the totals of an old TV until somebody chooses' { Reset-All; $c = Add-Tv; Set-Old; Set-Look @{ name = 'Hall' }; Assert-Equal (Get-Tv1).show 'totals'; Assert-True ((Get-Data $c).Body -notmatch 'computers'); Set-Look @{ view = 't:list' }; Assert-True ((Get-Data $c).Body -notmatch 'computers') 'a screen alone brings no computers'; Set-Look @{ label = 'serials' }; Assert-True ((Get-Data $c).Body -match 'computers') }
    It 'goes with a code to the TV' { Reset-All; $a = Send-Admin2 WallTvAdd @{ name = 'A'; view = 't:site'; label = 'serials'; theme = 'dark' }; Assert-Equal $a.StatusCode 200 $a.Body; Assert-True ($script:Log -match 'shows t:site, computers: serials, access') $script:Log; $c = Get-Cookie (Send-Code $a.Json.code); $t = Get-Tv1; Assert-Equal "$($t.view) $($t.label) $($t.theme) $($t.show) $($t.people)" 't:site serials dark counts False'; Assert-Equal (Get-Data $c).Json.screens[0].layout 'two'; Assert-Equal (Send-Admin2 WallTvAdd @{ name = 'B'; view = 'p:1' }).StatusCode 400 }
}
Describe 'Playlists and groups' {
    function New-Playlist { param($Name = 'Day', $Items = @(@{ view = 't:numbers'; seconds = 20 }, @{ view = 't:site'; seconds = 30 }), [switch]$Draft) $a = Send-Library @{ kind = 'playlist'; do = 'save'; name = $Name; items = $Items }; Assert-Equal $a.StatusCode 200 $a.Body; if (-not $Draft) { $b = Send-Library @{ kind = 'playlist'; do = 'publish'; id = $a.Json.id; rev = 1 }; Assert-Equal $b.StatusCode 200 $b.Body }; $a.Json.id }
    function Get-Pl { param($Id) (Invoke-Function WallTvList (New-SignIn)).Json.library.playlists | Where-Object id -eq $Id }
    It 'reaches a TV only when it is published' {
        Reset-All; $id = New-Playlist -Draft; Assert-Equal (Send-Admin2 WallTvAdd @{ name = 'A'; view = "p:$id" }).StatusCode 400 'not before it is published'; Assert-Equal (Send-Library @{ kind = 'playlist'; do = 'publish'; id = $id; rev = 1 }).StatusCode 200
        $c = Add-Tv; Set-Look @{ view = "p:$id" }; Assert-Equal (Get-Data $c).Json.screens.Count 2; $a = Send-Library @{ kind = 'playlist'; do = 'save'; id = $id; rev = 2; items = @(@{ view = 't:list'; seconds = 15 }) }; Assert-Equal $a.StatusCode 200 $a.Body; Clear-Memory; Assert-Equal (Get-Data $c).Json.screens.Count 2 'still the one before'
        $a = Send-Library @{ kind = 'playlist'; do = 'publish'; id = $id; rev = 3 }; Assert-True ($script:Log -match "AUDIT \S+ $sam signage done, playlist `"Day`" $id published to 1 displays") $script:Log; Assert-True ((Get-Data $c).Body -match 'computers'); Assert-Equal (Get-Pl $id).draft $null
    }
    It 'stays a draft in a copy, and what was published stays published' {
        Reset-All; $id = New-Playlist; $new = @(@{ view = 't:list'; seconds = 40 }); Assert-Equal (Send-Library @{ kind = 'playlist'; do = 'save'; id = $id; rev = 2; items = $new }).StatusCode 200; $a = Send-Library @{ kind = 'playlist'; do = 'clone'; id = $id; name = 'Copy' }; Assert-Equal $a.StatusCode 200 $a.Body
        $p = $a.Json.library.playlists | Where-Object id -eq $a.Json.id; Assert-Equal "$($p.live.items.view) | $($p.draft.items.view)" 't:numbers t:site | t:list'; $d = New-Playlist 'Never' -Draft; $a = Send-Library @{ kind = 'playlist'; do = 'clone'; id = $d; name = 'Copy 2' }; $p = $a.Json.library.playlists | Where-Object id -eq $a.Json.id; Assert-True ($null -eq $p.live -and $p.draft) 'never published'
    }
    It 'can take a draft back, and knows when nothing is different' { Reset-All; $id = New-Playlist; foreach ($x in 40, 30) { Assert-Equal (Send-Library @{ kind = 'playlist'; do = 'save'; id = $id; rev = (Get-Pl $id).rev; items = @(@{ view = 't:numbers'; seconds = 20 }, @{ view = 't:site'; seconds = $x }) }).StatusCode 200; Assert-Equal ([bool](Get-Pl $id).draft) ($x -eq 40) "$x" }; $n = New-Playlist 'New' -Draft; Assert-Equal (Send-Library @{ kind = 'playlist'; do = 'discard'; id = $n; rev = 1 }).StatusCode 400 }
    It 'refuses when somebody else was first, also at the same moment' {
        Reset-All; $id = New-Playlist; $a = Send-Library @{ kind = 'playlist'; do = 'rename'; id = $id; rev = 1; name = 'X' }; Assert-Equal $a.StatusCode 409; Assert-True ($a.Body -match 'Somebody else changed'); $other = (Get-File $library).Replace('"rev":2', '"rev":3'); & $mod { param($t) $script:LibRace = $t } $other; Assert-Equal (Send-Library @{ kind = 'playlist'; do = 'rename'; id = $id; rev = 2; name = 'X' }).StatusCode 409; Assert-Equal (Get-Pl $id).name 'Day'
    }
    It 'has limits, and takes no playlist in a playlist' {
        Reset-All; $id = New-Playlist; $i = @{ view = 't:list'; seconds = 20 }; foreach ($bad in @(, (@($i) * 11)), @(, @(@{ view = "p:$id"; seconds = 20 })), @(, @(@{ view = 't:list'; seconds = 5 })), @(, @(@{ view = 't:list'; seconds = 601 })), @(, @(@{ view = 't:list'; seconds = '20' })), @(, @('x')), 'x', $null) { Assert-Equal (Send-Library @{ kind = 'playlist'; do = 'save'; name = 'B'; items = $(if ($bad -is [array]) { , $bad[0] } else { $bad }) }).StatusCode 400 "$bad" }
        foreach ($bad in @{ kind = 'screen' }, @{ kind = 'group'; do = 'publish' }, @{ do = 'x' }, @{ do = 'SAVE' }) { Assert-Equal (Send-Library (@{ kind = 'playlist'; do = 'save'; name = 'B'; items = @($i) } + @{} | ForEach-Object { $h = $_; foreach ($k in $bad.Keys) { $h[$k] = $bad[$k] }; $h })).StatusCode 400 ($bad | ConvertTo-Json -Compress) }
        Assert-Equal (Send-Library @{ kind = 'playlist'; do = 'save'; name = 'day'; items = @($i) }).StatusCode 400 'the name is taken'; 2..20 | ForEach-Object { [void](New-Playlist "P$_" -Draft) }; $a = Send-Library @{ kind = 'playlist'; do = 'save'; name = 'P21'; items = @($i) }; Assert-Equal $a.StatusCode 400; Assert-True ($a.Body -match '20 at most')
        Assert-Equal (Send-Library @{ kind = 'playlist'; do = 'rename'; id = $id; rev = 2; name = "Two`r`nAUDIT `"x`"" }).StatusCode 200; Assert-Equal @($script:Log -split "`n").Count 1 $script:Log
    }
    It 'makes a copy that is ready to use' { Reset-All; $id = New-Playlist; $a = Send-Library @{ kind = 'playlist'; do = 'clone'; id = $id; name = 'Day 2' }; Assert-Equal $a.StatusCode 200 $a.Body; $p = Get-Pl $a.Json.id; Assert-Equal "$($p.name) $($p.live.items.Count) $([bool]$p.draft)" 'Day 2 2 False'; Assert-True ($a.Json.id -ne $id) }
    It 'never leaves a TV without something: what is in use can only be replaced' {
        Reset-All; $id = New-Playlist; $c = Add-Tv; Set-Look @{ view = "p:$id"; label = 'serials' }; $g = (Send-Library @{ kind = 'group'; do = 'save'; name = 'Austin'; view = "p:$id" }).Json.id; $code = (Send-Admin2 WallTvAdd @{ name = 'Waits'; view = "p:$id" }).Json.code
        $a = Send-Library @{ kind = 'playlist'; do = 'delete'; id = $id; rev = 2 }; Assert-Equal $a.StatusCode 409; Assert-Equal "$($a.Json.inUse.displays) $($a.Json.inUse.groups)" 'Front desk Waits Austin'; Assert-Equal (Get-Data $c).Json.screens.Count 2; foreach ($bad in "p:$id", 'p:x', 'x', 1) { Assert-Equal (Send-Library @{ kind = 'playlist'; do = 'delete'; id = $id; rev = 2; instead = $bad }).StatusCode 400 "$bad" }
        $a = Send-Library @{ kind = 'playlist'; do = 'delete'; id = $id; rev = 2; instead = 't:list' }; Assert-Equal $a.StatusCode 200 $a.Body; Assert-True ($script:Log -match 'deleted, t:list instead, 2 displays changed') $script:Log; Assert-Equal "$((Get-Tv1).view) $((Get-Tv1).label) $($a.Json.library.groups[0].view) $($a.Json.library.playlists.Count)" 't:list serials t:list 0'; Clear-Memory; Assert-True ((Get-Data $c).Body -match 'computers'); Assert-Equal (Send-Code $code).StatusCode 200
    }
    It 'gives a whole group the same, and changes nothing of what each one may show' {
        Reset-All; $a1 = Add-Tv 'One' '' $true 'serials'; $a2 = Add-Tv 'Two' 'Lyon' $true 'counts'; $g = (Send-Library @{ kind = 'group'; do = 'save'; name = 'All'; view = 't:numbers' }).Json.id; Set-Look @{ group = $g } 0; Set-Look @{ group = $g } 1; Assert-True ((Get-Data $a1).Body -notmatch 'computers')
        Assert-Equal (Send-Library @{ kind = 'group'; do = 'save'; id = $g; rev = 1; name = 'All'; view = 't:list' }).StatusCode 200; Clear-Memory; Assert-True ((Get-Data $a1).Body -match 'computers'); $b = Get-Data $a2; Assert-True ($b.Body -notmatch 'computers'); Assert-Equal $b.Json.site 'Lyon'
        Assert-Equal (Send-Library @{ kind = 'group'; do = 'delete'; id = $g; rev = 2 }).StatusCode 200; Clear-Memory; Assert-Equal "$((Get-Tv1).view) [$((Get-Tv1).group)]" 't:list []' 'they keep what the group showed'
    }
}
Describe 'The plan for Azure' {
    $plan = Get-Content "$root\Azure\azuredeploy.json" -Raw | ConvertFrom-Json -Depth 60; $auth = ($plan.resources | Where-Object { "$($_.properties.globalValidation)" }).properties
    It 'opens exactly three addresses, and everything else asks for a sign-in' {
        Assert-Equal @($plan.resources | Where-Object { "$($_.properties.globalValidation)" }).Count 1; Assert-Equal $auth.platform.enabled $true; Assert-Equal $auth.globalValidation.requireAuthentication $true; Assert-Equal $auth.globalValidation.unauthenticatedClientAction 'RedirectToLoginPage'
        Assert-Equal $auth.globalValidation.excludedPaths "[if(parameters('wallTv'), variables('openPaths'), createArray())]"; Assert-Equal ($plan.variables.openPaths -join ' ') '/tv /tv-code /tv-data'
        $routes = @{}; foreach ($d in Get-ChildItem "$root\LiveView\*\function.json") { $routes[$d.Directory.Name] = '/' + (Get-Content $d.FullName -Raw | ConvertFrom-Json).bindings[0].route }
        Assert-Equal (($routes.Values | Where-Object { $_ -in $plan.variables.openPaths } | Sort-Object) -join ' ') '/tv /tv-code /tv-data'; Assert-True ($routes.Count -ge 25) "$($routes.Count)"
        # Microsoft does not say if a path is compared whole, by its beginning, or with a star. So nothing else may even begin with one of them, and none has a star.
        foreach ($n in $routes.Keys) { if ($n -notin 'Tv', 'TvCode', 'TvData') { Assert-True ($routes[$n] -notmatch '(?i)/tv') "$n would be open too" } }; foreach ($p in $plan.variables.openPaths) { Assert-True ($p -cmatch '\A/[a-z-]+\z') $p }
        foreach ($x in @('Tv', 'get'), @('TvCode', 'post'), @('TvData', 'get'), @('WallTvs', 'get'), @('WallTvList', 'get'), @('WallTvAdd', 'post'), @('WallTvRemove', 'post'), @('WallTvExtend', 'post'), @('WallTvPeople', 'post'), @('WallTvChange', 'post'), @('WallLibrary', 'post')) { Assert-Equal "$((Get-Content "$root\LiveView\$($x[0])\function.json" -Raw | ConvertFrom-Json).bindings[0].methods)" $x[1] $x[0] }
    }
    It 'keeps the list in the account of the web app itself and gives no new right' {
        $box = @($plan.resources | Where-Object name -like '*touchdown-tv*'); Assert-Equal $box.Count 1; Assert-True ($box[0].name -match "variables\('liveStorage'\)"); Assert-Equal $box[0].properties.publicAccess 'None'
        Assert-True (($plan.resources | Where-Object type -like '*roleAssignments' | ConvertTo-Json -Depth 20) -notmatch 'touchdown-tv'); Assert-Equal ($plan.variables.commonSettings | Where-Object name -eq 'TOUCHDOWN_TV').value "[if(parameters('wallTv'), 'on', 'off')]"
    }
    It 'stays off once somebody turned it off' {
        . "$root\Azure\Touchdown.Deploy.ps1"; foreach ($c in @($false, @{}, $true), @($true, @{}, $false), @($true, @{ WallTv = $false }, $true), @($false, @{ WallTv = $true }, $false)) { $k = Select-TdDeploySetting -Now @{ timeZone = 'UTC'; wallTvOn = $c[0] } -Given $c[1]; Assert-Equal (-not $k.ContainsKey('wallTv')) $c[2] "$($c[0]) $($c[1].Values)"; if (-not $c[2]) { Assert-Equal $k.wallTv $true } }; Assert-Equal $plan.parameters.wallTv.defaultValue $false
    }
}
Describe 'The health check of the open pages' {
    . "$root\Azure\Touchdown.Health.ps1"; function Get-TdRawAnswer { param($Server, $Path) $v = if ($script:Say.Contains($Path)) { $script:Say[$Path] } else { 302 }; [pscustomobject]@{ Code = [Math]::Abs($v); Own = $v -lt 0 } }          # below zero: our own code gave that answer
    It 'asks every address there is, in every way it takes' {
        $want = foreach ($f in Get-ChildItem "$root\LiveView\*\function.json") { $b = (Get-Content $f -Raw | ConvertFrom-Json).bindings[0]; foreach ($m in $b.methods) { "$m /$($b.route.TrimStart('/').Replace('{id}', 'x'))" } }; $want = $want | Where-Object { $_ -notin 'get /tv', 'get /tv-data', 'post /tv-code' }
        $script:Asks = @(); $real = ${function:Get-TdRawAnswer}; function Get-TdRawAnswer { param($Server, $Path, [switch]$Post) $script:Asks += "$(if ($Post) { 'post' } else { 'get' }) $Path"; [pscustomobject]@{ Code = $(if ($Path -eq '/tv') { 200 } elseif ($Path -eq '/tv-data') { 401 } else { 302 }); Own = $false } }
        Assert-Equal (Get-TdOpenHealth 'x' $true).Mark 'OK'; foreach ($w in $want) { Assert-True ($script:Asks -contains $w) $w }; foreach ($a in $script:Asks -like 'post *') { Assert-True ($want -contains $a) $a }
    }
    It 'takes our own 404 or 400 on a real address for open, and not on a path that does not exist' {
        foreach ($p in '/live', '/api/wall-tvs/extend', '/api/builder/publish', '/negotiate') { foreach ($n in 404, 400) { $script:Say = @{ '/tv' = 200; '/tv-data' = 401; $p = $n }; Assert-Equal (Get-TdOpenHealth 'x' $true).Mark 'FAIL' "$p $n" } }; foreach ($n in 404, 400) { $script:Say = @{ '/tv' = 200; '/tv-data' = 401; '/tv/..%2flive' = $n }; Assert-Equal (Get-TdOpenHealth 'x' $true).Mark 'OK' "$n" }
    }
    It 'changes nothing when an address is open, not even with the sign-in of an admin' {
        Reset-All; $c = Add-Tv; $was = Get-File $tvs; $n = (& $mod { $script:Tag }); $made = New-SignIn '99999999-9999-4999-8999-999999999999'
        foreach ($f in 'Negotiate', 'BuilderPublish', 'BuilderAccess', 'BuilderAlertSave', 'BuilderAlertTest', 'BuilderAlertRemove', 'BuilderReport', 'WallTvAdd', 'WallTvExtend', 'WallTvPeople', 'WallTvRemove', 'WallTvChange', 'WallLibrary') {
            Assert-Equal (Invoke-Function $f $made '').StatusCode 403 $f; if ($f -ne 'Negotiate') { Assert-Equal (Invoke-Function $f (New-SignIn) '').StatusCode 403 "$f, an admin, not our page"; $h = New-SignIn; foreach ($k in $page.Keys) { $h[$k] = $page[$k] }; Assert-Equal (Invoke-Function $f $h '').StatusCode 400 "$f, an admin on our page, nothing sent" }
        }
        Assert-Equal (& $mod { $script:Tag }) $n 'nothing was written'; Assert-Equal (Get-File $tvs) $was; Assert-Equal (& $mod { $script:Queue.Count }) 0
        $health = [IO.File]::ReadAllText("$root\Azure\Touchdown.Health.ps1"); Assert-True ($health -match 'Content-Length: 0'); Assert-True ($health -notmatch 'X-Touchdown|Origin: ')
    }
    It 'is fine when only /tv opens, and alarms when another page is reached without the sign-in' {
        $script:Say = @{ '/tv' = 200; '/tv-data' = -401 }; $f = Get-TdOpenHealth 'x' $true; Assert-Equal $f.Mark 'OK' $f.Text
        foreach ($p in '/board', '/live', '/wall', '/wall-data', '/wall-tvs', '/builder', '/settings', '/api/builder/access', '/api/wall-tvs', '/api/wall-tvs/extend', '/api/wall-tvs/people', '/api/wall-tvs/change', '/api/wall-library', '/tv/../live', '/tv/%2e%2e/live', '/live/data', '/live/older', '/metrics', '/record/x', '/tv-data/../live', '/tv-code/../live', '/tv-data/live', '/TV/../live') { foreach ($n in 200, 403, -401) { $script:Say = @{ '/tv' = 200; '/tv-data' = 401; $p = $n }; $f = Get-TdOpenHealth 'x' $true; Assert-Equal $f.Mark 'FAIL' "$p $n"; Assert-True $f.Text.Contains("$p (HTTP $([Math]::Abs($n)))") $f.Text } }
        $script:Say = @{ '/tv' = 200; '/tv-data' = 200 }; Assert-Equal (Get-TdOpenHealth 'x' $true).Mark 'FAIL'; $script:Say = @{}; Assert-Equal (Get-TdOpenHealth 'x' $true).Mark 'WARN'
        Assert-Equal (Get-TdOpenHealth 'x' $false).Mark 'OK'; $script:Say = @{ '/tv' = 200 }; Assert-Equal (Get-TdOpenHealth 'x' $false).Mark 'FAIL'; $script:Say = @{ '/tv' = 403 }; Assert-Throws { Get-TdOpenHealth 'x' $true } '*refuses this network*'
    }
}
Describe 'The pages for it' {
    $html = [IO.File]::ReadAllText("$root\LiveView\WallTvs\index.html"); $wall = [IO.File]::ReadAllText("$root\LiveView\Wall\index.html")
    It 'never put the code in an address, in storage or in the console' { Assert-True ($html -notmatch 'td\.keep|localStorage|sessionStorage|console\.\w|history\.|innerHTML'); Assert-True ($wall -match "td\.ask\('tv-code', \{ body: \{ code \} \}\)"); Assert-True ($wall -notmatch 'console\.|localStorage|td\.keep\([^)]*code') }
    It 'goes back to the code field and drops the numbers when a TV was removed' { Assert-True ($wall -match "TV && kind === 'signedout'\) return askCode\(\)"); Assert-True ($wall -match "TV && \['signedout', 'missing'\]\.includes\(problem\.kind\)\)\) \{ data = null") }
    It 'takes a message away when the next answer is good, also one that the page asked for by itself' -Skip:(-not (Get-Command node -ErrorAction SilentlyContinue)) {
        $load = [regex]::Match($html, '(?s)async function load\(quiet\) \{.*?\n\}').Value; Assert-True ($load.Length -gt 300)
        $said = @("$load`n" + @'
const box = { replaceChildren(...k) { box.now = k.join(); } }, $ = () => box, site = { value: '', replaceChildren() { } }, el = () => '', document = { querySelector: () => null }, show = () => { }, busy = false, held = -1; let next, data, drawn; const say = [];
const td = { ask: async () => { if (next instanceof Error) throw next; return next; }, note: (k, t) => t, when: t => t, trouble: p => p.kind };
(async () => {
  const good = { sites: [], off: false, fullUntilUtc: '' }, lost = Object.assign(new Error(), { kind: 'offline' });
  for (const [n, quiet] of [[lost, false], [good, true], [{ ...good, fullUntilUtc: 'noon' }, true], [good, true], [lost, true], [good, true]]) { next = n; await load(quiet); say.push(box.now || '-'); }
  console.log(say.join('|'));
})();
'@ | & node -); Assert-Equal $LASTEXITCODE 0 "$said"; Assert-Equal "$said" 'offline|-|Too many codes were tried|-|-|-'
    }
    It 'says what turning it on opens, and cannot turn it on' { foreach ($w in '/tv, /tv-code and /tv-data', 'Setup.cmd -Update', 'No TV shows anything, and no code works') { Assert-True $html.Contains($w) $w }; $asks = [regex]::Matches($html, "td\.ask\('([^']+)'") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique; Assert-Equal ($asks -join ' ') 'api/wall-tvs api/wall-tvs?preview=1 api/wall-tvs/add metrics/data?ready=1'; Assert-Equal (([regex]::Matches($html, "send\('(\w+)'") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique) -join ' ') 'change extend people remove'; Assert-Equal ([regex]::Matches($html, "'api/wall-library'").Count) 1 }
    It 'say what Publish reaches, never delete what a display needs, and keep the library apart from what a display may say' {
        foreach ($w in 'Not published yet', 'The displays still show the version before.', 'It can only be deleted when something else takes its place, so no display goes empty.', 'Their site, the names of computers and the names of people stay as they are.') { Assert-True $html.Contains($w) $w }
        foreach ($m in [regex]::Matches($html, "change\(\{[^}]*\}")) { Assert-True ($m.Value -notmatch 'label|people|site|names') $m.Value }
    }
    It 'shows the code once and forgets it when that part is left' { Assert-True ($html -match "'hashchange', \(\) => \{ made = null;"); Assert-True ($html -notmatch "location\.(hash|href)[^;]*code") }
    It 'has no way from a TV to Live' { Assert-True ($wall -match "el\(TV \? 'span' : 'a'"); Assert-True ($wall -match "!TV && e\.key === 'Escape'"); Assert-Equal ([regex]::Matches($wall, "'live'").Count) 2 }
}
} finally {
    foreach ($k in $keepEnv.Keys) { [Environment]::SetEnvironmentVariable($k, $keepEnv[$k]) }
    $env:PSModulePath = $oldPath; Remove-Module Touchdown.Relay -Force
    Remove-Item function:global:Push-OutputBinding -ErrorAction SilentlyContinue; Remove-Variable TdAnswer -Scope Global -ErrorAction SilentlyContinue
}