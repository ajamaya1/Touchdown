#Requires -Version 7.4
# Builds the package and the platform script. Used by Build-TouchdownPackage.ps1, Set-TouchdownChecklist.ps1 and Setup.

function Resolve-TdPath {
    <# The full path, seen from the folder PowerShell is in. Windows itself keeps another current folder, which cd does not change. #>
    param([string]$Path)
    $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

function Set-TdJsonText {
    <# Changes one top-level text value and leaves the rest of the file exactly as you wrote it. #>
    param([string]$Text, [string]$Name, [string]$Value)
    $rx = [regex]('(?m)^(\s{0,4}"' + [regex]::Escape($Name) + '"\s*:\s*)"[^"]*"')
    if (-not $rx.IsMatch($Text)) { throw "Could not find $Name in the checklist." }
    $json = $Value | ConvertTo-Json
    $rx.Replace($Text, { param($m) $m.Groups[1].Value + $json }, 1)
}

function Get-TdNextVersion {
    param([string]$Version, [string]$Bump)
    $v = [version]$Version
    switch ($Bump) {
        'Major' { "$($v.Major + 1).0.0" }
        'Minor' { "$($v.Major).$($v.Minor + 1).0" }
        'Patch' { "$($v.Major).$($v.Minor).$($v.Build + 1)" }
        default { $Version }
    }
}

function Test-TdHigherVersion { param([string]$Version, [string]$Than) $a = $null; $b = $null; [version]::TryParse($Version, [ref]$a) -and (-not [version]::TryParse($Than, [ref]$b) -or $a -gt $b) }

function Get-TdRelease {
    <# The version of this folder, from the file VERSION. Empty when there is none. #>
    param([Parameter(Mandatory)][string]$Root)
    $file = Join-Path $Root 'VERSION'; if (-not (Test-Path -LiteralPath $file)) { return '' }
    $v = "$(Get-Content -LiteralPath $file -TotalCount 1)".Trim(); if ($v -match '\A\d+\.\d+\.\d+\z') { $v } else { '' }
}

function Set-TdChecklistValue {
    <# Changes the version or the relay address. The rest of the text stays as it was written when that is possible, and means the same when it is not. #>
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][ValidateSet('version', 'relayUrl')][string]$Name, [Parameter(Mandatory)][string]$Value)
    $new = try { Set-TdJsonText $Text $Name $Value } catch { }
    if ($new -and ($new | ConvertFrom-Json).$Name -ceq $Value) { return $new }
    $c = $Text | ConvertFrom-Json -AsHashtable; $c[$Name] = $Value; $c | ConvertTo-Json -Depth 30
}

function Get-TdScriptVersion {
    <# The version for a new package. Computers keep the higher one, so it never goes down. It only goes up when something is different: the release, or the checklist inside.
       BuiltIn and BuiltInRelease: the checklist in the package before this one, and the release that made it. #>
    param([Parameter(Mandatory)][string]$Release, [Parameter(Mandatory)][string]$Text, [string]$BuiltIn, [string]$BuiltInRelease)
    $was = try { $BuiltIn | ConvertFrom-Json -AsHashtable } catch { }
    if (-not $was -or (Test-TdHigherVersion $Release $was['version'])) { return $Release }
    $new = $Text | ConvertFrom-Json -AsHashtable; $now = [string]$was['version']; $was.Remove('version'); $new.Remove('version')
    if ($BuiltInRelease -eq $Release -and ($was | ConvertTo-Json -Depth 30 -Compress) -ceq ($new | ConvertTo-Json -Depth 30 -Compress)) { return $now }
    Get-TdNextVersion $now Patch
}

