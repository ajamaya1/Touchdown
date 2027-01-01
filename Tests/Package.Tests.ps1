# Building the package, the starter checklist, publishing it, and uploading to Intune. A pretend Azure and Intune. Run with PowerShell 7.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"; . "$root\Lib\Touchdown.Build.ps1"; . "$root\Azure\Touchdown.Checklist.ps1"
$schema = "$root\touchdown.schema.json"; $checks = "$root\Client\Checks"
$starter = New-TdStarterText -Path "$root\touchdown.starter.json" -Company 'Contoso' -HelpDesk 'https://help.contoso.com' -RelayUrl 'https://relay.example/' -Version '1.2.0'

Describe 'Starter checklist' {
    It 'is right as it is: no examples to replace and no policy' {
        Assert-Equal (@(Test-TdConfigText $starter $schema $checks) -join '|') ''; $t = Get-Content "$root\touchdown.starter.json" -Raw; Assert-True ($t -notmatch 'CHANGE-ME|"accept"'); Assert-Equal (($starter | ConvertFrom-Json).items.id -join ',') 'company-portal,onedrive,office,teams'
        Assert-Equal ($starter | ConvertFrom-Json).relayUrl 'https://relay.example'
        Assert-Equal @(Test-TdConfigText (New-TdStarterText -Path "$root\touchdown.starter.json" -Company 'A "quoted" & Co' -RelayUrl 'https://relay.example' -Version '1.2.0') $schema $checks).Count 0 'no help desk'
        Assert-Equal @(Test-TdConfigText $starter $schema $checks $starter).Count 0 'computers take it online too'
    }
}
Describe 'Package' {
    It 'puts the log reader into the sender, and an installer from before this still sees a whole Touchdown' {
        $p = New-TdPackage -Text $starter -Root $root -OutputFolder "$TestDrive\one" -ScriptOnly; $in = "$TestDrive\one\in"; powershell.exe -NoProfile -ExecutionPolicy Bypass -File $p.Script.FullName -ExtractTo $in | Out-Null; Assert-Equal $LASTEXITCODE 0
        Assert-Equal ([IO.File]::ReadAllText("$in\Touchdown.SetupLog.ps1")) "# In Touchdown.Sender.ps1`r`n"; Assert-True ([IO.File]::ReadAllText("$in\Send-Touchdown.ps1") -notmatch 'SetupLog\.ps1'); Assert-Equal @(Get-TdToSign $in | Where-Object Name -eq 'Touchdown.SetupLog.ps1').Count 0 'the note is not signed'; Assert-Equal @(Get-TdToSign $in).Count (@(Get-ChildItem $in -Filter *.ps1 -Recurse).Count - 1)
        # Windows PowerShell gets the same functions and the same values out of the package as out of the project. Only loaded, nothing is started.
        $ask = { param($Dir, $Names) $o = "foreach (`$n in '$($Names -join "','")') { . `"$Dir\`$n`" }; (Get-ChildItem function: | Where-Object { `$_.Name -match '-Td' } | Sort-Object Name | ForEach-Object Name) -join ','; (Get-Variable -Scope Script | Where-Object { `$_.Value -is [string] -or `$_.Value -is [int] -or `$_.Value -is [Collections.IDictionary] } | Where-Object Name -match '^(Shell|Error|Trouble|Ime|Look|Max|Own)' | ForEach-Object { `"`$(`$_.Name)=`$(`$_.Value | ConvertTo-Json -Depth 4 -Compress)`" }) -join ';'"; $f = "$TestDrive\ask.ps1"; [IO.File]::WriteAllText($f, $o); powershell.exe -NoProfile -ExecutionPolicy Bypass -File $f }
        $set = 'Touchdown.Checks.ps1', 'Touchdown.Config.ps1', 'Touchdown.Sender.ps1'; $now = @(& $ask $in $set); $was = @(& $ask "$root\Client" ($set + 'Touchdown.SetupLog.ps1')); Assert-True ($was[0] -match 'Update-TdSetupLog' -and $was[1] -match 'ShellNames=') "$was"; Assert-Equal ($now -join '|') ($was -join '|')
        # The list of files in an installer from before is the same. Without the note it would put its older version back.
        $files = [regex]::Matches([regex]::Match([IO.File]::ReadAllText("$root\Client\Install-Touchdown.ps1"), '(?m)^\$files\s*=(.+)$').Groups[1].Value, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value }; Assert-True ('Touchdown.SetupLog.ps1' -in $files)
        $step = { param($Here, $New) $f = "$TestDrive\step.ps1"; [IO.File]::WriteAllText($f, ". '$root\Client\Touchdown.Checks.ps1'; . '$root\Client\Touchdown.Config.ps1'; Get-TdInstallStep ([pscustomobject]@{ Status = 'Installed'; Version = '$Here' }) '$New' `$true '$root\Client' '$in' @('$($files -join "','")')"); powershell.exe -NoProfile -ExecutionPolicy Bypass -File $f }
        Assert-Equal (& $step '1.2.0' '1.1.0') 'newer'; Assert-Equal (& $step '1.2.0' '1.3.0') 'install' 'an update'; Remove-Item "$in\Touchdown.SetupLog.ps1"; Assert-Equal (& $step '1.2.0' '1.1.0') 'install' 'why the note is there'
        # Signed scripts stay two files, and a sender that loads them another way is never half put together.
        $two = "$TestDrive\two"; [void](New-Item -ItemType Directory $two); foreach ($f in 'Send-Touchdown.ps1', 'Touchdown.Sender.ps1', 'Touchdown.SetupLog.ps1') { Copy-Item "$root\Client\$f" $two }; $log = "$two\Touchdown.SetupLog.ps1"; $send = "$two\Send-Touchdown.ps1"; $good = [IO.File]::ReadAllText($send)
        [IO.File]::WriteAllText($send, $good.Replace('Touchdown.SetupLog.ps1"', 'Other.ps1"')); $threw = try { Join-TdClient $two; '' } catch { "$_" }; Assert-True ($threw -match 'has to load') $threw; Assert-True ((Get-Item $log).Length -gt 1000)
        [IO.File]::WriteAllText($send, $good); [IO.File]::AppendAllText($log, "`r`n# SIG # Begin signature block`r`n"); $h = (Get-FileHash $log).Hash; Join-TdClient $two; Assert-Equal (Get-FileHash $log).Hash $h; Assert-Equal ([IO.File]::ReadAllText($send)) $good
    }
    It 'makes a script Intune takes, with exactly that checklist inside' {
        $p = New-TdPackage -Text $starter -Root $root -OutputFolder "$TestDrive\out" -ScriptOnly; Assert-Equal $p.Version '1.2.0'; Assert-Equal $p.Script.TooBig $false; Assert-Equal (Get-TdBuiltInText $p.Script.FullName) $starter; Assert-True (-not $p.Package); Assert-True (-not (Test-Path "$TestDrive\out\Touchdown.intunewin"))
    }
    It 'leaves the comments out of our own scripts, and nothing else' {
        $r = "$TestDrive\slim"; [void](New-Item -ItemType Directory $r); Copy-Item "$root\Client" $r -Recurse; [void](New-Item -ItemType Directory "$r\Client\Checks" -Force); $mine = "# my own note`r`n`r`n'ok'"; [IO.File]::WriteAllText("$r\Client\Checks\Mine.ps1", $mine)
        $p = New-TdPackage -Text $starter -Root $r -OutputFolder "$r\out" -ScriptOnly; powershell.exe -NoProfile -ExecutionPolicy Bypass -File $p.Script.FullName -ExtractTo "$r\in" | Out-Null; Assert-Equal $LASTEXITCODE 0
        Assert-Equal ([IO.File]::ReadAllText("$r\in\Checks\Mine.ps1")) $mine; $kinds = { param($Text) $k = $e = $null; [void][Management.Automation.Language.Parser]::ParseInput($Text, [ref]$k, [ref]$e); Assert-Equal $e.Count 0; $k }
        $src = { param($Name) [IO.File]::ReadAllText("$root\Client\$Name") -replace '\r?\n', "`r`n" }; $note = 'Touchdown.SetupLog.ps1'          # that one is in Touchdown.Sender.ps1
        foreach ($f in Get-ChildItem "$root\Client" -Filter *.ps1 | Where-Object Name -ne $note) {
            $text = & $src $f.Name; if ($f.Name -eq 'Touchdown.Sender.ps1') { $text += "`r`n" + (& $src $note) } elseif ($f.Name -eq 'Send-Touchdown.ps1') { $text = $text.Replace(". `"`$PSScriptRoot\$note`"", '') }
            $was = & $kinds $text; $now = & $kinds ([IO.File]::ReadAllText("$r\in\$($f.Name)")); $code = { param($k) ($k | Where-Object Kind -notin 'Comment', 'NewLine' | ForEach-Object Text) -join ' ' }
            Assert-Equal (& $code $now) (& $code $was) $f.Name; Assert-True (@($now | Where-Object { $_.Kind -eq 'Comment' -and $_.Text -notmatch '^#requires' }).Count -le 1) "$($f.Name) still has comments"
        }
        $signed = "$TestDrive\signed"; [void](New-Item -ItemType Directory $signed); $text = "# a note`r`n1`r`n# SIG # Begin signature block`r`n# QUJD`r`n# SIG # End signature block`r`n"; [IO.File]::WriteAllText("$signed\a.ps1", $text); Compress-TdClient $signed; Assert-Equal ([IO.File]::ReadAllText("$signed\a.ps1")) $text 'a signed script stays as it is'
        Assert-Equal (Remove-TdComment "'# no comment' # gone`r`n`r`n@'`r`n# stays`r`n'@") "'# no comment'`r`n@'`r`n# stays`r`n'@`r`n"
        Assert-Equal (Remove-TdComment "if (1) {`r`n    'a'`r`n    @'`r`n    stays`r`n'@`r`n}") "if (1) {`r`n'a'`r`n    @'`r`n    stays`r`n'@`r`n}`r`n" 'the spaces at the start of a line too, but not in a text'
        $look = "$TestDrive\look"; [void](New-Item -ItemType Directory $look); Copy-Item "$root\Client\Touchdown.xaml", "$root\Client\touchdown.schema.json" $look; Compress-TdClient $look
        foreach ($f in 'Touchdown.xaml', 'touchdown.schema.json') { Assert-True ((Get-Item "$look\$f").Length -lt (Get-Item "$root\Client\$f").Length) "$f is smaller" }
        $tags = { param($P) @(([xml][IO.File]::ReadAllText($P)).SelectNodes('//*') | ForEach-Object { "$($_.Name) $(@($_.Attributes | ForEach-Object OuterXml) -join ' ') $($_.'#text')" }) -join "`n" }; Assert-Equal (& $tags "$look\Touchdown.xaml") (& $tags "$root\Client\Touchdown.xaml")
        # The icons, read the way Windows PowerShell on the computer reads the file: one character each, not three boxes.
        Assert-True ([IO.File]::ReadAllText("$look\Touchdown.xaml") -notmatch '[^\x00-\x7F]') 'the packed look is plain text'
        $icons = powershell.exe -NoProfile -Command "[xml]`$x = Get-Content -LiteralPath '$look\Touchdown.xaml' -Raw; foreach (`$b in `$x.SelectNodes('//*[local-name()=''Button'']')) { if (`$b.Name -like 'Bar*') { (`$b.Content.ToCharArray() | ForEach-Object { '{0:X4}' -f [int]`$_ }) -join '+' } }"; Assert-Equal ($icons -join ' ') 'E8BB E921'
        # Every rule and every name of a setting is still there. Only the explanations are gone. Written down another way than the packer does it: as a list of paths.
        $list = { param($Path) $out = [Collections.Generic.List[string]]::new(); $go = { param($x, $at) if ($x -is [Collections.IDictionary]) { foreach ($k in $x.Keys) { & $go $x[$k] "$at/$k" }; if (-not $x.Count) { $out.Add("$at={}") } } elseif ($x -is [array]) { for ($n = 0; $n -lt $x.Count; $n++) { & $go $x[$n] "$at/$n" } } else { $out.Add("$at=$($x | ConvertTo-Json -Compress)") } }; & $go (Get-Content $Path -Raw | ConvertFrom-Json -AsHashtable) ''; $out | Sort-Object }
        $whole = @(& $list "$root\Client\touchdown.schema.json"); $small = @(& $list "$look\touchdown.schema.json"); $note = '(?<!/(properties|definitions))/(title|description)="'
        Assert-Equal ($small -join "`n") (($whole | Where-Object { $_ -notmatch $note }) -join "`n"); Assert-True ($small.Count -lt $whole.Count); Assert-Equal @($small -match $note).Count 0
        foreach ($p in 'brand', 'accept') { Assert-True (@($small -match "^/properties/$p/(.*/)?properties/title/type=").Count -ge 1) "the setting $p.title" }
        Assert-Equal (Get-FileHash "$root\Client\touchdown.schema.json").Hash (Get-FileHash $schema).Hash 'the one of the Configurator stays whole'; Assert-True ((Get-Content $schema -Raw) -match '"description": "Name of the policy')
        $n = [Text.Json.Nodes.JsonNode]::Parse('{"title":"a","required":["title"],"properties":{"title":{"description":"b"},"description":{"type":"object","title":"c","properties":{"properties":{"title":"d","enum":["title"]}}}},"oneOf":[{"description":"e"}]}'); Remove-TdSchemaNote $n
        Assert-Equal $n.ToJsonString() '{"required":["title"],"properties":{"title":{},"description":{"type":"object","properties":{"properties":{"enum":["title"]}}}},"oneOf":[{}]}'
        # The computer gives the same answers with the small one.
        $ask = "$TestDrive\ask.ps1"; [IO.File]::WriteAllText($ask, @'
param($Client, $Whole, $Small, $Good)
. "$Client\Touchdown.Checks.ps1"; . "$Client\Touchdown.Config.ps1"
$a = [IO.File]::ReadAllText($Whole) | ConvertFrom-Json; $b = [IO.File]::ReadAllText($Small) | ConvertFrom-Json; $text = [IO.File]::ReadAllText($Good)
$bad = @({ }, { $c.brand.title = '' }, { $c.brand.title = 5 }, { $c.brand.title = 'x' * 90 }, { $c.brand.PSObject.Properties.Remove('title') }, { $c.brand | Add-Member description 'x' }, { $c | Add-Member title 'x' }, { $c | Add-Member accept ([pscustomobject]@{ title = ''; text = 'x' }) -Force }, { $c | Add-Member accept ([pscustomobject]@{ title = 'x'; description = 'y' }) -Force },
    { $c.items = @() }, { $c.items[0].id = 'Not Good!' }, { $c.items[0].check.type = 'nope' }, { $c.items[0].PSObject.Properties.Remove('name') }, { $c.items[0] | Add-Member title 'x' }, { $c.items[0].check | Add-Member extra 1 }, { $c.timing.giveUpHours = 0 }, { $c.timing.giveUpHours = 'x' }, { $c.PSObject.Properties.Remove('brand') }, { $c | Add-Member words ([pscustomobject]@{ nope = 'x' }) -Force }, { $c | Add-Member help 7 -Force })
foreach ($do in $bad) { $c = $text | ConvertFrom-Json; . $do; $x = @(Test-TdSchema $c $a $a) -join '|'; $y = @(Test-TdSchema $c $b $b) -join '|'; if ($x -cne $y) { "DIFFERENT: $do [$x] [$y]" } elseif ($x) { 'bad' } else { 'good' } }
'@); $good = "$TestDrive\good.json"; [IO.File]::WriteAllText($good, $starter)
        $said = @(powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ask "$root\Client" "$root\Client\touchdown.schema.json" "$look\touchdown.schema.json" $good); Assert-Equal @($said -match 'DIFFERENT').Count 0 ($said -join ' '); Assert-Equal $said.Count 20; Assert-Equal $said[0] 'good'; Assert-Equal @($said -eq 'bad').Count 19 ($said -join ' ')
        # A script from before the files were packed as one piece.
        $z = "$TestDrive\old.zip"; [void](New-Item -ItemType Directory "$TestDrive\old"); [IO.File]::WriteAllText("$TestDrive\old\touchdown.json", '{"old":1}'); [IO.Compression.ZipFile]::CreateFromDirectory("$TestDrive\old", $z); [IO.File]::WriteAllText("$TestDrive\old.ps1", "`$data = '$([Convert]::ToBase64String([IO.File]::ReadAllBytes($z)))'`r`n"); Assert-Equal (Get-TdBuiltInText "$TestDrive\old.ps1") '{"old":1}'
    }
    It 'makes the same scripts from files with Windows and with Unix line endings, and they run in Windows PowerShell' {
        # Git keeps the files with Unix line endings, so a ZIP from GitHub can have those.
        $got = @{}; [IO.File]::WriteAllText("$TestDrive\starter.json", $starter)
        $load = "$TestDrive\load.ps1"; [IO.File]::WriteAllText($load, 'param($In) $ErrorActionPreference = "Stop"; foreach ($f in Get-ChildItem $In -Filter *.ps1 -Recurse) { $e = $null; [void][Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$e); if ($e) { $f.Name } }; foreach ($n in "Checks", "Config", "Sender") { . "$In\Touchdown.$n.ps1" }; @(Get-ChildItem function: | Where-Object Name -match "-Td").Count -gt 50')
        foreach ($end in "`r`n", "`n") {
            $kind = if ($end.Length -eq 2) { 'crlf' } else { 'lf' }; $r = "$TestDrive\$kind"; [void](New-Item -ItemType Directory $r); Copy-Item "$root\Client", "$root\Lib" $r -Recurse
            foreach ($f in Get-ChildItem $r -Recurse -File) { [IO.File]::WriteAllText($f.FullName, ([IO.File]::ReadAllText($f.FullName) -replace '\r?\n', $end)) }
            $said = pwsh -NoProfile -Command "`$ErrorActionPreference = 'Stop'; . '$r\Lib\Touchdown.Build.ps1'; [void](New-TdPackage -Text ([IO.File]::ReadAllText('$TestDrive\starter.json')) -Root '$r' -OutputFolder '$r\out' -ScriptOnly)" 2>&1; Assert-Equal $LASTEXITCODE 0 "$kind $said"
            $made = "$r\out\Touchdown-PlatformScript.ps1"; Assert-True ([IO.File]::ReadAllText($made) -notmatch '(?<!\r)\n') "$kind, the script itself"
            $said = powershell.exe -NoProfile -ExecutionPolicy Bypass -File $made -ExtractTo "$r\in" 2>&1; Assert-Equal $LASTEXITCODE 0 "$kind $said"
            $said = powershell.exe -NoProfile -ExecutionPolicy Bypass -File $load "$r\in" 2>&1; Assert-Equal "$said" 'True' $kind
            $got[$kind] = (Get-ChildItem "$r\in" -Recurse -File | Where-Object Name -ne 'touchdown.json' | Sort-Object FullName | ForEach-Object { "$($_.Name) $((Get-FileHash $_.FullName).Hash)" }) -join "`n"
        }
        Assert-True ($got.lf.Length -gt 500); Assert-Equal $got.lf $got.crlf
        # Only line endings may differ. Anything else that would change the code still stops it.
        Assert-Equal (Remove-TdComment "@'`n# stays`n`n  this too`n'@`n# gone`n") "@'`r`n# stays`r`n`r`n  this too`r`n'@`r`n"
        foreach ($end in "`r`n", "`n") { Assert-Throws { Remove-TdComment "`$a = 1$end`$b = -<# two signs #>-`$a$end" } '*would change the script*' }
    }
    It 'never gives a lower version, and a higher one only when something is different' {
        $v = { param($Release, $Text, $Built, $By) Get-TdScriptVersion -Release $Release -Text $Text -BuiltIn $Built -BuiltInRelease $By }; $other = $starter -replace 'Contoso', 'Fabrikam'; $on = { param($n) Set-TdChecklistValue $starter version $n }
        Assert-Equal (& $v '1.2.0' $starter '' '') '1.2.0' 'the first one'; Assert-Equal (& $v '1.3.0' $starter (& $on '1.2.4') '1.2.0') '1.3.0' 'a new release'
        Assert-Equal (& $v '1.2.0' (& $on '1.0.0') (& $on '1.2.4') '1.2.0') '1.2.4' 'the same again'; Assert-Equal (& $v '1.2.0' $other (& $on '1.2.4') '1.2.0') '1.2.5' 'another checklist'
        Assert-Equal (& $v '1.2.1' $starter (& $on '1.2.4') '1.2.0') '1.2.5' 'new code, and the number was past it already'; Assert-Equal (& $v '1.2.0' $starter 'rubbish' '') '1.2.0'
    }
    It 'changes a value also in a checklist that is written in another way' {
        $flat = $starter | ConvertFrom-Json | ConvertTo-Json -Depth 30 -Compress; $x = Set-TdChecklistValue $flat version '2.0.0' | ConvertFrom-Json; Assert-Equal $x.version '2.0.0'; Assert-Equal $x.items.Count 4
        $x = $starter | ConvertFrom-Json; $x.PSObject.Properties.Remove('relayUrl'); Assert-Equal (Set-TdChecklistValue ($x | ConvertTo-Json -Depth 30) relayUrl 'https://a.b' | ConvertFrom-Json).relayUrl 'https://a.b'
    }
    It 'reads the release from the file VERSION' { [IO.File]::WriteAllText("$TestDrive\VERSION", "1.2.3`r`n"); Assert-Equal (Get-TdRelease $TestDrive) '1.2.3'; [IO.File]::WriteAllText("$TestDrive\VERSION", 'soon'); Assert-Equal (Get-TdRelease $TestDrive) '' }
}
Describe 'Upload to Intune' {
    # A copy of the folder with a pretend Intune in place of the real calls. The real build script runs, in its own PowerShell.
    $r = "$TestDrive\repo"; [void](New-Item -ItemType Directory $r); Copy-Item "$root\Build-TouchdownPackage.ps1", $schema, "$root\Lib", "$root\Client" $r -Recurse
    foreach ($f in 'Wingman.Graph.ps1', 'Wingman.AppModel.ps1', 'Wingman.Intune.ps1') { [IO.File]::WriteAllText("$r\Lib\$f", '') }
    [IO.File]::WriteAllText("$r\Lib\Wingman.Intune.ps1", @'
$here = Split-Path $PSScriptRoot
function Connect-MgGraph { if (Test-Path "$here\no-signin") { throw 'The sign-in was cancelled.' }; Add-Content "$here\did.txt" 'signin' }
function Find-WingmanIntuneApp { if (Test-Path "$here\intune.txt") { [pscustomobject]@{ id = 'app-1' } } }
function Invoke-WingmanGraph { param($Method, $Uri) $v = (Get-Content "$here\intune.txt" -Raw).Trim(); [pscustomobject]@{ displayVersion = '1.0.0'; detectionRules = @([pscustomobject]@{ detectionValue = $v }) } }
function New-TdAppBody { @{} }
function Publish-WingmanApp { if (Test-Path "$here\no-upload") { throw 'The upload broke off.' }; Add-Content "$here\did.txt" 'upload'; [pscustomobject]@{ Id = 'app-1' } }
'@)
    $list = "$r\touchdown.json"; $now = { (Get-Content $list -Raw | ConvertFrom-Json).version }
    $go = { param([hashtable]$There = @{}) Remove-Item "$r\intune.txt", "$r\no-signin", "$r\no-upload", "$r\did.txt", "$r\Output", "$r\VERSION" -Recurse -Force -ErrorAction SilentlyContinue; foreach ($k in $There.Keys) { [IO.File]::WriteAllText("$r\$k", $There[$k]) }
        [IO.File]::WriteAllText($list, (Set-TdChecklistValue $starter version '1.0.0')); $script:Say = "$(pwsh -NoProfile -File "$r\Build-TouchdownPackage.ps1" -Upload -TenantId ([guid]::NewGuid()) *>&1)" -replace '\x1b\[[0-9;]*m' -replace '\s+\|?\s*', ' '; $script:Code = $LASTEXITCODE }
    It 'uses the next number when all goes well' { & $go; Assert-Equal $script:Code 0 $script:Say; Assert-Equal (& $now) '1.0.1'; Assert-True ((Get-Content "$r\did.txt") -contains 'upload') }
    It 'does not use up a number when the sign-in or the upload fails' {
        & $go @{ 'no-signin' = '' }; Assert-True ($script:Code -ne 0); Assert-Equal (& $now) '1.0.0'; Assert-True (-not (Test-Path "$r\Output")) 'nothing was built'
        & $go @{ 'no-upload' = '' }; Assert-True ($script:Code -ne 0); Assert-True ($script:Say -match 'broke off') $script:Say; Assert-Equal (& $now) '1.0.0'
    }
    It 'refuses a version that is not higher than the one in Intune, before it builds' {
        foreach ($v in '1.0.1', '1.1.9') { & $go @{ 'intune.txt' = $v }; Assert-True ($script:Code -ne 0) $script:Say; Assert-True ($script:Say -match "Intune has Touchdown $([regex]::Escape($v)) already, and this one is 1\.0\.1" -and $script:Say -match 'Nothing was uploaded') $script:Say; Assert-Equal (& $now) '1.0.0'; Assert-True (-not (Test-Path "$r\Output")) }
    }
    It 'starts at the version of the release when the checklist has an older number' { & $go @{ 'VERSION' = '1.2.0'; 'no-upload' = '' }; Assert-True ($script:Say -match 'Built Touchdown 1\.2\.0') $script:Say }
    It 'checks once more at the upload itself' {
        function Find-WingmanIntuneApp { [pscustomobject]@{ id = 'x' } }; function Invoke-WingmanGraph { @{ displayVersion = '1.0.5'; detectionRules = @(@{ detectionValue = '1.0.4' }) } }; function New-TdAppBody { }
        Assert-Throws { Publish-TdApp -PackagePath 'none' -Version '1.0.5' } '*1.0.5 already*Nothing was uploaded*1.0.6*'; Assert-TdNewerApp '1.0.6' (Get-TdAppInIntune); Assert-TdNewerApp '1.0.0' $null
    }
}
Describe 'Publish a checklist' {
    It 'refuses a picture that is not a PNG, with the same check as the Configurator' {
        # The real script, checking only. An empty Az.Accounts stands in, so this needs no module and reaches nothing.
        $to = "$TestDrive\pictures"; [void](New-Item -ItemType Directory "$to\Az.Accounts" -Force); [IO.File]::WriteAllText("$to\Az.Accounts\Az.Accounts.psm1", ''); [IO.File]::WriteAllText("$to\built.json", $starter)
        $run = { param($Bytes, $Key) $c = $starter | ConvertFrom-Json; $c.brand | Add-Member $Key ('data:image/png;base64,' + [Convert]::ToBase64String([byte[]]$Bytes)) -Force; [IO.File]::WriteAllText("$to\new.json", ($c | ConvertTo-Json -Depth 30))
            $said = (pwsh -NoProfile -Command "`$env:PSModulePath = '$to;' + `$env:PSModulePath; & '$root\Azure\Set-TouchdownChecklist.ps1' -CheckOnly -Path '$to\new.json' -BuiltInPath '$to\built.json'" 2>&1 | Out-String); [pscustomobject]@{ Code = $LASTEXITCODE; Said = $said } }
        $png = 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A; $r = & $run ($png + 1, 2) 'logo'; Assert-Equal $r.Code 0 $r.Said; Assert-True ($r.Said -match 'The checklist is good') $r.Said
        $r = & $run (0xFF, 0xD8, 0xFF, 0xE0, 0, 16, 74, 70, 73) 'logoDark'; Assert-True ($r.Code -ne 0) $r.Said; Assert-True ($r.Said -match 'The logo for dark mode is not a real PNG picture' -and $r.Said -match 'Nothing was published') $r.Said
        foreach ($f in 'Azure\Set-TouchdownChecklist.ps1', 'Azure\Touchdown.Setup.ps1', 'Relay\Modules\Touchdown.Relay\Touchdown.Builder.ps1') { $t = [IO.File]::ReadAllText("$root\$f"); Assert-True ($t -match 'Get-TdPictureProblem' -and $t -notmatch '89-?50-?4E') "$f shares it" }
    }
    It 'leaves the list of allowed sites out, because an older Touchdown would refuse it' {
        Assert-Equal (Remove-TdLinkSite $starter) $starter; $want = $starter | ConvertFrom-Json | ConvertTo-Json -Depth 30 -Compress
        foreach ($with in ($starter -replace '^\{', '{ "linkSites": ["contoso.com", "help.contoso.com"],'), ($starter.TrimEnd().TrimEnd('}').TrimEnd() + ', "linkSites": [] }')) { Assert-Equal @(($with | ConvertFrom-Json).PSObject.Properties['linkSites']).Count 1; Assert-Equal (Remove-TdLinkSite $with | ConvertFrom-Json | ConvertTo-Json -Depth 30 -Compress) $want }
    }
    It 'puts the list of allowed sites back in a script, and keeps the one that is there' {
        $with = $starter -replace '^\{', '{ "linkSites": ["contoso.com"],'; $x = Add-TdLinkSite $starter $with; Assert-Equal (($x | ConvertFrom-Json).linkSites -join ',') 'contoso.com'; Assert-Equal @(Test-TdConfigText $x $schema $checks).Count 0
        Assert-Equal (Add-TdLinkSite $x ($with -replace 'contoso.com', 'other.com')) $x; Assert-Equal (Add-TdLinkSite $starter $starter) $starter; Assert-Equal (Add-TdLinkSite $starter '') $starter
    }
    It 'leaves glass out when it is true, wherever it is, and keeps false' {
        $want = $starter | ConvertFrom-Json | ConvertTo-Json -Depth 30 -Compress; Assert-Equal (Remove-TdGlass $starter) $starter
        foreach ($with in ($starter -replace '"brand"\s*:\s*\{', '"brand": { "glass": true,'), ($starter -replace '("ticketUrl"\s*:\s*"[^"]*")', '$1, "glass" : true')) { Assert-Equal ($with | ConvertFrom-Json).brand.glass $true; Assert-Equal (ConvertTo-TdOnlineText $with | ConvertFrom-Json | ConvertTo-Json -Depth 30 -Compress) $want }
        $off = $starter -replace '"brand"\s*:\s*\{', '"brand": { "glass": false,'; Assert-Equal (ConvertTo-TdOnlineText $off) $off
    }
    $script:Blobs = @{}; $script:Did = [Collections.Generic.List[string]]::new(); $script:Race = $false; $script:Say403 = $false
    function Invoke-TdBlob {
        param($Storage, $Method, $Name, $Container, $Header = @{}, $Body)
        $a = { param($c) [pscustomobject]@{ Code = $c; Bytes = $null; ETag = ''; Who = ''; Release = '' } }; if ($script:Say403) { return & $a 403 }; $b = $script:Blobs[$Name]
        if ($Method -eq 'Get') { if (-not $b) { return & $a 404 }; if ($script:Race) { $b.ETag = 'later' }; return [pscustomobject]@{ Code = 200; Bytes = $b.Bytes; ETag = 'first'; Who = $b.Who; Release = ''; Modified = [DateTime]'2026-12-28T09:00:00' } }
        if (($b -and $Header['If-None-Match']) -or ($Header['If-Match'] -and $Header['If-Match'] -ne $b.ETag)) { return & $a 412 }
        $script:Did.Add($Name); $script:Blobs[$Name] = @{ Bytes = $Body; ETag = 'first'; Who = $Header['x-ms-meta-who'] }; & $a 201
    }
    $text = { param($n) [Text.Encoding]::UTF8.GetString($script:Blobs[$n].Bytes) }
    It 'puts up the first one with its built-in copy' { $r = Publish-TdChecklist -Storage s -Text 'one' -BuiltInText 'built'; Assert-Equal $r.Changed $true; Assert-Equal $r.Copy ''; Assert-Equal ($script:Did -join ',') 'touchdown.json,builtin.json' }
    It 'does nothing for the same one' { $r = Publish-TdChecklist -Storage s -Text 'one' -BuiltInText 'built'; Assert-Equal $r.Changed $false }
    It 'keeps the one before, and who published it' { $script:Blobs['touchdown.json'].Who = 'id-1'; $r = Publish-TdChecklist -Storage s -Text 'two' -BuiltInText 'built'; Assert-True ($r.Copy -match '^history/touchdown-20261228-090000-[0-9a-f]{8}\.json$') $r.Copy; Assert-Equal (& $text $r.Copy) 'one'; Assert-Equal $script:Blobs[$r.Copy].Who 'id-1'; Assert-Equal (& $text 'touchdown.json') 'two' }
    It 'never replaces a built-in one with a checklist that was only compared with itself' { [void](Publish-TdChecklist -Storage s -Text 'three' -BuiltInText 'three' -Same); Assert-Equal (& $text 'builtin.json') 'built' }
    It 'warns the first time the see-through window is switched off' {
        $keep = $script:Blobs; $script:Blobs = @{}; $on = $starter -replace '"brand"\s*:\s*\{', '"brand": { "glass": true,'; $off = $on -replace '"glass": true', '"glass": false'
        try { $w = @(Publish-TdChecklist -Storage s -Text $on -BuiltInText $on 3>&1); Assert-Equal @($w -match 'see-through').Count 0; Assert-True ((& $text 'touchdown.json') -notmatch 'glass' -and (& $text 'builtin.json') -match 'glass')
            $w = "$(Publish-TdChecklist -Storage s -Text $off -BuiltInText $on 3>&1)"; Assert-True ($w -match 'see-through window is switched off.*Update Touchdown on your computers first') $w; Assert-True ((& $text 'touchdown.json') -match '"glass": false')
            $w = "$(Publish-TdChecklist -Storage s -Text ($off -replace 'Contoso', 'Fabrikam') -BuiltInText $on 3>&1)"; Assert-True ($w -notmatch 'see-through') 'said once'
        } finally { $script:Blobs = $keep }
    }
    It 'stops when someone else was first' { $script:Race = $true; Assert-Throws { Publish-TdChecklist -Storage s -Text 'four' -BuiltInText 'built' } '*Someone else*'; Assert-Equal (& $text 'touchdown.json') 'three'; $script:Race = $false }
    It 'changes nothing at all when it says that nothing was published' {
        $script:Race = $true; try { Assert-Throws { Publish-TdChecklist -Storage s -Text 'four' -BuiltInText 'newer' } '*Nothing was published*' } finally { $script:Race = $false }
        Assert-Equal (& $text 'builtin.json') 'built' 'the built-in one goes up after the checklist is accepted'; Assert-Equal (& $text 'touchdown.json') 'three'
        [void](Publish-TdChecklist -Storage s -Text 'three' -BuiltInText 'newer'); Assert-Equal (& $text 'builtin.json') 'newer' 'also when only the built-in one is different'
    }
    It 'asks before an older file replaces a newer checklist from the Configurator' {
        $script:Asked = 0; $script:Say = 'n'; function Read-Host { $script:Asked++; $script:Say }; $old = [DateTime]'2026-12-27T09:00:00'; $script:Blobs['touchdown.json'].Who = 'id-1'; $script:Blobs['touchdown.json'].ETag = 'first'
        $go = { param($More = @{}) Publish-TdChecklist -Storage s -Text 'mine' -BuiltInText 'mine too' @More 3>$null }
        Assert-Throws { & $go @{ Written = $old } } '*newer checklist stays online*Nothing was published*'; Assert-Equal $script:Asked 1; Assert-Equal (& $text 'touchdown.json') 'three'; Assert-Equal (& $text 'builtin.json') 'newer'
        $script:Say = 'y'; Assert-Equal (& $go @{ Written = $old }).Changed $true; Assert-Equal $script:Asked 2; Assert-Equal (& $text 'touchdown.json') 'mine'
        $again = { param($Who, $More) $script:Blobs['touchdown.json'] = @{ Bytes = [Text.Encoding]::UTF8.GetBytes("theirs $($script:Blobs.Count)"); ETag = 'first'; Who = $Who }; Assert-Equal (& $go $More).Changed $true; Assert-Equal $script:Asked 2 }
        & $again 'id-1' @{ Written = $old; Force = $true }; & $again 'id-1' @{ Written = [DateTime]'2026-12-29T09:00:00' }; & $again '' @{ Written = $old }
        Assert-True ([IO.File]::ReadAllText("$root\Azure\Set-TouchdownChecklist.ps1") -match 'Publish-TdChecklist .+-Written \(Get-Item -LiteralPath \$Path\)\.LastWriteTimeUtc -Force:\$Force')
    }
    It 'opens the container only while the script runs, also when it stops' {
        $t = Get-Content "$root\Azure\Set-TouchdownChecklist.ps1" -Raw; Assert-True ($t -match '(?s)if \(\$CheckOnly\) \{ return \}.+Start-TdRight .+?try \{.+Publish-TdChecklist.+\} finally \{ Stop-TdRight \}\s*\z') 'checking alone needs no access'
        $b = Get-Content "$root\Azure\Touchdown.Checklist.ps1" -Raw; Assert-True ($b -match 'Wait-TdRight .+Invoke-WebRequest') 'every request can wait for the access'
    }
    It 'names the role when Azure says no' { $script:Say403 = $true; Assert-Throws { Publish-TdChecklist -Storage s -Text 'x' -BuiltInText 'x' } '*HTTP 403*Storage Blob Data Contributor*Nothing was published*'; Assert-Throws { Get-TdOnlineFile s 'touchdown.json' } '*HTTP 403*' }
}
Describe 'Run-Tests' {
    It 'finds every suite, and says how many tests were skipped' {
        $f = "$TestDrive\suites"; [void](New-Item -ItemType Directory $f); [IO.File]::WriteAllText("$f\New.Tests.ps1", "Describe 'a' { It 'b' { [void]1 }; It 'c' -Skip { }; It 'd' -Skip { } }"); $run = { "$(pwsh -NoProfile -File "$root\Tests\Run-Tests.ps1" -Folder $f *>&1)" -replace '\x1b\[[0-9;]*m' }
        $say = & $run; Assert-Equal $LASTEXITCODE 0 $say; Assert-True ($say -match 'Passed: 1\. Failed: 0\. Skipped: 2\.' -and $say -match 'New: 2 skipped' -and $say -notmatch 'All tests passed') $say
        [IO.File]::WriteAllText("$f\Bad.Tests.ps1", "Describe 'x' { It 'y' { throw 'no' } }"); [IO.File]::WriteAllText("$f\Worse.Tests.ps1", "Describe 'x' { It 'y' { throw 'no' } }")
        $say = "$(pwsh -NoProfile -File "$root\Tests\Run-Tests.ps1" -Folder $f -Except Bad,Worse *>&1)"; Assert-Equal $LASTEXITCODE 0 $say; Assert-True ($say -match 'Bad: left out' -and $say -match 'Worse: left out') $say; Remove-Item "$f\Bad.Tests.ps1", "$f\Worse.Tests.ps1"
        $say = "$(pwsh -NoProfile -File "$root\Tests\Run-Tests.ps1" -Folder $f -Except Typo *>&1)"; Assert-True ($LASTEXITCODE -ne 0 -and $say -match 'no suite called' -and $say -notmatch 'Passed:') $say
        [IO.File]::WriteAllText("$f\Empty.Tests.ps1", ''); $say = & $run; Assert-Equal $LASTEXITCODE 1 $say; Assert-True ($say -match 'Empty\.Tests\.ps1 has no tests')
    }
}
