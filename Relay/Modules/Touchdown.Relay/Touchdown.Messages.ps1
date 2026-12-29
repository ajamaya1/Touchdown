<#
  Touchdown.Messages.ps1
  What a message says, who gets it, and how Teams and Slack want it. Loaded by Touchdown.Relay.psm1.

  1. New-TdMessageInfo   picks the facts out of the run, when the report arrives
  2. Get-TdMessage       turns them into a title, a few short lines, groups of rows and links (the same for every channel)
  3. ConvertTo-Td*Body   writes that the way one kind of channel wants it
  A new kind of channel (a ticket system) needs its own step 3, a line in Send-TdNotification,
  and its name in ConvertFrom-TdWebhookList.
#>
$script:MessageTypes = 'started', 'completed', 'overdue', 'failed', 'accepted', 'declined'
# What some common codes mean, and what to try.
$script:ErrorHelp = @{
    '1602'       = 'the install was cancelled', 'Start the install again and leave its window open.'
    '1603'       = 'the installer ran into a problem', 'Restart the computer. If it fails again, look at the app''s own install log.'
    '1618'       = 'another install was already running', 'Wait a few minutes. Intune tries again by itself.'
    '1619'       = 'the installer file could not be opened', 'Check the app''s files in Intune and upload them again.'
    '1625'       = 'a company rule blocks this install', 'Check the rules that limit installs on this computer.'
    '1638'       = 'another version is already installed', 'Remove the other version, or allow an update in Intune.'
    '0x80070643' = 'the installer ran into a problem', 'Restart the computer. If it fails again, look at the app''s own install log.'
    '0x80070005' = 'Windows refused access', 'Check that the app installs as the system in Intune.'
    '0x80070070' = 'the disk is full', 'Free up space on the disk, then try again.'
    '0x80072EE7' = 'the download address could not be found', 'Check the network connection and any proxy.'
    '0x80072EE2' = 'the connection took too long', 'Check the network connection, then try again.'
    '0x87D1041C' = 'it installed, but Intune could not find it afterwards', 'Check the detection rule for the app in Intune.'
}

# ---------------------------------------------------------------- who gets what
function Get-TdMessageType {
    <# Which message an event sends, or nothing. "Started" goes out when Touchdown lands on the computer, during Autopilot, or at the desktop when it was
       installed later than that. "Completed" goes out when everything is done and the person has finished or closed the window. Each goes out once. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)]$Event)
    if ($Event.Seq -eq $Run.StartSeq) { return 'started' }
    if ($Event.Seq -eq $Run.DoneSeq) { return 'completed' }
    if ($Event.Type -in $script:MessageTypes -and $Event.Type -notin 'started', 'completed') { $Event.Type }
}
function Test-TdMailAddress { param($Address) $Address -is [string] -and $Address.Length -le 254 -and $Address -match '\A[A-Za-z0-9.!#$%&''*+/=?^_`{|}~-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+\z' }

function ConvertFrom-TdWebhookList {
    <# Teams and Slack channels have an address in "url", and Teams can have people to alert in "mention". Email has a mailbox in "from" and people in "to". Only an administrator can fill these in, never a computer. #>
    param([string]$Json)
    if (-not $Json) { return }
    foreach ($w in @($Json | ConvertFrom-Json)) {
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
        'completed' { 'Everything is done' } 'failed' { 'Setup did not finish' } 'policy' { 'Policy opened' } 'ticked' { 'Policy box checked' } 'unticked' { 'Policy box unchecked' }
        'accepted' { 'Policy accepted' } 'declined' { 'Policy declined' } 'done' { 'Done, window closed' } default { $Line.type }
    }
    if ($more) { "$text - $more" } else { $text }
}