function Get-TdBuiltInText {
    <# The checklist inside what computers already have: touchdown.json itself, or a Touchdown-PlatformScript.ps1 that was built before. Nothing is run. #>
    param([Parameter(Mandatory)][string]$Path)
    $Path = (Resolve-Path -LiteralPath $Path).Path; $text = [IO.File]::ReadAllText($Path)
    if ($Path -notlike '*.ps1') { return $text }
    if ($text -notmatch "(?m)^\`$data = '([A-Za-z0-9+/=]+)'") { throw "$Path was not made by Build-TouchdownPackage.ps1." }
    $in = [IO.MemoryStream]::new([Convert]::FromBase64String($Matches[1])); $first = $in.ReadByte(); $in.Position = 0
    if ($first -ne 0x50) { $all = [IO.MemoryStream]::new(); $un = [IO.Compression.DeflateStream]::new($in, [IO.Compression.CompressionMode]::Decompress); $un.CopyTo($all); $un.Dispose(); $all.Position = 0; $in = $all }          # an older one is a zip right away, and a zip starts with PK
    $zip = [IO.Compression.ZipArchive]::new($in)
    try {
        $file = $zip.GetEntry('touchdown.json'); if (-not $file) { throw "There is no checklist in $Path." }
        $read = [IO.StreamReader]::new($file.Open()); try { $read.ReadToEnd() } finally { $read.Dispose() }
    } finally { $zip.Dispose() }
}

function Select-TdBuiltInPath {
    <# What to compare an online checklist with: what was asked for, else the last package built here, else touchdown.json. Same is true when that is the very file being checked. #>
    param([Parameter(Mandatory)][string]$Path, [string]$BuiltInPath, [Parameter(Mandatory)][string]$Root)
    $use = if ($BuiltInPath) { $BuiltInPath } elseif (Test-Path -LiteralPath "$Root\Output\Touchdown-PlatformScript.ps1") { "$Root\Output\Touchdown-PlatformScript.ps1" } else { "$Root\touchdown.json" }
    $use = (Resolve-Path -LiteralPath $use).Path
    [pscustomobject]@{ Path = $use; Same = $use -eq (Resolve-Path -LiteralPath $Path).Path }
}

function Get-TdPolicyFileNote {
    <# What to say about a policy document before it is uploaded, or nothing. #>
    param([Parameter(Mandatory)][string]$Path)
    if ($Path -match '\.html?$') { 'This is a web page. Computers never make a fingerprint of a web page, so no policy record will get a copy of it. Only the address is kept. Use a PDF or Word file if you want a copy with each record.' }
}

function Find-TdPlaceholder {
    <# The names of the settings that still have CHANGE-ME in them, like brand.ticketUrl. A step is named by its id. #>
    param($Value, [string]$At = '')
    if ($Value -is [string]) { if ($Value -match 'CHANGE-ME') { $At } }
    elseif ($Value -is [array]) { foreach ($x in $Value) { Find-TdPlaceholder $x $(if ($At -eq 'items') { "$At.$($x.id)" } else { $At }) } }
    elseif ($Value -is [Management.Automation.PSCustomObject]) { foreach ($p in $Value.PSObject.Properties) { Find-TdPlaceholder $p.Value "$At.$($p.Name)".TrimStart('.') } }
}

function Test-TdConfigText {
    <# Returns a list of problems in plain words. Empty means good. With -BuiltInText it is an online checklist, and computers allow less in those. #>
    param([string]$Text, [string]$SchemaPath, [string]$ChecksFolder, [string]$BuiltInText)
    try { $c = $Text | ConvertFrom-Json } catch { return "The file is not valid JSON: $($_.Exception.Message)" }
    $errs = $null
    if (-not (Test-Json -Json $Text -SchemaFile $SchemaPath -ErrorAction SilentlyContinue -ErrorVariable errs)) {
        return @($errs | ForEach-Object { $_.Exception.Message } | Select-Object -Unique)
    }
    if ($c.relayUrl -match 'CHANGE-ME') { 'relayUrl is still the placeholder. Run again with -RelayUrl and the address from Deploy-TouchdownRelay.ps1.' }
    # The same rules the computers use.
    . "$PSScriptRoot\..\Client\Touchdown.Checks.ps1"; . "$PSScriptRoot\..\Client\Touchdown.Config.ps1"
    if ($BuiltInText) {
        # The very check a computer does after it downloads one.
        try { $built = $BuiltInText | ConvertFrom-Json } catch { return "The built-in checklist is not valid JSON: $($_.Exception.Message)" }
        foreach ($p in (ConvertFrom-TdChecklist -Text $Text -BuiltIn $built -Root "$PSScriptRoot\..\Client").Problems) { 'Every computer would refuse this: ' + $p.Replace('hidden characters are not allowed.', 'line breaks and other hidden characters are not allowed here.') }
    }
    else {
        Test-TdChecklistRule $c $ChecksFolder
        foreach ($at in Find-TdPlaceholder $c) { if ($at -ne 'relayUrl') { "$at is still an example address. Replace the one with CHANGE-ME in it." } }
    }
    if ((Get-FileHash $SchemaPath).Hash -ne (Get-FileHash "$PSScriptRoot\..\Client\touchdown.schema.json").Hash) { 'Client\touchdown.schema.json is not the same as touchdown.schema.json. Copy it over again.' }
}

