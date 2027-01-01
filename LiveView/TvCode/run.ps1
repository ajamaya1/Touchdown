# Takes the 8-digit code of a TV, without a Microsoft sign-in. Says yes or no.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
Push-OutputBinding -Name Response -Value ([HttpResponseContext](Invoke-TdTvCode $Request))
