# The Metrics page, its numbers, and the older setups for the live page. Run with PowerShell 7. A pretend table: nothing leaves this computer.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"
Set-StrictMode -Off
$oldPath = $env:PSModulePath; $env:PSModulePath = "$root\Relay\Modules;$oldPath"
Import-Module "$root\Relay\Modules\Touchdown.Relay" -Force
$mod = Get-Module Touchdown.Relay
$envWas = @{}; foreach ($k in 'TOUCHDOWN_TIMEZONE', 'TOUCHDOWN_STORAGE', 'TOUCHDOWN_SIGNALR', 'WEBSITE_AUTH_ENABLED') { $envWas[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $null) }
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
            $script:Reads++; $since = [regex]::Match($ask, "LastSeenUtc ge '([^']+)'").Groups[1].Value; $until = [regex]::Match($ask, "LastSeenUtc lt '([^']+)'").Groups[1].Value; $want = [regex]::Match($ask, '\$select=([\w,]+)').Groups[1].Value -split ','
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
        foreach ($n in 'Live.admin', 'Live.viewer', 'Older.admin', 'Older.viewer', 'Metrics.1', 'Metrics.7', 'Metrics.30') { (Get-TdStore $n).Data = $null } }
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
        Assert-Equal (& $of (@(, @(20, 'overdue')) + $end)) 'Setup took too long'; Assert-Equal (& $of (, @(30, 'failed'))) 'Setup did not finish'
        Assert-Equal (& $of (@(@(5, 'info', 'Contoso VPN FAILED to install.'), @(20, 'check', 'late', 'vpn')) + $end)) 'Contoso VPN did not install' 'one thing, said once'
        Assert-Equal (& $of @(@(60, 'completed'), @(63, 'declined'))) 'Policy declined'; Assert-Equal (& $of @(, @(60, 'completed'))) 'Policy was not answered'; Assert-Equal (& $of @(, @(20, 'started'))) 'Computer went quiet during setup'
        Assert-Equal (& $of (@(, @(20, 'info', 'Setup screen, account setup: Working on it.')) + $end)) 'Account setup did not finish'
    }
    It 'does not count a setup that is going well, or one that waits in its box' {
        Assert-Equal (Get-Sums (Send-Run (Rep @(@(0, 'setup'), @(1, 'started'))) -Start (Ago 3))).setups.Count 0
        Assert-Equal (Get-Sums (Send-Run (Rep @(@(0, 'setup'), @(9, 'check', 'ok', 'vpn'))))).setups.Count 0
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
            $page = "$code`nconsole.log([...findReplaced($(ConvertTo-Json @(ConvertTo-TdLiveRun $rows) -Depth 6 -Compress)).keys()].sort().join());" | & $node -
            Assert-Equal ((& $mod { param($r) Find-TdReplaced $r } $rows | ForEach-Object { $_ } | Sort-Object { $_ } -Culture '') -join ',') (($page -split ',' | Sort-Object { $_ } -Culture '') -join ','); Assert-True ($page.Length -gt 10)
        }
    }
    It 'goes by group tag, then by the place, then has no site' { $m = Get-Sums @((New-OldRow @{ GroupTag = 'Austin'; ImagedAt = 'Dallas, Texas' }), (New-OldRow @{ GroupTag = ''; ImagedAt = 'Denver, Colorado' }), (New-OldRow)); Assert-Equal (($m.sites | Sort-Object) -join ';') 'Austin;Denver, Colorado'; Assert-Equal (($m.setups.site | Sort-Object) -join ',') '-1,0,1' }
    It 'leaves out one row that cannot be read, and shows the rest' { Assert-Equal (Get-Sums @((New-OldRow @{ ChecksJson = '{broken' }), (New-OldRow)) 3>$null).setups.Count 1 }
}
Describe 'The numbers online' {
    It 'gives both roles the same, and nobody else anything' {
        Reset-Fake; Add-Row (Send-Run (Rep $whole)); $a = Invoke-Function MetricsData (New-SignIn $sam) @{ days = '30' }; $b = Invoke-Function MetricsData (New-SignIn $kim) @{ days = '30' }
        Assert-Equal $a.StatusCode 200; Assert-Equal $a.Body $b.Body; Assert-Equal ($a.Body | ConvertFrom-Json).setups.Count 1; Assert-Equal $a.Headers['Cache-Control'] 'no-store'; Assert-Equal (Get-Reads) 1 'shared'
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
Describe 'Older setups for the live page' {
    $new = New-OldRow; $old = Send-Run (Rep @(@(0, 'setup'), @(1, 'declined', 'PRIVATE no'), @(2, 'info', 'hello'))) -Start (Ago (1440 * 10)); $old.RecordId = 'TD-202612-0123456789ABCDEF0123'; $gone = New-OldRow @{ LastSeenUtc = (Ago (1440 * 31)) }
    $fill = { Reset-Fake; foreach ($r in $new, $old, $gone) { Add-Row $r } }; $ids = { param($a) (($a.Body | ConvertFrom-Json).runs.runId | Sort-Object) -join ',' }
    It 'gives the ones from 7 to 30 days ago, without logs, in the same shape' {
        . $fill; $a = Invoke-Function LiveOlder; Assert-Equal $a.StatusCode 200; Assert-Equal (& $ids $a) $old.RowKey; Assert-Equal (& $ids (Invoke-Function Live)) $new.RowKey; Assert-True ($a.Body -notmatch '"log"')
        Assert-Equal (((Invoke-Function Live).Body | ConvertFrom-Json).PSObject.Properties.Name -join ',') (($a.Body | ConvertFrom-Json).PSObject.Properties.Name -join ',')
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
    It 'comes with the same rules as the live page, for both roles' {
        Reset-Fake; foreach ($p in $sam, $kim) { $a = Invoke-Function Metrics (New-SignIn $p); Assert-Equal $a.StatusCode 200; Assert-Equal $a.Body $html; $b = Invoke-Function Page (New-SignIn $p); foreach ($h in 'Content-Security-Policy', 'X-Content-Type-Options', 'Referrer-Policy', 'Cache-Control') { Assert-Equal $a.Headers[$h] $b.Headers[$h] $h } }
    }
    It 'loads nothing from another site and never writes HTML' { Assert-True ($html -notmatch '(?i)<script[^>]+src|<link|https?://|url\(|@import'); Assert-True ($html -notmatch 'innerHTML|outerHTML|insertAdjacentHTML|document\.write|eval\(|DOMParser|setAttribute\(.on') }
    It 'has links to both pages, and marks this one' { Assert-True ($html -match '<a href="board">Live</a><a href="metrics" aria-current="page">Metrics</a>') }
    It 'has a script a browser can read' -Skip:(-not $node) { $code = [regex]::Match($html, '(?s)<script>(.*)</script>').Groups[1].Value; Assert-True ($code.Length -gt 1000); $said = @($code | & $node --check - 2>&1); Assert-Equal $LASTEXITCODE 0 "$said" }
    It 'adds up, says how many computers an average rests on, and shows hostile names as text' -Skip:(-not $node) {
        $evil = '<img src=x onerror=alert(1)>'
        $rows = @((Send-Run (Rep $whole)), (New-OldRow @{ GroupTag = $evil; StartedUtc = (Ago 160); AboutJson = (@{ manufacturer = $evil; model = $evil } | ConvertTo-Json) }), (New-OldRow @{ GroupTag = 'Austin'; StartedUtc = (Ago 100) }), (Send-Run (Rep @(@(0, 'setup'), @(1, 'info', "$evil FAILED to install."), @(2, 'failed')))))
        $run = { param($Data, $Site = '')
            # A pretend page, just big enough to draw on. Text and tags are kept apart, so a tag made from data would show.
            $code = [regex]::Match($html, '(?s)<script>(.*)</script>').Groups[1].Value
            $ask = @"
class Node { constructor(t) { this.t = t; this.kids = []; this.style = {}; this.dataset = {}; this.hidden = false; } append(...k) { this.kids.push(...k); } replaceChildren(...k) { this.kids = k; } set textContent(v) { this.kids = [String(v)]; } get textContent() { return this.kids.map(k => k instanceof Node ? k.textContent : k).join(this.t === 'tr' ? '|' : this.t === 'tbody' ? '\n' : ''); } }
const tags = new Set(), ids = {}, document = { getElementById: id => ids[id] ||= new Node(id), createElement: t => { tags.add(t); return new Node(t); } }, innerWidth = 1000;
ids.days = new Node('select'); ids.days.value = '30'; ids.site = new Node('select'); ids.site.value = '$Site';
const answer = $Data, fetch = async u => ({ ok: true, status: 200, json: async () => u.startsWith('metrics/data') ? answer : { role: 'viewer' } });
$code
setTimeout(() => console.log(JSON.stringify({ tags: [...tags].sort().join(), all: Object.fromEntries(Object.entries(ids).map(([k, v]) => [k, (v.hidden ? '(hidden)' : '') + v.textContent])) })), 50);
"@
            $f = Join-Path ([IO.Path]::GetTempPath()) "td-$([guid]::NewGuid()).js"; [IO.File]::WriteAllText($f, $ask); try { (& $node $f | Out-String) | ConvertFrom-Json } finally { Remove-Item $f }
        }
        $json = { param($r) & $mod { param($r) New-TdMetrics -Row $r -Days 30 -Now ([DateTimeOffset]::UtcNow) } $r | ConvertTo-Json -Depth 8 -Compress }
        $p = & $run (& $json $rows); Assert-Equal $p.tags 'b,div,h2,i,option,p,span,table,tbody,td,th,thead,tr' 'no tag from data'
        Assert-True ($p.all.big -match '^3computers set up' -and $p.all.big -match '35 minaverage time, from 2 computers' -and $p.all.big -match '75%finished without help, 3 of 4') $p.all.big; Assert-True ($p.all.left -match '1 computer needed help and is not finished') $p.all.left
        foreach ($s in 'sites', 'issues', 'policy', 'models', 'apps', 'site') { Assert-True ($p.all.$s.Contains($evil)) $s }; Assert-True ($p.all.sites.Contains('No site')); Assert-True ($p.all.stages -match 'Verification\|25 min\|1')
        $p = & $run (& $json $rows) '=Austin'; Assert-True ($p.all.big -match '^1computer set up' -and $p.all.big -match 'No datafor the average time') $p.all.big
        $p = & $run (& $json @($rows[0])); Assert-True ($p.all.sites -like '(hidden)*' -and $p.all.site -like '(hidden)*' -and $p.all.by -notmatch 'site') 'no site anywhere'; Assert-True ($p.all.issues -notmatch 'Where'); Assert-Equal $p.all.fresh.Substring(0, 7) 'Updated'
        Assert-True ($p.all.net -match 'No network speeds in this period') $p.all.net
        $fast = { param($Tag, $Down, $Up) New-OldRow @{ GroupTag = $Tag; StatsJson = "{`"times`":{},`"late`":[],`"bad`":[],`"apps`":[],`"net`":{`"d`":$Down,`"u`":$Up}}" } }
        $p = & $run (& $json @((& $fast 'Austin' 100 10), (& $fast 'Austin' 200 20.4), (& $fast $evil 7.5 1))); Assert-True ($p.all.net -match 'Austin\|150 Mbps\|15 Mbps\|100 Mbps\|2') $p.all.net; Assert-True ($p.all.net.Contains("$evil|7.5 Mbps|1 Mbps|7.5 Mbps|1")) $p.all.net
        $p = & $run (& $json @((& $fast '' 50 5))); Assert-True ($p.all.net -match 'All computers\|50 Mbps') $p.all.net
        $p = & $run (& $json @()); foreach ($s in 'issues', 'policy', 'models', 'stages', 'week', 'apps') { Assert-True ($p.all.$s -match '(in this period|No policy)\.?$') "$s $($p.all.$s)" }; Assert-True ($p.all.perDay -like '(hidden)*'); Assert-True ($p.all.big -match '^0computers set up') $p.all.big
    }
}
} finally {
    foreach ($k in $envWas.Keys) { [Environment]::SetEnvironmentVariable($k, $envWas[$k]) }; $env:PSModulePath = $oldPath
    Remove-Item function:global:Push-OutputBinding -ErrorAction SilentlyContinue; Remove-Variable TdAnswer -Scope Global -ErrorAction SilentlyContinue
}