function Get-TdIntuneSetting {
    param([string]$Version)
    [pscustomobject][ordered]@{
        'Install command'   = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File Install-Touchdown.ps1'
        'Uninstall command' = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File Install-Touchdown.ps1 -Uninstall'
        'Install behavior'  = 'System'
        'Restart behavior'  = 'No specific action'
        'Detection type'    = 'Registry, version comparison, greater than or equal to'
        'Detection key'     = 'HKEY_LOCAL_MACHINE\SOFTWARE\Touchdown'
        'Detection value'   = 'Version'
        'Detection version' = $Version
        '32-bit on 64-bit'  = 'No'
    }
}

function New-TdAppBody {
    param([string]$Version)
    $s = Get-TdIntuneSetting $Version
    $rule = New-WingmanDetectionRule -Kind Registry -RegistryKey $s.'Detection key' -RegistryValue 'Version' -Version $Version
    $b = New-WingmanWin32AppBody -DisplayName 'Touchdown' -Publisher 'Touchdown' -Version $Version `
        -Description 'Checks that a new computer is ready to use and reports it to IT.' -Notes 'Built by Build-TouchdownPackage.ps1.' `
        -InstallCommand $s.'Install command' -UninstallCommand $s.'Uninstall command' -SetupFile 'Install-Touchdown.ps1' -MaxRunTimeMinutes 15 -DetectionRule $rule
    $b.minimumSupportedWindowsRelease = 'Windows11_22H2'
    $b
}

function Set-TdSignature {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Certificate, [string]$TimestampServer)
    $s = Set-AuthenticodeSignature $Path $Certificate -HashAlgorithm SHA256 -TimestampServer $TimestampServer
    if ($s.Status -ne 'Valid') { throw "Could not sign $(Split-Path $Path -Leaf): $($s.StatusMessage)" }
}

function Split-TdSignature {
    <# Takes the signature blocks off the scripts in a folder and puts them together in signatures.bin, not as text.
       They are nearly the same, but as text no two look alike, so a zip can't make them smaller. Each entry: file name, length, signature.
       The platform script puts them back. One that would not come back exactly the same is left in its script. #>
    param([Parameter(Mandatory)][string]$Folder)
    $latin = [Text.Encoding]::Latin1; $mem = [IO.MemoryStream]::new(); $out = [IO.BinaryWriter]::new($mem)          # Latin1: every byte is one letter
    if (Test-Path -LiteralPath "$Folder\signatures.bin") { throw 'A file called signatures.bin cannot be in the Client folder.' }
    foreach ($f in Get-ChildItem -LiteralPath $Folder -Filter *.ps1 -Recurse -File) {
        $text = $latin.GetString([IO.File]::ReadAllBytes($f.FullName)); $at = $text.LastIndexOf('# SIG # Begin signature block'); if ($at -lt 0) { continue }
        $block = $text.Substring($at)
        try { $sig = [Convert]::FromBase64String(($block -replace '(?m)^# SIG # .*$' -replace '[#\s]')) } catch { continue }
        if (("# SIG # Begin signature block`r`n" + ([Convert]::ToBase64String($sig) -replace '.{1,64}', "# `$0`r`n") + "# SIG # End signature block`r`n") -cne $block) { continue }
        $out.Write([IO.Path]::GetRelativePath($Folder, $f.FullName)); $out.Write($sig.Length); $out.Write($sig)
        [IO.File]::WriteAllBytes($f.FullName, $latin.GetBytes($text.Substring(0, $at)))
    }
    if ($mem.Length) { [IO.File]::WriteAllBytes("$Folder\signatures.bin", $mem.ToArray()) }
}

