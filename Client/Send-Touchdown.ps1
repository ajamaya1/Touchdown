<#
  Send-Touchdown.ps1
  The background half of Touchdown. A scheduled task runs this as SYSTEM.
  It starts at install, often while the Windows setup screens (ESP) are still up, and reports from then on.
  It keeps going while someone is being set up, then tidies up after itself.

  -Root      where Touchdown lives
  -Once      one pass, then stop (testing)
  -NoCleanup never remove anything (testing)
#>
[CmdletBinding()]
param([string]$Root, [switch]$Once, [switch]$NoCleanup)
$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = $PSScriptRoot }       # Windows PowerShell 5.1 leaves $PSScriptRoot empty inside param() when a task starts this file
trap { try { [IO.File]::WriteAllText("$Root\Logs\sender-error.txt", "$([DateTime]::UtcNow.ToString('o')) $($_ | Out-String)$($_.ScriptStackTrace)") } catch { }; break }
. "$PSScriptRoot\Touchdown.Checks.ps1"
. "$PSScriptRoot\Touchdown.Config.ps1"
. "$PSScriptRoot\Touchdown.Sender.ps1"
. "$PSScriptRoot\Touchdown.SetupLog.ps1"
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$paths  = Get-TdPaths $Root
$built  = Read-TdConfig $paths.Config           # the relay address always comes from here
$config = Get-TdActiveConfig $Root              # the last good online checklist, or the built-in one
foreach ($p in $paths.Drop, $paths.Queue, $paths.Runs, $paths.Logs) { if (-not (Test-Path -LiteralPath $p)) { [void](New-Item -ItemType Directory -Path $p -Force) } }

$marker     = 'HKLM:\SOFTWARE\Touchdown'
# All of these are seconds on $script:Clock. Nobody can set that one back, and Windows does change the real clock during setup.
$tick       = { $script:Clock.Elapsed.TotalSeconds }
$idleSince  = & $tick
$nextSend   = 0
$nextBeat   = $idleSince + 120
$wait       = 5
$lastWarned = ''
$nextLook   = 0
$nextEvents = 0
$nextTold   = 0                                 # Windows tells us about new events itself. At most one look a second for those, and none of that wait for the setup screens
$nextDrop   = 0
$nextQuick  = 0
$nextItems  = 0
$breathe    = 2                                 # seconds from one report to the next, so a busy setup does not flood the relay
$quick      = $true                             # the last look was a quick one
$watch      = $true                             # there is a setup to follow
$nextConfig = 0
$configWait = 1
$step       = ''
$desktop    = $false
$nextGuard  = $idleSince + 60
$begun      = $false
$told       = @{}

$crash = Read-TdCrash $paths                    # why the last one stopped, if it did not mean to
$safely = {
    # One part of a round. Called with a dot, so what it sets stays set. When it fails the other parts go on, and IT hears about it once.
    param([string]$TdPart, [scriptblock]$TdDo)
    $script:Beat.N++; $script:Beat.At = $TdPart
    if ($crash.Part -eq $TdPart -and $TdPart -notin 'the notes from the window', 'sending the reports' -and (& $tick) -lt 3600) { return }      # it never answered last time. The rest goes first now
    try { . $TdDo } catch {
        if (-not $told[$TdPart]) { $told[$TdPart] = $true; Add-TdNews $paths $config "Touchdown had a problem with $TdPart. It carries on. $($_.Exception.GetBaseException().Message)" 'problem' }
    }
}
if (-not $Once) { $guard = Start-TdWatch $script:Beat "$($paths.Logs)\sender-error.txt" }

