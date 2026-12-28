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

function Send-TdClick {
    <# Tells IT what the person just did. Start-Touchdown.ps1 fills in Report. #>
    param([string]$Type, [string]$Detail = '')
    if ($script:TdView.Report) { & $script:TdView.Report ([pscustomobject]@{ type = $Type; detail = $Detail }) }
}

$script:BusyNote = 'One moment, still opening something else.'
$script:NotYetNote = "This isn't on your computer yet. Give it a few minutes and try again."
function Clear-TdBusyNote {
    <# Nothing is opening any more: the rows that had to wait get their own words back. #>
    foreach ($r in $script:TdView.Rows.Values) { if ($r.Note.Text -eq $script:BusyNote) { $r.Note.Text = $r.Before } }
}

function Test-TdNeedsAccept {
    <# True when the checklist asks people to agree and this person has not yet. #>
    param($Config, $State)
    [bool]((Get-TdProp $Config 'accept') -and -not (Get-TdProp $State 'acceptedUtc'))
}

function Get-TdPolicyMode {
    <# text: the policy itself is typed in the checklist. link: it opens somewhere else. Older checklists don't say, and work the way they always did. #>
    param($Accept)
    $m = Get-TdProp $Accept 'mode'
    if ($m) { $m } elseif (Get-TdProp $Accept 'linkUrl') { 'link' } else { 'text' }
}
function Test-TdMustAnswer {
    <# True when the window has to stay until the policy is accepted or declined. #>
    param($Config, $State)
    [bool]((Test-TdNeedsAccept $Config $State) -and (Get-TdProp $Config.accept 'mustAnswer' $false))
}
function Test-TdTypedPolicy { param($Accept) (Get-TdProp $Accept 'mode') -eq 'text' }

function Get-TdPolicyWording {
    <# The sentence beside the box. With a typed policy, 'text' is the policy, so the sentence is made from its title. #>
    param($Accept)
    if (Test-TdTypedPolicy $Accept) { "I have read and agree to: $(Get-TdProp $Accept 'title' 'the policy above')" } else { [string]$Accept.text }
}

function Get-TdPolicyDetail {
    <# The policy part of an accept or decline. #>
    param($Config, $State, [string]$Reason = '')
    $a = $Config.accept; $mode = Get-TdPolicyMode $a
    if ($Reason.Length -gt 500) { $Reason = $Reason.Substring(0, 500) }
    [pscustomobject][ordered]@{
        name = [string](Get-TdProp $a 'title' 'Policy'); mode = $mode; wording = (Get-TdPolicyWording $a)
        address = $(if ($mode -eq 'link') { [string](Get-TdProp $State 'policyOpenedUrl' '') } else { '' })      # what they really opened, empty if they never did
        sha256 = $(if ($mode -eq 'text') { Get-TdTextHash $a.text } else { [string](Get-TdProp $State 'policySha256' '') })
        openedUtc = [string](Get-TdProp $State 'policyOpenedUtc' ''); decidedUtc = [string](Get-TdProp $State 'acceptedUtc' (Get-TdProp $State 'declinedUtc' ''))
        reason = $Reason; timesDeclined = [int](Get-TdProp $State 'timesDeclined' 0)
    }
}

function Clear-TdPolicyOpened {
    # Next time they read it again before the box turns on.
    param($State)
    foreach ($n in 'policyOpenedUtc', 'policyOpenedUrl', 'policySha256') { $State.PSObject.Properties.Remove($n) }
}

function Get-TdDeclineNote {
    <# For the log, which other people on this computer can read. So it does not repeat the reason. #>
    param($Config, $State)
    $n = [int](Get-TdProp $State 'timesDeclined' 1)
    "Declined: $(Get-TdProp $Config.accept 'title' 'the policy')$(if ($n -gt 1) { ", $n times now" }). $(if (Test-TdSignOutOnDecline $Config) { 'They are being signed out. ' })It comes back at the next sign-in."
}

