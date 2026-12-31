#Requires -Version 7.4
<#
  Turns touchdown.json and the Client folder into Touchdown.intunewin.
  Change the checklist, run this again, and you get a new package.
  It also makes Touchdown-PlatformScript.ps1, which installs the same thing as an Intune platform script.

  -Edit                  open the checklist in Notepad first, and wait until you press Enter
  -RelayUrl              save the relay's address into the checklist
  -Bump                  which part of the version to raise (default Patch)
  -CertificateThumbprint sign the scripts, also the platform script, with a code signing certificate
  -Upload -TenantId      put it in that tenant's Intune (makes the app, or updates the one there)
#>
[CmdletBinding(DefaultParameterSetName = 'Build')]
param(
    [string]$ConfigPath = "$PSScriptRoot\touchdown.json",
    [string]$OutputFolder = "$PSScriptRoot\Output",
    [switch]$Edit,
    [string]$RelayUrl,
    [ValidateSet('None', 'Patch', 'Minor', 'Major')][string]$Bump = 'Patch',
    [string]$CertificateThumbprint,
    [string]$TimestampServer = 'http://timestamp.digicert.com',
    [Parameter(Mandatory, ParameterSetName = 'Upload')][switch]$Upload,
    [Parameter(Mandatory, ParameterSetName = 'Upload')][guid]$TenantId
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Lib\Touchdown.Build.ps1"
. "$PSScriptRoot\Lib\Wingman.Package.ps1"
$ConfigPath = Resolve-TdPath $ConfigPath; $OutputFolder = Resolve-TdPath $OutputFolder

# Notepad can hand the file to a window that is already open and end at once, so its end says nothing.
if ($Edit) { Start-Process notepad.exe "`"$ConfigPath`""; [void](Read-Host 'Change the checklist in Notepad and save it. Then press Enter here to carry on') }

$text = Get-Content -LiteralPath $ConfigPath -Raw
if ($RelayUrl) { $text = Set-TdJsonText $text 'relayUrl' $RelayUrl.TrimEnd('/') }
$old = ($text | ConvertFrom-Json).version
$problems = @(Test-TdConfigText -Text $text -SchemaPath "$PSScriptRoot\touchdown.schema.json" -ChecksFolder "$PSScriptRoot\Client\Checks")
if ($problems.Count) {
    Write-Host "`nThe checklist needs fixing. Nothing was built:" -ForegroundColor Red
    $problems | ForEach-Object { Write-Host "  - $_" }
    exit 1
}
$new  = Get-TdNextVersion $old $Bump
$text = Set-TdJsonText $text 'version' $new

$cert = $null; $stage = Join-Path ([IO.Path]::GetTempPath()) "touchdown-build-$([guid]::NewGuid())"
try {
    [void](New-Item -ItemType Directory $stage)
    Copy-Item "$PSScriptRoot\Client\*" $stage -Recurse
    [IO.File]::WriteAllText("$stage\touchdown.json", $text)
    if ($CertificateThumbprint) {
        $cert = Get-ChildItem Cert:\CurrentUser\My, Cert:\LocalMachine\My -CodeSigningCert | Where-Object Thumbprint -eq $CertificateThumbprint | Select-Object -First 1
        if (-not $cert) { throw 'That code signing certificate is not on this computer.' }
        foreach ($f in Get-ChildItem $stage -Filter *.ps1 -Recurse) { Set-TdSignature $f.FullName $cert $TimestampServer }
    }
    $pkg = New-WingmanIntuneWin -SourceFolder $stage -SetupFile 'Install-Touchdown.ps1' -OutputFolder $OutputFolder -PackageName 'Touchdown'
    $script = New-TdPlatformScript -SourceFolder $stage -OutFile "$OutputFolder\Touchdown-PlatformScript.ps1" -Version $new -Certificate $cert -TimestampServer $TimestampServer
} finally { Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue }

# Only now is the checklist saved, so a failed build never uses up a version number.
[IO.File]::WriteAllText($ConfigPath, $text)
Write-Host "`nBuilt Touchdown $new ($([Math]::Round($pkg.Size / 1KB)) KB): $($pkg.Path)" -ForegroundColor Green
if ($script.TooBig) { Write-Warning "The early install script is too big for Intune: $([Math]::Ceiling($script.Length / 1KB)) KB, and it has to be less than 200 KB. Do not use it. The app package above is fine. A smaller logo.png or icon.png usually fixes this." }
else { Write-Host "Early install script ($([Math]::Round($script.Length / 1KB)) KB, $([Math]::Floor($script.Left / 1KB)) KB left): $($script.FullName)" }
if (-not $CertificateThumbprint) { Write-Host 'Not signed. Fine for testing. Sign it before production.' -ForegroundColor Yellow }

$settings = Get-TdIntuneSetting -Version $new
if (-not $Upload) {
    Write-Host "`nTo add it by hand in Intune (Windows app, Win32):"
    $settings | Format-List | Out-String | Write-Host
    return
}

. "$PSScriptRoot\Lib\Wingman.Graph.ps1"
. "$PSScriptRoot\Lib\Wingman.AppModel.ps1"
. "$PSScriptRoot\Lib\Wingman.Intune.ps1"
Connect-MgGraph -TenantId $TenantId -Scopes 'DeviceManagementApps.ReadWrite.All', 'User.Read' -NoWelcome
$id = Publish-TdApp -PackagePath $pkg.Path -Version $new
Write-Host "Touchdown $new is in Intune (app $id). It is not assigned to anyone by this script." -ForegroundColor Green
