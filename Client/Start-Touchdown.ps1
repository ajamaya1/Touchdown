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

trap {      # nobody sees this window's errors, so leave them where IT can find them
    try { [void](New-Item -ItemType Directory "$env:LOCALAPPDATA\Touchdown" -Force); [IO.File]::WriteAllText("$env:LOCALAPPDATA\Touchdown\error.txt", "$([DateTime]::UtcNow.ToString('o')) $($_ | Out-String)$($_.ScriptStackTrace)") } catch { }
    break
}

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

if ($Reset -and (Test-Path -LiteralPath $StatePath)) { Remove-Item -LiteralPath $StatePath -Force }
$isNew = -not (Test-Path -LiteralPath $StatePath)
$state = Read-TdState -Path $StatePath -Config $config -ResetToken $token
. "$PSScriptRoot\Touchdown.Window.ps1"
if ($state.result -eq 'completed' -and -not (Test-TdNeedsAccept $config $state)) {
    if (-not $Force) { return }
    $state = New-TdState -Config $config -ResetToken $token; $isNew = $true
}
# They closed it or declined, and are still in the same sign-in. Ask again next time, not every few minutes.
$signIn = Get-TdSignIn
if ($state.result -eq 'completed' -and -not $Force -and (Test-TdAskedAlready $state $signIn)) { return }
if (@($state.items.PSObject.Properties | Where-Object { $_.Value.status -ne 'waiting' }).Count -eq 0 -and -not $state.overdueSent) { $isNew = $true }

function Send-Note {
    param($Note)
    if ($DryRun) { return }
    try { Write-TdDrop -Folder $drop -State $state -Event $Note } catch { }      # reporting must never break the window
}

$saved = @{ Ok = $true }
function Save-Progress {
    # A full disk or a locked file must not end the window or lose an answer. It is tried again on the next tick.
    try { Save-TdState $state $StatePath; $saved.Ok = $true } catch { $saved.Ok = $false }
}

# Say hello right away, before the window opens, so IT sees this person land.
Save-Progress
Send-Note ([pscustomobject]@{ type = $(if ($isNew) { 'started' } else { 'resumed' }) })

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$view = New-TdWindow -Config $config -State $state -Folder $Root
$w = $view.Window
$view.Report = { param($Note) Save-Progress; Send-Note $Note }

# The checks run on their own thread so the window never freezes.
$shared = [hashtable]::Synchronized(@{ Ready = $null; Stop = $false; Results = $null; About = $null })
$rs = [RunspaceFactory]::CreateRunspace(); $rs.Open()
$worker = [PowerShell]::Create(); $worker.Runspace = $rs
[void]$worker.AddScript({
    param($Shared, $Config, $Lib, $Scripts)
    . $Lib
    $about = Get-TdAbout; $Shared.About = $about; $round = 0
    while (-not $Shared.Stop) {
        if (++$round % 6 -eq 0) {
            $net = Get-TdNetworkWord
            if ($net -ne $about.Rows['Network']) {
                $about = [pscustomobject]@{ Person = $about.Person; Mail = $about.Mail; Rows = $about.Rows }
                $rows = [ordered]@{}; foreach ($k in $about.Rows.Keys) { $rows[$k] = $about.Rows[$k] }
                $rows['Network'] = $net; $about.Rows = $rows; $Shared.About = $about
            }
        }
        $r = @{}
        foreach ($i in $Config.items) { if ($Shared.Stop) { break }; $r[$i.id] = Test-TdItem -Item $i -ScriptFolder $Scripts }
        # Things we open for them, once Windows has finished getting the app ready for this person.
        $Shared.Ready = @($Config.items | Where-Object { (Get-TdProp $_ 'autoOpen') -and -not $r[$_.id].Ok } | Where-Object { Get-AppxPackage -Name $_.autoOpen -ErrorAction SilentlyContinue | Where-Object Status -eq 'Ok' } | ForEach-Object { $_.id })
        $Shared.Results = $r
        for ($n = 0; $n -lt $Config.timing.checkSeconds * 4 -and -not $Shared.Stop; $n++) { Start-Sleep -Milliseconds 250 }
    }
}).AddArgument($shared).AddArgument($config).AddArgument("$PSScriptRoot\Touchdown.Checks.ps1").AddArgument((Join-Path $Root 'Checks'))
[void]$worker.BeginInvoke()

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

