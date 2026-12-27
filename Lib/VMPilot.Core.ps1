# The VM building parts of VMPilot, without its window. Copied unchanged.
function Write-Log { param([string]$Message, [string]$Level = 'Info') Write-Host "  $Message" }
function Sync-UI { }

function Get-VMBiosSerial {
    <# BIOS serial is assigned at VM creation - available immediately, before first boot. #>
    param([Parameter(Mandatory)][string]$VMName)
    try {
        $vm = Get-CimInstance -Namespace root\virtualization\v2 -ClassName Msvm_ComputerSystem `
            -Filter "ElementName='$($VMName -replace "'","''")' AND Caption='Virtual Machine'" -ErrorAction Stop
        if (-not $vm) { return $null }
        $vssd = Get-CimAssociatedInstance -InputObject $vm -ResultClassName Msvm_VirtualSystemSettingData -ErrorAction Stop
        ($vssd | Where-Object { $_.VirtualSystemType -eq 'Microsoft:Hyper-V:System:Realized' }).BIOSSerialNumber
    } catch { $null }
}

function Get-VMGuestHostname {
    <#
        Reads the guest hostname from the host over KVP (Data Exchange integration
        service). No guest credentials, no guest network access.
        KVP exposes only FullyQualifiedDomainName - there is no short-hostname key.
    #>
    param([Parameter(Mandatory)][string]$VMName)
    try {
        $vm = Get-CimInstance -Namespace root\virtualization\v2 -ClassName Msvm_ComputerSystem `
            -Filter "ElementName='$($VMName -replace "'","''")' AND Caption='Virtual Machine'" -ErrorAction Stop
        if (-not $vm) { return $null }
        $kvp = Get-CimAssociatedInstance -InputObject $vm -Association Msvm_SystemDevice `
            -ResultClassName Msvm_KvpExchangeComponent -ErrorAction Stop
        foreach ($xmlText in @($kvp.GuestIntrinsicExchangeItems)) {
            if ([string]::IsNullOrWhiteSpace($xmlText)) { continue }
            $doc = [xml]$xmlText
            $n = $doc.SelectSingleNode("/INSTANCE/PROPERTY[@NAME='Name']/VALUE/child::text()")
            if ($n -and $n.Value -eq 'FullyQualifiedDomainName') {
                $d = $doc.SelectSingleNode("/INSTANCE/PROPERTY[@NAME='Data']/VALUE/child::text()")
                if ($d -and $d.Value) { return $d.Value.Split('.')[0] }
            }
        }
        $null
    } catch { $null }
}

function Resolve-AutopilotName {
    <#
        Reproduces the Accounts CSP device-name template rules:
          - %SERIAL% = hardware serial, %RAND:x% = x random digits
          - final name capped at 15 characters
          - if the serial overflows, it is truncated FROM THE BEGINNING
            (the tail of the serial survives)
    #>
    param(
        [Parameter(Mandatory)][string]$Template,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Serial
    )
    $name = $Template
    # NB: -replace takes no count argument; use the regex instance method so we
    # substitute one occurrence at a time. The guard makes the loop unconditionally
    # terminating even if a future edit breaks the pattern.
    $rxRand = [regex]'%RAND:(\d+)%'
    $guard = 0
    while ($rxRand.IsMatch($name) -and $guard -lt 10) {
        $digits = [int]$rxRand.Match($name).Groups[1].Value
        $rand = -join (1..$digits | ForEach-Object { Get-Random -Minimum 0 -Maximum 10 })
        $name = $rxRand.Replace($name, $rand, 1)
        $guard++
    }
    if ($name -match '%SERIAL%') {
        $clean = ($Serial -replace '[^A-Za-z0-9-]', '')
        $fixedLen = ($name -replace '%SERIAL%', '').Length
        $avail = 15 - $fixedLen
        if ($avail -lt 1) { throw "Template '$Template' leaves no room for the serial (15-char limit)." }
        if ($clean.Length -gt $avail) { $clean = $clean.Substring($clean.Length - $avail) }
        $name = $name -replace '%SERIAL%', $clean
    }
    if ($name.Length -gt 15) { $name = $name.Substring(0, 15) }
    $name.TrimEnd('-')
}

function Get-UniqueVMName {
    param([Parameter(Mandatory)][string]$Desired)
    if (-not (Get-VM -Name $Desired -ErrorAction SilentlyContinue)) { return $Desired }
    for ($i = 2; $i -le 99; $i++) {
        $try = '{0}-{1}' -f $Desired, $i
        if (-not (Get-VM -Name $try -ErrorAction SilentlyContinue)) { return $try }
    }
    throw "Could not find a free name based on '$Desired'."
}

function New-PilotVM {
    param(
        [Parameter(Mandatory)][string]$TempName,
        [Parameter(Mandatory)][string]$IsoPath,
        [Parameter(Mandatory)][string]$RootPath,
        [Parameter(Mandatory)][string]$SwitchName,
        [int]$CpuCount = 4,
        [int]$MemoryMB = 4096,
        [int]$DiskGB = 64,
        [bool]$EnableTpm = $true,
        [bool]$EnableSecureBoot = $true,
        [bool]$DisableAutoCheckpoints = $true,
        [bool]$DynamicMemory = $false,
        [bool]$FixedDisk = $false
    )

    if (-not (Test-Path -LiteralPath $IsoPath)) { throw "ISO not found: $IsoPath" }
    $vmPath = Join-Path $RootPath $TempName
    $vhdPath = Join-Path $vmPath "$TempName.vhdx"
    if (Test-Path -LiteralPath $vhdPath) { throw "A VHDX already exists at $vhdPath" }

    Write-Log "Creating '$TempName' (Gen2, ${CpuCount}vCPU, ${MemoryMB}MB, ${DiskGB}GB)..."
    if ($FixedDisk) { Write-Log 'Making a fixed-size disk. This can take a few minutes.' }
    $diskType = if ($FixedDisk) { @{ Fixed = $true } } else { @{ Dynamic = $true } }
    [void](New-VHD -Path $vhdPath -SizeBytes ($DiskGB * 1GB) @diskType -ErrorAction Stop)
    $vm = New-VM -Name $TempName -Generation 2 `
        -MemoryStartupBytes ($MemoryMB * 1MB) `
        -VHDPath $vhdPath `
        -Path $vmPath -SwitchName $SwitchName -ErrorAction Stop
    Sync-UI

    Set-VMMemory -VM $vm -DynamicMemoryEnabled:$DynamicMemory
    Set-VMProcessor -VM $vm -Count $CpuCount

    # Automatic checkpoints default ON for client Hyper-V, OFF for Server.
    # Set explicitly so behaviour is identical on both.
    if ($DisableAutoCheckpoints) {
        Set-VM -VM $vm -AutomaticCheckpointsEnabled $false
        Write-Log 'Automatic checkpoints disabled.'
    }
    Set-VM -VM $vm -AutomaticStartAction Nothing -AutomaticStopAction ShutDown
    Sync-UI

    # vTPM. Order matters: key protector first, then Enable-VMTPM, VM must be OFF.
    if ($EnableTpm) {
        try {
            Set-VMKeyProtector -VM $vm -NewLocalKeyProtector -ErrorAction Stop
            Enable-VMTPM -VM $vm -ErrorAction Stop
            Write-Log 'vTPM enabled.' Good
        } catch {
            Write-Log "Modern key protector failed ($($_.Exception.Message)). Trying UntrustedGuardian..." Warn
            try {
                $owner = Get-HgsGuardian -Name 'UntrustedGuardian' -ErrorAction SilentlyContinue
                if (-not $owner) { $owner = New-HgsGuardian -Name 'UntrustedGuardian' -GenerateCertificates }
                $kp = New-HgsKeyProtector -Owner $owner -AllowUntrustedRoot
                Set-VMKeyProtector -VM $vm -KeyProtector $kp.RawData -ErrorAction Stop
                Enable-VMTPM -VM $vm -ErrorAction Stop
                Write-Log 'vTPM enabled via UntrustedGuardian.' Good
            } catch {
                Write-Log "vTPM could not be enabled: $($_.Exception.Message)" Bad
                Write-Log 'Windows 11 setup will likely refuse to install without it.' Warn
            }
        }
    }
    Sync-UI

    if ($EnableSecureBoot) {
        Set-VMFirmware -VM $vm -EnableSecureBoot On -SecureBootTemplate 'MicrosoftWindows'
        Write-Log 'Secure Boot on (MicrosoftWindows template).'
    }

    $dvd = Add-VMDvdDrive -VM $vm -Path $IsoPath -Passthru
    $hdd = Get-VMHardDiskDrive -VM $vm

    # -BootOrder replaces the entire list, so anything left out stops being a boot
    # device at all. That is deliberate here: a Gen 2 VM walks DVD -> network ->
    # disk, so leaving the NIC in the list means the moment the DVD prompt times
    # out you land on "Start PXE over IPv4". Listing only DVD and disk removes the
    # network as a boot option entirely. The adapter still works inside Windows.
    Set-VMFirmware -VM $vm -BootOrder $dvd, $hdd
    Write-Log 'Boot order: DVD then disk. Network removed, so it cannot fall through to PXE.'
    Sync-UI

    $vm
}
