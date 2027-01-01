# The data behind the live view.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay

# Who may see this is checked here, not on the page. If Azure's sign-in is ever switched off by mistake, this shows nothing.
$me = Get-TdCaller $Request
if ($me.Code -ne 200) { Push-OutputBinding -Name Response -Value ([HttpResponseContext](New-TdAnswer $me.Code @{ message = $me.Message })); return }
try {
    $role = if ($me.Role -ceq 'admin') { 'admin' } else { 'viewer' }          # each role has its own prepared answer
    $answer = New-TdAnswer 200 (Get-TdLiveText -Role $role -LogRunId ([string]$Request.Query['log']) -All:([string]$Request.Query['all'] -eq '1'))
} catch {
    Write-Error -ErrorAction Continue "Live view failed: $($_.Exception.Message)"
    $answer = New-TdAnswer 503 @{ message = 'Could not read the live status.' }
}
# This goes out every few seconds to every open page, and Azure does not make it smaller by itself. So a browser that can read gzip gets it that way.
$accept = foreach ($k in $Request.Headers.Keys) { if ($k -eq 'Accept-Encoding') { $Request.Headers[$k] } }          # in any case, and it may be missing
if ("$accept" -match '\bgzip\b' -and $answer.Body -is [string] -and $answer.Body.Length -gt 4000) {
    $out = [IO.MemoryStream]::new(); $zip = [IO.Compression.GZipStream]::new($out, [IO.Compression.CompressionLevel]::Fastest)
    $bytes = [Text.Encoding]::UTF8.GetBytes($answer.Body); $zip.Write($bytes, 0, $bytes.Length); $zip.Dispose()
    $answer.Body = [byte[]]$out.ToArray(); $answer.Headers['Content-Encoding'] = 'gzip'; $answer.Headers['Vary'] = 'Accept-Encoding'
}
Push-OutputBinding -Name Response -Value ([HttpResponseContext]$answer)
