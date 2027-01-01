# The Metrics page, its numbers, and the older setups for the live page. Run with PowerShell 7. A pretend table: nothing leaves this computer.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"
Set-StrictMode -Off
$oldPath = $env:PSModulePath; $env:PSModulePath = "$root\Relay\Modules;$oldPath"
Import-Module "$root\Relay\Modules\Touchdown.Relay" -Force
$mod = Get-Module Touchdown.Relay
$envWas = @{}; foreach ($k in 'TOUCHDOWN_TIMEZONE', 'TOUCHDOWN_STORAGE', 'TOUCHDOWN_SIGNALR', 'TOUCHDOWN_VERSION', 'TOUCHDOWN_RUN_DAYS', 'WEBSITE_AUTH_ENABLED') { $envWas[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $null) }
$env:TOUCHDOWN_TIMEZONE = 'UTC'; $env:TOUCHDOWN_STORAGE = 'store'; $env:WEBSITE_AUTH_ENABLED = 'True'
& $mod {
    $script:Table = @{}; $script:Reads = 0; $script:TableDown = $false; $script:List = $null; $script:Access = $null
    function script:Get-TdStorageHeader { @{} }
    function script:Get-TdTrouble { }
    function script:Get-TdChecklist { $script:List }
    function script:Read-TdConfigBlob { param($Name) if ($script:Access) { @{ Json = ($script:Access | ConvertFrom-Json -AsHashtable); ETag = '1' } } }
    # Gives only the rows that fit the filter, and only the columns that were asked for, like the real table.
    function script:Invoke-RestMethod {
        param($Uri, $Method = 'Get', $Headers, $Body, $ContentType, $TimeoutSec, [switch]$SkipHttpErrorCheck, $StatusCodeVariable, $ResponseHeadersVariable)
        if ($script:TableDown) { throw 'the table is down' }
        $ask = [uri]::UnescapeDataString($Uri)
        if ($ask -like '*Runs()*') {
            # The small read for the waiting computers is not counted.
            if ($ask -notlike "*State eq 'setup'*") { $script:Reads++ }; $since = [regex]::Match($ask, "LastSeenUtc ge '([^']+)'").Groups[1].Value; $until = [regex]::Match($ask, "LastSeenUtc lt '([^']+)'").Groups[1].Value; $want = [regex]::Match($ask, '\$select=([\w,]+)').Groups[1].Value -split ','
            return [pscustomobject]@{ value = @($script:Table.Values | Where-Object { $_.LastSeenUtc -ge $since -and (-not $until -or $_.LastSeenUtc -lt $until) } | Select-Object $want) }
        }
        $row = $script:Table[[regex]::Match($ask, "RowKey='([^']+)'").Groups[1].Value]
        Set-Variable -Name $StatusCodeVariable -Value $(if ($row) { 200 } else { 404 }) -Scope 1; Set-Variable -Name $ResponseHeadersVariable -Value @{ ETag = @('1') } -Scope 1; $row
    }
}
if (-not ('HttpResponseContext' -as [type])) { Add-Type 'public class HttpResponseContext { public object StatusCode {get;set;} public object Body {get;set;} public string ContentType {get;set;} public System.Collections.IDictionary Headers {get;set;} }' }
function global:Push-OutputBinding { param($Name, $Value) $global:TdAnswer = $Value }
$sam = '11111111-1111-1111-1111-111111111111'; $kim = '22222222-2222-2222-2222-222222222222'; $lee = '33333333-3333-3333-3333-333333333333'
function New-SignIn { param($Id) @{ 'x-ms-client-principal-id' = $Id; 'x-ms-client-principal' = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((@{ auth_typ = 'aad'; claims = @(@{ typ = 'http://schemas.microsoft.com/identity/claims/objectidentifier'; val = $Id }) } | ConvertTo-Json -Depth 4))) } }
function Invoke-Function { param($Name, $Headers = (New-SignIn $kim), $Query = @{}) $global:TdAnswer = $null; & "$root\LiveView\$Name\run.ps1" -Request ([pscustomobject]@{ Headers = $Headers; Query = $Query }) 2>$null 3>$null; $global:TdAnswer }
function Reset-Fake {
    & $mod { $script:Table = @{}; $script:Reads = 0; $script:TableDown = $false; $script:List = $null; $script:AccessCache = $null
        $script:Access = '{"people":[{"name":"sam@contoso.com","kind":"user","role":"admin","id":"11111111-1111-1111-1111-111111111111"},{"name":"kim@contoso.com","kind":"user","role":"viewer","id":"22222222-2222-2222-2222-222222222222"}]}'
        foreach ($n in 'Live.admin', 'Live.viewer', 'Older.admin', 'Older.viewer', 'Metrics', 'Metrics.First', 'Wall', 'Waiting') { (Get-TdStore $n).Data = $null } }
}
function Add-Row { param($Row) & $mod { param($r) $script:Table[$r.RowKey] = $r } $Row }
function Get-Reads { & $mod { $script:Reads } }
function Ago { param([double]$Minutes) [DateTime]::UtcNow.AddMinutes(-$Minutes).ToString('yyyy-MM-ddTHH:mm:ssZ') }
$about = @{ email = 'pat@contoso.com'; manufacturer = 'Contoso'; model = 'Book 5'; groupTag = 'Secret-Tag' }
$items = @(@{ id = 'vpn'; name = 'Contoso VPN'; required = $true; setup = $true; group = 'app' }, @{ id = 'od'; name = 'OneDrive backup'; required = $true; setup = $false; group = 'person' })

# Sends reports through Update-TdRun. Each event: minutes after the start, type, detail or status, item. Slow is how far the computer's clock is behind, in minutes, for each report.
function Send-Run {
    param([object[]]$Report, $Previous, [string]$Id = [guid]::NewGuid(), [string]$Device = [guid]::NewGuid(), [string]$Serial = "SN-$Id", [string]$User = 'pat@contoso.com', [string]$Start = (Ago 300), [switch]$NoSent)
    $row = $Previous; $seq = [int]$row.LastSeq; $from = [DateTimeOffset]$Start
    foreach ($p in $Report) {
        $slow = [double]$p.Slow; $time = { param($m) $from.AddMinutes($m - $slow).ToString('yyyy-MM-ddTHH:mm:ssZ') }; $last = ($p.Events | ForEach-Object { $_[0] } | Measure-Object -Maximum).Maximum
        $events = @(foreach ($e in $p.Events) { $seq++; [pscustomobject]@{ Seq = $seq; Type = $e[1]; TimeUtc = (& $time $e[0]); ItemId = [string]$e[3]; Status = $(if ($e[1] -eq 'check') { $e[2] } else { '' }); Detail = $(if ($e[1] -ne 'check') { [string]$e[2] } else { '' }); About = $(if ($e[1] -in 'setup', 'started') { $about }); Policy = $null } })
        $r = [pscustomobject]@{ RunId = $Id; StartedUtc = (& $time 0); SentUtc = $(if ($NoSent) { '' } else { & $time $last }); User = $User; DeviceName = 'LAPTOP-PAT'; Serial = ''; OsBuild = '1'; AppVersion = '1'; Items = $items; Events = $events }
        $row = (Update-TdRun -Previous $row -Report $r -Device ([pscustomobject]@{ deviceName = 'LAPTOP-PAT'; serialNumber = $Serial }) -DeviceId $Device -NowUtc $from.AddMinutes($last).ToString('yyyy-MM-ddTHH:mm:ssZ')).Run
        $row = $row | ConvertTo-Json -Depth 5 | ConvertFrom-Json -DateKind String          # the way it comes back from the table
    }
    $row
}
function Rep { param([object[]]$Events, [double]$Slow = 0) @{ Events = $Events; Slow = $Slow } }
# A whole setup of 60 minutes: 5 before the first app, 20 of apps, 4 of account setup, 6 to the desktop, 25 of checking, and 3 for the policy.
$whole = @(
    , @(0, 'setup')
    , @(5, 'info', 'Contoso VPN is installing. (Log: C:\ProgramData\x\AppWorkload.log)')
    , @(9, 'info', 'Contoso VPN finished installing.')
    , @(9, 'check', 'ok', 'vpn')
    , @(25, 'info', 'Setup screen, device setup: finished. (Log: Registry HKLM\SOFTWARE\Microsoft\Provisioning\AutopilotSettings)')
    , @(26, 'info', 'Setup screen, account setup: Apps (0 of 1 installed).')
    , @(30, 'info', 'Setup screen, account setup: finished.')
    , @(35, 'started')
    , @(59, 'check', 'ok', 'od')
    , @(60, 'completed')
    , @(63, 'accepted')
    , @(64, 'done')
)
# A row from before Metrics.
function New-OldRow {
    param([hashtable]$More = @{})
    $r = [ordered]@{ PartitionKey = [string][guid]::NewGuid(); RowKey = [string][guid]::NewGuid(); DeviceName = 'LAPTOP-OLD'; Serial = "S$([guid]::NewGuid())"; User = 'lee@contoso.com'; OsBuild = '1'; AppVersion = '1'; State = 'completed'; StartedUtc = (Ago 200); FinishedUtc = (Ago 150); AcceptedUtc = (Ago 148); LastSeenUtc = (Ago 148); LastSeq = 9; ChecksJson = '[{"id":"vpn","name":"Contoso VPN","required":true,"status":"ok","timeUtc":""}]' }
    foreach ($k in $More.Keys) { if ($null -eq $More[$k]) { $r.Remove($k) } else { $r[$k] = $More[$k] } }; [pscustomobject]$r
}
function Get-Sums { param([object[]]$Row, [int]$Days = 30, [bool]$HasPolicy = $true) & $mod { param($r, $d, $p) New-TdMetrics -Row $r -Days $d -Now ([DateTimeOffset]::UtcNow) -HasPolicy $p } $Row $Days $HasPolicy | ConvertTo-Json -Depth 8 | ConvertFrom-Json }
function Get-Issues { param($Sums) @($Sums.setups | ForEach-Object { $_.issues } | ForEach-Object { $Sums.issues[$_] }) -join ', ' }
$node = (Get-Command node -ErrorAction SilentlyContinue).Source; $html = [IO.File]::ReadAllText("$root\LiveView\Metrics\index.html")

