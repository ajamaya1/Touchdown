# Saves, publishes and deletes playlists and groups of displays. Admins only.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
Push-OutputBinding -Name Response -Value ([HttpResponseContext](Invoke-TdLibraryChange $Request))
