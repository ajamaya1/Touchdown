<#
  Touchdown.Places.ps1
  The places alerts go to. Loaded by Touchdown.Relay.psm1. The rules are in Touchdown.PlaceRules.ps1.

  alerts.json, next to the access list, has everything about a place except its link.
  The link works like a password, so it has its own secret in Key Vault: alert-<id>.

  Two apps use this file, and each has its own part:
    the live view app   writes links and never reads one. In Azure it has no right to
    the relay           reads links, right before it sends, and never writes one
#>
$script:PlacesBlob  = 'alerts.json'
$script:LinkGone    = 'removed'               # what the secret of a removed place says
$script:TestMinutes = 10                      # a test that waited longer than this is not sent any more
$script:TestsPerHour = 10

function ConvertTo-TdPlaceJson { param([object[]]$Place) ConvertTo-Json ([ordered]@{ places = @($Place | Where-Object { $_ }) }) -Depth 5 }
function Get-TdLinkUri { param([Parameter(Mandatory)][string]$Id) if ($Id -cnotmatch $script:PlaceId) { throw 'That is not the id of a place.' }; 'https://{0}.vault.azure.net/secrets/alert-{1}?api-version=7.4' -f (Get-TdSetting TOUCHDOWN_VAULT), $Id }

# ================================================================ the live view app: writes links, never reads one
function Save-TdLink {
    <# Puts a link in Key Vault. Returns the HTTP code, or 0 when there was no answer. Never throws and never shows the answer, because both can hold the link. #>
    param([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string]$Link)
    try {
        $r = Invoke-WebRequest -Method Put -Uri (Get-TdLinkUri $Id) -Headers @{ Authorization = 'Bearer ' + (Get-TdToken 'https://vault.azure.net') } -Body ([Text.Encoding]::UTF8.GetBytes((@{ value = $Link } | ConvertTo-Json -Compress))) -ContentType 'application/json' -SkipHttpErrorCheck -MaximumRedirection 0 -TimeoutSec 15
        [int]$r.StatusCode
    } catch { 0 }
}

function Read-TdPlaceFile {
    <# The places and what is needed to replace the file safely. Old: there is no file yet, so the relay still uses the list from before. Throws when it is damaged. #>
    $b = Read-TdListBlob $script:PlacesBlob
    if (-not $b) { return [pscustomobject]@{ Places = @(); ETag = ''; Old = $true; Blob = $null } }
    $x = ConvertFrom-TdPlaceList $b.Json
    if ($x.Problems.Count) { throw "$script:PlacesBlob is damaged. $($x.Problems -join ' ')" }
    [pscustomobject]@{ Places = $x.Places; ETag = $b.ETag; Old = $false; Blob = $b }
}

function Save-TdPlaceFile { param([object[]]$Place, [Parameter(Mandatory)]$Now, [string]$Who) Save-TdListBlob $script:PlacesBlob (ConvertTo-TdPlaceJson $Place) $Now.Blob $Who }

function Invoke-TdAlerts {
    <# Everything the Alerts tab needs to start. #>
    param([Parameter(Mandatory)]$Request)
    $me = Get-TdAdmin $Request
    if ($me.Code -ne 200) { return New-TdAnswer $me.Code @{ message = $me.Message } }
    try {
        $now = Read-TdPlaceFile
        New-TdAnswer 200 ([ordered]@{ places = @($now.Places); etag = $now.ETag; samples = (Get-TdSample); ready = [bool](Get-TdSetting TOUCHDOWN_VAULT ''); old = $now.Old; mail = (Get-TdMailIdentity); zone = (Get-TdReportZone).Id })
    } catch {
        Write-Error -ErrorAction Continue "The alert places could not be read: $($_.Exception.Message)"
        New-TdAnswer 503 @{ message = 'Could not read the alert places. Try again later. If this stays, look in the log of this app.' }
    }
}

