<#
  Start-Touchdown.ps1
  The checklist window. A scheduled task runs this as the person signing in.

  -Force   show the window now, even if this person already finished (testing)
  -Reset   forget this person's progress and start over
  -DryRun  do not report anything
  -Root    where Touchdown lives
#>
[CmdletBinding()]
param([string]$Root, [switch]$Force, [switch]$Reset, [switch]$DryRun, [string]$StatePath = "$env:LOCALAPPDATA\Touchdown\state.json")
$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = $PSScriptRoot }       # Windows PowerShell 5.1 leaves $PSScriptRoot empty inside param() when a task starts this file

$failed = @{}; $inARow = @{}
function Save-Error {
    # Nobody sees this window's errors, so leave them where IT can find them. The first one of a run starts the file again.
    param($Problem)
    try {
        [void](New-Item -ItemType Directory "$env:LOCALAPPDATA\Touchdown" -Force); $file = "$env:LOCALAPPDATA\Touchdown\error.txt"
        $text = "$([DateTime]::UtcNow.ToString('o')) $($Problem | Out-String)$($Problem.ScriptStackTrace)`r`n"
        if ($failed.Count -le 1) { [IO.File]::WriteAllText($file, $text) } else { [IO.File]::AppendAllText($file, $text) }
    } catch { }
}
trap { $failed['the end'] = $true; Save-Error $_; break }

# Windows uses these accounts during first setup. They are not a person.
if ($env:USERNAME -match '^(defaultuser\d+|WDAGUtilityAccount)$') { return }

$mutex = New-Object Threading.Mutex $false, 'Local\Touchdown'
try { $mine = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $mine = $true }
if (-not $mine) { return }       # already open

. "$PSScriptRoot\Touchdown.Checks.ps1"
. "$PSScriptRoot\Touchdown.Config.ps1"
$config = Get-TdActiveConfig $Root      # what is on this computer already. The sender does the downloading
$drop   = Join-Path $Root 'Drop'
$token  = [string](Get-TdProp (Get-ItemProperty 'HKLM:\SOFTWARE\Touchdown' -ErrorAction SilentlyContinue) 'ResetToken' '')

if ($Reset -and (Test-Path -LiteralPath $StatePath)) { Remove-Item -LiteralPath $StatePath -Force; Remove-Item -LiteralPath "$StatePath.bak", "$StatePath.tmp" -Force -ErrorAction SilentlyContinue }
$isNew = -not (Test-Path -LiteralPath $StatePath)
$state = Read-TdState -Path $StatePath -Config $config -ResetToken $token
. "$PSScriptRoot\Touchdown.Window.ps1"

$saved = @{ Ok = $true; Note = $true }          # did the last save, and the last note, work out?
function Send-Note {
    param($Note)
    if ($DryRun) { return }
    try { Write-TdDrop -Folder $drop -State $state -Event $Note; $saved.Note = $true } catch { $saved.Note = $false }      # reporting must never break the window
}

function Save-Progress {
    # A full disk or a locked file must not end the window or lose an answer. It is tried again on the next tick.
    try { Save-TdState $state $StatePath; $saved.Ok = $true } catch { $saved.Ok = $false }
}

