<#
  Touchdown.Health.ps1
  Is Touchdown working? One list, a line per check: OK, WARN or FAIL, and what to do. Only reads.
  Used by Setup (menu 2, or Setup -Check). Loaded after Touchdown.Deploy.ps1, Touchdown.Graph.ps1, Touchdown.Alerts.ps1 and Touchdown.Checklist.ps1.

  FAIL: something does not work now. WARN: look at it, or it could not be checked. A check never stops the others.
#>

# ---------------------------------------------------------------- asking
function Get-TdRawAnswer {
    <# The HTTP code of a path exactly as it is written here, and whether our own code gave that answer. A browser and .NET would first turn /tv/../live into /live.
       Made-up sign-in headers of somebody who does not exist go along. Our own code says 403 when it believes them, and "You are not signed in" when it does not get them. Azure's sign-in says neither. Code 0: no answer.
       Post: for an address that only takes that. It can never change anything, also when the address is open: nothing is sent along, it does not say that it comes from our page, and the person does not exist. Each of the three alone is refused. #>
    param([Parameter(Mandatory)][string]$Server, [Parameter(Mandatory)][string]$Path, [switch]$Post)
    $id = '99999999-9999-4999-8999-999999999999'; $who = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((@{ auth_typ = 'aad'; claims = @(@{ typ = 'oid'; val = $id }) } | ConvertTo-Json -Depth 4 -Compress)))
    $tcp = [Net.Sockets.TcpClient]::new(); $text = [Text.StringBuilder]::new()
    try {
        if ($tcp.ConnectAsync($Server, 443).Wait(15000)) {
            $tcp.ReceiveTimeout = 60000; $tcp.SendTimeout = 15000; $tls = [Net.Security.SslStream]::new($tcp.GetStream()); $tls.AuthenticateAsClient($Server)
            $ask = [Text.Encoding]::ASCII.GetBytes("$(if ($Post) { 'POST' } else { 'GET' }) $Path HTTP/1.1`r`nHost: $Server`r`n$(if ($Post) { "Content-Length: 0`r`n" })User-Agent: Touchdown-Check`r`nX-MS-CLIENT-PRINCIPAL-ID: $id`r`nX-MS-CLIENT-PRINCIPAL: $who`r`nConnection: close`r`n`r`n"); $tls.Write($ask, 0, $ask.Length); $tls.Flush()
            $read = [IO.StreamReader]::new($tls); $part = [char[]]::new(4096); while ($text.Length -lt 20000 -and ($n = $read.Read($part, 0, $part.Length)) -gt 0) { [void]$text.Append($part, 0, $n) }
        }
    } catch { } finally { $tcp.Dispose() }
    [pscustomobject]@{ Code = $(if ("$text" -match '\AHTTP/1\.[01] ([0-9]{3})') { [int]$Matches[1] } else { 0 }); Own = "$text" -match 'You are not signed in\.|You are not on the list of people|Your sign-in could not be read' }
}

function Get-TdOpenHealth {
    <# Only the pages for a TV may open without a sign-in, and no other page may open by way of them.
       Each address is asked in the way it takes, because our app answers 404 to another way, and that looked closed. On a real address 400 and 404 are answers of our app too, so it is open. Only a path that does not exist may say that. #>
    param([Parameter(Mandatory)][string]$Server, [Parameter(Mandatory)][bool]$On)
    $get = '/', '/board', '/wall', '/wall-data', '/wall-tvs', '/live', '/live/data', '/live/older', '/metrics', '/metrics/data', '/record/x', '/builder', '/settings', '/api/me', '/api/builder', '/api/builder/version', '/api/builder/access', '/api/builder/alerts', '/api/wall-tvs'
    $post = '/negotiate', '/api/builder/publish', '/api/builder/access', '/api/builder/apps', '/api/builder/alerts', '/api/builder/alerts/test', '/api/builder/alerts/remove', '/api/builder/report', '/api/wall-tvs/add', '/api/wall-tvs/extend', '/api/wall-tvs/people', '/api/wall-tvs/change', '/api/wall-tvs/remove', '/api/wall-library'
    $trick = '/tv/../live', '/tv/%2e%2e/live', '/tv/..%2flive', '/tv;/../live', '/tv/live', '/TV/../live', '/tv-data/../live', '/tv-code/../live', '/tv-data/live', '//live'
    $code = (Get-TdRawAnswer $Server '/tv').Code; if ($code -eq 403) { throw 'The web app refuses this network (HTTP 403).' }
    $look = { param($p, $a, $fine) if ($a.Code -eq 0 -or $a.Code -ge 500) { throw "No good answer for $p ($($a.Code))." }; if ($a.Own -or $a.Code -notin $fine) { "$p (HTTP $($a.Code))" } }
    $open = @(foreach ($p in $get) { & $look $p (Get-TdRawAnswer $Server $p) (301, 302, 401) }; foreach ($p in $post) { & $look $p (Get-TdRawAnswer $Server $p -Post) (301, 302, 401) }; foreach ($p in $trick) { & $look $p (Get-TdRawAnswer $Server $p) (301, 302, 400, 401, 404) }) | Select-Object -Unique
    if ($open) { return New-TdFinding FAIL "These pages can be reached without the Microsoft sign-in: $($open -join ', ')." 'Run Deploy-TouchdownRelay.ps1 with -WallTv:$false now. It sets the sign-in right and closes the open addresses for TVs. Then tell the people who make Touchdown.' }
    if (-not $On) { if ($code -in 301, 302, 401, 404) { return New-TdFinding OK 'Digital signage on a TV is off, and every page asks for a sign-in.' }; return New-TdFinding FAIL "Digital signage on a TV is off, but /tv answers (HTTP $code)." 'Start Setup again and choose Update or Repair.' }
    if ($code -ne 200) { return New-TdFinding WARN "A TV cannot open digital signage (HTTP $code)." 'Start Setup again and choose Update or Repair. If it stays, restart the web app in the Azure portal.' }
    $data = (Get-TdRawAnswer $Server '/tv-data').Code; if ($data -ne 401) { return New-TdFinding FAIL "/tv-data should refuse a TV that was not added, but it does not (HTTP $data)." 'Run Deploy-TouchdownRelay.ps1 with -WallTv:$false, and look at FunctionAppLogs.' }
    New-TdFinding OK 'Only digital signage for TVs opens without a sign-in, and it gives nothing to a TV that was not added.'
}