function Get-TdAcceptNote {
    <# What goes in the log and the message when someone agrees. #>
    param($Config, $State)
    $opened = Get-TdProp $State 'policyOpenedUtc'
    $first = if ($opened) { "Opened the policy at $(([DateTimeOffset]$opened).UtcDateTime.ToString('yyyy-MM-dd HH:mm')) UTC." } elseif ((Get-TdPolicyMode $Config.accept) -eq 'link') { 'Did not open the policy.' } else { '' }
    ("$first Agreed: $(Get-TdPolicyWording $Config.accept)").Trim()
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
    } else {        # the same colors as Touchdown.xaml, so the window can come back from dark or high contrast
        $map = @{ Bg = '#FFFFFF'; Side = '#F2F6F7'; Ink = '#17232B'; Soft = '#52626C'; Line = '#DDE4E8'; Track = '#E6ECEF'; Hover = '#EEF3F5'; Edge = '#7B8A94'; Ok = '#1B7F4B'; Bad = '#B3261E'
                  Accent = $base; Fill = $base; OnFill = '#FFFFFF' }
    }
    foreach ($k in $map.Keys) {
        $color = if ($map[$k] -is [string]) { [Windows.Media.ColorConverter]::ConvertFromString($map[$k]) } else { $map[$k] }
        $b = New-Object Windows.Media.SolidColorBrush $color; $b.Freeze()
        $Window.Resources[$k] = [Windows.Media.SolidColorBrush]$b       # the cast removes PowerShell's wrapper, which WPF rejects
    }
}

function Get-TdLook {
    <# Changes when Windows changes its look. High contrast themes differ only in their colors, so those are part of it. #>
    $t = Get-TdTheme; $c = [Windows.SystemColors]
    if ($t -eq 'Contrast') { "$t|$($c::WindowColor)|$($c::WindowTextColor)|$($c::HighlightColor)|$($c::HighlightTextColor)|$($c::HotTrackColor)|$($c::GrayTextColor)" } else { $t }
}

function Update-TdLook {
    <# Follows light, dark and high contrast while the window is open. #>
    $v = $script:TdView; if (-not $v.Look) { return }          # a look was asked for by name
    $now = Get-TdLook
    if ($now -ne $v.Look) { $v.Look = $now; Set-TdTheme -Window $v.Window -Theme $now.Split('|')[0] -Accent $v.Config.brand.accent }
}

function Send-TdSpoken {
    # Tells screen readers that this text just changed.
    param($Element)
    if (-not $script:TdView.Window.IsVisible) { return }
    $p = [Windows.Automation.Peers.UIElementAutomationPeer]::CreatePeerForElement($Element)
    if ($p) { $p.RaiseAutomationEvent([Windows.Automation.Peers.AutomationEvents]::LiveRegionChanged) }
}

function Update-TdPolicyRead {
    <# Typed policy: turns the box on once the end has been on screen. Text that fits needs no scrolling. #>
    $v = $script:TdView; $b = $v.Ui.PolicyText
    if ($v.PolicyRead -or -not $v.Done -or -not $v.Window.IsVisible -or -not $b.IsVisible -or $b.ViewportHeight -le 0) { return }
    if (-not (Get-TdProp $v.State 'policyOpenedUtc')) { $v.State | Add-Member -NotePropertyName policyOpenedUtc -NotePropertyValue ([DateTime]::UtcNow.ToString('o')) -Force }
    if ($b.VerticalOffset + $b.ViewportHeight -lt $b.ExtentHeight - 4) { return }
    # On a short screen the box itself can be out of view. Its last line has to be on screen too.
    $m = $v.Ui.Main; $end = $b.TranslatePoint((New-Object Windows.Point 0, $b.ActualHeight), $m).Y
    if ($end -gt $m.ViewportHeight + 14 -or $end -lt 20) { return }
    $scrolled = $b.ExtentHeight -gt $b.ViewportHeight + 4
    $v.PolicyRead = $true; $v.Ui.Accept.IsEnabled = $true; $v.Ui.AcceptLink.Visibility = 'Collapsed'
    $v.Ui.AcceptHint.Text = 'Tick the box to accept.'; Send-TdSpoken $v.Ui.AcceptHint
    Send-TdClick 'policy' $(if ($scrolled) { 'Read to the end.' } else { 'It was all on screen.' })
}