$clock = @{ Job = $null; Tries = @{}; Link = $null; Front = $null; Net = $null; Looked = $false; Opened = $false; Seen = $null; Desk = $null; Begin = [DateTime]::UtcNow }
$tick = {
    $a = $shared.About
    if ($a) {
        $shared.About = $null; Set-TdAbout $a
        $net = [string]$a.Rows['Network']; $on = if ($net) { $net -ne 'No internet' } else { $clock.Net }      # the network name stays on this computer
        if ($null -ne $clock.Net -and $on -ne $clock.Net) { Send-Note ([pscustomobject]@{ type = 'info'; detail = $(if ($on) { 'Back online.' } else { 'Lost the internet connection.' }) }) }
        $clock.Net = $on
    }
    $r = $shared.Results
    if ($r) {
        $shared.Results = $null
        $notes = @(Update-TdState -State $state -Config $config -Results $r)
        if ($state.result -eq 'completed') { foreach ($i in $config.items) { if ($r[$i.id].Ok) { $state.items.($i.id).status = 'ok' } } }   # tidies the finish screen
        if ($notes.Count) { Save-Progress; foreach ($n in $notes) { Send-Note $n } }
        foreach ($n in $notes) {
            $try = if ($n.type -eq 'check' -and $n.status -eq 'ok') { $clock.Tries[$n.itemId] }
            if ($try -and $try.Count) { Send-Note ([pscustomobject]@{ type = 'info'; detail = "Touchdown did this for them: $(@($config.items | Where-Object { $_.id -eq $n.itemId })[0].name)$(if ($try.Count -gt 1) { " (try $($try.Count))" }). It is open and loaded." }) }
        }
        if (-not $clock.Looked) {
            $clock.Looked = $true; $left = @($config.items | Where-Object { $state.items.($_.id).status -ne 'ok' } | ForEach-Object { $_.name })
            if ($left.Count) { Send-Note ([pscustomobject]@{ type = 'info'; detail = "First look done. Still waiting for: $($left -join ', ')." }) }
        }
    }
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
    $job = $clock.Job
    if ($job -and $job.Handle.IsCompleted) {
        $clock.Job = $null; $name = $job.Item.name
        try { $did = @($job.Ps.EndInvoke($job.Handle))[-1] } catch { $did = [pscustomobject]@{ Ok = $false; Error = $_.Exception.GetBaseException().Message } }
        $job.Ps.Dispose(); $job.Space.Dispose()
        $try = $clock.Tries[$job.Item.id]
        if ($try) { $wait = Get-TdOpenWait $try.Count $did.Ok; $try.Next = if ($wait -lt 0) { [DateTime]::MaxValue } else { [DateTime]::UtcNow.AddSeconds($wait) } }
        if ($did.Ok) {
            $w.Topmost = $true; $clock.Front = [DateTime]::UtcNow          # it may open on top of us
            if (-not $job.ByHand) { Send-Note ([pscustomobject]@{ type = 'info'; detail = "$name`: Windows started it$(if ($try.Count -gt 1) { " (try $($try.Count))" }). Waiting for it to load." }) }
        } else {
            $row = $view.Rows[$job.Item.id]; if ($row) { $row.Note.Text = "It didn't open. Touchdown keeps trying." }
            $why = if ($did.Error) { "Windows said: $($did.Error)" } else { 'It is not on the computer yet.' }
            if ($job.ByHand -or -not $try -or $try.Said -ne $why) { Send-Note ([pscustomobject]@{ type = 'info'; detail = "$name did NOT work. $why Trying again." }); if ($try) { $try.Said = $why } }
        }
    } elseif ($job -and -not $job.Slow -and ([DateTime]::UtcNow - $job.Since).TotalSeconds -ge 45) {
        $job.Slow = $true; Send-Note ([pscustomobject]@{ type = 'info'; detail = "$($job.Item.name): Windows has not answered for 45 seconds. Still waiting." })
        $row = $view.Rows[$job.Item.id]; if ($row) { $row.Note.Text = 'Windows is still getting this ready. It opens by itself.' }
    } elseif ($job -and ([DateTime]::UtcNow - $job.Since).TotalSeconds -ge 180) {
        # That request is stuck for good. Leave it behind and ask again, or nothing would ever be tried a second time.
        $clock.Job = $null; [void]$job.Ps.BeginStop($null, $null)
        $try = $clock.Tries[$job.Item.id]; if ($try) { $try.Next = if ($try.Count -ge 10) { [DateTime]::MaxValue } else { [DateTime]::UtcNow } }
        Send-Note ([pscustomobject]@{ type = 'info'; detail = "$($job.Item.name) did NOT work. Windows did not answer for 3 minutes.$(if (-not $try -or $try.Count -lt 10) { ' Trying again.' })" })
    }
    if ($clock.Front -and ([DateTime]::UtcNow - $clock.Front).TotalSeconds -ge 12) { $w.Topmost = $false; $clock.Front = $null }
    & $takeLinkHash 0
    if (-not $saved.Ok) { Save-Progress }
    if (-not $clock.Job) { Clear-TdBusyNote }
    Update-TdWindow
    if (-not $clock.Opened) {
        # Never cover the Windows setup screens. At the desktop, wait for waitForProcess if there is one. If it never opens, show up anyway.
        $now = [DateTime]::UtcNow
        if (-not $clock.Desk -and ((Test-TdDesktop) -or ((Test-TdSessionProcess 'explorer') -and ($now - $clock.Begin).TotalMinutes -ge 60))) { $clock.Desk = $now }
        $wait = $config.timing.waitForProcess
        if (-not $clock.Seen -and (-not $wait -or (Test-TdSessionProcess $wait))) { $clock.Seen = $now }
        $ready = $clock.Desk -and $clock.Seen -and ($now - $clock.Seen).TotalSeconds -ge $config.timing.openDelaySeconds
        if ($Force -or $ready -or ($clock.Desk -and ($now - $clock.Desk).TotalMinutes -ge $config.timing.openAnywayMinutes)) { $clock.Opened = $true; $w.Show(); Send-Note ([pscustomobject]@{ type = 'info'; detail = 'The window is on screen.' }) }
    }
}

