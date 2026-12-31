#Requires -Version 7.5
#Requires -Modules Az.Accounts
<#
  Finds policy records and downloads them, for IT, HR or an audit. It only reads. Nothing in Azure is changed.

  The last 30 days:      Get-TouchdownRecord.ps1 -StorageName touchdownrecab12cd34
  One record:            ... -RecordId TD-202612-0123456789ABCDEF0123
  One person:            ... -Person sam@contoso.com
  One computer:          ... -ComputerName LAPTOP-12        or  -Serial 5CG1234567
  Some days:             ... -From 2026-12-01 -To 2026-12-31          (both days count, by when the record arrived)
  Download them too:     ... -Person sam@contoso.com -Save C:\Records
  For another script:    ... -PassThru

  You can combine them. Part of a name or serial number is enough. A search without -From looks at every record there is,
  so give -From when you know roughly when. It opens one file for each record in that time.

  You need the role "Storage Blob Data Reader" on the container policy-records. Being Owner of the subscription is not enough.
  The files hold names and can hold a private reason for declining. Keep the folder somewhere only the right people can open.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-z0-9]{3,24}$')][string]$StorageName,      # "Records" at the end of Deploy-TouchdownRelay.ps1
    [string[]]$RecordId, [string]$Person, [string]$ComputerName, [string]$Serial,
    [string]$From, [string]$To,          # like 2026-12-27
    [string]$Save,                       # a folder. It is made when it is not there
    [switch]$PassThru,                   # gives back the rows instead of showing a table
    [guid]$TenantId                      # when your account is in more than one company
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Touchdown.RecordSearch.ps1"

$fromUtc = ConvertTo-TdSearchDay $From 'From'; $toUtc = ConvertTo-TdSearchDay $To 'To' 1
if ($fromUtc -and $toUtc -and $fromUtc -ge $toUtc) { throw '-From is after -To.' }
if ($RecordId -and ($From -or $To)) { throw 'With -RecordId, leave out -From and -To. The number already says which record it is.' }
foreach ($id in $RecordId) { [void](ConvertTo-TdRecordPath $id) }          # a typing mistake shows before anything else happens
if (-not ($RecordId -or $Person -or $ComputerName -or $Serial -or $fromUtc -or $toUtc)) { $fromUtc = [DateTime]::UtcNow.AddDays(-30); Write-Host 'You gave nothing to search for, so these are the last 30 days.' }

$ctx = Get-AzContext
if (-not $ctx -or ($TenantId -and "$($ctx.Tenant.Id)" -ne "$TenantId")) { $a = @{}; if ($TenantId) { $a.Tenant = "$TenantId" }; Connect-AzAccount @a | Out-Null }

$found = @(Find-TdRecord -StorageName $StorageName -RecordId $RecordId -Person $Person -ComputerName $ComputerName -Serial $Serial -FromUtc $fromUtc -ToUtc $toUtc)
if ($PassThru) { $found } elseif ($found.Count) { $found | Format-Table -AutoSize -Wrap | Out-Host }
Write-Host "Records found: $($found.Count)."
if ($Save -and $found.Count) {
    $folder = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Save); [void](New-Item -ItemType Directory -Path $folder -Force)
    $files = @($found | ForEach-Object { Save-TdRecordFile -StorageName $StorageName -RecordId $_.Record -Folder $folder })
    Write-Host "Files in ${folder}: $($files.Count). Open a .html file to read or print it. They hold personal data."
}
