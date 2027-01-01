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
    if ($m -lt 1) { return 'less than 1 min' }
    if ($m -lt 60) { return "$m min" }
    $h = [Math]::Floor($m / 60); $r = $m % 60
    if ($r) { "$h h $r min" } else { "$h h" }
}

# Every word an admin can change with "words" in the checklist. The same names are in touchdown.schema.json.
$script:OurWords = @{
    youTitle = 'For you to do'; youDoneTitle = 'Your part is done'; appsTitle = 'Installing on its own'; appsDoneTitle = 'Installed for you'; backgroundTitle = 'Still finishing in the background'
    lastStepTitle = 'One last step'; lastStepText = 'Your computer is ready. Please answer the policy below to finish.'
    installed = 'Installed'; running = 'Running'; done = 'Done'; backedUp = 'Backed up'; syncing = 'Syncing'; inProgress = 'In progress'; optional = 'Optional'; waiting = 'Waiting'; notInstalled = 'Not installed'; notDone = 'Not done'
    accept = 'Accept'; decline = 'Decline'; goBack = 'Go back'; declineYes = 'Yes, decline'; declineSignOut = 'Decline and sign out'; finishLater = 'Finish later'; close = 'Close'; closeStuck = 'Close for now'; ticket = 'Open a ticket'; copy = 'Copy details'
    declineTitle = 'Are you sure you want to decline?'; declineText = "We'll ask you again the next time you sign in. Your company will see that you declined."
    reasonAsk = 'Why? Write at least {n} characters.'; reasonOptional = 'Why? You can leave this empty.'
}

