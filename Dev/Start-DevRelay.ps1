#Requires -Version 7.5
<#
  A pretend relay on this computer. It runs the real relay code, but keeps the
  data in a folder instead of Azure, and writes Teams/Slack messages to a file
  instead of posting them. It hands the relay a made-up Intune certificate.
  Live view: http://localhost:8787/live
  -LiveUpdates also starts a pretend Azure SignalR, so the page changes instantly. See Start-DevSignalR.ps1.
#>
param(
    [int]$Port = 8787, [string]$DataFolder = "$PSScriptRoot\data",
    [string]$Checklist = "$PSScriptRoot\..\touchdown.json",      # what it hands out at /api/config. A missing file acts like nothing was uploaded
    [switch]$LiveUpdates, [int]$SignalRPort = 8788
)
$ErrorActionPreference = 'Stop'
[void](New-Item -ItemType Directory $DataFolder -Force)
$env:TOUCHDOWN_TIMEZONE = 'America/Chicago'; $env:TOUCHDOWN_LIVE_URL = "http://localhost:$Port"
. "$PSScriptRoot\New-TestCertificate.ps1"
Import-Module "$PSScriptRoot\..\Relay\Modules\Touchdown.Relay" -Force

$pki = New-TestIntunePki
# Swap only the Azure calls. Everything else is the code that ships.
& (Get-Module Touchdown.Relay) {
    param($Folder, $File)
    $script:DevFolder = $Folder; $script:DevChecklist = $File
    function script:Get-TdDevice { param($DeviceId) [pscustomobject]@{ id = $DeviceId; deviceName = ''; serialNumber = '' } }
    function script:Get-TdRun { param($DeviceId, $RunId, [switch]$Small) $f = "$script:DevFolder\run-$RunId.json"; if (Test-Path $f) { Get-Content $f -Raw | ConvertFrom-Json -DateKind String } }
    function script:Save-TdRun { param($Run) $Run | ConvertTo-Json | Set-Content "$script:DevFolder\run-$($Run.RowKey).json" }
    function script:Edit-TdRun { param($DeviceId, $RunId, $Change, $ETag) $r = Get-TdRun $DeviceId $RunId; foreach ($k in $Change.Keys) { $r | Add-Member -NotePropertyName $k -NotePropertyValue $Change[$k] -Force }; Save-TdRun $r }
    function script:Get-TdUsage { param($DeviceId) }              # no daily limit here
    function script:Save-TdUsage { param($Usage) }
    function script:Get-TdBlobList { param($Container, $Prefix) }              # no older checklists or uploaded documents here
    function script:Get-TdBlobText { param($Container, $Name) $f = if ($Container -eq 'touchdown-config') { $script:DevChecklist } else { "$script:DevFolder\$Container\$Name" }; if (Test-Path -LiteralPath $f) { [IO.File]::ReadAllText($f) } }
    function script:Add-TdBlobOnce {
        param($Container, $Name, $Content, $ContentType)
        $f = "$script:DevFolder\$Container\$Name"; if (Test-Path -LiteralPath $f) { return $false }
        [void](New-Item -ItemType Directory (Split-Path $f) -Force); [IO.File]::WriteAllText($f, $Content); Write-Host "  saved: $Name"; $true
    }
    function script:Get-TdWebhook {
        [pscustomobject]@{ name = 'dev'; kind = 'teams'; types = 'started', 'provisioned', 'continued', 'completed', 'overdue', 'failed', 'accepted', 'declined' }
        [pscustomobject]@{ name = 'dev-hr'; kind = 'slack'; types = 'accepted', 'declined'; details = $false }
    }
    function script:Add-TdQueueMessage {
        param($Queue, $Message)
        if ($Queue -eq 'touchdown-history') { $Message.rows | ForEach-Object { $_ | ConvertTo-Json -Compress | Add-Content "$script:DevFolder\history.jsonl" }; return }
        $i = $Message | ConvertTo-Json -Depth 8 | ConvertFrom-Json -DateKind String; $hr = $i.Webhook -eq 'dev-hr'
        $m = Get-TdMessage -Run $i.Run -Type $i.Type -Detail $i.Detail -TimeUtc $i.TimeUtc -Info $i.Info -Wording (Get-TdWording $i.Type) -Details (-not $hr)
        $(if ($hr) { ConvertTo-TdSlackBody $m } else { ConvertTo-TdTeamsBody $m }) | ConvertTo-Json -Depth 20 -Compress | Add-Content "$script:DevFolder\messages.jsonl"
        Write-Host "  would post to $($i.Webhook): $(Get-TdMessageSubject $m)"
    }
} $DataFolder $Checklist

