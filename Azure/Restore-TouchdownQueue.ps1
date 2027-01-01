#Requires -Version 7.5
#Requires -Modules Az.Accounts
<#
  Tries alerts and history again that could not be delivered. After 8 tries, the relay puts a message aside. Azure keeps it there for 7 days and then deletes it.
  First repair the reason, for example a Teams link that no longer works. Otherwise the messages end up in the same place again.

      .\Azure\Restore-TouchdownQueue.ps1                                      shows what is waiting. Changes nothing
      .\Azure\Restore-TouchdownQueue.ps1 -Restore                             tries everything again
      .\Azure\Restore-TouchdownQueue.ps1 -Restore -SkipOlderThanHours 24      leaves older ones where they are
      .\Azure\Restore-TouchdownQueue.ps1 -Restore -Queue history              only the history, so nobody gets an old alert

  Nothing gets lost when this stops halfway. A message is only deleted after its copy is back in the queue, so at worst one alert arrives twice.
  You need Owner on the Touchdown resource group. Your account gets access to the queues only while this runs.
#>
[CmdletBinding()]
param(
    [switch]$Restore,
    [ValidateSet('all', 'alerts', 'history')][string]$Queue = 'all',
    [ValidateRange(1, 168)][int]$SkipOlderThanHours,      # left out: every message
    [guid]$TenantId                                       # which company: test or production. Stops when you sign in to another one
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Touchdown.Deploy.ps1"; . "$PSScriptRoot\Touchdown.Alerts.ps1"

function Invoke-TdQueue {
    <# One request to a queue, as the person running the script. #>
    param([Parameter(Mandatory)][string]$Path, [string]$Method = 'Get', [string]$Body, [int[]]$Allow = @())
    $a = @{ Uri = "https://$store.queue.core.windows.net/$Path"; Method = $Method; Authentication = 'Bearer'; Token = (Get-TdLogin 'https://storage.azure.com/'); Headers = @{ 'x-ms-version' = '2020-12-06' }; SkipHttpErrorCheck = $true; TimeoutSec = 60 }
    if ($Body) { $a.Body = $Body; $a.ContentType = 'application/xml' }
    $r = (Wait-TdRight $(if ($Restore) { 'queue' } else { 'queue-look' }) -Queue ($Path -split '[/?]')[0] { $r = Invoke-WebRequest @a; [pscustomobject]@{ Code = [int]$r.StatusCode; Net = (Get-TdStoreError $r) -eq 'AuthorizationFailure'; Answer = $r } }).Answer
    if ($r.StatusCode -eq 403) { throw "Your account is not allowed to open the queues (HTTP 403). You need Owner on the resource group of Touchdown. Or the storage account $store does not let this network in." }
    if ($r.StatusCode -ge 400 -and $r.StatusCode -notin $Allow) { throw "Azure said no to a request for a queue (HTTP $($r.StatusCode))." }
    $r
}

function Read-TdQueueAnswer {
    <# The messages in an answer. When: the time of what it is about, else when it was put aside. #>
    param([Parameter(Mandatory)]$Answer)
    $x = [xml][Text.Encoding]::UTF8.GetString($Answer.RawContentStream.ToArray()).TrimStart([char]0xFEFF)
    foreach ($m in $x.SelectNodes('/QueueMessagesList/QueueMessage')) {
        $get = { param($n) $e = $m.SelectSingleNode($n); if ($e) { $e.InnerText } }
        $raw = & $get 'MessageText'; $j = try { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($raw)) | ConvertFrom-Json -DateKind String } catch { }
        $row = @($j.rows)[0]; $when = [DateTimeOffset]::MinValue; $say = [string]$(if ($row) { $row.EventTime } else { $j.TimeUtc })
        if (-not [DateTimeOffset]::TryParse($say, [Globalization.CultureInfo]::InvariantCulture, 'AssumeUniversal', [ref]$when)) { [void][DateTimeOffset]::TryParse([string](& $get 'InsertionTime'), [Globalization.CultureInfo]::InvariantCulture, 'AssumeUniversal', [ref]$when) }
        [pscustomobject]@{
            Id = & $get 'MessageId'; Receipt = & $get 'PopReceipt'; Raw = $raw; When = $when.UtcDateTime
            What = $(if ($row) { "history, lines: $(@($j.rows).Count)" } elseif ($j.Type) { [string]$j.Type } else { 'cannot be read' }); To = [string]$j.Webhook; Computer = [string]$(if ($row) { $row.DeviceName } else { $j.Run.DeviceName })
        }
    }
}

