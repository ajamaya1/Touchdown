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
$idleSince  = [DateTime]::UtcNow
$nextSend   = 0                                 # these are seconds on $script:Clock, which nobody can set back
$nextBeat   = [DateTime]::UtcNow.AddMinutes(2)
$wait       = 5
$lastWarned = ''
$nextLook   = 0
$nextEvents = 0
$nextDrop   = 0
$nextQuick  = 0
$nextItems  = 0
$breathe    = 2                                 # seconds from one report to the next, so a busy setup does not flood the relay
$quick      = $true                             # the last look was a quick one
$watch      = $true                             # there is a setup to follow
$nextConfig = [DateTime]::MinValue
$configWait = 1
$step       = ''
$desktop    = $false
$nextGuard  = [DateTime]::UtcNow.AddMinutes(1)

Save-TdKnownPolicy $paths $built, $config
$repair = { try { [void](Restore-TdRun $paths $config) } catch { } }      # a run whose files were both damaged. When the log is locked, the next round tries again
Start-TdSetupRun $paths $config; & $repair
$done = @(Read-TdRun $paths | Where-Object { $_.result })
if ($config.runFor -eq 'firstUser' -and $done.Count) { $step = Get-TdNextStep $paths $config $done $false -Active @(Read-TdRun $paths | Where-Object { -not $_.result }) }
while ($true) {
    & $repair
    # Someone just signed in or reached the desktop: start the window now. It waits for the desktop, and closes itself if it is already open.
    if (-not $Once -and ($desktop -or (Test-TdNewDesktop))) {
        $desktop = $false
        Start-ScheduledTask -TaskPath '\Touchdown\' -TaskName 'Touchdown Window' -ErrorAction SilentlyContinue
        foreach ($t in @(Get-TdProp $config 'startTasks' @())) { Start-ScheduledTask -TaskPath '\' -TaskName $t -ErrorAction SilentlyContinue }
    }
    # Looked up before the notes are read: a window that is gone by now has left all its notes already.
    $gaveUp = @(if ($config.runFor -eq 'firstUser') { Read-TdRun $paths | Where-Object { $_.result -eq 'failed' } }); $windows = @(Get-TdWindowOwner $gaveUp)
    # Notes that failed are tried again about every 3 seconds, however often we come by.
    if (-not $script:NoteTries.Count -or $script:Clock.Elapsed.TotalSeconds -ge $nextDrop) {
        $nextDrop = $script:Clock.Elapsed.TotalSeconds + 3
        if (Receive-TdDrop $paths $config) { $idleSince = [DateTime]::UtcNow; $nextSend = 0 }      # fresh news is sent now, even after failed tries
    }
    if ([DateTime]::UtcNow -ge $nextConfig) {
        # The window never waits for this. It uses whatever good copy is here when it opens.
        try {
            $new = Update-TdOnlineChecklist $paths $built (Get-TdDeviceCertificate)
            if ($new.Config) {
                # A window that is already open still talks about the old items.
                $new.Config | Add-Member -NotePropertyName oldIds -NotePropertyValue @(@($config.items | ForEach-Object { $_.id }) + @(Get-TdProp $config 'oldIds' @()) | Select-Object -Unique)
                $config = $new.Config; Save-TdKnownPolicy $paths $config
            }
            if ($new.Say) {
                $run = @(Read-TdRun $paths | Where-Object { -not (Test-TdRunClosed $config $_) } | Sort-Object firstSeenUtc)[-1]
                if ($run) { Add-TdEvent $paths $config ([pscustomobject]@{ runId = $run.runId; sid = $run.sid; startedUtc = $run.startedUtc; type = 'info'; timeUtc = (Format-TdTime ([DateTime]::UtcNow)); itemId = ''; status = ''; detail = (Limit-TdText $new.Say 300) }) }
                else { Write-TdAudit $paths 'checklist' @{ reason = $new.Say } }
            }
        } catch { $new = [pscustomobject]@{ Ok = $false }; Write-TdAudit $paths 'checklist' @{ reason = $_.Exception.Message } }
        # Every 15 minutes. After a failure sooner at first, then less often.
        $configWait = if ($new.Ok) { 15 } else { [Math]::Min($configWait * 2, 15) }
        $nextConfig = [DateTime]::UtcNow.AddMinutes($configWait); if ($new.Ok) { $configWait = 1 }
    }
    if ($step -ne 'rest') {
        # A new line in a log is read right away and sent first. The full look, at the registry, programs and health, is slower and follows in the next round.
        $from = $script:Clock.Elapsed.TotalSeconds; $full = $from -ge $nextLook; $part = ''
        if ($watch -and $from -ge $nextQuick -and -not ($full -and $quick) -and (Test-TdLogNews -Events:($from -ge $nextEvents))) { $part = if ($from -ge $nextEvents) { 'events' } else { 'ime' } } elseif ($full) { $part = 'all' }
        if ($part) {
            $quick = $part -ne 'all'; if (-not $quick -and $from -ge $nextItems) { Update-TdSetupRun $paths $config; $nextItems = $from + 4 }      # asking about apps is the most work
            try { Update-TdSetupLog $paths $config -Part $part } catch { $nextQuick = $script:Clock.Elapsed.TotalSeconds + 2; Write-TdAudit $paths 'log-problem' @{ reason = $_.Exception.Message } }
            # Close to real time, but never a burden: the pause is at least twice as long as the look took. A quick computer looks again after 2 seconds, a busy one after up to 5, and so does one where nothing happened for 2 minutes.
            $now = $script:Clock.Elapsed.TotalSeconds; $pause = [Math]::Min(5, 2 * ($now - $from))
            if ($quick) { $nextQuick = [Math]::Max($nextQuick, $now + [Math]::Min(2, $now - $from)) }
            if ($part -ne 'ime') { $nextEvents = $now + [Math]::Max(1, $pause) }
            if (-not $quick) { $nextLook = $now + $(if ($now - $script:LastNews -gt 120) { 5 } else { [Math]::Max(2, $pause) }) }
        }
    }
    Stop-TdOldRun $paths $config

    $cert = Get-TdDeviceCertificate
    $sent = $false; $now = $script:Clock.Elapsed.TotalSeconds; $later = $now -lt $script:LastPost + $breathe
    if ($now -ge $nextSend -and -not $later) {
        $script:LastSendError = ''
        $sent = Send-TdQueue $paths $config $cert
        # Only a refused policy answer is left, and that has its own slow retry. The rest goes on as normal. Get-TdNextStep never tidies up while an answer waits.
        if ($script:OnlyHeld) { $sent = $true }
        if ($sent) { $wait = 5; $lastWarned = '' }
        else {
            # Offline, or Zscaler is not signed in yet. Wait a little longer each time, up to 5 minutes.
            if ($script:LastSendError -ne $lastWarned) {
                Write-TdAudit $paths 'send-delayed' @{ reason = $script:LastSendError; hasCertificate = [bool]$cert }
                $lastWarned = $script:LastSendError
            }
            $nextSend = $script:Clock.Elapsed.TotalSeconds + $wait; $wait = [Math]::Min($wait * 2, 300)
        }
    }

    $runs     = @(Read-TdRun $paths)
    $active   = @($runs | Where-Object { -not $_.result })
    $finished = @($runs | Where-Object { $_.result } | Sort-Object finishedUtc)
    $last     = Get-TdMainRun $finished
    $watch    = [bool]@($runs | Where-Object { $_.result -ne 'failed' -and -not (Test-TdRunClosed $config $_) }).Count

    if ($sent -and @($runs | Where-Object { -not (Test-TdRunClosed $config $_) }).Count -and [DateTime]::UtcNow -ge $nextBeat) { Send-TdHeartbeat $paths $config $cert; $nextBeat = [DateTime]::UtcNow.AddMinutes(2) }

    if ($finished.Count -and -not $NoCleanup -and (Test-Path $marker)) {
        Set-ItemProperty $marker -Name Status -Value $last.result
        Set-ItemProperty $marker -Name FinishedUtc -Value $last.finishedUtc
        Set-ItemProperty $marker -Name User -Value $last.user
    }

    if (-not $Once -and [DateTime]::UtcNow -ge $nextGuard) {
        $nextGuard = [DateTime]::UtcNow.AddMinutes(1)
        if (Test-TdWindowMissing $config $finished) { Start-ScheduledTask -TaskPath '\Touchdown\' -TaskName 'Touchdown Window' -ErrorAction SilentlyContinue }
    }

    if ($config.runFor -eq 'firstUser' -and $finished.Count -and -not $NoCleanup) {
        # Setup is done, but the person may still have the window open or have to answer the policy. Stay for that.
        $windows += @($finished | Where-Object { $_.result -eq 'failed' -and $_.runId -notin @($gaveUp | ForEach-Object { $_.runId }) } | ForEach-Object { $_.sid })      # given up on just now: look at their window first
        $step = Get-TdNextStep $paths $config $finished $sent -Active $active -Windows $windows
        if ($step -eq 'stay') { $idleSince = [DateTime]::UtcNow }
        elseif ($step -in 'tidy', 'giveup') {
            if ($step -eq 'giveup') { Write-TdAudit $paths 'unsent' @{ reason = 'Could not reach the relay for 7 days. This log is the only record.' } }
            Write-TdAudit $paths 'cleanup' @{ result = $last.result }
            & "$PSScriptRoot\Install-Touchdown.ps1" -Cleanup
            return
        }
    }
    if ($Once) { return }
    # Nothing going on for 10 minutes: stop. The task starts us again every 15 minutes and at sign-in.
    if (-not $active.Count -and $sent -and ([DateTime]::UtcNow - $idleSince).TotalMinutes -ge 10) { return }
    # A desktop, a note or a new log line does not have to wait for the next round, and that starts as soon as a look or a report is due.
    # The event logs and the desktop are asked once a second, the rest twice.
    for ($n = 1; $n -le 6; $n++) {
        Start-Sleep -Milliseconds 500; $now = $script:Clock.Elapsed.TotalSeconds; $odd = $n % 2
        if (-not $odd -and ($desktop = Test-TdNewDesktop)) { break }
        if ($later -and $now -ge $script:LastPost + $breathe) { break }
        if (Test-TdNewNote $paths) { break }
        if ($step -ne 'rest' -and ($now -ge $nextLook -or ($watch -and $now -ge $nextQuick -and (Test-TdLogNews -Events:(-not $odd -and $now -ge $nextEvents))))) { break }
    }
}