function Get-TdSignInProblem {
    <# What is wrong with the sign-in settings of the web app, compared with what the template sets. Nothing means good. An answer of 401 alone proves nothing, because our own code says that too when Azure's sign-in is off. #>
    param([Parameter(Mandatory)][string]$Site, [Parameter(Mandatory)][bool]$TvOn, [Parameter(Mandatory)][string]$Tenant)
    $s = (Invoke-Arm GET "$Site/config/authsettingsV2/list?api-version=2023-12-01").Data.properties; $v = $s.globalValidation; $aad = $s.identityProviders.azureActiveDirectory; $id = [string]$aad.registration.clientId
    if ($s.platform.enabled -ne $true) { 'Microsoft sign-in is off' }
    if ($v.requireAuthentication -ne $true -or $v.unauthenticatedClientAction -eq 'AllowAnonymous') { 'people who are not signed in are let through' }
    if (-not $id -or "$($aad.registration.openIdIssuer)" -notmatch '/([0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12})/v2\.0/?\z') { 'the sign-in is not limited to one company' }
    elseif ($Matches[1] -ne $Tenant) { "people sign in with another company ($($Matches[1]))" }
    if (@($aad.validation.allowedAudiences | Where-Object { $_ -and $_ -ne $id }).Count) { 'sign-ins for another app are accepted' }
    $may = @(if ($TvOn) { '/tv', '/tv-code', '/tv-data' }); $extra = @($v.excludedPaths | Where-Object { $_ -and $_ -cnotin $may }); if ($extra.Count) { "these addresses are open and should not be: $($extra -join ', ')" }
}
function Invoke-TdLogQuery {
    <# Rows from the Log Analytics workspace. Nothing when the table is not there yet: Azure makes it with the first line. #>
    param([Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][string]$Query)
    $r = Invoke-Arm POST "$Group/providers/Microsoft.OperationalInsights/workspaces/touchdown-logs/query?api-version=2017-10-01" @{ query = $Query } -Allow 400
    if ($r.Code -eq 400) { if (($r.Data | ConvertTo-Json -Depth 10) -match 'Failed to resolve table|SEM0100') { return }; throw "The log did not understand the question: $($r.Data.error.message)" }
    $t = @($r.Data.tables)[0]
    foreach ($row in $t.rows) { $o = [ordered]@{}; for ($i = 0; $i -lt $t.columns.Count; $i++) { $o[$t.columns[$i].name] = $row[$i] }; [pscustomobject]$o }
}

function Get-TdRefused {
    <# Computers the relay refused since then: how many times, and why the last time. #>
    param([Parameter(Mandatory)][string]$Group, [Parameter(Mandatory)][DateTime]$SinceUtc)
    $r = @(Invoke-TdLogQuery $Group "FunctionAppLogs | where TimeGenerated > datetime($($SinceUtc.ToString('yyyy-MM-ddTHH:mm:ssZ'))) and Message has 'Refused:' | summarize Times = count(), arg_max(TimeGenerated, Message) | where Times > 0 | project Times, Message")
    if (-not $r.Count) { return }
    $issuer = if ("$($r[0].Message)" -match 'Issuer: (.+?)\s*$') { if ($Matches[1] -match 'CN=([^,]+)') { $Matches[1] } else { $Matches[1] } }
    $kind = if ($issuer) { 'issuer' } elseif ("$($r[0].Message)" -match 'No certificate was sent') { 'none' } elseif ("$($r[0].Message)" -match 'not in this tenant\S* Intune') { 'other' } else { '' }
    [pscustomobject]@{ Times = [int]$r[0].Times; Kind = $kind; Issuer = $issuer }
}

