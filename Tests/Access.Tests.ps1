# Who may do what on the live page app, and the builder. Run with PowerShell 7. A pretend storage, never the real one.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"; . "$root\Azure\Touchdown.Deploy.ps1"
Set-StrictMode -Off
$oldPath = $env:PSModulePath; $env:PSModulePath = "$root\Relay\Modules;$oldPath"
Import-Module "$root\Relay\Modules\Touchdown.Relay" -Force
$mod = Get-Module Touchdown.Relay
$keepEnv = @{}; foreach ($k in 'WEBSITE_AUTH_ENABLED', 'WEBSITE_HOSTNAME', 'TOUCHDOWN_RECORDS', 'TOUCHDOWN_STORAGE', 'TOUCHDOWN_SIGNALR', 'TOUCHDOWN_VAULT') { $keepEnv[$k] = [Environment]::GetEnvironmentVariable($k) }
$env:WEBSITE_AUTH_ENABLED = 'True'; $env:WEBSITE_HOSTNAME = 'touchdown-live-ab12.azurewebsites.net'; $env:TOUCHDOWN_RECORDS = 'recs'; $env:TOUCHDOWN_STORAGE = 'work'; $env:TOUCHDOWN_SIGNALR = ''; $env:TOUCHDOWN_VAULT = 'touchdown-ab12'

& $mod {
    # Blobs in a table, with the ETag rules of the real thing.
    $script:Blobs = @{}; $script:Down = $false; $script:Puts = [Collections.Generic.List[object]]::new(); $script:Tag = 0; $script:Before = $null; $script:Rows = @()
    function script:Get-TdStorageHeader { @{} }
    function script:Get-TdTrouble { }
    function script:Get-TdLiveRow { param($Days) $script:Rows }
    function script:Get-TdRun { param($DeviceId, $RunId) $script:Rows | Where-Object RowKey -eq $RunId }
    $script:LiveSeconds = 0
    function script:Set-Fake { param($Uri, [byte[]]$Bytes, $Who = '') $script:Tag++; $script:Blobs[$Uri] = @{ Bytes = $Bytes; ETag = "`"0x$($script:Tag)`""; When = [DateTime]::new(2026, 12, 1, 10, 0, 0).AddMinutes($script:Tag); Who = $Who } }
    function script:Invoke-WebRequest {
        param($Uri, $Method = 'Get', $Headers, $Body, $ContentType, $TimeoutSec, [switch]$SkipHttpErrorCheck)
        if ($script:Down) { throw 'no answer from storage' }
        $say = { param($code, $bytes = @(), $h = @{}) [pscustomobject]@{ StatusCode = $code; RawContentStream = [IO.MemoryStream]::new([byte[]]$bytes); Headers = $h } }
        if ($Uri -notlike 'https://recs.blob.core.windows.net/*') { throw "Nothing may be asked from $Uri" }
        $b = $script:Blobs[$Uri]
        if ($Method -eq 'Put') {
            if ($Body -isnot [byte[]]) { throw 'A file must be sent as bytes.' }
            if (-not $Headers['If-Match'] -and $Headers['If-None-Match'] -ne '*') { throw 'A file must never be written without a condition.' }
            if ($script:Before) { $do = $script:Before; $script:Before = $null; & $do $Uri; $b = $script:Blobs[$Uri] }
            if ($Headers['If-None-Match'] -and $b) { return & $say 409 }
            if ($Headers['If-Match'] -and (-not $b -or $b.ETag -cne $Headers['If-Match'])) { return & $say 412 }
            $script:Puts.Add([pscustomobject]@{ Name = $Uri -replace '^https://[^/]+/[^/]+/'; Headers = $Headers })
            Set-Fake $Uri $Body $Headers['x-ms-meta-who']; return & $say 201 @() @{ ETag = @($script:Blobs[$Uri].ETag) }
        }
        if ($Uri -match '^(https://[^/]+/[^/]+/)\?restype=container&comp=list.*&prefix=([^&]+)(&marker=(\d+))?$') {
            # Four in each answer, so that asking for the rest is tested too.
            $base = $Matches[1]; $pre = $base + [uri]::UnescapeDataString($Matches[2]); $from = [int]$Matches[4]
            $all = @($script:Blobs.Keys | Where-Object { $_.StartsWith($pre) } | Sort-Object); $part = @($all | Select-Object -Skip $from -First 4)
            $x = foreach ($k in $part) { "<Blob><Name>$($k.Substring($base.Length))</Name><Properties><Content-Length>1</Content-Length></Properties><Metadata><who>$($script:Blobs[$k].Who)</who></Metadata></Blob>" }
            $next = if ($from + 4 -lt $all.Count) { $from + 4 } else { '' }
            return & $say 200 ([Text.Encoding]::UTF8.GetBytes([char]0xFEFF + "<?xml version=`"1.0`" encoding=`"utf-8`"?><EnumerationResults><Blobs>$x</Blobs><NextMarker>$next</NextMarker></EnumerationResults>"))
        }
        if (-not $b) { return & $say 404 }
        & $say 200 $b.Bytes @{ ETag = @($b.ETag); 'Last-Modified' = @($b.When.ToString('R')); 'x-ms-meta-who' = @($b.Who) }
    }
}

$sam = '11111111-1111-1111-1111-111111111111'; $kim = '22222222-2222-2222-2222-222222222222'; $lee = '33333333-3333-3333-3333-333333333333'
$staff = 'aaaaaaaa-0000-0000-0000-000000000001'; $desk = 'aaaaaaaa-0000-0000-0000-000000000002'
$at = 'https://recs.blob.core.windows.net/touchdown-config/'; $good = [IO.File]::ReadAllText("$root\touchdown.json").Replace('CHANGE-ME', 'contoso')
$ids = 'http://schemas.microsoft.com/identity/claims/objectidentifier'

