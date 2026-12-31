# The live view page. Azure asks for the Microsoft sign-in before this runs, and the access list is checked here.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
Push-OutputBinding -Name Response -Value ([HttpResponseContext](New-TdPageAnswer $Request (Join-Path $PSScriptRoot 'index.html')))
