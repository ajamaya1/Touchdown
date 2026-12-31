#Requires -Version 7.5
#Requires -Modules Az.Accounts
<#
  Answers one question: is this version ready for production?
  It checks what it can by itself, and adds the results you record by hand.

  See what to test:   .\Test-TouchdownReadiness.ps1 -List
  Record a result:    .\Test-TouchdownReadiness.ps1 -Record reboot -Result pass -Note "TD-AP-1219-1"
  Go or no-go:        .\Test-TouchdownReadiness.ps1 -TenantId <test tenant> -SubscriptionId <id> -LiveViewUrl https://touchdown-live-xxxx.azurewebsites.net
#>
[CmdletBinding(DefaultParameterSetName = 'Check')]
param(
    [Parameter(Mandatory, ParameterSetName = 'List')][switch]$List,
    [Parameter(Mandatory, ParameterSetName = 'Record')][string]$Record,
    [Parameter(Mandatory, ParameterSetName = 'Record')][ValidateSet('pass', 'fail')][string]$Result,
    [Parameter(ParameterSetName = 'Record')][string]$Note = '',
    [Parameter(Mandatory, ParameterSetName = 'Check')][guid]$TenantId,
    [Parameter(Mandatory, ParameterSetName = 'Check')][guid]$SubscriptionId,
    [Parameter(Mandatory, ParameterSetName = 'Check')][uri]$LiveViewUrl,
    [Parameter(ParameterSetName = 'Check')][string]$ResourceGroup = 'rg-touchdown'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
. "$root\Lib\Touchdown.Lab.ps1"; . "$root\Lib\Touchdown.Build.ps1"; . "$root\Lib\Wingman.Package.ps1"
$file = "$PSScriptRoot\data\lab.json"; $lab = Read-TdLab $file
$scenarios = Get-Content "$PSScriptRoot\scenarios.json" -Raw | ConvertFrom-Json
$text = Get-Content "$root\touchdown.json" -Raw; $config = $text | ConvertFrom-Json

if ($List) { $scenarios | Format-Table id, name, how -Wrap; return }
if ($Record) {
    if ($Record -notin $scenarios.id) { throw "Unknown test. Choose from: $($scenarios.id -join ', ')" }
    $lab.results = @($lab.results) + [pscustomobject]@{ id = $Record; version = $config.version; result = $Result; date = (Get-Date -Format 'yyyy-MM-dd HH:mm'); by = $env:USERNAME; note = $Note }
    Save-TdLab $lab $file; "Recorded $Record = $Result for version $($config.version)."; return
}

Write-Host 'Running the automatic tests'
& (Get-Process -Id $PID).Path -NoProfile -File "$root\Tests\Run-Tests.ps1" | Out-Null
$testsOk = $LASTEXITCODE -eq 0

$signed = $false; $pkg = "$root\Output\Touchdown.intunewin"
if (Test-Path $pkg) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) "td-ready-$([guid]::NewGuid())"; [void](New-Item -ItemType Directory $tmp)
    try {
        $m = Read-WingmanIntuneWin $pkg
        [void](Export-WingmanIntuneWinContent $pkg "$tmp\e.bin"); [void](Unprotect-WingmanFile "$tmp\e.bin" "$tmp\p.zip" $m.Encryption.EncryptionKey $m.Encryption.MacKey)
        Expand-Archive "$tmp\p.zip" "$tmp\x"
        $same = (Get-Content "$tmp\x\touchdown.json" -Raw | ConvertFrom-Json).version -eq $config.version
        $signed = $same -and -not (Get-ChildItem "$tmp\x" -Filter *.ps1 -Recurse | Where-Object { (Get-AuthenticodeSignature $_.FullName).Status -ne 'Valid' })
    } finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

function Get-Code { param($Uri, $Method = 'Get') try { $s = 0; [void](Invoke-WebRequest $Uri -Method $Method -MaximumRedirection 0 -SkipHttpErrorCheck -ErrorAction SilentlyContinue -TimeoutSec 30 -OutVariable r); if ($r) { [int]$r[0].StatusCode } else { 0 } } catch { 0 } }
$relayOk = (Get-Code "$($config.relayUrl)/events" Post) -eq 403
$boardOk = (Get-Code "$($LiveViewUrl.AbsoluteUri.TrimEnd('/'))/live") -in 302, 401

$ctx = Get-AzContext
if (-not $ctx -or $ctx.Tenant?.Id -ne "$TenantId" -or $ctx.Subscription?.Id -ne "$SubscriptionId") { Connect-AzAccount -Tenant $TenantId -Subscription $SubscriptionId | Out-Null }
$q = Invoke-AzRestMethod -Method POST -Path "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.OperationalInsights/workspaces/touchdown-logs/query?api-version=2017-10-01" `
    -Payload (@{ query = 'TouchdownEvents_CL | where TimeGenerated > ago(30d) and EventType == "completed" | project EventType, AppVersion, Serial' } | ConvertTo-Json)
if ($q.StatusCode -ne 200) { throw "Could not read the history (HTTP $($q.StatusCode))." }
$t = ($q.Content | ConvertFrom-Json).tables[0]
$runs = @(foreach ($r in $t.rows) { $o = [ordered]@{}; for ($i = 0; $i -lt $t.columns.Count; $i++) { $o[$t.columns[$i].name] = $r[$i] }; [pscustomobject]$o })

$problems = @(Test-TdConfigText $text "$root\touchdown.schema.json" "$root\Client\Checks")
$gates = @(Get-TdGate -Version $config.version -TestsPassed $testsOk -ConfigOk (-not $problems.Count) -Signed $signed -RelayRefuses $relayOk -BoardLocked $boardOk `
    -Runs $runs -Scenarios $scenarios -Results @($lab.results) -LabSerials @($lab.machines | ForEach-Object serial))
$gates | Format-Table @{ n = ''; e = { if ($_.Pass) { 'PASS' } else { 'OPEN' } } }, Gate, Detail -Wrap
$open = @($gates | Where-Object { -not $_.Pass }).Count
if ($open) { Write-Host "NOT READY. $open of $($gates.Count) still open." -ForegroundColor Red; exit 1 }
Write-Host "READY. Version $($config.version) passed all $($gates.Count) checks." -ForegroundColor Green
