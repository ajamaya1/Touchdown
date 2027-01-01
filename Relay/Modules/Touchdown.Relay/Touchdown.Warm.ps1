<#
  Touchdown.Warm.ps1
  Makes the relay ready right after it started, so the first computer does not wait for that. Part of Touchdown.Relay.psm1. Called by the function Warm.
  The first report after a start is slow, because PowerShell prepares every command at its first use, and the relay has no tokens and no connections yet.
  Nothing is written anywhere, and every part may fail: the first report then does it, as before.
#>

function Get-TdCodeText {
    <# One line for the log: which version this code is. From the file VERSION that is uploaded with it, and not from the setting TOUCHDOWN_VERSION: Azure has that one before the code.
       Setup's check looks for this line, so keep the words the same as in Get-TdRunningVersion (Azure\Touchdown.Health.ps1). Nothing when the package has no such file. #>
    $v = try { [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'VERSION')).Trim() } catch { '' }
    if ($v -match '\A\d{1,4}\.\d{1,4}\.\d{1,4}\z') { "Running Touchdown $v." }
}

function Initialize-TdRelay {
    <# Uses once what every report needs. Returns what did not work, for the log. #>
    $try = { param($What, [scriptblock]$Do) try { [void](& $Do) } catch { "$What ($($_.Exception.Message))" } }
    & $try 'the token for Graph' { Get-TdToken 'https://graph.microsoft.com' }
    & $try 'the table' { Get-TdRun 'relay' 'trouble' }                                    # also gets the token for storage
    & $try 'the queues' { Get-TdQueueCount 'touchdown-notify'; Get-TdQueueCount 'touchdown-history' }
    & $try 'the alert places' { Get-TdWebhook }
    & $try 'Key Vault' { Get-TdToken 'https://vault.azure.net' }
    & $try 'the certificate check' { $ca = Get-TdTrustedCa; if ($ca.Count) { Test-TdClientCertificate ([Convert]::ToBase64String($ca[0].RawData)) $ca } }          # not the certificate of a computer, so the answer is no
    & $try 'a made-up report' {
        # Through the same steps as a real one, up to where a real one is saved.
        $now = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); $id = [guid]::Empty.ToString()
        $event = { param($Seq, $Type, $Item, $Status) @{ seq = $Seq; type = $Type; timeUtc = $now; itemId = $Item; status = $Status; detail = 'Warm-up' } }
        $report = ConvertFrom-TdReport (@{ schema = 1; runId = $id; startedUtc = $now; user = ''; items = @(@{ id = 'a'; name = 'Warm-up'; required = $true }); events = @((& $event 1 'started' '' ''), (& $event 2 'check' 'a' 'ok'), (& $event 3 'completed' '' '')) } | ConvertTo-Json -Depth 5)
        $u = Update-TdRun -Previous $null -Report $report -Device ([pscustomobject]@{ id = $id; deviceName = 'Warm-up'; serialNumber = ''; userPrincipalName = '' }) -DeviceId $id -NowUtc $now
        foreach ($e in $report.Events) { foreach ($t in @(Get-TdMessageType $u.Run $e)) { New-TdMessageInfo -Run $u.Run -Type $t -Seq $e.Seq } }
        ConvertTo-TdHistoryRow -Run $u.Run -Events $report.Events -NowUtc $now | ConvertTo-Json -Depth 5; Get-TdMessageRun $u.Run | ConvertTo-Json -Depth 8
    }
}
