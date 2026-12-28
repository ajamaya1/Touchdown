#Requires -Version 7.4
# Lets the lab see and type on a test machine's screen from the host. Nothing runs inside the machine.
# Get-TdScreenStep and Get-TdRunCheck only make decisions and are tested in Tests\Lab.Tests.ps1.

function Get-TdScreenStep {
    <# Turns the words on the screen into what the machine is doing. Text reading is not perfect, so it looks for short, sure pieces. #>
    param([string]$Text)
    $t = $Text -replace '\s+', ' '
    if ($t -match 'restarted unexpectedly|installation cannot proceed') { return 'broken' }
    if ($t -match 'Something went wrong|setup could not be completed|Exceeded the time limit') { return 'setup-failed' }
    if ($t -match '^\W*Select Admin') { return 'frozen' }                      # someone clicked in the console, which pauses it
    if ($t -match 'Clean disk with DiskPart' -and $t -match 'default is' -and $t -match 'Virtual Disk' -and $t -notmatch 'succeeded in cleaning|exit code') { return 'ask-wipe' }
    if ($t -match 'select a Group Tag' -and $t -notmatch 'Hardware Hash|OEM Activation|Serial Number') { return 'ask-tag' }
    if ($t -match 'Temporary Access Pass|Enter password|Enter your password') { return 'need-pass' }
    if ($t -match 'Approve sign in|Authenticator app') { return 'need-approve' }
    if ($t -match 'omeone@example\.com') { return 'ask-email' }                # the hint in the empty box. The cursor in front of it can make the s look like a b
    if ($t -match 'set things up for your work' -and $t -match 'Sign in' -and $t -match '@') { return 'need-next' }
    if ($t -match 'Windows Hello|Set up a PIN') { return 'need-pin' }
    if ($t -match 'Setting up for work or school|Device preparation') { return 'setup' }
    if ($t -match 'OSDCloud|DiskPart|Windows image|Administrator') { return 'installing' }
    'other'
}

function Get-TdRunCheck {
    <# The pass / fail list for one test run, made from what Touchdown reported. #>
    param([object[]]$Events)
    $Events = @($Events | Where-Object { $_ })
    $has = { param($type, $like = '*') [bool]@($Events | Where-Object { $_.EventType -eq $type -and "$($_.Detail)" -like $like }).Count }
    $at = { param($like) @($Events | Where-Object Detail -Like $like | Sort-Object { [datetime]$_.EventTime }) }
    $check = { param($name, $ok, $detail = '') [pscustomobject]@{ Check = $name; Pass = [bool]$ok; Detail = $detail } }
    & $check 'Reported during device setup' (& $has 'setup')
    & $check 'All setup apps installed' (& $has 'info' 'All * apps are installed*')
    # The desktop and the window can both come back later, after a restart. Only the first desktop and the window that followed it say how fast it was.
    $desk = & $at 'The desktop appeared*' | Select-Object -First 1; $wins = @(& $at 'The window is on screen*')
    $win = if ($desk) { $wins | Where-Object { [datetime]$_.EventTime -ge [datetime]$desk.EventTime } | Select-Object -First 1 }
    & $check 'Window opened at the desktop' $wins.Count $(if ($desk -and $win) { "$([int]([datetime]$win.EventTime - [datetime]$desk.EventTime).TotalSeconds) seconds after the desktop" })
    & $check 'Company Portal opened' @($Events | Where-Object { $_.EventType -eq 'check' -and $_.ItemName -eq 'Open Company Portal' -and $_.ItemStatus -eq 'ok' }).Count
    & $check 'Checklist finished' (& $has 'completed')
    & $check 'Policy accepted' (& $has 'accepted')
    & $check 'Done was clicked' (& $has 'done')
    $bad = @($Events | Where-Object { $_.Detail -clike '*FAILED*' -or $_.Detail -like '*finished: Fail*' } | ForEach-Object Detail | Select-Object -Unique)
    & $check 'Nothing failed' (-not $bad.Count) ($bad -join ' ')
}

function Save-TdScreen {
    <# A picture of the machine's screen. False if there is none, for example during a restart. #>
    param([guid]$VMId, [string]$Path, [int]$W = 1024, [int]$H = 768)
    Add-Type -AssemblyName System.Drawing
    $ns = 'root\virtualization\v2'
    $vm = Get-CimInstance -Namespace $ns -ClassName Msvm_ComputerSystem -Filter "Name='$VMId'"
    $set = Get-CimAssociatedInstance -InputObject $vm -ResultClassName Msvm_VirtualSystemSettingData | Where-Object VirtualSystemType -eq 'Microsoft:Hyper-V:System:Realized'
    $svc = Get-CimInstance -Namespace $ns -ClassName Msvm_VirtualSystemManagementService
    $r = Invoke-CimMethod -InputObject $svc -MethodName GetVirtualSystemThumbnailImage -Arguments @{ TargetSystem = [ciminstance]$set; WidthPixels = [uint16]$W; HeightPixels = [uint16]$H }
    if (-not $r.ImageData) { return $false }
    $bmp = [Drawing.Bitmap]::new($W, $H, [Drawing.Imaging.PixelFormat]::Format16bppRgb565)
    try {
        $d = $bmp.LockBits([Drawing.Rectangle]::new(0, 0, $W, $H), 'WriteOnly', $bmp.PixelFormat)
        [Runtime.InteropServices.Marshal]::Copy([byte[]]$r.ImageData, 0, $d.Scan0, $W * $H * 2)
        $bmp.UnlockBits($d); $bmp.Save($Path, [Drawing.Imaging.ImageFormat]::Png)
    } finally { $bmp.Dispose() }
    $true
}

function Read-TdScreenText {
    <# Reads the words in a picture with the text reader built into Windows. It only works from Windows PowerShell 5.1. #>
    param([string]$Path)
    $was = $env:PSModulePath; $env:PSModulePath = [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine')
    try { (& "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$PSScriptRoot\Read-ScreenText.ps1" -Path $Path 2>$null) -join ' ' }
    finally { $env:PSModulePath = $was }
}

function Send-TdKeys {
    <# Types on the machine's keyboard. -Key 13 is Enter, 27 is Esc. #>
    param([guid]$VMId, [string]$Text, [int]$Key)
    $vm = Get-CimInstance -Namespace root\virtualization\v2 -ClassName Msvm_ComputerSystem -Filter "Name='$VMId'"
    $kb = Get-CimAssociatedInstance -InputObject $vm -ResultClassName Msvm_Keyboard
    if ($Text) { [void](Invoke-CimMethod -InputObject $kb -MethodName TypeText -Arguments @{ asciiText = $Text }); Start-Sleep -Milliseconds 600 }
    if ($Key) { [void](Invoke-CimMethod -InputObject $kb -MethodName TypeKey -Arguments @{ keyCode = [uint32]$Key }) }
}
