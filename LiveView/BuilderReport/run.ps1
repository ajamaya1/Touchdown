# The report as a file, for the Download button. Admins only.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
Push-OutputBinding -Name Response -Value ([HttpResponseContext](Invoke-TdReportDownload $Request))
