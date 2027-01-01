# The address without anything after it goes to the live page. There is no data in the answer.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
Push-OutputBinding -Name Response -Value ([HttpResponseContext](New-TdMoveAnswer $Request))