function Set-TdSize {
    <# Fits the window to this much screen. A very small screen gets the checklist only. #>
    param([double]$Width, [double]$Height)
    $v = $script:TdView; $ui = $v.Ui; $small = $Width -lt 920
    $ui.Side.Visibility = if ($small) { 'Collapsed' } else { 'Visible' }; $ui.Computer.Visibility = if ($small) { 'Visible' } else { 'Collapsed' }
    $v.Window.Width = if ($small) { 560 } else { 880 }; $v.Window.MaxHeight = $Height - 32
    $ui.PolicyText.MaxHeight = [Math]::Max(96, [Math]::Min(250, $Height - 480))
}

function Update-TdFit {
    <# Too short for the heading, the policy and a few rows? Then everything above the buttons scrolls together. #>
    $v = $script:TdView; $ui = $v.Ui
    $need = $ui.Top.DesiredSize.Height + $ui.AcceptArea.DesiredSize.Height + [Math]::Min(120, $ui.RowScroll.ExtentHeight)
    $to = if ($need -gt $v.Window.MaxHeight - 40 - $ui.Foot.DesiredSize.Height + 1) { 'Auto' } else { 'Disabled' }       # 40: the bar at the top
    if ("$($ui.Main.VerticalScrollBarVisibility)" -ne $to) { $ui.Main.VerticalScrollBarVisibility = $to }
}

function Show-TdDecline {
    <# Swaps the policy for "Are you sure?", or back. #>
    param([bool]$On)
    $v = $script:TdView; $ui = $v.Ui
    $ui.PolicyArea.Visibility = if ($On) { 'Collapsed' } else { 'Visible' }; $ui.DeclineArea.Visibility = if ($On) { 'Visible' } else { 'Collapsed' }
    foreach ($b in $ui.Action, $ui.Decline) { $b.Visibility = if ($On) { 'Collapsed' } else { 'Visible' } }
    if ($On) { [void]$ui.Reason.Focus(); Send-TdSpoken $ui.DeclineTitle } else { [void]$ui.Decline.Focus() }
    # On a short screen, start at the top of what they have to read.
    $v.Window.UpdateLayout(); $v.Window.UpdateLayout()          # twice: the first can turn scrolling on
    $top = if ($On) { $ui.DeclineArea } else { $ui.PolicyArea }
    $ui.Main.ScrollToVerticalOffset($ui.Main.VerticalOffset + $top.TranslatePoint((New-Object Windows.Point 0, 0), $ui.Main).Y - 8)
}