function Get-TdOwnWord { <# What the admin wrote for this word, or ''. #> param($Words, [string]$Key) $own = Get-TdProp $Words $Key; if ($own -is [string] -and $own.Trim()) { $own } else { '' } }
function Get-TdWord {
    <# A word for the window: the admin's own, or ours. Never for the log: that keeps our words, so it can be searched. #>
    param($Words, [string]$Key)
    $own = Get-TdOwnWord $Words $Key; if ($own) { $own } else { $script:OurWords[$Key] }
}

function Get-TdStatusWord {
    <# The short word at the end of a row. #>
    param($Item, [string]$Mark, $Words)
    $type = [string](Get-TdProp (Get-TdProp $Item 'check') 'type'); $app = $type -in 'app', 'appx', 'msi'
    if ($Mark -eq 'todo') { return '' }
    Get-TdWord $Words $(switch ($Mark) {
        'ok'   { if ($app) { 'installed' } elseif ($type -eq 'onedrive') { if (Get-TdProp $Item.check 'backup' $false) { 'backedUp' } else { 'syncing' } } elseif ($type -in 'process', 'service' -and -not (Get-TdProp $Item 'fix')) { 'running' } else { 'done' } }
        'late' { if ($app) { 'notInstalled' } else { 'notDone' } }
        default { 'inProgress' }
    })
}

function Get-TdRowView {
    <# What one row should look like. Pure, so it can be tested. Problem is what the installer said, when we know it. #>
    param([Parameter(Mandatory)]$Item, [Parameter(Mandatory)]$ItemState, [bool]$Animate = $true, [double]$Minutes = 0, [string]$Problem = '', $Words)
    $forYou = [bool](Get-TdProp $Item 'fix')
    $help = Get-TdProp $Item 'help' $ItemState.detail
    if ((Get-TdProp (Get-TdProp $Item 'check') 'type') -eq 'onedrive' -and $ItemState.detail) { $help = $ItemState.detail; if (-not $Problem) { $Problem = $ItemState.detail } }          # it has several parts, so say which one is missing
    # Big installs get a calm note once they have taken a while, so people don't worry.
    $slowAfter = Get-TdProp $Item 'slowAfterMinutes' 0
    if ($slowAfter -and $Minutes -ge $slowAfter) { $help = Get-TdProp $Item 'slowNote' $help }
    $row = { param($Mark, $Word, $Note, $Button) [pscustomobject]@{ Mark = $Mark; Word = $Word; Note = $Note; Button = $Button; Status = (Get-TdStatusWord $Item $Mark $Words) } }
    switch ($ItemState.status) {
        'ok'    { return & $row 'ok' (Get-TdWord $Words 'done') '' $false }
        'late'  { return & $row 'late' 'Needs attention' "$(if ($Problem) { $Problem } else { 'Taking longer than expected.' }) Contact IT if it doesn't finish soon." $forYou }
        default {
            if ($forYou) { return & $row 'todo' 'To do' $help $true }
            return & $row $(if ($Animate) { 'working' } else { 'still' }) (Get-TdWord $Words 'inProgress') $help $false
        }
    }
}

function Get-TdItemProblem {
    <# What went wrong with this item's install, in words, or ''. The background half writes it down, because people can't read its logs. #>
    param($Item, [string]$Key = 'HKLM:\SOFTWARE\Touchdown\Problems')
    $k = Get-Item -LiteralPath $Key -ErrorAction SilentlyContinue; if (-not $k) { return '' }
    $look = [string](Get-TdProp (Get-TdProp $Item 'check') 'name')
    foreach ($n in $k.GetValueNames()) { if ($n -eq $Item.name -or ($look -and $n -like $look)) { return [string]$k.GetValue($n) } }
    ''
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
    <# For the log, which stays on the computer. So it does not repeat the reason. #>
    param($Config, $State)
    $n = [int](Get-TdProp $State 'timesDeclined' 1)
    "Declined: $(Get-TdProp $Config.accept 'title' 'the policy')$(if ($n -gt 1) { ", $n times now" }). $(if (Test-TdSignOutOnDecline $Config) { 'The person is being signed out. ' })The policy comes back at the next sign-in."
}

function Get-TdAcceptNote {
    <# What goes in the log and the message when someone agrees. #>
    param($Config, $State)
    $opened = Get-TdProp $State 'policyOpenedUtc'
    $first = if ($opened) { "Opened the policy at $(Format-TdTime ([DateTimeOffset]$opened).UtcDateTime 'yyyy-MM-dd HH:mm') UTC." } elseif ((Get-TdPolicyMode $Config.accept) -eq 'link') { 'Did not open the policy.' } else { '' }
    ("$first Accepted: $(Get-TdPolicyWording $Config.accept)").Trim()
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
        $label = New-Object Windows.Controls.TextBlock -Property @{ Text = $k; FontSize = 12; Margin = '0,6,0,0' }
        $value = New-Object Windows.Controls.TextBlock -Property @{ Text = $rows[$k]; FontSize = 13; TextWrapping = 'Wrap' }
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

function Copy-TdText {
    <# Puts text on the clipboard. Empty when it worked, otherwise why not. Another program can hold the clipboard for a moment, so it tries again. #>
    param([string]$Text, [int]$Tries = 3, [scriptblock]$Set = { param($t) [Windows.Clipboard]::SetDataObject($t, $true) }, [scriptblock]$Get = { [Windows.Clipboard]::GetText() })
    for ($n = 1; $n -le $Tries; $n++) {
        try { & $Set $Text; return '' } catch { $why = $_.Exception.GetBaseException().Message }
        try { if ((& $Get) -ceq $Text) { return '' } } catch { }          # Windows sometimes reports an error after the text is already there
        Start-Sleep -Milliseconds 100
    }
    $why
}

function Get-TdTheme {
    if ([Windows.SystemParameters]::HighContrast) { return 'Contrast' }
    $k = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction SilentlyContinue
    if ((Get-TdProp $k 'AppsUseLightTheme' 1) -eq 0) { 'Dark' } else { 'Light' }
}

function Set-TdTheme {
    param($Window, [string]$Theme, [string]$Accent, [bool]$Glass)
    $base = [Windows.Media.ColorConverter]::ConvertFromString($Accent)
    # The brand color for links: mixed with white (255) or black (0) until it can be read on the left side, whatever is behind it.
    $mix = { param($To, $Part)
        for (; ; $Part += 0.05) {
            $rgb = $base.R, $base.G, $base.B | ForEach-Object { [byte][Math]::Round($_ + ($To - $_) * [Math]::Min(1.0, $Part)) }
            $c = [Windows.Media.Color]::FromRgb($rgb[0], $rgb[1], $rgb[2]); $light = $c.ScR * 0.2126 + $c.ScG * 0.7152 + $c.ScB * 0.0722
            if ($Part -ge 1 -or $(if ($To) { $light -ge 0.412 } else { $light -le 0.099 })) { return $c }
        } }
    if ($Theme -eq 'Contrast') {
        $c = [Windows.SystemColors]
        $map = @{ Bg = $c::WindowColor; Side = $c::WindowColor; Ink = $c::WindowTextColor; Soft = $c::WindowTextColor; Line = $c::WindowTextColor; Track = $c::GrayTextColor; Hover = $c::WindowColor
                  Edge = $c::WindowTextColor; Accent = $c::HotTrackColor; Fill = $c::HighlightColor; OnFill = $c::HighlightTextColor; Ok = $c::WindowTextColor; Bad = $c::WindowTextColor }
    } elseif ($Theme -eq 'Dark') {
        $map = @{ Bg = '#1C2226'; Side = '#232B30'; Ink = '#F1F3F5'; Soft = '#B9C0C8'; Line = '#1FFFFFFF'; Track = '#3A3F45'; Hover = '#2A3339'; Edge = '#8A929B'; Ok = '#62CC92'; Bad = '#FF9C90'
                  Accent = & $mix 255 0.55; Fill = $base; OnFill = '#FFFFFF' }
    } else {        # the same colors as Touchdown.xaml, so the window can come back from dark or high contrast
        $map = @{ Bg = '#FFFFFF'; Side = '#F2F6F7'; Ink = '#15181C'; Soft = '#4A525B'; Line = '#1F15181C'; Track = '#DFE3E7'; Hover = '#EEF3F5'; Edge = '#6F7780'; Ok = '#136C43'; Bad = '#A8231B'
                  Accent = & $mix 0 0; Fill = $base; OnFill = '#FFFFFF' }
    }
    # Texts keep 4.5:1 on Card and Rail over a white and over a black wallpaper. Do not make them more see-through.
    $map += if (-not $Glass) { @{ Back = $map.Bg; Card = $map.Bg; Rail = $map.Side; Rim = 'Transparent' } }
            elseif ($Theme -eq 'Dark') { @{ Back = 'Transparent'; Card = '#ED1E2125'; Rail = '#D61A1D21'; Rim = '#29FFFFFF' } }
            else { @{ Back = 'Transparent'; Card = '#EDFFFFFF'; Rail = '#D6F4F6F8'; Rim = '#BFFFFFFF' } }
    foreach ($k in $map.Keys) {
        $color = if ($map[$k] -is [string]) { [Windows.Media.ColorConverter]::ConvertFromString($map[$k]) } else { $map[$k] }
        $b = New-Object Windows.Media.SolidColorBrush $color; $b.Freeze()
        $Window.Resources[$k] = [Windows.Media.SolidColorBrush]$b       # the cast removes PowerShell's wrapper, which WPF rejects
    }
}

function Get-TdLook {
    <# Changes when Windows changes its look. High contrast themes differ only in their colors, so those are part of it. Always is brand.theme: light or dark, whatever Windows says, but never instead of high contrast. Theme is a look asked for by name. #>
    param([string]$Always, [string]$Theme, [bool]$Glass)
    $t = if ($Theme) { $Theme } else { Get-TdTheme }; $c = [Windows.SystemColors]
    if (-not $Theme -and $t -ne 'Contrast') { if ($Always -eq 'light') { $t = 'Light' } elseif ($Always -eq 'dark') { $t = 'Dark' } }
    if ($t -eq 'Contrast') { "$t|$($c::WindowColor)|$($c::WindowTextColor)|$($c::HighlightColor)|$($c::HighlightTextColor)|$($c::HotTrackColor)|$($c::GrayTextColor)" } else { "$t$(if ($Glass) { '|glass' })" }
}

function Test-TdGlass {
    <# May the wallpaper show through? Windows 11 22H2 or newer, and nothing that asks for a plain window. In doubt, or on any error: no. Is is for tests. #>
    param($Brand, $Is)
    try {
        if ((Get-TdProp $Brand 'glass' $true) -eq $false) { return $false }
        if (-not $Is) {
            $p = New-Object byte[] 12; if (-not [Touchdown.App]::GetSystemPowerStatus($p)) { return $false }
            $s = [Windows.SystemParameters]; $k = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
            $Is = @{ Build = [Environment]::OSVersion.Version.Build; Contrast = $s::HighContrast; Clear = Get-TdProp $k 'EnableTransparency' 1; Saver = $p[3]; Remote = $s::IsRemoteSession; Tier = [Windows.Media.RenderCapability]::Tier -shr 16 }
        }
        $Is.Build -ge 22621 -and -not $Is.Contrast -and $Is.Clear -eq 1 -and $Is.Saver -eq 0 -and $Is.Remote -eq $false -and $Is.Tier -ge 1
    } catch { $false }
}

function Set-TdLook {
    <# Gives the window this look, from Get-TdLook. What Windows can't do is left out: then the window is plain. #>
    param([string]$Look)
    $v = $script:TdView; $t = $Look.Split('|')[0]; $glass = $Look -like '*|glass'
    if ($v.Handle) {
        try {
            $n = [Touchdown.App]; [void]$n::Dwm($v.Handle, 20, [int](Test-TdDarkBack $t)); [void]$n::Dwm($v.Handle, 33, 2)          # dark title bar, round corners
            $glass = $n::Dwm($v.Handle, 38, $(if ($glass) { 3 } else { 1 })) -eq 0 -and $glass          # 3: the blurred wallpaper, 1: nothing
            [Windows.Shell.WindowChrome]::GetWindowChrome($v.Window).GlassFrameThickness = $(if ($glass) { '0,0,0,9999' } else { '0,0,0,1' })          # not -1: Windows then draws its own buttons under ours
        } catch { $glass = $false }
    }
    Set-TdTheme -Window $v.Window -Theme $t -Accent $v.Config.brand.accent -Glass $glass; Set-TdLogo $t
}

function Update-TdLook {
    <# Follows light, dark, high contrast and see-through while the window is open. #>
    $v = $script:TdView; $b = $v.Config.brand
    $now = Get-TdLook (Get-TdProp $b 'theme') $v.Theme ($v.Handle -and (Test-TdGlass $b))
    if ($now -ne $v.Look) { $v.Look = $now; Set-TdLook $now }
}

function Test-TdDarkBack {
    <# Is the window dark? High contrast can be either, so then its own background color decides. #>
    param([string]$Theme, [Windows.Media.Color]$Back = [Windows.SystemColors]::WindowColor)
    $Theme -eq 'Dark' -or ($Theme -eq 'Contrast' -and $Back.R * 0.3 + $Back.G * 0.59 + $Back.B * 0.11 -lt 128)
}

function Set-TdLogo {
    <# Shows the logo that fits the theme: from the checklist, else logo.png, else the company name. #>
    param([string]$Theme)
    $ui = $script:TdView.Ui; $l = $script:TdView.Logos
    $own = if ($l.Dark -and (Test-TdDarkBack $Theme)) { $l.Dark } else { $l.Light }
    $ui.Logo.Source = if ($own) { $own } else { $l.File }
    # One from the checklist gets more room. A logo.png keeps the size it always had.
    $ui.Logo.MaxHeight = if ($own) { 32 } else { 22 }; $ui.Logo.Margin = if ($own) { '0,10' } else { '0' }
    [Windows.Media.RenderOptions]::SetBitmapScalingMode($ui.Logo, $(if ($own) { 'HighQuality' } else { 'Unspecified' }))
    $ui.Logo.Visibility = if ($ui.Logo.Source) { 'Visible' } else { 'Collapsed' }; $ui.Company.Visibility = if ($ui.Logo.Source) { 'Collapsed' } else { 'Visible' }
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
    $v.Ui.AcceptHint.Text = 'Check the box to accept.'; Send-TdSpoken $v.Ui.AcceptHint
    Send-TdClick 'policy' $(if ($scrolled) { 'Read to the end.' } else { 'It was all on screen.' })
}

function Get-TdLayout {
    <# How wide the window is and how many columns the apps get, for this much screen and this many apps. Pure, so it can be tested. #>
    param([double]$Width, [double]$Height, [int]$Apps)
    $side = $Width -ge 920; $room = $Width - 32; $wide = if ($side) { 800, 980, 1280 } else { 540, 740 }
    $columns = if ($Apps -gt 16) { 3 } elseif ($Apps -gt $(if ($Height -lt 640) { 3 } else { 6 })) { 2 } else { 1 }          # a short screen needs them sooner
    $columns = [Math]::Min($columns, $wide.Count); while ($columns -gt 1 -and $wide[$columns - 1] -gt $room) { $columns-- }
    [pscustomobject]@{ Side = $side; Columns = $columns; Width = [Math]::Min($room, $wide[$columns - 1]); MaxHeight = $Height - 32 }
}

function Set-TdSize {
    <# Fits the window to this much screen and to what the checklist holds. A very small screen gets the checklist only. #>
    param([double]$Width, [double]$Height)
    $v = $script:TdView; $ui = $v.Ui; $g = $ui.AutoRows; $fit = Get-TdLayout $Width $Height $g.Children.Count
    $ui.Side.Visibility = if ($fit.Side) { 'Visible' } else { 'Collapsed' }; $ui.Computer.Visibility = if ($fit.Side) { 'Collapsed' } else { 'Visible' }
    $v.Window.Width = $fit.Width; $v.Window.MaxHeight = $fit.MaxHeight
    $ui.PolicyText.MaxHeight = [Math]::Max(96, [Math]::Min(250, $Height - 450))
    # Left to right, then down: the same order as in the checklist. Every second column is only space.
    $g.ColumnDefinitions.Clear(); $g.RowDefinitions.Clear()
    for ($n = 0; $n -lt $fit.Columns * 2 - 1; $n++) { $c = New-Object Windows.Controls.ColumnDefinition; if ($n % 2) { $c.Width = New-Object Windows.GridLength 28 }; $g.ColumnDefinitions.Add($c) }
    for ($n = 0; $n -lt $g.Children.Count; $n++) {
        if ($n % $fit.Columns -eq 0) { $g.RowDefinitions.Add((New-Object Windows.Controls.RowDefinition -Property @{ Height = [Windows.GridLength]::Auto })) }
        [Windows.Controls.Grid]::SetRow($g.Children[$n], [Math]::Floor($n / $fit.Columns)); [Windows.Controls.Grid]::SetColumn($g.Children[$n], ($n % $fit.Columns) * 2)
    }
}

function Show-TdDecline {
    <# Swaps the policy for "Are you sure?", or back. #>
    param([bool]$On)
    $v = $script:TdView; $ui = $v.Ui
    $ui.PolicyArea.Visibility = if ($On) { 'Collapsed' } else { 'Visible' }; $ui.DeclineArea.Visibility = if ($On) { 'Visible' } else { 'Collapsed' }
    if ($On) { [void]$ui.Reason.Focus(); Send-TdSpoken $ui.DeclineTitle } else { [void]$ui.Decline.Focus() }
    # On a short screen, start at the top of what they have to read.
    $v.Window.UpdateLayout(); $v.Window.UpdateLayout()          # twice: the first can make the page scroll
    $top = if ($On) { $ui.DeclineArea } else { $ui.PolicyArea }
    $ui.Main.ScrollToVerticalOffset($ui.Main.VerticalOffset + $top.TranslatePoint((New-Object Windows.Point 0, 0), $ui.Main).Y - 8)
}

function Update-TdReason {
    <# The button to decline turns on when the reason is long enough. #>
    $ui = $script:TdView.Ui; $left = Get-TdReasonLeft $script:TdView.Config $ui.Reason.Text
    $ui.DeclineYes.IsEnabled = -not $left; $ui.ReasonLeft.Text = $(if ($left) { "$left more to go" } else { 'Thank you' })
    $ui.DeclineYes.ToolTip = $(if ($left) { 'Write a reason first.' })
}

function Set-TdAppName {
    <# Tells Windows this is Touchdown and not PowerShell. Without it the taskbar shows the PowerShell icon. Has to run before the first window. #>
    try {
        # Watch runs 20 times a second. Input while the mouse stands still is a click or a key. Used: it was meant for something else than Touchdown.
        if (-not ('Touchdown.App' -as [type])) {
            Add-Type -Namespace Touchdown -Name App -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id); [DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int GetCurrentProcessExplicitAppUserModelID([MarshalAs(UnmanagedType.LPWStr)] out string id);
public struct Box { public int L, T, R, B; }
public struct Spot { public int X, Y; }
public class Win { public long H; public uint Id; public bool Above; public double Over; }
delegate bool Each(IntPtr h, IntPtr l);
[DllImport("user32.dll")] static extern bool EnumWindows(Each e, IntPtr l);
[DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
[DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
[DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out Box b);
[DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int what);
[DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint id);
[DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, int what);
[DllImport("user32.dll")] static extern bool GetCursorPos(out Spot s);
[DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Spot s);
[DllImport("user32.dll")] static extern bool GetLastInputInfo(uint[] i);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
[DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int t, uint how);
[DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int what, out int value, int size);
[DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int what, ref int value, int size);
[DllImport("kernel32.dll")] public static extern bool GetSystemPowerStatus(byte[] s);
public static int Dwm(IntPtr h, int what, int value) { return DwmSetWindowAttribute(h, what, ref value, 4); }
static string Kind(IntPtr h) { var s = new System.Text.StringBuilder(99); GetClassName(h, s, 99); return s.ToString(); }
static bool Shell(string k) { return System.Text.RegularExpressions.Regex.IsMatch(k, "^(Progman|WorkerW|Shell_|Windows\\.UI\\.Core|XamlExplorer)"); }
public static long Act, Used, By; static long own, last, since; static uint input; static Spot a, b; static System.Threading.Timer timer;
static void Watch(object o) {
  long now = DateTime.UtcNow.Ticks / 10000, f = (long)GetAncestor(GetForegroundWindow(), 3); Spot p; GetCursorPos(out p); var i = new uint[] { 8, 0 }; GetLastInputInfo(i);
  if (f != last) { last = f; since = now; }
  if (input != 0 && i[1] != input && p.Equals(a) && p.Equals(b)) {
    Act = now; bool bar = Kind(GetAncestor(WindowFromPoint(p), 2)).StartsWith("Shell_");
    if (bar || f != 0 && f != own && (now - since > 2000 || Shell(Kind((IntPtr)f)))) { By = bar ? 0 : f; Used = now; }
  }
  input = i[1]; b = a; a = p;
}
public static Win[] Look(IntPtr me) {
  var all = new System.Collections.Generic.List<Win>(); bool found = false; uint mine; Box m; GetWindowThreadProcessId(me, out mine); GetWindowRect(me, out m);
  own = (long)me; if (timer == null) timer = new System.Threading.Timer(Watch, null, 0, 50);
  EnumWindows((h, l) => {
    int hidden; uint id; Box b; DwmGetWindowAttribute(h, 14, out hidden, 4);
    if (h == me) { found = hidden == 0 && !IsIconic(h); return true; }
    GetWindowThreadProcessId(h, out id);
    if (!IsWindowVisible(h) || hidden != 0 || id == mine || (GetWindowLong(h, -20) & 0x28) != 0) return true;
    GetWindowRect(h, out b); IntPtr app = FindWindowEx(h, IntPtr.Zero, "Windows.UI.Core.CoreWindow", null); if (app != IntPtr.Zero) GetWindowThreadProcessId(app, out id);
    double w = Math.Min(m.R, b.R) - Math.Max(m.L, b.L), t = Math.Min(m.B, b.B) - Math.Max(m.T, b.T);
    all.Add(new Win { H = (long)GetAncestor(h, 3), Id = id, Above = !found, Over = w > 0 && t > 0 && !IsIconic(h) ? w * t / ((double)(m.R - m.L) * (m.B - m.T)) : 0 });
    return true;
  }, IntPtr.Zero);
  return found && GetForegroundWindow() != IntPtr.Zero ? all.ToArray() : null;
}
public static void Raise(IntPtr me) { Put(me, -1); Put(me, -2); }
public static void Put(IntPtr me, long after) { SetWindowPos(me, (IntPtr)after, 0, 0, 0, 0, 0x13); }'
        }
        [void][Touchdown.App]::SetCurrentProcessExplicitAppUserModelID('Touchdown.Checklist')
    } catch { }       # only the icon is wrong then, and it does not come back in front by itself
}

$script:Front = @{ Known = @{}; Until = [DateTime]::MinValue; Used = 0 }
function Set-TdBusy { <# The person is opening something: whatever shows up in this time is theirs. #> param([int]$Seconds) $t = [DateTime]::UtcNow.AddSeconds($Seconds); if ($t -gt $script:Front.Until) { $script:Front.Until = $t } }

function Test-TdComeBack {
    <# True when Touchdown should go back in front of the windows that cover it: every one of them opened by itself. In doubt it is the person's. #>
    param([object[]]$Covers, [bool]$Busy, [bool]$Picked, [bool]$Windows)
    if (-not $Covers -or $Windows) { return $false }          # Windows' own sign-in, Hello and permission windows stay in front
    foreach ($c in $Covers) { if ($Busy -or $c.Times -ge 3 -or ($Picked -and $c.Seen)) { $c.Theirs = $true } }          # 3 times: never fight with a window that keeps coming back
    if (@($Covers | Where-Object { $_.Theirs }).Count) { return $false }
    foreach ($c in $Covers) { $c.Times++ }
    $true
}

function Update-TdFront {
    <# Comes back in front, without taking the keyboard, when something that opened by itself covers a fifth of the window or more. #>
    $w = $script:TdView.Window; $f = $script:Front
    if (-not $w.IsVisible -or -not ('Touchdown.App' -as [type])) { return }
    $me = (New-Object Windows.Interop.WindowInteropHelper $w).Handle; $all = [Touchdown.App]::Look($me); $n = [Touchdown.App]
    if ($null -eq $all) { return }          # minimized, on another desktop, or the computer is locked
    $known = @{}
    foreach ($x in $all) { if (-not $known[$x.H]) { $k = $f.Known[$x.H]; if ($k) { $k.Seen = $true } else { $k = @{ Seen = $false; Theirs = $false; Times = 0 } }; $known[$x.H] = $k } }
    $f.Known = $known; $now = [DateTime]::UtcNow
    if ($n::Used -gt $f.Used) {
        $f.Used = $n::Used; Set-TdBusy 30; $k = $known[$n::By]
        if ($k -and -not $k.Theirs) { $k.Theirs = $true; if ($k.Times) { $n::Put($me, $n::By) } }          # they work in a window we went in front of: go behind it
    }
    $over = @($all | Where-Object { $_.Above -and $_.Over -ge 0.2 }); if (-not $over.Count) { return }
    $own = @($over | Where-Object { -not $known[$_.H].Theirs } | Where-Object { $p = (Get-Process -Id $_.Id -ErrorAction SilentlyContinue).Path; -not $p -or $p -like "$env:WINDIR\*" }).Count
    if (Test-TdComeBack -Covers @($over | ForEach-Object { $_.H } | Select-Object -Unique | ForEach-Object { $known[$_] }) -Busy ($now -lt $f.Until) -Picked ($now.Ticks / 10000 - $n::Act -lt 1500) -Windows ([bool]$own)) { $n::Raise($me) }
}
function Read-TdPicture {
    <# A picture from a file. It is read at once, so the file is not kept open. Nothing if it is missing or broken. #>
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    try { $img = New-Object Windows.Media.Imaging.BitmapImage; $img.BeginInit(); $img.CacheOption = 'OnLoad'; $img.CreateOptions = 'IgnoreImageCache'; $img.UriSource = [Uri](Resolve-Path -LiteralPath $Path).ProviderPath; $img.EndInit(); $img } catch { }
}

function Read-TdPictureText {
    <# A picture that is written as text in the checklist. That can come from the internet, so its kind and size are checked before it is unpacked. Nothing if anything is wrong. #>
    param([string]$Text)
    if ($Text.Length -gt 40000 -or -not $Text.StartsWith('data:image/png;base64,', [StringComparison]::Ordinal)) { return }
    try {
        $b = [Convert]::FromBase64String($Text.Substring(22))
        # Every PNG starts with these 16 bytes, then its width and height.
        if ($b.Length -lt 33 -or [BitConverter]::ToString($b, 0, 16) -ne '89-50-4E-47-0D-0A-1A-0A-00-00-00-0D-49-48-44-52') { return }
        foreach ($at in 16, 20) { $size = [long]$b[$at] * 16777216 + [long]$b[$at + 1] * 65536 + [long]$b[$at + 2] * 256 + $b[$at + 3]; if ($size -lt 1 -or $size -gt 1000) { return } }
        $img = New-Object Windows.Media.Imaging.BitmapImage; $img.BeginInit(); $img.CacheOption = 'OnLoad'; $img.CreateOptions = 'IgnoreColorProfile'; $img.StreamSource = New-Object IO.MemoryStream (, $b); $img.EndInit(); $img.Freeze(); $img
    } catch { }
}

function New-TdWindow {
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$State, [string]$Folder = $PSScriptRoot, [string]$Theme, [Windows.Size]$Screen)
    # Theme and Screen are for trying things out. Left out, the window follows Windows.
    [xml]$xaml = [IO.File]::ReadAllText("$PSScriptRoot\Touchdown.xaml")      # always as UTF-8, also in Windows PowerShell
    $w = [Windows.Markup.XamlReader]::Load((New-Object Xml.XmlNodeReader $xaml))
    $look = Get-TdLook (Get-TdProp $Config.brand 'theme') $Theme; $as = $look.Split('|')[0]; $words = Get-TdProp $Config 'words'
    Set-TdTheme -Window $w -Theme $as -Accent $Config.brand.accent
    $ui = @{}
    foreach ($n in 'Page', 'Main', 'Top', 'Foot', 'BarClose', 'BarMin', 'Logo', 'Company', 'Heading', 'Subtitle', 'ProgressArea', 'Progress', 'Elapsed', 'Count', 'Action', 'Support', 'Help',
        'Computer', 'Copy', 'Ticket', 'AcceptArea', 'Accept', 'AcceptText', 'AcceptLink', 'AcceptHint', 'PolicyArea', 'PolicyRow', 'PolicyMark', 'PolicyTitle', 'PolicyNote', 'PolicyStatus', 'PolicyText', 'Agree', 'Decline', 'DeclineArea', 'DeclineTitle', 'DeclineText', 'ReasonAsk', 'ReasonLeft', 'Reason', 'DeclineBack', 'DeclineYes', 'Side', 'Initials', 'PersonName', 'PersonMail', 'AboutRows', 'YouArea', 'YouTitle', 'YouRows', 'AutoArea', 'AutoTitle', 'AutoRows') { $ui[$n] = $w.FindName($n) }
    $w.Title = "Touchdown: $($Config.brand.title)"
    $ui.Company.Text = $Config.brand.company; $ui.Heading.Text = $Config.brand.title; $ui.Subtitle.Text = $Config.brand.subtitle
    $ui.Support.Text = $Config.brand.support; $ui.Computer.Text = "This computer: $env:COMPUTERNAME"

    # Buttons whose words stay the same. The others are set in Update-TdWindow.
    foreach ($b in @{ Copy = 'copy'; Ticket = 'ticket'; Agree = 'accept'; Decline = 'decline'; DeclineBack = 'goBack'; DeclineYes = 'declineYes' }.GetEnumerator()) { $ui[$b.Key].Content = Get-TdWord $words $b.Value }
    [Windows.Automation.AutomationProperties]::SetName($ui.BarClose, (Get-TdWord $words 'close'))

    # A logo in the checklist, or a logo.png in the Client folder, replaces the company name.
    $logos = @{ Light = Read-TdPictureText (Get-TdProp $Config.brand 'logo'); Dark = Read-TdPictureText (Get-TdProp $Config.brand 'logoDark'); File = Read-TdPicture (Join-Path $Folder 'logo.png') }
    [Windows.Automation.AutomationProperties]::SetName($ui.Logo, $Config.brand.company)

    # The taskbar icon: from the checklist, or icon.png from the Client folder, or a small check mark in the brand color.
    $dv = New-Object Windows.Media.DrawingVisual; $dc = $dv.RenderOpen()
    $dc.DrawEllipse($w.Resources['Fill'], $null, '16,16', 16, 16)
    $pen = New-Object Windows.Media.Pen ([Windows.Media.Brushes]::White), 3.5
    $dc.DrawLine($pen, '9,16.5', '14,21.5'); $dc.DrawLine($pen, '13,21.5', '23,11.5'); $dc.Close()
    $bmp = New-Object Windows.Media.Imaging.RenderTargetBitmap 32, 32, 96, 96, ([Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($dv); $own = Read-TdPictureText (Get-TdProp $Config.brand 'icon'); if (-not $own) { $own = Read-TdPicture (Join-Path $Folder 'icon.png') }; $w.Icon = $(if ($own) { $own } else { $bmp })

    # Items with a button are the person's job. The rest install by themselves.
    $rows = [ordered]@{}
    foreach ($i in $Config.items) {
        $g = New-Object Windows.Controls.Grid -Property @{ MinHeight = 24; VerticalAlignment = 'Top' }
        foreach ($width in '30', '*', 'Auto', 'Auto') { $c = New-Object Windows.Controls.ColumnDefinition; $c.Width = [Windows.GridLength](New-Object Windows.GridLengthConverter).ConvertFromString($width); $g.ColumnDefinitions.Add($c) }
        $mark = New-Object Windows.Controls.ContentControl -Property @{ Width = 20; Height = 20; HorizontalAlignment = 'Left'; VerticalAlignment = 'Top'; Margin = '0,2,0,0'; Style = $w.FindResource('Mark') }
        $text = New-Object Windows.Controls.StackPanel -Property @{ VerticalAlignment = 'Center' }
        $name = New-Object Windows.Controls.TextBlock -Property @{ Text = $i.name; FontSize = 14; TextWrapping = 'Wrap' }
        $note = New-Object Windows.Controls.TextBlock -Property @{ FontSize = 12; TextWrapping = 'Wrap'; Margin = '0,1,0,0' }
        $name.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'Ink')
        [void]$text.Children.Add($name); [void]$text.Children.Add($note)
        $end = New-Object Windows.Controls.TextBlock -Property @{ FontSize = 12; MaxWidth = 130; TextWrapping = 'Wrap'; TextAlignment = 'Right'; VerticalAlignment = 'Center'; Margin = '12,0,0,0' }
        [Windows.Controls.Grid]::SetColumn($text, 1); [Windows.Controls.Grid]::SetColumn($end, 2); [void]$g.Children.Add($end)
        [void]$g.Children.Add($mark); [void]$g.Children.Add($text)
        $btn = $null
        $fix = Get-TdProp $i 'fix'
        if ($fix) {
            $btn = New-Object Windows.Controls.Button -Property @{ Content = $fix.label; Style = $w.FindResource('PlainButton'); VerticalAlignment = 'Center'; Margin = '12,0,-3,0'; Tag = $i }
            [Windows.Automation.AutomationProperties]::SetName($btn, "$($fix.label): $($i.name)")
            [Windows.Controls.Grid]::SetColumn($btn, 3)
            [void]$g.Children.Add($btn)
        }
        $b = New-Object Windows.Controls.Border -Property @{ Padding = '0,4'; BorderThickness = '0,0,0,1'; Child = $g }; $b.SetResourceReference([Windows.Controls.Border]::BorderBrushProperty, 'Track')
        $panel = if ($fix) { $ui.YouRows } else { $ui.AutoRows }
        [void]$panel.Children.Add($b)
        $rows[$i.id] = [pscustomobject]@{ Border = $b; Mark = $mark; Note = $note; Status = $end; Button = $btn; Item = $i; Shown = ''; Before = ''; Name = $name }
    }

    $script:TdView = [pscustomobject]@{
        Window = $w; Ui = $ui; Rows = $rows; Config = $Config; State = $State; Done = $false; Stuck = $false; Phase = ''; PolicyAs = ''; Took = $null; CopiedAt = $null; About = $null; Report = $null; Open = $null; Opening = ''; Pressed = $false
        LinkOpened = $null; PolicyRead = $false; Declined = $false; Reason = ''; Answered = $false; TriedToClose = $false; Look = $look; Theme = $Theme; Handle = $null; Screen = $null
        Logos = $logos; Words = $words; Animate = [Windows.SystemParameters]::ClientAreaAnimation
    }
    Set-TdLogo $as
    foreach ($r in $rows.Values) {
        if ($r.Button) {
            $r.Button.Add_Click({
                $v = $script:TdView; $row = $v.Rows[$this.Tag.id]; Set-TdBusy 60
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
        $v = $script:TdView; Set-TdBusy 60
        try { $copied = -not (Copy-TdText (Get-TdSupportText $v.Config $v.State $v.About)) } catch { $copied = $false }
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
        $ui.PolicyTitle.Text = Get-TdProp $acc 'title' 'Computer use policy'
        if (Test-TdTypedPolicy $acc) {
            if (-not (Get-TdProp $State 'acceptedUtc')) { Clear-TdPolicyOpened $State }          # the wording may have changed since last time
            $ui.PolicyText.Text = $acc.text; $ui.PolicyText.Visibility = 'Visible'
            [Windows.Automation.AutomationProperties]::SetName($ui.PolicyText, $ui.PolicyTitle.Text)
            [Windows.Automation.AutomationProperties]::SetHelpText($ui.PolicyText, 'Read to the end to turn on the box below. Press Ctrl+End to go there.')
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
            Set-TdBusy 60
            try { Start-Process -FilePath ([string]$v.Config.accept.linkUrl) } catch { $v.Ui.AcceptHint.Text = "The policy didn't open. Try again."; Send-TdClick 'info' 'Clicked the policy link, but it did not open.'; return }
            if (-not (Get-TdProp $v.State 'policyOpenedUtc')) { $v.State | Add-Member -NotePropertyName policyOpenedUtc -NotePropertyValue ([DateTime]::UtcNow.ToString('o')) -Force }
            $v.State | Add-Member -NotePropertyName policyOpenedUrl -NotePropertyValue ([string]$v.Config.accept.linkUrl) -Force
            if ($v.LinkOpened) { & $v.LinkOpened $v.Config.accept.linkUrl }
            $v.Ui.Accept.IsEnabled = $true; $v.Ui.AcceptHint.Visibility = 'Collapsed'
            Send-TdClick 'policy'
        })
        $tick = { $v = $script:TdView; if ($v.Done) { $on = [bool]$v.Ui.Accept.IsChecked; $v.Ui.Agree.IsEnabled = $on; Send-TdClick $(if ($on) { 'ticked' } else { 'unticked' }) } }
        $ui.Accept.Add_Checked($tick); $ui.Accept.Add_Unchecked($tick)      # not Click: screen readers tick the box without one
        $ui.DeclineTitle.Text = Get-TdWord $words 'declineTitle'; $out = Test-TdSignOutOnDecline $Config; $say = Get-TdWord $words 'declineText'
        # The admin's words come after this warning and never instead of it: people lose unsaved work.
        if ($out) { $say = "You'll be signed out of this computer right away, and anything you haven't saved will be lost. Save your work first. $say"; $ui.DeclineYes.Content = Get-TdWord $words 'declineSignOut' }
        elseif (-not (Get-TdOwnWord $words 'declineText')) { $say = "You can keep using your computer. $say" }
        $ui.DeclineText.Text = $say; [Windows.Automation.AutomationProperties]::SetHelpText($ui.Reason, $say)
        $least = Get-TdReasonLeft $Config ''; $key = if ($least) { 'reasonAsk' } else { 'reasonOptional' }
        $ui.ReasonAsk.Text = (Get-TdWord $words $key).Replace('{n}', "$least")
        $hear = if (Get-TdOwnWord $words $key) { $ui.ReasonAsk.Text } elseif ($least) { "Reason, at least $least characters" } else { 'Reason, optional' }
        [Windows.Automation.AutomationProperties]::SetName($ui.Reason, "$($ui.DeclineTitle.Text) $hear")
        if ($least) {
            $ui.ReasonLeft.Visibility = 'Visible'
            $ui.DeclineYes.ToolTip = 'Write a reason first.'; [Windows.Controls.ToolTipService]::SetShowOnDisabled($ui.DeclineYes, $true)
            $ui.Reason.Add_TextChanged({ Update-TdReason }); Update-TdReason
        }
        $ui.Agree.Add_Click({
            # The window stays: the policy turns green like every other step. Start-Touchdown.ps1 sends the answer.
            $v = $script:TdView; if (-not $v.Done -or -not $v.Ui.Accept.IsChecked -or -not (Test-TdNeedsAccept $v.Config $v.State)) { return }
            $v.State | Add-Member -NotePropertyName acceptedUtc -NotePropertyValue ([DateTime]::UtcNow.ToString('o')) -Force
            Update-TdWindow
        })
        $ui.Decline.Add_Click({ Show-TdDecline $true })
        $ui.DeclineBack.Add_Click({ Show-TdDecline $false })
        $ui.DeclineArea.Add_PreviewKeyDown({ if ($_.Key -eq 'Escape') { $_.Handled = $true; Show-TdDecline $false } })
        $ui.DeclineYes.Add_Click({
            $v = $script:TdView; $s = $v.State; if (Get-TdReasonLeft $v.Config $v.Ui.Reason.Text) { return }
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
        $v.Pressed = $true
        $v.Window.Close()
    })
    # When the policy has to be answered, nothing else closes the window: not the X, not Alt+F4, not the taskbar.
    # If setup itself is stuck there is no policy to answer yet, so then they can close it.
    # On a short screen the question is what they have to see, also when it is the first thing this window shows.
    $w.Add_ContentRendered({ if ($script:TdView.Phase -eq 'answer') { $script:TdView.Ui.PolicyRow.BringIntoView() } })
    $w.Add_Closing({
        $v = $script:TdView
        if ($v.Answered -or $v.Stuck -or -not (Test-TdMustAnswer $v.Config $v.State)) { return }
        $_.Cancel = $true; $v.Pressed = $false
        if (-not $v.TriedToClose) { $v.TriedToClose = $true; Send-TdClick 'info' 'Tried to close the window without answering the policy. It stayed open.' }
        if ($v.Done -and $v.Ui.AcceptHint.Visibility -ne 'Visible') { $v.Ui.AcceptHint.Text = "Please answer the policy first."; $v.Ui.AcceptHint.Visibility = 'Visible'; $v.Ui.AcceptHint.BringIntoView(); Send-TdSpoken $v.Ui.AcceptHint }
    })
    $ui.Copy.Add_Click({
        $v = $script:TdView
        try { $why = Copy-TdText (Get-TdSupportText $v.Config $v.State $v.About) } catch { $why = $_.Exception.GetBaseException().Message }
        $v.Ui.Copy.Content = if ($why) { "It didn't copy. Try again." } else { 'Copied. You can paste it now.' }
        $v.CopiedAt = [DateTime]::UtcNow; Send-TdSpoken $v.Ui.Copy
        Send-TdClick 'info' "Clicked 'Copy details'. $(if ($why) { "It did NOT copy. Windows said: $why" } else { 'It copied.' })"
    })
    # Until the details arrive, show what is known right away.
    Set-TdAbout ([pscustomobject]@{ Person = $env:USERNAME; Mail = ''; Rows = [ordered]@{ 'Computer name' = $env:COMPUTERNAME } })
    $script:TdView.Screen = [Windows.SystemParameters]::WorkArea.Size
    if ($Screen.IsEmpty -or -not $Screen.Width) { $Screen = $script:TdView.Screen }
    Set-TdSize $Screen.Width $Screen.Height
    $ui.Main.Add_ScrollChanged({ Update-TdPolicyRead })
    $ui.Main.Add_GotKeyboardFocus({ if ($_.OriginalSource -is [Windows.FrameworkElement]) { $_.OriginalSource.BringIntoView() } })          # the Tab key never ends up out of view
    $ui.Main.Add_PreviewMouseWheel({
        # The boxes inside keep the wheel to themselves. Pass it on to the page when they have nothing left to scroll.
        $ui = $script:TdView.Ui; $down = $_.Delta -lt 0
        if ($ui.Main.ScrollableHeight -le 0) { return }
        foreach ($b in $ui.PolicyText, $ui.Reason) { if ($_.Source -eq $b -and $(if ($down) { $b.VerticalOffset + $b.ViewportHeight -lt $b.ExtentHeight - 1 } else { $b.VerticalOffset -gt 1 })) { return } }
        $_.Handled = $true; $ui.Main.ScrollToVerticalOffset($ui.Main.VerticalOffset - $_.Delta * 0.4)
    })
    $w.Add_SourceInitialized({ $v = $script:TdView; $v.Handle = (New-Object Windows.Interop.WindowInteropHelper $v.Window).Handle; $v.Look = ''; Update-TdLook })          # just before it shows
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

function Set-TdPolicyRow {
    <# The policy as one step in the list. later: setup is still going. ask: it is their turn. yes: accepted. #>
    param([ValidateSet('later', 'ask', 'yes')][string]$As)
    $v = $script:TdView; $ui = $v.Ui; if ($v.PolicyAs -eq $As) { return }
    $v.PolicyAs = $As; $ui.PolicyRow.Visibility = 'Visible'
    $ui.PolicyMark.Tag = $(if ($As -eq 'yes') { 'ok' } else { 'todo' })
    $ui.PolicyNote.Text = $(if ($As -eq 'later') { 'You can answer this once setup is done.' } else { '' }); $ui.PolicyNote.Visibility = $(if ($As -eq 'later') { 'Visible' } else { 'Collapsed' })
    $ui.PolicyStatus.Text = $(switch ($As) { 'later' { Get-TdWord $v.Words 'waiting' } 'ask' { '' } 'yes' { "Accepted $(([DateTimeOffset]$v.State.acceptedUtc).LocalDateTime.ToString('t'))" } })
    $ui.PolicyStatus.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $(if ($As -eq 'yes') { 'Ok' } else { 'Soft' }))
    [Windows.Automation.AutomationProperties]::SetName($ui.PolicyTitle, "$($ui.PolicyTitle.Text)$(if ($As -ne 'yes') { ', To do' })")
    $ui.AcceptArea.Visibility = $(if ($As -eq 'ask') { 'Visible' } else { 'Collapsed' })
    if ($As -eq 'ask') {
        $ui.PolicyRow.SetResourceReference([Windows.Controls.Border]::BackgroundProperty, 'Side'); $ui.PolicyRow.SetResourceReference([Windows.Controls.Border]::BorderBrushProperty, 'Line')
        $ui.Agree.IsEnabled = [bool]$ui.Accept.IsChecked
        $ui.Decline.Visibility = $(if (Get-TdProp $v.Config.accept 'allowDecline' $false) { 'Visible' } else { 'Collapsed' })
    } else { $ui.PolicyRow.Background = $null; $ui.PolicyRow.BorderBrush = [Windows.Media.Brushes]::Transparent }
}

function Update-TdWindow {
    <# Redraws only what changed. Safe to call as often as you like. #>
    $v = $script:TdView; $ui = $v.Ui; $w = $v.Window; $state = $v.State; $b = $v.Config.brand
    Update-TdLook
    # Another screen or another size of text and apps: fit again, or the buttons could end up below the edge.
    $area = [Windows.SystemParameters]::WorkArea.Size
    if ($area -ne $v.Screen) { $v.Screen = $area; Set-TdSize $area.Width $area.Height }
    if ($v.CopiedAt -and ([DateTime]::UtcNow - $v.CopiedAt).TotalSeconds -gt 8) { $ui.Copy.Content = Get-TdWord $v.Words 'copy'; $v.CopiedAt = $null }

    # working, stuck (what is left went past its limit), answer (only the policy is left) or done
    $outcome = Get-TdOutcome $v.Config $state; $asks = [bool](Get-TdProp $v.Config 'accept'); $needs = Test-TdNeedsAccept $v.Config $state
    $phase = if ($outcome -eq 'done' -and $needs) { 'answer' } else { $outcome }
    # The policy has to be answered: no way to close, and once setup is done no way to hide it either. While installing it can be minimized.
    $must = (Test-TdMustAnswer $v.Config $state) -and $phase -ne 'stuck'
    $ui.BarClose.Visibility = if ($must) { 'Collapsed' } else { 'Visible' }
    $ui.BarMin.Visibility = if ($must -and $phase -eq 'answer') { 'Collapsed' } else { 'Visible' }
    $ui.Action.Visibility = if ($must -or $phase -eq 'answer') { 'Collapsed' } else { 'Visible' }
    if ($must -and $phase -eq 'answer' -and $w.IsVisible -and $w.WindowState -eq 'Minimized') { $w.WindowState = 'Normal' }

    # Every step keeps its place, done or not.
    $required = @($v.Config.items | Where-Object { $_.required }); $done = 0; $next = $true; $youOpen = 0; $autoOpen = 0
    $minutes = Get-TdUsedMinutes $state
    foreach ($r in $v.Rows.Values) {
        $s = $state.items.($r.Item.id)
        if ($r.Item.required -and $s.status -eq 'ok') { $done++ }
        $view = Get-TdRowView -Item $r.Item -ItemState $s -Animate $v.Animate -Minutes $minutes -Problem $(if ($s.status -eq 'late') { Get-TdItemProblem $r.Item } else { '' }) -Words $v.Words
        # Only the next thing to do gets the solid button, so it is clear where to click.
        $main = $false
        if ($view.Button) { $main = $next -and $phase -ne 'answer'; $next = $false; $youOpen++ } elseif ($s.status -ne 'ok') { $autoOpen++ }
        $key = "$($view.Mark)|$($view.Note)|$main"
        if ($r.Shown -eq $key) { continue }
        $r.Shown = $key
        $r.Mark.Tag = [string]$view.Mark
        [Windows.Automation.AutomationProperties]::SetName($r.Name, $(if ($view.Mark -eq 'ok') { $r.Item.name } else { "$($r.Item.name), $($view.Word)" }))        # the mark is only a picture, so the name says it. The word at the end already says it is done
        $r.Note.Text = $view.Note; $r.Note.Visibility = if ($view.Note) { 'Visible' } else { 'Collapsed' }
        $r.Note.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $(if ($view.Mark -eq 'late') { 'Bad' } else { 'Soft' }))
        $r.Status.Text = if ($r.Item.required -or $view.Mark -eq 'ok') { $view.Status } else { Get-TdWord $v.Words 'optional' }
        $r.Status.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $(switch ($view.Mark) { 'ok' { 'Ok' } 'late' { 'Bad' } default { 'Soft' } }))
        if ($r.Button) {
            $r.Button.Visibility = if ($view.Button) { 'Visible' } else { 'Collapsed' }
            $r.Button.Style = $w.FindResource($(if ($main) { 'MainButton' } else { 'PlainButton' }))
        }
    }
    if ($asks) { Set-TdPolicyRow $(if (-not $needs) { 'yes' } elseif ($phase -eq 'answer') { 'ask' } else { 'later' }) }
    $ui.YouArea.Visibility  = if ($ui.YouRows.Children.Count) { 'Visible' } else { 'Collapsed' }
    $ui.AutoArea.Visibility = if ($ui.AutoRows.Children.Count) { 'Visible' } else { 'Collapsed' }
    $ui.YouTitle.Text = Get-TdWord $v.Words $(if ($youOpen -or $needs) { 'youTitle' } else { 'youDoneTitle' })
    $ui.AutoTitle.Text = Get-TdWord $v.Words $(if (-not $autoOpen) { 'appsDoneTitle' } elseif ($outcome -eq 'done') { 'backgroundTitle' } else { 'appsTitle' })

    # The policy counts as a step too.
    $all = $required.Count + [int]$asks; if ($asks -and -not $needs) { $done++ }
    $ui.Progress.Maximum = $all; $ui.Progress.Value = $done
    $count = "$done of $all $(if ($required.Count -lt $v.Rows.Count) { 'required ' })steps done"
    $moved = $ui.Count.Text -and $ui.Count.Text -ne $count          # the first count is not news
    if ($ui.Count.Text -ne $count) { $ui.Count.Text = $count }
    $time = Format-TdDuration $minutes
    $ui.Elapsed.Text = if ($outcome -ne 'done') { $time } else { '' }

    if ($phase -eq $v.Phase) { if ($moved) { Send-TdSpoken $ui.Count }; return }
    if ($outcome -eq 'done' -and $null -eq $v.Took) { $v.Took = $time }
    $took = if ($v.Took) { "`nSetup took $($v.Took)." } else { '' }
    switch ($phase) {
        'working' { $ui.Heading.Text = $b.title; $ui.Subtitle.Text = $b.subtitle }
        # Say so plainly, and keep checking in case it finishes.
        'stuck'   { $ui.Heading.Text = Get-TdProp $b 'stuckTitle' "Some apps didn't finish"; $ui.Subtitle.Text = Get-TdProp $b 'stuckText' "You can start using your computer. We'll keep trying in the background, and this will change to ""You're all set"" if they finish." }
        'answer'  { $ui.Heading.Text = if ($must) { Get-TdWord $v.Words 'lastStepTitle' } else { $b.doneTitle }; $ui.Subtitle.Text = $(if ($must) { Get-TdWord $v.Words 'lastStepText' } else { $b.doneText }) + $took }
        'done'    { $ui.Heading.Text = $b.doneTitle; $ui.Subtitle.Text = $b.doneText + $took }
    }
    $ui.Ticket.Visibility = if ($phase -eq 'stuck' -and (Get-TdProp $b 'ticketUrl')) { 'Visible' } else { 'Collapsed' }; $ui.Support.Text = $b.support
    $ui.Action.Content = Get-TdWord $v.Words $(switch ($phase) { 'stuck' { 'closeStuck' } 'done' { 'close' } default { 'finishLater' } })
    if ($phase -eq 'done') { $ui.Action.Style = $w.FindResource('MainButton'); $ui.Action.ToolTip = $null }
    $was = $v.Phase; $v.Stuck = $phase -eq 'stuck'; $v.Done = $outcome -eq 'done'
    $v.Phase = $phase          # last: if something above fails, all of it is tried again
    if (-not $was -and $phase -eq 'working') { return }
    $ui.Main.ScrollToHome()
    if ($w.IsVisible -and $phase -ne 'working') { if ($w.WindowState -eq 'Minimized') { $w.WindowState = 'Normal' }; [void]$w.Activate() }
    if ($phase -eq 'answer') { $w.UpdateLayout(); $ui.PolicyRow.BringIntoView() }          # on a short screen the question is what they have to see
    if ($was -eq 'answer' -and $w.IsVisible) { [void]$ui.Action.Focus() }
    Send-TdSpoken $ui.Heading          # one thing at a time: the heading says more than the count
}
