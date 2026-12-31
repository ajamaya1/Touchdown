# How the window looks. Run with Windows PowerShell 5.1, the version the computers use, and not beside Client.Tests.ps1: one Touchdown window at a time.
$root = Split-Path $PSScriptRoot
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
. "$PSScriptRoot\Assert.ps1"; . "$root\Client\Touchdown.Checks.ps1"; . "$root\Client\Touchdown.Config.ps1"; . "$root\Client\Touchdown.Window.ps1"
$cfg = Read-TdConfig "$root\touchdown.json"; $cfg.brand.accent = '#0B5C6B'; $cfg.accept.mustAnswer = $true          # the package ships with it off

function New-Checklist {          # the sample checklist with these changes
    param([hashtable]$Brand = @{}, [hashtable]$Words)
    $c = $cfg | ConvertTo-Json -Depth 20 | ConvertFrom-Json; foreach ($k in $Brand.Keys) { $c.brand | Add-Member $k $Brand[$k] -Force }
    if ($Words) { $c | Add-Member words ([pscustomobject]$Words) -Force }; $c
}
function Open-Off {          # a real window, but off screen
    param($Config = $cfg, [string]$Theme = 'Light', [scriptblock]$Set = { })
    $st = New-TdState -Config $Config; . $Set; $v = New-TdWindow -Config $Config -State $st -Theme $Theme -Screen (New-Object Windows.Size 1920, 1032)
    $v.Window.ShowActivated = $false; $v.Window.ShowInTaskbar = $false; $v.Window.Tag = New-Object Windows.Point 0, 0; $v.Window.Left = -4000
    Update-TdWindow; $v.Window.Show(); $v.Window.UpdateLayout(); $v
}
function Close-Off { param($View) $View.Answered = $true; $View.Window.Close() }
function Get-Colors { param($View) @($View.Window.Resources.Keys | Where-Object { $View.Window.Resources[$_] -is [Windows.Media.SolidColorBrush] } | Sort-Object | ForEach-Object { "$_ $($View.Window.Resources[$_].Color)" }) -join ',' }
function Get-Glass { param($View) "$($View.Window.Background.Color)|$([Windows.Shell.WindowChrome]::GetWindowChrome($View.Window).GlassFrameThickness)" }
$plain = '#FFFFFFFF|0,0,0,1'; $clear = '#00FFFFFF|0,0,0,9999'

