# The health check, line by line, with a pretend Azure, Entra and Intune. Run with PowerShell 7.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"
Set-StrictMode -Off
foreach ($f in 'Lib\Touchdown.Build.ps1', 'Azure\Touchdown.Deploy.ps1', 'Azure\Touchdown.Alerts.ps1', 'Azure\Touchdown.Checklist.ps1', 'Azure\Touchdown.Health.ps1', 'Azure\Touchdown.Setup.ps1') { . "$root\$f" }
$realQuery = ${function:Invoke-TdLogQuery}
. "$PSScriptRoot\SetupFakes.ps1"
function Get-Finding { param([string]$Like) $r = Get-TdRelayApp; $script:All = @(Get-TdHealth -Relay $r -Root $root); $f = @($script:All | Where-Object Text -match $Like); if ($f.Count -ne 1) { throw "$($f.Count) lines say '$Like': $($script:All.Text -join ' / ')" }; $f[0] }
function Assert-Finding { param([string]$Like, [string]$Mark, [string]$Fix = '') $f = Get-Finding $Like; Assert-Equal $f.Mark $Mark $f.Text; if ($Fix -and $f.Fix -notmatch $Fix) { throw "The advice is: $($f.Fix)" } }

Describe 'Health' {
    It 'has a line for everything, and nothing but OK when all is well' {
        Reset-Fake -Installed -Version $fakeRel; $script:IntuneScripts = @(@{ id = 's'; displayName = 'Touchdown'; runAsAccount = 'system'; runAs32Bit = $false; assignments = @(@{ id = 'g' }) })
        $r = @(Get-TdHealth -Relay (Get-TdRelayApp) -Root $root); Assert-Equal @($r | Where-Object Mark -ne 'OK').Count 0 (@($r | Where-Object Mark -ne 'OK').Text -join ' / '); Assert-Equal $r.Count 16
        foreach ($w in 'relay is running', 'live view is running', 'no start that was broken off', 'on a TV is off', "Touchdown $fakeRelX", 'certificates', 'checklist is online', 'Alert places', 'stuck', 'last computer reported', 'refused', 'on the list', 'only read devices and group tags', 'No script left access', 'records cannot be changed.+not locked.+no delete lock', 'script is in Intune') { Assert-Equal @($r | Where-Object Text -match $w).Count 1 $w }; Assert-Equal $script:Writes.Count 0
    }
    It 'fails when the relay does not ask for a certificate, does not answer or misses a part' {
        Reset-Fake -Installed; $script:CertOn = $false; Assert-Finding 'does not ask for a certificate' 'FAIL' 'Never turn this off'
        Reset-Fake -Installed; $script:Web.relay = 0; Assert-Finding 'relay does not answer.+no answer' 'FAIL'; Reset-Fake -Installed; $script:Web.relay = 503; Assert-Finding 'HTTP 503' 'FAIL'
        Reset-Fake -Installed; $script:Web.live = 200; Assert-Finding 'opens without a sign-in' 'FAIL'
    }
    It 'fails when Azure answers but our code does not run' {
        foreach ($a in @('relay', 'relay'), @('live', 'live view')) { Reset-Fake -Installed; $script:Dead = @($a[0]); Assert-Finding "Azure answers for the $($a[1]), but Touchdown in it is not running" 'FAIL' "Restart touchdown-$($a[0])-"; Assert-Equal @($script:All | Where-Object Text -match "$($a[1]) is running").Count 0 }
    }
    It 'says when Azure broke off a start, from the log of both apps' {
        $line = { param($Hours, $Text, $Seconds = 0) "$([DateTime]::UtcNow.AddHours(-$Hours).AddSeconds($Seconds).ToString('yyyy-MM-ddTHH:mm:ss')).9568493Z $Text" }
        $probe = 'Site startup probe failed after 230.0339829 seconds.'; $stop = 'Failed to start site. Revert by stopping site.'
        # Two lines for one moment, one that is too old, the old error that Azure repeats for hours, and a start that somebody stopped.
        $repeat = 'State: Starting, Action: WarmUpProbeSucceeded, LastError: ContainerTimeout, LastErrorTimestamp: 01/01/2027 07:39:26, LastErrorDetails: Container did not respond to startup probe on port 80 within the expected time limit of 230s.'
        $log = @('2027_01_01_x_docker.log:', (& $line 200 $probe), (& $line 30 $probe), (& $line 30 $stop 7), (& $line 5 $probe), (& $line 5 $stop 2), (& $line 4 $repeat), (& $line 3 'State: Stopping, Action: CancellingStartup, LastError: SiteStartupCancelled'))
        $day = [DateTime]::UtcNow.AddHours(-5).ToString('yyyy-MM-dd HH:')
        foreach ($end in "`n", "`r`n") { Reset-Fake -Installed; $script:StartLog.relay = $log -join $end; Assert-Finding "broke off a start in the last 7 days: the relay 2 times, last on ${day}\d\d UTC\. .+send them later" 'WARN' 'Update or Repair' }
        $script:StartLog.live = & $line 1 $stop; $script:Settings.WEBSITES_CONTAINER_START_TIME_LIMIT = '600'; Assert-Finding 'the relay 2 times, .+; the live view 1 time, ' 'WARN' 'If it happens again, .+B2'; Assert-Equal $script:Writes.Count 0
        Reset-Fake -Installed; $script:StartLog.live = $null; Assert-Finding 'The last starts could not be checked' 'WARN' 'not allowed'; Reset-Fake -Installed; $script:StartLog.relay = ''; Assert-Finding 'The last starts could not be checked' 'WARN' 'no log of the relay'
    }
    It 'only misses a part when Azure and the app itself both do not have it' {
        Reset-Fake -Installed; $script:Behind = 'WallTvs', 'Watch'; Assert-Finding 'live view is running' 'OK'; Assert-Finding 'relay is running' 'OK'
        $script:NotThere = 'WallTvs', 'Watch'; Assert-Finding 'Parts of the live view are missing: WallTvs' 'FAIL' 'Update or Repair'; Assert-Finding 'Parts of the relay are missing: Watch' 'FAIL'
    }
    It 'reads the sign-in settings, because our own 401 proves nothing' {
        $good = { $id = $fakeCompany; @{ platform = @{ enabled = $true }; globalValidation = @{ requireAuthentication = $true; unauthenticatedClientAction = 'RedirectToLoginPage'; excludedPaths = @() }; identityProviders = @{ azureActiveDirectory = @{ registration = @{ clientId = 'app-id'; openIdIssuer = "https://login.microsoftonline.com/$id/v2.0" }; validation = @{ allowedAudiences = @('app-id') } } } } }
        try {
            foreach ($x in @({ $s.platform.enabled = $false }, 'sign-in is off'), @({ $s.globalValidation.requireAuthentication = $false }, 'let through'), @({ $s.globalValidation.unauthenticatedClientAction = 'AllowAnonymous' }, 'let through'), @({ $s.globalValidation.excludedPaths = @('/live') }, 'should not be: /live'), @({ $s.globalValidation.excludedPaths = @('/tv') }, 'should not be: /tv'), @({ $s.identityProviders.azureActiveDirectory.registration.openIdIssuer = 'https://login.microsoftonline.com/common/v2.0' }, 'one company'), @({ $s.identityProviders.azureActiveDirectory.validation.allowedAudiences = @('other') }, 'another app')) {
                Reset-Fake -Installed; $s = & $good; . $x[0]; $script:SignInSet = $s; Assert-Finding $x[1] 'FAIL' 'Update or Repair'
            }
            Reset-Fake -Installed; $script:Settings['TOUCHDOWN_TV'] = 'on'; $s = & $good; $s.globalValidation.excludedPaths = @('/tv', '/tv-code', '/tv-data'); $script:SignInSet = $s; Assert-Finding 'live view is running' 'OK'; Assert-Finding 'Only digital signage for TVs opens' 'OK'
        } finally { $script:SignInSet = $null }
    }
    It 'fails when people sign in with another company, or an address of the relay needs no certificate' {
        try { Reset-Fake -Installed; $s = (Invoke-AzRestMethod -Path '/x/config/authsettingsV2/list').Content | ConvertFrom-Json -AsHashtable; $s = $s.properties; $s.identityProviders.azureActiveDirectory.registration.openIdIssuer = 'https://login.microsoftonline.com/99999999-9999-4999-8999-999999999999/v2.0'; $script:SignInSet = $s; Assert-Finding 'another company \(99999999' 'FAIL' 'Update or Repair' } finally { $script:SignInSet = $null }
        Reset-Fake -Installed; $script:OpenPaths = '/health'; Assert-Finding 'certificate at these addresses: /health' 'FAIL' 'Update or Repair'
    }
    It 'looks at the own name too' {
        Reset-Fake -Installed; $script:Settings.TOUCHDOWN_LIVE_URL = 'https://touchdown.contoso.example'; Assert-Finding 'Its own name is touchdown\.contoso\.example' 'OK'; function Get-TdWebCode { param($Uri, $Method) if ($Uri -like '*contoso.example*') { 0 } elseif ($Uri -like '*relay*') { 403 } else { 401 } }; Assert-Finding 'not answer at its own name' 'FAIL' 'CustomDomain'
    }
    It 'reports rights in Entra that Touchdown did not give' {
        Reset-Fake -Installed; $script:AppRights.relay = 'read', 'tags', 'write'; Assert-Finding 'more rights in Entra.+DeviceManagementServiceConfig\.ReadWrite\.All' 'FAIL' 'Enterprise applications'; Reset-Fake -Installed; $script:AppRights.live = @('read'); Assert-Finding 'touchdown-live-\w+ has DeviceManagementManagedDevices' 'FAIL'; Reset-Fake -Installed; $script:AppRights.live = @('apps'); Assert-Finding 'live view may only read apps there' 'OK'; Reset-Fake -Installed; $script:AppRights.relay = 'read', 'tags', 'apps'; Assert-Finding 'touchdown-relay-\w+ has DeviceManagementApps' 'FAIL'
    }
    It 'reports access that a stopped script left, and not that of one that runs' {
        $left = { param($Hours) $at = "/subscriptions/$fakeSub2/resourceGroups/rg-touchdown/providers/Microsoft.KeyVault/vaults/touchdown-$script:Sfx"; @{ id = "$at/providers/Microsoft.Authorization/roleAssignments/x"; properties = @{ scope = $at; principalId = 'id-sam'; description = $script:RightNote; createdOn = [DateTime]::UtcNow.AddHours(-$Hours).ToString('o') } } }
        Reset-Fake -Installed; $script:LeftRights = @(& $left 30); Assert-Finding 'left 1 right behind' 'WARN' 'Update or Repair'; Assert-True ((Get-TdHealthText $script:All 'x') -match 'sam@contoso'); Assert-Equal @((Get-TdHealthText $script:All 'x' -NoNames) -match 'sam@').Count 0; $script:LeftRights = @(& $left 1); Assert-Finding 'No script left access' 'OK'
        $script:LeftRights = @(& $left 1); $script:LeftRights[0].properties.Remove('createdOn'); Assert-Finding 'left 1 right behind' 'WARN' 'does not say since when'
    }
    It 'says which stronger protection of the records is off' { Reset-Fake -Installed; $script:RecordLocks = @('touchdown-records'); $f = Get-Finding 'records cannot be changed'; Assert-Equal $f.Mark 'OK'; Assert-True ($f.Text -match 'not locked' -and $f.Text -notmatch 'delete lock') $f.Text }
    It 'compares the setting with the version the running relay says it is' {
        $say = { param($Text, $Minutes = 5) @{ TimeGenerated = [DateTime]::UtcNow.AddMinutes(-$Minutes).ToString('o'); Message = $Text } }
        Reset-Fake -Installed -Version $fakeRel; Assert-Finding "The relay runs Touchdown $fakeRelX\. This folder has the same" 'OK'
        foreach ($m in 'INFORMATION: Running Touchdown 1.2.0. Ready for reports after 12 s.', 'Running Touchdown 1.2.0.') { $script:Runs = & $say $m; Assert-Finding "Azure is set to Touchdown $fakeRelX, but the relay runs 1\.2\.0\. An update stopped halfway" 'WARN' 'Update or Repair' }
        # No line, like an older relay; a line that is not ours; and one from before the last start.
        foreach ($r in @{}, (& $say 'Refused: x. Issuer: Running Touchdown 1.2.0.'), (& $say 'Running Touchdown 1.2.0-x')) { $script:Runs = $r; Assert-Finding 'It could not be confirmed that the relay runs it' 'WARN' 'first 20 minutes' }
        $start = { param($Minutes) "$([DateTime]::UtcNow.AddMinutes(-$Minutes).ToString('yyyy-MM-ddTHH:mm:ss')).1234567Z Site started." }
        foreach ($v in '1.2.0', $fakeRel) { $script:Runs = & $say "Running Touchdown $v." 30; $script:StartLog.relay = & $start 10; Assert-Finding 'could not be confirmed that the relay runs it' 'WARN'; $script:StartLog.relay = & $start 29; Assert-True (@(Get-TdHealth -Relay (Get-TdRelayApp) -Root $root | Where-Object Text -match 'could not be confirmed that the relay').Count -eq 0) 'the relay says it just before Azure does' }
        Assert-Equal $script:Writes.Count 0
    }
    It 'warns about another version, both ways' { Reset-Fake -Installed -Version '1.1.9'; Assert-Finding "Azure has Touchdown 1\.1\.9, and this folder has $fakeRelX" 'WARN' "Update to $fakeRelX"; Reset-Fake -Installed -Version '99.0.0'; Assert-Finding "the older $fakeRelX" 'WARN'; Reset-Fake -Installed -Version ''; Assert-Finding 'an older Touchdown' 'WARN' }
    It 'counts the days of the certificates' {
        $set = { param($Pem) $script:Settings.TOUCHDOWN_INTUNE_CA = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Pem)) }
        Reset-Fake -Installed; & $set ($global:TdFakePem + "`n" + (New-FakeCa 41 'Short')); Assert-Finding 'One of the 2 Intune certificates runs out in 4[01] days' 'WARN' 'Export-IntuneCa'
        & $set (New-FakeCa -2 'Old'); Assert-Finding 'no Intune certificate that still counts' 'FAIL'; & $set ''; Assert-Finding 'no Intune certificate that still counts' 'FAIL'
    }
    It 'looks at the checklist the way a computer does' {
        Reset-Fake -Installed; $script:Blobs.Remove('touchdown.json'); Assert-Finding 'no checklist online\. Computers use the one inside' 'WARN' 'Make the script'; $script:Tags['touchdown-setup'] = 'started'; Assert-Finding 'first setup did not finish' 'FAIL' 'continues'
        Reset-Fake -Installed; $c = Get-FakeText 'touchdown.json' | ConvertFrom-Json; $c.items[0].fix.open = @('C:\Windows\System32\calc.exe'); Set-FakeBlob 'touchdown.json' ($c | ConvertTo-Json -Depth 30); Assert-Finding 'Computers refuse the online checklist' 'FAIL' 'Configurator'
        Reset-Fake -Installed; $script:Blobs.Remove('builtin.json'); Assert-Finding 'built-in one to compare it with is not' 'WARN'
    }
    It 'sees missing alert places, links that are gone and messages that are stuck' {
        Reset-Fake -Installed; $script:Places = @(); Assert-Finding 'No alert places' 'WARN'
        Reset-Fake -Installed; $script:Places = @([pscustomobject]@{ id = 'a'; name = 'HR'; kind = 'teams'; broken = $true }, [pscustomobject]@{ id = 'b'; name = 'Mail'; kind = 'email' }); Assert-Finding '1 alert place has no link that works: HR' 'FAIL'
        Reset-Fake -Installed; $script:Queues = @{ 'touchdown-notify-poison' = 2; 'touchdown-history-poison' = 1 }; Assert-Finding '2 alerts could not be sent, and 1 batch of history' 'FAIL'; Reset-Fake -Installed; $script:Queues = @{ 'touchdown-notify' = 80 }; Assert-Finding '80 messages are waiting' 'WARN'
    }
    It 'says when the last computer reported, and why one was refused' {
        $q = [regex]::Match([IO.File]::ReadAllText("$root\Azure\Touchdown.Health.ps1"), "'(TouchdownEvents_CL [^']+)'").Groups[1].Value; Assert-True ($q -match 'Good = countif\(EventType == "completed"\) by RunId \|' -and $q -match 'Failed = countif\(Bad > 0 and Good == 0\)') "a setup that failed and finished later is finished: $q"
        Reset-Fake -Installed; Assert-Finding 'reported 2 hours ago\. In 7 days: 14 setups, 1 not finished' 'OK'; $script:Last = $null; Assert-Finding 'No computer has reported' 'WARN'
        $script:Refuse = @{ Times = 1; Message = 'Refused: Not a certificate we trust (PartialChain). Issuer: CN=New CA, O=x' }; Assert-Finding 'refused a computer 1 time in 24 hours.+\(New CA\)' 'WARN' 'Export-IntuneCa'
        $script:Refuse = @{ Times = 2; Message = "Refused: x is not in this tenant's Intune." }; Assert-Finding 'refused a computer 2 times.+not in your Intune' 'WARN' 'just wiped'; foreach ($t in 'tenants', "tenant$([char]0x2019)s", 'tenant&#39;s') { $script:Refuse.Message = "WARNING: Refused: x is not in this $t Intune."; Assert-Finding 'refused a computer 2 times.+not in your Intune' 'WARN' }; $script:Refuse = @{ Times = 2; Message = 'Refused: No certificate was sent.' }; Assert-Finding 'sent no certificate' 'WARN' 'SSL inspection'
    }
    It 'names people who cannot open the live view on the screen, and not in the file' {
        Reset-Fake -Installed; Set-FakeBlob 'access.json' (@{ people = @($script:People) + @{ name = 'kim@contoso.com'; id = 'id-kim'; kind = 'user'; role = 'viewer' } } | ConvertTo-Json -Depth 5); Assert-Finding '1 of the people and groups' 'WARN' 'Add them in Entra'
        Assert-True ((Get-TdHealthText $script:All 'x') -match 'kim@contoso'); Assert-Equal @((Get-TdHealthText $script:All 'x' -NoNames) -match 'kim@').Count 0
        Reset-Fake -Installed; Set-FakeBlob 'access.json' '{"people":[]}'; Assert-Finding 'no Touchdown admin' 'FAIL' 'Set-TouchdownAdmin'
    }
    It 'does not call it a fault when it may not look in Intune, and says what is wrong when it may' {
        Reset-Fake -Installed; Assert-Finding 'not allowed to look in Intune' 'WARN' 'Look yourself'; $one = @{ id = 's'; displayName = 'Touchdown'; runAsAccount = 'system'; runAs32Bit = $false; assignments = @(@{ id = 'g' }) }
        $script:IntuneScripts = @(); Assert-Finding 'no platform script called Touchdown' 'WARN'; $script:IntuneScripts = @($one + @{}); $script:IntuneScripts[0].assignments = @(); Assert-Finding 'not assigned to anyone' 'WARN'
        $script:IntuneScripts = @($one + @{}); $script:IntuneScripts[0].runAsAccount = 'user'; $script:IntuneScripts[0].assignments = @(@{ id = 'g' }); Assert-Finding 'not set up right.+logged on credentials' 'FAIL'
        $script:IntuneScripts = @(@{ id = 's'; displayName = 'Touchdown'; runAsAccount = 'system'; assignments = @(@{ id = 'g' }); scriptContent = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('# Installs Touchdown 1.0.3. Made by')) }); Assert-Finding 'Intune has the script of Touchdown 1\.0\.3\. The last one Setup made is 1\.1\.9' 'WARN'
        Assert-Equal ([uri]'https://graph.microsoft.com/v1.0/../beta/x').AbsoluteUri 'https://graph.microsoft.com/beta/x' 'the way to the beta list'
    }
    It 'does not count a list in the old place when the move is complete' {
        Reset-Fake -Installed; Assert-Finding 'Everyone on the list' 'OK'; Set-FakeBlob 'touchdown-access/moved/access.json' '{"moved":true}'; Assert-Finding 'no Touchdown admin' 'FAIL'
    }
    It 'does not say there is no admin when it may not look' { Reset-Fake -Installed -Locked; Assert-Finding 'The list of people could not be checked' 'WARN' }
    It 'goes on when one check cannot be done' { Reset-Fake -Installed; function Get-TdAlert { throw 'Key Vault said no (HTTP 403). You need the role Key Vault Secrets Officer.' }; Assert-Finding 'The alert places could not be checked' 'WARN' 'Key Vault Secrets Officer'; Assert-Equal $script:All.Count 16 }
    It 'reads rows from the log, and nothing from a table that is not there yet' {
        function Invoke-Arm { $script:Answer }; $script:Answer = [pscustomobject]@{ Code = 200; Data = ('{"tables":[{"columns":[{"name":"A"},{"name":"B"}],"rows":[[1,"x"],[2,"y"]]}]}' | ConvertFrom-Json) }; $r = @(& $realQuery -Group g -Query q); Assert-Equal "$($r.Count) $($r[1].B)" '2 y'
        $script:Answer = [pscustomobject]@{ Code = 400; Data = ('{"error":{"message":"bad","innererror":{"message":"Failed to resolve table"}}}' | ConvertFrom-Json) }; Assert-Equal @(& $realQuery -Group g -Query q).Count 0
        $script:Answer = [pscustomobject]@{ Code = 400; Data = ('{"error":{"message":"bad"}}' | ConvertFrom-Json) }; Assert-Throws { & $realQuery -Group g -Query q } '*did not understand*'
    }
}
