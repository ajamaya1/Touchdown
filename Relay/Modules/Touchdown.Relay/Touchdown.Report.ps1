<#
  Touchdown.Report.ps1
  The report by email: every setup of the day before, of the last 7 days, or of the last month. Loaded by Touchdown.Relay.psm1. Touchdown.ReportFile.ps1 makes the report itself.

  1. Start-TdDailyReport   a timer asks every 15 minutes which places are due, and queues one message for each
  2. Send-TdDailyReport    reads the runs, claims the day, and sends one email through the same mailbox as the alerts
  3. ConvertTo-TdReportMail the words, with the file the admin picked
     ConvertTo-TdDailyMail  the daily summary from before, for a place that was never saved with the new choices

  An email place gets it when "daily" is in its types. One small row for each place in the Runs table (PartitionKey relay) remembers the last day that was covered.
  "report" on the place says when it comes and how. A weekly report is the same thing, only that it covers the 7 days up to its day. A monthly one comes on the 1st and covers the whole month before.
  Each place has its own row, so a company can have as many schedules as it has email places.
  The day is claimed before the email leaves. When nobody can tell whether an email left, it is not sent again: missing one is better than two.
#>
$script:ReportCatchUpDays = 7                 # after a longer stop than this, start again with the newest day
$script:ReportCatchUpWeeks = 3                # the same for a weekly report. Setups are kept 30 days, so an older week would have holes
$script:MaxReportFile     = 2500000           # Graph takes 4 MB for the whole email, and the encoding adds a third
$script:ReportTries       = 24                # the queue tries 8 times, and the timer brings a day back up to two more times. That is a little over 2 hours
$script:ReportLogSeconds  = 180               # how long to look in the logs for apps that failed. After that the rows go without
$script:MaxReportHtml     = 90000             # some mail programs cut off an email over about 100 KB
$script:MaxReportCsv      = 2000000           # Graph takes 4 MB for the whole email, and the encoding adds a third

# ---------------------------------------------------------------- the clock
function Get-TdReportZone {
    <# The time zone messages use. A typing mistake gives UTC, the same as Get-TdLocalTime, which also warns about it. #>
    $tz = $null; if ([TimeZoneInfo]::TryFindSystemTimeZoneById((Get-TdSetting TOUCHDOWN_TIMEZONE 'UTC'), [ref]$tz)) { $tz } else { [TimeZoneInfo]::Utc }
}

function Get-TdReportHour {
    $text = Get-TdSetting TOUCHDOWN_REPORT_HOUR '7'; $n = 0
    if ([int]::TryParse($text, [ref]$n) -and $n -ge 0 -and $n -le 23) { return $n }
    Write-Warning "TOUCHDOWN_REPORT_HOUR is '$text'. It should be a number from 0 to 23. Using 7."
    7
}

function ConvertTo-TdDayStart {
    <# The moment a local day begins, in UTC. A day can have 23 or 25 hours, and in some places the clock skips or repeats midnight. #>
    param([Parameter(Mandatory)][DateTime]$Day, [Parameter(Mandatory)][TimeZoneInfo]$Zone)
    $t = [DateTime]::SpecifyKind($Day.Date, 'Unspecified')
    while ($Zone.IsInvalidTime($t)) { $t = $t.AddMinutes(15) }
    $off = if ($Zone.IsAmbiguousTime($t)) { ($Zone.GetAmbiguousTimeOffsets($t) | Measure-Object -Maximum).Maximum } else { $Zone.GetUtcOffset($t) }
    $t.Subtract($off).ToString('yyyy-MM-ddTHH:mm:ssZ')
}

function ConvertFrom-TdDay {
    <# 2026-12-27 as a date, or $null. #>
    param($Text)
    $d = [DateTime]::MinValue
    if ([DateTime]::TryParseExact([string]$Text, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$d)) { $d }
}

# ---------------------------------------------------------------- what a place wants
function Get-TdReportPlan {
    <# When a place gets its report, and how. Old: nobody chose anything yet, so it is the daily summary from before. #>
    param($Hook)
    $r = Get-TdProp $Hook 'report'
    if ($null -eq $r) { return [pscustomobject]@{ Every = 'day'; Day = 1; Hour = Get-TdReportHour; Format = 'html'; LeaveOut = @(); Old = $true } }
    [pscustomobject]@{ Every = [string]$r['every']; Day = [int]$r['day']; Hour = [int]$r['hour']; Format = [string]$r['format']; LeaveOut = @($r['leaveOut']); Old = $false }
}

function Get-TdReportPeriod {
    <# The days of a report. To: its last day. Without To, for somebody who asks now: yesterday, or the last 7 or 30 days with today. #>
    param([Parameter(Mandatory)][string]$Every, $To, [Parameter(Mandatory)][DateTimeOffset]$Now)
    if (-not $To) { $To = [TimeZoneInfo]::ConvertTime($Now, (Get-TdReportZone)).Date; if ($Every -eq 'month') { return [pscustomobject]@{ From = $To.AddDays(-29); To = $To } }; if ($Every -ne 'week') { $To = $To.AddDays(-1) } }
    [pscustomobject]@{ From = $(switch ($Every) { 'week' { $To.AddDays(-6) } 'month' { $To.AddDays(1 - $To.Day) } default { $To } }); To = $To }
}

