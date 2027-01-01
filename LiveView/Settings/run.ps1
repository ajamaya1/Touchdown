# The page was called Settings before and lives at /builder, so people type this. There is no data in the answer.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
Push-OutputBinding -Name Response -Value ([HttpResponseContext](New-TdMoveAnswer $Request -To '/builder'))
