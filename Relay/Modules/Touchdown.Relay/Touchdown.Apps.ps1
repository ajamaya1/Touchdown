<#
  Touchdown.Apps.ps1
  The apps in Intune, for the Configurator: an admin searches them and picks what people see while a computer is set up. Part of Touchdown.Relay.psm1. Only the live page app uses it.

  Off until somebody turns it on in Setup. Then the managed identity of the live page app has one right in Microsoft Graph, DeviceManagementApps.Read.All. It can read and nothing else.
  Only an admin of the Configurator gets an answer, checked again for every request, and a request must come from our own page.
  The page gets names, publishers, kinds, pictures, "assigned", "required" and a finished check. Never a script, an install command, a group or an address in Graph.

  How a computer sees that an app is installed comes from the detection rule in Intune. Nothing is guessed: a rule Touchdown cannot follow exactly is not used, and the page says why.
  The list, the kinds of apps and "assigned" come from the beta of Graph, because v1.0 does not describe Store apps, Microsoft 365 Apps and "assigned".
#>
$script:AppsAt       = 'https://graph.microsoft.com'
$script:AppsPath     = '/beta/deviceAppManagement/mobileApps'
$script:AppsSeconds  = 300          # how long the list is shared by everyone
$script:AppsAgain    = 15           # "Read again" gets a new list, but not more often than this
$script:AppsPages    = 20
$script:AppsMost     = 2000         # Windows apps in the list
$script:AppsListTime = 40           # seconds for the whole list
$script:AppsWait     = 10           # seconds to wait while somebody else gets the list
$script:AppsValueMax = 200          # letters in a registry value that is filled in
$script:AppsOneTime  = 15           # seconds for one app, or for some pictures
$script:AppsMaxBytes = 8MB          # of one answer from Graph
$script:AppsIcons    = 10           # pictures in one request
$script:AppsIconMax  = 200KB        # a bigger picture is left out
# The kinds of apps for Windows. Anything else in Intune is for phones and Macs, or only a link.
$script:AppTypes = @{
    win32LobApp = 'win32'; win32CatalogApp = 'catalog'; windowsMobileMSI = 'msi'; windowsUniversalAppX = 'appx'; windowsAppX = 'appx'; winGetApp = 'store'
    microsoftStoreForBusinessApp = 'oldstore'; officeSuiteApp = 'office'; windowsMicrosoftEdgeApp = 'edge'
}
$script:AppVersion = '\A[0-9]{1,9}(\.[0-9]{1,9}){0,3}\z'
$script:AppCode    = '\A\{[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\}\z'
$script:AppOwnPlace = '\A%(UserProfile|AppData|LocalAppData)%\\'          # another folder for each person

# ---------------------------------------------------------------- asking Graph
function New-TdAppStop {
    <# Why there is no answer. State: permission, busy, gone or down. Say is for the log only: fixed words and a number, never what Graph or the sign-in said. #>
    param([Parameter(Mandatory)][string]$State, [string]$Say, [int]$Seconds)
    $e = [InvalidOperationException]::new($Say); $e.Data['state'] = $State; $e.Data['seconds'] = $Seconds; $e
}