function Get-TdReportDue {
    <# The last day that the newest report covers, on the clock of the company. Before: the last day of the one before that. Fresh: it came due less than an hour ago. #>
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][DateTimeOffset]$Now)
    $local = [TimeZoneInfo]::ConvertTime($Now, (Get-TdReportZone)).DateTime; $late = $local.TimeOfDay.TotalMinutes - 60 * $Plan.Hour
    if ($Plan.Every -eq 'month') {
        $first = $local.Date.AddDays(1 - $local.Day); if ($local.Day -eq 1 -and $late -lt 0) { $first = $first.AddMonths(-1) }
        return [pscustomobject]@{ Day = $first.AddDays(-1); Before = $first.AddMonths(-1).AddDays(-1); Fresh = $local.Day -eq 1 -and $late -ge 0 -and $late -lt 60 }
    }
    $back = if ($Plan.Every -eq 'week') { ([int]$local.DayOfWeek - $Plan.Day + 7) % 7 } else { 0 }
    if ($late -lt 0 -and -not $back) { $back = if ($Plan.Every -eq 'week') { 7 } else { 1 } }
    $day = $local.Date.AddDays(-1 - $back)
    [pscustomobject]@{ Day = $day; Before = $day.AddDays($(if ($Plan.Every -eq 'week') { -7 } else { -1 })); Fresh = -not $back -and $late -lt 60 }
}

# ---------------------------------------------------------------- which day is due
function Get-TdReportMark {
    <# Name is what a queued message calls the place. Under a fingerprint, because a name typed by hand can have signs a table refuses.
       OldName: when a place got an id that is not its old name, its last day is still under that name. Without an ETag, because the next mark is a new row. #>
    param([Parameter(Mandatory)][string]$Name, [string]$OldName)
    $read = { param($n) Get-TdRun 'relay' "daily-$((Get-TdSha256 $n).Substring(0, 24))" }
    $mark = & $read $Name; if ($mark -or -not $OldName -or $OldName -ceq $Name) { return $mark }
    $mark = & $read $OldName; if ($mark) { $mark | Select-Object * -ExcludeProperty ETag }
}

function Save-TdReportMark {
    <# Only when nobody else saved it since it was read. Returns the new ETag. It has no LastSeenUtc, so the live view and the clean-up leave it alone. #>
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][DateTime]$Day, [Parameter(Mandatory)][string]$State, [int]$Tries, [string]$ETag, [Parameter(Mandatory)][DateTimeOffset]$Now, [string]$Every = 'day')
    Save-TdRun ([pscustomobject]@{ PartitionKey = 'relay'; RowKey = "daily-$((Get-TdSha256 $Name).Substring(0, 24))"; Place = $Name; Day = $Day.ToString('yyyy-MM-dd'); State = $State; Tries = $Tries; Every = $Every; UpdatedUtc = $Now.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ') }) -ETag $ETag -New:(-not $ETag)
}

function Set-TdReportOff {
    <# This place does not want the daily summary now. Remembered, so that the days until it is switched on again are not sent then. A place that never had one has no mark. #>
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][DateTimeOffset]$Now, [string]$OldName)
    $mark = Get-TdReportMark $Name $OldName; $last = ConvertFrom-TdDay (Get-TdProp $mark 'Day')
    if (-not $last -or $mark.State -eq 'off') { return }
    if ($mark.State -eq 'waiting') { $last = $last.AddDays(-1) }          # this one never left
    [void](Save-TdReportMark -Name $Name -Day $last -State off -ETag ([string](Get-TdProp $mark 'ETag')) -Now $Now -Every $(if (Get-TdProp $mark 'Every') { $mark.Every } else { 'day' }))
}

function Get-TdReportDay {
    <# The last day of the report to queue for one place now, or nothing. A new place starts with the next one. One that was missed comes first. #>
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][DateTimeOffset]$Now, [string]$OldName, $Plan = (Get-TdReportPlan))
    $d = Get-TdReportDue $Plan $Now; $due = $d.Day; $week = $Plan.Every -eq 'week'; $month = $Plan.Every -eq 'month'; $step = if ($week) { 7 } else { 1 }; $say = @{ Name = $Name; Now = $Now; Every = $Plan.Every }
    $first = if ($d.Fresh) { $d.Before } else { $due }          # added just before the hour: the first one is this one
    $reach = if ($week) { 7 * [Math]::Max(0, [Math]::Min($script:ReportCatchUpWeeks, [Math]::Floor((Get-TdRunDays) / 7) - 1)) } else { $script:ReportCatchUpDays }
    $mark = Get-TdReportMark $Name $OldName; $last = ConvertFrom-TdDay (Get-TdProp $mark 'Day'); $tag = [string](Get-TdProp $mark 'ETag')
    $was = [string](Get-TdProp $mark 'Every'); if (-not $was) { $was = 'day' }
    if ($last -and ($mark.State -eq 'off' -or $was -ne $Plan.Every)) {
        # Switched on again, or to another rhythm: only the last day, and not when it was already sent. A week waits for its own day, and a month for the 1st.
        if ($mark.State -eq 'waiting') { $last = $last.AddDays(-1) }
        $low = if ($week -or $month) { $first } else { $due.AddDays(-1) }; if ($last -lt $low) { $last = $low }
        [void](Save-TdReportMark @say -Day $last -State new -ETag $tag)
    }
    elseif (-not $last -or (-not $month -and $last -lt $due.AddDays(-$reach))) {
        $last = $first; [void](Save-TdReportMark @say -Day $last -State new -ETag $tag)
    }
    elseif ($mark.State -in 'waiting', 'sending') {
        if (($Now - [DateTimeOffset](ConvertTo-TdUtc $mark.UpdatedUtc)).TotalMinutes -lt 30) { return }      # still being tried
        if ($mark.State -eq 'waiting' -and [int]$mark.Tries -lt $script:ReportTries) { return $last }
        $why = if ($mark.State -eq 'sending') { 'The relay stopped while sending it, so it may or may not have arrived.' } else { 'It failed too many times.' }
        [void](Save-TdReportMark @say -Day $last -State $(if ($mark.State -eq 'sending') { 'unsure' } else { 'failed' }) -ETag $tag)
        Write-Error -ErrorAction Continue "The daily summary of $($last.ToString('yyyy-MM-dd')) for '$Name' will not be tried again. $why Send-TouchdownReport.ps1 can send it."
    }
    # The oldest one that was missed. Counted back from the newest, so it also fits after another weekday was chosen.
    # Of months only the newest, because the setups of an older one are gone.
    if ($last -lt $due) { if ($month) { return $due }; $due.AddDays(-$step * [Math]::Floor((($due - $last).Days - 1) / $step)) }
}

