<#
  Touchdown.Messages.ps1
  What a message says, who gets it, and how Teams and Slack want it. Loaded by Touchdown.Relay.psm1.

  1. New-TdMessageInfo   picks the facts out of the run, when the report arrives
  2. Get-TdMessage       turns them into a title, the computer, a few "Label: value" lines and links (the same for every channel, and the same layout for every alert)
  3. ConvertTo-Td*Body   writes that the way one kind of channel wants it
  A new kind of channel (a ticket system) needs its own step 3, a line in Send-TdNotification,
  and its name in ConvertFrom-TdWebhookList and Touchdown.PlaceRules.ps1.
#>
$script:MessageTypes = 'started', 'provisioned', 'continued', 'completed', 'overdue', 'failed', 'quiet', 'accepted', 'declined'
# What people call each alert. The titles start with it.
$script:TypeNames = [ordered]@{ started = 'Setup started'; provisioned = 'Pre-provisioning done'; continued = 'Setup resumed'; completed = 'Ready to work'; overdue = 'Taking too long'; failed = 'Setup did not finish'; quiet = 'Gone quiet'; accepted = 'Policy accepted'; declined = 'Policy declined'; daily = 'Daily summary' }
$script:MaxSilentMinutes = 40                 # longer without any line, and the computer was off or asleep. A computer that is on says something every 30 minutes at least. See Test-TdLogRoom on the computer
$script:MaxEarlyMinutes = 240                 # how long before Touchdown pre-provisioning can have begun. The setup screen gives up long before that
$script:MaxWaitHours = 144                    # how long an alert may wait because Teams or Slack is busy. A queue keeps a message for at most 7 days
# What some common codes mean, and what to try.
$script:ErrorHelp = @{
    '1602'       = 'the install was cancelled', 'Start the install again and leave its window open.'
    '1603'       = 'the installer ran into a problem', 'Restart the computer. If it fails again, look at the app''s own install log.'
    '1618'       = 'another install was already running', 'Wait a few minutes. Intune tries again by itself.'
    '1619'       = 'the installer file could not be opened', 'Check the app''s files in Intune and upload them again.'
    '1625'       = 'a company rule blocks this install', 'Check the rules that limit installs on this computer.'
    '1638'       = 'another version is already installed', 'Remove the other version, or allow an update in Intune.'
    '0x80070643' = 'the installer ran into a problem', 'Restart the computer. If it fails again, look at the app''s own install log.'
    '0x80070005' = 'Windows refused access', 'In Intune, check that the app''s install behavior is System.'
    '0x80070070' = 'the disk is full', 'Free up space on the disk, then try again.'
    '0x80072EE7' = 'the download address could not be found', 'Check the network connection and any proxy.'
    '0x80072EE2' = 'the connection took too long', 'Check the network connection, then try again.'
    '0x87D1041C' = 'it installed, but Intune could not find it afterward', 'Check the detection rule for the app in Intune.'
}

# ---------------------------------------------------------------- who gets what
function Get-TdMessageType {
    <# Which message an event sends, or nothing. "Started" goes out when Touchdown lands on the computer, during Autopilot, or at the desktop when it was
       installed later than that. "Completed" goes out when everything is done and the person has finished or closed the window. "Provisioned" goes out when Autopilot
       has set up a computer that has no person yet. See Step-TdWindowsPre and Step-TdProvisioned. "Continued" goes out when such a computer starts again, or at the latest when its person signs in. Each goes out once.
       "Failed" also goes out when Windows itself says that pre-provisioning failed. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)]$Event)
    if ($Event.Seq -eq $Run.StartSeq) { return 'started' }
    if ($Event.Seq -eq $Run.DoneSeq) { return 'completed' }
    if ($Event.Seq -eq (Get-TdProp $Run 'ProvisionedSeq')) { return 'provisioned' }
    if ($Event.Seq -eq (Get-TdProp $Run 'ContinuedSeq')) { return 'continued' }
    if ($Event.Seq -eq (Get-TdProp $Run 'PreFailedSeq')) { return 'failed' }
    if ($Event.Type -in $script:MessageTypes -and $Event.Type -notin 'started', 'provisioned', 'continued', 'completed', 'quiet') { $Event.Type }          # quiet comes from the relay's own watch, never from a computer
}

function Read-TdPre {
    <# What Windows said about pre-provisioning, kept on the run in PreJson: by ('windows' once it said anything), start, done, failed with why, reseal, and back (the first start after Reseal). All times are from the computer's own clock. #>
    param($Run)
    $pre = @{ by = ''; start = ''; done = ''; failed = ''; why = ''; reseal = ''; back = ''; boot = '' }; $json = [string](Get-TdProp $Run 'PreJson')
    if ($json) { try { foreach ($p in ($json | ConvertFrom-Json -DateKind String).PSObject.Properties) { $pre[$p.Name] = [string]$p.Value } } catch { Write-Warning 'What Windows said about pre-provisioning could not be read from a run.' -WarningAction Continue } }
    $pre
}

function Get-TdPreWhy {
    <# Why pre-provisioning failed, out of the line from the computer. #>
    param([string]$Text)
    if ((Remove-TdLogSource $Text) -cmatch '\(red screen\): (.+?)\.?\z') { Limit-TdText $Matches[1] 200 } else { '' }
}

function Step-TdWindowsPre {
    <# One more line from the computer, when Windows wrote it or it says that the computer restarted. Changes Pre.
       Known by the mark in ItemId and not by the words, so the words can change. A person's own window cannot send such a mark: see ConvertFrom-TdDrop on the computer.
       The same mark can come again, and a line can come late. So the first red screen of a try and the first Reseal count, and the earliest green screen.
       StartedUtc: when Touchdown began there. Windows began earlier, but a start of many hours earlier was written while the clock was still wrong, and is not used. #>
    param([Parameter(Mandatory)][hashtable]$Pre, [Parameter(Mandatory)]$Event, [Parameter(Mandatory)][string]$StartedUtc)
    $t = [string]$Event.TimeUtc; $gap = { param($From, $To) ([DateTimeOffset]$To - [DateTimeOffset]$From).TotalMinutes }
    if ($Event.Detail -clike 'The computer restarted at *') {
        if (-not $Pre.reseal) { $Pre.boot = $t } elseif (-not $Pre.back -and (& $gap $Pre.reseal $t) -ge 0) { $Pre.back = $t }          # a restart before Reseal is part of pre-provisioning
        return
    }
    switch ($Event.ItemId) {
        'win:pre:started'  { $m = & $gap $t $StartedUtc; if (-not $Pre.start -and $m -ge 0 -and $m -le $script:MaxEarlyMinutes) { $Pre.start = $t }; if (-not $Pre.done) { $Pre.failed = '' } }          # tried again after a red screen
        'win:pre:done'     { if (-not $Pre.done -or (& $gap $t $Pre.done) -gt 0) { $Pre.done = $t }; $Pre.failed = '' }          # after the line about Reseal it still has the right time
        'win:pre:failed'   { if (-not $Pre.done -and -not $Pre.failed) { $Pre.failed = $t; $Pre.why = Get-TdPreWhy $Event.Detail } }
        'win:pre:resealed' {
            if ($Pre.reseal) { return }; $Pre.reseal = $t; $Pre.failed = ''; if (-not $Pre.done) { $Pre.done = $t }          # Reseal is only there on the green screen
            if ($Pre.boot -and (& $gap $t $Pre.boot) -gt 0) { $Pre.back = $Pre.boot }          # the line came after the next start
        }
        default            { return }          # the other lines also come in a normal Autopilot, and decide nothing
    }
    $Pre.by = 'windows'
}

function Step-TdProvisioned {
    <# The backup, for a computer where Windows' own word is missing: an older Touchdown, or a log that cannot be read. See Step-TdWindowsPre for the normal way.
       How far pre-provisioning is, after one more line from the computer. Two lines say that it is done, and they come in any order: all the apps are there, and the setup screen is finished with them.
       The setup screen says that itself. Intune says it too, up to a minute later. So the first of the two counts.
       '' nothing yet, 'apps' or 'screens' one of the two, 'done' both, 'person' somebody is setting this computer up, so it is not pre-provisioning. The last two never change any more.
       With ' late' behind it: the computer was off for a while with only one of the two. See Test-TdHalfStepOld. The alert still goes out, but says something else to do next.
       The lines come from Touchdown.SetupLog.ps1 on the computer. #>
    param([string]$Step, [string]$Text)
    if ($Step -in 'done', 'done late', 'person') { return $Step }
    if ($Step -like '*late') { $next = Step-TdProvisioned ($Step -replace ' ?late\z') $Text; return $(if ($next -eq 'person') { $next } else { "$next late".Trim() }) }
    switch -CaseSensitive -Regex (Remove-TdLogSource $Text) {
        '^All \d+ of \d+ apps are installed\. Device setup is done\.\z' { return $(if ($Step -eq 'screens') { 'done' } else { 'apps' }) }
        '^(?:Intune says the setup screens are finished|Setup screen, device setup: (?:finished|Apps \(([1-9]\d*) of \1 installed\)))\.\z' { return $(if ($Step -eq 'apps') { 'done' } else { 'screens' }) }
        '^Intune is installing the apps for the computer\.\z'           { return $(if ($Step -eq 'screens') { '' } else { $Step }) }          # the screens are back
        '^Intune is installing the apps for the person\.\z'             { return 'person' }
    }
    $Step
}

