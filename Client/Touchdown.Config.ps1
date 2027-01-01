<#
  Touchdown.Config.ps1
  The online checklist. SYSTEM (the sender) downloads it, checks it, and keeps the last good copy.
  The window reads that copy and checks it again. If anything is wrong, the built-in checklist is used.
  Needs Touchdown.Checks.ps1. Windows PowerShell 5.1. Keep this file plain ASCII.

  What an online checklist may do is on purpose smaller than what the built-in one may do:
    - Buttons (fix) can open https links. Programs, Store apps and anything with arguments must be
      in the built-in checklist already, with the same arguments.
    - autoOpen must be in the built-in checklist already, with the same button.
    - Scheduled tasks (startTasks) must be in the built-in checklist already.
    - Check scripts must already be installed in the Checks folder.
    - File checks look at this computer's own drives only.
    - The policy step can be made required, or sign people out when they decline, only when the built-in one does that too.
    - When the built-in checklist has a list of sites (linkSites), new links go to those sites only.
    - The relay address, linkSites and the Touchdown version always come from the built-in checklist.
  One bad line refuses the whole checklist, so nobody gets half of one.
#>

$script:MaxChecklistBytes = 256KB
$script:OnlineFile  = 'touchdown.online.json'
$script:SafeOwners  = 'S-1-5-18', 'S-1-5-32-544'       # SYSTEM and Administrators
$script:LastConfigError = ''

# ---------------------------------------------------------------- fingerprints
function Get-TdTextHash {
    param([string]$Text)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text))).Replace('-', '').ToLower() } finally { $sha.Dispose() }
}

function Get-TdPolicyFact {
    <# What a window with this checklist shows as the policy. Has to give the same as Get-TdPolicyDetail in Touchdown.Window.ps1. #>
    param($Accept)
    if (-not $Accept) { return }
    $mode = Get-TdProp $Accept 'mode'; $typed = $mode -eq 'text'
    if (-not $mode) { $mode = if (Get-TdProp $Accept 'linkUrl') { 'link' } else { 'text' } }
    [pscustomobject]@{
        name = [string](Get-TdProp $Accept 'title' 'Policy'); mode = $mode
        wording = $(if ($typed) { "I have read and agree to: $(Get-TdProp $Accept 'title' 'the policy above')" } else { [string]$Accept.text })
        sha256 = $(if ($mode -eq 'text') { Get-TdTextHash $Accept.text } else { '' }); address = $(if ($mode -eq 'link') { [string](Get-TdProp $Accept 'linkUrl' '') } else { '' })
    }
}

function Get-TdLinkHash {
    <# Fingerprint of the file behind a policy link. '' when it can't be read, or when it is a web page: a sign-in page is not the policy. #>
    param([string]$Url, [int]$Seconds = 30, [long]$MaxBytes = 25MB)
    $safe = { param($u) $u.Scheme -eq 'https' -or ($u.Scheme -eq 'http' -and $u.IsLoopback) }
    $resp = $null; $sha = [Security.Cryptography.SHA256]::Create(); $end = [DateTime]::UtcNow.AddSeconds($Seconds)
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $uri = [Uri]$Url; if (-not (& $safe $uri)) { return '' }
        $q = [Net.HttpWebRequest]::Create($uri); $q.Timeout = 15000; $q.ReadWriteTimeout = 15000; $q.MaximumAutomaticRedirections = 5
        $resp = $q.GetResponse()
        if ([int]$resp.StatusCode -ne 200 -or -not (& $safe $resp.ResponseUri) -or -not $resp.ContentType -or $resp.ContentType -match 'html') { return '' }
        $in = $resp.GetResponseStream(); $buf = New-Object byte[] 65536; [long]$all = 0
        while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
            $all += $n; if ($all -gt $MaxBytes -or [DateTime]::UtcNow -gt $end) { return '' }
            [void]$sha.TransformBlock($buf, 0, $n, $null, 0)
        }
        if (-not $all -or ($resp.ContentLength -ge 0 -and $all -ne $resp.ContentLength)) { return '' }
        [void]$sha.TransformFinalBlock($buf, 0, 0)
        [BitConverter]::ToString($sha.Hash).Replace('-', '').ToLower()
    } catch { '' } finally { if ($resp) { $resp.Dispose() }; $sha.Dispose() }
}

