<#
  Touchdown.Window.ps1
  Draws the checklist window. It does not check anything or report anything, so
  Dev\Show-Window.ps1 can show the exact same window with pretend progress.
  Windows PowerShell 5.1. Keep this file plain ASCII.
#>

function Format-TdDuration {
    param([double]$Minutes)
    $m = [int][Math]::Floor($Minutes)
    if ($m -lt 0 -or $m -ge 720) { return '' }       # a run carried over from another day has no useful clock
    if ($m -lt 1) { return 'less than a minute' }
    if ($m -lt 60) { return "$m min" }
    $h = [Math]::Floor($m / 60); $r = $m % 60
    if ($r) { "$h hr $r min" } else { "$h hr" }
}

function Get-TdRowView {
    <# What one row should look like. Pure, so it can be tested. #>
    param([Parameter(Mandatory)]$Item, [Parameter(Mandatory)]$ItemState, [bool]$Animate = $true, [double]$Minutes = 0)
    $forYou = [bool](Get-TdProp $Item 'fix')
    $help = Get-TdProp $Item 'help' $ItemState.detail
    # Big installs get a calm note once they have taken a while, so people don't worry.
    $slowAfter = Get-TdProp $Item 'slowAfterMinutes' 0
    if ($slowAfter -and $Minutes -ge $slowAfter) { $help = Get-TdProp $Item 'slowNote' $help }
    switch ($ItemState.status) {
        'ok'    { return [pscustomobject]@{ Mark = 'ok'; Word = 'Done'; Note = 'Done'; Button = $false } }
        'late'  { return [pscustomobject]@{ Mark = 'late'; Word = 'Needs attention'; Note = "Taking longer than expected. Contact IT if it doesn't finish soon."; Button = $forYou } }
        default {
            if ($forYou) { return [pscustomobject]@{ Mark = 'todo'; Word = 'To do'; Note = $help; Button = $true } }
            return [pscustomobject]@{ Mark = $(if ($Animate) { 'working' } else { 'still' }); Word = 'In progress'; Note = $help; Button = $false }
        }
    }
}

function Get-TdOutcome {
    <# done: everything required is done. stuck: what is left has all gone past its time limit. working: otherwise. #>
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$State)
    if ($State.result -eq 'completed') { return 'done' }
    $left = @($Config.items | Where-Object { $_.required -and $State.items.($_.id).status -ne 'ok' })
    if ($left.Count -and -not @($left | Where-Object { $State.items.($_.id).status -ne 'late' }).Count) { return 'stuck' }
    'working'
}

function Test-TdNeedsAccept {
    <# True when the checklist asks people to agree and this person has not yet. #>
    param($Config, $State)
    [bool]((Get-TdProp $Config 'accept') -and -not (Get-TdProp $State 'acceptedUtc'))
}

function Get-TdAcceptNote {
    <# What goes in the log and the message when someone agrees. #>
    param($Config, $State)
    $opened = Get-TdProp $State 'policyOpenedUtc'
    $first = if ($opened) { "Opened the policy at $(([DateTimeOffset]$opened).UtcDateTime.ToString('yyyy-MM-dd HH:mm')) UTC." } elseif (Get-TdProp $Config.accept 'linkUrl') { 'Did not open the policy.' } else { '' }
    ("$first Agreed: $($Config.accept.text)").Trim()
}

function Get-TdInitials {
    param([string]$Name)
    if ($Name -match '^\s*([^,]+),\s*([^,]+)$') { $Name = "$($Matches[2]) $($Matches[1])" }        # "Lee, Jordan"
    $p = @(($Name -replace '\(.*?\)', '') -split '[\s._]+' | Where-Object { $_ -match '^\w' })
    if (-not $p.Count) { return '?' }
    $t = $p[0].Substring(0, 1); if ($p.Count -gt 1) { $t += $p[-1].Substring(0, 1) }
    $t.ToUpper()
}