function Send-TdAppRequest {
    <# One request to Graph, with a limit on time and size. Code 0: no answer. Code -1: the answer is too big. The sign-in goes to Graph and nowhere else, and a redirect is not followed. #>
    param([Parameter(Mandatory)][string]$Uri, [Parameter(Mandatory)][string]$Token, [double]$Seconds = 15, [string]$Body)
    if (-not $Uri.StartsWith("$script:AppsAt/", [StringComparison]::Ordinal)) { throw (New-TdAppStop down 'Graph gave an address that is not its own.') }
    $out = [pscustomobject]@{ Code = 0; Text = ''; Retry = 0 }; $h = [Net.Http.HttpClientHandler]::new(); $h.AllowAutoRedirect = $false; $h.UseCookies = $false
    $c = [Net.Http.HttpClient]::new($h); $stop = [Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds([Math]::Max(0.1, $Seconds))); $q = $r = $in = $null
    try {
        $q = [Net.Http.HttpRequestMessage]::new($(if ($Body) { 'POST' } else { 'GET' }), $Uri); $q.Headers.Authorization = [Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $Token)
        if ($Body) { $q.Content = [Net.Http.StringContent]::new($Body, [Text.Encoding]::UTF8, 'application/json') }
        $r = $c.SendAsync($q, [Net.Http.HttpCompletionOption]::ResponseHeadersRead, $stop.Token).GetAwaiter().GetResult(); $code = [int]$r.StatusCode
        $after = $r.Headers.RetryAfter; if ($after) { $out.Retry = [int][Math]::Ceiling([Math]::Clamp($(if ($null -ne $after.Delta) { $after.Delta.TotalSeconds } else { ($after.Date - [DateTimeOffset]::UtcNow).TotalSeconds }), 1, 86400)) }
        # Only an answer that is used is read. What Graph says about a mistake is not wanted here, and not in the log.
        if ($code -eq 200) {
            $in = $r.Content.ReadAsStreamAsync($stop.Token).GetAwaiter().GetResult(); $all = [IO.MemoryStream]::new(); $part = [byte[]]::new(65536)
            while (($n = $in.ReadAsync($part, 0, $part.Length, $stop.Token).GetAwaiter().GetResult()) -gt 0) { if ($all.Length + $n -gt $script:AppsMaxBytes) { $out.Code = -1; return $out }; $all.Write($part, 0, $n) }
            $out.Text = [Text.Encoding]::UTF8.GetString($all.ToArray())
        }
        $out.Code = $code
    } catch { $out.Code = 0 } finally { foreach ($x in $in, $r, $q, $c, $h, $stop) { if ($x) { $x.Dispose() } } }
    $out
}

function Set-TdAppPause {
    <# Graph said how long to wait. Everyone waits, also on the next request. #>
    param([int]$Seconds)
    $s = Get-TdStore 'AppsPause'; $to = [DateTime]::UtcNow.AddSeconds($(if ($Seconds -gt 0) { $Seconds } else { 30 })); if (-not $s.Data -or $s.Data -lt $to) { $s.Data = $to }
}

function Get-TdAppPause {
    $to = (Get-TdStore 'AppsPause').Data; if ($to) { [int][Math]::Max(0, [Math]::Ceiling(($to - [DateTime]::UtcNow).TotalSeconds)) } else { 0 }
}

function Invoke-TdAppGraph {
    <# The answer of Graph as data. Until: when the whole job has to be ready. Throws what New-TdAppStop makes. #>
    param([Parameter(Mandatory)][string]$Uri, [Parameter(Mandatory)][DateTime]$Until, [string]$Body)
    for ($n = 1; ; $n++) {
        $wait = Get-TdAppPause
        if ($wait) {
            # A short wait is done here, once. A longer one is for the person: the page says how long.
            if ($n -gt 2 -or $wait -gt 5 -or [DateTime]::UtcNow.AddSeconds($wait + 2) -gt $Until) { throw (New-TdAppStop busy 'Graph asked to wait.' $wait) }
            Start-Sleep -Seconds $wait
        }
        $left = ($Until - [DateTime]::UtcNow).TotalSeconds; if ($left -le 0) { throw (New-TdAppStop down 'Graph took too long.') }
        try { $token = Get-TdToken 'https://graph.microsoft.com' } catch { throw (New-TdAppStop down "No sign-in for Graph ($($_.Exception.GetType().Name)).") }
        $r = Send-TdAppRequest -Uri $Uri -Token $token -Seconds ([Math]::Min($left, 20)) -Body $Body
        if ($r.Code -eq 429 -or ($r.Code -eq 503 -and $r.Retry)) { Set-TdAppPause $r.Retry; if ($n -lt 3) { continue } }
        if ($r.Code -in 401, 403) { $script:Tokens.Remove('https://graph.microsoft.com'); throw (New-TdAppStop permission "Graph said no (HTTP $($r.Code)).") }          # the next request asks Azure for a new one, in case the right was just given
        if ($r.Code -eq 404) { throw (New-TdAppStop gone 'Graph does not have this app.') }
        if ($r.Code -ne 200) { throw (New-TdAppStop down $(switch ($r.Code) { 0 { 'Graph did not answer in time.' } -1 { 'The answer of Graph is too big.' } default { "Graph did not work (HTTP $($r.Code))." } })) }
        try { $data = $r.Text | ConvertFrom-Json -AsHashtable -Depth 40 -DateKind String } catch { $data = $null }
        if ($data -isnot [Collections.IDictionary]) { throw (New-TdAppStop down 'The answer of Graph could not be read.') }
        return $data
    }
}