function Remove-TdLogSource {
    <# Touchdown puts where a line came from behind it: "... (Log: C:\...\AppWorkload.log)". The live page takes it apart the same way. #>
    param([string]$Text)
    $Text -replace ' \(Log: [^()]*(?:\([^()]*\)[^()]*)*\)\z', ''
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

function Get-TdBareName { param([string]$Name) ($Name -replace ' *\([^()]*\) *\z', '').Trim() }      # "Company Portal (whole computer)" is Company Portal

function New-TdMessageInfo {
    <# Only what a message needs, small enough for the queue. The log itself stays behind. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][string]$Type, [int]$Seq = [int]::MaxValue, $Policy, [string]$RecordId)
    $checks = @($Run.ChecksJson | ConvertFrom-Json -DateKind String); $names = @{}; $version = @{}; $tries = @{}; $bad = [ordered]@{}; $health = $null; $retries = 0; $busy = @{}; $scripts = [ordered]@{}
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
        $d = $l.detail = Remove-TdLogSource $l.detail
        if ($l.type -eq 'check') { if ($l.status -eq 'ok' -and $names[$l.itemId] -and $d -match '^Version (\S+)') { $version[$names[$l.itemId]] = $Matches[1] }; continue }
        if ($l.type -ne 'info') { continue }
        if ($d -match '^Health: processor (\d+)%, memory (\d+)% used, ([\d.,]+) GB disk free(?:, network ([\d.,]+) Mbps down and ([\d.,]+) Mbps up)?') {
            $health = [ordered]@{ memory = "$($Matches[2])% in use"; disk = "$($Matches[3]) GB free"; network = $(if ($Matches[4]) { "$($Matches[4]) Mbps down, $($Matches[5]) Mbps up" } else { '' }) }
        }
        # Each script counts once, by its last result. "Started" can arrive after the result, so it never replaces one.
        elseif ($d -cmatch "^Script '(.+)' (?:finished: (.+)|ended with code (-?\d+)|started)\.$") {
            $n = $Matches[1]
            if ($Matches[2] -or $Matches[3]) { $scripts[$n] = if ($Matches[2] -eq 'Success' -or $Matches[3] -eq '0') { 'ok' } else { 'failed' } } elseif (-not $scripts.Contains($n)) { $scripts[$n] = 'running' }
        }
        elseif ($d -match '^(.+?) (?:version (\S+) is on the computer|are on the computer, version (\S+))\.$') { $version[$Matches[1]] = if ($Matches[2]) { $Matches[2] } else { $Matches[3] } }
        elseif ($d -cmatch '^(?!Intune |Windows |Setup screen)(.+?) (is installing\.$|finished installing|is installed and needs a restart|was found on the computer|FAILED to |took too long to install|installer ended with code )') {
            $app = $Matches[1]; $what = $Matches[2]
            # Intune can say "is installing" twice for one install: at the start, and again after the download. A new try only begins when the one before has ended.
            if ($what -eq 'is installing.') { if ($busy[$app]) { continue }; if ($tries[$app]) { $retries++ }; $tries[$app] = 1 + [int]$tries[$app]; $busy[$app] = $true; continue }
            $busy[$app] = $false
            if ($what -in 'finished installing', 'is installed and needs a restart', 'was found on the computer') { $bad.Remove($app) }
            else {
                $code = Get-TdErrorCode $d; $old = $bad[$app]
                if ($what -like 'installer*' -and $code -in '', '3010', '1641') { continue }                                # worked, or worked and wants a restart
                $bad.Remove($app); $bad[$app] = [ordered]@{ item = $app; text = $d; code = $(if ($code) { $code } elseif ($old) { $old.code } else { '' }); timeUtc = $l.timeUtc; tries = 0 }      # the newest goes last
            }
        }
    }
    $err = if ($bad.Count) { @($bad.Values)[-1] }
    if ($err) { $err.tries = [Math]::Max(1, [int]$tries[$err.item]) }
    $broken = @($bad.Keys | ForEach-Object { Get-TdBareName $_ }); $bare = @($checks | ForEach-Object { Get-TdBareName $_.name }); $ran = { param($State) @($scripts.Keys | Where-Object { $scripts[$_] -eq $State }) }
    $calm = @($log | Where-Object { -not ($_.type -eq 'info' -and $_.detail -like 'Health: *') })
    [pscustomobject][ordered]@{
        checks   = @($checks | ForEach-Object { [ordered]@{ name = $_.name; required = [bool]$_.required; setup = (Get-TdProp $_ 'setup') -ne $false; status = $_.status; failed = $_.status -ne 'ok' -and (Get-TdBareName $_.name) -in $broken; version = Limit-TdText $version[$_.name] 40 } })
        others   = @($version.Keys | Where-Object { $_ -notin $names.Values -and -not $bad.Contains($_) } | Sort-Object | Select-Object -First 20 | ForEach-Object { [ordered]@{ name = Limit-TdText $_ 60; version = Limit-TdText $version[$_] 40 } })
        broken   = @($bad.Keys | Where-Object { (Get-TdBareName $_) -notin $bare } | Select-Object -Last 10 | ForEach-Object { Limit-TdText $_ 60 })      # apps that failed and are not a check
        scripts  = $(if ($scripts.Count) { [ordered]@{ total = $scripts.Count; ok = @(& $ran ok).Count; failed = @(& $ran failed).Count; running = @(& $ran running).Count; names = @(@(& $ran failed) + @(& $ran running) | Select-Object -First 8 | ForEach-Object { [ordered]@{ name = Limit-TdText $_ 60; status = $scripts[$_] } }) } })
        security = Read-TdSecurity $Run
        retries  = $retries
        last     = $(if ($calm.Count) { Get-TdLineText $calm[-1] $names } else { '' })
        lines    = @(if ($Type -eq 'failed') { $calm | Select-Object -Last 10 | ForEach-Object { '{0}  {1}' -f (Get-TdLocalTime $_.timeUtc 'h:mm:ss tt'), (Limit-TdText (Get-TdLineText $_ $names) 250) } })
        health   = $health
        error    = $err
        failures = @(if ($Type -eq 'daily') { $bad.Values | Select-Object -Last 10 })      # only for the daily summary. Queued messages stay as small as they were
        policy   = $Policy
        recordId = $RecordId
    }
}

