# Removes a place alerts go to. Admins only.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
Push-OutputBinding -Name Response -Value ([HttpResponseContext](Invoke-TdPlaceRemove $Request))