function New-TdPlatformScript {
    <# One file with the whole package inside. Intune runs platform scripts before apps, so Touchdown lands early.
       With -Certificate the script itself is signed too. TooBig says that Intune will not take it. #>
    param([Parameter(Mandatory)][string]$SourceFolder, [Parameter(Mandatory)][string]$OutFile, [Parameter(Mandatory)][string]$Version, $Certificate, [string]$TimestampServer)
    $SourceFolder = Resolve-TdPath $SourceFolder; $OutFile = Resolve-TdPath $OutFile
    $work = Join-Path ([IO.Path]::GetTempPath()) "touchdown-$([guid]::NewGuid())"; $zip = "$work.zip"
    try {
        Copy-Item -LiteralPath $SourceFolder $work -Recurse -Force
        Split-TdSignature $work
        # The files go into the zip as they are, and the zip is made smaller as one piece. The scripts look alike, so that saves 6% more than each file by itself.
        [IO.Compression.ZipFile]::CreateFromDirectory($work, $zip, 'NoCompression', $false)
        $small = [IO.MemoryStream]::new(); $pack = [IO.Compression.DeflateStream]::new($small, [IO.Compression.CompressionLevel]::SmallestSize); $pack.Write([IO.File]::ReadAllBytes($zip)); $pack.Dispose(); $bytes = $small.ToArray()
    } finally { Remove-Item $work, $zip -Recurse -Force -ErrorAction SilentlyContinue }
    $text = @'
# Installs Touchdown __VERSION__. Made by Build-TouchdownPackage.ps1. Do not edit: build it again instead.
# Intune settings: run as the signed-in user = No, check signature = No, 64-bit PowerShell = Yes.
# Check signature can be Yes when this file is signed and the computers already trust that publisher.
param([string]$ExtractTo)      # testing: only unpack the files here
$ErrorActionPreference = 'Stop'
$hash = '__HASH__'
$data = '__DATA__'
$dir = $ExtractTo; $code = 1
try {
    $bytes = [Convert]::FromBase64String($data)
    $sha = [Security.Cryptography.SHA256]::Create()
    if ([BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '') -ne $hash) { throw 'The package inside this script is damaged.' }
    if (-not $ExtractTo) {
        # A folder only SYSTEM and administrators can open, so nobody can swap the files before they run.
        $dir = Join-Path $env:SystemRoot "Temp\Touchdown-$([guid]::NewGuid())"
        $acl = New-Object Security.AccessControl.DirectorySecurity
        $acl.SetAccessRuleProtection($true, $false)
        foreach ($sid in 'S-1-5-18', 'S-1-5-32-544') { $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule (New-Object Security.Principal.SecurityIdentifier $sid), 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow')) }
        [void][IO.Directory]::CreateDirectory($dir, $acl)
    }
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $all = New-Object IO.MemoryStream
    $un = New-Object IO.Compression.DeflateStream (New-Object IO.MemoryStream (, $bytes)), ([IO.Compression.CompressionMode]::Decompress)
    $un.CopyTo($all); $un.Dispose(); $all.Position = 0
    $zip = New-Object IO.Compression.ZipArchive $all
    [IO.Compression.ZipFileExtensions]::ExtractToDirectory($zip, $dir); $zip.Dispose()
    if (Test-Path -LiteralPath "$dir\signatures.bin") {
        # The scripts are signed. Their signatures travel apart to save room. Put each one back at the end of its script.
        $in = New-Object IO.BinaryReader ([IO.File]::OpenRead("$dir\signatures.bin")); $mark = '# SIG #'
        try {
            while ($in.BaseStream.Position -lt $in.BaseStream.Length) {
                $file = $in.ReadString(); $lines = [Convert]::ToBase64String($in.ReadBytes($in.ReadInt32())) -replace '.{1,64}', "# `$0`r`n"
                [IO.File]::AppendAllText("$dir\$file", "$mark Begin signature block`r`n$lines$mark End signature block`r`n", [Text.Encoding]::ASCII)
            }
        } finally { $in.Dispose() }
        Remove-Item -LiteralPath "$dir\signatures.bin" -Force
    }
    if ($ExtractTo) { exit 0 }
    & "$PSHOME\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "$dir\Install-Touchdown.ps1" -InstalledBy script
    $code = $LASTEXITCODE
    Write-Output "Touchdown __VERSION__ install finished with code $code."
} catch {
    Write-Output "Touchdown script failed: $($_.Exception.Message)"
} finally {
    if (-not $ExtractTo -and $dir -and (Test-Path -LiteralPath $dir)) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}
exit $code
'@
    $text = ($text -replace '\r?\n', "`r`n").Replace('__VERSION__', $Version).Replace('__HASH__', [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))).Replace('__DATA__', [Convert]::ToBase64String($bytes))
    [void](New-Item -ItemType Directory (Split-Path $OutFile) -Force)
    [IO.File]::WriteAllText($OutFile, $text)
    if ($Certificate) { Set-TdSignature $OutFile $Certificate $TimestampServer }
    $made = Get-Item -LiteralPath $OutFile
    [pscustomobject]@{ FullName = $made.FullName; Length = $made.Length; Left = 200KB - $made.Length; TooBig = $made.Length -ge 200KB }
}

