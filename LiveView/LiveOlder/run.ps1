# The runs last heard from 7 to 30 days ago. The live page asks for them only when someone picks 30 days.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay

# The same check as the live data, and each role has its own prepared answer.
$me = Get-TdCaller $Request
if ($me.Code -ne 200) { Push-OutputBinding -Name Response -Value ([HttpResponseContext](New-TdAnswer $me.Code @{ message = $me.Message })); return }
try {
    $role = if ($me.Role -ceq 'admin') { 'admin' } else { 'viewer' }
    $answer = New-TdAnswer 200 (Get-TdLiveText -Role $role -Older)
} catch {
    Write-Error -ErrorAction Continue "Older runs failed: $($_.Exception.Message)"
    $answer = New-TdAnswer 503 @{ message = 'Could not read the older setups.' }
}
Push-OutputBinding -Name Response -Value ([HttpResponseContext]$answer)