function Test-TdHalfStepOld {
    <# True when a computer has one of the two lines, and then was off for a while. It may have been resealed before that, so the other line no longer means that a technician still has to.
       A restart alone does not count: the computer says only once that all the apps are there, and that line would be lost. The time between the two lines does not count either:
       Windows can go on for an hour with apps that are not on the checklist. All times are from the computer's own clock. #>
    param([string]$Step, [string]$LastUtc, [Parameter(Mandatory)][string]$TimeUtc)
    $Step -in 'apps', 'screens' -and $LastUtc -and ([DateTimeOffset]$TimeUtc - [DateTimeOffset]$LastUtc).TotalMinutes -gt $script:MaxSilentMinutes
}

function ConvertFrom-TdWebhookList {
    <# Teams and Slack channels have an address in "url", and Teams can have people to alert in "mention". Email has a mailbox in "from" and people in "to". Only an administrator can fill these in, never a computer. #>
    param([string]$Json)
    if (-not $Json) { return }
    try { $all = @($Json | ConvertFrom-Json) } catch { throw 'The list of alert places in Key Vault is not valid.' }      # the real error can repeat a part of it, and there are links in it
    foreach ($w in $all) {
        $u = $null
        if ((Get-TdProp $w 'name') -and (Get-TdProp $w 'kind') -eq 'email') { if ((Test-TdMailAddress (Get-TdProp $w 'from')) -and @(Get-TdProp $w 'to').Count -and -not @(@(Get-TdProp $w 'to') | Where-Object { -not (Test-TdMailAddress $_) }).Count) { $w } }
        elseif ((Get-TdProp $w 'name') -and (Get-TdProp $w 'kind') -in 'teams', 'slack' -and [uri]::TryCreate([string](Get-TdProp $w 'url'), 'Absolute', [ref]$u) -and $u.Scheme -eq 'https') { $w }
    }
}

function Test-TdHookWants {
    <# New entries list their message types in "types". Entries from before only have "events", and there completed also means accepted and failed also means overdue. They never get declined: a reason can be private. #>
    param([Parameter(Mandatory)]$Hook, [Parameter(Mandatory)][string]$Type)
    if ($Hook.PSObject.Properties['types']) { return $Type -in @($Hook.types) }
    if ($Type -eq 'declined') { return $false }
    $topic = switch ($Type) { 'overdue' { 'failed' } 'accepted' { 'completed' } default { $Type } }
    $topic -in @(Get-TdProp $Hook 'events')
}

# ---------------------------------------------------------------- the facts, from the run
function Get-TdLineText {
    <# One log line in plain words. #>
    param($Line, [hashtable]$Names)
    $more = [string]$Line.detail
    if ($Line.type -eq 'info') { return $more }
    $text = switch ($Line.type) {
        'check' { $n = if ($Names[$Line.itemId]) { $Names[$Line.itemId] } else { $Line.itemId }; switch ($Line.status) { 'ok' { "$n is done" } 'late' { "$n is late" } default { "$n is waiting again" } } }
        'setup' { 'Device setup started' } 'started' { 'Signed in, checklist started' } 'resumed' { 'Setup picked up again' } 'paused' { 'Window closed' } 'overdue' { 'Taking too long' }
        'completed' { 'Apps and sign-ins are done' } 'failed' { 'Setup did not finish' } 'policy' { 'Policy opened' } 'ticked' { 'Policy box checked' } 'unticked' { 'Policy box unchecked' }
        'accepted' { 'Policy accepted' } 'declined' { 'Policy declined' } 'done' { 'Done, window closed' } default { $Line.type }
    }
    if ($more) { "$text - $more" } else { $text }
}

function Remove-TdLogSource {
    <# Touchdown puts where a line came from behind it: "... (Log: C:\...\AppWorkload.log)". The live view takes it apart the same way. #>
    param([string]$Text)
    $Text -replace ' \(Log: [^()]*(?:\([^()]*\)[^()]*)*\)\z', ''
}

function Test-TdOwnTrouble {
    <# A line about a problem of Touchdown itself. The reason behind it can be any text, so it is never read as news about an app or a script. The live page has the same words in OWN. #>
    param([string]$Text)
    $Text -cmatch '^Touchdown (had a problem with |stopped by surprise )'
}

function Get-TdLogSource {
    <# Which log a line came from, or nothing. #>
    param([string]$Text)
    if ($Text -match ' \(Log: ([^()]*(?:\([^()]*\)[^()]*)*)\)\z') { $Matches[1] } else { '' }
}

function Get-TdErrorCode {
    <# The code in a sentence, written the way people look it up. #>
    param([string]$Text)
    if ($Text -match '\b(0x[0-9A-Fa-f]{8})\b') { return '0x' + $Matches[1].Substring(2).ToUpperInvariant() }
    if ($Text -match '\((Error\w+)\)') { return $Matches[1] }
    $n = [long]0
    if ($Text -match '\b(?:error|code) (-?\d+)' -and [long]::TryParse($Matches[1], [ref]$n) -and $n -ne 0) {
        if ($n -lt 0 -and $n -ge [int]::MinValue) { return '0x{0:X8}' -f [int]$n }
        if ($n -gt [int]::MaxValue -and $n -le [uint32]::MaxValue) { return '0x{0:X8}' -f $n }
        return "$n"
    }
    ''
}

function Get-TdSecurityFact {
    <# What one line says about the security chip, Secure Boot or BitLocker, or nothing. Only the exact words for it count as on. #>
    param([string]$Text)
    if ($Text -notmatch '^(Security chip \(TPM\): |Secure Boot is |Disk encryption \(BitLocker\): )(.+?)\.?$') { return }
    $name = switch -Wildcard ($Matches[1]) { 'Sec*TPM*' { 'TPM' } 'Secure*' { 'Secure Boot' } default { 'BitLocker' } }
    $said = $Matches[2] -replace '^version .*, (?=(on|NOT ready)$)', ''
    $word = switch ($said) { 'done, protection is on' { 'on' } 'done, protection is not on yet' { 'not on yet' } 'done' { 'encrypted' } default { (Limit-TdText $said 60).ToLowerInvariant() } }
    [pscustomobject]@{ Name = $name; Value = $word }
}

function Read-TdSecurity {
    <# The newest word on each, from the run. Runs from before this was kept only have the log lines. #>
    param($Run)
    $out = [ordered]@{}; $json = [string](Get-TdProp $Run 'SecurityJson')
    if ($json) { foreach ($p in ($json | ConvertFrom-Json).PSObject.Properties) { $out[$p.Name] = [string]$p.Value } }
    elseif ($Run) {
        foreach ($l in @(@(Read-TdLogColumn $Run 'SetupLogJson') + @(Read-TdLogColumn $Run 'LogJson') | Where-Object { $_.type -eq 'info' } | Sort-Object { [int]$_.seq })) {
            $s = Get-TdSecurityFact (Remove-TdLogSource $l.detail); if ($s) { $out[$s.Name] = $s.Value }
        }
    }
    $out
}

function Get-TdAwayMinutes {
    <# How long a pre-provisioned computer was switched off: the time without a line just before the one it came back with. Not the longest one since it was done:
       a long log loses its older health lines, and that leaves holes that look the same.
       Windows can write a few lines before Touchdown says that it restarted, so the 10 minutes before that line are looked at too. Without that line it came back with "started",
       and account setup can be in between: then it is the last silence of 10 minutes or more. Never one further back where lines are missing. #>
    param([object[]]$Line, [int]$From, [int]$To)
    $all = @($Line | Where-Object { $_ -and [int]$_.seq -ge $From -and [int]$_.seq -le $To } | Sort-Object { [int]$_.seq }); if ($all.Count -lt 2) { return 0 }
    $last = $all.Count - 1; $back = [DateTimeOffset]$all[$last].timeUtc; $boot = $all[$last].type -eq 'info'; $most = 0
    for ($i = $last; $i -gt 0; $i--) {
        $end = [DateTimeOffset]$all[$i].timeUtc
        if ($i -lt $last -and ([int]$all[$i].seq - [int]$all[$i - 1].seq -gt 1 -or ($boot -and ($back - $end).TotalMinutes -gt 10))) { break }
        $most = [Math]::Max($most, ($end - [DateTimeOffset]$all[$i - 1].timeUtc).TotalMinutes); if ($most -ge 10) { break }
    }
    [int]$most
}

function Get-TdModelName {
    <# "Contoso" and "Book 5" is "Contoso Book 5". Many models have the maker in front already: "HP" and "HP EliteBook 840" is "HP EliteBook 840", also when the maker is "HP Inc.". The live page does the same in model(). #>
    param([string]$Maker, [string]$Model)
    $Maker = $Maker.Trim(); $Model = $Model.Trim(); $short = $Maker -replace '[, ]+(inc|corp|corporation|co|ltd|limited|gmbh)\b.*$'
    if ($short -and $Model -match "^$([regex]::Escape($short))(?![\w-])") { $Model } else { "$Maker $Model".Trim() }
}

function Get-TdBareName { param([string]$Name) ($Name -replace ' *\([^()]*\) *\z', '').Trim() }      # "Company Portal (whole computer)" is Company Portal