function Get-TdRefusedText {
    <# Why, and what to do. #>
    param([Parameter(Mandatory)]$Refused)
    switch ($Refused.Kind) {
        'issuer' { @{ Why = "the relay does not know who issued its certificate ($($Refused.Issuer))."; Fix = "On that computer, run Azure\Export-IntuneCa.ps1. Copy intune-ca.pem into this folder and start Setup again. The certificates the relay trusts already stay." } }
        'other'  { @{ Why = "it is not in your Intune."; Fix = 'This is harmless for a computer that was just wiped and still used its old Intune record, and for a brand new one in the first minutes, until Intune knows it. If it goes on, look the computer up in Intune.' } }
        'none'   { @{ Why = 'it sent no certificate.'; Fix = 'A web filter with SSL inspection takes the certificate out. Turn inspection off for the address of the relay.' } }
        default  { @{ Why = 'its certificate was not accepted.'; Fix = 'In the Azure portal, open touchdown-logs and search FunctionAppLogs for "Refused".' } }
    }
}

function Get-TdCertificateList { param([string]$Pem) $c = [Security.Cryptography.X509Certificates.X509Certificate2Collection]::new(); if ($Pem) { try { $c.ImportFromPem($Pem) } catch { } }; @($c | Sort-Object Thumbprint -Unique) }

function Get-TdAgeText {
    <# How long ago, in words. #>
    param([Parameter(Mandatory)][TimeSpan]$Age)
    $n = if ($Age.TotalMinutes -lt 60) { [int][Math]::Max(1, [Math]::Floor($Age.TotalMinutes)), 'minute' } elseif ($Age.TotalHours -lt 48) { [int][Math]::Floor($Age.TotalHours), 'hour' } else { [int][Math]::Floor($Age.TotalDays), 'day' }
    "$($n[0]) $($n[1])$(if ($n[0] -ne 1) { 's' }) ago"
}

function Get-TdDayText { param($Day) ([DateTime]$Day).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) }
function Get-TdCount { param([int]$Number, [Parameter(Mandatory)][string]$One, [string]$More = "${One}s") "$Number $(if ($Number -eq 1) { $One } else { $More })" }

# ---------------------------------------------------------------- the checks
function New-TdFinding {
    <# Who: names of people. Shown on the screen, and left out of the saved file. #>
    param([Parameter(Mandatory)][ValidateSet('OK', 'WARN', 'FAIL')][string]$Mark, [Parameter(Mandatory)][string]$Text, [string]$Fix, [string[]]$Who = @())
    [pscustomobject]@{ Mark = $Mark; Text = $Text; Fix = $Fix; Who = @($Who | Where-Object { $_ }) }
}