function Set-Blob { param($Name, $Text) & $mod { param($u, $t) Set-Fake $u ([Text.Encoding]::UTF8.GetBytes($t)) } "$at$Name" $Text }
function Get-Blob { param($Name) & $mod { param($u) if ($script:Blobs[$u]) { [Text.Encoding]::UTF8.GetString($script:Blobs[$u].Bytes) } } "$at$Name" }
function Get-BlobNames { & $mod { $script:Blobs.Keys -replace '^https://[^/]+/[^/]+/' | Sort-Object } }
function Person { param($Name, $Id, $Role = 'admin', $Kind = 'user') $p = [ordered]@{ name = $Name; kind = $Kind; role = $Role }; if ($Id) { $p.id = $Id }; $p }
function Set-List { param([object[]]$People) Set-Blob 'access.json' (@{ people = @($People) } | ConvertTo-Json -Depth 5); & $mod { $script:AccessCache = $null } }
function Reset-Azure {
    & $mod { $script:Blobs = @{}; $script:Down = $false; $script:Puts.Clear(); $script:AccessCache = $null; $script:PinAfter = [DateTime]::MinValue; $script:Before = $null; $script:Rows = @() }
    Set-Blob 'touchdown.json' $good; Set-Blob 'builtin.json' $good; Set-List (Person 'sam@contoso.com' $sam), (Person 'kim@contoso.com' $kim viewer)
}
function ConvertTo-Header { param($Value) [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($Value | ConvertTo-Json -Depth 6))) }
function New-SignIn {
    param($Id = $sam, $Name = 'sam@contoso.com', [string[]]$Group = @(), $IdType = $ids, [object[]]$More = @())
    $c = @(@{ typ = $IdType; val = $Id }) + @(if ($Name) { @{ typ = 'preferred_username'; val = $Name } }) + @($Group | ForEach-Object { @{ typ = 'groups'; val = $_ } }) + $More
    @{ 'x-ms-client-principal-id' = $Id; 'x-ms-client-principal-name' = $Name; 'x-ms-client-principal' = (ConvertTo-Header @{ auth_typ = 'aad'; claims = $c }) }
}
if (-not ('HttpResponseContext' -as [type])) { Add-Type 'public class HttpResponseContext { public object StatusCode {get;set;} public object Body {get;set;} public string ContentType {get;set;} public System.Collections.IDictionary Headers {get;set;} }' }
function global:Push-OutputBinding { param($Name, $Value) $global:TdAnswer = $Value }
# Runs the real run.ps1. What it wrote to the log is in $script:Log.
function Invoke-Function {
    param($Name, $Headers = (New-SignIn), $Query = @{}, $Params = @{}, $Body)
    $global:TdAnswer = $null; $h = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase); foreach ($k in $Headers.Keys) { $h[$k] = $Headers[$k] }
    $script:Log = (& "$root\LiveView\$Name\run.ps1" -Request ([pscustomobject]@{ Headers = $h; Query = $Query; Params = $Params; RawBody = $Body }) *>&1 | ForEach-Object { "$_" }) -join "`n"
    if ($global:TdAnswer.Body -is [string] -and $global:TdAnswer.ContentType -like 'application/json*') { $global:TdAnswer | Add-Member -NotePropertyName Json -NotePropertyValue ($global:TdAnswer.Body | ConvertFrom-Json -DateKind String) }
    $global:TdAnswer
}
$page = @{ 'x-touchdown' = '1'; 'content-type' = 'application/json; charset=utf-8'; origin = 'https://touchdown-live-ab12.azurewebsites.net' }
function Send-Change {
    param($Name, $Sent, $Headers = (New-SignIn), $Guard = $page)
    $h = $Headers.Clone(); foreach ($k in $Guard.Keys) { $h[$k] = $Guard[$k] }
    Invoke-Function $Name $h -Body $(if ($Sent -is [string]) { $Sent } else { $Sent | ConvertTo-Json -Depth 30 })
}
function Get-Role { param($Headers = (New-SignIn)) $a = Invoke-Function Me $Headers; if ($a.StatusCode -eq 200) { $a.Json.role } else { [int]$a.StatusCode } }
$all = @(@('Me', 'get'), @('Live', 'get'), @('Record', 'get'), @('Negotiate', 'post'), @('Page', 'get'), @('Builder', 'get'), @('BuilderData', 'get'), @('BuilderVersion', 'get'), @('BuilderPublish', 'post'), @('BuilderAccess', 'post'), @('BuilderAlerts', 'get'), @('BuilderAlertSave', 'post'), @('BuilderAlertRemove', 'post'), @('BuilderAlertTest', 'post'))

