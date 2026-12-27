# Intune Remediation, fix script. Run as SYSTEM, 64-bit.
# Starts the checklist again from the beginning for whoever is signed in. Reports that were not sent yet are kept and still go out.
param([string]$Key = 'HKLM:\SOFTWARE\Touchdown', [string]$Root = "$env:ProgramData\Touchdown", [string]$Temp = "$env:SystemRoot\Temp")
try {
    $tasks = @(Get-ScheduledTask -TaskPath '\Touchdown\' -TaskName 'Touchdown*' -ErrorAction SilentlyContinue)
    $by = (Get-ItemProperty $Key -ErrorAction Stop).InstalledBy
    $needs = 'Install-Touchdown.ps1', 'Start-Touchdown.ps1', 'Send-Touchdown.ps1', 'touchdown.json'
    $whole = -not @($needs | Where-Object { -not (Test-Path -LiteralPath "$Root\$_") }).Count
    if (-not $whole) {
        # The files are gone. Clear the marker so Intune sees the app missing and installs it again.
        # The reset token stays so everyone starts over.
        Set-ItemProperty $Key -Name ResetToken -Value ([guid]::NewGuid().ToString()) -ErrorAction Stop
        Remove-ItemProperty $Key -Name Version, Status -ErrorAction SilentlyContinue
        if ($by -eq 'app') { 'Marked for reinstall. Intune will put it back at its next app check.'; exit 0 }
        # Intune runs a platform script once and never again on the same computer, so nothing would bring it back.
        "NOT fixed. The Touchdown files are gone, and it was $(if ($by) { 'put here by the platform script, which' } else { 'maybe put here by the platform script. That' }) runs only once. Assign the Touchdown app to this computer in Intune. If it is already assigned, Intune puts it back at its next app check."
        exit 1
    }
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -match [regex]::Escape("$Root\") + '(Start|Send)-Touchdown\.ps1' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    # Forget the old progress. Private\Queue stays: what is waiting there is sent first.
    Remove-Item "$Root\Private\Runs\*.json" -Force -ErrorAction SilentlyContinue
    Set-ItemProperty $Key -Name ResetToken -Value ([guid]::NewGuid().ToString()) -ErrorAction Stop
    if ($tasks.Count -lt 2) {
        # Only the scheduled tasks are missing. Install again from the files that are here. Only administrators can change those.
        $dir = Join-Path $Temp "Touchdown-$([guid]::NewGuid())"
        $acl = New-Object Security.AccessControl.DirectorySecurity
        $acl.SetAccessRuleProtection($true, $false)
        foreach ($sid in 'S-1-5-18', 'S-1-5-32-544') { $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule (New-Object Security.Principal.SecurityIdentifier $sid), 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow')) }
        [void][IO.Directory]::CreateDirectory($dir, $acl)
        try {
            Get-ChildItem -LiteralPath $Root -Force | Where-Object { $_.Name -notin 'Logs', 'Private', 'Drop', 'touchdown.online.json' } | Copy-Item -Destination $dir -Recurse -Force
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
