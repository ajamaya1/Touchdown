# Intune Remediation, fix script. Run as SYSTEM, 64-bit.
# Starts the checklist again from the beginning for whoever is signed in. Reports that were not sent yet are kept and still go out.
# Does nothing while someone is in the middle of their setup, or when nobody has signed in yet.
param([string]$Key = 'HKLM:\SOFTWARE\Touchdown', [string]$Root = "$env:ProgramData\Touchdown", [string]$Temp = "$env:SystemRoot\Temp",
      [string[]]$Owners = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'),      # SYSTEM, Administrators, Windows itself
      [double]$PersonHours = -1)      # how long someone has been signed in. -1: look it up
$PSDefaultParameterValues['Get-CimInstance:OperationTimeoutSec'] = 30; $PSDefaultParameterValues['Invoke-CimMethod:OperationTimeoutSec'] = 30          # Windows sometimes never answers these
$QuietMinutes = 60
function Test-TdOurs {
    <# Made by SYSTEM or an administrator, and not a link to somewhere else. #>
    param([string]$Path)
    try {
        $i = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        -not ($i.Attributes -band [IO.FileAttributes]::ReparsePoint) -and $i.GetAccessControl('Owner').GetOwner([Security.Principal.SecurityIdentifier]).Value -in $Owners
    } catch { $false }
}
function Test-TdAllOurs {
    <# The same for everything in a folder. Stops at the first thing that is not ours, so it never looks inside a link. #>
    param([string]$Path, [string[]]$Skip = @())
    foreach ($x in @(Get-ChildItem -LiteralPath $Path -Force)) {
        if ($x.Name -in $Skip) { continue }
        if (-not (Test-TdOurs $x.FullName)) { return $false }
        if ($x.PSIsContainer -and -not (Test-TdAllOurs $x.FullName)) { return $false }
    }
    $true
}
try {
    $tasks = @(Get-ScheduledTask -TaskPath '\Touchdown\' -TaskName 'Touchdown*' -ErrorAction SilentlyContinue)
    $mark = Get-ItemProperty $Key -ErrorAction Stop; $by = $mark.InstalledBy
    $needs = 'Install-Touchdown.ps1', 'Start-Touchdown.ps1', 'Send-Touchdown.ps1', 'touchdown.json'
    $notCode = 'Logs', 'Private', 'Drop', 'touchdown.online.json'
    # Anyone can make a folder in ProgramData. Only trust one that SYSTEM or an administrator made, with only their files in it.
    $whole = (Test-TdOurs $Root) -and -not @($needs | Where-Object { -not (Test-Path -LiteralPath "$Root\$_") }).Count -and (Test-TdAllOurs $Root $notCode)
    foreach ($d in 'Private', 'Private\Runs') { if ($whole -and (Test-Path -LiteralPath "$Root\$d") -and -not (Test-TdOurs "$Root\$d")) { $whole = $false } }
    if (-not $whole) {
        # The files are gone, or not ours. Clear the marker so Intune sees the app missing and installs it again.
        # The reset token stays so everyone starts over.
        Set-ItemProperty $Key -Name ResetToken -Value ([guid]::NewGuid().ToString()) -ErrorAction Stop
        Remove-ItemProperty $Key -Name Version, Status -ErrorAction SilentlyContinue
        if ($by -eq 'app') { 'Marked for reinstall. Intune will put it back at its next app check.'; exit 0 }
        # Intune runs a platform script once and never again on the same computer, so nothing would bring it back.
        "NOT fixed. The Touchdown files are gone, and it was $(if ($by) { 'put here by the platform script, which' } else { 'maybe put here by the platform script. That' }) runs only once. Assign the Touchdown app to this computer in Intune. If it is already assigned, Intune puts it back at its next app check."
        exit 1
    }
    $now  = [DateTime]::UtcNow
    $runs = @(foreach ($f in @(Get-ChildItem "$Root\Private\Runs\*.json" -ErrorAction SilentlyContinue)) { try { Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch { } })
    $runs = @($runs | Where-Object { $_.sid -and $_.sid -ne 'S-1-5-18' })          # that one is the computer itself, before anyone signs in
    foreach ($r in @($runs | Where-Object { $_.result -ne 'completed' -and -not $_.acceptedUtc })) {
        $last = try { ([DateTimeOffset]$(if ($r.activeUtc) { $r.activeUtc } else { $r.firstSeenUtc })).UtcDateTime } catch { [DateTime]::MinValue }
        $back = try { if ($r.backUtc -and -not $r.result) { ([DateTimeOffset]$r.backUtc).UtcDateTime } else { [DateTime]::MinValue } } catch { [DateTime]::MinValue }          # the computer was off or asleep until then
        if (($now - $last).TotalMinutes -lt $QuietMinutes -or ($now - $back).TotalMinutes -lt $QuietMinutes) { 'Someone is being set up right now. Nothing was changed.'; exit 0 }
    }
    if (-not $runs.Count -and $tasks.Count -ge 2 -and $mark.Status -ne 'failed') {
        if ($PersonHours -lt 0) {
            # How long a real person has been at the desktop. Windows' own setup account does not count.
            $PersonHours = 0
            foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" -ErrorAction SilentlyContinue)) {
                $sid = "$((Invoke-CimMethod $p GetOwnerSid -ErrorAction SilentlyContinue).Sid)"; $user = "$((Invoke-CimMethod $p GetOwner -ErrorAction SilentlyContinue).User)"
                if ($sid -match '^S-1-(5-21|12-1)-' -and $user -and $user -notlike 'defaultuser*' -and $p.CreationDate) { $PersonHours = [Math]::Max($PersonHours, ([DateTime]::Now - $p.CreationDate).TotalHours) }
            }
        }
        if ($PersonHours -le 4) { 'Nobody has signed in yet. Nothing was changed.'; exit 0 }      # longer: they signed in, but their checklist never started
    }
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -match [regex]::Escape("$Root\") + '(Start|Send)-Touchdown\.ps1' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    # Notes that nobody read yet belong to the old progress too, and would bring a part of it back. Answers to the policy stay.
    if (Test-TdOurs "$Root\Drop") { foreach ($f in @(Get-ChildItem -LiteralPath "$Root\Drop" -Filter *.json -File -Force -ErrorAction SilentlyContinue)) {
        $type = try { if (-not ($f.Attributes -band [IO.FileAttributes]::ReparsePoint) -and $f.Length -le 16KB) { ([IO.File]::ReadAllText($f.FullName) | ConvertFrom-Json).type } } catch { }
        if ($type -notin 'accepted', 'declined') { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
    } }
    # Forget the old progress. Private\Queue stays: what is waiting there is sent first.
    Remove-Item "$Root\Private\Runs\*.json", "$Root\Private\Runs\*.json.*" -Force -ErrorAction SilentlyContinue
    Set-ItemProperty $Key -Name ResetToken -Value ([guid]::NewGuid().ToString()) -ErrorAction Stop
    if ($tasks.Count -lt 2) {
        # Only the scheduled tasks are missing. Install again from the files that are here. Only administrators can change those.
        $dir = Join-Path $Temp "Touchdown-$([guid]::NewGuid())"
        $acl = New-Object Security.AccessControl.DirectorySecurity
        $acl.SetAccessRuleProtection($true, $false)
        foreach ($sid in 'S-1-5-18', 'S-1-5-32-544') { $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule (New-Object Security.Principal.SecurityIdentifier $sid), 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow')) }
        [void][IO.Directory]::CreateDirectory($dir, $acl)
        try {
            Get-ChildItem -LiteralPath $Root -Force | Where-Object { $_.Name -notin $notCode } | Copy-Item -Destination $dir -Recurse -Force
            & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "$dir\Install-Touchdown.ps1" -InstalledBy $(if ($by) { $by } else { 'app' })
            $code = $LASTEXITCODE
        } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
        if ($code) { "Could not install again. The installer ended with code $code."; exit 1 }
        'Installed again from the files on this computer.'; exit 0
    }
    Set-ItemProperty $Key -Name Status -Value 'Installed'
    Set-ItemProperty $Key -Name InstalledUtc -Value ([DateTime]::UtcNow.ToString('o'))
    $tasks | Start-ScheduledTask
    'Restarted.'; exit 0
} catch { "Could not restart: $($_.Exception.Message)"; exit 1 }
