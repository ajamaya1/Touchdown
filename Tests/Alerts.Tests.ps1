# The places alerts go to: the Alerts tab, the relay, and moving the list from before. Run with PowerShell 7.
# A pretend storage, Key Vault, queue and Teams, never the real ones. Every link here is made up.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"
Set-StrictMode -Off
$oldPath = $env:PSModulePath; $env:PSModulePath = "$root\Relay\Modules;$oldPath"
Import-Module "$root\Relay\Modules\Touchdown.Relay" -Force
$mod = Get-Module Touchdown.Relay
$keepEnv = @{}; foreach ($k in 'WEBSITE_AUTH_ENABLED', 'WEBSITE_HOSTNAME', 'TOUCHDOWN_RECORDS', 'TOUCHDOWN_STORAGE', 'TOUCHDOWN_SIGNALR', 'TOUCHDOWN_VAULT') { $keepEnv[$k] = [Environment]::GetEnvironmentVariable($k) }
$env:WEBSITE_AUTH_ENABLED = 'True'; $env:WEBSITE_HOSTNAME = 'touchdown-live-ab12.azurewebsites.net'; $env:TOUCHDOWN_RECORDS = 'touchdownrecab12'; $env:TOUCHDOWN_STORAGE = 'work'; $env:TOUCHDOWN_SIGNALR = ''; $env:TOUCHDOWN_VAULT = 'touchdown-ab12'

