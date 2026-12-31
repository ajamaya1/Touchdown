# Shows (GET) and saves (POST) who is an admin and who can only look. Admins only.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
Push-OutputBinding -Name Response -Value ([HttpResponseContext]$(if ($Request.Method -eq 'GET') { Invoke-TdAccessList $Request } else { Invoke-TdAccessChange $Request }))