# ---------------------------------------------------------------- checking a checklist
function Get-TdExact {
    # PowerShell does not care about capitals in names. JSON does, so look the name up exactly.
    param($Object, [string]$Name)
    foreach ($p in $Object.PSObject.Properties) { if ($p.Name -ceq $Name) { return $p } }
}

$script:SchemaWords = '$schema', 'title', 'description', 'definitions', 'type', 'additionalProperties', 'required', 'properties', 'propertyNames', 'pattern', 'minLength', 'maxLength',
    'minimum', 'maximum', 'enum', 'const', 'items', 'minItems', 'maxItems', 'contains', 'oneOf', 'if', 'then', 'else'

function Test-TdSchema {
    <# Checks a value against touchdown.schema.json. Knows only the words that file uses, and stops on any other. Gives back problems, or nothing. #>
    param($Value, $Rule, $Schema, [string]$At = 'The checklist')
    if ($Rule.PSObject.Properties['$ref']) { Test-TdSchema $Value $Schema.definitions.($Rule.'$ref' -replace '^#/definitions/', '') $Schema $At; return }
    $has = @{}
    foreach ($p in $Rule.PSObject.Properties) { if ($p.Name -cnotin $script:SchemaWords) { throw "The schema uses '$($p.Name)', which Touchdown cannot check." }; $has[$p.Name] = $true }
    $isObject = $Value -is [Management.Automation.PSCustomObject]; $isList = $Value -is [array]; $isText = $Value -is [string]
    $isWhole = $Value -is [int] -or $Value -is [long]; $isNumber = $isWhole -or $Value -is [decimal] -or $Value -is [double]
    if ($has['type']) {
        $good = switch ($Rule.type) { 'object' { $isObject } 'array' { $isList } 'string' { $isText } 'boolean' { $Value -is [bool] } 'integer' { $isWhole } 'number' { $isNumber } default { $false } }
        if (-not $good) { "${At}: this should be $(switch ($Rule.type) { 'object' { 'a group' } 'array' { 'a list' } 'string' { 'text in quotes' } 'boolean' { 'true or false' } default { 'a number' } })."; return }
    }
    if ($has['const'] -and ($null -eq $Value -or $Value.GetType() -ne $Rule.const.GetType() -or "$Value" -cne "$($Rule.const)")) { "${At}: not the expected value."; return }
    if ($has['enum'] -and (-not $isText -or $Value -cnotin $Rule.enum)) { "${At}: must be one of $($Rule.enum -join ', ')."; return }
    if ($isText) {
        if ($has['minLength'] -and $Value.Length -lt $Rule.minLength) { "${At}: this is empty." }
        if ($has['maxLength'] -and $Value.Length -gt $Rule.maxLength) { "${At}: too long, $($Rule.maxLength) characters at most."; return }
        if ($has['pattern'] -and $Value -cnotmatch $Rule.pattern) { "${At}: not written the right way." }
    }
    if ($isNumber) {
        if ($has['minimum'] -and $Value -lt $Rule.minimum) { "${At}: must be at least $($Rule.minimum)." }
        if ($has['maximum'] -and $Value -gt $Rule.maximum) { "${At}: must be at most $($Rule.maximum)." }
    }
    if ($isList) {
        if ($has['minItems'] -and $Value.Count -lt $Rule.minItems) { "${At}: needs at least $($Rule.minItems)." }
        if ($has['maxItems'] -and $Value.Count -gt $Rule.maxItems) { "${At}: $($Rule.maxItems) at most."; return }
        if ($has['items']) { for ($n = 0; $n -lt $Value.Count; $n++) { Test-TdSchema $Value[$n] $Rule.items $Schema "$At, number $($n + 1)" } }
        if ($has['contains']) { $hit = $false; foreach ($x in $Value) { if (-not @(Test-TdSchema $x $Rule.contains $Schema).Count) { $hit = $true; break } }; if (-not $hit) { "${At}: at least one must be required." } }
    }
    if ($isObject) {
        if ($has['required']) { foreach ($r in $Rule.required) { if (-not (Get-TdExact $Value $r)) { "${At}: '$r' is missing." } } }
        foreach ($p in @($Value.PSObject.Properties)) {
            $where = if ($At -eq 'The checklist') { $p.Name } else { "$At, $($p.Name)" }
            if ($has['propertyNames'] -and @(Test-TdSchema $p.Name $Rule.propertyNames $Schema).Count) { "${where}: this name is not allowed."; continue }
            $known = if ($has['properties']) { Get-TdExact $Rule.properties $p.Name }
            if ($known) { Test-TdSchema $p.Value $known.Value $Schema $where }
            elseif ($has['additionalProperties']) {
                if ($Rule.additionalProperties -is [bool]) { if (-not $Rule.additionalProperties) { "${where}: Touchdown does not know this setting." } }
                else { Test-TdSchema $p.Value $Rule.additionalProperties $Schema $where }
            }
        }
    }
    if ($has['oneOf']) {
        # The kinds are told apart by their type, so say what is wrong with that kind.
        $fits = 0; $near = $null
        foreach ($o in $Rule.oneOf) {
            $bad = @(Test-TdSchema $Value $o $Schema $At); if (-not $bad.Count) { $fits++ }
            elseif ($isObject -and (Get-TdExact $Value 'type') -and -not @(Test-TdSchema $Value.type $o.properties.type $Schema $At).Count) { $near = $bad }
        }
        if ($fits -ne 1) { if ($near) { $near } else { "${At}: not one of the kinds Touchdown knows." } }
    }
    if ($has['if']) {
        $branch = if (@(Test-TdSchema $Value $Rule.if $Schema $At).Count) { 'else' } else { 'then' }
        if ($has[$branch]) { Test-TdSchema $Value $Rule.$branch $Schema $At }
    }
}

