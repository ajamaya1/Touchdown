#Requires -Version 7.5
<#
  A pretend relay on this computer. It runs the real relay code, but keeps the
  data in a folder instead of Azure, and writes Teams/Slack messages to a file
  instead of posting them. It hands the relay a made-up Intune certificate.
  Live view: http://localhost:8787/board
#>
param([int]$Port = 8787, [string]$DataFolder = "$PSScriptRoot\data")
$ErrorActionPreference = 'Stop'
[void](New-Item -ItemType Directory $DataFolder -Force)
$env:TOUCHDOWN_TIMEZONE = 'America/Chicago'
. "$PSScriptRoot\New-TestCertificate.ps1"
Import-Module "$PSScriptRoot\..\Relay\Modules\Touchdown.Relay" -Force

$pki = New-TestIntunePki
# Swap only the Azure calls. Everything else is the code that ships.
& (Get-Module Touchdown.Relay) {
    param($Folder)
    $script:DevFolder = $Folder
    function script:Get-TdDevice { param($DeviceId) [pscustomobject]@{ id = $DeviceId; deviceName = ''; serialNumber = '' } }
    function script:Get-TdRun { param($DeviceId, $RunId) $f = "$script:DevFolder\run-$RunId.json"; if (Test-Path $f) { Get-Content $f -Raw | ConvertFrom-Json -DateKind String } }
    function script:Save-TdRun { param($Run) $Run | ConvertTo-Json | Set-Content "$script:DevFolder\run-$($Run.RowKey).json" }
    function script:Get-TdWebhook { [pscustomobject]@{ name = 'dev'; kind = 'teams'; events = 'started', 'completed', 'failed' } }
    function script:Add-TdQueueMessage {
        param($Queue, $Message)
        if ($Queue -eq 'touchdown-history') { $Message.rows | ForEach-Object { $_ | ConvertTo-Json -Compress | Add-Content "$script:DevFolder\history.jsonl" }; return }
        $m = Get-TdMessage -Run $Message.Run -Type $Message.Type -Detail $Message.Detail -TimeUtc $Message.TimeUtc
        ConvertTo-TdTeamsBody $m | ConvertTo-Json -Depth 12 -Compress | Add-Content "$script:DevFolder\messages.jsonl"
        Write-Host "  would post: $($m.Title)"
    }
} $DataFolder

$listener = [Net.HttpListener]::new(); $listener.Prefixes.Add("http://localhost:$Port/"); $listener.Start()
Write-Host "Pretend relay on http://localhost:$Port  (live view: /board)"
try {
    while ($listener.IsListening) {
        $ctx = $listener.GetContext(); $code = 200; $type = 'application/json'
        try {
            switch ("$($ctx.Request.HttpMethod) $($ctx.Request.Url.AbsolutePath)") {
                'POST /events' {
                    $body = [IO.StreamReader]::new($ctx.Request.InputStream, [Text.Encoding]::UTF8).ReadToEnd()
                    $r = Invoke-TdIngest -CertificateHeader $pki.DeviceHeader -Body $body -TrustedCa $pki.Ca
                    $code = $r.StatusCode; $out = $r.Body | ConvertTo-Json -Compress
                }
                'GET /live' {
                    $rows = @(Get-ChildItem $DataFolder -Filter 'run-*.json' | ForEach-Object { Get-Content $_ -Raw | ConvertFrom-Json -DateKind String })
                    $out = @{ serverUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); runs = @(ConvertTo-TdLiveRun $rows) } | ConvertTo-Json -Depth 6 -Compress
                }
                'GET /board' { $type = 'text/html; charset=utf-8'; $out = Get-Content "$PSScriptRoot\..\LiveView\Page\index.html" -Raw }
                default { $code = 404; $out = '{}' }
            }
        } catch { $code = 500; $out = '{"message":"error"}'; Write-Warning "$_ $($_.ScriptStackTrace)" }
        $bytes = [Text.Encoding]::UTF8.GetBytes($out)
        $ctx.Response.StatusCode = $code; $ctx.Response.ContentType = $type
        $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length); $ctx.Response.Close()
    }
} finally { $listener.Stop() }
