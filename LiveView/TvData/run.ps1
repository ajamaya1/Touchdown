# What an admin chose for a TV that was added, without a Microsoft sign-in. Only its cookie counts.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
Push-OutputBinding -Name Response -Value ([HttpResponseContext](Invoke-TdTvData $Request))
