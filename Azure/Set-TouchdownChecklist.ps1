#Requires -Version 7.4
#Requires -Modules Az.Accounts
<#
  Checks a checklist and publishes it. Computers pick it up the next time they ask. No rebuild needed.
  The one it replaces is kept in the same container, under history. To go back, download that copy and publish it again.

  Check only:  Set-TouchdownChecklist.ps1 -CheckOnly
  Publish:     Set-TouchdownChecklist.ps1 -StorageName touchdownrecab12cd34
  Computers refuse an online checklist that opens programs or runs tasks the built-in one does not have. So this compares the two.
  The built-in one is the last package you built here (Output\Touchdown-PlatformScript.ps1). Is something else on your computers? Say so with
  -BuiltInPath, and give the touchdown.json or the Touchdown-PlatformScript.ps1 that is on them.
  The built-in one is uploaded too, as builtin.json, because the builder page compares with it. Run this again after you build a new package.
  Did somebody publish a newer one in the Configurator since your file was last changed? Then this asks before it replaces that one. -Force does not ask.
  Use this script instead of editing the file in the Azure portal: only this keeps the copy that lets a policy record show the exact text later.

  Policy is a document behind a link? Upload the same file here too, so each record can keep a copy of it:
               Set-TouchdownChecklist.ps1 -StorageName touchdownrecab12cd34 -PolicyFile .\Policy.pdf
#>
[CmdletBinding(DefaultParameterSetName = 'Upload')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Upload')][Parameter(Mandatory, ParameterSetName = 'Policy')][ValidatePattern('^[a-z0-9]{3,24}$')][string]$StorageName,      # "Records" at the end of Deploy-TouchdownRelay.ps1
    [Parameter(ParameterSetName = 'Upload')][Parameter(ParameterSetName = 'Check')][string]$Path = "$PSScriptRoot\..\touchdown.json",
    [Parameter(ParameterSetName = 'Upload')][Parameter(ParameterSetName = 'Check')][string]$BuiltInPath,      # the checklist your computers already have. Left out: from the last package built here, or touchdown.json when there is none
    [Parameter(ParameterSetName = 'Upload')][switch]$Force,      # replaces a newer checklist from the Configurator without asking
    [Parameter(Mandatory, ParameterSetName = 'Policy')][ValidatePattern('\.(pdf|docx|doc|html|htm|txt)$')][string]$PolicyFile,
    [Parameter(Mandatory, ParameterSetName = 'Check')][switch]$CheckOnly
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\Lib\Touchdown.Build.ps1"; . "$PSScriptRoot\Touchdown.Deploy.ps1"; . "$PSScriptRoot\Touchdown.Checklist.ps1"

if (-not $PolicyFile) {
    $text = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $Path).Path)
    $built = Select-TdBuiltInPath -Path $Path -BuiltInPath $BuiltInPath -Root (Resolve-Path "$PSScriptRoot\..").Path
    Write-Host "Comparing with the built-in checklist in $($built.Path)"
    # Computers ignore the relay address in an online checklist, so that placeholder does not matter here.
    $problems = @(Test-TdConfigText $text "$PSScriptRoot\..\touchdown.schema.json" "$PSScriptRoot\..\Client\Checks" (Get-TdBuiltInText $built.Path) | Where-Object { $_ -notlike 'relayUrl is still the placeholder*' })
    if (($text -replace '(?m)^\s*"relayUrl".*$') -match 'CHANGE-ME') { $problems += 'A web address still says CHANGE-ME.' }
    $problems += @(Get-TdPictureProblem $text)
    if ($text.Length -gt 200KB) { $problems += 'The file is larger than 200 KB.' }
    if ($problems.Count) { $problems | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }; throw 'The checklist has problems. Nothing was published.' }
    if ($built.Same) { Write-Warning 'This checklist could only be compared with itself. If you added a button that opens a program, something that opens by itself, or a scheduled task, computers will refuse it. To be sure, give the checklist they already have with -BuiltInPath.' }
    else { Write-Host 'The checklist is good.' }
    if ($CheckOnly) { return }
}

if (-not (Get-AzContext)) { Connect-AzAccount | Out-Null }
Start-TdRight -Suffix ($StorageName -replace '^touchdownrec')          # your account gets access to the checklist only while this runs
try {
if ($PolicyFile) {
    $file = Get-Item -LiteralPath $PolicyFile
    if ($file.Length -gt 20MB) { throw 'The document is larger than 20 MB.' }
    $note = Get-TdPolicyFileNote $file.Name; if ($note) { Write-Warning $note }
    $bytes = [IO.File]::ReadAllBytes($file.FullName)
    $name = 'policies/' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() + $file.Extension.ToLowerInvariant()
    $r = Invoke-TdBlob $StorageName Put $name -Header @{ 'If-None-Match' = '*' } -Body $bytes
    if ($r.Code -notin 201, 409) { throw "The document could not be uploaded. $(Get-TdStorageProblem $r.Code)" }
    "The document is online as $name."; return
}

$done = Publish-TdChecklist -Storage $StorageName -Text $text -BuiltInText (Get-TdBuiltInText $built.Path) -Same:$built.Same -Written (Get-Item -LiteralPath $Path).LastWriteTimeUtc -Force:$Force
if (-not $done.Changed) { 'This checklist is online already. Nothing to do.'; return }
"Published. Computers get it the next time they ask, after a minute at most.$(if ($done.Copy) { " The one before is kept as $($done.Copy)." })"
} finally { Stop-TdRight }