function Send-Answer {
    # A yes or no to the policy stays in the progress file until its note for the sender is really there. If not now, then a bit later or at the next sign-in.
    param([int]$Tries = 1)
    if ($DryRun) { $state.PSObject.Properties.Remove('unsentAnswers'); Save-Progress; return }
    for ($n = 1; $true; $n++) {
        Save-Progress
        if (Send-TdAnswer -State $state -Folder $drop) { Save-Progress; return }
        if ($n -ge $Tries) { break }; Start-Sleep -Milliseconds 200
    }
    if (-not $saved.Ok -and $Tries -gt 1) { try { Write-EventLog -LogName Application -Source Touchdown -EventId 1004 -EntryType Warning -Message "An answer to the policy ($(@($state.unsentAnswers)[-1].type), $(@($state.unsentAnswers)[-1].timeUtc)) could not be handed over or kept. They are asked again at the next sign-in." } catch { } }
}
function Send-Accepted {
    # Their yes, once. Then a sign-out with the window still open loses nothing.
    param([int]$Tries = 1)
    if (-not (Get-TdProp $state 'acceptedUtc') -or (Get-TdProp $state 'acceptSent')) { return }
    $state | Add-Member -NotePropertyName acceptSent -NotePropertyValue $true -Force; $state.PSObject.Properties.Remove('doneSent')          # a policy that came later: the window closes again
    [void](Add-TdAnswer $state 'accepted' (Get-TdAcceptNote $config $state) (Get-TdPolicyDetail $config $state)); Send-Answer $Tries
}
function Send-Done {
    # Only marked when everything is handed over. Otherwise it is told at the next sign-in.
    param([string]$Detail)
    Send-Note ([pscustomobject]@{ type = 'done'; detail = $Detail })          # always last: the sender tidies up after this
    if ($saved.Note -and -not @(Get-TdProp $state 'unsentAnswers' @()).Count) { $state | Add-Member -NotePropertyName doneSent -NotePropertyValue $true -Force; $state.PSObject.Properties.Remove('finishUnsent') }
    Save-Progress
}
function Send-Leftover {
    # What did not get out last time: an answer, or the end of a setup when they signed out or shut down with the finished window open.
    if ($DryRun) { return }
    if (Get-TdProp $config 'accept') { Send-Accepted 5 }
    if (@(Get-TdProp $state 'unsentAnswers' @()).Count) { Send-Answer 5 }
    $end = Get-TdProp $state 'finishUnsent'
    if ($end) { Send-Note ([pscustomobject]@{ type = 'completed'; timeUtc = $end }) }          # the sender skips it when it knows already
    if ($state.result -eq 'completed' -and -not (Test-TdNeedsAccept $config $state) -and -not (Get-TdProp $state 'doneSent') -and ($end -or (Get-TdProp $state 'acceptedUtc'))) { Send-Done 'Signed out with the window open.' }
}
Send-Leftover

$only = $state.result -eq 'completed'          # setup was done before, so just the policy is left
if ($only -and -not (Test-TdNeedsAccept $config $state)) {
    if (-not $Force) { return }
    $state = New-TdState -Config $config -ResetToken $token; $isNew = $true; $only = $false
}
# They closed it or declined, and are still in the same sign-in. Ask again next time, not every few minutes.
$signIn = Get-TdSignIn
if ($state.result -eq 'completed' -and -not $Force -and (Test-TdAskedAlready $state $signIn)) { return }
if (@($state.items.PSObject.Properties | Where-Object { $_.Value.status -ne 'waiting' }).Count -eq 0 -and -not $state.overdueSent) { $isNew = $true }

# Say hello right away, before the window opens, so IT sees this person land.
if (-not $only) { Add-TdUsedTime $state -Opened }
Save-Progress
Send-Note ([pscustomobject]@{ type = $(if ($isNew) { 'started' } else { 'resumed' }) })

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
Set-TdAppName
$view = New-TdWindow -Config $config -State $state -Folder $Root
$w = $view.Window
$view.Report = { param($Note) Save-Progress; Send-Note $Note }

