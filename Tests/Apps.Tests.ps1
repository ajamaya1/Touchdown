# The apps in Intune for the Configurator. Run with PowerShell 7. Graph is a stand-in: nothing is ever asked from the real one.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"
Set-StrictMode -Off
Import-Module "$root\Relay\Modules\Touchdown.Relay" -Force
$mod = Get-Module Touchdown.Relay; $node = (Get-Command node -ErrorAction SilentlyContinue).Source
$keepHost = $env:WEBSITE_HOSTNAME; $env:WEBSITE_HOSTNAME = 'touchdown-live-ab12.azurewebsites.net'
$sendReal = & $mod { ${function:script:Send-TdAppRequest} }
& $mod {
    $script:Asked = [Collections.Generic.List[object]]::new(); $script:Say = @{}; $script:Me = 'admin'
    function script:Get-TdToken { param($Resource) $script:TokenFor = $Resource; 'SECRET-TOKEN' }
    function script:Get-TdAdmin { param($Request) [pscustomobject]@{ Code = $(if ($script:Me -eq 'admin') { 200 } elseif ($script:Me) { 403 } else { 401 }); Message = 'Only an admin can do this.'; Id = $(if ($script:Me) { '11111111-1111-1111-1111-111111111111' } else { '' }); Role = $script:Me; Through = '' } }
    function script:Start-Sleep { param($Seconds) $script:Slept += $Seconds; (Get-TdStore 'AppsPause').Data = $null }
    function script:Send-TdAppRequest {
        param($Uri, $Token, $Seconds, $Body)
        $script:Asked.Add([pscustomobject]@{ Uri = $Uri; Body = $Body; Seconds = $Seconds }); $k = $Uri -replace '^https://graph\.microsoft\.com'; $a = $script:Say[$k]; if ($a -is [Collections.Queue]) { $a = $a.Dequeue() }
        if ($null -eq $a) { return [pscustomobject]@{ Code = 404; Text = ''; Retry = 0 } }
        if ($a -is [int]) { return [pscustomobject]@{ Code = $a; Text = ''; Retry = 0 } }
        if ($a['code']) { return [pscustomobject]@{ Code = $a.code; Text = ''; Retry = [int]$a['retry'] } }
        [pscustomobject]@{ Code = 200; Text = $(if ($a['raw']) { $a.raw } else { $a | ConvertTo-Json -Depth 12 }); Retry = 0 }
    }
}
$first = '/beta/deviceAppManagement/mobileApps?$select=id,displayName,publisher,isAssigned'
function Id { param([int]$N) 'a0000000-0000-4000-8000-{0:d12}' -f $N }
function App { param([int]$N, $Type, $Name, $More = @{}) $a = @{ "@odata.type" = "#microsoft.graph.$Type"; id = (Id $N); displayName = $Name; publisher = "Contoso IT"; isAssigned = $true }; foreach ($k in $More.Keys) { $a[$k] = $More[$k] }; $a }
function Reset-Graph {
    param([hashtable]$Say = @{})
    & $mod { param($s) $script:Say = $s; $script:Asked.Clear(); $script:Slept = 0; $script:Me = 'admin'; foreach ($n in 'Apps', 'AppsPause') { (Get-TdStore $n).Data = $null } } $Say
}
function Get-Asked { @(& $mod { $script:Asked.ToArray() }) }
$page = @{ 'x-touchdown' = '1'; 'content-type' = 'application/json'; origin = 'https://touchdown-live-ab12.azurewebsites.net' }
function Ask { param($Sent = @{}, $Headers = $page)
    $r = [pscustomobject]@{ Headers = $Headers; RawBody = $(if ($Sent -is [string]) { $Sent } else { $Sent | ConvertTo-Json -Depth 5 }) }
    $all = @(& $mod { param($r) Invoke-TdApps $r } $r *>&1); $script:Log = ($all | Where-Object { $_ -isnot [hashtable] }) -join "`n"; $a = $all | Where-Object { $_ -is [hashtable] }; $script:Http = $a.StatusCode; $script:Body = $a.Body; $a.Body | ConvertFrom-Json
}
function Rule { param($Kind, $More) @{ '@odata.type' = "#microsoft.graph.win32LobApp$($Kind)Rule"; ruleType = 'detection' } + $More }
function Win32 { param([object[]]$Rules, $Own = 'system') App 1 'win32LobApp' 'One' @{ rules = @($Rules); installExperience = @{ runAsAccount = $Own } } }
function Check { param($App) & $mod { param($a) Get-TdAppCheck ($a | ConvertTo-Json -Depth 12 | ConvertFrom-Json -AsHashtable) } $App }
function Text { param($Check) if ($Check) { ($Check.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ' ' } }
$code = '{7C1E0A52-3B4D-4F6A-9D21-5E8F0B6A1C34}'
$png = [byte[]](0x89, 0x50, 0x4E, 0x47, 13, 10, 26, 10, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, 0, 0, 0, 64, 0, 0, 0, 64) + [byte[]]::new(40)

try {
Describe 'How an app in Intune is checked' {
    It 'takes a product code, with and without a version' {
        $c = Check (Win32 (Rule ProductCode @{ productCode = $code; productVersionOperator = 'notConfigured'; productVersion = $null })); Assert-Equal "$($c.need) $(Text $c.check) $($c.late)" "ready type=msi code=$code False"
        $c = Check (Win32 (Rule ProductCode @{ productCode = $code; productVersionOperator = 'greaterThanOrEqual'; productVersion = '4.2' })); Assert-Equal "$($c.need) $(Text $c.check)" "ready type=msi code=$code minVersion=4.2"
        $c = Check (Win32 (Rule ProductCode @{ productCode = $code; productVersionOperator = 'equal'; productVersion = '4.2' })); Assert-Equal $c.need 'confirm'; Assert-True ($c.why -match 'exactly version 4\.2')
        foreach ($op in 'lessThan', 'lessThanOrEqual', 'greaterThan', 'notEqual') { $c = Check (Win32 (Rule ProductCode @{ productCode = $code; productVersionOperator = $op; productVersion = '4.2' })); Assert-Equal "$($c.need) $($c.check)" 'fill ' $op; Assert-True $c.why }
        Assert-Equal (Check (Win32 (Rule ProductCode @{ productCode = 'nonsense'; productVersionOperator = 'notConfigured' }))).need 'fill'
    }
    It 'takes a file or a folder, and looks where a 32-bit program would' {
        $file = { param($more, $own = 'system') Check (Win32 (Rule FileSystem (@{ path = '%ProgramFiles%\Contoso\VPN'; fileOrFolderName = 'vpn.exe'; operationType = 'exists'; operator = 'notConfigured'; comparisonValue = $null; check32BitOn64System = $false } + @{} | ForEach-Object { foreach ($k in $more.Keys) { $_[$k] = $more[$k] }; $_ })) $own) }
        Assert-Equal (Text (& $file @{}).check) 'type=file path=%ProgramFiles%\Contoso\VPN\vpn.exe'
        Assert-Equal (Text (& $file @{ check32BitOn64System = $true }).check) 'type=file path=%ProgramFiles(x86)%\Contoso\VPN\vpn.exe'
        Assert-Equal (Text (& $file @{ path = 'C:\Program Files\Contoso\'; check32BitOn64System = $true }).check) 'type=file path=C:\Program Files\Contoso\vpn.exe'
        Assert-Equal (Text (& $file @{ operationType = 'version'; operator = 'greaterThanOrEqual'; comparisonValue = '4.2.0.1' }).check) 'type=file path=%ProgramFiles%\Contoso\VPN\vpn.exe minVersion=4.2.0.1'
        Assert-Equal (& $file @{ operationType = 'version'; operator = 'equal'; comparisonValue = '4.2' }).need 'confirm'
        foreach ($bad in @{ operationType = 'modifiedDate' }, @{ operationType = 'createdDate' }, @{ operationType = 'sizeInMB' }, @{ operationType = 'doesNotExist' }, @{ operationType = 'somethingNew' }, @{ operationType = 'version'; operator = 'lessThan'; comparisonValue = '4' }, @{ operationType = 'version'; operator = 'equal'; comparisonValue = '4.2-beta' },
            @{ path = '\\server\share' }, @{ path = '%ProgramFiles%\..\x' }, @{ path = '%TEMP%' }, @{ path = 'C:\a*' }, @{ path = '%WinDir%\System32'; check32BitOn64System = $true }, @{ path = '' }, @{ fileOrFolderName = '' }, @{ path = '%LocalAppData%\Contoso' }) {
            $c = & $file $bad; Assert-Equal "$($c.need)$($c.check)" 'fill' ($bad | ConvertTo-Json -Compress); Assert-True $c.why
        }
        $c = & $file @{ path = '%LocalAppData%\Contoso' } 'user'; Assert-Equal "$($c.need) $($c.late)" 'ready True'
    }
    It 'takes a registry setting, and never guesses which part of the registry' {
        $reg = { param($more, $own = 'system') $r = @{ keyPath = 'HKEY_LOCAL_MACHINE\SOFTWARE\Contoso'; valueName = 'Installed'; operationType = 'exists'; operator = 'notConfigured'; comparisonValue = $null; check32BitOn64System = $false }; foreach ($k in $more.Keys) { $r[$k] = $more[$k] }; Check (Win32 (Rule Registry $r) $own) }
        $c = & $reg @{}; Assert-Equal "$(Text $c.check) $($c.late)" 'type=registry path=HKLM:\SOFTWARE\Contoso name=Installed True'
        Assert-Equal (Text (& $reg @{ valueName = ''; check32BitOn64System = $true }).check) 'type=registry path=HKLM:\SOFTWARE\WOW6432Node\Contoso'
        Assert-Equal (& $reg @{ keyPath = 'HKLM\SOFTWARE\WOW6432Node\Contoso'; check32BitOn64System = $true }).check.path 'HKLM:\SOFTWARE\WOW6432Node\Contoso'
        Assert-Equal (& $reg @{ keyPath = "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$code"; check32BitOn64System = $true }).check.path "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\$code"
        Assert-Equal (& $reg @{ operationType = 'string'; operator = 'equal'; comparisonValue = 'yes' }).check.equals 'yes'; Assert-Equal (& $reg @{ operationType = 'integer'; operator = 'equal'; comparisonValue = '1' }).check.equals '1'
        foreach ($bad in @{ operationType = 'doesNotExist' }, @{ operationType = 'version'; operator = 'equal'; comparisonValue = '1' }, @{ operationType = 'string'; operator = 'notEqual'; comparisonValue = 'x' }, @{ operationType = 'integer'; operator = 'greaterThan'; comparisonValue = '1' }, @{ operationType = 'integer'; operator = 'equal'; comparisonValue = '01' },
            @{ valueName = ''; operationType = 'string'; operator = 'equal'; comparisonValue = 'x' }, @{ keyPath = 'HKEY_USERS\.DEFAULT\x' }, @{ keyPath = 'HKLM\SOFTWARE\Policies\Contoso'; check32BitOn64System = $true }, @{ keyPath = 'HKLM\SOFTWARE\Con*' }, @{ keyPath = 'HKEY_CURRENT_USER\Software\Contoso' }) {
            $c = & $reg $bad; Assert-Equal "$($c.need)$($c.check)" 'fill' ($bad | ConvertTo-Json -Compress); Assert-True $c.why
        }
        Assert-Equal (& $reg @{ keyPath = 'HKEY_CURRENT_USER\Software\Contoso' } 'user').check.path 'HKCU:\Software\Contoso'
        $text = { param($v) & $reg @{ operationType = 'string'; operator = 'equal'; comparisonValue = $v } }; $long = 'a b ' * 50
        Assert-Equal (& $text $long).check.equals.Length 200; $c = & $text "$long+"; Assert-Equal "$($c.need)$($c.check)" 'fill'; Assert-True ($c.why -match 'very long value' -and $c.why -notmatch 'a b a')
    }
    It 'asks the admin about a registry value that looks like a license key' {
        $key = { param($v) Rule Registry @{ keyPath = 'HKLM\SOFTWARE\Contoso'; valueName = 'Serial'; operationType = 'string'; operator = 'equal'; comparisonValue = $v; check32BitOn64System = $false } }
        foreach ($v in 'AB12C-DE34F-GH56I-JK78L-MN90P', 'ABCDE-FGHIJ-KLMNO', '1234-5678-9012', 'ab12 cd34 ef56', '0f8fad5bd9cb469fa16570867728950e', 'QUJDREVGMTIzNDU2Nzg5MA==') { $c = Check (Win32 (& $key $v)); Assert-Equal "$($c.need) $($c.check.equals) $($c.late)" "confirm $v True"; Assert-True ($c.why -match 'looks like a license key' -and -not $c.why.Contains($v)) }
        foreach ($v in '1', 'yes', '24.1.0.5', '2026-12-31', 'Installed by IT', 'ContosoVpnInstalled', 'C:\Program Files\Contoso', $code) { $c = Check (Win32 (& $key $v)); Assert-Equal "$($c.need) $($c.check.equals)" "ready $v" }
        $c = Check (Win32 (& $key 'AB12-CD34-EF56'), (& $key '1')); Assert-Equal $c.need 'choose'; Assert-True ($c.choices[0].why -match 'license key'); Assert-Equal $c.choices[1].why ''
    }
    It 'never takes a script, and lets the admin choose when there are several' {
        $script1 = Rule PowerShellScript @{ scriptContent = 'U0VDUkVUU0NSSVBU'; enforceSignatureCheck = $false; operationType = 'notConfigured' }; $msi = Rule ProductCode @{ productCode = $code; productVersionOperator = 'notConfigured' }; $file = Rule FileSystem @{ path = 'C:\Contoso'; fileOrFolderName = 'a.exe'; operationType = 'exists' }
        $c = Check (Win32 $script1); Assert-Equal $c.need 'fill'; Assert-True ($c.why -match 'with a script'); Assert-True (($c | ConvertTo-Json -Depth 8) -notmatch 'U0VD')
        $c = Check (Win32 $msi, $script1, $file); Assert-Equal "$($c.need) $($c.choices.Count) $($c.check)" 'choose 2 '; Assert-True ($c.why -match 'checks 3 things and wants all.+1 of them cannot'); Assert-True (($c | ConvertTo-Json -Depth 8) -notmatch 'U0VD')
        $c = Check (Win32 $script1, $script1); Assert-Equal "$($c.need) $($c.choices.Count)" 'fill 0'
        # A requirement is not a detection rule, and the older names of the beta mean the same.
        $need = $file.Clone(); $need.ruleType = 'requirement'; Assert-Equal (Check (Win32 $msi, $need)).need 'ready'; Assert-Equal (Check (Win32 @())).need 'fill'
        $old = App 1 'win32LobApp' 'One' @{ detectionRules = @(@{ '@odata.type' = '#microsoft.graph.win32LobAppFileSystemDetection'; path = 'C:\Contoso'; fileOrFolderName = 'a.exe'; detectionType = 'version'; operator = 'greaterThanOrEqual'; detectionValue = '2.0' }) }; Assert-Equal (Text (Check $old).check) 'type=file path=C:\Contoso\a.exe minVersion=2.0'
    }
    It 'knows line-of-business apps, and says what Intune does not tell about the others' {
        Assert-Equal (Text (Check (App 1 'windowsMobileMSI' 'A' @{ productCode = $code; productVersion = '2.0'; ignoreVersionDetection = $true })).check) "type=msi code=$code"
        $c = Check (App 1 'windowsMobileMSI' 'A' @{ productCode = $code; productVersion = '2.0'; ignoreVersionDetection = $false }); Assert-Equal "$($c.need) $($c.check.minVersion)" 'confirm 2.0'
        $c = Check (App 1 'windowsUniversalAppX' 'A' @{ identityName = 'Contoso.TimeSheet' }); Assert-Equal "$($c.need) $(Text $c.check)" 'ready type=appx name=Contoso.TimeSheet'; Assert-Equal (Check (App 1 'windowsUniversalAppX' 'A' @{ identityName = '*' })).need 'fill'
        $c = Check (App 1 'winGetApp' 'A' @{ packageIdentifier = '9NBLGGH4NNS1' }); Assert-Equal "$($c.need) $($c.check) $($c.kind)" 'fill  appx'; Assert-True (($c | ConvertTo-Json) -notmatch '9NBL')
        $c = Check (App 1 'officeSuiteApp' 'A'); Assert-Equal "$($c.need) $(Text $c.check)" 'confirm type=app name=Microsoft 365 Apps*'; Assert-True ($c.why -match 'Touchdown itself')
        Assert-Equal (Check (App 1 'windowsMicrosoftEdgeApp' 'A')).need 'fill'
        $start = [IO.File]::ReadAllText("$root\touchdown.starter.json"); Assert-True ($start.Contains('"Microsoft 365 Apps*"')) 'the same check as the starter checklist'
    }
}

Describe 'The list' {
    It 'gives every Windows app of every page, and nothing else about them' {
        $more = "https://graph.microsoft.com/beta/deviceAppManagement/mobileApps?`$skiptoken=2"
        Reset-Graph @{ $first = @{ value = @((App 2 'win32LobApp' "Zed`u{202E}  App`n" @{ installCommandLine = 'setup.exe /key=SECRET'; notes = 'SECRET' }), (App 3 'iosStoreApp' 'Phone'), (App 4 'webApp' 'Link'), @{ id = 'nonsense'; '@odata.type' = '#microsoft.graph.win32LobApp'; displayName = 'x' }); '@odata.nextLink' = $more }; ($more -replace '^https://[^/]+') = @{ value = @((App 5 'winGetApp' 'Alpha <b>' @{ isAssigned = $false }), (App 2 'win32LobApp' 'Twice')) } }
        $a = Ask; Assert-Equal "$($a.state) $($a.whole) $(($a.apps | ForEach-Object { "$($_.name)|$($_.type)|$($_.assigned)" }) -join ',')" 'ok True Alpha <b>|store|False,Zed App|win32|True'
        Assert-Equal ($a.apps[0].PSObject.Properties.Name -join ' ') 'id name publisher type assigned'; Assert-True ($script:Body -notmatch 'SECRET|graph\.microsoft'); Assert-True ($script:Log -match '^AUDIT \S+ 1{8}\S+ apps read the list$') $script:Log
        Assert-Equal (& $mod { $script:TokenFor }) 'https://graph.microsoft.com'
    }
    It 'shares the list, and makes a new one only when asked and not too often' {
        Reset-Graph @{ $first = @{ value = @(App 2 'win32LobApp' 'One') } }; [void](Ask); [void](Ask); [void](Ask @{ again = $true }); Assert-Equal (Get-Asked).Count 1
        & $mod { (Get-TdStore 'Apps').Data.ReadyUtc = [DateTime]::UtcNow.AddSeconds(-60) }; [void](Ask); Assert-Equal (Get-Asked).Count 1; [void](Ask @{ again = $true }); Assert-Equal (Get-Asked).Count 2
        & $mod { (Get-TdStore 'Apps').Data.ReadyUtc = [DateTime]::UtcNow.AddSeconds(-301) }; [void](Ask); Assert-Equal (Get-Asked).Count 3
    }
    It 'says busy while somebody else gets the list, and does not get it too' {
        Reset-Graph @{ $first = @{ value = @(App 2 'win32LobApp' 'One') } }; $gate = & $mod { $script:AppsWait = 0.1; (Get-TdStore 'Apps').Gate }; [void]$gate.Wait(0)
        try {
            foreach ($s in @{}, @{ again = $true }, @{ id = (Id 2) }, @{ icons = @(Id 2) }) { $a = Ask $s; Assert-Equal "$($script:Http) $($a.state) $($a.seconds) $($a.reading)" '200 busy 10 True' }; Assert-Equal (Get-Asked).Count 0; Assert-Equal $gate.CurrentCount 0
            & $mod { (Get-TdStore 'Apps').Data = @{ Apps = @(); Whole = $true; ReadyUtc = [DateTime]::UtcNow } }; Assert-Equal (Ask).state 'ok' 'a list that is there needs no waiting'
        } finally { [void]$gate.Release(); & $mod { $script:AppsWait = 10 } }
        Reset-Graph @{ $first = @{ value = @(App 2 'win32LobApp' 'One') } }; Assert-Equal (Ask).state 'ok'; Assert-Equal $gate.CurrentCount 1; Reset-Graph @{ $first = @{ code = 500 } }; Assert-Equal (Ask).state 'down'; Assert-Equal $gate.CurrentCount 1 'also free again after a problem'
    }
    It 'stops at its limits' {
        $q = [Collections.Queue]::new(); 1..30 | ForEach-Object { $q.Enqueue(@{ value = @(App $_ 'win32LobApp' "App $_"); '@odata.nextLink' = "https://graph.microsoft.com$first" }) }
        Reset-Graph @{ $first = $q }; $a = Ask; Assert-Equal "$($a.whole) $($a.apps.Count) $((Get-Asked).Count)" 'False 20 20'
        foreach ($bad in 'https://evil.example/beta/deviceAppManagement/mobileApps?x', 'https://graph.microsoft.com.evil.example/beta/deviceAppManagement/mobileApps?x', 'https://graph.microsoft.com/beta/users?x') { Reset-Graph @{ $first = @{ value = @(); '@odata.nextLink' = $bad } }; Assert-Equal (Ask).state 'down' $bad; Assert-Equal (Get-Asked).Count 1; Assert-True ($script:Log -notmatch 'evil') }
        Reset-Graph @{ $first = @{ value = @() } }; $a = Ask; Assert-Equal "$($a.state) $($a.apps.Count) $($script:Body -match '"apps":\[\]')" 'ok 0 True'
    }
}

Describe 'When Graph says no' {
    It 'tells a missing right from a server that does not answer' {
        foreach ($c in @(401, 'permission'), @(403, 'permission'), @(500, 'down'), @(0, 'down'), @(-1, 'down'), @(302, 'down')) { Reset-Graph @{ $first = @{ code = $c[0] } }; if ($c[0] -eq 0) { & $mod { param($f) $script:Say[$f] = 0 } $first }; $a = Ask; Assert-Equal "$($script:Http) $($a.state)" "200 $($c[1])" $c[0]; Assert-True ($script:Log -match 'could not be read' -and $script:Log -notmatch 'SECRET') $script:Log }
        Reset-Graph @{ $first = @{ raw = 'not json' } }; Assert-Equal (Ask).state 'down'
        # After a "no" the next question gets a new sign-in, in case the right was just given. And a "no" is not kept.
        Reset-Graph @{ $first = @{ code = 403 } }; & $mod { $script:Tokens['https://graph.microsoft.com'] = @{ Token = 'old'; Expires = [DateTimeOffset]::UtcNow.AddHours(5) } }; [void](Ask); Assert-Equal (& $mod { $script:Tokens.ContainsKey('https://graph.microsoft.com') }) 'False'
        & $mod { param($f) $script:Say[$f] = @{ value = @() } } $first; Assert-Equal (Ask).state 'ok'
    }
    It 'waits as long as Graph asks' {
        $q = [Collections.Queue]::new(); $q.Enqueue(@{ code = 429; retry = 3 }); $q.Enqueue(@{ value = @(App 2 'win32LobApp' 'One') }); Reset-Graph @{ $first = $q }; Assert-Equal (Ask).state 'ok'; Assert-True ((& $mod { $script:Slept }) -in 2, 3)
        Reset-Graph @{ $first = @{ code = 429; retry = 90 } }; $a = Ask; Assert-Equal $a.state 'busy'; Assert-True ($a.seconds -in 89, 90); $a = Ask; Assert-Equal "$($a.state) $((Get-Asked).Count)" 'busy 1' 'nobody asks Graph again before that'
        Reset-Graph @{ $first = @{ code = 429 } }; $a = Ask; Assert-True ($a.state -eq 'busy' -and $a.seconds -ge 29) 'without a number half a minute'
        Reset-Graph @{ $first = @{ code = 503; retry = 60 } }; Assert-Equal (Ask).state 'busy'
    }
    It 'never writes the sign-in or the words of an error in the log' {
        Reset-Graph; $was = & $mod { ${function:script:Get-TdToken} }
        try { & $mod { function script:Get-TdToken { throw 'x SECRET-TOKEN x' } }; Assert-Equal (Ask).state 'down'; Assert-True ($script:Log -notmatch 'SECRET') $script:Log } finally { & $mod { param($w) Set-Item function:script:Get-TdToken $w } $was }
        $was = & $mod { ${function:script:Read-TdAppList} }
        try { & $mod { function script:Read-TdAppList { throw 'x SECRET-TOKEN x' } }; Assert-Equal (Ask).state 'down'; Assert-True ($script:Log -notmatch 'SECRET') $script:Log } finally { & $mod { param($w) Set-Item function:script:Read-TdAppList $w } $was }
    }
    It 'really stops at the time and the size, and never follows a redirect' -Skip:(-not $node) {
        $server = "$TestDrive\graph.mjs"; [IO.File]::WriteAllText($server, @'
import http from 'node:http'; const s = http.createServer((q, r) => { const p = q.url;
  if (p === '/ok') return r.end(JSON.stringify({ got: q.headers.authorization, method: q.method })); if (p === '/move') { r.writeHead(302, { location: '/ok' }); return r.end(); }
  if (p === '/slow') { r.writeHead(200); r.write('{'); return; } if (p === '/wait') { r.writeHead(429, { 'retry-after': '7' }); return r.end('SECRET'); } if (p === '/date') { r.writeHead(503, { 'retry-after': new Date(Date.now() + 60000).toUTCString() }); return r.end(); }
  if (p === '/big') { r.writeHead(200); const b = Buffer.alloc(1 << 20, 32); let n = 0; const go = () => { if (n++ < 20 && !r.destroyed) r.write(b, go); else r.end(); }; return go(); } r.writeHead(404); r.end(); });
s.listen(+process.argv[2], '127.0.0.1');
'@)
        $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop(); $run = Start-Process $node -ArgumentList "`"$server`"", $port -PassThru -WindowStyle Hidden
        try {
            $send = { param($p, $sec = 10, $body) & $mod { param($f, $at, $p, $sec, $body) $was = $script:AppsAt; $script:AppsAt = $at; try { & $f -Uri "$at$p" -Token 't0k' -Seconds $sec -Body $body } finally { $script:AppsAt = $was } } $sendReal "http://127.0.0.1:$port" $p $sec $body }
            for ($i = 0; $i -lt 50 -and (& $send '/ok').Code -ne 200; $i++) { Start-Sleep -Milliseconds 100 }
            Assert-Equal (& $send '/ok').Text '{"got":"Bearer t0k","method":"GET"}'; Assert-True ((& $send '/ok' 10 '{}').Text -match 'POST'); Assert-Equal (& $send '/move').Code 302
            $w = [Diagnostics.Stopwatch]::StartNew(); Assert-Equal (& $send '/slow' 1).Code 0; Assert-True ($w.Elapsed.TotalSeconds -lt 5) 'also when the answer begins and never ends'
            $a = & $send '/wait'; Assert-Equal "$($a.Code) $($a.Retry) $($a.Text)" '429 7 '; Assert-True ((& $send '/date').Retry -in 58..61); Assert-Equal (& $send '/big').Code -1
            Assert-Throws { & $mod { param($f) & $f -Uri 'https://graph.microsoft.com.evil.example/x' -Token 't0k' } $sendReal } '*not its own*'
        } finally { Stop-Process -Id $run.Id -ErrorAction SilentlyContinue }
    }
}

Describe 'One app and its picture' {
    $list = @{ value = @((App 2 'win32LobApp' 'One'), (App 3 'win32LobApp' 'Two')) }; $one = "/beta/deviceAppManagement/mobileApps/$(Id 2)"; $who = "/v1.0/deviceAppManagement/mobileApps/$(Id 2)/assignments"
    It 'gives the check and if it is required, and never a group or a command' {
        $app = App 2 'win32LobApp' 'One' @{ installCommandLine = 'SECRET'; rules = @(Rule ProductCode @{ productCode = $code; productVersionOperator = 'notConfigured' }) }
        $for = { param($intent, $type = 'groupAssignmentTarget') @{ value = @(@{ intent = $intent; target = @{ '@odata.type' = "#microsoft.graph.$type"; groupId = 'SECRET' } }) } }
        foreach ($c in @((& $for 'required'), 'True'), @((& $for 'available'), 'False'), @((& $for 'required' 'exclusionGroupAssignmentTarget'), 'False'), @(@{ value = @() }, 'False'), @(500, '')) {
            Reset-Graph @{ $first = $list; $one = $app; $who = $c[0] }; $a = (Ask @{ id = (Id 2) }); Assert-Equal "$($a.state) $($a.app.need) $($a.app.required)" "ok ready $($c[1])"; Assert-True ($script:Body -notmatch 'SECRET')
            Assert-Equal ([regex]::Matches($script:Log, "(?m)^AUDIT \S+ 1{8}\S+ apps looked up $(Id 2)\r?$").Count) 1 $script:Log
        }
        Reset-Graph @{ $first = $list; $who = @{ value = @() } }; Assert-Equal (Ask @{ id = (Id 2) }).state 'gone'
        Reset-Graph @{ $first = $list }; Assert-Equal (Ask @{ id = (Id 9) }).state 'gone'; Assert-True ($script:Log -notmatch 'looked up'); Assert-Equal (Get-Asked).Count 1 'only what is on the list is looked up'
    }
    It 'shows only small PNG and JPEG pictures' {
        $icon = { param([byte[]]$b, $type = 'image/png') & $mod { param($i) ConvertTo-TdAppIcon $i } @{ type = $type; value = [Convert]::ToBase64String($b) } }
        Assert-True ((& $icon $png 'text/html') -clike 'data:image/png;base64,iVBOR*')
        $jpeg = { param([int]$w, [int]$h, $mark = 0xC0, $before = @(0xFF, 0xE0, 0, 4, 1, 2)) [byte[]](@(0xFF, 0xD8) + $before + @(0xFF, $mark, 0, 17, 8, ($h -shr 8), ($h -band 255), ($w -shr 8), ($w -band 255)) + @(3) * 40) }
        foreach ($b in (& $jpeg 64 64), (& $jpeg 2048 2048), (& $jpeg 64 64 0xC2), (& $jpeg 64 64 0xC0 @(0xFF, 0xFF, 0xDB, 0, 3, 1))) { Assert-True ((& $icon $b) -clike 'data:image/jpeg;*') }
        # Too wide, too high, nothing at all, a size only inside another part, one that comes too late, and one that never comes.
        foreach ($b in (& $jpeg 2049 64), (& $jpeg 64 2049), (& $jpeg 65535 65535 0xC2), (& $jpeg 0 64), (& $jpeg 64 0), (& $jpeg 9000 64 0xC0 (@(0xFF, 0xE1, 0, 11) + @(0xFF, 0xC0, 0, 17, 8, 0, 64, 0, 64))), (& $jpeg 64 64 0xC4), (& $jpeg 64 64 0xC0 @(0xFF, 0xDA, 0, 3, 1)), (& $jpeg 64 64 0xC0 @(0xFF, 0xE0, 0, 0)), ([byte[]](@(0xFF, 0xD8) + @(0xFF) * 60)), ([byte[]](@(0xFF, 0xD8, 0xFF, 0xE0, 0xFF, 0xFF) + @(0) * 60))) { Assert-Equal (& $icon $b) '' }
        $wide = [byte[]]$png.Clone(); $wide[17] = 1
        foreach ($b in [Text.Encoding]::UTF8.GetBytes('<svg xmlns="http://www.w3.org/2000/svg" onload="alert(1)"></svg>'), ([Text.Encoding]::UTF8.GetBytes('GIF89a') + [byte[]]::new(40)), $png[0..10], $wide, ($png + [byte[]]::new(210KB))) { Assert-Equal (& $icon $b) '' }
        Assert-Equal (& $mod { ConvertTo-TdAppIcon $null }) ''; Assert-Equal (& $mod { ConvertTo-TdAppIcon @{ value = '***' } }) ''
    }
    It 'gets pictures ten at a time in one request' {
        $batch = '/beta/$batch'; $pic = @{ type = 'image/png'; value = [Convert]::ToBase64String($png) }
        Reset-Graph @{ $first = $list; $batch = @{ responses = @(@{ id = (Id 2); status = 200; body = @{ id = (Id 2); largeIcon = $pic; installCommandLine = 'SECRET' } }, @{ id = (Id 3); status = 429; headers = @{ 'Retry-After' = '44' } }, @{ id = (Id 8); status = 200; body = @{ largeIcon = $pic } }) } }
        $a = Ask @{ icons = @((Id 2), (Id 3), (Id 7)) }; Assert-Equal ($a.icons.PSObject.Properties.Name -join ' ') (Id 2); Assert-True ($a.icons.(Id 2) -clike 'data:image/png*'); Assert-True ($script:Body -notmatch 'SECRET')
        $sent = ((Get-Asked)[1].Body | ConvertFrom-Json).requests; Assert-Equal ($sent.id -join ' ') "$(Id 2) $(Id 3)"; Assert-Equal $sent[0].url "/deviceAppManagement/mobileApps/$(Id 2)?`$select=id,largeIcon"; Assert-True ((Ask @{ id = (Id 2) }).state -eq 'busy') 'the wait counts for everything'
        foreach ($bad in @(), @('x'), @(1..11 | ForEach-Object { Id $_ })) { [void](Ask @{ icons = $bad }); Assert-Equal $script:Http 400 }
    }
}

Describe 'Who may ask' {
    It 'answers only an admin, and only our own page' {
        foreach ($m in @('', 401), @('viewer', 403)) { Reset-Graph @{ $first = @{ value = @() } }; & $mod { param($m) $script:Me = $m } $m[0]; [void](Ask); Assert-Equal $script:Http $m[1]; Assert-Equal (Get-Asked).Count 0 }
        foreach ($k in 'x-touchdown', 'origin', 'content-type') { Reset-Graph @{ $first = @{ value = @() } }; $h = $page.Clone(); $h.Remove($k); [void](Ask @{} $h); Assert-Equal $script:Http 403 $k; Assert-Equal (Get-Asked).Count 0 }
        $h = $page.Clone(); $h.origin = 'https://evil.example'; [void](Ask @{} $h); Assert-Equal $script:Http 403
        [void](Ask "{`"id`":`"$('a' * 3000)`"}"); Assert-Equal $script:Http 403 'too big'
        foreach ($bad in 'x', '[]', '{"id":"../users"}', '{"id":{"a":1}}') { [void](Ask $bad); Assert-Equal $script:Http 400 $bad; Assert-Equal (Get-Asked).Count 0 }
    }
}
} finally { $env:WEBSITE_HOSTNAME = $keepHost; Remove-Module Touchdown.Relay -ErrorAction SilentlyContinue }
