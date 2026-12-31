<#
  Touchdown.Health.ps1
  Is Touchdown working? One list, a line per check: OK, WARN or FAIL, and what to do. Only reads.
  Used by Setup (menu 2, or Setup -Check). Loaded after Touchdown.Deploy.ps1, Touchdown.Graph.ps1, Touchdown.Alerts.ps1 and Touchdown.Checklist.ps1.

  FAIL: something does not work now. WARN: look at it, or it could not be checked. A check never stops the others.
#>

# ---------------------------------------------------------------- asking
function Get-TdWebCode {
    <# The HTTP code of an address, without a sign-in or a certificate. 0: no answer. #>
    param([Parameter(Mandatory)][string]$Uri, [string]$Method = 'Get')
    try { $r = Invoke-WebRequest $Uri -Method $Method -MaximumRedirection 0 -SkipHttpErrorCheck -TimeoutSec 60 -ErrorAction SilentlyContinue; if ($r) { [int]$r.StatusCode } else { 302 } }
    catch { if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 } }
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
    $kind = if ($issuer) { 'issuer' } elseif ("$($r[0].Message)" -match 'No certificate was sent') { 'none' } elseif ("$($r[0].Message)" -match "not in this tenant's Intune") { 'other' } else { '' }
    [pscustomobject]@{ Times = [int]$r[0].Times; Kind = $kind; Issuer = $issuer }
}

function Get-TdRefusedText {
    <# Why, and what to do. #>
    param([Parameter(Mandatory)]$Refused)
    switch ($Refused.Kind) {
        'issuer' { @{ Why = "the relay does not know who issued its certificate ($($Refused.Issuer))."; Fix = "On that computer, run Azure\Export-IntuneCa.ps1. Copy intune-ca.pem into this folder and start Setup again. The certificates the relay trusts already stay." } }
        'other'  { @{ Why = "it is not in your Intune."; Fix = 'A brand new computer can be refused for a few minutes, until Intune knows it. If it goes on, look the computer up in Intune.' } }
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
    $codeGone = { param($Site, $Folder)
        $have = @((Invoke-Arm GET "$Site/functions?api-version=2023-12-01").Data.value | ForEach-Object { ($_.name -split '/')[-1] })
        @(Get-ChildItem -LiteralPath (Join-Path $Root $Folder) -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'function.json') } | ForEach-Object Name | Where-Object { $_ -notin $have })
    }

    & $try 'The relay' {
        $app = (Invoke-Arm GET "$($Relay.Id)?api-version=2023-12-01").Data.properties
        if (-not $app.clientCertEnabled -or $app.clientCertMode -ne 'Required') { return New-TdFinding FAIL 'The relay does not ask for a certificate. Anyone could send it reports.' 'Start Setup again and choose Update or Repair. Never turn this off.' }
        if ($app.state -and $app.state -ne 'Running') { return New-TdFinding FAIL "The relay is not running ($($app.state)). Computers keep their reports and send them later." "Start $($Relay.Name) in the Azure portal." }
        $code = Get-TdWebCode "https://$($Relay.Name).azurewebsites.net/events" Post
        if ($code -ne 403) { return New-TdFinding FAIL "The relay does not answer the way it should ($(if ($code) { "HTTP $code" } else { 'no answer' }))." "Restart $($Relay.Name) in the Azure portal, wait 2 minutes and check again." }
        $miss = @(& $codeGone $Relay.Id 'Relay'); if ($miss.Count) { return New-TdFinding FAIL "Parts of the relay are missing: $($miss -join ', ')." "Start Setup again and choose Update or Repair. If it stays, restart $($Relay.Name) in the Azure portal." }
        New-TdFinding OK 'The relay is running, and asks every computer for its certificate.'
    }
    & $try 'The live view' {
        $code = Get-TdWebCode "https://touchdown-live-$sfx.azurewebsites.net/live"
        if ($code -eq 200) { return New-TdFinding FAIL 'The live view opens without a sign-in.' 'Start Setup again and choose Update or Repair.' }
        if ($code -notin 302, 401) { return New-TdFinding FAIL "The live view does not answer the way it should ($(if ($code) { "HTTP $code" } else { 'no answer' }))." "Restart touchdown-live-$sfx in the Azure portal, wait 2 minutes and check again." }
        $miss = @(& $codeGone $live 'LiveView'); if ($miss.Count) { return New-TdFinding FAIL "Parts of the live view are missing: $($miss -join ', ')." "Start Setup again and choose Update or Repair. If it stays, restart touchdown-live-$sfx in the Azure portal." }
        New-TdFinding OK 'The live view is running, and asks for a sign-in.'
    }
    & $try 'The version' {
        $set = & $settings; $now = [string]$set.TOUCHDOWN_VERSION; $here = Get-TdRelease $Root
        if (-not $here) { New-TdFinding WARN "This folder does not say which version it is. Azure has $(if ($now) { $now } else { 'an older one' })." 'Unpack the whole ZIP again.' }
        elseif ($now -eq $here) { New-TdFinding OK "Touchdown $now. This folder has the same." }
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
        if ($p.Count) { return New-TdFinding FAIL "Computers refuse the online checklist and use the one inside the script. $($p[0])" 'Repair it on the Settings page and publish.' }
        New-TdFinding OK "The checklist is online, published $(Get-TdDayText $c.Modified)."
    }
    & $try 'The alert places' {
        $set = & $settings; $places = @(Get-TdAlert $set.TOUCHDOWN_VAULT $set.TOUCHDOWN_RECORDS | Where-Object { $_ })
        if (-not $places.Count) { return New-TdFinding WARN 'No alert places are set up, so nobody gets an alert.' 'Add one on the Settings page, under Alerts, or start Setup again and choose Add or test alerts.' }
        $bad = @(foreach ($a in $places | Where-Object kind -ne 'email') { try { [void](Get-TdAlertLink $set.TOUCHDOWN_VAULT $a) } catch { $a.name } })
        if ($bad.Count) { return New-TdFinding FAIL "$(Get-TdCount $bad.Count 'alert place has' 'alert places have') no link that works: $($bad -join ', ')." 'Make a new link in Teams or Slack, and replace it on the Settings page, under Alerts.' }
        New-TdFinding OK "Alert places: $(@($places | ForEach-Object { "$($_.name) ($($_.kind))" }) -join ', ')."
    }
    & $try 'Waiting messages' {
        $count = { param($q) $r = Invoke-Arm GET "$group/providers/Microsoft.Storage/storageAccounts/touchdown$sfx/queueServices/default/queues/${q}?api-version=2023-05-01" -Allow 404; if ($r.Code -eq 200) { [int]$r.Data.properties.approximateMessageCount } else { 0 } }
        $n = & $count 'touchdown-notify-poison'; $h = & $count 'touchdown-history-poison'; $w = (& $count 'touchdown-notify') + (& $count 'touchdown-history')
        $say = @(if ($n) { "$(Get-TdCount $n 'alert') could not be sent" }; if ($h) { "$(Get-TdCount $h 'batch' 'batches') of history could not be saved" })
        if ($say.Count) { New-TdFinding FAIL "$($say -join ', and '). They are kept for 7 days." $(if (Test-Path -LiteralPath "$Root\Azure\Restore-TouchdownQueue.ps1") { 'Repair the alert places first, then run Azure\Restore-TouchdownQueue.ps1 -Restore to try them again.' } else { 'Look at the alert places on the Settings page.' }) }
        elseif ($w -gt 50) { New-TdFinding WARN "$w messages are waiting. That is more than usual." 'Check again in 10 minutes. If the number does not go down, restart the relay in the Azure portal.' }
        else { New-TdFinding OK 'No messages are stuck.' }
    }
    & $try 'The last report' {
        $r = @(Invoke-TdLogQuery $group 'TouchdownEvents_CL | where TimeGenerated > ago(30d) | summarize Last = max(TimeGenerated), Setups = dcountif(RunId, TimeGenerated > ago(7d)), Failed = dcountif(RunId, TimeGenerated > ago(7d) and EventType == "failed") | where isnotnull(Last)')
        if (-not $r.Count -or -not $r[0].Last) { New-TdFinding WARN 'No computer has reported in the last 30 days.' 'Fine when nobody got a new computer. Otherwise: is the script assigned, and is SSL inspection off for the relay?' }
        else { New-TdFinding OK "The last computer reported $(Get-TdAgeText ($NowUtc - ([DateTime]$r[0].Last).ToUniversalTime())). In 7 days: $(Get-TdCount $r[0].Setups 'setup'), $($r[0].Failed) not finished." }
    }
    & $try 'Refused computers' {
        $r = Get-TdRefused $group $NowUtc.AddDays(-1)
        if ($r) { $t = Get-TdRefusedText $r; New-TdFinding WARN "The relay refused a computer $(Get-TdCount $r.Times 'time') in 24 hours. The last time: $($t.Why)" $t.Fix } else { New-TdFinding OK 'No computer was refused in the last 24 hours.' }
    }
    & $try 'The list of people' { Get-TdPeopleHealth $Relay }
    & $try 'The script in Intune' { Get-TdIntuneHealth $sfx }
}

