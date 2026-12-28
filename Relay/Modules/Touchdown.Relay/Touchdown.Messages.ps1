<#
  Touchdown.Messages.ps1
  What a message says, who gets it, and how Teams and Slack want it. Loaded by Touchdown.Relay.psm1.

  1. New-TdMessageInfo   picks the facts out of the run, when the report arrives
  2. Get-TdMessage       turns them into a title, a sentence, facts and links (the same for every channel)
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

function New-TdMessageInfo {
    <# Only what a message needs, small enough for the queue. The log itself stays behind. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][string]$Type, [int]$Seq = [int]::MaxValue, $Policy, [string]$RecordId)
    $checks = @($Run.ChecksJson | ConvertFrom-Json -DateKind String); $names = @{}; $version = @{}; $tries = @{}; $bad = [ordered]@{}; $health = $null; $retries = 0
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
        elseif ($d -match '^(.+?) (?:version (\S+) is on the computer|are on the computer, version (\S+))\.$') { $version[$Matches[1]] = if ($Matches[2]) { $Matches[2] } else { $Matches[3] } }
        elseif ($d -cmatch '^(?!Intune |Windows |Setup screen)(.+?) (is installing\.$|finished installing|is installed and needs a restart|was found on the computer|FAILED to |took too long to install|installer ended with code )') {
            $app = $Matches[1]; $what = $Matches[2]
            if ($what -eq 'is installing.') { if ($tries[$app]) { $retries++ }; $tries[$app] = 1 + [int]$tries[$app] }
            elseif ($what -in 'finished installing', 'is installed and needs a restart', 'was found on the computer') { $bad.Remove($app) }
            else {
                $code = Get-TdErrorCode $d; $old = $bad[$app]
                if ($what -like 'installer*' -and $code -in '', '3010', '1641') { continue }                                # worked, or worked and wants a restart
                $bad.Remove($app); $bad[$app] = [ordered]@{ item = $app; text = $d; code = $(if ($code) { $code } elseif ($old) { $old.code } else { '' }); timeUtc = $l.timeUtc; tries = 0 }      # the newest goes last
            }
        }
    }
    $err = if ($bad.Count) { @($bad.Values)[-1] }
    if ($err) { $err.tries = [Math]::Max(1, [int]$tries[$err.item]) }
    $calm = @($log | Where-Object { -not ($_.type -eq 'info' -and $_.detail -like 'Health: *') })
    [pscustomobject][ordered]@{
        checks   = @($checks | ForEach-Object { [ordered]@{ name = $_.name; required = [bool]$_.required; setup = (Get-TdProp $_ 'setup') -ne $false; status = $_.status; version = Limit-TdText $version[$_.name] 40 } })
        others   = @($version.Keys | Where-Object { $_ -notin $names.Values } | Sort-Object | Select-Object -First 20 | ForEach-Object { [ordered]@{ name = Limit-TdText $_ 60; version = Limit-TdText $version[$_] 40 } })
        retries  = $retries
        last     = $(if ($calm.Count) { Get-TdLineText $calm[-1] $names } else { '' })
        lines    = @(if ($Type -eq 'failed') { $calm | Select-Object -Last 10 | ForEach-Object { '{0}  {1}' -f (Get-TdLocalTime $_.timeUtc 'h:mm:ss tt'), (Limit-TdText (Get-TdLineText $_ $names) 250) } })
        health   = $health
        error    = $err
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

function Get-TdMessage {
    <# The words and facts, the same for every kind of channel. Details $false leaves out the technical parts, for example for HR. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][string]$Type, [string]$Detail, [Parameter(Mandatory)][string]$TimeUtc, $Info, $Wording, [bool]$Details = $true)
    if (-not $Info) { $Info = New-TdMessageInfo -Run $Run -Type $Type }
    $aj = Get-TdProp $Run 'AboutJson'; $a = if ($aj) { $aj | ConvertFrom-Json -DateKind String }
    $get = { param($n) [string](Get-TdProp $a $n) }
    $email = & $get 'email'; if (-not $email -and "$($Run.User)" -match '^[^@\s]+@[^@\s]+$') { $email = $Run.User }
    $user  = if ($Run.User) { $Run.User } elseif ($email) { $email } else { 'Not signed in yet' }
    $model = "$(& $get 'manufacturer') $(& $get 'model')".Trim(); $kind = & $get 'deviceType'
    $build = if (& $get 'build') { & $get 'build' } else { [string](Get-TdProp $Run 'OsBuild') }
    $windows = (@((& $get 'windows'), $(if ($build) { "build $build" })) | Where-Object { $_ }) -join ', '
    $checks = @($Info.checks); $done = @($checks | Where-Object status -eq 'ok'); $open = @($checks | Where-Object { $_.required -and $_.status -ne 'ok' })
    $signed = [string](Get-TdProp $Run 'SignedInUtc'); $took = Get-TdSpan $Run.StartedUtc $TimeUtc
    $decision = $Type -in 'accepted', 'declined'; $p = $Info.policy; $err = $Info.error; $code = if ($err) { [string]$err.code } else { '' }
    $help = if ($code) { $script:ErrorHelp[$code] }
    $errText = if ($help) { "${code}: $($help[0])" } elseif ($code) { "$code (not a code we have words for)" } elseif ($err) { $err.text } else { '' }

    $title = switch ($Type) {
        'started'   { "`u{1F6EB} Touchdown started: {device}" }
        'completed' { "`u{1F6EC} Touchdown complete: {device}" }
        'accepted'  { "`u{2705} Policy accepted: {device}" }
        'declined'  { "`u{26A0}`u{FE0F} Policy declined: {device}" }
        'overdue'   { "`u{26A0}`u{FE0F} Touchdown is taking too long: {device}" }
        default     { "`u{26A0}`u{FE0F} Touchdown incomplete: {device}" }
    }
    $value = @{
        user = $user; email = $email; device = $Run.DeviceName; time = Get-TdLocalTime $TimeUtc; duration = $took
        deviceType = $kind; model = $model; serial = $Run.Serial; windows = $windows; error = $(if ($errText) { $errText } else { $Detail })
        apps = @($checks | ForEach-Object { $_.name }) -join ', '; waiting = @($open | ForEach-Object { $_.name }) -join ', '
        policy = $(if ($p) { $p.name } else { 'the policy' }); reason = $(if ($p -and $p.reason) { $p.reason } else { 'none given' })
    }
    if (-not $Details) { foreach ($k in 'deviceType', 'model', 'serial', 'windows', 'error') { $value[$k] = '(ask IT)' } }

    $f = [ordered]@{ User = $user }
    if ($email -and $email -ne $user) { $f['Email'] = $email }
    $f['Device'] = $Run.DeviceName
    if ($Details) { $f['Type'] = (@($kind, $model) | Where-Object { $_ }) -join ', '; $f['Serial'] = $Run.Serial; $f['Windows'] = $windows }
    $f['Time'] = Get-TdLocalTime $TimeUtc
    $lines = @()
    switch ($Type) {
        'started' {
            if ($Details) { $f['Touchdown version'] = $(if (& $get 'touchdownVersion') { & $get 'touchdownVersion' } else { [string](Get-TdProp $Run 'AppVersion') }); $f['Group tag'] = & $get 'groupTag' }
            $f['Setup began'] = Get-TdLocalTime $Run.StartedUtc; $f['Waiting for'] = $value.apps
        }
        { $_ -in 'completed', 'overdue', 'failed' } { $f['Took'] = $took; $f['Checks'] = '{0} of {1} done' -f $done.Count, $checks.Count }
        'completed' {
            $f['Started'] = Get-TdLocalTime $Run.StartedUtc; $f['Finished'] = Get-TdLocalTime $TimeUtc
            if (Get-TdProp $Run 'SetupUtc') { $f['Device setup'] = Get-TdSpan $Run.StartedUtc $signed }
            $f['At the desktop'] = Get-TdSpan $signed $TimeUtc
            $f['Apps'] = if ($Details) { @(@($checks) + @($Info.others) | ForEach-Object { if ($_.version) { "$($_.name) $($_.version)" } else { $_.name } }) -join ', ' } else { $value.apps }
            if ($Details) { $f['Extra tries'] = "$($Info.retries)" }
        }
        { $_ -in 'overdue', 'failed' } {
            $f['Done'] = @($done | ForEach-Object { $_.name }) -join ', '
            $f['Still open'] = @($open | ForEach-Object { $since = Get-TdSpan $(if ($_.setup -or -not $signed) { $Run.StartedUtc } else { $signed }) $TimeUtc; if ($Type -eq 'overdue') { "$($_.name) ($since)" } else { $_.name } }) -join ', '
        }
        'overdue' {
            if ($Details) { $f['Last thing that happened'] = $Info.last; if ($Info.health) { $f['Disk'] = $Info.health.disk; $f['Memory'] = $Info.health.memory; $f['Network'] = $Info.health.network } }
        }
        'failed' {
            if ($Details) {
                $what = if ($err) { $err.item } else { $value.waiting }
                $f['What failed'] = $what; $f['Error'] = $errText
                if ($err) { $f['Failed at'] = Get-TdLocalTime $err.timeUtc; $f['Tries'] = "$($err.tries)" }
                $f['What to do next'] = if ($help) { $help[1] } elseif ($what) { "Restart the computer, then check this in Intune: $what" } else { 'Restart the computer, then open the live page to see what is left.' }
                $lines = @($Info.lines)
            }
        }
        { $decision } {
            $word = if ($Type -eq 'accepted') { 'Accepted' } else { 'Declined' }
            if ($p) {
                $f['Policy'] = $p.name; $f['Wording by the box'] = $p.wording
                $f['Opened'] = Get-TdLocalTime $p.openedUtc; $f[$word] = Get-TdLocalTime $(if ($p.decidedUtc) { $p.decidedUtc } else { $TimeUtc })
                if ($Details) { $f['Fingerprint'] = $p.sha256 }
            }
            if ($Type -eq 'declined') {
                $f['Reason'] = if ($p -and $p.reason) { $p.reason } else { 'None given' }
                $n = [Math]::Max([int]$(if ($p) { $p.timesDeclined } else { 0 }), [int](Get-TdProp $Run 'DeclineCount'))
                if ($n) { $f['Times declined'] = "$n" }; $f['Asked again'] = 'At the next sign-in'
            }
            $f['Record'] = $Info.recordId
        }
    }
    if ($Detail -and -not $p -and ($Details -or $decision)) { $f['Note'] = $Detail }
    foreach ($k in @($f.Keys)) { $f[$k] = Limit-TdText $f[$k] 1000; if (-not $f[$k]) { $f.Remove($k) } }

    $links = [ordered]@{}; $rowKey = [string](Get-TdProp $Run 'RowKey'); $base = (Get-TdSetting TOUCHDOWN_LIVE_URL '').TrimEnd('/')
    if ($base) {
        if ($Info.recordId) { $links['Open the record'] = "$base/record/$([uri]::EscapeDataString($Info.recordId))" }
        if ($rowKey -and ($Details -or -not $Info.recordId)) { $links['Open the live page'] = "$base/board?run=$([uri]::EscapeDataString($rowKey))" }
    }
    $ownTitle = [string](Get-TdProp $Wording 'Title')
    [pscustomobject]@{
        Title = (ConvertTo-TdFilled $(if ($ownTitle.Trim()) { $ownTitle } else { $title }) $value 150) -replace '\n', ' '
        Body  = ConvertTo-TdFilled ([string](Get-TdProp $Wording 'Body')) $value
        Facts = $f; Lines = $lines; Links = $links
        Tone  = $(switch ($Type) { { $_ -in 'completed', 'accepted' } { 'good' } 'started' { 'accent' } default { 'warning' } })
    }
}

# ---------------------------------------------------------------- Teams and Slack
function ConvertTo-TdTeamsBody {
    <# Mention: email addresses. Teams alerts those people, whatever their settings for the channel are. #>
    param([Parameter(Mandatory)]$Message, [string[]]$Mention)
    # Teams reads markdown in cards, so text from devices is escaped.
    $esc = { param($t) [string]$t -replace '([\\*_\[\]~`#<>])', '\$1' }
    $body = Get-TdProp $Message 'Body'; $lines = @(Get-TdProp $Message 'Lines' | Where-Object { $_ }); $links = Get-TdProp $Message 'Links'
    $content = [ordered]@{
        '$schema' = 'http://adaptivecards.io/schemas/adaptive-card.json'; type = 'AdaptiveCard'; version = '1.2'
        body = @(
            @{ type = 'TextBlock'; text = (& $esc $Message.Title); weight = 'Bolder'; size = 'Large'; wrap = $true; color = $Message.Tone }
            if ($body) { @{ type = 'TextBlock'; text = (& $esc $body).Replace("`n", "`n`n"); wrap = $true } }
            @{ type = 'FactSet'; facts = @($Message.Facts.GetEnumerator() | ForEach-Object { @{ title = $_.Key; value = (& $esc $_.Value) } }) }
            if ($lines.Count) {
                @{ type = 'TextBlock'; text = 'Last log lines'; weight = 'Bolder'; wrap = $true }
                foreach ($l in $lines) { @{ type = 'TextBlock'; text = (& $esc $l); size = 'Small'; spacing = 'None'; wrap = $true } }
            }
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
    $body = Get-TdProp $Message 'Body'; $lines = @(Get-TdProp $Message 'Lines' | Where-Object { $_ }); $links = Get-TdProp $Message 'Links'
    $fields = @($Message.Facts.GetEnumerator() | ForEach-Object { @{ type = 'plain_text'; text = "$($_.Key)`n$($_.Value)"; emoji = $false } })
    [ordered]@{
        text   = (& $esc $Message.Title)
        blocks = @(
            @{ type = 'header'; text = @{ type = 'plain_text'; text = (Limit-TdText $Message.Title 150); emoji = $true } }
            if ($body) { @{ type = 'section'; text = @{ type = 'plain_text'; text = [string]$body; emoji = $false } } }
            for ($i = 0; $i -lt $fields.Count; $i += 10) { @{ type = 'section'; fields = @($fields[$i..([Math]::Min($i + 9, $fields.Count - 1))]) } }      # Slack takes at most 10 in one section
            if ($lines.Count) { @{ type = 'section'; text = @{ type = 'plain_text'; text = (Limit-TdLength ("Last log lines`n" + ($lines -join "`n")) 2990); emoji = $false } } }
            if ($links -and $links.Count) { @{ type = 'section'; text = @{ type = 'mrkdwn'; text = @($links.GetEnumerator() | ForEach-Object { "<$(& $esc $_.Value)|$($_.Key)>" }) -join '  |  ' } } }
        )
    }
}

# ---------------------------------------------------------------- email
function ConvertTo-TdEmailBody {
    <# What Microsoft Graph wants for one email. Text from devices is made safe for HTML. #>
    param([Parameter(Mandatory)]$Message, [Parameter(Mandatory)][string[]]$To)
    $esc = { param($t) [Net.WebUtility]::HtmlEncode([string]$t) }
    $body = Get-TdProp $Message 'Body'; $lines = @(Get-TdProp $Message 'Lines' | Where-Object { $_ }); $links = Get-TdProp $Message 'Links'
    $color = switch ($Message.Tone) { 'good' { '#1b7f4b' } 'accent' { '#0b5c6b' } default { '#8a5a00' } }
    $rows = @($Message.Facts.GetEnumerator() | ForEach-Object { "<tr><td style=`"padding:4px 16px 4px 0;color:#52626c;vertical-align:top;white-space:nowrap`">$(& $esc $_.Key)</td><td style=`"padding:4px 0;vertical-align:top`">$(& $esc $_.Value)</td></tr>" }) -join ''
    $html = "<div style=`"font:15px/1.45 'Segoe UI',Arial,sans-serif;color:#17232b;max-width:640px`"><p style=`"font-size:18px;font-weight:600;color:$color;margin:0 0 12px`">$(& $esc $Message.Title)</p>"
    if ($body) { $html += "<p style=`"margin:0 0 12px`">$((& $esc $body).Replace("`n", '<br>'))</p>" }
    $html += "<table style=`"border-collapse:collapse;font-size:14px`">$rows</table>"
    if ($lines.Count) { $html += "<p style=`"font-weight:600;margin:16px 0 4px`">Last log lines</p><p style=`"margin:0;font-size:13px`">$(@($lines | ForEach-Object { & $esc $_ }) -join '<br>')</p>" }
    if ($links -and $links.Count) {
        $a = foreach ($l in $links.GetEnumerator()) { '<a href="{0}" style="color:#0b5c6b;margin-right:20px">{1}</a>' -f (& $esc $l.Value), (& $esc $l.Key) }
        $html += '<p style="margin:16px 0 0">' + ($a -join ' ') + '</p>'
    }
    [ordered]@{
        message = [ordered]@{ subject = (Limit-TdText $Message.Title 200); body = @{ contentType = 'HTML'; content = "$html</div>" }; toRecipients = @($To | ForEach-Object { @{ emailAddress = @{ address = $_ } } }) }
        saveToSentItems = $true
    }
}

function Send-TdNotification {
    <# Throws on failure so the queue tries again. #>
    param([Parameter(Mandatory)]$Item)
    $Item = $Item | ConvertTo-Json -Depth 8 | ConvertFrom-Json -DateKind String             # Functions hands over tables. This makes them the objects used everywhere else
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
    $m = if ($test) { [pscustomobject]@{ Title = 'Touchdown alerts are working'; Body = 'This is a test. The next message comes when a computer starts its setup.'; Tone = 'good'; Facts = [ordered]@{ Channel = $hook.name; Gets = @(Get-TdProp $hook 'types') -join ', ' }; Lines = @(); Links = $null } } else { Get-TdMessage -Run $Item.Run -Type $Item.Type -Detail $Item.Detail -TimeUtc $Item.TimeUtc -Info (Get-TdProp $Item 'Info') -Wording (Get-TdWording $Item.Type) -Details ((Get-TdProp $hook 'details') -ne $false) }
    if ($again) { $m.Facts['Note'] = 'Sent again by an administrator' }          # so nobody takes it for something new
    $b = switch ($hook.kind) { 'slack' { ConvertTo-TdSlackBody $m } 'email' { ConvertTo-TdEmailBody $m @($hook.to) } default { ConvertTo-TdTeamsBody $m @(Get-TdProp $hook 'mention') } }
    # Email leaves from one mailbox, with the relay's own identity. Exchange decides which mailbox that may be. See Azure\Set-TouchdownMailbox.ps1.
    $where = if ($hook.kind -eq 'email') { @{ Uri = "https://graph.microsoft.com/v1.0/users/$([uri]::EscapeDataString($hook.from))/sendMail"; Headers = @{ Authorization = 'Bearer ' + (Get-TdToken 'https://graph.microsoft.com') } } }
        else { @{ Uri = $hook.url } }
    try {
        [void](Invoke-WebRequest -Method Post @where -Body ([Text.Encoding]::UTF8.GetBytes(($b | ConvertTo-Json -Depth 12 -Compress))) -ContentType 'application/json; charset=utf-8' -TimeoutSec 20)
    } catch {
        # The raw error can contain the webhook address, so it is not logged.
        $code = if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 'no answer' }
        throw "Posting to webhook '$($hook.name)' failed ($code).$(if ($hook.kind -eq 'email' -and $code -in 403, 404) { ' Run Set-TouchdownMailbox.ps1 again. A new permission can take 2 hours to start working.' })"
    }
    $true
}