Save-TdKnownPolicy $paths $built, $config
$repair = { try { [void](Restore-TdRun $paths $config) } catch { } }      # a run whose files were both damaged. When the log is locked, the next round tries again
$first = { Start-TdSetupRun $paths $config; $begun = $true }
. $safely 'the first report' $first; & $repair
if ($crash.Text) { Add-TdNews $paths $config "Touchdown stopped by surprise and started again. $($crash.Text)" 'problem' }
. $safely 'the next step' {
    $done = @(Read-TdRun $paths | Where-Object { $_.result })
    if ($config.runFor -eq 'firstUser' -and $done.Count) { $step = Get-TdNextStep $paths $config $done $false -Active @(Read-TdRun $paths | Where-Object { -not $_.result }) }
}
while ($true) {
    & $repair
    if (-not $begun) { . $safely 'the first report' $first }
    # Someone just signed in or reached the desktop: start the window now. It waits for the desktop, and closes itself if it is already open.
    . $safely 'starting the window' {
        if (-not $Once -and ($desktop -or (Test-TdNewDesktop))) {
            $desktop = $false
            Start-ScheduledTask -TaskPath '\Touchdown\' -TaskName 'Touchdown Window' -ErrorAction SilentlyContinue
            foreach ($t in @(Get-TdProp $config 'startTasks' @())) { Start-ScheduledTask -TaskPath '\' -TaskName $t -ErrorAction SilentlyContinue }
        }
    }
    # Looked up before the notes are read: a window that is gone by now has left all its notes already.
    $gaveUp = @(); $windows = @()
    . $safely 'looking for the window' { $gaveUp = @(if ($config.runFor -eq 'firstUser') { Read-TdRun $paths | Where-Object { $_.result -eq 'failed' } }); $windows = @(Get-TdWindowOwner $gaveUp) }
    # Notes that failed are tried again about every 3 seconds, however often we come by.
    if (-not $script:NoteTries.Count -or (& $tick) -ge $nextDrop) {
        $nextDrop = (& $tick) + 3
        . $safely 'the notes from the window' { if (Receive-TdDrop $paths $config) { $idleSince = & $tick; $nextSend = 0 } }      # fresh news is sent now, even after failed tries
    }
    if ((& $tick) -ge $nextConfig) {
        # The window never waits for this. It uses whatever good copy is here when it opens.
        $new = [pscustomobject]@{ Ok = $false }
        . $safely 'the online checklist' {
            try {
                $new = Update-TdOnlineChecklist $paths $built (Get-TdDeviceCertificate)
                if ($new.Config) {
                    # A window that is already open still talks about the old items.
                    $new.Config | Add-Member -NotePropertyName oldIds -NotePropertyValue @(@($config.items | ForEach-Object { $_.id }) + @(Get-TdProp $config 'oldIds' @()) | Select-Object -Unique)
                    $config = $new.Config; Save-TdKnownPolicy $paths $config
                }
                if ($new.Say) { Add-TdNews $paths $config $new.Say 'checklist' }
            } catch { $new = [pscustomobject]@{ Ok = $false }; Write-TdAudit $paths 'checklist' @{ reason = $_.Exception.Message } }
        }
        # Every 15 minutes. After a failure sooner at first, then less often.
        $configWait = if ($new.Ok) { 15 } else { [Math]::Min($configWait * 2, 15) }
        $nextConfig = (& $tick) + $configWait * 60; if ($new.Ok) { $configWait = 1 }
    }
    if (-not $Once -and -not $script:EventWatch.Count) { . $safely 'listening to the Windows logs' { Start-TdEventWatch } }          # before the first look, so nothing falls in between
    if ($step -ne 'rest') {
        # A new line in a log is read right away and sent first. The full look, at the registry, programs and health, is slower and follows in the next round.
        $from = & $tick; $full = $from -ge $nextLook; $part = ''
        . $safely 'looking for news in the logs' { if ($watch -and ((Test-TdEventTold -Shell) -or ((Test-TdEventTold) -and $from -ge $nextTold -and -not ($full -and $quick)))) { $part = 'events' } elseif ($watch -and $from -ge $nextQuick -and -not ($full -and $quick) -and (Test-TdLogNews -Events:($from -ge $nextEvents))) { $part = if ($from -ge $nextEvents) { 'events' } else { 'ime' } } elseif ($full) { $part = 'all' } }
        if ($part) {
            $quick = $part -ne 'all'; if (-not $quick -and $from -ge $nextItems) { . $safely 'checking the apps' { Update-TdSetupRun $paths $config }; $nextItems = $from + 4 }      # asking about apps is the most work
            . $safely 'the detailed log' { try { Update-TdSetupLog $paths $config -Part $part } catch { $nextQuick = (& $tick) + 2; $script:EventTold = @{}; Write-TdAudit $paths 'log-problem' @{ reason = $_.Exception.Message } } }
            if ($crash.Part -eq 'the detailed log') { $script:EventTold = @{} }          # left out for now, so nothing would take these away
            # Close to real time, but never a burden: Windows tells about its events itself, and Intune's logs are watched, so the full look is only for the rest: the registry, programs and health. The pause is at least 6 times as long as the look took, so looking takes a small part of one processor. A quick computer looks again after 4 seconds, a busy one after up to 15, and one where nothing happened for 2 minutes after 5 or more.
            $now = & $tick; $pause = [Math]::Min(15, 6 * ($now - $from))
            if ($quick) { $nextQuick = [Math]::Max($nextQuick, $now + [Math]::Min(2, 4 * ($now - $from))) }
            if ($part -ne 'ime') { $nextTold = $now + [Math]::Min(3, [Math]::Max(1, $pause)); $nextEvents = $now + [Math]::Max(1, $pause) }
            if (-not $quick) { $nextLook = $now + $(if ($now - $script:LastNews -gt 120) { if (Test-TdPrepared) { 30 } else { [Math]::Max(5, $pause) } } else { [Math]::Max(4, $pause) }) }
        }
    }
    . $safely 'the time limits' { Stop-TdOldRun $paths $config }

    $sent = $false; $now = & $tick; $later = $now -lt $script:LastPost + $breathe
    $hurry = $script:SendNow; if ($hurry) { $script:SendNow = $false; $later = $false; $nextSend = 0 }          # the computer can be off in a second
    . $safely 'sending the reports' {
        if ($now -ge $nextSend -and -not $later) {
            $nextSend = $now + $wait          # when this breaks off, not again at once
            $cert = Get-TdDeviceCertificate; $script:LastSendError = ''
            $sent = Send-TdQueue $paths $config $cert -Now:$hurry
            # Only something the relay refused is left, and that has its own slow retry. The rest goes on as normal. Get-TdNextStep never tidies up while it waits.
            if ($script:OnlyHeld) { $sent = $true }
            if ($sent) { $wait = 5; $lastWarned = ''; $nextSend = 0 }
            else {
                # Offline, or Zscaler is not signed in yet. Wait a little longer each time, up to 5 minutes.
                if ($script:LastSendError -ne $lastWarned) {
                    Write-TdAudit $paths 'send-delayed' @{ reason = $script:LastSendError; hasCertificate = [bool]$cert }
                    $lastWarned = $script:LastSendError
                }
                # Not all computers at the same moment, so up to a fifth sooner.
                $nextSend = (& $tick) + $wait * (Get-Random -Minimum 0.8 -Maximum 1.0); $wait = [Math]::Min($wait * 2, 300)
            }
        }
        elseif ($now -lt $nextSend -and (Test-TdNetBack $config.relayUrl $now)) {
            # The network is back: do not sit out a long wait. Spread a little, because a whole office can come back at once.
            $nextSend = [Math]::Min($nextSend, $now + (Get-Random -Maximum 10.0)); $wait = [Math]::Min($wait, 20)
        }
    }

    $runs     = @(Read-TdRun $paths)
    $active   = @($runs | Where-Object { -not $_.result -and -not (Get-TdProp $_ 'waitingUtc') })          # one that waits for its person does not keep us busy
    $finished = @($runs | Where-Object { $_.result } | Sort-Object finishedUtc)
    $last     = Get-TdMainRun $finished
    $watch    = [bool]@($runs | Where-Object { $_.result -ne 'failed' -and -not (Test-TdRunClosed $config $_) }).Count

    if ($sent -and @($runs | Where-Object { -not (Test-TdRunClosed $config $_) }).Count -and (& $tick) -ge $nextBeat) { $nextBeat = (& $tick) + 120; . $safely 'the sign of life' { Send-TdHeartbeat $paths $config $cert } }

    if ($finished.Count -and -not $NoCleanup) {
        . $safely 'the note for Intune' {
            if (Test-Path $marker) {
                Set-ItemProperty $marker -Name Status -Value $last.result
                Set-ItemProperty $marker -Name FinishedUtc -Value $last.finishedUtc
                Set-ItemProperty $marker -Name User -Value $last.user
            }
        }
    }

    if (-not $Once -and (& $tick) -ge $nextGuard) {
        $nextGuard = (& $tick) + 60
        . $safely 'bringing the window back' { if (Test-TdWindowMissing $config $finished) { Start-ScheduledTask -TaskPath '\Touchdown\' -TaskName 'Touchdown Window' -ErrorAction SilentlyContinue } }
    }

    if ($config.runFor -eq 'firstUser' -and $finished.Count -and -not $NoCleanup) {
        # Setup is done, but the person may still have the window open or have to answer the policy. Stay for that.
        $windows += @($finished | Where-Object { $_.result -eq 'failed' -and $_.runId -notin @($gaveUp | ForEach-Object { $_.runId }) } | ForEach-Object { $_.sid })      # given up on just now: look at their window first
        . $safely 'the next step' { $step = 'stay'; $step = Get-TdNextStep $paths $config $finished $sent -Active $active -Windows $windows }
        if ($step -eq 'stay') { $idleSince = & $tick }
        elseif ($step -in 'tidy', 'giveup') {
            if ($step -eq 'giveup') { Write-TdAudit $paths 'unsent' @{ reason = 'Could not reach the relay for 7 days. This log is the only record.' } }
            Write-TdAudit $paths 'cleanup' @{ result = $last.result }
            $script:Beat.Stop = $true; Stop-TdEventWatch
            & "$PSScriptRoot\Install-Touchdown.ps1" -Cleanup
            return
        }
    }
    if ($Once) { return }
    # Nothing going on for 10 minutes: stop. The task starts us again every 15 minutes and at sign-in.
    if (-not $active.Count -and $sent -and (& $tick) - $idleSince -ge 600) { $script:Beat.Stop = $true; Stop-TdEventWatch; return }
    # A desktop, a note or a new log line does not have to wait for the next round, and that starts as soon as a look or a report is due.
    # The event logs and the desktop are asked once a second, the rest twice. Windows itself tells about a new event, and that is looked at ten times a second.
    for ($n = 1; $n -le 6; $n++) {
        $heard = $false; for ($m = 1; $m -le 5 -and -not $heard; $m++) { Start-Sleep -Milliseconds 100; $heard = try { ((Test-TdEventTold -Shell) -or ((Test-TdEventTold) -and (& $tick) -ge $nextTold)) -and $watch -and $step -ne 'rest' } catch { $false } }          # always asked, so what Windows tells us never piles up
        if ($heard) { break }
        $now = & $tick; $odd = $n % 2
        if (-not $odd -and ($desktop = try { Test-TdNewDesktop } catch { $false })) { break }
        if ($later -and $now -ge $script:LastPost + $breathe) { break }
        if (Test-TdNewNote $paths) { break }
        if ($step -ne 'rest' -and ($now -ge $nextLook -or ($watch -and $now -ge $nextQuick -and $(try { Test-TdLogNews -Events:(-not $odd -and $now -ge $nextEvents) } catch { $false })))) { break }
    }
}
