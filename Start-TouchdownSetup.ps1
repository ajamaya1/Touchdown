<#
  Start-TouchdownSetup.ps1
  Sets up Touchdown in your own Azure: one sign-in, a few questions, one yes. Nothing is changed before that yes.
  Easiest: double-click Setup.cmd. Safe to run again at any point. When Touchdown is there already, it offers to update, check, or remove it.

  -Check          is everything working? Changes nothing in Touchdown. Exit code 0 when nothing says FAIL, so it can run on a schedule
  -Update         go straight to the update. There you can also turn digital signage on a TV on or off, and change the own address and the email about problems
  -Remove         go straight to removing Touchdown. It still asks everything
  -TenantId       which company, when your account is in more than one
  -ResourceGroup  another name than rg-touchdown, for a second Touchdown
  -Location       the Azure region, like westeurope. Only for the first run
  -TimeZone       the time zone for the times in alerts, like Europe/Amsterdam. Only for the first run
  -Yes            ask nothing. Only with -Check or -Update, and with -TenantId. It uses the Azure sign-in you have,
                  and gives your account access to the checklist and the alerts while it runs

  This file is also read by the old Windows PowerShell, so that it can say what is missing. Keep it plain.
#>
[CmdletBinding()]
param(
    [switch]$Check, [switch]$Update, [switch]$Remove,
    [string]$TenantId, [string]$ResourceGroup, [string]$Location, [string]$TimeZone,
    [switch]$Yes
)
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSVersion -lt [version]'7.5') {
    Write-Host ''
    Write-Host "Touchdown setup needs PowerShell 7.5 or newer. This is $($PSVersionTable.PSVersion). The new one is free and comes from Microsoft."
    Write-Host 'To get it, run this line, then start Setup again:'
    Write-Host ''
    Write-Host '    winget install Microsoft.PowerShell'
    Write-Host ''
    Write-Host 'Nothing was changed.'
    exit 1
}
$parts = 'Lib\Touchdown.Build.ps1', 'Azure\Touchdown.Graph.ps1', 'Azure\Touchdown.Deploy.ps1', 'Azure\Touchdown.Alerts.ps1', 'Azure\Touchdown.Checklist.ps1', 'Azure\Touchdown.Remove.ps1', 'Azure\Touchdown.Health.ps1', 'Azure\Touchdown.Domain.ps1', 'Azure\Touchdown.Setup.ps1'
$gone = @($parts | Where-Object { -not (Test-Path -LiteralPath (Join-Path $PSScriptRoot $_)) })
if ($gone.Count) {
    Write-Host ''
    Write-Host "Some files of Touchdown are missing: $($gone -join ', ')."
    Write-Host 'Unpack the whole ZIP into a new folder and start Setup from there. Nothing was changed.'
    exit 1
}
foreach ($p in $parts) { . (Join-Path $PSScriptRoot $p) }

$go = if ($Remove) { 'remove' } elseif ($Check) { 'check' } elseif ($Update) { 'update' } else { '' }
exit (Start-TdSetup -Root $PSScriptRoot -Go $go -TenantId $TenantId -ResourceGroup $ResourceGroup -Location $Location -TimeZone $TimeZone -Yes:$Yes)