function Remove-TdComment {
    <# A script without comments, empty lines and the spaces that only people need, so more fits in the platform script. Strings and here-strings stay as they are, but every line ends the Windows way: Git and a ZIP from GitHub can give the same file with other line endings. Stops when the code itself would change. Run it before signing. #>
    param([Parameter(Mandatory)][string]$Text)
    $Text = $Text -replace '\r?\n', "`r`n"
    $code = { param($T) $tok = $err = $null; [void][Management.Automation.Language.Parser]::ParseInput($T, [ref]$tok, [ref]$err); if ($err.Count) { throw "The script cannot be read: $($err[0].Message)" }; $tok }
    $words = { param($Tok) @($Tok | Where-Object Kind -notin 'Comment', 'NewLine' | ForEach-Object { "$($_.Kind) $($_.Text)" }) -join "`n" }
    $tok = & $code $Text; $was = & $words $tok; $sb = [Text.StringBuilder]::new($Text)
    foreach ($c in $tok | Where-Object { $_.Kind -eq 'Comment' -and $_.Text -notmatch '^#requires' } | Sort-Object { $_.Extent.StartOffset } -Descending) { [void]$sb.Remove($c.Extent.StartOffset, $c.Extent.EndOffset - $c.Extent.StartOffset) }
    $Text = $sb.ToString(); $keep = @{}
    foreach ($s in & $code $Text | Where-Object { $_.Kind -match 'String' -and $_.Extent.EndLineNumber -gt $_.Extent.StartLineNumber }) { foreach ($n in $s.Extent.StartLineNumber..$s.Extent.EndLineNumber) { $keep[$n] = $true } }
    $n = 0; $out = (@(foreach ($l in $Text -split "`r?`n") { $n++; if ($keep[$n]) { $l } elseif ($l.Trim()) { $l.Trim() } }) -join "`r`n") + "`r`n"
    # Then the spaces next to brackets, semicolons, commas, pipes and equal signs. Only between two parts of the code, so never in a string.
    $tok = @(& $code $out); $tight = [Text.StringBuilder]::new($out); $shape = { param($T) @([Management.Automation.Language.Parser]::ParseInput($T, [ref]$null, [ref]$null).FindAll({ $true }, $true) | ForEach-Object { $_.GetType().Name }) -join ' ' }
    for ($i = $tok.Count - 3; $i -ge 0; $i--) {          # the last one is the end of the file
        $from = $tok[$i].Extent.EndOffset; $gap = $tok[$i + 1].Extent.StartOffset - $from; if ($gap -lt 1 -or $out.Substring($from, $gap).Trim(' ')) { continue }
        if ($tok[$i].Kind -in 'LCurly', 'AtCurly', 'LParen', 'AtParen', 'DollarParen', 'Semi', 'Comma', 'Pipe', 'Equals', 'PlusEquals' -or $tok[$i + 1].Kind -in 'RCurly', 'RParen', 'Semi', 'Pipe', 'Equals', 'PlusEquals') { [void]$tight.Remove($from, $gap) }
    }
    if ((& $shape $tight.ToString()) -ceq (& $shape $out)) { $out = $tight.ToString() }
    if ((& $words (& $code $out)) -cne $was) { throw 'Taking out the comments would change the script.' }
    $out
}