function Set-TdAbout {
    <# Fills in the left side. About comes from Get-TdAbout and can be given again when something changes. #>
    param([Parameter(Mandatory)]$About)
    $v = $script:TdView; $ui = $v.Ui; $v.About = $About
    $ui.PersonName.Text = $About.Person; $ui.Initials.Text = Get-TdInitials $About.Person
    $ui.PersonMail.Text = $About.Mail; $ui.PersonMail.Visibility = if ($About.Mail) { 'Visible' } else { 'Collapsed' }
    $ui.AboutRows.Children.Clear()
    $start = ([DateTimeOffset]$v.State.startedUtc).LocalDateTime
    $rows = [ordered]@{}
    foreach ($k in $About.Rows.Keys) { $rows[$k] = $About.Rows[$k] }
    $rows['Setup started'] = if ($start.Date -eq (Get-Date).Date) { $start.ToString('t') } else { $start.ToString('g') }
    foreach ($k in $rows.Keys) {
        if (-not $rows[$k]) { continue }
        $label = New-Object Windows.Controls.TextBlock -Property @{ Text = $k; FontSize = 12; Margin = '0,10,0,0' }
        $value = New-Object Windows.Controls.TextBlock -Property @{ Text = $rows[$k]; FontSize = 14; TextWrapping = 'Wrap' }
        $label.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'Soft')
        $value.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'Ink')
        [void]$ui.AboutRows.Children.Add($label); [void]$ui.AboutRows.Children.Add($value)
    }
}

function Get-TdSupportText {
    <# What "Copy details" puts on the clipboard. #>
    param($Config, $State, $About)
    $open = @($Config.items | Where-Object { $State.items.($_.id).status -ne 'ok' } | ForEach-Object { "  - $($_.name): $($State.items.($_.id).detail)" })
    if (-not $open.Count) { $open = @('  - nothing') }
    (@("Name: $($About.Person)", "Email: $($About.Mail)", "Account: $env:USERDOMAIN\$env:USERNAME") + @($About.Rows.Keys | ForEach-Object { "${_}: $($About.Rows[$_])" }) + @("Run: $($State.runId)", 'Still open:') + $open) -join "`r`n"
}

function Get-TdTheme {
    if ([Windows.SystemParameters]::HighContrast) { return 'Contrast' }
    $k = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction SilentlyContinue
    if ((Get-TdProp $k 'AppsUseLightTheme' 1) -eq 0) { 'Dark' } else { 'Light' }
}

function Set-TdTheme {
    param($Window, [string]$Theme, [string]$Accent)
    $base = [Windows.Media.ColorConverter]::ConvertFromString($Accent)
    if ($Theme -eq 'Contrast') {
        $c = [Windows.SystemColors]
        $map = @{ Bg = $c::WindowColor; Side = $c::WindowColor; Ink = $c::WindowTextColor; Soft = $c::WindowTextColor; Line = $c::WindowTextColor; Track = $c::GrayTextColor; Hover = $c::WindowColor
                  Edge = $c::WindowTextColor; Accent = $c::HotTrackColor; Fill = $c::HighlightColor; OnFill = $c::HighlightTextColor; Ok = $c::WindowTextColor; Bad = $c::WindowTextColor }
    } elseif ($Theme -eq 'Dark') {
        # Mix the brand color with white so it can be read on a dark background.
        $mix = { param($v) [byte][Math]::Round($v + (255 - $v) * 0.55) }
        $map = @{ Bg = '#1C2226'; Side = '#232B30'; Ink = '#F1F5F7'; Soft = '#B3C0C8'; Line = '#36414A'; Track = '#3A464F'; Hover = '#2A3339'; Edge = '#8797A2'; Ok = '#5CC48D'; Bad = '#FF9C92'
                  Accent = [Windows.Media.Color]::FromRgb((& $mix $base.R), (& $mix $base.G), (& $mix $base.B)); Fill = $base; OnFill = '#FFFFFF' }
    } else { $map = @{ Accent = $base; Fill = $base } }
    foreach ($k in $map.Keys) {
        $color = if ($map[$k] -is [string]) { [Windows.Media.ColorConverter]::ConvertFromString($map[$k]) } else { $map[$k] }
        $b = New-Object Windows.Media.SolidColorBrush $color; $b.Freeze()
        $Window.Resources[$k] = [Windows.Media.SolidColorBrush]$b       # the cast removes PowerShell's wrapper, which WPF rejects
    }
}

