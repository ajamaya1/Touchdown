# Everything the builder page needs to start. Admins only.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
Push-OutputBinding -Name Response -Value ([HttpResponseContext](Invoke-TdBuilder $Request))
