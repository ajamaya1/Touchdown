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
    $script:Blobs = @{}; $script:Down = $false; $script:Puts = [Collections.Generic.List[object]]::new(); $script:Tag = 0; $script:Before = $null; $script:Always = $null; $script:Deny = ''; $script:Rows = @()
    function script:Get-TdStorageHeader { @{} }
    function script:Get-TdTrouble { }
    function script:Get-TdLiveRow { param($Days) $script:Rows }
    function script:Get-TdWaitingRow { }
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
            if ($script:Always) { & $script:Always $Uri }
            if ($script:Deny -and $Uri -like $script:Deny) { return & $say 403 }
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
        if ($script:Deny -and $Uri -like $script:Deny -and -not $script:Always) { return & $say 403 }
        if (-not $b) { return & $say 404 }
        & $say 200 $b.Bytes @{ ETag = @($b.ETag); 'Last-Modified' = @($b.When.ToString('R')); 'x-ms-meta-who' = @($b.Who) }
    }
}

$sam = '11111111-1111-1111-1111-111111111111'; $kim = '22222222-2222-2222-2222-222222222222'; $lee = '33333333-3333-3333-3333-333333333333'
$staff = 'aaaaaaaa-0000-0000-0000-000000000001'; $desk = 'aaaaaaaa-0000-0000-0000-000000000002'
$at = 'https://recs.blob.core.windows.net/touchdown-config/'; $lists = 'https://recs.blob.core.windows.net/touchdown-access/'; $good = [IO.File]::ReadAllText("$root\touchdown.json").Replace('CHANGE-ME', 'contoso')
$ids = 'http://schemas.microsoft.com/identity/claims/objectidentifier'