function Invoke-TdPlaceChange {
    <# The steps around every change of a place, on top of those in Invoke-TdChange: is the list there, and is it still the one the page started from? #>
    param([Parameter(Mandatory)]$Request, [Parameter(Mandatory)][string]$What, [Parameter(Mandatory)][scriptblock]$Step)
    # $no, $late and $gone are used by the steps below too.
    $no = { param([string[]]$Why) New-TdAnswer 400 @{ problems = $Why } }
    $late = { New-TdAnswer 409 @{ message = 'Someone else changed the alerts while you were working. Refresh the page to see it.' } }
    $gone = { New-TdAnswer 404 @{ message = 'That alert place no longer exists. Refresh the page to see the list as it is now.' } }
    Invoke-TdChange $Request $What {
        param($me, $sent)
        if (-not (Get-TdSetting TOUCHDOWN_VAULT '')) { return New-TdAnswer 503 @{ message = 'Alerts are not ready on this page yet. Run Deploy-TouchdownRelay.ps1 again.' } }
        $now = Read-TdPlaceFile
        # Making the file here would switch the relay over to it, and every place from before would go silent.
        if ($now.Old) { return & $no 'The alert places from before have not been moved to this page yet. Run Deploy-TouchdownRelay.ps1 again, then refresh this page.' }
        if ($now.Blob.Old) { return New-TdAnswer 503 @{ message = $script:NotMoved } }
        & $Step $me $sent $now
    }
}

function Invoke-TdPlaceSave {
    <# Adds a place, or changes one. The link goes first: a place without a link would lose alerts, and a link without a place does nothing. #>
    param([Parameter(Mandatory)]$Request)
    Invoke-TdPlaceChange $Request 'alert' {
        param($me, $sent, $now)
        $x = ConvertFrom-TdPlace $sent['place']; $p = $x.Place; $bad = @($x.Problems); if (-not $p) { return & $no $bad }
        if ($p.name -match '://') { return & $no 'The name cannot be a link. Paste the link in its own box.' }          # the name is shown and logged, a link never is
        $link = $sent['link']; if ($link -is [string]) { $link = $link.Trim() }; $has = $null -ne $link -and '' -cne $link
        $was = if ($p.id) { $now.Places | Where-Object { $_.id -ceq $p.id } | Select-Object -First 1 }
        if ($p.id -and -not $was -and -not $bad.Count) { return & $(if ($sent['etag'] -cne $now.ETag) { $late } else { $gone }) }
        if ($was) {
            if ($p.kind -cne $was.kind) { $bad += 'A place cannot change from one kind to another. Add a new one.' }
            if ($p.from -cne $was.from) { $bad += 'The mailbox alerts come from cannot be changed here. Run Add-TouchdownAlerts.ps1 to change it.' }
        } elseif ($now.Places.Count -ge $script:MaxPlaces) { $bad += "At most $script:MaxPlaces places fit. Remove one first." }
        # Exchange lets Touchdown send from one mailbox only, so a second one would never work.
        if ($p.kind -ceq 'email' -and -not $was) { $used = @($now.Places | Where-Object { $_.kind -ceq 'email' } | ForEach-Object { $_.from } | Select-Object -Unique); if ($used.Count -and $p.from -notin $used) { $bad += "Touchdown sends from $($used[0]) already, and it can only use one mailbox." } }
        if (@($now.Places | Where-Object { $_.id -cne $p.id -and [string]::Equals($_.name, $p.name, [StringComparison]::OrdinalIgnoreCase) }).Count) { $bad += 'Another alert place already has this name.' }
        if ($p.kind -ceq 'email') { if ($has) { $bad += 'Email does not use a link.' } }
        elseif ($p.kind -cin 'teams', 'slack' -and ($has -or -not $was)) { $why = Get-TdLinkProblem $p.kind $link -New; if ($why) { $bad += $why } }
        if ($bad.Count) { return & $no $bad }
        if ($sent['etag'] -cne $now.ETag) { return & $late }

        # The letters behind a new id keep two admins who add the same name at the same moment from writing over each other's link.
        if (-not $was) { $p.id = New-TdPlaceId $p.kind $p.name @($now.Places | ForEach-Object { $_.id }) ([guid]::NewGuid().ToString('N').Substring(0, 6)) }
        if ($has) {
            $code = Save-TdLink $p.id $link
            if ($code -ne 200) {
                Write-Error -ErrorAction Continue "A link could not be saved in Key Vault ($(if ($code) { "HTTP $code" } else { 'no answer' }))."
                return New-TdAnswer 503 @{ message = 'The link could not be saved, so nothing was changed. After a new deployment this can take a few minutes to start working. Try again later.' }
            }
        }
        $all = @(if ($was) { foreach ($o in $now.Places) { if ($o.id -ceq $p.id) { $p } else { $o } } } else { $now.Places; $p })
        $etag = Save-TdPlaceFile $all $now $me.Id; $which = "$($p.kind) place $($p.id)"
        if (-not $etag) { $a = New-TdAnswer 409 @{ message = "Someone else changed the alerts just now. Refresh the page to see it.$(if ($has -and $was) { ' Your new link was saved, so check this place with a test.' })" }; if ($has) { $a.Audit = "but a new link was saved for $which" }; return $a }
        $a = New-TdAnswer 200 ([ordered]@{ places = $all; etag = $etag; id = $p.id })
        $a.Audit = if ($was) { $parts = @(@(@($p.Keys) + @($was.Keys) | Select-Object -Unique | Where-Object { (ConvertTo-Json @($p[$_]) -Compress) -cne (ConvertTo-Json @($was[$_]) -Compress) }) + @(if ($has) { 'link' })); "changed ${which}: $(if ($parts.Count) { $parts -join ', ' } else { 'nothing was different' })" }
            else { "added $which, which gets $($p.types -join ', ')" }
        $a
    }
}

