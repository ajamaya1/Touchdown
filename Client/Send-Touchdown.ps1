<#
  Send-Touchdown.ps1
  The background half of Touchdown. A scheduled task runs this as SYSTEM.
  It keeps going while someone is being set up, then tidies up after itself.

  -Root      where Touchdown lives
  -Once      one pass, then stop (testing)
  -NoCleanup never remove anything (testing)
#>
[CmdletBinding()]
param([string]$Root = $PSScriptRoot, [switch]$Once, [switch]$NoCleanup)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Touchdown.Checks.ps1"
. "$PSScriptRoot\Touchdown.Sender.ps1"
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$paths  = Get-TdPaths $Root
$config = Read-TdConfig $paths.Config
foreach ($p in $paths.Drop, $paths.Queue, $paths.Runs, $paths.Logs) { if (-not (Test-Path -LiteralPath $p)) { [void](New-Item -ItemType Directory -Path $p -Force) } }

$marker     = 'HKLM:\SOFTWARE\Touchdown'
$idleSince  = [DateTime]::UtcNow
$nextSend   = [DateTime]::MinValue
$nextBeat   = [DateTime]::UtcNow.AddMinutes(2)
$wait       = 5
$lastWarned = ''

while ($true) {
    foreach ($e in @(Read-TdDrop $paths $config)) { if ($e) { Add-TdEvent $paths $config $e; $idleSince = [DateTime]::UtcNow } }
    Stop-TdOldRun $paths $config

    $cert = Get-TdDeviceCertificate
    $sent = $false
    if ([DateTime]::UtcNow -ge $nextSend) {
        $script:LastSendError = ''
        $sent = Send-TdQueue $paths $config $cert
        if ($sent) { $wait = 5; $lastWarned = '' }
        else {
            # Offline, or Zscaler is not signed in yet. Wait a little longer each time, up to 5 minutes.
            if ($script:LastSendError -ne $lastWarned) {
                Write-TdAudit $paths 'send-delayed' @{ reason = $script:LastSendError; hasCertificate = [bool]$cert }
                $lastWarned = $script:LastSendError
            }
            $nextSend = [DateTime]::UtcNow.AddSeconds($wait); $wait = [Math]::Min($wait * 2, 300)
        }
    }

    $runs     = @(Read-TdRun $paths)
    $active   = @($runs | Where-Object { -not $_.result })
    $finished = @($runs | Where-Object { $_.result } | Sort-Object finishedUtc)

    if ($sent -and $active.Count -and [DateTime]::UtcNow -ge $nextBeat) { Send-TdHeartbeat $paths $config $cert; $nextBeat = [DateTime]::UtcNow.AddMinutes(2) }

    if ($finished.Count -and -not $NoCleanup -and (Test-Path $marker)) {
        $last = $finished[-1]
        Set-ItemProperty $marker -Name Status -Value $last.result
        Set-ItemProperty $marker -Name FinishedUtc -Value $last.finishedUtc
        Set-ItemProperty $marker -Name User -Value $last.user
    }

    if ($config.runFor -eq 'firstUser' -and $finished.Count -and -not $NoCleanup) {
        $tooOld = ([DateTime]::UtcNow - ([DateTimeOffset]$finished[-1].finishedUtc).UtcDateTime).TotalDays -ge 7
        if ($sent -or $tooOld) {
            if (-not $sent) { Write-TdAudit $paths 'unsent' @{ reason = 'Could not reach the relay for 7 days. This log is the only record.' } }
            Write-TdAudit $paths 'cleanup' @{ result = $finished[-1].result }
            & "$PSScriptRoot\Install-Touchdown.ps1" -Cleanup
            return
        }
    }
    if ($Once) { return }
    # Nothing going on for 10 minutes: stop. The task starts us again every 15 minutes and at sign-in.
    if (-not $active.Count -and $sent -and ([DateTime]::UtcNow - $idleSince).TotalMinutes -ge 10) { return }
    Start-Sleep -Seconds 3
}
