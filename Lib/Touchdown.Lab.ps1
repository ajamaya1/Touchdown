#Requires -Version 7.4
# Helpers for the scripts in Lab. The ones that only make decisions are tested in Tests\Lab.Tests.ps1.

function Read-TdLab {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path) { return (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -DateKind String) }
    [pscustomobject]@{ tenantId = ''; machines = @(); results = @() }
}
function Save-TdLab { param($Lab, [string]$Path) [void](New-Item -ItemType Directory (Split-Path $Path) -Force); $Lab | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $Path }

function Assert-TdTestTenant {
    <# The lab writes to Autopilot. This stops it from ever touching production by accident. #>
    param([string]$ConnectedTenantId, [string]$WantedTenantId, [string]$ProductionTenantId)
    if ($ConnectedTenantId -ne $WantedTenantId) { throw "Signed in to the wrong tenant ($ConnectedTenantId). Nothing was changed." }
    if ($ProductionTenantId -and $ConnectedTenantId -eq $ProductionTenantId) { throw 'That is the production tenant. The lab only runs in the test tenant.' }
}

function Select-TdAutopilotRecord {
    <# Graph matches part of a serial, so make sure it is exactly this machine. #>
    param([object[]]$Records, [string]$Serial)
    $Records | Where-Object { $_ -and ($_.serialNumber -replace '\s') -eq ($Serial -replace '\s') } | Select-Object -First 1
}

function Get-TdClassicStep {
    <# What a classic Autopilot VM needs next. #>
    param($Record, [string]$GroupTag)
    if (-not $Record) { return 'wait-for-hash' }
    if ($Record.groupTag -cne $GroupTag) { return 'set-tag' }
    if (-not $Record.PSObject.Properties['deploymentProfileAssignmentStatus']) { throw 'Intune did not return the profile status. Read the record from the beta address.' }
    if ("$($Record.deploymentProfileAssignmentStatus)" -notlike 'assigned*') { return 'wait-for-profile' }
    'ready'
}

function Get-TdGate {
    <#
      The go / no-go list. Pure: give it the facts, it gives back the gates.
      Scenario results only count for the version being released.
    #>
    param([string]$Version, [bool]$TestsPassed, [bool]$ConfigOk, [bool]$Signed, [bool]$RelayRefuses, [bool]$BoardLocked, [object[]]$Runs, [object[]]$Scenarios, [object[]]$Results, [string[]]$LabSerials)
    $gate = { param($name, $ok, $detail) [pscustomobject]@{ Gate = $name; Pass = [bool]$ok; Detail = $detail } }
    & $gate 'Automatic tests pass' $TestsPassed ''
    & $gate 'Checklist is valid' $ConfigOk "Version $Version"
    & $gate 'Scripts in the package are signed' $Signed 'Build with -CertificateThumbprint'
    & $gate 'Relay refuses callers with no device certificate' $RelayRefuses ''
    & $gate 'Live view asks for sign-in' $BoardLocked ''

    # A finished run in Azure proves the whole chain: certificate, relay, history.
    $done = @($Runs | Where-Object { $_.EventType -eq 'completed' -and $_.AppVersion -eq $Version -and ($_.Serial -replace '\s') -in @($LabSerials | ForEach-Object { $_ -replace '\s' }) } | Select-Object -ExpandProperty Serial -Unique)
    & $gate 'At least 2 lab machines finished and reported' ($done.Count -ge 2) "$($done.Count) so far on version $Version"
    foreach ($s in $Scenarios) {
        $r = $Results | Where-Object { $_.id -eq $s.id -and $_.version -eq $Version } | Select-Object -Last 1
        & $gate $s.name ($r -and $r.result -eq 'pass') $(if ($r) { "$($r.result) on $($r.date). $($r.note)" } else { 'Not tested on this version' })
    }
}