# ---------------------------------------------------------------- the words
function Get-TdSpan {
    param([string]$From, [string]$To)
    if (-not $From -or -not $To) { return '' }
    $m = [int][Math]::Max(0, ([DateTimeOffset]$To - [DateTimeOffset]$From).TotalMinutes)
    if ($m -ge 60) { '{0} h {1} min' -f [Math]::Floor($m / 60), ($m % 60) } else { "$m min" }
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

function Get-TdMessage {
    <# The words, the same for every kind of channel. Details $false leaves out the technical parts, for example for HR.
       Lines are the short lines under the title. Groups each have a title and rows of a label and a value. Log has the last log lines. Note is a small line at the end. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][string]$Type, [string]$Detail, [Parameter(Mandatory)][string]$TimeUtc, $Info, $Wording, [bool]$Details = $true)
    if (-not $Info) { $Info = New-TdMessageInfo -Run $Run -Type $Type }
    $aj = Get-TdProp $Run 'AboutJson'; $a = if ($aj) { $aj | ConvertFrom-Json -DateKind String }
    $get = { param($n) [string](Get-TdProp $a $n) }; $short = { param($t) Get-TdLocalTime $t 'MMM d, h:mm tt' }
    $yes = "`u{2705}"; $warn = "`u{26A0}`u{FE0F}"; $wait = "`u{23F3}"
    # The person can close the window hours after everything was done, and that is when this message goes out.
    $when = if ($Type -eq 'completed' -and (Get-TdProp $Run 'FinishedUtc')) { [string]$Run.FinishedUtc } else { $TimeUtc }
    $email = & $get 'email'; if (-not $email -and "$($Run.User)" -match '^[^@\s]+@[^@\s]+$') { $email = $Run.User }
    $user  = if ($Run.User) { $Run.User } elseif ($email) { $email } else { 'Not signed in yet' }
    $by    = if ($Run.User -or $email) { " by $user" } else { '' }
    $model = "$(& $get 'manufacturer') $(& $get 'model')".Trim(); $kind = & $get 'deviceType'
    $build = if (& $get 'build') { & $get 'build' } else { [string](Get-TdProp $Run 'OsBuild') }
    $windows = (@((& $get 'windows'), $(if ($build) { "build $build" })) | Where-Object { $_ }) -join ', '
    $checks = @($Info.checks); $done = @($checks | Where-Object status -eq 'ok'); $open = @($checks | Where-Object { $_.required -and $_.status -ne 'ok' })
    $signed = [string](Get-TdProp $Run 'SignedInUtc'); $took = Get-TdSpan $Run.StartedUtc $when
    $decision = $Type -in 'accepted', 'declined'; $p = $Info.policy; $err = $Info.error; $code = if ($err) { [string]$err.code } else { '' }
    $help = if ($code) { $script:ErrorHelp[$code] }
    $errText = if ($help) { "${code}: $($help[0])" } elseif ($code) { "$code (not a code we have words for)" } elseif ($err) { $err.text } else { '' }

    $title = switch ($Type) {
        'started'   { 'Touchdown: Started' }
        'completed' { 'Touchdown: Finished' }
        'accepted'  { 'Touchdown: Policy accepted' }
        'declined'  { 'Touchdown: Policy declined' }
        'overdue'   { 'Touchdown: Taking too long' }
        default     { 'Touchdown: Not finished' }
    }
    $value = @{
        user = $user; email = $email; device = $Run.DeviceName; time = Get-TdLocalTime $when; duration = $took
        deviceType = $kind; model = $model; serial = $Run.Serial; windows = $windows; error = $(if ($errText) { $errText } else { $Detail })
        apps = @($checks | ForEach-Object { $_.name }) -join ', '; waiting = @($open | ForEach-Object { $_.name }) -join ', '
        policy = $(if ($p) { $p.name } else { 'the policy' }); reason = $(if ($p -and $p.reason) { $p.reason } else { 'none given' })
    }
    if (-not $Details) { foreach ($k in 'deviceType', 'model', 'serial', 'windows', 'error') { $value[$k] = '(ask IT)' } }
    $note = if ($Detail -and -not $p -and ($Details -or $decision)) { $Detail }

    # The short lines
    $lines = @($(if ($Details -and $Run.Serial) { "$($Run.DeviceName) ($($Run.Serial))" } else { $Run.DeviceName }))
    if ($Type -eq 'started') { $lines += $(if ($email -and $email -ne $user) { "$user, $email" } else { $user }) }      # short on purpose: nothing has happened yet
    if ($Type -in 'completed', 'overdue', 'failed') {
        $spent = if ($took) { switch ($Type) { 'completed' { "Ready in $took" } 'overdue' { "Running for $took" } default { "Stopped after $took" } } }
        $count = if ($checks.Count) { '{0} of {1} checks done' -f $done.Count, $checks.Count }
        $lines += (@($spent, $count) | Where-Object { $_ }) -join ', '
    }

    # What went wrong, or what is still open
    $trouble = [ordered]@{}
    if ($Type -in 'overdue', 'failed') {
        $left = @($open | ForEach-Object { $since = Get-TdSpan $(if ($_.setup -or -not $signed) { $Run.StartedUtc } else { $signed }) $TimeUtc; if ($Type -eq 'overdue') { "$($_.name) ($since)" } else { $_.name } }) -join ', '
        if ($Type -eq 'overdue') {
            Add-TdRow $trouble 'Waiting for' $left
            if ($Details) { Add-TdRow $trouble 'Last thing that happened' $Info.last; if ($Info.health) { Add-TdRow $trouble 'Disk' $Info.health.disk; Add-TdRow $trouble 'Memory' $Info.health.memory; Add-TdRow $trouble 'Network' $Info.health.network } }
        }
        else {
            if ($Details) {
                $what = if ($err) { $err.item } else { $value.waiting }
                Add-TdRow $trouble 'What failed' $what; Add-TdRow $trouble 'Error' $errText
                if ($err) { Add-TdRow $trouble 'Failed at' (& $short $err.timeUtc); Add-TdRow $trouble 'Tries' "$($err.tries)" }
                Add-TdRow $trouble 'What to do next' $(if ($help) { $help[1] } elseif ($what) { "Restart the computer, then check this in Intune: $what" } else { 'Restart the computer, then open the live page to see what is left.' })
            }
            Add-TdRow $trouble 'Still open' $left
        }
        Add-TdRow $trouble 'Note' $note
    }

    # The policy. A finished computer never says why or how often the policy was declined, because not every channel may see that.
    $policy = [ordered]@{}; $answer = [string](Get-TdProp $Run 'Decision'); $record = [string]$Info.recordId
    if (-not $answer -and (Get-TdProp $Run 'AcceptedUtc')) { $answer = 'accepted' }      # runs from before declining
    if ($decision) {
        Add-TdRow $policy $(if ($p -and $p.name) { $p.name } else { 'Policy' }) $(if ($Type -eq 'accepted') { "$yes accepted$by" } else { "$warn declined$by" })
        if ($p) { Add-TdRow $policy 'Wording by the box' $p.wording; Add-TdRow $policy 'Opened' (& $short $p.openedUtc) }
        Add-TdRow $policy $(if ($Type -eq 'accepted') { 'Accepted' } else { 'Declined' }) (& $short $(if ($p -and $p.decidedUtc) { $p.decidedUtc } else { $TimeUtc }))
        if ($p -and $Details) { Add-TdRow $policy 'Fingerprint' $p.sha256 }
        if ($Type -eq 'declined') {
            Add-TdRow $policy 'Reason' $(if ($p -and $p.reason) { $p.reason } else { 'None given' })
            $n = [Math]::Max([int]$(if ($p) { $p.timesDeclined } else { 0 }), [int](Get-TdProp $Run 'DeclineCount'))
            if ($n) { Add-TdRow $policy 'Times declined' "$n" }; Add-TdRow $policy 'Asked again' 'At the next sign-in'
        }
        Add-TdRow $policy 'Record' $record; Add-TdRow $policy 'Note' $note
    }
    elseif ($Type -eq 'completed' -and $answer) {
        $name = [string](Get-TdProp $Run 'PolicyName'); if (-not $name) { $name = 'Policy' }
        if ($answer -eq 'accepted') {
            $record = [string](Get-TdProp $Run 'RecordId')
            Add-TdRow $policy $name "$yes accepted$by"; Add-TdRow $policy 'When' (& $short (Get-TdProp $Run 'AcceptedUtc')); Add-TdRow $policy 'Record' $record
        } else { Add-TdRow $policy $name "$warn not accepted yet" }
    }

    # Every check, then the other apps, then the scripts
    $actions = [ordered]@{}
    if ($Type -in 'completed', 'overdue', 'failed') {
        foreach ($c in $checks) {
            $more = if ($c.required) { '' } else { ' (optional)' }
            Add-TdRow $actions $c.name $(if ($c.status -eq 'ok') { "$yes finished" } elseif ($Details -and (Get-TdProp $c 'failed')) { "$warn failed$more" } elseif ($c.status -eq 'late') { "$warn still waiting, taking too long$more" } else { "$wait still waiting$more" })
        }
        if ($Details) {
            $bare = @($checks | ForEach-Object { Get-TdBareName $_.name })
            foreach ($o in @($Info.others | Where-Object { $_ })) { if ((Get-TdBareName $o.name) -notin $bare) { Add-TdRow $actions $o.name "$yes finished" } }
            foreach ($o in @(Get-TdProp $Info 'broken' | Where-Object { $_ })) { Add-TdRow $actions $o "$warn failed" }
            $s = Get-TdProp $Info 'scripts'
            if ($s) {
                $text = "$($s.ok) of $($s.total) finished"
                foreach ($x in @('failed', 'failed'), @('running', 'still running')) {
                    if (-not $s.($x[0])) { continue }
                    $names = @($s.names | Where-Object status -eq $x[0] | ForEach-Object { $_.name }); $rest = $s.($x[0]) - $names.Count
                    $text += ", $($x[1]): " + $(if (-not $names.Count) { "$rest" } else { ($names -join ', ') + $(if ($rest) { " and $rest more" }) })
                }
                Add-TdRow $actions 'Scripts' "$(if ($s.failed) { $warn } elseif ($s.running) { $wait } else { $yes }) $text"
            }
        }
    }

    $about = [ordered]@{}
    if ($Type -ne 'started') { Add-TdRow $about 'User' $user; if ($email -ne $user) { Add-TdRow $about 'Email' $email } }
    if ($Details) {
        Add-TdRow $about 'Model' $(if ($model -and $kind -and $model -notmatch [regex]::Escape($kind)) { "$model ($kind)" } elseif ($model) { $model } else { $kind })
        $edition = (& $get 'windows') -replace '^Windows (?=\S)', ''
        Add-TdRow $about 'Windows' $(if ($edition -and $build) { "$edition ($build)" } elseif ($build) { "build $build" } else { $edition })
        if ($Type -ne 'started') { Add-TdRow $about 'Touchdown' $(if (& $get 'touchdownVersion') { & $get 'touchdownVersion' } else { Get-TdProp $Run 'AppVersion' }) }
        if ($Type -eq 'started') { Add-TdRow $about 'Group tag' (& $get 'groupTag') }
    }
    $next = [ordered]@{}
    switch ($Type) {
        'started'   {
            Add-TdRow $about 'Started' (& $short $Run.StartedUtc); $wants = @($checks | Where-Object status -ne 'ok')
            Add-TdRow $next 'Installing now' (@($wants | Where-Object setup | ForEach-Object { $_.name }) -join ', ')
            Add-TdRow $next $(if ($signed) { 'Still to do' } else { 'After sign-in' }) (@($wants | Where-Object { -not $_.setup } | ForEach-Object { $_.name }) -join ', ')
        }
        'completed' { Add-TdRow $about 'Started' (& $short $Run.StartedUtc); Add-TdRow $about 'Finished' (& $short $when); if ($Details -and [int]$Info.retries -gt 0) { Add-TdRow $about 'Extra tries' "$($Info.retries)" } }
        default     { Add-TdRow $about 'Time' (& $short $TimeUtc) }
    }
    if ($Type -eq 'completed') { Add-TdRow $about 'Note' $note }

    $safe = [ordered]@{}
    if ($Details -and $Type -in 'completed', 'overdue', 'failed') {
        $s = Get-TdProp $Info 'security'
        foreach ($k in 'TPM', 'Secure Boot', 'BitLocker') { $v = [string](Get-TdProp $s $k); if ($v) { Add-TdRow $safe $k "$(if ($v -ceq 'on') { $yes } else { $warn }) $v" } }
    }

    $all = @{ Details = $about; 'What happens next' = $next; 'Enrollment Actions' = $actions; Policy = $policy; Security = $safe; 'What went wrong' = $trouble; 'Still open' = $trouble }
    $order = switch ($Type) {
        'started'   { 'Details', 'What happens next' }
        'completed' { 'Details', 'Enrollment Actions', 'Policy', 'Security' }
        'overdue'   { 'Still open', 'Enrollment Actions', 'Details', 'Security' }
        'failed'    { 'What went wrong', 'Enrollment Actions', 'Details', 'Security' }
        default     { 'Policy', 'Details' }
    }
    $groups = @(foreach ($k in $order) { if ($all[$k].Count) { [pscustomobject]@{ Title = $k; Rows = $all[$k] } } })

    $links = [ordered]@{}; $rowKey = [string](Get-TdProp $Run 'RowKey'); $base = (Get-TdSetting TOUCHDOWN_LIVE_URL '').TrimEnd('/'); $id = [guid]::Empty
    # A run is kept under the number Intune gave the computer.
    if ($Details -and [guid]::TryParseExact([string](Get-TdProp $Run 'PartitionKey'), 'D', [ref]$id)) { $links['Open in Intune'] = "https://intune.microsoft.com/#view/Microsoft_Intune_Devices/DeviceSettingsMenuBlade/~/overview/mdmDeviceId/$id" }
    if ($base) {
        if ($rowKey -and ($Details -or -not $Info.recordId)) { $links['Open the live page'] = "$base/board?run=$([uri]::EscapeDataString($rowKey))" }
        if ($record) { $links['Open the record'] = "$base/record/$([uri]::EscapeDataString($record))" }
    }
    $ownTitle = [string](Get-TdProp $Wording 'Title')
    [pscustomobject]@{
        Title = (ConvertTo-TdFilled $(if ($ownTitle.Trim()) { $ownTitle } else { $title }) $value 150) -replace '\n', ' '
        Device = [string]$Run.DeviceName
        Body  = ConvertTo-TdFilled ([string](Get-TdProp $Wording 'Body')) $value
        Lines = $lines; Groups = $groups; Log = @(if ($Type -eq 'failed' -and $Details) { $Info.lines }); Note = ''; Links = $links
        Tone  = $(switch ($Type) { { $_ -in 'completed', 'accepted' } { 'good' } 'started' { 'accent' } default { 'warning' } })
    }
}