function Test-TdChecklistRule {
    <# What a schema can't say. For the built-in checklist and the online one. #>
    param($Config, [string]$ChecksFolder)
    $taken = @(([pscustomobject]@{}).PSObject.Members | ForEach-Object { $_.Name }) + 'psobject', 'psbase', 'psadapted', 'psextended', 'pstypenames'      # PowerShell uses these names itself
    foreach ($d in $Config.items | Group-Object id | Where-Object Count -gt 1) { "Two items share the id '$($d.Name)'." }
    foreach ($i in $Config.items) {
        if ($i.id -in $taken) { "The id '$($i.id)' cannot be used. Pick another." }
        if ($i.check.type -eq 'script' -and -not (Test-Path -LiteralPath (Join-Path $ChecksFolder $i.check.file) -PathType Leaf)) { "'$($i.name)' uses $($i.check.file), which is not in Client\Checks." }
        if ((Get-TdProp $i 'autoOpen') -and -not (Get-TdProp $i 'fix')) { "'$($i.name)' has autoOpen but no button to press." }
    }
}

function Test-TdWebLink {
    param([string]$Text)
    $u = $null          # the name only in plain letters: one of another alphabet can look the same. The form with xn-- is fine
    $Text -cmatch '^[A-Za-z]+://[A-Za-z0-9.-]+(:[0-9]+)?([/?#]|\z)' -and $Text -match '^https://' -and $Text -notmatch '[\s"<>\\]' -and [Uri]::TryCreate($Text, [UriKind]::Absolute, [ref]$u) -and $u.Scheme -eq 'https' -and $u.Host -and -not $u.UserInfo
}

function Test-TdLinkSite {
    <# Does this link go to one of these sites, or to a part of one? contoso.com also allows help.contoso.com. #>
    param([string]$Link, [string[]]$Sites = @())
    if (-not (Test-TdWebLink $Link)) { return $false }; $u = [Uri]$Link
    foreach ($s in $Sites) { if ([string]::Equals($u.Host, $s, [StringComparison]::OrdinalIgnoreCase) -or $u.Host.EndsWith(".$s", [StringComparison]::OrdinalIgnoreCase)) { return $true } }
    $false
}