function New-TdWindow {
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$State, [string]$Folder = $PSScriptRoot, [string]$Theme, [Windows.Size]$Screen)
    # Theme and Screen are for trying things out. Left out, the window follows Windows.
    [xml]$xaml = Get-Content -LiteralPath "$PSScriptRoot\Touchdown.xaml" -Raw
    $w = [Windows.Markup.XamlReader]::Load((New-Object Xml.XmlNodeReader $xaml))
    $look = if ($Theme) { '' } else { Get-TdLook }
    Set-TdTheme -Window $w -Theme $(if ($Theme) { $Theme } else { $look.Split('|')[0] }) -Accent $Config.brand.accent
    $ui = @{}
    foreach ($n in 'Page', 'Main', 'Top', 'Foot', 'RowScroll', 'BarClose', 'BarMin', 'Logo', 'Company', 'DoneMark', 'Heading', 'Subtitle', 'ProgressArea', 'Progress', 'Elapsed', 'Count', 'Action', 'Support', 'Help',
        'Computer', 'Copy', 'Ticket', 'AcceptArea', 'Accept', 'AcceptText', 'AcceptLink', 'AcceptHint', 'PolicyArea', 'PolicyTitle', 'PolicyText', 'Decline', 'DeclineArea', 'DeclineTitle', 'DeclineText', 'Reason', 'DeclineBack', 'DeclineYes', 'Side', 'Initials', 'PersonName', 'PersonMail', 'AboutRows', 'YouArea', 'YouTitle', 'YouRows', 'AutoArea', 'AutoTitle', 'AutoRows') { $ui[$n] = $w.FindName($n) }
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
        $rows[$i.id] = [pscustomobject]@{ Border = $b; Mark = $mark; Note = $note; Button = $btn; Item = $i; Shown = ''; Before = ''; Name = $name }
    }

    $script:TdView = [pscustomobject]@{
        Window = $w; Ui = $ui; Rows = $rows; Config = $Config; State = $State; Done = $false; Stuck = $false; CopiedAt = $null; About = $null; Report = $null; Open = $null; Opening = ''; Pressed = $false
        LinkOpened = $null; PolicyRead = $false; Declined = $false; Reason = ''; Answered = $false; TriedToClose = $false; Look = $look; Screen = $null
        Animate = [Windows.SystemParameters]::ClientAreaAnimation
    }
    foreach ($r in $rows.Values) {
        if ($r.Button) {
            $r.Button.Add_Click({
                $v = $script:TdView; $row = $v.Rows[$this.Tag.id]
                if ($v.Open) {          # opened on its own thread: Windows can take a minute, and the window must not freeze
                    if (& $v.Open $this.Tag $true) { Send-TdClick 'info' "Clicked '$($this.Tag.fix.label)' for $($this.Tag.name)."; $row.Note.Text = 'Opening. This can take a minute.' }
                    elseif ($v.Opening -eq $this.Tag.id) { $row.Note.Text = 'Opening. This can take a minute.' }
                    elseif ($row.Note.Text -ne $script:BusyNote) { $row.Before = $row.Note.Text; $row.Note.Text = $script:BusyNote }
                    return
                }
                $opened = Open-TdFix $this.Tag.fix
                Send-TdClick 'info' "Clicked '$($this.Tag.fix.label)' for $($this.Tag.name)$(if (-not $opened) { ', but it is not on the computer yet' })."
                if (-not $opened) { $script:TdView.Rows[$this.Tag.id].Note.Text = $script:NotYetNote }
            })
        }
    }
    $ui.Ticket.Add_Click({
        $v = $script:TdView
        try { [Windows.Clipboard]::SetText((Get-TdSupportText $v.Config $v.State $v.About)); $copied = $true } catch { $copied = $false }
        try { Start-Process -FilePath ([string]$v.Config.brand.ticketUrl); $opened = $true } catch { $opened = $false }
        Send-TdClick 'info' "Clicked 'Open a ticket'$(if (-not $opened) { ', but the help desk website did not open' })."
        $v.Ui.Support.Text = if (-not $opened) { "The help desk website didn't open. $($v.Config.brand.support)" }
                             elseif ($copied) { 'Your details are copied. Paste them into the ticket.' } else { $v.Config.brand.support }
    })
    # Optional policy. The button stays off until the box is ticked, and the box stays off until the policy was read or opened.
    $acc = Get-TdProp $Config 'accept'
    if ($acc) {
        $ui.AcceptText.Text = Get-TdPolicyWording $acc
        [Windows.Automation.AutomationProperties]::SetName($ui.Accept, $ui.AcceptText.Text)
        if (Get-TdProp $acc 'mode') { $ui.PolicyTitle.Text = Get-TdProp $acc 'title' 'Please read this policy'; $ui.PolicyTitle.Visibility = 'Visible' }
        if (Test-TdTypedPolicy $acc) {
            if (-not (Get-TdProp $State 'acceptedUtc')) { Clear-TdPolicyOpened $State }          # the wording may have changed since last time
            $ui.PolicyText.Text = $acc.text; $ui.PolicyText.Visibility = 'Visible'
            [Windows.Automation.AutomationProperties]::SetName($ui.PolicyText, $ui.PolicyTitle.Text)
            [Windows.Automation.AutomationProperties]::SetHelpText($ui.PolicyText, 'Read to the end to turn on the box below. Control and End takes you there.')
            $ui.Accept.IsEnabled = $false; $ui.AcceptHint.Text = 'Scroll to the end of the policy first.'; $ui.AcceptHint.Visibility = 'Visible'
            $ui.AcceptLink.Content = 'Go to the end'; $ui.AcceptLink.Visibility = 'Visible'
            $ui.PolicyText.AddHandler([Windows.Controls.ScrollViewer]::ScrollChangedEvent, [Windows.Controls.ScrollChangedEventHandler]{ Update-TdPolicyRead })
            # A screen reader can reach the end without scrolling. The cursor at the end counts too.
            $ui.PolicyText.Add_SelectionChanged({ $b = $script:TdView.Ui.PolicyText; if ($b.Text.Length -and $b.SelectionStart + $b.SelectionLength -ge $b.Text.Length) { $b.ScrollToEnd(); $b.BringIntoView() } })
        } elseif (Get-TdProp $acc 'linkUrl') {
            if ((Get-TdProp $State 'policyOpenedUrl' $acc.linkUrl) -ne $acc.linkUrl) { Clear-TdPolicyOpened $State }       # a different policy than the one they opened
            $ui.AcceptLink.Content = Get-TdProp $acc 'linkLabel' 'Read it here'; $ui.AcceptLink.Visibility = 'Visible'
            # The box only turns on once the policy has been opened.
            if (-not (Get-TdProp $State 'policyOpenedUtc')) { $ui.Accept.IsEnabled = $false; $ui.AcceptHint.Visibility = 'Visible' }
        }
        $ui.AcceptLink.Add_Click({
            $v = $script:TdView
            if (Test-TdTypedPolicy $v.Config.accept) { $v.Ui.PolicyText.ScrollToEnd(); [void]$v.Ui.PolicyText.Focus(); $v.Ui.PolicyText.BringIntoView(); return }
            try { Start-Process -FilePath ([string]$v.Config.accept.linkUrl) } catch { $v.Ui.AcceptHint.Text = "The policy didn't open. Try again."; Send-TdClick 'info' 'Clicked the policy link, but it did not open.'; return }
            if (-not (Get-TdProp $v.State 'policyOpenedUtc')) { $v.State | Add-Member -NotePropertyName policyOpenedUtc -NotePropertyValue ([DateTime]::UtcNow.ToString('o')) -Force }
            $v.State | Add-Member -NotePropertyName policyOpenedUrl -NotePropertyValue ([string]$v.Config.accept.linkUrl) -Force
            if ($v.LinkOpened) { & $v.LinkOpened $v.Config.accept.linkUrl }
            $v.Ui.Accept.IsEnabled = $true; $v.Ui.AcceptHint.Visibility = 'Collapsed'
            Send-TdClick 'policy'
        })
        $tick = { $v = $script:TdView; if ($v.Done) { $on = [bool]$v.Ui.Accept.IsChecked; $v.Ui.Action.IsEnabled = $on; Send-TdClick $(if ($on) { 'ticked' } else { 'unticked' }) } }
        $ui.Accept.Add_Checked($tick); $ui.Accept.Add_Unchecked($tick)      # not Click: screen readers tick the box without one
        if (Test-TdSignOutOnDecline $Config) {
            $ui.DeclineText.Text = "You'll be signed out of this computer right away, and anything you haven't saved will be lost. Save your work first. We'll ask you again the next time you sign in. Your company will see that you declined."
            $ui.DeclineYes.Content = 'Decline and sign out'
            [Windows.Automation.AutomationProperties]::SetHelpText($ui.Reason, $ui.DeclineText.Text)
        }
        $ui.Decline.Add_Click({ Show-TdDecline $true })
        $ui.DeclineBack.Add_Click({ Show-TdDecline $false })
        $ui.DeclineArea.Add_PreviewKeyDown({ if ($_.Key -eq 'Escape') { $_.Handled = $true; Show-TdDecline $false } })
        $ui.DeclineYes.Add_Click({
            $v = $script:TdView; $s = $v.State
            $s | Add-Member -NotePropertyName declinedUtc -NotePropertyValue ([DateTime]::UtcNow.ToString('o')) -Force
            $s | Add-Member -NotePropertyName timesDeclined -NotePropertyValue (1 + [int](Get-TdProp $s 'timesDeclined' 0)) -Force
            $v.Reason = $v.Ui.Reason.Text.Trim(); $v.Declined = $true; $v.Answered = $true; $v.Pressed = $true
            $v.Window.Close()
        })
    }
    $ui.BarMin.Add_Click({ $script:TdView.Window.WindowState = 'Minimized' })
    $ui.BarClose.Add_Click({ $script:TdView.Window.Close() })
    $ui.Action.Add_Click({
        $v = $script:TdView
        if ($v.Done -and $v.Ui.AcceptArea.Visibility -eq 'Visible' -and $v.Ui.Accept.IsChecked) { $v.State | Add-Member -NotePropertyName acceptedUtc -NotePropertyValue ([DateTime]::UtcNow.ToString('o')) -Force }
        $v.Pressed = $true
        $v.Window.Close()
    })
    # When the policy has to be answered, nothing else closes the window: not the X, not Alt+F4, not the taskbar.
    # If setup itself is stuck there is no policy to answer yet, so then they can close it.
    $w.Add_Closing({
        $v = $script:TdView
        if ($v.Answered -or $v.Stuck -or -not (Test-TdMustAnswer $v.Config $v.State)) { return }
        $_.Cancel = $true; $v.Pressed = $false
        if (-not $v.TriedToClose) { $v.TriedToClose = $true; Send-TdClick 'info' 'Tried to close the window without answering the policy. It stayed open.' }
        if ($v.Done -and $v.Ui.AcceptHint.Visibility -ne 'Visible') { $v.Ui.AcceptHint.Text = "Please answer the policy first."; $v.Ui.AcceptHint.Visibility = 'Visible'; $v.Ui.AcceptHint.BringIntoView(); Send-TdSpoken $v.Ui.AcceptHint }
    })
    $ui.Copy.Add_Click({
        $v = $script:TdView
        try { [Windows.Clipboard]::SetText((Get-TdSupportText $v.Config $v.State $v.About)); $v.Ui.Copy.Content = 'Copied' } catch { $v.Ui.Copy.Content = 'Try again' }
        $v.CopiedAt = [DateTime]::UtcNow
        Send-TdClick 'info' "Clicked 'Copy details'."
    })
    # Until the details arrive, show what is known right away.
    Set-TdAbout ([pscustomobject]@{ Person = $env:USERNAME; Mail = ''; Rows = [ordered]@{ 'Computer name' = $env:COMPUTERNAME } })
    $script:TdView.Screen = [Windows.SystemParameters]::WorkArea.Size
    if ($Screen.IsEmpty -or -not $Screen.Width) { $Screen = $script:TdView.Screen }
    Set-TdSize $Screen.Width $Screen.Height
    $ui.Main.Add_LayoutUpdated({ Update-TdFit })
    $ui.Main.Add_ScrollChanged({ Update-TdPolicyRead })
    $ui.Main.Add_GotKeyboardFocus({ if ($_.OriginalSource -is [Windows.FrameworkElement]) { $_.OriginalSource.BringIntoView() } })          # the Tab key never ends up out of view
    $ui.Main.Add_PreviewMouseWheel({
        # The lists and boxes inside keep the wheel to themselves. On a short screen, pass it on when they have nothing left to scroll.
        $ui = $script:TdView.Ui; $down = $_.Delta -lt 0
        if ($ui.Main.VerticalScrollBarVisibility -ne 'Auto') { return }
        foreach ($b in $ui.PolicyText, $ui.Reason) { if ($_.Source -eq $b -and $(if ($down) { $b.VerticalOffset + $b.ViewportHeight -lt $b.ExtentHeight - 1 } else { $b.VerticalOffset -gt 1 })) { return } }
        $_.Handled = $true; $ui.Main.ScrollToVerticalOffset($ui.Main.VerticalOffset - $_.Delta * 0.4)
    })
    $w.Add_SizeChanged({ Move-TdWindow })
    $w.Add_StateChanged({ Send-TdClick 'info' $(if ($script:TdView.Window.WindowState -eq 'Minimized') { 'Window minimized.' } else { 'Window back on screen.' }) })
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
    Update-TdLook
    # Another screen or another size of text and apps: fit again, or the buttons could end up below the edge.
    $area = [Windows.SystemParameters]::WorkArea.Size
    if ($area -ne $v.Screen) { $v.Screen = $area; Set-TdSize $area.Width $area.Height }
    if ($v.CopiedAt -and ([DateTime]::UtcNow - $v.CopiedAt).TotalSeconds -gt 3) { $ui.Copy.Content = 'Copy details'; $v.CopiedAt = $null }
    # The policy has to be answered: no way to close, and once setup is done no way to hide it either. While installing it can be minimized.
    $must = (Test-TdMustAnswer $v.Config $state) -and (Get-TdOutcome $v.Config $state) -ne 'stuck'
    $ui.BarClose.Visibility = if ($must) { 'Collapsed' } else { 'Visible' }
    $ui.BarMin.Visibility = if ($must -and $state.result -eq 'completed') { 'Collapsed' } else { 'Visible' }
    if ($state.result -ne 'completed') { $ui.Action.Visibility = if ($must) { 'Collapsed' } else { 'Visible' } }
    elseif ($must -and $w.IsVisible -and $w.WindowState -eq 'Minimized') { $w.WindowState = 'Normal' }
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
        [Windows.Automation.AutomationProperties]::SetName($r.Name, $(if ($view.Mark -eq 'ok') { $r.Item.name } else { "$($r.Item.name), $($view.Word)" }))        # the mark is only a picture, so the name says it. The note already says Done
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
    $moved = $ui.Count.Text -and $ui.Count.Text -ne $count          # the first count is not news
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
        $ui.Main.ScrollToHome(); Send-TdSpoken $ui.Heading; $moved = $false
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
        $ui.Action.Visibility = 'Visible'
        $ui.DoneMark.Tag = 'ok'; $ui.Ticket.Visibility = 'Collapsed'; $ui.Support.Text = $v.Config.brand.support
        $ui.Heading.Text = if ($must) { 'One last step' } else { $v.Config.brand.doneTitle }
        $ui.Subtitle.Text = $(if ($must) { 'Your computer is ready. Please answer the policy below to finish.' } else { $v.Config.brand.doneText }) + $(if ($time) { "`nSetup took $time." } else { '' })
        $ui.DoneMark.Visibility = 'Visible'
        $ui.ProgressArea.Visibility = 'Collapsed'
        $ui.YouTitle.Text = 'Optional, whenever you like'; $ui.AutoTitle.Text = 'Still finishing in the background'
        Update-TdLeftover
        $ui.Action.Content = 'Close'; $ui.Action.Style = $w.FindResource('MainButton'); $ui.Action.ToolTip = $null
        if ((Test-TdNeedsAccept $v.Config $state)) {
            $ui.AcceptArea.Visibility = 'Visible'; $ui.Action.IsEnabled = [bool]$ui.Accept.IsChecked
            $ui.Action.ToolTip = 'Tick the box first.'
            [Windows.Controls.ToolTipService]::SetShowOnDisabled($ui.Action, $true)
            $acc = $v.Config.accept; $no = [bool](Get-TdProp $acc 'allowDecline' $false)
            if ($no -or (Get-TdProp $acc 'mode')) { $ui.Action.Content = 'Accept' }
            if ($no) { $ui.Decline.Visibility = 'Visible' }
        }
        $v.Done = $true          # last: if something above fails, all of it is tried again
        $ui.Main.ScrollToHome()
        if ($w.IsVisible) { if ($w.WindowState -eq 'Minimized') { $w.WindowState = 'Normal' }; [void]$w.Activate() }
        Send-TdSpoken $ui.Heading
    } elseif ($moved -and -not $stuck) { Send-TdSpoken $ui.Count }          # one thing at a time: the heading says more than the count
}
