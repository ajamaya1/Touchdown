# The numbers behind the Metrics page. No names of people or computers are in them, so both roles get the same.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay

$me = Get-TdCaller $Request
if ($me.Code -ne 200) { Push-OutputBinding -Name Response -Value ([HttpResponseContext](New-TdAnswer $me.Code @{ message = $me.Message })); return }
$days = [string]$Request.Query['days']
if ($days -cnotin '1', '7', '30') { Push-OutputBinding -Name Response -Value ([HttpResponseContext](New-TdAnswer 400 @{ message = 'Pick 1, 7 or 30 days.' })); return }
try { $answer = New-TdAnswer 200 (Get-TdMetricsText -Days ([int]$days)) }
catch {
    Write-Error -ErrorAction Continue "Metrics failed: $($_.Exception.Message)"
    $answer = New-TdAnswer 503 @{ message = 'Could not read the numbers.' }
}
Push-OutputBinding -Name Response -Value ([HttpResponseContext]$answer)