function Get-TdHealth {
    <# Every check, in the order people care about. Relay: from Get-TdRelayApp. #>
    param([Parameter(Mandatory)]$Relay, [Parameter(Mandatory)][string]$Root, [DateTime]$NowUtc = [DateTime]::UtcNow)
    $sfx = $Relay.Suffix; $group = $Relay.Group; $live = "$group/providers/Microsoft.Web/sites/touchdown-live-$sfx"; $kept = @{}
    $settings = { if (-not $kept.Set) { $kept.Set = Get-TdRelaySetting $Relay }; $kept.Set }          # asked once
    $try = { param($What, [scriptblock]$Do) try { & $Do } catch { New-TdFinding WARN "$What could not be checked." (Get-TdPlainError $_.Exception.Message).Plain } }

    & $try 'The relay' {
        $app = (Invoke-Arm GET "$($Relay.Id)?api-version=2023-12-01").Data.properties
        if (-not $app.clientCertEnabled -or $app.clientCertMode -ne 'Required') { return New-TdFinding FAIL 'The relay does not ask for a certificate. Anyone could send it reports.' 'Start Setup again and choose Update or Repair. Never turn this off.' }
        if ("$($app.clientCertExclusionPaths)".Trim()) { return New-TdFinding FAIL "The relay does not ask for a certificate at these addresses: $($app.clientCertExclusionPaths)." 'Start Setup again and choose Update or Repair. It closes them.' }
        if ($app.state -and $app.state -ne 'Running') { return New-TdFinding FAIL "The relay is not running ($($app.state)). Computers keep their reports and send them later." "Start $($Relay.Name) in the Azure portal." }
        $code = Get-TdWebCode "https://$($Relay.Name).azurewebsites.net/events" Post
        if ($code -ne 403) { return New-TdFinding FAIL "The relay does not answer the way it should ($(if ($code) { "HTTP $code" } else { 'no answer' }))." "Restart $($Relay.Name) in the Azure portal, wait 2 minutes and check again." }
        # Azure itself refuses a request without a certificate, also when our code does not run. So ask if it runs.
        if (-not (Test-TdAnswer $Relay.Id)) { return New-TdFinding FAIL 'Azure answers for the relay, but Touchdown in it is not running. Computers keep their reports and send them later.' "Restart $($Relay.Name) in the Azure portal, wait 5 minutes and check again. If it stays, start Setup again and choose Update or Repair." }
        $miss = @(Get-TdMissingFunction $Relay.Id (Join-Path $Root 'Relay') -MustAnswer); if ($miss.Count) { return New-TdFinding FAIL "Parts of the relay are missing: $($miss -join ', ')." "Start Setup again and choose Update or Repair. If it stays, restart $($Relay.Name) in the Azure portal." }
        New-TdFinding OK 'The relay is running, and asks every computer for its certificate.'
    }
    & $try 'The live view' {
        $code = Get-TdWebCode "https://touchdown-live-$sfx.azurewebsites.net/live/data"
        if ($code -eq 200) { return New-TdFinding FAIL 'The live view opens without a sign-in.' 'Start Setup again and choose Update or Repair.' }
        if ($code -notin 302, 401) { return New-TdFinding FAIL "The live view does not answer the way it should ($(if ($code) { "HTTP $code" } else { 'no answer' }))." "Restart touchdown-live-$sfx in the Azure portal, wait 2 minutes and check again." }
        if (-not (Test-TdAnswer $live)) { return New-TdFinding FAIL 'Azure answers for the live view, but Touchdown in it is not running.' "Restart touchdown-live-$sfx in the Azure portal, wait 5 minutes and check again. If it stays, start Setup again and choose Update or Repair." }
        $miss = @(Get-TdMissingFunction $live (Join-Path $Root 'LiveView') -MustAnswer); if ($miss.Count) { return New-TdFinding FAIL "Parts of the live view are missing: $($miss -join ', ')." "Start Setup again and choose Update or Repair. If it stays, restart touchdown-live-$sfx in the Azure portal." }
        $bad = @(Get-TdSignInProblem $live ((& $settings).TOUCHDOWN_TV -eq 'on') "$((Get-AzContext).Tenant.Id)"); if ($bad.Count) { return New-TdFinding FAIL "The sign-in of the live view is not set right: $($bad -join '; ')." 'Start Setup again and choose Update or Repair.' }
        $own = ([uri]"$((& $settings).TOUCHDOWN_LIVE_URL)").Host; if ($own -like '*.azurewebsites.net') { $own = '' }
        if ($own) { $c = Get-TdWebCode "https://$own/live/data"; if ($c -notin 302, 401) { return New-TdFinding FAIL "The live view does not answer at its own name, $own ($(if ($c) { "HTTP $c" } else { 'no answer' }))." "Check the two DNS records, then run Deploy-TouchdownRelay.ps1 with -CustomDomain $own. Until then, use https://touchdown-live-$sfx.azurewebsites.net/live." } }
        New-TdFinding OK "The live view is running, and asks for a sign-in.$(if ($own) { " Its own name is $own." })"
    }
    & $try 'The last starts' { Get-TdStartHealth $Relay (& $settings) $NowUtc }
    & $try 'The open pages for TVs' { Get-TdOpenHealth "touchdown-live-$sfx.azurewebsites.net" ((& $settings).TOUCHDOWN_TV -eq 'on') }
    & $try 'The version' {
        $set = & $settings; $now = [string]$set.TOUCHDOWN_VERSION; $here = Get-TdRelease $Root
        # The setting is there before the code. So after an update that stopped halfway only the running code knows.
        $runs = try { Get-TdRunningVersion $Relay } catch { '' }
        if ($runs -and $now -and $runs -ne $now) { New-TdFinding WARN "Azure is set to Touchdown $now, but the relay runs $runs. An update stopped halfway." "Start Setup again and choose Update or Repair. In the first 20 minutes after an update, check again first." }
        elseif (-not $here) { New-TdFinding WARN "This folder does not say which version it is. Azure has $(if ($now) { $now } else { 'an older one' })." 'Unpack the whole ZIP again.' }
        elseif ($now -eq $here -and $runs) { New-TdFinding OK "The relay runs Touchdown $now. This folder has the same." }
        elseif ($now -eq $here) { New-TdFinding WARN "Azure is set to Touchdown $now, the same as this folder. It could not be confirmed that the relay runs it." 'Normal in the first 20 minutes after an update or a restart: check again later. If it stays, start Setup again and choose Update or Repair.' }
        elseif ($now -and (Test-TdHigherVersion $now $here)) { New-TdFinding WARN "Azure has Touchdown $now, and this folder has the older $here." 'Use the newest folder.' }
        else { New-TdFinding WARN "Azure has $(if ($now) { "Touchdown $now" } else { 'an older Touchdown' }), and this folder has $here." "Start Setup again and choose Update to $here." }
    }
    & $try 'The Intune certificates' {
        $set = & $settings
        $all = @(if ($set.TOUCHDOWN_INTUNE_CA) { Get-TdCertificateList ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($set.TOUCHDOWN_INTUNE_CA))) })
        $fix = 'On a computer that is in Intune, run Azure\Export-IntuneCa.ps1. Copy intune-ca.pem into this folder and start Setup again.'
        if (-not @($all | Where-Object { $_.NotAfter.ToUniversalTime() -gt $NowUtc }).Count) { return New-TdFinding FAIL 'The relay has no Intune certificate that still counts, so it refuses every computer.' $fix }
        $first = @($all | Sort-Object NotAfter)[0]; $days = [int][Math]::Floor(($first.NotAfter.ToUniversalTime() - $NowUtc).TotalDays)
        if ($days -lt 0) { New-TdFinding WARN "One of the $($all.Count) Intune certificates ran out on $(Get-TdDayText $first.NotAfter)." "$fix If you did that already, this one is an old one and does no harm." }
        elseif ($days -le 60) { New-TdFinding WARN "One of the $($all.Count) Intune certificates runs out in $(Get-TdCount $days 'day') ($(Get-TdDayText $first.NotAfter))." $fix }
        else { New-TdFinding OK "Intune certificates: $($all.Count). The first one runs out on $(Get-TdDayText $first.NotAfter)." }
    }
    & $try 'The checklist' {
        $c = Get-TdOnlineFile "touchdownrec$sfx" 'touchdown.json'; if (-not $c) {
            if ((Get-TdGroupMark $group) -eq 'started') { return New-TdFinding FAIL 'There is no checklist online, because the first setup did not finish.' 'Start Setup again. It continues where it stopped.' }
            return New-TdFinding WARN 'There is no checklist online. Computers use the one inside their script.' 'Fine when you chose that. To put one online, start Setup again and choose Make the script for Intune again.'
        }
        $b = Get-TdOnlineFile "touchdownrec$sfx" 'builtin.json'; if (-not $b) { return New-TdFinding WARN "The checklist is online, published $(Get-TdDayText $c.Modified). The built-in one to compare it with is not." 'Start Setup again and choose Make the script for Intune again.' }
        $p = @(Test-TdConfigText $c.Text "$Root\touchdown.schema.json" "$Root\Client\Checks" $b.Text)
        if ($p.Count) { return New-TdFinding FAIL "Computers refuse the online checklist and use the one inside the script. $($p[0])" 'Repair it in the Configurator and publish.' }
        New-TdFinding OK "The checklist is online, published $(Get-TdDayText $c.Modified)."
    }
    & $try 'The alert places' {
        $set = & $settings; $places = @(Get-TdAlert $set.TOUCHDOWN_VAULT $set.TOUCHDOWN_RECORDS | Where-Object { $_ })
        if (-not $places.Count) { return New-TdFinding WARN 'No alert places are set up, so nobody gets an alert.' 'Add one in the Configurator, under Alerts, or start Setup again and choose Add or test alerts.' }
        $bad = @(foreach ($a in $places | Where-Object kind -ne 'email') { try { [void](Get-TdAlertLink $set.TOUCHDOWN_VAULT $a) } catch { $a.name } })
        if ($bad.Count) { return New-TdFinding FAIL "$(Get-TdCount $bad.Count 'alert place has' 'alert places have') no link that works: $($bad -join ', ')." 'Make a new link in Teams or Slack, and replace it in the Configurator, under Alerts.' }
        New-TdFinding OK "Alert places: $(@($places | ForEach-Object { "$($_.name) ($($_.kind))" }) -join ', ')."
    }
    & $try 'Waiting messages' {
        $count = { param($q) $r = Invoke-Arm GET "$group/providers/Microsoft.Storage/storageAccounts/touchdown$sfx/queueServices/default/queues/${q}?api-version=2023-05-01" -Allow 404; if ($r.Code -eq 200) { [int]$r.Data.properties.approximateMessageCount } else { 0 } }
        $n = & $count 'touchdown-notify-poison'; $h = & $count 'touchdown-history-poison'; $w = (& $count 'touchdown-notify') + (& $count 'touchdown-history')
        $say = @(if ($n) { "$(Get-TdCount $n 'alert') could not be sent" }; if ($h) { "$(Get-TdCount $h 'batch' 'batches') of history could not be saved" })
        if ($say.Count) { New-TdFinding FAIL "$($say -join ', and '). They are kept for 7 days." $(if (Test-Path -LiteralPath "$Root\Azure\Restore-TouchdownQueue.ps1") { 'Repair the alert places first, then run Azure\Restore-TouchdownQueue.ps1 -Restore to try them again.' } else { 'Look at the alert places in the Configurator.' }) }
        elseif ($w -gt 50) { New-TdFinding WARN "$w messages are waiting. That is more than usual." 'Check again in 10 minutes. If the number does not go down, restart the relay in the Azure portal.' }
        else { New-TdFinding OK 'No messages are stuck.' }
    }
    & $try 'The last report' {
        $r = @(Invoke-TdLogQuery $group 'TouchdownEvents_CL | where TimeGenerated > ago(30d) | summarize Last = max(TimeGenerated), Bad = countif(TimeGenerated > ago(7d) and EventType == "failed"), Good = countif(EventType == "completed") by RunId | summarize Last = max(Last), Setups = countif(Last > ago(7d)), Failed = countif(Bad > 0 and Good == 0) | where isnotnull(Last)')          # one that failed and finished later is finished
        if (-not $r.Count -or -not $r[0].Last) { New-TdFinding WARN 'No computer has reported in the last 30 days.' 'Fine when nobody got a new computer. Otherwise: is the script assigned, and is SSL inspection off for the relay?' }
        else { New-TdFinding OK "The last computer reported $(Get-TdAgeText ($NowUtc - ([DateTime]$r[0].Last).ToUniversalTime())). In 7 days: $(Get-TdCount $r[0].Setups 'setup'), $($r[0].Failed) not finished." }
    }
    & $try 'Refused computers' {
        $r = Get-TdRefused $group $NowUtc.AddDays(-1)
        if ($r) { $t = Get-TdRefusedText $r; New-TdFinding WARN "The relay refused a computer $(Get-TdCount $r.Times 'time') in 24 hours. The last time: $($t.Why)" $t.Fix } else { New-TdFinding OK 'No computer was refused in the last 24 hours.' }
    }
    & $try 'The list of people' { Get-TdPeopleHealth $Relay }
    & $try 'What the apps may do in Microsoft Graph' { Get-TdGraphHealth $Relay }
    & $try 'Access that scripts gave' { Get-TdLeftHealth $Relay $NowUtc }
    & $try 'The protection of policy records' { Get-TdRecordHealth $Relay }
    & $try 'The script in Intune' { Get-TdIntuneHealth $sfx }
}

