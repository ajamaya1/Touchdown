#Requires -Version 7.4
#Requires -Modules Az.Accounts
<#
  Checks a checklist and puts it online. Computers pick it up the next time they ask. No rebuild needed.
  The one it replaces is kept in the same container, under history. To go back, download that copy and upload it again.

  Check only:  Set-TouchdownChecklist.ps1 -CheckOnly
  Upload:      Set-TouchdownChecklist.ps1 -StorageName touchdownrecab12cd34
  Computers refuse an online checklist that opens programs or runs tasks the built-in one does not have. So this compares the two.
  The built-in one is the last package you built here (Output\Touchdown-PlatformScript.ps1). Is something else on your computers? Say so with
  -BuiltInPath, and give the touchdown.json or the Touchdown-PlatformScript.ps1 that is on them.
  The built-in one is uploaded too, as builtin.json, because the builder page compares with it. Run this again after you build a new package.
  Use this script instead of editing the file in the Azure portal: only this keeps the copy that lets a policy record show the exact text later.

  Policy is a document behind a link? Upload the same file here too, so each record can keep a copy of it:
               Set-TouchdownChecklist.ps1 -StorageName touchdownrecab12cd34 -PolicyFile .\Policy.pdf
#>
[CmdletBinding(DefaultParameterSetName = 'Upload')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Upload')][Parameter(Mandatory, ParameterSetName = 'Policy')][ValidatePattern('^[a-z0-9]{3,24}$')][string]$StorageName,      # "Records" at the end of Deploy-TouchdownRelay.ps1
    [Parameter(ParameterSetName = 'Upload')][Parameter(ParameterSetName = 'Check')][string]$Path = "$PSScriptRoot\..\touchdown.json",
    [Parameter(ParameterSetName = 'Upload')][Parameter(ParameterSetName = 'Check')][string]$BuiltInPath,      # the checklist your computers already have. Left out: from the last package built here, or touchdown.json when there is none
    [Parameter(Mandatory, ParameterSetName = 'Policy')][ValidatePattern('\.(pdf|docx|doc|html|htm|txt)$')][string]$PolicyFile,
    [Parameter(Mandatory, ParameterSetName = 'Check')][switch]$CheckOnly
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\Lib\Touchdown.Build.ps1"

if (-not $PolicyFile) {
    $text = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $Path).Path)
    $built = Select-TdBuiltInPath -Path $Path -BuiltInPath $BuiltInPath -Root (Resolve-Path "$PSScriptRoot\..").Path
    Write-Host "Comparing with the built-in checklist in $($built.Path)"
    # Computers ignore the relay address in an online checklist, so that placeholder does not matter here.
    $problems = @(Test-TdConfigText $text "$PSScriptRoot\..\touchdown.schema.json" "$PSScriptRoot\..\Client\Checks" (Get-TdBuiltInText $built.Path) | Where-Object { $_ -notlike 'relayUrl is still the placeholder*' })
    if (($text -replace '(?m)^\s*"relayUrl".*$') -match 'CHANGE-ME') { $problems += 'A web address still says CHANGE-ME.' }
    if ($text.Length -gt 200KB) { $problems += 'The file is larger than 200 KB.' }
    if ($problems.Count) { $problems | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }; throw 'The checklist has problems. Nothing was uploaded.' }
    if ($built.Same) { Write-Warning 'This checklist could only be compared with itself. If you added a button that opens a program, something that opens by itself, or a scheduled task, computers will refuse it. To be sure, give the checklist they already have with -BuiltInPath.' }
    else { Write-Host 'The checklist is good.' }
    if ($CheckOnly) { return }
}

