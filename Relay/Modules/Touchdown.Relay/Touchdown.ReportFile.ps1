<#
  Touchdown.ReportFile.ps1
  The report as a file: CSV, Excel, PDF or HTML. Loaded by Touchdown.Relay.psm1.
  Touchdown.Report.ps1 decides when a report goes out and sends it. This file only makes it, and asks nobody for anything.

  1. ConvertTo-TdReportLine   one computer, from the same row as the daily summary
  2. New-TdReport             all of them, with the few numbers on top
  3. ConvertTo-TdReportFile   the file the admin picked

  CSV and Excel have one column for each fact. HTML and PDF are for reading, so there a few facts share a cell.
  Excel and PDF are written by hand here, because both are plain text inside and need no library for a table.
#>
$script:MaxReportRows = 5000          # computers in one file. More than that does not fit in an email
$script:ReportFormats = [ordered]@{
    csv = @{ Name = 'CSV'; Type = 'text/csv' }; xlsx = @{ Name = 'Excel'; Type = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' }
    pdf = @{ Name = 'PDF'; Type = 'application/pdf' }; html = @{ Name = 'HTML'; Type = 'text/html' }
}
# Off: the choice in the Configurator that leaves the column out. Kind: text, time or minutes. Wide: characters, for Excel.
$script:ReportColumns = @(@(
    @('Computer', 'Computer', 18, 'text', ''), @('Status', 'Status', 22, 'text', ''), @('Person', 'Person', 30, 'text', 'person'), @('StartedUtc', 'Started', 17, 'time', ''), @('FinishedUtc', 'Finished', 17, 'time', ''), @('Minutes', 'Duration', 10, 'minutes', '')
    @('Reason', 'Reason', 48, 'text', 'reason'), @('Serial', 'Serial number', 18, 'text', 'serial'), @('Model', 'Model', 26, 'text', 'model'), @('Windows', 'Windows', 30, 'text', 'windows'), @('GroupTag', 'Group tag', 14, 'text', 'groupTag')
    @('Answer', 'Policy answer', 14, 'text', 'policy'), @('AnsweredUtc', 'Answered', 17, 'time', 'policy'), @('Record', 'Record file', 36, 'text', 'policy')
) | ForEach-Object { [pscustomobject]@{ Key = $_[0]; Name = $_[1]; Wide = $_[2]; Kind = $_[3]; Off = $_[4] } })
$script:ReportTechnical = 'serial', 'model', 'windows', 'groupTag', 'reason'          # what a place without technical details does not get

# The five words for a status in the report, all in this one table. The keys are finer, because the Reason column says what exactly it is. Everything else goes by the key, so a word can change without anything else.
# Say: what the Reason column starts with. Else: what it says when nothing else is known. Bad: red. Over: the setup ended. First: the order in the list.
$script:ReportStatus = [ordered]@{
    failed    = @{ Word = 'Failed'; Say = ''; Else = 'Setup failed'; Bad = $true; Over = $true; First = 0 };        prefailed = @{ Word = 'Failed'; Say = ''; Else = $script:PreFailedName; Bad = $true; Over = $true; First = 0 }
    problems  = @{ Word = 'Needs attention'; Say = ''; Else = $script:TroubleName; Bad = $true; Over = $true; First = 1 };    quiet     = @{ Word = 'Needs attention'; Say = ''; Else = ''; Bad = $true; Over = $false; First = 2 }
    late      = @{ Word = 'Needs attention'; Say = 'Running late'; Else = ''; Bad = $true; Over = $false; First = 2 };        declined  = @{ Word = 'Needs attention'; Say = 'Policy declined'; Else = ''; Bad = $true; Over = $false; First = 3 }
    progress  = @{ Word = 'In progress'; Say = ''; Else = ''; Bad = $false; Over = $false; First = 4 };                  paused    = @{ Word = 'In progress'; Say = 'Window closed'; Else = ''; Bad = $false; Over = $false; First = 4 }
    ready     = @{ Word = 'Pre-provisioned'; Say = ''; Else = ''; Bad = $false; Over = $false; First = 5 };              finished  = @{ Word = 'Finished'; Say = ''; Else = ''; Bad = $false; Over = $true; First = 6 }
}

# ---------------------------------------------------------------- one computer
function Get-TdReportState {
    <# The key in $script:ReportStatus: what Get-TdRunStatus says, with a reason next to it. No rule of its own. WithPolicy $false: that somebody declined is not said, because then the policy is left out. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)]$Fact, [bool]$WithPolicy = $true)
    $s = Get-TdRunStatus -Fact $Fact
    if ($s -eq 'finished' -and (Get-TdProp $Run 'Finish') -eq 'problems') { return 'problems' }
    if ($s -eq 'failed' -and $Fact.PreFailed) { return 'prefailed' }
    if ($s -eq 'progress' -and $WithPolicy -and (Test-TdNeedsAttention $Fact $s)) { return 'declined' }
    $s
}

function Get-TdReportCause {
    <# What went wrong on one computer, as a name and a reason. Failed is false when it was only late or silent, so it does not count as a failure. From what is kept on the run. The log is only read (ReadLog) when that does not say why a setup finished with problems. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)]$Fact, [Parameter(Mandatory)][string]$State, [object[]]$Check, [bool]$WithPolicy = $true, [scriptblock]$ReadLog)
    if ($State -eq 'finished') { return }
    $out = [Collections.Generic.List[object]]::new(); $add = { param($Item, $Why, $Failed = $true) $out.Add([pscustomobject]@{ Item = Limit-TdText $Item 60; Why = Limit-TdText $Why 140; Failed = $Failed }) }
    $say = { param($Text) $code = Get-TdErrorCode $Text; $help = if ($code) { $script:ErrorHelp[[string]$code] }; if ($help) { "$($help[0]) ($code)" } elseif ($Text) { $Text.TrimEnd('.') } else { 'did not install' } }
    if ($Fact.PreFailed) { & $add $script:PreFailedName $(if ($Fact.PreWhy) { $Fact.PreWhy } else { 'Windows did not say why' }) }
    $rough = $State -eq 'problems'; $fine = @($Check | Where-Object { $_ -and $_.status -eq 'ok' } | ForEach-Object { Get-TdBareName $_.name }); $named = @{}
    $stats = Read-TdStats $Run
    foreach ($n in $stats.apps.Keys) { $bare = Get-TdBareName $n; if ($stats.apps[$n].f -and -not $stats.apps[$n].b -and $bare -notin $fine) { $named[$bare] = 1; & $add $n (& $say $stats.apps[$n].y) } }
    foreach ($c in $Check) {
        if (-not $c -or $c.status -eq 'ok' -or $named[(Get-TdBareName $c.name)]) { continue }
        if ($c.status -eq 'late') { & $add $c.name 'took too long' $false } elseif ($rough -or ($Fact.State -eq 'failed' -and $c.required)) { & $add $c.name 'was not done' }
    }
    if ($rough -and -not $out.Count -and $ReadLog) {
        $info = & $ReadLog $Run
        foreach ($f in @(Get-TdOpenProblem $info)) { if ($f) { & $add $f.item (& $say $f.text) } }
        foreach ($x in @(Get-TdProp (Get-TdProp $info 'scripts') 'names')) { if ($x -and $x.status -eq 'failed') { & $add "Script $($x.name)" 'failed' } }
        foreach ($k in 'TPM', 'Secure Boot', 'BitLocker') { $v = Get-TdProp (Get-TdProp $info 'security') $k; if (Test-TdSafetyOff $v) { & $add $k $v } }
    }
    if ($WithPolicy -and $rough -and -not $out.Count -and $Fact.Answer -ne 'accepted') { & $add 'Policy' 'was not accepted' }
    if ($State -eq 'quiet') { $known = @($out); $out.Clear(); & $add '' "$(if ($Fact.Hush) { 'Stopped reporting on purpose' } else { 'No contact' }), last heard from $(Get-TdLocalTime $Fact.Seen 'MMM d, h:mm tt')" $false; foreach ($k in $known) { $out.Add($k) } }
    $out
}

function ConvertTo-TdReportLine {
    <# One computer for the report. Failures stays next to the text, so the most common one can be counted. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][DateTimeOffset]$Now, [string[]]$LeaveOut, [scriptblock]$ReadLog)
    $policy = 'policy' -notin $LeaveOut; $checks = @([string](Get-TdProp $Run 'ChecksJson') | ConvertFrom-Json -DateKind String)
    $r = ConvertTo-TdReportRow -Run $Run; $fact = Get-TdRunFact -Run $Run -Check $checks -Now $Now; $state = Get-TdReportState $Run $fact $policy; $is = $script:ReportStatus[$state]
    $time = Get-TdRunTime -Run $Run -Fact $fact -Began (Get-TdProp $Run 'BeganUtc') -Ended (Get-TdProp $Run 'EndedUtc')
    $end = if ($is.Over) { $time.Ended } elseif ($state -eq 'ready') { [string](ConvertTo-TdUtc (Get-TdProp $Run 'ProvisionedUtc')) }
    $causes = @(Get-TdReportCause -Run $Run -Fact $fact -State $state -Check $checks -WithPolicy $policy -ReadLog $ReadLog)
    [pscustomobject][ordered]@{
        Computer = $r.Computer; Status = $is.Word; Person = $(if ($r.Person -eq 'Nobody signed in yet') { '' } else { $r.Person }); StartedUtc = $time.Began; FinishedUtc = [string]$end
        Minutes = $(if ($end) { Get-TdMinutes $time.Began $end 525600 (Get-TdOffMinutes $Run) })
        Reason = (@($is.Say) + @(if (-not $causes) { $is.Else }) + @($causes | Select-Object -First 5 | ForEach-Object { if (-not $_.Item -or $_.Item -eq $is.Word) { $_.Why } else { "$($_.Item): $($_.Why)" } }) + @(if ($causes.Count -gt 5) { "and $($causes.Count - 5) more" }) | Where-Object { $_ }) -join '; '
        Serial = $r.Serial; Model = $r.Model; Windows = $r.Windows; GroupTag = $r.GroupTag
        Answer = $(switch ($r.Answer) { 'accepted' { 'Accepted' } 'declined' { 'Declined' } default { '' } }); AnsweredUtc = $r.AnsweredUtc; Record = $(if ($r.RecordFile) { "$($r.RecordId).html" } else { '' })
        RunId = $r.RunId; RecordId = $r.RecordId; State = $state; Failures = @($causes | Where-Object Failed | ForEach-Object { $_.Item } | Select-Object -Unique)
    }
}

# ---------------------------------------------------------------- all computers
function Get-TdReportLeaveOut {
    <# What a place leaves out: what the admin picked, and the technical parts when those are off. #>
    param([string[]]$LeaveOut, [bool]$Details = $true)
    @(@($LeaveOut) + $(if (-not $Details) { $script:ReportTechnical }) | Where-Object { $_ } | Select-Object -Unique)
}

function Get-TdReportSum {
    <# The numbers on top. They count the lines below them, so anyone can check them. Rate: of the setups that ended, how many are finished without a problem. Minutes: the middle one of those that finished. #>
    param([object[]]$Line)
    $all = @($Line | Where-Object { $_ }); $is = $script:ReportStatus; $over = @($all | Where-Object { $is[$_.State].Over }); $good = @($over | Where-Object State -eq 'finished').Count
    $order = @('finished', 'problems', 'failed', 'prefailed', 'quiet', 'late', 'declined', 'ready', 'progress', 'paused' | ForEach-Object { $is[$_].Word })
    $by = @($all | Group-Object Status | Sort-Object { $order.IndexOf($_.Name) } | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Count = $_.Count } })
    $top = $all | ForEach-Object { $_.Failures } | Where-Object { $_ } | Group-Object | Sort-Object @{ Expression = 'Count'; Descending = $true }, Name | Select-Object -First 1
    [pscustomobject]@{
        All = $all.Count; Over = $over.Count; Good = $good; Rate = $(if ($over.Count) { $x = [int][Math]::Round(100 * $good / $over.Count); if ($x -eq 100 -and $good -lt $over.Count) { 99 } else { $x } }); By = $by; Top = [string](Get-TdProp $top 'Name'); TopCount = [int](Get-TdProp $top 'Count')
        Minutes = Get-TdMiddle @($over | Where-Object State -in 'finished', 'problems' | ForEach-Object Minutes)
        Bad = @($all | Where-Object { $is[$_.State].Bad }).Count
    }
}