function Get-TdContainerLog {
    <# What Azure wrote down about starting and stopping an app: the last part of its log, as text. Invoke-Arm cannot be used, because this is not JSON. #>
    param([Parameter(Mandatory)][string]$Site)
    $r = Invoke-AzRestMethod -Method POST -Path "$Site/containerlogs?api-version=2023-12-01"
    if ($r.StatusCode -ge 400) { throw "Azure said no (HTTP $($r.StatusCode))$(if ($r.StatusCode -eq 403) { '. Your account may not read the log of the apps' })." }
    [string]$r.Content
}

function Get-TdBrokenStart {
    <# When Azure gave up on a start, from that log. Later lines repeat the last error with its old time, so only the two lines of the moment itself count. They belong together. #>
    param([string]$Log, [Parameter(Mandatory)][DateTime]$SinceUtc)
    $last = [DateTime]::MinValue
    foreach ($m in [regex]::Matches($Log, '(?m)^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.\d+)?Z (?:Site startup probe failed after|Failed to start site)')) {
        $at = [DateTime]::ParseExact($m.Groups[1].Value, 'yyyy-MM-ddTHH:mm:ss', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]'AssumeUniversal, AdjustToUniversal')
        if (($at - $last).TotalMinutes -gt 1 -and $at -ge $SinceUtc) { $at }
        $last = $at
    }
}