if (-not (Get-AzContext)) { Connect-AzAccount | Out-Null }
$tok = (Get-AzAccessToken -ResourceUrl 'https://storage.azure.com/').Token
if ($tok -isnot [securestring]) { $tok = ConvertTo-SecureString $tok -AsPlainText -Force }
$base = "https://$StorageName.blob.core.windows.net/touchdown-config"
function Invoke-Blob($Method, $Name, $Header = @{}, $Body) {
    $a = @{ Method = $Method; Uri = "$base/$Name"; Authentication = 'Bearer'; Token = $tok; SkipHttpErrorCheck = $true; Headers = @{ 'x-ms-version' = '2020-12-06' } + $Header }
    if ($null -ne $Body) { $a.Body = $Body; $a.ContentType = 'application/json; charset=utf-8'; $a.Headers['x-ms-blob-type'] = 'BlockBlob' }
    Invoke-WebRequest @a
}

if ($PolicyFile) {
    $file = Get-Item -LiteralPath $PolicyFile
    if ($file.Length -gt 20MB) { throw 'The document is larger than 20 MB.' }
    $note = Get-TdPolicyFileNote $file.Name; if ($note) { Write-Warning $note }
    $bytes = [IO.File]::ReadAllBytes($file.FullName)
    $name = 'policies/' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() + $file.Extension.ToLowerInvariant()
    $r = Invoke-Blob Put $name @{ 'If-None-Match' = '*' } $bytes
    if ($r.StatusCode -notin 201, 409) { throw "The upload failed (HTTP $($r.StatusCode))." }
    "The document is online as $name."; return
}

# The builder page compares with this one. A checklist that was only compared with itself never replaces one that is there.
$r = Invoke-Blob Put 'builtin.json' $(if ($built.Same) { @{ 'If-None-Match' = '*' } } else { @{} }) ([Text.Encoding]::UTF8.GetBytes((Get-TdBuiltInText $built.Path)))
if ($r.StatusCode -notin 201, 409, 412) { throw "The built-in checklist could not be uploaded (HTTP $($r.StatusCode)). Nothing else was changed. New permissions can take a few minutes to start working." }

$bytes = [Text.Encoding]::UTF8.GetBytes($text)
$now = Invoke-Blob Get 'touchdown.json'
if ($now.StatusCode -eq 200) {
    $old = $now.RawContentStream.ToArray()
    if ([Convert]::ToBase64String($old) -ceq [Convert]::ToBase64String($bytes)) { 'This checklist is already online. Nothing to do.'; return }
    # Named by when it was uploaded and its contents, so running this twice keeps one copy.
    $copy = 'history/touchdown-{0}-{1}.json' -f ([DateTimeOffset]::Parse([string]@($now.Headers['Last-Modified'])[0], [Globalization.CultureInfo]::InvariantCulture)).UtcDateTime.ToString('yyyyMMdd-HHmmss'), [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($old)).Substring(0, 8).ToLowerInvariant()
    $keep = @{ 'If-None-Match' = '*' }; $who = [string]@($now.Headers['x-ms-meta-who'])[0]; if ($who) { $keep['x-ms-meta-who'] = $who }      # who put that one online on the builder page
    $r = Invoke-Blob Put $copy $keep $old
    if ($r.StatusCode -notin 201, 409) { throw "Could not keep a copy of the current checklist (HTTP $($r.StatusCode)). Nothing was changed." }
    $only = @{ 'If-Match' = [string]@($now.Headers['ETag'])[0] }          # stops if someone else changed it in between
}
elseif ($now.StatusCode -eq 404) { $copy = ''; $only = @{ 'If-None-Match' = '*' } }
else { throw "Azure said no (HTTP $($now.StatusCode)). New permissions can take a few minutes to start working." }

$r = Invoke-Blob Put 'touchdown.json' $only $bytes
if ($r.StatusCode -in 409, 412) { throw 'Someone else changed the checklist just now. Nothing was changed. Run this again.' }
if ($r.StatusCode -ne 201) { throw "The upload failed (HTTP $($r.StatusCode))." }
"Uploaded. Computers get it the next time they ask, after a minute at most.$(if ($copy) { " The one before is kept as $copy." })"