function Remove-TdSchemaNote {
    <# Takes the texts for people, "title" and "description", out of a JSON schema. Names: this object holds the names of settings, and a setting can be called "title" too. Those stay. #>
    param($Node, [switch]$Names)
    if ($Node -is [Text.Json.Nodes.JsonArray]) { foreach ($x in @($Node)) { Remove-TdSchemaNote $x }; return }
    if ($Node -isnot [Text.Json.Nodes.JsonObject]) { return }
    if (-not $Names) { foreach ($n in 'title', 'description') { [void]$Node.Remove($n) } }
    foreach ($p in @($Node.GetEnumerator())) { Remove-TdSchemaNote $p.Value -Names:(-not $Names -and $p.Key -cin 'properties', 'definitions') }
}
function Join-TdClient {
    <# Puts Touchdown.SetupLog.ps1 behind Touchdown.Sender.ps1 in a folder, because every script of its own costs about 3 KB more in the signed platform script. Only the sender uses the two, one right after the other, so nothing changes for it.
       A note with the old name stays. An installer from before this looks for that file, and without it would take a newer Touchdown for a broken one and put its old version back. Nothing runs the note, so it is not signed.
       Scripts that are signed already, or that do not fit this, stay as they are. #>
    param([Parameter(Mandatory)][string]$Folder)
    $log = "$Folder\Touchdown.SetupLog.ps1"; $to = "$Folder\Touchdown.Sender.ps1"; $send = "$Folder\Send-Touchdown.ps1"; foreach ($f in $log, $to, $send) { if (-not (Test-Path -LiteralPath $f)) { return } }
    $text = @{}; foreach ($f in $log, $to, $send) { $text[$f] = [IO.File]::ReadAllText($f); if ($text[$f] -match '# SIG # Begin signature block') { return } }
    $line = { param($Name) [regex]('(?m)^\. "\$PSScriptRoot\\' + [regex]::Escape($Name) + '"\r?\n') }; $both = [regex]((& $line 'Touchdown.Sender.ps1').ToString() + (& $line 'Touchdown.SetupLog.ps1').ToString().Substring(4))
    if ($both.Matches($text[$send]).Count -ne 1) { throw 'Send-Touchdown.ps1 has to load Touchdown.Sender.ps1 and then Touchdown.SetupLog.ps1, or the package cannot put them together.' }
    [IO.File]::WriteAllText($send, (& $line 'Touchdown.SetupLog.ps1').Replace($text[$send], ''))
    [IO.File]::WriteAllText($to, $text[$to].TrimEnd() + "`r`n" + $text[$log]); [IO.File]::WriteAllText($log, $script:JoinedNote)
}
function Get-TdToSign {
    <# The scripts in a folder that get a signature: all but the note of Join-TdClient. #>
    param([Parameter(Mandatory)][string]$Folder)
    Get-ChildItem -LiteralPath $Folder -Filter *.ps1 -Recurse -File | Where-Object { $_.Length -ne $script:JoinedNote.Length -or [IO.File]::ReadAllText($_.FullName) -cne $script:JoinedNote }
}
$script:JoinedNote = "# In Touchdown.Sender.ps1`r`n"
function Compress-TdClient {
    <# Takes the comments out of Touchdown's own scripts in a folder, so the platform script stays under what Intune takes, also when it is signed. A company's own scripts in Checks, and scripts that are signed already, stay as they are. #>
    param([Parameter(Mandatory)][string]$Folder)
    Join-TdClient $Folder
    foreach ($f in Get-ChildItem -LiteralPath $Folder -Filter *.ps1 -File) {
        $text = [IO.File]::ReadAllText($f.FullName); if ($text -ceq $script:JoinedNote -or $text -match '# SIG # Begin signature block' -or $text -match '[^\x00-\x7F]') { continue }
        [IO.File]::WriteAllText($f.FullName, "# Part of Touchdown. The comments are in the Client folder of the project.`r`n" + (Remove-TdComment $text))
    }
    # The look of the window and the rules of the checklist, without comments, the spaces that are only there for us, and the explanations in the rules.
    $f = Join-Path $Folder 'Touchdown.xaml'
    if (Test-Path -LiteralPath $f) { $text = [IO.File]::ReadAllText($f); $bare = { param($T) $x = [xml]$T; foreach ($c in @($x.SelectNodes('//comment()'))) { [void]$c.ParentNode.RemoveChild($c) }; $x.OuterXml }; $new = (& $bare $text) -replace '>\s+<', '><'
        # An icon is one character. Write it as its number, because Windows PowerShell reads a file without a mark at the start as another alphabet and shows three boxes.
        $new = [regex]::Replace($new, '[^\x00-\x7F]', { param($m) '&#x{0:X4};' -f [int][char]$m.Value }); if ((& $bare $new) -ceq (& $bare $text)) { [IO.File]::WriteAllText($f, $new) } }
    $f = Join-Path $Folder 'touchdown.schema.json'
    if (Test-Path -LiteralPath $f) { $rules = [Text.Json.Nodes.JsonNode]::Parse([IO.File]::ReadAllText($f)); Remove-TdSchemaNote $rules; [IO.File]::WriteAllText($f, $rules.ToJsonString()) }
}