function Start-TdDailyReport {
    <# Queues what is due and says how many. Queuing the same day twice does no harm: Send-TdDailyReport claims it first. #>
    param([DateTimeOffset]$Now = [DateTimeOffset]::UtcNow)
    $n = 0; $mail = @(Get-TdWebhook | Where-Object kind -eq 'email'); try { Save-TdMailIdentity } catch { Write-Warning "The relay could not note who it is: $($_.Exception.Message)" }
    foreach ($p in $mail) {
        try {
            if (-not (Test-TdHookWants $p 'daily')) { Set-TdReportOff -Name (Get-TdPlaceKey $p) -OldName $p.name -Now $Now; continue }
            $plan = Get-TdReportPlan $p; $day = Get-TdReportDay -Name (Get-TdPlaceKey $p) -OldName $p.name -Now $Now -Plan $plan
            if ($day) { Add-TdQueueMessage -Queue touchdown-notify -Message (New-TdPlaceMessage $p @{ Type = 'daily'; Day = $day.ToString('yyyy-MM-dd'); Every = $plan.Every }); $n++ }
        }
        catch [Data.DBConcurrencyException] { Write-Host "Another copy of the relay is busy with the daily summary for '$($p.name)'." }
        catch { Write-Error -ErrorAction Continue "The daily summary for '$($p.name)' could not be queued: $($_.Exception.Message)" }
    }
    $n
}

function Save-TdMailIdentity {
    <# Writes down who the relay is in Entra: the three numbers in its own sign-in. The Configurator shows them in the line for Exchange. They are no secret. Saved only when they changed. #>
    $part = (Get-TdToken 'https://graph.microsoft.com').Split('.'); if ($part.Count -ne 3) { return }
    $text = $part[1].Replace('-', '+').Replace('_', '/'); $who = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($text.PadRight($text.Length + (4 - $text.Length % 4) % 4, '='))) | ConvertFrom-Json
    $new = [pscustomobject]@{ PartitionKey = 'relay'; RowKey = 'mail'; AppId = [string](Get-TdProp $who 'appid'); ObjectId = [string](Get-TdProp $who 'oid'); TenantId = [string](Get-TdProp $who 'tid') }
    $id = [guid]::Empty; foreach ($v in $new.AppId, $new.ObjectId, $new.TenantId) { if (-not [guid]::TryParse($v, [ref]$id)) { return } }
    $was = Get-TdRun 'relay' 'mail'; if ($was -and "$($was.AppId) $($was.ObjectId) $($was.TenantId)" -ceq "$($new.AppId) $($new.ObjectId) $($new.TenantId)") { return }
    [void](Save-TdRun $new -ETag ([string](Get-TdProp $was 'ETag')) -New:(-not $was))
}

function Get-TdMailIdentity {
    <# The same three numbers for the page, or nothing when the relay did not write them yet. #>
    try { $r = Get-TdRun 'relay' 'mail' } catch { return }
    if ($r) { [ordered]@{ appId = [string](Get-TdProp $r 'AppId'); objectId = [string](Get-TdProp $r 'ObjectId'); tenantId = [string](Get-TdProp $r 'TenantId') } }
}

# ---------------------------------------------------------------- the runs of one day
function Join-TdChangeTime {
    <# When a run changed: the last time of each local day, for the last 31 days it did. Now is a new change. #>
    param([string]$Times, [string]$NowUtc)
    $zone = Get-TdReportZone; $day = { param($t) [TimeZoneInfo]::ConvertTime([DateTimeOffset]$t, $zone).Date }
    $all = @($Times -split ',' | ForEach-Object { ConvertTo-TdUtc $_ } | Where-Object { $_ })
    if ($NowUtc) { $today = & $day $NowUtc; $all = @($all | Where-Object { (& $day $_) -ne $today }) + $NowUtc }
    @($all | Select-Object -Last 31) -join ','
}

function Test-TdReportRun {
    <# True when something happened in this time: heard from for the first time, a new state, finished, or the policy was answered.
       FirstSeenUtc, ChangedUtc and ChangeTimes are the relay's own times, so a wrong clock, or news that came a day late, cannot hide a run. Runs from before those marks only have the computer's times. #>
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][string]$FromUtc, [Parameter(Mandatory)][string]$ToUtc)
    $id = [guid]::Empty; if (-not [guid]::TryParse([string](Get-TdProp $Run 'RowKey'), [ref]$id)) { return $false }
    $first = ConvertTo-TdUtc (Get-TdProp $Run 'FirstSeenUtc'); if (-not $first) { $first = ConvertTo-TdUtc (Get-TdProp $Run 'StartedUtc') }
    foreach ($t in @($first) + @([string](Get-TdProp $Run 'ChangeTimes') -split ',' | ForEach-Object { ConvertTo-TdUtc $_ }) + @('ChangedUtc', 'FinishedUtc', 'AcceptedUtc', 'DeclinedUtc' | ForEach-Object { ConvertTo-TdUtc (Get-TdProp $Run $_) })) { if ($t -and $t -ge $FromUtc -and $t -lt $ToUtc) { return $true } }
    $false
}

