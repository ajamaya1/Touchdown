# The live view page. Azure asks for the Microsoft sign-in before this runs, and the access list is checked here.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
$answer = if (Test-TdOldPage $Request) { New-TdAnswer 401 @{ message = 'This page is from before an update. Refresh it.' } }          # an old page takes this as "sign in again" and loads itself again
elseif ("$($Request.Url)" -match '/live/+(\?|\z)') { New-TdMoveAnswer $Request }          # the links in the page count from /live, not from /live/
else { New-TdPageAnswer $Request (Join-Path $PSScriptRoot 'index.html') }
Push-OutputBinding -Name Response -Value ([HttpResponseContext]$answer)
