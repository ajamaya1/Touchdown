#Requires -Version 7.5
#Requires -Modules Az.Accounts
<#
  Makes someone an admin of the Touchdown builder page. For the first admin, or when every admin is locked out.
  After that, admins add each other on the page itself.

  Yourself:       Set-TouchdownAdmin.ps1 -StorageName touchdownrecab12cd34
  Someone else:   ... -User sam@contoso.com
  The list is damaged and nobody gets in:  ... -StartOver      (keeps the damaged one, and starts a new list with one admin)

  You need to be able to write in the container touchdown-config. The person who ran Deploy-TouchdownRelay.ps1 can.
  An Azure owner can give themselves that right: Storage Blob Data Contributor, on that container only.
  The person must also be able to open the page: Entra, Enterprise applications, Touchdown live view, Users and groups.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-z0-9]{3,24}$')][string]$StorageName,      # "Records" at the end of Deploy-TouchdownRelay.ps1
    [ValidatePattern('^[^@\s,;<>"/?]+@[^@\s,;<>"/?]+$')][string]$User,                    # the name they sign in with. Left out: you
    [switch]$StartOver
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Touchdown.Deploy.ps1"
function Get-Token($For) { $t = (Get-AzAccessToken -ResourceUrl $For).Token; if ($t -is [securestring]) { $t } else { ConvertTo-SecureString $t -AsPlainText -Force } }

if (-not (Get-AzContext)) { Connect-AzAccount | Out-Null }
$who = if ($User) { 'users/' + [uri]::EscapeDataString($User) } else { 'me' }
$status = 0
$person = Invoke-RestMethod "https://graph.microsoft.com/v1.0/${who}?`$select=id,userPrincipalName" -Authentication Bearer -Token (Get-Token 'https://graph.microsoft.com') -SkipHttpErrorCheck -StatusCodeVariable status
if ($status -eq 404) { throw "There is nobody called $User in your company. Use the name they sign in with." }
if ($status -ne 200) { throw "Could not look up the person in Entra (HTTP $status). Nothing was changed." }

$tok = Get-Token 'https://storage.azure.com/'
$now = Invoke-TdConfigFile $StorageName $tok 'access.json'
if ($now.StatusCode -eq 403) { throw 'You cannot open the container touchdown-config. Give yourself Storage Blob Data Contributor on that container, wait a few minutes and run this again.' }
if ($now.StatusCode -notin 200, 404) { throw "Azure said no (HTTP $($now.StatusCode)). Nothing was changed." }

$list = $null; $only = @{ 'If-None-Match' = '*' }
if ($now.StatusCode -eq 200) {
    $only = @{ 'If-Match' = [string]@($now.Headers['ETag'])[0] }; $old = $now.RawContentStream.ToArray()
    Import-Module "$PSScriptRoot\..\Relay\Modules\Touchdown.Relay" -Force
    $json = try { [Text.Encoding]::UTF8.GetString($old).TrimStart([char]0xFEFF) | ConvertFrom-Json -AsHashtable -DateKind String } catch { }
    $read = ConvertFrom-TdAccess $json          # the same check as the page
    if ($StartOver) {
        $keep = "access-old/access-$([DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss')).json"
        $r = Invoke-TdConfigFile $StorageName $tok $keep @{ 'If-None-Match' = '*' } $old
        if ($r.StatusCode -ne 201) { throw "Could not keep a copy of the list (HTTP $($r.StatusCode)). Nothing was changed." }
        Write-Host "The old list is kept as $keep."
    }
    elseif ($read.Problems.Count) {
        $read.Problems | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
        throw 'The list is damaged, so nobody can open the page. Nothing was changed. Run this again with -StartOver to keep a copy and start a new list.'
    }
    else { $list = $read.Access | ConvertTo-Json -Depth 5 | ConvertFrom-Json }
}
$new = Add-TdAdminEntry $list $person.userPrincipalName $person.id
if (-not $new.Changed) { "$($person.userPrincipalName) is an admin already. Nothing to do."; return }
$r = Invoke-TdConfigFile $StorageName $tok 'access.json' $only ([Text.Encoding]::UTF8.GetBytes(($new.Access | ConvertTo-Json -Depth 5)))
if ($r.StatusCode -in 409, 412) { throw 'Someone else changed the list just now. Nothing was changed. Run this again.' }
if ($r.StatusCode -ne 201) { throw "The list could not be saved (HTTP $($r.StatusCode))." }
"$($person.userPrincipalName) is an admin now. It works within a minute."
if ($new.Access.people.Count -eq 1) { Write-Warning 'Nobody else is on the list, so only this person can open the live view. Add the others on the builder page.' }