function New-TdMessageInfo {
    <# Only what a message needs, small enough for the queue. The log itself stays behind. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][string]$Type, [int]$Seq = [int]::MaxValue, $Policy, [string]$RecordId)
    $checks = @($Run.ChecksJson | ConvertFrom-Json -DateKind String); $names = @{}; $own = @{}; $said = @{}; $seen = @{}; $tries = @{}; $bad = [ordered]@{}; $busy = @{}; $scripts = [ordered]@{}
    foreach ($c in $checks) { $names[$c.id] = $c.name }
    $all = @(@(Read-TdLogColumn $Run 'SetupLogJson') + @(Read-TdLogColumn $Run 'LogJson') | Sort-Object { [int]$_.seq })
    $log = @($all | Where-Object { [int]$_.seq -lt $Seq }); $after = @($all | Where-Object { [int]$_.seq -gt $Seq -and $_.type -eq 'check' })
    # The run has the checks as they are now. One that changed after this event goes back to how it was then.
    foreach ($c in $checks) {
        $later = $after | Where-Object itemId -eq $c.id | Select-Object -First 1; if (-not $later) { continue }
        $was = $log | Where-Object { $_.type -eq 'check' -and $_.itemId -eq $c.id } | Select-Object -Last 1
        # No earlier line: it was still waiting. Unless old lines are gone and it went back to waiting later, because then it was done.
        $c.status = if ($was) { $was.status } elseif ($later.status -eq 'waiting' -and $log.Count -lt $Seq - 1) { 'ok' } else { 'waiting' }
    }
    foreach ($l in $log) {
        $from = Get-TdLogSource $l.detail; $d = $l.detail = Remove-TdLogSource $l.detail
        if ($l.type -eq 'check') {
            # What the check itself said last: a version, or a few words like "Not installed yet."
            if ($d -match '^Version (\S+)') { $own[$l.itemId] = $Matches[1]; $said[$l.itemId] = '' } else { $said[$l.itemId] = $d }
            continue
        }
        if ($l.type -ne 'info') { continue }
        if ($d -like 'Health: *' -or (Test-TdOwnTrouble $d)) { continue }
        # Each script counts once, by its last result. "Started" can arrive after the result, so it never replaces one.
        if ($d -cmatch "^Script '(.+)' (?:finished: (.+)|ended with code (-?\d+)|started)\.$") {
            $n = $Matches[1]
            if ($Matches[2] -or $Matches[3]) { $scripts[$n] = if ($Matches[2] -eq 'Success' -or $Matches[3] -eq '0') { 'ok' } else { 'failed' } } elseif (-not $scripts.Contains($n)) { $scripts[$n] = 'running' }
        }
        elseif ($d -match '^(.+?) (?:version (\S+) is on the computer|are on the computer, version (\S+))\.$') { $seen[$Matches[1]] = if ($Matches[2]) { $Matches[2] } else { $Matches[3] } }
        elseif ($d -cmatch '^(?!Intune |Windows |Setup screen)(.+?) (is installing\.$|finished installing|is installed and needs a restart|was found on the computer|FAILED to |took too long to install|installer ended with code )') {
            $app = $Matches[1]; $what = $Matches[2]
            # Intune can say "is installing" twice for one install: at the start, and again after the download. A new try only begins when the one before has ended.
            if ($what -eq 'is installing.') { if (-not $busy[$app]) { $tries[$app] = 1 + [int]$tries[$app]; $busy[$app] = $true }; continue }
            $busy[$app] = $false
            if ($what -in 'finished installing', 'is installed and needs a restart', 'was found on the computer') { $bad.Remove($app); if (-not $seen[$app]) { $seen[$app] = '' } }
            else {
                $code = Get-TdErrorCode $d; $old = $bad[$app]
                if ($what -like 'installer*' -and $code -in '', '3010', '1641') { continue }                                # worked, or worked and wants a restart
                $bad.Remove($app)      # the newest goes last
                $bad[$app] = [ordered]@{ item = Limit-TdText $app 60; text = Limit-TdText $d 160; code = $(if ($code) { $code } elseif ($old) { $old.code } else { '' }); timeUtc = $l.timeUtc; tries = 0; log = Limit-TdText $(if ($from) { $from } elseif ($old) { $old.log }) 150 }
            }
        }
    }
    foreach ($app in $bad.Keys) { $bad[$app].tries = [Math]::Max(1, [int]$tries[$app]) }
    # "Company Portal (whole computer)" in Intune is "Company Portal" on the checklist.
    $bareVersion = @{}; foreach ($k in $seen.Keys) { if ($seen[$k]) { $bareVersion[(Get-TdBareName $k)] = $seen[$k] } }
    $bareTries = @{}; foreach ($k in $tries.Keys) { $bareTries[(Get-TdBareName $k)] = $tries[$k] }
    $others = @($seen.Keys | Where-Object { -not $bad.Contains($_) } | Sort-Object); $ran = { param($State) @($scripts.Keys | Where-Object { $scripts[$_] -eq $State }) }
    $calm = @($log | Where-Object { -not ($_.type -eq 'info' -and $_.detail -like 'Health: *') })
    # What has its own row in the message is not said again.
    $last = $calm | Where-Object { -not ($_.type -eq 'check' -and $_.status -eq 'late') } | Select-Object -Last 1
    [pscustomobject][ordered]@{
        checks   = @($checks | ForEach-Object {
            $bare = Get-TdBareName $_.name; $mine = $own[$_.id]
            [ordered]@{ name = $_.name; required = [bool]$_.required; setup = (Get-TdProp $_ 'setup') -ne $false; group = [string](Get-TdProp $_ 'group'); status = $_.status; detail = Limit-TdText $said[$_.id] 120; own = [bool]$mine; version = Limit-TdText $(if ($mine) { $mine } else { $bareVersion[$bare] }) 40; tries = [int]$bareTries[$bare] }
        })
        others   = @($others | Select-Object -First 20 | ForEach-Object { [ordered]@{ name = Limit-TdText $_ 60; version = Limit-TdText $seen[$_] 40; tries = [int]$tries[$_] } })
        more     = [Math]::Max(0, $others.Count - 20)
        problems = @($bad.Values | Select-Object -Last 10)      # apps that did not install
        scripts  = $(if ($scripts.Count) { [ordered]@{ total = $scripts.Count; ok = @(& $ran ok).Count; failed = @(& $ran failed).Count; running = @(& $ran running).Count; names = @(@(& $ran failed) + @(& $ran running) | Select-Object -First 8 | ForEach-Object { [ordered]@{ name = Limit-TdText $_ 60; status = $scripts[$_] } }) } })
        security = Read-TdSecurity $Run
        last     = $(if ($last) { Get-TdLineText $last $names } else { '' })
        policy   = $Policy
        recordId = $RecordId
    }
}

# ---------------------------------------------------------------- the words
function Get-TdSpan {
    <# Less: minutes that do not count, because the computer was switched off in its box. #>
    param([string]$From, [string]$To, [int]$Less)
    if (-not $From -or -not $To) { return '' }
    $m = [int][Math]::Max(0, ([DateTimeOffset]$To - [DateTimeOffset]$From).TotalMinutes - $Less); if (-not $m) { return 'less than 1 min' }
    if ($m -ge 1440) { '{0} d {1} h' -f [Math]::Floor($m / 1440), [Math]::Floor(($m % 1440) / 60) } elseif ($m -ge 60) { '{0} h {1} min' -f [Math]::Floor($m / 60), ($m % 60) } else { "$m min" }
}

function ConvertTo-TdFilled {
    <# Fills in {placeholders} in one pass, so text that came from a device is never read as a placeholder itself. Unknown ones stay as typed. #>
    param([string]$Template, [Parameter(Mandatory)][hashtable]$Value, [int]$Max = 1500)
    $t = [regex]::Replace($Template, '\{([A-Za-z]+)\}', { param($m) $k = $m.Groups[1].Value; if ($Value.ContainsKey($k)) { [string]$Value[$k] } else { $m.Value } })
    Limit-TdLength (@($t -split '\r?\n' | ForEach-Object { Limit-TdText $_ $Max }) -join "`n").Trim() $Max
}

function Add-TdRow {
    <# One label with its value. Empty values are left out. Two rows can have the same name, and then both stay. #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Rows, [string]$Label, $Value)
    $v = Limit-TdText $Value 1000; if (-not $v) { return }
    $name = Limit-TdText $Label 120; if (-not $name) { $name = '(no name)' }
    $key = $name; for ($n = 2; $Rows.Contains($key); $n++) { $key = "$name ($n)" }
    $Rows[$key] = $v
}

function Join-TdName {
    <# "A", "A and B", "A, B and 3 more" #>
    param([string[]]$Name)
    $n = @($Name | Where-Object { $_ }); if ($n.Count -le 2) { return $n -join ' and ' }
    "$($n[0]), $($n[1]) and $($n.Count - 2) more"
}

