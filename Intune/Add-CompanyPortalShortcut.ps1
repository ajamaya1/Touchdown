# Puts a Company Portal shortcut on everyone's desktop.
# Intune: platform script, run as SYSTEM, 64-bit. Company Portal can be installed before or after this.
# To take it away again: delete the shortcut below and C:\Program Files\CompanyPortalShortcut.
$ErrorActionPreference = 'Stop'
$folder   = "$env:ProgramFiles\CompanyPortalShortcut"
$shortcut = Join-Path ([Environment]::GetFolderPath('CommonDesktopDirectory')) 'Company Portal.lnk'
try {
    New-Item -ItemType Directory -Path $folder -Force | Out-Null

    # Shortcuts cannot use a Store app's picture, so wrap the app's own picture in an icon file. Without it, Windows' "apps" icon is used.
    $icon = "$env:WINDIR\System32\shell32.dll,162"
    try {
        for ($i = 0; $i -lt 40 -and -not $app; $i++) {          # up to 2 minutes, in case it is still installing
            if ($i) { Start-Sleep -Seconds 3 }
            $app = Get-AppxPackage -AllUsers -Name Microsoft.CompanyPortal | Sort-Object { [version]$_.Version } | Select-Object -Last 1
        }
        Add-Type -AssemblyName System.Drawing
        $best = Get-ChildItem -LiteralPath $app.InstallLocation -Filter *.png -Recurse | Where-Object Name -match 'targetsize-\d+|Square\d+x\d+Logo|AppList' | ForEach-Object {
            $p = [Drawing.Image]::FromFile($_.FullName); try { if ($p.Width -eq $p.Height -and $p.Width -le 256) { [pscustomobject]@{ File = $_.FullName; Size = $p.Width; Plain = [int]($_.Name -match 'unplated' -and $_.Name -notmatch 'contrast') } } } finally { $p.Dispose() }
        } | Sort-Object Plain, Size | Select-Object -Last 1
        $png = [IO.File]::ReadAllBytes($best.File); $out = New-Object IO.MemoryStream; $w = New-Object IO.BinaryWriter $out
        $side = [byte]($best.Size % 256)          # 0 means 256
        $w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]1); $w.Write($side); $w.Write($side); $w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]32); $w.Write([uint32]$png.Length); $w.Write([uint32]22); $w.Write($png)
        [IO.File]::WriteAllBytes("$folder\CompanyPortal.ico", $out.ToArray()); $icon = "$folder\CompanyPortal.ico,0"
    } catch { Write-Output "Used a plain icon: $($_.Exception.Message)" }

    $s = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
    $s.TargetPath = "$env:WINDIR\explorer.exe"
    $s.Arguments = 'shell:AppsFolder\Microsoft.CompanyPortal_8wekyb3d8bbwe!App'
    $s.Description = 'Get apps from work'
    $s.IconLocation = $icon
    $s.Save()
    Write-Output 'Company Portal is on the desktop.'
} catch { Write-Output "Failed: $($_.Exception.Message)"; exit 1 }
