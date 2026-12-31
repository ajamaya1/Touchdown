#Requires -Version 7.5
# Runs everything. Exit code 0 means all good.
$ErrorActionPreference = 'Stop'
$bad = 0
foreach ($f in Get-ChildItem (Split-Path $PSScriptRoot) -Filter *.ps1 -Recurse) {
    $e = $null; [void][Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$e)
    if ($e) { $bad++; Write-Host "$($f.Name): $($e[0].Message)" -ForegroundColor Red }
}
& "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -RequiredVersion 3.4.0; `$r = Invoke-Pester '$PSScriptRoot\Client.Tests.ps1' -PassThru; exit `$r.FailedCount"
$bad += $LASTEXITCODE
Import-Module Pester -RequiredVersion 3.4.0
foreach ($t in 'Relay.Tests.ps1', 'Sites.Tests.ps1', 'Report.Tests.ps1', 'Live.Tests.ps1', 'Metrics.Tests.ps1', 'Access.Tests.ps1', 'Alerts.Tests.ps1', 'Azure.Tests.ps1', 'Builder.Tests.ps1', 'Lab.Tests.ps1') { if (Test-Path "$PSScriptRoot\$t") { $bad += (Invoke-Pester "$PSScriptRoot\$t" -PassThru).FailedCount } }
if ($bad) { Write-Host "`n$bad problem(s)." -ForegroundColor Red } else { Write-Host "`nAll tests passed." -ForegroundColor Green }
exit $bad