function New-TdPackage {
    <# Puts a checklist and the Client folder together. Makes the platform script, and the app package too unless -ScriptOnly. Text: the whole checklist, already checked, with the version and the relay address in it. #>
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$OutputFolder, [string]$CertificateThumbprint, [string]$TimestampServer, [switch]$ScriptOnly)
    $version = [string]($Text | ConvertFrom-Json).version; $cert = $null; $pkg = $null; $stage = Join-Path ([IO.Path]::GetTempPath()) "touchdown-build-$([guid]::NewGuid())"
    try {
        [void](New-Item -ItemType Directory $stage)
        Copy-Item "$Root\Client\*" $stage -Recurse
        Compress-TdClient $stage
        [IO.File]::WriteAllText("$stage\touchdown.json", $Text)
        if ($CertificateThumbprint) {
            $cert = Get-ChildItem Cert:\CurrentUser\My, Cert:\LocalMachine\My -CodeSigningCert | Where-Object Thumbprint -eq $CertificateThumbprint | Select-Object -First 1
            if (-not $cert) { throw 'That code signing certificate is not on this computer.' }
            foreach ($f in Get-TdToSign $stage) { Set-TdSignature $f.FullName $cert $TimestampServer }
        }
        if (-not $ScriptOnly) { $pkg = New-WingmanIntuneWin -SourceFolder $stage -SetupFile 'Install-Touchdown.ps1' -OutputFolder $OutputFolder -PackageName 'Touchdown' }
        $script = New-TdPlatformScript -SourceFolder $stage -OutFile "$OutputFolder\Touchdown-PlatformScript.ps1" -Version $version -Certificate $cert -TimestampServer $TimestampServer
    } finally { Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue }
    [pscustomobject]@{ Version = $version; Package = $pkg; Script = $script; Signed = [bool]$cert }
}

