#Requires -Version 7.0
<#
  Wingman.Graph.ps1
  The one call to Microsoft Graph that the upload to Intune uses. The sign-in is in Build-TouchdownPackage.ps1, and only asks for apps in Intune.
#>

Set-StrictMode -Version Latest

# Thin wrapper so tests can mock one function instead of the whole SDK.
function Invoke-WingmanGraph {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('GET','POST','PATCH','DELETE')][string]$Method,
        [Parameter(Mandatory)][string]$Uri,
        [hashtable]$Body
    )
    $params = @{ Method = $Method; Uri = $Uri; OutputType = 'PSObject' }
    if ($Body) {
        $params.Body        = ($Body | ConvertTo-Json -Depth 10)
        $params.ContentType = 'application/json'
    }
    Invoke-MgGraphRequest @params
}