Describe 'The see-through window' {
    It 'opens plain and works the same when every call to Windows fails' {
        Assert-Equal ([bool]('Touchdown.App' -as [type])) $false 'this one has to come first, before the calls exist'
        Assert-Equal (Test-TdGlass $cfg.brand) $false
        function Test-TdGlass { $true }          # even when it was told to try
        $v = Open-Off -Set { foreach ($i in $cfg.items) { $st.items.($i.id).status = 'ok' }; $st.result = 'completed' }
        try { Assert-True $v.Window.IsVisible; Assert-Equal (Get-Glass $v) $plain; Assert-Equal $v.Ui.Heading.Text 'One last step'; Assert-Equal "$($v.Window.Resources['Card'].Color)|$($v.Window.Resources['Rail'].Color)|$($v.Window.Resources['Rim'].Color)" '#FFFFFFFF|#FFF2F6F7|#00FFFFFF' } finally { Close-Off $v }
    }
    It 'is only for Windows 11 with nothing against it' {
        $fine = @{ Build = 22621; Contrast = $false; Clear = 1; Saver = 0; Remote = $false; Tier = 2 }; $with = { param($Name, $Value) $x = $fine.Clone(); if ($Name) { $x[$Name] = $Value }; Test-TdGlass $cfg.brand $x }
        Assert-Equal (& $with) $true; Assert-Equal (& $with 'Build' 26200) $true; Assert-Equal (& $with 'Tier' 1) $true
        foreach ($no in @('Build', 19045), @('Build', 22000), @('Contrast', $true), @('Clear', 0), @('Saver', 1), @('Remote', $true), @('Tier', 0), @('Build', $null), @('Remote', $null), @('Tier', $null)) { Assert-Equal (& $with $no[0] $no[1]) $false "$($no[0]) $($no[1])" }
        Assert-Equal (Test-TdGlass (New-Checklist @{ glass = $false }).brand $fine) $false 'switched off in the checklist'; Assert-Equal (Test-TdGlass (New-Checklist @{ glass = $true }).brand $fine) $true
    }
    It 'asks Windows without an error, and says no in a remote session' {
        Set-TdAppName; $e = $Error.Count; $got = Test-TdGlass $cfg.brand; Assert-True ($got -is [bool]); Assert-Equal $Error.Count $e
        if ([Windows.SystemParameters]::IsRemoteSession) { Assert-Equal $got $false }
    }
    It 'the checklist takes brand.glass as true or false only' {
        $schema = Get-Content "$root\touchdown.schema.json" -Raw | ConvertFrom-Json; $bad = { param($Value) @(Test-TdSchema (New-Checklist @{ glass = $Value }).brand $schema.properties.brand $schema 'brand') -join ' ' }
        Assert-Equal (& $bad $true) ''; Assert-Equal (& $bad $false) ''; foreach ($x in 'yes', 1) { Assert-True (& $bad $x) "took '$x'" }
        Assert-Equal (Get-FileHash "$root\Client\touchdown.schema.json").Hash (Get-FileHash "$root\touchdown.schema.json").Hash
    }
    It 'goes see-through and back while it is open, and is the same size both ways' {
        $now = @{ Glass = $false }; function Test-TdGlass { $now.Glass }; Set-TdAppName
        $v = Open-Off
        try {
            $w = $v.Window; Assert-Equal (Get-Glass $v) $plain; $colors = Get-Colors $v; $size = "$($w.ActualWidth)x$($w.ActualHeight)"
            $now.Glass = $true; if ([Touchdown.App]::Dwm($v.Handle, 38, 1) -ne 0) { return }          # an older Windows can only be plain
            Update-TdWindow; $w.UpdateLayout(); Assert-Equal (Get-Glass $v) $clear; Assert-Equal "$($w.ActualWidth)x$($w.ActualHeight)" $size; Assert-Equal $w.AllowsTransparency $false
            foreach ($n in 'Bg', 'Side', 'Hover') { Assert-Equal $w.Resources[$n].Color.A 255 "$n is behind controls and stays solid" }
            $now.Glass = $false; Update-TdWindow; Assert-Equal (Get-Glass $v) $plain; Assert-Equal (Get-Colors $v) $colors 'nothing is left behind'
        } finally { Close-Off $v }
        $now.Glass = $true; $v = Open-Off; try { Assert-Equal (Get-Glass $v) $clear 'from the first moment' } finally { Close-Off $v }
        $v = Open-Off -Theme 'Contrast'; try { Assert-Equal (Get-Glass $v) "$([Windows.SystemColors]::WindowColor)|0,0,0,1" 'never with high contrast' } finally { Close-Off $v }
    }
    It 'keeps every text at 4.5 to 1, over a white and a black wallpaper, with any brand color' {
        $lum = { param($c) $c.ScR * 0.2126 + $c.ScG * 0.7152 + $c.ScB * 0.0722 }
        $over = { param($c, $Wall) $a = $c.A / 255; [Windows.Media.Color]::FromRgb([Math]::Round($c.R * $a + $Wall * (1 - $a)), [Math]::Round($c.G * $a + $Wall * (1 - $a)), [Math]::Round($c.B * $a + $Wall * (1 - $a))) }
        $w = New-Object Windows.Window
        foreach ($theme in 'Light', 'Dark') { foreach ($glass in $true, $false) { foreach ($brand in '#0B5C6B', '#000000', '#FFFFFF', '#FFD400', '#0000FF', '#C00000', '#777777', '#00FF88') {
            Set-TdTheme -Window $w -Theme $theme -Accent $brand -Glass $glass; $r = $w.Resources
            foreach ($pair in @('Rail', @('Ink', 'Soft', 'Accent')), @('Card', @('Ink', 'Soft', 'Accent', 'Ok', 'Bad')), @('Side', @('Ink', 'Soft', 'Accent', 'Ok')), @('Bg', @('Ink', 'Accent')), @('Hover', @('Ink', 'Accent'))) { foreach ($text in $pair[1]) { foreach ($wall in 0, 255) {
                $x = & $lum (& $over $r[$pair[0]].Color $wall); $y = & $lum $r[$text].Color; $ratio = ([Math]::Max($x, $y) + 0.05) / ([Math]::Min($x, $y) + 0.05)
                Assert-True ($ratio -ge 4.5) "$theme, see-through $glass, brand $brand, wallpaper $wall`: $text on $($pair[0]) is $([Math]::Round($ratio, 2))"
            } } }
        } } }
        Set-TdTheme -Window $w -Theme 'Light' -Accent '#0B5C6B'; Assert-Equal "$($w.Resources['Accent'].Color)" '#FF0B5C6B' 'a color that can be read stays as it is'
    }
}