function Get-TdPeopleHealth {
    <# Someone has to be on the list of Touchdown and in the sign-in app in Entra. Many forget the second one. #>
    param([Parameter(Mandatory)]$Relay)
    $sfx = $Relay.Suffix; $f = $null; foreach ($x in @('access.json', 'touchdown-access'), @('moved/access.json', 'touchdown-access'), @('access.json', 'touchdown-config')) { if (-not $f) { $f = Get-TdOnlineFile "touchdownrec$sfx" $x[0] -Container $x[1] } }          # the last one: from before there was a container for this. It does not count when there is a note that the list was moved
    $people = @(if ($f) { ($f.Text | ConvertFrom-Json).people })
    if (-not @($people | Where-Object role -eq 'admin').Count) { return New-TdFinding FAIL 'There is no Touchdown admin, so nobody can open the live view.' "Run .\Azure\Set-TouchdownAdmin.ps1 -StorageName touchdownrec$sfx" }
    $set = Invoke-Arm GET "$($Relay.Group)/providers/Microsoft.Web/sites/touchdown-live-$sfx/config/authsettingsV2/list?api-version=2023-12-01"
    $appId = [string]$set.Data.properties.identityProviders.azureActiveDirectory.registration.clientId
    $sp = @((Invoke-TdGraph -Method GET -Path "/servicePrincipals?`$filter=appId eq '$appId'&`$select=id").value)[0]; if (-not $sp) { return New-TdFinding FAIL 'The sign-in app "Touchdown live view" is gone from Entra, so nobody can sign in.' 'Start Setup again and choose Update or Repair.' }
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
