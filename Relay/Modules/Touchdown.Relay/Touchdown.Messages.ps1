<#
  Touchdown.Messages.ps1
  What a message says, who gets it, and how Teams and Slack want it. Loaded by Touchdown.Relay.psm1.

  1. New-TdMessageInfo   picks the facts out of the run, when the report arrives
  2. Get-TdMessage       turns them into a title, the person, one sentence that says if there is anything to do, groups of rows and links (the same for every channel)
  3. ConvertTo-Td*Body   writes that the way one kind of channel wants it
  A new kind of channel (a ticket system) needs its own step 3, a line in Send-TdNotification,
  and its name in ConvertFrom-TdWebhookList and Touchdown.PlaceRules.ps1.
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

function ConvertFrom-TdWebhookList {
    <# Teams and Slack channels have an address in "url", and Teams can have people to alert in "mention". Email has a mailbox in "from" and people in "to". Only an administrator can fill these in, never a computer. #>
    param([string]$Json)
    if (-not $Json) { return }
    try { $all = @($Json | ConvertFrom-Json) } catch { throw 'The webhook list in Key Vault is not valid.' }      # the real error can repeat a part of it, and there are links in it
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

function Get-TdBareName { param([string]$Name) ($Name -replace ' *\([^()]*\) *\z', '').Trim() }      # "Company Portal (whole computer)" is Company Portal

function New-TdMessageInfo {
    <# Only what a message needs, small enough for the queue. The log itself stays behind. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][string]$Type, [int]$Seq = [int]::MaxValue, $Policy, [string]$RecordId)
    $checks = @($Run.ChecksJson | ConvertFrom-Json -DateKind String); $names = @{}; $own = @{}; $said = @{}; $seen = @{}; $tries = @{}; $bad = [ordered]@{}; $health = $null; $busy = @{}; $scripts = [ordered]@{}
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
        if ($d -match '^Health: processor (\d+)%, memory (\d+)% used, ([\d.,]+) GB disk free(?:, network ([\d.,]+) Mbps down and ([\d.,]+) Mbps up)?') {
            $health = [ordered]@{ memory = "$($Matches[2])% in use"; disk = "$($Matches[3]) GB free"; network = $(if ($Matches[4]) { "$($Matches[4]) Mbps down, $($Matches[5]) Mbps up" } else { '' }) }
        }
        # Each script counts once, by its last result. "Started" can arrive after the result, so it never replaces one.
        elseif ($d -cmatch "^Script '(.+)' (?:finished: (.+)|ended with code (-?\d+)|started)\.$") {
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
    $tail = @($calm | Where-Object { -not ($_.type -eq 'check' -and $_.status -eq 'ok') -and -not (Get-TdSecurityFact $_.detail) } | Select-Object -Last 10)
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
        lines    = @(if ($Type -eq 'failed') { $tail | ForEach-Object { '{0}  {1}' -f (Get-TdLocalTime $_.timeUtc 'h:mm:ss tt'), (Limit-TdText (Get-TdLineText $_ $names) 250) } })
        health   = $health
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

function Add-TdList {
    <# Adds one row for each entry (Name, Text, Done), at most Max. What is not done goes first when there is no room, and the rest is counted. Returns how many were left out. #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Rows, [object[]]$Entry, [int]$Max = 10, [int]$More = 0, [string]$Rest)
    $list = @($Entry | Where-Object { $_ }); $keep = $list
    if ($list.Count -gt $Max) { $first = @(@($list | Where-Object { -not $_.Done }) + @($list | Where-Object { $_.Done }) | Select-Object -First $Max); $keep = @($list | Where-Object { $_ -in $first }) }
    foreach ($e in $keep) { Add-TdRow $Rows $e.Name $e.Text }
    $left = $list.Count - $keep.Count + $More
    if ($left) { Add-TdRow $Rows "And $left more" $(if ($Rest) { $Rest } elseif (@($list | Where-Object { $_ -notin $keep -and -not $_.Done }).Count) { "`u{23F3} not all done yet" } else { "`u{2705} also done" }) }
    $left
}

function Join-TdName {
    <# "A", "A and B", "A, B and 3 more" #>
    param([string[]]$Name)
    $n = @($Name | Where-Object { $_ }); if ($n.Count -le 2) { return $n -join ' and ' }
    "$($n[0]), $($n[1]) and $($n.Count - 2) more"
}

function New-TdShortGroup {
    <# "Ready to work" in a few lines: one for each part, with how many went well and the names of what did not.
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

function Get-TdMessage {
    <# The words, the same for every kind of channel. Details $false leaves out the technical parts, for example for HR.
       Title says what happened to which computer. Lines are the person, and one sentence that says if there is anything to do.
       Groups each have a title and rows of a label and a value, and an empty one is left out. More is how many rows a long list left out.
       "completed" is short: Lines are the computer, and the groups have no title and one line each. See New-TdShortGroup.
       Who is the person when only the policy line names them, for a place that leaves that line out.
       Key is the name of a group in the settings of a place. Log has the last log lines. Note is a small line at the end. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][string]$Type, [string]$Detail, [Parameter(Mandatory)][string]$TimeUtc, $Info, $Wording, [bool]$Details = $true, [string]$LiveUrl = (Get-TdSetting TOUCHDOWN_LIVE_URL ''))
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
    $checks = @($Info.checks | Where-Object { $_ }); $done = @($checks | Where-Object status -eq 'ok'); $open = @($checks | Where-Object { $_.required -and $_.status -ne 'ok' }); $openNames = @($open | ForEach-Object { $_.name })
    $signed = [string](Get-TdProp $Run 'SignedInUtc'); $took = Get-TdSpan $Run.StartedUtc $when
    $decision = $Type -in 'accepted', 'declined'; $full = $Type -in 'completed', 'overdue', 'failed'; $p = $Info.policy

    # Apps that did not install, the newest first.
    $problems = @(); if ($Details) { $problems = @(Get-TdOpenProblem $Info); [array]::Reverse($problems) }
    $value = @{
        user = $user; email = $email; device = $Run.DeviceName; time = Get-TdLocalTime $when; duration = $took
        deviceType = $kind; model = $model; serial = $Run.Serial; windows = $windows; error = $(if ($problems.Count) { Get-TdProblemText $problems[0] } else { $Detail })
        apps = @($checks | ForEach-Object { $_.name }) -join ', '; waiting = $openNames -join ', '
        policy = $(if ($p) { $p.name } else { 'the policy' }); reason = $(if ($p -and $p.reason) { $p.reason } else { 'none given' })
    }
    if (-not $Details) { foreach ($k in 'deviceType', 'model', 'serial', 'windows', 'error', 'reason') { $value[$k] = '(ask IT)' } }
    # Older versions of Touchdown send a sentence and no policy part. "Not finished after 48 hours" is already in Overview.
    $note = if ($Detail -and -not $p -and ($Details -or $Type -eq 'accepted') -and $Detail -notmatch '^Not finished after \d+ hours\.$') { $Detail }

    # Every item goes in one place: with what needs attention, or in its own group.
    $low = { param($t, $Name) $t = ([string]$t).Trim().TrimEnd('.'); if ($t.StartsWith("$Name is ", 'OrdinalIgnoreCase')) { return $t.Substring($Name.Length + 4) }; if ($t -cmatch '^(Not|Installed|Opened|An|The|Set|Signed|Waiting) ') { $t.Substring(0, 1).ToLowerInvariant() + $t.Substring(1) } else { $t } }
    $row = { param($Name, $Text, $Done = $false) [pscustomobject]@{ Name = $Name; Text = $Text; Done = $Done } }
    $bad = { param($Rank, $Name, $Group, $Text, $Problem) [pscustomobject]@{ Rank = $Rank; Name = $Name; Group = $Group; Text = $Text; Problem = $Problem } }
    $try = { param($n) if ([int]$n -gt 1) { ", on try $n" } }
    $apps = @(); $steps = @(); $tools = @(); $wrong = @(); $matched = @()
    foreach ($c in $checks) {
        $group = Get-TdItemGroup $c; if ($group -eq 'security' -and -not $Details) { $group = 'app' }
        $is = if ($Details) { & $low (Get-TdProp $c 'detail') $c.name }; $version = if ($Details -and $group -ne 'person') { [string](Get-TdProp $c 'version') }
        if ($c.status -eq 'ok') {
            $text = if ($is) { $is } elseif ($version) { $version } else { switch ($group) { 'app' { 'installed' } 'security' { 'in place' } default { 'done' } } }
            $e = & $row $c.name "$yes $text$(if ($Details -and $group -ne 'person') { & $try (Get-TdProp $c 'tries') })" $true
        } else {
            $text = "$(if ($is) { $is } else { switch ($group) { 'app' { 'not installed yet' } 'security' { 'not in place yet' } default { 'not done yet' } } })"; $optional = if ($c.required) { '' } else { ' (optional)' }
            $problem = $problems | Where-Object { (Get-TdBareName $_.item) -eq (Get-TdBareName $c.name) } | Select-Object -First 1
            if ($full -and $problem) { $matched += $problem; $wrong += & $bad 1 $c.name $group '' $problem; continue }
            if ($full -and ($c.status -eq 'late' -or ($c.required -and $Type -ne 'completed'))) {
                $since = if ($Type -eq 'overdue') { Get-TdSpan $(if ($c.setup -or -not $signed) { $Run.StartedUtc } else { $signed }) $TimeUtc }
                $wrong += & $bad $(if ($c.required) { 3 } else { 5 }) $c.name $group "$warn $text$(if ($since) { ", waiting for $since" })$optional"; continue
            }
            $e = & $row $c.name "$wait $text$optional"
        }
        switch ($group) { 'app' { $apps += $e } 'security' { $tools += $e } default { $steps += $e } }
    }
    $safe = [ordered]@{}; $scripts = [ordered]@{}; $more = 0
    if ($full -and $Details) {
        # The other apps Intune installed. A step like "Company Portal" is about opening it, so the app itself is still shown.
        $here = @($checks | Where-Object { (Get-TdItemGroup $_) -ne 'person' } | ForEach-Object { Get-TdBareName $_.name }); $more = [int](Get-TdProp $Info 'more')
        foreach ($o in @($Info.others | Where-Object { $_ })) { if ((Get-TdBareName $o.name) -notin $here) { $apps += & $row $o.name "$yes $(if ($o.version) { $o.version } else { 'installed' })$(& $try (Get-TdProp $o 'tries'))" $true } }
        foreach ($x in $problems) { if ($x -notin $matched) { $wrong += & $bad $(if ($Type -eq 'failed') { 2 } else { 4 }) $x.item 'app' '' $x } }
        $s = Get-TdProp $Info 'scripts'
        if ($s) {
            $named = @($s.names | Where-Object status -eq 'failed'); foreach ($x in $named) { $wrong += & $bad 6 "Script: $($x.name)" 'script' "$warn the script failed" }
            if ($s.failed -gt $named.Count) { $wrong += & $bad 7 'More scripts' 'script' "$warn $($s.failed - $named.Count) more failed" }
            Add-TdRow $scripts 'Finished' "$(if ($s.failed) { $warn } elseif ($s.running) { $wait } else { $yes }) $($s.ok) of $($s.total)"
            foreach ($x in @($s.names | Where-Object status -eq 'running')) { Add-TdRow $scripts $x.name "$wait still running" }
        }
        # Encrypting takes a while and finishes by itself. Anything else that is not on is worth a look.
        foreach ($k in 'TPM', 'Secure Boot', 'BitLocker') {
            $v = [string](Get-TdProp (Get-TdProp $Info 'security') $k); if (-not $v) { continue }; $soon = $v -cin 'encrypting now', 'not on yet'
            Add-TdRow $safe $k "$(if ($v -ceq 'on') { $yes } elseif ($soon) { $wait } else { $warn }) $v"
        }
    }
    $wrong = @($wrong | Sort-Object Rank -Stable); $main = $wrong | Select-Object -First 1

    # The one sentence: is there anything to do?
    $big = { param($t) if ($t) { $t.Substring(0, 1).ToUpperInvariant() + $t.Substring(1) } }
    $count = if ($checks.Count) { if ($done.Count -eq $checks.Count -and $done.Count -gt 1) { "all $($done.Count) steps done" } else { '{0} of {1} steps done' -f $done.Count, $checks.Count } }
    $answer = [string](Get-TdProp $Run 'Decision'); if (-not $answer -and (Get-TdProp $Run 'AcceptedUtc')) { $answer = 'accepted' }      # runs from before declining
    $fix = if ($main -and $main.Problem) { $h = $script:ErrorHelp[[string]$main.Problem.code]; if ($h) { $h[1] } else { 'Restart the computer, then check the app in Intune.' } }
    $sum = switch ($Type) {
        'started' { '' }          # only who and which computer. What is still to come is the same every time
        'completed' { '' }        # each line says it already
        'overdue' {
            $names = @($wrong | Where-Object { $_.Name -in $openNames } | ForEach-Object { $_.Name }); $theirs = @($wrong | Where-Object { $_.Name -in $openNames -and $_.Group -eq 'person' -and $signed } | ForEach-Object { $_.Name })
            "$(if ($names.Count) { "Waiting for $(Join-TdName $names), $count." } elseif ($count) { "$(& $big $count)." }) " +
                $(if (-not $Details) { 'IT can see why.' } elseif ($fix) { $fix } elseif ($theirs.Count) { "Ask the person to finish $(if ($theirs.Count -eq $names.Count) { 'it.' } else { "$(Join-TdName $theirs). If the rest does not finish by itself, check it in Intune." })" } else { 'It can still finish by itself. If not, check it in Intune.' })
        }
        'failed' {
            $not = @($wrong | Where-Object { $_.Problem } | ForEach-Object { $_.Name }); $left = @($wrong | Where-Object { -not $_.Problem -and $_.Name -in $openNames } | ForEach-Object { $_.Name })
            $what = @($(if ($not.Count) { "$(Join-TdName $not) did not install" }), $(if ($left.Count) { "$(Join-TdName $left) $(if ($left.Count -gt 1) { 'are' } else { 'is' }) not done" }) | Where-Object { $_ }) -join ', and '
            "$(if ($what) { "$what." }) " + $(if (-not $Details) { 'IT can see why.' } elseif ($fix) { $fix } elseif ($main -and $main.Group -eq 'person') { 'Ask the person to finish it.' } elseif ($what) { 'Restart the computer, then check it in Intune.' } else { 'Restart the computer, then open the live page to see what is left.' })
        }
        'accepted' { 'Nothing to do. The answer is saved.' }
        'declined' { 'Talk to them about it. They are asked again at the next sign-in.' }
    }

    $title = "$(switch ($Type) { 'started' { 'Setup started' } 'completed' { 'Ready to work' } 'accepted' { 'Policy accepted' } 'declined' { 'Policy declined' } 'overdue' { 'Taking too long' } default { 'Setup did not finish' } }): $($Run.DeviceName)"
    $ownTitle = [string](Get-TdProp $Wording 'Title')
    $title = (ConvertTo-TdFilled $(if ($ownTitle.Trim()) { $ownTitle } else { $title }) $value 150) -replace '\n', ' '
    $lines = @(
        if (-not (Test-TdNamesDevice $title $Run.DeviceName)) { $Run.DeviceName }      # the owner's own title can leave the computer out
        if ($email -and $email -ne $user) { "$user, $email" } else { $user }
        if ($sum) { $sum.Trim() }
    )

    # What needs attention, with the reason and where to read more
    $trouble = [ordered]@{}
    $entries = foreach ($w in $wrong) { $x = $w.Problem; & $row $w.Name $(if ($x) { "$warn $(Get-TdProblemText $x), $(if ([int]$x.tries -gt 1) { "$($x.tries) tries, last " })at $(& $short $x.timeUtc)" } else { $w.Text }) }
    [void](Add-TdList $trouble $entries -Max 8 -Rest "$warn also not done")
    if ($Details -and $full) {
        if ($Type -eq 'overdue') { Add-TdRow $trouble 'Last thing that happened' $Info.last }
        if ($Type -ne 'completed') { Add-TdRow $trouble 'Note' $note }
        if ($trouble.Count) { $log = $wrong | ForEach-Object { if ($_.Problem) { Get-TdProp $_.Problem 'log' } } | Where-Object { $_ } | Select-Object -First 1; Add-TdRow $trouble 'Log on the computer' $(if ($log) { $log } else { 'C:\ProgramData\Touchdown\Logs\Touchdown.log' }) }
    }

    # The policy. A finished computer never says why or how often the policy was declined, because not every channel may see that.
    # The exact wording, the fingerprint and when it was opened are in the record.
    $policy = [ordered]@{}; $record = [string]$Info.recordId
    if ($decision) {
        Add-TdRow $policy $(if ($p -and $p.name) { $p.name } else { 'Policy' }) $(if ($Type -eq 'accepted') { "$yes accepted$by" } else { "$warn declined$by" })
        Add-TdRow $policy 'When' (& $short $(if ($p -and $p.decidedUtc) { $p.decidedUtc } else { $TimeUtc }))
        if ($Type -eq 'declined') {
            if ($Details -and $p) { Add-TdRow $policy 'Reason' $(if ($p.reason) { $p.reason } else { 'None given' }) }      # a reason can be private
            $n = [Math]::Max([int]$(if ($p) { $p.timesDeclined } else { 0 }), [int](Get-TdProp $Run 'DeclineCount')); if ($n -gt 1) { Add-TdRow $policy 'Times declined' "$n" }
        }
        Add-TdRow $policy 'Record' $record; Add-TdRow $policy 'Note' $note
    }
    elseif ($Type -eq 'completed' -and $answer -eq 'accepted') { $record = [string](Get-TdProp $Run 'RecordId') }      # only for the button

    # First in every message: which computer, since when, and how it is going. A setup that just started has no duration yet.
    $top = [ordered]@{}; Add-TdRow $top 'Device name' $Run.DeviceName
    if ($Details) {
        Add-TdRow $top 'Model' $(if ($model -and $kind -and $model -notmatch [regex]::Escape($kind)) { "$model ($kind)" } elseif ($model) { $model } else { $kind })
        Add-TdRow $top 'Serial' $Run.Serial
    }
    if ($Type -ne 'started') { Add-TdRow $top 'Session start' (& $short $Run.StartedUtc); Add-TdRow $top 'Duration' $took }
    Add-TdRow $top 'Status' $(switch ($Type) { 'started' { 'Setting up' } 'overdue' { "$warn Taking too long" } 'failed' { "$warn Did not finish" } 'accepted' { "$yes Policy accepted" } 'declined' { "$warn Policy declined" } })

    # How long each part took. A run without device setup has only one part.
    $timing = [ordered]@{}; $parts = $signed -and (Get-TdProp $Run 'SetupUtc')
    if (-not $decision -and $Type -ne 'started') {
        if ($parts) { Add-TdRow $timing 'Device setup' (Get-TdSpan $Run.StartedUtc $signed); if ($full) { Add-TdRow $timing 'At the desktop' (Get-TdSpan $signed $when) } }
        if ($Type -eq 'failed') { Add-TdRow $timing 'Stopped' (& $short $TimeUtc) }
    }

    $computer = [ordered]@{}
    if ($Details) {
        $edition = (& $get 'windows') -replace '^Windows (?=\S)', ''
        Add-TdRow $computer 'Windows' $(if ($edition -and $build) { "$edition ($build)" } elseif ($build) { "build $build" } else { $edition })
        Add-TdRow $computer 'Group tag' (& $get 'groupTag')
        if ($Type -eq 'overdue' -and $Info.health) { Add-TdRow $computer 'Disk' $Info.health.disk; Add-TdRow $computer 'Memory' $Info.health.memory; Add-TdRow $computer 'Network' $Info.health.network }
    }

    $all = @{ Overview = $top; 'Needs attention' = $trouble; Applications = [ordered]@{}; 'After sign-in' = [ordered]@{}; Scripts = $scripts; Security = [ordered]@{}; Policy = $policy; Timing = $timing; Computer = $computer }; $over = @{}
    if (-not $decision -and $Type -ne 'started') {
        $over['Applications'] = Add-TdList $all['Applications'] $apps -Max 10 -More $more; $over['After sign-in'] = Add-TdList $all['After sign-in'] $steps -Max 10
        $over['Security'] = Add-TdList $all['Security'] $tools -Max 8; foreach ($k in $safe.Keys) { Add-TdRow $all['Security'] $k $safe[$k] }
    }
    $keys = [ordered]@{ Overview = 'overview'; 'Needs attention' = 'attention'; Applications = 'applications'; 'After sign-in' = 'afterSignIn'; Scripts = 'scripts'; Security = 'security'; Policy = 'policy'; Timing = 'timing'; Computer = 'computer' }
    $groups = @(foreach ($k in $keys.Keys) { if ($all[$k].Count) { [pscustomobject]@{ Title = $k; Key = $keys[$k]; Rows = $all[$k]; More = [int]$over[$k] } } }); $who = ''
    if ($Type -eq 'completed') {
        $agreed = if ($answer -eq 'accepted') { "$yes accepted$by" } elseif ($answer) { "$warn not accepted yet" }; $person = $lines | Where-Object { $_ -eq $user -or $_ -like "$user, *" } | Select-Object -First 1
        $groups = @(New-TdShortGroup -Started (& $short $Run.StartedUtc) -Duration $took -Apps $apps -Steps $steps -Tools $tools -Wrong $wrong -More $more -Scripts $(if ($full -and $Details) { Get-TdProp $Info 'scripts' }) -Safe $safe -Policy $agreed)
        $which = @($model, $(if ($Run.Serial) { "serial $($Run.Serial)" }) | Where-Object { $_ }) -join ', '
        # The policy line names the person already.
        if ($answer -eq 'accepted' -and $by) { $who = $person }
        $lines = @($(if (-not (Test-TdNamesDevice $title $Run.DeviceName)) { $Run.DeviceName }), $(if (-not $who) { $person }), $(if ($Details) { $which }) | Where-Object { $_ })
    }

    $links = [ordered]@{}; $rowKey = [string](Get-TdProp $Run 'RowKey'); $base = $LiveUrl.TrimEnd('/'); $id = [guid]::Empty
    # A run is kept under the number Intune gave the computer.
    if ($Details -and [guid]::TryParseExact([string](Get-TdProp $Run 'PartitionKey'), 'D', [ref]$id)) { $links['Open in Intune'] = "https://intune.microsoft.com/#view/Microsoft_Intune_Devices/DeviceSettingsMenuBlade/~/overview/mdmDeviceId/$id" }
    if ($base) {
        if ($rowKey -and ($Details -or -not $Info.recordId)) { $links['Open the live page'] = "$base/board?run=$([uri]::EscapeDataString($rowKey))" }
        if ($record) { $links['Open the record'] = "$base/record/$([uri]::EscapeDataString($record))" }
    }
    [pscustomobject]@{
        Title = $title; Device = [string]$Run.DeviceName
        Body  = ConvertTo-TdFilled ([string](Get-TdProp $Wording 'Body')) $value
        Lines = $lines; Who = $who; Groups = $groups; Log = @(if ($Type -eq 'failed' -and $Details) { $Info.lines }); Note = $(if ($Type -eq 'completed' -and $note) { $note } else { '' }); Links = $links
        Tone  = $(switch ($Type) { { $_ -in 'completed', 'accepted' } { 'good' } 'started' { 'accent' } 'failed' { 'attention' } default { 'warning' } })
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
       Teams refuses a card over 28 KB. One that is too large first loses its oldest log lines, and then finished items, which are counted instead. #>
    param([Parameter(Mandatory)]$Message, [string[]]$Mention)
    $size = { param($c) [Text.Encoding]::UTF8.GetByteCount(($c | ConvertTo-Json -Depth 20 -Compress)) }
    $card = New-TdTeamsCard $Message $Mention; if ((& $size $card) -le 27KB) { return $card }
    $m = $Message | Select-Object *; $m.Groups = @($m.Groups | ForEach-Object { $rows = [ordered]@{}; foreach ($k in $_.Rows.Keys) { $rows[$k] = $_.Rows[$k] }; [pscustomobject]@{ Title = $_.Title; Rows = $rows; More = [int](Get-TdProp $_ 'More') } })
    while ((& $size $card) -gt 27KB) {
        # The list with the most finished items gives up some of them first.
        $long = $m.Groups | Where-Object Title -in 'Applications', 'After sign-in', 'Security' | ForEach-Object { $g = $_; [pscustomobject]@{ Group = $g; Spare = @($g.Rows.Keys | Where-Object { $_ -ne "And $($g.More) more" -and $g.Rows[$_] -like "`u{2705}*" }) } } | Sort-Object { $_.Spare.Count } -Descending | Select-Object -First 1
        if (@($m.Log).Count -gt 3) { $m.Log = @($m.Log | Select-Object -Skip 1) }
        elseif ($long -and $long.Spare.Count) {
            $g = $long.Group; $key = "And $($g.More) more"; $rest = if ($g.More) { $g.Rows[$key]; $g.Rows.Remove($key) }
            foreach ($k in $long.Spare | Select-Object -Last 3) { $g.Rows.Remove($k); $g.More++ }; $g.Rows["And $($g.More) more"] = if ($rest) { $rest } else { "`u{2705} also done" }
        }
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
    $color = switch ($Message.Tone) { 'good' { '#1b7f4b' } 'accent' { '#0b5c6b' } 'attention' { '#b3261e' } default { '#8a5a00' } }
    $head = { param($t) "<p style=`"font-size:16px;font-weight:600;margin:16px 0 4px;padding-top:12px;border-top:1px solid #dde4e8`">$(& $esc $t)</p>" }
    $html = "<div style=`"font:15px/1.45 'Segoe UI',Arial,sans-serif;color:#17232b;max-width:640px`"><p style=`"font-size:18px;font-weight:600;color:$color;margin:0 0 4px`">$(& $esc $Message.Title)</p>"
    if ($body) { $html += "<p style=`"margin:0 0 12px`">$((& $esc $body).Replace("`n", '<br>'))</p>" }
    foreach ($l in @(Get-TdProp $Message 'Lines' | Where-Object { $_ })) { $html += "<p style=`"margin:0`">$(& $esc $l)</p>" }
    $first = 12; foreach ($g in @(Get-TdProp $Message 'Groups' | Where-Object { $_ -and -not $_.Title })) { foreach ($r in $g.Rows.GetEnumerator()) { $html += "<p style=`"margin:$($first)px 0 0`"><b>$(& $esc $r.Key):</b> $(& $esc $r.Value)</p>"; $first = 4 } }
    foreach ($g in @(Get-TdProp $Message 'Groups' | Where-Object { $_ -and $_.Title })) {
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
        foreach ($h in @(Get-TdWebhook | Where-Object { Test-TdHookWants $_ $Item.Type })) {
            $copy = @{}; foreach ($p in $Item.PSObject.Properties) { $copy[$p.Name] = $p.Value }
            Add-TdQueueMessage -Queue touchdown-notify -Message (New-TdPlaceMessage $h $copy)
        }
        return $false
    }
    $hook = Find-TdPlace $Item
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
    $hide = @(Get-TdProp $hook 'hide' | Where-Object { $_ }); if ($hide.Count -and -not $test) { $m = Hide-TdGroup $m $hide }
    $b = switch ($hook.kind) { 'slack' { ConvertTo-TdSlackBody $m } 'email' { ConvertTo-TdEmailBody $m @($hook.to) } default { ConvertTo-TdTeamsBody $m @(Get-TdProp $hook 'mention') } }
    # Email leaves from one mailbox, with the relay's own identity. Exchange decides which mailbox that may be. See Azure\Set-TouchdownMailbox.ps1.
    $where = if ($hook.kind -eq 'email') { @{ Uri = "https://graph.microsoft.com/v1.0/users/$([uri]::EscapeDataString($hook.from))/sendMail"; Headers = @{ Authorization = 'Bearer ' + (Get-TdToken 'https://graph.microsoft.com') } } }
        elseif ($id = [string](Get-TdProp $hook 'id')) {
            # A place from alerts.json. Its link is read now, so it is always the newest one, and the same rules count as when it was saved.
            $link = Get-TdLink $id; $why = if ($link) { Get-TdLinkProblem $hook.kind $link } else { 'It has no link. Paste a new one on the Alerts tab.' }
            if ($why) { Write-Error -ErrorAction Continue "Nothing was sent to '$($hook.name)' ($id). $why"; return $false }
            @{ Uri = $link; MaximumRedirection = 0 }
        }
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