# ---------------------------------------------------------------- what the page gets
function Get-TdAppWord { param($Value, [int]$Max) $t = if ($Value -is [string]) { ($Value -replace '[\p{C}\s]+', ' ').Trim() } else { '' }; if ($t.Length -gt $Max) { $t.Substring(0, $Max).TrimEnd() } else { $t } }
function Get-TdAppType { param($App) $t = ([string]$App['@odata.type']) -replace '\A#microsoft\.graph\.'; [string]$script:AppTypes[$t] }

function Read-TdAppList {
    <# Every app for Windows: id, name, publisher, kind and whether it is assigned. Whole is false when there were more than fit. #>
    $until = [DateTime]::UtcNow.AddSeconds($script:AppsListTime); $uri = "$script:AppsAt$script:AppsPath`?`$select=id,displayName,publisher,isAssigned"; $all = [Collections.Generic.List[object]]::new(); $whole = $true; $seen = [Collections.Generic.HashSet[string]]::new()
    for ($n = 1; $uri; $n++) {
        if ($n -gt $script:AppsPages -or $all.Count -ge $script:AppsMost) { $whole = $false; break }
        $page = Invoke-TdAppGraph $uri $until
        foreach ($a in @($page['value'])) {
            if ($a -isnot [Collections.IDictionary]) { continue }
            $id = ConvertTo-TdObjectId $a['id']; $type = Get-TdAppType $a; $name = Get-TdAppWord $a['displayName'] 200
            if (-not $id -or -not $type -or -not $name -or -not $seen.Add($id)) { continue }
            if ($all.Count -ge $script:AppsMost) { $whole = $false; break }
            $all.Add([ordered]@{ id = $id; name = $name; publisher = (Get-TdAppWord $a['publisher'] 100); type = $type; assigned = $(if ($a['isAssigned'] -is [bool]) { $a['isAssigned'] } else { $null }) })
        }
        $uri = [string]$page['@odata.nextLink']
        # The next page has to be more of the same list. Anything else would take the sign-in somewhere else.
        if ($uri -and -not $uri.StartsWith("$script:AppsAt$script:AppsPath`?", [StringComparison]::Ordinal)) { throw (New-TdAppStop down 'Graph gave another address for the next page.') }
    }
    @{ Apps = @($all | Sort-Object { $_.name }, { $_.id }); Whole = $whole }
}

function Get-TdAppList {
    <# The list, shared by everyone for a few minutes. -Again: somebody asked for a new one. Only one request at a time gets it from Graph. The others wait a moment, then they are told that it is busy. They never get it themselves. #>
    param([switch]$Again)
    $from = [DateTime]::UtcNow.AddSeconds(-$(if ($Again) { $script:AppsAgain } else { $script:AppsSeconds })); $store = Get-TdStore 'Apps'
    $data = $store.Data; if ($data -and $data.ReadyUtc -ge $from) { return $data }
    if (-not $store.Gate.Wait([int](1000 * $script:AppsWait))) { $e = New-TdAppStop busy 'Somebody else is still getting the list.' 10; $e.Data['reading'] = $true; throw $e }
    try {
        $data = $store.Data; if ($data -and $data.ReadyUtc -ge $from) { return $data }
        $data = Read-TdAppList; $data.ReadyUtc = [DateTime]::UtcNow; $store.Data = $data; $data
    } finally { [void]$store.Gate.Release() }
}

