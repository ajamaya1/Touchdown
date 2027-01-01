# The relay prepares itself with the real steps, a pretend Azure, and nothing written anywhere. Run with PowerShell 7.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"; . "$root\Dev\New-TestCertificate.ps1"
Set-StrictMode -Off
Import-Module "$root\Relay\Modules\Touchdown.Relay" -Force
$mod = Get-Module Touchdown.Relay; $pki = New-TestIntunePki
$kept = @{}; foreach ($n in 'TOUCHDOWN_TIMEZONE', 'TOUCHDOWN_STORAGE', 'TOUCHDOWN_RECORDS', 'TOUCHDOWN_VAULT', 'TOUCHDOWN_INTUNE_CA', 'IDENTITY_ENDPOINT', 'IDENTITY_HEADER') { $kept[$n] = [Environment]::GetEnvironmentVariable($n) }
$env:TOUCHDOWN_TIMEZONE = 'UTC'; $env:TOUCHDOWN_STORAGE = 'store'; $env:TOUCHDOWN_RECORDS = 'recs'; $env:TOUCHDOWN_VAULT = 'vault'; $env:IDENTITY_ENDPOINT = 'http://localhost/msi'; $env:IDENTITY_HEADER = 'x'
$env:TOUCHDOWN_INTUNE_CA = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((@($pki.Ca | ForEach-Object { $_.ExportCertificatePem() }) -join "`n")))
& $mod {
    $script:Asked = [Collections.Generic.List[string]]::new(); $script:Down = $false
    function script:Invoke-RestMethod {
        param($Uri, $Method = 'Get', $Headers, $Body, $ContentType, $TimeoutSec, $OperationTimeoutSeconds, [switch]$SkipHttpErrorCheck, $StatusCodeVariable, $ResponseHeadersVariable)
        $script:Asked.Add("$Method $Uri"); if ($script:Down) { throw 'no answer' }
        if ($Uri -like 'http://localhost/msi*') { return [pscustomobject]@{ access_token = 'T'; expires_on = [DateTimeOffset]::UtcNow.AddHours(8).ToUnixTimeSeconds() } }
        if ($StatusCodeVariable) { Set-Variable $StatusCodeVariable 404 -Scope 1 }
    }
    function script:Invoke-WebRequest { param($Uri, $Method = 'Get', $Headers, $Body, $ContentType, $TimeoutSec, [switch]$SkipHttpErrorCheck) $script:Asked.Add("$Method $Uri"); if ($script:Down) { throw 'no answer' }; [pscustomobject]@{ StatusCode = 404; RawContentStream = [IO.MemoryStream]::new(); Headers = @{} } }
}
function Reset-Warm { & $mod { $script:Asked.Clear(); $script:Tokens.Clear(); $script:HookCache = $null; $script:TrustedCa = $null; $script:Down = $false; (Get-TdStore 'Health').Data = $null }; [AppDomain]::CurrentDomain.SetData('Touchdown.Warm', $null) }
if (-not ('HttpResponseContext' -as [type])) { Add-Type 'public class HttpResponseContext { public object StatusCode {get;set;} public object Body {get;set;} public string ContentType {get;set;} public System.Collections.IDictionary Headers {get;set;} }' }
function Push-OutputBinding { param($Name, $Value) $global:TdWarmAnswer = $Value }
function Import-Module { }          # it is there already, with the pretend Azure in it
function Send-Warm { $global:TdWarmAnswer = $null; $script:Said = "$(& "$root\Relay\Warm\run.ps1" -Request $null *>&1)"; "$($global:TdWarmAnswer.StatusCode) $($global:TdWarmAnswer.Body)" }

Describe 'Getting the relay ready' {
    It 'gets the three tokens, and asks the table, the queues and the alert places, and only reads' {
        Reset-Warm; $bad = @(& $mod { Initialize-TdRelay }); Assert-Equal $bad.Count 0 ($bad -join ' / '); $a = @(& $mod { $script:Asked.ToArray() })
        Assert-Equal @($a -like '*/msi*').Count 3 ($a -join ' / '); foreach ($x in '*store.table.core*', '*store.queue.core*touchdown-notify*', '*store.queue.core*touchdown-history*', '*vault*') { Assert-True (@($a -like $x).Count -gt 0) $x }
        Assert-Equal @($a -notlike 'Get *').Count 0 ($a -join ' / '); Assert-True ($null -eq (& $mod { (Get-TdStore 'Health').Data })) 'not counted as a report, and not as a refused one'
    }
    It 'answers 200 and does the work once, also when Azure asks many times' {
        Reset-Warm; Assert-Equal (Send-Warm) '200 OK'; Assert-True ($Said -match 'Ready for reports after \d+ s\.$') $Said; $n = & $mod { $script:Asked.Count }; Assert-True ($n -gt 5)
        Assert-Equal (Send-Warm) '200 OK'; Assert-Equal (& $mod { $script:Asked.Count }) $n
    }
    It 'says which version the code is, from the file in the package and not from the setting' {
        $f = "$root\Relay\Modules\Touchdown.Relay\VERSION"; if (Test-Path $f) { throw 'this file belongs in the package only' }; $was = $env:TOUCHDOWN_VERSION; $env:TOUCHDOWN_VERSION = '9.9.9'
        try {
            [IO.File]::WriteAllText($f, "1.2.3`n"); Reset-Warm; Assert-Equal (Send-Warm) '200 OK' 'the version is never in the answer'; Assert-True ($Said -match '^Running Touchdown 1\.2\.3\. Ready for reports after \d+ s\.$') $Said
            [IO.File]::WriteAllText($f, '<b>'); Assert-Equal (Get-TdCodeText) $null
        } finally { Remove-Item $f -ErrorAction SilentlyContinue; $env:TOUCHDOWN_VERSION = $was }
        Assert-Equal (Get-TdCodeText) $null; Assert-True ((Get-Content "$root\Relay\Watch\run.ps1" -Raw) -match 'Get-TdCodeText') 'and every 15 minutes'
    }
    It 'answers 200 as well when nothing can be reached, and says what was not prepared' { Reset-Warm; & $mod { $script:Down = $true }; Assert-Equal (Send-Warm) '200 OK'; Assert-True ($Said -match 'Not prepared: the token for Graph \(no answer\); the table') $Said; Assert-True ($Said -notmatch 'made-up report|certificate check') $Said }
    It 'uses one set of tokens for every copy of the module in the process' {
        Reset-Warm; [void](& $mod { Get-TdToken 'https://storage.azure.com/' })
        $ps = [powershell]::Create(); try { $other = $ps.AddScript({ param($r) Import-Module "$r\Relay\Modules\Touchdown.Relay"; & (Get-Module Touchdown.Relay) { $script:Tokens['https://storage.azure.com/'].Token } }).AddArgument($root).Invoke() } finally { $ps.Dispose() }; Assert-Equal "$other" 'T'
    }
    It 'is the address Azure asks for while the relay starts' {
        $t = Get-Content "$root\Azure\azuredeploy.json" -Raw; $route = (Get-Content "$root\Relay\Warm\function.json" -Raw | ConvertFrom-Json).bindings[0].route
        Assert-Equal ([regex]::Matches($t, "'WEBSITE_WARMUP_PATH', 'value', '/$route'").Count) 1; Assert-True ($t -notmatch 'WEBSITE_WARMUP_STATUSES') 'an app without this function, such as before its first upload, must start too'
    }
}
Reset-Warm; foreach ($n in $kept.Keys) { [Environment]::SetEnvironmentVariable($n, $kept[$n]) }
