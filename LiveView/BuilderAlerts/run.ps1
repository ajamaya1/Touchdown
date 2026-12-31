# The places alerts go to, and made-up messages for the preview. Never a link. Admins only.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
Push-OutputBinding -Name Response -Value ([HttpResponseContext](Invoke-TdAlerts $Request))
