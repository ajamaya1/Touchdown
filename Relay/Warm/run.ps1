# Azure asks for this address while the relay starts (WEBSITE_WARMUP_PATH), and sends computers only after it got an answer.
# The first call does the work. Others wait for it, without loading anything, and later ones get their answer right away.
# It says nothing about Touchdown, changes nothing and always answers 200. From outside it needs a certificate, like every address of the relay.
param($Request, $TriggerMetadata)
$process = [AppDomain]::CurrentDomain; $mine = $false
[Threading.Monitor]::Enter($process)
try { $ready = $process.GetData('Touchdown.Warm'); if (-not $ready) { $mine = $true; $ready = [Threading.ManualResetEventSlim]::new($false); $process.SetData('Touchdown.Warm', $ready) } }
finally { [Threading.Monitor]::Exit($process) }
if ($mine) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    try {
        Import-Module Touchdown.Relay
        $bad = @(Initialize-TdRelay)
        Write-Host ("$(Get-TdCodeText) Ready for reports after $([int]$clock.Elapsed.TotalSeconds) s.$(if ($bad.Count) { " Not prepared: $($bad -join '; ')." })".Trim())
    } catch { Write-Warning "The relay could not prepare itself: $($_.Exception.Message)" }
    finally { $ready.Set() }
} else { [void]$ready.Wait(20000) }
Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{ StatusCode = 200; Body = 'OK'; ContentType = 'text/plain' })