function Get-TdRunningVersion {
    <# The version the relay's own code says it is, from its newest line in the log (Get-TdCodeText in the relay writes it at a start and every 15 minutes). Nothing when it cannot be told: an older relay does not say it, and a line from before the last start says nothing about now. #>
    param([Parameter(Mandatory)]$Relay)
    # Only a line that begins with these words: what a computer sends can be further on in a line.
    $r = @(Invoke-TdLogQuery $Relay.Group "FunctionAppLogs | where _ResourceId endswith '/$($Relay.Name)' and Message matches regex @'^([A-Z]+: )?Running Touchdown [0-9]' | top 1 by TimeGenerated desc | project TimeGenerated, Message")
    if (-not $r.Count -or "$($r[0].Message)" -notmatch '\A(?:[A-Z]+: )?Running Touchdown (\d+\.\d+\.\d+)\.') { return }; $v = $Matches[1]
    $last = @(Get-TdCopyLine (Get-TdContainerLog $Relay.Id) | Where-Object Started | Sort-Object At)[-1]
    if ($last -and $last.At -gt ([DateTime]$r[0].TimeGenerated).ToUniversalTime().AddMinutes(3)) { return }          # the relay says it just before Azure writes "Site started."
    $v
}

function Get-TdStartHealth {
    <# Was a start of one of the apps broken off in the last 7 days? Then it was away for some minutes, and nobody sees that later. #>
    param([Parameter(Mandatory)]$Relay, $Setting, [DateTime]$NowUtc = [DateTime]::UtcNow)
    $say = @()
    foreach ($a in @('the relay', $Relay.Id), @('the live view', "$($Relay.Group)/providers/Microsoft.Web/sites/touchdown-live-$($Relay.Suffix)")) {
        $log = Get-TdContainerLog $a[1]; if ($log -notmatch '(?m)^\d{4}-\d\d-\d\dT') { throw "Azure has no log of $($a[0]) yet." }
        $t = @(Get-TdBrokenStart $log $NowUtc.AddDays(-7)); if ($t.Count) { $say += "$($a[0]) $(Get-TdCount $t.Count 'time'), last on $($t[-1].ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)) UTC" }
    }
    if (-not $say.Count) { return New-TdFinding OK "Azure's log shows no start that was broken off in the last 7 days." }
    $fix = if (-not $Setting.WEBSITES_CONTAINER_START_TIME_LIMIT) { 'Start Setup again and choose Update or Repair. It gives a start more time.' } else { 'Nothing, when that was before the last update. If it happens again, choose a larger size for touchdown-plan in the Azure portal, such as B2. That costs more.' }
    New-TdFinding WARN "Azure broke off a start in the last 7 days: $($say -join '; '). The app was away until the next try. Computers keep their reports and send them later." $fix
}