function Get-TdDuration { param($Minutes) if ($null -eq $Minutes) { return '' }; $m = [int]$Minutes; if ($m -ge 60) { '{0} h {1} min' -f [Math]::Floor($m / 60), ($m % 60) } else { "$m min" } }

function New-TdReport {
    <# Every computer that started, changed, finished or answered in these days, once, and with its newest setup. To is the last day. Trouble comes first. #>
    param([Parameter(Mandatory)][DateTime]$From, [Parameter(Mandatory)][DateTime]$To, [string[]]$LeaveOut, [Parameter(Mandatory)][DateTimeOffset]$Now, [int]$LogSeconds = $script:ReportLogSeconds)
    $zone = Get-TdReportZone; $start = ConvertTo-TdDayStart $From $zone; $end = ConvertTo-TdDayStart $To.AddDays(1) $zone; $made = $Now.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ')
    $runs = @(Get-TdReportRun $start $end); $old = Find-TdReplaced $runs; $keep = @($runs | Where-Object { -not $old[[string]$_.RowKey] })
    $logTime = @{ End = [DateTime]::UtcNow.AddSeconds($LogSeconds); Skipped = 0 }          # its own name: the callers below have a $state too, and this is read from inside them
    $read = { param($Run)
        if ([DateTime]::UtcNow -gt $logTime.End) { $logTime.Skipped++; return }
        try { $full = Get-TdRun $Run.PartitionKey $Run.RowKey; if ($full) { New-TdMessageInfo -Run ($full | ConvertTo-Json -Depth 4 | ConvertFrom-Json -DateKind String) -Type completed } } catch { $logTime.Skipped++; Write-Warning "The log of run $($Run.RowKey) could not be read for the report: $($_.Exception.Message)" }
    }
    $lines = @(foreach ($r in $keep) {
        try { ConvertTo-TdReportLine -Run $r -Now $Now -LeaveOut $LeaveOut -ReadLog $read }
        catch { Write-Warning "Run $($r.RowKey) could not be read well for the report: $($_.Exception.Message)"; ConvertTo-TdReportLine -Run ($r | Select-Object * -ExcludeProperty AboutJson, ChecksJson, StatsJson, PreJson) -Now $Now -LeaveOut $LeaveOut }
    })
    $lines = @($lines | Sort-Object { $script:ReportStatus[$_.State].First }, StartedUtc, Computer); $sum = Get-TdReportSum $lines
    [pscustomobject]@{
        From = $From; To = $To; Lines = @($lines | Select-Object -First $script:MaxReportRows); Sum = $sum; Columns = @($script:ReportColumns | Where-Object { $_.Off -notin $LeaveOut -or -not $_.Off }); MadeUtc = $made
        Partly = $end -gt $made; Replaced = $runs.Count - $keep.Count; LogsSkipped = $logTime.Skipped; Short = [int][Math]::Ceiling(([DateTimeOffset]$end - [DateTimeOffset]$start).TotalDays) -gt 1 -and ($Now - [DateTimeOffset]$start).TotalDays -gt (Get-TdRunDays)
    }
}