try {
Describe 'What is kept on the run' {
    It 'knows when each part began and ended, and how long an app took' {
        $r = Send-Run (Rep $whole); $s = $r.StatsJson | ConvertFrom-Json; $m = Get-Sums $r; $one = $m.setups[0]
        Assert-Equal ($one.stages -join ',') '5,20,4,5,25,3'; Assert-Equal $one.min 60; Assert-Equal (($one.apps | ForEach-Object { "$($m.apps[$_[0]]) $($_[1]) $($_[2])" }) -join ';') 'Contoso VPN 4 0'
        Assert-Equal $r.Account 'done'; Assert-Equal "$($s.late)$($s.bad)" ''; Assert-Equal (Get-Issues $m) ''; Assert-Equal $one.answer 'a'
    }
    It 'follows the account part of the setup screen, and stays empty when it is not used' {
        $say = { param([string[]]$Text) (Send-Run (Rep @(, @(0, 'setup') + @($Text | ForEach-Object { , @(1, 'info', "$_ (Log: Registry HKLM\x)") })))).Account }
        Assert-Equal (& $say 'Setup screen, account setup: Working on it.') 'running'; Assert-Equal (& $say 'Setup screen, account setup: Working on it.', 'Setup screen, account setup: finished.', 'Setup screen, account setup: Complete.') 'done'
        Assert-Equal (& $say 'Setup screen, account setup: finished.') 'done'; Assert-Equal (& $say 'Setup screen, account setup: Working on it.', 'Setup screen, account setup: FAILED.') 'running'
        foreach ($no in 'Waiting for device setup to finish', 'No setup needed', 'notStarted', 'Not started', 'notRequired', 'Skipped') { Assert-Equal (& $say "Setup screen, account setup: $no.") '' $no }
        Assert-Equal (& $say 'Intune is installing the apps for the person.') ''
        # Another language: the word for waiting is not known, so it only counts after the device part.
        Assert-Equal (& $say 'Setup screen, device setup: Apps (1 von 4).', 'Setup screen, account setup: Warten auf den vorherigen Schritt.') ''; Assert-Equal (& $say 'Setup screen, device setup: Apps (1 von 4).', 'Setup screen, device setup: finished.', 'Setup screen, account setup: Wird ausgefuehrt.') 'running'
    }
    It 'tells the open computer when each stage began, and nobody else' {
        $r = Send-Run (Rep $whole[0..2]), (Rep $whole[3..11]) -Start '2026-12-20T10:00:00Z'; $t = { param($x, $id) $o = @(ConvertTo-TdLiveRun @($x) $id)[0]; if ($o.Contains('stageTimes')) { @($o.stageTimes.Keys | ForEach-Object { "$_ $($o.stageTimes[$_].Substring(11, 5))" }) -join ', ' } else { 'none' } }
        Assert-Equal (& $t $r $r.RowKey) 'Device setup 10:00, Apps 10:05, Account setup 10:26, Desktop 10:30, Checklist 10:35, Policy 11:00'; Assert-Equal (& $t $r '') 'none'
        Assert-True (-not (& $mod { param($r) ConvertTo-TdLivePush $r 0 } $r).arguments[0].run.Contains('stageTimes')) 'an instant update stays small'
        $n = Send-Run (Rep (@(0, 'setup'), @(5, 'info', 'Contoso VPN is installing.'))) -Start '2026-12-20T10:00:00Z'; Assert-Equal (& $t $n $n.RowKey) 'Device setup 10:00, Apps 10:05' 'only what has begun'
        $j = $r.StatsJson | ConvertFrom-Json -AsHashtable -DateKind String; $j.times.apps = '2026-12-20T09:00:00Z'; $j.times.done = '2026-12-21T09:00:00Z'; $r.StatsJson = ConvertTo-Json $j -Depth 5 -Compress; Assert-Equal (& $t $r $r.RowKey) 'Device setup 10:00, Account setup 10:26, Desktop 10:30, Checklist 10:35' 'a time that cannot be true'
        $old = New-OldRow; Assert-Equal (& $t $old $old.RowKey) ''
    }
    It 'tells the live page about the account part, and leaves it out for a row from before' {
        $live = { param($r) @(ConvertTo-TdLiveRun @($r))[0] }; $r = Send-Run (Rep $whole); Assert-Equal (& $live $r).account 'done'
        $new = & $live (Send-Run (Rep (, @(0, 'setup')))); Assert-True $new.Contains('account'); Assert-Equal $new.account ''
        $old = New-OldRow @{ State = 'active'; FinishedUtc = ''; AcceptedUtc = '' }; Assert-True (-not (& $live $old).Contains('account'))
        $next = Send-Run (Rep (, @(10, 'info', 'Something else.'))) $old -Id $old.RowKey -Start (Ago 60); Assert-True (-not (& $live $next).Contains('account')) 'still not known'
        $next = Send-Run (Rep (, @(11, 'info', 'Setup screen, account setup: Working on it.'))) $next -Id $old.RowKey -Start (Ago 60); Assert-Equal (& $live $next).account 'running'
        Assert-Equal (& $mod { param($r) ConvertTo-TdLivePush $r 0 } $r).arguments[0].run.account 'done'
    }
    It 'keeps the fastest network speed that was seen, however the computer writes numbers' {
        $h = { param($At, $Down, $Up) , @($At, 'info', "Health: processor 5%, memory 40% used, 100 GB disk free, network $Down Mbps down and $Up Mbps up, busiest program Edge (12%).") }
        $m = Get-Sums (Send-Run (Rep (@(, @(0, 'setup')) + @(, (& $h 1 '12.5' '3.0')) + @(, (& $h 2 '184.2' '1.5')) + @(, (& $h 3 '0.0' '22.1')) + @(, @(50, 'completed'))))); Assert-Equal "$($m.setups[0].down) $($m.setups[0].up)" '184.2 22.1'
        foreach ($x in @('1,234.5', 1234.5), @('1.234,5', 1234.5), @("1$([char]0xA0)234,5", 1234.5), @('7,5', 7.5)) { Assert-Equal (& $mod { param($t) (Get-TdNetFact "Health: processor 5%, memory 40% used, 100 GB disk free, network $t Mbps down and 1.0 Mbps up.").Down } $x[0]) $x[1] $x[0] }
        foreach ($x in 'Health: processor 5%, memory 40% used, 100 GB disk free.', 'Contoso network 5.0 Mbps down and 1.0 Mbps up', 'Health: x, network 99999999999.9 Mbps down and 1.0 Mbps up.') { Assert-True ($null -eq (& $mod { param($t) Get-TdNetFact $t } $x)) $x }
        $m = Get-Sums @((New-OldRow)); Assert-True ($null -eq $m.setups[0].down) 'a row from before has none'
    }
    It 'adds up every try of an app, and remembers whether the last one failed' {
        $a = { param([object[]]$Events) $m = Get-Sums (Send-Run (Rep (@(, @(0, 'setup')) + $Events + @(@(50, 'completed'), @(51, 'done'))))); $x = $m.setups[0].apps; "$(($x | ForEach-Object { "$($m.apps[$_[0]]) $($_[1]) $($_[2])" }) -join ';')|$(Get-Issues $m)" }
        Assert-Equal (& $a @(@(1, 'info', 'Fabrikam Reader is installing.'), @(3, 'info', 'Fabrikam Reader is downloading: 10% of 5.0 MB.'), @(4, 'info', 'Fabrikam Reader is installing.'), @(6, 'info', 'Fabrikam Reader installer ended with code 1603 (fatal error during the installation, see the installer log).'), @(6, 'info', 'Fabrikam Reader FAILED to install.'), @(10, 'info', 'Fabrikam Reader is installing.'), @(12, 'info', 'Fabrikam Reader finished installing.'))) 'Fabrikam Reader 7 0|'
        Assert-Equal (& $a @(@(1, 'info', 'Fabrikam Reader is installing.'), @(6, 'info', 'Fabrikam Reader FAILED to install (Error).'))) 'Fabrikam Reader 5 1|Fabrikam Reader did not install'
        Assert-Equal (& $a @(@(1, 'info', 'Fabrikam Reader was found on the computer.'), @(2, 'info', 'Fabrikam Reader installer ended with code 0.'))) '|' 'already there'
    }
    It 'never keeps an install command, a script, a person or a line that is not about an app' {
        $r = Send-Run (Rep @(@(0, 'setup'), @(1, 'info', 'Reader install command: setup.exe /key=*** is installing.'), @(1, 'info', 'Reader writes its own log here: C:\Users\pat\x.log is installing.'), @(1, 'info', "Script 'pat' is installing."), @(1, 'info', 'Program started by Intune: x.exe is installing.'), @(1, 'info', 'Signed in as pat@contoso.com.'), @(2, 'declined', 'pat does not agree')))
        Assert-Equal ($r.StatsJson | ConvertFrom-Json).apps.Count 0; Assert-True ($r.StatsJson -notmatch 'pat|setup\.exe|key|agree') $r.StatsJson
    }
    It 'does not count a problem of Touchdown itself as an app or a failed setup' {
        $r = Send-Run (Rep @(@(0, 'setup'), @(1, 'info', 'Touchdown had a problem with the detailed log. It carries on. Reader FAILED to install.'), @(2, 'info', 'Touchdown stopped by surprise and started again. Reader installer ended with code 1603.'), @(50, 'completed'), @(51, 'done')))
        $s = $r.StatsJson | ConvertFrom-Json; Assert-Equal $s.apps.Count 0; Assert-Equal @($s.bad).Count 0; Assert-Equal (Get-Issues (Get-Sums $r)) ''
    }
    It 'stays small, whatever a computer sends, and keeps the apps that failed' {
        $e = @(, @(0, 'setup')); foreach ($n in 1..200) { $e += , @(1, 'info', "$('x' * 200)$n is installing."); $name = "App $n $('y' * 90)"; $e += , @(1, 'info', "$name is installing."); $e += , @(2, 'info', $(if ($n -eq 3) { "$name FAILED to install." } else { "$name finished installing." })); $e += , @(3, 'check', 'late', "item$n") }
        $r = Send-Run (Rep $e); $s = $r.StatsJson | ConvertFrom-Json; Assert-Equal $s.apps.Count 40; Assert-Equal $s.late.Count 30; Assert-True ($r.StatsJson.Length -lt 8000) "$($r.StatsJson.Length)"; Assert-Equal @($s.apps | Where-Object { $_.f }).Count 1
    }
    It 'starts again when what was kept cannot be read, and keeps it out of the queue' {
        $r = Send-Run (Rep (, @(0, 'setup'))); $r.StatsJson = '{broken'; Assert-Equal (Send-Run (Rep (, @(5, 'started'))) $r -Id $r.RowKey 3>$null).State 'active'
        Assert-True ((Get-Content "$root\Relay\Modules\Touchdown.Relay\Touchdown.Relay.psm1" -Raw) -match '-ExcludeProperty \*LogJson\*[^\r\n]*\bStatsJson\b')
    }
}
Describe 'Clocks that jump' {
    It 'measures on the relay''s clock when Windows corrects the time halfway' {
        # 7 hours behind until the desktop, right after that. The other way round too.
        foreach ($slow in 420, -420) { $m = Get-Sums (Send-Run @((Rep $whole[0..6] $slow), (Rep $whole[7..11]))); Assert-Equal ($m.setups[0].stages -join ',') '5,20,4,5,25,3' "$slow"; Assert-Equal $m.setups[0].min 60; Assert-Equal $m.setups[0].day ([int]([DateTime]::UtcNow.Date - ([DateTime]::UtcNow.AddMinutes(-240)).Date).TotalDays) }
    }
    It 'leaves out a time that cannot be true: negative, longer than the relay knew the computer, or longer than half a day' {
        $first = @{ FirstSeenUtc = (Ago 200) }
        foreach ($x in @{ StartedUtc = (Ago 100) }, (@{ StartedUtc = (Ago 600) } + $first), @{ StartedUtc = (Ago 2000) }) { $m = Get-Sums (New-OldRow $x); Assert-Equal $m.setups.Count 1; Assert-True ($null -eq $m.setups[0].min) "$($x.StartedUtc)" }
        Assert-Equal (Get-Sums (New-OldRow $first)).setups[0].min 50
        foreach ($t in '2099-01-01T00:00:00Z', '0001-01-01T00:00:00Z', '9999-12-31T23:59:59Z') { $m = Get-Sums (New-OldRow @{ FinishedUtc = $t; FirstSeenUtc = (Ago 200) }); Assert-Equal $m.setups.Count 1 $t; Assert-True ($null -eq $m.setups[0].min); Assert-Equal $m.setups[0].day ([int]([DateTime]::UtcNow.Date - [DateTime]::UtcNow.AddMinutes(-148).Date).TotalDays) }
    }
    It 'can take a clock at the end of time' { foreach ($t in '0001-01-01T00:00:00Z', '9999-12-31T23:59:59Z') { Assert-Equal (& $mod { param($t) ConvertTo-TdRelayTime $t ((Get-TdClockShift $t '2026-12-19T15:00:00Z') * 1.5) '2026-12-19T15:00:00Z' } $t) '2026-12-19T15:00:00Z' } }
}
Describe 'What counts' {
    It 'reads rows from before Metrics, with the times they have' {
        $m = Get-Sums @((New-OldRow), (New-OldRow @{ SignedInUtc = (Ago 170); Decision = 'accepted'; AboutJson = '{"manufacturer":"Contoso","model":"Book 5"}' })); Assert-Equal $m.setups.Count 2; Assert-Equal (($m.setups | ForEach-Object min) -join ',') '50,50'
        $s = $m.setups | Where-Object model -ge 0; Assert-Equal ($s.stages -join ',') ',,,,20,2'; Assert-Equal $s.answer 'a'; Assert-Equal @($m.sites).Count 0; Assert-Equal @($s.apps).Count 0
    }
    It 'says what needed help, from what is on the run' {
        $end = @(@(60, 'completed'), @(63, 'accepted')); $of = { param([object[]]$Events) Get-Issues (Get-Sums (Send-Run (Rep (@(, @(0, 'setup')) + $Events)))) }
        Assert-Equal (& $of (@(@(20, 'check', 'late', 'od'), @(30, 'check', 'ok', 'od')) + $end)) 'OneDrive backup took too long' 'also when it came right later'
        Assert-Equal (& $of (@(, @(20, 'overdue')) + $end)) 'Running late'; Assert-Equal (& $of (, @(30, 'failed'))) 'Setup failed'
        Assert-Equal (& $of (@(@(5, 'info', 'Contoso VPN FAILED to install.'), @(20, 'check', 'late', 'vpn')) + $end)) 'Contoso VPN did not install' 'one thing, said once'
        Assert-Equal (& $of @(@(60, 'completed'), @(63, 'declined'))) 'Policy declined'; Assert-Equal (& $of @(, @(60, 'completed'))) 'Policy was not answered'; Assert-Equal (& $of @(, @(20, 'started'))) 'No contact'
        Assert-Equal (& $of (@(, @(20, 'info', 'Setup screen, account setup: Working on it.')) + $end)) 'Account setup did not finish'
    }
    It 'does not count a setup that is going well, or one that waits in its box' {
        Assert-Equal (Get-Sums (Send-Run (Rep @(@(0, 'setup'), @(1, 'started'))) -Start (Ago 3))).setups.Count 0
        $r = Send-Run (Rep @(@(0, 'setup'), @(9, 'check', 'ok', 'vpn'))); Assert-Equal (Get-Issues (Get-Sums $r)) 'No contact' 'its person is known, and it is silent for hours'; $r.User = ''; $r.Provisioned = 'done'; Assert-Equal (Get-Sums $r).setups.Count 0
        Assert-Equal (Get-Sums (Send-Run (Rep @(@(0, 'setup'), @(1, 'started'), @(2, 'paused'))))).setups.Count 0 'closed for later'
    }
    It 'has no answers when the checklist has no policy' { $m = Get-Sums (Send-Run (Rep @(@(0, 'setup'), @(60, 'completed')))) 30 $false; Assert-Equal $m.policy $false; Assert-Equal "$($m.setups[0].answer)$(Get-Issues $m)" '' }
    It 'counts a computer that was set up again once, by the same rule as the live page' {
        $bad = Rep @(@(0, 'setup'), @(10, 'failed')); $good = Rep $whole; $d = [string][guid]::NewGuid()
        $m = Get-Sums @((Send-Run $bad -Device $d -Start (Ago 900)), (Send-Run $good -Device $d)); Assert-Equal "$($m.setups.Count) $($m.replaced) $(Get-Issues $m)" '1 1 '
        $m = Get-Sums @((Send-Run $bad -Serial 'S1' -Start (Ago 900)), (Send-Run $good -Serial ' s1 ')); Assert-Equal "$($m.setups.Count) $($m.replaced)" '1 1' 'a new device number, the same serial number'
        $m = Get-Sums @((Send-Run $bad -Serial 'Default string' -Start (Ago 900)), (Send-Run $good -Serial 'Default string')); Assert-Equal "$($m.setups.Count) $($m.replaced)" '2 0' 'not a real serial number'
        $desk = @(@(0, 'started'), @(20, 'completed'), @(21, 'accepted')); $m = Get-Sums @((Send-Run $good -Device $d -Start (Ago 900)), (Send-Run (Rep $desk) -Device $d -User 'lee@contoso.com')); Assert-Equal "$($m.setups.Count) $($m.replaced)" '2 0' 'two people who share a computer'
        # The very same cases through both rules.
        if ($node) {
            $code = [regex]::Match([IO.File]::ReadAllText("$root\LiveView\Page\index.html"), '(?s)const NO_SERIAL = .*?function findReplaced\(list\) \{.*?\n\}').Value; Assert-True ([bool]$code)
            $rows = @(foreach ($n in 1..60) { [pscustomobject]@{ PartitionKey = "d$($n % 7)"; RowKey = "r$n"; Serial = @('S1', 's2 ', '', 'None', 'S3')[$n % 5]; User = "u$($n % 3)"; SetupUtc = $(if ($n % 4 -eq 0) { 'x' } else { '' }); FirstSeenUtc = (Ago (($n * 37) % 61)); StartedUtc = (Ago 1); LastSeenUtc = (Ago 0); State = 'active'; DeviceName = ''; FinishedUtc = ''; OsBuild = ''; ChecksJson = '[]' } })
            $page = "$code`nconsole.log([...findReplaced($(ConvertTo-Json @(ConvertTo-TdLiveRun $rows) -Depth 6 -Compress))].map(([a, b]) => a + '>' + b.runId).sort().join());" | & $node -
            Assert-Equal ((& $mod { param($r) Find-TdReplaced $r } $rows | ForEach-Object { $_.GetEnumerator() } | ForEach-Object { "$($_.Key)>$($_.Value)" } | Sort-Object { $_ } -Culture '') -join ',') (($page -split ',' | Sort-Object { $_ } -Culture '') -join ','); Assert-True ($page.Length -gt 10)
        }
    }
    It 'goes by group tag, then by the place, then has no site' { $m = Get-Sums @((New-OldRow @{ GroupTag = 'Austin'; ImagedAt = 'Dallas, Texas' }), (New-OldRow @{ GroupTag = ''; ImagedAt = 'Denver, Colorado' }), (New-OldRow)); Assert-Equal (($m.sites | Sort-Object) -join ';') 'Austin;Denver, Colorado'; Assert-Equal (($m.setups.site | Sort-Object) -join ',') '-1,0,1' }
    It 'leaves out one row that cannot be read, and shows the rest' { Assert-Equal (Get-Sums @((New-OldRow @{ ChecksJson = '{broken' }), (New-OldRow)) 3>$null).setups.Count 1 }
}
Describe 'The numbers online' {
    It 'gives both roles the same, and nobody else anything' {
        Reset-Fake; Add-Row (Send-Run (Rep $whole)); $a = Invoke-Function MetricsData (New-SignIn $sam) @{ days = '30' }; $b = Invoke-Function MetricsData (New-SignIn $kim) @{ days = '30' }
        Assert-Equal $a.StatusCode 200; Assert-True ($a.Body -match '\A\{"ageMs":\d+,'); Assert-Equal ($a.Body -replace '"ageMs":\d+') ($b.Body -replace '"ageMs":\d+'); Assert-Equal ($a.Body | ConvertFrom-Json).setups.Count 1; Assert-Equal $a.Headers['Cache-Control'] 'no-store'; Assert-Equal (Get-Reads) 1 'shared'
        foreach ($f in 'MetricsData', 'Metrics', 'LiveOlder') { Assert-Equal (Invoke-Function $f (New-SignIn $lee) @{ days = '30' }).StatusCode 403 $f; Assert-Equal (Invoke-Function $f @{} @{ days = '30' }).StatusCode 401 $f; $env:WEBSITE_AUTH_ENABLED = 'False'; try { Assert-Equal (Invoke-Function $f (New-SignIn $sam) @{ days = '30' }).StatusCode 401 $f } finally { $env:WEBSITE_AUTH_ENABLED = 'True' } }
    }
    It 'refuses any other number of days' { foreach ($d in $null, '', '0', '2', '90', '31', '-1', '7 ', '07', '1e1', '30;drop') { Assert-Equal (Invoke-Function MetricsData -Query @{ days = $d }).StatusCode 400 "[$d]" } }
    It 'holds no person, computer, serial number or ID' {
        Reset-Fake; $rows = @((Send-Run (Rep $whole)), (Send-Run (Rep @(@(0, 'setup'), @(9, 'declined', 'PRIVATE no'), @(10, 'failed', 'pat broke it')))), (New-OldRow)); foreach ($r in $rows) { $r | Add-Member RecordId 'TD-202612-0123456789ABCDEF0123' -Force; Add-Row $r }
        $t = (Invoke-Function MetricsData -Query @{ days = '30' }).Body; Assert-Equal ($t | ConvertFrom-Json).setups.Count 3
        foreach ($r in $rows) { foreach ($v in $r.PartitionKey, $r.RowKey, $r.Serial, $r.User, $r.DeviceName) { Assert-True (-not $t.Contains($v)) $v } }
        Assert-True ($t -notmatch '(?i)contoso\.com|LAPTOP|PRIVATE|broke|Secret-Tag|TD-2026|[0-9a-f]{8}-[0-9a-f]{4}|\d{4}-\d\d-\d\dT') $t
    }
    It 'goes back 1, 7 or 30 days and no further' {
        Reset-Fake; foreach ($d in 0.5, 3, 20, 31, 200) { $m = 1440 * $d; Add-Row (New-OldRow @{ StartedUtc = (Ago ($m + 60)); FinishedUtc = (Ago ($m + 10)); AcceptedUtc = (Ago ($m + 5)); LastSeenUtc = (Ago $m) }) }
        # Done long ago, and heard from again today.
        Add-Row (New-OldRow @{ StartedUtc = (Ago 14460); FinishedUtc = (Ago 14400); LastSeenUtc = (Ago 5) })
        Assert-Equal ((1, 7, 30 | ForEach-Object { ((Invoke-Function MetricsData -Query @{ days = "$_" }).Body | ConvertFrom-Json).setups.Count }) -join ',') '1,2,4'
    }
    It 'says nothing about why when the table is down, and does not keep the error' {
        Reset-Fake; & $mod { $script:TableDown = $true }; $a = Invoke-Function MetricsData -Query @{ days = '7' }; Assert-Equal $a.StatusCode 503; Assert-True ($a.Body -notmatch 'table'); & $mod { $script:TableDown = $false }; Assert-Equal (Invoke-Function MetricsData -Query @{ days = '7' }).StatusCode 200
    }
    It 'answers with empty lists when there is nothing' { Reset-Fake; $a = (Invoke-Function MetricsData -Query @{ days = '7' }).Body; Assert-True ($a -match '"sites":\[\].*"setups":\[\]') $a }
}
Describe 'Where a setup stands, decided once' {
    $one = { param($r, [bool]$Policy = $true, $Rows = @($r)) @(ConvertTo-TdLiveRun $Rows -HasPolicy $Policy | Where-Object runId -eq $r.RowKey)[0] }
    $list = { param([string[]]$Status) ConvertTo-Json @($n = 0; foreach ($s in $Status) { $n++; @{ id = "a$n"; name = "App $n"; required = $true; setup = $n -lt 5; status = $s; timeUtc = '' } }) -Compress }
    $w = 'waiting'; $ok = 'ok'
    # State, minutes since it was heard from, checks, other columns, and what it must be called. The last one: does it need somebody.
    $cases = @(
        , @('setup', 1, @($w, $w, $w, $w, $w), @{}, 'progress', $false)
        , @('setup', 1, @($ok, $ok, $w, $w, $w), @{}, 'progress', $false)
        , @('setup', 1, @($ok, 'late', $w, $w, $w), @{}, 'late', $true)
        , @('setup', 30, @($ok, $ok, $w, $w, $w), @{}, 'quiet', $true)
        , @('setup', 3000, @($ok, $ok, $ok, $ok, $w), @{ User = '' }, 'ready', $false)
        , @('setup', 59, @($ok, $ok, $ok, $ok, $w), @{}, 'progress', $false)
        , @('setup', 62, @($ok, $ok, $ok, $ok, $w), @{}, 'quiet', $true)
        , @('setup', 1, @($ok, $ok, $ok, $ok, $w), @{ Account = 'running' }, 'progress', $false)
        , @('setup', 5, @($ok, $ok, $ok, $ok, $w), @{ User = ''; ContinuedSeq = 9 }, 'ready', $false)
        , @('setup', 62, @($ok, $ok, $ok, $ok, $w), @{ User = ''; ContinuedSeq = 9 }, 'quiet', $true)
        , @('active', 1, @($ok, $ok, $ok, $ok, $w), @{ Decision = 'declined' }, 'progress', $true)
        , @('active', 1, @($ok, $ok, $ok, $ok, $w), @{}, 'progress', $false)
        , @('active', 30, @($ok, $ok, $ok, $ok, $w), @{}, 'quiet', $true)
        , @('paused', 60, @($ok, $ok, $ok, $ok, $w), @{}, 'paused', $false)
        , @('paused', 1500, @($ok, $ok, $ok, $ok, $w), @{}, 'quiet', $true)
        , @('overdue', 5, @($ok, $ok, $ok, $ok, 'late'), @{}, 'late', $true)
        , @('overdue', 60, @($ok, $ok, $ok, $ok, 'late'), @{}, 'quiet', $true)
        , @('failed', 60, @($ok, $ok, $ok, $ok, $w), @{}, 'failed', $true)
        , @('completed', 1, @($ok, $ok, $ok, $ok, $ok), @{ DoneSeq = 0 }, 'progress', $false)
        , @('completed', 30, @($ok, $ok, $ok, $ok, $ok), @{ DoneSeq = 0 }, 'quiet', $true)
        , @('completed', 900, @($ok, $ok, $ok, $ok, $ok), @{ DoneSeq = 0; Decision = 'declined' }, 'progress', $true)
        , @('completed', 900, @($ok, $ok, $ok, $ok, $ok), @{ DoneSeq = 0; Decision = 'accepted' }, 'finished', $false)
        , @('completed', 900, @($ok, $ok, $ok, $ok, $ok), @{ DoneSeq = 9 }, 'finished', $false)
        , @('completed', 1, @($ok, $ok, $ok, $ok, 'late'), @{ DoneSeq = 9; Finish = 'problems' }, 'finished', $true)
        , @('completed', 1, @($ok, $ok, $ok, $ok, $ok), @{ DoneSeq = 9; Finish = 'ready' }, 'finished', $false)
    )
    $rows = @(foreach ($c in $cases) { New-OldRow (@{ State = $c[0]; LastSeenUtc = (Ago $c[1]); ChecksJson = (& $list $c[2]); AcceptedUtc = ''; Decision = ''; SetupUtc = (Ago 200); Account = '' } + @{} | ForEach-Object { foreach ($k in $c[3].Keys) { $_[$k] = $c[3][$k] }; $_ }) })
    It 'has one word for every setup, and says which ones need somebody' {
        for ($i = 0; $i -lt $rows.Count; $i++) { $l = & $one $rows[$i]; Assert-Equal "$($l.status) $($l.needsAttention)" "$($cases[$i][4]) $($cases[$i][5])" "$i $($cases[$i][0])"; Assert-Equal $l.state $cases[$i][0] 'pages from before read this' }
        foreach ($l in $rows | ForEach-Object { & $one $_ }) { Assert-True ((Get-TdStatusWord).Contains($l.status)); Assert-True ($l.stage -cin (Get-TdStageName)) $l.stage }
    }
    It 'uses the word of the alert where an alert means the same' {
        $names = & (Get-Module Touchdown.Relay) { $script:TypeNames }; $words = Get-TdStatusWord
        foreach ($p in @{ late = 'overdue'; quiet = 'quiet'; failed = 'failed'; finished = 'completed'; declined = 'declined' }.GetEnumerator()) { Assert-Equal $words[$p.Key] $names[$p.Value] $p.Key }
    }
    It 'stops the steps at the one Windows named after a red screen, also when the apps went on after it' {
        $list = { param($States) $n = 0; ConvertTo-Json @($States | ForEach-Object { $n++; @{ id = "a$n"; name = "App $n"; required = $true; setup = $true; status = $_; timeUtc = '' } }) -Compress }
        $run = { param($Why, $States, $More = @{}) & $one (New-OldRow (@{ State = 'setup'; SetupUtc = (Ago 20); Account = ''; AcceptedUtc = ''; Decision = ''; LastSeenUtc = (Ago 1); ChecksJson = (& $list $States); PreJson = (ConvertTo-Json @{ by = 'windows'; start = (Ago 20); failed = (Ago 10); why = $Why } -Compress) } + $More)) }
        $all = 'ok', 'ok', 'ok', 'ok'; $some = 'ok', 'waiting', 'waiting', 'waiting'; $apps = 'device setup failed at the apps, 1 of 4 installed, after 8 min 10 s'
        $l = & $run $apps $all; Assert-Equal "$($l.status) $($l.stage) $($l.stagePercent)" 'failed Apps 36'; $l = & $run $apps $some; Assert-Equal "$($l.stage) $($l.stagePercent)" 'Apps 28'
        foreach ($why in 'device setup failed at the apps (error 0x1)', 'device setup failed at the apps (error 0x80070020), 1 of 4 installed, after 1 min 27 s', 'An app took too long to install') { Assert-Equal (& $run $why $all).stage 'Apps' $why }
        foreach ($why in 'preparing the computer failed at enrolling in Intune (error 0x80070020), after 1 min 27 s', 'preparing the computer failed at enrolling in Intune, after 1 min 27 s', 'device setup failed at the certificates', 'device setup failed at the certificates and the apps, 1 of 4 installed', 'device setup failed at the certificates (error 0x80070005) and the apps (error 0x87D1041C), 1 of 4 installed', 'error 0x80070020, after 1 min 27 s', 'device setup failed at the apps and the certificates', 'Windows happened to stop', '') { foreach ($s in $all, $some) { $l = & $run $why $s; Assert-Equal "$($l.status) $($l.stage) $($l.stagePercent)" 'failed Device setup 18' $why } }
        # A new try, or a green screen, takes the mark away again.
        $r = New-OldRow @{ User = ''; State = 'setup'; SetupUtc = (Ago 20); Account = ''; AcceptedUtc = ''; LastSeenUtc = (Ago 1); ChecksJson = (& $list $all); PreJson = (ConvertTo-Json @{ by = 'windows'; start = (Ago 20); failed = ''; why = $apps; done = (Ago 2) } -Compress) }; $l = & $one $r; Assert-Equal "$($l.status) $($l.stage)" 'ready Desktop'
    }
    It 'knows the status, the stage and the percent the same way as the page does for an older relay' -Skip:(-not $node) {
        $page = [IO.File]::ReadAllText("$root\LiveView\Page\index.html"); $code = @([IO.File]::ReadAllText("$root\LiveView\Shared\td.js"); '(?s)const needed = r.*?const way = r[^\r\n]*', '(?s)// <older>.*?// </older>' | ForEach-Object { if ($_ -like '(?s)*') { $m = [regex]::Match($page, $_); Assert-True $m.Success $_; $m.Value } else { $_ } }) -join "`n"
        foreach ($policy in $true, $false) {
            $runs = @($rows | Where-Object { -not (Get-TdProp $_ 'ContinuedSeq') } | ForEach-Object { & $one $_ $policy }) + @(& $one (New-OldRow @{ State = 'setup'; ChecksJson = (& $list $ok, $w); LastSeenUtc = (Ago 1); AcceptedUtc = '' }) $policy); $file = [IO.Path]::GetTempFileName()
            try {
                [IO.File]::WriteAllText($file, "let noPolicy = $(if ($policy) { 'false' } else { 'true' });`n$code`nfor (const { status, stage, stagePercent, startedAt, endedAt, replacedBy, ...old } of $(ConvertTo-Json $runs -Depth 8 -Compress)) { const x = older1(old); console.log([x.status, x.stage, x.stagePercent].join('|')); }")
                $said = @(Get-Content $file -Raw | & $node -)
            } finally { Remove-Item $file }
            Assert-Equal $said.Count $runs.Count; for ($i = 0; $i -lt $runs.Count; $i++) { Assert-Equal "$($runs[$i].status)|$($runs[$i].stage)|$($runs[$i].stagePercent)" $said[$i] "$i $policy" }
        }
    }
    It 'agrees with the numbers and with the alert about which computer went quiet' {
        foreach ($r in $rows) {
            $s = (& $one $r).status; $m = Get-Issues (Get-Sums @($r)); if ($s -eq 'quiet' -and $r.State -ne 'completed') { Assert-True ($m -match 'No contact') "$($r.State) $m" } else { Assert-True ($m -notmatch 'No contact') "$($r.State) $m" }
            $r.LastSeenUtc = Ago 3000; $s = (& $one $r).status; $due = & $mod { param($r) Test-TdQuietDue $r ([DateTimeOffset]::UtcNow) } $r; Assert-Equal $due ($r.State -ne 'completed' -and $s -ne 'ready' -and $r.State -ne 'failed') "$($r.State) $s"
        }
    }
    It 'gives a prepared computer an hour once its person is known or it was switched on again, and never says a word before that' {
        $pre = { param($Back) ConvertTo-Json @{ by = 'windows'; start = (Ago 400); done = (Ago 350); reseal = (Ago 340); back = $Back } -Compress }; $alone = @{ User = ''; Provisioned = 'done'; ContinuedSeq = 0 }
        $all = { param($Min, $More) $h = @{ State = 'setup'; LastSeenUtc = (Ago $Min); ChecksJson = (& $list $ok, $ok, $ok, $ok, $w); AcceptedUtc = ''; Decision = ''; SetupUtc = (Ago ($Min + 60)); StartedUtc = (Ago ($Min + 60)); FinishedUtc = ''; FirstSeenUtc = (Ago ($Min + 60)); Account = '' }; foreach ($k in $More.Keys) { $h[$k] = $More[$k] }; $r = New-OldRow $h
            $due = & $mod { param($r) Test-TdQuietDue $r ([DateTimeOffset]::UtcNow) } $r; $w = & $mod { param($r) (ConvertTo-TdWallFact $r ([DateTimeOffset]::UtcNow)).Status } $r; "$((& $one $r).status) $w $((Get-Issues (Get-Sums @($r))) -match 'No contact') $due" }
        foreach ($m in @{}, @{ PreJson = (& $pre '') }) { foreach ($k in $alone.Keys) { $m[$k] = $alone[$k] }; foreach ($min in 5, 59, 62, 3000) { Assert-Equal (& $all $min $m) 'ready ready False False' "nobody touched it, $min minutes" } }
        foreach ($m in @{ User = 'kim@contoso.example' }, @{ User = ''; Provisioned = 'person' }, @{ User = ''; ContinuedSeq = 9 }, @{ User = ''; ContinuedSeq = 9; Account = 'running' }, @{ User = ''; PreJson = (& $pre (Ago 130)) }, @{ User = 'kim@contoso.example'; PreJson = (& $pre '') }) {
            $word = if ($m.User -or $m.Provisioned -or $m.Account) { 'progress' } else { 'ready' }          # nobody signed in: still pre-provisioned
            foreach ($min in 5, 11, 31, 59) { Assert-Equal (& $all $min $m) "$word $word False False" "$($m.Keys) $min minutes" }; foreach ($min in 62, 3000) { Assert-Equal (& $all $min $m) 'quiet quiet True True' "$($m.Keys) $min minutes"; $told = $m + @{ QuietOnPurpose = $true }; Assert-Equal (& $all $min ($told + @{ FirstSeenUtc = (Ago ($min + 3000)) })) $(if ($word -eq 'ready') { 'ready ready False False' } else { 'quiet quiet True True' }) 'it said so itself: believed only when nobody is known'; Assert-Equal (& $all $min ($told + @{ FirstSeenUtc = (Ago ($min + 1430)) })) 'quiet quiet True True' 'not for a day yet' }
        }
        Assert-Equal (& $all 62 @{ State = 'active'; User = 'kim@contoso.example'; QuietOnPurpose = $true }) 'quiet quiet True True' 'only during device setup'
        # It still misses an app it needs: under needs attention, but without an alert, and the report and Live say what it was.
        $r = New-OldRow @{ State = 'setup'; User = ''; Provisioned = ''; QuietOnPurpose = $true; LastSeenUtc = (Ago 600); FirstSeenUtc = (Ago 4000); StartedUtc = (Ago 4000); SetupUtc = (Ago 4000); FinishedUtc = ''; AcceptedUtc = ''; ChecksJson = (& $list $ok, $w) }; $l = & $one $r
        Assert-Equal "$($l.status) $($l.needsAttention) $($l.onPurpose) $(& $mod { param($r) Test-TdQuietDue $r ([DateTimeOffset]::UtcNow) } $r) $((ConvertFrom-Json (ConvertTo-Json (& $mod { param($r) ConvertTo-TdWallFact $r ([DateTimeOffset]::UtcNow) } $r))).Status)" 'quiet True True False quiet'; $t = Get-Issues (Get-Sums @($r)); Assert-True ($t -match 'Stopped reporting before its apps were there' -and $t -notmatch 'No contact') $t
        $r.ChecksJson = & $list $ok, $ok; $l = & $one $r; Assert-Equal "$($l.status) $($l.needsAttention) $($l.onPurpose)" 'ready False True'; $r.User = 'kim@contoso.example'; $l = & $one $r; Assert-Equal "$($l.status) $($l.Contains('onPurpose'))" 'quiet False'
        # The numbers read the same columns from the table.
        foreach ($m in @{ ContinuedSeq = 9 }, @{ Provisioned = 'person' }) { Reset-Fake; Add-Row (New-OldRow (@{ User = ''; State = 'setup'; LastSeenUtc = (Ago 90); ChecksJson = (& $list $ok, $ok); AcceptedUtc = ''; FinishedUtc = '' } + $m)); Assert-True ((Invoke-Function MetricsData -Query @{ days = '7' }).Body -match 'No contact') "$($m.Keys)" }
    }
    It 'still has a wall when a row says that it began in the year 9999' {
        $r = @($rows[0], (New-OldRow @{ State = 'setup'; FirstSeenUtc = '9999-12-31T23:59:59Z'; StartedUtc = '9999-12-31T23:59:59Z'; AwayMinutes = 5; LastSeenUtc = (Ago 1); FinishedUtc = '' })); $now = [DateTimeOffset]::UtcNow
        $b = & $mod { param($r, $n) Get-TdWallBoard -Fact @(foreach ($x in $r) { ConvertTo-TdWallFact $x $n }) -Now $n -Show names } $r $now; Assert-Equal @($b.computers).Count 2; foreach ($x in $b.computers) { Assert-True ($x.minutes -ge 0) }
    }
    It 'has the row, the counter, the tab, the bar and the sentence from one and the same status, on Live and on digital signage' -Skip:(-not $node) {
        $row = { param($i) $c = $cases[$i]; $r = $rows[$i].PSObject.Copy(); $r.LastSeenUtc = Ago $c[1]; $r.RowKey = "r$i"; $r.PartitionKey = "d$i"; $r.Serial = "S$i"; $r.DeviceName = "PC-$i"; if (-not $c[1].Equals(3000)) { $r.StartedUtc = Ago ($c[1] + 60) }; $r }
        $page = [IO.File]::ReadAllText("$root\LiveView\Page\index.html"); $wallPage = [IO.File]::ReadAllText("$root\LiveView\Wall\index.html"); $cut = { param($Text, $Find) $m = [regex]::Match($Text, $Find); Assert-True $m.Success $Find; $m.Value }
        $code = @([IO.File]::ReadAllText("$root\LiveView\Shared\td.js"); 'const live = (() => { let noPolicy = false; const STATUS = td.STATUS;'; (& $cut $page '(?s)const needed = r.*?const way = r[^\r\n]*'); (& $cut $page '(?s)// <older>.*?// </older>'); (& $cut $page '(?s)// <tabs>.*?// </tabs>'); (& $cut $page 'const rough = r[^\r\n]*'); (& $cut $page 'const word = r[^\r\n]*'); 'return { sorted, groupOf, word }; })();'; 'const wall = (() => {'; (& $cut $wallPage '(?s)// <wall>.*?// </wall>'); 'return { read }; })();') -join "`n"
        $code += "`n" + @'
const { l, w } = JSON.parse(require('fs').readFileSync(process.env.TD_DATA, 'utf8')), runs = live.sorted(l.runs), tab = { inProgress: 'now', preProvisioned: 'prep', needsAttention: 'help' }, board = wall.read(w, false), out = [];
const count = (list, f) => Object.fromEntries(Object.values(tab).map(t => [t, list.filter(x => f(x) === t).length])), same = (a, b, what) => { if (JSON.stringify(a) !== JSON.stringify(b)) out.push(what + ' ' + JSON.stringify(a) + ' ' + JSON.stringify(b)); };
const counters = Object.fromEntries(Object.entries(tab).map(([k, t]) => [t, board[k]]));
const tabs = count(runs, live.groupOf), done = runs.filter(r => live.groupOf(r) === 'done').length; same(counters, tabs, 'tabs of Live'); if (board.finishedToday > done) out.push('finished today'); same(counters, count(board.list, td.tabOf), 'rows of the wall');
for (const c of board.list) { const r = runs.find(x => x.device === c.name); same(c.status, r.status, c.name); same(td.fiveOf(c), td.fiveOf(r), 'the word of ' + c.name); same(r.needsAttention, live.groupOf(r) === 'help', 'attention of ' + c.name); same(!!r.preProvisioned, live.groupOf(r) === 'prep', 'box of ' + c.name); same(c.percent, r.stagePercent, 'the bar of ' + c.name); same(td.kindOfRun(c), td.kindOfRun(r), 'the color of ' + c.name); }
console.log([...new Set(runs.map(r => r.status))].sort().join(' ') + '|' + [...Object.values(tabs), done].join(' ') + '|' + out.join('; '));
'@
        $file = [IO.Path]::GetTempFileName(); $env:TD_DATA = $file; $seen = [Collections.Generic.HashSet[string]]::new()
        try {
            # Every kind alone, so that two mistakes cannot hide each other, and then all of them together.
            foreach ($set in @(0..($cases.Count - 1) | ForEach-Object { , @($_) }) + , @(0..($cases.Count - 1))) {
                Reset-Fake; foreach ($i in $set) { Add-Row (& $row $i) }; $l = (Invoke-Function Live).Body; $w = (Invoke-Function WallData).Body; [IO.File]::WriteAllText($file, "{""l"":$l,""w"":$w}")
                $all = "$($code | & $node - 2>&1)"; Assert-Equal $LASTEXITCODE 0 $all; $said = $all -split '\|'; Assert-Equal $said[2] '' "$set"; Assert-Equal (($said[1] -split ' ' | Measure-Object -Sum).Sum) $set.Count "$set"; foreach ($s in $said[0] -split ' ') { [void]$seen.Add($s) }
                # A TV and the older totals count the same rows.
                $tv = & $mod { param($r) Get-TdWallBoard -Fact @(foreach ($x in $r) { ConvertTo-TdWallFact $x ([DateTimeOffset]::UtcNow) }) -Now ([DateTimeOffset]::UtcNow) -Show names } @($set | ForEach-Object { & $row $_ }); $kind = @{ inProgress = 'progress', 'paused'; preProvisioned = , 'ready'; needsAttention = 'late', 'quiet', 'failed'; finished = , 'finished' }
                foreach ($k in $kind.Keys) { Assert-Equal $tv[$k] @($tv.computers | Where-Object { $(if ($_.Contains('problems')) { $k -eq 'needsAttention' } else { $_.status -in $kind[$k] }) }).Count "TV $k $set" }
                $old, $in = & $mod { param($r) $n = [DateTimeOffset]::UtcNow; Get-TdWallTotal -Row $r -Now $n; Get-TdWallBoard -Fact @(foreach ($x in $r) { ConvertTo-TdWallFact $x $n }) -Now $n -SignedIn } @($set | ForEach-Object { & $row $_ }); foreach ($k in 'inProgress', 'preProvisioned', 'needsAttention', 'finishedToday') { Assert-Equal $old[$k] $in[$k] "older TV $k $set" }
                if ($set.Count -eq 1 -and $cases[$set[0]][3].Finish -eq 'problems') { Assert-Equal "$($tv.needsAttention) $($tv.finished) $($tv.finishedToday)" '1 0 0' 'finished with problems' }
            }
        } finally { Remove-Item $file; $env:TD_DATA = $null }
        Assert-Equal (($seen | Sort-Object) -join ' ') ((@((Get-TdStatusWord).Keys) | Where-Object { $_ -ne 'replaced' } | Sort-Object) -join ' ') 'every status there is'
    }
    It 'gives the start and the end on the relay''s clock when the computer''s is 7 hours off' {
        $r = Send-Run @((Rep $whole[0..1] 420), (Rep $whole[2..11] 420)); $l = & $one $r; Assert-Equal ([int]([DateTimeOffset]$l.endedAt - [DateTimeOffset]$l.startedAt).TotalMinutes) 60; Assert-True ([Math]::Abs(([DateTimeOffset]$l.startedAt - [DateTimeOffset](Ago 300)).TotalMinutes) -lt 2) $l.startedAt; Assert-True ($l.startedUtc -ne $l.startedAt) 'the old field stays what the computer said'
        $r = Send-Run (Rep (, @(0, 'setup')) 420); Assert-Equal (& $one $r).endedAt ''
        # A row from before the start was kept: a start the relay knows is impossible is not used.
        $r = New-OldRow @{ StartedUtc = (Ago 700); FinishedUtc = (Ago 640); FirstSeenUtc = (Ago 200) }; $l = & $one $r; Assert-Equal $l.startedAt $r.FirstSeenUtc; Assert-Equal $l.endedAt $r.LastSeenUtc
        $r = New-OldRow; $l = & $one $r; Assert-Equal "$($l.startedAt) $($l.endedAt)" "$($r.StartedUtc) $($r.FinishedUtc)"
    }
    It 'leaves the days a computer was off in its box out of the duration, on Live, in Metrics and on the wall' {
        $first = @(@(0, 'setup'), @(5, 'info', 'Contoso VPN is installing.'), @(9, 'info', 'Contoso VPN finished installing.'), @(9, 'check', 'ok', 'vpn'), @(20, 'info', 'Setup screen, device setup: Apps (1 of 1 installed).'), @(25, 'info', 'Setup screen, device setup: finished.'))
        $box = Send-Run (Rep $first) -User '' -Start (Ago 4500); foreach ($p in @{ Provisioned = 'done'; ProvisionedUtc = (Ago 4475); LastSeenUtc = (Ago 1); ContinuedSeq = 0 }.GetEnumerator()) { $box | Add-Member $p.Key $p.Value -Force }; $l = & $one $box; Assert-True ([bool]$l.preparedAt) 'the page stops the clock here'; Assert-Equal ([bool]$l.awayMinutes) $false
        $rest = @(, @(4345, 'started')) + @(, @(4369, 'check', 'ok', 'od')) + @(, @(4370, 'completed')) + @(, @(4371, 'accepted')) + @(, @(4372, 'done'))
        $r = Send-Run @((Rep $first), (Rep $rest)) -Start (Ago 4500); $r | Add-Member AwayMinutes 4320 -Force; $l = & $one $r; Assert-Equal "$($l.status) $($l.awayMinutes) $($l.preparedAt)" 'finished 4320 '
        $m = & $mod { param($r) ConvertTo-TdMetric -Run $r -Now ([DateTimeOffset]::UtcNow) } $r; Assert-Equal "$($m.Minutes) $($m.Stage[3]) $($m.Stage[4])" '50 0 25'
        $r.AwayMinutes = 0; $m = & $mod { param($r) ConvertTo-TdMetric -Run $r -Now ([DateTimeOffset]::UtcNow) } $r; Assert-Equal "$($m.Minutes)$($m.Stage[3])" '' 'three days are no duration'
        Reset-Fake; foreach ($i in 1..3) { $x = $r.PSObject.Copy(); $x.RowKey = "$i"; $x.PartitionKey = "$i"; $x.Serial = "$i"; $x.AwayMinutes = 4320; Add-Row $x }; $w = (Invoke-Function WallData).Body | ConvertFrom-Json; Assert-Equal (($w.computers.minutes | Select-Object -Unique) -join ',') '50'; Assert-Equal ((& $mod { Get-TdWallText }) | ConvertFrom-Json).typicalMinutes 50
        foreach ($f in 'Live', 'MetricsData') { $a = (Invoke-Function $f -Query @{ days = '7' }).Body; Assert-True ($a -match $(if ($f -eq 'Live') { '"awayMinutes":4320' } else { '"min":50(\.0)?[,}]' })) $f }
    }
    It 'says which setup took the place of an older one, also when the new one is not in the same answer' {
        $a = New-OldRow @{ Serial = 'SAME'; LastSeenUtc = (Ago (1440 * 9)); StartedUtc = (Ago (1440 * 9 + 60)); FinishedUtc = (Ago (1440 * 9)); AcceptedUtc = '' }; $b = New-OldRow @{ Serial = 'SAME' }
        Reset-Fake; Add-Row $a; Add-Row $b; $l = ((Invoke-Function LiveOlder).Body | ConvertFrom-Json).runs; Assert-Equal $l.Count 1; Assert-Equal "$($l[0].status) $($l[0].replacedBy)" "replaced $($b.RowKey)"
        $n = ((Invoke-Function Live).Body | ConvertFrom-Json).runs[0]; Assert-Equal "$($n.status)$($n.replacedBy)" 'finished'
    }
    It 'uses the text of a setup again only when nothing about it changed' {
        Reset-Fake; $r = New-OldRow @{ State = 'active'; LastSeenUtc = (Ago 9.95); AcceptedUtc = ''; FinishedUtc = '' }; Add-Row $r; & $mod { $script:Waste = 0; $script:LiveWas = ${function:script:ConvertTo-TdLiveRun}; $script:LiveSeconds = 0; function script:ConvertTo-TdLiveRun { $script:Waste++; & $script:LiveWas @args } }
        $ask = { param($Who = $kim) ((Invoke-Function Live (New-SignIn $Who)).Body | ConvertFrom-Json).runs[0] }; $made = { & $mod { $script:Waste } }
        try {
            Assert-Equal (& $ask).status 'progress'; Assert-Equal (& $ask).status 'progress'; Assert-Equal (& $made) 1; $r.GroupTag = 'Austin' | ForEach-Object { $r | Add-Member GroupTag $_ -Force; $_ }; Assert-Equal (& $ask).site 'Austin'; Assert-Equal (& $made) 2
            Start-Sleep -Milliseconds 3500; Assert-Equal (& $ask).status 'quiet' 'only time went by'; [void](& $ask); Assert-Equal (& $made) 3
            Add-Row (New-OldRow @{ Serial = $r.Serial; StartedUtc = (Ago 1); LastSeenUtc = (Ago 0); FinishedUtc = ''; AcceptedUtc = ''; State = 'setup' }); Assert-Equal (((Invoke-Function Live).Body | ConvertFrom-Json).runs | Where-Object runId -eq $r.RowKey).status 'replaced'
        } finally { & $mod { Set-Item function:script:ConvertTo-TdLiveRun $script:LiveWas; $script:LiveSeconds = 2.5 } }
    }
    It 'says the version and how Touchdown itself is doing' {
        Reset-Fake; & $mod { $script:TroubleWas = ${function:script:Get-TdTrouble}; function script:Get-TdTrouble { [ordered]@{ refused = 2; refusedWhy = 'x' } } }
        try { $env:TOUCHDOWN_VERSION = '1.2"3'; $a = (Invoke-Function Live).Body | ConvertFrom-Json; Assert-Equal "$($a.version) $($a.trouble.refused)" '1.2"3 2' } finally { $env:TOUCHDOWN_VERSION = $null; & $mod { Set-Item function:script:Get-TdTrouble $script:TroubleWas } }
        Reset-Fake; Assert-Equal ((Invoke-Function Live).Body | ConvertFrom-Json).version ''
    }
}
Describe 'What is going on right now' {
    $now = { param([object[]]$Events) $r = Send-Run (Rep (@(, @(0, 'setup')) + $Events)); $script:NowRow = $r; @(ConvertTo-TdLiveRun @($r))[0].now }
    $say = { param($n) (@($n.doing | ForEach-Object { "$($_.name) $($_.what) $($_.percent)".Trim() }) -join ';') + "+$($n.more)|" + (@($n.wrong | ForEach-Object { "$($_.name) $($_.what) $($_.why)".Trim() }) -join ';') }
    It 'follows an app from waiting to done, with the percent and since when' {
        $steps = @(@(1, 'info', 'Zoom is in line to install.'), 'Zoom waiting+0|'), @(@(2, 'info', 'Zoom is downloading: 40% of 120.5 MB at 3.1 MB/s. (Log: C:\x.log)'), 'Zoom downloading 40+0|'), @(@(3, 'info', 'Zoom has downloaded (120.5 MB).'), 'Zoom downloading 100+0|'), @(@(4, 'info', 'Zoom is installing.'), 'Zoom installing+0|'), @(@(9, 'info', 'Zoom finished installing.'), '+0|')
        for ($i = 0; $i -lt $steps.Count; $i++) { $n = & $now @($steps[0..$i] | ForEach-Object { , $_[0] }); Assert-Equal (& $say $n) $steps[$i][1] "step $i"; if ($i -in 1..3) { Assert-True ([Math]::Abs(([datetime]$n.doing[0].sinceUtc - [datetime](Ago 298)).TotalSeconds) -le 5) } }
    }
    It 'says why something failed in the words the computer already uses, and forgets it when a later try works' {
        $bad = @(1, 'info', 'Zoom is installing.'), @(2, 'info', 'Zoom installer ended with code 1603 (fatal error during the installation, see the installer log).'), @(2, 'info', 'Zoom FAILED to install.')
        Assert-Equal (& $say (& $now $bad)) '+0|Zoom failed The installer ended with code 1603 (fatal error during the installation, see the installer log).'
        Assert-Equal (& $say (& $now ($bad + @(, @(3, 'info', 'Zoom is installing.'))))) 'Zoom installing+0|'; Assert-Equal (& $say (& $now ($bad + @(@(3, 'info', 'Zoom is installing.'), @(4, 'info', 'Zoom finished installing.'))))) '+0|'
        Assert-Equal (& $say (& $now @(@(1, 'info', 'Zoom is downloading.'), @(2, 'info', 'Zoom FAILED to download (ErrorDownloading).')))) '+0|Zoom failed Failed to download (ErrorDownloading).'
        $n = & $now @(@(1, 'info', 'Zoom is installing.'), @(2, 'info', "Zoom FAILED to install ($('x' * 280)).")); Assert-True ($n.wrong[0].why.Length -le 140)
    }
    It 'names what is late once, with since when, and shows three of each at most' {
        $n = & $now @(@(1, 'info', 'Contoso VPN is installing.'), @(90, 'check', 'late', 'vpn')); Assert-Equal (& $say $n) '+0|Contoso VPN late'; Assert-True ([Math]::Abs(([datetime]$n.wrong[0].sinceUtc - [datetime](Ago 299)).TotalSeconds) -le 5)
        $n = & $now @(foreach ($i in 1..5) { , @($i, 'info', "App $i is installing."); , @($i, 'info', "Bad $i is installing."); , @($i, 'info', "Bad $i FAILED to install.") }); Assert-Equal "$($n.doing.Count) $($n.more) $($n.wrong.Count)" '3 2 3'
    }
    It 'has the network now and at its peak, and counts scripts without keeping their names' {
        $h = { param($At, $Down) , @($At, 'info', "Health: processor 5%, memory 40% used, 100 GB disk free, network $Down Mbps down and 1.0 Mbps up.") }
        $n = & $now (@(& $h 1 '184.2') + @(& $h 2 '12.5') + @(@(3, 'info', "Script 'Pat secret' started."), @(4, 'info', "Script 'Pat secret' finished: Success."), @(5, 'info', "Script 'B' ended with code 1."), @(6, 'info', "Script 'C' started.")))
        Assert-Equal "$($n.net.down) $($n.net.peak) $($n.scripts.done)/$($n.scripts.total)" '12.5 184.2 1/3'; Assert-True ("$($NowRow.StatsJson)$($NowRow.NowJson)" -notmatch 'Pat|secret')
    }
    It 'is in an instant update too, is empty when all is done, and is left out for a row from before' {
        [void](& $now @(, @(1, 'info', 'Zoom is installing.'))); $NowRow.LastSeenUtc = Ago 0; $p = (& $mod { param($r) ConvertTo-TdLivePush $r 1 } $NowRow).arguments[0].run; Assert-Equal $p.now.doing[0].name 'Zoom'; Assert-Equal "$($p.status) $($p.stage)" 'progress Device setup'
        $done = @(ConvertTo-TdLiveRun @(Send-Run (Rep $whole)))[0].now; Assert-Equal (& $say $done) '+0|'; Assert-True (-not @(ConvertTo-TdLiveRun @(New-OldRow))[0].Contains('now'))
        Assert-True (-not (& $mod { param($r) Get-TdMessageRun $r } $NowRow).PSObject.Properties['NowJson']) 'not in an alert'
    }
}
Describe 'Finished with problems' {
    It 'counts as finished and not as failed, and is told apart' {
        $ok = New-OldRow; $bad = New-OldRow; $ok | Add-Member Finish 'ready'; $bad | Add-Member Finish 'problems'; $m = Get-Sums @($ok, $bad, (New-OldRow)); Assert-Equal (@($m.setups.done) -join ',') '1,1,1'; Assert-Equal ($m.setups.problems | Measure-Object -Sum).Sum 1; Assert-Equal (Get-Issues $m) '' 'no new name among the problems'
        $open = New-OldRow @{ AcceptedUtc = ''; Decision = 'declined'; DoneSeq = 0 }; $open | Add-Member Finish 'problems'; Assert-Equal (Get-Sums @($open)).setups[0].problems 0 'not finished yet'
        $l = @(ConvertTo-TdLiveRun @($ok, $bad)); Assert-Equal (@($l.status) -join ',') 'finished,finished'; Assert-Equal @($l | Where-Object { $_.Contains('problems') }).Count 1
    }
}
Describe 'The last numbers at once' {
    $old = { param($Minutes) & $mod { param($m) $d = (Get-TdStore 'Metrics').Data; $d.FromUtc = [DateTime]::UtcNow.AddMinutes(-$m); $d.ReadyUtc = $d.FromUtc.AddSeconds(1) } $Minutes }
    $all = { Assert-Equal ((Invoke-Function MetricsData -Query @{ ready = '1' }).Body | ConvertFrom-Json).ready $true }
    $ask = { param($Query = @{}, $Who = $sam) Invoke-Function MetricsData (New-SignIn $Who) (@{ days = '7' } + $Query) }; $count = { param($Answer) ($Answer.Body | ConvertFrom-Json).setups.Count }
    It 'gives them with their age, whatever that is, and only makes newer ones when the page asks for them' {
        Reset-Fake; Add-Row (New-OldRow); $a = & $ask; Assert-Equal (& $count $a) 1; Assert-Equal ($a.Body | ConvertFrom-Json).part $true 'the first visitor waits for one period only'
        Reset-Fake; Add-Row (New-OldRow); & $all; foreach ($d in '1', '7', '30') { Assert-True ((Invoke-Function MetricsData -Query @{ days = $d }).Body -notmatch '"part"') }; Assert-Equal (Get-Reads) 1 'all periods come from one read'
        $b = & $mod { New-TdMetricsSet -Only 7 }; Assert-Equal $b.Text[7] (& $mod { New-TdMetricsSet }).Text[7] 'the same numbers'; & $mod { $script:Reads = 1 }
        & $old 200; Add-Row (New-OldRow); $a = & $ask; Assert-Equal (& $count $a) 1; $age = ($a.Body | ConvertFrom-Json).ageMs; Assert-True ($age -ge 200 * 60000 -and $age -lt 201 * 60000) "$age"; Assert-Equal (Get-Reads) 1 'the visitor does not wait for the table'
        $a = & $ask @{ new = '1' }; Assert-Equal (& $count $a) 2; Assert-True (($a.Body | ConvertFrom-Json).ageMs -lt 60000); Assert-Equal (Get-Reads) 2; Assert-Equal (& $count (& $ask @{ new = '1' })) 2; Assert-Equal (Get-Reads) 2 'not again within a minute'
        & $old (73 * 60); [void](& $ask); Assert-Equal (Get-Reads) 3 'too old to be shown'
    }
    It 'lets only one of them work, and the others have the last numbers meanwhile' {
        Reset-Fake; Add-Row (New-OldRow); & $all; & $old 30; $s = & $mod { Get-TdStore 'Metrics' }; Assert-True $s.Gate.Wait(0)
        try { $s.MakingUtc = [DateTime]::UtcNow; $w = [Diagnostics.Stopwatch]::StartNew(); foreach ($q in @{}, @{ new = '1' }) { Assert-Equal (& $ask $q).StatusCode 200 }; Assert-Equal (Invoke-Function MetricsData -Query @{ ready = '1' }).StatusCode 200; Assert-True ($w.ElapsedMilliseconds -lt 5000) 'nobody stands in line'; Assert-Equal (Get-Reads) 1 } finally { [void]$s.Gate.Release() }
    }
    It 'asks who it is first, also when an answer is ready' {
        Reset-Fake; Add-Row (New-OldRow); [void](& $ask); foreach ($q in @{}, @{ new = '1' }, @{ ready = '1' }) { Assert-Equal (& $ask $q $lee).StatusCode 403; Assert-Equal (Invoke-Function MetricsData @{} (@{ days = '7' } + $q)).StatusCode 401 }
        # Taken off the list meanwhile: the very next question is refused.
        Assert-Equal (& $ask @{} $kim).StatusCode 200; & $mod { $script:AccessCache = $null; $script:Access = '{"people":[{"name":"sam@contoso.com","kind":"user","role":"admin","id":"11111111-1111-1111-1111-111111111111"}]}' }; Assert-Equal (& $ask @{} $kim).StatusCode 403
    }
    It 'keeps the last numbers when newer ones cannot be made' {
        Reset-Fake; Add-Row (New-OldRow); & $all; & $old 30; & $mod { $script:TableDown = $true }; Assert-Equal (& $ask @{ new = '1' }).StatusCode 503; $a = & $ask; Assert-Equal $a.StatusCode 200; Assert-True (($a.Body | ConvertFrom-Json).ageMs -ge 30 * 60000) 'and still says how old they are'; & $mod { $script:TableDown = $false }
    }
    It 'makes them ahead of time for another page, but not when they are new enough or Live is not full yet' {
        $ready = { (Invoke-Function MetricsData -Query @{ ready = '1' }).Body | ConvertFrom-Json }
        Reset-Fake; Add-Row (New-OldRow); $live = & $mod { Get-TdLiveStore 'admin' }; $live.Data = @{ Todo = @(1) }; Assert-Equal (& $ready).ready $false; Assert-Equal (Get-Reads) 0; $live.Data = $null
        Assert-Equal (& $ready).ready $true; Assert-Equal (Get-Reads) 1; & $old 9; [void](& $ready); Assert-Equal (Get-Reads) 1; & $old 11; [void](& $ready); Assert-Equal (Get-Reads) 2; [void](& $ask); Assert-Equal (Get-Reads) 2 'the visit waits for nothing'
    }
    It 'works out a setup again only when it changed, or while time alone can change it' {
        & $mod { $script:Worked = 0; $script:MetricWas = ${function:script:ConvertTo-TdMetric}; function script:ConvertTo-TdMetric { $script:Worked++; & $script:MetricWas @args } }
        try {
            $say = { param($Known) & $mod { param($k) $script:Worked = 0; $s = New-TdMetricsSet -Known $k; $m = $s.Text[7] | ConvertFrom-Json; @{ Known = $s.Known; Said = "$script:Worked $($m.setups.Count) $(@($m.setups | ForEach-Object { $_.issues } | ForEach-Object { $m.issues[$_] }) -join ', ')" } } $Known }
            Reset-Fake; $a = New-OldRow; $b = New-OldRow @{ State = 'active'; FinishedUtc = ''; AcceptedUtc = ''; LastSeenUtc = (Ago 2) }; Add-Row $a; Add-Row $b
            $one = & $say @{}; Assert-Equal $one.Said '2 1 ' 'once, for all three periods'; $one = & $say $one.Known; Assert-Equal $one.Said '1 1 ' 'only the open one'
            & $mod { param($k, $id) $k[$id].At = $k[$id].At.AddMinutes(-20) } $one.Known $b.RowKey; $b.LastSeenUtc = Ago 90; $one = & $say $one.Known; Assert-Equal $one.Said '1 2 No contact'; Assert-Equal (& $say $one.Known).Said '0 2 No contact' 'nothing changes any more'
            $a | Add-Member Finish 'problems' -Force; $one = & $say $one.Known; Assert-Equal $one.Said '1 2 No contact' 'a changed row'; & $mod { param($id) $script:Table.Remove($id) } $a.RowKey; $one = & $say $one.Known; Assert-Equal $one.Said '0 1 No contact'; Assert-Equal $one.Known.Count 1 'a deleted setup is forgotten'
        } finally { & $mod { Set-Item function:script:ConvertTo-TdMetric $script:MetricWas } }
    }
    It 'goes out small to a browser that can read that' {
        Reset-Fake; 1..40 | ForEach-Object { Add-Row (New-OldRow) }; $h = New-SignIn $sam; $plain = (Invoke-Function MetricsData $h @{ days = '7' }).Body; $h['accept-encoding'] = 'gzip, br'; $a = Invoke-Function MetricsData $h @{ days = '7' }; Assert-Equal $a.Headers['Content-Encoding'] 'gzip'; Assert-True ($a.Body.Length -lt $plain.Length / 4)
        $r = [IO.StreamReader]::new([IO.Compression.GZipStream]::new([IO.MemoryStream]::new([byte[]]$a.Body), [IO.Compression.CompressionMode]::Decompress)); Assert-Equal ($r.ReadToEnd() -replace '"ageMs":\d+') ($plain -replace '"ageMs":\d+')
    }
}
Describe 'The period before' {
    It 'adds up the same number of days just before, also for each site' {
        Reset-Fake; $at = { param($Days, $Long, $More = @{}) $m = 1440 * $Days; $h = @{ StartedUtc = (Ago ($m + $Long)); FinishedUtc = (Ago $m); AcceptedUtc = (Ago $m); LastSeenUtc = (Ago $m) }; foreach ($k in $More.Keys) { $h[$k] = $More[$k] }; New-OldRow $h }
        foreach ($r in (& $at 1 60 @{ GroupTag = 'Austin' }), (& $at 8 30 @{ GroupTag = 'Austin' }), (& $at 9 50), (& $at 10 100 @{ GroupTag = 'Gone' }), (& $at 9 0 @{ State = 'failed'; AcceptedUtc = '' }), (& $at 15 60)) { Add-Row $r }
        $m = (Invoke-Function MetricsData -Query @{ days = '7' }).Body | ConvertFrom-Json; Assert-Equal $m.setups.Count 1; $b = $m.before; Assert-Equal "$($b.all) $($b.finished) $($b.minutes) $($b.average) $($b.fine)" '4 3 50 60 3'
        Assert-Equal "$($b.sites.'0'.finished) $($b.sites.'0'.minutes) $($b.sites.'-1'.all) $($b.sites.'-1'.finished)" '1 30 2 1'; Assert-Equal @($b.sites.PSObject.Properties).Count 2; Assert-Equal ($m.sites -join ',') 'Austin' 'a site from back then is not in the list'
    }
    It 'leaves it out when there is nothing to compare with' {
        Reset-Fake; Add-Row (New-OldRow); foreach ($d in '1', '7', '30') { Assert-True (-not ((Invoke-Function MetricsData -Query @{ days = $d }).Body | ConvertFrom-Json).PSObject.Properties['before']) $d }
        Reset-Fake; Add-Row (New-OldRow @{ StartedUtc = (Ago 14460); FinishedUtc = (Ago 14400); LastSeenUtc = (Ago 14400) }); try { $env:TOUCHDOWN_RUN_DAYS = '10'; Assert-True ((Invoke-Function MetricsData -Query @{ days = '7' }).Body -notmatch '"before"') 'older rows may be gone already' } finally { $env:TOUCHDOWN_RUN_DAYS = $null }
    }
}
Describe 'Digital signage' {
    $total = { param([object[]]$Rows, $At = [DateTimeOffset]::UtcNow) & $mod { param($r, $a) Get-TdWallTotal -Row $r -Now $a } $Rows $At | ConvertTo-Json -Depth 6 | ConvertFrom-Json }
    $busy = { param($More = @{}) $h = @{ State = 'setup'; LastSeenUtc = (Ago 1); FinishedUtc = ''; AcceptedUtc = ''; SetupUtc = (Ago 60); ChecksJson = '[{"id":"a","name":"A","required":true,"setup":true,"status":"waiting"}]' }; foreach ($k in $More.Keys) { $h[$k] = $More[$k] }; New-OldRow $h }
    It 'says nothing private, whatever is in the table. Behind the sign-in it has the name of a computer' {
        $all = & $mod { $script:SmallColumns -split ',' }; Assert-True ($all.Count -gt 30)
        foreach ($state in 'setup', 'active', 'paused', 'overdue', 'completed', 'failed', 'PRIVATE') {
            $r = & $busy; foreach ($n in $all) { $r | Add-Member $n "PRIVATE $n" -Force }; $r.LastSeq = $r.NewsSeq = 5; $r.DeclineCount = $r.ContinuedSeq = 0; $r.AboutJson = '{"manufacturer":"PRIVATE","model":"PRIVATE"}'; $r.NowJson = '{"wrong":[],"doing":["PRIVATE"]}'; foreach ($n in 'StartedUtc', 'BeganUtc', 'FirstSeenUtc') { $r.$n = Ago 60 }; $r.LastSeenUtc = Ago 1; $r.FinishedUtc = $r.EndedUtc = Ago 2; $r.State = $state; $r.DoneSeq = 5
            $r.ChecksJson = '[{"id":"PRIVATE","name":"PRIVATE app","required":true,"setup":true,"status":"PRIVATE","timeUtc":"PRIVATE"}]'; $r.Decision = 'accepted'; $r | Add-Member LogJson 'PRIVATE'; $r.DeviceName = 'PC-0001'; $r.Serial = 'SN0001'; $r.User = 'PRIVATE@contoso.example'
            Reset-Fake; Add-Row $r; $a = Invoke-Function WallData; Assert-Equal $a.StatusCode 200; Assert-True ($a.Body -notmatch 'PRIVATE') "$state $($a.Body)"
            $t = $a.Body | ConvertFrom-Json; Assert-Equal ($t.inProgress + $t.needsAttention + $t.finished) 1 $state          # it was read, and counted
        }
        # The fields, and nothing else.
        Assert-Equal ($t.PSObject.Properties.Name -join ',') 'inProgress,preProvisioned,needsAttention,failed,finished,finishedToday,site,most,pattern,computers'; Assert-Equal ($t.computers[0].PSObject.Properties.Name -join ',') 'name,site,status,pre,stage,percent,minutes,sinceUtc'; Assert-Equal $t.computers[0].name 'PC-0001'
        $t = (& $mod { Get-TdWallText }) | ConvertFrom-Json; Assert-Equal ($t.PSObject.Properties.Name -join ',') 'inProgress,needsAttention,finishedToday,preProvisioned,typicalMinutes,typicalFrom,stages,sites' 'for a TV from before the lines'
        Assert-Equal ($t.stages[0].PSObject.Properties.Name -join ',') 'name,count'; Assert-Equal ($t.stages.name -join ',') ((Get-TdStageName) -join ','); Assert-Equal ($t.sites[0].PSObject.Properties.Name -join ',') 'name,inProgress,needsAttention,finishedToday'; Assert-Equal $t.sites[0].name 'Other'
    }
    It 'has the names of people only when somebody asks, and never in the stored answer of anybody else' {
        Reset-Fake; Add-Row (& $busy @{ User = 'jordan.lee@contoso.example'; DeviceName = 'PC-0001' }); Add-Row (& $busy @{ User = ''; DeviceName = 'PC-0002' }); $off = (Invoke-Function WallData).Body; Assert-True ($off -notmatch 'jordan|person')
        $on = (Invoke-Function WallData -Query @{ people = '1' }).Body; Assert-True ($on -match '"person":"jordan.lee"' -and $on -notmatch '@'); $p = ($on | ConvertFrom-Json).computers; Assert-Equal "$(($p | Where-Object name -eq 'PC-0001').person) $(($p | Where-Object name -eq 'PC-0002').person)" 'jordan.lee '
        Assert-Equal (Invoke-Function WallData).Body $off; foreach ($x in '0', 'true', 'yes', '') { Assert-Equal (Invoke-Function WallData -Query @{ people = $x }).Body $off "[$x]" }; $t = & $mod { (Get-TdWallPart -Show names -Names $true -People).Text; (Get-TdWallPart -Show names -Names $true).Text; (Get-TdWallPart -Show counts -Names $true -People).Text }; Assert-Equal (($t | ForEach-Object { $_ -match 'jordan' }) -join ',') 'True,False,False' 'a TV: only one that an admin turned names on for, kept apart from the others. See Tv.Tests.ps1'
    }
    It 'shows one site when the address asks for it, and takes no address of a person for a site' {
        Reset-Fake; foreach ($i in 1..3) { Add-Row (& $busy @{ GroupTag = 'Austin' }) }; Add-Row (& $busy @{ GroupTag = 'Lyon' }); $w = (Invoke-Function WallData -Query @{ site = 'austin' }).Body | ConvertFrom-Json; Assert-Equal "$($w.inProgress) $($w.site) $($w.computers.Count)" '3 Austin 3'
        Assert-Equal ((Invoke-Function WallData -Query @{ site = 'Lyon' }).Body | ConvertFrom-Json).inProgress 1; foreach ($x in 'pat@contoso.example', 'Austin, Texas', '') { $w = (Invoke-Function WallData -Query @{ site = $x }).Body | ConvertFrom-Json; Assert-Equal "$($w.inProgress)[$($w.site)]" '4[]' $x }
    }
    It 'keeps no answer for a site that is not there, and a viewer cannot take the room of the TVs' {
        Reset-Fake; foreach ($i in 1..70) { Add-Row (& $busy @{ GroupTag = "Site$i" }) }; [void](Invoke-Function WallData); $kept = { & $mod { (Get-TdStore 'Wall').Data.Parts.Count } }; $n = & $kept
        foreach ($i in 1..5) { Assert-Equal ((Invoke-Function WallData -Query @{ site = "made up $i" }).Body | ConvertFrom-Json).inProgress 0 }; Assert-Equal (& $kept) $n
        & $mod { foreach ($i in 1..70) { [void](Get-TdWallPart -Site "site$i" -Names $true -Show names -SignedIn) } }; Assert-Equal (& $kept) 60; & $mod { [void](Get-TdWallPart -Names $true -Show serials) }; Assert-Equal (& $kept) 61 'there is still room for a TV'
    }
    It 'says the same about each computer as Live: the status, the stage, how far and how long' {
        $ok = '[{"id":"a","name":"A","required":true,"setup":true,"status":"ok"}]'; $green = '{"by":"windows","start":"","done":"DONE","failed":"","why":"","reseal":"","back":"","boot":""}'; $red = '{"by":"windows","start":"","done":"","failed":"RED","why":"apps","reseal":"","back":"","boot":""}'
        foreach ($c in @('progress', @{}), @('paused', @{ State = 'paused' }), @('late', @{ State = 'overdue' }), @('late', @{ ChecksJson = '[{"id":"a","name":"A","required":true,"setup":true,"status":"late","timeUtc":"LATE"}]' }), @('quiet', @{ State = 'active'; LastSeenUtc = (Ago 50) }), @('failed', @{ State = 'failed'; EndedUtc = (Ago 5) }), @('failed', @{ PreJson = $red.Replace('RED', (Ago 12)); User = '' }), @('ready', @{ PreJson = $green.Replace('DONE', (Ago 20)); User = ''; Provisioned = 'done'; ProvisionedUtc = (Ago 20); ChecksJson = $ok }),
            @('finished', @{ State = 'completed'; EndedUtc = (Ago 9); DoneSeq = 5; AcceptedUtc = (Ago 9); ChecksJson = $ok }), @('finished', @{ State = 'completed'; EndedUtc = (Ago 9); DoneSeq = 5; AcceptedUtc = (Ago 9); ChecksJson = $ok; Finish = 'problems' }), @('progress', @{ State = 'completed'; EndedUtc = (Ago 9); ChecksJson = $ok; DoneSeq = 0 })) {
            Reset-Fake; $m = $c[1]; $m.BeganUtc = Ago 60; $m.DeviceName = 'PC-0001'; if ($m.ChecksJson) { $m.ChecksJson = $m.ChecksJson.Replace('LATE', (Ago 7)) }; Add-Row (& $busy $m); $w = ((Invoke-Function WallData).Body | ConvertFrom-Json -DateKind String).computers[0]; $l = ((Invoke-Function Live).Body | ConvertFrom-Json -DateKind String).runs[0]; $at = "$($c[0]) $($m.Keys)"
            Assert-Equal "$($w.status) $($w.stage) $($w.percent) $([bool]$w.problems)" "$($l.status) $($l.stage) $($l.stagePercent) $([bool]$l.PSObject.Properties['problems'])" $at; Assert-Equal $w.status $c[0] $at
            $end = if ($l.preProvisioned) { $l.preparedAt } elseif ($l.endedAt) { $l.endedAt } elseif ($l.status -eq 'quiet') { $l.lastSeenUtc } else { Ago 0 }; $long = ([DateTimeOffset]$end - [DateTimeOffset]$l.startedAt).TotalMinutes; Assert-True ([Math]::Abs($w.minutes - $long) -le 1) "$at $($w.minutes) $long"
        }
    }
    It 'knows since when only where that was written down, and leaves it empty otherwise' {
        $of = { param($More) Reset-Fake; $More.BeganUtc = Ago 60; Add-Row (& $busy $More); ((Invoke-Function WallData).Body | ConvertFrom-Json -DateKind String).computers[0].sinceUtc }
        $t = Ago 5; Assert-Equal (& $of @{ State = 'failed'; EndedUtc = $t }) $t; Assert-Equal (& $of @{ State = 'failed'; EndedUtc = '' }) '' 'a run from before the end was kept'; Assert-Equal (& $of @{ State = 'failed'; EndedUtc = (Ago 90) }) '' 'before it began'
        $pre = '{"by":"windows","start":"","done":"","failed":"RED","why":"apps","reseal":"","back":"","boot":""}'; Assert-Equal (& $of @{ User = ''; PreJson = $pre.Replace('RED', $t) }) $t; Assert-Equal (& $of @{ User = ''; PreJson = $pre.Replace('RED', (Ago -60)) }) '' 'a wrong clock on the computer'; $seen = Ago 2; Assert-Equal (& $of @{ User = ''; PreJson = $pre.Replace('RED', (Ago 1)); LastSeenUtc = $seen }) $seen 'a clock that is a minute ahead'
        $seen = Ago 50; Assert-Equal (& $of @{ State = 'active'; LastSeenUtc = $seen }) $seen; $item = '[{"id":"a","name":"A","required":true,"setup":true,"status":"late","timeUtc":"LATE"},{"id":"b","name":"B","required":true,"setup":true,"status":"late","timeUtc":"NEXT"}]'; Assert-Equal (& $of @{ ChecksJson = $item.Replace('LATE', $t).Replace('NEXT', (Ago 3)) }) $t 'the first one'
        Assert-Equal (& $of @{ State = 'overdue' }) '' 'overdue alone has no time'
    }
    It 'says one sentence about several computers with the same trouble, and nothing otherwise' {
        $now = [DateTimeOffset]'2027-01-01T12:00:00Z'; $one = { param($What, $Min, $At = 'Apps', $Site = 'Austin') [pscustomobject]@{ What = $What; At = $At; Since = $(if ($null -eq $Min) { '' } else { $now.AddMinutes(-$Min).UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ') }); Site = $Site } }
        $say = { param($Line) $p = & $mod { param($l, $n) Get-TdWallPattern -Line $l -Now $n } $Line $now; if ($p) { "$($p.what) $($p.at) $($p.count) $($p.hours) $($p.site) $($p.atSite)" } else { 'nothing' } }; $many = { param($n, $b) @(foreach ($i in 0..($n - 1)) { & $b $i }) }
        Assert-Equal (& $say @()) 'nothing'; Assert-Equal (& $say (& $many 2 { & $one failed 5 })) 'nothing' 'two'; Assert-Equal (& $say (& $many 3 { & $one failed 5 })) 'failed Apps 3 2 Austin 3'
        Assert-Equal (& $say (& $many 6 { param($i) & $one failed (10 + $i) pre $(if ($i) { 'Austin' } else { 'Lyon' }) })) 'failed pre 6 2 Austin 5'; Assert-Equal (& $say (& $many 3 { & $one failed 121 })) 'nothing' 'too long ago'; Assert-Equal (& $say (& $many 3 { & $one failed -5 })) 'nothing' 'still to come'
        Assert-Equal (& $say (& $many 3 { param($i) & $one failed 5 ('Apps', 'Policy', 'Desktop')[$i] })) 'nothing' 'not the same step'; Assert-Equal (& $say (& $many 3 { & $one late $null })) 'nothing' 'no time, so not counted'; Assert-Equal (& $say (@(& $many 2 { & $one late 5 }) + @(& $many 9 { & $one late $null }))) 'nothing'
        Assert-Equal (& $say (& $many 3 { param($i) & $one failed 5 Apps "S$i" })) 'failed Apps 3 2  0' 'no site'; Assert-Equal (& $say (& $many 8 { param($i) & $one failed 5 Apps $(if ($i -lt 3) { 'Austin' } else { "S$i" }) })) 'failed Apps 8 2  0' 'three, but not half'; Assert-Equal (& $say (& $many 4 { & $one failed 5 Apps '' })) 'failed Apps 4 2  0'
        Assert-Equal (& $say (@(& $many 9 { & $one late 5 }) + @(& $many 4 { & $one quiet 5 '' }) + @(& $many 3 { & $one failed 5 }))) 'failed Apps 3 2 Austin 3' 'failed comes first'; Assert-Equal (& $say (@(& $many 9 { & $one late 5 }) + @(& $many 4 { & $one quiet 5 '' }))) 'quiet  4 2 Austin 4'; Assert-Equal (& $say (& $many 9 { & $one late 5 Checklist })) 'late Checklist 9 2 Austin 9'
        Assert-Equal (& $say (@(& $many 3 { & $one failed 5 Apps }) + @(& $many 4 { & $one failed 60 Policy }))) 'failed Policy 4 2 Austin 4' 'the most'; Assert-Equal (& $say (@(& $many 3 { & $one failed 60 Apps }) + @(& $many 3 { & $one failed 5 Policy }))) 'failed Policy 3 2 Austin 3' 'then the newest'
    }
    It 'counts a computer that was set up again once, and only its newest setup' {
        $bad = { param($n, $More = @{}) $h = @{ State = 'failed'; BeganUtc = (Ago 60); EndedUtc = (Ago 10); Serial = "SN$n"; GroupTag = 'Austin' }; foreach ($k in $More.Keys) { $h[$k] = $More[$k] }; & $busy $h }; $ask = { ((Invoke-Function WallData).Body | ConvertFrom-Json) }
        Reset-Fake; foreach ($i in 1..3) { Add-Row (& $bad $i) }; $w = & $ask; Assert-Equal "$($w.pattern.what) $($w.pattern.count) $($w.pattern.site) $($w.failed)" 'failed 3 Austin 3'
        Add-Row (& $busy @{ Serial = 'SN1'; StartedUtc = (Ago 4); FirstSeenUtc = (Ago 4); GroupTag = 'Austin' }); & $mod { foreach ($n in 'Live.admin', 'Live.viewer', 'Wall') { (Get-TdStore $n).Data = $null } }; $w = & $ask; Assert-Equal "$($w.pattern) $($w.failed) $($w.computers.Count)" ' 2 3' 'repaired, so the sentence goes'
    }
    It 'leaves out only the ones that finished longest ago when there are very many, and still counts them' {
        $was = & $mod { $script:WallLines; $script:WallLines = 5 }; try { Reset-Fake; foreach ($i in 1..4) { Add-Row (& $busy) }; foreach ($i in 1..4) { Add-Row (New-OldRow @{ FinishedUtc = (Ago (10 * $i)); EndedUtc = (Ago (10 * $i)); LastSeenUtc = (Ago (10 * $i)); DeviceName = "PC-000$i" }) }; $w = (Invoke-Function WallData).Body | ConvertFrom-Json; Assert-Equal "$($w.computers.Count) $($w.finished) $($w.inProgress) $(($w.computers | Where-Object status -eq 'finished').name)" '5 4 4 PC-0001' } finally { & $mod { param($n) $script:WallLines = $n } $was }
    }
    It 'names a site only by a group tag that 3 computers have, and never by an approximate place' {
        $rows = @(1..3 | ForEach-Object { & $busy @{ GroupTag = 'Austin'; ImagedAt = 'Round Rock, Texas' } }) + @(1..2 | ForEach-Object { & $busy @{ GroupTag = 'Pat-Laptop' } }) + @(1..4 | ForEach-Object { & $busy @{ GroupTag = ''; ImagedAt = 'Denver, Colorado' } }) + @(& $busy)
        $t = & $total $rows; Assert-Equal (($t.sites | ForEach-Object { "$($_.name) $($_.inProgress)" }) -join ',') 'Austin 3,Other 7'; Assert-Equal ($t.stages | Where-Object name -eq 'Device setup').count 10
    }
    It 'counts what is in progress, what needs somebody, and what finished today on the relay''s clock' {
        $noon = [DateTimeOffset]::new([DateTime]::UtcNow.Date.AddHours(12), [TimeSpan]::Zero); $t0 = { param($h) $noon.AddHours($h).UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ') }
        $done = { param($h, $m) New-OldRow @{ StartedUtc = $noon.AddHours($h).AddMinutes(-$m).UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ'); FinishedUtc = (& $t0 $h); LastSeenUtc = (& $t0 $h); AcceptedUtc = (& $t0 $h) } }
        $open = & $busy @{ LastSeenUtc = (& $t0 0) }; $late = & $busy @{ State = 'overdue'; LastSeenUtc = (& $t0 0) }; $no = New-OldRow @{ Decision = 'declined'; LastSeenUtc = (& $t0 0) }
        $t = & $total @($open, $late, $no, (& $done -1 40), (& $done -11 60), (& $done -13 500)) $noon; Assert-Equal "$($t.inProgress) $($t.needsAttention) $($t.finishedToday) $($t.typicalMinutes) $($t.typicalFrom)" '1 2 2 60 3'
        $t = & $total @((& $done -1 40), (& $done -2 60)) $noon; Assert-Equal "$($t.finishedToday)[$($t.typicalMinutes)]$($t.typicalFrom)" '2[]0' 'two computers say too much about each'
        Assert-Equal (& $total @()).inProgress 0
        # Set up again: one computer, not two.
        $a = & $busy @{ Serial = 'SAME'; StartedUtc = (Ago 90) }; Assert-Equal (& $total @($a, (& $busy @{ Serial = 'SAME'; StartedUtc = (Ago 30) }))).inProgress 1
    }
    It 'counts a pre-provisioned computer apart, and one with a known person as in progress' {
        $ok = '[{"id":"a","name":"A","required":true,"setup":true,"status":"ok"}]'; $box = & $busy @{ User = ''; ChecksJson = $ok; GroupTag = 'Austin'; LastSeenUtc = (Ago 3000) }; $known = & $busy @{ User = ''; ChecksJson = $ok; Provisioned = 'person' }
        $t = & $total @($box, $known, (& $busy @{ User = 'pat'; ChecksJson = $ok }), (& $busy @{ User = '' })); Assert-Equal "$($t.preProvisioned) $($t.inProgress) $($t.needsAttention) $(($t.stages | Measure-Object count -Sum).Sum)" '1 3 0 3'
    }
    It 'and Live read what they need for that from the table, and agree' {
        $ok = '[{"id":"a","name":"A","required":true,"setup":true,"status":"ok"}]'
        foreach ($c in @(@{}, $true), @(@{ ContinuedSeq = 5 }, $true), @(@{ ContinuedSeq = 5; Account = 'running' }, $false), @(@{ Provisioned = 'person' }, $false), @(@{ User = 'pat' }, $false), @(@{ ContinuedSeq = 0; Provisioned = 'late' }, $true)) {
            $h = @{ User = ''; ChecksJson = $ok; Provisioned = 'done' }; foreach ($k in $c[0].Keys) { $h[$k] = $c[0][$k] }; Reset-Fake; Add-Row (& $busy $h); $say = "$($c[0].Keys) $($c[0].Values)"
            $w = (Invoke-Function WallData).Body | ConvertFrom-Json; Assert-Equal "$($w.preProvisioned) $($w.inProgress)" "$([int]$c[1]) $([int](-not $c[1]))" $say
            $l = (Invoke-Function Live).Body | ConvertFrom-Json; Assert-True ($l.runs[0].preProvisioned -is [bool]); Assert-Equal $l.runs[0].preProvisioned $c[1] $say
        }
    }
    It 'keeps a pre-provisioned computer that waits for weeks on Live and on the wall, and nothing else that old' {
        $ok = '[{"id":"a","name":"A","required":true,"setup":true,"status":"ok"}]'; $days = { param($n) Ago (1440 * $n) }; $green = { '{"by":"windows","start":"","done":"2026-12-01T10:00:00Z","failed":"","why":"","reseal":"2026-12-01T10:05:00Z","back":"","boot":""}' }
        $wait = { param($n, $More = @{}) $h = @{ User = ''; ChecksJson = '[{"id":"a","name":"A","required":true,"setup":true,"status":"waiting"}]'; PreJson = (& $green); Provisioned = 'done'; ProvisionedUtc = '2026-12-01T10:00:00Z'; StartedUtc = (& $days $n); LastSeenUtc = (& $days $n) }; foreach ($k in $More.Keys) { $h[$k] = $More[$k] }; & $busy $h }
        $ids = { param($Name) @(((Invoke-Function $Name).Body | ConvertFrom-Json).runs.runId | Sort-Object) -join ',' }; $wall = { ((Invoke-Function WallData).Body | ConvertFrom-Json).preProvisioned }
        foreach ($n in 8, 40, 200) {
            Reset-Fake; $box = & $wait $n; Add-Row $box; $l = ((Invoke-Function Live).Body | ConvertFrom-Json -DateKind String).runs; Assert-Equal "$(@($l).Count) $($l.status) $($l.preProvisioned) $($l.preparedAt) $($l.resealedAt)" '1 ready True 2026-12-01T10:00:00Z 2026-12-01T10:05:00Z' "$n days"
            Assert-Equal (& $wall) 1; Assert-Equal (& $ids LiveOlder) '' 'never in both lists'
        }
        # The backup way, where only the checklist says it.
        Reset-Fake; Add-Row (& $wait 40 @{ PreJson = ''; ChecksJson = $ok }); Assert-Equal (& $wall) 1
        # Not done, switched on again, with a person, or longer than a year.
        foreach ($m in @{ PreJson = '' }, @{ ContinuedSeq = 9 }, @{ User = 'pat' }, @{ Provisioned = 'person' }, @{ State = 'active' }, @{ LastSeenUtc = (& $days 366) }) { Reset-Fake; Add-Row (& $wait 40 $m); Assert-Equal "$(& $ids Live) $(& $wall)" ' 0' "$($m.Keys) $($m.Values)" }
        # Set up again after it, also when that is weeks ago and finished. Then nobody waits for the first one.
        foreach ($n in 3, 20) { Reset-Fake; $a = & $wait 40 @{ Serial = 'SAME' }; Add-Row $a; $b = New-OldRow @{ Serial = 'SAME'; StartedUtc = (& $days $n); LastSeenUtc = (& $days $n) }; Add-Row $b; Assert-Equal (& $ids Live) $(if ($n -lt 7) { $b.RowKey } else { '' }) "$n days"; Assert-Equal (& $wall) 0 }
        # Its log opens, and it is there once when it comes back.
        Reset-Fake; $box = & $wait 40; Add-Row $box; [void](Invoke-Function Live); Assert-True (((Invoke-Function Live -Query @{ log = $box.RowKey }).Body | ConvertFrom-Json).runs[0].PSObject.Properties['log'])
        $box.LastSeenUtc = Ago 0; & $mod { foreach ($n in 'Live.admin', 'Live.viewer') { (Get-TdStore $n).Data = $null } }; Assert-Equal (& $ids Live) $box.RowKey
    }
    It 'shows the computers that wait for weeks, also when the row of one of them is damaged' {
        $ok = '[{"id":"a","name":"A","required":true,"setup":true,"status":"ok"}]'; $box = { param($Json) & $busy @{ State = 'setup'; User = ''; Provisioned = 'done'; PreJson = ''; ChecksJson = $Json; StartedUtc = (Ago 14400); LastSeenUtc = (Ago 14400) } }
        foreach ($bad in '[{"id":"a","na', '[7]', '{}') {
            Reset-Fake; Add-Row (& $box $ok); Add-Row (& $box $ok); $x = & $box $bad; Add-Row $x; $say = @(& $mod { Get-TdWaitingRow } 3>&1); $w = @($say | Where-Object { $_ -is [Management.Automation.WarningRecord] }); $r = @($say | Where-Object { $_ -isnot [Management.Automation.WarningRecord] })
            Assert-Equal $r.Count 2 $bad; Assert-True ($x.RowKey -notin $r.RowKey); if ($bad -ne '{}') { Assert-Equal $w.Count 1; Assert-True ("$w" -match $x.RowKey) "$w" }
            & $mod { (Get-TdStore 'Waiting').Data = $null }; Assert-Equal @(& $mod { Get-TdWaitingRow } 3>&1 | Where-Object { $_ -is [Management.Automation.WarningRecord] }).Count 0 'said once'
        }
    }
    It 'asks for the same sign-in as the live page, and says nothing about why when the table is down' {
        Reset-Fake; Assert-Equal (Invoke-Function WallData (New-SignIn $lee)).StatusCode 403; Assert-Equal (Invoke-Function WallData @{}).StatusCode 401; Assert-Equal (Get-Reads) 0; $env:WEBSITE_AUTH_ENABLED = 'False'; try { Assert-Equal (Invoke-Function WallData (New-SignIn $sam)).StatusCode 401 } finally { $env:WEBSITE_AUTH_ENABLED = 'True' }
        $a = (Invoke-Function WallData (New-SignIn $sam)).Body; Assert-Equal (Invoke-Function WallData (New-SignIn $kim)).Body $a; Assert-Equal (Get-Reads) 2 'the keys and the rows, and then shared'
        Reset-Fake; & $mod { $script:TableDown = $true }; $a = Invoke-Function WallData; Assert-Equal $a.StatusCode 503; Assert-True ("$($a.Body)" -notmatch 'table'); & $mod { $script:TableDown = $false }
        Assert-Equal (Get-Content "$root\LiveView\WallData\function.json" -Raw | ConvertFrom-Json).bindings[0].route 'wall-data'
    }
}
Describe 'Older setups for the live page' {
    $new = New-OldRow; $old = Send-Run (Rep @(@(0, 'setup'), @(1, 'declined', 'PRIVATE no'), @(2, 'info', 'hello'))) -Start (Ago (1440 * 10)); $old.RecordId = 'TD-202612-0123456789ABCDEF0123'; $gone = New-OldRow @{ LastSeenUtc = (Ago (1440 * 31)) }
    $fill = { Reset-Fake; foreach ($r in $new, $old, $gone) { Add-Row $r } }; $ids = { param($a) (($a.Body | ConvertFrom-Json).runs.runId | Sort-Object) -join ',' }
    It 'gives the ones from 7 to 30 days ago, without logs, in the same shape' {
        . $fill; $a = Invoke-Function LiveOlder; Assert-Equal $a.StatusCode 200; Assert-Equal (& $ids $a) $old.RowKey; Assert-Equal (& $ids (Invoke-Function Live)) $new.RowKey; Assert-True ($a.Body -notmatch '"log"')
        Assert-Equal (@(((Invoke-Function Live).Body | ConvertFrom-Json).PSObject.Properties.Name | Where-Object { $_ -ne 'rev' }) -join ',') (($a.Body | ConvertFrom-Json).PSObject.Properties.Name -join ',')
    }
    It 'keeps the record number for admins, whoever asks first, and shares for a minute' {
        foreach ($order in @($sam, $kim), @($kim, $sam)) { . $fill; $said = @{}; foreach ($p in $order + $order) { $said[$p] = (Invoke-Function LiveOlder (New-SignIn $p)).Body }; Assert-True ($said[$sam] -match 'TD-202612'); Assert-True ($said[$kim] -notmatch 'TD-202612'); Assert-Equal (Get-Reads) 2 }
    }
    It 'opens the log of an older one from /live, by the same rules' {
        . $fill; $q = @{ log = $old.RowKey }; $a = Invoke-Function Live -Query $q; $one = ($a.Body | ConvertFrom-Json).runs | Where-Object runId -eq $old.RowKey; Assert-Equal (& $ids $a) ((@($new.RowKey, $old.RowKey) | Sort-Object) -join ','); Assert-Equal $one.log.Count 3; Assert-True ($a.Body -notmatch 'PRIVATE|TD-202612')
        $a = Invoke-Function Live (New-SignIn $sam) $q; Assert-True ($a.Body -match 'PRIVATE no'); Assert-True ((Invoke-Function Live (New-SignIn $sam)).Body -notmatch 'PRIVATE') 'only when asked'
        $n = Get-Reads; foreach ($bad in [string][guid]::NewGuid(), $gone.RowKey, "x' or 1 eq 1", 'usage') { Assert-Equal (& $ids (Invoke-Function Live -Query @{ log = $bad })) $new.RowKey $bad }; Assert-True ((Get-Reads) - $n -le 5) 'a made-up number does not read the older ones again'
    }
}
Describe 'The page' {
    It 'shows the last numbers with their own time, gets newer ones behind them, and never empties for another period' -Skip:(-not $node) {
        $early = [regex]::Match($html, '(?s)<script id="early">(.*?)</script>').Groups[1].Value; $code = [regex]::Match($html, '(?s)<script>/\*td-shared-js\*/(.*?)</script>').Groups[1].Value; Assert-True ($early -and $code)
        $start = @'

const asked = [], gates = []; let age = 20 * 60000, hold = false, extra = 0;
const answer = (days, more) => ({ ageMs: age, days, today: '2027-01-01', policy: true, replaced: 0, stages: ['Apps'], sites: [], makers: [], models: [], apps: [], issues: [], setups: Array.from({ length: days + more }, () => ({ day: 0, done: 1, problems: 0, site: -1, maker: -1, model: -1, min: 5, down: null, up: null, stages: [3], answer: 'a', issues: [], apps: [] })) });
globalThis.fetch = async u => { if (u === 'api/me') return reply(200, { name: 'sam', role: 'viewer' }); asked.push(u.replace('metrics/data?', '')); const n = /new=1/.test(u); if (n) { age = 0; extra = 1; } const d = answer(Number(/days=(\d+)/.exec(u)[1]), extra); if (hold) await new Promise(r => gates.push(r)); return reply(200, d); };
const $$ = id => document.getElementById(id), look = () => [$$('sub').textContent, $$('fresh').textContent.replace(/\d+:\d+ [AP]M/, 'T'), $$('all').kids.length > 0, $$('all').classList.contains('stale')].join(' | ');
'@
        $end = @'

(async () => {
  const at = td.when(Date.now() - 20 * 60000); for (let i = 0; i < 300 && (asked.length < 2 || /Getting/.test($$('fresh').textContent)); i++) await soon(10); hold = true; console.log(asked.join(' '));          // on a busy computer the second answer takes longer
  console.log($$('sub').textContent + ' | ' + $$('fresh').textContent.replace(td.when(Date.now()), 'now').replace(at, 'then'));
  // another period, and the answer takes long
  days.value = '30'; load('pick'); console.log(look()); await soon(450); console.log(look()); gates.splice(0).forEach(g => g()); await soon(20); console.log(look());
  // back to the one before: at once
  days.value = '7'; load('pick'); console.log(look()); const was = $$('all').kids[0]; gates.splice(0).forEach(g => g()); await soon(20); console.log(was === $$('all').kids[0]); process.exit();
})();
'@
        $early = $early.Replace('AbortSignal.timeout(seconds * 1000)', 'undefined'); $said = @("$([IO.File]::ReadAllText("$root\Tests\fake-page.js"))$start$early`n$([IO.File]::ReadAllText("$root\LiveView\Shared\td.js"))`n$code$end" | & $node - 2>&1)
        Assert-Equal "$($said[0])" 'days=7 days=7&new=1' "$said"; Assert-True ("$($said[1])" -match '\A8 setups .+? last 7 days \| Updated now\z') "$($said[1])"
        Assert-True ("$($said[2])" -match '\A8 setups .+? last 7 days \| Updated T \| true \| false\z') "$($said[2])"; Assert-True ("$($said[3])" -match '\A8 setups .+? last 7 days \| Loading \| true \| true\z') "$($said[3])"
        Assert-True ("$($said[4])" -match '\A31 setups .+? last 30 days \| Updated T \| true \| false\z') "$($said[4])"; Assert-True ("$($said[5])" -match '\A8 setups .+? last 7 days \| Updated T \| true \| false\z') "$($said[5])"; Assert-Equal "$($said[6])" 'true' 'the same numbers move nothing'
    }
    It 'comes with the same rules as the live page, for both roles' {
        # The page as it is sent: with the shared look and script pasted into their marks.
        $sent = [regex]::Replace($html, '/\*td-shared-(css|js)\*/', { param($m) [IO.File]::ReadAllText("$root\LiveView\Shared\td.$($m.Groups[1].Value)") })
        Reset-Fake; foreach ($p in $sam, $kim) { $a = Invoke-Function Metrics (New-SignIn $p); Assert-Equal $a.StatusCode 200; Assert-Equal $a.Body $sent; $b = Invoke-Function Page (New-SignIn $p); foreach ($h in 'Content-Security-Policy', 'X-Content-Type-Options', 'Referrer-Policy', 'Cache-Control') { Assert-Equal $a.Headers[$h] $b.Headers[$h] $h } }
    }
}
} finally {
    foreach ($k in $envWas.Keys) { [Environment]::SetEnvironmentVariable($k, $envWas[$k]) }; $env:PSModulePath = $oldPath
    Remove-Item function:global:Push-OutputBinding -ErrorAction SilentlyContinue; Remove-Variable TdAnswer -Scope Global -ErrorAction SilentlyContinue
}