function Invoke-TdPlaceRemove {
    <# Takes a place out of the list, then writes over its link. In this order, so the relay never looks for a link that is gone. #>
    param([Parameter(Mandatory)]$Request)
    Invoke-TdPlaceChange $Request 'alertRemove' {
        param($me, $sent, $now)
        if ($sent['id'] -isnot [string]) { return & $no 'Choose the place to remove.' }
        if ($sent['etag'] -cne $now.ETag) { return & $late }
        $was = $now.Places | Where-Object { $_.id -ceq $sent['id'] } | Select-Object -First 1; if (-not $was) { return & $gone }
        $all = @($now.Places | Where-Object { $_.id -cne $was.id }); $etag = Save-TdPlaceFile $all $now $me.Id; if (-not $etag) { return & $late }
        $out = [ordered]@{ places = $all; etag = $etag }
        if ($was.kind -cne 'email') {
            $code = Save-TdLink $was.id $script:LinkGone
            # The place is gone, so this is not a failure. But the admin has to know.
            if ($code -ne 200) { Write-Error -ErrorAction Continue "The place was removed, but its link is still in Key Vault ($(if ($code) { "HTTP $code" } else { 'no answer' }))."; $out.warning = 'The place is removed, but its link is still in Key Vault. Delete the workflow in Teams or the webhook in Slack, so the link stops working.' }
        }
        $a = New-TdAnswer 200 $out; $a.Audit = "removed $($was.kind) place $($was.id)$(if ($out.Contains('warning')) { ', but its link is still in Key Vault' })"; $a
    }
}

function Test-TdTestRoom {
    <# May this place get a test now? One a minute for each place, and a few an hour in all. Kept in memory and shared by everything this app runs at the same time. Says why not, or nothing. #>
    param([Parameter(Mandatory)][string]$Id, [DateTime]$Now = [DateTime]::UtcNow)
    $app = [AppDomain]::CurrentDomain
    [Threading.Monitor]::Enter($app)
    try {
        $sent = @($app.GetData('TouchdownTests') | Where-Object { $_ -and $_.When -gt $Now.AddHours(-1) })
        if (@($sent | Where-Object { $_.Id -ceq $Id -and $_.When -gt $Now.AddMinutes(-1) }).Count) { return 'This place got a test less than a minute ago. Wait a moment.' }
        if ($sent.Count -ge $script:TestsPerHour) { return "At most $script:TestsPerHour tests an hour. Try again later." }
        $app.SetData('TouchdownTests', [object[]](@($sent) + [pscustomobject]@{ Id = $Id; When = $Now }))
    } finally { [Threading.Monitor]::Exit($app) }
}

