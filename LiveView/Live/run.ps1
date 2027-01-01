# The data behind the live view.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay

# Who may see this is checked here, not on the page. If Azure's sign-in is ever switched off by mistake, this shows nothing.
$me = Get-TdCaller $Request
if ($me.Code -ne 200) { Push-OutputBinding -Name Response -Value ([HttpResponseContext](New-TdAnswer $me.Code @{ message = $me.Message })); return }
$parts = $null
try {
    $role = if ($me.Role -ceq 'admin') { 'admin' } else { 'viewer' }          # each role has its own prepared answer
    $parts = Get-TdLivePart -Role $role -LogRunId ([string]$Request.Query['log']) -All:([string]$Request.Query['all'] -eq '1') -Since ([string]$Request.Query['since'])
    $answer = New-TdAnswer 200 ''
} catch {
    Write-Error -ErrorAction Continue "Live view failed: $($_.Exception.Message)"
    $answer = New-TdLostAnswer $_ 'Could not read the live status.'
}
# This goes out every few seconds to every open page, and Azure does not make it smaller by itself. So a browser that can read gzip gets it that way.
$accept = foreach ($k in $Request.Headers.Keys) { if ($k -eq 'Accept-Encoding') { $Request.Headers[$k] } }          # in any case, and it may be missing
if ($parts) {
    $size = 0; foreach ($p in $parts) { $size += $p.Length }
    if ("$accept" -match '\bgzip\b' -and $size -gt 4000) {
        # Piece by piece, because all of it as one text takes many times the memory.
        $out = [IO.MemoryStream]::new(); $zip = [IO.Compression.GZipStream]::new($out, [IO.Compression.CompressionLevel]::Fastest); $to = [IO.StreamWriter]::new($zip, [Text.UTF8Encoding]::new($false), 65536)
        foreach ($p in $parts) { $to.Write([string]$p) }; $to.Dispose()
        $answer.Body = [byte[]]$out.ToArray(); $answer.Headers['Content-Encoding'] = 'gzip'; $answer.Headers['Vary'] = 'Accept-Encoding'
    } else { $answer.Body = -join $parts }
}
Push-OutputBinding -Name Response -Value ([HttpResponseContext]$answer)
