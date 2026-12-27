#Requires -Version 7.4
#Requires -Modules Hyper-V, Microsoft.Graph.Authentication
<#
  Builds Hyper-V test machines from your ISO and gets them ready for Autopilot.
  It uses your own sign-in, so no password has to live on the ISO.

  -Mode Classic      your ISO uploads the hash. This script waits for it, sets the group
                     tag, waits for the profile, then restarts the machine into setup.
  -Mode DevicePrep   Autopilot device preparation (v2). It does not use hashes or group
                     tags, so use a plain Windows 11 ISO.

  -HashCsv           Classic only: import hashes from this file, if the ISO does not upload them
  -Resume            carry on with machines already made. Without it, only the new machines are touched
  -Remove            delete the lab machines and their Autopilot records

  Example:
    .\New-TouchdownLab.ps1 -TenantId <test tenant> -IsoPath C:\ISO\my.iso -GroupTag LAB-Touchdown -Count 2 -VMFolder D:\VMs
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High', DefaultParameterSetName = 'New')]
param(
    [Parameter(Mandatory)][guid]$TenantId,
    [guid]$ProductionTenantId,
    [ValidateSet('Classic', 'DevicePrep')][string]$Mode = 'Classic',
    [Parameter(Mandatory, ParameterSetName = 'New')][ValidateScript({ Test-Path -LiteralPath $_ })][string]$IsoPath,
    [Parameter(Mandatory, ParameterSetName = 'New')][string]$VMFolder,
    [string]$GroupTag,
    [Parameter(ParameterSetName = 'New')][ValidateRange(1, 5)][int]$Count = 2,
    [string]$SwitchName = 'Default Switch',
    [int]$MemoryMB = 4096,
    [ValidateRange(40, 500)][int]$DiskGB = 40,
    [string]$HashCsv,
    [int]$WaitMinutes = 90,
    [Parameter(Mandatory, ParameterSetName = 'Resume')][switch]$Resume,
    [Parameter(Mandatory, ParameterSetName = 'Remove')][switch]$Remove
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\Lib\VMPilot.Core.ps1"
. "$PSScriptRoot\..\Lib\Touchdown.Lab.ps1"
$file = "$PSScriptRoot\data\lab.json"
$lab  = Read-TdLab $file
$g    = 'https://graph.microsoft.com/v1.0/deviceManagement'
if ($Mode -eq 'Classic' -and -not $GroupTag -and -not $Remove) { throw 'Classic mode needs -GroupTag.' }

try { [void](Get-VMHost) } catch { throw 'This account cannot use Hyper-V. Run as administrator, or join the Hyper-V Administrators group and sign in again.' }

Connect-MgGraph -TenantId $TenantId -NoWelcome -Scopes 'DeviceManagementServiceConfig.ReadWrite.All'
Assert-TdTestTenant (Get-MgContext).TenantId $TenantId $(if ($ProductionTenantId -and $ProductionTenantId -ne [guid]::Empty) { $ProductionTenantId })
if ($lab.tenantId -and $lab.tenantId -ne "$TenantId") { throw "The lab file belongs to another tenant. Move $file away first." }
$lab.tenantId = "$TenantId"
Write-Host "Signed in to $TenantId as $((Get-MgContext).Account)" -ForegroundColor Cyan

function Invoke-Lab { param($Method, $Uri, $Body) $a = @{ Method = $Method; Uri = $Uri; OutputType = 'PSObject' }; if ($Body) { $a.Body = $Body | ConvertTo-Json -Depth 5; $a.ContentType = 'application/json' }; Invoke-MgGraphRequest @a }
function Get-Record {
    param([string]$Serial)
    # Must be beta: v1.0 leaves out the profile status, so the lab would wait for it forever.
    $r = Invoke-Lab GET "$($g -replace '/v1\.0/', '/beta/')/windowsAutopilotDeviceIdentities?`$filter=contains(serialNumber,'$([uri]::EscapeDataString($Serial))')"
    Select-TdAutopilotRecord @($r.value) $Serial
}

function Select-TdLabMachine {
    <# The machines this run may touch. Only is the ones it just made. $null means all of them. #>
    param([object[]]$Machines, $Only)
    $Machines | Where-Object { $_ -and ($null -eq $Only -or $_.vmId -in $Only) }
}
function Get-TdWindowsStep {
    <# The profile is ready. What about Windows on this machine?
       early    not installed yet, so it will find the profile by itself. Remembered in lab.json
       ready    nothing to do
       wait     it may still be installing
       restart  Windows got there first: restart it once so it looks again #>
    param([string]$Guest, [bool]$Early, [double]$UptimeMinutes)
    if (-not $Guest -or $Guest -match '^(MININT|MINWINPC)') { return 'early' }
    if ($Early) { return 'ready' }
    if ($UptimeMinutes -lt 10) { 'wait' } else { 'restart' }          # a restart while Windows installs breaks it
}

if ($Remove) {
    foreach ($m in @($lab.machines)) {
        if (-not $PSCmdlet.ShouldProcess("$($m.name) (serial $($m.serial))", 'Delete the machine, its disk and its Autopilot record. This cannot be undone')) { continue }
        $rec = Get-Record $m.serial
        if ($rec) { Invoke-Lab DELETE "$g/windowsAutopilotDeviceIdentities/$($rec.id)" | Out-Null }
        # Looked up by ID, not name, so it can only ever be a machine this script made.
        $vm = Get-VM -Id $m.vmId -ErrorAction SilentlyContinue
        if ($vm) {
            $disks = @(Get-VMHardDiskDrive -VM $vm | ForEach-Object Path)
            if ($vm.State -ne 'Off') { Stop-VM -VM $vm -TurnOff -Force }
            Remove-VM -VM $vm -Force; $disks | Remove-Item -Force -ErrorAction SilentlyContinue
        }
        $lab.machines = @($lab.machines | Where-Object vmId -ne $m.vmId); Save-TdLab $lab $file
        Write-Host "Removed $($m.name)"
    }
    Write-Host 'If a machine finished enrolling, also delete it under Devices in Intune.'
    return
}

$only = $null
if ($PSCmdlet.ParameterSetName -eq 'New') {
    $only = @()          # older machines may be in use by someone
    for ($i = 1; $i -le $Count; $i++) {
        $name = Get-UniqueVMName ('TD-{0}-{1:MMdd}-{2}' -f $(if ($Mode -eq 'Classic') { 'AP' } else { 'DP' }), (Get-Date), $i)
        $vm = New-PilotVM -TempName $name -IsoPath $IsoPath -RootPath $VMFolder -SwitchName $SwitchName -MemoryMB $MemoryMB -DiskGB $DiskGB -FixedDisk $true
        if (-not (Get-VMSecurity -VM $vm).TpmEnabled -or (Get-VMFirmware -VM $vm).SecureBoot -ne 'On') { throw "$name was made without a TPM or Secure Boot, so it was not started." }
        $serial = Get-VMBiosSerial -VMName $name
        if (-not $serial) { throw "Could not read the serial of $name." }
        $lab.machines = @($lab.machines) + [pscustomobject]@{ name = $name; vmId = "$($vm.Id)"; serial = $serial; mode = $Mode; state = 'created'; early = $false }
        $only += "$($vm.Id)"
        Save-TdLab $lab $file
        Start-VM -VM $vm
        Start-Process vmconnect.exe -ArgumentList 'localhost', "`"$name`""
        Write-Host "Started $name (serial $serial)" -ForegroundColor Green
    }
}

if ($Mode -eq 'DevicePrep') {
    foreach ($m in Select-TdLabMachine $lab.machines $only | Where-Object mode -eq 'DevicePrep') {
        if (Get-Record $m.serial) { Write-Warning "$($m.name) is registered for classic Autopilot, which wins over device preparation. Delete that record first." }
    }
    Write-Host "`nInstall Windows in each window, then sign in as a user in your device preparation user group."
    Write-Host 'If you block personal devices, add each serial above as a corporate identifier first.'
    return
}

if ($HashCsv) {
    foreach ($row in Import-Csv $HashCsv) {
        $serial = $row.'Device Serial Number'
        if ($serial -notin @(Select-TdLabMachine $lab.machines $only | ForEach-Object serial)) { Write-Warning "Skipped $serial. It is not a machine this run looks after."; continue }
        if (Get-Record $serial) { continue }
        [void](Invoke-Lab POST "$g/importedWindowsAutopilotDeviceIdentities" @{ '@odata.type' = '#microsoft.graph.importedWindowsAutopilotDeviceIdentity'; serialNumber = $serial; hardwareIdentifier = $row.'Hardware Hash'; groupTag = $GroupTag })
        Write-Host "Imported the hash for $serial"
    }
}

Write-Host "`nWaiting for each hash, then the tag and the profile. This often takes 15 to 30 minutes." -ForegroundColor Cyan
$end = (Get-Date).AddMinutes($WaitMinutes); $shown = @{}; $tagged = @{}
do {
    $open = @(Select-TdLabMachine $lab.machines $only | Where-Object { $_.mode -eq 'Classic' -and $_.state -ne 'ready' })
    foreach ($m in $open) {
        $rec = Get-Record $m.serial
        $step = Get-TdClassicStep $rec $GroupTag
        if ($step -eq 'set-tag' -and (-not $tagged[$m.serial] -or $tagged[$m.serial] -lt (Get-Date).AddMinutes(-10))) {
            [void](Invoke-Lab POST "$g/windowsAutopilotDeviceIdentities/$($rec.id)/updateDeviceProperties" @{ groupTag = $GroupTag }); $tagged[$m.serial] = Get-Date
        }
        if ($step -eq 'ready') {
            # Windows reads its profile when setup starts. If the profile came first, there is nothing to do.
            # If Windows got there first, restart it once so it looks again.
            $early = [bool]($m.PSObject.Properties['early'] -and $m.early)
            switch (Get-TdWindowsStep (Get-VMGuestHostname -VMName $m.name) $early (Get-VM -Name $m.name).Uptime.TotalMinutes) {
                'early'   { $step = 'wait-for-windows'; if (-not $early) { $m | Add-Member -NotePropertyName early -NotePropertyValue $true -Force; Save-TdLab $lab $file } }
                'wait'    { $step = 'wait-for-windows' }
                'ready'   { $m.state = 'ready'; Save-TdLab $lab $file }
                'restart' { Restart-VM -Name $m.name -Force; $m.state = 'ready'; Save-TdLab $lab $file }
            }
        }
        if ($shown[$m.serial] -ne $step) {
            $shown[$m.serial] = $step
            $text = switch ($step) { 'wait-for-hash' { 'waiting for the hash' } 'set-tag' { "setting the group tag to $GroupTag" } 'wait-for-profile' { 'waiting for a profile' } 'wait-for-windows' { 'profile ready, waiting for Windows to install' } 'ready' { 'READY. Sign in with a test user' } }
            Write-Host ("{0:HH:mm}  {1}: {2}" -f (Get-Date), $m.name, $text)
        }
    }
    $left = @(Select-TdLabMachine $lab.machines $only | Where-Object { $_.mode -eq 'Classic' -and $_.state -ne 'ready' }).Count
    if ($left) { Start-Sleep 30 }
} while ($left -and (Get-Date) -lt $end)
if ($left) { Write-Warning "$left machine(s) not ready after $WaitMinutes minutes. Run again with -Resume to keep waiting." }