function Invoke-TdPlaceTest {
    <# Asks the relay for the test message, or for the report now when about is 'report'. Only the id, that one word and the time go in the queue, so nobody can use it to send words of their own. #>
    param([Parameter(Mandatory)]$Request)
    Invoke-TdPlaceChange $Request 'alertTest' {
        param($me, $sent, $now)
        if ($sent['id'] -isnot [string]) { return & $no 'Choose the place to test.' }
        $was = $now.Places | Where-Object { $_.id -ceq $sent['id'] } | Select-Object -First 1; if (-not $was) { return & $gone }
        $report = $sent['about'] -ceq 'report'; if ($report -and ($was.kind -cne 'email' -or 'daily' -cnotin $was.types)) { return & $no 'This place does not get the report. Save that first.' }
        $why = Test-TdTestRoom "$($was.id)$(if ($report) { '/report' })"; if ($why) { return New-TdAnswer 429 @{ message = $why } }
        $ask = [ordered]@{ id = $was.id; whenUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') }; if ($report) { $ask.about = 'report' }
        Add-TdQueueMessage -Queue touchdown-test -Message $ask
        $a = New-TdAnswer 202 @{ message = 'The test is on its way. It can take up to a minute.' }; $a.Audit = "$(if ($report) { 'report ' })sent to $($was.kind) place $($was.id)"; $a
    }
}

function Invoke-TdReportDownload {
    <# The report as a file, for the admin who asks. The same code as the email, with the choices that are on the page now, saved or not. Nothing is sent and nothing is kept here. #>
    param([Parameter(Mandatory)]$Request)
    Invoke-TdChange $Request 'reportDownload' {
        param($me, $sent)
        $x = ConvertFrom-TdReportPlan $sent['report']; $bad = @($x.Problems); if ($null -ne $sent['details'] -and $sent['details'] -isnot [bool]) { $bad += 'Technical details can only be on or off.' }
        if ($bad.Count) { return New-TdAnswer 400 @{ problems = $bad } }
        $now = [DateTimeOffset]::UtcNow; $days = Get-TdReportPeriod $x.Plan.every -Now $now
        # A page waits less long than an email, so less time for reading logs.
        $r = New-TdReport -From $days.From -To $days.To -LeaveOut (Get-TdReportLeaveOut $x.Plan.leaveOut ($sent['details'] ?? $true)) -Now $now -LogSeconds 20; $f = ConvertTo-TdReportFile $r $x.Plan.format
        $a = New-TdAnswer 200 ([ordered]@{ name = $f.Name; type = $f.Type; computers = $r.Lines.Count; data = [Convert]::ToBase64String($f.Bytes) })
        $a.Audit = "$($x.Plan.format), computers: $($r.Lines.Count), without: $(if ($x.Plan.leaveOut) { $x.Plan.leaveOut -join ' ' } else { 'nothing' })"; $a
    }
}

# ---------------------------------------------------------------- the messages in the preview
function New-TdSampleRun {
    <# A made-up computer at the moment of one alert, the way the relay would have it. Nobody and nothing in it is real. #>
    param([Parameter(Mandatory)][string]$Type, [switch]$Trouble)
    $at = { param([int]$Minute) [DateTime]::new(2026, 1, 15, 15, 0, 0).AddMinutes($Minute).ToString('yyyy-MM-ddTHH:mm:ssZ') }
    $early = $Type -eq 'started'; $ahead = $Type -in 'provisioned', 'continued'; $nobody = $early -or $ahead; $done = $Type -in 'completed', 'accepted', 'declined'
    $check = { param($Id, $Name, $Group, $Setup, $State) [ordered]@{ id = $Id; name = $Name; required = $true; setup = $Setup; group = $Group; status = $(if ($early) { 'waiting' } elseif ($Trouble -and $State -eq 'late' -and $Setup) { 'late' } elseif ($done -or ($ahead -and $Setup)) { 'ok' } elseif ($ahead) { 'waiting' } elseif ($Type -eq 'quiet' -and $State -eq 'late') { 'waiting' } else { $State }); timeUtc = '' } }
    $log = [Collections.Generic.List[object]]::new(); $line = { param($Minute, $Text, $What = 'info') $log.Add([ordered]@{ seq = $log.Count + 1; timeUtc = (& $at $Minute); type = $What; itemId = ''; status = ''; detail = $Text; phase = 'setup' }) }
    & $line 0 '' 'setup'
    if (-not $early) {
        & $line 6 'Company Portal version 11.2 is on the computer.'; & $line 9 "Script 'Set the time zone' finished: Success."; & $line 12 "Script 'Add printers' finished: Success."
        & $line 20 'Microsoft 365 is installing.'; if (($done -and -not $Trouble) -or $ahead) { & $line 31 'Microsoft 365 finished installing.' } elseif ($Type -eq 'failed' -or $Trouble) { & $line 31 'Microsoft 365 FAILED to install (state 5000, error 1603).' }
        & $line 36 'Health: processor 12%, memory 48% used, 182 GB disk free, network 240 Mbps down and 35 Mbps up'
    }
    [pscustomobject]@{
        PartitionKey = '00000000-0000-0000-0000-000000000001'; RowKey = '00000000-0000-0000-0000-000000000002'; DeviceName = 'CONTOSO-PC-01'; Serial = 'SAMPLE-1234'
        User = $(if ($nobody) { '' } else { 'pat@contoso.com' }); OsBuild = '26200.1'; AppVersion = ''; State = $(if ($nobody) { 'setup' } elseif ($done) { 'completed' } else { $Type })
        ProvisionedUtc = $(if ($ahead) { & $at 48 } else { '' }); AwayMinutes = $(if ($Type -eq 'continued') { 18 } else { 0 })
        StartedUtc = (& $at 0); SetupUtc = (& $at 0); SignedInUtc = $(if ($nobody) { '' } else { & $at 35 }); LastSeenUtc = (& $at $(if ($early) { 0 } elseif ($Type -eq 'quiet') { 36 } else { 47 })); FinishedUtc = $(if ($Type -eq 'completed') { & $at 48 } else { '' })
        AcceptedUtc = $(if ($Type -eq 'completed') { & $at 47 } else { '' }); Decision = $(if ($Type -eq 'completed') { 'accepted' } else { '' }); PolicyName = 'Computer use policy'; RecordId = $(if ($Type -eq 'completed') { 'TD-202601-00000000000000000000' } else { '' }); DeclineCount = 0
        AboutJson = '{"email":"' + $(if (-not $ahead) { 'pat@contoso.com' }) + '","deviceType":"Laptop","manufacturer":"Contoso","model":"Book 5","windows":"Windows 11 Pro 25H2","build":"26200.1","groupTag":"Office"}'
        SecurityJson = $(if ($early) { '{}' } else { '{"TPM":"on","Secure Boot":"on","BitLocker":"on"}' })
        ChecksJson = (ConvertTo-Json @((& $check portal 'Company Portal' app $true ok), (& $check office 'Microsoft 365' app $true late), (& $check defender 'Microsoft Defender' security $true ok), (& $check onedrive 'OneDrive' person $false late)) -Compress)
        SetupLogJson = (ConvertTo-Json $log.ToArray() -Compress); LogJson = '[]'
    }
}

function Get-TdSample {
    <# One made-up message of each type, with and without details, made by the same code as the real ones. "problems" is the other way a setup can finish: the same type as completed, with another title. #>
    $out = [ordered]@{}; $site = Get-TdSetting WEBSITE_HOSTNAME ''
    foreach ($key in @($script:MessageTypes) + 'problems') {
        $type = if ($key -eq 'problems') { 'completed' } else { $key }
        $time = if ($type -in 'quiet', 'continued') { '2026-01-15T16:10:00Z' } else { '2026-01-15T15:48:00Z' }
        $run = New-TdSampleRun $type -Trouble:($key -eq 'problems'); $answer = $type -in 'accepted', 'declined'
        $policy = if ($answer) { [pscustomobject]@{ name = 'Computer use policy'; decidedUtc = $time; reason = $(if ($type -eq 'declined') { 'I would like to ask a question first.' } else { '' }); timesDeclined = [int]($type -eq 'declined') } }
        $say = @{ Run = $run; Type = $type; TimeUtc = $time; Wording = (Get-TdWording $type); LiveUrl = $(if ($site) { "https://$site" } else { '' }) }
        $say.Info = New-TdMessageInfo -Run $run -Type $type -Policy $policy -RecordId $(if ($answer) { 'TD-202601-00000000000000000000' } else { '' })
        $out[$key] = [ordered]@{ full = (Get-TdMessage @say); plain = (Get-TdMessage @say -Details $false) }
    }
    $out
}

# ================================================================ the relay: reads links, never writes one
function Get-TdPlaceList {
    <# The places from alerts.json, or $null when there is no such file. One bad place is left out and named in the log. When the file cannot be read at all this throws, so the queue tries again and nothing is lost. It never goes back to the list from before: that could post to a place somebody removed. #>
    $text = Get-TdBlobText $script:AccessContainer $script:PlacesBlob
    if ($null -eq $text -and $null -eq (Get-TdBlobText $script:AccessContainer "moved/$script:PlacesBlob")) { $text = Get-TdBlobText $script:ConfigContainer $script:PlacesBlob }          # not moved yet. The live view app does that, because the relay may only read here. See Read-TdListBlob
    if ($null -eq $text) { return $null }
    $json = $null; try { $json = $text | ConvertFrom-Json -AsHashtable -Depth 10 -DateKind String } catch { }
    $x = ConvertFrom-TdPlaceList $json
    if ($x.Damaged) { throw "$script:PlacesBlob is damaged. Alerts wait until it is repaired." }
    foreach ($b in $x.Problems) { Write-Error -ErrorAction Continue "A place in $script:PlacesBlob cannot be used, so it gets no alerts. $b" }
    , @($x.Places | ForEach-Object { [pscustomobject]$_ })
}

function Get-TdLink {
    <# The newest link of one place, or '' when there is none. Read for every message and not remembered, so a new link works right away and a removed one stops. Throws when Key Vault does not answer, so the queue tries again. #>
    param([Parameter(Mandatory)][string]$Id)
    $status = 0
    $r = Invoke-RestMethod -Uri (Get-TdLinkUri $Id) -Headers @{ Authorization = 'Bearer ' + (Get-TdToken 'https://vault.azure.net') } -SkipHttpErrorCheck -StatusCodeVariable status -TimeoutSec 15
    if ($status -eq 404) { return '' }
    if ($status -ne 200) { throw "Reading the link of the alert place '$Id' failed (HTTP $status)." }
    $link = [string](Get-TdProp $r 'value'); if ($link -ceq $script:LinkGone) { '' } else { $link }
}

function Get-TdPlaceKey { param([Parameter(Mandatory)]$Hook) $id = [string](Get-TdProp $Hook 'id'); if ($id) { $id } else { [string]$Hook.name } }      # what a queued message calls a place: its id, or the name in the list from before

function New-TdPlaceMessage {
    <# A queued message for one place. ById: Webhook is an id for sure, so it can never be taken for the name of another place. #>
    param([Parameter(Mandatory)]$Hook, [Parameter(Mandatory)][hashtable]$Message)
    $m = $Message.Clone(); $m.Webhook = Get-TdPlaceKey $Hook; if (Get-TdProp $Hook 'id') { $m.ById = $true }; $m
}

function Find-TdPlace {
    <# The place a queued message is for. One that was queued before the switch to alerts.json has the old name in it. Usually that is the id now, and otherwise it is still the name. #>
    param([Parameter(Mandatory)]$Item)
    $key = [string](Get-TdProp $Item 'Webhook'); if (-not $key) { return }; $all = @(Get-TdWebhook)
    $hit = $all | Where-Object { (Get-TdPlaceKey $_) -eq $key } | Select-Object -First 1
    if (-not $hit -and -not (Get-TdProp $Item 'ById')) { $hit = $all | Where-Object name -eq (ConvertTo-TdPlaceName $key) | Select-Object -First 1 }
    $hit
}

function Hide-TdGroup {
    <# Takes out the groups this place does not want. "Needs attention" always stays. #>
    param([Parameter(Mandatory)]$Message, [string[]]$Hide)
    $Message.Groups = @($Message.Groups | Where-Object { $_.Key -eq 'attention' -or $_.Key -cnotin $Hide })
    $Message
}

function Send-TdPlaceTest {
    <# Sends the fixed test message to one place. Takes only an id and a time from the queue. Never tries again: a test that comes minutes later, or twice, only confuses. #>
    param($Item)
    $j = $null; try { $j = $Item | ConvertTo-Json -Depth 3 | ConvertFrom-Json -AsHashtable -DateKind String } catch { }
    if ($j -isnot [Collections.IDictionary]) { $j = @{} }; if ($j['about'] -ceq 'tvLimit') { return Send-TdTvLimit $j }; $id = $j['id']; $when = ConvertTo-TdUtc $j['whenUtc']
    if ($id -isnot [string] -or $id -cnotmatch $script:PlaceId -or -not $when) { Write-Warning 'A test without a place or a time was not sent.'; return }
    if ([Math]::Abs(([DateTimeOffset]::UtcNow - [DateTimeOffset]$when).TotalMinutes) -gt $script:TestMinutes) { Write-Warning "A test for '$id' waited too long, so it was not sent."; return }
    if ($j['about'] -ceq 'report') { try { [void](Send-TdDailyReport ([pscustomobject]@{ Webhook = $id; ById = $true; Type = 'daily'; Ask = $true })) } catch { Write-Error -ErrorAction Continue "The report for '$id' was not sent. $($_.Exception.Message)" }; return }
    try { if (Send-TdNotification @{ Webhook = $id; ById = $true; Type = 'test' }) { Write-Host "Sent a test to '$id'." } }
    catch { Write-Error -ErrorAction Continue "The test for '$id' was not sent. $($_.Exception.Message)" }
}
