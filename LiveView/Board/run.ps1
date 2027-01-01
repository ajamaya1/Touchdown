# The address the live page had before. Links in older alerts, emails and bookmarks still come here. There is no data in the answer.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
Push-OutputBinding -Name Response -Value ([HttpResponseContext](New-TdMoveAnswer $Request))
