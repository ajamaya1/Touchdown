# The data behind the live view.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay

# Who may see this is checked here, not on the page. If Azure's sign-in is ever switched off by mistake, this shows nothing.
$me = Get-TdCaller $Request
if ($me.Code -ne 200) { Push-OutputBinding -Name Response -Value ([HttpResponseContext](New-TdAnswer $me.Code @{ message = $me.Message })); return }
try {
    $runs = @(Get-TdLiveRun -Days 7 -LogRunId ([string]$Request.Query['log']) -All:([string]$Request.Query['all'] -eq '1'))
    if ($me.Role -cne 'admin') { $runs = @($runs | Hide-TdPrivate) }
    $data = @{ serverUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); trouble = Get-TdTrouble; runs = $runs }
    if (Get-TdPushEndpoint) { $data.push = $true }        # tells the page it can ask for instant updates
    $answer = New-TdAnswer 200 $data
} catch {
    Write-Error -ErrorAction Continue "Live view failed: $($_.Exception.Message)"
    $answer = New-TdAnswer 503 @{ message = 'Could not read the live status.' }
}
Push-OutputBinding -Name Response -Value ([HttpResponseContext]$answer)