# ---------------------------------------------------------------- a detection rule as a check
function Test-TdAppCheck {
    <# Would a computer take this check from the internet? The same rules as for publishing. #>
    param([Parameter(Mandatory)]$Check)
    $rule = Get-TdClientRule; $c = @{ brand = @{}; items = @(@{ id = 'a'; name = 'App'; required = $true; check = $Check }) } | ConvertTo-Json -Depth 6
    -not @(& $rule { param($t)
        $x = ConvertFrom-Json -InputObject $t; $schema = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText("$script:Folder/touchdown.schema.json"))
        Test-TdSchema $x.items[0].check $schema.definitions.check $schema 'check'; Test-TdOnlineRule $x ('{"items":[],"brand":{}}' | ConvertFrom-Json) } $c).Count
}

function Test-TdAppKey {
    <# Could this value be a license key? Groups like AB12-CD34-EF56, or a long row of letters and digits. Better once too often: the admin is only asked to look. #>
    param([string]$Value)
    $v = $Value.Trim(); if ($v -match '\A[a-z0-9]{4,12}([-_ ][a-z0-9]{4,12}){2,}\z') { return $v -match '[0-9]' -or $v -cmatch '\A[A-Z]+([-_][A-Z]+)+\z' }
    $v -match '\A[a-z0-9+/=_-]{16,}\z' -and $v -match '[0-9]' -and $v -match '[a-z]'
}