function Get-TdAppInIntune {
    <# The app Touchdown in Intune and its version, or nothing. The version is the highest of the two places Intune keeps it. #>
    $found = @(Find-WingmanIntuneApp -DisplayName 'Touchdown')
    if ($found.Count -gt 1) { throw 'There are several apps called Touchdown in Intune. Remove the extra ones first. Nothing was uploaded.' }
    if (-not $found.Count) { return }
    $a = Invoke-WingmanGraph -Method GET -Uri "https://graph.microsoft.com/beta/deviceAppManagement/mobileApps/$($found[0].id)"
    $get = { param($o, $n) if ($o -is [Collections.IDictionary]) { $o[$n] } elseif ($o -and $o.PSObject.Properties[$n]) { $o.$n } }
    $high = ''; foreach ($v in @(& $get $a 'displayVersion') + @(foreach ($r in & $get $a 'detectionRules') { & $get $r 'detectionValue' })) { if ($v -and (Test-TdHigherVersion $v $high)) { $high = [string]$v } }
    [pscustomobject]@{ Id = $found[0].id; Version = $high }
}

function Assert-TdNewerApp {
    <# Stops when Intune has this version or a higher one. Computers keep the higher one and still say the install worked, so nobody would notice. #>
    param([Parameter(Mandatory)][string]$Version, $There)
    if (-not $There -or -not $There.Version -or (Test-TdHigherVersion $Version $There.Version)) { return }
    throw "Intune has Touchdown $($There.Version) already, and this one is $Version. Computers keep the higher version, so this one would never install. Nothing was uploaded. Set `"version`" in your checklist file to $($There.Version) and run this again. It then makes $(Get-TdNextVersion $There.Version Patch)."
}

function Publish-TdApp {
    <# First time: makes the app. After that: adds the new package to the same app, so assignments stay. #>
    param([string]$PackagePath, [string]$Version)
    $body  = New-TdAppBody $Version
    $there = Get-TdAppInIntune; Assert-TdNewerApp $Version $there
    if (-not $there) { return (Publish-WingmanApp -AppBody $body -IntuneWinPath $PackagePath -OnStep { param($n) Write-Host "  $n" }).Id }

    $id = $there.Id
    $app = "https://graph.microsoft.com/beta/deviceAppManagement/mobileApps/$id"
    $lob = "$app/microsoft.graph.win32LobApp"
    $meta = Read-WingmanIntuneWin -Path $PackagePath
    $payload = Join-Path ([IO.Path]::GetTempPath()) "touchdown-$([guid]::NewGuid()).bin"
    try {
        Export-WingmanIntuneWinContent -Path $PackagePath -OutFile $payload | Out-Null
        $cv = Invoke-WingmanGraph -Method POST -Uri "$lob/contentVersions" -Body @{}
        $f  = Invoke-WingmanGraph -Method POST -Uri "$lob/contentVersions/$($cv.id)/files" -Body (New-WingmanFileBody -Name 'IntunePackage.intunewin' -Size $meta.UnencryptedSize -SizeEncrypted (Get-Item $payload).Length)
        $ready = Wait-WingmanFileState -AppId $id -ContentVersionId $cv.id -FileId $f.id -State 'azureStorageUriRequestSuccess'
        Send-WingmanContent -Path $payload -SasUri $ready.azureStorageUri | Out-Null
        Invoke-WingmanGraph -Method POST -Uri "$lob/contentVersions/$($cv.id)/files/$($f.id)/commit" -Body (New-WingmanCommitBody -Encryption $meta.Encryption) | Out-Null
        Wait-WingmanFileState -AppId $id -ContentVersionId $cv.id -FileId $f.id -State 'commitFileSuccess' | Out-Null
        # New package and new detection version go live together.
        Invoke-WingmanGraph -Method PATCH -Uri $app -Body @{ '@odata.type' = '#microsoft.graph.win32LobApp'; committedContentVersion = $cv.id; displayVersion = $Version; detectionRules = $body.detectionRules } | Out-Null
    } finally { Remove-Item $payload -Force -ErrorAction SilentlyContinue }
    $id
}
