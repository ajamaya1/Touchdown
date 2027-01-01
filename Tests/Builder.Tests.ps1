# The pretend server for the pages, its made-up alerts, and news on the live page. Run with PowerShell 7. The Settings page itself is tested in BuilderPage.Tests.ps1.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"
Set-StrictMode -Off
$node = (Get-Command node -ErrorAction SilentlyContinue).Source
$page = [IO.File]::ReadAllText("$root\LiveView\Builder\index.html"); $board = [IO.File]::ReadAllText("$root\LiveView\Page\index.html")
# The nine alerts as the pretend server has them. They were made by the real Get-TdMessage from a made-up run.
$sampleText = [IO.File]::ReadAllText("$root\Dev\sample-alerts.json"); $sample = $sampleText | ConvertFrom-Json -DateKind String
$hideNames = 'applications', 'afterSignIn', 'scripts', 'security', 'policy', 'timing', 'computer'

Describe 'Made-up alerts and news' {
    It 'has a made-up example of all nine, with a name on every group' {
        Assert-Equal ($sample.PSObject.Properties.Name -join ' ') 'started provisioned continued completed problems overdue failed quiet accepted declined'
        foreach ($t in $sample.PSObject.Properties) { foreach ($v in 'full', 'plain') { foreach ($g in $t.Value.$v.Groups) { Assert-True ($g.Key -cin 'overview', 'attention' -or $g.Key -cin $hideNames) "$($t.Name) $($g.Title)" } } }
        foreach ($m in [regex]::Matches($sampleText, '[\w.-]+@[\w.-]+|https://[\w.-]+')) { Assert-True ($m.Value -match 'contoso\.example$|^https://intune\.microsoft\.com$') $m.Value }
    }
    It 'keeps the record link and the reason when an instant update comes without them' -Skip:(-not $node) {
        $code = [regex]::Match($board, '(?s)// <merge>.*?// </merge>').Value + @'

const at = '2026-12-19T15:05:00Z', no = (recordId, timeUtc = at, type = 'declined') => ({ type, timeUtc, recordId }), run = (lastSeq, decision, log) => ({ runId: 'a', startedUtc: at, lastSeq, newsSeq: lastSeq, at: 0, decision, ...(log ? { log } : {}) });
const line = (seq, detail) => ({ seq, detail, type: 'declined' }), known = run(5, no('TD-1'), [line(5, 'Why')]);
const push = (d, seq = 6, log = []) => mergePush([known], { run: run(seq, d), log, previousSeq: 5 }, 1).runs[0], out = [];
out.push(push(no('')).decision.recordId, push(no('', '2026-12-19T15:05:00.000Z')).decision.recordId, push(no('', '2026-12-19T16:00:00Z')).decision.recordId === '', push(no('', at, 'accepted')).decision.recordId === '', push(no(''), 6, [line(5, '')]).log[0].detail, known.decision.recordId);
const early = { ...run(6, no(''), [line(6, '')]), at: 2 };
out.push(mergeLoad([early], [run(5, no('TD-1'))], 1)[0].decision.recordId, mergeLoad([early], [run(6, no('TD-2'), [line(6, 'Why')])], 1)[0].log[0].detail, mergeLoad([early], [run(6, no('TD-2'))], 1)[0].decision.recordId);
console.log(out.join(' '));
'@
        Assert-Equal ($code | & $node -) 'TD-1 TD-1 true true Why TD-1 TD-1 Why TD-2'
    }
    It 'has scripts without mistakes' -Skip:(-not $node) {
        foreach ($t in $page, $board) { $f = "$TestDrive\page.js"; [IO.File]::WriteAllText($f, [regex]::Match($t, '(?s)<script>(.*)</script>').Groups[1].Value); $said = & $node --check $f 2>&1; Assert-Equal $LASTEXITCODE 0 "$said" }
        $said = & $node --check "$root\Dev\Start-DevBuilder.mjs" 2>&1; Assert-Equal $LASTEXITCODE 0 "$said"
    }
}

