# The wall display for a TV, without a Microsoft sign-in. An empty page: see Touchdown.Tv.ps1.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
Push-OutputBinding -Name Response -Value ([HttpResponseContext](Invoke-TdTvPage (Join-Path $PSScriptRoot '../Wall/index.html') $Request))