Describe 'Buttons and words' {
    It 'buttons side by side have the same height and their words on one line' {
        $look = {
            param($View, [string[]]$Names)
            $View.Window.UpdateLayout(); $zero = New-Object Windows.Point 0, 0; $page = $View.Ui.Page
            $all = foreach ($n in $Names) {
                $b = $View.Ui[$n]; Assert-True $b.IsVisible "$n is not there"; $box = $b.Template.FindName('B', $b); $text = $b; while ($text -isnot [Windows.Controls.TextBlock]) { $text = [Windows.Media.VisualTreeHelper]::GetChild($text, 0) }
                [pscustomobject]@{ Top = $box.TranslatePoint($zero, $page).Y; Height = $box.ActualHeight; Middle = $text.TranslatePoint((New-Object Windows.Point 0, ($text.ActualHeight / 2)), $page).Y }
            }
            foreach ($k in 'Top', 'Height', 'Middle') { Assert-True ([Math]::Abs($all[0].$k - $all[1].$k) -lt 0.6) "$($Names -join ' and '): $k $($all[0].$k) and $($all[1].$k)" }
        }
        $long = 'Close this window for now and carry on'
        foreach ($c in (New-Checklist), (New-Checklist -Words @{ closeStuck = $long; accept = $long; declineYes = $long })) {
            $c.accept | Add-Member allowDecline $true -Force; $c.brand | Add-Member ticketUrl 'https://contoso.com' -Force
            $v = Open-Off $c -Set { foreach ($i in $c.items) { $st.items.($i.id).status = 'late' } }; try { Assert-Equal $v.Phase 'stuck'; & $look $v 'Ticket', 'Action' } finally { Close-Off $v }
            $v = Open-Off $c -Set { foreach ($i in $c.items) { $st.items.($i.id).status = 'ok' }; $st.result = 'completed' }
            try { & $look $v 'Decline', 'Agree'; Show-TdDecline $true; & $look $v 'DeclineBack', 'DeclineYes' } finally { Close-Off $v }
        }
    }
    It 'the Tab key goes through the buttons at the bottom in the same order as before' {
        $c = New-Checklist @{ ticketUrl = 'https://contoso.com' }; $v = Open-Off $c -Set { foreach ($i in $c.items) { $st.items.($i.id).status = 'late' } }
        try { $p = [Windows.Media.VisualTreeHelper]::GetParent($v.Ui.Action); Assert-Equal ((0..1 | ForEach-Object { [Windows.Media.VisualTreeHelper]::GetChild($p, $_).Name }) -join ',') 'Action,Ticket' } finally { Close-Off $v }
    }
    It 'writes time like every other page' {
        Assert-Equal ((0.4, 12.9, 60, 74, 120, 5000 | ForEach-Object { Format-TdDuration $_ }) -join '|') 'less than 1 min|12 min|1 h|1 h 14 min|2 h|'
        $v = Open-Off -Set { $st.startedUtc = [DateTime]::UtcNow.ToString('o') }; try { Assert-Equal $v.Ui.Elapsed.Text 'less than 1 min' } finally { Close-Off $v }
    }
    It 'says check, accepted and the policy' {
        $acc = [pscustomobject]@{ accept = [pscustomobject]@{ text = 'I agree' } }; Assert-Equal (Get-TdAcceptNote $acc ([pscustomobject]@{})) 'Accepted: I agree'
        $acc.accept | Add-Member title 'House rules'; Assert-Equal (Get-TdDeclineNote $acc ([pscustomobject]@{ timesDeclined = 2 })) 'Declined: House rules, 2 times now. The policy comes back at the next sign-in.'
        $acc.accept | Add-Member signOutOnDecline $true; $acc.accept | Add-Member allowDecline $true; $acc.accept | Add-Member mustAnswer $true
        Assert-Equal (Get-TdDeclineNote $acc ([pscustomobject]@{})) 'Declined: House rules. The person is being signed out. The policy comes back at the next sign-in.'
        $v = New-TdWindow -Config $cfg -State (New-TdState -Config $cfg) -Theme 'Light'; Assert-Equal $v.Ui.Agree.ToolTip 'Check the box first.'; Close-Off $v
        foreach ($f in 'Touchdown.xaml', 'Touchdown.Window.ps1') { Assert-True ((Get-Content "$root\Client\$f" -Raw) -cnotmatch 'Tick the box') $f }
    }
}
