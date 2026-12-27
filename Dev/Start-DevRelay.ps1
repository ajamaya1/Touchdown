#Requires -Version 7.5
<#
  A pretend relay on this computer. It runs the real relay code, but keeps the
  data in a folder instead of Azure, and writes Teams/Slack messages to a file
  instead of posting them. It hands the relay a made-up Intune certificate.
  Live view: http://localhost:8787/board
#>
param(
    [int]$Port = 8787, [string]$DataFolder = "$PSScriptRoot\data",
    [string]$Checklist = "$PSScriptRoot\..\touchdown.json"      # what it hands out at /api/config. A missing file acts like nothing was uploaded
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
    function script:Get-TdRun { param($DeviceId, $RunId) $f = "$script:DevFolder\run-$RunId.json"; if (Test-Path $f) { Get-Content $f -Raw | ConvertFrom-Json -DateKind String } }
    function script:Save-TdRun { param($Run) $Run | ConvertTo-Json | Set-Content "$script:DevFolder\run-$($Run.RowKey).json" }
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
        [pscustomobject]@{ name = 'dev'; kind = 'teams'; types = 'started', 'completed', 'overdue', 'failed', 'accepted', 'declined' }
        [pscustomobject]@{ name = 'dev-hr'; kind = 'slack'; types = 'accepted', 'declined'; details = $false }
    }
    function script:Add-TdQueueMessage {
        param($Queue, $Message)
        if ($Queue -eq 'touchdown-history') { $Message.rows | ForEach-Object { $_ | ConvertTo-Json -Compress | Add-Content "$script:DevFolder\history.jsonl" }; return }
        $i = $Message | ConvertTo-Json -Depth 8 | ConvertFrom-Json -DateKind String; $hr = $i.Webhook -eq 'dev-hr'
        $m = Get-TdMessage -Run $i.Run -Type $i.Type -Detail $i.Detail -TimeUtc $i.TimeUtc -Info $i.Info -Wording (Get-TdWording $i.Type) -Details (-not $hr)
        $(if ($hr) { ConvertTo-TdSlackBody $m } else { ConvertTo-TdTeamsBody $m }) | ConvertTo-Json -Depth 12 -Compress | Add-Content "$script:DevFolder\messages.jsonl"
        Write-Host "  would post to $($i.Webhook): $($m.Title)"
    }
} $DataFolder $Checklist

$listener = [Net.HttpListener]::new(); $listener.Prefixes.Add("http://localhost:$Port/"); $listener.Start()
Write-Host "Pretend relay on http://localhost:$Port  (live view: /board)"
try {
    while ($listener.IsListening) {
        $ctx = $listener.GetContext(); $code = 200; $type = 'application/json'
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
                '^GET /live$' {
                    $rows = @(Get-ChildItem $DataFolder -Filter 'run-*.json' | ForEach-Object { Get-Content $_ -Raw | ConvertFrom-Json -DateKind String })
                    $out = @{ serverUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); runs = @(ConvertTo-TdLiveRun $rows $ctx.Request.QueryString['log'] -All:($ctx.Request.QueryString['all'] -eq '1')) } | ConvertTo-Json -Depth 6 -Compress; break
                }
                '^GET /board$' { $type = 'text/html; charset=utf-8'; $out = Get-Content "$PSScriptRoot\..\LiveView\Page\index.html" -Raw }
                default { $code = 404; $out = '{}' }
            }
        } catch { $code = 500; $out = '{"message":"error"}'; Write-Warning "$_ $($_.ScriptStackTrace)" }
        $bytes = [Text.Encoding]::UTF8.GetBytes($out)
        $ctx.Response.StatusCode = $code; $ctx.Response.ContentType = $type
        if ($code -ne 304) { $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length) }; $ctx.Response.Close()
    }
} finally { $listener.Stop() }