function Test-TdOnlineRule {
    <# The extra limits for a checklist that came over the internet. See the top of this file. #>
    param($Config, $BuiltIn)
    # Line breaks belong in the policy text and nowhere else.
    $walk = {
        param($v, $at)
        if ($v -is [string]) { if ($v -match $(if ($at -ceq '.accept.text') { '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]' } else { '[\x00-\x1F\x7F]' })) { "$($at.TrimStart('.')): hidden characters are not allowed." } }
        elseif ($v -is [array]) { foreach ($x in $v) { & $walk $x $at } }
        elseif ($v -is [Management.Automation.PSCustomObject]) { foreach ($p in $v.PSObject.Properties) { & $walk $p.Value "$at.$($p.Name)" } }
    }
    & $walk $Config ''
    $opens = @(); $autos = @(); $paths = @()
    foreach ($i in $BuiltIn.items) {
        $f = Get-TdProp $i 'fix'; $with = Get-TdProp $f 'arguments' ''
        if ($f) { foreach ($o in $f.open) { $opens += "$o|$with" }; if (Get-TdProp $i 'autoOpen') { $autos += "$($i.autoOpen)|$($f.open -join '|')|$with" } }
        if ($i.check.type -eq 'file') { $paths += $i.check.path }
    }
    foreach ($i in $Config.items) {
        $f = Get-TdProp $i 'fix'; $with = Get-TdProp $f 'arguments' ''
        if ($f) { foreach ($o in $f.open) { if ("$o|$with" -cnotin $opens -and ($with -or -not (Test-TdWebLink $o))) { "'$($i.name)' wants to open something the built-in checklist does not open. Only https links can be added online." } } }
        if ((Get-TdProp $i 'autoOpen') -and "$($i.autoOpen)|$($f.open -join '|')|$with" -cnotin $autos) { "'$($i.name)' wants to open by itself, and the built-in checklist does not do that." }
        # SYSTEM looks at these files too. A path on another computer would make it sign in there.
        if ($i.check.type -eq 'file' -and $i.check.path -cnotin $paths -and
            ($i.check.path -notmatch '^([A-Za-z]:|%(ProgramFiles|ProgramFiles\(x86\)|ProgramW6432|ProgramData|LocalAppData|AppData|UserProfile|Public|WinDir|SystemRoot|SystemDrive)%)\\[^:%/*?"<>|]+$' -or $i.check.path -match '\\\\|\\\.\.?(\\|$)')) {
            "'$($i.name)' checks a file that is not on this computer's own drives."
        }
        if ($i.check.type -eq 'registry' -and $i.check.path -match '[*?/]|\\\\|\\\.\.?(\\|$)') { "'$($i.name)' has a registry path that is not written the right way." }
    }
    foreach ($t in @(Get-TdProp $Config 'startTasks' @())) { if ($t -cnotin @(Get-TdProp $BuiltIn 'startTasks' @())) { "startTasks: '$t' is not in the built-in checklist." } }
    # Someone who gets into the page must not be able to lock everyone's window or sign everyone out.
    $mine = Get-TdProp $Config 'accept'; $theirs = Get-TdProp $BuiltIn 'accept'
    foreach ($x in @(@('mustAnswer', 'They have to answer'), @('signOutOnDecline', 'Sign them out if they decline'))) {
        if ((Get-TdProp $mine $x[0] $false) -and -not (Get-TdProp $theirs $x[0] $false)) { "'$($x[1])' ($($x[0])) cannot be turned on here, because it is off in the checklist built into the Touchdown package. Turn it on in touchdown.json, build the package again and put it in Intune first." }
    }
    $sites = @(Get-TdProp $BuiltIn 'linkSites' @())
    $links = @([pscustomobject]@{ At = 'The help desk link'; Url = (Get-TdProp $Config.brand 'ticketUrl'); Was = @(Get-TdProp $BuiltIn.brand 'ticketUrl') }; [pscustomobject]@{ At = 'The policy link'; Url = (Get-TdProp $mine 'linkUrl'); Was = @(Get-TdProp $theirs 'linkUrl') })
    foreach ($l in $links) { if ($l.Url -and -not (Test-TdWebLink $l.Url)) { 'A web link is not written the right way.' } }
    if ($sites.Count) {
        foreach ($i in $Config.items) { foreach ($o in @(Get-TdProp (Get-TdProp $i 'fix') 'open' @())) { if (Test-TdWebLink $o) { $links += [pscustomobject]@{ At = "The button of '$($i.name)'"; Url = $o; Was = @($opens | ForEach-Object { $_ -replace '\|$', '' }) } } } }
        foreach ($l in $links) { if ($l.Url -and $l.Url -cnotin $l.Was -and (Test-TdWebLink $l.Url) -and -not (Test-TdLinkSite $l.Url $sites)) { "$($l.At) goes to $(([Uri]$l.Url).Host). The checklist built into the Touchdown package allows only links to $($sites -join ', ')." } }
    }
}

