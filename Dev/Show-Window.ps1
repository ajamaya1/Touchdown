<#
  Shows the Touchdown window with pretend progress. Nothing is checked, sent or saved.

    powershell -STA -ExecutionPolicy Bypass -File .\Dev\Show-Window.ps1                  plays a whole setup, one step every 2 seconds
    ... -Stage start | working | attention | stuck | done | done-background                   one moment, held still
    ... -Stage policy | decline                                                         the policy question, and "Are you sure?"
    ... -Policy Typed | Short | Link                                                    with another kind of policy than the checklist has
    ... -Theme Light | Dark | Contrast                                                   instead of what the checklist or Windows says
    ... -Screen 960x492                                                                  as if the screen had this much room (1080p at 200%)
    ... -ThisComputer                                                                    your real name and computer instead of made-up ones
    ... -ConfigPath .\touchdown.test.json                                                another checklist instead of touchdown.json
    ... -Stage done -SaveAs done.png                                                     saves a picture instead of showing it
#>
param([ValidateSet('play', 'start', 'working', 'attention', 'stuck', 'done', 'done-background', 'policy', 'decline')][string]$Stage = 'play', [ValidateSet('Typed', 'Short', 'Link')][string]$Policy, [switch]$ToEnd, [string]$Theme, [string]$Screen, [string]$SaveAs, [switch]$ThisComputer, [string]$ConfigPath = "$PSScriptRoot\..\touchdown.json")
$ErrorActionPreference = 'Stop'
$client = "$PSScriptRoot\..\Client"
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
. "$client\Touchdown.Checks.ps1"; . "$client\Touchdown.Config.ps1"; . "$client\Touchdown.Window.ps1"
$config = Read-TdConfig $ConfigPath
if ($Policy) {
    $p = [pscustomobject]@{ mode = 'text'; title = 'Computer use policy'; text = 'Keep your password to yourself, and tell IT if this computer is lost or stolen.'; allowDecline = $true }
    if ($Policy -eq 'Typed') { $p.text = [IO.File]::ReadAllText("$PSScriptRoot\sample-policy.txt") }
    if ($Policy -eq 'Link') { $p.mode = 'link'; $p.text = 'I have read and agree to the computer use policy.'; $p | Add-Member linkUrl 'https://www.microsoft.com'; $p | Add-Member linkLabel 'Read the policy' }
    $config | Add-Member accept $p -Force
}
$state  = New-TdState -Config $config

function Set-Pretend {
    param([string[]]$Ok, [string[]]$Late, [double]$Minutes)
    foreach ($i in $config.items) {
        $s = $state.items.($i.id)
        $s.status = if ($i.id -in $Ok) { 'ok' } elseif ($i.id -in $Late) { 'late' } else { 'waiting' }
        $s.detail = if ($s.status -eq 'ok') { '' } elseif ($i.check.type -eq 'onedrive') { 'Sign in with your work account.' } else { 'Not installed yet.' }
    }
    $state.startedUtc = [DateTime]::UtcNow.AddMinutes(-$Minutes).ToString('o')
    $state.result = if (@($config.items | Where-Object { $_.required -and $state.items.($_.id).status -ne 'ok' }).Count) { '' } else { 'completed' }
}
$all  = @($config.items | ForEach-Object { $_.id })
$must = @($config.items | Where-Object { $_.required } | ForEach-Object { $_.id })
$you  = @($config.items | Where-Object { Get-TdProp $_ 'fix' } | ForEach-Object { $_.id })
$auto = @($all | Where-Object { $_ -notin $you })
switch ($Stage) {
    'working'         { Set-Pretend -Ok (@($you | Select-Object -First 1) + @($auto | Select-Object -Last 1)) -Minutes 12 }
    'attention'       { Set-Pretend -Ok ($you + @($auto | Select-Object -Skip 1)) -Late @($auto | Select-Object -First 1) -Minutes 74 }
    'stuck'           { Set-Pretend -Ok @($all | Where-Object { $_ -ne $must[0] }) -Late $must[0] -Minutes 124 }
    { $_ -in 'done', 'policy', 'decline' } { Set-Pretend -Ok $all -Minutes 23 }
    'done-background' { Set-Pretend -Ok $must -Minutes 23 }
    default           { Set-Pretend -Minutes 0 }
}
if ($Stage -eq 'done' -and (Get-TdProp $config 'accept')) { $state | Add-Member acceptedUtc ([DateTime]::UtcNow.ToString('o')) -Force }

$a = @{ Config = $config; State = $state; Folder = $client }
if ($Theme) { $a.Theme = $Theme }
if ($Screen) { $s = $Screen.Split('x'); $a.Screen = New-Object Windows.Size $s[0], $s[1] }
Set-TdAppName
$view = New-TdWindow @a; $w = $view.Window
Set-TdAbout $(if ($ThisComputer) { Get-TdAbout } else {
    [pscustomobject]@{ Person = 'Jordan Lee'; Mail = 'jordan.lee@contoso.com'; Rows = [ordered]@{
        'Computer name' = 'LT-4F7K2M3'; 'Model' = 'Dell Latitude 5450'; 'Serial number' = '4F7K2M3'; 'Windows' = 'Windows 11 Enterprise 25H2'
        'Memory' = '16 GB'; 'Storage' = '402 GB free of 475 GB'; 'Network' = 'Connected (Office Wi-Fi)' } }
})
if ($SaveAs) {
    $view.Animate = $false; $w.ShowActivated = $false; $w.ShowInTaskbar = $false
    $w.Tag = New-Object Windows.Point 0, 0; $w.Left = -4000; $w.Top = 100        # off screen
}
Update-TdWindow
$w.Add_Closed({ [Windows.Threading.Dispatcher]::CurrentDispatcher.BeginInvokeShutdown('Background') })
$timer = New-Object Windows.Threading.DispatcherTimer
if ($SaveAs) {
    $timer.Interval = [TimeSpan]::FromMilliseconds(600)
    $timer.Add_Tick({
        $timer.Stop()
        $p = $view.Ui.Page; $k = 2
        $bmp = New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]($p.ActualWidth * $k)), ([int]($p.ActualHeight * $k)), (96 * $k), (96 * $k), ([Windows.Media.PixelFormats]::Pbgra32)
        $bmp.Render($p)
        $png = New-Object Windows.Media.Imaging.PngBitmapEncoder; $png.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bmp))
        $fs = [IO.File]::Create($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($SaveAs))
        try { $png.Save($fs) } finally { $fs.Dispose() }
        $view.Answered = $true; $w.Close()
    })
} else {
    $script:ticks = 0; $script:step = 0
    $order = @(@($you | Select-Object -First 1) + $auto + @($you | Select-Object -Skip 1))
    $timer.Interval = [TimeSpan]::FromMilliseconds(500)
    $timer.Add_Tick({
        $script:ticks++
        if ($Stage -eq 'play' -and $script:ticks % 4 -eq 0 -and $script:step -lt $order.Count) {
            $script:step++
            Set-Pretend -Ok @($order | Select-Object -First $script:step) -Minutes ($script:step * 4)
        }
        Update-TdWindow; Update-TdFront
    })
}
$timer.Start(); $w.Show()
if ($ToEnd) { $view.Ui.PolicyText.ScrollToEnd(); $view.Ui.Accept.IsChecked = $true }
if ($Stage -eq 'decline') { Show-TdDecline $true }
[Windows.Threading.Dispatcher]::Run()