function New-TdShortGroup {
    <# How each part went, in one line each, with how many went well and the names of what did not.
       Every line is a group without a title, so a place can still leave one out. A line with something wrong has the key of "Needs attention", which always stays. #>
    param([string]$Started, [string]$Duration, [object[]]$Apps, [object[]]$Steps, [object[]]$Tools, [object[]]$Wrong, [int]$More, $Scripts, [Collections.IDictionary]$Safe, [string]$Policy)
    $yes = "`u{2705}"; $no = "`u{274C}"; $wait = "`u{23F3}"; $wrongIn = { param($Group) @($Wrong | Where-Object { $_ -and $_.Group -eq $Group }) }
    $out = { param($Key, $Label, $Text) if ($Text) { $r = [ordered]@{}; Add-TdRow $r $Label $Text; [pscustomobject]@{ Title = ''; Key = $(if ("$Text".StartsWith($no)) { 'attention' } else { $Key }); Rows = $r; More = 0 } } }
    $top = [ordered]@{}; Add-TdRow $top 'Started' $Started; Add-TdRow $top 'Duration' $Duration
    if ($top.Count) { [pscustomobject]@{ Title = ''; Key = 'overview'; Rows = $top; More = 0 } }
    $count = { param($Entry, $Bad, $Extra, $Word)
        $Bad = @($Bad | Where-Object { $_ }); $list = @($Entry | Where-Object { $_ }); $good = @($list | Where-Object { $_.Done }).Count + $Extra; $all = $list.Count + $Extra + $Bad.Count; if (-not $all) { return }
        $failed = @($Bad | Where-Object { $_.Problem } | ForEach-Object { $_.Name }); $late = @($Bad | Where-Object { -not $_.Problem } | ForEach-Object { $_.Name }); $open = @($list | Where-Object { -not $_.Done } | ForEach-Object { $_.Name })
        $said = @("$good of $all$(if ($good -eq $all) { " $Word" })", $(if ($failed.Count) { "$(Join-TdName $failed) failed" }), $(if ($late.Count + $open.Count) { "$(Join-TdName ($late + $open)) not $Word yet" }) | Where-Object { $_ }) -join ', '
        "$(if ($Bad.Count) { $no } elseif ($open.Count) { $wait } else { $yes }) $said"
    }
    & $out applications 'Apps' (& $count $Apps (& $wrongIn app) $More 'installed')
    & $out afterSignIn 'After sign-in' (& $count $Steps (& $wrongIn person) 0 'done')
    if ($Scripts) {
        $bad = @($Scripts.names | Where-Object status -eq 'failed' | ForEach-Object { $_.name }); $busy = @($Scripts.names | Where-Object status -eq 'running' | ForEach-Object { $_.name })
        $names = if ([int]$Scripts.failed -gt $bad.Count -and $bad.Count -ge 2) { "$($bad[0]), $($bad[1]) and $([int]$Scripts.failed - 2) more" } else { Join-TdName $bad }
        & $out scripts 'Scripts' "$(if ($Scripts.failed) { $no } elseif ($Scripts.running) { $wait } else { $yes }) $($Scripts.ok) of $($Scripts.total)$(if ($names) { ", $names failed" })$(if ($busy.Count) { ", $(Join-TdName $busy) still running" })"
    }
    # First what is wrong, then what finishes by itself, then what is on.
    $list = { param($n) if ($n.Count -gt 1) { "$($n[0..($n.Count - 2)] -join ', ') and $($n[-1])" } else { "$n" } }
    $wrongTools = @(& $wrongIn security); $goodTools = @($Tools | Where-Object { $_ -and $_.Done } | ForEach-Object { $_.Name }); $openTools = @($Tools | Where-Object { $_ -and -not $_.Done } | ForEach-Object { $_.Name })
    $on = @(); $soon = @(); $off = @(); foreach ($k in $Safe.Keys) { $v = [string]$Safe[$k]; if ($v.StartsWith($yes)) { $on += $k } elseif ($v.StartsWith($wait)) { $soon += "$k $($v.Substring(1).Trim())" } else { $off += "$k $($v -replace '^\S+ ')" } }
    $said = @($(foreach ($x in $wrongTools) { "$($x.Name) $(if ($x.Problem) { 'failed' } else { 'not in place yet' })" }), $off, $soon, $(if ($openTools.Count) { "$(Join-TdName $openTools) not in place yet" }), $(if ($on.Count) { "$(& $list $on) on" }), $(if ($goodTools.Count) { "$(Join-TdName $goodTools) in place" }) | ForEach-Object { $_ } | Where-Object { $_ }) -join ', '
    if ($said) { & $out security 'Security' "$(if ($wrongTools.Count + $off.Count) { $no } elseif ($soon.Count + $openTools.Count) { $wait } else { $yes }) $said" }
    & $out policy 'Policy' $Policy
}

function Get-TdItemGroup {
    <# Which group a checklist item belongs to: app, person (a step after sign-in) or security.
       The item's own "group" decides, when the computer sends one. Without it: an item with the word security in its name is security,
       one that device setup waits for is an app, and so is one whose check talks about an install. The rest are steps after sign-in. #>
    param([Parameter(Mandatory)]$Check)
    $g = [string](Get-TdProp $Check 'group'); if ($g) { return $g }
    if ($Check.name -match '\bsecurity\b') { 'security' }
    elseif ((Get-TdProp $Check 'setup') -ne $false -or (Get-TdProp $Check 'own') -or [string](Get-TdProp $Check 'detail') -match '^(Not installed|Installed but|An older version)') { 'app' }
    else { 'person' }
}

function Get-TdProblemText {
    <# Why an app did not install, in plain words. #>
    param([Parameter(Mandatory)]$Problem)
    $code = [string]$Problem.code; $help = if ($code) { $script:ErrorHelp[$code] }
    $why = if ($help) { $help[0] } else {
        switch -Regex ([string]$Problem.text) { 'took too long to install' { 'it took too long, so Intune stopped it'; break } 'FAILED to download' { 'the download did not work'; break } 'FAILED to unpack' { 'the download could not be unpacked'; break } default { 'the install did not work' } }
    }
    if ($code) { "$why (error $code)" } else { $why }
}

function Get-TdOpenProblem {
    <# The apps that did not install, the newest last. One that is on the checklist and done by now is no problem. #>
    param([Parameter(Mandatory)]$Info)
    $fine = @(Get-TdProp $Info 'checks' | Where-Object { $_ -and $_.status -eq 'ok' } | ForEach-Object { Get-TdBareName $_.name })
    @(Get-TdProp $Info 'problems') + (Get-TdProp $Info 'error') | Where-Object { $_ -and (Get-TdBareName $_.item) -notin $fine }          # error: a message queued by the version before only has the newest
}

function Get-TdMessageTag {
    <# The group tag for an alert or the daily summary: the one from Intune, or else what the computer said about itself, or ''. #>
    param([Parameter(Mandatory)]$Run, $About)
    $tag = ([string](Get-TdProp $Run 'GroupTag')).Trim(); if ($tag) { $tag } else { ([string](Get-TdProp $About 'groupTag')).Trim() }
}