function Get-TdReportRun {
    <# The runs of one day, without their logs. Reads every page. #>
    param([Parameter(Mandatory)][string]$FromUtc, [Parameter(Mandatory)][string]$ToUtc)
    $base = "https://$(Get-TdSetting TOUCHDOWN_STORAGE).table.core.windows.net/Runs()?`$filter=" + [uri]::EscapeDataString("LastSeenUtc ge '$FromUtc'") + '&$select=PartitionKey,RowKey,DeviceName,Serial,User,OsBuild,State,StartedUtc,FinishedUtc,LastSeenUtc,FirstSeenUtc,ChangedUtc,ChangeTimes,AwayMinutes,PreJson,DoneSeq,Finish,ChecksJson,AcceptedUtc,DeclinedUtc,Decision,RecordId,PolicyName,AboutJson,GroupTag,SetupUtc,BeganUtc,EndedUtc,StatsJson,Provisioned,ProvisionedUtc,ContinuedSeq,DeclineCount,Account,QuietOnPurpose'
    $next = ''
    do {
        $h = @{}; $page = Invoke-RestMethod -Uri ($base + $next) -Headers (Get-TdStorageHeader) -ResponseHeadersVariable h -TimeoutSec 20
        foreach ($r in $page.value) { if (Test-TdReportRun $r $FromUtc $ToUtc) { $r } }
        $next = ''
        if ($h['x-ms-continuation-NextPartitionKey']) {
            $next = '&NextPartitionKey=' + [uri]::EscapeDataString($h['x-ms-continuation-NextPartitionKey'][0])
            if ($h['x-ms-continuation-NextRowKey']) { $next += '&NextRowKey=' + [uri]::EscapeDataString($h['x-ms-continuation-NextRowKey'][0]) }
        }
    } while ($next)
}

function Get-TdReportFailure {
    <# The apps that failed and why, from the log of one run. #>
    param([Parameter(Mandatory)]$Run)
    $full = Get-TdRun $Run.PartitionKey $Run.RowKey; if (-not $full) { return }
    $full = $full | ConvertTo-Json -Depth 4 | ConvertFrom-Json -DateKind String          # times as text, the same as in a queued message
    foreach ($f in @(Get-TdOpenProblem (New-TdMessageInfo -Run $full -Type daily))) {          # the same apps an alert would name
        $help = if ($f.code) { $script:ErrorHelp[[string]$f.code] }
        "$(Limit-TdText $f.item 60): $(if ($help) { "$($help[0]) ($($f.code))" } else { Limit-TdText $f.text 200 })"
    }
}

function Get-TdReportGroup {
    <# finished, attention or going, with the same rules as the live view. Everything can be done and the policy declined: that still needs somebody. #>
    param([Parameter(Mandatory)]$Run)
    $state = [string](Get-TdProp $Run 'State')
    if (Test-TdRunDone $Run) { 'finished' } elseif ($state -in 'failed', 'overdue' -or ($state -eq 'setup' -and (Read-TdPre $Run).failed) -or ($state -eq 'completed' -and (Get-TdProp $Run 'Decision') -eq 'declined')) { 'attention' } else { 'going' }
}

function ConvertTo-TdReportRow {
    <# What the email says about one run. Details $false: no serial, group tag, model, Windows version or app errors. Why somebody declined is never in it: that is private, and only in the record. #>
    param([Parameter(Mandatory)]$Run, [bool]$Details = $true, [string[]]$Failure)
    $utc = { param($n) [string](ConvertTo-TdUtc (Get-TdProp $Run $n)) }
    $aj = [string](Get-TdProp $Run 'AboutJson'); $a = if ($aj) { $aj | ConvertFrom-Json -DateKind String }
    $cj = [string](Get-TdProp $Run 'ChecksJson'); $checks = @(if ($cj) { $cj | ConvertFrom-Json -DateKind String })
    $state = [string](Get-TdProp $Run 'State'); $group = Get-TdReportGroup $Run; $rough = $group -eq 'finished' -and (Get-TdProp $Run 'Finish') -eq 'problems'          # the same word as in the alert
    $result = switch ($state) { 'completed' { switch ($group) { 'finished' { if ($rough) { $script:TroubleName } else { $script:TypeNames.completed } } 'attention' { $script:TypeNames.declined } default { if (Test-TdHasPolicy) { 'Waiting for the policy' } else { 'Window not closed yet' } } } } 'failed' { $script:TypeNames.failed } 'overdue' { $script:TypeNames.overdue } 'setup' { if ($group -eq 'attention') { $script:PreFailedName } else { 'Waiting for someone to sign in' } } 'paused' { 'In progress, window closed' } default { 'In progress' } }
    $answer = [string](Get-TdProp $Run 'Decision'); if (-not $answer -and (Get-TdProp $Run 'AcceptedUtc')) { $answer = 'accepted' }      # runs from before declining
    $id = [string](Get-TdProp $Run 'RecordId'); $path = Get-TdRecordPath $id; $user = [string](Get-TdProp $Run 'User'); if (-not $user) { $user = [string](Get-TdProp $a 'email') }
    $build = [string](Get-TdProp $a 'build'); if (-not $build) { $build = [string](Get-TdProp $Run 'OsBuild') }
    $start = & $utc 'StartedUtc'; $end = & $utc 'FinishedUtc'
    [pscustomobject][ordered]@{
        RunId = [string]$Run.RowKey; Group = $group; Result = $result
        Person = $(if ($user) { $user } else { 'Nobody signed in yet' }); Computer = [string](Get-TdProp $Run 'DeviceName')
        Serial = [string]$(if ($Details) { [string](Get-TdProp $Run 'Serial') }); GroupTag = [string]$(if ($Details) { Get-TdMessageTag $Run $a }); Model = [string]$(if ($Details) { Get-TdModelName (Get-TdProp $a 'manufacturer') (Get-TdProp $a 'model') })
        Windows = [string]$(if ($Details) { (@([string](Get-TdProp $a 'windows'), $(if ($build) { "build $build" })) | Where-Object { $_ }) -join ', ' })
        StartedUtc = $start; FinishedUtc = $end; Took = (Get-TdSpan $start $end ([int](Get-TdProp $Run 'AwayMinutes'))); LastSeenUtc = (& $utc 'LastSeenUtc')
        Open = [string]$(if ($group -ne 'finished' -or $rough) { @($checks | Where-Object { ($rough -or $_.required) -and $_.status -ne 'ok' } | ForEach-Object { $_.name }) -join ', ' })
        Answer = $answer; AnsweredUtc = [string]$(if ($answer) { & $utc $(if ($answer -eq 'accepted') { 'AcceptedUtc' } else { 'DeclinedUtc' }) }); Policy = [string](Get-TdProp $Run 'PolicyName')
        RecordId = $id; RecordFile = [string]$(if ($path) { "$script:RecordContainer/$path.html" }); Failed = @($Failure | Where-Object { $_ })
    }
}