try {
Describe 'Who gets in' {
    It 'gives nothing without a sign-in, on every address' { Reset-Azure; foreach ($f in $all) { $a = Send-Change $f[0] '{}' @{}; Assert-Equal $a.StatusCode 401 $f[0]; Assert-Equal $a.Headers['Cache-Control'] 'no-store' $f[0] } }
    It 'gives nothing when sign-in is switched off by mistake, whatever the headers say' {
        Reset-Azure; try { foreach ($v in 'False', '', $null) { $env:WEBSITE_AUTH_ENABLED = $v; foreach ($f in $all) { Assert-Equal (Send-Change $f[0] '{}').StatusCode 401 $f[0] } } } finally { $env:WEBSITE_AUTH_ENABLED = 'True' }
    }
    It 'gives no role for a broken, forged or oversized sign-in' {
        Reset-Azure; $h = New-SignIn; $raw = { param($v) $x = $h.Clone(); $x['x-ms-client-principal'] = $v; $x }
        $claim = @{ typ = $ids; val = $sam }
        $bad = [ordered]@{
            'missing' = ''; 'not base64' = '%%%'; 'not json' = [Convert]::ToBase64String([byte[]](1, 2, 3)); 'not utf-8' = [Convert]::ToBase64String([byte[]](0x22, 0xC3, 0x28, 0x22)); 'a list' = (ConvertTo-Header @(1, 2)); 'no claims' = (ConvertTo-Header @{ auth_typ = 'aad' })
            'claims are text' = (ConvertTo-Header @{ auth_typ = 'aad'; claims = 'x' }); 'no id' = (ConvertTo-Header @{ auth_typ = 'aad'; claims = @(@{ typ = 'preferred_username'; val = 'sam@contoso.com' }) })
            'another id' = (ConvertTo-Header @{ auth_typ = 'aad'; claims = @(@{ typ = $ids; val = $kim }) }); 'two ids' = (ConvertTo-Header @{ auth_typ = 'aad'; claims = @($claim, @{ typ = 'oid'; val = $kim }) })
            'another kind of sign-in' = (ConvertTo-Header @{ auth_typ = 'google'; claims = @($claim) }); 'too big' = (ConvertTo-Header @{ auth_typ = 'aad'; claims = @($claim); x = 'y' * 60000 })
            'too deep' = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(('[' * 5000) + (']' * 5000)))
        }
        foreach ($k in $bad.Keys) { foreach ($f in 'Me', 'Live', 'BuilderData', 'Record') { $a = Invoke-Function $f (& $raw $bad[$k]); Assert-Equal $a.StatusCode 403 "$k $f" }; Assert-True ($script:Log -notmatch 'contoso|1111') 'nothing from the header in the log' }
        foreach ($id in 'sam', "$sam,$kim", '00000000-0000-0000-0000-000000000000') { $x = $h.Clone(); $x['x-ms-client-principal-id'] = $id; Assert-Equal (Get-Role $x) 403 $id }
    }
    It 'reads the id under its short name too' { Reset-Azure; Assert-Equal (Get-Role (New-SignIn -IdType 'oid')) 'admin'; Assert-Equal (Get-Role (New-SignIn -Id $sam.ToUpper())) 'admin' }
    It 'lets everyone look when there is no list, and nobody change or open records' {
        Reset-Azure; & $mod { $script:Blobs.Remove('https://recs.blob.core.windows.net/touchdown-config/access.json') }
        Assert-Equal (Get-Role) 'viewer'; Assert-Equal (Invoke-Function Live).StatusCode 200; Assert-Equal (Invoke-Function BuilderData).StatusCode 403; Assert-Equal (Invoke-Function Record).StatusCode 403
        Assert-Equal (Send-Change BuilderAccess @{ access = @{ people = @(Person 'sam@contoso.com' $sam) } }).StatusCode 403 'nobody can make themselves the first admin'; Assert-True ('access.json' -notin (Get-BlobNames))
    }
    It 'gives nobody a role when storage is down or the list is damaged' {
        Reset-Azure; & $mod { $script:Down = $true }; foreach ($f in $all) { $a = Send-Change $f[0] '{}'; Assert-Equal $a.StatusCode 503 $f[0]; Assert-True ($a.Body -notmatch 'storage|blob') }
        Reset-Azure; foreach ($bad in '', 'x', '[]', '{}', '{"people":{}}', '{"people":[{"name":"sam@contoso.com","kind":"user","role":"owner"}]}', '{"people":[{"name":"sam@contoso.com","kind":"user","role":"records"}]}', '{"people":[],"viewerRecords":true}') { Set-Blob 'access.json' $bad; Assert-Equal (Get-Role) 503 $bad }
    }
    It 'refuses someone who is not on the list' { Reset-Azure; $h = New-SignIn $lee 'lee@contoso.com'; foreach ($f in $all) { Assert-Equal (Send-Change $f[0] '{}' $h).StatusCode 403 $f[0] } }
    It 'says who you are and nothing more' { Reset-Azure; Assert-Equal (Invoke-Function Me).Body '{"name":"sam@contoso.com","role":"admin"}'; Assert-Equal (Invoke-Function Me (New-SignIn $kim 'kim@contoso.com')).Body '{"name":"kim@contoso.com","role":"viewer"}' }
    It 'remembers the list for the live data for a short time only, and never for the builder' {
        Reset-Azure; $h = New-SignIn $kim 'kim@contoso.com'; Assert-Equal (Invoke-Function Live $h).StatusCode 200; Set-Blob 'access.json' (@{ people = @(Person 'sam@contoso.com' $sam) } | ConvertTo-Json -Depth 5)
        Assert-Equal (Invoke-Function Live $h).StatusCode 200; & $mod { $script:AccessCache.Expires = [DateTime]::UtcNow }; Assert-Equal (Invoke-Function Live $h).StatusCode 403
        Assert-True ((& $mod { $script:AccessSeconds }) -le 30)
    }
}
Describe 'Matching a person' {
    It 'matches an address without an id once, and then only that id' {
        Reset-Azure; Set-List (Person 'sam@contoso.com' $sam), (Person 'Lee@Contoso.com' '' viewer)
        Assert-Equal (Get-Role (New-SignIn $lee 'lee@contoso.com')) 'viewer'; Assert-Equal (Get-Blob 'access.json' | ConvertFrom-Json).people[1].id $lee; Assert-True ($script:Log -match "AUDIT \S+ $lee access-id") $script:Log
        Assert-Equal (Get-Role (New-SignIn $kim 'lee@contoso.com')) 403 'the address went to somebody else'
        Assert-Equal (Get-Role (New-SignIn $lee 'lee.new@contoso.com')) 'viewer' 'the person got a new address'
    }
    It 'still lets the person in when the id cannot be filled in' {
        Reset-Azure; Set-List (Person 'sam@contoso.com' $sam), (Person 'lee@contoso.com' '' viewer); & $mod { $script:Before = { throw 'no answer' } }
        Assert-Equal (Get-Role (New-SignIn $lee 'lee@contoso.com')) 'viewer'; Assert-True (-not (Get-Blob 'access.json' | ConvertFrom-Json).people[1].id)
    }
    It 'does not believe the email claim, the name header, or a name that only looks the same' {
        Reset-Azure; Set-List (Person 'sam@contoso.com' $sam), (Person 'lee@contoso.com' '' viewer)
        $mail = @{ typ = 'http://schemas.xmlsoap.org/ws/2005/05/identity/claims/emailaddress'; val = 'lee@contoso.com' }; $h = New-SignIn $kim '' -More $mail; $h['x-ms-client-principal-name'] = 'lee@contoso.com'
        Assert-Equal (Get-Role $h) 403; Assert-Equal (Get-Role (New-SignIn $kim "lee$([char]0x200D)@contoso.com")) 403
    }
    It 'matches a group by its id, never by its name' {
        Reset-Azure; Set-List (Person 'sam@contoso.com' $sam), (Person 'Help desk' $desk viewer group)
        Assert-Equal (Get-Role (New-SignIn $lee 'lee@contoso.com' $desk)) 'viewer'; Assert-Equal (Get-Role (New-SignIn $lee 'lee@contoso.com' $staff)) 403; Assert-Equal (Get-Role (New-SignIn $lee 'lee@contoso.com' 'Help desk')) 403
    }
    It 'gives someone in two groups the most either gives' {
        Reset-Azure; $me = Person 'sam@contoso.com' $sam; $a = Person 'IT' $staff admin group; $b = Person 'Help desk' $desk viewer group
        foreach ($l in @($me, $a, $b), @($me, $b, $a)) { Set-List $l; Assert-Equal (Get-Role (New-SignIn $lee 'lee@contoso.com' $desk, $staff)) 'admin' }
    }
    It 'lets a line for the person win over their groups, both ways' {
        Reset-Azure; $a = Person 'IT' $staff admin group; $b = Person 'Help desk' $desk viewer group
        Set-List (Person 'sam@contoso.com' $sam), $a, $b, (Person 'lee@contoso.com' $lee viewer); Assert-Equal (Get-Role (New-SignIn $lee 'lee@contoso.com' $staff, $desk)) 'viewer'
        Set-List $a, (Person 'lee@contoso.com' '' viewer); Assert-Equal (Get-Role (New-SignIn $lee 'lee@contoso.com' $staff)) 'viewer' 'also before the id is known'
        Set-List $b, (Person 'lee@contoso.com' $lee admin); Assert-Equal (Get-Role (New-SignIn $lee 'lee@contoso.com' $desk)) 'admin'
    }
    It 'says in the log when Entra left the groups out, and does not guess' {
        Reset-Azure; Set-List (Person 'sam@contoso.com' $sam), (Person 'IT' $staff admin group)
        foreach ($c in @{ typ = 'hasgroups'; val = 'true' }, @{ typ = '_claim_names'; val = '{"groups":"src1"}' }) { Assert-Equal (Get-Role (New-SignIn $lee 'lee@contoso.com' -More $c)) 403; Assert-True ($script:Log -match "$lee is in too many groups") $script:Log }
        Assert-Equal (Get-Role) 'admin'; Assert-True ($script:Log -notmatch 'too many')
    }
}
Describe 'What a viewer never sees' {
    $record = 'TD-202612-0123456789ABCDEF0123'; $viewer = New-SignIn $kim 'kim@contoso.com'
    $row = [pscustomobject]@{ PartitionKey = 'd'; RowKey = 'r1'; DeviceName = 'PC-1'; Serial = 'S'; User = 'pat@contoso.com'; State = 'completed'; StartedUtc = '2026-12-19T15:00:00Z'; FinishedUtc = ''; LastSeenUtc = '2026-12-19T15:05:00Z'; LastSeq = 3; NewsSeq = 3; OsBuild = '1'; ChecksJson = '[]'
        AcceptedUtc = ''; DeclinedUtc = '2026-12-19T15:04:00Z'; Decision = 'declined'; DeclineCount = 1; RecordId = $record; AboutJson = '{}'; SetupLogJson = ''; LogJson = '[{"seq":2,"timeUtc":"2026-12-19T15:03:00Z","type":"info","itemId":"","status":"","detail":"Chrome is installing."},{"seq":3,"timeUtc":"2026-12-19T15:04:00Z","type":"declined","itemId":"","status":"","detail":"PRIVATE reason"}]' }
    It 'hides record numbers and reasons in the live data, also in the log and the download' {
        Reset-Azure; & $mod { param($r) $script:Rows = @($r) } $row
        foreach ($q in @{}, @{ log = 'r1' }, @{ log = 'r1'; all = '1' }) { $a = Invoke-Function Live $viewer $q; Assert-Equal $a.StatusCode 200; Assert-True ($a.Body -notmatch 'PRIVATE|TD-2026') $a.Body; Assert-Equal $a.Json.runs[0].decision.type 'declined' }
        Assert-Equal $a.Json.runs[0].log[0].detail 'Chrome is installing.'
        $a = Invoke-Function Live (New-SignIn) @{ log = 'r1' }; Assert-Equal $a.Json.runs[0].decision.recordId $record; Assert-Equal $a.Json.runs[0].log[1].detail 'PRIVATE reason'
    }
    It 'sends neither in instant updates, because every open page gets the same ones' {
        $m = ConvertTo-TdLivePush $row 1 | ConvertTo-Json -Depth 8; Assert-True ($m -notmatch 'PRIVATE|TD-2026') $m; $m = ($m | ConvertFrom-Json).arguments[0]; Assert-Equal $m.log.Count 2; Assert-Equal $m.log[1].type 'declined'; Assert-Equal $m.run.decision.type 'declined'
        Assert-Equal @((ConvertTo-TdLivePush $row 2).arguments[0].log).Count 1
    }
    It 'opens a record for an admin only, and writes down who opened which' {
        Reset-Azure; & $mod { param($id) Set-Fake "https://recs.blob.core.windows.net/policy-records/2026/12/$id.html" ([Text.Encoding]::UTF8.GetBytes('<p>the record</p>')) } $record
        $a = Invoke-Function Record $viewer -Params @{ id = $record }; Assert-Equal $a.StatusCode 403; Assert-True ($a.Body -notmatch 'the record'); Assert-True ($script:Log -notmatch 'AUDIT')
        $a = Invoke-Function Record -Params @{ id = $record }; Assert-Equal $a.StatusCode 200; Assert-Equal $a.Body '<p>the record</p>'; Assert-Equal $a.ContentType 'text/html; charset=utf-8'; Assert-Equal $a.Headers['Content-Security-Policy'] "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'"
        Assert-Equal ([regex]::Matches($script:Log, "AUDIT \d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ $sam record $record").Count) 1; Assert-True ($script:Log -notmatch 'contoso')
        $a = Invoke-Function Record -Params @{ id = "x`nAUDIT fake" }; Assert-Equal $a.StatusCode 404; Assert-True ($script:Log -notmatch 'AUDIT')
    }
    It 'refuses a viewer on every builder address' { Reset-Azure; foreach ($f in 'BuilderData', 'BuilderVersion', 'BuilderPublish', 'BuilderAccess', 'BuilderAlerts', 'BuilderAlertSave', 'BuilderAlertRemove', 'BuilderAlertTest') { Assert-Equal (Send-Change $f '{}' $viewer).StatusCode 403 $f } }
}
Describe 'The pages' {
    It 'shows the live page to every role, and the builder to an admin' {
        Reset-Azure; $viewer = New-SignIn $kim 'kim@contoso.com'; $a = Invoke-Function Page $viewer; Assert-Equal $a.StatusCode 200; Assert-True ($a.Headers['Content-Security-Policy'] -match "frame-ancestors 'none'")
        $a = Invoke-Function Builder $viewer; Assert-Equal $a.StatusCode 302; Assert-Equal $a.Headers['Location'] '/board'
        $f = Join-Path ([IO.Path]::GetTempPath()) "td-$([guid]::NewGuid()).html"; [IO.File]::WriteAllText($f, '<p>builder</p>')
        try { $h = New-SignIn; $a = & $mod { param($h, $f) New-TdPageAnswer ([pscustomobject]@{ Headers = $h }) $f -Admin } $h $f; Assert-Equal $a.StatusCode 200; Assert-Equal $a.Body '<p>builder</p>'; Assert-True ($a.Headers['Content-Security-Policy'] -match "default-src 'none'.*connect-src 'self';.*; img-src data: blob:$") } finally { Remove-Item $f }
    }
    It 'has the addresses from the plan' {
        $want = @{ Me = 'get api/me'; BuilderData = 'get api/builder'; BuilderVersion = 'get api/builder/version'; BuilderPublish = 'post api/builder/publish'; BuilderAccess = 'post api/builder/access'; BuilderAlerts = 'get api/builder/alerts'; BuilderAlertSave = 'post api/builder/alerts'; BuilderAlertRemove = 'post api/builder/alerts/remove'; BuilderAlertTest = 'post api/builder/alerts/test'; Builder = 'get builder'; Live = 'get live'; LiveOlder = 'get live/older'; Metrics = 'get metrics'; MetricsData = 'get metrics/data'; Record = 'get record/{id}'; Negotiate = 'post negotiate'; Page = 'get board' }
        foreach ($n in $want.Keys) { $b = (Get-Content "$root\LiveView\$n\function.json" -Raw | ConvertFrom-Json).bindings[0]; Assert-Equal "$($b.methods) $($b.route)" $want[$n] }
        Assert-Equal @(Get-ChildItem "$root\LiveView" -Directory | Where-Object { $_.Name -ne 'Modules' }).Count $want.Count 'a new address needs a role check and a line here'
    }
}
Describe 'The builder reads' {
    It 'gives an admin everything the page needs' {
        Reset-Azure; $a = (Invoke-Function BuilderData).Json; Assert-Equal $a.checklist.brand.title 'Finishing your setup'; Assert-Equal $a.builtIn $false; Assert-True ([bool]$a.etag); Assert-Equal $a.versions.Count 1; Assert-Equal $a.versions[0].current $true; Assert-Equal $a.access.people.Count 2; Assert-Equal $a.me.role 'admin'
    }
    It 'falls back to the built-in checklist, and says plainly when there is none' {
        Reset-Azure; & $mod { param($u) $script:Blobs.Remove($u) } "${at}touchdown.json"; $a = Invoke-Function BuilderData; Assert-Equal $a.Json.builtIn $true; Assert-Equal $a.Json.etag ''; Assert-Equal $a.Json.versions.Count 0; Assert-True ($a.Body -match '"versions":\[\]')
        & $mod { param($u) $script:Blobs.Remove($u) } "${at}builtin.json"; $a = Invoke-Function BuilderData; Assert-Equal $a.StatusCode 404; Assert-True ($a.Json.message -match 'no checklist')
        Set-Blob 'touchdown.json' 'broken'; Set-Blob 'builtin.json' $good; $a = Invoke-Function BuilderData; Assert-Equal $a.Json.builtIn $true; Assert-True ([bool]$a.Json.etag) 'so publishing can replace the broken one'
    }
    It 'lists versions newest first, at most 50, and leaves strange names out' {
        Reset-Azure; 1..60 | ForEach-Object { Set-Blob ('history/touchdown-202611{0:00}-10{1:00}00-0123abcd.json' -f (1 + $_ % 28), ($_ % 60)) '{}' }; Set-Blob 'history/touchdown-x.json' '{}'; Set-Blob 'history/touchdown-20269999-101010-0123abcd.json' '{}'
        $v = (Invoke-Function BuilderData).Json.versions; Assert-Equal $v.Count 50; Assert-Equal @($v | Where-Object current).Count 1; Assert-Equal $v[0].current $true; Assert-Equal (($v.name | Sort-Object -Descending) -join ',') ($v.name -join ','); Assert-Equal $v[1].whenUtc '2026-11-28T10:55:00Z'
    }
    It 'opens a version from the list, also the one online, and nothing else' {
        Reset-Azure; Set-Blob 'history/touchdown-20261101-101010-0123abcd.json' '{"brand":{"title":"Old"}}'; Set-Blob 'policies/secret.json' '{"a":1}'
        Assert-Equal (Invoke-Function BuilderVersion -Query @{ name = 'touchdown-20261101-101010-0123abcd.json' }).Json.checklist.brand.title 'Old'
        $now = (Invoke-Function BuilderData).Json.versions[0].name; Assert-Equal (Invoke-Function BuilderVersion -Query @{ name = $now }).Json.checklist.brand.title 'Finishing your setup'
        Assert-Equal (Invoke-Function BuilderVersion -Query @{ name = 'touchdown-20261101-101010-ffffffff.json' }).StatusCode 404
        foreach ($bad in '', 'access.json', '../access.json', '..%2Faccess.json', 'history/touchdown-20261101-101010-0123abcd.json', 'touchdown-20261101-101010-0123abcd.json/../../access.json', "touchdown-20261101-101010-0123abcd.json`n", 'touchdown-20261101-101010-0123ABCD.json', 'touchdown-20261101-101010-0123abcd.json?x=1', '?restype=container&comp=list', "touchdown-2026110$([char]0x0661)-101010-0123abcd.json") {
            $a = Invoke-Function BuilderVersion -Query @{ name = $bad }; Assert-Equal $a.StatusCode 400 $bad; Assert-Equal $a.Json.message 'That is not the name of a version.'
        }
    }
}
Describe 'A change must come from our own page' {
    It 'refuses every change that misses one of the three marks, or is too big' {
        Reset-Azure; $sent = @{ checklist = ($good | ConvertFrom-Json); etag = 'x' }
        foreach ($f in 'BuilderPublish', 'BuilderAccess', 'BuilderAlertSave', 'BuilderAlertRemove', 'BuilderAlertTest') {
            foreach ($g in @{ origin = '' }, @{ origin = 'null' }, @{ origin = 'https://evil.example' }, @{ origin = 'http://touchdown-live-ab12.azurewebsites.net' }, @{ origin = 'https://touchdown-live-ab12.azurewebsites.net.evil.example' }, @{ 'x-touchdown' = '' }, @{ 'x-touchdown' = '1,1' }, @{ 'content-type' = '' }, @{ 'content-type' = 'text/plain' }, @{ 'content-type' = 'application/jsonx' }, @{ 'content-type' = 'text/plain;application/json' }) {
                $h = $page.Clone(); foreach ($k in $g.Keys) { $h[$k] = $g[$k] }; $a = Send-Change $f $sent -Guard $h; Assert-Equal $a.StatusCode 403 "$f $($g.Keys) $($g.Values)"; Assert-True ($script:Log -match "AUDIT \S+ $sam \w+ refused 403") $script:Log
            }
            Assert-Equal (Send-Change $f ('{"x":"' + 'a' * 300KB + '"}')).StatusCode 403; Assert-Equal (Send-Change $f ('{"x":"' + [string][char]0x20AC * 110KB + '"}')).StatusCode 403 'counted in bytes'
        }
        try { $env:WEBSITE_HOSTNAME = ''; Assert-Equal (Send-Change BuilderPublish $sent -Guard @{ 'x-touchdown' = '1'; 'content-type' = 'application/json'; origin = 'https://' }).StatusCode 403 } finally { $env:WEBSITE_HOSTNAME = 'touchdown-live-ab12.azurewebsites.net' }
        Assert-Equal (& $mod { $script:Puts.Count }) 0 'nothing was written'
    }
    It 'says so when what was sent cannot be read, without repeating it' {
        Reset-Azure; Set-Blob 'alerts.json' '{"places":[]}'; foreach ($f in 'BuilderPublish', 'BuilderAccess', 'BuilderAlertSave', 'BuilderAlertRemove', 'BuilderAlertTest') { foreach ($bad in '', 'SECRET', '[1]', '"SECRET"', '{"checklist":"SECRET","access":"SECRET"}', '{"checklist":{"a":1},"etag":{"SECRET":1}}', ('{"checklist":' * 60 + '1' + '}' * 60)) { $a = Send-Change $f $bad; Assert-Equal $a.StatusCode 400 "$f $bad"; Assert-True ($a.Json.problems.Count -ge 1); Assert-True ("$($a.Body)$script:Log" -notmatch 'SECRET') } }
    }
}
Describe 'Publishing' {
    function New-Sent { param([scriptblock]$Change = {}) $d = (Invoke-Function BuilderData).Json; $c = $d.checklist; . $Change; @{ checklist = $c; etag = $d.etag } }
    It 'keeps the old one first, then replaces it, and says who' {
        Reset-Azure; $was = (Invoke-Function BuilderData).Json.versions[0].name; $a = Send-Change BuilderPublish (New-Sent { $c.brand.title = 'Hello é 日本' })
        Assert-Equal $a.StatusCode 200 $a.Body; $puts = & $mod { $script:Puts.ToArray() }; Assert-Equal ($puts.Name -join ',') "history/$was,touchdown.json"; Assert-Equal (Get-Blob "history/$was") $good 'byte for byte'
        Assert-Equal $puts[1].Headers['x-ms-meta-who'] $sam; Assert-True ([bool]$puts[1].Headers['If-Match']); Assert-Equal (Get-Blob 'touchdown.json' | ConvertFrom-Json).brand.title 'Hello é 日本'
        Assert-Equal $a.Json.etag (Invoke-Function BuilderData).Json.etag; Assert-Equal $a.Json.versions.Count 2; Assert-Equal $a.Json.versions[0].who $sam; Assert-Equal $a.Json.versions[0].current $true; Assert-Equal $a.Json.versions[1].name $was; Assert-Equal $a.Json.versions[1].who ''
        [void](Send-Change BuilderPublish (New-Sent { $c.brand.title = 'Again' })); Assert-Equal (Invoke-Function BuilderData).Json.versions[1].who $sam 'the copy remembers who made it'
    }
    It 'writes one line in the log, without contents' { Reset-Azure; [void](Send-Change BuilderPublish (New-Sent { $c.brand.title = 'SECRET' })); Assert-Equal ([regex]::Matches($script:Log, 'AUDIT').Count) 1; Assert-True ($script:Log -match "^AUDIT \S+Z $sam publish done$") $script:Log }
    It 'never takes the relay address or the version from the page' {
        Reset-Azure; $a = Send-Change BuilderPublish (New-Sent { $c.relayUrl = 'https://evil.example'; $c.version = '9.9.9' }); Assert-Equal $a.StatusCode 200 $a.Body
        $n = Get-Blob 'touchdown.json' | ConvertFrom-Json; Assert-Equal $n.relayUrl 'https://contoso.azurewebsites.net'; Assert-Equal $n.version '1.0.0'
        $sent = New-Sent; $j = $sent | ConvertTo-Json -Depth 30; $j = $j -creplace '"relayUrl":\s*"[^"]*"', '"RELAYURL": "https://evil.example"' -creplace '"version":\s*"1.0.0"', '"Version": "8.8.8"'
        Assert-Equal (Send-Change BuilderPublish $j).StatusCode 200; Assert-True ((Get-Blob 'touchdown.json') -notmatch 'evil|8\.8\.8')
    }
    It 'refuses in plain words what a computer would refuse' {
        Reset-Azure; $say = { param($x) $a = Send-Change BuilderPublish (New-Sent $x); Assert-Equal $a.StatusCode 400 $a.Body; $a.Json.problems -join '|' }
        Assert-True ((& $say { $c.brand.accent = 'red' }) -match 'brand, accent: not written the right way')
        Assert-True ((& $say { $c.items[3] | Add-Member fix @{ label = 'Open'; open = @('%WinDir%\System32\calc.exe') } }) -match "'Microsoft Teams' wants to open something the built-in checklist does not open")
        Assert-True ((& $say { $c | Add-Member startTasks @('Evil') }) -match 'startTasks'); Assert-True ((& $say { $c | Add-Member nonsense 1 }) -match 'does not know this setting')
        Assert-True ((& $say { $c.items[0].check = @{ type = 'script'; file = 'nope.ps1' } }) -match 'nope\.ps1'); Assert-True ((& $say { $c.brand.ticketUrl = 'https://CHANGE-ME.example' }) -match 'still says CHANGE-ME')
        Assert-Equal (& $mod { $script:Puts.Count }) 0; Assert-Equal (Get-Blob 'touchdown.json') $good
    }
    It 'allows no program without the built-in checklist, and says what to do' {
        Reset-Azure; & $mod { param($u) $script:Blobs.Remove($u) } "${at}builtin.json"; $a = Send-Change BuilderPublish (New-Sent); Assert-Equal $a.StatusCode 400; Assert-True (($a.Json.problems -join '|') -match 'OneDrive.*wants to open.*Run Set-TouchdownChecklist')
        $a = Send-Change BuilderPublish (New-Sent { foreach ($i in $c.items) { $i.PSObject.Properties.Remove('fix') } }); Assert-Equal $a.StatusCode 200 $a.Body
    }
    It 'gives 409 when somebody else published, before and during' {
        Reset-Azure; $sent = New-Sent; Set-Blob 'touchdown.json' "$good "; Assert-Equal (Send-Change BuilderPublish $sent).StatusCode 409; Assert-Equal (& $mod { $script:Puts.Count }) 0
        $sent = New-Sent; & $mod { $script:Before = { Set-Fake 'https://recs.blob.core.windows.net/touchdown-config/touchdown.json' ([Text.Encoding]::UTF8.GetBytes('{"theirs":1}')) } }
        Assert-Equal (Send-Change BuilderPublish $sent).StatusCode 409; Assert-Equal (Get-Blob 'touchdown.json') '{"theirs":1}'; Assert-True ($script:Log -match 'publish refused, somebody else was first')
        $sent = New-Sent; $sent.etag = ''; Assert-Equal (Send-Change BuilderPublish $sent).StatusCode 409; $sent.etag = '*'; Assert-Equal (Send-Change BuilderPublish $sent).StatusCode 409
    }
    It 'changes nothing when the old one cannot be kept, and tells no secrets' {
        Reset-Azure; $sent = New-Sent { $c.brand.title = 'SECRET' }; & $mod { $script:Before = { throw 'SECRET storage words' } }; $a = Send-Change BuilderPublish $sent
        Assert-Equal $a.StatusCode 503; Assert-Equal (Get-Blob 'touchdown.json') $good; Assert-True ("$($a.Body)$script:Log" -notmatch 'SECRET') $script:Log; Assert-True ($script:Log -match 'publish failed')
    }
    It 'publishes the first online checklist from the built-in one' {
        Reset-Azure; & $mod { param($u) $script:Blobs.Remove($u) } "${at}touchdown.json"; $a = Send-Change BuilderPublish (New-Sent { $c.brand.title = 'First' }); Assert-Equal $a.StatusCode 200 $a.Body; Assert-Equal (& $mod { $script:Puts[0].Headers['If-None-Match'] }) '*'; Assert-Equal $a.Json.versions.Count 1
    }
    It 'takes a logo and your own words, and refuses a logo from a website' {
        Reset-Azure; $png = 'data:image/png;base64,iVBORw0KGgo='
        $a = Send-Change BuilderPublish (New-Sent { $c.brand | Add-Member @{ logo = $png; theme = 'dark' }; $c | Add-Member @{ words = @{ accept = 'I agree' } } }); Assert-Equal $a.StatusCode 200 $a.Body
        $now = Get-Blob 'touchdown.json' | ConvertFrom-Json; Assert-Equal $now.brand.logo $png; Assert-Equal $now.words.accept 'I agree'
        foreach ($bad in { $c.brand | Add-Member @{ logo = 'https://contoso.com/logo.png' } }, { $c | Add-Member @{ words = @{ relayUrl = 'x' } } }, { $c.brand | Add-Member @{ theme = 'pink' } }) { Reset-Azure; Assert-Equal (Send-Change BuilderPublish (New-Sent $bad)).StatusCode 400 "$bad" }
    }
    It 'gives computers a checklist that they accept' {
        Reset-Azure; Assert-Equal (Send-Change BuilderPublish (New-Sent { $c.timing.openAnywayMinutes = 2.5; $c.accept.text = "I agree 'yes' <b>" })).StatusCode 200
        $t = Get-Blob 'touchdown.json'; Assert-True (Test-Json -Json $t -SchemaFile "$root\Client\touchdown.schema.json"); Assert-Equal @(& $mod { param($t, $b) Test-TdChecklist $t ($b | ConvertFrom-Json) } $t $good).Count 0
    }
}
Describe 'Changing who may do what' {
    function Get-Tag { & $mod { param($u) $script:Blobs[$u].ETag } "${at}access.json" }
    function Send-List { param([object[]]$People, $Headers = (New-SignIn), $Tag) Send-Change BuilderAccess @{ access = @{ people = @($People) }; etag = $(if ($PSBoundParameters.ContainsKey('Tag')) { $Tag } else { Get-Tag }) } $Headers }
    It 'saves a good list, fills in the ids it knows, and writes one line' {
        Reset-Azure; $a = Send-List (Person 'SAM@contoso.com'), (Person 'kim@contoso.com' '' admin), (Person 'lee@contoso.com' '' viewer), (Person 'IT' $staff admin group)
        Assert-Equal $a.StatusCode 200 $a.Body; Assert-Equal ($a.Json.access.people.id -join ',') "$sam,$kim,,$staff"; Assert-True ($script:Log -match "^AUDIT \S+Z $sam access done$") $script:Log; Assert-Equal (Get-Role (New-SignIn $kim 'x@contoso.com')) 'admin'
    }
    It 'never leaves the list without an admin, and does not let the last one step down' {
        Reset-Azure; $why = { param($l, $h = (New-SignIn)) $a = Send-List $l $h; Assert-Equal $a.StatusCode 400 $a.Body; $a.Json.problems -join '|' }
        Assert-True ((& $why @()) -match 'At least one person'); Assert-True ((& $why @((Person 'sam@contoso.com' $sam viewer), (Person 'IT' $staff admin group)) (New-SignIn -Group $staff)) -match 'A group alone is not enough')
        Assert-True ((& $why @(Person 'sam@contoso.com' $lee)) -match 'You would stop being an admin') 'a wrong id is not you'
        Assert-Equal (Send-List (Person 'sam@contoso.com' $sam viewer), (Person 'kim@contoso.com' $kim)).StatusCode 200 'fine when somebody else takes over'; Assert-Equal (Get-Role) 'viewer'
    }
    It 'refuses strange lines in plain words, without repeating them' {
        Reset-Azure; $me = Person 'sam@contoso.com' $sam
        $cases = [ordered]@{ 'choose admin or viewer' = (Person 'a@contoso.com' '' 'records'); 'choose a person or a group' = (Person 'a@contoso.com' '' viewer 'SECRET'); 'work email' = (Person 'SECRET' '' viewer); 'object ID is not written' = (Person 'a@contoso.com' 'SECRET' viewer); 'needs its object ID' = (Person 'SECRET' '' viewer group); 'does not know' = ((Person 'a@contoso.com' '' viewer) + @{ SECRET = 1 }); 'on the list twice' = (Person 'Sam@contoso.com' $kim viewer); 'not written the right way' = 'SECRET' }
        foreach ($k in $cases.Keys) { $a = Send-List $me, $cases[$k]; Assert-Equal $a.StatusCode 400 $k; Assert-True (($a.Json.problems -join '|') -match $k) "$k : $($a.Body)"; Assert-True ("$($a.Body)$script:Log" -notmatch 'SECRET') $k }
        Assert-Equal (Send-Change BuilderAccess @{ access = @{ people = @($me); viewerRecords = $true } }).StatusCode 400
        Assert-Equal (Send-List (@($me) + @(1..200 | ForEach-Object { Person "p$_@contoso.com" '' viewer }))).StatusCode 400; Assert-Equal (Send-List (@($me) + @(1..199 | ForEach-Object { Person "p$_@contoso.com" '' viewer }))).StatusCode 200
    }
    It 'does not undo what another admin saved while this page was open' {
        Reset-Azure; $old = (Invoke-Function BuilderData).Json.accessEtag; Assert-Equal $old (Get-Tag); $me = Person 'sam@contoso.com' $sam
        $a = Send-List $me, (Person 'lee@contoso.com' $lee viewer) -Tag $old; Assert-Equal $a.StatusCode 200 $a.Body; Assert-Equal $a.Json.etag (Get-Tag); $now = Get-Blob 'access.json'
        foreach ($t in $old, '', $null) { Assert-Equal (Send-List $me -Tag $t).StatusCode 409 "[$t]" }; Assert-Equal (Get-Blob 'access.json') $now; Assert-Equal (Send-List $me -Tag $a.Json.etag).StatusCode 200
    }
    It 'does not overwrite a change made at the same moment' {
        Reset-Azure; & $mod { $script:Before = { param($u) Set-Fake $u ([Text.Encoding]::UTF8.GetBytes('{"people":[]}')) } }; Assert-Equal (Send-List (Person 'sam@contoso.com' $sam)).StatusCode 409; Assert-Equal (Get-Blob 'access.json') '{"people":[]}'
    }
}
Describe 'The rules in the live page app' {
    It 'loads from the package the deploy script makes, without anything that only Windows has' {
        $to = Join-Path ([IO.Path]::GetTempPath()) "td-$([guid]::NewGuid())"
        try {
            [void](New-Item -ItemType Directory "$to\LiveView" -Force); Copy-Item "$root\Relay\Modules" "$to\LiveView" -Recurse; Copy-TdClientRule "$root\Client" "$to\LiveView\Modules\Touchdown.Relay"
            Assert-Equal ((Get-ChildItem "$to\LiveView\Modules\Touchdown.Relay\Client" -File).Name -join ',') 'Touchdown.Checks.ps1,Touchdown.Config.ps1,touchdown.schema.json'
            $say = & (Get-Process -Id $PID).Path -NoProfile -Command "Import-Module '$to\LiveView\Modules\Touchdown.Relay'; `$t = [IO.File]::ReadAllText('$root\touchdown.json'); @(Test-TdChecklist `$t (`$t | ConvertFrom-Json)).Count; @(Test-TdChecklist '{}' `$null).Count -gt 0; (& (Get-Module Touchdown.Relay) { (Get-TdClientRule).ExportedCommands.Count; `$script:ClientRule.SessionState.PSVariable.GetValue('Folder') -replace '\\', '/' })"
            Assert-Equal (($say | Select-Object -First 3) -join ',') '0,True,0'; Assert-True ($say[3] -like '*/LiveView/Modules/Touchdown.Relay/Client') $say[3]
        } finally { Remove-Item $to -Recurse -Force }
        # At load time these files may only define functions and plain values. That is what makes them safe to load on Linux.
        foreach ($f in 'Touchdown.Checks.ps1', 'Touchdown.Config.ps1') {
            $ast = [Management.Automation.Language.Parser]::ParseFile("$root\Client\$f", [ref]$null, [ref]$null)
            foreach ($s in $ast.EndBlock.Statements) { if ($s -isnot [Management.Automation.Language.FunctionDefinitionAst]) { Assert-True ($s -is [Management.Automation.Language.AssignmentStatementAst] -and -not $s.FindAll({ $args[0] -is [Management.Automation.Language.CommandAst] -or $args[0] -is [Management.Automation.Language.InvokeMemberExpressionAst] }, $true).Count) "$f line $($s.Extent.StartLineNumber)" } }
        }
    }
    It 'does not let the computer code replace our own helpers' { [void](& $mod { Get-TdClientRule }); Assert-True (-not (Get-Command Read-TdConfig -ErrorAction SilentlyContinue)); Assert-True ((& $mod { ${function:Get-TdProp} }) -match 'IDictionary') }
}
Describe 'Azure' {
    $plan = Get-Content "$root\Azure\azuredeploy.json" -Raw | ConvertFrom-Json -Depth 60
    It 'lets the live page app write next to the checklist, only there, and never delete' {
        $live = @($plan.resources | Where-Object { $_.type -like '*roleAssignments' -and "$($_.properties.principalId)" -match "variables\('live'\)" }); Assert-Equal $live.Count 4
        Assert-Equal (($live.scope | Sort-Object) -join ',') "[concat('Microsoft.KeyVault/vaults/', variables('vault'))],[variables('configScope')],[variables('recordScope')],[variables('testScope')]"
        $c = $live | Where-Object scope -eq "[variables('configScope')]"; Assert-True ($c.properties.roleDefinitionId -match 'config-writer'); Assert-True (($live | Where-Object scope -eq "[variables('recordScope')]").properties.roleDefinitionId -match 'roleBlobReader')
        $role = @($plan.resources | Where-Object { $_.type -like '*roleDefinitions' -and $_.name -match 'config-writer' })[0].properties.permissions[0]; Assert-Equal @($role.actions).Count 0; Assert-Equal (($role.dataActions | ForEach-Object { $_ -replace '.*/blobs/' }) -join ',') 'read,write,add/action'
        Assert-Equal @($plan.resources | Where-Object { "$($_.properties.roleDefinitionId)" -match 'config-writer' }).Count 1
    }
    It 'still makes everyone sign in, and asks only for groups added to the app' {
        $auth = $plan.resources | Where-Object name -like '*authsettingsV2*'; Assert-Equal $auth.properties.globalValidation.requireAuthentication $true
        foreach ($app in $null, [pscustomobject]@{ web = [pscustomobject]@{ redirectUris = @('https://a.example') } }) { Assert-Equal (New-TdSignInBody -App $app -Address 'https://b.example').groupMembershipClaims 'ApplicationGroup' }
        $t = Get-Content "$root\Azure\Deploy-TouchdownRelay.ps1" -Raw; Assert-Equal ([regex]::Matches($t, 'appRoleAssignmentRequired = \$true').Count) 2; Assert-True ($t -notmatch 'appRoleAssignmentRequired = \$false')
    }
    It 'makes the first admin once, and never touches a list that is there' {
        $key = ConvertTo-SecureString 'x' -AsPlainText -Force; $script:Codes = [Collections.Generic.Queue[int]]::new(); $script:Asked = @()
        function Invoke-TdConfigFile { param($StorageName, $Token, $Name, $Header, $Body) $script:Asked += , @($Name, $Header, $Body); [pscustomobject]@{ StatusCode = $script:Codes.Dequeue() } }
        403, 201 | ForEach-Object { $script:Codes.Enqueue($_) }; Assert-Equal (Add-TdFirstAdmin 'recs' $key 'sam@contoso.com' $sam -Seconds 0 6>$null) $true; Assert-Equal $script:Asked.Count 2
        Assert-Equal $script:Asked[1][0] 'access.json'; Assert-Equal $script:Asked[1][1]['If-None-Match'] '*'; $x = ConvertFrom-TdAccess ([Text.Encoding]::UTF8.GetString($script:Asked[1][2]) | ConvertFrom-Json -AsHashtable); Assert-Equal $x.Problems.Count 0 'the page can read it'; Assert-Equal "$($x.Access.people.id) $($x.Access.people.role)" "$sam admin"
        $script:Codes.Enqueue(409); Assert-Equal (Add-TdFirstAdmin 'recs' $key 'sam@contoso.com' $sam) $false
        $script:Codes.Enqueue(500); Assert-Throws { Add-TdFirstAdmin 'recs' $key 'sam@contoso.com' $sam } '*HTTP 500*'
    }
    It 'adds an admin and leaves the others alone' {
        $was = [pscustomobject]@{ people = @([pscustomobject]@{ name = 'kim@contoso.com'; id = $kim; kind = 'user'; role = 'viewer' }, [pscustomobject]@{ name = 'IT'; id = $staff; kind = 'group'; role = 'admin' }, [pscustomobject]@{ name = 'sam@contoso.com'; id = $lee; kind = 'user'; role = 'viewer' }) }
        $r = Add-TdAdminEntry $was 'sam@contoso.com' $sam; Assert-Equal $r.Changed $true; Assert-Equal (($r.Access.people | ForEach-Object { "$($_.name) $($_.id) $($_.role)" }) -join ',') "kim@contoso.com $kim viewer,IT $staff admin,sam@contoso.com $sam admin"
        Assert-Equal (Add-TdAdminEntry $r.Access 'sam@contoso.com' $sam).Changed $false; Assert-Equal (Add-TdAdminEntry $was 'kim@contoso.com' $kim).Access.people.Count 3
    }
}
} finally {
    foreach ($k in $keepEnv.Keys) { [Environment]::SetEnvironmentVariable($k, $keepEnv[$k]) }
    $env:PSModulePath = $oldPath; Remove-Module Touchdown.Relay -Force
    Remove-Item function:global:Push-OutputBinding -ErrorAction SilentlyContinue; Remove-Variable TdAnswer -Scope Global -ErrorAction SilentlyContinue
}