function Get-TdMessage {
    <# The words, the same for every kind of channel. Details $false leaves out the technical parts, for example for HR.
       Every alert but "started" has the same short layout: a title that says what happened to which computer, a line with the model, serial number and group tag, then one "Label: value" line for each
       thing that helps somebody act, and links at the end. Those lines are in Groups: a group has no title, and its Key is the name a place can hide it by.
       A line that must always stay has the key "attention". Who is the person when only the policy line names them, for a place that leaves that line out.
       "completed" was approved word for word: see New-TdShortGroup. PersonDiffers: the relay saw that the name is not the primary user in Intune. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][string]$Type, [string]$Detail, [Parameter(Mandatory)][string]$TimeUtc, $Info, $Wording, [bool]$Details = $true, [string]$LiveUrl = (Get-TdSetting TOUCHDOWN_LIVE_URL ''), [bool]$PersonDiffers)
    if (-not $Info) { $Info = New-TdMessageInfo -Run $Run -Type $Type }
    $aj = Get-TdProp $Run 'AboutJson'; $a = if ($aj) { $aj | ConvertFrom-Json -DateKind String }
    $get = { param($n) [string](Get-TdProp $a $n) }; $short = { param($t) Get-TdLocalTime $t 'MMM d, h:mm tt' }
    $yes = "`u{2705}"; $no = "`u{274C}"; $warn = "`u{26A0}`u{FE0F}"; $wait = "`u{23F3}"
    # The person can close the window hours after everything was done, and that is when this message goes out.
    $when = if ($Type -eq 'completed' -and (Get-TdProp $Run 'FinishedUtc')) { [string]$Run.FinishedUtc } else { $TimeUtc }
    $email = & $get 'email'; if (-not $email -and "$($Run.User)" -match '^[^@\s]+@[^@\s]+$') { $email = $Run.User }
    $user  = if ($Run.User) { $Run.User } elseif ($email) { $email } else { 'Nobody signed in yet' }
    $person = if ($email -and $email -ne $user) { "$user, $email" } else { $user }
    $by    = if ($Run.User -or $email) { " by $user" } else { '' }
    $model = Get-TdModelName (& $get 'manufacturer') (& $get 'model')
    $build = if (& $get 'build') { & $get 'build' } else { [string](Get-TdProp $Run 'OsBuild') }
    $windows = (@((& $get 'windows'), $(if ($build) { "build $build" })) | Where-Object { $_ }) -join ', '
    $checks = @($Info.checks | Where-Object { $_ }); $openNames = @($checks | Where-Object { $_.required -and $_.status -ne 'ok' } | ForEach-Object { $_.name })
    $wasOff = $Type -eq 'provisioned' -and (Get-TdProp $Run 'Late')          # off for a while just before it was done. See Step-TdProvisioned
    $signed = [string](Get-TdProp $Run 'SignedInUtc'); $away = [int](Get-TdProp $Run 'AwayMinutes'); $took = Get-TdSpan $Run.StartedUtc $when $(if ($wasOff -or $Type -notin 'started', 'provisioned') { $away })
    $red = if ($Type -eq 'failed') { [string](Get-TdProp $Run 'PreFailed') }          # Windows says that pre-provisioning failed, and why. Only on the alert of that very line
    $decision = $Type -in 'accepted', 'declined'; $stuck = $Type -in 'overdue', 'failed'; $full = $Type -in 'provisioned', 'completed', 'overdue', 'failed', 'quiet'; $ahead = $Type -eq 'provisioned'; $again = $Type -eq 'continued'; $p = $Info.policy

    # Apps that did not install, the newest first.
    $problems = @(); if ($Details) { $problems = @(Get-TdOpenProblem $Info); [array]::Reverse($problems) }
    $value = @{
        user = $user; email = $email; device = $Run.DeviceName; time = Get-TdLocalTime $when; duration = $took
        deviceType = (& $get 'deviceType'); model = $model; serial = $Run.Serial; windows = $windows; error = $(if ($problems.Count) { Get-TdProblemText $problems[0] } elseif ($red) { $red } else { $Detail })
        apps = @($checks | ForEach-Object { $_.name }) -join ', '; waiting = $openNames -join ', '
        policy = $(if ($p) { $p.name } else { 'the policy' }); reason = $(if ($p -and $p.reason) { $p.reason } else { 'none given' })
    }
    if (-not $Details) { foreach ($k in 'deviceType', 'model', 'serial', 'windows', 'error', 'reason') { $value[$k] = '(ask IT)' } }
    # Older versions of Touchdown send a sentence and no policy part. The three ways a computer says that the time was up are said by the title and the duration already.
    $note = if ($Detail -and -not $p -and ($Details -or $Type -eq 'accepted') -and $Detail -notmatch '^Not finished after (the computer was on for )?\d+ (hours?|days?)\.$') { $Detail }

    # Every item goes in one place: with what is wrong, or in its own part.
    $row = { param($Name, $Done = $false) [pscustomobject]@{ Name = $Name; Done = $Done } }
    $bad = { param($Rank, $Name, $Group, $Text, $Problem) [pscustomobject]@{ Rank = $Rank; Name = $Name; Group = $Group; Text = $Text; Problem = $Problem } }
    $apps = @(); $steps = @(); $tools = @(); $wrong = @(); $matched = @()
    foreach ($c in $checks) {
        $group = Get-TdItemGroup $c; if ($group -eq 'security' -and -not $Details) { $group = 'app' }
        if (($ahead -or $red) -and $group -eq 'person') { continue }          # nobody can have done those yet
        $e = & $row $c.name ($c.status -eq 'ok')
        if (-not $e.Done) {
            $problem = $problems | Where-Object { (Get-TdBareName $_.item) -eq (Get-TdBareName $c.name) } | Select-Object -First 1
            if ($full -and $problem) { $matched += $problem; $wrong += & $bad 1 $c.name $group '' $problem; continue }
            if ($full -and ($c.status -eq 'late' -or ($c.required -and $stuck))) {
                # What the check itself says, like "Installed but not signed in." Only when it says more than the line of its part. The name is the label already.
                $is = if ($Details) { ([string](Get-TdProp $c 'detail')).Trim().TrimEnd('.') -replace "^$([regex]::Escape($c.name)) (is )?" }; if ($is -match '^Not (installed|done|in place) yet$') { $is = '' }
                $wrong += & $bad $(if ($c.required) { 3 } else { 5 }) $c.name $group $is; continue
            }
        }
        switch ($group) { 'app' { $apps += $e } 'security' { $tools += $e } default { $steps += $e } }
    }
    $safe = [ordered]@{}; $scripts = $null; $more = 0
    if ($full -and $Details) {
        # The other apps Intune installed. A step like "Company Portal" is about opening it, so the app itself is still counted.
        $here = @($checks | Where-Object { (Get-TdItemGroup $_) -ne 'person' } | ForEach-Object { Get-TdBareName $_.name }); $more = [int](Get-TdProp $Info 'more')
        foreach ($o in @($Info.others | Where-Object { $_ })) { if ((Get-TdBareName $o.name) -notin $here) { $apps += & $row $o.name $true } }
        foreach ($x in $problems) { if ($x -notin $matched) { $wrong += & $bad $(if ($Type -eq 'failed') { 2 } else { 4 }) $x.item 'app' '' $x } }
        $scripts = Get-TdProp $Info 'scripts'
        # Encrypting takes a while and finishes by itself. Anything else that is not on is worth a look.
        foreach ($k in 'TPM', 'Secure Boot', 'BitLocker') {
            $v = [string](Get-TdProp (Get-TdProp $Info 'security') $k); if (-not $v) { continue }; $soon = $v -cin 'encrypting now', 'not on yet'
            Add-TdRow $safe $k "$(if ($v -ceq 'on') { $yes } elseif ($soon) { $wait } else { $warn }) $v"
        }
    }
    $wrong = @($wrong | Sort-Object Rank -Stable); $main = $wrong | Select-Object -First 1
    $answer = [string](Get-TdProp $Run 'Decision'); if (-not $answer -and (Get-TdProp $Run 'AcceptedUtc')) { $answer = 'accepted' }      # runs from before declining

    $title = "$(if ($red) { 'Pre-provisioning failed' } else { $script:TypeNames[$Type] }): $($Run.DeviceName)"
    $ownTitle = [string](Get-TdProp $Wording 'Title')
    $title = (ConvertTo-TdFilled $(if ($ownTitle.Trim()) { $ownTitle } else { $title }) $value 150) -replace '\n', ' '
    $device = if (-not (Test-TdNamesDevice $title $Run.DeviceName)) { $Run.DeviceName }          # the owner's own title can leave the computer out
    $tag = Get-TdMessageTag $Run $a
    $which = if ($Details) { @($model, $(if ($Run.Serial) { "serial $($Run.Serial)" }), $(if ($tag) { "group tag $tag" }) | Where-Object { $_ }) -join ', ' }
    $who = ''; $record = [string]$Info.recordId
    if ($Type -eq 'completed') {
        $agreed = if ($answer -eq 'accepted') { "$yes accepted$by" } elseif ($answer) { "$warn not accepted yet" }
        $groups = @(New-TdShortGroup -Started (& $short $Run.StartedUtc) -Duration $took -Apps $apps -Steps $steps -Tools $tools -Wrong $wrong -More $more -Scripts $scripts -Safe $safe -Policy $agreed)
        if ($answer -eq 'accepted') { $record = [string](Get-TdProp $Run 'RecordId'); if ($by) { $who = $person } }          # the record only for the button. The policy line names the person already
        $lines = @($device, $(if (-not $who) { $person }), $which | Where-Object { $_ })
    }
    elseif ($Type -eq 'started') {
        # The first alert introduces the computer, so it has the full list, in two parts with a title.
        $lines = @($device, $person | Where-Object { $_ }); $kind = & $get 'deviceType'; $edition = (& $get 'windows') -replace '^Windows (?=\S)', ''; $top = [ordered]@{}; $computer = [ordered]@{}
        Add-TdRow $top 'Device name' $Run.DeviceName
        if ($Details) {
            Add-TdRow $top 'Model' $(if ($model -and $kind -and $model -notmatch [regex]::Escape($kind)) { "$model ($kind)" } elseif ($model) { $model } else { $kind })
            Add-TdRow $top 'Serial' $Run.Serial
            Add-TdRow $computer 'Windows' $(if ($edition -and $build) { "$edition ($build)" } elseif ($build) { "build $build" } else { $edition })
            Add-TdRow $computer 'Group tag' $tag
        }
        Add-TdRow $top 'Status' 'Setting up'
        $groups = @([pscustomobject]@{ Title = 'Overview'; Key = 'overview'; Rows = $top; More = 0 }; if ($computer.Count) { [pscustomobject]@{ Title = 'Computer'; Key = 'computer'; Rows = $computer; More = 0 } })
    }
    else {
        $lines = @($device, $which | Where-Object { $_ })
        $line = { param($Key, $Label, $Text) if ($Text) { $r = [ordered]@{}; Add-TdRow $r $Label $Text; [pscustomobject]@{ Title = ''; Key = $Key; Rows = $r; More = 0 } } }
        # What would help now, in one sentence. A finished setup and a saved answer need nothing.
        $names = { param($Entry) Join-TdName @($Entry | ForEach-Object { $_.Name }) }; $theirs = @($wrong | Where-Object { $_.Group -eq 'person' -and $signed }); $help = if ($main -and $main.Problem) { $script:ErrorHelp[[string]$main.Problem.code] }
        $do = switch ($Type) {
            'declined' { 'Talk to the person about it. The policy comes back at the next sign-in.' }
            'quiet'    { 'Check that the computer is on and has internet. It reports again by itself once it is back.' }
            { $stuck -and -not $Details } { 'Ask IT for the reason.'; break }
            { $red } { "$(if ($help) { $help[1] } else { 'Look at the red screen on the computer.' }) Then start pre-provisioning again."; break }
            { $stuck -and $main -and $main.Problem } { if ($help) { $help[1] } else { 'Restart the computer, then check the app in Intune.' }; break }
            { $stuck -and $theirs.Count -and $theirs.Count -eq $wrong.Count } { "Ask the person to finish $(& $names $theirs)."; break }
            { $stuck -and $theirs.Count } { "Ask the person to finish $(& $names $theirs). If the rest does not finish by itself, check it in Intune."; break }
            'overdue'  { 'It can still finish by itself. If it does not, check it in Intune.' }
            'failed'   { if ($wrong.Count) { 'Restart the computer, then check it in Intune.' } else { 'Restart the computer, then open the live view to see what is left.' } }
        }
        # The watch can give the last sign of life as the time of this alert. Then the silence is counted until now.
        $seen = [string](Get-TdProp $Run 'LastSeenUtc'); if (-not $seen) { $seen = $TimeUtc }; $until = if ([DateTimeOffset]$TimeUtc -gt [DateTimeOffset]$seen) { $TimeUtc } else { [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') }
        $edition = (& $get 'windows') -replace '^Windows (?=\S)', ''
        $groups = @(
            if (-not $ahead -and -not $red -and -not ($again -and -not $by)) { & $line overview 'Person' $person }
            if ($PersonDiffers -and $by) { & $line attention 'Check the name' "$warn not the primary user in Intune. This is normal on a shared computer." }
            if ($again) {
                & $line overview 'Pre-provisioned' $($t = [string](Get-TdProp $Run 'ProvisionedUtc'); if ($t) { & $short $t })
                if ($away) { & $line timing 'Switched off for' (Get-TdSpan ([DateTimeOffset]$TimeUtc).AddMinutes(-$away).ToString('o') $TimeUtc) }
            }
            elseif (-not $decision) { & $line overview 'Started' (& $short $Run.StartedUtc) }
            if ($stuck -or $ahead) { & $line timing 'Duration' $took }
            if ($Type -eq 'quiet') { & $line attention 'Last heard from' "$(& $short $seen), $(Get-TdSpan $seen $until) ago" }
            if ($decision) {
                & $line policy 'Policy' $(if ($p -and $p.name) { $p.name })
                & $line policy 'Answered' (& $short $(if ($p -and $p.decidedUtc) { $p.decidedUtc } else { $TimeUtc }))
                if ($Type -eq 'declined') {
                    if ($Details -and $p) { & $line policy 'Reason' $(if ($p.reason) { $p.reason } else { 'None given' }) }          # a reason can be private
                    $n = [Math]::Max([int]$(if ($p) { $p.timesDeclined } else { 0 }), [int](Get-TdProp $Run 'DeclineCount')); if ($n -gt 1) { & $line policy 'Times declined' "$n" }
                }
                & $line policy 'Record' $record; & $line policy 'Note' $note
            }
            if ($red -and $Details) { & $line attention 'Reason' "$no $red" }
            # Why, for the first few. The parts below count all of them.
            $why = @(if (-not $ahead) { $wrong | Where-Object { $_.Problem -or $_.Text } })
            foreach ($w in $why | Select-Object -First 3) { & $line attention $w.Name $(if ($w.Problem) { "$no $(Get-TdProblemText $w.Problem)$(if ([int]$w.Problem.tries -gt 1) { ", $($w.Problem.tries) tries" })" } else { "$wait $(if ($w.Text -cmatch '^[A-Z][a-z]*\b') { $w.Text.Substring(0, 1).ToLowerInvariant() + $w.Text.Substring(1) } else { $w.Text })" }) }
            if ($why.Count -gt 3) { & $line attention "And $($why.Count - 3) more" 'see the live view' }
            & $line attention 'What to do' $do
            if ($full) { New-TdShortGroup -Apps $apps -Steps $steps -Tools $tools -Wrong $wrong -More $more -Scripts $scripts -Safe $safe }
            if ($ahead) { & $line attention 'Next' $(if (Get-TdProp $Run 'ResealedUtc') { 'Reseal was pressed already. Hand the computer over.' } elseif ($wasOff) { 'If the green screen is showing, press Reseal. Then hand the computer over.' } else { 'Press Reseal, then hand the computer over.' }) }
            elseif ($full -and $Details) { & $line attention 'Last activity' (Limit-TdText $Info.last 250) }
            if ($stuck -and $Details) {
                if (-not $red) { & $line attention 'Note' $note }
                & $line computer 'Windows' $(if ($edition -and $build) { "$edition ($build)" } elseif ($build) { "build $build" } else { $edition })
                $log = $wrong | ForEach-Object { if ($_.Problem) { Get-TdProp $_.Problem 'log' } } | Where-Object { $_ } | Select-Object -First 1
                & $line attention 'Log on the computer' $(if ($log) { $log } else { 'C:\ProgramData\Touchdown\Logs\Touchdown.log' })
            }
        )
    }

    $links = [ordered]@{}; $rowKey = [string](Get-TdProp $Run 'RowKey'); $base = $LiveUrl.TrimEnd('/'); $id = [guid]::Empty
    # A run is kept under the number Intune gave the computer.
    if ($Details -and [guid]::TryParseExact([string](Get-TdProp $Run 'PartitionKey'), 'D', [ref]$id)) { $links['Open in Intune'] = "https://intune.microsoft.com/#view/Microsoft_Intune_Devices/DeviceSettingsMenuBlade/~/overview/mdmDeviceId/$id" }
    if ($base) {
        if ($rowKey -and ($Details -or -not $Info.recordId)) { $links['Open the live view'] = "$base/board?run=$([uri]::EscapeDataString($rowKey))" }
        if ($record) { $links['Open the record'] = "$base/record/$([uri]::EscapeDataString($record))" }
    }
    [pscustomobject]@{
        Title = $title; Device = [string]$Run.DeviceName
        Body  = ConvertTo-TdFilled ([string](Get-TdProp $Wording 'Body')) $value
        Lines = $lines; Who = $who; Groups = $groups; Log = @(); Note = $(if ($Type -eq 'completed' -and $note) { $note } else { '' }); Links = $links
        Tone  = $(switch ($Type) { { $_ -in 'provisioned', 'completed', 'accepted' } { 'good' } { $_ -in 'started', 'continued' } { 'accent' } 'failed' { 'attention' } default { 'warning' } })
    }
}

function Test-TdNamesDevice { param([string]$Title, [string]$Device) -not $Device -or $Title -match "(?<![\w-])$([regex]::Escape($Device))(?![\w-])" }

function Get-TdMessageSubject {
    <# The title with the computer's name in it, for the places that show nothing else: an email subject and a phone notification. #>
    param([Parameter(Mandatory)]$Message, [int]$Max = 200)
    $title = Limit-TdText $Message.Title $Max; $device = Limit-TdText (Get-TdProp $Message 'Device') 64
    if (Test-TdNamesDevice $title $device) { return $title }      # the standard titles have it already
    "$(Limit-TdLength $title ($Max - $device.Length - 3)) - $device"
}

# ---------------------------------------------------------------- Teams and Slack
function ConvertTo-TdTeamsBody {
    <# Mention: email addresses. Teams alerts those people, whatever their settings for the channel are.
       Teams refuses a card over 28 KB. Alerts are far smaller, but one with the longest text a computer can send gets its values cut short. #>
    param([Parameter(Mandatory)]$Message, [string[]]$Mention)
    $card = New-TdTeamsCard $Message $Mention; if ([Text.Encoding]::UTF8.GetByteCount(($card | ConvertTo-Json -Depth 20 -Compress)) -le 27KB) { return $card }
    $m = $Message | Select-Object *
    $m.Groups = @($m.Groups | ForEach-Object { $rows = [ordered]@{}; foreach ($k in $_.Rows.Keys) { $rows[$k] = Limit-TdText $_.Rows[$k] 200 }; [pscustomobject]@{ Title = $_.Title; Key = (Get-TdProp $_ 'Key'); Rows = $rows; More = 0 } })
    New-TdTeamsCard $m $Mention
}

function New-TdTeamsCard {
    param([Parameter(Mandatory)]$Message, [string[]]$Mention)
    # Teams reads markdown in cards, so text from devices is escaped.
    $esc = { param($t) [string]$t -replace '([\\*_\[\]~`#<>])', '\$1' }
    $body = Get-TdProp $Message 'Body'; $log = @(Get-TdProp $Message 'Log' | Where-Object { $_ }); $links = Get-TdProp $Message 'Links'; $note = Get-TdProp $Message 'Note'
    # Rows of a group without a title are one line each: "Apps: 3 of 3 installed".
    $flat = @(foreach ($g in @(Get-TdProp $Message 'Groups' | Where-Object { $_ -and -not $_.Title })) { foreach ($r in $g.Rows.GetEnumerator()) { "**$(& $esc $r.Key):** $(& $esc $r.Value)" } })
    $row = { param($Label, $Value) @{ type = 'ColumnSet'; spacing = 'Small'; columns = @(
        @{ type = 'Column'; width = 2; items = @(@{ type = 'TextBlock'; text = (& $esc $Label); weight = 'Bolder'; wrap = $true }) }
        @{ type = 'Column'; width = 3; items = @(@{ type = 'TextBlock'; text = (& $esc $Value); wrap = $true }) }) } }
    $group = { param($Title, $Items) @{ type = 'Container'; separator = $true; spacing = 'Medium'; items = @(@{ type = 'TextBlock'; text = (& $esc $Title); weight = 'Bolder'; size = 'Medium'; wrap = $true }) + @($Items) } }
    $content = [ordered]@{
        '$schema' = 'http://adaptivecards.io/schemas/adaptive-card.json'; type = 'AdaptiveCard'; version = '1.2'
        body = @(
            @{ type = 'TextBlock'; text = (& $esc $Message.Title); weight = 'Bolder'; size = 'Large'; wrap = $true; color = $Message.Tone }
            if ($body) { @{ type = 'TextBlock'; text = (& $esc $body).Replace("`n", "`n`n"); wrap = $true } }
            foreach ($l in @(Get-TdProp $Message 'Lines' | Where-Object { $_ })) { @{ type = 'TextBlock'; text = (& $esc $l); wrap = $true; spacing = 'None' } }
            for ($i = 0; $i -lt $flat.Count; $i++) { @{ type = 'TextBlock'; text = $flat[$i]; wrap = $true; spacing = $(if ($i) { 'Small' } else { 'Medium' }) } }
            foreach ($g in @(Get-TdProp $Message 'Groups' | Where-Object { $_ -and $_.Title })) { & $group $g.Title @($g.Rows.GetEnumerator() | ForEach-Object { & $row $_.Key $_.Value }) }
            if ($log.Count) { & $group 'Last log lines' @($log | ForEach-Object { @{ type = 'TextBlock'; text = (& $esc $_); size = 'Small'; spacing = 'None'; wrap = $true } }) }
            if ($note) { @{ type = 'TextBlock'; text = (& $esc $note); size = 'Small'; isSubtle = $true; wrap = $true; separator = $true } }
        )
    }
    $who = @($Mention | Where-Object { $_ -and (Test-TdMailAddress $_) } | Select-Object -Unique | ForEach-Object { @{ id = $_; name = (($_ -split '@')[0] -replace '[^A-Za-z0-9]+', ' ').Trim() } } | Where-Object { $_.name })
    if ($who.Count) {
        $content.body += @{ type = 'TextBlock'; text = (@($who | ForEach-Object { "<at>$($_.name)</at>" }) -join ' '); wrap = $true }
        $content.msteams = @{ entities = @($who | ForEach-Object { @{ type = 'mention'; text = "<at>$($_.name)</at>"; mentioned = $_ } }) }
    }
    if ($links -and $links.Count) { $content.actions = @($links.GetEnumerator() | ForEach-Object { @{ type = 'Action.OpenUrl'; title = $_.Key; url = $_.Value } }) }
    [ordered]@{ type = 'message'; attachments = @([ordered]@{ contentType = 'application/vnd.microsoft.card.adaptive'; contentUrl = $null; content = $content }) }
}

function ConvertTo-TdSlackBody {
    param([Parameter(Mandatory)]$Message)
    $esc = { param($t) ([string]$t).Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;') }
    $body = Get-TdProp $Message 'Body'; $lines = @(Get-TdProp $Message 'Lines' | Where-Object { $_ }); $log = @(Get-TdProp $Message 'Log' | Where-Object { $_ }); $links = Get-TdProp $Message 'Links'; $note = Get-TdProp $Message 'Note'
    $plain = { param($t) @{ type = 'plain_text'; text = (Limit-TdLength ([string]$t) 2990); emoji = $false } }
    $top = @(
        @{ type = 'header'; text = @{ type = 'plain_text'; text = (Limit-TdText $Message.Title 150); emoji = $true } }
        if ($body) { @{ type = 'section'; text = (& $plain $body) } }
        if ($lines.Count) { @{ type = 'section'; text = (& $plain ($lines -join "`n")) } }
        $flat = @(foreach ($g in @(Get-TdProp $Message 'Groups' | Where-Object { $_ -and -not $_.Title })) { foreach ($r in $g.Rows.GetEnumerator()) { "$($r.Key): $($r.Value)" } })
        if ($flat.Count) { @{ type = 'section'; text = (& $plain ($flat -join "`n")) } }
        foreach ($g in @(Get-TdProp $Message 'Groups' | Where-Object { $_ -and $_.Title })) {
            $fields = @($g.Rows.GetEnumerator() | ForEach-Object { @{ type = 'plain_text'; text = (Limit-TdLength "$($_.Key)`n$($_.Value)" 1990); emoji = $false } })
            @{ type = 'divider' }
            for ($i = 0; $i -lt $fields.Count; $i += 10) {      # Slack takes at most 10 in one section
                $s = @{ type = 'section'; fields = @($fields[$i..([Math]::Min($i + 9, $fields.Count - 1))]) }
                if (-not $i) { $s.text = @{ type = 'mrkdwn'; text = "*$(& $esc $g.Title)*" } }
                $s
            }
        }
        if ($log.Count) { @{ type = 'divider' }; @{ type = 'section'; text = (& $plain ("Last log lines`n" + ($log -join "`n"))) } }
    )
    $end = @(
        if ($note) { @{ type = 'context'; elements = @(& $plain $note) } }
        if ($links -and $links.Count) { @{ type = 'section'; text = @{ type = 'mrkdwn'; text = @($links.GetEnumerator() | ForEach-Object { "<$(& $esc $_.Value)|$($_.Key)>" }) -join '  |  ' } } }
    )
    [ordered]@{ text = (& $esc (Get-TdMessageSubject $Message)); blocks = @($top | Select-Object -First (50 - $end.Count)) + $end }      # Slack takes at most 50
}

# ---------------------------------------------------------------- email
function ConvertTo-TdEmailBody {
    <# What Microsoft Graph wants for one email. Text from devices is made safe for HTML. #>
    param([Parameter(Mandatory)]$Message, [Parameter(Mandatory)][string[]]$To)
    $esc = { param($t) [Net.WebUtility]::HtmlEncode([string]$t) }
    $body = Get-TdProp $Message 'Body'; $log = @(Get-TdProp $Message 'Log' | Where-Object { $_ }); $links = Get-TdProp $Message 'Links'; $note = Get-TdProp $Message 'Note'
    # The light colors of LiveView/Shared/td.css, as fixed values, because a mail cannot read that file.
    $color = switch ($Message.Tone) { 'good' { '#17754a' } 'accent' { '#1a5fd0' } 'attention' { '#b3261e' } default { '#855300' } }
    $head = { param($t) "<p style=`"font-size:16px;font-weight:600;margin:16px 0 4px;padding-top:12px;border-top:1px solid #e0e3e7`">$(& $esc $t)</p>" }
    $html = "<div style=`"font:14px/1.45 'Segoe UI',Arial,sans-serif;color:#15181c;max-width:640px`"><p style=`"font-size:18px;font-weight:600;color:$color;margin:0 0 4px`">$(& $esc $Message.Title)</p>"
    if ($body) { $html += "<p style=`"margin:0 0 12px`">$((& $esc $body).Replace("`n", '<br>'))</p>" }
    foreach ($l in @(Get-TdProp $Message 'Lines' | Where-Object { $_ })) { $html += "<p style=`"margin:0`">$(& $esc $l)</p>" }
    $first = 12; foreach ($g in @(Get-TdProp $Message 'Groups' | Where-Object { $_ -and -not $_.Title })) { foreach ($r in $g.Rows.GetEnumerator()) { $html += "<p style=`"margin:$($first)px 0 0`"><b>$(& $esc $r.Key):</b> $(& $esc $r.Value)</p>"; $first = 4 } }
    foreach ($g in @(Get-TdProp $Message 'Groups' | Where-Object { $_ -and $_.Title })) {
        $rows = @($g.Rows.GetEnumerator() | ForEach-Object { "<tr><td style=`"width:40%;padding:4px 16px 4px 0;font-weight:600;vertical-align:top`">$(& $esc $_.Key)</td><td style=`"padding:4px 0;vertical-align:top`">$(& $esc $_.Value)</td></tr>" }) -join ''
        $html += "$(& $head $g.Title)<table style=`"width:100%;border-collapse:collapse;font-size:14px`">$rows</table>"
    }
    if ($log.Count) { $html += "$(& $head 'Last log lines')<p style=`"margin:0;font-size:13px`">$(@($log | ForEach-Object { & $esc $_ }) -join '<br>')</p>" }
    if ($note) { $html += "<p style=`"margin:16px 0 0;font-size:13px;color:#565e67`">$(& $esc $note)</p>" }
    if ($links -and $links.Count) {
        $a = foreach ($l in $links.GetEnumerator()) { '<a href="{0}" style="color:#1a5fd0;margin-right:20px">{1}</a>' -f (& $esc $l.Value), (& $esc $l.Key) }
        $html += '<p style="margin:16px 0 0">' + ($a -join ' ') + '</p>'
    }
    [ordered]@{
        message = [ordered]@{ subject = (Get-TdMessageSubject $Message); body = @{ contentType = 'HTML'; content = "$html</div>" }; toRecipients = @($To | ForEach-Object { @{ emailAddress = @{ address = $_ } } }) }
        saveToSentItems = $true
    }
}

# ---------------------------------------------------------------- sending
function Get-TdWaitSeconds {
    <# How long Teams, Slack or Exchange asks to wait, in seconds. A minute when it does not say. #>
    param($Response)
    $s = 0
    try { $a = $Response.Headers.RetryAfter; if ($a -and $null -ne $a.Delta) { $s = $a.Delta.TotalSeconds } elseif ($a -and $null -ne $a.Date) { $s = ($a.Date - [DateTimeOffset]::UtcNow).TotalSeconds } } catch { }
    if ($s -gt 0) { [long][Math]::Min(1e9, [Math]::Ceiling($s)) } else { 60 }
}

function Add-TdLateAlert {
    <# Puts an alert back in the queue, where nobody sees it until the time is up. A new message, so waiting does not use up one of its 8 tries. #>
    param([Parameter(Mandatory)]$Item, [Parameter(Mandatory)][long]$Seconds)
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($Item | ConvertTo-Json -Depth 8 -Compress)))
    $uri = "https://$(Get-TdSetting TOUCHDOWN_STORAGE).queue.core.windows.net/touchdown-notify/messages?visibilitytimeout=$Seconds&messagettl=604800"
    [void](Invoke-WebRequest -Method Post -Uri $uri -Headers (Get-TdStorageHeader) -Body "<QueueMessage><MessageText>$b64</MessageText></QueueMessage>" -ContentType 'application/xml' -TimeoutSec 15)
}

function New-TdTestMessage {
    param([Parameter(Mandatory)]$Hook)
    $rows = [ordered]@{ 'Alert place' = $Hook.name; Alerts = @($script:TypeNames.Keys | Where-Object { Test-TdHookWants $Hook $_ } | ForEach-Object { $script:TypeNames[$_] }) -join ', ' }
    [pscustomobject]@{ Title = 'Touchdown alerts are working'; Body = 'This is a test. The next alert comes when a computer starts its setup.'; Tone = 'good'; Groups = @([pscustomobject]@{ Title = ''; Key = 'overview'; Rows = $rows }) }
}

function Split-TdNotification {
    <# Queues one message for each place that wants this alert. When some fail, only those are tried again: Places in the new message says which. That also holds after Restore-TouchdownQueue.ps1.
       When even that message cannot be queued, this process remembers who has it, and throws so the queue tries again. #>
    param([Parameter(Mandatory)]$Item)
    $store = Get-TdStore 'Split'; $key = Get-TdSha256 ($Item | ConvertTo-Json -Depth 8 -Compress); $had = @(if ($store.Data) { $store.Data[$key] }); $only = @(Get-TdProp $Item 'Places' | Where-Object { $_ })
    $copy = @{}; foreach ($p in $Item.PSObject.Properties) { if ($p.Name -ne 'Places') { $copy[$p.Name] = $p.Value } }
    $done = @(); $left = @(); $failed = $null
    foreach ($h in @(Get-TdWebhook | Where-Object { Test-TdHookWants $_ $Item.Type })) {
        $place = Get-TdPlaceKey $h; if ($place -in $had -or ($only.Count -and $place -notin $only)) { continue }
        try { Add-TdQueueMessage -Queue touchdown-notify -Message (New-TdPlaceMessage $h $copy); $done += $place } catch { $failed = $_; $left += $place }
    }
    if ($left.Count) {
        # Nothing worked this time: throw, so it uses up one of its 8 tries and does not go round forever.
        if ($done.Count) { try { $copy.Places = $left; Add-TdLateAlert $copy 60; Write-Warning "The alert '$($Item.Type)' could not be queued for: $($left -join ', '). Only those are tried again."; $failed = $null } catch { $failed = $_ } }
        if ($failed) {
            [Threading.Monitor]::Enter($store.SyncRoot)
            try { if (-not $store.Data -or $store.Data.Count -ge 1000) { $store.Data = @{} }; $store.Data[$key] = @($had) + $done } finally { [Threading.Monitor]::Exit($store.SyncRoot) }
            throw $failed
        }
    }
    if ($store.Data) { [Threading.Monitor]::Enter($store.SyncRoot); try { $store.Data.Remove($key) } finally { [Threading.Monitor]::Exit($store.SyncRoot) } }
}

function Send-TdNotification {
    <# Throws on failure so the queue tries again. #>
    param([Parameter(Mandatory)]$Item)
    $Item = $Item | ConvertTo-Json -Depth 8 | ConvertFrom-Json -DateKind String             # Functions hands over tables. This makes them the objects used everywhere else
    if ($Item.Type -eq 'daily') { return Send-TdDailyReport -Item $Item }             # its own road, in Touchdown.Report.ps1
    $test = $Item.Type -eq 'test'; if ($test) { $script:HookCache = $null }          # sent by Add-TouchdownAlerts.ps1 right after it saved the channel
    # An admin wants a past alert once more, for one run and one place. Only they can queue this, never a computer. See Send-TdAlertAgain.
    $again = Get-TdProp $Item 'Again'
    if ($again) {
        $script:HookCache = $null
        if ($Item.Type -notin 'started', 'completed') { Write-Warning "Only started and completed can be sent again, not '$($Item.Type)'. Nothing was sent."; return $false }
        if (-not (Get-TdProp $Item 'Webhook')) { Write-Warning 'Sending again needs the name of an alert place. Nothing was sent.'; return $false }
    }
    if (-not (Get-TdProp $Item 'Webhook')) {
        # The list of places could not be read when the report arrived. Find out now who wants this, and queue one for each.
        Split-TdNotification $Item; return $false
    }
    $hook = Find-TdPlace $Item
    if (-not $hook) { Write-Warning "The alert place '$($Item.Webhook)' no longer exists. The alert was not sent."; return $false }
    $ask = if ($again) { $again } elseif ($Item.Type -eq 'quiet' -and -not (Get-TdProp $Item 'Run')) { $Item }          # the relay's watch may only say which run it is about
    if ($ask) {
        $device = [string](Get-TdProp $ask 'DeviceId'); $id = [string](Get-TdProp $ask 'RunId')
        $run = if ($device -and $id) { Get-TdRun $device $id }
        if (-not $run) { Write-Warning "Run '$id' of computer '$device' was not found. Nothing was sent."; return $false }
        $run = $run | ConvertTo-Json -Depth 4 | ConvertFrom-Json -DateKind String          # times as text, the same as in a queued message
        # "Started" went out when Touchdown landed on the computer, or at the desktop when it was installed later than that. See Get-TdMessageType.
        $times, $mark = if ($Item.Type -eq 'quiet') { @(), 'None' } elseif ($Item.Type -eq 'started') { ('SetupUtc', 'SignedInUtc', 'StartedUtc'), 'StartSeq' } else { ('FinishedUtc', 'LastSeenUtc'), 'DoneSeq' }
        $time = $times | ForEach-Object { Get-TdProp $run $_ } | Where-Object { $_ } | Select-Object -First 1; if (-not $time) { $time = [string](Get-TdProp $Item 'TimeUtc') }; if (-not $time) { $time = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') }
        $seq = [int](Get-TdProp $run $mark); if (-not $seq) { $seq = [int]::MaxValue }      # runs from before these marks show the checks as they are now
        $Item | Add-Member -Force -NotePropertyMembers @{ Run = $run; Detail = ''; TimeUtc = $time; Info = (New-TdMessageInfo -Run $run -Type $Item.Type -Seq $seq) }
    }
    $m = if ($test) { New-TdTestMessage $hook } else { Get-TdMessage -Run $Item.Run -Type $Item.Type -Detail ([string](Get-TdProp $Item 'Detail')) -TimeUtc $Item.TimeUtc -Info (Get-TdProp $Item 'Info') -Wording (Get-TdWording $Item.Type) -Details ((Get-TdProp $hook 'details') -ne $false) -PersonDiffers ((Get-TdProp $Item 'PersonDiffers') -eq $true) }
    if ($again) { $m.Note = 'Sent again by an admin.' }          # so nobody takes it for something new
    $hide = @(Get-TdProp $hook 'hide' | Where-Object { $_ }); if ($hide.Count -and -not $test) { $m = Hide-TdGroup $m $hide }
    $b = switch ($hook.kind) { 'slack' { ConvertTo-TdSlackBody $m } 'email' { ConvertTo-TdEmailBody $m @($hook.to) } default { ConvertTo-TdTeamsBody $m @(Get-TdProp $hook 'mention') } }
    # Email leaves from one mailbox, with the relay's own identity. Exchange decides which mailbox that may be. See Azure\Set-TouchdownMailbox.ps1.
    $where = if ($hook.kind -eq 'email') { @{ Uri = "https://graph.microsoft.com/v1.0/users/$([uri]::EscapeDataString($hook.from))/sendMail"; Headers = @{ Authorization = 'Bearer ' + (Get-TdToken 'https://graph.microsoft.com') } } }
        else {
            # The link of a place from alerts.json is read now, so it is always the newest one. One from the list from before has it in the list.
            # For both, the same rules count as when a link is saved, and an answer that points somewhere else is never followed.
            $id = [string](Get-TdProp $hook 'id'); $link = if ($id) { Get-TdLink $id } else { [string](Get-TdProp $hook 'url') }
            $why = if ($link) { Get-TdLinkProblem $hook.kind $link } else { 'It has no link. Paste a new one on the Alerts tab.' }
            if ($why) {
                Write-Error -ErrorAction Continue "The alert was not sent to '$($hook.name)'$(if ($id) { " ($id)" }). $why"
                if (-not $test) { Add-TdHealth -DroppedAlert -Now }; return $false          # counted, so the live view can say it
            }
            @{ Uri = $link; MaximumRedirection = 0 }
        }
    try {
        [void](Invoke-WebRequest -Method Post @where -Body ([Text.Encoding]::UTF8.GetBytes(($b | ConvertTo-Json -Depth 20 -Compress))) -ContentType 'application/json; charset=utf-8' -TimeoutSec 20)
    } catch {
        # The raw error can contain the webhook address, so it is not logged.
        $back = if ($_.Exception.PSObject.Properties['Response']) { $_.Exception.Response }; $code = if ($back) { [int]$back.StatusCode } else { 0 }
        if ($code -eq 429 -and -not $test) {
            # Too many messages at once. That is not a failure: wait as long as it asks, and only give up when the queue could not keep it that long.
            $wait = Get-TdWaitSeconds $back; $since = ConvertTo-TdUtc (Get-TdProp $Item 'WaitingSinceUtc'); if (-not $since) { $since = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') }
            if ([DateTimeOffset]::UtcNow.AddSeconds($wait) -le ([DateTimeOffset]$since).AddHours($script:MaxWaitHours)) {
                $late = $Item | Select-Object * -ExcludeProperty $(if ($ask) { 'Run', 'Info', 'WaitingSinceUtc' } else { 'WaitingSinceUtc' }); $late | Add-Member -NotePropertyName WaitingSinceUtc -NotePropertyValue $since
                Add-TdLateAlert $late $wait
                Write-Warning "'$($hook.name)' is busy and asks to wait $wait s. The alert is sent after that."; return $false
            }
        }
        throw "Sending to the alert place '$($hook.name)' failed ($(if ($code) { "HTTP $code" } else { 'no answer' })).$(if ($hook.kind -eq 'email' -and $code -in 403, 404) { ' Run Set-TouchdownMailbox.ps1 again. A new permission can take 2 hours to start working.' })"
    }
    $true
}