# The checks run on their own thread so the window never freezes. Hung: checks that never answered. They come last, and after three times not at all.
$hung = [hashtable]::Synchronized(@{})
$newWorker = {
    $script:shared = [hashtable]::Synchronized(@{ Ready = $null; Stop = $false; Results = $null; About = $null; Beat = 0; At = '' })
    $script:rs = [RunspaceFactory]::CreateRunspace(); $rs.Open()
    $script:worker = [PowerShell]::Create(); $worker.Runspace = $rs
    [void]$worker.AddScript({
        param($Shared, $Config, $Lib, $Scripts, $Hung)
        . $Lib
        $about = Get-TdAbout; $Shared.About = $about; $round = 0
        while (-not $Shared.Stop) {
            $Shared.Beat++; $Shared.At = ''
            if (++$round % 6 -eq 0) {
                $net = Get-TdNetworkWord
                if ($net -ne $about.Rows['Network']) {
                    $about = [pscustomobject]@{ Person = $about.Person; Mail = $about.Mail; Rows = $about.Rows }
                    $rows = [ordered]@{}; foreach ($k in $about.Rows.Keys) { $rows[$k] = $about.Rows[$k] }
                    $rows['Network'] = $net; $about.Rows = $rows; $Shared.About = $about
                }
            }
            $r = @{}
            foreach ($i in $Config.items) {
                if ($Shared.Stop) { break }
                if ($Hung[$i.id]) { $r[$i.id] = New-TdResult $false 'Windows did not answer.'; continue }
                $Shared.At = $i.id; $r[$i.id] = Test-TdItem -Item $i -ScriptFolder $Scripts; $Shared.Beat++
            }
            $Shared.At = ''
            # Things we open for them, once Windows has finished getting the app ready for this person.
            $Shared.Ready = @($Config.items | Where-Object { (Get-TdProp $_ 'autoOpen') -and -not $r[$_.id].Ok } | Where-Object { Get-AppxPackage -Name $_.autoOpen -ErrorAction SilentlyContinue | Where-Object Status -eq 'Ok' } | ForEach-Object { $_.id })
            if ($Shared.Stop) { break }
            $Shared.Results = $r
            foreach ($i in $Config.items) {
                if ($Shared.Stop) { break }
                if ($Hung[$i.id] -notin 1, 2) { continue }
                $Shared.At = $i.id; $x = Test-TdItem -Item $i -ScriptFolder $Scripts; $Hung.Remove($i.id); $Shared.Beat++; $late = @{}; foreach ($k in $r.Keys) { $late[$k] = $r[$k] }; $late[$i.id] = $x; $r = $late; $Shared.Results = $r
            }
            for ($n = 0; $n -lt $Config.timing.checkSeconds * 4 -and -not $Shared.Stop; $n++) { $Shared.Beat++; Start-Sleep -Milliseconds 250 }
        }
    }).AddArgument($shared).AddArgument($config).AddArgument("$PSScriptRoot\Touchdown.Checks.ps1").AddArgument((Join-Path $Root 'Checks')).AddArgument($hung)
}
. $newWorker
$startChecks = { if (-not $clock.Checking) { $clock.Checking = $true; [void]$worker.BeginInvoke() } }
$watchChecks = {
    # A question to Windows can hang for good. Then this thread is left behind and a new one goes on with the other checks, so the time limits keep counting.
    if (-not $clock.Checking) { return }
    $awake = Get-TdAwakeSeconds
    if ($null -eq $clock.Beat -or $shared.Beat -ne $clock.Beat) { $clock.Beat = $shared.Beat; $clock.BeatAt = $awake; return }
    if ($awake - $clock.BeatAt -lt $script:HangSeconds) { return }
    $at = $shared.At; $clock.Left = $true; $shared.Stop = $true; [void]$worker.BeginStop($null, $null)          # waiting for it here would freeze the window too
    if ($at) { $hung[$at] = 1 + [int]$hung[$at] }
    $name = if ($at) { @($config.items | Where-Object { $_.id -eq $at })[0].name } else { 'Windows' }
    Send-Note ([pscustomobject]@{ type = 'info'; detail = "Touchdown had a problem with the checks. It carries on. $name gave no answer for $([Math]::Max(1, [int]($script:HangSeconds / 60))) minutes." })
    . $newWorker; $clock.Beat = $null; $clock.Checking = $false; & $startChecks
}

$openItem = {
    <# Opens something on its own thread. One at a time. #>
    param($Item, [bool]$ByHand)
    if ($clock.Job) { return $false }
    $space = [RunspaceFactory]::CreateRunspace(); $space.ApartmentState = 'STA'; $space.Open()
    $ps = [PowerShell]::Create(); $ps.Runspace = $space
    [void]$ps.AddScript({ param($Lib, $Fix) . $Lib; $ok = Open-TdFix $Fix; [pscustomobject]@{ Ok = [bool]$ok; Error = "$script:OpenError" } }).AddArgument("$PSScriptRoot\Touchdown.Checks.ps1").AddArgument($Item.fix)
    $clock.Job = @{ Ps = $ps; Space = $space; Item = $Item; ByHand = $ByHand; Since = [DateTime]::UtcNow; Slow = $false; Handle = $ps.BeginInvoke() }
    $view.Opening = $Item.id
    $true
}
$view.Open = $openItem
$view.LinkOpened = {
    <# Reads the policy file for its fingerprint, on its own thread. #>
    param([string]$Url)
    if ($clock.Link) { return }
    $ps = [PowerShell]::Create()
    [void]$ps.AddScript({ param($A, $B, $Url) . $A; . $B; Get-TdLinkHash $Url }).AddArgument("$PSScriptRoot\Touchdown.Checks.ps1").AddArgument("$PSScriptRoot\Touchdown.Config.ps1").AddArgument($Url)
    $clock.Link = @{ Ps = $ps; Handle = $ps.BeginInvoke() }
}
$takeLinkHash = {
    # The answer, once it is there. Wait is how long we may still wait for it.
    param([int]$Wait)
    $l = $clock.Link; if (-not $l -or -not $l.Handle.AsyncWaitHandle.WaitOne($Wait)) { return }
    $sha = try { [string]@($l.Ps.EndInvoke($l.Handle))[-1] } catch { '' }
    $l.Ps.Dispose(); $clock.Link = $null
    $state | Add-Member -NotePropertyName policySha256 -NotePropertyValue $sha -Force
}

