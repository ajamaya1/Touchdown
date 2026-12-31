# Adds a place alerts go to, or changes one. The link goes to Key Vault and never comes back. Admins only.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
Push-OutputBinding -Name Response -Value ([HttpResponseContext](Invoke-TdPlaceSave $Request))