function New-TdWindow {
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$State, [string]$Folder = $PSScriptRoot, [string]$Theme = (Get-TdTheme))
    [xml]$xaml = Get-Content -LiteralPath "$PSScriptRoot\Touchdown.xaml" -Raw
    $w = [Windows.Markup.XamlReader]::Load((New-Object Xml.XmlNodeReader $xaml))
    Set-TdTheme -Window $w -Theme $Theme -Accent $Config.brand.accent
    $ui = @{}
    foreach ($n in 'Page', 'BarClose', 'BarMin', 'Logo', 'Company', 'DoneMark', 'Heading', 'Subtitle', 'ProgressArea', 'Progress', 'Elapsed', 'Count', 'Action', 'Support', 'Help',
        'Computer', 'Copy', 'Ticket', 'AcceptArea', 'Accept', 'AcceptText', 'AcceptLink', 'AcceptHint', 'Side', 'Initials', 'PersonName', 'PersonMail', 'AboutRows', 'YouArea', 'YouTitle', 'YouRows', 'AutoArea', 'AutoTitle', 'AutoRows') { $ui[$n] = $w.FindName($n) }
    $w.Title = "Touchdown: $($Config.brand.title)"
    $ui.Company.Text = $Config.brand.company; $ui.Heading.Text = $Config.brand.title; $ui.Subtitle.Text = $Config.brand.subtitle
    $ui.Support.Text = $Config.brand.support; $ui.Computer.Text = "This computer: $env:COMPUTERNAME"

    # Put a logo.png in the Client folder and it replaces the company name.
    $logo = Join-Path $Folder 'logo.png'
    if (Test-Path -LiteralPath $logo) {
        try {
            $img = New-Object Windows.Media.Imaging.BitmapImage; $img.BeginInit(); $img.CacheOption = 'OnLoad'; $img.UriSource = [Uri](Resolve-Path -LiteralPath $logo).ProviderPath; $img.EndInit()
            $ui.Logo.Source = $img; $ui.Logo.Visibility = 'Visible'; $ui.Company.Visibility = 'Collapsed'
            [Windows.Automation.AutomationProperties]::SetName($ui.Logo, $Config.brand.company)
        } catch { }       # a bad picture must not stop the window
    }

    # A small check mark in the brand color for the taskbar.
    $dv = New-Object Windows.Media.DrawingVisual; $dc = $dv.RenderOpen()
    $dc.DrawEllipse($w.Resources['Fill'], $null, '16,16', 16, 16)
    $pen = New-Object Windows.Media.Pen ([Windows.Media.Brushes]::White), 3.5
    $dc.DrawLine($pen, '9,16.5', '14,21.5'); $dc.DrawLine($pen, '13,21.5', '23,11.5'); $dc.Close()
    $bmp = New-Object Windows.Media.Imaging.RenderTargetBitmap 32, 32, 96, 96, ([Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($dv); $w.Icon = $bmp

    # Items with a button are the person's job. The rest install by themselves.
    $rows = [ordered]@{}
    foreach ($i in $Config.items) {
        $g = New-Object Windows.Controls.Grid -Property @{ MinHeight = 38 }
        foreach ($width in '36', '*', 'Auto') { $c = New-Object Windows.Controls.ColumnDefinition; $c.Width = [Windows.GridLength](New-Object Windows.GridLengthConverter).ConvertFromString($width); $g.ColumnDefinitions.Add($c) }
        $mark = New-Object Windows.Controls.ContentControl -Property @{ Width = 22; Height = 22; HorizontalAlignment = 'Left'; VerticalAlignment = 'Top'; Margin = '0,1,0,0'; Style = $w.FindResource('Mark') }
        $text = New-Object Windows.Controls.StackPanel -Property @{ VerticalAlignment = 'Center' }
        $name = New-Object Windows.Controls.TextBlock -Property @{ Text = $i.name; FontSize = 15; TextWrapping = 'Wrap' }
        $note = New-Object Windows.Controls.TextBlock -Property @{ FontSize = 13; TextWrapping = 'Wrap'; Margin = '0,1,0,0' }
        $name.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'Ink')
        [void]$text.Children.Add($name); [void]$text.Children.Add($note)
        [Windows.Controls.Grid]::SetColumn($text, 1)
        [void]$g.Children.Add($mark); [void]$g.Children.Add($text)
        $btn = $null
        $fix = Get-TdProp $i 'fix'
        if ($fix) {
            $btn = New-Object Windows.Controls.Button -Property @{ Content = $fix.label; Style = $w.FindResource('PlainButton'); VerticalAlignment = 'Center'; Margin = '12,0,-3,0'; Tag = $i }
            [Windows.Automation.AutomationProperties]::SetName($btn, "$($fix.label): $($i.name)")
            [Windows.Controls.Grid]::SetColumn($btn, 2)
            [void]$g.Children.Add($btn)
        }
        $b = New-Object Windows.Controls.Border -Property @{ Padding = '0,8'; Child = $g }
        $panel = if ($fix) { $ui.YouRows } else { $ui.AutoRows }
        [void]$panel.Children.Add($b)
        $rows[$i.id] = [pscustomobject]@{ Border = $b; Mark = $mark; Note = $note; Button = $btn; Item = $i; Shown = '' }
    }

    $script:TdView = [pscustomobject]@{
        Window = $w; Ui = $ui; Rows = $rows; Config = $Config; State = $State; Done = $false; Stuck = $false; CopiedAt = $null; About = $null
        Animate = [Windows.SystemParameters]::ClientAreaAnimation
    }
    foreach ($r in $rows.Values) {
        if ($r.Button) {
            $r.Button.Add_Click({
                if (-not (Open-TdFix $this.Tag.fix)) { $script:TdView.Rows[$this.Tag.id].Note.Text = "This isn't on your computer yet. Give it a few minutes and try again." }
            })
        }
    }
    $ui.Ticket.Add_Click({
        $v = $script:TdView
        try { [Windows.Clipboard]::SetText((Get-TdSupportText $v.Config $v.State $v.About)); $copied = $true } catch { $copied = $false }
        try { Start-Process -FilePath ([string]$v.Config.brand.ticketUrl); $opened = $true } catch { $opened = $false }
        $v.Ui.Support.Text = if (-not $opened) { "The help desk website didn't open. $($v.Config.brand.support)" }
                             elseif ($copied) { 'Your details are copied. Paste them into the ticket.' } else { $v.Config.brand.support }
    })
    # Optional "I agree" box. Close stays off until it is ticked.
    $acc = Get-TdProp $Config 'accept'
    if ($acc) {
        $ui.AcceptText.Text = $acc.text
        if (Get-TdProp $acc 'linkUrl') {
            $ui.AcceptLink.Content = Get-TdProp $acc 'linkLabel' 'Read it here'; $ui.AcceptLink.Visibility = 'Visible'
            # The box only turns on once the policy has been opened.
            if (-not (Get-TdProp $State 'policyOpenedUtc')) { $ui.Accept.IsEnabled = $false; $ui.AcceptHint.Visibility = 'Visible' }
        }
        $ui.AcceptLink.Add_Click({
            $v = $script:TdView
            try { Start-Process -FilePath ([string]$v.Config.accept.linkUrl) } catch { $v.Ui.AcceptHint.Text = "The policy didn't open. Try again."; return }
            if (-not (Get-TdProp $v.State 'policyOpenedUtc')) { $v.State | Add-Member -NotePropertyName policyOpenedUtc -NotePropertyValue ([DateTime]::UtcNow.ToString('o')) -Force }
            $v.Ui.Accept.IsEnabled = $true; $v.Ui.AcceptHint.Visibility = 'Collapsed'
        })
        $ui.Accept.Add_Click({ $v = $script:TdView; if ($v.Done) { $v.Ui.Action.IsEnabled = [bool]$v.Ui.Accept.IsChecked } })
    }
    $ui.BarMin.Add_Click({ $script:TdView.Window.WindowState = 'Minimized' })
    $ui.BarClose.Add_Click({ $script:TdView.Window.Close() })
    $ui.Action.Add_Click({
        $v = $script:TdView
        if ($v.Done -and $v.Ui.AcceptArea.Visibility -eq 'Visible' -and $v.Ui.Accept.IsChecked) { $v.State | Add-Member -NotePropertyName acceptedUtc -NotePropertyValue ([DateTime]::UtcNow.ToString('o')) -Force }
        $v.Window.Close()
    })
    $ui.Copy.Add_Click({
        $v = $script:TdView
        try { [Windows.Clipboard]::SetText((Get-TdSupportText $v.Config $v.State $v.About)); $v.Ui.Copy.Content = 'Copied' } catch { $v.Ui.Copy.Content = 'Try again' }
        $v.CopiedAt = [DateTime]::UtcNow
    })
    # Until the details arrive, show what is known right away.
    Set-TdAbout ([pscustomobject]@{ Person = $env:USERNAME; Mail = ''; Rows = [ordered]@{ 'Computer name' = $env:COMPUTERNAME } })
    # A very small screen gets the checklist only.
    if ([Windows.SystemParameters]::WorkArea.Width -lt 920) { $ui.Side.Visibility = 'Collapsed'; $ui.Computer.Visibility = 'Visible'; $w.Width = 560 }
    $w.MaxHeight = [Windows.SystemParameters]::WorkArea.Height - 32
    $w.Add_SizeChanged({ Move-TdWindow })
    $script:TdView
}