function Get-TdGraphHealth {
    <# Do the two apps have only the rights Touchdown gives them? #>
    param([Parameter(Mandatory)]$Relay)
    $graph = @((Invoke-TdGraph GET "/servicePrincipals?`$filter=appId eq '00000003-0000-0000-c000-000000000000'").value)[0]; $say = @(); $apps = $false
    foreach ($a in @("touchdown-relay-$($Relay.Suffix)", $script:RelayGraph), @("touchdown-live-$($Relay.Suffix)", @($script:LiveGraph))) {
        $id = [string](Invoke-Arm GET "$($Relay.Group)/providers/Microsoft.Web/sites/$($a[0])?api-version=2023-12-01").Data.identity.principalId; if (-not $id) { throw "Azure did not say who $($a[0]) is." }
        $have = @((Invoke-TdGraph GET "/servicePrincipals/$id/appRoleAssignments").value); if ($a[0] -like 'touchdown-live-*') { $apps = [bool]@(Get-TdAppSearchRight $id $graph $have).Count }
        $odd = @(Get-TdExtraRight -Have $have -Graph $graph -Allowed $a[1]); if ($odd.Count) { $say += "$($a[0]) has $($odd -join ', ')" }
    }
    if ($say.Count) { return New-TdFinding FAIL "An app has more rights in Entra than Touchdown gives it: $($say -join '; ')." 'Take them away in Entra: Enterprise applications, the name of the app, Permissions. Touchdown does not need them.' }
    New-TdFinding OK "The relay may only read devices and group tags in Intune, and the live view $(if ($apps) { 'may only read apps there (looking up apps in the Configurator is on)' } else { 'has no rights there' })."
}

function Get-TdLeftHealth {
    <# Did a script that was stopped leave access behind? #>
    param([Parameter(Mandatory)]$Relay, [DateTime]$NowUtc = [DateTime]::UtcNow)
    $old = @(Get-TdLeftRight $Relay.Group $Relay.Suffix | Where-Object { -not $_.Made -or $_.Made -lt $NowUtc.AddHours(-$script:RightHours) }); if (-not $old.Count) { return New-TdFinding OK 'No script left access behind.' }
    $who = @(foreach ($id in $old.Who | Select-Object -Unique) { $n = try { [string](Invoke-TdGraph GET "/users/${id}?`$select=userPrincipalName" -Allow 404).userPrincipalName } catch { '' }; if ($n) { $n } else { $id } })
    New-TdFinding WARN "A script that was stopped left $(Get-TdCount $old.Count 'right') behind, on $(@($old.Place | Select-Object -Unique) -join ', ')." "Start Setup again and choose Update or Repair. It takes them away.$(if (@($old | Where-Object { -not $_.Made }).Count) { ' Azure does not say since when one of them is there. Remove that one in the Azure portal, under Access control (IAM), when no script runs.' })" -Who $who
}

function Get-TdRecordHealth {
    <# How well are the policy records protected? The two stronger choices are off by default, and that is no fault, but people should know. #>
    param([Parameter(Mandatory)]$Relay)
    $rule = Get-TdArmProperty "$(Get-TdRecordBox $Relay.Group $Relay.Suffix)/immutabilityPolicies/default?api-version=2023-05-01"; $days = [int]$rule.immutabilityPeriodSinceCreationInDays
    if (-not $days) { return New-TdFinding FAIL 'Nothing protects the policy records from being changed or deleted.' 'Start Setup again and choose Update or Repair.' }
    $off = @(if ($rule.state -ne 'Locked') { 'the rule is not locked, so an Owner could shorten it' }; if (-not @(Get-TdRecordLock $Relay.Group $Relay.Suffix | Where-Object { $_.properties.level -in 'CanNotDelete', 'ReadOnly' }).Count) { 'there is no delete lock' })
    New-TdFinding OK "Policy records cannot be changed or deleted for $(Get-TdCount $days 'day').$(if ($off.Count) { " Off: $($off -join ', and ')." })" $(if ($off.Count) { 'Both are your choice. See "Stronger protection for policy records" in Docs\SECURITY-ARCHITECTURE.md.' })
}