function Test-TdWholeMonth { param([DateTime]$From, [DateTime]$To) $From.Day -eq 1 -and $To -eq $From.AddMonths(1).AddDays(-1) }

function Get-TdReportWords {
    <# The sentences on top of a report and the notes under it, the same in every format and in the email. #>
    param([Parameter(Mandatory)]$Report)
    $en = [Globalization.CultureInfo]::InvariantCulture; $s = $Report.Sum; $one = $Report.From -eq $Report.To
    $days = if (Test-TdWholeMonth $Report.From $Report.To) { $Report.To.ToString('MMMM yyyy', $en) } elseif ($one) { $Report.To.ToString('MMMM d, yyyy', $en) } elseif ($Report.From.Month -eq $Report.To.Month) { "$($Report.From.ToString('MMMM d', $en)) to $($Report.To.ToString('%d, yyyy', $en))" } else { "$($Report.From.ToString('MMMM d', $en))$(if ($Report.From.Year -ne $Report.To.Year) { ", $($Report.From.Year)" }) to $($Report.To.ToString('MMMM d, yyyy', $en))" }
    $causes = @($Report.Columns.Key) -contains 'Reason'; $many = { param($n, $w) "$n $w$(if ($n -ne 1) { 's' })" }
    [pscustomobject]@{
        Title = "Computers set up, $days$(if ($Report.Partly) { ', so far' })"
        Top = @(
            if (-not $s.All) { 'No computers were set up in this time.' } else {
                "$(& $many $s.All 'computer'): " + (@($s.By | ForEach-Object { "$($_.Count) $(($_.Name.Substring(0, 1).ToLowerInvariant() + $_.Name.Substring(1)) -creplace $(if ($_.Count -ne 1) { '\Aneeds ' } else { '\z' }), $(if ($_.Count -ne 1) { 'need ' } else { '' }))" }) -join ', ')
                if ($null -ne $s.Rate) { "Success rate $($s.Rate)%. $($s.Good) of $($s.Over) that ended are finished without a problem.$(if ($null -ne $s.Minutes) { " Typical duration $(Get-TdDuration $s.Minutes)." })" }
                if ($causes -and $s.Top) { "Most common failure: $($s.Top), on $(& $many $s.TopCount 'computer')." }
            })
        Notes = @(
            if ($Report.Lines.Count -lt $s.All) { "Only the first $($Report.Lines.Count) computers are listed." }
            if ($Report.Replaced) { "$(& $many $Report.Replaced 'earlier setup') of the same computers $(if ($Report.Replaced -eq 1) { 'is' } else { 'are' }) left out." }
            if ($causes -and $Report.LogsSkipped) { "For $(& $many $Report.LogsSkipped 'computer') the log was not read, so the reason can be missing." }
            if ($Report.Short) { "Setups are kept for $(Get-TdRunDays) days, so the oldest can be missing." }
            "Made $(Get-TdLocalTime $Report.MadeUtc 'MMM d, yyyy h:mm tt'). Times are in $((Get-TdReportZone).Id). Each status is as it was then."
        )
    }
}

