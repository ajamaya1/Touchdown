# The data behind the live view.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay

# Who may see this is checked here, not on the page. If Azure's sign-in is ever switched off by mistake, this shows nothing.
$me = Get-TdCaller $Request
if ($me.Code -ne 200) { Push-OutputBinding -Name Response -Value ([HttpResponseContext](New-TdAnswer $me.Code @{ message = $me.Message })); return }
try {
    $role = if ($me.Role -ceq 'admin') { 'admin' } else { 'viewer' }          # each role has its own prepared answer
    $answer = New-TdAnswer 200 (Get-TdLiveText -Role $role -LogRunId ([string]$Request.Query['log']) -All:([string]$Request.Query['all'] -eq '1'))
} catch {
    Write-Error -ErrorAction Continue "Live view failed: $($_.Exception.Message)"
    $answer = New-TdAnswer 503 @{ message = 'Could not read the live status.' }
}
Push-OutputBinding -Name Response -Value ([HttpResponseContext]$answer)
