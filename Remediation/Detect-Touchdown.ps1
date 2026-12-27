# Intune Remediation, detection script. Run as SYSTEM, 64-bit.
# Exit 1 = stuck, run the fix. Exit 0 = fine.
param([string]$Key = 'HKLM:\SOFTWARE\Touchdown', [string]$Root = "$env:ProgramData\Touchdown", [double]$PersonHours = -1)      # -1: look it up
$StuckAfterHours = 4          # counted from when this person signed in, not from the install
$QuietMinutes    = 60         # something moved more recently than this: leave them alone
$m = Get-ItemProperty $Key -ErrorAction SilentlyContinue
if (-not $m)                      { 'Touchdown is not installed.'; exit 0 }
if ($m.Status -eq 'skipped')      { 'Skipped: this computer was already in use.'; exit 0 }
if ($m.Status -eq 'completed')    { "Finished $($m.FinishedUtc)."; exit 0 }

# Every setup that belongs to a person and is not finished. S-1-5-18 is the computer itself, before anyone signs in.
$now  = [DateTime]::UtcNow
$ago  = { param($t) try { ($now - ([DateTimeOffset]$t).UtcDateTime).TotalMinutes } catch { [double]::MaxValue } }
$runs = @(foreach ($f in @(Get-ChildItem "$Root\Private\Runs\*.json" -ErrorAction SilentlyContinue)) { try { Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch { } })
$runs = @($runs | Where-Object { $_.sid -and $_.sid -ne 'S-1-5-18' -and $_.result -ne 'completed' -and -not $_.acceptedUtc })
if (@($runs | Where-Object { (& $ago $(if ($_.activeUtc) { $_.activeUtc } else { $_.firstSeenUtc })) -lt $QuietMinutes }).Count) { 'Someone is being set up right now.'; exit 0 }
if ($m.Status -eq 'failed')       { "Gave up $($m.FinishedUtc)."; exit 1 }

$tasks = @(Get-ScheduledTask -TaskPath '\Touchdown\' -TaskName 'Touchdown*' -ErrorAction SilentlyContinue)
if ($tasks.Count -lt 2)           { 'A scheduled task is missing.'; exit 1 }
$open = @($runs | Where-Object { -not $_.result })
if (-not $open.Count) {
    if ($PersonHours -lt 0) {
        # How long a real person has been at the desktop. Windows' own setup account does not count.
        $PersonHours = 0
        foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" -ErrorAction SilentlyContinue)) {
            $sid = "$((Invoke-CimMethod $p GetOwnerSid -ErrorAction SilentlyContinue).Sid)"; $user = "$((Invoke-CimMethod $p GetOwner -ErrorAction SilentlyContinue).User)"
            if ($sid -match '^S-1-(5-21|12-1)-' -and $user -and $user -notlike 'defaultuser*' -and $p.CreationDate) { $PersonHours = [Math]::Max($PersonHours, ([DateTime]::Now - $p.CreationDate).TotalHours) }
        }
    }
    if ($PersonHours -gt $StuckAfterHours) { "Someone signed in $([Math]::Floor([Math]::Min($PersonHours, 9999))) hours ago, but their checklist never started."; exit 1 }
    'Nobody has signed in yet.'; exit 0
}
$hours = ($open | ForEach-Object { (& $ago $_.firstSeenUtc) / 60 } | Measure-Object -Maximum).Maximum
if ($hours -gt $StuckAfterHours)  { "Not finished after $([Math]::Floor([Math]::Min($hours, 9999))) hours."; exit 1 }
'In progress.'; exit 0