function New-TdDailyReport {
    <# Every run of one local day, the ones that need somebody first. One odd run must not cost the others their place. #>
    param([Parameter(Mandatory)][DateTime]$Day, [bool]$Details = $true, [Parameter(Mandatory)][DateTimeOffset]$Now)
    $zone = Get-TdReportZone; $from = ConvertTo-TdDayStart $Day $zone; $to = ConvertTo-TdDayStart $Day.AddDays(1) $zone
    $rank = @{ attention = 0; going = 1; finished = 2 }; $end = [DateTime]::UtcNow.AddSeconds($script:ReportLogSeconds); $skipped = 0
    $rows = @(foreach ($r in @(Get-TdReportRun $from $to | Sort-Object { $rank[(Get-TdReportGroup $_)] }, { ConvertTo-TdUtc $_.StartedUtc })) {
        $why = @()
        if ($Details) {
            if ([DateTime]::UtcNow -gt $end) { $skipped++ }
            else { try { $why = @(Get-TdReportFailure $r) } catch { $skipped++; Write-Warning "The log of run $($r.RowKey) could not be read for the daily summary: $($_.Exception.Message)" } }
        }
        try { ConvertTo-TdReportRow -Run $r -Details $Details -Failure $why }
        catch { Write-Warning "Run $($r.RowKey) could not be read well for the daily summary: $($_.Exception.Message)"; ConvertTo-TdReportRow -Run ($r | Select-Object * -ExcludeProperty AboutJson, ChecksJson) -Details $Details -Failure $why }
    })
    [pscustomobject]@{ Day = $Day; Rows = $rows; Details = $Details; MadeUtc = $Now.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ'); LogsSkipped = $skipped; Partly = $to -gt $Now.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ') }
}

# ---------------------------------------------------------------- the email
function Get-TdReportTotal {
    <# The counts in one line. They count the rows in the email, so anyone can check them. #>
    param([object[]]$Row)
    $n = { param($Name, $Value) @($Row | Where-Object { $_ -and $_.$Name -eq $Value }).Count }; $all = @($Row | Where-Object { $_ }).Count; $bad = & $n Group attention
    [pscustomobject]@{
        All = $all; Attention = $bad; Setups = "$all $(if ($all -eq 1) { 'setup' } else { 'setups' })"; Needs = "$bad $(if ($bad -eq 1) { 'needs' } else { 'need' }) attention"
        States = "$(& $n Group finished) finished, $(& $n Group going) in progress"; Policy = "$(& $n Answer accepted) accepted, $(& $n Answer declined) declined"
    }
}

function ConvertTo-TdCsvCell {
    <# One cell for Excel. The text can come from a computer, and Excel would run what looks like a formula. So = + - @ gets a ' in front at the start,
       and also after a semicolon, a tab or a new line: in many countries Excel splits there. The full-width signs count too, because Excel can take them for the normal ones. The pages have the same rule (csv in LiveView\Shared\td.js), and Tests\csv-cells.json checks both. #>
    param($Value)
    $s = [regex]::Replace([string]$Value, '([;\t\r\n][\s"]*)(?=[=+\-@\uff1d\uff0b\uff0d\uff20])', "`$1'"); if ($s -match '\A\s*[=+\-@\uff1d\uff0b\uff0d\uff20\t\r]') { $s = "'$s" }
    '"' + $s.Replace('"', '""') + '"'
}

function ConvertTo-TdReportCsv {
    <# The rows for Excel, see ConvertTo-TdCsvCell. Returns the text and how many rows fit. #>
    param([Parameter(Mandatory)]$Report)
    $cell = { param($v) ConvertTo-TdCsvCell $v }; $time = { param($t) Get-TdLocalTime $t 'yyyy-MM-dd HH:mm' }
    $cols = @('Person', 'Computer') + @(if ($Report.Details) { 'Serial number', 'Model', 'Windows' }) + @('Started', 'Finished', 'Duration', 'Result', 'Still open', 'Policy', 'Policy answer', 'Answered', 'Record', 'Record file') + @(if ($Report.Details) { 'Apps that failed', 'Group tag' })          # a new column goes last, so the others keep their place
    $out = [Text.StringBuilder]::new((@($cols | ForEach-Object { & $cell $_ }) -join ',') + "`r`n"); $size = $out.Length; $n = 0
    foreach ($r in $Report.Rows) {
        $v = @($r.Person, $r.Computer) + @(if ($Report.Details) { $r.Serial, $r.Model, $r.Windows }) + @((& $time $r.StartedUtc), (& $time $r.FinishedUtc), $r.Took, $r.Result, $r.Open, $r.Policy, $r.Answer, (& $time $r.AnsweredUtc), $r.RecordId, $r.RecordFile) + @(if ($Report.Details) { ($r.Failed -join '; '), $r.GroupTag })
        $line = (@($v | ForEach-Object { & $cell $_ }) -join ',') + "`r`n"; $size += [Text.Encoding]::UTF8.GetByteCount($line)
        if ($size -gt $script:MaxReportCsv) { break }
        [void]$out.Append($line); $n++
    }
    [pscustomobject]@{ Text = $out.ToString(); Count = $n }
}