Describe 'Pretend server' {
    It 'answers like the real one, for an admin and for a viewer' -Skip:(-not $node) {
        $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop()
        $run = Start-Process $node -ArgumentList "`"$root\Dev\Start-DevBuilder.mjs`"", $port -PassThru -WindowStyle Hidden
        try {
            $at = "http://127.0.0.1:$port"; $safe = @{ 'x-touchdown' = '1'; Origin = $at }
            for ($i = 0; $i -lt 100; $i++) { try { [void](Invoke-WebRequest "$at/api/me" -TimeoutSec 1); break } catch { Start-Sleep -Milliseconds 100 } }
            $ask = { param($Path, $Body, $Headers = $safe) if ($Body) { Invoke-WebRequest "$at$Path" -Method Post -Body ($Body | ConvertTo-Json -Depth 20) -ContentType 'application/json' -Headers $Headers -SkipHttpErrorCheck } else { Invoke-WebRequest "$at$Path" -SkipHttpErrorCheck -MaximumRedirection 0 -ErrorAction SilentlyContinue } }
            $me = (& $ask '/api/me').Content | ConvertFrom-Json; Assert-Equal $me.role 'admin'; Assert-Equal (($me.PSObject.Properties.Name | Sort-Object) -join ' ') 'name role'
            $b = (& $ask '/api/builder').Content | ConvertFrom-Json; $b.checklist.brand.title = 'New'
            Assert-Equal (& $ask '/api/builder/publish' @{ checklist = $b.checklist; etag = $b.etag } @{ Origin = $at }).StatusCode 403
            Assert-Equal (& $ask '/api/builder/publish' @{ checklist = $b.checklist; etag = $b.etag }).StatusCode 200
            Assert-Equal (& $ask '/api/builder/publish' @{ checklist = $b.checklist; etag = $b.etag }).StatusCode 409
            Assert-Equal (& $ask '/api/builder/access' @{ access = @{ people = @() } }).StatusCode 400
            Assert-Equal (& $ask '/api/builder/access' @{ access = $b.access; etag = 'old' }).StatusCode 409; Assert-Equal (& $ask '/api/builder/access' @{ access = $b.access; etag = $b.accessEtag }).StatusCode 200
            Assert-True ((& $ask '/live/data').Content -match 'TD-2026.*my manager')
            $v = $b.versions[0]; Assert-True $v.current; Assert-Equal (& $ask "/api/builder/version?name=$($v.name)").StatusCode 200
            $a = '/api/builder/alerts'; $l = (& $ask $a).Content | ConvertFrom-Json; Assert-Equal @($l.places).Count 3; Assert-True $l.ready; Assert-Equal @($l.samples.PSObject.Properties).Count 10
            $new = @{ name = 'New'; kind = 'slack'; types = @('failed'); details = $true; hide = @() }; $link = 'https://hooks.slack.com/services/T000/B000/made-up'
            Assert-Equal (& $ask $a @{ place = $new; link = $link; etag = $l.etag } @{ Origin = $at }).StatusCode 403; Assert-Equal (& $ask $a @{ place = $new; link = $link; etag = 'old' }).StatusCode 409
            foreach ($bad in 'http://hooks.slack.com/services/x', 'https://evil.example/services/x', '') { $w = & $ask $a @{ place = $new; link = $bad; etag = $l.etag }; Assert-Equal $w.StatusCode 400; Assert-True ($w.Content -notmatch 'evil') }
            $w = & $ask $a @{ place = $new; link = $link; etag = $l.etag }; Assert-Equal $w.StatusCode 200; $s = $w.Content | ConvertFrom-Json; Assert-Equal $s.id 'slack-new'; Assert-True ("$($w.Content)$((& $ask $a).Content)" -notmatch 'hooks\.|T000') 'the link never comes back'
            Assert-Equal (& $ask "$a/test" @{ id = 'slack-new' }).StatusCode 202; Assert-Equal (& $ask "$a/test" @{ id = 'slack-new' }).StatusCode 429
            Assert-Equal @(((& $ask "$a/remove" @{ id = 'slack-new'; etag = $s.etag }).Content | ConvertFrom-Json).places).Count 3
            [void](& $ask '/builder?alerts=old'); Assert-True ((& $ask $a).Content | ConvertFrom-Json).old
            [void](& $ask '/live?as=viewer')
            Assert-Equal ((& $ask '/api/me').Content | ConvertFrom-Json).role 'viewer'
            foreach ($p in '/api/builder', '/api/builder/alerts', '/record/TD-202612-00000000000000000002') { Assert-Equal (& $ask $p).StatusCode 403 $p }
            Assert-Equal (& $ask '/api/builder/publish' @{ checklist = $b.checklist; etag = 'x' }).StatusCode 403
            Assert-True ((& $ask '/live/data').Content -notmatch 'TD-2026|my manager'); Assert-Equal (& $ask '/builder').StatusCode 302
        } finally { Stop-Process -Id $run.Id -ErrorAction SilentlyContinue }
    }
}