function Move-TdWindow {
    # Right side, middle of the screen: Company Portal opens in the center.
    # Stops moving it once the person has dragged it somewhere.
    $w = $script:TdView.Window; $a = [Windows.SystemParameters]::WorkArea
    $last = $w.Tag
    if ($w.WindowState -ne 'Normal') { return }
    if ($last -and ([Math]::Abs($w.Left - $last.X) -gt 2 -or [Math]::Abs($w.Top - $last.Y) -gt 2)) { return }
    $x = $a.Right - $w.ActualWidth - 24; $y = $a.Top + [Math]::Max(16, ($a.Height - $w.ActualHeight) / 2)
    $w.Left = $x; $w.Top = $y; $w.Tag = New-Object Windows.Point $x, $y
}

function Update-TdLeftover {
    # On the finish screen: show only optional items that are still going, and drop each one when it is done.
    $v = $script:TdView; $you = 0; $auto = 0
    foreach ($r in $v.Rows.Values) {
        if ($v.State.items.($r.Item.id).status -eq 'ok') { $r.Mark.Tag = 'ok'; $r.Border.Visibility = 'Collapsed' } elseif ($r.Button) { $you++ } else { $auto++ }
    }
    $v.Ui.YouArea.Visibility  = if ($you) { 'Visible' } else { 'Collapsed' }
    $v.Ui.AutoArea.Visibility = if ($auto) { 'Visible' } else { 'Collapsed' }
}

