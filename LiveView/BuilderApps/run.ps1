# The apps in Intune, to pick from. Admins only. Reads, but changes nothing.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
Push-OutputBinding -Name Response -Value ([HttpResponseContext](Invoke-TdApps $Request))