function ConvertFrom-TdChecklist {
    <# Text of an online checklist in. Out: Config, ready to use, or Problems in plain words. Never throws. #>
    param([string]$Text, [Parameter(Mandatory)]$BuiltIn, [Parameter(Mandatory)][string]$Root)
    $no = { param($p) [pscustomobject]@{ Config = $null; Problems = @($p); Version = '' } }
    try {
        if ($Text.Length -gt $script:MaxChecklistBytes) { return & $no 'The checklist is too big.' }
        try { $c = ConvertFrom-Json -InputObject $Text } catch { return & $no 'The checklist is not valid JSON.' }
        if ($c -isnot [Management.Automation.PSCustomObject]) { return & $no 'The checklist is not valid JSON.' }
        # The relay address and the list of allowed sites are built in. Whatever the online one says is thrown away before anything looks at it.
        foreach ($p in @($c.PSObject.Properties | Where-Object { $_.Name -in 'relayUrl', 'linkSites' })) { $c.PSObject.Properties.Remove($p.Name) }
        $c | Add-Member -NotePropertyName relayUrl -NotePropertyValue 'https://built.in'
        $schema = Get-Content -LiteralPath (Join-Path $Root 'touchdown.schema.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $bad = @(Test-TdSchema $c $schema $schema)
        if (-not $bad.Count) { $bad = @(Test-TdChecklistRule $c (Join-Path $Root 'Checks')) + @(Test-TdOnlineRule $c $BuiltIn) }
        if ($bad.Count) { return & $no $bad }
        $version = $c.version; $c.version = [string]$BuiltIn.version; $c.relayUrl = [string]$BuiltIn.relayUrl
        $sites = Get-TdProp $BuiltIn 'linkSites'; if ($sites) { $c | Add-Member -NotePropertyName linkSites -NotePropertyValue $sites }
        [pscustomobject]@{ Config = $c; Problems = @(); Version = $version }
    } catch { & $no "The checklist could not be checked: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------- the last good copy
function Read-TdOnlineCopy {
    <# The kept copy as text, or ''. Only if SYSTEM or an administrator wrote it: people can read this folder but not write in it. #>
    param([Parameter(Mandatory)][string]$Root, [string[]]$Owners = $script:SafeOwners)
    try {
        $f = Get-Item -LiteralPath (Join-Path $Root $script:OnlineFile) -Force -ErrorAction Stop
        if (($f.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $f.Length -gt $script:MaxChecklistBytes * 2) { return '' }
        $fs = [IO.File]::Open($f.FullName, 'Open', 'Read', 'ReadWrite, Delete')
        try {
            if ($fs.GetAccessControl().GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $Owners) { return '' }
            (New-Object IO.StreamReader $fs, ([Text.Encoding]::UTF8)).ReadToEnd()
        } finally { $fs.Dispose() }
    } catch { '' }
}

function Get-TdActiveConfig {
    <# The checklist to use right now: the last good online copy, or the built-in one. Reads only from this computer, so it never waits. #>
    param([Parameter(Mandatory)][string]$Root, [string[]]$Owners = $script:SafeOwners)
    $built = Read-TdConfig (Join-Path $Root 'touchdown.json')
    $text = Read-TdOnlineCopy $Root $Owners
    if ($text) { $x = ConvertFrom-TdChecklist $text $built $Root; if ($x.Config) { return $x.Config } }
    $built
}

# ---------------------------------------------------------------- downloading (SYSTEM only)
function Receive-TdChecklist {
    <# One request. Code is the web answer, or 0 when there was none. Never follows a link to somewhere else. #>
    param([Parameter(Mandatory)][string]$Url, $Certificate, [string]$ETag)
    $out = [pscustomobject]@{ Code = 0; Text = ''; ETag = ''; Why = '' }; $resp = $null
    try {
        $q = [Net.HttpWebRequest]::Create($Url); $q.Timeout = 15000; $q.ReadWriteTimeout = 10000; $q.AllowAutoRedirect = $false; $q.Accept = 'application/json'
        if ($Certificate) { [void]$q.ClientCertificates.Add($Certificate) }
        if ($ETag) { $q.Headers['If-None-Match'] = $ETag }
        try { $resp = $q.GetResponse() } catch { $web = $_.Exception.GetBaseException(); if ($web -isnot [Net.WebException] -or -not $web.Response) { throw }; $resp = $web.Response }
        $out.Code = [int]$resp.StatusCode
        if ($out.Code -ne 200) { return $out }
        $in = $resp.GetResponseStream(); $mem = New-Object IO.MemoryStream; $buf = New-Object byte[] 16384; $end = [DateTime]::UtcNow.AddSeconds(30)
        while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
            $mem.Write($buf, 0, $n)
            if ($mem.Length -gt $script:MaxChecklistBytes) { $out.Why = 'The checklist is too big.'; break }
            if ([DateTime]::UtcNow -gt $end) { $out.Code = 0; $out.Why = 'The download was too slow.'; return $out }
        }
        if (-not $out.Why) { try { $out.Text = (New-Object Text.UTF8Encoding $false, $true).GetString($mem.ToArray()).TrimStart([char]0xFEFF) } catch { $out.Why = 'The checklist is not plain UTF-8 text.' } }
        $tag = [string]$resp.Headers['ETag']; if ($tag.Length -le 200) { $out.ETag = $tag }
        if ($out.Why) { $q.Abort() }
    } catch { $out.Code = 0; $out.Why = $_.Exception.GetBaseException().Message } finally { if ($resp) { $resp.Dispose() } }
    $out
}

function Update-TdOnlineChecklist {
    <# Gets the online checklist if it changed. Config is set only when there is a new good one. Say is set when there is something IT should know, once. #>
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)]$BuiltIn, $Certificate, [string[]]$Owners = $script:SafeOwners)
    $note = Join-Path $Paths.Root 'Private\online.json'; $copy = Join-Path $Paths.Root $script:OnlineFile
    $was = $null; if (Test-Path -LiteralPath $note) { try { $was = Get-Content -LiteralPath $note -Raw -Encoding UTF8 | ConvertFrom-Json } catch { } }
    $out = [pscustomobject]@{ Ok = $false; Config = $null; Say = '' }
    $kept = Read-TdOnlineCopy $Paths.Root $Owners
    # Our own note says what the copy should look like. If it does not match, something changed it: throw it away and get a new one.
    if ((Test-Path -LiteralPath $copy) -and (-not $kept -or (Get-TdTextHash $kept) -ne (Get-TdProp $was 'sha256' ''))) { Remove-Item -LiteralPath $copy -Force -ErrorAction SilentlyContinue; $kept = '' }
    # Ask "only if it changed" when we still have what we got last time, or when we refused it.
    # A newer Touchdown may accept what an older one refused, so then ask for all of it again.
    $again = (Get-TdProp $was 'refused') -and (Get-TdProp $was 'refusedBy' '') -ne [string]$BuiltIn.version
    $tag = if (-not $again -and ($kept -or (Get-TdProp $was 'refused'))) { Get-TdProp $was 'etag' '' } else { '' }
    $base = $BuiltIn.relayUrl.TrimEnd('/')
    foreach ($route in '/api/config', '/config') {          # today's relay has no /api in front of its addresses
        $r = Receive-TdChecklist "$base$route" $Certificate $tag
        if ($r.Code -ne 404) { break }
    }
    if ($r.Code -in 304, 404) { $out.Ok = $true; return $out }          # nothing new, or nothing uploaded: carry on with what we have
    if ($r.Code -ne 200) { $script:LastConfigError = if ($r.Why) { $r.Why } else { "HTTP $($r.Code)" }; return $out }
    $out.Ok = $true
    $save = { param($Sha, $Refused) Save-TdSafely $note ([pscustomobject]@{ etag = $r.ETag; sha256 = $Sha; refused = $Refused; refusedBy = $(if ($Refused) { [string]$BuiltIn.version } else { '' }) } | ConvertTo-Json) }
    $x = if ($r.Why) { [pscustomobject]@{ Config = $null; Problems = @($r.Why); Version = '' } } else { ConvertFrom-TdChecklist $r.Text $BuiltIn $Paths.Root }
    $sum = if ($kept) { Get-TdProp $was 'sha256' '' } else { '' }
    if (-not $x.Config) {
        $why = $x.Problems[0]; if ($x.Problems.Count -gt 1) { $why += " And $($x.Problems.Count - 1) more." }
        $id = Get-TdTextHash "$($r.Text)|$why"
        if ((Get-TdProp $was 'refused') -ne $id) { $out.Say = "The online checklist has a problem and was NOT used. $why" }
        & $save $sum $id
        return $out
    }
    # Kept without the parts this computer has no use for: message wording is for IT, and everyone here can read this file.
    $keep = ConvertFrom-Json -InputObject $r.Text
    foreach ($n in 'relayUrl', 'messages', '$schema') { foreach ($p in @($keep.PSObject.Properties | Where-Object { $_.Name -eq $n })) { $keep.PSObject.Properties.Remove($p.Name) } }
    $text = $keep | ConvertTo-Json -Depth 20; $new = Get-TdTextHash $text
    if ($new -ne $sum) {
        Save-TdSafely $copy $text
        $out.Config = $x.Config; $out.Say = "Using the online checklist, version $($x.Version)."
    }
    & $save $new ''
    $out
}
