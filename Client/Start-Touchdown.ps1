<#
  Start-Touchdown.ps1
  The checklist window. A scheduled task runs this as the person signing in.

  -Force   show the window now, even if this person already finished (testing)
  -Reset   forget this person's progress and start over
  -DryRun  do not report anything
  -Root    where Touchdown lives
#>
[CmdletBinding()]
param([string]$Root = $PSScriptRoot, [switch]$Force, [switch]$Reset, [switch]$DryRun, [string]$StatePath = "$env:LOCALAPPDATA\Touchdown\state.json")
$ErrorActionPreference = 'Stop'

# Windows uses these accounts during first setup. They are not a person.
if ($env:USERNAME -match '^(defaultuser\d+|WDAGUtilityAccount)$') { return }

$mutex = New-Object Threading.Mutex $false, 'Local\Touchdown'
try { $mine = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $mine = $true }
if (-not $mine) { return }       # already open

. "$PSScriptRoot\Touchdown.Checks.ps1"
$config = Read-TdConfig (Join-Path $Root 'touchdown.json')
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
if (@($state.items.PSObject.Properties | Where-Object { $_.Value.status -ne 'waiting' }).Count -eq 0 -and -not $state.overdueSent) { $isNew = $true }

function Send-Note {
    param($Note)
    if ($DryRun) { return }
    try { Write-TdDrop -Folder $drop -State $state -Event $Note } catch { }      # reporting must never break the window
}

# Say hello right away, before the window opens, so IT sees this person land.
Save-TdState $state $StatePath
Send-Note ([pscustomobject]@{ type = $(if ($isNew) { 'started' } else { 'resumed' }) })

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$w = (New-TdWindow -Config $config -State $state -Folder $Root).Window

# The checks run on their own thread so the window never freezes.
$shared = [hashtable]::Synchronized(@{ Stop = $false; Results = $null; About = $null })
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
        $Shared.Results = $r
        for ($n = 0; $n -lt $Config.timing.checkSeconds * 4 -and -not $Shared.Stop; $n++) { Start-Sleep -Milliseconds 250 }
    }
}).AddArgument($shared).AddArgument($config).AddArgument("$PSScriptRoot\Touchdown.Checks.ps1").AddArgument((Join-Path $Root 'Checks'))
[void]$worker.BeginInvoke()

$clock = @{ Opened = $false; Seen = $null; Begin = [DateTime]::UtcNow }
$tick = {
    $a = $shared.About
    if ($a) { $shared.About = $null; Set-TdAbout $a }
    $r = $shared.Results
    if ($r) {
        $shared.Results = $null
        $notes = @(Update-TdState -State $state -Config $config -Results $r)
        if ($state.result -eq 'completed') { foreach ($i in $config.items) { if ($r[$i.id].Ok) { $state.items.($i.id).status = 'ok' } } }   # tidies the finish screen
        if ($notes.Count) { Save-TdState $state $StatePath; foreach ($n in $notes) { Send-Note $n } }
    }
    Update-TdWindow
    if (-not $clock.Opened) {
        # Wait for Company Portal, then open beside it. If it never opens, show up anyway.
        $now = [DateTime]::UtcNow
        $wait = $config.timing.waitForProcess
        if (-not $clock.Seen -and (-not $wait -or (Test-TdSessionProcess $wait))) { $clock.Seen = $now }
        $ready = $clock.Seen -and ($now - $clock.Seen).TotalSeconds -ge $config.timing.openDelaySeconds
        if ($Force -or $ready -or ($now - $clock.Begin).TotalMinutes -ge $config.timing.openAnywayMinutes) { $clock.Opened = $true; $w.Show() }
    }
}

$w.Add_Closed({
    $shared.Stop = $true
    if ($state.result -ne 'completed') { Send-Note ([pscustomobject]@{ type = 'paused'; detail = 'The window was closed. It comes back at the next sign-in.' }) }
    elseif (Get-TdProp $state 'acceptedUtc') { if (-not $state.acceptSent) { $state | Add-Member -NotePropertyName acceptSent -NotePropertyValue $true -Force; Save-TdState $state $StatePath; Send-Note ([pscustomobject]@{ type = 'accepted'; detail = (Get-TdAcceptNote $config $state) }) } }
    elseif (Test-TdNeedsAccept $config $state) { Send-Note ([pscustomobject]@{ type = 'paused'; detail = 'Closed without agreeing. It comes back at the next sign-in.' }) }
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
