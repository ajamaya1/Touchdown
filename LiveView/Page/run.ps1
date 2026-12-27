# The live view page. Microsoft sign-in is enforced by Azure before this runs.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay
$html = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'index.html'))
Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
    StatusCode = 200; Body = $html; ContentType = 'text/html; charset=utf-8'
    Headers = (Get-TdPageHeader)
})
