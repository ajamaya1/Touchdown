#Requires -Version 7.4
#Requires -Modules Hyper-V, Az.Accounts
<#
  Runs the lab machines through a whole test and says what passed.
  It reads each screen from the host, answers the two installer questions (group tag 1, disk wipe Y), lowers the
  memory and types the email at sign-in, then checks what Touchdown reported.
  It never types a password, pass or PIN, and never clicks Next. When it is your turn it says YOUR TURN.

  It only touches machines listed in data\lab.json, and answers the disk question once per machine per run.

  Machines you already have:
    .\Start-TouchdownTest.ps1 -User test.user@contoso.com -SubscriptionId <id>
  Make 2 new ones first:
    .\Start-TouchdownTest.ps1 -User test.user@contoso.com -SubscriptionId <id> -New 2 -TenantId <test tenant> -IsoPath C:\ISO\my.iso -GroupTag LAB -VMFolder C:\VMs

  -Look   say what is on each screen once, type nothing
#>
[CmdletBinding()]
param(
    [string]$User, [guid]$SubscriptionId, [string]$ResourceGroup = 'rg-touchdown',
    [string[]]$Name, [int]$SignInMemoryMB = 4096, [int]$Minutes = 120, [switch]$Look,
    [datetime]$Since = (Get-Date),
    [ValidateRange(0, 5)][int]$New = 0, [guid]$TenantId, [string]$IsoPath, [string]$GroupTag, [string]$VMFolder, [int]$InstallMemoryMB = 4096
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\Lib\Touchdown.Lab.ps1"; . "$PSScriptRoot\..\Lib\Touchdown.Screen.ps1"
if (-not $Look -and (-not $User -or $SubscriptionId -eq [guid]::Empty)) { throw 'Give -User and -SubscriptionId, or use -Look.' }
$file = "$PSScriptRoot\data\lab.json"; $before = @((Read-TdLab $file).machines | ForEach-Object vmId)
$pics = Join-Path ([IO.Path]::GetTempPath()) "td-screens-$PID"; [void](New-Item -ItemType Directory $pics -Force)
function Say { param($Who, $What) Write-Host ('{0:HH:mm:ss}  {1}: {2}' -f (Get-Date), $Who, $What) }

$maker = $null
if ($New) {
    if ($TenantId -eq [guid]::Empty -or -not ($IsoPath -and $GroupTag -and $VMFolder)) { throw '-New needs -TenantId, -IsoPath, -GroupTag and -VMFolder.' }
    # The lab script makes the machines, then keeps running to set the group tag and wait for the profile.
    $maker = Start-Process (Get-Process -Id $PID).Path -PassThru -NoNewWindow -ArgumentList @('-NoProfile', '-File', "`"$PSScriptRoot\New-TouchdownLab.ps1`"",
        '-TenantId', $TenantId, '-IsoPath', "`"$IsoPath`"", '-GroupTag', "`"$GroupTag`"", '-Count', $New, '-VMFolder', "`"$VMFolder`"", '-MemoryMB', $InstallMemoryMB)
}

function Get-Machine {
    $all = @((Read-TdLab $file).machines)
    if ($New) { $all = @($all | Where-Object vmId -notin $before) } elseif ($Name) { $all = @($all | Where-Object name -in $Name) }
    $all
}
function Get-Report {
    <# Everything the machine's newest run reported since this test began. #>
    param([string]$Serial)
    $kql = "let e = TouchdownEvents_CL | where TimeGenerated > datetime($($Since.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'))) and Serial == '$($Serial -replace "'")'; " +
        'let r = toscalar(e | where EventType == "setup" | top 1 by TimeGenerated desc | project RunId); e | where RunId == r | project EventTime, EventType, ItemName, ItemStatus, Detail, AppVersion'
    $q = Invoke-AzRestMethod -Method POST -Path "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.OperationalInsights/workspaces/touchdown-logs/query?api-version=2017-10-01" -Payload (@{ query = $kql } | ConvertTo-Json)
    if ($q.StatusCode -ne 200) { throw "HTTP $($q.StatusCode)" }
    $t = ($q.Content | ConvertFrom-Json).tables[0]
    foreach ($r in $t.rows) { $o = [ordered]@{}; for ($i = 0; $i -lt $t.columns.Count; $i++) { $o[$t.columns[$i].name] = $r[$i] }; [pscustomobject]$o }
}

$words = @{
    'broken' = 'PROBLEM: Windows setup broke. Reinstall it from the ISO'; 'setup-failed' = 'PROBLEM: the setup screen shows an error'
    'setup' = 'device setup is running'; 'installing' = 'installing Windows'
    'need-next' = 'YOUR TURN: the email is in. Click Next'; 'need-pass' = 'YOUR TURN: enter the pass'
    'need-approve' = 'YOUR TURN: approve the sign-in on your phone'; 'need-pin' = 'YOUR TURN: Windows Hello wants a PIN'
}
$state = @{}; $results = @{}; $end = (Get-Date).AddMinutes($Minutes); $nextLog = Get-Date; $logError = ''
try {
    do {
        $machines = @(Get-Machine)
        foreach ($m in $machines | Where-Object { -not $results[$_.vmId] }) {
            if (-not $state[$m.vmId]) { $state[$m.vmId] = @{ Step = ''; Did = @{} } }
            $s = $state[$m.vmId]; $vm = Get-VM -Id $m.vmId -ErrorAction SilentlyContinue
            if (-not $vm -or $vm.State -ne 'Running') { if ($s.Step -ne 'off') { $s.Step = 'off'; Say $m.name 'is not running' }; continue }
            $pic = "$pics\$($m.vmId).png"
            try { if (-not (Save-TdScreen $m.vmId $pic)) { continue }; $text = Read-TdScreenText $pic } catch { continue }      # no picture during a restart
            $step = Get-TdScreenStep $text
            if ($Look) { Say $m.name "$step | $($text.Substring(0, [Math]::Min(150, $text.Length)))"; continue }

            $ago = if ($s.Did[$step]) { ((Get-Date) - $s.Did[$step]).TotalSeconds } else { [double]::MaxValue }
            switch ($step) {
                'ask-tag' { if ($ago -gt 90) { Send-TdKeys $m.vmId '1' 13; $s.Did[$step] = Get-Date; Say $m.name 'typed 1 for the group tag' } }
                'ask-wipe' {
                    if (-not $s.Did[$step]) { $s.Did[$step] = Get-Date; Send-TdKeys $m.vmId 'Y' 13; Say $m.name 'typed Y to wipe its disk' }
                    elseif ($ago -gt 120 -and -not $s.Did.again) { $s.Did.again = $true; Say $m.name 'PROBLEM: it still asks to wipe the disk. Not answered a second time' }
                }
                'frozen' { if ($ago -gt 20) { $s.Did[$step] = Get-Date; Send-TdKeys $m.vmId -Key 27; Say $m.name 'the installer was paused by a click, pressed Esc' } }
                'ask-email' {
                    if ($ago -gt 90) {
                        $s.Did[$step] = Get-Date
                        if ($vm.MemoryStartup -gt $SignInMemoryMB * 1MB) {
                            try { Set-VMMemory -VM $vm -StartupBytes ($SignInMemoryMB * 1MB); Say $m.name "memory lowered to $SignInMemoryMB MB" }
                            catch { Say $m.name "could not lower the memory: $($_.Exception.Message)" }
                        }
                        Send-TdKeys $m.vmId $User; Say $m.name 'typed the email'
                    }
                }
            }
            if ($step -ne $s.Step -and $words[$step]) { Say $m.name $words[$step] }
            if ($step -ne 'other') { $s.Step = $step }
        }
        if ($Look) { return }

        if ((Get-Date) -ge $nextLog) {
            $nextLog = (Get-Date).AddSeconds(45)
            foreach ($m in $machines | Where-Object { -not $results[$_.vmId] }) {
                try { $ev = @(Get-Report $m.serial); $logError = '' } catch { if ($logError -ne "$_") { $logError = "$_"; Say $m.name "PROBLEM reading the log: $_" }; continue }
                if (-not $ev.Count) { continue }
                $did = $state[$m.vmId].Did
                if (-not $did.report) { $did.report = $true; Say $m.name "Touchdown $($ev[0].AppVersion) is reporting" }
                if (-not $did.window -and @($ev.Detail -like 'The window is on screen*').Count) { $did.window = $true; Say $m.name 'YOUR TURN: the Touchdown window is open. Read the policy, tick the box and click Accept' }
                if ($ev.EventType -contains 'done') { $results[$m.vmId] = @(Get-TdRunCheck $ev); Say $m.name 'FINISHED' }
            }
        }
        $left = -not $machines.Count -or @($machines | Where-Object { -not $results[$_.vmId] }).Count
        if ($left) { Start-Sleep 5 }
    } while ($left -and (Get-Date) -lt $end)

    foreach ($m in $machines) {
        $r = $results[$m.vmId]; if (-not $r) { try { $r = @(Get-TdRunCheck @(Get-Report $m.serial)) } catch { $r = @() } }
        Write-Host "`n$($m.name)$(if (-not $results[$m.vmId]) { ' (did not finish in time)' })"
        foreach ($c in $r) { Write-Host "  $(if ($c.Pass) { 'PASS' } else { 'FAIL' })  $($c.Check)$(if ($c.Detail) { ": $($c.Detail)" })" }
    }
} finally {
    Remove-Item $pics -Recurse -Force -ErrorAction SilentlyContinue
    if ($maker -and -not $maker.HasExited) { Stop-Process -Id $maker.Id -ErrorAction SilentlyContinue }
}