& $mod {
    $script:Blobs = @{}; $script:Vault = @{}; $script:Asked = [Collections.Generic.List[string]]::new(); $script:Posts = [Collections.Generic.List[object]]::new(); $script:Queue = [Collections.Generic.List[object]]::new()
    $script:Tag = 0; $script:VaultCode = 0; $script:PostCode = 200; $script:PostWait = $null; $script:Late = [Collections.Generic.List[string]]::new(); $script:QueueDown = $false; $script:BlobCode = 0; $script:Before = $null; $script:Marks = @{}
    function script:Get-TdStorageHeader { @{} }
    function script:Get-TdToken { 'token' }
    function script:Get-TdRun { param($PartitionKey, $RowKey) $script:Marks[$RowKey] }
    if (-not (Get-Command Add-TdHealth -ErrorAction Ignore)) { function script:Add-TdHealth { } }          # comes with the relay's own changes
    # One pretend web for everything. Errors repeat the address and what was sent on purpose, the way real ones can.
    function script:Get-Fake {
        param($Uri, $Method = 'Get', $Headers, $Body, $MaximumRedirection = 5)
        $Uri = "$Uri"; $text = if ($Body -is [byte[]]) { [Text.Encoding]::UTF8.GetString($Body) } else { "$Body" }; $script:Asked.Add("$Method $Uri")
        $say = { param($code, $bytes = @(), $h = @{}) [pscustomobject]@{ StatusCode = $code; RawContentStream = [IO.MemoryStream]::new([byte[]]$bytes); Headers = $h } }
        if ($Uri -match '^https://touchdown-ab12\.vault\.azure\.net/secrets/([a-z0-9-]+)\?api-version=7\.4$') {
            $name = $Matches[1]; if ($script:VaultCode -lt 0) { throw "No answer from $Uri for $text" }
            if ($script:VaultCode) { return [pscustomobject]@{ StatusCode = $script:VaultCode; Content = "refused $text"; value = $null } }
            if ($Method -eq 'Put') { $script:Vault[$name] = ($text | ConvertFrom-Json -DateKind String).value; return [pscustomobject]@{ StatusCode = 200; Content = $text; value = $script:Vault[$name] } }
            return [pscustomobject]@{ StatusCode = $(if ($script:Vault.ContainsKey($name)) { 200 } else { 404 }); value = $script:Vault[$name] }
        }
        if ($Uri -match '^https://work\.queue\.core\.windows\.net/([a-z-]+)/messages(.*)$') { if ($(if ($script:QueueDown -is [scriptblock]) { & $script:QueueDown ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([regex]::Match($text, '<MessageText>(.+)</MessageText>').Groups[1].Value)) | ConvertFrom-Json) } else { $script:QueueDown })) { throw "No answer from $Uri" }; $script:Late.Add($Matches[2]); $name = $Matches[1]; $script:Queue.Add([pscustomobject]@{ Queue = $name; Item = ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(([regex]::Match($text, '<MessageText>(.+)</MessageText>').Groups[1].Value))) | ConvertFrom-Json -DateKind String) }); return & $say 201 }
        if ($Uri -like 'https://touchdownrecab12.blob.core.windows.net/*') {
            if ($script:BlobCode) { return & $say $script:BlobCode }
            $b = $script:Blobs[$Uri]
            if ($Method -eq 'Put') {
                if ($Uri -like '*/touchdown-access/alerts.json' -and $script:Before) { $do = $script:Before; $script:Before = $null; & $do; $b = $script:Blobs[$Uri] }
                if (-not $Headers['If-Match'] -and $Headers['If-None-Match'] -ne '*') { throw 'A file must never be written without a condition.' }
                if ($Headers['If-None-Match'] -and $b) { return & $say 409 }; if ($Headers['If-Match'] -and (-not $b -or $b.ETag -cne $Headers['If-Match'])) { return & $say 412 }
                Set-Fake $Uri $Body; return & $say 201 @() @{ ETag = @($script:Blobs[$Uri].ETag) }
            }
            if (-not $b) { return & $say 404 }; return & $say 200 $b.Bytes @{ ETag = @($b.ETag); 'Last-Modified' = @('Tue, 01 Dec 2026 10:00:00 GMT') }
        }
        if ($Uri -like 'https://graph.microsoft.com/*' -or $Uri -match '^https://(hooks\.slack\.com|contoso\.webhook\.office\.com|[a-z]+\.api\.powerplatform\.com:443|hook\.example)/') {
            if ($script:PostCode -lt 0) { throw "No answer from $Uri" }
            if ($script:PostCode -ge 300) { $e = [Exception]::new("$($script:PostCode) from $Uri"); $r = [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]$script:PostCode); if ($script:PostWait) { [void]$r.Headers.TryAddWithoutValidation('Retry-After', $script:PostWait) }; $e | Add-Member Response $r; throw $e }
            $script:Posts.Add([pscustomobject]@{ Uri = $Uri; Body = $text; Hops = $MaximumRedirection }); return & $say 200
        }
        throw 'Nothing may be asked from this address.'
    }
    function script:Set-Fake { param($Uri, [byte[]]$Bytes) $script:Tag++; $script:Blobs[$Uri] = @{ Bytes = $Bytes; ETag = "`"0x$($script:Tag)`"" } }
    function script:Invoke-WebRequest { param($Uri, $Method = 'Get', $Headers, $Body, $ContentType, $TimeoutSec, $MaximumRedirection = 5, [switch]$SkipHttpErrorCheck) Get-Fake $Uri $Method $Headers $Body $MaximumRedirection }
    function script:Invoke-RestMethod { param($Uri, $Method = 'Get', $Headers, $Body, $ContentType, $TimeoutSec, $StatusCodeVariable, [switch]$SkipHttpErrorCheck) $r = Get-Fake $Uri $Method $Headers $Body; if ($StatusCodeVariable) { Set-Variable $StatusCodeVariable $r.StatusCode -Scope 1 }; $r }
}
# The scripts in the Azure folder use the same pretend web.
. "$root\Azure\Touchdown.Deploy.ps1"; . "$root\Azure\Touchdown.Alerts.ps1"
function Get-AzAccessToken { param($ResourceUrl) [pscustomobject]@{ Token = 'token' } }
function Invoke-WebRequest { param($Uri, $Method = 'Get', $Headers, $Body, $ContentType, $Authentication, $Token, [switch]$SkipHttpErrorCheck) & $mod { param($a) Get-Fake @a } @{ Uri = $Uri; Method = $Method; Headers = $Headers; Body = $Body } }
function Invoke-RestMethod { param($Uri, $Method = 'Get', $Body, $ContentType, $Authentication, $Token, $StatusCodeVariable, [switch]$SkipHttpErrorCheck) $r = & $mod { param($a) Get-Fake @a } @{ Uri = $Uri; Method = $Method; Body = $Body }; if ($StatusCodeVariable) { Set-Variable $StatusCodeVariable $r.StatusCode -Scope 1 }; $r }

$base = 'https://touchdownrecab12.blob.core.windows.net/'
# The access list and the alert places have a container of their own. The scripts in the Azure folder use the one they name themselves.
$scriptsAt = if ((Get-Content "$root\Azure\Touchdown.Deploy.ps1", "$root\Azure\Touchdown.Alerts.ps1" -Raw) -match 'touchdown-access') { 'touchdown-access' } else { 'touchdown-config' }
$script:ListsAt = 'touchdown-access'
function Get-Place { param($Name) "$base$(if ($Name -match '^(history/)?(access|alerts)[.-]') { $script:ListsAt } else { 'touchdown-config' })/$Name" }
$teams = 'https://contoso.api.powerplatform.com:443/powerautomate/automations/direct/workflows/00/triggers/manual/paths/invoke?api-version=1&sig=TOPSECRET1'; $slack = 'https://hooks.slack.com/services/T000/B000/TOPSECRET2'
$sam = '11111111-1111-1111-1111-111111111111'; $kim = '22222222-2222-2222-2222-222222222222'
function Get-Var { param($Name) $r = & $mod { param($n) @{ Is = (Get-Variable $n -Scope Script -ValueOnly) } } $Name; , $r.Is }
function Set-Var { param($Name, $Value) & $mod { param($n, $v) Set-Variable $n $v -Scope Script } $Name $Value }
function Set-Blob { param($Name, $Text) & $mod { param($u, $t) Set-Fake $u ([Text.Encoding]::UTF8.GetBytes($t)) } (Get-Place $Name) $Text }
function Get-Blob { param($Name) $b = (Get-Var Blobs)[(Get-Place $Name)]; if ($b) { [Text.Encoding]::UTF8.GetString($b.Bytes) } }
function New-Place { param([hashtable]$With = @{}) $p = @{ id = 'teams-it'; name = 'IT alerts'; kind = 'teams'; types = @('started', 'completed', 'failed'); details = $true; hide = @(); mention = @() }; foreach ($k in $With.Keys) { $p[$k] = $With[$k] }; $p }
function New-Mail { param([hashtable]$With = @{}) $p = @{ id = 'mail'; name = 'Mail'; kind = 'email'; types = @('completed', 'daily'); from = 'touchdown@contoso.com'; to = @('sam@contoso.com') }; foreach ($k in $With.Keys) { $p[$k] = $With[$k] }; $p }
function Set-Places { param([object[]]$Place) Set-Blob 'alerts.json' (ConvertTo-Json @{ places = @($Place | Where-Object { $_ }) } -Depth 5); Set-Var HookCache $null }
function Reset-Azure {
    foreach ($x in 'Blobs', 'Vault', 'Marks') { (Get-Var $x).Clear() }; foreach ($x in 'Asked', 'Posts', 'Queue', 'Late') { (Get-Var $x).Clear() }; $script:ListsAt = 'touchdown-access'; Set-Var PostWait $null; Set-Var QueueDown $false
    Set-Var VaultCode 0; Set-Var PostCode 200; Set-Var BlobCode 0; Set-Var Before $null; Set-Var HookCache $null; Set-Var AccessCache $null; [AppDomain]::CurrentDomain.SetData('TouchdownTests', $null)
    Set-Blob 'access.json' (@{ people = @(@{ name = 'sam@contoso.com'; id = $sam; kind = 'user'; role = 'admin' }, @{ name = 'kim@contoso.com'; id = $kim; kind = 'user'; role = 'viewer' }) } | ConvertTo-Json -Depth 5)
}
$script:ResetAzure = ${function:Reset-Azure}
function Set-Start { Reset-Azure; Set-Places (New-Place), (New-Place @{ id = 'slack-desk'; name = 'Service desk'; kind = 'slack' }), (New-Mail); $v = Get-Var Vault; $v['alert-teams-it'] = $teams; $v['alert-slack-desk'] = $slack }
if (-not ('HttpResponseContext' -as [type])) { Add-Type 'public class HttpResponseContext { public object StatusCode {get;set;} public object Body {get;set;} public string ContentType {get;set;} public System.Collections.IDictionary Headers {get;set;} }' }
function global:Push-OutputBinding { param($Name, $Value) $global:TdAnswer = $Value }
# Runs the real run.ps1. Everything the app said goes in $script:Said, to look for links in.
$script:Said = ''
function Send-Page {
    param($Name, $Sent, [string]$Id = $sam)
    $h = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
    $claims = @{ auth_typ = 'aad'; claims = @(@{ typ = 'http://schemas.microsoft.com/identity/claims/objectidentifier'; val = $Id }) } | ConvertTo-Json -Depth 5
    foreach ($x in @('x-ms-client-principal-id', $Id), @('x-ms-client-principal', [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($claims))), @('x-touchdown', '1'), @('content-type', 'application/json'), @('origin', 'https://touchdown-live-ab12.azurewebsites.net')) { $h[$x[0]] = $x[1] }
    $global:TdAnswer = $null
    $script:Log = (& "$root\LiveView\$Name\run.ps1" -Request ([pscustomobject]@{ Headers = $h; Query = @{}; Params = @{}; RawBody = $(if ($null -ne $Sent) { $Sent | ConvertTo-Json -Depth 10 }) }) *>&1 | ForEach-Object { "$_"; "$($_.Exception)" }) -join "`n"
    $script:Said += "$script:Log`n$($global:TdAnswer.Body)`n"; $global:TdAnswer | Add-Member -Force -NotePropertyName Json -NotePropertyValue ($global:TdAnswer.Body | ConvertFrom-Json -DateKind String); $global:TdAnswer
}
function Get-Tag { (Send-Page BuilderAlerts).Json.etag }
# Runs something of the relay. What it said is in $script:Log, an error too.
function Use-Relay { param([scriptblock]$Do) $script:Log = (& { try { & $Do } catch { "THROWN $($_.Exception.Message)" } } *>&1 | ForEach-Object { "$_" }) -join "`n"; $script:Said += "$script:Log`n"; $script:Log }
$run = & $mod { New-TdSampleRun failed }
function New-Item1 { param($To = 'teams-it', $Type = 'failed', [switch]$ById) $i = @{ Webhook = $To; Type = $Type; Detail = ''; TimeUtc = '2026-01-15T15:48:00Z'; Run = $run }; if ($ById) { $i.ById = $true }; $i }

try {
Describe 'The rules for a link' {
    $why = { param($k, $l, [switch]$New) & $mod { param($k, $l, $n) Get-TdLinkProblem $k $l -New:$n } $k $l $New }
    It 'takes the links Teams and Slack make' {
        foreach ($l in $teams, 'https://prod-01.westus.logic.azure.com:443/workflows/a?sig=b', 'https://x.y.api.gov.powerplatform.microsoft.us/a', 'https://x.api.high.powerplatform.microsoft.us/a', 'https://x.api.appsplatform.us/a', 'https://x.logic.azure.us/a') { Assert-Equal (& $why teams $l -New) $null $l }
        foreach ($l in $slack, 'https://hooks.slack.com/workflows/a/b', 'https://hooks.slack.com/triggers/a/b', 'https://hooks.slack-gov.com/services/a') { Assert-Equal (& $why slack $l -New) $null $l }
    }
    It 'refuses everything else, and never repeats it' {
        $bad = @('teams', 'http://x.api.powerplatform.com/SECRET'), @('teams', 'https://evil.example/SECRET'), @('teams', 'https://api.powerplatform.com.evil.example/SECRET'), @('teams', 'https://evilapi.powerplatform.com/SECRET'), @('teams', 'https://me:SECRET@x.api.powerplatform.com/a'), @('teams', 'https://@x.api.powerplatform.com/SECRET'),
            @('teams', 'https://x.api.powerplatform.com:8443/SECRET'), @('teams', 'https://x.api.powerplatform.com/SECRET#'), @('teams', "https://x.api.powerplatform.com/SECRET`n"), @('teams', 'https://evil.example\@x.api.powerplatform.com/SECRET'), @('teams', "https://x.api.powerplatform.com/SECRET$('a' * 2000)"), @('teams', $slack), @('teams', 'https://169.254.169.254/SECRET'), @('teams', 'https://touchdown-ab12.vault.azure.net/SECRET'),
            @('slack', $teams), @('slack', 'https://hooks.slack.com/SECRET'), @('slack', 'https://hooks.slack.com/services/../api/SECRET'), @('slack', 'https://hooks.slack.com/services/'), @('slack', 'https://slack.com/services/SECRET'), @('slack', 'https://a.hooks.slack.com/services/SECRET'), @('email', $teams), @('teams', ''), @('teams', $null), @('teams', 5), @('teams', @{ a = 'SECRET' })
        foreach ($b in $bad) { $w = & $why $b[0] $b[1]; Assert-True ([bool]$w) "$($b[1])"; Assert-True ($w -notmatch 'SECRET|evil') "$($b[1])" }
    }
    It 'says what to do with the address of a channel, and with a retired link' {
        Assert-True ((& $why teams 'https://teams.microsoft.com/l/channel/19%3aabc/General') -match 'address of the channel')
        $old = 'https://contoso.webhook.office.com/webhookb2/a'; Assert-True ((& $why teams $old -New) -match 'stopped'); Assert-Equal (& $why teams $old) $null 'one from before is moved as it is'
    }
}
Describe 'The Alerts tab' {
    It 'gives an admin the places and a preview, and never a link' {
        Set-Start; $a = Send-Page BuilderAlerts; Assert-Equal $a.StatusCode 200; Assert-Equal ($a.Json.places.id -join ',') 'teams-it,slack-desk,mail'; Assert-Equal $a.Json.ready $true; Assert-Equal $a.Json.old $false; Assert-True ([bool]$a.Json.etag); Assert-True ($a.Body -notmatch 'TOPSECRET')
        Assert-Equal (($a.Json.samples.PSObject.Properties.Name | Sort-Object) -join ',') 'accepted,completed,continued,declined,failed,overdue,problems,provisioned,quiet,started'; Assert-Equal $a.Json.samples.problems.full.Title 'Finished with problems: CONTOSO-PC-01'; Assert-Equal $a.Json.samples.completed.full.Title 'Ready to work: CONTOSO-PC-01'
        $m = $a.Json.samples.failed.full; Assert-True ([bool]($m.Title -and $m.Lines -and $m.Links.Live -and $m.Tone)); Assert-True ('attention' -in $m.Groups.Key) ; Assert-True (@($m.Groups | Where-Object { -not $_.Key }).Count -eq 0)
        $seen = @($a.Json.samples.PSObject.Properties.Value.full.Groups.Key | Select-Object -Unique); foreach ($k in 'applications', 'afterSignIn', 'scripts', 'security', 'policy', 'timing', 'computer') { Assert-True ($k -in $seen) "a preview without $k cannot show what hiding it does" }
        Assert-True (($a.Json.samples | ConvertTo-Json -Depth 12) -notmatch '@(?!contoso\.com)')
    }
    It 'shows the words the admin chose' { Set-Start; Set-Blob 'touchdown.json' '{"messages":{"failed":{"title":"Help {device}","body":"Call the desk"}}}'; Set-Var Checklist $null; $s = (Send-Page BuilderAlerts).Json.samples; Assert-Equal $s.failed.full.Title 'Help CONTOSO-PC-01'; Assert-True ("$($s.failed.full.Body) $($s.failed.full.Lines)" -match 'Call the desk'); Assert-True ($s.completed.full.Title -notmatch 'Help') }
    It 'never reads Key Vault, whatever the page asks' {
        Set-Start; $e = Get-Tag; [void](Send-Page BuilderAlertSave @{ place = (New-Place @{ name = 'New name' }); link = $teams; etag = $e }); [void](Send-Page BuilderAlertTest @{ id = 'teams-it' }); [void](Send-Page BuilderAlertRemove @{ id = 'teams-it'; etag = (Get-Tag) })
        $v = @((Get-Var Asked) -match 'vault'); Assert-Equal $v.Count 2; Assert-Equal @($v -notmatch '^Put ').Count 0
    }
    It 'says so when the list was not moved yet, and changes nothing' {
        Reset-Azure; $a = Send-Page BuilderAlerts; Assert-Equal $a.Json.old $true; Assert-Equal $a.Json.etag ''; Assert-Equal $a.Json.places.Count 0; Assert-True ($a.Body -match '"places":\[\]')
        $n = (Send-Page BuilderAlertSave @{ place = (New-Place @{ id = '' }); link = $teams; etag = '' }); Assert-Equal $n.StatusCode 400; Assert-Equal (Get-Blob 'alerts.json') $null 'or the places from before would go silent'; Assert-Equal (Get-Var Vault).Count 0
    }
    It 'says so when the vault is not known' { Set-Start; $env:TOUCHDOWN_VAULT = ''; try { Assert-Equal (Send-Page BuilderAlerts).Json.ready $false; Assert-Equal (Send-Page BuilderAlertTest @{ id = 'mail' }).StatusCode 503 } finally { $env:TOUCHDOWN_VAULT = 'touchdown-ab12' } }
    It 'refuses a viewer everywhere' { Set-Start; foreach ($f in 'BuilderAlerts', 'BuilderAlertSave', 'BuilderAlertRemove', 'BuilderAlertTest') { Assert-Equal (Send-Page $f @{} $kim).StatusCode 403 $f }; Assert-Equal @((Get-Var Asked) -match 'vault|queue').Count 0 }
    It 'does not touch a damaged file' { Set-Start; Set-Blob 'alerts.json' '{"places":[{"id":"x"}]}'; Assert-Equal (Send-Page BuilderAlerts).StatusCode 503; Assert-Equal (Send-Page BuilderAlertSave @{ place = (New-Place); etag = 'x' }).StatusCode 503; Assert-Equal (Get-Blob 'alerts.json') '{"places":[{"id":"x"}]}' }
}
Describe 'Saving a place' {
    It 'adds one: the link in Key Vault, the rest in the file' {
        Set-Start; $a = Send-Page BuilderAlertSave @{ place = @{ name = 'HR team'; kind = 'teams'; types = @('accepted'); details = $false; hide = @('timing'); mention = @('pat@contoso.com') }; link = " $teams "; etag = (Get-Tag) }
        Assert-Equal $a.StatusCode 200 $a.Body; Assert-True ($a.Json.id -cmatch '\Ateams-hr-team-[0-9a-f]{6}\z'); Assert-Equal (Get-Var Vault)["alert-$($a.Json.id)"] $teams; Assert-Equal $a.Json.places.Count 4; Assert-True ((Get-Blob 'alerts.json') -notmatch 'TOPSECRET|http'); Assert-Equal $a.Json.etag (Get-Tag); Assert-True ($script:Said -match "AUDIT \S+ $sam alert done, added teams place $($a.Json.id), which gets accepted") $script:Log
    }
    It 'changes one, and keeps the link when there is no new one' {
        Set-Start; $a = Send-Page BuilderAlertSave @{ place = (New-Place @{ name = 'Renamed'; hide = @('scripts', 'computer') }); etag = (Get-Tag) }; Assert-Equal $a.StatusCode 200; Assert-Equal $a.Json.id 'teams-it'; Assert-Equal $a.Json.places[0].name 'Renamed'; Assert-Equal ($a.Json.places.id -join ',') 'teams-it,slack-desk,mail'; Assert-Equal @((Get-Var Asked) -match 'vault').Count 0
        Assert-True ($script:Log -match 'alert done, changed teams place teams-it: name, hide$') $script:Log
        $a = Send-Page BuilderAlertSave @{ place = $a.Json.places[0]; link = $teams; etag = $a.Json.etag }; Assert-Equal $a.StatusCode 200 $a.Body; Assert-True ($script:Log -match 'changed teams place teams-it: link$') $script:Log
    }
    It 'refuses what is not right, with words that repeat nothing' {
        Set-Start; $e = Get-Tag
        $bad = @{ x = (New-Place @{ evil = 'BADWORD' }) }, @{ x = (New-Place @{ types = @() }) }, @{ x = (New-Place @{ types = @('daily') }) }, @{ x = (New-Place @{ types = @('BADWORD') }) }, @{ x = (New-Place @{ types = 'started' }) }, @{ x = (New-Place @{ hide = @('attention') }) }, @{ x = (New-Place @{ name = '' }) }, @{ x = (New-Place @{ name = 'a' * 61 }) }, @{ x = (New-Place @{ name = "BADWORD$([char]0x202E)x" }) },
            @{ x = (New-Place @{ name = 'service DESK' }) }, @{ x = (New-Place @{ details = 'yes' }) }, @{ x = (New-Place @{ mention = @('BADWORD') }) }, @{ x = (New-Place @{ mention = @(1..11 | ForEach-Object { "a$_@contoso.com" }) }) }, @{ x = (New-Place @{ kind = 'slack' }) }, @{ x = (New-Place @{ to = @('sam@contoso.com') }) }, @{ x = (New-Place @{ id = '../BADWORD' }) },
            @{ x = (New-Place @{ id = '' ; name = 'No link' }) }, @{ x = (New-Place); link = 'https://evil.example/BADWORD' }, @{ x = (New-Mail @{ id = ''; name = 'Another'; from = 'second@contoso.com' }) }, @{ x = (New-Mail @{ id = ''; name = 'Another' }); link = $teams }, @{ x = (New-Place @{ report = @{ every = 'week' } }) }, @{ x = (New-Mail @{ report = 'BADWORD' }) }, @{ x = (New-Mail @{ report = @{ every = 'BADWORD' } }) }, @{ x = (New-Mail @{ report = @{ every = 'Month' } }) }, @{ x = (New-Mail @{ report = @{ day = 8 } }) }, @{ x = (New-Mail @{ report = @{ hour = 24 } }) }, @{ x = (New-Mail @{ report = @{ hour = '7' } }) }, @{ x = (New-Mail @{ report = @{ format = 'exe' } }) }, @{ x = (New-Mail @{ report = @{ leaveOut = @('computer') } }) }, @{ x = (New-Mail @{ report = @{ evil = 'BADWORD' } }) }, @{ x = (New-Mail @{ from = 'other@contoso.com' }) }, @{ x = (New-Mail @{ to = @() }) }, @{ x = (New-Mail); link = $teams }, @{ x = 'BADWORD' }, @{ x = $null }
        foreach ($b in $bad) { $a = Send-Page BuilderAlertSave @{ place = $b.x; link = $b.link; etag = $e }; $t = $b | ConvertTo-Json -Depth 5 -Compress; Assert-Equal $a.StatusCode 400 $t; Assert-True ($a.Json.problems.Count -ge 1) $t; Assert-True ("$($a.Body)$script:Log" -notmatch 'BADWORD|TOPSECRET|evil') $t }
        Assert-Equal (Get-Tag) $e; Assert-Equal @((Get-Var Asked) -match 'vault').Count 0
    }
    It 'keeps the list before every change, and changes nothing when it cannot' {
        Set-Start; $was = Get-Blob 'alerts.json'; $a = Send-Page BuilderAlertRemove @{ id = 'slack-desk'; etag = (Get-Tag) }; Assert-Equal $a.StatusCode 200; Assert-True ($script:Log -match 'alertRemove done, removed slack place slack-desk$') $script:Log
        $kept = @((Get-Var Blobs).Keys -match '/touchdown-access/history/alerts-\d{8}-\d{6}-[0-9a-f]{8}\.json$'); Assert-Equal $kept.Count 1; Assert-Equal ([Text.Encoding]::UTF8.GetString((Get-Var Blobs)[$kept[0]].Bytes)) $was
        $w = @((Get-Var Asked) -match '^Put '); Assert-True ($w[0] -match '/history/alerts-' -and $w[1] -match '/touchdown-access/alerts\.json$') 'the copy comes first'
    }
    It 'does not take a link as the name' { Set-Start; $a = Send-Page BuilderAlertSave @{ place = (New-Place @{ id = ''; name = 'https://hooks.slack.com/services/TOPSECRET' }); link = $teams; etag = (Get-Tag) }; Assert-Equal $a.StatusCode 400; Assert-True ($a.Body -match 'cannot be a link' -and "$($a.Body)$script:Log" -notmatch 'TOPSECRET') }
    It 'takes the alert for pre-provisioning, and does not add it to a place that names its own' {
        Set-Start; $a = Send-Page BuilderAlertSave @{ place = (New-Place @{ types = @('failed', 'provisioned') }); etag = (Get-Tag) }; Assert-Equal $a.StatusCode 200 $a.Body; Assert-Equal ($a.Json.places[0].types -join ',') 'provisioned,failed'
        Assert-Equal (& $mod { param($p) $h = [pscustomobject]$p; Test-TdHookWants $h provisioned } (New-Place)) $false; Assert-Equal (& $mod { Test-TdHookWants ([pscustomobject]@{ events = @('started', 'completed', 'failed') }) provisioned }) $false
        $s = (Send-Page BuilderAlerts).Json.samples.provisioned.full; Assert-Equal $s.Title 'Pre-provisioning completed: CONTOSO-PC-01'; Assert-True (($s | ConvertTo-Json -Depth 8) -notmatch 'Person|pat@|After sign-in|failed|yet')
    }
    It 'takes the quiet alert, and does not add it to a place that names its own' {
        Set-Start; $a = Send-Page BuilderAlertSave @{ place = (New-Place @{ types = @('failed', 'quiet') }); etag = (Get-Tag) }; Assert-Equal $a.StatusCode 200 $a.Body; Assert-Equal ($a.Json.places[0].types -join ',') 'failed,quiet'
        Assert-Equal (@(& $mod { param($p) $h = [pscustomobject]$p; Test-TdHookWants $h quiet } (New-Place))) $false; Assert-Equal (& $mod { Test-TdHookWants ([pscustomobject]@{ events = @('started', 'completed', 'failed') }) quiet }) $false
    }
    It 'changes an email place' { Set-Start; $a = Send-Page BuilderAlertSave @{ place = (New-Mail @{ to = @('sam@contoso.com', 'pat@contoso.com') }); etag = (Get-Tag) }; Assert-Equal $a.StatusCode 200 $a.Body; Assert-Equal $a.Json.places[2].to.Count 2 }
    It 'takes at most 20' { Reset-Azure; Set-Places @(1..20 | ForEach-Object { New-Place @{ id = "p$_"; name = "Place $_" } }); $a = Send-Page BuilderAlertSave @{ place = (New-Place @{ id = ''; name = 'More' }); link = $teams; etag = (Get-Tag) }; Assert-Equal $a.StatusCode 400; Assert-Equal (Get-Var Vault).Count 0 }
    It 'never writes over what somebody else changed' {
        Set-Start; $e = Get-Tag; Set-Places (New-Place); Assert-Equal (Send-Page BuilderAlertSave @{ place = (New-Place); link = $teams; etag = $e }).StatusCode 409; Assert-Equal @((Get-Var Asked) -match 'vault').Count 0
        Set-Start; $e = Get-Tag; Set-Var Before $mod.NewBoundScriptBlock({ Set-Fake 'https://touchdownrecab12.blob.core.windows.net/touchdown-access/alerts.json' ([Text.Encoding]::UTF8.GetBytes('{"places":[]}')) })
        $a = Send-Page BuilderAlertSave @{ place = (New-Place); link = $teams; etag = $e }; Assert-Equal $a.StatusCode 409; Assert-True ($a.Json.message -match 'link was saved'); Assert-True ($script:Log -match 'refused, somebody else was first, but a new link was saved for teams place teams-it') $script:Log; Assert-Equal (Get-Blob 'alerts.json') '{"places":[]}'
    }
    It 'changes nothing when Key Vault says no or does not answer' {
        foreach ($code in 403, 429, 500, -1) { Set-Start; $e = Get-Tag; Set-Var VaultCode $code; $a = Send-Page BuilderAlertSave @{ place = (New-Place @{ id = ''; name = 'New' }); link = $teams; etag = $e }; Assert-Equal $a.StatusCode 503 $code; Assert-True ("$($a.Body)$script:Log" -notmatch 'TOPSECRET') $code; Assert-Equal (Get-Tag) $e $code }
    }
}
Describe 'Removing and testing a place' {
    It 'takes it out of the file, then writes over the link' {
        Set-Start; $a = Send-Page BuilderAlertRemove @{ id = 'teams-it'; etag = (Get-Tag) }; Assert-Equal $a.StatusCode 200; Assert-Equal ($a.Json.places.id -join ',') 'slack-desk,mail'; Assert-Equal (Get-Var Vault)['alert-teams-it'] 'removed'
        $w = @((Get-Var Asked) -match '^Put '); Assert-True ($w[1] -match 'alerts\.json' -and $w[2] -match 'alert-teams-it'); Assert-Equal (Send-Page BuilderAlertRemove @{ id = 'teams-it'; etag = $a.Json.etag }).StatusCode 404; Assert-Equal (Send-Page BuilderAlertSave @{ place = (New-Place); etag = $a.Json.etag }).StatusCode 404; Assert-Equal (Send-Page BuilderAlertRemove @{ id = 'mail'; etag = 'old' }).StatusCode 409
    }
    It 'says so when the link could not be written over' { Set-Start; $e = Get-Tag; Set-Var VaultCode -1; $a = Send-Page BuilderAlertRemove @{ id = 'teams-it'; etag = $e }; Assert-Equal $a.StatusCode 200; Assert-True ($a.Json.warning -match 'still in Key Vault'); Assert-True ("$($a.Body)$script:Log" -notmatch 'TOPSECRET') }
    It 'adds an email place, with the mailbox that is used already, and keeps how the report comes' {
        Set-Start; $a = Send-Page BuilderAlertSave @{ place = (New-Mail @{ id = ''; name = 'IT team'; report = @{ every = 'week'; day = 5; hour = 16; format = 'xlsx'; leaveOut = @('policy', 'person') } }); etag = (Get-Tag) }
        Assert-Equal $a.StatusCode 200 $a.Body; $p = $a.Json.places[-1]; Assert-Equal "$($p.kind) $($p.report.every) $($p.report.day) $($p.report.hour) $($p.report.format) $($p.report.leaveOut -join ',')" 'email week 5 16 xlsx person,policy'; Assert-Equal @((Get-Var Asked) -match 'vault').Count 0; Assert-True ($script:Log -notmatch 'contoso') $script:Log
        $b = Send-Page BuilderAlertSave @{ place = (New-Mail @{ id = $p.id; name = 'IT team'; report = @{ every = 'day' } }); etag = $a.Json.etag }; Assert-Equal "$($b.Json.places[-1].report.every) $($b.Json.places[-1].report.hour)" 'day 7'; Assert-True ($script:Log -match 'changed email place \S+: report$') $script:Log
        $c = Send-Page BuilderAlertSave @{ place = (New-Mail @{ id = $p.id; name = 'IT team'; types = @('failed'); report = @{ every = 'day' } }); etag = $b.Json.etag }; Assert-Equal $c.Json.places[-1].PSObject.Properties['report'] $null 'no report, no settings for it'
    }
    It 'keeps two reports with their own schedules from the same mailbox' {
        Set-Start; $a = Send-Page BuilderAlertSave @{ place = (New-Mail @{ id = ''; name = 'Help desk'; types = @('daily'); report = @{ every = 'week'; day = 1 } }); etag = (Get-Tag) }; $b = Send-Page BuilderAlertSave @{ place = (New-Mail @{ id = ''; name = 'Manager'; types = @('daily'); to = @('boss@contoso.com'); report = @{ every = 'month'; hour = 8; format = 'pdf' } }); etag = $a.Json.etag }
        Assert-Equal $b.StatusCode 200 $b.Body; Assert-Equal ((@($b.Json.places | Select-Object -Last 2) | ForEach-Object { "$($_.name) $($_.report.every) $($_.report.hour) $($_.report.format)" }) -join '|') 'Help desk week 7 html|Manager month 8 pdf'
    }
    It 'asks for the report with one word, and only for a place that gets it' {
        Set-Start; $a = Send-Page BuilderAlertTest @{ id = 'mail'; about = 'report'; to = @('evil@x.com') }; Assert-Equal $a.StatusCode 202 $a.Body; $q = (Get-Var Queue)[0]; Assert-Equal "$($q.Queue) $($q.Item.PSObject.Properties.Name -join ',') $($q.Item.about)" 'touchdown-test id,whenUtc,about report'
        Assert-Equal (Send-Page BuilderAlertTest @{ id = 'mail'; about = 'report' }).StatusCode 429; Assert-Equal (Send-Page BuilderAlertTest @{ id = 'mail' }).StatusCode 202 'the test alert is counted on its own'; Assert-Equal (Send-Page BuilderAlertTest @{ id = 'teams-it'; about = 'report' }).StatusCode 400
    }
    It 'puts only the place and the time in the queue, once a minute' {
        Set-Start; $a = Send-Page BuilderAlertTest @{ id = 'teams-it'; text = 'my own words' }; Assert-Equal $a.StatusCode 202 $a.Body; Assert-True ($script:Log -match 'alertTest done, sent to teams place teams-it'); $q = (Get-Var Queue)[0]; Assert-Equal $q.Queue 'touchdown-test'; Assert-Equal ($q.Item.PSObject.Properties.Name -join ',') 'id,whenUtc'
        Assert-Equal (Send-Page BuilderAlertTest @{ id = 'teams-it' }).StatusCode 429; Assert-Equal (Send-Page BuilderAlertTest @{ id = 'slack-desk' }).StatusCode 202; Assert-Equal (Send-Page BuilderAlertTest @{ id = 'nobody' }).StatusCode 404; Assert-Equal (Get-Var Queue).Count 2
    }
    It 'sends at most 10 an hour in all' {
        Reset-Azure; $ok = & $mod { $t = [DateTime]'2026-01-01'; $r = @(1..12 | ForEach-Object { [bool](Test-TdTestRoom "p$_" $t) }); $r += [bool](Test-TdTestRoom 'p1' $t.AddMinutes(61)); $r }
        Assert-Equal @($ok[0..9] -eq $true).Count 0; Assert-Equal @($ok[10..11] -eq $false).Count 0; Assert-Equal $ok[12] $false
    }
}
Describe 'The relay sends' {
    It 'to the link in Key Vault, without following another address' {
        Set-Start; Assert-Equal (Use-Relay { Send-TdNotification (New-Item1 -ById) }) 'True'; $p = (Get-Var Posts)[0]; Assert-Equal $p.Uri $teams; Assert-Equal $p.Hops 0; Assert-Equal @((Get-Var Asked) -match '^Put').Count 0 'it never writes a link'; Assert-Equal @((Get-Var Asked) -match 'touchdown-webhooks').Count 0 'and never looks at the old list'
    }
    It 'uses a new link right away, and never a removed one' {
        Set-Start; [void](Use-Relay { Send-TdNotification (New-Item1) }); (Get-Var Vault)['alert-teams-it'] = "${teams}NEW"; [void](Use-Relay { Send-TdNotification (New-Item1) }); Assert-Equal (Get-Var Posts)[1].Uri "${teams}NEW"
        foreach ($gone in 'removed', '', 'https://evil.example/TOPSECRET', $slack) { (Get-Var Vault)['alert-teams-it'] = $gone; $l = Use-Relay { Send-TdNotification (New-Item1) }; Assert-True ($l -match 'was not sent' -and $l -match 'False' -and $l -notmatch 'TOPSECRET') $l }
        (Get-Var Vault).Remove('alert-teams-it'); Assert-True ((Use-Relay { Send-TdNotification (New-Item1) }) -match 'no link'); Assert-Equal (Get-Var Posts).Count 2
    }
    It 'throws when it may work later, so the queue tries again, and never says the link' {
        Set-Start; foreach ($c in 403, 429, 503, -1) { Set-Var VaultCode $c; Assert-True ((Use-Relay { Send-TdNotification (New-Item1) }) -match 'THROWN') $c }; Set-Var VaultCode 0
        foreach ($c in 307, 400, 403, 404) { Set-Var PostCode $c; $l = Use-Relay { Send-TdNotification (New-Item1) }; Assert-True ($l -match "THROWN Sending to the alert place 'IT alerts' failed \($(if ($c -gt 0) { "HTTP $c" } else { 'no answer' })\)" -and $l -notmatch 'TOPSECRET') "$c $l" }; Set-Var PostCode 200
        Set-Var HookCache $null; Set-Var BlobCode 503; Assert-True ((Use-Relay { Send-TdNotification (New-Item1) }) -match 'THROWN'); Set-Var BlobCode 0; Assert-Equal (Get-Var Posts).Count 0
    }
    It 'skips only the place it cannot use, and never goes back to the old list' {
        Set-Start; (Get-Var Vault)['touchdown-webhooks'] = "[{`"name`":`"it`",`"kind`":`"slack`",`"url`":`"$slack`",`"types`":[`"failed`"]}]"
        Set-Places (New-Place @{ types = @('nope') }), (New-Place @{ id = 'slack-desk'; name = 'Desk'; kind = 'slack' }); $l = Use-Relay { (& $mod { Get-TdWebhook }).id }; Assert-True ($l -match 'Place 1' -and $l -match 'slack-desk')
        foreach ($t in 'broken', '{}', '[]') { Set-Blob 'alerts.json' $t; Set-Var HookCache $null; Assert-True ((Use-Relay { Send-TdNotification (New-Item1 'it') }) -match 'THROWN.*damaged') $t }; Assert-Equal (Get-Var Posts).Count 0
        Set-Places @(); Assert-Equal (Use-Relay { @(& $mod { Get-TdWebhook }).Count }) '0' 'an empty list is a list'
    }
    It 'finds the place of a message queued before the switch, once' {
        Reset-Azure; Set-Places (New-Place @{ id = 'it-team'; name = 'Renamed later' }), (New-Place @{ id = 'teams-hr'; name = 'HR Team' }); $v = Get-Var Vault; $v['alert-it-team'] = $teams; $v['alert-teams-hr'] = "${teams}HR"
        Assert-Equal (Use-Relay { Send-TdNotification (New-Item1 'it-team') }) 'True'; Assert-Equal (Use-Relay { Send-TdNotification (New-Item1 'HR Team') }) 'True'; Assert-Equal ((Get-Var Posts).Uri -join ',') "$teams,${teams}HR"
        Assert-True ((Use-Relay { Send-TdNotification (New-Item1 'HR Team' -ById) }) -match 'no longer exists') 'a new message names an id, never a name'
    }
    It 'queues one for each place by its id, when the list could not be read before' {
        Set-Start; Assert-Equal (Use-Relay { Send-TdNotification (New-Item1 '') }) 'False'; $q = @((Get-Var Queue) | ForEach-Object { $_.Item }); Assert-Equal ($q.Webhook -join ',') 'teams-it,slack-desk'; Assert-Equal @($q | Where-Object ById -eq $true).Count 2; Assert-Equal $q[0].Run.DeviceName 'CONTOSO-PC-01'
    }
    It 'still works with only the list from before, with the same rules for a link' {
        Reset-Azure; (Get-Var Vault)['touchdown-webhooks'] = "[{`"name`":`"it`",`"kind`":`"slack`",`"url`":`"$slack`",`"events`":[`"failed`"]},{`"name`":`"other`",`"kind`":`"teams`",`"url`":`"https://hook.example/TOPSECRET`",`"events`":[`"failed`"]}]"
        Assert-Equal (Use-Relay { Send-TdNotification (New-Item1 'it') }) 'True'; Assert-Equal (Get-Var Posts)[0].Uri $slack; Assert-Equal (Get-Var Posts)[0].Hops 0 'an answer that points somewhere else is not followed'
        $l = Use-Relay { Send-TdNotification (New-Item1 'other') }; Assert-True ($l -match "not sent to 'other'" -and $l -match 'False' -and $l -notmatch 'TOPSECRET|hook\.example') $l; Assert-Equal (Get-Var Posts).Count 1
        [void](Use-Relay { Send-TdNotification (New-Item1 '') }); Assert-Equal (Get-Var Queue)[0].Item.Webhook 'it'; Assert-Equal (Get-Var Queue)[0].Item.ById $null
        (Get-Var Vault)['touchdown-webhooks'] = "[{`"url`":`"$slack`" oops"; Set-Var HookCache $null; $l = Use-Relay { Send-TdNotification (New-Item1 'it') }; Assert-True ($l -match 'THROWN' -and $l -notmatch 'TOPSECRET') $l
    }
}
Describe 'When the list of places is still next to the checklist' {
    It 'the relay reads it there, and writes nothing' {
        Reset-Azure; $script:ListsAt = 'touchdown-config'; Set-Places (New-Place); (Get-Var Vault)['alert-teams-it'] = $teams; (Get-Var Asked).Clear(); Assert-Equal (Use-Relay { Send-TdNotification (New-Item1) }) 'True'; Assert-Equal @((Get-Var Asked) -match '^Put').Count 0
        $script:ListsAt = 'touchdown-access'; Set-Places @(); Assert-True ((Use-Relay { Send-TdNotification (New-Item1) }) -match 'no longer exists') 'the new place always wins'
    }
    It 'the page moves it, and a change goes to the new place only' {
        Reset-Azure; $script:ListsAt = 'touchdown-config'; Set-Places (New-Place); $was = Get-Blob 'alerts.json'; $script:ListsAt = 'touchdown-access'; $a = Send-Page BuilderAlerts; Assert-Equal $a.Json.old $false; Assert-Equal $a.Json.places[0].id 'teams-it'; Assert-Equal (Get-Blob 'alerts.json') $was
        Assert-Equal (Send-Page BuilderAlertRemove @{ id = 'teams-it'; etag = $a.Json.etag }).StatusCode 200; Assert-Equal @((Get-Blob 'alerts.json' | ConvertFrom-Json).places).Count 0; $script:ListsAt = 'touchdown-config'; Assert-Equal (Get-Blob 'alerts.json') $was
    }
}
Describe 'When Teams or Slack is busy' {
    It 'waits as long as it asks for, and does not count that as a failure' {
        Set-Start; Set-Var PostCode 429
        foreach ($c in @('90', 90), @('', 60), @([DateTimeOffset]::UtcNow.AddSeconds(300).ToString('R'), 300)) {
            (Get-Var Queue).Clear(); (Get-Var Late).Clear(); Set-Var PostWait $c[0]; $l = Use-Relay { Send-TdNotification (New-Item1 -ById) }; Assert-True ($l -match 'False' -and $l -match 'is busy' -and $l -notmatch 'THROWN|TOPSECRET') $l
            Assert-Equal (Get-Var Queue).Count 1; Assert-True ((Get-Var Late)[0] -match '^\?visibilitytimeout=(\d+)&messagettl=604800$') "$((Get-Var Late)[0])"; Assert-True ([Math]::Abs([int]$Matches[1] - $c[1]) -le 5) "$($Matches[1])"
        }
        $i = (Get-Var Queue)[0].Item; Assert-Equal "$($i.Webhook) $($i.ById) $($i.Type) $($i.Run.DeviceName)" 'teams-it True failed CONTOSO-PC-01'; Assert-True ([bool]$i.WaitingSinceUtc)
        Set-Var PostCode 200; Assert-Equal (Use-Relay { Send-TdNotification $i }) 'True'; Assert-True ((Get-Var Posts)[0].Body -match 'CONTOSO-PC-01')
    }
    It 'gives up when a queue could not keep it that long, or cannot take it' {
        Set-Start; Set-Var PostCode 429; Set-Var PostWait '60'; $i = New-Item1; $i.WaitingSinceUtc = [DateTime]::UtcNow.AddDays(-6).ToString('o'); Assert-True ((Use-Relay { Send-TdNotification $i }) -match 'THROWN.*HTTP 429'); Set-Var PostWait '900000'; Assert-True ((Use-Relay { Send-TdNotification (New-Item1) }) -match 'THROWN.*HTTP 429'); Assert-Equal (Get-Var Queue).Count 0
        Set-Var PostWait '60'; Set-Var QueueDown $true; Assert-True ((Use-Relay { Send-TdNotification (New-Item1) }) -match 'THROWN') 'then the queue tries this one again'
    }
    It 'waits longer each time when it is down, for up to 6 days, and never uses up a try' {
        foreach ($code in 408, 500, 503) {
            Set-Start; Set-Var PostCode $code; $i = New-Item1 -ById; $i.Extra = 'stays'; $waits = foreach ($n in 1..7) { (Get-Var Queue).Clear(); (Get-Var Late).Clear(); $l = Use-Relay { Send-TdNotification $i }; Assert-True ($l -match 'False' -and $l -notmatch 'THROWN|TOPSECRET') $l; $i = (Get-Var Queue)[0].Item; [int]((Get-Var Late)[0] -replace '^\D+(\d+).*', '$1') }
            Assert-Equal ($waits -join ',') '60,120,240,480,900,900,900' $code; Assert-Equal $i.Extra 'stays'; Assert-Equal (Get-Var Posts).Count 0
            Set-Var PostCode 200; Assert-Equal (Use-Relay { Send-TdNotification $i }) 'True' 'and then it arrives'; Assert-Equal (Get-Var Posts).Count 1
            Set-Var PostCode $code; $i.WaitingSinceUtc = [DateTime]::UtcNow.AddDays(-6.1).ToString('o'); Assert-True ((Use-Relay { Send-TdNotification $i }) -match "THROWN.*HTTP $code") 'after that the queue tries it 8 times and keeps it apart, and Live shows it'
        }
        Set-Start; Set-Var PostCode 503; Set-Var PostWait '1200'; [void](Use-Relay { Send-TdNotification (New-Item1) }); Assert-True ((Get-Var Late)[0] -match '=1200&') 'it knows better itself'
    }
    It 'tries 3 times in all when it can be there already, and then counts it' {
        $was = & $mod { ${function:script:Add-TdHealth} }; & $mod { $script:Dropped = 0; function script:Add-TdHealth { param([switch]$DroppedAlert, [switch]$Now) if ($DroppedAlert) { $script:Dropped++ } } }
        try {
            foreach ($code in 502, 504, -1) {
                Set-Start; Set-Var Dropped 0; Set-Var PostCode $code; $i = New-Item1 -ById; $waits = foreach ($n in 1, 2) { (Get-Var Queue).Clear(); (Get-Var Late).Clear(); [void](Use-Relay { Send-TdNotification $i }); $i = (Get-Var Queue)[0].Item; [int]((Get-Var Late)[0] -replace '^\D+(\d+).*', '$1') }
                Assert-Equal ($waits -join ',') '300,3600' $code; Assert-Equal (Get-Var Dropped) 0; (Get-Var Queue).Clear(); $l = Use-Relay { Send-TdNotification $i }; Assert-True ($l -match 'no clear answer' -and $l -match 'False' -and $l -notmatch 'THROWN|TOPSECRET') $l; Assert-Equal "$((Get-Var Queue).Count) $(Get-Var Dropped)" '0 1' $code
            }
            # Also when it was down for days before that.
            Set-Start; Set-Var Dropped 0; Set-Var PostCode 504; $i = New-Item1 -ById; $i.WaitingSinceUtc = [DateTime]::UtcNow.AddDays(-7).ToString('o'); Assert-True ((Use-Relay { Send-TdNotification $i }) -notmatch 'THROWN'); Assert-Equal (Get-Var Dropped) 1
        } finally { & $mod { param($w) Set-Item function:script:Add-TdHealth $w } $was }
    }
    It 'knows the difference between no connection and no answer' {
        $was = & $mod { ${function:script:Invoke-WebRequest} }
        try { foreach ($x in @('ConnectionError', 60), @('NameResolutionError', 60), @('ResponseEnded', 300), @('Unknown', 300)) {
            Set-Start; & $mod { param($e) $script:NetError = $e; function script:Invoke-WebRequest { param($Uri, $Method, $Headers, $Body, $ContentType, $TimeoutSec, $MaximumRedirection, [switch]$SkipHttpErrorCheck) if ($Method -eq 'Post' -and $Uri -notlike '*queue.core*') { throw [Net.Http.HttpRequestException]::new([Net.Http.HttpRequestError]$script:NetError, 'no') }; Get-Fake $Uri $Method $Headers $Body $MaximumRedirection } } $x[0]
            [void](Use-Relay { Send-TdNotification (New-Item1) }); Assert-True ((Get-Var Late)[0] -match "=$($x[1])&") "$($x[0]) $((Get-Var Late)[0]) $script:Log"
        } } finally { & $mod { param($w) Set-Item function:script:Invoke-WebRequest $w } $was }
    }
    It 'says first when it happened after a wait of more than 10 minutes, and whether the computer is ready by now' {
        $now = [DateTimeOffset]::UtcNow; $was = & $mod { ${function:script:Get-TdRun} }; $line = { param($Item) Set-Start; (Get-Var Posts).Clear(); Assert-Equal (Use-Relay { Send-TdNotification $Item }) 'True'; $t = (Get-Var Posts)[0].Body; $m = [regex]::Match($t, '\*\*Delayed:\*\* ([^"]+)'); if ($m.Success) { $m.Groups[1].Value } }
        $make = { param($Type, $At, $Waited, $Trouble) $i = New-Item1 -Type $Type; $i.TimeUtc = $At.ToString('yyyy-MM-ddTHH:mm:ssZ'); if ($Waited) { $i.WaitingSinceUtc = $now.AddMinutes(-$Waited).ToString('yyyy-MM-ddTHH:mm:ssZ') }; if ($Trouble) { $i.Trouble = $true }; $i }
        $say = { param($At) $text = & $mod { param($t, $f) Get-TdLocalTime $t $f } $At.ToString('o') "MMM d 'at' h:mm tt"; if ((& $mod { param($t) Get-TdLocalTime $t 'yyyyMMdd' } $At.ToString('o')) -eq (& $mod { param($t) Get-TdLocalTime $t 'yyyyMMdd' } $now.ToString('o'))) { "this happened $($text -replace '^\w+ \d+ ')" } else { "this happened on $text" } }
        foreach ($type in 'started', 'completed', 'failed', 'accepted') { $at = $now.AddMinutes(-30); Assert-Equal (& $line (& $make $type $at 25)) (& $say $at) $type }
        $at = $now.AddDays(-2); $t = & $line (& $make completed $at 2800); Assert-Equal $t (& $say $at); Assert-True ($t -cmatch '^this happened on [A-Z][a-z]{2} \d+ at \d+:\d\d [AP]M') $t
        foreach ($w in 0, 5, 9) { Assert-True (-not (& $line (& $make completed $at $w))) "$w" }
        try {
            foreach ($x in @('ready', $true, '. By now it is ready to work.'), @('problems', $true, ''), @('ready', $false, '')) { & $mod { param($f) $script:NowFinish = $f; function script:Get-TdRun { [pscustomobject]@{ Finish = $script:NowFinish } } } $x[0]; Assert-Equal (& $line (& $make completed $at 2800 $x[1])) "$(& $say $at)$($x[2])" "$($x[0]) $($x[1])" }
            & $mod { function script:Get-TdRun { throw 'the table is down' } }; $i = & $make completed $at 2800 $true; Set-Start; $l = Use-Relay { Send-TdNotification $i }; Assert-True ($l -match 'True' -and $l -notmatch 'THROWN') $l; Assert-True ((Get-Var Posts)[0].Body.Contains((& $say $at))) 'and it goes out'; Assert-True ((Get-Var Posts)[0].Body -notmatch 'ready to work')
        } finally { & $mod { param($w) Set-Item function:script:Get-TdRun $w } $was }
        # A place cannot hide this line, and it comes first.
        $m = & $mod { param($i) Add-TdLateLine (Hide-TdGroup (Get-TdMessage -Run $i.Run -Type failed -TimeUtc $i.TimeUtc) @('overview', 'timing')) $i } (& $make failed $at 2800); Assert-Equal "$(@($m.Groups)[0].Key) $(@($m.Groups)[0].Rows.Keys)" 'attention Delayed'
    }
    It 'says when it happened when the relay was stopped with the alert in its hands' {
        # The first try ends without an answer and without a mark. The queue gives out the same message again, 10 minutes later.
        $now = [DateTimeOffset]::UtcNow; $at = $now.AddMinutes(-11.6); $i = New-Item1 -Type started; $i.TimeUtc = $at.ToString('yyyy-MM-ddTHH:mm:ssZ')
        $notify = { param($Item, $Queued) Set-Start; (Get-Var Posts).Clear(); $path = $env:PSModulePath; $env:PSModulePath = "$root\Relay\Modules;$path"; try { $l = Use-Relay { & "$root\Relay\Notify\run.ps1" -Item $Item -TriggerMetadata @{ InsertionTime = $Queued } } } finally { $env:PSModulePath = $path }; Assert-True ($l -notmatch 'THROWN') $l; @(Get-Var Posts).Count; (Get-Var Posts)[0].Body -match '\*\*Delayed:\*\* this happened (at|on) ' }
        foreach ($t in $at, $at.UtcDateTime, $at.ToString('o'), ('"' + $at.ToString('o') + '"')) { Assert-Equal ((& $notify $i $t) -join ' ') '1 True' "$($t.GetType().Name) $t" }
        foreach ($t in $now.AddMinutes(-2), $null, 'no time') { Assert-Equal ((& $notify $i $t) -join ' ') '1 False' "$t" }
        # This one waited 10 minutes on purpose.
        $i = New-Item1 -Type accepted; $i.TimeUtc = $at.ToString('yyyy-MM-ddTHH:mm:ssZ'); $i.AnswerSeq = 4; $was = & $mod { ${function:script:Test-TdAnswerTold} }
        try { & $mod { function script:Test-TdAnswerTold { $false } }; Assert-Equal ((& $notify $i $at) -join ' ') '1 False'; Assert-Equal ((& $notify $i $now.AddMinutes(-21)) -join ' ') '1 True' } finally { & $mod { param($w) Set-Item function:script:Test-TdAnswerTold $w } $was }
    }
    It 'does not send a test later' { Set-Start; Set-Var PostCode 429; $l = Use-Relay { & "$root\Relay\TestAlert\run.ps1" -Item @{ id = 'teams-it'; whenUtc = [DateTime]::UtcNow.ToString('o') } }; Assert-True ($l -match 'was not sent') $l; Assert-Equal (Get-Var Queue).Count 0 }
}
Describe 'Alerts that are never sent' {
    It 'are counted when a place has no good link, and a test is not' {
        # The relay keeps the count (Add-TdHealth in Touchdown.Relay.psm1). This only looks at who asks for it.
        $was = & $mod { ${function:script:Add-TdHealth} }; & $mod { $script:Dropped = 0; function script:Add-TdHealth { param([switch]$DroppedAlert, [switch]$Now) if ($DroppedAlert) { $script:Dropped++ } } }
        try {
            Set-Start; (Get-Var Vault)['alert-teams-it'] = 'removed'; [void](Use-Relay { Send-TdNotification (New-Item1) }); (Get-Var Vault)['alert-teams-it'] = 'https://evil.example/x'; [void](Use-Relay { Send-TdNotification (New-Item1) }); Assert-Equal (Get-Var Dropped) 2
            [void](Use-Relay { Send-TdNotification @{ Webhook = 'teams-it'; ById = $true; Type = 'test' } }); [void](Use-Relay { Send-TdNotification (New-Item1 'nobody') }); Assert-Equal (Get-Var Dropped) 2 'somebody removed that place on purpose'
        } finally { & $mod { param($w) Set-Item function:script:Add-TdHealth $w } $was }
    }
}
Describe 'An alert without a place, when the queue fails halfway' {
    $start = { Set-Start; Set-Places (New-Place), (New-Place @{ id = 'slack-desk'; name = 'Desk'; kind = 'slack' }), (New-Mail @{ types = @('failed') }) }; $item = { $i = New-Item1 ''; $i.Webhook = ''; $i }
    $got = { $q = Get-Var Queue; $x = @($q.ToArray() | ForEach-Object { if ($_.Item.Webhook) { $_.Item.Webhook } else { "again:$($_.Item.Places -join '+')" } }) -join ','; $script:Last = if ($q.Count) { $q[$q.Count - 1].Item }; $q.Clear(); $x }
    It 'tries only the places again that did not get it' {
        & $start; Set-Var QueueDown { param($m) $m.Webhook -eq 'slack-desk' }; Assert-True ((Use-Relay { Send-TdNotification (& $item) }) -notmatch 'THROWN') $script:Log; Assert-Equal (& $got) 'teams-it,mail,again:slack-desk'
        $next = $script:Last; Assert-True ((Use-Relay { Send-TdNotification $next }) -match 'THROWN') 'nothing worked: this uses up a try, so it ends'; Assert-Equal (& $got) ''
        Set-Var QueueDown $false; [void](Use-Relay { Send-TdNotification $next }); Assert-Equal (& $got) 'slack-desk' 'also when Restore-TouchdownQueue.ps1 put it back'; Assert-True (-not $script:Last.PSObject.Properties['Places'])
    }
    It 'remembers who has it when nothing more can be queued' {
        & $start; Set-Var QueueDown { param($m) $m.Webhook -ne 'teams-it' }; Assert-True ((Use-Relay { Send-TdNotification (& $item) }) -match 'THROWN'); Assert-Equal (& $got) 'teams-it'
        Assert-True ((Use-Relay { Send-TdNotification (& $item) }) -match 'THROWN'); Assert-Equal (& $got) '' 'not a second one'
        Set-Var QueueDown $false; [void](Use-Relay { Send-TdNotification (& $item) }); Assert-Equal (& $got) 'slack-desk,mail'; [void](Use-Relay { Send-TdNotification (& $item) }); Assert-Equal (& $got) 'teams-it,slack-desk,mail' 'and then it is forgotten'
    }
    It 'the rest of a quiet alert goes out, although the setup is already marked' {
        Set-Start; Set-Places (New-Place @{ types = @('quiet') }), (New-Mail @{ types = @('quiet') }); $q = & $mod { New-TdSampleRun quiet }; $q | Add-Member QuietAlert 'sent' -Force; (Get-Var Marks)[$q.RowKey] = $q
        $i = @{ Type = 'quiet'; DeviceId = $q.PartitionKey; RunId = $q.RowKey; TimeUtc = '2026-01-15T16:10:00Z'; Detail = ''; Run = $q; Places = @('mail') }; [void](Use-Relay { Send-TdQuietItem $i }); Assert-Equal (& $got) 'mail' $script:Log
    }
}
Describe 'The quiet alert' {
    It 'counts the silence until now when the watch gives the last sign of life as the time' {
        $seen = [DateTime]::UtcNow.AddMinutes(-50).ToString('yyyy-MM-ddTHH:mm:ssZ'); $r = & $mod { New-TdSampleRun quiet }; $r.LastSeenUtc = $seen; $m = & $mod { param($r, $t) Get-TdMessage -Run $r -Type quiet -TimeUtc $t } $r $seen
        Assert-True (@($m.Groups | ForEach-Object { $_.Rows['Last heard'] } | Where-Object { $_ })[0] -match ', (49|50|51) min ago$')
    }
    It 'goes out from what the watch queues, with only the numbers of the run too' {
        Set-Start; Set-Places (New-Place @{ types = @('quiet') }), (New-Place @{ id = 'slack-desk'; name = 'Desk'; kind = 'slack'; types = @('failed') }), (New-Mail @{ types = @('quiet') }); $q = & $mod { New-TdSampleRun quiet }; (Get-Var Marks)[$q.RowKey] = $q
        $full = @{ Type = 'quiet'; DeviceId = $q.PartitionKey; RunId = $q.RowKey; TimeUtc = '2026-01-15T16:10:00Z'; Detail = ''; Run = $q }; $small = @{ Type = 'quiet'; DeviceId = $q.PartitionKey; RunId = $q.RowKey; TimeUtc = '2026-01-15T16:10:00Z' }
        [void](Use-Relay { Send-TdNotification $full }); Assert-Equal (@((Get-Var Queue) | ForEach-Object { $_.Item.Webhook }) -join ',') 'teams-it,mail' 'only the places that want it'
        foreach ($i in $full, $small) { foreach ($to in 'teams-it', 'mail') { $i.Webhook = $to; Assert-Equal (Use-Relay { Send-TdNotification $i }) 'True' $script:Log } }
        foreach ($p in (Get-Var Posts)) { Assert-True ($p.Body -match 'No contact: CONTOSO-PC-01' -and $p.Body -match 'Last heard' -and $p.Body -match '34 min ago' -and $p.Body -match 'has internet') $p.Body }
    }
}
Describe 'How a record and an email look' {
    $env:TOUCHDOWN_TIMEZONE = 'America/Chicago'; $sha = 'AB' * 32
    $record = [pscustomobject]@{ recordId = 'TD-202612-0123456789ABCDEF0123'; decision = 'accepted'; policyShown = $null
        reportedByComputer = [pscustomobject]@{ note = 'What the computer said.'; user = 'jo<b>'; email = 'jo@x.com'; detail = ''; eventUtc = '2026-12-19T16:00:00Z'; deviceName = 'PC-1'; serial = 'SN1'; deviceType = 'laptop'; manufacturer = 'Contoso'; model = 'Book 5'; windows = 'Windows 11 Pro'; build = '26200.1'; touchdownVersion = '1.2.0'; runId = 'r1'; eventNumber = 7
            policy = [pscustomobject]@{ name = 'Computer use'; mode = 'text'; wording = 'I agree'; address = ''; openedUtc = '2026-12-19T15:58:00Z'; decidedUtc = '2026-12-19T15:59:30Z'; reason = ''; timesDeclined = 0; sha256 = $sha } }
        seenByRelay = [pscustomobject]@{ note = 'n'; receivedUtc = '2026-12-19T16:00:01Z'; computerClock = [pscustomobject]@{ note = 'right' }; intuneDeviceId = 'd1'; certificateSha256 = 'CD' * 32; certificateIssuer = 'CA'; certificateExpiresUtc = '2027-12-19T16:00:00Z' }
        fromIntune = [pscustomobject]@{ note = 'n'; deviceName = 'PC-1'; serial = 'SN1'; primaryUser = 'jo@x.com' }; userCheck = [pscustomobject]@{ claimedByComputer = 'jo'; primaryUserInIntune = 'jo@x.com'; note = 'Yes.' } }
    It 'keeps every fact on the record, with the answer and its time at the top' {
        $h = & $mod { param($r) ConvertTo-TdRecordHtml $r } $record; foreach ($t in $sha, ('CD' * 32), $record.recordId, 'jo&lt;b&gt;', 'jo@x.com', 'I agree', 'Computer use', 'SN1', 'd1', '1.2.0', 'r1, event 7', '2026-12-19T15:58:00Z', '2026-12-19T15:59:30Z', '2026-12-19T16:00:01Z', '2027-12-19T16:00:00Z') { Assert-True $h.Contains($t) $t }
        Assert-True ($h -match '(?s)<header>.*Touchdown</p>.*Policy record<br>TD-202612-0123456789ABCDEF0123.*</header>.*class="title yes">.*<h1>Policy accepted</h1><p>[^<]*\(2026-12-19T15:59:30Z\)'); Assert-True ($h -notmatch 'jo<b>|<script|https?://')
        $record.decision = 'declined'; $h = & $mod { param($r) ConvertTo-TdRecordHtml $r } $record; $record.decision = 'accepted'; Assert-True ($h -match 'class="title no">.*<h1>Policy declined</h1>' -and $h -match 'None given')
    }
    It 'prints a record on white paper, with its number on each page' {
        $h = & $mod { param($r) ConvertTo-TdRecordHtml $r } $record; foreach ($t in '<meta name="color-scheme" content="light">', '@page{margin:18mm;', 'content:"Record TD-202612-0123456789ABCDEF0123 \B7  printed from Touchdown"', 'table,tr{break-inside:avoid}', 'th{width:36%') { Assert-True $h.Contains($t) $t }
    }
    It 'uses the shared colors, also in an email' {
        $tokens = '#15181c', '#565e67', '#e0e3e7', '#1a5fd0', '#17754a', '#855300', '#b3261e'; $h = & $mod { param($r) ConvertTo-TdRecordHtml $r } $record
        foreach ($c in [regex]::Matches($h, '#[0-9a-f]{6}').Value) { Assert-True ($c -in $tokens) "record $c" }
        foreach ($x in @('started', '#1a5fd0'), @('provisioned', '#17754a'), @('continued', '#1a5fd0'), @('completed', '#17754a'), @('failed', '#b3261e'), @('quiet', '#855300'), @('declined', '#855300')) {
            $b = & $mod { param($t) $r = New-TdSampleRun $t; $m = Get-TdMessage -Run $r -Type $t -TimeUtc '2026-01-15T16:10:00Z' -LiveUrl 'https://live.example'; $m.Note = 'n'; (ConvertTo-TdEmailBody $m @('it@x.com')).message.body.content } $x[0]
            Assert-True ($b -match "font-size:18px;font-weight:600;color:$($x[1])") "$($x[0]) $b"; Assert-True ($b.Contains('font:14px/1.45') -and $b.Contains('color:#1a5fd0;margin-right')); foreach ($c in [regex]::Matches($b, '#[0-9a-f]{6}').Value) { Assert-True ($c -in $tokens) "$($x[0]) $c" }
        }
    }
}
Describe 'Hiding parts of a message' {
    It 'works for Teams, Slack and email, and keeps what needs attention' {
        $hide = @('applications', 'afterSignIn', 'scripts', 'security', 'policy', 'timing', 'computer'); Reset-Azure; $v = Get-Var Vault; $v['alert-teams-it'] = $teams; $v['alert-s'] = $slack
        foreach ($h in @(), $hide) { Set-Places (New-Place @{ hide = $h }), (New-Place @{ id = 's'; name = 'S'; kind = 'slack'; hide = $h }), (New-Mail @{ hide = $h }); foreach ($to in 'teams-it', 's', 'mail') { Assert-Equal (Use-Relay { Send-TdNotification (New-Item1 $to) }) 'True' } }
        $p = Get-Var Posts; Assert-Equal $p.Count 6
        foreach ($i in 0..2) { foreach ($t in 'Why', 'Still open', 'Do this', 'Apps', 'Microsoft 365 did not install', 'CONTOSO-PC-01') { Assert-True ($p[$i].Body -match $t) "$i $t"; Assert-True ($p[$i + 3].Body -match $t) "$i $t" } }
        $p.Clear(); foreach ($h in @(), $hide) { Set-Places (New-Place @{ hide = $h }), (New-Place @{ id = 's'; name = 'S'; kind = 'slack'; hide = $h }), (New-Mail @{ hide = $h }); foreach ($to in 'teams-it', 's', 'mail') { Assert-Equal (Use-Relay { Send-TdNotification @{ Webhook = $to; Type = 'completed'; Detail = ''; TimeUtc = '2026-01-15T15:48:00Z'; Run = (& $mod { New-TdSampleRun completed }) } }) 'True' } }
        foreach ($i in 0..2) { foreach ($t in 'Apps', 'Scripts', 'Security', 'Policy') { Assert-True ($p[$i].Body -cmatch "${t}:") "$i $t"; Assert-True ($p[$i + 3].Body -cnotmatch "${t}:") "$i $t" }; Assert-True ($p[$i + 3].Body.Contains('CONTOSO-PC-01')) }
    }
    It 'takes out exactly the groups that were chosen' {
        $k = & $mod { $m = (Get-TdSample).completed.full; $all = @($m.Groups.Key); $m = Hide-TdGroup $m @('timing', 'security'); ($all -join ','), (@($m.Groups.Key) -join ',') }; Assert-Equal $k[1] (@($k[0] -split ',' | Where-Object { $_ -notin 'timing', 'security' }) -join ',')
    }
}
Describe 'The test from the page' {
    It 'sends the fixed message to one place' {
        Set-Start; $l = Use-Relay { & "$root\Relay\TestAlert\run.ps1" -Item @{ id = 'slack-desk'; whenUtc = [DateTime]::UtcNow.ToString('o'); Type = 'failed'; text = 'my own words'; Run = $run } }; Assert-Equal (Get-Var Posts).Count 1 $l; $p = (Get-Var Posts)[0]; Assert-Equal $p.Uri $slack; Assert-True ($p.Body -match 'Touchdown alerts are working' -and $p.Body -match 'Alerts: Autopilot enrollment started, Ready to work, Setup failed' -and $p.Body -notmatch 'my own|CONTOSO')
    }
    It 'always uses the newest place' { Set-Start; [void](Use-Relay { Send-TdNotification (New-Item1) }); Set-Blob 'alerts.json' (ConvertTo-Json @{ places = @(New-Place @{ id = 'fresh'; name = 'Fresh' }) } -Depth 5); (Get-Var Vault)['alert-fresh'] = "${teams}F"; [void](Use-Relay { & "$root\Relay\TestAlert\run.ps1" -Item @{ id = 'fresh'; whenUtc = [DateTime]::UtcNow.ToString('o') } }); Assert-Equal (Get-Var Posts)[1].Uri "${teams}F" }
    It 'drops an old one and anything strange, and never fails or tries again' {
        Set-Start; $now = [DateTime]::UtcNow; foreach ($i in @{ id = 'teams-it'; whenUtc = $now.AddMinutes(-11).ToString('o') }, @{ id = 'teams-it'; whenUtc = $now.AddMinutes(11).ToString('o') }, @{ id = 'teams-it' }, @{ whenUtc = $now.ToString('o') }, @{ id = @('teams-it'); whenUtc = $now.ToString('o') }, @{ id = '../x'; whenUtc = $now.ToString('o') }, @{ id = 'nobody'; whenUtc = $now.ToString('o') }, 'words', $null) { Assert-True ((Use-Relay { & "$root\Relay\TestAlert\run.ps1" -Item $i }) -notmatch 'THROWN') }
        Assert-Equal (Get-Var Posts).Count 0; Set-Var PostCode -1; $l = Use-Relay { & "$root\Relay\TestAlert\run.ps1" -Item @{ id = 'teams-it'; whenUtc = $now.ToString('o') } }; Assert-True ($l -match 'was not sent' -and $l -notmatch 'THROWN|TOPSECRET') $l
    }
    It 'waits on its own queue, the way the other queue functions do' { $b = (Get-Content "$root\Relay\TestAlert\function.json" -Raw | ConvertFrom-Json).bindings; $n = (Get-Content "$root\Relay\Notify\function.json" -Raw | ConvertFrom-Json).bindings[0]; Assert-Equal "$($b.type) $($b.name) $($b.queueName) $($b.connection)" "$($n.type) $($n.name) touchdown-test $($n.connection)" }
}
Describe 'The daily summary after the switch' {
    It 'remembers the last day under the old name, and starts a new row' {
        Reset-Azure; $key = { param($n) & $mod { param($n) "daily-$((Get-TdSha256 $n).Substring(0, 24))" } $n }; (Get-Var Marks)[(& $key 'Daily IT')] = [pscustomobject]@{ Day = '2026-01-14'; State = 'sent'; ETag = 'x' }
        $m = & $mod { Get-TdReportMark 'email-daily-it' 'Daily IT' }; Assert-Equal $m.Day '2026-01-14'; Assert-Equal $m.PSObject.Properties['ETag'] $null; Assert-Equal (& $mod { Get-TdReportMark 'email-daily-it' }) $null
        (Get-Var Marks)[(& $key 'email-daily-it')] = [pscustomobject]@{ Day = '2026-01-15'; ETag = 'y' }; Assert-Equal (& $mod { Get-TdReportMark 'email-daily-it' 'Daily IT' }).Day '2026-01-15'
    }
}
Describe 'Moving the list from before' {
    function Reset-Azure { . $script:ResetAzure; $script:ListsAt = $scriptsAt }          # where the scripts write. The relay finds both
    $old = @(@{ name = 'it-team'; kind = 'teams'; url = $teams; types = @('failed', 'started'); details = $true; mention = @('sam@contoso.com') }, @{ name = 'Service Desk'; kind = 'slack'; url = $slack; events = @('completed', 'failed') }, @{ name = 'hr'; kind = 'email'; from = 'touchdown@contoso.com'; to = 'pat@contoso.com'; types = @('accepted', 'daily'); details = $false }, @{ name = 'nothing'; kind = 'teams'; url = $teams; types = @() })
    $say = { param($do) $script:Log = (& { try { & $do } catch { "THROWN $($_.Exception.Message)" } } *>&1 | ForEach-Object { "$_" }) -join "`n"; $script:Said += $script:Log; $script:Log }
    $move = { & $say { Move-TdAlert touchdown-ab12 touchdownrecab12 -Seconds 0 } }
    It 'keeps every place, and what it gets' {
        Reset-Azure; $was = ConvertTo-Json $old -Depth 5 -Compress; (Get-Var Vault)['touchdown-webhooks'] = $was; $l = & $move; Assert-True ($l -match '(?m)^3$' -and $l -match "Not moved.*'nothing'") $l
        $x = & $mod { Get-TdPlaceList }; Assert-Equal ($x.id -join ',') 'it-team,slack-service-desk,hr'; Assert-Equal ($x[0].types -join ',') 'started,failed'; Assert-Equal ($x[1].types -join ',') 'completed,overdue,failed,accepted'; Assert-Equal $x[1].name 'Service Desk'; Assert-Equal $x[2].details $false; Assert-Equal ($x[2].to -join ',') 'pat@contoso.com'; Assert-Equal ($x[0].mention -join ',') 'sam@contoso.com'
        $v = Get-Var Vault; Assert-Equal $v['alert-it-team'] $teams; Assert-Equal $v['alert-slack-service-desk'] $slack; Assert-Equal $v['touchdown-webhooks'] $was; Assert-True ((Get-Blob 'alerts.json') -notmatch 'TOPSECRET')
        Assert-True (@((Get-Var Asked) -match '^Put ')[-1] -match 'alerts\.json') 'the file comes last'; (Get-Var Asked).Clear(); Assert-Equal (& $move) ''; Assert-Equal @((Get-Var Asked) -match '^Put|vault').Count 0 'only once'
        foreach ($n in 'it-team', 'Service Desk') { Assert-Equal (Use-Relay { Send-TdNotification (New-Item1 $n) }) 'True' }; Assert-Equal ((Get-Var Posts).Uri -join ',') "$teams,$slack"
    }
    It 'makes an empty list for a new setup' { Reset-Azure; Assert-Equal (& $move) '0'; Assert-Equal (Send-Page BuilderAlerts).Json.old $false }
    It 'moves nothing when one place cannot be moved' {
        foreach ($b in @{ name = 'proxy'; kind = 'teams'; url = 'https://evil.example/TOPSECRET'; types = @('failed') }, @{ name = 'IT-TEAM'; kind = 'teams'; url = $teams; types = @('failed') }) { Reset-Azure; (Get-Var Vault)['touchdown-webhooks'] = ConvertTo-Json @($old + $b) -Depth 5; $l = & $move; Assert-True ($l -match 'THROWN' -and $l -match 'keep working' -and $l -notmatch 'TOPSECRET|evil') $l; Assert-Equal (Get-Blob 'alerts.json') $null; Assert-Equal (Get-Var Vault).Count 1 }
        foreach ($c in 500, -1) { Reset-Azure; Set-Var VaultCode $c; Assert-True ((& $move) -match 'THROWN'); Assert-Equal (Get-Blob 'alerts.json') $null }
    }
    It 'gives a place never the id of another one' { $x = ConvertFrom-TdOldAlert @([pscustomobject]@{ name = 'HR'; kind = 'teams'; url = $teams; types = @('failed') }, [pscustomobject]@{ name = 'teams-hr'; kind = 'teams'; url = $teams; types = @('failed') }); Assert-Equal ($x.Items.Place.id -join ',') 'teams-hr-2,teams-hr' }
}
Describe 'The scripts' {
    function Reset-Azure { . $script:ResetAzure; $script:ListsAt = $scriptsAt }
    $save = { param($e) Save-TdAlert touchdown-ab12 touchdownrecab12 $e }
    It 'keep the old way until the list is moved' {
        Reset-Azure; Assert-Equal (& $save ([ordered]@{ name = 'it'; kind = 'teams'; types = @('failed'); details = $true; url = $teams })) 'it'; Assert-Equal (Get-Blob 'alerts.json') $null; Assert-Equal (Get-TdAlert touchdown-ab12 touchdownrecab12).name 'it'; Remove-TdAlert touchdown-ab12 touchdownrecab12 it; Assert-Equal (Get-Var Vault)['touchdown-webhooks'] '[]'
    }
    It 'use the new way after that, and keep what was chosen on the page' {
        Set-Start; Set-Places (New-Place @{ hide = @('timing') }); $id = & $save ([ordered]@{ name = 'IT alerts'; kind = 'teams'; types = @('failed'); details = $true; url = "${teams}N" }); Assert-Equal $id 'teams-it'; Assert-Equal (Get-Var Vault)['alert-teams-it'] "${teams}N"; $p = @(Get-TdAlert touchdown-ab12 touchdownrecab12); Assert-Equal $p.Count 1; Assert-Equal ($p[0].hide -join ',') 'timing'; Assert-Equal ($p[0].types -join ',') 'failed'
        $id = & $save ([ordered]@{ name = 'mail-it'; kind = 'email'; types = @('daily'); details = $true; from = 'touchdown@contoso.com'; to = @('sam@contoso.com') }); Assert-True ($id -match '^email-mail-it-'); Assert-Equal (Get-Var Vault).ContainsKey('touchdown-webhooks') $false; Assert-Equal (Get-TdAlertKey (Find-TdAlert @(Get-TdAlert touchdown-ab12 touchdownrecab12) 'mail-it')) $id
        Remove-TdAlert touchdown-ab12 touchdownrecab12 'IT alerts'; Assert-Equal (Get-Var Vault)['alert-teams-it'] 'removed'; Assert-Equal @(Get-TdAlert touchdown-ab12 touchdownrecab12).Count 1
    }
    It 'never show a link, and change nothing when something is wrong' {
        Set-Start; $e = [ordered]@{ name = 'x'; kind = 'teams'; types = @('failed'); details = $true; url = $teams }; $file = Get-Blob 'alerts.json'
        foreach ($c in 403, -1) { Set-Var VaultCode $c; $l = Use-Relay { & $save $e }; Assert-True ($l -match 'THROWN' -and $l -notmatch 'TOPSECRET') $l }; Set-Var VaultCode 0; $e.url = 'https://evil.example/TOPSECRET'; $l = Use-Relay { & $save $e }; Assert-True ($l -match 'THROWN' -and $l -notmatch 'TOPSECRET|evil') $l
        Set-Var BlobCode 403; Assert-True ((Use-Relay { & $save $e }) -match 'Storage Blob Data Contributor'); Set-Var BlobCode 0; Assert-Equal (Get-Blob 'alerts.json') $file
    }
    It 'Set-TouchdownWebhook.ps1 changes the list that is used, before and after the switch' {
        # The real script, without the line that asks for the Azure module.
        $go = [scriptblock]::Create((Get-Content "$root\Azure\Set-TouchdownWebhook.ps1" -Raw).Replace('#Requires -Modules Az.Accounts', '').Replace('$PSScriptRoot', "$root\Azure"))
        function Get-AzContext { 'signed in' }; function Read-Host { param($Prompt, [switch]$AsSecureString) ConvertTo-SecureString $teams -AsPlainText -Force }; $v = @{ VaultName = 'touchdown-ab12' }
        foreach ($new in $false, $true) {
            Reset-Azure; if ($new) { Set-Places @() }
            $l = Use-Relay { & $go @v -Name it-team -Kind teams -Types failed -Mention sam@contoso.com }; Assert-True ($l -match 'Saved it-team\. It gets: failed') $l; Assert-Equal (Get-Var Vault).ContainsKey('touchdown-webhooks') (-not $new); Assert-Equal ([bool](Get-Blob 'alerts.json')) $new
            $p = @(& $go @v -List); Assert-Equal "$($p.Count) $($p[0].name) $($p[0].gets)" '1 it-team failed'
            $l = Use-Relay { & $go @v -Name it-team -Test }; Assert-Equal $l 'Sent. Check the channel.'; Assert-Equal (Get-Var Posts)[0].Uri $teams
            Set-Var PostCode -1; $l = Use-Relay { & $go @v -Name it-team -Test }; Assert-True ($l -match 'THROWN The test could not be sent') $l; Set-Var PostCode 200
            Assert-True ("$(Use-Relay { & $go @v -Name it-team -Remove })" -match '(?s)^Removed it-team\..*also delete the webhook there'); Assert-Equal @(& $go @v -List).Count 0; if ($new) { Assert-Equal (Get-Blob 'alerts.json' | ConvertFrom-Json).places.Count 0 }
        }
    }
    It 'work out the storage name from the vault name the way the template does' { $t = (Get-Content "$root\Azure\azuredeploy.json" -Raw | ConvertFrom-Json).variables; Assert-Equal "$($t.records) $($t.vault)" "[concat('touchdownrec', parameters('suffix'))] [concat('touchdown-', parameters('suffix'))]"; Assert-Equal ('touchdownrec' + 'touchdown-ab12'.Substring(10)) 'touchdownrecab12' }
}
Describe 'Links stay secret' {
    It 'in everything the page and the relay said during all these tests' { Assert-True ($script:Said.Length -gt 5000); Assert-True ($script:Said -match 'AUDIT'); Assert-True ($script:Said -notmatch 'TOPSECRET') }
    It 'because the app that writes them has no code path that reads one' {
        # The four functions of the page, and everything in the module they lead to.
        $seen = [Collections.Generic.HashSet[string]]::new(); $todo = [Collections.Generic.Queue[string]]::new(); 'Invoke-TdAlerts', 'Invoke-TdPlaceSave', 'Invoke-TdPlaceRemove', 'Invoke-TdPlaceTest' | ForEach-Object { $todo.Enqueue($_) }
        while ($todo.Count) { $n = $todo.Dequeue(); if (-not $seen.Add($n)) { continue }; $f = & $mod { param($n) Get-Command $n -CommandType Function -ErrorAction SilentlyContinue } $n; if ($f) { $f.ScriptBlock.Ast.FindAll({ $args[0] -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $c = $_.GetCommandName(); if ($c -like '*-Td*') { $todo.Enqueue($c) } } } }
        Assert-True ($seen.Contains('Save-TdLink')); foreach ($n in 'Get-TdLink', 'Get-TdWebhook', 'Send-TdNotification') { Assert-Equal $seen.Contains($n) $false $n }
    }
}
Describe 'What the live page app may do in Azure' {
    $plan = Get-Content "$root\Azure\azuredeploy.json" -Raw | ConvertFrom-Json; $live = @($plan.resources | Where-Object { $_.type -like '*roleAssignments' -and "$($_.properties.principalId)" -match "variables\('live'\)" })
    It 'saves a link and never reads one' {
        $v = @($live | Where-Object { $_.scope -match 'vaults' }); Assert-Equal $v.Count 1; Assert-True ($v[0].properties.roleDefinitionId -match 'link-writer'); $r = @($plan.resources | Where-Object { $_.type -like '*roleDefinitions' -and $_.name -match 'link-writer' })[0].properties.permissions[0]
        Assert-Equal @($r.actions).Count 0; Assert-Equal ($r.dataActions -join ',') 'Microsoft.KeyVault/vaults/secrets/setSecret/action'
    }
    It 'adds to the test queue only' { $q = @($live | Where-Object scope -eq "[variables('testScope')]"); Assert-Equal $q.Count 1; Assert-True ($q[0].properties.roleDefinitionId -match 'roleQueueSender'); Assert-Equal $plan.variables.roleQueueSender 'c6a89b2d-59bc-44d0-9896-0f6e12d7b80a'; Assert-True ($plan.variables.testScope -match '/queueServices/default/queues/touchdown-test'); Assert-Equal @($plan.resources | Where-Object { $_.name -match '/default/touchdown-test' }).Count 1 }
    It 'knows the name of the vault' { $a = $plan.resources | Where-Object { $_.type -eq 'Microsoft.Web/sites' -and "$($_.name)" -match "'live'" }; Assert-True ("$($a.properties.siteConfig.appSettings)" -match "'TOUCHDOWN_VAULT', 'value', variables\('vault'\)") }
}
} finally {
    foreach ($k in $keepEnv.Keys) { [Environment]::SetEnvironmentVariable($k, $keepEnv[$k]) }
    [AppDomain]::CurrentDomain.SetData('TouchdownTests', $null); $env:PSModulePath = $oldPath; Remove-Module Touchdown.Relay -Force
    Remove-Item function:global:Push-OutputBinding -ErrorAction SilentlyContinue; Remove-Variable TdAnswer -Scope Global -ErrorAction SilentlyContinue
}
