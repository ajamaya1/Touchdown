# One printable policy record. Admins only.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
Push-OutputBinding -Name Response -Value ([HttpResponseContext](Invoke-TdRecord $Request))