$safely = {
    # One part of the work below. When it fails, the window and the other parts go on, and IT hears about it once.
    param([string]$Part, [scriptblock]$Do)
    try { & $Do; $inARow[$Part] = 0 } catch {
        $inARow[$Part] = 1 + [int]$inARow[$Part]
        if (-not $failed[$Part]) {
            $failed[$Part] = $true; Save-Error $_
            Send-Note ([pscustomobject]@{ type = 'info'; detail = "Touchdown had a problem with $Part. It carries on. $($_.Exception.GetBaseException().Message)" })
        }
        # Without these two there is nothing on screen to answer. After 10 seconds, stop: the sender starts a fresh window.
        if ($Part -in 'drawing the window', 'showing the window' -and $inARow[$Part] -ge 20) { throw }
    }
}

$clock = @{ Checking = $false; Job = $null; Tries = @{}; Link = $null; Net = $null; Looked = $false; Opened = $false; Seen = $null; Desk = $null; Begin = [DateTime]::UtcNow }
$tick = {
    & $safely 'the details on the left' {
        $a = $shared.About
        if ($a) {
            $shared.About = $null; Set-TdAbout $a
            $net = [string]$a.Rows['Network']; $on = if ($net) { $net -ne 'No internet' } else { $clock.Net }      # the network name stays on this computer
            if ($null -ne $clock.Net -and $on -ne $clock.Net) { Send-Note ([pscustomobject]@{ type = 'info'; detail = $(if ($on) { 'Back online.' } else { 'Lost the internet connection.' }) }) }
            $clock.Net = $on
        }
    }
    & $safely 'counting the time' {
        # Only time that the computer is on and awake counts. Saved every minute, so a restart loses no more than that.
        if ($state.result -ne 'completed') {
            Add-TdUsedTime $state
            if (-not $clock.Kept) { $clock.Kept = [DateTime]::UtcNow }
            if ([Math]::Abs(([DateTime]::UtcNow - $clock.Kept).TotalSeconds) -ge 60) { $clock.Kept = [DateTime]::UtcNow; Save-Progress }
        }
    }
    & $safely 'the results of the checks' {
        $r = $shared.Results
        if ($r) {
            $shared.Results = $null
            $notes = @(Update-TdState -State $state -Config $config -Results $r)
            if ($state.result -eq 'completed') { foreach ($i in $config.items) { if ($r[$i.id].Ok) { $state.items.($i.id).status = 'ok' } } }   # tidies the finish screen
            if (@($notes | Where-Object { $_.type -eq 'completed' }).Count) { $state | Add-Member -NotePropertyName finishUnsent -NotePropertyValue ([DateTime]::UtcNow.ToString('o')) -Force }      # until the window is closed. Send-Leftover uses it
            if ($notes.Count) { Save-Progress; foreach ($n in $notes) { Send-Note $n } }
            foreach ($n in $notes) {
                $try = if ($n.type -eq 'check' -and $n.status -eq 'ok') { $clock.Tries[$n.itemId] }
                if ($try -and $try.Count) { Send-Note ([pscustomobject]@{ type = 'info'; detail = "Touchdown opened $(@($config.items | Where-Object { $_.id -eq $n.itemId })[0].name) for the person$(if ($try.Count -gt 1) { " (try $($try.Count))" }). It is open and loaded." }) }
            }
            if (-not $clock.Looked) {
                $clock.Looked = $true; $left = @($config.items | Where-Object { $state.items.($_.id).status -ne 'ok' } | ForEach-Object { $_.name })
                if ($left.Count) { Send-Note ([pscustomobject]@{ type = 'info'; detail = "First look done. Still waiting for: $($left -join ', ')." }) }
            }
        }
    }
    & $safely 'watching the checks' { if ($clock.Checking) { & $watchChecks } }
    & $safely 'opening things by itself' {
        if ($clock.Opened -and $shared.Ready) {
            foreach ($i in @($config.items | Where-Object { $_.id -in $shared.Ready })) {
                $shared.Ready = $null
                if ($state.items.($i.id).everOk) { continue }          # it has been open and loaded once, so leave it closed
                $try = $clock.Tries[$i.id]
                if (-not $try) {
                    $try = $clock.Tries[$i.id] = @{ Count = 0; Next = [DateTime]::MinValue; Said = '' }
                }
                if ([DateTime]::UtcNow -ge $try.Next -and (& $openItem $i $false)) { $try.Count++ }
            }
        }
    }
    & $safely 'opening something' {
        $job = $clock.Job; if ($job -and $job.ByHand) { Set-TdBusy 60 }          # it stays in front when it opens
        if ($job -and $job.Handle.IsCompleted) {
            $clock.Job = $null; $name = $job.Item.name
            try { $did = @($job.Ps.EndInvoke($job.Handle))[-1] } catch { $did = [pscustomobject]@{ Ok = $false; Error = $_.Exception.GetBaseException().Message } }
            $job.Ps.Dispose(); $job.Space.Dispose()
            $try = $clock.Tries[$job.Item.id]
            if ($try) { $wait = Get-TdOpenWait $try.Count $did.Ok; $try.Next = if ($wait -lt 0) { [DateTime]::MaxValue } else { [DateTime]::UtcNow.AddSeconds($wait) } }
            if ($did.Ok) {
                if (-not $job.ByHand) { Send-Note ([pscustomobject]@{ type = 'info'; detail = "$name`: Windows started it$(if ($try.Count -gt 1) { " (try $($try.Count))" }). Waiting for it to load." }) }
            } else {
                $again = $try -and $wait -ge 0          # only things Touchdown opens by itself are tried again
                $row = $view.Rows[$job.Item.id]; if ($row) { $row.Note.Text = if ($again) { "It didn't open. Touchdown keeps trying." } else { $script:NotYetNote } }
                $why = if ($did.Error) { "Windows said: $($did.Error)" } else { 'It is not on the computer yet.' }
                if ($job.ByHand -or -not $try -or $try.Said -ne $why) { Send-Note ([pscustomobject]@{ type = 'info'; detail = "$name did NOT work. $why$(if ($again) { ' Trying again.' })" }); if ($try) { $try.Said = $why } }
            }
        } elseif ($job -and -not $job.Slow -and ([DateTime]::UtcNow - $job.Since).TotalSeconds -ge 45) {
            $job.Slow = $true; Send-Note ([pscustomobject]@{ type = 'info'; detail = "$($job.Item.name): Windows has not answered for 45 seconds. Still waiting." })
            $row = $view.Rows[$job.Item.id]; if ($row) { $row.Note.Text = 'Windows is still getting this ready. It opens by itself.' }
        } elseif ($job -and ([DateTime]::UtcNow - $job.Since).TotalSeconds -ge 180) {
            # That request is stuck for good. Leave it behind and ask again, or nothing would ever be tried a second time.
            $clock.Job = $null; [void]$job.Ps.BeginStop($null, $null)
            $try = $clock.Tries[$job.Item.id]; if ($try) { $try.Next = if ($try.Count -ge 10) { [DateTime]::MaxValue } else { [DateTime]::UtcNow } }
            $again = $try -and $try.Count -lt 10
            $row = $view.Rows[$job.Item.id]; if ($row -and -not $again) { $row.Note.Text = "It didn't open. Give it a few minutes and try again." }
            Send-Note ([pscustomobject]@{ type = 'info'; detail = "$($job.Item.name) did NOT work. Windows did not answer for 3 minutes.$(if ($again) { ' Trying again.' })" })
        }
        if (-not $clock.Job) { Clear-TdBusyNote }
    }
    & $safely 'the policy file' { & $takeLinkHash 0 }
    & $safely 'the policy answer' {
        # The fingerprint of the policy file belongs with the answer. It gets 8 seconds.
        $yes = Get-TdProp $state 'acceptedUtc'
        if ($yes -and -not $clock.Yes) { $clock.Yes = $true; Save-Progress }          # kept right away, before those 8 seconds
        if ($yes -and (-not $clock.Link -or ([DateTime]::UtcNow - ([DateTimeOffset]$yes).UtcDateTime).TotalSeconds -ge 8)) { Send-Accepted }
        if (@(Get-TdProp $state 'unsentAnswers' @()).Count -and (-not $clock.Again -or [Math]::Abs(([DateTime]::UtcNow - $clock.Again).TotalSeconds) -ge 5)) { $clock.Again = [DateTime]::UtcNow; Send-Answer }
    }
    if (-not $saved.Ok) { Save-Progress }
    & $safely 'drawing the window' { Update-TdWindow }
    if ($clock.Opened) { & $safely 'coming back in front' { Update-TdFront } }
    & $safely 'showing the window' {
        if (-not $clock.Opened) {
            # Never cover the Windows setup screens. At the desktop, wait for waitForProcess if there is one. If it never opens, show up anyway.
            $now = [DateTime]::UtcNow
            & $safely 'finding the desktop' { if (-not $clock.Desk -and ((Test-TdDesktop) -or ((Test-TdSessionProcess 'explorer') -and ($now - $clock.Begin).TotalMinutes -ge 60))) { $clock.Desk = $now } }
            $wait = $config.timing.waitForProcess
            & $safely 'the program it waits for' { if (-not $clock.Seen -and (-not $wait -or (Test-TdSessionProcess $wait))) { $clock.Seen = $now } }
            # When only the policy is left there is nothing to wait for.
            $ready = $clock.Desk -and ($only -or ($clock.Seen -and ($now - $clock.Seen).TotalSeconds -ge $config.timing.openDelaySeconds))
            if ($Force -or $ready -or ($clock.Desk -and ($now - $clock.Desk).TotalMinutes -ge $config.timing.openAnywayMinutes)) { $w.Show(); $clock.Opened = $true; & $startChecks; Send-Note ([pscustomobject]@{ type = 'info'; detail = 'The window is on screen.' }) }
        }
    }
}