function Update-TdWindow {
    <# Redraws only what changed. Safe to call as often as you like. #>
    $v = $script:TdView; $ui = $v.Ui; $w = $v.Window; $state = $v.State
    if ($v.CopiedAt -and ([DateTime]::UtcNow - $v.CopiedAt).TotalSeconds -gt 3) { $ui.Copy.Content = 'Copy details'; $v.CopiedAt = $null }
    if ($v.Done) { Update-TdLeftover; return }

    $required = @($v.Config.items | Where-Object { $_.required }); $done = 0; $next = $true; $youOpen = 0
    $minutes = ([DateTime]::UtcNow - ([DateTimeOffset]$state.startedUtc).UtcDateTime).TotalMinutes
    foreach ($r in $v.Rows.Values) {
        $s = $state.items.($r.Item.id)
        if ($r.Item.required -and $s.status -eq 'ok') { $done++ }
        $view = Get-TdRowView -Item $r.Item -ItemState $s -Animate $v.Animate -Minutes $minutes
        # Only the next thing to do gets the solid button, so it is clear where to click.
        $main = $false
        if ($view.Button) { $main = $next; $next = $false; $youOpen++ }
        $key = "$($view.Mark)|$($view.Note)|$main"
        if ($r.Shown -eq $key) { continue }
        $r.Shown = $key
        $r.Mark.Tag = [string]$view.Mark
        [Windows.Automation.AutomationProperties]::SetName($r.Mark, $view.Word)
        $r.Note.Text = $view.Note
        $r.Note.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $(if ($view.Mark -eq 'late') { 'Bad' } else { 'Soft' }))
        if ($r.Button) {
            $r.Button.Visibility = if ($view.Button) { 'Visible' } else { 'Collapsed' }
            $r.Button.Style = $w.FindResource($(if ($main) { 'MainButton' } else { 'PlainButton' }))
        }
    }
    $ui.YouArea.Visibility  = if ($ui.YouRows.Children.Count) { 'Visible' } else { 'Collapsed' }
    $ui.AutoArea.Visibility = if ($ui.AutoRows.Children.Count) { 'Visible' } else { 'Collapsed' }
    $ui.YouTitle.Text = if ($youOpen) { 'For you to do' } else { 'Your part is done' }
    $ui.Progress.Maximum = $required.Count; $ui.Progress.Value = $done
    $count = "$done of $($required.Count) required items done"
    if ($ui.Count.Text -ne $count) { $ui.Count.Text = $count }
    $time = Format-TdDuration ([DateTime]::UtcNow - ([DateTimeOffset]$state.startedUtc).UtcDateTime).TotalMinutes
    $ui.Elapsed.Text = if ($time -match '\d') { $time } else { '' }

    # Stuck: what is left went past its limit. Say so plainly, and keep checking in case it finishes.
    $stuck = (Get-TdOutcome $v.Config $state) -eq 'stuck'
    if ($stuck -ne [bool]$v.Stuck) {
        $v.Stuck = $stuck; $b = $v.Config.brand
        $ui.Heading.Text  = if ($stuck) { Get-TdProp $b 'stuckTitle' "Some apps didn't finish" } else { $b.title }
        $ui.Subtitle.Text = if ($stuck) { Get-TdProp $b 'stuckText' "You can start using your computer. We'll keep trying in the background, and this will change to ""You're all set"" if they finish." } else { $b.subtitle }
        $ui.DoneMark.Tag = 'late'; $ui.DoneMark.Visibility = if ($stuck) { 'Visible' } else { 'Collapsed' }
        $ui.ProgressArea.Visibility = if ($stuck) { 'Collapsed' } else { 'Visible' }
        $ui.Ticket.Visibility = if ($stuck -and (Get-TdProp $b 'ticketUrl')) { 'Visible' } else { 'Collapsed' }
        $ui.Action.Content = if ($stuck) { 'Close for now' } else { 'Finish later' }
        $ui.Support.Text = $b.support
        if ($stuck -and $w.IsVisible) { if ($w.WindowState -eq 'Minimized') { $w.WindowState = 'Normal' }; [void]$w.Activate() }
    }
    # While stuck, show only what didn't finish.
    $youLeft = 0; $autoLeft = 0
    foreach ($r in $v.Rows.Values) {
        $hide = $stuck -and $state.items.($r.Item.id).status -eq 'ok'
        $r.Border.Visibility = if ($hide) { 'Collapsed' } else { 'Visible' }
        if (-not $hide) { if ($r.Button) { $youLeft++ } else { $autoLeft++ } }
    }
    if ($stuck) {
        $ui.YouTitle.Text = 'Not finished'; $ui.AutoTitle.Text = if ($youLeft) { 'Also not finished' } else { 'Not finished' }
        $ui.YouArea.Visibility = if ($youLeft) { 'Visible' } else { 'Collapsed' }; $ui.AutoArea.Visibility = if ($autoLeft) { 'Visible' } else { 'Collapsed' }
    } else { $ui.AutoTitle.Text = 'Installing on its own' }

    if ($state.result -eq 'completed') {
        $v.Done = $true
        $ui.DoneMark.Tag = 'ok'; $ui.Ticket.Visibility = 'Collapsed'; $ui.Support.Text = $v.Config.brand.support
        $ui.Heading.Text = $v.Config.brand.doneTitle
        $ui.Subtitle.Text = $v.Config.brand.doneText + $(if ($time) { "`nSetup took $time." } else { '' })
        $ui.DoneMark.Visibility = 'Visible'
        $ui.ProgressArea.Visibility = 'Collapsed'
        $ui.YouTitle.Text = 'Optional, whenever you like'; $ui.AutoTitle.Text = 'Still finishing in the background'
        Update-TdLeftover
        $ui.Action.Content = 'Close'; $ui.Action.Style = $w.FindResource('MainButton'); $ui.Action.ToolTip = $null
        if ((Test-TdNeedsAccept $v.Config $state)) {
            $ui.AcceptArea.Visibility = 'Visible'; $ui.Action.IsEnabled = [bool]$ui.Accept.IsChecked
            $ui.Action.ToolTip = 'Tick the box first.'
        }
        if ($w.IsVisible) { if ($w.WindowState -eq 'Minimized') { $w.WindowState = 'Normal' }; [void]$w.Activate() }
    }
}