$c = Connect-TdAzure "$TenantId"; Write-Host "$($c.Account.Id) in $(Get-TdCompanyText $c.Tenant.Id)"
$relays = @(Get-TdRelayApp)
if (-not $relays.Count) { throw 'There is no Touchdown in the subscriptions you can see. Sign in with another account, using Connect-AzAccount.' }
$relay = if ($relays.Count -eq 1) { $relays[0] } else { Read-TdChoice 'Which Touchdown?' $relays { "$($_.Name) in $($_.Subscription)" } }
$store = [string](Get-TdRelaySetting $relay).TOUCHDOWN_STORAGE; if ($store -notmatch '\A[a-z0-9]{3,24}\z') { throw 'The relay does not say which storage it uses. Run Deploy-TouchdownRelay.ps1 again. Nothing was changed.' }
$from = if ($SkipOlderThanHours) { [DateTime]::UtcNow.AddHours(-$SkipOlderThanHours) } else { [DateTime]::MinValue }

Start-TdRight -Suffix $relay.Suffix -Group $relay.Group
try {
    $total = 0
    foreach ($q in @(@{ Name = 'touchdown-notify'; Say = 'alerts'; Text = 'Alerts' }, @{ Name = 'touchdown-history'; Say = 'history'; Text = 'History' }) | Where-Object { $Queue -in 'all', $_.Say }) {
        # Azure makes this queue when the first message is put aside. A right can only be given for one that is there, so Azure is asked that first.
        $there = (Invoke-Arm GET "$($relay.Group)/providers/Microsoft.Storage/storageAccounts/$store/queueServices/default/queues/$($q.Name)-poison?api-version=2023-05-01" -Allow 404).Code -ne 404
        $r = if ($there) { Invoke-TdQueue "$($q.Name)-poison?comp=metadata" -Allow 404 }
        $n = if (-not $there -or $r.StatusCode -eq 404) { 0 } else { [int][string]@($r.Headers['x-ms-approximate-messages-count'])[0] }
        Write-Host "`n$($q.Text) put aside: $n" -ForegroundColor Cyan; $total += $n
        if (-not $n) { continue }
        if (-not $Restore) {
            $see = @(Read-TdQueueAnswer (Invoke-TdQueue "$($q.Name)-poison/messages?peekonly=true&numofmessages=32"))
            $see | Sort-Object When | Select-Object @{ n = 'When (UTC)'; e = { $_.When.ToString('yyyy-MM-dd HH:mm') } }, What, @{ n = 'Alert place'; e = { $_.To } }, Computer, @{ n = 'Would be'; e = { if ($_.When -lt $from) { 'skipped, too old' } else { 'tried again' } } } | Format-Table -AutoSize | Out-Host
            if ($n -gt $see.Count) { Write-Host "These are $($see.Count) of them. There are more." }
            continue
        }
        [void](Invoke-TdQueue "$($q.Name)?comp=metadata")          # the right for this queue works before a message is taken, because waiting for it can take longer than a message stays hidden
        $moved = 0; $seen = [Collections.Generic.HashSet[string]]::new(); $old = 0
        while ($true) {
            # Hidden for 5 minutes, so what goes wrong here comes back by itself.
            $new = @(Read-TdQueueAnswer (Invoke-TdQueue "$($q.Name)-poison/messages?numofmessages=32&visibilitytimeout=300") | Where-Object { $seen.Add($_.Id) })
            if (-not $new.Count) { break }
            foreach ($m in $new) {
                if ($m.When -lt $from) { $old++; continue }
                [void](Invoke-TdQueue "$($q.Name)/messages" -Method Post -Body "<QueueMessage><MessageText>$([Security.SecurityElement]::Escape($m.Raw))</MessageText></QueueMessage>")
                $moved++
                try { [void](Invoke-TdQueue "$($q.Name)-poison/messages/$($m.Id)?popreceipt=$([uri]::EscapeDataString($m.Receipt))" -Method Delete -Allow 404) }
                catch { Write-Warning "One message is tried again, but the old one could not be deleted. It can arrive twice. $($_.Exception.Message)" }
            }
        }
        Write-Host "  Tried again: $moved.$(if ($old) { " Left where they are, because they are too old: $old." })"
    }
} finally { Stop-TdRight }

if (-not $total) { Write-Host "`nNothing was put aside. There is nothing to do."; return }
if (-not $Restore) { Write-Host "`nNothing was changed. Is the reason repaired? Then run this again with -Restore."; return }
Write-Host "`nWait a few minutes, then run this again without -Restore. What shows up again still cannot be delivered. Search FunctionAppLogs in touchdown-logs to see why."