function Get-TdMessageSubject {
    <# The title with the computer's name behind it, for the places that show nothing else: an email subject and a phone notification. #>
    param([Parameter(Mandatory)]$Message, [int]$Max = 200)
    $title = Limit-TdText $Message.Title $Max; $device = Limit-TdText (Get-TdProp $Message 'Device') 64
    if (-not $device -or $title -match "(?<![\w-])$([regex]::Escape($device))(?![\w-])") { return $title }      # the owner's own title can have it already
    "$(Limit-TdLength $title ($Max - $device.Length - 3)) - $device"
}

# ---------------------------------------------------------------- Teams and Slack
function ConvertTo-TdTeamsBody {
    <# Mention: email addresses. Teams alerts those people, whatever their settings for the channel are.
       Teams refuses a card over 28 KB. One that is too large first loses its oldest log lines, and then finished items, which are counted instead. #>
    param([Parameter(Mandatory)]$Message, [string[]]$Mention)
    $size = { param($c) [Text.Encoding]::UTF8.GetByteCount(($c | ConvertTo-Json -Depth 20 -Compress)) }
    $card = New-TdTeamsCard $Message $Mention; if ((& $size $card) -le 27KB) { return $card }
    $m = $Message | Select-Object *; $m.Groups = @($m.Groups | ForEach-Object { $rows = [ordered]@{}; foreach ($k in $_.Rows.Keys) { $rows[$k] = $_.Rows[$k] }; [pscustomobject]@{ Title = $_.Title; Rows = $rows } })
    $long = $m.Groups | Where-Object Title -eq 'Enrollment Actions' | Select-Object -First 1; $gone = 0; $done = "`u{2705} finished"
    while ((& $size $card) -gt 27KB) {
        $spare = @(if ($long) { foreach ($k in $long.Rows.Keys) { if ($long.Rows[$k] -ceq $done) { $k } } })
        if (@($m.Log).Count -gt 3) { $m.Log = @($m.Log | Select-Object -Skip 1) }
        elseif ($spare.Count) { foreach ($k in $spare | Select-Object -Last 3) { $long.Rows.Remove($k); $gone++ }; $long.Rows.Remove('And more'); $long.Rows['And more'] = "`u{2705} $gone more finished" }
        elseif (@($m.Log).Count) { $m.Log = @($m.Log | Select-Object -Skip 1) }
        else { break }
        $card = New-TdTeamsCard $m $Mention
    }
    $card
}

