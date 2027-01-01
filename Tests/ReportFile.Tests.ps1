# The report as a file and how it comes by email, every day, week or month. Run with PowerShell 7. A pretend table, queue and mail server: nothing leaves this computer.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"
Set-StrictMode -Off
Import-Module "$root\Relay\Modules\Touchdown.Relay" -Force
$mod = Get-Module Touchdown.Relay
$envWas = @{}; foreach ($k in 'TOUCHDOWN_TIMEZONE', 'TOUCHDOWN_STORAGE', 'TOUCHDOWN_LIVE_URL', 'TOUCHDOWN_REPORT_HOUR', 'TOUCHDOWN_REPORT_QUIET', 'TOUCHDOWN_RUN_DAYS') { $envWas[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $null) }
$env:TOUCHDOWN_TIMEZONE = 'America/Chicago'; $env:TOUCHDOWN_STORAGE = 'store'; $env:TOUCHDOWN_LIVE_URL = 'https://live.example'
& $mod {
    function script:Get-TdReportRun { param($FromUtc, $ToUtc) $script:Asked += "$FromUtc $ToUtc"; $script:Runs }
    function script:Get-TdRun { param($PartitionKey, $RowKey) if ($PartitionKey -eq 'relay') { $r = $script:Marks[$RowKey]; if ($r) { $r | Select-Object * } } else { $script:LogReads++; if ($script:Full) { $script:Full[$RowKey] } } }
    function script:Save-TdRun { param($Run, [string]$ETag, [switch]$New) $was = $script:Marks[$Run.RowKey]; if (($New -and $was) -or ($ETag -and $was.ETag -cne $ETag)) { throw [Data.DBConcurrencyException]::new() }; $script:TagNo++; $Run | Add-Member ETag "t$script:TagNo" -Force; $script:Marks[$Run.RowKey] = $Run; "t$script:TagNo" }
    function script:Get-TdToken { $script:Token }
    function script:Get-TdChecklist { }
    function script:Get-TdWebhook { [pscustomobject]$script:Place; if ($script:Place2) { [pscustomobject]$script:Place2 } }
    function script:Add-TdQueueMessage { param($Queue, $Message) $script:Sent.Add([pscustomobject]@{ Queue = $Queue; Message = $Message }) }
    function script:Invoke-WebRequest { param($Uri, $Method, $Headers, $Body, $ContentType, $TimeoutSec, $OperationTimeoutSeconds) $script:Mails.Add(([Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json)); if ($script:Answer -ne 202) { throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('no', [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]$script:Answer)) } }
}
function Set-In { param([hashtable]$To) & $mod { param($t) foreach ($k in $t.Keys) { Set-Variable $k $t[$k] -Scope Script } } $To }
function Get-In { param($Name) $v = & $mod { param($n) Get-Variable $n -Scope Script -ValueOnly } $Name; , $v }
function At { param($Text) [DateTimeOffset]::Parse($Text, [Globalization.CultureInfo]::InvariantCulture, 'AssumeUniversal') }
function New-Plan { param([hashtable]$With = @{}) $p = [ordered]@{ every = 'week'; day = 1; hour = 7; format = 'html'; leaveOut = @() }; foreach ($k in $With.Keys) { $p[$k] = $With[$k] }; $p }
function Reset-Fake { param([hashtable]$Plan = @{}) Set-In @{ Place2 = $null; Runs = @(); Marks = @{}; TagNo = 0; Sent = [Collections.Generic.List[object]]::new(); Mails = [Collections.Generic.List[object]]::new(); Answer = 202; Asked = @(); LogReads = 0; Full = $null; Token = 'T'; Place = @{ id = 'mail'; name = 'Mail'; kind = 'email'; types = @('daily'); details = $true; from = 't@x.com'; to = @('it@x.com'); report = (New-Plan $Plan) } } }
function New-Run {
    param([hashtable]$Set = @{}, $Stats, $Check)
    $r = [ordered]@{ PartitionKey = [guid]::NewGuid().ToString(); RowKey = [guid]::NewGuid().ToString(); DeviceName = 'PC-1'; Serial = "SN-$(Get-Random)"; User = 'sam@x.com'; OsBuild = '26200.1'; State = 'completed'; StartedUtc = '2026-12-23T15:00:00Z'; FinishedUtc = '2026-12-23T15:45:00Z'; BeganUtc = '2026-12-23T15:00:00Z'; EndedUtc = '2026-12-23T15:45:00Z'; LastSeenUtc = '2026-12-23T15:46:00Z'; FirstSeenUtc = '2026-12-23T15:00:05Z'
        ChecksJson = ''; AcceptedUtc = '2026-12-23T15:44:00Z'; Decision = 'accepted'; RecordId = 'TD-202612-0123456789ABCDEF0123'; PolicyName = 'P'; Finish = 'ready'; DoneSeq = 9; GroupTag = 'Lyon'; AboutJson = '{"email":"sam@x.com","manufacturer":"Contoso","model":"Book 5","windows":"Windows 11 Pro 25H2","build":"26200.1"}'; StatsJson = $(if ($Stats) { $Stats | ConvertTo-Json -Depth 5 -Compress }) }
    $r.ChecksJson = ConvertTo-Json @(if ($Check) { $Check } else { @{ id = 'a'; name = 'Item A'; required = $true; status = 'ok' } }) -Compress; foreach ($k in $Set.Keys) { $r[$k] = $Set[$k] }; [pscustomobject]$r
}
function Get-Report { param([string[]]$LeaveOut) New-TdReport -From ([DateTime]'2026-12-21') -To ([DateTime]'2026-12-27') -LeaveOut $LeaveOut -Now (At '2026-12-28T13:00:00Z') }
function Get-File { param($Report, $Format) ConvertTo-TdReportFile $Report $Format }
function Read-Csv { param($File) $t = [Text.Encoding]::UTF8.GetString($File.Bytes).TrimStart([char]0xFEFF); , @($t | ConvertFrom-Csv) }
function Read-Excel {
    <# Opens the workbook the way Excel does: every part has to be XML, and every part that is named has to be there. #>
    param($File)
    $zip = [IO.Compression.ZipArchive]::new([IO.MemoryStream]::new($File.Bytes)); $part = @{}; foreach ($e in $zip.Entries) { $s = [IO.StreamReader]::new($e.Open()); $part["/$($e.FullName)"] = [xml]$s.ReadToEnd() }
    foreach ($o in $part['/[Content_Types].xml'].Types.Override) { if (-not $part[$o.PartName]) { throw "missing $($o.PartName)" } }
    $rows = @($part['/xl/worksheets/sheet1.xml'].worksheet.sheetData.row | ForEach-Object { , @($_.c | ForEach-Object { if ($_.t -eq 'inlineStr') { $_.is.t.InnerText } else { [double]::Parse($_.v, [Globalization.CultureInfo]::InvariantCulture) } }) })
    [pscustomobject]@{ Rows = $rows; Sheet = $part['/xl/worksheets/sheet1.xml']; Styles = [int]$part['/xl/styles.xml'].styleSheet.cellXfs.count }
}
function Read-Pdf {
    <# Follows the table at the end to every object, and gives back the text on each page. #>
    param($File)
    $t = [Text.Encoding]::Latin1.GetString($File.Bytes); if ($t -cnotmatch '\A%PDF-1\.4' -or $t -cnotmatch 'startxref\n(\d+)\n%%EOF\n\z') { throw 'not a PDF' }
    $at = [int]$Matches[1]; $lines = $t.Substring($at).Split("`n"); if ($lines[0] -cne 'xref') { throw 'the table is not where the file says' }
    $count = [int]$lines[1].Split(' ')[1]; for ($i = 1; $i -lt $count; $i++) { $o = [int]$lines[2 + $i].Substring(0, 10); if (-not $t.Substring($o).StartsWith("$i 0 obj`n")) { throw "object $i is not at $o" } }
    $set = [Text.Encoding]::GetEncoding(1252)
    foreach ($m in [regex]::Matches($t, '/Length (\d+) /Filter /FlateDecode >>\nstream\n')) {
        $z = [IO.Compression.ZLibStream]::new([IO.MemoryStream]::new($File.Bytes, $m.Index + $m.Length, [int]$m.Groups[1].Value), [IO.Compression.CompressionMode]::Decompress); $b = [IO.MemoryStream]::new(); $z.CopyTo($b)
        @([regex]::Matches($set.GetString($b.ToArray()), 'rg /F1 [\d.]+ Tf ([\d.]+) ([\d.]+) Td \((.*)\) Tj') | ForEach-Object { $_.Groups[3].Value -replace '\\([\\()])', '$1' }) -join "`n"
    }
}
$zscaler = @{ times = @{}; late = @(); bad = @(); apps = @(@{ n = 'Zscaler'; s = 60; f = 1; y = 'The installer ended with code 1603.' }) }