# ---------------------------------------------------------------- CSV and Excel: one column for each fact
function ConvertTo-TdReportSheetCsv {
    <# Times that sort as text, and the duration in minutes. No lines on top, so other programs can read it. See ConvertTo-TdCsvCell about formulas. #>
    param([Parameter(Mandatory)]$Report)
    $out = [Text.StringBuilder]::new((@($Report.Columns | ForEach-Object { ConvertTo-TdCsvCell $(if ($_.Kind -eq 'minutes') { "$($_.Name) (minutes)" } else { $_.Name }) }) -join ',') + "`r`n")
    foreach ($l in $Report.Lines) {
        [void]$out.Append((@(foreach ($c in $Report.Columns) { $v = $l.($c.Key); ConvertTo-TdCsvCell $(switch ($c.Kind) { 'time' { Get-TdLocalTime $v 'yyyy-MM-dd HH:mm' } 'minutes' { if ($null -ne $v) { [int]$v } } default { $v } }) }) -join ',') + "`r`n")
    }
    , [Text.Encoding]::UTF8.GetBytes([char]0xFEFF + $out.ToString())          # the mark at the start lets Excel read letters with accents
}

function ConvertTo-TdReportExcel {
    <# A workbook with one sheet. Every text is written as text (inlineStr), and there is no formula anywhere, so Excel never runs a name. Times and durations are real ones, so they sort and add up. #>
    param([Parameter(Mandatory)]$Report)
    $esc = { param($t) [Security.SecurityElement]::Escape((Limit-TdText $t 2000)) }; $inv = [Globalization.CultureInfo]::InvariantCulture; $words = Get-TdReportWords $Report
    $name = { param($i) [string][char](65 + $i) }          # 14 columns at most, so one letter is enough
    $text = { param($At, $Value, $Style = 0) "<c r=`"$At`" s=`"$Style`" t=`"inlineStr`"><is><t xml:space=`"preserve`">$(& $esc $Value)</t></is></c>" }
    $sheet = [Text.StringBuilder]::new(); $n = 0; $head = $words.Top.Count + 3; $last = & $name ($Report.Columns.Count - 1)
    [void]$sheet.Append("<?xml version=`"1.0`" encoding=`"UTF-8`" standalone=`"yes`"?><worksheet xmlns=`"http://schemas.openxmlformats.org/spreadsheetml/2006/main`"><sheetViews><sheetView showGridLines=`"0`" workbookViewId=`"0`"><pane xSplit=`"1`" ySplit=`"$head`" topLeftCell=`"B$($head + 1)`" activePane=`"bottomRight`" state=`"frozen`"/></sheetView></sheetViews><sheetFormatPr defaultRowHeight=`"15`"/><cols>")
    for ($i = 0; $i -lt $Report.Columns.Count; $i++) { [void]$sheet.Append("<col min=`"$($i + 1)`" max=`"$($i + 1)`" width=`"$($Report.Columns[$i].Wide)`" customWidth=`"1`"/>") }
    [void]$sheet.Append('</cols><sheetData>')
    $n++; [void]$sheet.Append("<row r=`"$n`" ht=`"24`" customHeight=`"1`">$(& $text "A$n" $words.Title 1)</row>")
    foreach ($t in $words.Top) { $n++; [void]$sheet.Append("<row r=`"$n`">$(& $text "A$n" $t)</row>") }
    $n = $head; [void]$sheet.Append("<row r=`"$n`">$(@(for ($i = 0; $i -lt $Report.Columns.Count; $i++) { & $text "$(& $name $i)$n" $Report.Columns[$i].Name 2 }) -join '')</row>")
    foreach ($l in $Report.Lines) {
        $n++; [void]$sheet.Append("<row r=`"$n`">")
        for ($i = 0; $i -lt $Report.Columns.Count; $i++) {
            $c = $Report.Columns[$i]; $v = $l.($c.Key); $at = "$([char](65 + $i))$n"; if ($null -eq $v -or '' -eq "$v") { continue }
            if ($c.Kind -eq 'time') { [void]$sheet.Append("<c r=`"$at`" s=`"3`"><v>$([DateTime]::ParseExact((Get-TdLocalTime $v 'yyyy-MM-dd HH:mm').Substring(0, 16), 'yyyy-MM-dd HH:mm', $inv).ToOADate().ToString('R', $inv))</v></c>") }
            elseif ($c.Kind -eq 'minutes') { [void]$sheet.Append("<c r=`"$at`" s=`"4`"><v>$(([int]$v / 1440).ToString('R', $inv))</v></c>") }
            else { [void]$sheet.Append("<c r=`"$at`" s=`"$(if ($c.Key -eq 'Reason') { 5 } else { 0 })`" t=`"inlineStr`"><is><t xml:space=`"preserve`">$(& $esc $v)</t></is></c>") }
        }
        [void]$sheet.Append('</row>')
    }
    $foot = $n + 2; foreach ($t in $words.Notes) { [void]$sheet.Append("<row r=`"$foot`">$(& $text "A$foot" $t 6)</row>"); $foot++ }
    [void]$sheet.Append("</sheetData><autoFilter ref=`"A${head}:$last$n`"/><pageMargins left=`"0.4`" right=`"0.4`" top=`"0.5`" bottom=`"0.5`" header=`"0.3`" footer=`"0.3`"/><pageSetup paperSize=`"9`" orientation=`"landscape`" fitToHeight=`"0`"/></worksheet>")
    $font = { param($Size, $Color) "<font><sz val=`"$Size`"/><color rgb=`"$Color`"/><name val=`"Segoe UI`"/><family val=`"2`"/></font>" }; $xf = { param($Number, $Font, $Border, $More) "<xf numFmtId=`"$Number`" fontId=`"$Font`" fillId=`"0`" borderId=`"$Border`" xfId=`"0`" applyNumberFormat=`"1`" applyFont=`"1`" applyBorder=`"1`" applyAlignment=`"1`"><alignment vertical=`"top`"$More/></xf>" }
    $head1 = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'; $main = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main'; $rel = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships'; $pack = 'http://schemas.openxmlformats.org/package/2006'; $kind = 'application/vnd.openxmlformats-officedocument.spreadsheetml'
    $files = [ordered]@{
        '[Content_Types].xml' = "$head1<Types xmlns=`"$pack/content-types`"><Default Extension=`"rels`" ContentType=`"application/vnd.openxmlformats-package.relationships+xml`"/><Default Extension=`"xml`" ContentType=`"application/xml`"/><Override PartName=`"/xl/workbook.xml`" ContentType=`"$kind.sheet.main+xml`"/><Override PartName=`"/xl/worksheets/sheet1.xml`" ContentType=`"$kind.worksheet+xml`"/><Override PartName=`"/xl/styles.xml`" ContentType=`"$kind.styles+xml`"/></Types>"
        '_rels/.rels' = "$head1<Relationships xmlns=`"$pack/relationships`"><Relationship Id=`"rId1`" Type=`"$rel/officeDocument`" Target=`"xl/workbook.xml`"/></Relationships>"
        'xl/workbook.xml' = "$head1<workbook xmlns=`"$main`" xmlns:r=`"$rel`"><sheets><sheet name=`"Computers`" sheetId=`"1`" r:id=`"rId1`"/></sheets><definedNames><definedName name=`"_xlnm._FilterDatabase`" localSheetId=`"0`" hidden=`"1`">Computers!`$A`$${head}:`$$last`$$n</definedName><definedName name=`"_xlnm.Print_Titles`" localSheetId=`"0`">Computers!`$${head}:`$$head</definedName></definedNames></workbook>"
        'xl/_rels/workbook.xml.rels' = "$head1<Relationships xmlns=`"$pack/relationships`"><Relationship Id=`"rId1`" Type=`"$rel/worksheet`" Target=`"worksheets/sheet1.xml`"/><Relationship Id=`"rId2`" Type=`"$rel/styles`" Target=`"styles.xml`"/></Relationships>"
        'xl/styles.xml' = "$head1<styleSheet xmlns=`"$main`"><numFmts count=`"2`"><numFmt numFmtId=`"164`" formatCode=`"yyyy\-mm\-dd\ hh:mm`"/><numFmt numFmtId=`"165`" formatCode=`"[h]:mm`"/></numFmts><fonts count=`"4`">$(& $font 10 'FF1F2A30')$(& $font 15 'FF1F2A30')$(& $font 9 'FF66727B')$(& $font 9 'FF66727B')</fonts><fills count=`"2`"><fill><patternFill patternType=`"none`"/></fill><fill><patternFill patternType=`"gray125`"/></fill></fills><borders count=`"2`"><border><left/><right/><top/><bottom/><diagonal/></border><border><left/><right/><top/><bottom style=`"thin`"><color rgb=`"FFB7C0C6`"/></bottom><diagonal/></border></borders><cellStyleXfs count=`"1`"><xf numFmtId=`"0`" fontId=`"0`" fillId=`"0`" borderId=`"0`"/></cellStyleXfs><cellXfs count=`"7`">$(& $xf 0 0 0)$(& $xf 0 1 0)$(& $xf 0 2 1)$(& $xf 164 0 0 ' horizontal="left"')$(& $xf 165 0 0 ' horizontal="left"')$(& $xf 0 0 0 ' wrapText="1"')$(& $xf 0 3 0)</cellXfs><cellStyles count=`"1`"><cellStyle name=`"Normal`" xfId=`"0`" builtinId=`"0`"/></cellStyles></styleSheet>"
        'xl/worksheets/sheet1.xml' = $sheet.ToString()
    }
    $to = [IO.MemoryStream]::new(); $zip = [IO.Compression.ZipArchive]::new($to, 'Create', $true)
    try { foreach ($f in $files.Keys) { $e = $zip.CreateEntry($f); $e.LastWriteTime = [DateTimeOffset]$Report.MadeUtc; $s = $e.Open(); try { $s.Write([Text.Encoding]::UTF8.GetBytes($files[$f])) } finally { $s.Dispose() } } } finally { $zip.Dispose() }
    , $to.ToArray()
}

# ---------------------------------------------------------------- HTML and PDF: for reading
function Get-TdReportCell {
    <# The facts of one computer in a few cells. Each cell is a list of lines, and the first one is the important one. Only what the admin did not leave out. #>
    param([Parameter(Mandatory)]$Line, [Parameter(Mandatory)][string[]]$Key)
    $has = { param($k) if ($k -in $Key) { [string]$Line.$k } else { '' } }; $time = { param($t) Get-TdLocalTime $t 'MMM d, h:mm tt' }; $some = { @($args | Where-Object { $_ }) }
    $policy = & $has 'Answer'
    [ordered]@{
        Computer = @(& $some $Line.Computer (& $has 'Serial')); Person = @(& $some (& $has 'Person')); Status = @(& $some $Line.Status (& $has 'Reason'))
        Time = @(& $some "$(if ($Line.StartedUtc) { "Started $(& $time $Line.StartedUtc)" })" "$(if ($Line.FinishedUtc) { "Finished $(& $time $Line.FinishedUtc)" })" "$(if ($null -ne $Line.Minutes) { "Took $(Get-TdDuration $Line.Minutes)" })")
        Device = @(& $some (& $has 'Model') (& $has 'Windows') "$(if (& $has 'GroupTag') { "Tag $($Line.GroupTag)" })"); Policy = @(& $some "$(if ($policy) { "$policy $(& $time $Line.AnsweredUtc)" })" (& $has 'Record'))
    }
}

function ConvertTo-TdReportHtml {
    <# One page for the browser, and the same one in an email. No fixed text or background colors, so it reads well in dark mode. On a phone the cells go under each other. Most: characters. Returns the page and how many computers fit. #>
    param([Parameter(Mandatory)]$Report, [int]$Most = [int]::MaxValue, [bool]$List = $true, [string[]]$Note)
    $esc = { param($t) [Net.WebUtility]::HtmlEncode([string]$t) }; $words = Get-TdReportWords $Report; $base = (Get-TdSetting TOUCHDOWN_LIVE_URL '').TrimEnd('/'); $keys = @($Report.Columns.Key); $n = 0
    $soft = 'color:#6b7680;font-size:13px'; $top = @($words.Top | ForEach-Object { '<p style="margin:0 0 4px">' + (& $esc $_) + '</p>' }) -join ''
    $out = [Text.StringBuilder]::new("<h1 style=`"font-size:20px;font-weight:400;margin:0 0 10px`">$(& $esc $words.Title)</h1>$top")
    if ($List -and $Report.Lines.Count) {
        [void]$out.Append('<table role="presentation" style="width:100%;border-collapse:collapse;margin-top:18px">')
        foreach ($l in $Report.Lines) {
            $c = Get-TdReportCell $l $keys; $all = [ordered]@{ a = @($c.Computer) + @($c.Device); b = @($c.Status); c = @($c.Person) + @($c.Policy); d = @($c.Time) }
            $link = { param($Text, $To) if ($base) { "<a href=`"$(& $esc "$base/$To")`" style=`"color:inherit`">$(& $esc $Text)</a>" } else { & $esc $Text } }
            $row = [Text.StringBuilder]::new('<tr style="border-top:1px solid #aab3b9">')
            foreach ($k in $all.Keys) {
                $i = 0; $inside = foreach ($t in $all[$k]) {
                    $i++; $style = if ($k -eq 'b' -and $i -eq 1 -and $script:ReportStatus[$l.State].Bad) { 'color:#c2452f' } elseif ($i -gt 1 -or $k -eq 'd') { $soft } else { '' }
                    $text = if ($k -eq 'a' -and $i -eq 1) { & $link $t "live?run=$([uri]::EscapeDataString($l.RunId))" } elseif ($l.Record -and $t -ceq $l.Record) { & $link $t "record/$([uri]::EscapeDataString($l.RecordId))" } else { & $esc $t }
                    "<div style=`"$style`">$text</div>"
                }
                [void]$row.Append("<td class=`"c`" style=`"width:$(@{ a = 27; b = 29; c = 24; d = 20 }[$k])%;padding:10px 14px 10px 0;vertical-align:top;word-break:break-word`">$($inside -join '')</td>")
            }
            [void]$row.Append('</tr>'); if ($out.Length + $row.Length -gt $Most) { break }
            [void]$out.Append($row); $n++
        }
        [void]$out.Append('</table>')
    }
    $notes = @($Note | Where-Object { $_ }) + $words.Notes
    [void]$out.Append("<p style=`"$soft;margin:18px 0 0`">$(@($notes | ForEach-Object { & $esc $_ }) -join '<br>')</p>")
    $page = "<!DOCTYPE html><html lang=`"en`"><head><meta charset=`"utf-8`"><title>$(& $esc $words.Title)</title><meta name=`"viewport`" content=`"width=device-width,initial-scale=1`"><meta name=`"color-scheme`" content=`"light dark`"><meta name=`"supported-color-schemes`" content=`"light dark`"><style>:root{color-scheme:light dark}@media(max-width:600px){td.c{display:block;width:auto!important;padding:2px 0!important}td.c:first-child{padding-top:12px!important}td.c:last-child{padding-bottom:12px!important}}@media print{tr{break-inside:avoid}}</style></head><body><div style=`"font:14px/1.45 'Segoe UI',Arial,sans-serif;max-width:960px;margin:0 auto;padding:12px`">$out</div></body></html>"
    [pscustomobject]@{ Text = $page; Count = $n }
}

# The widths of Helvetica, from Adobe's own table, for the signs 32 to 126. Every PDF reader has this letter, so it does not have to be in the file.
$script:PdfWidths = [int[]]@(278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278) + @(556) * 10 + @(278, 278, 584, 584, 584, 556, 1015, 667, 667, 722, 722, 667, 611, 778, 722, 278, 500, 667, 556, 833, 722, 778, 667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 278, 278, 278, 469, 556, 333,
    556, 556, 500, 556, 556, 278, 556, 556, 222, 222, 500, 222, 833, 556, 556, 556, 556, 333, 500, 278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584)

function ConvertTo-TdPdfText {
    <# Helvetica has the letters of Western Europe. Others lose their accent ("Łódź" becomes "Lódz"), and what is left becomes a question mark. Changed is true when that happened. #>
    param([string]$Text)
    [Text.Encoding]::RegisterProvider([Text.CodePagesEncodingProvider]::Instance); $set = [Text.Encoding]::GetEncoding(1252, [Text.EncoderFallback]::ReplacementFallback, [Text.DecoderFallback]::ReplacementFallback)
    $Text = Limit-TdText $Text 400; if ($Text -cmatch '\A[\x20-\x7e]*\z' -or $set.GetString($set.GetBytes($Text)) -ceq $Text) { return [pscustomobject]@{ Text = $Text; Changed = $false } }
    $out = [Text.StringBuilder]::new(); $bare = @{ [char]0x141 = 'L'; [char]0x142 = 'l'; [char]0x110 = 'D'; [char]0x111 = 'd'; [char]0x131 = 'i' }
    foreach ($r in $Text.EnumerateRunes()) {
        $c = $r.ToString(); $b = $set.GetBytes($c)
        if ($b.Length -eq 1 -and $set.GetString($b) -ceq $c) { [void]$out.Append($c); continue }
        $plain = if ($c.Length -eq 1 -and $bare[[char]$c]) { $bare[[char]$c] } else { $c.Normalize('FormD') -replace '\p{M}' }
        if ($plain -or $c -notmatch '\p{M}') { [void]$out.Append($(if ($plain -and $set.GetString($set.GetBytes($plain)) -ceq $plain) { $plain } else { '?' })) }
    }
    [pscustomobject]@{ Text = $out.ToString(); Changed = $true }
}

function Get-TdPdfWidth {
    <# How wide a text is, in thousandths of its size. A letter with an accent is as wide as the one without. #>
    param([string]$Text)
    $w = 0; foreach ($c in $Text.ToCharArray()) { $n = [int]$c; $w += if ($n -ge 32 -and $n -le 126) { $script:PdfWidths[$n - 32] } else { 556 } }; $w
}

function Split-TdPdfText {
    <# Breaks a text into lines that fit, at a space when it can. After Most lines it ends with three dots. #>
    param([string]$Text, [double]$Width, [double]$Size, [int]$Most = 2)
    $max = $Width * 1000 / $Size; $lines = [Collections.Generic.List[string]]::new(); $rest = $Text
    while ($rest) {
        if ((Get-TdPdfWidth $rest) -le $max) { $lines.Add($rest); break }
        $end = $lines.Count -eq $Most - 1; $room = if ($end) { $max - 834 } else { $max }; $w = 0; $n = 0
        foreach ($c in $rest.ToCharArray()) { $i = [int]$c; $w += if ($i -ge 32 -and $i -le 126) { $script:PdfWidths[$i - 32] } else { 556 }; if ($w -gt $room) { break }; $n++ }
        if ($end) { $lines.Add($rest.Substring(0, $n).TrimEnd() + '...'); break }
        $space = $rest.LastIndexOf(' ', [Math]::Max(0, $n - 1)); if ($space -lt $n / 2) { $space = $rest.LastIndexOfAny([char[]]'@-./', [Math]::Max(0, $n - 1)) + 1; if ($space -lt $n / 4) { $space = [Math]::Max(1, $n) } }
        $lines.Add($rest.Substring(0, $space).TrimEnd()); $rest = $rest.Substring($space).TrimStart()
    }
    , $lines.ToArray()
}

function ConvertTo-TdReportPdf {
    <# A4 on its side, as many pages as it takes. Only text and thin lines: no picture, link, script or form. #>
    param([Parameter(Mandatory)]$Report)
    $inv = [Globalization.CultureInfo]::InvariantCulture; $keys = @($Report.Columns.Key); $words = Get-TdReportWords $Report; $left = 36; $right = 806; $low = 46; $soft = '0.42 0.46 0.50'; $dark = '0.12 0.16 0.19'; $red = '0.70 0.20 0.12'
    $state = @{ Page = $null; Y = 0; Changed = $false }; $pages = [Collections.Generic.List[object]]::new()
    $clean = { param($t) $x = ConvertTo-TdPdfText $t; if ($x.Changed) { $state.Changed = $true }; $x.Text }
    $put = { param($X, $Y, $Size, $Color, $Text) [void]$state.Page.Append([string]::Format($inv, "BT {0} rg /F1 {1} Tf {2:0.##} {3:0.##} Td ({4}) Tj ET`n", $Color, $Size, $X, $Y, $Text.Replace('\', '\\').Replace('(', '\(').Replace(')', '\)'))) }
    $rule = { param($Y) [void]$state.Page.Append([string]::Format($inv, "0.78 0.81 0.83 RG 0.5 w {0} {1:0.##} m {2} {1:0.##} l S`n", $left, $Y, $right)) }
    # The columns that have anything to show share the width.
    $cols = @(
        @{ Key = 'Computer'; Name = 'Computer'; Part = 85 }, @{ Key = 'Status'; Name = $(if ('Reason' -in $keys) { 'Status and reason' } else { 'Status' }); Part = 165 }; if ('Person' -in $keys) { @{ Key = 'Person'; Name = 'Person'; Part = 130 } }
        @{ Key = 'Time'; Name = 'Time'; Part = 115 }; if (@($keys | Where-Object { $_ -in 'Model', 'Windows', 'GroupTag' }).Count) { @{ Key = 'Device'; Name = 'Device'; Part = 125 } }; if ('Answer' -in $keys) { @{ Key = 'Policy'; Name = 'Policy'; Part = 180 } }
    )
    $sum = ($cols | ForEach-Object { $_.Part } | Measure-Object -Sum).Sum; $x = $left; foreach ($c in $cols) { $c.X = $x; $c.Width = ($right - $left) * $c.Part / $sum - 10; $x += ($right - $left) * $c.Part / $sum }
    $new = { $state.Page = [Text.StringBuilder]::new(); $pages.Add($state.Page); $state.Y = 560 }
    $head = { foreach ($c in $cols) { & $put $c.X $state.Y 8 $soft $c.Name }; $state.Y -= 6; & $rule $state.Y; $state.Y -= 12 }
    & $new; & $put $left ($state.Y - 8) 16 $dark (& $clean $words.Title); $state.Y -= 30
    foreach ($t in $words.Top) { foreach ($s in (Split-TdPdfText (& $clean $t) ($right - $left) 10 3)) { & $put $left $state.Y 10 $dark $s; $state.Y -= 14 } }
    $state.Y -= 14; if ($Report.Lines.Count) { & $head }
    foreach ($l in $Report.Lines) {
        $cells = Get-TdReportCell $l $keys; $tall = 0
        $drawn = @(foreach ($c in $cols) {
            $n = 0; $i = 0
            foreach ($t in $cells[$c.Key]) { $i++; foreach ($s in (Split-TdPdfText (& $clean $t) $c.Width 8 $(if ($c.Key -eq 'Status') { 3 } else { 2 }))) { , @($c.X, $n, $(if ($i -gt 1 -or $c.Key -eq 'Time') { $soft } elseif ($c.Key -eq 'Status' -and $script:ReportStatus[$l.State].Bad) { $red } else { $dark }), $s); $n++ } }
            $tall = [Math]::Max($tall, $n)
        })
        if ($state.Y - 10 * $tall -lt $low) { & $new; & $head }
        foreach ($d in $drawn) { & $put $d[0] ($state.Y - 10 * $d[1]) 8 $d[2] $d[3] }
        $state.Y -= 10 * $tall - 2; & $rule $state.Y; $state.Y -= 12
    }
    $notes = @($words.Notes) + @(if ($state.Changed) { 'Some letters cannot be shown in this PDF and were simplified. CSV, Excel and HTML have them all.' })
    if ($state.Y - 11 * $notes.Count -lt $low - 8) { & $new }; $state.Y -= 4; foreach ($t in $notes) { & $put $left $state.Y 8 $soft (& $clean $t); $state.Y -= 11 }
    for ($i = 0; $i -lt $pages.Count; $i++) { $state.Page = $pages[$i]; $t = "$($i + 1) of $($pages.Count)"; & $put ($right - (Get-TdPdfWidth $t) * 8 / 1000) 28 8 $soft $t }

    # A PDF is a list of numbered objects, and a table at the end that says at which byte each one starts.
    $set = [Text.Encoding]::GetEncoding(1252); $file = [IO.MemoryStream]::new(); $at = [Collections.Generic.List[long]]::new(); $write = { param([string]$s) $file.Write($set.GetBytes($s)) }
    $object = { param([string]$s) $at.Add($file.Position); & $write "$($at.Count) 0 obj`n$s`nendobj`n" }
    & $write "%PDF-1.4`n%$([char]0xE2)$([char]0xE3)$([char]0xCF)$([char]0xD3)`n"
    & $object '<< /Type /Catalog /Pages 2 0 R /Lang (en) >>'; & $object "<< /Type /Pages /Count $($pages.Count) /Kids [$(@(for ($i = 0; $i -lt $pages.Count; $i++) { "$(5 + 2 * $i) 0 R" }) -join ' ')] >>"
    & $object '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>'; & $object "<< /Title ($((& $clean $words.Title).Replace('\', '\\').Replace('(', '\(').Replace(')', '\)'))) /Producer (Touchdown) /CreationDate (D:$(([DateTimeOffset]$Report.MadeUtc).UtcDateTime.ToString('yyyyMMddHHmmss'))Z) >>"
    foreach ($p in $pages) {
        $box = [IO.MemoryStream]::new(); $z = [IO.Compression.ZLibStream]::new($box, [IO.Compression.CompressionLevel]::Optimal, $true); try { $z.Write($set.GetBytes($p.ToString())) } finally { $z.Dispose() }
        & $object "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 842 595] /Resources << /Font << /F1 3 0 R >> >> /Contents $($at.Count + 2) 0 R >>"
        $at.Add($file.Position); & $write "$($at.Count) 0 obj`n<< /Length $($box.Length) /Filter /FlateDecode >>`nstream`n"; $file.Write($box.ToArray()); & $write "`nendstream`nendobj`n"
    }
    $table = $file.Position; & $write "xref`n0 $($at.Count + 1)`n0000000000 65535 f `n"; foreach ($a in $at) { & $write ('{0:0000000000} 00000 n ' -f $a + "`n") }
    & $write "trailer`n<< /Size $($at.Count + 1) /Root 1 0 R /Info 4 0 R >>`nstartxref`n$table`n%%EOF`n"
    , $file.ToArray()
}

# ---------------------------------------------------------------- the file the admin picked
function ConvertTo-TdReportFile {
    <# Name, type and bytes of one file. The name has the days in it and nothing else. #>
    param([Parameter(Mandatory)]$Report, [Parameter(Mandatory)][ValidateSet('csv', 'xlsx', 'pdf', 'html')][string]$Format)
    $bytes = switch ($Format) { 'csv' { ConvertTo-TdReportSheetCsv $Report } 'xlsx' { ConvertTo-TdReportExcel $Report } 'pdf' { ConvertTo-TdReportPdf $Report } 'html' { , [Text.Encoding]::UTF8.GetBytes((ConvertTo-TdReportHtml $Report).Text) } }
    $days = $Report.To.ToString('yyyy-MM-dd'); if ($Report.From -ne $Report.To) { $days = "$($Report.From.ToString('yyyy-MM-dd'))-to-$days" }
    [pscustomobject]@{ Name = "touchdown-$days.$Format"; Type = $script:ReportFormats[$Format].Type; Bytes = [byte[]]$bytes }
}