function Get-TdPeopleHealth {
    <# Someone has to be on the list of Touchdown and in the sign-in app in Entra. Many forget the second one. #>
    param([Parameter(Mandatory)]$Relay)
    $sfx = $Relay.Suffix; $f = $null; foreach ($x in @('access.json', 'touchdown-access'), @('moved/access.json', 'touchdown-access'), @('access.json', 'touchdown-config')) { if (-not $f) { $f = Get-TdOnlineFile "touchdownrec$sfx" $x[0] -Container $x[1] } }          # the last one: from before there was a container for this. It does not count when there is a note that the list was moved
    $people = @(if ($f) { ($f.Text | ConvertFrom-Json).people })
    if (-not @($people | Where-Object role -eq 'admin').Count) { return New-TdFinding FAIL 'There is no Touchdown admin, so nobody can open the live view.' "Run .\Azure\Set-TouchdownAdmin.ps1 -StorageName touchdownrec$sfx" }
    $set = Invoke-Arm GET "$($Relay.Group)/providers/Microsoft.Web/sites/touchdown-live-$sfx/config/authsettingsV2/list?api-version=2023-12-01"
    $appId = [string]$set.Data.properties.identityProviders.azureActiveDirectory.registration.clientId
    $sp = @((Invoke-TdGraph -Method GET -Path "/servicePrincipals?`$filter=appId eq '$appId'&`$select=id,appRoleAssignmentRequired").value)[0]; if (-not $sp) { return New-TdFinding FAIL 'The sign-in app "Touchdown live view" is gone from Entra, so nobody can sign in.' 'Start Setup again and choose Update or Repair.' }
    if ($sp.appRoleAssignmentRequired -eq $false) { return New-TdFinding FAIL 'Everyone in your company can sign in to the live view. Only the list of Touchdown keeps them out.' 'Start Setup again and choose Update or Repair, or turn on Assignment required in Entra: Enterprise applications, Touchdown live view, Properties.' }
    $in = @((Invoke-TdGraph -Method GET -Path "/servicePrincipals/$($sp.id)/appRoleAssignedTo").value | ForEach-Object { [string]$_.principalId })
    $out = @(foreach ($p in $people) {
        if ($p.id -in $in) { continue }
        # Perhaps through a group. Entra counts those too when it is asked about one person.
        if ($p.kind -eq 'user') { $who = if ($p.id) { $p.id } else { [uri]::EscapeDataString($p.name) }; if (@((Invoke-TdGraph -Method GET -Path "/users/$who/appRoleAssignments?`$filter=resourceId eq $($sp.id)" -Allow 404).value | Where-Object { $_ }).Count) { continue } }
        $p.name
    })
    $all = "$(Get-TdCount @($people | Where-Object kind -eq 'user').Count 'person' 'people') and $(Get-TdCount @($people | Where-Object kind -ne 'user').Count 'group')"
    if ($out.Count) { New-TdFinding WARN "$($out.Count) of the people and groups on the list cannot open the live view yet." 'Add them in Entra too: Enterprise applications, Touchdown live view, Users and groups.' -Who $out }
    else { New-TdFinding OK "Everyone on the list can open the live view ($all)." }
}

function Get-TdIntuneHealth {
    <# Is the script in Intune, set up right and assigned? The Azure sign-in may not be allowed to look, and that is not a fault. #>
    param([Parameter(Mandatory)][string]$Suffix)
    $where = 'Intune admin center, Devices, Scripts and remediations, Platform scripts'
    try { $all = @((Invoke-TdGraph -Method GET -Path '/../beta/deviceManagement/deviceManagementScripts?$select=id,displayName').value | Where-Object { $_.displayName -like '*Touchdown*' }) }      # this list is only in the beta
    catch { return New-TdFinding WARN 'Setup is not allowed to look in Intune, so it cannot see the script.' "Look yourself: $where. Touchdown should be there, assigned to a group, with logged on credentials No and 64 bit Yes." }
    if (-not $all.Count) { return New-TdFinding WARN 'There is no platform script called Touchdown in Intune.' "Add Output\Touchdown-PlatformScript.ps1: $where. Did you add Touchdown as an app instead? Then this is fine." }
    if ($all.Count -gt 1) { return New-TdFinding WARN "There are $($all.Count) platform scripts called Touchdown in Intune." "Keep the newest one: $where." }
    $s = Invoke-TdGraph -Method GET -Path "/../beta/deviceManagement/deviceManagementScripts/$($all[0].id)?`$expand=assignments"
    $bad = @(if ($s.runAsAccount -and $s.runAsAccount -ne 'system') { 'Run this script using the logged on credentials has to be No' }; if ($s.runAs32Bit) { 'Run script in 64 bit PowerShell Host has to be Yes' })
    if ($bad.Count) { return New-TdFinding FAIL "The script in Intune is not set up right. $($bad -join '. ')." "Change it: $where." }
    if (-not @($s.assignments | Where-Object { $_ }).Count) { return New-TdFinding WARN 'The script is in Intune, but not assigned to anyone.' "Assign it to a group of new computers: $where." }
    $in = if ($s.scriptContent) { $t = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($s.scriptContent)); if ($t -match '# Installs Touchdown (\d+\.\d+\.\d+)') { $Matches[1] } }
    $b = Get-TdOnlineFile "touchdownrec$Suffix" 'builtin.json'; $want = if ($b) { [string]($b.Text | ConvertFrom-Json).version }
    if ($in -and $want -and $in -ne $want) { return New-TdFinding WARN "Intune has the script of Touchdown $in. The last one Setup made is $want." 'Replace the file in Intune with Output\Touchdown-PlatformScript.ps1. Not there anymore? Start Setup and choose Make the script for Intune again.' }
    New-TdFinding OK "The script is in Intune$(if ($in) { ", version $in" }), and assigned."
}

# ---------------------------------------------------------------- showing it
function Get-TdHealthText {
    <# The lines, and one that sums it up. NoNames: for the saved file. #>
    param([Parameter(Mandatory)][object[]]$Finding, [Parameter(Mandatory)][string]$Title, [switch]$NoNames)
    "Is Touchdown working?     $Title"; ''
    foreach ($f in $Finding) {
        Format-TdLine $f.Mark $f.Text
        if ($f.Who.Count -and -not $NoNames) { Format-TdLine '' "$($f.Who -join ', ')" }
        if ($f.Fix) { Format-TdLine '' $f.Fix }
    }
    $n = { param($m) @($Finding | Where-Object Mark -eq $m).Count }
    ''; "$(& $n 'OK') OK, $(& $n 'WARN') WARN, $(& $n 'FAIL') FAIL."
}
