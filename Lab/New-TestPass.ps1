#Requires -Version 7.4
#Requires -Modules Microsoft.Graph.Authentication
<#
  Makes a fresh Temporary Access Pass for a TEST user and puts it on the clipboard.
  The pass is never shown, logged or saved. It leaves the clipboard after two minutes.
  A person can only have one pass, so the old one is replaced.

  In the VM window: click the password box, then Clipboard > Type clipboard text, then Enter.

  -ProductionTenantId   your real tenant, if you have one. The script refuses to run there
  -WhatIf               check everything, but make nothing
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][guid]$TenantId,
    [Parameter(Mandatory)][ValidatePattern('^[^@\s]+@[^@\s]+$')][string]$User,
    [guid]$ProductionTenantId,
    [ValidateRange(10, 480)][int]$Minutes = 60,
    [ValidateRange(10, 600)][int]$ClipboardSeconds = 120
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\Lib\Touchdown.Lab.ps1"
if (-not (Get-MgContext) -or (Get-MgContext).TenantId -ne "$TenantId") { Connect-MgGraph -TenantId $TenantId -NoWelcome -Scopes 'UserAuthenticationMethod.ReadWrite.All' }
Assert-TdTestTenant (Get-MgContext).TenantId $TenantId $(if ($ProductionTenantId -and $ProductionTenantId -ne [guid]::Empty) { $ProductionTenantId })

$u = "https://graph.microsoft.com/v1.0/users/$([uri]::EscapeDataString($User))/authentication/temporaryAccessPassMethods"
$old = @((Invoke-MgGraphRequest GET $u -OutputType PSObject).value)
if (-not $PSCmdlet.ShouldProcess($User, "Make a new access pass for $Minutes minutes$(if ($old.Count) { ', replacing the old one' })")) { return }

foreach ($o in $old) { Invoke-MgGraphRequest DELETE "$u/$($o.id)" | Out-Null }
$body = @{ lifetimeInMinutes = $Minutes; isUsableOnce = $false } | ConvertTo-Json      # setup asks for a sign-in more than once
$pass = (Invoke-MgGraphRequest POST $u -Body $body -ContentType 'application/json' -OutputType PSObject).temporaryAccessPass

Add-Type -AssemblyName System.Windows.Forms
$data = [Windows.Forms.DataObject]::new()
$data.SetText($pass)
$data.SetData('ExcludeClipboardContentFromMonitorProcessing', [IO.MemoryStream]::new([byte[]](1, 0, 0, 0)))      # keeps it out of clipboard history (Win+V)
[Windows.Forms.Clipboard]::SetDataObject($data, $true)
Write-Host "A new pass is on the clipboard. It works for $Minutes minutes." -ForegroundColor Green
Write-Host 'In the VM window: click the password box, then Clipboard > Type clipboard text, then Enter.'
Write-Host "Do not copy or dictate anything else first. The clipboard is cleared in $ClipboardSeconds seconds."
try { Start-Sleep $ClipboardSeconds } finally {
    if ([Windows.Forms.Clipboard]::GetText() -ceq $pass) { [Windows.Forms.Clipboard]::Clear(); Write-Host 'Clipboard cleared.' }
    $pass = $null
}
