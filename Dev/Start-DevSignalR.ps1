#Requires -Version 7.5
<#
  A pretend Azure SignalR Service on this computer, just enough to test instant updates.
  Start-DevRelay.ps1 -LiveUpdates starts it for you. It also plays the part of the
  managed identity, so the relay code that ships runs unchanged.

  Like the real one it only takes a sender with an identity token, only lets a browser
  in with a fresh ticket, and hangs up on a browser that tries to send something.

  To make trouble on purpose:  Invoke-RestMethod -Method Post http://localhost:<port>/dev/<word>
    drop   hang up on every page once
    down   refuse everything until "up"
    slow   take calls but never answer them, until "up"
    deaf   accept updates but lose them, until "up"
    up     back to normal
  GET /dev/status shows who is connected and what was sent.
#>
param([int]$Port = 8788, [string]$PageOrigin = 'http://localhost:8787')
$ErrorActionPreference = 'Stop'
$END = [string][char]0x1e
$tickets = @{}; $seats = @{}; $pages = [Collections.Generic.List[object]]::new(); $stuck = [Collections.Generic.List[object]]::new()
$mode = 'up'; $sent = 0; $bytesSent = 0; $wait = [Threading.CancellationToken]::None

function Send-Page {
    param($Page, [string]$Text)
    try { $Page.Socket.SendAsync([ArraySegment[byte]][Text.Encoding]::UTF8.GetBytes($Text + $END), 'Text', $true, $wait).Wait(1000) | Out-Null } catch { $Page.Gone = $true }
}
function Send-Answer {
    param($Context, [int]$Code, $Body)
    try {
        $r = $Context.Response; $r.StatusCode = $Code
        if ($Context.Request.Headers['Origin'] -eq $PageOrigin) { $r.Headers['Access-Control-Allow-Origin'] = $PageOrigin; $r.Headers['Access-Control-Allow-Headers'] = 'authorization'; $r.Headers['Access-Control-Allow-Methods'] = 'POST' }
        if ($null -ne $Body) { $b = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 8 -Compress)); $r.ContentType = 'application/json'; $r.OutputStream.Write($b, 0, $b.Length) }
        $r.Close()
    } catch { $Context.Response.Abort() }
}
function Receive-Page {
    param($Page)
    if ($Page.Socket.State -ne 'Open') { $Page.Gone = $true; return }
    if (-not $Page.Read) { $Page.Read = $Page.Socket.ReceiveAsync([ArraySegment[byte]]$Page.Buffer, $wait) }
    if (-not $Page.Read.IsCompleted) { return }
    if ($Page.Read.IsFaulted -or $Page.Read.IsCanceled -or $Page.Read.Result.MessageType -eq 'Close') { $Page.Gone = $true; return }
    $text = [Text.Encoding]::UTF8.GetString($Page.Buffer, 0, $Page.Read.Result.Count); $Page.Read = $null
    foreach ($bit in $text.Split($END, [StringSplitOptions]::RemoveEmptyEntries)) {
        $m = $bit | ConvertFrom-Json
        if (-not $Page.Ready) {
            if ($m.protocol -ne 'json' -or $m.version -ne 1) { Send-Page $Page '{"error":"Unknown protocol."}'; $Page.Gone = $true; return }
            $Page.Ready = $true; Send-Page $Page '{}'
        } elseif ($m.type -ne 6) { Send-Page $Page '{"type":7,"error":"Listen only."}'; $Page.Gone = $true; return }
    }
}