try {
Describe 'What is in the report' {
    It 'has one line for each computer, with its newest setup' {
        Reset-Fake; $a = New-Run @{ Serial = 'SN-7'; SetupUtc = '2026-12-22T10:00:00Z'; FirstSeenUtc = '2026-12-22T10:00:00Z' }; $b = New-Run @{ Serial = 'SN-7'; SetupUtc = '2026-12-23T15:00:00Z' }; Set-In @{ Runs = @($a, $b) }; $r = Get-Report
        Assert-Equal "$($r.Lines.Count) $($r.Lines[0].RunId)" "1 $($b.RowKey)"; Assert-True ((Get-TdReportWords $r).Notes -match '1 earlier setup of the same computers is left out'); Assert-Equal (Get-In Asked)[0] '2026-12-21T06:00:00Z 2026-12-28T06:00:00Z'
    }
    It 'has the facts of a good setup' {
        Reset-Fake; Set-In @{ Runs = @(New-Run) }; $l = (Get-Report).Lines[0]
        Assert-Equal "$($l.Computer)|$($l.Status)|$($l.Person)|$($l.Minutes)|$($l.Reason)|$($l.Model)|$($l.Windows)|$($l.GroupTag)|$($l.Answer)|$($l.AnsweredUtc)|$($l.Record)" 'PC-1|Finished|sam@x.com|45||Contoso Book 5|Windows 11 Pro 25H2, build 26200.1|Lyon|Accepted|2026-12-23T15:44:00Z|TD-202612-0123456789ABCDEF0123.html'
    }
    It 'says what is wrong, and counts only real failures' {
        Reset-Fake; $late = @{ id = 'z'; name = 'Zscaler'; required = $true; status = 'late' }; $no = @{ Decision = ''; AcceptedUtc = ''; RecordId = ''; FinishedUtc = ''; DoneSeq = 0; Finish = '' }
        Set-In @{ Runs = @(
            New-Run ($no + @{ DeviceName = 'F'; State = 'failed' }) -Stats $zscaler -Check $late; New-Run @{ DeviceName = 'P'; Finish = 'problems' } -Stats $zscaler
            New-Run ($no + @{ DeviceName = 'L'; State = 'overdue'; EndedUtc = ''; LastSeenUtc = '2026-12-28T12:58:00Z' }) -Check $late; New-Run ($no + @{ DeviceName = 'Q'; State = 'active'; EndedUtc = '' })
            New-Run ($no + @{ DeviceName = 'B'; State = 'setup'; User = ''; EndedUtc = ''; ProvisionedUtc = '2026-12-23T16:00:00Z'; AboutJson = '{}'; PreJson = '{"by":"windows","done":"2026-12-23T16:00:00Z"}' }); New-Run ($no + @{ DeviceName = 'X'; State = 'setup'; User = ''; EndedUtc = ''; PreJson = '{"by":"windows","failed":"2026-12-23T15:30:00Z","why":"An app did not install"}' }); New-Run) }
        $r = Get-Report; $got = ($r.Lines | Sort-Object Computer | ForEach-Object { "$($_.Computer): $($_.Status), $($_.Reason)" }) -join '|'
        Assert-Equal $got 'B: Pre-provisioned, |F: Failed, Zscaler: the installer ran into a problem (1603)|L: Needs attention, Running late; Zscaler: took too long|P: Needs attention, Zscaler: the installer ran into a problem (1603)|PC-1: Finished, |Q: Needs attention, No contact, last heard from Dec 23, 9:46 AM|X: Failed, Pre-provisioning failed: An app did not install'
        $s = $r.Sum; Assert-Equal "$($s.All) $($s.Over) $($s.Good) $($s.Rate) $($s.Bad) $($s.Top) $($s.TopCount)" '7 4 1 25 5 Zscaler 2' 'late is not a failure'; Assert-Equal (Get-In LogReads) 0; $t = (Get-TdReportWords $r).Top; Assert-True ($t[1] -match 'Success rate 25%. 1 of 4 that ended') $t[1]; Assert-Equal $t[0] '7 computers: 1 finished, 3 need attention, 2 failed, 1 pre-provisioned'
    }
    It 'says that a computer stopped reporting on purpose, and not that it lost contact' {
        Reset-Fake; $h = @{ Decision = ''; AcceptedUtc = ''; RecordId = ''; FinishedUtc = ''; DoneSeq = 0; Finish = ''; DeviceName = 'H'; State = 'setup'; User = ''; Provisioned = ''; EndedUtc = ''; AboutJson = '{}'; QuietOnPurpose = $true; FirstSeenUtc = '2026-12-21T09:00:00Z' }
        Set-In @{ Runs = @(New-Run $h -Check @{ id = 'z'; name = 'Zscaler'; required = $true; status = 'waiting' }) }; $l = (Get-Report).Lines[0]; Assert-Equal $l.Status 'Needs attention'; Assert-True ($l.Reason -match '^Stopped reporting on purpose, last heard from Dec 23') $l.Reason
    }
    It 'reads a log only when nothing else says why, and goes on when it cannot' {
        Reset-Fake; $x = New-Run @{ Finish = 'problems' }; $y = New-Run @{ Finish = 'problems' }; $full = New-Run @{ Finish = 'problems'; SecurityJson = '{"BitLocker":"off"}'; LogJson = '[{"seq":1,"timeUtc":"2026-12-23T15:10:00Z","type":"info","itemId":"","status":"","detail":"Script ''Map printers'' finished: Failed.","phase":"setup"}]' }
        Set-In @{ Runs = @($x, $y); Full = @{ $x.RowKey = $full } }; $r = Get-Report; Assert-Equal (Get-In LogReads) 2; Assert-Equal ($r.Lines | Where-Object RunId -eq $x.RowKey).Reason 'Script Map printers: failed; BitLocker: off'
        $r = New-TdReport -From ([DateTime]'2026-12-21') -To ([DateTime]'2026-12-27') -Now (At '2026-12-28T13:00:00Z') -LogSeconds -1; Assert-Equal $r.LogsSkipped 2; Assert-True ((Get-TdReportWords $r).Notes -match 'log was not read')
    }
    It 'has only the five words, and a place for every status the relay knows' {
        Assert-Equal ((& $mod { $script:ReportStatus.Values.Word } | Sort-Object -Unique) -join ',') 'Failed,Finished,In progress,Needs attention,Pre-provisioned'
        foreach ($s in & $mod { $script:StatusWords.Keys } | Where-Object { $_ -ne 'replaced' }) { Assert-True (& $mod { param($s) $script:ReportStatus.Contains($s) } $s) $s }
    }
    It 'says why when nothing else is known, and that a policy was declined while it goes on' {
        Reset-Fake; Set-In @{ Runs = @((New-Run @{ DeviceName = 'A'; Finish = 'problems' }), (New-Run @{ DeviceName = 'B'; State = 'failed'; Finish = ''; DoneSeq = 0 }), (New-Run @{ DeviceName = 'C'; Decision = 'declined'; AcceptedUtc = ''; DeclinedUtc = '2026-12-23T15:44:00Z'; Finish = ''; DoneSeq = 0; LastSeenUtc = '2026-12-28T12:58:00Z' })) }
        Assert-Equal (((Get-Report).Lines | Sort-Object Computer | ForEach-Object { "$($_.Status), $($_.Reason)" }) -join '|') 'Needs attention, Finished with problems|Failed, Setup failed|Needs attention, Policy declined'; Assert-Equal (Get-Report 'policy').Lines[-1].Status 'In progress'
    }
    It 'keeps the words for a status in one table' {
        Reset-Fake; $was = & $mod { $script:ReportStatus.problems.Clone() }
        try { & $mod { $script:ReportStatus.problems.Word = 'Check it'; $script:ReportStatus.problems.Say = 'Finished with problems' }; Set-In @{ Runs = @(New-Run @{ Finish = 'problems' } -Stats $zscaler) }; $r = Get-Report; Assert-Equal "$($r.Lines[0].Status)|$($r.Lines[0].Reason)|$($r.Sum.By[0].Name)|$($r.Sum.Bad)" 'Check it|Finished with problems; Zscaler: the installer ran into a problem (1603)|Check it|1' }
        finally { & $mod { param($w) $script:ReportStatus.problems = $w } $was }
    }
    It 'leaves out what the admin chose, in every format, also from the sentences' {
        Reset-Fake; Set-In @{ Runs = @((New-Run @{ Serial = 'SECRETSN' }), (New-Run @{ Decision = 'declined'; AcceptedUtc = ''; DeclinedUtc = '2026-12-23T15:44:00Z'; LastSeenUtc = '2026-12-28T12:58:00Z' }), (New-Run @{ Finish = 'problems' } -Stats $zscaler)) }
        $r = Get-Report; Assert-True ($r.Lines.Reason -contains 'Policy declined'); $r = Get-Report (Get-TdReportLeaveOut @('person', 'policy') $false); Assert-Equal ($r.Columns.Name -join ',') 'Computer,Status,Started,Finished,Duration'
        foreach ($f in 'csv', 'html') { $t = [Text.Encoding]::UTF8.GetString((Get-File $r $f).Bytes); Assert-True ($t -notmatch 'sam@|eclined|ccepted|SECRETSN|TD-2026|Zscaler|Book 5|Lyon') "$f $t" }
        $t = (Read-Excel (Get-File $r 'xlsx')).Sheet.InnerText + (Read-Pdf (Get-File $r 'pdf')); Assert-True ($t -notmatch 'sam@|eclined|ccepted|SECRETSN|TD-2026|Zscaler|Book 5|Lyon') $t
    }
    It 'still has a line for a row that is damaged' { Reset-Fake; Set-In @{ Runs = @((New-Run @{ AboutJson = '{broken'; DeviceName = 'ODD' }), (New-Run)) }; $r = & { Get-Report } 3>$null; Assert-True ('ODD' -in $r.Lines.Computer); Assert-Equal $r.Lines.Count 2 }
}
Describe 'The four files' {
    $odd = @('=cmd|x!A1', '+1', '-2', '@SUM(A1)', "a;`t=1", ([string][char]0xFF1D + '1'), 'a "quoted", <b>&amp;</b>', ('long' * 200), "br$([char]1)eak`r`n=x", 'zoë.lefèvre', 'łucja.żółć', '田中', '(a\b)')
    It 'are right with no computer, one, and 50' {
        foreach ($n in 0, 1, 50) {
            Reset-Fake; Set-In @{ Runs = @(for ($i = 0; $i -lt $n; $i++) { New-Run @{ DeviceName = "PC-$i" } }) }; $r = Get-Report; Assert-Equal $r.Lines.Count $n
            $c = Get-File $r 'csv'; Assert-Equal $c.Name 'touchdown-2026-12-21-to-2026-12-27.csv'; Assert-Equal (Read-Csv $c).Count $n; Assert-Equal "$($c.Bytes[0..2])" '239 187 191'
            $x = Read-Excel (Get-File $r 'xlsx'); Assert-Equal @($x.Rows | Where-Object { $_[0] -like 'PC-*' }).Count $n; Assert-Equal @($x.Sheet.GetElementsByTagName('f')).Count 0 'no formula anywhere'
            $p = @(Read-Pdf (Get-File $r 'pdf')); Assert-Equal ([regex]::Matches(($p -join "`n"), '(?m)^PC-\d').Count) $n; Assert-True ($p[-1] -match "(?m)^$($p.Count) of $($p.Count)$")
            $h = [Text.Encoding]::UTF8.GetString((Get-File $r 'html').Bytes); Assert-Equal ([regex]::Matches($h, '<tr').Count) $n; if (-not $n) { foreach ($t in $h, $p[0], $x.Rows[1][0]) { Assert-True ($t -match 'No computers were set up in this time') $t } }
        }
    }
    It 'are quick and small enough with 1,000' {
        Reset-Fake; Set-In @{ Runs = @(1..1000 | ForEach-Object { New-Run @{ DeviceName = "PC-$_" } }) }; $r = Get-Report
        foreach ($f in 'csv', 'xlsx', 'pdf', 'html') { $w = [Diagnostics.Stopwatch]::StartNew(); $x = Get-File $r $f; Assert-True ($w.Elapsed.TotalSeconds -lt 60) "$f took $($w.Elapsed.TotalSeconds) s"; Assert-True ($x.Bytes.Length -lt 2500000) "$f $($x.Bytes.Length)" }
        Assert-Equal (Read-Csv (Get-File $r 'csv')).Count 1000; $m = ConvertTo-TdReportMail -Report $r -Format html -To 'it@x.com'; Assert-Equal $m.message.attachments[0].name 'touchdown-2026-12-21-to-2026-12-27.csv' 'what does not fit in the email is attached'; Assert-True ($m.message.body.content.Length -lt 95000 -and $m.message.body.content -match 'The attached file has all 1000')
    }
    It 'never run a name as a formula or as HTML, and keep every letter' {
        Reset-Fake; Set-In @{ Runs = @($odd | ForEach-Object { New-Run @{ DeviceName = $_; User = $_; GroupTag = $_ } }) }; $r = Get-Report; Assert-Equal $r.Lines.Count $odd.Count
        $raw = [Text.Encoding]::UTF8.GetString((Get-File $r 'csv').Bytes); Assert-True ($raw -notmatch '(?m)(^|,)"[=+@\-\uFF1D]') 'a cell never begins with a sign of a formula'; Assert-Equal (Read-Csv (Get-File $r 'csv')).Count $odd.Count
        $x = Read-Excel (Get-File $r 'xlsx'); foreach ($w in '=cmd|x!A1', '田中', 'łucja.żółć', 'a "quoted", <b>&amp;</b>') { Assert-True (@($x.Rows | Where-Object { $_[0] -ceq $w }).Count -eq 1) "Excel: $w" }; Assert-Equal @($x.Sheet.GetElementsByTagName('f')).Count 0
        $h = [Text.Encoding]::UTF8.GetString((Get-File $r 'html').Bytes); Assert-True ($h -notmatch '<b>&amp;' -and $h -match '&lt;b&gt;&amp;amp;')
        $p = (Read-Pdf (Get-File $r 'pdf')) -join "`n"; foreach ($w in 'zoë.lefèvre', 'lucja.zólc', '??', '(a\b)') { Assert-True $p.Contains($w) "PDF: $w" }; Assert-True ($p -match 'letters cannot be shown in this PDF')
    }
    It 'has real times and durations in Excel, on the clock of the company' {
        Reset-Fake; Set-In @{ Runs = @(New-Run) }; $x = Read-Excel (Get-File (Get-Report) 'xlsx'); $row = @($x.Rows | Where-Object { $_[0] -eq 'PC-1' })[0]; Assert-Equal ([DateTime]::FromOADate($row[3]).ToString('yyyy-MM-dd HH:mm')) '2026-12-23 09:00'; Assert-Equal ([Math]::Round($row[5] * 1440)) 45
        foreach ($c in $x.Sheet.GetElementsByTagName('c')) { Assert-True ([int]$c.s -lt $x.Styles) }
    }
    It 'keeps the name of a record on one line in the PDF when it can' { Reset-Fake; Set-In @{ Runs = @(New-Run) }; Assert-True ((Read-Pdf (Get-File (Get-Report) 'pdf')) -notmatch '(?m)^\.?html$') }
}
Describe 'When it comes' {
    It 'comes once on its day and hour, for the 7 days before, also after a restart' {
        Reset-Fake; Set-In @{ Runs = @(New-Run) }; $days = @(); $when = @()
        for ($t = At '2026-12-20T00:00:00Z'; $t -lt (At '2027-01-12T00:00:00Z'); $t = $t.AddMinutes(45)) { [void](Start-TdDailyReport -Now $t); foreach ($q in @((Get-In Sent).ToArray() | Where-Object Queue -eq 'touchdown-notify')) { $days += $q.Message.Day; $when += $t.ToString('ddd HH'); foreach ($twice in 1, 2) { [void](Send-TdDailyReport ([pscustomobject]$q.Message) -Now $t 6>$null) } }; (Get-In Sent).Clear() }
        Assert-Equal ($days -join ',') '2026-12-20,2026-12-27,2027-01-03,2027-01-10'; Assert-Equal @($when | Where-Object { $_ -ne 'Mon 13' }).Count 0 ($when -join ','); Assert-Equal (Get-In Mails).Count 4; Assert-Equal (Get-In Mails)[1].message.subject 'Touchdown weekly report, Dec 21 to Dec 27: 1 computer'
    }
    It 'keeps its hour when the clocks change' {
        foreach ($c in @('2026-03-02T00:00:00Z', '2026-03-16T12:00:00Z', 'Mon 13,Mon 12,Mon 12'), @('2026-10-26T00:00:00Z', '2026-11-09T14:00:00Z', 'Mon 12,Mon 13,Mon 13')) { Reset-Fake; $when = @(); for ($t = At $c[0]; $t -le (At $c[1]); $t = $t.AddMinutes(15)) { if (Start-TdDailyReport -Now $t) { $when += $t.ToString('ddd HH'); [void](Send-TdDailyReport ([pscustomobject]((Get-In Sent).ToArray() | Where-Object Queue -eq 'touchdown-notify' | Select-Object -Last 1).Message) -Now $t 6>$null) } }; Assert-Equal ($when -join ',') $c[2] }
    }
    It 'catches up after a stop, oldest first, and not further back than setups are kept' {
        foreach ($c in @('2026-12-06', '2026-12-13,2026-12-20,2026-12-27'), @('2026-10-04', '')) {
            Reset-Fake; [void](Save-TdReportMark -Name 'mail' -Day ([DateTime]$c[0]) -State sent -Now (At '2026-12-07T13:00:00Z') -Every week); $days = @()
            foreach ($n in 0..5) { $t = (At '2026-12-29T16:00:00Z').AddMinutes(15 * $n); [void](Start-TdDailyReport -Now $t); foreach ($q in @((Get-In Sent).ToArray() | Where-Object Queue -eq 'touchdown-notify')) { $days += $q.Message.Day; [void](Send-TdDailyReport ([pscustomobject]$q.Message) -Now $t 6>$null) }; (Get-In Sent).Clear() }; Assert-Equal ($days -join ',') $c[1]
        }
    }
    It 'does not send twice, or a pile, when the day or the rhythm is changed' {
        $next = { param($From, $Hours) $days = @(); for ($t = At $From; $t -lt (At $From).AddHours($Hours); $t = $t.AddMinutes(30)) { [void](Start-TdDailyReport -Now $t); foreach ($q in @((Get-In Sent).ToArray() | Where-Object Queue -eq 'touchdown-notify')) { $days += $q.Message.Day; [void](Send-TdDailyReport ([pscustomobject]$q.Message) -Now $t 6>$null) }; (Get-In Sent).Clear() }; $days -join ',' }
        $set = { param($p) $x = Get-In Place; $x.report = New-Plan $p; Set-In @{ Place = $x } }
        $env:TOUCHDOWN_REPORT_QUIET = 'true'; try {
            Reset-Fake; Assert-Equal (& $next '2026-12-28T12:30:00Z' 2) '2026-12-27'; & $set @{ day = 3 }; Assert-Equal (& $next '2026-12-28T15:00:00Z' 24) ''; Assert-Equal (& $next '2026-12-29T15:00:00Z' 24) '2026-12-29' 'Wednesday'
            & $set @{ every = 'day' }; Assert-Equal (& $next '2026-12-31T15:00:00Z' 3) '2026-12-30' 'only yesterday'; Assert-Equal (& $next '2027-01-01T12:30:00Z' 3) '2026-12-31'; & $set @{}; Assert-Equal (& $next '2027-01-01T16:00:00Z' 48) '' 'a week waits for its day'; Assert-Equal (& $next '2027-01-04T12:30:00Z' 3) '2027-01-03'
            & $set @{ hour = 15 }; Assert-Equal (& $next '2027-01-04T15:30:00Z' 12) '' 'a later hour on the same day'
        } finally { $env:TOUCHDOWN_REPORT_QUIET = $null }
    }
    # The timer from one moment to another, with a restart of the relay in every step: only what is in the table counts. Each message is given out twice, as a queue may do.
    $walk = { param($From, $To, $Minutes = 30) $got = @(); for ($t = At $From; $t -lt (At $To); $t = $t.AddMinutes($Minutes)) { [void](Start-TdDailyReport -Now $t); $local = [TimeZoneInfo]::ConvertTime($t, [TimeZoneInfo]::FindSystemTimeZoneById('America/Chicago')); foreach ($q in @((Get-In Sent).ToArray() | Where-Object Queue -eq 'touchdown-notify')) { $n = (Get-In Mails).Count; foreach ($twice in 1, 2) { [void](Send-TdDailyReport ([pscustomobject]$q.Message) -Now $t 6>$null) }; if ((Get-In Mails).Count -gt $n) { $got += "$($q.Message.Webhook) $($q.Message.Day) $($local.ToString('MMM d H', [Globalization.CultureInfo]::InvariantCulture))x$((Get-In Mails).Count - $n)" } }; (Get-In Sent).Clear() }; $got -join '|' }
    It 'comes on the 1st with the whole month before, in every month and in a leap year, at the same hour' {
        Reset-Fake @{ every = 'month' }; $want = foreach ($m in 0..13) { $d = ([DateTime]'2027-12-01').AddMonths($m); "mail $($d.AddDays(-1).ToString('yyyy-MM-dd')) $($d.ToString('MMM d', [Globalization.CultureInfo]::InvariantCulture)) 7x1" }
        Assert-Equal (& $walk '2027-11-15T00:00:00Z' '2029-01-10T00:00:00Z' 60) ($want -join '|'); $a = Get-In Asked
        Assert-True ($a -contains '2028-02-01T06:00:00Z 2028-03-01T06:00:00Z') 'February with 29 days'; Assert-True ($a -contains '2028-03-01T06:00:00Z 2028-04-01T05:00:00Z') 'the clocks change in March'; Assert-True ($a -contains '2028-11-01T05:00:00Z 2028-12-01T06:00:00Z') 'and in November'
    }
    It 'names the month, and has all its days' {
        Reset-Fake @{ every = 'month'; format = 'csv' }; Set-In @{ Runs = @(New-Run) }; [void](Send-TdDailyReport ([pscustomobject]@{ Webhook = 'mail'; ById = $true; Type = 'daily'; Day = '2026-12-31'; Every = 'month' }) -Now (At '2027-01-01T13:00:00Z') 6>$null); $m = (Get-In Mails)[0].message
        Assert-Equal $m.subject 'Touchdown monthly report, December 2026: 1 computer'; Assert-Equal $m.attachments[0].name 'touchdown-2026-12-01-to-2026-12-31.csv'; Assert-True ($m.body.content -match 'Computers set up, December 2026' -and $m.body.content -match 'Setups are kept for 30 days, so the oldest can be missing') $m.body.content
        Reset-Fake @{ every = 'month' }; $env:TOUCHDOWN_RUN_DAYS = '35'; try { [void](Send-TdDailyReport ([pscustomobject]@{ Webhook = 'mail'; ById = $true; Type = 'daily'; Day = '2026-12-31'; Every = 'month' }) -Now (At '2027-01-01T13:00:00Z') 6>$null); $m = (Get-In Mails)[0].message; Assert-True ($m.subject -match 'no computers$' -and $m.body.content -notmatch 'can be missing') 'an empty month is said too' } finally { $env:TOUCHDOWN_RUN_DAYS = $null }
    }
    It 'gives the last 30 days to somebody who asks, and leaves the next one alone' {
        Reset-Fake @{ every = 'month' }; [void](Send-TdDailyReport ([pscustomobject]@{ Webhook = 'mail'; ById = $true; Ask = $true }) -Now (At '2027-01-10T18:00:00Z') 6>$null); Assert-Equal (Get-In Mails)[0].message.subject 'Touchdown monthly report, Dec 12 to Jan 10: no computers'; Assert-Equal (Get-In Marks).Count 0
    }
    It 'sends a month after a long stop, once, and only the newest' {
        foreach ($c in @('2026-11-30', '2027-01-20T15:10:00Z', '2026-12-31'), @('2026-11-30', '2027-01-31T15:10:00Z', '2026-12-31'), @('2026-08-31', '2027-01-20T15:10:00Z', '2026-12-31'), @('2026-12-31', '2027-01-20T15:10:00Z', '')) {
            Reset-Fake @{ every = 'month' }; [void](Save-TdReportMark -Name 'mail' -Day ([DateTime]$c[0]) -State sent -Now (At '2026-12-01T13:00:00Z') -Every month); Assert-Equal ((& $walk $c[1] (At $c[1]).AddHours(6).ToString('o')) -replace '^mail (\S+) .*x1$', '$1') $c[2] "$c"
        }
    }
    It 'starts a new month with the next one, and right away when it was added just before' { Reset-Fake @{ every = 'month' }; Assert-Equal (& $walk '2027-01-14T00:00:00Z' '2027-01-31T00:00:00Z') ''; Reset-Fake @{ every = 'month' }; Assert-Equal (& $walk '2027-02-01T13:10:00Z' '2027-02-20T00:00:00Z') 'mail 2027-01-31 Feb 1 7x1' }
    It 'sends nothing twice when the rhythm changes to months and back' {
        $set = { param($p) $x = Get-In Place; $x.report = New-Plan $p; Set-In @{ Place = $x } }; Reset-Fake; Assert-Equal (& $walk '2027-01-04T12:30:00Z' '2027-01-05T00:00:00Z') 'mail 2027-01-03 Jan 4 7x1'
        & $set @{ every = 'month' }; Assert-Equal (& $walk '2027-01-05T00:00:00Z' '2027-02-02T00:00:00Z') 'mail 2027-01-31 Feb 1 7x1'; & $set @{}; Assert-Equal (& $walk '2027-02-02T00:00:00Z' '2027-02-09T00:00:00Z') 'mail 2027-02-07 Feb 8 7x1'
        & $set @{ every = 'month'; hour = 23 }; Assert-Equal (& $walk '2027-02-09T00:00:00Z' '2027-03-02T12:00:00Z') 'mail 2027-02-28 Mar 1 23x1'
    }
    It 'sends two schedules apart from each other, also on the same morning' {
        Reset-Fake; Set-In @{ Place2 = @{ id = 'boss'; name = 'Boss'; kind = 'email'; types = @('daily'); details = $true; from = 't@x.com'; to = @('boss@x.com'); report = (New-Plan @{ every = 'month'; format = 'pdf' }) } }
        Assert-Equal (& $walk '2027-01-26T00:00:00Z' '2027-02-09T00:00:00Z') 'mail 2027-01-31 Feb 1 7x1|boss 2027-01-31 Feb 1 7x1|mail 2027-02-07 Feb 8 7x1'; Assert-Equal (((Get-In Mails).ToArray() | ForEach-Object { $_.message.toRecipients[0].emailAddress.address }) -join ',') 'it@x.com,boss@x.com,it@x.com'; Assert-Equal @((Get-In Marks).Values | Where-Object Day).Count 2
        $x = Get-In Place2; $x.types = @(); Set-In @{ Place2 = $x }; Assert-Equal (& $walk '2027-02-26T00:00:00Z' '2027-03-02T00:00:00Z') 'mail 2027-02-14 Feb 25 18x1|mail 2027-02-21 Feb 25 18x1|mail 2027-02-28 Mar 1 7x1' 'one is off, the other catches up and goes on'
    }
    It 'leaves a message from before a change alone' { Reset-Fake; [void](Send-TdDailyReport ([pscustomobject]@{ Webhook = 'mail'; ById = $true; Type = 'daily'; Day = '2026-12-27'; Every = 'day' }) -Now (At '2026-12-28T13:00:00Z') 6>$null); Assert-Equal (Get-In Mails).Count 0 }
    It 'tries again when the email surely did not leave, and not when nobody knows' {
        foreach ($c in @(403, 'waiting', 1), @(502, 'unsure', 0)) { Reset-Fake; Set-In @{ Answer = $c[0]; Runs = @(New-Run) }; $i = [pscustomobject]@{ Webhook = 'mail'; ById = $true; Type = 'daily'; Day = '2026-12-27'; Every = 'week' }; $threw = 0; try { [void](Send-TdDailyReport $i -Now (At '2026-12-28T13:00:00Z') 2>$null 6>$null) } catch { $threw = 1 }; $m = @((Get-In Marks).Values)[0]; Assert-Equal "$($m.State) $($m.Every) $threw" "$($c[1]) week $($c[2])" }
    }
}
Describe 'The email' {
    It 'is the list itself, or only the numbers with a file' {
        foreach ($f in 'html', 'csv', 'xlsx', 'pdf') {
            Reset-Fake @{ format = $f }; Set-In @{ Runs = @(New-Run) }; [void](Send-TdDailyReport ([pscustomobject]@{ Webhook = 'mail'; ById = $true; Ask = $true }) -Now (At '2026-12-28T13:00:00Z') 6>$null); $m = (Get-In Mails)[0].message; $named = $m.body.content -match 'sam@x.com|PC-1'
            if ($f -eq 'html') { Assert-True $named; Assert-Equal @($m.attachments | Where-Object { $_ }).Count 0 } else { Assert-True (-not $named) 'no name in the text'; Assert-Equal $m.attachments[0].name "touchdown-2026-12-22-to-2026-12-28.$f"; Assert-True ($m.body.content -match 'in the attached file') }
            Assert-True ("$($m.subject)" -notmatch 'sam|PC-1' -and $m.body.content -match 'An admin asked for this one'); Assert-Equal (Get-In Marks).Count 0 'asking changes nothing about the next one'
        }
    }
    It 'comes every week, also without setups, and stays quiet on a day without any' { foreach ($c in @('week', 1), @('day', 0)) { Reset-Fake @{ every = $c[0]; format = 'xlsx' }; [void](Send-TdDailyReport ([pscustomobject]@{ Webhook = 'mail'; ById = $true; Type = 'daily'; Day = '2026-12-27'; Every = $c[0] }) -Now (At '2026-12-28T13:00:00Z') 6>$null); Assert-Equal (Get-In Mails).Count $c[1]; if ($c[1]) { $m = (Get-In Mails)[0].message; Assert-True ($m.subject -match 'no computers$'); Assert-Equal @($m.attachments | Where-Object { $_ }).Count 0 } } }
    It 'is sent when a page asks, only to the saved people' {
        Reset-Fake; Set-In @{ Runs = @(New-Run) }; Send-TdPlaceTest @{ id = 'mail'; about = 'report'; to = @('evil@x.com'); whenUtc = [DateTime]::UtcNow.ToString('o') } 6>$null; Assert-Equal "$((Get-In Mails)[0].message.toRecipients.emailAddress.address)" 'it@x.com'
        Send-TdPlaceTest @{ id = 'mail'; about = 'report'; whenUtc = [DateTime]::UtcNow.AddHours(-1).ToString('o') } 3>$null 6>$null; Assert-Equal (Get-In Mails).Count 1 'an old one is not sent'
    }
}
Describe 'Who the relay is' {
    $jwt = { param($c) 'x.' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($c | ConvertTo-Json -Compress))).TrimEnd('=').Replace('+', '-').Replace('/', '_') + '.y' }
    It 'is written down once, for the line in the Configurator' {
        Reset-Fake; $g = @(1..3 | ForEach-Object { [guid]::NewGuid().ToString() }); Set-In @{ Token = (& $jwt @{ appid = $g[0]; oid = $g[1]; tid = $g[2]; other = 'SECRET??>>' }) }
        & $mod { Save-TdMailIdentity }; $r = (Get-In Marks)['mail']; Assert-Equal "$($r.AppId) $($r.ObjectId) $($r.TenantId)" "$g"; Assert-Equal (($r.PSObject.Properties.Name | Sort-Object) -join ',') 'AppId,ETag,ObjectId,PartitionKey,RowKey,TenantId'
        $tag = $r.ETag; & $mod { Save-TdMailIdentity }; Assert-Equal (Get-In Marks)['mail'].ETag $tag 'nothing is saved when nothing changed'; Assert-Equal (& $mod { Get-TdMailIdentity }).objectId $g[1]
    }
    It 'is left out when the sign-in does not say it' { foreach ($t in 'T', (& $jwt @{ appid = 'evil"; rm' }), 'a.%%%.c') { Reset-Fake; Set-In @{ Token = $t }; [void](Start-TdDailyReport -Now (At '2026-12-28T13:00:00Z') 3>$null); Assert-Equal (Get-In Marks)['mail'] $null; Assert-Equal (Get-In Sent).Count 1 'the report still goes out' } }
}
} finally { foreach ($k in $envWas.Keys) { [Environment]::SetEnvironmentVariable($k, $envWas[$k]) } }