$w.Add_Closed({
    $shared.Stop = $true; $out = $false
    if ($state.result -ne 'completed') { Send-Note ([pscustomobject]@{ type = 'paused'; detail = "$(if ($view.Pressed) { "Clicked '$(if ($view.Stuck) { 'Close for now' } else { 'Finish later' })'." } else { 'The window was closed.' }) It comes back at the next sign-in." }) }
    elseif (Test-TdNeedsAccept $config $state) {
        $out = $view.Declined -and (Test-TdSignOutOnDecline $config)
        # When they are signed out, do not count this sign-in as asked: if the sign-out is stopped, the window comes back.
        if (-not $out) { $state | Add-Member -NotePropertyName askedSignIn -NotePropertyValue $signIn -Force }
        if ($view.Declined) {
            $answer = Add-TdAnswer $state 'declined' (Get-TdDeclineNote $config $state) (Get-TdPolicyDetail $config $state $view.Reason); Save-Progress          # kept first
            & $takeLinkHash 8000          # the window is already gone, so nobody sees this wait
            $answer.policy = Get-TdPolicyDetail $config $state $view.Reason; Clear-TdPolicyOpened $state
            Send-Answer 5
        } else { Send-Note ([pscustomobject]@{ type = 'paused'; detail = 'Closed without accepting. The policy comes back at the next sign-in.' }) }
        Save-Progress
    }
    else {
        if (-not (Get-TdProp $state 'acceptSent')) { Save-Progress; & $takeLinkHash 8000; Send-Accepted 5 } elseif (@(Get-TdProp $state 'unsentAnswers' @()).Count) { Send-Answer 5 }
        Send-Done $(if ($view.Pressed) { '' } else { 'Closed with the X.' })
    }
    for ($n = 0; -not $saved.Ok -and $n -lt 5; $n++) { Start-Sleep -Milliseconds 200; Save-Progress }
    if ($out -and -not $DryRun) { Invoke-TdSignOut }          # last: the answer is handed over by now
    $timer.Stop()
    [Windows.Threading.Dispatcher]::CurrentDispatcher.BeginInvokeShutdown('Background')
})

if (-not $only) { & $startChecks }          # otherwise the window comes first: the checks slow it down
Update-TdWindow
$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(500)
$timer.Add_Tick($tick)
$timer.Start()
[Windows.Threading.Dispatcher]::Run()

$shared.Stop = $true; $mutex.ReleaseMutex()
# A check that hangs can't be stopped. Then this program ends without waiting for it.
$end = $worker.BeginStop($null, $null); if (-not $clock.Left -and $end.AsyncWaitHandle.WaitOne(10000)) { $worker.Dispose(); $rs.Dispose() } else { [Environment]::Exit(0) }