$listener = [Net.HttpListener]::new(); $listener.Prefixes.Add("http://localhost:$Port/"); $listener.Start()
try {
    $next = $listener.GetContextAsync(); $beat = [DateTime]::UtcNow.AddSeconds(10)
    while ($true) {
        $got = $next.Wait(20)
        foreach ($p in $pages) { Receive-Page $p }
        if ([DateTime]::UtcNow -gt $beat) { $beat = [DateTime]::UtcNow.AddSeconds(10); foreach ($p in $pages | Where-Object Ready) { Send-Page $p '{"type":6}' } }
        foreach ($p in @($pages | Where-Object Gone)) { $p.Socket.Abort(); [void]$pages.Remove($p) }
        if (-not $got) { continue }
        $c = $next.Result; $next = $listener.GetContextAsync()
        $path = $c.Request.Url.AbsolutePath; $verb = $c.Request.HttpMethod; $bearer = "$($c.Request.Headers['Authorization'])" -replace '^Bearer '; $q = $c.Request.QueryString

        if ($path -like '/dev/*') {
            $word = $path.Substring(5)
            if ($word -in 'down', 'up', 'slow', 'deaf') { $mode = $word }
            if ($word -in 'down', 'drop') { foreach ($p in $pages) { $p.Gone = $true } }
            if ($word -eq 'up') { foreach ($s in $stuck) { $s.Response.Abort() }; $stuck.Clear() }
            Send-Answer $c 200 @{ mode = $mode; pages = @($pages | Where-Object { $_.Ready -and -not $_.Gone }).Count; sent = $sent; bytes = $bytesSent }
        }
        elseif ($path -eq '/msi') { Send-Answer $c 200 @{ access_token = 'dev-identity'; expires_on = [DateTimeOffset]::UtcNow.AddHours(1).ToUnixTimeSeconds() } }
        elseif ($mode -eq 'down') { Send-Answer $c 503 $null }
        elseif ($mode -eq 'slow') { $stuck.Add($c) }
        elseif ($verb -eq 'OPTIONS') { Send-Answer $c 204 $null }
        elseif ($path -like '/api/hubs/*') {
            if ($bearer -ne 'dev-identity') { Send-Answer $c 401 $null }
            elseif (-not $q['api-version']) { Send-Answer $c 400 $null }
            elseif ($path -like '*/:generateToken' -and $c.Request.ContentType -notlike 'application/json*') { Send-Answer $c 415 @{ error = 'The real service wants a content type.' } }
            elseif ($path -like '*/:generateToken') {
                $t = "ticket-$([guid]::NewGuid())"; $tickets[$t] = [DateTime]::UtcNow.AddMinutes([int]($q['minutesToExpire'] ?? 60)); Send-Answer $c 200 @{ token = $t }
            }
            elseif ($path -like '*/:send') {
                $body = [IO.StreamReader]::new($c.Request.InputStream, [Text.Encoding]::UTF8).ReadToEnd(); $m = $body | ConvertFrom-Json -AsHashtable -DateKind String
                if ($mode -ne 'deaf') {
                    $text = [ordered]@{ type = 1; target = $m.target; arguments = @($m.arguments) } | ConvertTo-Json -Depth 9 -Compress
                    foreach ($p in $pages | Where-Object Ready) { Send-Page $p $text; $sent++; $bytesSent += $text.Length }
                }
                Send-Answer $c 202 @{ code = 'OK' }
            }
            else { Send-Answer $c 404 $null }
        }
        elseif ($path -eq '/client/negotiate' -and $verb -eq 'POST') {
            if (-not $tickets[$bearer] -or $tickets[$bearer] -lt [DateTime]::UtcNow) { Send-Answer $c 401 $null }
            else { $id = [guid]::NewGuid().ToString(); $seats[$id] = $bearer; Send-Answer $c 200 @{ negotiateVersion = 1; connectionId = "c-$id"; connectionToken = $id; availableTransports = @(@{ transport = 'WebSockets'; transferFormats = @('Text', 'Binary') }) } }
        }
        elseif ($path -eq '/client/' -and $c.Request.IsWebSocketRequest) {
            $id = "$($q['id'])"
            if (-not $q['access_token'] -or $seats[$id] -ne $q['access_token']) { Send-Answer $c 401 $null }
            else {
                $seats.Remove($id); $ws = $c.AcceptWebSocketAsync([NullString]::Value).GetAwaiter().GetResult().WebSocket
                $pages.Add([pscustomobject]@{ Socket = $ws; Buffer = [byte[]]::new(4096); Read = $null; Ready = $false; Gone = $false })
            }
        }
        else { Send-Answer $c 404 $null }
    }
} finally { $listener.Close() }