$env:TOUCHDOWN_SIGNALR = ''; $push = $null
if ($LiveUpdates) {
    $env:TOUCHDOWN_SIGNALR = "http://localhost:$SignalRPort"; $env:IDENTITY_ENDPOINT = "http://localhost:$SignalRPort/msi"; $env:IDENTITY_HEADER = 'dev'
    $push = Start-ThreadJob -FilePath "$PSScriptRoot\Start-DevSignalR.ps1" -ArgumentList $SignalRPort, "http://localhost:$Port"
    Write-Host "Pretend SignalR on http://localhost:$SignalRPort"
}
$listener = [Net.HttpListener]::new(); $listener.Prefixes.Add("http://localhost:$Port/"); $listener.Start()
Write-Host "Pretend relay on http://localhost:$Port  (live view: /live)"
try {
    while ($listener.IsListening) {
        $ctx = $listener.GetContext(); $code = 200; $type = 'application/json'; $headers = @{}
        try {
            switch -Regex ("$($ctx.Request.HttpMethod) $($ctx.Request.Url.AbsolutePath)") {
                '^GET /api/config$' {
                    $r = Invoke-TdConfig -CertificateHeader $pki.DeviceHeader -IfNoneMatch $ctx.Request.Headers['If-None-Match'] -TrustedCa $pki.Ca
                    $code = $r.StatusCode; $out = $r.Body; if ($r.ETag) { $ctx.Response.Headers['ETag'] = $r.ETag }; break
                }
                '^GET /record/([^/]+)$' { $out = Get-TdRecordPage $Matches[1]; if ($out) { $type = 'text/html; charset=utf-8' } else { $code = 404; $out = '{}' }; break }
                '^POST (/api)?/events$' {
                    $body = [IO.StreamReader]::new($ctx.Request.InputStream, [Text.Encoding]::UTF8).ReadToEnd()
                    $r = Invoke-TdIngest -CertificateHeader $pki.DeviceHeader -Body $body -TrustedCa $pki.Ca
                    $code = $r.StatusCode; $out = $r.Body | ConvertTo-Json -Compress; break
                }
                '^GET /live/data$' {
                    $rows = @(Get-ChildItem $DataFolder -Filter 'run-*.json' | Where-Object Name -ne 'run-trouble.json' | ForEach-Object { Get-Content $_ -Raw | ConvertFrom-Json -DateKind String })
                    $data = @{ version = 'dev'; trouble = Get-TdTrouble; serverUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); runs = @(ConvertTo-TdLiveRun $rows $ctx.Request.QueryString['log'] -All:($ctx.Request.QueryString['all'] -eq '1')) }
                    if (Get-TdPushEndpoint) { $data.push = $true }
                    $out = $data | ConvertTo-Json -Depth 8 -Compress; break
                }
                '^GET /wall-data$' {
                    $rows = @(Get-ChildItem $DataFolder -Filter 'run-*.json' | Where-Object Name -ne 'run-trouble.json' | ForEach-Object { Get-Content $_ -Raw | ConvertFrom-Json -DateKind String })
                    $now = [DateTimeOffset]::UtcNow; $facts = @($rows | ForEach-Object { ConvertTo-TdWallFact $_ $now } | Where-Object { $_ })
                    $out = Get-TdWallBoard -Fact $facts -Now $now -Site $ctx.Request.QueryString['site'] -Names $true -Show names -SignedIn | ConvertTo-Json -Depth 5 -Compress; break
                }
                '^POST /negotiate$' { $ticket = Get-TdLiveTicket; if ($ticket) { $out = $ticket | ConvertTo-Json -Compress } else { $code = 404; $out = '{}' }; break }
                '^GET /(board)?$' { $code = 302; $type = 'text/plain'; $out = ''; $headers = @{ Location = "/live$($ctx.Request.Url.Query)" }; break }
                '^GET /(live|wall)$' {
                    # Put together by the code that ships, so the shared look and script are pasted in the same way.
                    $type = 'text/html; charset=utf-8'; $headers = Get-TdPageHeader; $out = Get-TdPageText "$PSScriptRoot\..\LiveView\$(if ($Matches[1] -eq 'wall') { 'Wall' } else { 'Page' })\index.html"; if (Get-TdPushEndpoint) { $out = $out.Replace('/*td-push*/false', 'true') }; break
                }
                default { $code = 404; $out = '{}' }
            }
        } catch { $code = 500; $out = '{"message":"error"}'; Write-Warning "$_ $($_.ScriptStackTrace)" }
        try {
            $bytes = [Text.Encoding]::UTF8.GetBytes("$out")
            $ctx.Response.StatusCode = $code; $ctx.Response.ContentType = $type
            foreach ($h in $headers.GetEnumerator()) { $ctx.Response.Headers[$h.Key] = $h.Value }
            if ($code -ne 304) { $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length) }; $ctx.Response.Close()
        } catch { $ctx.Response.Abort(); Write-Host '  the browser left before the answer was sent' }          # a closed tab must not end the relay
    }
} finally {
    $listener.Stop()
    if ($push) { $push | Stop-Job -PassThru | Remove-Job -Force; $env:TOUCHDOWN_SIGNALR = $env:IDENTITY_ENDPOINT = $env:IDENTITY_HEADER = $null }
}