function ConvertFrom-TdAppRule {
    <# One detection rule of Intune. Check: what Touchdown looks for, or nothing, and then Why says why not.
       Close: the nearest Touchdown can do, and the admin has to agree. Late: only seen after the person signs in. Own: Intune installs the app for the person, not for the computer. #>
    param([Parameter(Mandatory)]$Rule, [bool]$Own)
    $no = { param($w) [pscustomobject]@{ Check = $null; Why = $w; Close = $false; Late = $false } }
    $yes = {
        param($c, $close = '', $late = $false)
        if (-not (Test-TdAppCheck $c)) { return & $no 'Intune looks in a place that Touchdown does not look in.' }
        [pscustomobject]@{ Check = $c; Why = $close; Close = [bool]$close; Late = $late }
    }
    # Adds the version to a check, or gives the reason why that is not possible.
    $version = {
        param($c, $how, $v)
        $v = ([string]$v).Trim()
        if ($v -cnotmatch $script:AppVersion -or $how -cnotin 'greaterThanOrEqual', 'equal') { return & $no 'Intune compares the version in a way that Touchdown does not know.' }
        $c.minVersion = $v; & $yes $c $(if ($how -ceq 'equal') { "Intune wants exactly version $v. Touchdown can only look for $v or newer." } else { '' }) ($c.type -eq 'file' -and $c.path -match $script:AppOwnPlace)
    }
    $kind = ([string]$Rule['@odata.type']) -replace '\A#microsoft\.graph\.win32LobApp' -replace '(Rule|Detection)\z'; $bit32 = $Rule['check32BitOn64System'] -eq $true
    $op = [string]($Rule['operationType'] ?? $Rule['detectionType']); $how = [string]$Rule['operator']; $value = [string]($Rule['comparisonValue'] ?? $Rule['detectionValue'])
    switch -CaseSensitive ($kind) {
        'PowerShellScript' { return & $no 'Intune checks this app with a script, and Touchdown cannot use that.' }
        'ProductCode' {
            $code = ([string]$Rule['productCode']).Trim(); if ($code -cnotmatch $script:AppCode) { return & $no 'The product code in Intune is not written the right way.' }
            $c = [ordered]@{ type = 'msi'; code = $code.ToUpperInvariant() }; $how = [string]$Rule['productVersionOperator']
            if ($how -cin '', 'notConfigured') { return & $yes $c }
            return & $version $c $how $Rule['productVersion']
        }
        'FileSystem' {
            $folder = ([string]$Rule['path']).Trim().TrimEnd('\'); $file = ([string]$Rule['fileOrFolderName']).Trim().Trim('\')
            if (-not $folder -or -not $file) { return & $no 'The file rule in Intune is not complete.' }
            if ($op -cin 'modifiedDate', 'createdDate') { return & $no 'Intune looks at the date of a file, and Touchdown cannot do that.' }
            if ($op -cin 'sizeInMB', 'sizeInMBLessThanOrEqual', 'sizeInBytes') { return & $no 'Intune looks at the size of a file, and Touchdown cannot do that.' }
            if ($op -cnotin 'exists', 'version') { return & $no $(if ($op -ceq 'doesNotExist') { 'Intune looks for a file that is gone, and Touchdown cannot do that.' } else { 'Intune looks at this file in a way that Touchdown does not know.' }) }
            # A 32-bit program sees two of these places somewhere else. Touchdown looks the way a 64-bit program does.
            if ($bit32) { if ($folder -match '\\(System32|Sysnative)(\\|\z)') { return & $no 'Intune looks in the 32-bit system folder, and Touchdown does not look there.' }; $folder = $folder -replace '\A%ProgramFiles%(?=\\|\z)', '%ProgramFiles(x86)%' }
            $c = [ordered]@{ type = 'file'; path = "$folder\$file" }; $late = $c.path -match $script:AppOwnPlace
            if ($late -and -not $Own) { return & $no 'Intune looks in a folder of its own account, and Touchdown would look in the one of the person.' }
            if ($op -ceq 'exists') { return & $yes $c '' $late }
            return & $version $c $how $value
        }
        'Registry' {
            $key = ([string]$Rule['keyPath']).Trim().TrimEnd('\') -replace '\A(Computer\\)?(HKEY_LOCAL_MACHINE|HKLM):?\\', 'HKLM:\' -replace '\A(Computer\\)?(HKEY_CURRENT_USER|HKCU):?\\', 'HKCU:\'; $name = [string]$Rule['valueName']
            if ($key -cnotmatch '\AHK(LM|CU):\\.') { return & $no 'Intune looks in a part of the registry that Touchdown does not look in.' }
            if ($key.StartsWith('HKCU:') -and -not $Own) { return & $no 'Intune looks in the registry of its own account, and Touchdown would look in the one of the person.' }
            if ($bit32 -and $key -match '\A(HKLM|HKCU):\\SOFTWARE\\(.+)\z' -and $key -notmatch '\\WOW6432Node(\\|\z)') {
                # Windows keeps some parts once and others twice. Only where it is certain that there are two.
                $part = $Matches[2]
                if ($part -match '\A(Classes|Policies|RegisteredApplications)(\\|\z)' -or ($part -match '\AMicrosoft\\' -and $part -notmatch '\AMicrosoft\\Windows\\CurrentVersion\\Uninstall\\')) { return & $no 'Intune looks in the 32-bit part of the registry, and here it is not certain which part that is.' }
                if ($key.StartsWith('HKLM:')) { $key = "HKLM:\SOFTWARE\WOW6432Node\$part" }
            }
            $c = [ordered]@{ type = 'registry'; path = $key }; if ($name) { $c.name = $name }
            if ($op -ceq 'exists') { return & $yes $c '' $true }
            if ($op -ceq 'doesNotExist') { return & $no 'Intune looks for a registry setting that is gone, and Touchdown cannot do that.' }
            # A number is compared as text, so it has to be written the way the computer writes it.
            if ($name -and $how -ceq 'equal' -and ($op -ceq 'string' -or ($op -ceq 'integer' -and $value -cmatch '\A(0|[1-9][0-9]{0,8})\z'))) {
                if ($value.Length -gt $script:AppsValueMax) { return & $no 'Intune looks for a very long value in the registry, and Touchdown does not fill that in.' }
                $c.equals = $value; return & $yes $c $(if (Test-TdAppKey $value) { 'This value looks like a license key. It would be in your checklist, and every new computer gets it.' } else { '' }) $true
            }
            return & $no 'Intune compares a registry setting in a way that Touchdown does not know.'
        }
    }
    & $no 'Intune checks this app in a way that Touchdown does not know.'
}

function Get-TdAppCheck {
    <# What a picked app fills in. Need: ready, confirm (the nearest there is, or Touchdown's own check), choose (Intune wants more than one thing) or fill (the admin types it). #>
    param([Parameter(Mandatory)]$App)
    $out = [ordered]@{ need = 'fill'; why = ''; check = $null; late = $false; choices = @(); kind = 'app' }; $type = Get-TdAppType $App; $own = [string]$App['installExperience']?['runAsAccount'] -ceq 'user'
    $one = { param($r) $out.why = $r.Why; if ($r.Check) { $out.check = $r.Check; $out.late = $r.Late; $out.need = if ($r.Close) { 'confirm' } else { 'ready' } } }
    switch ($type) {
        { $_ -in 'win32', 'catalog' } {
            $rules = @($App['rules'] | Where-Object { $_ -is [Collections.IDictionary] -and $_['ruleType'] -ceq 'detection' }); if (-not $rules.Count) { $rules = @($App['detectionRules'] | Where-Object { $_ -is [Collections.IDictionary] }) }          # the beta has the same rules under two names
            if (-not $rules.Count) { $out.why = 'Intune did not say how it checks this app.'; break }
            $read = @($rules | Select-Object -First 25 | ForEach-Object { ConvertFrom-TdAppRule $_ $own })
            if ($rules.Count -eq 1) { & $one $read[0]; break }
            $good = @($read | Where-Object { $_.Check }); $out.why = "Intune checks $($rules.Count) things and wants all of them. Touchdown can check only one."
            if (-not $good.Count) { $out.why += ' None of them can be used here.'; break }
            if ($good.Count -lt $rules.Count) { $out.why += " $($rules.Count - $good.Count) of them cannot be used here." }
            $out.need = 'choose'; $out.choices = @($good | ForEach-Object { [ordered]@{ check = $_.Check; why = $_.Why; late = $_.Late } })
        }
        'msi' {
            $v = $App['ignoreVersionDetection'] -ne $true -and $App['productVersion']
            & $one (ConvertFrom-TdAppRule @{ '@odata.type' = '#microsoft.graph.win32LobAppProductCodeRule'; productCode = $App['productCode']; productVersionOperator = $(if ($v) { 'equal' } else { 'notConfigured' }); productVersion = $App['productVersion'] } $own)
        }
        'appx' {
            $out.kind = 'appx'; $name = [string]$App['identityName']; $c = [ordered]@{ type = 'appx'; name = $name }
            if ($name -cmatch '\A[A-Za-z0-9.-]{3,50}\z' -and (Test-TdAppCheck $c)) { $out.check = $c; $out.need = 'ready' } else { $out.why = 'Intune did not give the package name of this app.' }
        }
        'office' { $out.check = [ordered]@{ type = 'app'; name = 'Microsoft 365 Apps*' }; $out.need = 'confirm'; $out.why = 'Intune does not say how it checks Microsoft 365 Apps. This is the check Touchdown itself uses for it.' }
        { $_ -in 'store', 'oldstore' } { $out.kind = 'appx'; $out.why = 'Intune does not say how to find a Store app on the computer.' }
        default { $out.why = 'Intune does not say how to find this app on the computer.' }
    }
    $out
}

function Get-TdAppNeed {
    <# Is the app required for at least one group? $null when Intune did not say. The groups themselves stay here. #>
    param([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][DateTime]$Until)
    try { $a = Invoke-TdAppGraph "$script:AppsAt/v1.0/deviceAppManagement/mobileApps/$Id/assignments" $Until } catch { return $null }
    [bool]@($a['value'] | Where-Object { $_ -is [Collections.IDictionary] -and $_['intent'] -ceq 'required' -and [string]$_['target']?['@odata.type'] -cnotmatch 'exclusionGroupAssignmentTarget\z' }).Count
}

# ---------------------------------------------------------------- pictures
function Get-TdAppIconSide {
    <# The width and height a PNG or JPEG says it has. Nothing when it does not say so before the picture itself begins. #>
    param([Parameter(Mandatory)][byte[]]$Bytes, [Parameter(Mandatory)][string]$Kind)
    $two = { param($i) 256 * $Bytes[$i] + $Bytes[$i + 1] }
    if ($Kind -eq 'png') { foreach ($i in 16, 20) { 65536 * (& $two $i) + (& $two ($i + 2)) }; return }
    for ($at = 2; $at + 9 -le $Bytes.Length) {
        if ($Bytes[$at] -ne 0xFF) { return }; $mark = $Bytes[$at + 1]
        if ($mark -eq 0xFF) { $at++; continue }          # room between two parts
        if ($mark -ge 0xC0 -and $mark -le 0xCF -and $mark -notin 0xC4, 0xC8, 0xCC) { & $two ($at + 7); & $two ($at + 5); return }
        $long = & $two ($at + 2); if ($mark -lt 0xC0 -or $mark -in 0xD8, 0xD9, 0xDA -or $long -lt 2) { return }
        $at += 2 + $long
    }
}

function ConvertTo-TdAppIcon {
    <# A picture from Intune as an address the page can show, or '' when it is not a small PNG or JPEG. Anybody who may add apps in Intune chose it, so its own bytes decide what it is and not what it says it is. #>
    param($Icon)
    $v = if ($Icon -is [Collections.IDictionary]) { $Icon['value'] }; if ($v -isnot [string] -or -not $v -or $v.Length -gt [Math]::Ceiling($script:AppsIconMax / 3) * 4) { return '' }
    try { $b = [Convert]::FromBase64String($v) } catch { return '' }
    if ($b.Length -lt 33) { return '' }
    $kind = switch -Regex ([Convert]::ToHexString($b, 0, 16)) { '\A89504E470D0A1A0A0000000D49484452\z' { 'png' } '\AFFD8FF' { 'jpeg' } }
    if (-not $kind) { return '' }
    $sides = @(Get-TdAppIconSide $b $kind); if ($sides.Count -ne 2 -or @($sides | Where-Object { $_ -lt 1 -or $_ -gt 2048 }).Count) { return '' }          # small in bytes, but huge on the screen
    "data:image/$kind;base64,$([Convert]::ToBase64String($b))"
}

function Get-TdAppIcon {
    <# Pictures of some apps in one request to Graph: id and address. An app without one, or with one that is not allowed, has ''. One that Graph did not answer for is left out, so the page can ask again. #>
    param([Parameter(Mandatory)][string[]]$Id)
    $body = @{ requests = @($Id | ForEach-Object { @{ id = $_; method = 'GET'; url = "/deviceAppManagement/mobileApps/$_`?`$select=id,largeIcon" } }) } | ConvertTo-Json -Depth 4 -Compress
    $r = Invoke-TdAppGraph "$script:AppsAt/beta/`$batch" ([DateTime]::UtcNow.AddSeconds($script:AppsOneTime)) $body; $out = [ordered]@{}
    foreach ($a in @($r['responses'])) {
        if ($a -isnot [Collections.IDictionary] -or $a['id'] -cnotin $Id) { continue }
        if ($a['status'] -eq 429) { $s = 0; [void][int]::TryParse([string]$a['headers']?['Retry-After'], [ref]$s); Set-TdAppPause $s }
        elseif ($a['status'] -eq 200 -and $a['body'] -is [Collections.IDictionary]) { $out[$a['id']] = ConvertTo-TdAppIcon $a['body']['largeIcon'] }
        elseif ($a['status'] -eq 404) { $out[$a['id']] = '' }
    }
    $out
}

# ---------------------------------------------------------------- the address of the page
function Invoke-TdApps {
    <# Three questions of the Configurator. Nothing sent: the list. again: a new list. id: what one app fills in. icons: the pictures of some apps.
       It reads, but it is a POST: then the same check as for changes proves that our own page asks, and no other website can make a browser of an admin keep Graph busy.
       State says how it went: ok, permission, busy, gone or down. An app or a picture is only looked up when it is on the list. #>
    param([Parameter(Mandatory)]$Request)
    $me = Get-TdAdmin $Request
    if ($me.Code -ne 200) { if ($me.Id) { Write-TdAccessLine $me.Id 'apps' "refused $($me.Code)" }; return New-TdAnswer $me.Code @{ message = $me.Message } }
    if (-not (Test-TdPost $Request)) { Write-TdAccessLine $me.Id 'apps' 'refused 403'; return New-TdAnswer 403 @{ message = 'This did not come from the Touchdown page.' } }
    $raw = [string]$Request.RawBody; if ($raw.Length -gt 2000) { Write-TdAccessLine $me.Id 'apps' 'refused 403'; return New-TdAnswer 403 @{ message = 'This is too big.' } }
    $sent = $null; try { $sent = $raw | ConvertFrom-Json -AsHashtable -Depth 4 -DateKind String } catch { }
    $bad = New-TdAnswer 400 @{ message = 'What the page sent could not be read.' }; if ($sent -isnot [Collections.IDictionary]) { return $bad }
    try {
        if ($sent.Contains('icons')) {
            $ids = @(@($sent['icons']) | ForEach-Object { ConvertTo-TdObjectId $_ } | Select-Object -Unique); if (-not $ids.Count -or $ids.Count -gt $script:AppsIcons -or '' -in $ids) { return $bad }
            $known = @((Get-TdAppList).Apps | ForEach-Object { $_.id }); $ids = @($ids | Where-Object { $_ -cin $known }); return New-TdAnswer 200 ([ordered]@{ state = 'ok'; icons = $(if ($ids.Count) { Get-TdAppIcon $ids } else { @{} }) })
        }
        if ($sent.Contains('id')) {
            $id = ConvertTo-TdObjectId $sent['id']; if (-not $id) { return $bad }
            $line = (Get-TdAppList).Apps | Where-Object { $_.id -ceq $id }; if (-not $line) { throw (New-TdAppStop gone 'This app is not on the list.') }
            Write-TdAccessLine $me.Id 'apps' "looked up $id"
            $until = [DateTime]::UtcNow.AddSeconds($script:AppsOneTime); $app = Invoke-TdAppGraph "$script:AppsAt$script:AppsPath/$id" $until
            $a = Get-TdAppCheck $app; $a.required = Get-TdAppNeed $id $until; return New-TdAnswer 200 ([ordered]@{ state = 'ok'; app = $a })
        }
        $l = Get-TdAppList -Again:($sent['again'] -eq $true); Write-TdAccessLine $me.Id 'apps' 'read the list'
        New-TdAnswer 200 ([ordered]@{ state = 'ok'; apps = @($l.Apps); whole = $l.Whole; seconds = [int]([DateTime]::UtcNow - $l.ReadyUtc).TotalSeconds })
    } catch {
        $d = $_.Exception.Data; $state = [string]$d['state']
        if ($state) { Write-Warning "The apps in Intune could not be read: $($_.Exception.Message)" -WarningAction Continue }
        else { $state = 'down'; Write-Error -ErrorAction Continue "The apps in Intune could not be read: $($_.Exception.GetType().Name), line $($_.InvocationInfo.ScriptLineNumber)." }          # never its words
        $say = [ordered]@{ state = $state }; if ($state -eq 'busy') { $say.seconds = [int]$d['seconds']; if ($d['reading']) { $say.reading = $true } }; New-TdAnswer 200 $say
    }
}
