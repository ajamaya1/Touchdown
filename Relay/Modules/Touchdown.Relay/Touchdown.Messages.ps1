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
# What people call each alert. The titles start with it, and the daily summary, Live and the numbers use the same words. To rename one, change it here: the tests then name the pages that have a copy (ALERTS on the Settings page, td.js and Page\index.html for Live).
$script:TypeNames = [ordered]@{ started = 'Autopilot enrollment started'; provisioned = 'Pre-provisioning completed'; continued = 'Setup resumed'; completed = 'Ready to work'; overdue = 'Running late'; failed = 'Setup failed'; quiet = 'No contact'; accepted = 'Policy accepted'; declined = 'Policy declined'; daily = 'Daily summary' }
$script:PreFailedName = 'Pre-provisioning failed'          # the title of "failed" when Windows says so
$script:TroubleName = 'Finished with problems'          # the title of "completed" when something is still wrong. See Test-TdFinishTrouble
$script:AnswerWaitSeconds = 600               # how long "Policy accepted" waits for "Ready to work" at a place that gets both. See Add-TdAlert
$script:MailStart = 'This is an automatic message from Touchdown about the setup of one computer. What happened, how it went, and what to do next if something is needed, is in the lines below.'
$script:MaxSilentMinutes = 40                 # longer without any line, and the computer was off or asleep. A computer that is on says something every 30 minutes at least. See Test-TdLogRoom on the computer
$script:MaxEarlyMinutes = 240                 # how long before Touchdown pre-provisioning can have begun. The setup screen gives up long before that
$script:LateMinutes = 10                      # an alert that had to wait longer than this says when it happened. See Add-TdLateLine
$script:MaxWaitHours = 144                    # how long an alert may wait because Teams or Slack is busy. A queue keeps a message for at most 7 days
# What some common codes mean, and what to try.
$script:ErrorHelp = @{
    '1602'       = 'the install was cancelled', 'Start the install again and leave its window open.'
    '1603'       = 'the installer ran into a problem', 'Restart the computer. If it fails again, look at the app''s install log.'
    '1618'       = 'another install was already running', 'Wait a few minutes. Intune tries again by itself.'
    '1619'       = 'the installer file could not be opened', 'Check the app''s files in Intune and upload them again.'
    '1625'       = 'a company rule blocks this install', 'Check the rules that limit installs on this computer.'
    '1638'       = 'another version is already installed', 'Remove the other version, or allow an update in Intune.'
    '0x80070643' = 'the installer ran into a problem', 'Restart the computer. If it fails again, look at the app''s install log.'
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
       "Failed" also goes out when Windows itself says that pre-provisioning failed.
       ReadySeq: after "Finished with problems", the event that made everything right. Then "Ready to work" goes out once. That can be the answer to the policy itself, and then one event has two alerts. See Update-TdFinish. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)]$Event)
    if ($Event.Seq -eq $Run.StartSeq) { return 'started' }
    if ($Event.Seq -eq $Run.DoneSeq) { return 'completed' }
    if ($Run.DoneSeq -and $Event.Seq -eq (Get-TdProp $Run 'ReadySeq')) { 'completed' }
    if ($Event.Seq -eq (Get-TdProp $Run 'ProvisionedSeq')) { return 'provisioned' }
    if ($Event.Seq -eq (Get-TdProp $Run 'ContinuedSeq')) { return 'continued' }
    if ($Event.Seq -eq (Get-TdProp $Run 'PreFailedSeq')) { return 'failed' }
    if ($Event.Type -in $script:MessageTypes -and $Event.Type -notin 'started', 'provisioned', 'continued', 'completed', 'quiet') { $Event.Type }          # quiet comes from the relay's own watch, never from a computer
}

function Add-TdTry {
    <# Counts one more failed try of a setup, kept on the run in Tries as "pre:1:12,own:1:40": which kind, which try, and the number of its event. Pre is a red screen of Windows, own is Touchdown that gave up.
       On the run and not in the log, because a long log loses its old lines. Only the newest 20 stay. #>
    param([string]$Tries, [Parameter(Mandatory)][ValidateSet('pre', 'own')][string]$Kind, [Parameter(Mandatory)][int]$Seq)
    $all = @($Tries -split ',' | Where-Object { $_ }); $last = $all | Where-Object { $_ -like "${Kind}:*" } | Select-Object -Last 1
    @(@($all) + "${Kind}:$(1 + [int]$(if ($last) { ($last -split ':')[1] })):$Seq" | Select-Object -Last 20) -join ','
}

function Get-TdTry {
    <# Which try the newest failure up to this event was. 0 when nothing is known, and then the alert says nothing about it. #>
    param([string]$Tries, [int]$Seq = [int]::MaxValue)
    $hit = $Tries -split ',' | Where-Object { $_ -and [int]($_ -split ':')[2] -le $Seq } | Select-Object -Last 1
    if ($hit) { [int]($hit -split ':')[1] } else { 0 }
}

$script:PreTimes = 'start', 'done', 'failed', 'reseal', 'back', 'boot', 'round'
function Read-TdPre {
    <# What Windows said about pre-provisioning, kept on the run in PreJson: by ('windows' once it said anything), start, done, failed with why, reseal, back (the first start after Reseal), and round (when a second pre-provisioning began).
       All times are from the computer's own clock. Shift: how many seconds that clock was behind the relay's. Jump: how far it was moved the last time. See Move-TdPreClock. One wrong value and the whole part starts again. #>
    param($Run)
    $pre = @{ by = ''; start = ''; done = ''; failed = ''; why = ''; reseal = ''; back = ''; boot = ''; round = ''; shift = ''; jump = '' }; $json = [string](Get-TdProp $Run 'PreJson')
    if (-not $json) { return $pre }
    $good = $pre.Clone()
    try {
        $j = $json | ConvertFrom-Json -DateKind String; if ($j -isnot [Management.Automation.PSCustomObject]) { throw [FormatException]::new() }
        foreach ($p in $j.PSObject.Properties) {
            $v = [string]$p.Value; if ($v -and (($p.Name -in $script:PreTimes -and -not (ConvertTo-TdUtc $v)) -or ($p.Name -in 'shift', 'jump' -and $v -notmatch '\A-?\d{1,12}\z'))) { throw [FormatException]::new() }
            $good[$p.Name] = $v
        }
        $good
    } catch { Write-Warning 'What Windows said about pre-provisioning could not be read from a run. That part starts again.' -WarningAction Continue; $pre }
}

