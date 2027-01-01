# The numbers behind the Metrics page. No names of people or computers are in them, so both roles get the same.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay

$me = Get-TdCaller $Request
if ($me.Code -ne 200) { Push-OutputBinding -Name Response -Value ([HttpResponseContext](New-TdAnswer $me.Code @{ message = $me.Message })); return }
# ready=1: another page is open, and Metrics may be next. Then the numbers are made ahead of time, and only when they are old. Nobody waits for this answer.
if ([string]$Request.Query['ready'] -ceq '1') {
    try { $answer = New-TdAnswer 200 @{ ready = (Initialize-TdMetrics) } } catch { Write-TdLost $_ 'Metrics, ahead of time'; $answer = New-TdLostAnswer $_ 'Could not read the numbers.' }
    Push-OutputBinding -Name Response -Value ([HttpResponseContext]$answer); return
}
$days = [string]$Request.Query['days']
if ($days -cnotin '1', '7', '30') { Push-OutputBinding -Name Response -Value ([HttpResponseContext](New-TdAnswer 400 @{ message = 'Pick 1, 7 or 30 days.' })); return }
# The last numbers at once, with their age. new=1: the page has those already, and asks for newer ones behind the scenes.
try { $text = Get-TdMetricsText -Days ([int]$days) -New:([string]$Request.Query['new'] -ceq '1'); $answer = Set-TdWallBody (New-TdAnswer 200 '') @{ Text = $text; Gzip = (ConvertTo-TdGzip $text) } $Request.Headers }
catch {
    Write-TdLost $_ 'Metrics'
    $answer = New-TdLostAnswer $_ 'Could not read the numbers.'
}
Push-OutputBinding -Name Response -Value ([HttpResponseContext]$answer)