function New-TdTeamsCard {
    param([Parameter(Mandatory)]$Message, [string[]]$Mention)
    # Teams reads markdown in cards, so text from devices is escaped.
    $esc = { param($t) [string]$t -replace '([\\*_\[\]~`#<>])', '\$1' }
    $body = Get-TdProp $Message 'Body'; $log = @(Get-TdProp $Message 'Log' | Where-Object { $_ }); $links = Get-TdProp $Message 'Links'; $note = Get-TdProp $Message 'Note'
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
            foreach ($g in @(Get-TdProp $Message 'Groups' | Where-Object { $_ })) { & $group $g.Title @($g.Rows.GetEnumerator() | ForEach-Object { & $row $_.Key $_.Value }) }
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
        foreach ($g in @(Get-TdProp $Message 'Groups' | Where-Object { $_ })) {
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
    $color = switch ($Message.Tone) { 'good' { '#1b7f4b' } 'accent' { '#0b5c6b' } default { '#8a5a00' } }
    $head = { param($t) "<p style=`"font-size:16px;font-weight:600;margin:16px 0 4px;padding-top:12px;border-top:1px solid #dde4e8`">$(& $esc $t)</p>" }
    $html = "<div style=`"font:15px/1.45 'Segoe UI',Arial,sans-serif;color:#17232b;max-width:640px`"><p style=`"font-size:18px;font-weight:600;color:$color;margin:0 0 4px`">$(& $esc $Message.Title)</p>"
    if ($body) { $html += "<p style=`"margin:0 0 12px`">$((& $esc $body).Replace("`n", '<br>'))</p>" }
    foreach ($l in @(Get-TdProp $Message 'Lines' | Where-Object { $_ })) { $html += "<p style=`"margin:0`">$(& $esc $l)</p>" }
    foreach ($g in @(Get-TdProp $Message 'Groups' | Where-Object { $_ })) {
        $rows = @($g.Rows.GetEnumerator() | ForEach-Object { "<tr><td style=`"width:40%;padding:4px 16px 4px 0;font-weight:600;vertical-align:top`">$(& $esc $_.Key)</td><td style=`"padding:4px 0;vertical-align:top`">$(& $esc $_.Value)</td></tr>" }) -join ''
        $html += "$(& $head $g.Title)<table style=`"width:100%;border-collapse:collapse;font-size:14px`">$rows</table>"
    }
    if ($log.Count) { $html += "$(& $head 'Last log lines')<p style=`"margin:0;font-size:13px`">$(@($log | ForEach-Object { & $esc $_ }) -join '<br>')</p>" }
    if ($note) { $html += "<p style=`"margin:16px 0 0;font-size:13px;color:#52626c`">$(& $esc $note)</p>" }
    if ($links -and $links.Count) {
        $a = foreach ($l in $links.GetEnumerator()) { '<a href="{0}" style="color:#0b5c6b;margin-right:20px">{1}</a>' -f (& $esc $l.Value), (& $esc $l.Key) }
        $html += '<p style="margin:16px 0 0">' + ($a -join ' ') + '</p>'
    }
    [ordered]@{
        message = [ordered]@{ subject = (Get-TdMessageSubject $Message); body = @{ contentType = 'HTML'; content = "$html</div>" }; toRecipients = @($To | ForEach-Object { @{ emailAddress = @{ address = $_ } } }) }
        saveToSentItems = $true
    }
}
function Send-TdNotification {
    <# Throws on failure so the queue tries again. #>
    param([Parameter(Mandatory)]$Item)
    $Item = $Item | ConvertTo-Json -Depth 8 | ConvertFrom-Json -DateKind String             # Functions hands over tables. This makes them the objects used everywhere else
    if ($Item.Type -eq 'daily') { return Send-TdDailyReport -Item $Item }             # its own road, in Touchdown.Report.ps1
    $test = $Item.Type -eq 'test'; if ($test) { $script:HookCache = $null }          # sent by Add-TouchdownAlerts.ps1 right after it saved the channel
    # An administrator wants a past alert once more, for one run and one place. Only they can queue this, never a computer. See Send-TdAlertAgain.
    $again = Get-TdProp $Item 'Again'
    if ($again) {
        $script:HookCache = $null
        if ($Item.Type -notin 'started', 'completed') { Write-Warning "Only started and completed can be sent again, not '$($Item.Type)'. Nothing was sent."; return $false }
        if (-not (Get-TdProp $Item 'Webhook')) { Write-Warning 'Sending again needs the name of a place. Nothing was sent.'; return $false }
    }
    if (-not $Item.Webhook) {
        # The webhook list could not be read when the report arrived. Find out now who wants this, and queue one for each.
        foreach ($h in @(Get-TdWebhook | Where-Object { Test-TdHookWants $_ $Item.Type })) { $copy = $Item | Select-Object *; $copy.Webhook = $h.name; Add-TdQueueMessage -Queue touchdown-notify -Message $copy }
        return $false
    }
    $hook = Get-TdWebhook | Where-Object name -eq $Item.Webhook | Select-Object -First 1
    if (-not $hook) { Write-Warning "Webhook '$($Item.Webhook)' no longer exists. Message dropped."; return $false }
    if ($again) {
        $device = [string](Get-TdProp $again 'DeviceId'); $id = [string](Get-TdProp $again 'RunId')
        $run = if ($device -and $id) { Get-TdRun $device $id }
        if (-not $run) { Write-Warning "Run '$id' of computer '$device' was not found. Nothing was sent again."; return $false }
        $run = $run | ConvertTo-Json -Depth 4 | ConvertFrom-Json -DateKind String          # times as text, the same as in a queued message
        # "Started" went out when Touchdown landed on the computer, or at the desktop when it was installed later than that. See Get-TdMessageType.
        $times, $mark = if ($Item.Type -eq 'started') { ('SetupUtc', 'SignedInUtc', 'StartedUtc'), 'StartSeq' } else { ('FinishedUtc', 'LastSeenUtc'), 'DoneSeq' }
        $time = $times | ForEach-Object { Get-TdProp $run $_ } | Where-Object { $_ } | Select-Object -First 1
        $seq = [int](Get-TdProp $run $mark); if (-not $seq) { $seq = [int]::MaxValue }      # runs from before these marks show the checks as they are now
        $Item | Add-Member -Force -NotePropertyMembers @{ Run = $run; Detail = ''; TimeUtc = $time; Info = (New-TdMessageInfo -Run $run -Type $Item.Type -Seq $seq) }
    }
    $m = if ($test) { [pscustomobject]@{ Title = 'Touchdown alerts are working'; Body = 'This is a test. The next message comes when a computer starts its setup.'; Tone = 'good'; Groups = @([pscustomobject]@{ Title = 'Details'; Rows = [ordered]@{ Channel = $hook.name; Gets = @(Get-TdProp $hook 'types') -join ', ' } }) } } else { Get-TdMessage -Run $Item.Run -Type $Item.Type -Detail $Item.Detail -TimeUtc $Item.TimeUtc -Info (Get-TdProp $Item 'Info') -Wording (Get-TdWording $Item.Type) -Details ((Get-TdProp $hook 'details') -ne $false) }
    if ($again) { $m.Note = 'Sent again by an administrator' }          # so nobody takes it for something new
    $b = switch ($hook.kind) { 'slack' { ConvertTo-TdSlackBody $m } 'email' { ConvertTo-TdEmailBody $m @($hook.to) } default { ConvertTo-TdTeamsBody $m @(Get-TdProp $hook 'mention') } }
    # Email leaves from one mailbox, with the relay's own identity. Exchange decides which mailbox that may be. See Azure\Set-TouchdownMailbox.ps1.
    $where = if ($hook.kind -eq 'email') { @{ Uri = "https://graph.microsoft.com/v1.0/users/$([uri]::EscapeDataString($hook.from))/sendMail"; Headers = @{ Authorization = 'Bearer ' + (Get-TdToken 'https://graph.microsoft.com') } } }
        else { @{ Uri = $hook.url } }
    try {
        [void](Invoke-WebRequest -Method Post @where -Body ([Text.Encoding]::UTF8.GetBytes(($b | ConvertTo-Json -Depth 20 -Compress))) -ContentType 'application/json; charset=utf-8' -TimeoutSec 20)
    } catch {
        # The raw error can contain the webhook address, so it is not logged.
        $code = if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 'no answer' }
        throw "Posting to webhook '$($hook.name)' failed ($code).$(if ($hook.kind -eq 'email' -and $code -in 403, 404) { ' Run Set-TouchdownMailbox.ps1 again. A new permission can take 2 hours to start working.' })"
    }
    $true
}
