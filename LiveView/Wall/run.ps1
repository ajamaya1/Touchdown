# The page for a screen on the wall: counts only. The same sign-in and access list as the live page.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
Push-OutputBinding -Name Response -Value ([HttpResponseContext](New-TdPageAnswer $Request (Join-Path $PSScriptRoot 'index.html')))