$w.Add_Closed({
    $shared.Stop = $true; $out = $false
    if ($state.result -ne 'completed') { Send-Note ([pscustomobject]@{ type = 'paused'; detail = "$(if ($view.Pressed) { "Clicked 'Finish later'." } else { 'The window was closed.' }) It comes back at the next sign-in." }) }
    elseif (Test-TdNeedsAccept $config $state) {
        $out = $view.Declined -and (Test-TdSignOutOnDecline $config)
        # When they are signed out, do not count this sign-in as asked: if the sign-out is stopped, the window comes back.
        if (-not $out) { $state | Add-Member -NotePropertyName askedSignIn -NotePropertyValue $signIn -Force }
        if ($view.Declined) {
            & $takeLinkHash 8000          # the window is already gone, so nobody sees this wait
            Send-Note ([pscustomobject]@{ type = 'declined'; detail = (Get-TdDeclineNote $config $state); policy = (Get-TdPolicyDetail $config $state $view.Reason) })
            Clear-TdPolicyOpened $state
        } else { Send-Note ([pscustomobject]@{ type = 'paused'; detail = 'Closed without agreeing. It comes back at the next sign-in.' }) }
        Save-Progress
    }
    else {
        if ((Get-TdProp $state 'acceptedUtc') -and -not (Get-TdProp $state 'acceptSent')) { & $takeLinkHash 8000; $state | Add-Member -NotePropertyName acceptSent -NotePropertyValue $true -Force; Save-Progress; Send-Note ([pscustomobject]@{ type = 'accepted'; detail = (Get-TdAcceptNote $config $state); policy = (Get-TdPolicyDetail $config $state) }) }
        Send-Note ([pscustomobject]@{ type = 'done'; detail = $(if ($view.Pressed) { '' } else { 'Closed with the X.' }) })      # always last: the sender tidies up after this
    }
    for ($n = 0; -not $saved.Ok -and $n -lt 5; $n++) { Start-Sleep -Milliseconds 200; Save-Progress }
    if ($out -and -not $DryRun) { Invoke-TdSignOut }          # last: the answer is handed over by now
    $timer.Stop()
    [Windows.Threading.Dispatcher]::CurrentDispatcher.BeginInvokeShutdown('Background')
})

Update-TdWindow
$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(500)
$timer.Add_Tick($tick)
$timer.Start()
[Windows.Threading.Dispatcher]::Run()

$shared.Stop = $true
$worker.Dispose(); $rs.Dispose(); $mutex.ReleaseMutex()