# The access list and the alert places have a container of their own.
function Get-Place { param($Name) if ($Name -match '^(history/)?(access|alerts)[.-]') { "$lists$Name" } else { "$at$Name" } }
function Set-Blob { param($Name, $Text) & $mod { param($u, $t) Set-Fake $u ([Text.Encoding]::UTF8.GetBytes($t)) } (Get-Place $Name) $Text }
function Get-Blob { param($Name) & $mod { param($u) if ($script:Blobs[$u]) { [Text.Encoding]::UTF8.GetString($script:Blobs[$u].Bytes) } } (Get-Place $Name) }
function Get-BlobNames { & $mod { $script:Blobs.Keys -replace '^https://[^/]+/[^/]+/' | Sort-Object } }
function Person { param($Name, $Id, $Role = 'admin', $Kind = 'user') $p = [ordered]@{ name = $Name; kind = $Kind; role = $Role }; if ($Id) { $p.id = $Id }; $p }
function Invite { param($Name, [double]$Days, $Role = 'admin') $p = Person $Name '' $Role; $p.addedBy = $sam; $p.addedUtc = [DateTime]::UtcNow.AddDays(-$Days).ToString('yyyy-MM-ddTHH:mm:ssZ'); $p }          # added this many days ago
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
    param($Name, $Headers = (New-SignIn), $Query = @{}, $Params = @{}, $Body, $From = "$root\LiveView", $Method, $Url)
    $global:TdAnswer = $null; $h = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase); foreach ($k in $Headers.Keys) { $h[$k] = $Headers[$k] }
    $script:Log = (& "$From\$Name\run.ps1" -Request ([pscustomobject]@{ Method = $Method; Url = $Url; Headers = $h; Query = $Query; Params = $Params; RawBody = $Body }) *>&1 | ForEach-Object { "$_" }) -join "`n"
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
$all = @(@('Me', 'get'), @('Live', 'get'), @('Record', 'get'), @('Negotiate', 'post'), @('Page', 'get'), @('Wall', 'get'), @('Builder', 'get'), @('BuilderData', 'get'), @('BuilderVersion', 'get'), @('BuilderPublish', 'post'), @('BuilderAccess', 'post'), @('BuilderAlerts', 'get'), @('BuilderAlertSave', 'post'), @('BuilderAlertRemove', 'post'), @('BuilderAlertTest', 'post'), @('BuilderReport', 'post'), @('BuilderApps', 'post'))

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
    It 'lets nobody in when there is no list, and says what the admin must do' {
        Reset-Azure; & $mod { param($u) $script:Blobs.Remove($u) } "${lists}access.json"
        foreach ($f in $all) { $a = Send-Change $f[0] '{}'; Assert-Equal $a.StatusCode 403 $f[0]; Assert-True ($a.Body -match 'no admin.*Set-TouchdownAdmin\.ps1') "$($f[0]) $($a.Body)" }; Assert-True ($script:Log -match 'WARN|Set-TouchdownAdmin') $script:Log
        Assert-Equal (Send-Change BuilderAccess @{ access = @{ people = @(Person 'sam@contoso.com' $sam) } }).StatusCode 403 'nobody can make themselves the first admin'; Assert-True ('access.json' -notin (Get-BlobNames))
    }
    It 'gives nobody a role when storage is down or the list is damaged' {
        Reset-Azure; & $mod { $script:Down = $true }; foreach ($f in $all) { $a = Send-Change $f[0] '{}'; Assert-Equal $a.StatusCode 503 $f[0]; Assert-True ($a.Body -notmatch 'storage|blob') }
        Reset-Azure; foreach ($bad in '', 'x', '[]', '{}', '{"people":{}}', '{"people":[{"name":"sam@contoso.com","kind":"user","role":"owner"}]}', '{"people":[{"name":"sam@contoso.com","kind":"user","role":"records"}]}', '{"people":[],"viewerRecords":true}') { Set-Blob 'access.json' $bad; Assert-Equal (Get-Role) 503 $bad }
    }
    It 'refuses someone who is not on the list' { Reset-Azure; $h = New-SignIn $lee 'lee@contoso.com'; foreach ($f in $all) { Assert-Equal (Send-Change $f[0] '{}' $h).StatusCode 403 $f[0] } }
    It 'says who you are and nothing more' { Reset-Azure; Assert-Equal (Invoke-Function Me).Body '{"name":"sam@contoso.com","role":"admin"}'; Assert-Equal (Invoke-Function Me (New-SignIn $kim 'kim@contoso.com')).Body '{"name":"kim@contoso.com","role":"viewer"}' }
    It 'gives the admin role to someone who was invited by address, once, and ties it to their id' {
        Reset-Azure; Set-List (Person 'sam@contoso.com' $sam), (Invite 'lee@contoso.com' 6.9); $lees = New-SignIn $lee 'lee@contoso.com'
        Assert-Equal (Get-Role $lees) 'admin'; Assert-True ($script:Log -match "(?m)^AUDIT \S+ $lee access-id invitation used, admin, invited by $sam$") $script:Log; Assert-True ($script:Log -notmatch 'contoso')
        $p = (Get-Blob 'access.json' | ConvertFrom-Json -DateKind String).people[1]; Assert-Equal "$($p.id) $($p.role) $($p.addedBy)" "$lee admin $sam"; Assert-True ([bool]$p.addedUtc) 'who added them, and when, stays'
        Assert-Equal (Get-Role $lees) 'admin'; Assert-True ($script:Log -notmatch 'AUDIT') 'used once'; Assert-Equal (Get-Role (New-SignIn $kim 'lee@contoso.com')) 403 'the address went to somebody else'
        Reset-Azure; Set-List (Person 'sam@contoso.com' $sam), (Invite 'lee@contoso.com' 1); Assert-Equal (Invoke-Function BuilderData $lees).StatusCode 200 'the first page they open works right away'
    }
    It 'counts an invitation as viewer after 7 days, or with a date that cannot be right' {
        foreach ($days in 7.1, 400, -1) {
            Reset-Azure; Set-List (Person 'sam@contoso.com' $sam), (Invite 'lee@contoso.com' $days); $a = Invoke-Function BuilderAccess -Method GET; Assert-Equal $a.Json.access.people[1].expired $true "$days"; Assert-True ($null -eq $a.Json.access.people[0].expired); Assert-Equal (Invoke-Function BuilderData).Json.access.people[1].expired $true
            Assert-Equal (Send-Change BuilderAccess '{}' (New-SignIn $lee 'lee@contoso.com')).StatusCode 403; Assert-True ($script:Log -match "AUDIT \S+ $lee access-id filled in, viewer\. The invitation as admin ran out") $script:Log
            $p = (Get-Blob 'access.json' | ConvertFrom-Json).people[1]; Assert-Equal "$($p.id) $($p.role)" "$lee viewer"
        }
        Reset-Azure; Set-List (Person 'sam@contoso.com' $sam), (Invite 'lee@contoso.com' 6); Assert-True ($null -eq (Invoke-Function BuilderAccess -Method GET).Json.access.people[1].expired) 'still good'
        Set-List (Person 'sam@contoso.com' $sam), (Person 'lee@contoso.com' '' viewer); Assert-True ($null -eq (Invoke-Function BuilderAccess -Method GET).Json.access.people[1].expired) 'a viewer never runs out'
    }
    It 'counts an admin line from before, without a date, as run out unless it is the only admin' {
        $lees = New-SignIn $lee 'lee@contoso.com'; Reset-Azure; Set-List (Person 'sam@contoso.com' $sam), (Person 'lee@contoso.com' '' admin); Assert-Equal (Invoke-Function BuilderAccess -Method GET).Json.access.people[1].expired $true; Assert-Equal (Get-Role $lees) 'viewer'
        Reset-Azure; Set-List (Person 'kim@contoso.com' $kim viewer), (Person 'lee@contoso.com' '' admin); Assert-Equal (Get-Role $lees) 'admin' 'so nobody is locked out'; Assert-True ($script:Log -match "$lee access-id invitation used, admin")
        Assert-Equal (Get-Blob 'access.json' | ConvertFrom-Json).people[1].id $lee; Assert-Equal (Get-Role $lees) 'admin'; Assert-Equal (Get-Role (New-SignIn $sam 'lee@contoso.com')) 403 'it works once'
    }
    It 'gives no admin role by invitation while the id cannot be saved' {
        Reset-Azure; Set-List (Person 'sam@contoso.com' $sam), (Invite 'lee@contoso.com' 1); $lees = New-SignIn $lee 'lee@contoso.com'; & $mod { $script:Before = { throw 'no answer' } }
        Assert-Equal (Get-Role $lees) 'viewer' 'otherwise it would work for more than one person'; Assert-True ($script:Log -match 'their ID could not be saved'); & $mod { $script:PinAfter = [DateTime]::MinValue }; Assert-Equal (Get-Role $lees) 'admin' 'the next time'
    }
    It 'works for one of two people who come at the same moment, and for two requests of one person' {
        foreach ($x in @($kim, '403'), @($lee, 'admin')) {
            Reset-Azure; Set-List (Person 'sam@contoso.com' $sam), (Invite 'lee@contoso.com' 1); $text = @{ people = @((Person 'sam@contoso.com' $sam), (Person 'lee@contoso.com' $x[0])) } | ConvertTo-Json -Depth 5
            & $mod { param($t) $script:Theirs = $t; $script:Before = { Set-Fake 'https://recs.blob.core.windows.net/touchdown-access/access.json' ([Text.Encoding]::UTF8.GetBytes($script:Theirs)) } } $text          # right after this request read the list
            Assert-Equal "$(Get-Role (New-SignIn $lee 'lee@contoso.com'))" $x[1]
        }
    }
    It 'lets the line with their own id decide, not an invitation to another address of theirs' {
        Reset-Azure; Set-List (Person 'sam@contoso.com' $sam), (Person 'lee.old@contoso.com' $lee viewer), (Invite 'lee@contoso.com' 1); Assert-Equal (Get-Role (New-SignIn $lee 'lee@contoso.com')) 'viewer'
    }
    It 'does not take away what a group gives because of such a line' {
        Reset-Azure; Set-List (Person 'sam@contoso.com' $sam), (Person 'IT' $staff admin group), (Person 'lee@contoso.com' '' admin); $h = New-SignIn $lee 'lee@contoso.com' $staff
        Assert-Equal (Get-Role $h) 'admin'; Assert-Equal (Get-Role $h) 'admin'; Assert-Equal (Get-Blob 'access.json' | ConvertFrom-Json).people[2].role 'admin'
    }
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
Describe 'Moving the access list to its own container' {
    function Set-Old { param($Text = (@{ people = @((Person 'sam@contoso.com' $sam), (Person 'kim@contoso.com' $kim viewer)) } | ConvertTo-Json -Depth 5), $Who = $kim) Reset-Azure; & $mod { param($new, $old, $t, $w) $script:Blobs.Remove($new); Set-Fake $old ([Text.Encoding]::UTF8.GetBytes($t)) $w } "${lists}access.json" "${at}access.json" $Text $Who }
    function Get-Old { & $mod { param($u) [Text.Encoding]::UTF8.GetString($script:Blobs[$u].Bytes) } "${at}access.json" }
    It 'copies it once, byte for byte, and leaves the old one unused' {
        Set-Old; $was = Get-Old; Assert-Equal (Get-Role) 'admin'; Assert-Equal (Get-Blob 'access.json') $was; Assert-Equal (Get-Old) $was; Assert-Equal (& $mod { param($u) $script:Blobs[$u].Who } "${lists}access.json") $kim
        [void](Get-Role); Assert-Equal (& $mod { $script:Puts.Count }) 1 'once'
        & $mod { param($u) Set-Fake $u ([Text.Encoding]::UTF8.GetBytes('{"people":[]}')) } "${at}access.json"; Assert-Equal (Get-Role) 'admin' 'the old one is not read again'
    }
    It 'never brings back an old list when the new one cannot be read or is damaged' {
        Set-Old; Set-Blob 'access.json' 'broken'; Assert-Equal (Get-Role) 503
        Set-Old; & $mod { $script:Deny = '*/touchdown-access/*' }; try { Assert-Equal (Get-Role) 503 'not allowed to read is not the same as not there' } finally { & $mod { $script:Deny = '' } }
    }
    It 'takes the list of the server that was first, with what an admin changed there' {
        Set-Old; & $mod { $script:Before = { param($u) Set-Fake $u ([Text.Encoding]::UTF8.GetBytes('{"people":[{"name":"kim@contoso.com","id":"22222222-2222-2222-2222-222222222222","kind":"user","role":"admin"}]}')) } }
        Assert-Equal (Get-Role) 403 'taken off the list in the meantime'; Assert-Equal (Get-Role (New-SignIn $kim 'kim@contoso.com')) 'admin'
    }
    It 'still lets people in when it cannot be copied, but changes nothing' {
        foreach ($how in { throw 'no answer' }, { $script:Deny = '*/touchdown-access/*' }) {
            Set-Old; $was = Get-Old; & $mod { param($h) $script:Always = $h } $mod.NewBoundScriptBlock($how)
            try {
                Assert-Equal (Get-Role) 'admin' "$how"; Assert-True ($script:Log -match 'could not be moved') $script:Log; $e = (Invoke-Function BuilderData).Json.accessEtag; & $mod { $script:Deny = '' }
                $a = Send-Change BuilderAccess @{ access = @{ people = @(Person 'sam@contoso.com' $sam) }; etag = $e }; Assert-Equal $a.StatusCode 503 $a.Body; Assert-True ($a.Json.message -match 'Deploy-TouchdownRelay'); Assert-Equal (Get-Old) $was; Assert-Equal (Get-Blob 'access.json') $null
            } finally { & $mod { $script:Always = $null; $script:Deny = '' } }
        }
        Assert-Equal (Get-Role) 'admin'; Assert-True ([bool](Get-Blob 'access.json')) 'the next time it works'
    }
    It 'lets nobody in from the old place when the move is complete, also when the new list is gone' {
        Set-Old; & $mod { param($u) Set-Fake $u ([Text.Encoding]::UTF8.GetBytes('{"moved":true}')) } "${lists}moved/access.json"; $a = Invoke-Function Me; Assert-Equal $a.StatusCode 403; Assert-True ($a.Body -match 'no admin.*Set-TouchdownAdmin\.ps1') $a.Body; Assert-Equal (Get-Blob 'access.json') $null
    }
    It 'does the same for the alert places, in the relay too' {
        $get = { param($Moved) Reset-Azure; & $mod { param($o, $m, $y) Set-Fake $o ([Text.Encoding]::UTF8.GetBytes('{"places":[]}')); if ($y) { Set-Fake $m ([Text.Encoding]::UTF8.GetBytes('{"moved":true}')) }; $l = Get-TdPlaceList; if ($null -eq $l) { 'none' } else { 'the old one' } } "${at}alerts.json" "${lists}moved/alerts.json" $Moved }
        Assert-Equal (& $get $false) 'the old one'; Assert-Equal (& $get $true) 'none'
    }
    It 'leaves a damaged one where it is' { Set-Old 'broken'; Assert-Equal (Get-Role) 503; Assert-Equal (Get-Blob 'access.json') $null }
}
Describe 'The live data as gzip' {
    $row = [pscustomobject]@{ PartitionKey = 'd'; RowKey = 'r1'; DeviceName = 'PC-1'; Serial = 'S'; User = 'pat@contoso.com'; State = 'setup'; StartedUtc = '2026-12-19T15:00:00Z'; FinishedUtc = ''; LastSeenUtc = '2026-12-19T15:05:00Z'; LastSeq = 2; NewsSeq = 2; OsBuild = '1'; ChecksJson = '[]'
        AcceptedUtc = ''; DeclinedUtc = ''; Decision = ''; DeclineCount = 0; RecordId = ''; AboutJson = '{}'; SetupLogJson = ''; LogJson = '' }
    function Get-Live { param($Accept, $Letters, $Key = 'Accept-Encoding')
        Reset-Azure; $row.LogJson = ConvertTo-Json -Compress @(@{ seq = 2; timeUtc = '2026-12-19T15:03:00Z'; type = 'info'; itemId = ''; status = ''; detail = 'Zoë ' + 'x' * $Letters }); & $mod { param($r) $script:Rows = @($r) } $row
        $h = New-SignIn; if ($null -ne $Accept) { $h[$Key] = $Accept }; Invoke-Function Live $h @{ log = 'r1' }
    }
    It 'is gzip when the browser asks, and unzips to the same text' {
        foreach ($key in 'Accept-Encoding', 'accept-encoding') {
            $a = Get-Live 'gzip, deflate, br' 5000 $key; Assert-Equal $a.StatusCode 200; Assert-Equal $a.Headers['Content-Encoding'] 'gzip' $key; Assert-Equal $a.Headers['Vary'] 'Accept-Encoding'; Assert-Equal $a.Headers['Cache-Control'] 'no-store'; Assert-Equal $a.ContentType 'application/json; charset=utf-8'
            Assert-True ($a.Body -is [byte[]]) 'bytes'; Assert-True ($a.Body.Length -lt 4000) "$($a.Body.Length)"
            $text = [IO.StreamReader]::new([IO.Compression.GZipStream]::new([IO.MemoryStream]::new($a.Body), [IO.Compression.CompressionMode]::Decompress), [Text.Encoding]::UTF8).ReadToEnd()
            $plain = (Get-Live $null 5000).Body; $same = { param($t) $t -replace '"(ageMs|serverUtc)":("[^"]*"|\d+)' }; Assert-Equal (& $same $text) (& $same $plain); Assert-Equal ($text | ConvertFrom-Json).runs[0].log[0].detail ('Zoë ' + 'x' * 5000)
        }
    }
    It 'works when the headers tell big and small letters apart' {
        Reset-Azure; [void](Get-Live $null 5000); $h = [Collections.Generic.Dictionary[string, string]]::new(); foreach ($e in (New-SignIn).GetEnumerator()) { $h[$e.Key] = $e.Value }; $h['accept-encoding'] = 'gzip'
        $global:TdAnswer = $null; & "$root\LiveView\Live\run.ps1" -Request ([pscustomobject]@{ Headers = $h; Query = @{ log = 'r1' } }); Assert-Equal $global:TdAnswer.Headers['Content-Encoding'] 'gzip'
    }
    It 'is plain when the browser does not ask' { foreach ($x in $null, '', 'br', 'identity') { $a = Get-Live $x 5000; Assert-True ($a.Body -is [string]) "$x"; Assert-Equal $a.Headers['Content-Encoding'] $null; Assert-Equal $a.Json.runs[0].runId 'r1' } }
    It 'is plain when it is small' { $a = Get-Live 'gzip' 10; Assert-True ($a.Body -is [string]); Assert-True ($a.Body.Length -le 4000); Assert-Equal $a.Headers['Content-Encoding'] $null }
}
Describe 'A sign-in from another tenant' {
    $ours = 'cccccccc-0000-0000-0000-000000000001'; $other = 'cccccccc-0000-0000-0000-000000000002'
    function Set-Token { param($Text) & $mod { param($t) $script:Tokens['https://storage.azure.com/'] = @{ Token = $t; Expires = [DateTimeOffset]::UtcNow.AddHours(1) } } $Text }
    function New-Token { param($Claims) 'e30.' + (ConvertTo-Header $Claims).TrimEnd('=').Replace('+', '-').Replace('/', '_') + '.c2ln' }
    function From { param($Tenant, $Type = 'http://schemas.microsoft.com/identity/claims/tenantid') New-SignIn -More @{ typ = $Type; val = $Tenant } }
    try {
        It 'is refused when the app knows its own tenant, and the warning has only an id' {
            Reset-Azure; Set-Token (New-Token @{ tid = $ours; x = 'a?>~' })
            foreach ($type in 'tid', 'http://schemas.microsoft.com/identity/claims/tenantid') { Assert-Equal (Get-Role (From $ours $type)) 'admin'; Assert-Equal (Get-Role (From $ours.ToUpper() $type)) 'admin'; Assert-Equal (Get-Role (From $other $type)) 403; Assert-True ($script:Log -match "$sam signed in from another tenant" -and $script:Log -notmatch 'contoso') $script:Log }
            Set-List (Person 'sam@contoso.com' $sam), (Invite 'lee@contoso.com' 1); $was = Get-Blob 'access.json'
            Assert-Equal (Get-Role (New-SignIn $lee 'lee@contoso.com' -More @{ typ = 'tid'; val = $other })) 403; Assert-Equal (Get-Blob 'access.json') $was 'an invitation cannot be used from another tenant'
        }
        It 'locks nobody out when one of the two is not known' {
            $store = & $mod { Get-TdStore 'TenantUnknown' }; $said = { ([regex]::Matches($script:Log, 'could not be compared')).Count }; $store.Data = $null
            Reset-Azure; Assert-Equal (Get-Role) 'admin' 'no tenant in the sign-in'; Assert-Equal (& $said) 1; Assert-True ($script:Log -notmatch 'contoso|AUDIT') $script:Log
            Assert-Equal (Get-Role) 'admin'; Assert-Equal (& $said) 0 'said once for each process'
            foreach ($t in 'opaque', 'a.b.c', 'a.!!.c', (New-Token @{ x = 1 }), (New-Token @{ tid = 'x' })) { Set-Token $t; Assert-Equal (Get-Role (From $other)) 'admin' $t }
        }
    } finally { & $mod { $script:Tokens.Remove('https://storage.azure.com/') } }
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
        $a = Invoke-Function Record $viewer -Params @{ id = $record }; Assert-Equal $a.StatusCode 403; Assert-True ($a.Body -notmatch 'the record'); Assert-True ($script:Log -match "(?m)^AUDIT \S+Z $kim record $record refused 403$") $script:Log
        $a = Invoke-Function Record $viewer -Params @{ id = "x`nAUDIT fake" }; Assert-Equal $a.StatusCode 403; Assert-True ($script:Log -match "(?m)^AUDIT \S+Z $kim record refused 403$") $script:Log; Assert-True ($script:Log -notmatch 'fake') 'only a number that is written like one'
        $a = Invoke-Function Record (New-SignIn $lee 'lee@contoso.com') -Params @{ id = $record }; Assert-Equal $a.StatusCode 403; Assert-True ($script:Log -match "AUDIT \S+Z $lee record $record refused 403") $script:Log
        Set-List (Person 'sam@contoso.com' $sam), (Person 'IT' $staff admin group); $a = Invoke-Function Record (New-SignIn $lee 'lee@contoso.com' $staff) -Params @{ id = $record }; Assert-Equal $a.StatusCode 200; Assert-True ($script:Log -match "(?m)^AUDIT \S+Z $lee record $record, admin through group $staff$") $script:Log; Set-List (Person 'sam@contoso.com' $sam), (Person 'kim@contoso.com' $kim viewer)
        $a = Invoke-Function Record -Params @{ id = $record }; Assert-Equal $a.StatusCode 200; Assert-Equal $a.Body '<p>the record</p>'; Assert-Equal $a.ContentType 'text/html; charset=utf-8'; Assert-Equal $a.Headers['Content-Security-Policy'] "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'"
        Assert-Equal ([regex]::Matches($script:Log, "AUDIT \d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ $sam record $record").Count) 1; Assert-True ($script:Log -notmatch 'contoso')
        $a = Invoke-Function Record -Params @{ id = "x`nAUDIT fake" }; Assert-Equal $a.StatusCode 404; Assert-True ($script:Log -notmatch 'AUDIT')
    }
    It 'refuses a viewer on every builder address' { Reset-Azure; foreach ($f in 'BuilderData', 'BuilderVersion', 'BuilderPublish', 'BuilderAccess', 'BuilderAlerts', 'BuilderAlertSave', 'BuilderAlertRemove', 'BuilderAlertTest', 'BuilderReport', 'BuilderApps') { Assert-Equal (Send-Change $f '{}' $viewer).StatusCode 403 $f } }
}
Describe 'The pages' {
    # The real run.ps1 files with small stand-ins for the pages and the two shared files.
    $site = "$TestDrive\LiveView"; $marks = '<style>/*td-shared-css*/ p{}</style><script>/*td-shared-js*/ go()</script>'
    function New-Site {
        param([hashtable]$Change = @{}); Remove-Item $site -Recurse -Force -ErrorAction SilentlyContinue
        $files = @{ 'Shared\td.css' = ':root{--x:1} /* not the /*td-shared-js*/ one */'; 'Shared\td.js' = "const td = '`$1 `$& /*td-shared-css*/';"; 'Shared\sign.css' = '.sign{} /*td-shared-css*/'; 'Shared\sign.js' = 'const sign = 1;'; 'Page\index.html' = "live $marks"; 'Builder\index.html' = "builder $marks"; 'Wall\index.html' = "wall $marks" }
        foreach ($k in $Change.Keys) { $files[$k] = $Change[$k] }
        foreach ($k in $files.Keys) { [void](New-Item -ItemType Directory (Split-Path "$site\$k") -Force); if ($null -ne $files[$k]) { [IO.File]::WriteAllText("$site\$k", $files[$k]) } }
        foreach ($n in 'Page', 'Builder', 'Wall') { Copy-Item "$root\LiveView\$n\run.ps1" "$site\$n" }; & $mod { $script:PageCache = @{} }
    }
    $made = "<style>:root{--x:1} /* not the /*td-shared-js*/ one */ p{}</style><script>const td = '`$1 `$& /*td-shared-css*/'; go()</script>"
    It 'pastes the shared styles and script into every page, and changes nothing else' {
        Reset-Azure; New-Site; foreach ($x in @('Page', 'live'), @('Builder', 'builder'), @('Wall', 'wall')) { $a = Invoke-Function $x[0] -From $site; Assert-Equal $a.StatusCode 200 $script:Log; Assert-Equal $a.Body "$($x[1]) $made"; Assert-Equal $a.ContentType 'text/html; charset=utf-8' }
    }
    It 'puts a page together once, and again when a file changed' {
        Reset-Azure; New-Site; [void](Invoke-Function Page -From $site); $key = & $mod { @($script:PageCache.Keys)[0] }; & $mod { param($k) $script:PageCache[$k].Text = 'kept' } $key; Assert-Equal (Invoke-Function Page -From $site).Body 'kept'
        [IO.File]::WriteAllText("$site\Shared\td.css", 'new{}'); (Get-Item "$site\Shared\td.css").LastWriteTimeUtc = [DateTime]::UtcNow.AddMinutes(1); Assert-True ((Invoke-Function Page -From $site).Body -match '<style>new\{\}')
    }
    It 'lets the browser of that person keep a page, and says when it is still the same' {
        Reset-Azure; New-Site; $a = Invoke-Function Page -From $site; $tag = $a.Headers['ETag']; Assert-True ($tag -cmatch '^W/"[0-9a-f]{32}"$') $tag; Assert-Equal $a.Headers['Cache-Control'] 'private, max-age=300'; Assert-Equal $a.Headers['Vary'] 'Accept-Encoding'
        foreach ($k in 'If-None-Match', 'if-none-match') { $h = New-SignIn $kim 'kim@contoso.com'; $h[$k] = $tag; $a = Invoke-Function Page $h -From $site; Assert-Equal $a.StatusCode 304 $k; Assert-Equal $a.Body ''; Assert-Equal $a.Headers['ETag'] $tag 'the same for every role'; Assert-True ($a.Headers['Content-Security-Policy'] -match "default-src 'none'") }
        $h = New-SignIn; $h['If-None-Match'] = 'W/"0"'; Assert-Equal (Invoke-Function Page $h -From $site).StatusCode 200
        $h = New-SignIn $lee 'lee@contoso.com'; $h['If-None-Match'] = $tag; $a = Invoke-Function Page $h -From $site; Assert-Equal $a.StatusCode 403 'who may see it comes first'; Assert-Equal $a.Headers['Cache-Control'] 'no-store'
        $set = Invoke-Function Builder -From $site; Assert-Equal $set.Headers['Cache-Control'] 'no-store' 'the Configurator is never kept'; Assert-True (-not $set.Headers['ETag']); $of = [regex]::Match((& $mod { param($p) (Get-TdPagePack $p (Get-TdPageHeader)['Content-Security-Policy']).ETag } "$site\Builder\index.html"), '"[^"]+"').Value
        $h = New-SignIn; $h['If-None-Match'] = "W/$of"; Assert-Equal (Invoke-Function Builder $h -From $site).StatusCode 200 'never "still the same"'
        [IO.File]::WriteAllText("$site\Shared\td.css", 'new{}'); (Get-Item "$site\Shared\td.css").LastWriteTimeUtc = [DateTime]::UtcNow.AddMinutes(1); $h = New-SignIn; $h['If-None-Match'] = $tag; $a = Invoke-Function Page $h -From $site; Assert-Equal $a.StatusCode 200 'a new version'; Assert-True ($a.Headers['ETag'] -cne $tag)
    }
    It 'sends a page as gzip when the browser can read it' {
        Reset-Azure; New-Site; $h = New-SignIn; $h['accept-encoding'] = 'gzip, deflate, br'; $a = Invoke-Function Page $h -From $site; Assert-True ($a.Body -is [byte[]]); Assert-Equal $a.Headers['Content-Encoding'] 'gzip'; Assert-Equal $a.ContentType 'text/html; charset=utf-8'
        Assert-Equal ([IO.StreamReader]::new([IO.Compression.GZipStream]::new([IO.MemoryStream]::new($a.Body), [IO.Compression.CompressionMode]::Decompress), [Text.Encoding]::UTF8).ReadToEnd()) "live $made"
        $real = & $mod { param($p) $script:PageCache = $null; Get-TdPagePack $p 'x' } "$root\LiveView\Page\index.html"; Assert-True ($real.Gzip.Length -lt 53000) "$($real.Gzip.Length)"
        $other = [powershell]::Create().AddScript({ param($m, $p) Import-Module $m; & (Get-Module Touchdown.Relay) { param($p) Get-TdPagePack $p 'x' } $p }).AddArgument("$root\Relay\Modules\Touchdown.Relay").AddArgument("$root\LiveView\Page\index.html"); try { Assert-True ([object]::ReferenceEquals(@($other.Invoke())[0].Gzip, $real.Gzip)) 'one copy for requests that run side by side' } finally { $other.Dispose() }
    }
    It 'tells the live page if instant updates are on, in a tag of its own' {
        Reset-Azure; New-Site @{ 'Page\index.html' = "push = /*td-push*/false; $marks" }; $off = Invoke-Function Page -From $site; Assert-True ($off.Body.StartsWith('push = /*td-push*/false;'))
        try { $env:TOUCHDOWN_SIGNALR = 'https://x.service.signalr.net'; $on = Invoke-Function Page -From $site } finally { $env:TOUCHDOWN_SIGNALR = '' }; Assert-True ($on.Body.StartsWith('push = true;')) $on.Body; Assert-True ($on.Headers['Content-Security-Policy'] -match 'wss://x\.service'); Assert-True ($on.Headers['ETag'] -cne $off.Headers['ETag'])
    }
    It 'never sends half a page, and says why in the log' {
        foreach ($x in @(@{ 'Shared\td.css' = $null }, 'td\.css'), @(@{ 'Shared\td.js' = $null }, 'td\.js'), @(@{ 'Page\index.html' = 'x /*td-shared-css*/' }, 'td\.js is in the page 0 times'), @(@{ 'Page\index.html' = "$marks /*td-shared-css*/" }, 'td\.css is in the page 2 times'), @(@{ 'Page\index.html' = $null }, 'index\.html'), @(@{ 'Shared\td.js' = '"</script>"' }, 'would end its own part'), @(@{ 'Shared\sign.js' = $null }, 'sign\.js'), @(@{ 'Page\index.html' = "$marks /*td-sign-css*/" }, 'sign\.js is in the page 0 times'), @(@{ 'Page\index.html' = "$marks /*td-sign-css*/ /*td-sign-js*/"; 'Shared\sign.css' = '</style>' }, 'sign\.css would end its own part')) {
            Reset-Azure; New-Site $x[0]; $a = Invoke-Function Page -From $site; Assert-Equal $a.StatusCode 500 $x[1]; Assert-True ($a.Body -match 'could not be shown' -and $a.Body -notmatch 'td\.|LiveView|<') $a.Body; Assert-True ($script:Log -match "The page Page could not be put together: .*$($x[1])") $script:Log
        }
        New-Site @{ 'Shared\td.css' = $null }; Assert-Equal (Invoke-Function Page (New-SignIn $lee 'lee@contoso.com') -From $site).StatusCode 403 'who may see it comes first'
    }
    It 'shows the live page to every role, and the builder to an admin' {
        Reset-Azure; $viewer = New-SignIn $kim 'kim@contoso.com'; New-Site; $a = Invoke-Function Page $viewer -From $site; Assert-Equal $a.StatusCode 200; Assert-Equal (Invoke-Function Wall $viewer -From $site).StatusCode 200; Assert-True ($a.Headers['Content-Security-Policy'] -match "frame-ancestors 'none'")
        $a = Invoke-Function Builder $viewer -From $site; Assert-Equal $a.StatusCode 302; Assert-Equal $a.Headers['Location'] '/live'
        $a = Invoke-Function Builder -From $site; Assert-Equal $a.StatusCode 200; Assert-True ($a.Headers['Content-Security-Policy'] -match "default-src 'none'.*connect-src 'self';.*; img-src data: blob:$")
    }
    It 'has the addresses from the plan' {
        $want = @{ Me = 'get api/me'; BuilderData = 'get api/builder'; BuilderVersion = 'get api/builder/version'; BuilderPublish = 'post api/builder/publish'; BuilderAccess = 'get post api/builder/access'; BuilderAlerts = 'get api/builder/alerts'; BuilderAlertSave = 'post api/builder/alerts'; BuilderAlertRemove = 'post api/builder/alerts/remove'; BuilderAlertTest = 'post api/builder/alerts/test'; BuilderReport = 'post api/builder/report'; BuilderApps = 'post api/builder/apps'; Builder = 'get builder'; Live = 'get live/data'; Board = 'get board'; Home = 'get /'; Settings = 'get settings'; LiveOlder = 'get live/older'; Metrics = 'get metrics'; MetricsData = 'get metrics/data'; Record = 'get record/{id}'; Negotiate = 'post negotiate'; Page = 'get live'; Wall = 'get wall' }
        foreach ($n in $want.Keys) { $b = (Get-Content "$root\LiveView\$n\function.json" -Raw | ConvertFrom-Json).bindings[0]; Assert-Equal "$($b.methods) $($b.route)" $want[$n] }
        Assert-Equal @(Get-ChildItem "$root\LiveView" -Directory | Where-Object { $_.Name -notin 'Modules', 'Shared', 'WallData', 'Tv', 'TvCode', 'TvData', 'WallTvs', 'WallTvList', 'WallTvAdd', 'WallTvExtend', 'WallTvPeople', 'WallTvChange', 'WallLibrary', 'WallTvRemove' }).Count $want.Count 'a new address needs a role check and a line here'
    }
}
Describe 'The short addresses' {
    $app = 'https://touchdown-live-ab12.azurewebsites.net'
    It 'send /board and / to /live and keep what came after the ?' {
        Reset-Azure; $run = '00000000-0000-4000-8000-000000000001'
        foreach ($f in 'Board', 'Home') {
            $a = Invoke-Function $f; Assert-Equal "$($a.StatusCode) $($a.Headers['Location']) $($a.Body)" '302 /live ' $f; Assert-Equal $a.Headers['Cache-Control'] 'no-store' 'or a browser remembers it for good'
            Assert-Equal (Invoke-Function $f -Query @{ run = $run }).Headers['Location'] "/live?run=$run"; Assert-Equal (Invoke-Function $f -Query ([ordered]@{ tab = 'help'; site = 'New York & Co' })).Headers['Location'] '/live?tab=help&site=New%20York%20%26%20Co'
            foreach ($bad in '//evil.example', "x`r`nSet-Cookie: a=b", '#@evil.example') { Assert-True ((Invoke-Function $f -Query @{ $bad = $bad }).Headers['Location'] -cmatch '\A/live\?[A-Za-z0-9%._~-]+=[A-Za-z0-9%._~-]+\z') $bad }
        }
        $a = Invoke-Function Page -Url "$app/live/?run=$run" -Query @{ run = $run }; Assert-Equal "$($a.StatusCode) $($a.Headers['Location'])" "302 /live?run=$run" 'the links in the page count from /live'
    }
    It 'send the old address /settings to the Configurator' {
        Reset-Azure; $a = Invoke-Function Settings; Assert-Equal "$($a.StatusCode) $($a.Headers['Location']) $($a.Body)" '302 /builder '; Assert-Equal $a.Headers['Cache-Control'] 'no-store'; Assert-Equal (Invoke-Function Settings -Query @{ tab = '//evil.example' }).Headers['Location'] '/builder?tab=%2F%2Fevil.example'
    }
    It 'let a page that was open during an update load itself again, and show a person the page' {
        Reset-Azure; $with = { param($More) $h = New-SignIn; foreach ($k in $More.Keys) { $h[$k] = $More[$k] }; Invoke-Function Page $h -Url "$app/live" }
        foreach ($old in @{ 'Sec-Fetch-Dest' = 'empty'; Accept = '*/*' }, @{ 'sec-fetch-dest' = 'empty' }, @{ accept = '*/*' }) { $a = & $with $old; Assert-Equal $a.StatusCode 401; Assert-Equal $a.Headers['Cache-Control'] 'no-store'; Assert-True ($a.Body -match 'Refresh it') }
        foreach ($new in @{ 'Sec-Fetch-Dest' = 'document'; Accept = 'text/html,*/*;q=0.8' }, @{ Accept = 'text/html,*/*;q=0.8' }, @{}) { $a = & $with $new; Assert-Equal $a.StatusCode 200 $script:Log; Assert-Equal $a.ContentType 'text/html; charset=utf-8' }
    }
    It 'open nothing to somebody without a sign-in, and no other address begins with /tv' {
        $open = @(Get-ChildItem "$root\LiveView\*\function.json" | ForEach-Object { '/' + (Get-Content $_ -Raw | ConvertFrom-Json).bindings[0].route } | Where-Object { $_ -like '/tv*' } | Sort-Object); Assert-Equal ($open -join ' ') '/tv /tv-code /tv-data'
    }
    It 'take a change from the own name of the company too, and from no other' {
        Reset-Azure; $send = { param($Origin) (Send-Change BuilderAlertTest '{}' -Guard @{ 'x-touchdown' = '1'; 'content-type' = 'application/json'; origin = $Origin }).Body -match 'did not come from the Touchdown page' }
        try {
            Assert-True (& $send 'https://touchdown.contoso.example') 'not set'; $env:TOUCHDOWN_LIVE_HOST = 'touchdown.contoso.example'
            foreach ($good in 'https://touchdown.contoso.example', 'https://Touchdown.Contoso.example', $app) { Assert-True (-not (& $send $good)) $good }
            foreach ($bad in 'http://touchdown.contoso.example', 'https://contoso.example', 'https://x.touchdown.contoso.example', 'https://touchdown.contoso.example.evil.example', '', 'null') { Assert-True (& $send $bad) $bad }
            $env:TOUCHDOWN_LIVE_HOST = 'https://x y'; Assert-True (& $send 'https://https://x y')
        } finally { $env:TOUCHDOWN_LIVE_HOST = $null }
    }
}
Describe 'The builder reads' {
    It 'gives an admin everything the page needs' {
        Reset-Azure; $a = (Invoke-Function BuilderData).Json; Assert-Equal $a.checklist.brand.title 'Finishing your setup'; Assert-Equal $a.builtIn $false; Assert-True ([bool]$a.etag); Assert-Equal $a.versions.Count 1; Assert-Equal $a.versions[0].current $true; Assert-Equal $a.access.people.Count 2; Assert-Equal $a.me.role 'admin'
    }
    It 'starts from the built-in checklist, or the starter one, before anything is online' {
        $file = "$TestDrive\starter.json"; [IO.File]::WriteAllText($file, '{"version":"1.0.0","brand":{"title":"Starter"},"items":[]}'); $was = & $mod { ${function:script:Read-TdStarter} }
        Reset-Azure; Assert-Equal (Invoke-Function BuilderData).Json.first $false
        & $mod { param($u) $script:Blobs.Remove($u) } "${at}touchdown.json"; $a = (Invoke-Function BuilderData).Json; Assert-Equal "$($a.first) $($a.canPublish) $($a.message)" 'True True '; Assert-Equal $a.checklist.brand.title 'Finishing your setup'
        & $mod { param($u) $script:Blobs.Remove($u) } "${at}builtin.json"
        try {
            & $mod { param($f) $script:StarterAt = $f; function script:Read-TdStarter { [IO.File]::ReadAllText($script:StarterAt) | ConvertFrom-Json -AsHashtable } } $file
            $a = Invoke-Function BuilderData; Assert-Equal $a.StatusCode 200; Assert-Equal "$($a.Json.first) $($a.Json.canPublish) $($a.Json.checklist.brand.title) $($a.Json.access.people.Count) $($a.Json.me.role)" 'True False Starter 2 admin'; Assert-True ($a.Json.message -match 'Start Setup\.cmd again, or run Set-TouchdownChecklist\.ps1')
            $a = Send-Change BuilderPublish @{ checklist = ($good | ConvertFrom-Json); etag = '' }; Assert-Equal $a.StatusCode 400; Assert-True ($a.Json.problems[0] -match 'Nothing can be published yet'); Assert-Equal (& $mod { $script:Puts.Count }) 0
        } finally { & $mod { param($w) Set-Item function:script:Read-TdStarter $w } $was }
    }
    It 'reads the starter file that comes with this app' {
        $to = "$TestDrive\app"; [void](New-Item -ItemType Directory "$to\Client" -Force); Copy-Item "$root\Relay\Modules\Touchdown.Relay\*" $to -Recurse -Force; [IO.File]::WriteAllText("$to\Client\touchdown.starter.json", '{"brand":{"title":"Shipped"}}')
        Assert-Equal ("$(& (Get-Process -Id $PID).Path -NoProfile -Command "Import-Module '$to\Touchdown.Relay.psm1'; & (Get-Module Touchdown.Relay) { (Read-TdStarter).brand.title }")") 'Shipped'
    }
    It 'gives the people on their own call, also when the checklist cannot be read' {
        Reset-Azure; & $mod { $script:Deny = '*/touchdown-config/*' }; Assert-Equal (Invoke-Function BuilderData).StatusCode 503; $a = Invoke-Function BuilderAccess -Method GET; Assert-Equal $a.StatusCode 200 $script:Log; Assert-Equal $a.Json.access.people.Count 2; Assert-True ([bool]$a.Json.accessEtag); Assert-Equal $a.Json.me.role 'admin'
        Assert-Equal (Invoke-Function BuilderAccess (New-SignIn $kim 'kim@contoso.com') -Method GET).StatusCode 403; & $mod { $script:Deny = $null }
    }
    It 'says plainly when there is nothing to start from' {
        $was = & $mod { ${function:script:Read-TdStarter} }; & $mod { function script:Read-TdStarter { } }
        Reset-Azure; & $mod { param($u) $script:Blobs.Remove($u) } "${at}touchdown.json"; $a = Invoke-Function BuilderData; Assert-Equal $a.Json.builtIn $true; Assert-Equal $a.Json.etag ''; Assert-Equal $a.Json.versions.Count 0; Assert-True ($a.Body -match '"versions":\[\]')
        & $mod { param($u) $script:Blobs.Remove($u) } "${at}builtin.json"; $a = Invoke-Function BuilderData; Assert-Equal $a.StatusCode 404; Assert-True ($a.Json.message -match 'Nothing can be published yet'); & $mod { param($w) Set-Item function:script:Read-TdStarter $w } $was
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
        foreach ($f in 'BuilderPublish', 'BuilderAccess', 'BuilderAlertSave', 'BuilderAlertRemove', 'BuilderAlertTest', 'BuilderReport', 'BuilderApps') {
            foreach ($g in @{ origin = '' }, @{ origin = 'null' }, @{ origin = 'https://evil.example' }, @{ origin = 'http://touchdown-live-ab12.azurewebsites.net' }, @{ origin = 'https://touchdown-live-ab12.azurewebsites.net.evil.example' }, @{ 'x-touchdown' = '' }, @{ 'x-touchdown' = '1,1' }, @{ 'content-type' = '' }, @{ 'content-type' = 'text/plain' }, @{ 'content-type' = 'application/jsonx' }, @{ 'content-type' = 'text/plain;application/json' }) {
                $h = $page.Clone(); foreach ($k in $g.Keys) { $h[$k] = $g[$k] }; $a = Send-Change $f $sent -Guard $h; Assert-Equal $a.StatusCode 403 "$f $($g.Keys) $($g.Values)"; Assert-True ($script:Log -match "AUDIT \S+ $sam \w+ refused 403") $script:Log
            }
            Assert-Equal (Send-Change $f ('{"x":"' + 'a' * 300KB + '"}')).StatusCode 403; Assert-Equal (Send-Change $f ('{"x":"' + [string][char]0x20AC * 110KB + '"}')).StatusCode 403 'counted in bytes'
        }
        try { $env:WEBSITE_HOSTNAME = ''; Assert-Equal (Send-Change BuilderPublish $sent -Guard @{ 'x-touchdown' = '1'; 'content-type' = 'application/json'; origin = 'https://' }).StatusCode 403 } finally { $env:WEBSITE_HOSTNAME = 'touchdown-live-ab12.azurewebsites.net' }
        Assert-Equal (& $mod { $script:Puts.Count }) 0 'nothing was written'
    }
    It 'says so when what was sent cannot be read, without repeating it' {
        Reset-Azure; Set-Blob 'alerts.json' '{"places":[]}'; foreach ($f in 'BuilderPublish', 'BuilderAccess', 'BuilderAlertSave', 'BuilderAlertRemove', 'BuilderAlertTest', 'BuilderReport') { foreach ($bad in '', 'SECRET', '[1]', '"SECRET"', '{"checklist":"SECRET","access":"SECRET"}', '{"checklist":{"a":1},"etag":{"SECRET":1}}', ('{"checklist":' * 60 + '1' + '}' * 60)) { $a = Send-Change $f $bad; Assert-Equal $a.StatusCode 400 "$f $bad"; Assert-True ($a.Json.problems.Count -ge 1); Assert-True ("$($a.Body)$script:Log" -notmatch 'SECRET') } }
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
        $a = Send-Change BuilderPublish (New-Sent { foreach ($i in $c.items) { $i.PSObject.Properties.Remove('fix') }; foreach ($k in 'mustAnswer', 'signOutOnDecline') { $c.accept.PSObject.Properties.Remove($k) } }); Assert-Equal $a.StatusCode 200 $a.Body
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
    It 'takes the see-through window setting once the window knows it' {
        # The words about brand.glass come with the window. Until they are here, this puts them in a copy.
        $to = "$TestDrive\glass"; [void](New-Item -ItemType Directory $to -Force); Copy-Item "$root\Client\*" $to -Recurse -Force; $s = [IO.File]::ReadAllText("$to\touchdown.schema.json"); if ($s -notmatch '"glass"') { [IO.File]::WriteAllText("$to\touchdown.schema.json", ([regex]'"theme":').Replace($s, '"glass": { "type": "boolean" }, "theme":', 1)) }
        $rule = & $mod { Get-TdClientRule }; $was = & $rule { $script:Folder }
        try {
            & $rule { param($f) $script:Folder = $f } $to; foreach ($v in $true, $false) { Reset-Azure; $a = Send-Change BuilderPublish (New-Sent $(if ($v) { { $c.brand | Add-Member @{ glass = $true } } } else { { $c.brand | Add-Member @{ glass = $false } } })); Assert-Equal $a.StatusCode 200 $a.Body; Assert-Equal (Get-Blob 'touchdown.json' | ConvertFrom-Json).brand.glass $v }
            Reset-Azure; Assert-Equal (Send-Change BuilderPublish (New-Sent { $c.brand | Add-Member @{ glass = 'maybe' } })).StatusCode 400
        } finally { & $rule { param($f) $script:Folder = $f } $was }
    }
    It 'takes a checklist with allowed sites, but only the built-in list counts, and it is not put online' {
        # Each one has its own built-in checklist, so what the package ships with does not matter here.
        Reset-Azure; $b = $good | ConvertFrom-Json; $b | Add-Member linkSites @('contoso.example') -Force; Set-Blob 'builtin.json' ($b | ConvertTo-Json -Depth 30)
        $a = Send-Change BuilderPublish (New-Sent { $c.brand.ticketUrl = 'https://help.contoso.example'; $c | Add-Member linkSites @('evil.example') -Force }); Assert-Equal $a.StatusCode 200 $a.Body; Assert-True ((Get-Blob 'touchdown.json') -notmatch 'linkSites|evil') 'a computer with an older Touchdown would refuse it'
        $was = Get-Blob 'touchdown.json'; $a = Send-Change BuilderPublish (New-Sent { $c.brand.ticketUrl = 'https://help.evil.example'; $c | Add-Member linkSites @('evil.example') -Force }); Assert-Equal $a.StatusCode 400; Assert-Equal ($a.Json.problems -join '|') 'The help desk link goes to help.evil.example. The checklist built into the Touchdown package allows only links to contoso.example.'; Assert-Equal (Get-Blob 'touchdown.json') $was
    }
    It 'turns on having to answer and signing out only when the built-in checklist has them on' {
        foreach ($k in 'mustAnswer', 'signOutOnDecline') { foreach ($on in $false, $true) {
            Reset-Azure; $b = $good | ConvertFrom-Json; foreach ($x in 'mustAnswer', 'signOutOnDecline') { $b.accept | Add-Member $x $false -Force }; Set-Blob 'touchdown.json' ($b | ConvertTo-Json -Depth 30); $b.accept.$k = $on; Set-Blob 'builtin.json' ($b | ConvertTo-Json -Depth 30)
            $was = Get-Blob 'touchdown.json'; $a = Send-Change BuilderPublish (New-Sent { $c.accept.$k = $true })
            if ($on) { Assert-Equal $a.StatusCode 200 $a.Body; Assert-Equal (Get-Blob 'touchdown.json' | ConvertFrom-Json).accept.$k $true }
            else { Assert-Equal $a.StatusCode 400 $k; Assert-Equal $a.Json.problems.Count 1; Assert-True ($a.Json.problems[0] -match "\($k\) cannot be turned on here, because it is off in the checklist built into the Touchdown package") $a.Body; Assert-Equal (Get-Blob 'touchdown.json') $was }
        } }
    }
    It 'takes a logo and your own words, and refuses a logo from a website' {
        Reset-Azure; $png = 'data:image/png;base64,iVBORw0KGgo='
        $a = Send-Change BuilderPublish (New-Sent { $c.brand | Add-Member @{ logo = $png; theme = 'dark' }; $c | Add-Member @{ words = @{ accept = 'I agree' } } }); Assert-Equal $a.StatusCode 200 $a.Body
        $now = Get-Blob 'touchdown.json' | ConvertFrom-Json; Assert-Equal $now.brand.logo $png; Assert-Equal $now.words.accept 'I agree'
        foreach ($bad in { $c.brand | Add-Member @{ logo = 'https://contoso.com/logo.png' } }, { $c | Add-Member @{ words = @{ relayUrl = 'x' } } }, { $c.brand | Add-Member @{ theme = 'pink' } }) { Reset-Azure; Assert-Equal (Send-Change BuilderPublish (New-Sent $bad)).StatusCode 400 "$bad" }
    }
    It 'looks at the first bytes of a picture, not only at what it says it is' {
        $png = [byte[]](0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A); $jpg = [byte[]](0xFF, 0xD8, 0xFF, 0xE0, 0, 16, 74, 70, 73, 70); $as = { param($b) 'data:image/png;base64,' + [Convert]::ToBase64String($b) }
        foreach ($k in @{ logo = 'The logo'; logoDark = 'The logo for dark mode'; icon = 'The picture on the taskbar' }.GetEnumerator()) {
            foreach ($b in $jpg, [Text.Encoding]::UTF8.GetBytes('<svg onload=x>'), [byte[]]$png[0..6], ([byte[]](0) + $png)) {
                Reset-Azure; $was = Get-Blob 'touchdown.json'; $a = Send-Change BuilderPublish (New-Sent { $c.brand | Add-Member @{ $k.Key = (& $as $b) } -Force }); Assert-Equal $a.StatusCode 400 "$($k.Key)"; Assert-Equal ($a.Json.problems -join '|') "$($k.Value) is not a real PNG picture. Upload it again."; Assert-Equal (Get-Blob 'touchdown.json') $was
            }
            Reset-Azure; Assert-Equal (Send-Change BuilderPublish (New-Sent { $c.brand | Add-Member @{ $k.Key = (& $as ($png + [byte[]](1, 2, 3))) } -Force })).StatusCode 200 "$($k.Key)"
        }
        Reset-Azure; Assert-Equal (Send-Change BuilderPublish (New-Sent { $c.brand | Add-Member @{ logo = 'data:image/png;base64,iVBORw0KGgo=A' } -Force })).StatusCode 400 'not base64, and no crash'
    }
    It 'tells the Configurator which sites links may go to, from the built-in checklist only' {
        $put = { param($v) $b = $good | ConvertFrom-Json; if ($null -ne $v) { $b | Add-Member linkSites $v -Force } else { $b.PSObject.Properties.Remove('linkSites') }; Set-Blob 'builtin.json' ($b | ConvertTo-Json -Depth 30) }
        foreach ($online in $true, $false) {
            foreach ($x in @(@($null, '[]'), @(@(), '[]'), @(@('contoso.example'), '["contoso.example"]'), @(@('contoso.example', 'contoso.sharepoint.com'), '["contoso.example","contoso.sharepoint.com"]'))) {
                Reset-Azure; & $put $x[0]; if (-not $online) { & $mod { param($u) $script:Blobs.Remove($u) } "${at}touchdown.json" }
                $a = Invoke-Function BuilderData; Assert-Equal $a.StatusCode 200; Assert-Equal (ConvertTo-Json -InputObject $a.Json.linkSites -Compress) $x[1] "online $online"
            }
        }
        Reset-Azure; & $put $null; $t = $good | ConvertFrom-Json; $t | Add-Member linkSites @('evil.example') -Force; Set-Blob 'touchdown.json' ($t | ConvertTo-Json -Depth 30); Assert-Equal @((Invoke-Function BuilderData).Json.linkSites).Count 0 'the online list does not count'
        Reset-Azure; & $mod { param($u) $script:Blobs.Remove($u) } "${at}builtin.json"; $a = Invoke-Function BuilderData; Assert-Equal $a.StatusCode 200; Assert-True ($null -eq $a.Json.PSObject.Properties['linkSites']) 'not known is not the same as no list'
        Reset-Azure; Set-Blob 'builtin.json' 'broken'; $a = Invoke-Function BuilderData; Assert-Equal $a.StatusCode 200; Assert-True ($null -eq $a.Json.PSObject.Properties['linkSites'])
        Reset-Azure; & $put @('contoso.example'); $a = Send-Change BuilderData '{}' (New-SignIn $kim 'kim@contoso.com'); Assert-Equal $a.StatusCode 403; Assert-True ($a.Body -notmatch 'linkSites|contoso\.example') $a.Body
    }
    It 'gives computers a checklist that they accept' {
        Reset-Azure; Assert-Equal (Send-Change BuilderPublish (New-Sent { $c.timing.openAnywayMinutes = 2.5; $c.accept.text = "I agree 'yes' <b>" })).StatusCode 200
        $t = Get-Blob 'touchdown.json'; Assert-True (Test-Json -Json $t -SchemaFile "$root\Client\touchdown.schema.json"); Assert-Equal @(& $mod { param($t, $b) Test-TdChecklist $t ($b | ConvertFrom-Json) } $t $good).Count 0
    }
}
Describe 'Changing who may do what' {
    function Get-Tag { & $mod { param($u) $script:Blobs[$u].ETag } "${lists}access.json" }
    function Send-List { param([object[]]$People, $Headers = (New-SignIn), $Tag) Send-Change BuilderAccess @{ access = @{ people = @($People) }; etag = $(if ($PSBoundParameters.ContainsKey('Tag')) { $Tag } else { Get-Tag }) } $Headers }
    It 'saves a good list, fills in the ids it knows, and writes one line' {
        Reset-Azure; $a = Send-List (Person 'SAM@contoso.com'), (Person 'kim@contoso.com' '' admin), (Person 'lee@contoso.com' '' viewer), (Person 'IT' $staff admin group)
        Assert-Equal $a.StatusCode 200 $a.Body; Assert-Equal ($a.Json.access.people.id -join ',') "$sam,$kim,,$staff"; Assert-True ($script:Log -match "^AUDIT \S+Z $sam access done, changed user $kim from viewer to admin; added user without an ID as viewer; added group $staff as admin$") $script:Log; Assert-True ($script:Log -cnotmatch 'contoso|\bIT\b') 'no names'; Assert-Equal (Get-Role (New-SignIn $kim 'x@contoso.com')) 'admin'
    }
    It 'keeps the list before every change, and says in the log who was removed' {
        Reset-Azure; $was = Get-Blob 'access.json'; $a = Send-List @(Person 'sam@contoso.com' $sam); Assert-Equal $a.StatusCode 200 $a.Body; Assert-True ($script:Log -match "access done, removed user $kim, who was viewer$") $script:Log
        $puts = & $mod { $script:Puts.ToArray() }; Assert-Equal $puts.Count 2; Assert-True ($puts[0].Name -cmatch '\Ahistory/access-\d{8}-\d{6}-[0-9a-f]{8}\.json\z') $puts[0].Name; Assert-Equal (Get-Blob $puts[0].Name) $was 'byte for byte'; Assert-Equal $puts[1].Name 'access.json'
        [void](Send-List @((Person 'sam@contoso.com' $sam), (Person 'lee@contoso.com' '' viewer))); [void](Get-Role (New-SignIn $lee 'lee@contoso.com')); Assert-Equal @((Get-BlobNames) -like 'history/access-*').Count 3 'also when an id is filled in'
        Assert-Equal @((Invoke-Function BuilderData).Json.versions).Count 1 'they are not in the list of checklists'
    }
    It 'changes nothing when the list before it cannot be kept' { Reset-Azure; $was = Get-Blob 'access.json'; & $mod { $script:Before = { throw 'SECRET' } }; $a = Send-List @(Person 'sam@contoso.com' $sam); Assert-Equal $a.StatusCode 503; Assert-Equal (Get-Blob 'access.json') $was; Assert-True ("$($a.Body)$script:Log" -notmatch 'SECRET') }
    It 'does not count someone without an id as the admin who is left' {
        Reset-Azure; $a = Send-List @((Person 'sam@contoso.com' $sam viewer), (Person 'lee@contoso.com' '' admin)); Assert-Equal $a.StatusCode 400; Assert-True ($a.Body -match 'never signed in') $a.Body
    }
    It 'writes down who added a line and when, whatever the page says' {
        $line = { (Get-Blob 'access.json' | ConvertFrom-Json -DateKind String).people[1] }; $fake = { param($p, $More) foreach ($k in $More.Keys) { $p[$k] = $More[$k] }; $p }; $me = Person 'sam@contoso.com' $sam
        Reset-Azure; $a = Send-List @($me, (& $fake (Person 'lee@contoso.com') @{ addedUtc = '2099-01-01T00:00:00Z'; addedBy = $kim; expired = $true })); Assert-Equal $a.StatusCode 200 $a.Body; Assert-True ($script:Log -match 'added user without an ID as admin')
        $p = & $line; Assert-Equal $p.addedBy $sam; Assert-True ([Math]::Abs(([DateTimeOffset]::UtcNow - [DateTimeOffset]$p.addedUtc).TotalMinutes) -lt 2) $p.addedUtc; Assert-True ($null -eq $p.expired -and $null -eq $a.Json.access.people[1].expired); Assert-Equal (Get-Role (New-SignIn $lee 'lee@contoso.com')) 'admin' 'nobody else has to do anything'
        # An old invitation stays old when the list is saved for another reason, also when the page leaves the date out.
        Reset-Azure; Set-List $me, (Invite 'lee@contoso.com' 30); $old = (& $line).addedUtc; $a = Send-List @($me, (& $fake (Person 'lee@contoso.com') @{ expired = $true })); Assert-Equal (& $line).addedUtc $old; Assert-Equal $a.Json.access.people[1].expired $true; Assert-True ($null -eq (& $line).expired) 'only for the page'
        # Setting the role again starts it again.
        $a = Send-List @($me, (& $fake (Person 'lee@contoso.com') @{ renew = $true })); Assert-Equal $a.StatusCode 200 $a.Body; Assert-True ($null -eq $a.Json.access.people[1].expired -and $null -eq (& $line).renew); Assert-True ($script:Log -match 'access done, invited user without an ID again as admin$') $script:Log; Assert-Equal (Get-Role (New-SignIn $lee 'lee@contoso.com')) 'admin'
        Reset-Azure; Set-List $me, (Invite 'lee@contoso.com' 30 viewer); [void](Send-List @($me, (Person 'lee@contoso.com'))); Assert-Equal (Get-Role (New-SignIn $lee 'lee@contoso.com')) 'admin' 'from viewer to admin is a new invitation'
    }
    It 'never leaves the list without an admin, and does not let the last one step down' {
        Reset-Azure; $why = { param($l, $h = (New-SignIn)) $a = Send-List $l $h; Assert-Equal $a.StatusCode 400 $a.Body; $a.Json.problems -join '|' }
        Assert-True ((& $why @()) -match 'At least one person'); Assert-True ((& $why @((Person 'sam@contoso.com' $sam viewer), (Person 'IT' $staff admin group)) (New-SignIn -Group $staff)) -match 'A group alone is not enough')
        $made = { param($r) Person 'x@contoso.com' $lee $r }; Assert-True ((& $why @(Person 'sam@contoso.com' $lee)) -match 'work email only') 'a wrong id is not you'
        foreach ($l in @((& $made admin)), @((Person 'sam@contoso.com' $sam viewer), (& $made admin)), @((Person 'sam@contoso.com' $sam), (& $made viewer))) { Assert-True ((& $why $l) -match 'work email only, without an object ID') 'a made-up id, also as a first step' }
        Assert-Equal (Send-List (Person 'sam@contoso.com' $sam viewer), (Person 'kim@contoso.com' $kim)).StatusCode 200 'fine when somebody else takes over'; Assert-Equal (Get-Role) 'viewer'
    }
    It 'says in the log when somebody is an admin through a group' {
        $now = @((Person 'sam@contoso.com' $sam), (Person 'Desk' $desk viewer group), (Person 'IT' $staff admin group)); Reset-Azure; Set-List $now
        $a = Send-List ($now + @(Person 'kim@contoso.com' '' viewer)) (New-SignIn $lee 'lee@contoso.com' $desk, $staff); Assert-Equal $a.StatusCode 200 $a.Body; Assert-True ($script:Log -match "(?m)^AUDIT \S+Z $lee access done, added user without an ID as viewer, admin through group $staff$") $script:Log
        $a = Send-List $now (New-SignIn $sam 'sam@contoso.com' $staff); Assert-Equal $a.StatusCode 200 $a.Body; Assert-True ($script:Log -notmatch 'through group') 'their own line makes them admin'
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
        $a = Send-List $me, (Person 'lee@contoso.com' '' viewer) -Tag $old; Assert-Equal $a.StatusCode 200 $a.Body; Assert-Equal $a.Json.etag (Get-Tag); $now = Get-Blob 'access.json'
        foreach ($t in $old, '', $null) { Assert-Equal (Send-List $me -Tag $t).StatusCode 409 "[$t]" }; Assert-Equal (Get-Blob 'access.json') $now; Assert-Equal (Send-List $me -Tag $a.Json.etag).StatusCode 200
    }
    It 'does not overwrite a change made at the same moment' {
        Reset-Azure; & $mod { $script:Before = { Set-Fake 'https://recs.blob.core.windows.net/touchdown-access/access.json' ([Text.Encoding]::UTF8.GetBytes('{"people":[]}')) } }; Assert-Equal (Send-List (Person 'sam@contoso.com' $sam)).StatusCode 409; Assert-Equal (Get-Blob 'access.json') '{"people":[]}'
    }
}
Describe 'The rules in the live page app' {
    It 'loads from the package the deploy script makes, without anything that only Windows has' {
        $to = Join-Path ([IO.Path]::GetTempPath()) "td-$([guid]::NewGuid())"
        try {
            [void](New-Item -ItemType Directory "$to\LiveView" -Force); Copy-Item "$root\Relay\Modules" "$to\LiveView" -Recurse; Copy-TdClientRule "$root\Client" "$to\LiveView\Modules\Touchdown.Relay"
            Assert-Equal ((Get-ChildItem "$to\LiveView\Modules\Touchdown.Relay\Client" -File).Name -join ',') 'Touchdown.Checks.ps1,Touchdown.Config.ps1,touchdown.schema.json,touchdown.starter.json'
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
        $live = @($plan.resources | Where-Object { $_.type -like '*roleAssignments' -and "$($_.properties.principalId)" -match "variables\('live'\)" }); Assert-Equal $live.Count 7
        Assert-Equal (($live.scope | Sort-Object) -join ',') "[concat('Microsoft.KeyVault/vaults/', variables('vault'))],[concat('Microsoft.Storage/storageAccounts/', variables('liveStorage'))],[variables('accessScope')],[variables('configScope')],[variables('recordScope')],[variables('runsScope')],[variables('testScope')]"
        $c = $live | Where-Object scope -eq "[variables('configScope')]"; Assert-True ($c.properties.roleDefinitionId -match 'config-writer'); Assert-True (($live | Where-Object scope -eq "[variables('recordScope')]").properties.roleDefinitionId -match 'roleBlobReader')
        $role = @($plan.resources | Where-Object { $_.type -like '*roleDefinitions' -and $_.name -match 'config-writer' })[0].properties.permissions[0]; Assert-Equal @($role.actions).Count 0; Assert-Equal (($role.dataActions | ForEach-Object { $_ -replace '.*/blobs/' }) -join ',') 'read,write,add/action'
        Assert-Equal @($plan.resources | Where-Object { "$($_.properties.roleDefinitionId)" -match 'config-writer' }).Count 2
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