function ConvertTo-TdDailyMail {
    <# What Microsoft Graph wants for one email. No fixed text or background colors, so it reads well in dark mode, and one column, so it fits a phone. #>
    param([Parameter(Mandatory)]$Report, [Parameter(Mandatory)][string[]]$To, [string]$Note)
    $esc = { param($t) [Net.WebUtility]::HtmlEncode([string]$t) }; $en = [Globalization.CultureInfo]::InvariantCulture; $short = { param($t) Get-TdLocalTime $t 'MMM d, h:mm tt' }
    $sum = Get-TdReportTotal $Report.Rows; $csv = ConvertTo-TdReportCsv $Report; $base = (Get-TdSetting TOUCHDOWN_LIVE_URL '').TrimEnd('/')
    $top = "<p style=`"font-size:20px;font-weight:600;margin:0 0 4px`">Touchdown: $(& $esc $Report.Day.ToString('dddd, MMMM d, yyyy', $en))</p>"
    if ($sum.All) { $top += "<p style=`"margin:0;font-weight:600`">$($sum.Setups): $($sum.States), $($sum.Needs)</p><p style=`"margin:0 0 8px`">Policy: $($sum.Policy)</p>" }
    else { $top += "<p style=`"margin:0 0 8px`">All quiet. No setups$(if ($Report.Partly) { ' so far' }) on this day.</p>" }
    $html = [Text.StringBuilder]::new($top); $shown = 0
    foreach ($r in $Report.Rows) {
        $facts = [ordered]@{}
        Add-TdRow $facts 'Computer' $r.Computer; Add-TdRow $facts 'Serial number' $r.Serial; Add-TdRow $facts 'Group tag' $r.GroupTag; Add-TdRow $facts 'Model' $r.Model; Add-TdRow $facts 'Windows' $r.Windows
        Add-TdRow $facts 'Started' (& $short $r.StartedUtc); Add-TdRow $facts $(if ($r.Result -in 'Policy declined', 'Waiting for the policy', 'Window not closed yet') { 'Apps finished' } else { 'Finished' }) (& $short $r.FinishedUtc); Add-TdRow $facts 'Duration' $r.Took
        if ($r.Group -ne 'finished') { Add-TdRow $facts 'Last heard from' (& $short $r.LastSeenUtc) }
        Add-TdRow $facts 'Still open' $r.Open
        if ($r.Answer) { Add-TdRow $facts $(if ($r.Policy) { $r.Policy } else { 'Policy' }) "$(if ($r.Answer -eq 'accepted') { 'Accepted' } else { 'Declined' }), $(& $short $r.AnsweredUtc)"; Add-TdRow $facts 'Record' $r.RecordId; Add-TdRow $facts 'Record file' $r.RecordFile }
        $lines = @($facts.GetEnumerator() | ForEach-Object { "<tr><td style=`"width:34%;padding:3px 12px 3px 0;font-weight:600;vertical-align:top`">$(& $esc $_.Key)</td><td style=`"padding:3px 0;vertical-align:top;word-break:break-word`">$(& $esc $_.Value)</td></tr>" })
        if ($r.Failed.Count) { $lines += "<tr><td style=`"width:34%;padding:3px 12px 3px 0;font-weight:600;vertical-align:top`">Apps that failed</td><td style=`"padding:3px 0;vertical-align:top;word-break:break-word`">$(@($r.Failed | ForEach-Object { & $esc $_ }) -join '<br>')</td></tr>" }
        $links = @(if ($base) {
            if ($Report.Details) { "<a href=`"$(& $esc "$base/live?run=$([uri]::EscapeDataString($r.RunId))")`">Live</a>" }
            if ($r.RecordFile) { "<a href=`"$(& $esc "$base/record/$([uri]::EscapeDataString($r.RecordId))")`">Record</a>" }
        })
        $foot = if ($links) { "<p style=`"margin:6px 0 0;font-size:14px`">$($links -join ' &nbsp; ')</p>" }
        $block = "<div style=`"margin:0 0 14px;padding:12px 0 0;border-top:1px solid #8a99a3`"><p style=`"font-size:16px;font-weight:600;margin:0;word-break:break-word`">$(& $esc $r.Person)</p><p style=`"margin:0 0 4px`">$(& $esc $r.Result)</p><table style=`"width:100%;border-collapse:collapse;font-size:14px`">$($lines -join '')</table>$foot</div>"
        if ($html.Length + $block.Length -gt $script:MaxReportHtml) { break }
        [void]$html.Append($block); $shown++
    }
    $notes = @(
        if ($shown -lt $sum.All) { "Showing $shown of $($sum.All). The rest are in the attached file." }
        if ($csv.Count -lt $sum.All) { "The file has the first $($csv.Count), because an email can only be so large." }
        if ($Report.LogsSkipped) { "For $($Report.LogsSkipped) of them the log was not read, so failed apps can be missing. The live view has them." }
        if ($sum.All) { 'This summary has every setup that started, changed, finished or got a policy answer that day.' }
        if ($Report.Rows | Where-Object Answer -eq 'declined') { 'A reason for declining is private. It is only in the record.' }
        "Made $(& $short $Report.MadeUtc). Times are in $((Get-TdReportZone).Id)."
        if ($Note) { $Note }
    )
    [void]$html.Append("<p style=`"margin:16px 0 0;padding-top:12px;border-top:1px solid #8a99a3;font-size:13px`">$(@($notes | ForEach-Object { & $esc $_ }) -join '<br>')</p>")
    $page = "<!DOCTYPE html><html lang=`"en`"><head><meta charset=`"utf-8`"><meta name=`"viewport`" content=`"width=device-width,initial-scale=1`"><meta name=`"color-scheme`" content=`"light dark`"><meta name=`"supported-color-schemes`" content=`"light dark`"><style>:root{color-scheme:light dark}</style></head><body><div style=`"font:14px/1.45 'Segoe UI',Arial,sans-serif;max-width:640px`">$html</div></body></html>"
    $message = [ordered]@{
        subject = "Touchdown daily summary, $($Report.Day.ToString('MMM d', $en)): $(if ($sum.All) { $sum.Setups + $(if ($sum.Attention) { ", $($sum.Needs)" }) } else { 'no setups' })"
        body = @{ contentType = 'HTML'; content = $page }; toRecipients = @($To | ForEach-Object { @{ emailAddress = @{ address = $_ } } })
    }
    # The mark at the start lets Excel read letters with accents.
    if ($csv.Count) { $message.attachments = @([ordered]@{ '@odata.type' = '#microsoft.graph.fileAttachment'; name = "touchdown-$($Report.Day.ToString('yyyy-MM-dd')).csv"; contentType = 'text/csv'; contentBytes = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes([char]0xFEFF + $csv.Text)) }) }
    [ordered]@{ message = $message; saveToSentItems = $true }
}

function ConvertTo-TdReportMail {
    <# The report as Microsoft Graph wants it. HTML is the email itself. Any other format is a file, and then the email only has the numbers: no name of a person or a computer. #>
    param([Parameter(Mandatory)]$Report, [Parameter(Mandatory)][string]$Format, [Parameter(Mandatory)][string[]]$To, [string]$Note, [string]$Every)
    $en = [Globalization.CultureInfo]::InvariantCulture; $s = $Report.Sum; $more = $Report.From -ne $Report.To; $word = switch ($Every) { 'month' { 'monthly' } 'day' { 'daily' } 'week' { 'weekly' } default { if ($more) { 'weekly' } else { 'daily' } } }; $some = [bool]$Report.Lines.Count; $file = $null
    if ($Format -eq 'html') {
        $page = ConvertTo-TdReportHtml $Report -Most $script:MaxReportHtml -Note $Note
        if ($page.Count -lt $Report.Lines.Count) { $page = ConvertTo-TdReportHtml $Report -Most $script:MaxReportHtml -Note @($Note, "The email shows the first $($page.Count). The attached file has all $($Report.Lines.Count)."); $Format = 'csv' } else { $some = $false }
    } else { $page = ConvertTo-TdReportHtml $Report -List $false -Note @($(if ($some) { 'The list is in the attached file.' }), $Note) }
    if ($some) {
        $file = ConvertTo-TdReportFile $Report $Format
        if ($file.Bytes.Length -gt $script:MaxReportFile) { throw 'The report is too big for an email. Choose Excel, or a report that comes more often.' }
    }
    $days = if (Test-TdWholeMonth $Report.From $Report.To) { $Report.To.ToString('MMMM yyyy', $en) } else { "$($Report.From.ToString('MMM d', $en))$(if ($more) { " to $($Report.To.ToString('MMM d', $en))" })" }; $many = "$($s.All) computer$(if ($s.All -ne 1) { 's' })$(if ($s.Bad) { ", $($s.Bad) with trouble" })"
    $message = [ordered]@{
        subject = "Touchdown $word report, ${days}: $(if ($s.All) { $many } else { 'no computers' })"
        body = @{ contentType = 'HTML'; content = $page.Text }; toRecipients = @($To | ForEach-Object { @{ emailAddress = @{ address = $_ } } })
    }
    if ($file) { $message.attachments = @([ordered]@{ '@odata.type' = '#microsoft.graph.fileAttachment'; name = $file.Name; contentType = $file.Type; contentBytes = [Convert]::ToBase64String($file.Bytes) }) }
    [ordered]@{ message = $message; saveToSentItems = $true }
}

# ---------------------------------------------------------------- sending
function Get-TdSendProblem {
    <# What went wrong, without the address in it, and whether the email surely did not leave. After a timeout or a crash on their side it may have. #>
    param([Parameter(Mandatory)]$Exception)
    $r = Get-TdProp $Exception 'Response'; $code = if ($r) { [int]$r.StatusCode } else { 0 }
    $never = if ($code) { $code -lt 500 -or $code -eq 503 } else { "$(Get-TdProp $Exception 'HttpRequestError')" -in 'NameResolutionError', 'ConnectionError', 'SecureConnectionError', 'ProxyTunnelError' }
    [pscustomobject]@{ Never = $never; Text = $(if ($code) { "HTTP $code" } else { 'no answer' }) + $(if ($code -in 403, 404) { '. Run Set-TouchdownMailbox.ps1 again. A new permission can take 2 hours to start working' }) }
}

function Send-TdDailyReport {
    <# One summary for one place. Throws when it surely did not leave, so the queue tries again. Item.Ask: an admin wants it now, for any day, whatever was sent before. Only they can queue this, never a computer. Always answers $false, because it writes its own line in the history. #>
    param([Parameter(Mandatory)]$Item, [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow)
    $ask = [bool](Get-TdProp $Item 'Ask'); $name = [string](Get-TdProp $Item 'Webhook'); $text = [string](Get-TdProp $Item 'Day'); if ($ask) { $script:HookCache = $null }
    $hook = if ($name) { Find-TdPlace $Item }
    if (-not $hook) { Write-Warning "There is no place called '$name'. The daily summary was not sent."; return $false }
    $key = Get-TdPlaceKey $hook; $name = [string]$hook.name          # the day is remembered under the key, and people read the name
    if ($hook.kind -ne 'email') { Write-Warning "'$name' is not an email place. The daily summary only goes by email."; return $false }
    if (-not $ask -and -not (Test-TdHookWants $hook 'daily')) { Write-Warning "'$name' no longer gets the daily summary. Not sent."; return $false }
    $plan = Get-TdReportPlan $hook; $every = [string](Get-TdProp $Item 'Every'); if ($every -and $every -ne $plan.Every) { Write-Host "'$name' now gets the report at other times. This one is left out."; return $false }
    $today = [TimeZoneInfo]::ConvertTime($Now, (Get-TdReportZone)).Date; $day = ConvertFrom-TdDay $text; $days = if ($day -or ($ask -and -not $text)) { Get-TdReportPeriod $plan.Every $day -Now $Now }; $day = if ($days) { $days.To }; $most = [Math]::Max((Get-TdRunDays), $(if ($plan.Every -eq 'month') { 31 } else { 0 }))          # a month that comes late is still sent
    if (-not $day -or $day -gt $today -or $day -lt $today.AddDays(-$most)) { Write-Warning "The daily summary needs a day like 2026-12-27, not in the future and at most $most days ago. Nothing was sent."; return $false }
    $label = $day.ToString('yyyy-MM-dd'); $kind = switch ($plan.Every) { 'week' { 'weekly report to' } 'month' { 'monthly report to' } default { 'daily summary of' } }; $mark = $null; $tag = ''; $tries = 1
    if (-not $ask) {
        $mark = Get-TdReportMark $key $name; $last = ConvertFrom-TdDay (Get-TdProp $mark 'Day'); $tag = [string](Get-TdProp $mark 'ETag')
        if ($last -and ($last -gt $day -or ($last -eq $day -and $mark.State -ne 'waiting'))) { Write-Host "The $kind $label for '$name' was already handled ($($mark.State)). Not sent again."; return $false }
        if ($last -eq $day) { $tries = 1 + [int](Get-TdProp $mark 'Tries') }
    }
    try {
        $details = (Get-TdProp $hook 'details') -ne $false
        $report = if ($plan.Old) { New-TdDailyReport -Day $day -Details $details -Now $Now } else { New-TdReport -From $days.From -To $days.To -LeaveOut (Get-TdReportLeaveOut $plan.LeaveOut $details) -Now $Now }
        $count = if ($plan.Old) { $report.Rows.Count } else { $report.Sum.All }
        # A week or a month without setups is said too, so nobody wonders whether the report still works.
        $quiet = -not $count -and -not $ask -and $plan.Every -eq 'day' -and (Get-TdSetting TOUCHDOWN_REPORT_QUIET 'false') -ne 'true'
        if (-not $quiet) {
            $mail = if ($plan.Old) { ConvertTo-TdDailyMail -Report $report -To @($hook.to) -Note $(if ($ask) { 'Sent again by an admin.' }) } else { ConvertTo-TdReportMail -Report $report -Format $plan.Format -To @($hook.to) -Note $(if ($ask) { 'An admin asked for this one. The next one still comes at its own time.' }) -Every $plan.Every }
            $body = [Text.Encoding]::UTF8.GetBytes(($mail | ConvertTo-Json -Depth 8 -Compress))
            $web = @{ Uri = "https://graph.microsoft.com/v1.0/users/$([uri]::EscapeDataString($hook.from))/sendMail"; Headers = @{ Authorization = 'Bearer ' + (Get-TdToken 'https://graph.microsoft.com') } }
        }
        # The claim. Of two copies with the same message, only one gets past this line.
        if (-not $ask) { $tag = Save-TdReportMark -Name $key -Day $day -State $(if ($quiet) { 'quiet' } else { 'sending' }) -Tries $tries -ETag $tag -Now $Now -Every $plan.Every }
    }
    catch [Data.DBConcurrencyException] { Write-Host "Another copy of the relay took the $kind $label for '$name'."; return $false }
    catch {
        $failed = $_
        if (-not $ask) { try { [void](Save-TdReportMark -Name $key -Day $day -State waiting -Tries $tries -ETag $tag -Now $Now -Every $plan.Every) } catch { Write-Warning "Could not mark the daily summary as failed: $($_.Exception.Message)" } }
        throw $failed
    }
    if ($quiet) { Write-Host "No setups on $label. No daily summary for '$name'."; return $false }

    try { [void](Invoke-WebRequest -Method Post @web -Body $body -ContentType 'application/json; charset=utf-8' -TimeoutSec 60 -OperationTimeoutSeconds 60) }
    catch {
        $problem = Get-TdSendProblem $_.Exception          # the raw error can have the mailbox in it, so it is not logged
        if (-not $ask) { try { [void](Save-TdReportMark -Name $key -Day $day -State $(if ($problem.Never) { 'waiting' } else { 'unsure' }) -Tries $tries -ETag $tag -Now $Now -Every $plan.Every) } catch { Write-Warning "Could not mark the daily summary: $($_.Exception.Message)" } }
        if ($problem.Never) { throw "Sending the $kind $label to '$name' failed ($($problem.Text))." }
        Write-Error -ErrorAction Continue "The $kind $label for '$name' may or may not have arrived ($($problem.Text)), so it will not be tried again. Send-TouchdownReport.ps1 can send it."
        return $false
    }
    # It left. From here on nothing may throw, or the queue would send it once more.
    try { if (-not $ask) { [void](Save-TdReportMark -Name $key -Day $day -State sent -Tries $tries -ETag $tag -Now $Now -Every $plan.Every) } } catch { Write-Warning "Sent, but could not mark it: $($_.Exception.Message)" }
    Write-Host "Sent the $kind $label to '$name': setups: $count."
    try {
        $at = [DateTime]::UtcNow.ToString('o')
        Add-TdQueueMessage -Queue touchdown-history -Message @{ rows = @(@{ TimeGenerated = $at; EventTime = $at; EventType = 'notification'; Detail = "Sent the $kind $label to $name, setups: $count$(if ($ask) { ', asked for by an admin' })" }) }
    } catch { Write-Warning "Sent, but could not record it: $($_.Exception.Message)" }
    $false
}
