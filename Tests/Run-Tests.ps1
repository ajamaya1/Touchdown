#Requires -Version 7.5
<#
  Runs everything: each *.Tests.ps1 in this folder. A new one is found by itself. Exit code 0 means all good.
  A skipped test proves nothing, so the end always says how many there were and in which file.

  -Except Client   leave suites out. The client tests open windows, so they cannot run next to a demo window
#>
param([string[]]$Except = @(), [string]$Folder = $PSScriptRoot)
$ErrorActionPreference = 'Stop'
$Except = @($Except -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })          # pwsh -File gives a,b as one word
$no = @($Except | Where-Object { -not (Test-Path -LiteralPath "$Folder\$_.Tests.ps1") }); if ($no.Count) { throw "There is no suite called $($no -join ', '). Nothing was run." }
$all = [Collections.Generic.List[object]]::new(); $bad = 0
$old = 'Client'      # runs in Windows PowerShell, like on a computer

foreach ($f in Get-ChildItem (Split-Path $PSScriptRoot) -Filter *.ps1 -Recurse) {
    $e = $null; [void][Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$e)
    if ($e) { $bad++; Write-Host "$($f.Name): $($e[0].Message)" -ForegroundColor Red }
}
Import-Module Pester -RequiredVersion 3.4.0
foreach ($f in Get-ChildItem $Folder -Filter *.Tests.ps1 | Sort-Object { $_.Name -notlike "$old.*" }, Name) {
    $name = $f.Name -replace '\.Tests\.ps1$'
    if ($name -in $Except) { $all.Add([pscustomobject]@{ Name = $name; Passed = 0; Failed = 0; Skipped = 0; Left = $true }); continue }
    $n = if ($name -eq $old) {
        $last = ''
        & "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -RequiredVersion 3.4.0; `$r = Invoke-Pester '$($f.FullName.Replace("'", "''"))' -PassThru; 'TOTAL ' + `$r.PassedCount + ' ' + `$r.FailedCount + ' ' + (`$r.SkippedCount + `$r.PendingCount)" | ForEach-Object { if ($_ -match '^TOTAL (\d+) (\d+) (\d+)$') { $last = $Matches } else { Write-Host $_ } }
        if ($last) { [int]$last[1], [int]$last[2], [int]$last[3] } else { 0, 1, 0 }          # it stopped before the end
    } else { $r = Invoke-Pester $f.FullName -PassThru; $r.PassedCount, $r.FailedCount, ($r.SkippedCount + $r.PendingCount) }
    if (-not ($n[0] + $n[1] + $n[2])) { $n[1] = 1; Write-Host "$($f.Name) has no tests in it, or could not be read." -ForegroundColor Red }
    $all.Add([pscustomobject]@{ Name = $name; Passed = $n[0]; Failed = $n[1]; Skipped = $n[2]; Left = $false })
}

$sum = { param($k) [int]($all | Measure-Object $k -Sum).Sum }; $bad += & $sum Failed
Write-Host "`nPassed: $(& $sum Passed). Failed: $bad. Skipped: $(& $sum Skipped)." -ForegroundColor $(if ($bad) { 'Red' } elseif (& $sum Skipped) { 'Yellow' } else { 'Green' })
foreach ($x in $all) { if ($x.Failed) { Write-Host "  $($x.Name): $($x.Failed) failed" }; if ($x.Skipped) { Write-Host "  $($x.Name): $($x.Skipped) skipped, so what they test is not proven" }; if ($x.Left) { Write-Host "  $($x.Name): left out with -Except" } }
exit $bad
