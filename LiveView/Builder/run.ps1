# The page where an admin changes the checklist. A viewer goes to the live page.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
Push-OutputBinding -Name Response -Value ([HttpResponseContext](New-TdPageAnswer $Request (Join-Path $PSScriptRoot 'index.html') -Admin))