function Move-TdPreTime {
    <# A time that many seconds later. Unchanged when that cannot be written down. #>
    param([string]$TimeUtc, [double]$Seconds)
    if (-not $TimeUtc) { return '' }
    try { ([DateTimeOffset]$TimeUtc).AddSeconds($Seconds).UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ') } catch { $TimeUtc }
}

function Move-TdPreClock {
    <# The clock of a new computer can be hours wrong until it is online, and then it is set right in the middle of pre-provisioning. Times from before and after that cannot be compared.
       So when it moved by more than two minutes against the relay's clock, the times kept so far move along. Changes Pre, and gives back how many seconds that was. #>
    param([Parameter(Mandatory)][hashtable]$Pre, [Parameter(Mandatory)][double]$Shift)
    $by = if ($Pre.shift) { [double]$Pre.shift - $Shift } else { 0 }; if ($Pre.shift -and [Math]::Abs($by) -le 120) { return 0 }
    $Pre.shift = [string][long]$Shift; if (-not $by) { return 0 }
    foreach ($k in $script:PreTimes) { $Pre[$k] = Move-TdPreTime $Pre[$k] $by }; $Pre.jump = [string][long]$by; $by
}

function Get-TdPreWhy {
    <# Why pre-provisioning failed, out of the line from the computer. #>
    param([string]$Text)
    if ((Remove-TdLogSource $Text) -cmatch '\(red screen\): (.+?)\.?\z') { Limit-TdText $Matches[1] 200 } else { '' }
}

function ConvertTo-TdPreText {
    <# The same reason the way an alert says it: "device setup failed at the apps, after 7 min 56 s" is "Device setup stopped at the apps, after 8 min". Words of Windows itself stay as they are. #>
    param([string]$Why)
    $t = [regex]::Replace($Why, '\bafter (\d+) min (\d+) s\b', { param($m) $s = 60 * [int]$m.Groups[1].Value + [int]$m.Groups[2].Value; if ($s -lt 60) { 'right away' } else { "after $([Math]::Round($s / 60, [MidpointRounding]::AwayFromZero)) min" } })
    $t = $t -creplace '^([a-z][a-z ]*?) failed(?= at | \(error |,|\z)', '$1 stopped'
    if ($t -cmatch '^[a-z]') { $t.Substring(0, 1).ToUpperInvariant() + $t.Substring(1) } else { $t }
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
    # Started again after the green screen: a new pre-provisioning, which counts from there. What belongs to the one before, and comes late or again, is older than that.
    if ($Event.ItemId -eq 'win:pre:started' -and $Pre.done -and (& $gap $Pre.done $t) -gt 0) { foreach ($k in @($Pre.Keys)) { if ($k -notin 'shift', 'jump') { $Pre[$k] = '' } }; $Pre.start = $Pre.round = $t; $Pre.by = 'windows'; return }
    if ($Pre.round -and $Event.ItemId -like 'win:pre:*' -and (& $gap $Pre.round $t) -lt 0) { return }
    switch ($Event.ItemId) {
        'win:pre:again'    { if (-not $Pre.failed -or (& $gap $Pre.failed $t) -lt 0) { return }; $Pre.failed = '' }          # a part of the setup screen began again after the red screen. The time still counts from the first start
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

function Test-TdPlaceWants {
    <# The same for one alert. "Finished with problems" goes to every place that gets "Ready to work", and also to a place that gets only problems. So does the "Ready to work" after it, so that place hears that it is solved.
       Trouble: it is one of those two. See Invoke-TdIngest. #>
    param([Parameter(Mandatory)]$Hook, [Parameter(Mandatory)][string]$Type, [bool]$Trouble)
    (Test-TdHookWants $Hook $Type) -or ($Trouble -and $Type -eq 'completed' -and (Test-TdHookWants $Hook 'failed'))
}

# ---------------------------------------------------------------- the facts, from the run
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
    if ($json) { try { foreach ($p in ($json | ConvertFrom-Json).PSObject.Properties) { $out[$p.Name] = [string]$p.Value } } catch { Write-TdDamaged $Run 'SecurityJson'; $json = ''; $out.Clear() } }
    if (-not $json -and $Run) {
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
    $checks = @($Run.ChecksJson | ConvertFrom-Json -DateKind String); $own = @{}; $end = 0; $late = @{}; $said = @{}; $seen = @{}; $tries = @{}; $bad = [ordered]@{}; $busy = @{}; $scripts = [ordered]@{}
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
        if ($l.type -eq 'completed') { $end = [int]$l.seq }
        if ($l.type -ne 'info') { continue }
        if ($d -cmatch '^(.+?) (?:was skipped \(state -?\d+\)|does not apply to this computer, so it was skipped)') { $bad.Remove($Matches[1]); $busy[$Matches[1]] = $false; continue }          # Intune does not want it here any more, so its failure is over
        if ($d -like 'Health: *' -or (Test-TdOwnTrouble $d)) { continue }
        # Each script counts once, by its last result. "Started" can arrive after the result, so it never replaces one.
        if ($d -cmatch "^Script '(.+)' (?:finished: (.+)|ended with code (-?\d+)|started)\.$") {
            $n = $Matches[1]
            if ($Matches[2] -or $Matches[3]) { $scripts[$n] = if ($Matches[2] -eq 'Success' -or $Matches[3] -eq '0') { 'ok' } else { 'failed' } } elseif (-not $scripts.Contains($n)) { $scripts[$n] = 'running' }
        }
        elseif ($d -match '^(.+?) (?:version (\S+) is on the computer|are on the computer, version (\S+))\.$') { $app = $Matches[1]; $seen[$app] = if ($Matches[2]) { $Matches[2] } else { $Matches[3] }; if ($end) { $late[(Get-TdBareName $app)] = $true } }
        elseif ($d -cmatch '^(?!Intune |Windows |Setup screen)(.+?) (is installing\.$|finished installing|is installed and needs a restart|was found on the computer|FAILED to |took too long to install|installer ended with code )') {
            $app = $Matches[1]; $what = $Matches[2]
            # Intune can say "is installing" twice for one install: at the start, and again after the download. A new try only begins when the one before has ended.
            if ($what -eq 'is installing.') { if (-not $busy[$app]) { $tries[$app] = 1 + [int]$tries[$app]; $busy[$app] = $true }; continue }
            $busy[$app] = $false
            if ($what -in 'finished installing', 'is installed and needs a restart', 'was found on the computer') { $bad.Remove($app); if (-not $seen[$app]) { $seen[$app] = '' }; if ($end) { $late[(Get-TdBareName $app)] = $true } }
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
    # Until the window closes, the computer stops checking when all required items are done. An app that came after that is there, unless its check wanted more than the install.
    if ($Type -eq 'completed') {
        $broken = @($bad.Keys | ForEach-Object { Get-TdBareName $_ })
        foreach ($c in $checks) { $b = Get-TdBareName $c.name; if ($c.status -ne 'ok' -and $late[$b] -and $b -notin $broken -and "$($said[$c.id])" -match '^(Not installed\b.*)?\z' -and (Get-TdItemGroup $c) -eq 'app') { $c.status = 'ok' } }
    }
    $try = if ($Type -eq 'failed') { Get-TdTry (Get-TdProp $Run 'Tries') $Seq } else { 0 }          # which try of this setup failed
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
        try      = $try
        policy   = $Policy
        recordId = $RecordId
        mustAnswer = $Type -eq 'completed' -and (Get-TdProp $Run 'Decision') -ne 'accepted' -and -not (Get-TdProp $Run 'AcceptedUtc') -and (Test-TdMustAccept)          # not accepted, and the checklist says that it has to be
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

function New-TdLine {
    <# One "Label: value" line of an alert. Key: the name a place can hide it by, and "attention" always stays. Wrong: it says that something is not right, so it goes before the others. #>
    param([Parameter(Mandatory)][string]$Key, [Parameter(Mandatory)][string]$Label, $Text, [bool]$Wrong)
    if (-not $Text) { return }
    $r = [ordered]@{}; Add-TdRow $r $Label $Text; [pscustomobject]@{ Title = ''; Key = $Key; Rows = $r; More = 0; Wrong = $Wrong }
}

function Test-TdSafetyOff {
    <# True when this word says that TPM, Secure Boot or BitLocker does not protect the computer. Encrypting now is fine, and so is a protection that is not on yet, because Windows turns that on by itself. The alert still shows both. A word nobody knows says nothing. #>
    param([string]$Value)
    $Value -in 'off', 'not ready', 'not found', 'not encrypted yet', 'paused'
}

function Test-TdFinishTrouble {
    <# True when a setup ended with something still wrong, so it is not "Ready to work": an item on the checklist is not done (also an optional one), an app did not install, a script failed,
       TPM, Secure Boot or BitLocker is off, or the policy has to be answered and is not accepted. What nobody knows is not a problem.
       Asked by Update-TdFinish, which keeps the answer on the run. The alert, the live view, the daily summary and the numbers go by that. It never depends on what a place may see. #>
    param([Parameter(Mandatory)]$Info)
    if (@(Get-TdProp $Info 'checks' | Where-Object { $_ -and $_.status -ne 'ok' }).Count -or @(Get-TdOpenProblem $Info).Count) { return $true }
    if ([int](Get-TdProp (Get-TdProp $Info 'scripts') 'failed')) { return $true }
    foreach ($k in 'TPM', 'Secure Boot', 'BitLocker') { if (Test-TdSafetyOff (Get-TdProp (Get-TdProp $Info 'security') $k)) { return $true } }
    (Get-TdProp $Info 'mustAnswer') -eq $true
}

function Update-TdFinish {
    <# Puts on the run how it finished, for the live view, the daily summary, the numbers and the alerts. Finish: '' not finished, 'ready', or 'problems'.
       Decided once, in the report with "done". After that only 'problems' can still become 'ready', so there are never more than two alerts.
       ReadySeq: the event that "Ready to work" belongs to, 0 when it has not gone out. DoneSeq is the same for the alert at the finish. A run that finished before this was kept has no word and is never told again.
       A problem here may not hold back a report. Then the word stays as it was. #>
    param([Parameter(Mandatory)]$Run, $Previous, [object[]]$New)
    $done = [int]$Run.DoneSeq; $ready = Get-TdProp $Previous 'ReadySeq'; $word = [string](Get-TdProp $Previous 'Finish')
    $ready = if ($null -ne $ready) { [int]$ready } elseif ([int](Get-TdProp $Previous 'DoneSeq')) { $done } else { 0 }
    if ($New.Count -and -not $ready) {
        try {
            $atEnd = [bool]@($New | Where-Object { $_.Seq -eq $done }).Count
            if (-not $done -or $word -ne 'ready' -or $atEnd) { $word = if (-not $done -and -not (Test-TdRunDone $Run)) { '' } elseif (Test-TdFinishTrouble (New-TdMessageInfo -Run $Run -Type completed)) { 'problems' } else { 'ready' } }
            if ($done -and $word -eq 'ready') {
                # At the finish, or later with the answer to the policy, or else an event that has no alert of its own.
                $yes = $New | Where-Object { $_.Type -eq 'accepted' } | Select-Object -Last 1; $any = $New | Where-Object { $_.Type -notin $script:MessageTypes } | Select-Object -Last 1
                $ready = if ($atEnd) { $done } elseif ($yes) { [int]$yes.Seq } elseif ($any) { [int]$any.Seq } else { 0 }
            }
        } catch { Write-Warning "Could not see how run $($Run.RowKey) finished: $($_.Exception.Message)" -WarningAction Continue }
    }
    $Run | Add-Member -Force -NotePropertyMembers ([ordered]@{ Finish = $word; ReadySeq = $ready })
}

function New-TdShortGroup {
    <# How each part went, in one line each, with how many went well and the names of what did not. The lines with something wrong come first and cannot be hidden.
       Safe: the word on TPM, Secure Boot and BitLocker. Brief: another line names the apps and steps already, so only the count is here, and only what is not complete. #>
    param([object[]]$Apps, [object[]]$Steps, [object[]]$Tools, [object[]]$Wrong, [int]$More, $Scripts, [Collections.IDictionary]$Safe, [switch]$Brief)
    $wrongIn = { param($Group) @($Wrong | Where-Object { $_ -and $_.Group -eq $Group }) }
    $part = { param($Key, $Label, $Text, $Bad) New-TdLine $(if ($Bad) { 'attention' } else { $Key }) $Label $Text ([bool]$Bad) }
    $count = { param($Key, $Label, $Entry, $Bad, $Extra, $Word)
        $Bad = @($Bad | Where-Object { $_ }); $list = @($Entry | Where-Object { $_ }); $good = @($list | Where-Object { $_.Done }).Count + $Extra; $all = $list.Count + $Extra + $Bad.Count; if (-not $all -or ($Brief -and $good -eq $all)) { return }
        $failed = @($Bad | Where-Object { $_.Problem } | ForEach-Object { $_.Name }); $open = @($Bad | Where-Object { -not $_.Problem } | ForEach-Object { $_.Name }) + @($list | Where-Object { -not $_.Done } | ForEach-Object { $_.Name })
        & $part $Key $Label (@("$good of $all $Word", $(if (-not $Brief -and $failed.Count) { "$(Join-TdName $failed) failed" }), $(if (-not $Brief -and $open.Count) { "$(Join-TdName $open) still open" }) | Where-Object { $_ }) -join ', ') $Bad.Count
    }
    $lines = @(
        & $count applications 'Apps' $Apps (& $wrongIn app) $More 'installed'
        if (-not $Brief) { & $count afterSignIn 'After sign-in' $Steps (& $wrongIn person) 0 'done' }
        if ($Scripts) {
            $bad = @($Scripts.names | Where-Object status -eq 'failed' | ForEach-Object { $_.name }); $busy = @($Scripts.names | Where-Object status -eq 'running' | ForEach-Object { $_.name })
            $names = if ([int]$Scripts.failed -gt $bad.Count -and $bad.Count -ge 2) { "$($bad[0]), $($bad[1]) and $([int]$Scripts.failed - 2) more" } else { Join-TdName $bad }
            & $part scripts 'Scripts' "$($Scripts.ok) of $($Scripts.total)$(if ($names) { ", $names failed" })$(if ($busy.Count) { ", $(Join-TdName $busy) still running" })" $Scripts.failed
        }
        # First what is wrong, then what is on, then what finishes by itself.
        $list = { param($n) if ($n.Count -gt 1) { "$($n[0..($n.Count - 2)] -join ', ') and $($n[-1])" } else { "$n" } }
        $wrongTools = @(& $wrongIn security); $goodTools = @($Tools | Where-Object { $_ -and $_.Done } | ForEach-Object { $_.Name }); $openTools = @($Tools | Where-Object { $_ -and -not $_.Done } | ForEach-Object { $_.Name })
        $on = @(); $soon = @(); $off = @(); foreach ($k in $Safe.Keys) { switch -CaseSensitive ([string]$Safe[$k]) { 'on' { $on += $k } 'encrypting now' { $soon += "$k encrypting" } 'not on yet' { $soon += "$k $_" } default { $off += "$k $_" } } }
        & $part security 'Security' (@($(foreach ($x in $wrongTools) { "$($x.Name) $(if ($x.Problem) { 'failed' } else { 'not in place yet' })" }), $off, $(if ($on.Count) { "$(& $list $on) on" }), $(if ($goodTools.Count) { "$(Join-TdName $goodTools) in place" }), $soon, $(if ($openTools.Count) { "$(Join-TdName $openTools) not in place yet" }) | ForEach-Object { $_ } | Where-Object { $_ }) -join ', ') ($wrongTools.Count + $off.Count)
    )
    $lines | Where-Object { $_.Wrong }; $lines | Where-Object { -not $_.Wrong }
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

function Get-TdWhyText {
    <# "Google Chrome did not install (error 1603), 3 tries". What the code means is there only when it says more than that. #>
    param([Parameter(Mandatory)]$Wrong)
    $p = $Wrong.Problem; $why = (Get-TdProblemText $p) -replace '^(the install did not work|the installer ran into a problem)(?= \(|\z)'
    if ($why -and -not $why.StartsWith(' ')) { $why = ": $why" }
    "$($Wrong.Name) did not install$why$(if ([int]$p.tries -gt 1) { ", $($p.tries) tries" })"
}

function Get-TdMessage {
    <# The words, the same for every kind of channel. Details $false leaves out the technical parts, for example for HR.
       Every alert has the same short layout: a title that says what happened to which computer, the person when somebody signed in, a line with the model, serial number and group tag,
       then one "Label: value" line for each thing that helps somebody act, and links at the end. Those lines are in Groups: a group has no title, and its Key is the name a place can hide it by.
       A line that must always stay has the key "attention". No marks or emoji: the words and the color of the title say how it went.
       PersonDiffers: the relay saw that the name is not the primary user in Intune.
       Trouble: what was decided at the finish, so the title never changes afterwards. Without it, it is worked out from the facts. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][string]$Type, [string]$Detail, [Parameter(Mandatory)][string]$TimeUtc, $Info, $Wording, [bool]$Details = $true, [string]$LiveUrl = (Get-TdSetting TOUCHDOWN_LIVE_URL ''), [bool]$PersonDiffers, $Trouble)
    if (-not $Info) { $Info = New-TdMessageInfo -Run $Run -Type $Type }
    $rough = $Type -eq 'completed' -and $(if ($null -ne $Trouble) { [bool]$Trouble } else { Test-TdFinishTrouble $Info }); if ($rough) { $Wording = $null }          # the owner's own words for a finished computer say that it is ready
    $aj = Get-TdProp $Run 'AboutJson'; $a = if ($aj) { $aj | ConvertFrom-Json -DateKind String }
    $get = { param($n) [string](Get-TdProp $a $n) }; $short = { param($t) Get-TdLocalTime $t 'MMM d, h:mm tt' }
    $clock = { param($t, $Near) if ((Get-TdLocalTime $t 'yyyyMMdd') -eq (Get-TdLocalTime $Near 'yyyyMMdd')) { Get-TdLocalTime $t 'h:mm tt' } else { & $short $t } }          # the date only when it is another day
    # The person can close the window hours after everything was done, and that is when this message goes out.
    $when = if ($Type -eq 'completed' -and (Get-TdProp $Run 'FinishedUtc')) { [string]$Run.FinishedUtc } else { $TimeUtc }
    $email = & $get 'email'; if (-not $email -and "$($Run.User)" -match '^[^@\s]+@[^@\s]+$') { $email = $Run.User }
    $known = [bool]($Run.User -or $email); $user = if ($Run.User) { $Run.User } elseif ($email) { $email } else { 'Nobody signed in yet' }
    $person = if ($email -and $email -ne $user) { "$user, $email" } else { $user }
    $model = Get-TdModelName (& $get 'manufacturer') (& $get 'model'); $kind = & $get 'deviceType'
    $build = if (& $get 'build') { & $get 'build' } else { [string](Get-TdProp $Run 'OsBuild') }
    $windows = (@((& $get 'windows'), $(if ($build) { "build $build" })) | Where-Object { $_ }) -join ', '
    $checks = @($Info.checks | Where-Object { $_ }); $openNames = @($checks | Where-Object { $_.required -and $_.status -ne 'ok' } | ForEach-Object { $_.name })
    $wasOff = $Type -eq 'provisioned' -and (Get-TdProp $Run 'Late')          # off for a while just before it was done. See Step-TdProvisioned
    $signed = [string](Get-TdProp $Run 'SignedInUtc'); $away = [int](Get-TdProp $Run 'AwayMinutes'); $took = Get-TdSpan $Run.StartedUtc $when $(if ($wasOff -or $Type -notin 'started', 'provisioned') { $away })
    $red = if ($Type -eq 'failed') { ConvertTo-TdPreText ([string](Get-TdProp $Run 'PreFailed')) }          # Windows says that pre-provisioning failed, and why. Only on the alert of that very line
    $stuck = $Type -in 'overdue', 'failed'; $full = $Type -in 'provisioned', 'completed', 'overdue', 'failed', 'quiet'; $ahead = $Type -eq 'provisioned'; $p = $Info.policy

    # Apps that did not install, the newest first.
    $problems = @(); if ($Details) { $problems = @(Get-TdOpenProblem $Info); [array]::Reverse($problems) }
    $value = @{
        user = $user; email = $email; device = $Run.DeviceName; time = Get-TdLocalTime $when; duration = $took
        deviceType = $kind; model = $model; serial = $Run.Serial; windows = $windows; error = $(if ($problems.Count) { Get-TdProblemText $problems[0] } elseif ($red) { $red } else { $Detail })
        apps = @($checks | ForEach-Object { $_.name }) -join ', '; waiting = $openNames -join ', '
        policy = $(if ($p) { $p.name } else { 'the policy' }); reason = $(if ($p -and $p.reason) { $p.reason } else { 'none given' })
    }
    if (-not $Details) { foreach ($k in 'deviceType', 'model', 'serial', 'windows', 'error', 'reason') { $value[$k] = '(ask IT)' } }
    # Older versions of Touchdown send a sentence and no policy part. The three ways a computer says that the time was up are said by the title and the duration already.
    $note = if ($Detail -and -not $p -and -not $red -and ($Details -or $Type -eq 'accepted') -and $Detail -notmatch '^Not finished after (the computer was on for )?\d+ (hours?|days?)\.$') { $Detail }

    # Every item goes in one place: with what is wrong, or in its own part.
    $row = { param($Name, $Done = $false) [pscustomobject]@{ Name = $Name; Done = $Done } }
    $bad = { param($Rank, $Name, $Group, $Text, $Problem) [pscustomobject]@{ Rank = $Rank; Name = $Name; Group = $Group; Text = $Text; SignIn = $Text -match 'sign in with your work account|\b(nobody is|not) signed in\b'; Problem = $Problem } }
    $apps = @(); $steps = @(); $tools = @(); $wrong = @(); $matched = @()
    foreach ($c in $checks) {
        $group = Get-TdItemGroup $c; if ($group -eq 'security' -and -not $Details) { $group = 'app' }
        if (($ahead -or $red) -and $group -eq 'person') { continue }          # nobody can have done those yet
        $e = & $row $c.name ($c.status -eq 'ok')
        if (-not $e.Done) {
            $problem = $problems | Where-Object { (Get-TdBareName $_.item) -eq (Get-TdBareName $c.name) } | Select-Object -First 1
            if ($full -and $problem) { $matched += $problem; $wrong += & $bad 1 $c.name $group '' $problem; continue }
            if ($full -and ($c.status -eq 'late' -or $rough -or ($c.required -and $stuck))) {
                # What the check itself says, like "Installed but not running." Only when it says more than that it is open.
                $is = if ($Details) { ([string](Get-TdProp $c 'detail')).Trim().TrimEnd('.') -replace "^$([regex]::Escape($c.name)) (is )?" }; if ($is -match '^Not (installed|done|in place|open|set|there) yet$') { $is = '' }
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
        foreach ($k in 'TPM', 'Secure Boot', 'BitLocker') {
            $v = [string](Get-TdProp (Get-TdProp $Info 'security') $k); if ($Type -eq 'completed' -and $v -notin 'on', 'encrypting now', 'not on yet' -and -not (Test-TdSafetyOff $v)) { continue }          # not sure, so nothing is said
            Add-TdRow $safe $k $v
        }
    }
    $wrong = @($wrong | Sort-Object Rank -Stable); $main = $wrong | Select-Object -First 1
    $answer = [string](Get-TdProp $Run 'Decision'); if (-not $answer -and (Get-TdProp $Run 'AcceptedUtc')) { $answer = 'accepted' }      # runs from before declining

    $normal = "$(if ($red) { $script:PreFailedName } elseif ($rough) { $script:TroubleName } else { $script:TypeNames[$Type] }): $($Run.DeviceName)"; $own = ([string](Get-TdProp $Wording 'Title')).Trim()
    $title = (ConvertTo-TdFilled $(if ($own) { $own } else { $normal }) $value 150) -replace '\n', ' '
    $device = if (-not (Test-TdNamesDevice $title $Run.DeviceName)) { $Run.DeviceName }          # the owner's own title can leave the computer out
    $which = if ($Details) { @($(if ($model) { $model } else { $kind }), $(if ($Run.Serial) { "serial $($Run.Serial)" }), (Get-TdMessageTag $Run $a) | Where-Object { $_ }) -join ', ' }
    $record = [string]$Info.recordId; if ($Type -eq 'completed' -and $answer -eq 'accepted') { $record = [string](Get-TdProp $Run 'RecordId') }
    $base = $LiveUrl.TrimEnd('/')

    $parts = @{ Apps = $apps; Steps = $steps; Tools = $tools; Wrong = $wrong; More = $more; Scripts = $scripts; Safe = $safe }
    $nobody = if (-not $known) { New-TdLine overview 'Person' $user }
    $differs = if ($PersonDiffers -and $known) { New-TdLine attention 'Check the name' 'Not the primary user in Intune. That is normal on a shared computer.' }
    $groups = @(switch ($Type) {
        'started' {
            $edition = (& $get 'windows') -replace '^Windows (?=\S)', ''
            New-TdLine overview 'Started' (& $short $Run.StartedUtc)
            if ($Details) { New-TdLine computer 'Windows' $(if ($edition -and $build) { "$edition ($build)" } elseif ($build) { "build $build" } else { $edition }) }
            $nobody
        }
        'continued' {
            if ($away) { New-TdLine timing 'Switched off for' (Get-TdSpan ([DateTimeOffset]$TimeUtc).AddMinutes(-$away).ToString('o') $TimeUtc) }
            $nobody
        }
        'provisioned' {
            New-TdLine attention 'Next' $(if (Get-TdProp $Run 'ResealedUtc') { 'Reseal was pressed already. Hand it over.' } elseif ($wasOff) { 'If the green screen is showing, press Reseal. Then hand it over.' } else { 'Press Reseal, then hand it over.' })
            $said = @(New-TdShortGroup @parts); $said | Where-Object Wrong
            New-TdLine timing 'Took' $took
            $said | Where-Object { -not $_.Wrong }
        }
        'completed' {
            $said = @(New-TdShortGroup @parts); $unsigned = (Get-TdProp $Info 'mustAnswer') -eq $true
            if ($unsigned -or ($answer -and $answer -ne 'accepted')) { New-TdLine $(if ($unsigned) { 'attention' } else { 'policy' }) 'Policy' 'Not accepted yet' }
            $said | Where-Object Wrong
            # What would help, in one sentence, for the first thing on this list that is wrong.
            if ($rough) { New-TdLine attention 'Do this' $(
                $off = @($safe.Keys | Where-Object { Test-TdSafetyOff $safe[$_] }); $chip = @($off | Where-Object { $_ -ne 'BitLocker' }); $theirs = @($wrong | Where-Object { -not $_.Problem -and $_.Group -eq 'person' })
                if (-not $Details) { 'Ask IT for the reason.' }
                elseif ($main -and $main.Problem) { $help = $script:ErrorHelp[[string]$main.Problem.code]; if ($help) { $help[1] } else { 'Restart the computer, then check the app in Intune.' } }
                elseif ($theirs.Count) { $x = @($theirs | Where-Object SignIn); $y = @($theirs | Where-Object { -not $_.SignIn }); "Ask the person to $(@($(if ($x.Count) { "sign in to $(Join-TdName @($x.Name))" }), $(if ($y.Count) { "finish $(Join-TdName @($y.Name))" }) | Where-Object { $_ }) -join ' and ')." }
                elseif ($wrong.Count) { 'Restart the computer, then check it in Intune.' }
                elseif ([int](Get-TdProp $scripts 'failed')) { 'Check the script in Intune.' }
                elseif ($chip.Count) { "Turn on $($chip -join ' and ') in the computer's BIOS settings." }
                elseif ($off.Count) { 'Check the disk encryption policy in Intune.' }
                elseif ($unsigned) { 'Talk to the person. The policy comes back at the next sign-in.' }) }
            New-TdLine overview 'Took' "$took, started $(& $clock $Run.StartedUtc $when)"
            $said | Where-Object { -not $_.Wrong }
            if ($answer -eq 'accepted') { $at = [string](Get-TdProp $Run 'AcceptedUtc'); New-TdLine policy 'Policy' "Accepted$(if ($known) { " by $(($user -split '@')[0])" })$(if ($at) { ", $(& $clock $at $when)" })" }
        }
        { $_ -in 'accepted', 'declined' } {
            if ($Type -eq 'accepted') {
                New-TdLine policy 'Policy' $(if ($p) { $p.name })
                New-TdLine policy 'Accepted' (& $short $(if ($p -and $p.decidedUtc) { $p.decidedUtc } else { $TimeUtc }))
            }
            else {
                if ($Details -and $p) { New-TdLine policy 'Reason' $(if ($p.reason) { $p.reason } else { 'None given' }) }          # a reason can be private
                New-TdLine attention 'Do this' 'Talk to the person. The policy comes back at the next sign-in.'
                $n = [Math]::Max([int]$(if ($p) { $p.timesDeclined } else { 0 }), [int](Get-TdProp $Run 'DeclineCount')); if ($n -gt 1) { New-TdLine policy 'Times declined' "$n" }
            }
            $differs
            if (-not $base) { New-TdLine policy 'Record' $record }          # without the pages there is no button for it
            New-TdLine policy 'Note' $note
        }
        'quiet' {
            # The watch can give the last sign of life as the time of this alert. Then the silence is counted until now.
            $seen = [string](Get-TdProp $Run 'LastSeenUtc'); if (-not $seen) { $seen = $TimeUtc }; $until = if ([DateTimeOffset]$TimeUtc -gt [DateTimeOffset]$seen) { $TimeUtc } else { [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') }
            New-TdLine attention 'Last heard' "$(& $clock $seen $until), $(Get-TdSpan $seen $until) ago"
            New-TdLine attention 'Do this' 'Check that it is on and has internet. It reports again by itself.'
            New-TdShortGroup @parts | Where-Object Wrong
        }
        { $_ -in 'overdue', 'failed' } {
            $failed = @($wrong | Where-Object { $_.Problem }); $open = @($wrong | Where-Object { -not $_.Problem -and $_.Group -ne 'security' }); $theirs = @($open | Where-Object { $_.Group -eq 'person' -and $signed })
            $why = if ($red) { if ($Details) { "$red" } } elseif ($failed.Count) { (@($failed | Select-Object -First 3 | ForEach-Object { Get-TdWhyText $_ }) -join '. ') + $(if ($failed.Count -gt 3) { ". And $($failed.Count - 3) more" }) } elseif ($Type -eq 'failed') { if ($note) { $note; $note = '' } else { "Not finished after $took" } }
            New-TdLine attention 'Why' $why
            if ([int](Get-TdProp $Info 'try') -gt 1) { New-TdLine attention 'Try' "$($Info.try)" }
            New-TdLine attention 'Still open' (Join-TdName @($open | ForEach-Object { if ($_.SignIn) { "$($_.Name) sign-in" } elseif ($_.Text) { $t = ($_.Text -split '\. ')[0]; if ($t -cmatch '^[A-Z][a-z]*\b') { $t = $t.Substring(0, 1).ToLowerInvariant() + $t.Substring(1) }; "$($_.Name) ($t)" } else { $_.Name } }))
            # What would help now, in one sentence.
            $names = { param($Entry) Join-TdName @($Entry | ForEach-Object { $_.Name }) }; $help = if ($main -and $main.Problem) { $script:ErrorHelp[[string]$main.Problem.code] }
            $ask = "Ask the person to $(@($(if ($x = @($theirs | Where-Object SignIn)) { "sign in to $(& $names $x)" }), $(if ($x = @($theirs | Where-Object { -not $_.SignIn })) { "finish $(& $names $x)" }) | Where-Object { $_ }) -join ' and ')."
            New-TdLine attention 'Do this' $(
                if (-not $Details) { 'Ask IT for the reason.' }
                elseif ($red) { if ($help) { "$($help[1]) Then start pre-provisioning again." } elseif ($red -match '\bapps?\b') { 'Check the apps in Intune, then start pre-provisioning again.' } else { 'Look at the red screen on the computer. Then start pre-provisioning again.' } }
                elseif ($main -and $main.Problem) { if ($help) { $help[1] } else { 'Restart the computer, then check the app in Intune.' } }
                elseif ($theirs.Count) { "$ask$(if ($theirs.Count -lt $wrong.Count) { ' If the rest does not finish by itself, check it in Intune.' })" }
                elseif ($Type -eq 'overdue') { 'It can still finish by itself. If it does not, check it in Intune.' }
                elseif ($wrong.Count) { 'Restart the computer, then check it in Intune.' }
                else { 'Restart the computer, then open Live to see what is left.' })
            # Of the rest only what is not right. The reason of Windows has the count of apps already.
            $said = @(New-TdShortGroup @parts -Brief)
            $said | Where-Object { $_.Wrong -or $_.Key -eq 'applications' } | Where-Object { -not ($Details -and $red -match '\d+ of \d+ installed' -and $_.Rows.Contains('Apps')) }
            if ($Type -eq 'overdue') { New-TdLine timing 'So far' $took }
            if ($Details) { New-TdLine attention 'Note' $note }
        }
    })

    $links = [ordered]@{}; $rowKey = [string](Get-TdProp $Run 'RowKey'); $id = [guid]::Empty
    if ($base -and $rowKey -and ($Details -or -not $Info.recordId)) { $links['Live'] = "$base/live?run=$([uri]::EscapeDataString($rowKey))" }
    # A run is kept under the number Intune gave the computer. An answer to the policy has nothing to look up there.
    if ($Details -and $Type -notin 'accepted', 'declined' -and [guid]::TryParseExact([string](Get-TdProp $Run 'PartitionKey'), 'D', [ref]$id)) { $links['Intune'] = "https://intune.microsoft.com/#view/Microsoft_Intune_Devices/DeviceSettingsMenuBlade/~/overview/mdmDeviceId/$id" }
    if ($base -and $record) { $links['Record'] = "$base/record/$([uri]::EscapeDataString($record))" }
    [pscustomobject]@{
        Title = $title; Device = [string]$Run.DeviceName; Notice = $(if ($own -match '\{(user|email|reason)\}') { $normal } else { '' })
        Body  = ConvertTo-TdFilled ([string](Get-TdProp $Wording 'Body')) $value
        Lines = @($device, $(if ($known) { $person }), $which | Where-Object { $_ }); Groups = $groups; Log = @(); Note = $(if ($Type -eq 'completed' -and $note) { $note } else { '' }); Links = $links
        Tone  = $(if ($rough) { 'warning' } else { switch ($Type) { { $_ -in 'provisioned', 'completed', 'accepted' } { 'good' } { $_ -in 'started', 'continued' } { 'accent' } 'failed' { 'attention' } default { 'warning' } } })
    }
}

function Test-TdNamesDevice { param([string]$Title, [string]$Device) -not $Device -or $Title -match "(?<![\w-])$([regex]::Escape($Device))(?![\w-])" }

function Get-TdMessageSubject {
    <# The title with the computer's name in it, for the places that show nothing else: an email subject and a phone notification. Anyone can read those, so a title with a person in it is not used there: Notice then has the normal one. #>
    param([Parameter(Mandatory)]$Message, [int]$Max = 200)
    $title = Limit-TdText $(if (Get-TdProp $Message 'Notice') { $Message.Notice } else { $Message.Title }) $Max; $device = Limit-TdText (Get-TdProp $Message 'Device') 64
    # A phone cuts off the end of a long line, so in the standard titles the computer goes first here.
    if ($device -and $title.EndsWith(": $device") -and $title.Substring(0, $title.Length - $device.Length - 2) -cin @(@($script:TypeNames.Values) + $script:PreFailedName + $script:TroubleName)) { return "${device}: $($title.Substring(0, $title.Length - $device.Length - 2))" }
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
        @{ type = 'header'; text = @{ type = 'plain_text'; text = (Limit-TdText $Message.Title 150); emoji = $false } }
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
    <# What Microsoft Graph wants for one email. Text from devices is made safe for HTML.
       It begins with a fixed line, long enough for what a phone shows of an email on its lock screen. Otherwise the person's name would be there. #>
    param([Parameter(Mandatory)]$Message, [Parameter(Mandatory)][string[]]$To)
    $esc = { param($t) [Net.WebUtility]::HtmlEncode([string]$t) }
    $body = Get-TdProp $Message 'Body'; $log = @(Get-TdProp $Message 'Log' | Where-Object { $_ }); $links = Get-TdProp $Message 'Links'; $note = Get-TdProp $Message 'Note'
    # The light colors of LiveView/Shared/td.css, as fixed values, because a mail cannot read that file.
    $color = switch ($Message.Tone) { 'good' { '#17754a' } 'accent' { '#1a5fd0' } 'attention' { '#b3261e' } default { '#855300' } }
    $head = { param($t) "<p style=`"font-size:16px;font-weight:600;margin:16px 0 4px;padding-top:12px;border-top:1px solid #e0e3e7`">$(& $esc $t)</p>" }
    $html = "<div style=`"font:14px/1.45 'Segoe UI',Arial,sans-serif;color:#15181c;max-width:640px`"><p style=`"margin:0 0 12px;font-size:12px;color:#565e67`">$(& $esc $script:MailStart)</p><p style=`"font-size:18px;font-weight:600;color:$color;margin:0 0 4px`">$(& $esc $Message.Title)</p>"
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

function Add-TdAlert {
    <# Queues an alert for one place. "Policy accepted" waits a while at a place that also gets "Ready to work", because that has the answer in it and usually follows within seconds.
       It is queued right away and only hidden, so it cannot get lost. AnswerSeq: the number of that answer, when the other alert can have it too. See Test-TdAnswerTold. #>
    param([Parameter(Mandatory)]$Hook, [Parameter(Mandatory)][hashtable]$Message)
    $m = New-TdPlaceMessage $Hook $Message
    if ($m['AnswerSeq'] -and $m.Type -eq 'accepted' -and (Test-TdHookWants $Hook 'completed') -and 'policy' -notin @(Get-TdProp $Hook 'hide')) { Add-TdLateAlert $m $script:AnswerWaitSeconds; return }
    if (Get-TdProp $Hook 'name') { $m.Remove('AnswerSeq') }          # no name: the list of places could not be read, and Split-TdNotification decides later
    Add-TdQueueMessage -Queue touchdown-notify -Message $m
}

function Add-TdAlertSet {
    <# Queues one alert for each of these places, and gives back the ones that have it. When some fail, only those are tried again: one more message goes in the queue, and Places in it says which.
       When even that cannot be queued, this process remembers under Key who has it, and throws, so it comes again. When it comes again, the ones that have it are skipped.
       When nothing worked it also throws: it then uses up one of the 8 tries, and does not go round forever.
       Keep: remembers who has it also when all went well, because the same event has one more alert that can still fail. #>
    param([object[]]$Hook, [Parameter(Mandatory)][hashtable]$Message, [Parameter(Mandatory)][string]$Key, [switch]$Keep)
    $store = Get-TdStore 'Split'; $had = @(if ($store.Data) { $store.Data[$Key] }); $done = @(); $left = @(); $failed = $null
    foreach ($h in $Hook) {
        $place = Get-TdPlaceKey $h; if ($place -in $had) { continue }
        try { Add-TdAlert $h $Message; $done += $place } catch { $failed = $_; $left += $place }
    }
    $note = { param($Who) [Threading.Monitor]::Enter($store.SyncRoot); try { if (-not $store.Data -or $store.Data.Count -ge 1000) { $store.Data = @{} }; $store.Data[$Key] = $Who } finally { [Threading.Monitor]::Exit($store.SyncRoot) } }
    if ($left.Count) {
        if ($done.Count -and @($left | Where-Object { $_ }).Count) { try { $copy = $Message.Clone(); $copy.Places = $left; Add-TdLateAlert $copy 60; Write-Warning "The alert '$($Message.Type)' could not be queued for: $($left -join ', '). Only those are tried again."; $failed = $null } catch { $failed = $_ } }
        if ($failed) { & $note (@($had) + $done); throw $failed }
    }
    if ($Keep) { & $note (@($had) + $done + @($left)) } elseif ($store.Data) { [Threading.Monitor]::Enter($store.SyncRoot); try { $store.Data.Remove($Key) } finally { [Threading.Monitor]::Exit($store.SyncRoot) } }
    @($had) + $done | Where-Object { $_ }
}

function Test-TdAnswerTold {
    <# True only when "Ready to work" or "Finished with problems" with this very answer in it was queued for this place. In doubt it is false, and then the alert goes out. #>
    param([Parameter(Mandatory)]$Item, [Parameter(Mandatory)]$Hook)
    try {
        $run = Get-TdRun ([string]$Item.Run.PartitionKey) ([string]$Item.Run.RowKey); $json = [string](Get-TdProp $run 'ReadyTo'); if (-not $json) { return $false }
        $told = [string](Get-TdProp $run 'ToldRecord'); if ('policy' -in @(Get-TdProp $Hook 'hide')) { return $false }          # the place hides that line by now
        (Get-TdProp $run 'Decision') -eq 'accepted' -and $told -and $told -ceq [string](Get-TdProp $Item.Info 'recordId') -and (Get-TdPlaceKey $Hook) -cin @($json | ConvertFrom-Json)
    } catch { Write-Warning "Could not see whether 'Ready to work' went out, so 'Policy accepted' is sent. $($_.Exception.Message)"; $false }
}

function New-TdTestMessage {
    param([Parameter(Mandatory)]$Hook)
    $rows = [ordered]@{ 'Alert place' = $Hook.name; Alerts = @($script:TypeNames.Keys | Where-Object { Test-TdHookWants $Hook $_ } | ForEach-Object { $script:TypeNames[$_] }) -join ', ' }
    [pscustomobject]@{ Title = 'Touchdown alerts are working'; Body = 'This is a test. The next alert comes when a computer starts its setup.'; Tone = 'good'; Groups = @([pscustomobject]@{ Title = ''; Key = 'overview'; Rows = $rows }) }
}

function Split-TdNotification {
    <# Queues one message for each place that wants this alert, or only for those in Places. See Add-TdAlertSet. That also holds after Restore-TouchdownQueue.ps1. #>
    param([Parameter(Mandatory)]$Item)
    $key = Get-TdSha256 ($Item | ConvertTo-Json -Depth 8 -Compress); $only = @(Get-TdProp $Item 'Places' | Where-Object { $_ })
    $copy = @{}; foreach ($p in $Item.PSObject.Properties) { if ($p.Name -ne 'Places') { $copy[$p.Name] = $p.Value } }
    $want = @(Get-TdWebhook | Where-Object { (Test-TdPlaceWants $_ $Item.Type ((Get-TdProp $Item 'Trouble') -eq $true -or (Get-TdProp $Item 'Solved') -eq $true)) -and (-not $only.Count -or (Get-TdPlaceKey $_) -in $only) })
    [void](Add-TdAlertSet -Hook $want -Message $copy -Key $key)
}

function Add-TdLateLine {
    <# An alert that had to wait because Teams, Slack or email was down, or because the relay stopped with it, says first when it really happened. Otherwise people read it as something that happens now.
       The computer can be ready by the time that "Finished with problems" gets through. Then the same line says so. When that cannot be looked up, it is left out. #>
    param([Parameter(Mandatory)]$Message, [Parameter(Mandatory)]$Item, [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow)
    $since = ConvertTo-TdUtc (Get-TdProp $Item 'WaitingSinceUtc'); if (-not $since -or ($Now - [DateTimeOffset]$since).TotalMinutes -le $script:LateMinutes) { return $Message }
    $at = if ($Item.Type -eq 'quiet') { $since } else { [string]$Item.TimeUtc }; if (-not $at) { return $Message }          # the time of "No contact" can be the last sign of life, and that has its own line
    $text = "this happened $(if ((Get-TdLocalTime $at 'yyyyMMdd') -eq (Get-TdLocalTime $Now.ToString('o') 'yyyyMMdd')) { "at $(Get-TdLocalTime $at 'h:mm tt')" } else { "on $(Get-TdLocalTime $at "MMM d 'at' h:mm tt")" })"
    if ($Item.Type -eq 'completed' -and (Get-TdProp $Item 'Trouble') -eq $true) {
        try { if ((Get-TdProp (Get-TdRun ([string]$Item.Run.PartitionKey) ([string]$Item.Run.RowKey)) 'Finish') -eq 'ready') { $text += '. By now it is ready to work.' } }
        catch { Write-Warning "Could not see whether the computer is ready by now: $($_.Exception.Message)" -WarningAction Continue }
    }
    $Message.Groups = @(New-TdLine attention 'Delayed' $text) + @($Message.Groups)
    $Message
}

function Send-TdNotification {
    <# Throws on failure so the queue tries again. QueuedUtc: when the message was put in the queue, as the queue itself says. #>
    param([Parameter(Mandatory)]$Item, [string]$QueuedUtc)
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
    if ((Get-TdProp $Item 'AnswerSeq') -and (Test-TdAnswerTold $Item $hook)) { Write-Host "'Ready to work' or 'Finished with problems' told '$($hook.name)' about the policy answer already. 'Policy accepted' was not sent."; return $false }
    # When Azure stops the relay with an alert in its hands, the queue keeps that one hidden for 10 minutes. Then it was late without an outage, and has to say so too. "Policy accepted" can have waited on purpose first.
    $queued = ConvertTo-TdUtc $QueuedUtc.Trim('"')
    if ($queued -and -not $test -and -not $again -and -not (Get-TdProp $Item 'WaitingSinceUtc')) {
        $from = ([DateTimeOffset]$queued).AddSeconds($(if (Get-TdProp $Item 'AnswerSeq') { $script:AnswerWaitSeconds } else { 0 }))
        if (([DateTimeOffset]::UtcNow - $from).TotalMinutes -gt $script:LateMinutes) { $Item | Add-Member -Force WaitingSinceUtc $from.ToString('yyyy-MM-ddTHH:mm:ssZ') }
    }
    $ask = if ($again) { $again } elseif ($Item.Type -eq 'quiet' -and -not (Get-TdProp $Item 'Run')) { $Item }          # the relay's watch may only say which run it is about
    if ($ask) {
        $device = [string](Get-TdProp $ask 'DeviceId'); $id = [string](Get-TdProp $ask 'RunId')
        $run = if ($device -and $id) { Get-TdRun $device $id }
        if (-not $run) { Write-Warning "Run '$id' of computer '$device' was not found. Nothing was sent."; return $false }
        $run = $run | ConvertTo-Json -Depth 4 | ConvertFrom-Json -DateKind String          # times as text, the same as in a queued message
        # "Started" went out when Touchdown landed on the computer, or at the desktop when it was installed later than that. See Get-TdMessageType.
        $times, $mark = if ($Item.Type -eq 'quiet') { @(), 'None' } elseif ($Item.Type -eq 'started') { ('SetupUtc', 'SignedInUtc', 'StartedUtc'), 'StartSeq' } else { ('FinishedUtc', 'LastSeenUtc'), 'DoneSeq' }
        $time = $times | ForEach-Object { Get-TdProp $run $_ } | Where-Object { $_ } | Select-Object -First 1; if (-not $time) { $time = [string](Get-TdProp $Item 'TimeUtc') }; if (-not $time) { $time = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') }
        $seq = if ($Item.Type -eq 'completed') { 0 } else { [int](Get-TdProp $run $mark) }; if (-not $seq) { $seq = [int]::MaxValue }      # runs from before these marks show the checks as they are now
        $Item | Add-Member -Force -NotePropertyMembers @{ Run = $run; Detail = ''; TimeUtc = $time; Info = (New-TdMessageInfo -Run $run -Type $Item.Type -Seq $seq) }
        if ($Item.Type -eq 'completed') { $Item | Add-Member -Force Trouble ((Get-TdProp $run 'Finish') -eq 'problems') }          # the title it went out with last
    }
    $m = if ($test) { New-TdTestMessage $hook } elseif ($Item.Type -eq 'tvlimit') { New-TdTvLimitMessage } else { Get-TdMessage -Run $Item.Run -Type $Item.Type -Detail ([string](Get-TdProp $Item 'Detail')) -TimeUtc $Item.TimeUtc -Info (Get-TdProp $Item 'Info') -Wording (Get-TdWording $Item.Type) -Details ((Get-TdProp $hook 'details') -ne $false) -PersonDiffers ((Get-TdProp $Item 'PersonDiffers') -eq $true) -Trouble (Get-TdProp $Item 'Trouble') }
    if ($again) { $m.Note = 'Sent again by an admin.' }          # so nobody takes it for something new
    $hide = @(Get-TdProp $hook 'hide' | Where-Object { $_ }); if ($hide.Count -and -not $test) { $m = Hide-TdGroup $m $hide }
    if (-not $test -and $Item.Type -ne 'tvlimit') { $m = Add-TdLateLine $m $Item }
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
        # Busy, or it cannot be reached: the alert is surely not there. That does not use up one of the 8 tries: it waits as long as it asks for, or 1, 2, 4, 8 and then 15 minutes, until the queue could not keep it any longer.
        # Unclear: it can be there already. Then 3 tries in all, so an alert is hardly ever there twice, and after that it is counted, so the live view can say it.
        $net = $_.Exception; while ($net -and $net -isnot [Net.Http.HttpRequestException]) { $net = $net.InnerException }
        $never = -not $code -and $net -and "$($net.HttpRequestError)" -in 'NameResolutionError', 'ConnectionError', 'SecureConnectionError', 'ProxyTunnelError'
        $busy = $never -or $code -in 408, 429, 500, 503; $unclear = -not $busy -and $code -in 0, 502, 504
        if (-not $test -and ($busy -or $unclear)) {
            $kind = if ($busy) { 'Waits' } else { 'Unclear' }; $n = 1 + [int](Get-TdProp $Item $kind); $since = ConvertTo-TdUtc (Get-TdProp $Item 'WaitingSinceUtc'); if (-not $since) { $since = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') }
            $wait = if ($unclear) { @(300, 3600, 0)[[Math]::Min($n, 3) - 1] } elseif ($code -eq 429) { Get-TdWaitSeconds $back } else { [Math]::Max($(if ($back) { Get-TdWaitSeconds $back } else { 60 }), [Math]::Min(900, 60 * [Math]::Pow(2, [Math]::Min($n - 1, 4)))) }
            $fits = [DateTimeOffset]::UtcNow.AddSeconds($wait) -le ([DateTimeOffset]$since).AddHours($script:MaxWaitHours)
            if ($unclear -and ($n -ge 3 -or -not $fits)) {
                Write-Error -ErrorAction Continue "'$($hook.name)' gave no clear answer. The alert can be there already, so it is not sent again.$(if ($Item.Type -eq 'completed' -and (Get-TdProp $Item.Run 'Decision') -eq 'accepted') { ' It also had the answer to the policy. That is safe in the records.' })"
                Add-TdHealth -DroppedAlert -Now; return $false
            }
            if ($fits) {
                $late = $Item | Select-Object * -ExcludeProperty $(if ($ask) { 'Run', 'Info' } else { '-' }); $late | Add-Member -Force -NotePropertyMembers @{ WaitingSinceUtc = $since; $kind = $n }
                Add-TdLateAlert $late ([long]$wait)
                Write-Warning "'$($hook.name)' $(if ($busy) { 'is busy or cannot be reached' } else { 'gave no clear answer' }). The alert is tried again in $wait s."; return $false
            }
        }
        throw "Sending to the alert place '$($hook.name)' failed ($(if ($code) { "HTTP $code" } else { 'no answer' })).$(if ($hook.kind -eq 'email' -and $code -in 403, 404) { ' Run Set-TouchdownMailbox.ps1 again. A new permission can take 2 hours to start working.' })"
    }
    $true
}
