# Makes Dev\sample-alerts.json: the nine alerts and "Finished with problems", once with and once without technical details, from a made-up run and the real Get-TdMessage.
param([string]$Repo = (Split-Path $PSScriptRoot))
$env:TOUCHDOWN_TIMEZONE = 'America/Chicago'; $env:TOUCHDOWN_LIVE_URL = 'https://touchdown.contoso.example'
Import-Module "$Repo\Relay\Modules\Touchdown.Relay" -Force
$out = & (Get-Module Touchdown.Relay) {
    $n = 0; $line = { param($Type, $Item, $Status, $Detail, $Utc) $script:n++; [ordered]@{ seq = $script:n; timeUtc = "2026-12-18T$($Utc)Z"; type = $Type; phase = 'desktop'; itemId = $Item; status = $Status; detail = $Detail } }
    $script:n = 0
    $log = @(
        & $line info '' '' 'Security chip (TPM): version 2.0, on.' '15:19:00'
        & $line info '' '' 'Secure Boot is on.' '15:19:10'
        & $line info '' '' "Script 'Contoso time zone' finished: Success." '15:22:00'
        & $line info '' '' "Script 'Contoso printers' finished: Success." '15:23:00'
        & $line info '' '' 'Google Chrome version 143.0.7499.41 is on the computer.' '15:24:00'
        & $line info '' '' 'Contoso VPN is installing.' '15:25:00'
        & $line info '' '' 'Contoso VPN installer ended with code 1603.' '15:28:00'
        & $line info '' '' 'Health: processor 12%, memory 46% used, 402 GB disk free, network 184 Mbps down and 22 Mbps up.' '15:40:00'
        & $line info '' '' 'Disk encryption (BitLocker): done, protection is on.' '15:41:00')
    $good = @($log | Where-Object { $_.detail -notlike 'Contoso VPN*' })
    $check = { param($Id, $Name, $Group, $Setup, $Status) [ordered]@{ id = $Id; name = $Name; required = $true; setup = $Setup; group = $Group; status = $Status } }
    $about = [ordered]@{ manufacturer = 'Contoso'; model = 'Laptop 14'; deviceType = 'laptop'; windows = 'Windows 11 Enterprise 25H2'; build = '26200.1'; groupTag = 'Standard'; email = 'jordan.lee@contoso.example' }
    $all = [ordered]@{}
    foreach ($key in $script:MessageTypes | ForEach-Object { $_; if ($_ -eq 'completed') { 'problems' } }) {
        $type = if ($key -eq 'problems') { 'completed' } else { $key }
        $s = switch ($key) { 'problems' { 'ok', 'late', 'ok', 'ok', 'ok' } 'started' { 'waiting', 'waiting', 'waiting', 'waiting', 'waiting' } { $_ -in 'provisioned', 'continued' } { 'ok', 'ok', 'waiting', 'waiting', 'waiting' } 'overdue' { 'ok', 'late', 'ok', 'ok', 'waiting' } 'failed' { 'ok', 'late', 'ok', 'ok', 'waiting' } 'quiet' { 'ok', 'waiting', 'ok', 'waiting', 'waiting' } default { 'ok', 'ok', 'ok', 'ok', 'ok' } }
        $checks = (& $check m365 'Microsoft 365 Apps' app $true $s[0]), (& $check vpn 'Contoso VPN' app $true $s[1]), (& $check cp 'Company Portal' person $false $s[2]), (& $check teams 'Microsoft Teams' person $false $s[3]), (& $check od 'OneDrive' person $false $s[4])
        $ahead = $type -in 'provisioned', 'continued'; $nobody = $ahead -or $type -eq 'started'; $about.email = if ($ahead) { '' } else { 'jordan.lee@contoso.example' }
        $run = [pscustomobject]@{
            PartitionKey = '00000000-0000-4000-8000-000000000101'; RowKey = '00000000-0000-4000-8000-000000000201'; DeviceName = 'LT-4F7K2M3'; Serial = '4F7K2M3'; User = $(if ($nobody) { '' } else { 'jordan.lee@contoso.example' }); OsBuild = '26200.1'
            ProvisionedUtc = $(if ($ahead) { '2026-12-18T15:49:00Z' } else { '' }); AwayMinutes = $(if ($type -eq 'continued') { 4210 } else { 0 })
            StartedUtc = '2026-12-18T15:18:00Z'; SetupUtc = '2026-12-18T15:18:00Z'; SignedInUtc = $(if ($nobody) { '' } else { '2026-12-18T15:36:00Z' }); LastSeenUtc = '2026-12-18T15:41:00Z'; FinishedUtc = $(if ($type -in 'completed', 'accepted', 'declined') { '2026-12-18T15:49:00Z' } else { '' })
            ChecksJson = ConvertTo-Json @($checks) -Compress; LogJson = ConvertTo-Json @($(if ($type -eq 'started') { @() } elseif ($key -in 'overdue', 'failed', 'problems') { $log } elseif ($type -eq 'quiet') { @($log | Where-Object { $_.detail -notlike '*1603*' }) } else { $good })) -Compress; SetupLogJson = '[]'; AboutJson = (ConvertTo-Json $about -Compress)
            Decision = $(if ($type -eq 'completed') { 'accepted' } else { '' }); AcceptedUtc = $(if ($type -eq 'completed') { '2026-12-18T15:49:00Z' } else { '' }); PolicyName = 'Computer use policy'; RecordId = $(if ($type -eq 'completed') { 'TD-202612-00000000000000000001' } else { '' }); DeclineCount = 0 }
        $policy = if ($type -in 'accepted', 'declined') { [pscustomobject]@{ name = 'Computer use policy'; decidedUtc = '2026-12-18T15:49:00Z'; reason = $(if ($type -eq 'declined') { 'I want to ask my manager first.' } else { '' }); timesDeclined = [int]($type -eq 'declined') } }
        $record = if ($policy) { 'TD-202612-00000000000000000001' } else { '' }; $utc = switch ($type) { 'started' { '2026-12-18T15:18:00Z' } 'overdue' { '2026-12-18T17:18:00Z' } 'failed' { '2026-12-20T15:18:00Z' } 'quiet' { '2026-12-18T16:12:00Z' } 'continued' { '2026-12-21T14:05:00Z' } default { '2026-12-18T15:49:00Z' } }
        $pair = [ordered]@{}
        foreach ($d in $true, $false) {
            $m = Get-TdMessage -Run $run -Type $type -TimeUtc $utc -Info (New-TdMessageInfo -Run $run -Type $type -Policy $policy -RecordId $record) -Details $d
            $pair[$(if ($d) { 'full' } else { 'plain' })] = $m
        }
        $all[$key] = $pair
    }
    $all
}
$out | ConvertTo-Json -Depth 12 | Set-Content "$Repo\Dev\sample-alerts.json" -Encoding utf8NoBOM
