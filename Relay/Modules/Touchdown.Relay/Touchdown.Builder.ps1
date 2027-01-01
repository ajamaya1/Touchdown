<#
  Touchdown.Builder.ps1
  Who may do what on the live page app, and the builder: the page where an admin changes the checklist.
  Loaded by Touchdown.Relay.psm1. Only the live page app uses it.

  Who someone is comes only from the headers Azure adds after sign-in. What they may do comes only from
  access.json, in a container of its own (touchdown-access), so whoever may change the checklist cannot make
  themselves an admin. Both are checked here for every request.
  The page hiding a button is never the check.

  admin   everything, also policy records and reasons for declining
  viewer  the live view, without records and reasons
#>
. (Join-Path $PSScriptRoot 'Touchdown.Picture.ps1')
$script:AccessContainer = 'touchdown-access'      # access.json, alerts.json and their older copies. The checklist is in touchdown-config
$script:AccessBlob   = 'access.json'
$script:BuiltInBlob  = 'builtin.json'
$script:StarterFile  = 'touchdown.starter.json'       # what the page shows before anything is online
$script:PageCache    = $null          # the pages, ready to send. One store for the whole process, see Get-TdPageText
$script:PageSeconds  = 300            # how long a browser may use a page again without asking
$script:AccessCache  = $null
$script:AccessSeconds = 30                    # the live view asks every 3 seconds. The builder, records and /api/me always read the list again
$script:PinAfter     = [DateTime]::MinValue
$script:ClientRule   = $null
$script:NotMoved     = 'Nothing can be changed yet, because this list could not be moved to its new place in Azure. Run Deploy-TouchdownRelay.ps1 again, then refresh the page.'
$script:NoBuiltIn    = 'Nothing can be published yet, because the checklist inside your Touchdown setup script is not in Azure. Start Setup.cmd again, or run Set-TouchdownChecklist.ps1 once, then refresh this page.'
$script:MaxPostBytes = 300KB
$script:MaxSignInChars = 64KB
$script:MaxPeople    = 200
$script:InviteDays   = 7                       # how long an admin who was added by address alone can use that
$script:MaxVersions  = 50
$script:VersionName  = '\Atouchdown-([0-9]{8}-[0-9]{6})-[0-9a-f]{8}\.json\z'      # what Azure\Set-TouchdownChecklist.ps1 calls a kept copy
$script:MailName     = '\A[^@\s,;<>"\p{C}]{1,100}@[^@\s,;<>"\p{C}]{1,99}\z'

# ---------------------------------------------------------------- answers
function New-TdAnswer {
    <# What a function sends back. Never kept by a browser or anything in between. #>
    param([int]$Code, $Body, [string]$Type = 'application/json; charset=utf-8')
    if ($Body -isnot [string]) { $Body = ConvertTo-Json $Body -Depth 30 -Compress }
    @{ StatusCode = $Code; Body = $Body; ContentType = $Type; Headers = @{ 'Cache-Control' = 'no-store'; 'X-Content-Type-Options' = 'nosniff' } }
}

function Write-TdAccessLine {
    <# One line in the function log for every change and every opened record: time, object id, what, result. No names of people and no contents. #>
    param([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string]$What, [Parameter(Mandatory)][string]$Result)
    Write-Host "AUDIT $([DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')) $Id $What $Result"
}

# ---------------------------------------------------------------- who is signed in
function ConvertTo-TdObjectId {
    <# An Entra object id in one way of writing, or '' when it is not one. #>
    param($Value)
    $g = [guid]::Empty
    if ($Value -is [string] -and [guid]::TryParseExact($Value.Trim(), 'D', [ref]$g) -and $g -ne [guid]::Empty) { $g.ToString() } else { '' }
}

function Get-TdSignedIn {
    <# The person Azure signed in, or $null when the headers are missing, broken or do not agree. #>
    param($Headers)
    $id = ConvertTo-TdObjectId ([string]$Headers['x-ms-client-principal-id']); $raw = [string]$Headers['x-ms-client-principal']
    if (-not $id -or -not $raw -or $raw.Length -gt $script:MaxSignInChars) { return $null }
    try {
        $j = [Text.UTF8Encoding]::new($false, $true).GetString([Convert]::FromBase64String($raw)) | ConvertFrom-Json -AsHashtable -Depth 6 -DateKind String
        if ($j -isnot [Collections.IDictionary] -or $j['auth_typ'] -cne 'aad' -or $j['claims'] -isnot [array]) { return $null }
        $claims = @($j['claims'] | Where-Object { $_ -is [Collections.IDictionary] -and $_['typ'] -is [string] -and $_['val'] -is [string] })
    } catch { return $null }
    $get = { param([string[]]$Type) foreach ($c in $claims) { if ($c['typ'] -cin $Type) { $c['val'] } } }
    $ids = @(& $get 'http://schemas.microsoft.com/identity/claims/objectidentifier', 'oid' | ForEach-Object { ConvertTo-TdObjectId $_ } | Select-Object -Unique)
    if ($ids.Count -ne 1 -or $ids[0] -cne $id) { return $null }
    # The sign-in name, which Entra only gives out for addresses it checked. Not the "email" claim: that one can hold an address nobody checked.
    $name = [string](& $get 'preferred_username', 'upn', 'http://schemas.xmlsoap.org/ws/2005/05/identity/claims/upn' | Select-Object -First 1)
    if ($name -notmatch $script:MailName) { $name = '' }
    $groups = @(& $get 'groups', 'http://schemas.microsoft.com/ws/2008/06/identity/claims/groups' | ForEach-Object { ConvertTo-TdObjectId $_ } | Where-Object { $_ })
    # With too many groups Entra leaves the list out, and says so in one of these ways.
    $many = -not $groups.Count -and [bool]@($claims | Where-Object { ($_['typ'] -ceq 'hasgroups' -and $_['val'] -eq 'true') -or ($_['typ'] -ceq '_claim_names' -and $_['val'] -match '"groups"') -or $_['typ'] -ceq 'http://schemas.microsoft.com/claims/groups.link' }).Count
    $tenant = [string](& $get 'http://schemas.microsoft.com/identity/claims/tenantid', 'tid' | ForEach-Object { ConvertTo-TdObjectId $_ } | Select-Object -First 1)
    [pscustomobject]@{ Id = $id; Name = $name; Groups = $groups; TooManyGroups = $many; Tenant = $tenant }
}

function Get-TdOwnTenant {
    <# The tenant this app lives in, or '' when it cannot be told. It is in the token Azure gives the app for its storage, so it needs no setting, and changing the sign-in of the app does not change it. #>
    try {
        $part = ([string](Get-TdToken 'https://storage.azure.com/')).Split('.'); if ($part.Count -ne 3) { return '' }
        $b = $part[1].Replace('-', '+').Replace('_', '/'); $b += '=' * ((4 - $b.Length % 4) % 4)
        ConvertTo-TdObjectId ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b)) | ConvertFrom-Json -AsHashtable)['tid']
    } catch { '' }
}

# ---------------------------------------------------------------- files next to the checklist
function Invoke-TdConfigBlob {
    <# One request to the container with the checklist, or to another one. The live view app may read, add and change files there, but not delete one. #>
    param([Parameter(Mandatory)][string]$Name, [hashtable]$Header = @{}, [byte[]]$Body, [string]$Container = $script:ConfigContainer)
    $a = @{ Uri = (Get-TdBlobUri $Container $Name); Headers = (Get-TdStorageHeader) + $Header; SkipHttpErrorCheck = $true; TimeoutSec = 15 }
    if ($PSBoundParameters.ContainsKey('Body')) { $a.Method = 'Put'; $a.Body = $Body; $a.ContentType = 'application/json; charset=utf-8'; $a.Headers['x-ms-blob-type'] = 'BlockBlob' }
    $r = Invoke-WebRequest @a
    $one = { param($n) [string]@($r.Headers[$n])[0] }
    [pscustomobject]@{ Code = [int]$r.StatusCode; Bytes = $r.RawContentStream.ToArray(); ETag = (& $one 'ETag'); Changed = (& $one 'Last-Modified'); Who = (ConvertTo-TdObjectId (& $one 'x-ms-meta-who')) }
}

function Read-TdConfigBlob {
    <# One file with what is needed to replace it safely, or $null when it is not there. Json is $null when the file is damaged. #>
    param([Parameter(Mandatory)][string]$Name, [string]$Container = $script:ConfigContainer)
    $r = Invoke-TdConfigBlob $Name -Container $Container
    if ($r.Code -eq 404) { return $null }
    if ($r.Code -ne 200) { throw "Reading $Container failed (HTTP $($r.Code))." }
    $json = $null
    try { $json = [Text.Encoding]::UTF8.GetString($r.Bytes).TrimStart([char]0xFEFF) | ConvertFrom-Json -AsHashtable -Depth 30 -DateKind String } catch { }
    if ($json -isnot [Collections.IDictionary]) { $json = $null }
    $r | Add-Member -NotePropertyName Json -NotePropertyValue $json -PassThru
}

function Save-TdConfigBlob {
    <# Replaces a file only when it is still the one that was read, or makes it when there was none. The new ETag, or $null when somebody else was first. #>
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][byte[]]$Bytes, [string]$ETag, [string]$Who, [string]$Container = $script:ConfigContainer)
    $h = if ($ETag) { @{ 'If-Match' = $ETag } } else { @{ 'If-None-Match' = '*' } }
    if ($Who) { $h['x-ms-meta-who'] = $Who }
    $r = Invoke-TdConfigBlob $Name $h $Bytes -Container $Container
    if ($r.Code -in 409, 412) { return $null }
    if ($r.Code -ne 201) { throw "Saving to $Container failed (HTTP $($r.Code))." }
    $r.ETag
}

function Save-TdCopy {
    <# Keeps a file in history before it is replaced, with who made it. The same copy twice is fine. Throws when it cannot be kept, so nothing is replaced. #>
    param([Parameter(Mandatory)]$Blob, [string]$Kind = 'touchdown', [string]$Container = $script:ConfigContainer)
    $h = @{ 'If-None-Match' = '*' }; if ($Blob.Who) { $h['x-ms-meta-who'] = $Blob.Who }
    $r = Invoke-TdConfigBlob "history/$(Get-TdCopyName $Blob $Kind)" $h $Blob.Bytes -Container $Container
    if ($r.Code -notin 201, 409, 412) { throw "Keeping the copy before this change failed (HTTP $($r.Code))." }
}

# ---------------------------------------------------------------- the two lists in a container of their own
function Read-TdListBlob {
    <# access.json or alerts.json, or $null when there is none anywhere. A setup from before has them next to the checklist. The first server that finds one there
       copies it over, byte for byte, and only when there is none yet. So two servers can do this at once, and neither can undo a change the other let through.
       The new place always wins, and only "not there" (404) leads to the old one: any other answer is an error, because an old list can have people on it who were removed.
       When the deployment has finished the move, there is a note (moved/<name>) in the new place, and the old place never counts again: people who may only write checklists can write there.
       Old: the copy could not be made. The list still counts, so an admin is never locked out, but nothing can be changed. #>
    param([Parameter(Mandatory)][string]$Name)
    $b = Read-TdConfigBlob $Name -Container $script:AccessContainer
    if (-not $b) {
        if (Read-TdConfigBlob "moved/$Name" -Container $script:AccessContainer) { return $null }
        $was = Read-TdConfigBlob $Name; if (-not $was) { return $null }
        if ($was.Json) {          # a damaged one stays where it is, until it is repaired
            $code = 0; $h = @{ 'If-None-Match' = '*' }; if ($was.Who) { $h['x-ms-meta-who'] = $was.Who }
            try { $code = (Invoke-TdConfigBlob $Name $h $was.Bytes -Container $script:AccessContainer).Code } catch { }
            if ($code -in 201, 409, 412) { $b = Read-TdConfigBlob $Name -Container $script:AccessContainer }          # ours, or the one another server was first with
            if (-not $b) { Write-Warning "$Name could not be moved to $script:AccessContainer$(if ($code) { " (HTTP $code)" }). The one in $script:ConfigContainer is used, and nobody can change it. Run Deploy-TouchdownRelay.ps1 again." }
        }
        if (-not $b) { return $was | Add-Member -NotePropertyName Old -NotePropertyValue $true -PassThru }
    }
    $b | Add-Member -NotePropertyName Old -NotePropertyValue $false -PassThru
}

function Save-TdListBlob {
    <# Replaces access.json or alerts.json, and keeps the one before it. Was is what Read-TdListBlob gave. The new ETag, or $null when somebody else was first. #>
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)]$Was, [string]$Who)
    if ($Was.Old) { throw "$Name is not in $script:AccessContainer yet." }
    Save-TdCopy $Was ($Name -replace '\.json\z') $script:AccessContainer
    Save-TdConfigBlob $Name ([Text.Encoding]::UTF8.GetBytes($Text)) $Was.ETag $Who $script:AccessContainer
}

# ---------------------------------------------------------------- the list of who may do what
function ConvertFrom-TdAccess {
    <# Turns the list into a clean one, and says what is wrong with it. The words never repeat what was sent. #>
    param($Json)
    $bad = [Collections.Generic.List[string]]::new(); $people = [Collections.Generic.List[object]]::new(); $list = @()
    $other = { param($Group, [string[]]$Known) @($Group.GetEnumerator() | Where-Object { $_.Key -cnotin $Known }).Count }
    if ($Json -isnot [Collections.IDictionary] -or $Json['people'] -isnot [array]) { $bad.Add('The list of people is missing.') }
    else {
        $list = $Json['people']
        if (& $other $Json 'people') { $bad.Add('The list has a setting Touchdown does not know.') }
        if ($list.Count -gt $script:MaxPeople) { $bad.Add("At most $script:MaxPeople people and groups fit on the list."); $list = @() }
    }
    $n = 0
    foreach ($p in $list) {
        $n++
        if ($p -isnot [Collections.IDictionary]) { $bad.Add("Line ${n}: not written the right way."); continue }
        $kind = [string]$p['kind']; $role = [string]$p['role']; $id = ConvertTo-TdObjectId $p['id']; $name = if ($p['name'] -is [string]) { $p['name'].Trim() } else { '' }
        if (& $other $p 'name', 'id', 'kind', 'role', 'addedBy', 'addedUtc', 'expired', 'renew') { $bad.Add("Line ${n}: there is a setting here Touchdown does not know.") }
        if ($kind -cnotin 'user', 'group') { $bad.Add("Line ${n}: choose a person or a group."); continue }
        if ($role -cnotin 'admin', 'viewer') { $bad.Add("Line ${n}: choose admin or viewer.") }
        if ($p['id'] -and -not $id) { $bad.Add("Line ${n}: the object ID is not written the right way.") }
        if ($kind -ceq 'user' -and $name -notmatch $script:MailName) { $bad.Add("Line ${n}: this needs a work email address.") }
        if ($kind -ceq 'group') {
            if ($name -notmatch '\A[^\p{C}]{1,200}\z') { $bad.Add("Line ${n}: this group needs a name.") }
            if (-not $id) { $bad.Add("Line ${n}: this group needs its object ID from Entra.") }      # a sign-in only says the ids of groups, never their names
        }
        $line = [ordered]@{ name = $name; id = $id; kind = $kind; role = $role }
        # Who put them on the list and when. A date that cannot be read is no date. Expired is only for the page and renew only from it, so neither is kept.
        $by = ConvertTo-TdObjectId $p['addedBy']; if ($by) { $line.addedBy = $by }; if ($p['addedUtc'] -is [string] -and $p['addedUtc'] -cmatch '\A[0-9]{4}(-[0-9]{2}){2}T([0-9]{2}:){2}[0-9]{2}Z\z') { $line.addedUtc = $p['addedUtc'] }
        $people.Add($line)
    }
    [pscustomobject]@{ Access = [ordered]@{ people = $people.ToArray() }; Problems = $bad.ToArray() }
}

function Test-TdSameName { param([string]$One, [string]$Two) [bool]$One -and [string]::Equals($One, $Two, [StringComparison]::OrdinalIgnoreCase) }      # -eq would skip hidden characters

function Test-TdInvite {
    <# Does an admin line with only an address still give the admin role? It is an invitation: good for 7 days after it was added.
       One without a date is from before this rule and has run out, except when it is the only admin on the list. Otherwise nobody could get in to set the role again. #>
    param([Parameter(Mandatory)]$Line, [Parameter(Mandatory)]$Access)
    if (-not $Line['addedUtc']) { return @($Access.people | Where-Object { $_.role -ceq 'admin' }).Count -eq 1 }
    $at = [DateTimeOffset]::MinValue; if (-not [DateTimeOffset]::TryParse($Line['addedUtc'], [Globalization.CultureInfo]::InvariantCulture, 'AssumeUniversal', [ref]$at)) { return $false }
    $age = [DateTimeOffset]::UtcNow - $at; $age.TotalDays -le $script:InviteDays -and $age.TotalMinutes -ge -5          # a date in the future would never run out
}

function Get-TdRole {
    <# admin, viewer, or '' when the person is not on the list. An admin line with only an address is an invitation, see Test-TdInvite. After that it counts as viewer: whoever has that address then may not be who was meant.
       Invited says that only the invitation makes them admin. Their own line wins over their groups, so one member of an admin group can be made a viewer.
       Without a line of their own they get the most any of their groups gives. A line with another id is somebody else, even with the same address. #>
    param([Parameter(Mandatory)]$Who, [Parameter(Mandatory)]$Access, [ref]$Invited)
    $own = @(); $group = @(); $asked = $invite = $false; $known = @($Access.people | Where-Object { $_.kind -ceq 'user' -and $_.id -ceq $Who.Id }).Count      # their own id on the list decides, not an invitation
    foreach ($p in $Access.people) {
        if ($p.kind -ceq 'group') { if ($p.id -and $p.id -cin $Who.Groups) { $group += $p.role } }
        elseif ($p.id) { if ($p.id -ceq $Who.Id) { $own += $p.role } }
        elseif (Test-TdSameName $p.name $Who.Name) { $own += 'viewer'; if ($p.role -ceq 'admin') { $asked = $true; if (-not $known -and (Test-TdInvite $p $Access)) { $invite = $true } } }
    }
    if ($asked -and 'admin' -cin $group) { $own += 'admin' }          # their group proves it
    elseif ($invite) { $own += 'admin'; if ($Invited) { $Invited.Value = $true } }
    $use = if ($own.Count) { $own } else { $group }
    if ('admin' -cin $use) { 'admin' } elseif ('viewer' -cin $use) { 'viewer' } else { '' }
}

function Get-TdThrough {
    <# The ID of the group that makes this person an admin, or '' when they are one by their own line, or no admin. #>
    param([Parameter(Mandatory)]$Who, [Parameter(Mandatory)]$Access)
    if ((Get-TdRole $Who $Access) -cne 'admin' -or (Get-TdRole ([pscustomobject]@{ Id = $Who.Id; Name = $Who.Name; Groups = @() }) $Access) -ceq 'admin') { return '' }
    [string]($Access.people | Where-Object { $_.kind -ceq 'group' -and $_.role -ceq 'admin' -and $_.id -cin $Who.Groups } | Select-Object -First 1).id
}

function Get-TdAccess {
    <# The list as it is online. Access is $null when there is no list yet. Throws when it cannot be read or is damaged, because then nobody gets in. #>
    param([switch]$Fresh)
    if (-not $Fresh -and $script:AccessCache -and $script:AccessCache.Expires -gt [DateTime]::UtcNow) { return $script:AccessCache.Value }
    $script:AccessCache = $null
    $b = Read-TdListBlob $script:AccessBlob
    $value = [pscustomobject]@{ Access = $null; ETag = ''; Blob = $b }
    if ($b) {
        $x = ConvertFrom-TdAccess $b.Json
        if ($x.Problems.Count) { throw "$script:AccessBlob is damaged. Repair it with Set-TouchdownAdmin.ps1." }
        $value.Access = $x.Access; $value.ETag = $b.ETag
    }
    $script:AccessCache = @{ Value = $value; Expires = [DateTime]::UtcNow.AddSeconds($script:AccessSeconds) }
    $value
}

function Set-TdPersonId {
    <# Someone was let in by address alone. Write their id next to it, so whoever gets that address later does not get the role too. Best effort. True when it was written.
       Role is what they may do now. An invitation that ran out therefore becomes a viewer line with an id. #>
    param([Parameter(Mandatory)]$Who, [Parameter(Mandatory)]$Stored, [Parameter(Mandatory)][string]$Role, [switch]$Invited)
    $people = $Stored.Access.people; $open = @($people | Where-Object { $_.kind -ceq 'user' -and -not $_.id -and (Test-TdSameName $_.name $Who.Name) })
    if (-not $open.Count -or $Stored.Blob.Old -or @($people | Where-Object { $_.id -ceq $Who.Id }).Count -or $script:PinAfter -gt [DateTime]::UtcNow) { return $false }
    try {
        $new = [ordered]@{ people = @(foreach ($p in $people) { $mine = [object]::ReferenceEquals($p, $open[0]); $line = [ordered]@{}; foreach ($k in $p.Keys) { $line[$k] = $p[$k] }; if ($mine) { $line.id = $Who.Id; $line.role = $Role }; $line }) }
        $tag = Save-TdListBlob $script:AccessBlob (ConvertTo-Json $new -Depth 5) $Stored.Blob $Who.Id
        $script:AccessCache = $null
        if ($tag) { Write-TdAccessLine $Who.Id 'access-id' $(if ($Invited) { "invitation used, admin$(if ($open[0]['addedBy']) { ", invited by $($open[0].addedBy)" })" } else { "filled in, $Role$(if ($open[0].role -cne $Role) { '. The invitation as admin ran out' })" }) }
        [bool]$tag
    } catch { $false; $script:PinAfter = [DateTime]::UtcNow.AddMinutes(5); Write-Warning "An object id could not be filled in. Trying again later. $($_.Exception.Message)" }
}

function Get-TdCaller {
    <# Who is asking and what they may do. Code is 200, or what to answer instead. #>
    param([Parameter(Mandatory)]$Request, [switch]$Fresh)
    $out = [pscustomobject]@{ Code = 200; Message = ''; Id = ''; Name = ''; Role = ''; Through = ''; Who = $null; Access = $null; ETag = ''; Blob = $null }
    $no = { param($code, $text) $out.Code = $code; $out.Message = $text; $out }
    # If sign-in is ever switched off by mistake, anyone could write these headers. Then nobody gets in.
    if ((Get-TdSetting WEBSITE_AUTH_ENABLED 'False') -ne 'True' -or -not $Request.Headers['x-ms-client-principal-id']) { return & $no 401 'You are not signed in. Sign in, then try again.' }
    $who = Get-TdSignedIn $Request.Headers
    if (-not $who) { Write-Warning 'Refused: the sign-in details from Azure are missing, broken or do not agree.'; return & $no 403 'Your sign-in could not be read. Sign out, then sign in again.' }
    try { $stored = Get-TdAccess -Fresh:$Fresh }
    catch { Write-Error -ErrorAction Continue "The access list could not be read: $($_.Exception.Message)"; return & $no 503 'Could not check what you may open. Try again later.' }
    # Entra only signs in people of our own tenant, guests too. This is for the day somebody opens that up by mistake. The storage was just read, so the token is there already.
    $ours = Get-TdOwnTenant
    if (-not $ours -or -not $who.Tenant) {
        # Said once for each process. It can go on for a long time, and every request would say it again.
        $told = Get-TdStore 'TenantUnknown'; if (-not $told.Data) { $told.Data = $true; Write-Warning "The tenant of a sign-in could not be compared with our own, because $(if ($ours) { 'the sign-in does not say which one it is from' } else { 'the storage token of this app does not say which one is ours' }). Only the access list decides now." }
    }
    elseif ($who.Tenant -cne $ours) { Write-Warning "Refused: $($who.Id) signed in from another tenant. Check the sign-in settings of the live view app."; return & $no 403 'Your account is from another company. Sign in with an account of this company.' }
    $out.Id = $who.Id; $out.Name = $who.Name; $out.Who = $who; $out.Access = $stored.Access; $out.ETag = $stored.ETag; $out.Blob = $stored.Blob
    if (-not $stored.Access) {
        Write-Warning "There is no $script:AccessBlob, so nobody gets in. Run Set-TouchdownAdmin.ps1 to make the first admin."
        return & $no 403 'Nobody can open this page yet, because Touchdown has no admin. The person who set up Touchdown has to run Set-TouchdownAdmin.ps1 once. After that, the admin adds everyone else on the People tab.'
    }
    $invited = $false; $out.Role = Get-TdRole $who $stored.Access ([ref]$invited)
    if ($who.TooManyGroups) { Write-Warning "$($who.Id) is in too many groups, so Entra left them out of the sign-in. Groups on the access list do not count for this person. Add them by name." }
    if (-not $out.Role) { return & $no 403 'You are not on the list of people who can open this. Ask a Touchdown admin to add you.' }
    $saved = Set-TdPersonId $who $stored $out.Role -Invited:$invited
    if ($invited) {
        # An invitation works for one person, so it only counts once their id is on the list. Another request of the same person can have done that a moment ago.
        try { $stored = Get-TdAccess -Fresh } catch { return & $no 503 'Could not check what you may open. Try again later.' }
        $again = $false; $out.Role = if ($stored.Access) { Get-TdRole $who $stored.Access ([ref]$again) } else { '' }; $out.Access = $stored.Access; $out.ETag = $stored.ETag; $out.Blob = $stored.Blob
        if ($again) { $out.Role = 'viewer'; Write-Warning "$($who.Id) was invited as admin, but their ID could not be saved on the list. Until that works they are a viewer." }
        if (-not $out.Role) { return & $no 403 'You are not on the list of people who can open this. Ask a Touchdown admin to add you.' }
    }
    if ($out.Role -ceq 'admin') { $out.Through = Get-TdThrough $who $out.Access }
    $out
}

function Get-TdAdmin {
    <# The same, but anyone who is not an admin is refused. Always reads the list again. #>
    param([Parameter(Mandatory)]$Request)
    $me = Get-TdCaller $Request -Fresh
    if ($me.Code -eq 200 -and $me.Role -cne 'admin') { $me.Code = 403; $me.Message = 'Only an admin can do this.' }
    $me
}

function Hide-TdPrivate {
    <# Takes the record number, and what the computer wrote about declining, out of a run. #>
    param([Parameter(Mandatory, ValueFromPipeline)]$Run)
    process {
        if ($Run['decision']) { $Run['decision'].recordId = '' }
        if ($Run['log']) { foreach ($l in $Run['log']) { if ($l.type -eq 'declined') { $l.detail = '' } } }
        $Run
    }
}

# ---------------------------------------------------------------- the rules for a checklist
function Get-TdClientRule {
    <# The very code computers use to check an online checklist. In a module of its own, because some of its helpers have the same names as ours. #>
    if ($script:ClientRule) { return $script:ClientRule }
    $from = @("$PSScriptRoot/Client", "$PSScriptRoot/../../../Client" | Where-Object { Test-Path -LiteralPath "$_/Touchdown.Config.ps1" })      # in Azure, and in this folder on your computer
    if (-not $from.Count) { throw 'The rules for a checklist are not in this app. Run Deploy-TouchdownRelay.ps1 again.' }
    $script:ClientRule = New-Module -Name Touchdown.ClientRule -ArgumentList $from[0] -ScriptBlock {
        param($From)
        Set-StrictMode -Off
        . "$From/Touchdown.Checks.ps1"; . "$From/Touchdown.Config.ps1"
        $script:Folder = $From
        Export-ModuleMember
    }
    $script:ClientRule
}

function Test-TdChecklist {
    <# What computers would say about this checklist, in plain words. Nothing means good. BuiltIn is the built-in one, or $null when it is not online. #>
    param([Parameter(Mandatory)][string]$Text, $BuiltIn)
    $rule = Get-TdClientRule
    if ([Text.Encoding]::UTF8.GetByteCount($Text) -gt (& $rule { $script:MaxChecklistBytes })) { return 'The checklist is too big. Use smaller pictures.' }
    # Without the built-in one, everything it would allow counts as new.
    $base = if ($BuiltIn) { ConvertTo-Json $BuiltIn -Depth 30 } else { '{"version":"0.0.0","relayUrl":"https://built.in","items":[]}' }
    $bad = @((& $rule { param($t, $b) ConvertFrom-TdChecklist -Text $t -BuiltIn (ConvertFrom-Json -InputObject $b) -Root $script:Folder } $Text $base).Problems)
    $bad
    if ($bad.Count -and -not $BuiltIn) { 'The built-in checklist is not online yet, so nothing that opens a program is allowed. Run Set-TouchdownChecklist.ps1 once to publish it.' }
}

# ---------------------------------------------------------------- versions
function Get-TdCopyName {
    <# The name a file gets in history: when it was put online, and a piece of its fingerprint. For a checklist the same as in Set-TouchdownChecklist.ps1. #>
    param([Parameter(Mandatory)]$Blob, [string]$Kind = 'touchdown')
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $when = [DateTimeOffset]::Parse($Blob.Changed, $culture).UtcDateTime.ToString('yyyyMMdd-HHmmss', $culture)
    '{0}-{1}-{2}.json' -f $Kind, $when, [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Blob.Bytes)).Substring(0, 8).ToLowerInvariant()
}

function Get-TdVersionList {
    <# The checklist online now and the ones before it, newest first. The one online has the name it will get when it is replaced. #>
    param($Current)
    $row = {
        param($name, $who, $now)
        $t = [DateTime]::MinValue; $culture = [Globalization.CultureInfo]::InvariantCulture
        if ($name -cmatch $script:VersionName -and [DateTime]::TryParseExact($Matches[1], 'yyyyMMdd-HHmmss', $culture, 'None', [ref]$t)) { [pscustomobject][ordered]@{ name = $name; whenUtc = $t.ToString('yyyy-MM-ddTHH:mm:ssZ', $culture); who = $who; current = $now } }
    }
    $all = [Collections.Generic.List[object]]::new(); $mine = if ($Current) { Get-TdCopyName $Current } else { '' }; $next = ''
    for ($n = 0; $n -lt 20; $n++) {              # 5000 names in each answer, oldest first
        $r = Invoke-TdConfigBlob "?restype=container&comp=list&include=metadata&prefix=history%2Ftouchdown-$next"
        if ($r.Code -ne 200) { throw "Listing older checklists failed (HTTP $($r.Code))." }
        $x = [xml][Text.Encoding]::UTF8.GetString($r.Bytes).TrimStart([char]0xFEFF)
        foreach ($b in $x.SelectNodes('/EnumerationResults/Blobs/Blob')) {
            $name = $b.SelectSingleNode('Name').InnerText -creplace '\Ahistory/'; $who = $b.SelectSingleNode('Metadata/who')
            if ($name -cne $mine) { $v = & $row $name $(if ($who) { ConvertTo-TdObjectId $who.InnerText } else { '' }) $false; if ($v) { $all.Add($v) } }
        }
        $more = $x.SelectSingleNode('/EnumerationResults/NextMarker'); if (-not $more -or -not $more.InnerText) { break }
        $next = '&marker=' + [uri]::EscapeDataString($more.InnerText)
    }
    if ($mine) { & $row $mine $Current.Who $true }
    $all | Sort-Object name -Descending | Select-Object -First ($script:MaxVersions - [int][bool]$mine)
}

# ---------------------------------------------------------------- what the page asks for
function Invoke-TdMe {
    param([Parameter(Mandatory)]$Request)
    $me = Get-TdCaller $Request -Fresh
    if ($me.Code -ne 200) { return New-TdAnswer $me.Code @{ message = $me.Message } }
    New-TdAnswer 200 ([ordered]@{ name = $me.Name; role = $me.Role })
}

function Read-TdStarter {
    <# The checklist a new setup starts from, or $null when it is not in this app. #>
    $from = @("$PSScriptRoot/Client/$script:StarterFile", "$PSScriptRoot/../../../$script:StarterFile" | Where-Object { Test-Path -LiteralPath $_ })      # in Azure, and in this folder on your computer
    if (-not $from.Count) { return $null }
    try { [IO.File]::ReadAllText($from[0]) | ConvertFrom-Json -AsHashtable -Depth 30 -DateKind String } catch { Write-Warning "$script:StarterFile in this app is damaged. Run Deploy-TouchdownRelay.ps1 again."; $null }
}

function Invoke-TdBuilder {
    <# Everything the builder page needs to start. First: no checklist is online yet, so the page starts from the built-in one, or from the starter file.
       Without a built-in one nothing can be published, and the message says what to do.
       linkSites: the only sites links may go to, from the built-in one. Empty means any site. Left out when the built-in one cannot be read. #>
    param([Parameter(Mandatory)]$Request)
    $me = Get-TdAdmin $Request
    if ($me.Code -ne 200) { return New-TdAnswer $me.Code @{ message = $me.Message } }
    try {
        $now = Read-TdConfigBlob $script:ConfigBlob; $list = if ($now) { $now.Json }; $built = $false
        $b = Read-TdConfigBlob $script:BuiltInBlob; $own = if ($b) { $b.Json }; if (-not $list) { $list = $own; $built = $true }
        $can = [bool]$list; if (-not $can) { $list = Read-TdStarter }
        if (-not $list) { return New-TdAnswer 404 @{ message = $script:NoBuiltIn } }
        $say = [ordered]@{ checklist = $list; etag = $(if ($now) { $now.ETag } else { '' }); builtIn = $built; first = -not $now; canPublish = $can; message = $(if ($can) { '' } else { $script:NoBuiltIn }); versions = @(Get-TdVersionList $now); access = (Get-TdAccessView $me.Access); accessEtag = $me.ETag; me = [ordered]@{ name = $me.Name; role = $me.Role } }
        if ($own) { $say.linkSites = @($own['linkSites'] | Where-Object { $_ }) }
        New-TdAnswer 200 $say
    } catch {
        Write-Error -ErrorAction Continue "The builder could not read storage: $($_.Exception.Message)"
        New-TdAnswer 503 @{ message = 'Could not read the checklist. Try again later.' }
    }
}

function Invoke-TdBuilderVersion {
    <# One older checklist. Only a name the list could give, so nothing else in the container can be read this way. #>
    param([Parameter(Mandatory)]$Request)
    $me = Get-TdAdmin $Request
    if ($me.Code -ne 200) { return New-TdAnswer $me.Code @{ message = $me.Message } }
    $name = [string]$Request.Query['name']
    if ($name -cnotmatch $script:VersionName) { return New-TdAnswer 400 @{ message = 'That is not the name of a version.' } }
    try {
        $b = Read-TdConfigBlob "history/$name"
        if (-not $b) { $now = Read-TdConfigBlob $script:ConfigBlob; if ($now -and (Get-TdCopyName $now) -ceq $name) { $b = $now } }
        if (-not $b -or -not $b.Json) { return New-TdAnswer 404 @{ message = 'That version is not there, or it is damaged.' } }
        New-TdAnswer 200 @{ checklist = $b.Json }
    } catch {
        Write-Error -ErrorAction Continue "An older checklist could not be read: $($_.Exception.Message)"
        New-TdAnswer 503 @{ message = 'Could not read that version. Try again later.' }
    }
}

function Invoke-TdRecord {
    <# One printable policy record. Admins only, and every time one is opened it is written down. #>
    param([Parameter(Mandatory)]$Request)
    $text = 'text/plain; charset=utf-8'; $me = Get-TdCaller $Request -Fresh
    if ($me.Id -and ($me.Code -ne 200 -or $me.Role -cne 'admin')) {
        # The number they asked for, and only when it is written like one: anything else could put a false line in the log.
        $asked = [string]$Request.Params['id']; Write-TdAccessLine $me.Id 'record' "$(if ($asked -cmatch '\ATD-[0-9]{6}-[0-9A-F]{20}\z') { "$asked " })refused $(if ($me.Code -ne 200) { $me.Code } else { 403 })"
    }
    $a = if ($me.Code -ne 200) { New-TdAnswer $me.Code $me.Message $text }
    elseif ($me.Role -cne 'admin') { New-TdAnswer 403 'Only an admin can open policy records.' $text }
    else {
        try {
            $id = [string]$Request.Params['id']; $page = Get-TdRecordPage $id
            if ($page) { Write-TdAccessLine $me.Id 'record' "$id$(if ($me.Through) { ", admin through group $($me.Through)" })"; New-TdAnswer 200 $page 'text/html; charset=utf-8' } else { New-TdAnswer 404 'There is no record with this number.' $text }
        } catch {
            Write-Error -ErrorAction Continue "Record failed: $($_.Exception.Message)"
            New-TdAnswer 503 'Could not read the record. Try again later.' $text
        }
    }
    $a.Headers['Content-Security-Policy'] = "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'"
    $a
}

# ---------------------------------------------------------------- changes
function Test-TdPost {
    <# True when a change really came from our own page. Another website can make a browser send a request, but not with these three together. #>
    param([Parameter(Mandatory)]$Request)
    $h = $Request.Headers; $name = Get-TdSetting WEBSITE_HOSTNAME ''; $own = Get-TdSetting TOUCHDOWN_LIVE_HOST ''          # Azure's name of this app, and the company's own short name when there is one
    if (-not $name) { return $false }
    $sites = @(if ($name -match '\Alocalhost(:[0-9]{1,5})?\z') { "http://$name" } else { "https://$name" }) + @(if ($own -match '\A[a-z0-9-]+(\.[a-z0-9-]+)+\z') { "https://$own" })      # http only for trying it on this computer
    [string]$h['x-touchdown'] -ceq '1' -and [string]$h['content-type'] -match '\Aapplication/json\s*(;|\z)' -and @($sites | Where-Object { [string]::Equals([string]$h['origin'], $_, [StringComparison]::OrdinalIgnoreCase) }).Count -gt 0
}

function Invoke-TdChange {
    <# The same steps around every change: is it an admin, is it our page, is it small enough, and one line in the log. Do gets the person and what was sent, and can put what it changed in Audit: ids and kinds only, never a name, an address or a link. #>
    param([Parameter(Mandatory)]$Request, [Parameter(Mandatory)][string]$What, [Parameter(Mandatory)][scriptblock]$Do)
    $me = Get-TdAdmin $Request
    if ($me.Code -ne 200) { if ($me.Id) { Write-TdAccessLine $me.Id $What "refused $($me.Code)" }; return New-TdAnswer $me.Code @{ message = $me.Message } }
    try {
        $raw = [string]$Request.RawBody
        $a = if (-not (Test-TdPost $Request)) { New-TdAnswer 403 @{ message = 'This did not come from the Touchdown page.' } }
        elseif ($raw.Length -gt $script:MaxPostBytes -or [Text.Encoding]::UTF8.GetByteCount($raw) -gt $script:MaxPostBytes) { New-TdAnswer 403 @{ message = 'This is too big. Use smaller pictures.' } }
        else {
            $sent = $null; try { $sent = $raw | ConvertFrom-Json -AsHashtable -Depth 30 -DateKind String } catch { }
            if ($sent -isnot [Collections.IDictionary]) { New-TdAnswer 400 @{ problems = @('What the page sent could not be read.') } } else { & $Do $me $sent }
        }
    } catch {
        # The kind of error and the place, never its words: those can repeat what was sent.
        Write-Error -ErrorAction Continue "The change '$What' failed: $($_.Exception.GetType().Name), line $($_.InvocationInfo.ScriptLineNumber)."
        $a = New-TdAnswer 503 @{ message = 'Could not save. Refresh the page to see what is online now.' }
    }
    $more = if ($a.Contains('Audit')) { $a.Audit; $a.Remove('Audit') }
    Write-TdAccessLine $me.Id $What "$(if ($a.StatusCode -in 200, 202) { 'done' } elseif ($a.StatusCode -eq 409) { 'refused, somebody else was first' } elseif ($a.StatusCode -eq 503) { 'failed' } else { "refused $($a.StatusCode)" })$(if ($more) { ", $more" })$(if ($me.Through) { ", admin through group $($me.Through)" })"
    $a
}

function Invoke-TdPublish {
    <# Puts a checklist online. The one it replaces is kept first. #>
    param([Parameter(Mandatory)]$Request)
    Invoke-TdChange $Request 'publish' {
        param($me, $sent)
        $new = $sent['checklist']; $tag = $sent['etag'] ?? ''
        if ($new -isnot [Collections.IDictionary] -or $tag -isnot [string]) { return New-TdAnswer 400 @{ problems = @('What the page sent could not be read.') } }
        $late = { New-TdAnswer 409 @{ message = 'Someone else changed the checklist while you were working. Refresh the page to see it.' } }
        $now = Read-TdConfigBlob $script:ConfigBlob; $b = Read-TdConfigBlob $script:BuiltInBlob
        $built = if ($b) { $b.Json }; $was = if ($now -and $now.Json) { $now.Json } else { $built }
        if ($tag -cne $(if ($now) { $now.ETag } else { '' })) { return & $late }
        if (-not $was) { return New-TdAnswer 400 @{ problems = @($script:NoBuiltIn) } }

        # The version and the relay address stay as they were, whatever the page says. The allowed sites (linkSites) are left out:
        # computers only use the list built into their package, and an older Touchdown refuses a checklist with a setting it does not know.
        $out = [ordered]@{ version = $was['version'] }
        foreach ($p in $new.GetEnumerator()) { if ($p.Key -notin 'version', 'relayUrl', 'linkSites') { $out[$p.Key] = $p.Value } }
        $asks = ConvertTo-Json $out -Depth 30
        $out['relayUrl'] = $was['relayUrl']; $text = ConvertTo-Json $out -Depth 30
        $bad = @(Test-TdChecklist $text $built)
        if ($asks -match 'CHANGE-ME') { $bad += 'A web address still says CHANGE-ME.' }
        $bad += @(Get-TdPictureProblem $text)
        if ($bad.Count) { return New-TdAnswer 400 @{ problems = @($bad | Select-Object -First 50) } }

        if ($now) { Save-TdCopy $now }
        $etag = Save-TdConfigBlob $script:ConfigBlob ([Text.Encoding]::UTF8.GetBytes($text)) $tag $me.Id
        if (-not $etag) { return & $late }
        # It is online now, so a problem with the list must not look like a failure.
        $list = @(); try { $list = @(Get-TdVersionList (Read-TdConfigBlob $script:ConfigBlob)) } catch { Write-Warning "Published, but the older versions could not be listed: $($_.Exception.Message)" }
        New-TdAnswer 200 ([ordered]@{ etag = $etag; versions = $list })
    }
}

function Test-TdAccessChange {
    <# Fills in the ids we know, and says why a new list is not allowed. Nothing means fine. #>
    param([Parameter(Mandatory)]$Who, [Parameter(Mandatory)]$New, $Now)
    # An address without an id: the person saving, or someone who had an id on the list before.
    $known = @([pscustomobject]@{ name = $Who.Name; id = $Who.Id }) + @(if ($Now) { $Now.people | Where-Object { $_.kind -ceq 'user' -and $_.id } })
    foreach ($p in @($New.people | Where-Object { $_.kind -ceq 'user' -and -not $_.id })) {
        foreach ($k in $known) { if ((Test-TdSameName $p.name $k.name) -and $k.id -cnotin @($New.people | ForEach-Object { $_.id })) { $p.id = $k.id; break } }
    }
    # Touchdown has no right to look people up in Entra, so it cannot check a new ID. The page never sends one: a new person is added by address, and their first sign-in fills in the ID.
    # So an ID it has not seen is refused. Otherwise a made-up one could count as the admin who is left.
    if (@($New.people | Where-Object { $_.kind -ceq 'user' -and $_.id -and $_.id -cnotin $known.id }).Count) { 'A new person is added by work email only, without an object ID. Touchdown fills that in when they sign in.' }
    $twice = @($New.people | Where-Object { $_.id } | Group-Object { $_.id } | Where-Object Count -gt 1).Count + @($New.people | Where-Object { $_.kind -ceq 'user' } | Group-Object { $_.name.ToLowerInvariant() } | Where-Object Count -gt 1).Count
    if ($twice) { 'Someone is on the list twice.' }
    $admins = @($New.people | Where-Object { $_.kind -ceq 'user' -and $_.role -ceq 'admin' -and $_.id })          # an invitation may never be used
    if (-not $admins.Count) { 'At least one person must be an admin. A group alone is not enough, and neither is someone who has never signed in here.' }
    elseif ((Get-TdRole $Who $New) -cne 'admin' -and -not @($admins | Where-Object { $_.id -cne $Who.Id -and -not (Test-TdSameName $_.name $Who.Name) }).Count) { 'You would stop being an admin, and nobody else is one. Make someone else an admin first.' }
}

function Set-TdAdded {
    <# Writes who added each line and when. Only the server decides that. A line that was there keeps its own, and an invitation starts again when somebody is made admin or the page sends renew. #>
    param([Parameter(Mandatory)]$New, [Parameter(Mandatory)]$Now, [Parameter(Mandatory)][string]$By, [object[]]$Sent)
    $utc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    for ($i = 0; $i -lt $New.people.Count; $i++) {
        $p = $New.people[$i]; $was = $Now.people | Where-Object { $_.kind -ceq $p.kind -and $(if ($p.id) { $_.id -ceq $p.id } else { -not $_.id -and (Test-TdSameName $_.name $p.name) }) } | Select-Object -First 1
        foreach ($k in 'addedBy', 'addedUtc') { $p.Remove($k); if ($was -and $was[$k]) { $p[$k] = $was[$k] } }
        $invite = $p.kind -ceq 'user' -and -not $p.id -and $p.role -ceq 'admin'
        if (-not $was -or ($invite -and ($was.role -cne 'admin' -or $Sent[$i]['renew'] -eq $true))) { $p.addedBy = $By; $p.addedUtc = $utc }
    }
}

function Get-TdAccessView {
    <# The list for the page. Expired: this person was added as admin by address, and the invitation ran out before they signed in. #>
    param([Parameter(Mandatory)]$Access)
    @{ people = @(foreach ($p in $Access.people) {
        $line = [ordered]@{}; foreach ($k in $p.Keys) { $line[$k] = $p[$k] }
        if ($p.kind -ceq 'user' -and -not $p.id -and $p.role -ceq 'admin' -and -not (Test-TdInvite $p $Access)) { $line.expired = $true }
        $line
    }) }
}

function Get-TdAccessNews {
    <# What a new list changes, for the log: the id, person or group, and the role. Never a name or an address. Someone without an id is only counted. #>
    param([Parameter(Mandatory)]$New, [Parameter(Mandatory)]$Now)
    $say = { param($p) "$($p.kind) $(if ($p.id) { $p.id } else { 'without an ID' })" }; $key = { param($p) if ($p.id) { "$($p.kind) $($p.id)" } else { "address $($p.name.ToLowerInvariant())" } }
    $was = @{}; foreach ($p in $Now.people) { $was[(& $key $p)] = $p }; $is = @{}; foreach ($p in $New.people) { $is[(& $key $p)] = $p }
    $out = @(
        foreach ($p in $New.people) {
            $o = $was[(& $key $p)]
            if (-not $o) { "added $(& $say $p) as $($p.role)" } elseif ($o.role -cne $p.role) { "changed $(& $say $p) from $($o.role) to $($p.role)" } elseif (-not (Test-TdSameName $o.name $p.name)) { "changed the name of $(& $say $p)" } elseif (-not $p.id -and [string]$o['addedUtc'] -cne [string]$p['addedUtc']) { "invited $(& $say $p) again as $($p.role)" }
        }
        foreach ($p in $Now.people) { if (-not $is[(& $key $p)]) { "removed $(& $say $p), who was $($p.role)" } }
    )
    if ($out.Count) { $out -join '; ' } else { 'nothing was different' }
}

function Invoke-TdAccessList {
    <# Who may do what, for the People part of the page. A call of its own, so it works when the checklist cannot be read. #>
    param([Parameter(Mandatory)]$Request)
    $me = Get-TdAdmin $Request
    if ($me.Code -ne 200) { return New-TdAnswer $me.Code @{ message = $me.Message } }
    New-TdAnswer 200 ([ordered]@{ access = (Get-TdAccessView $me.Access); accessEtag = $me.ETag; me = [ordered]@{ name = $me.Name; role = $me.Role } })
}

function Invoke-TdAccessChange {
    <# Saves who may do what. #>
    param([Parameter(Mandatory)]$Request)
    Invoke-TdChange $Request 'access' {
        param($me, $sent)
        $x = ConvertFrom-TdAccess $sent['access']
        $no = { param($Bad) New-TdAnswer 400 @{ problems = @($Bad | Select-Object -First 50) } }
        if ($x.Problems.Count) { return & $no $x.Problems }
        # The page says which list it started from. If that is not the one online, another admin changed it since, and this one would undo that.
        if ($sent['etag'] -cne $me.ETag) { return New-TdAnswer 409 @{ message = 'Someone else changed the list while you were working. Refresh the page to see it.' } }
        $bad = @(Test-TdAccessChange $me.Who $x.Access $me.Access); if ($bad.Count) { return & $no $bad }
        if ($me.Blob.Old) { return New-TdAnswer 503 @{ message = $script:NotMoved } }
        Set-TdAdded $x.Access $me.Access $me.Id @($sent['access']['people'])
        $etag = Save-TdListBlob $script:AccessBlob (ConvertTo-Json $x.Access -Depth 5) $me.Blob $me.Id
        $script:AccessCache = $null
        if (-not $etag) { return New-TdAnswer 409 @{ message = 'Someone else changed the list just now. Refresh the page to see it.' } }
        $a = New-TdAnswer 200 @{ access = (Get-TdAccessView $x.Access); etag = $etag }; $a.Audit = Get-TdAccessNews $x.Access $me.Access; $a
    }
}

# ---------------------------------------------------------------- the pages
function Get-TdPageText {
    <# A page with the shared styles and script from LiveView/Shared pasted into its two marks. A page that draws digital signage also has the marks of sign.css and sign.js. Each process puts a page together once, and again when a file changed.
       Throws when anything is missing, so nobody ever gets half a page. #>
    param([Parameter(Mandatory)][string]$Path)
    if ($null -eq $script:PageCache) { $s = Get-TdStore 'Pages'; if (-not $s.Data) { $s.Data = [hashtable]::Synchronized(@{}) }; $script:PageCache = $s.Data }
    $shared = Join-Path (Split-Path (Split-Path $Path)) 'Shared'
    $files = [ordered]@{ page = $Path; css = (Join-Path $shared 'td.css'); js = (Join-Path $shared 'td.js'); signcss = (Join-Path $shared 'sign.css'); signjs = (Join-Path $shared 'sign.js') }
    $stamp = @(foreach ($f in $files.Values) { (Get-Item -LiteralPath $f -Force -ErrorAction Stop).LastWriteTimeUtc.Ticks }) -join ' '
    $kept = $script:PageCache[$Path]; if ($kept -and $kept.Stamp -ceq $stamp) { return $kept.Text }
    $text = @{}; foreach ($k in $files.Keys) { $text[$k] = [IO.File]::ReadAllText($files[$k]) }
    $draws = $text.page.Contains('/*td-sign-')
    foreach ($k in 'css', 'js', 'signcss', 'signjs') {
        $part, $file = if ($k -like 'sign*') { "sign-$($k.Substring(4))", "sign.$($k.Substring(4))" } else { "shared-$k", "td.$k" }; if ($k -like 'sign*' -and -not $draws) { continue }
        $n = [regex]::Matches($text.page, "/\*td-$part\*/").Count; if ($n -ne 1) { throw "The mark for $file is in the page $n times. It must be there once." }
        if ($text[$k] -match '(?i)</(style|script)') { throw "$file would end its own part of the page." }
    }
    # All in one go, so words inside one of them are never taken for the other mark.
    $made = [regex]::Replace($text.page, '/\*td-(shared|sign)-(css|js)\*/', { param($m) $text[$(if ($m.Groups[1].Value -eq 'sign') { 'sign' }) + $m.Groups[2].Value] })
    $script:PageCache[$Path] = [hashtable]::Synchronized(@{ Stamp = $stamp; Text = $made; Pack = $null })
    $made
}

function Get-TdPagePack {
    <# The same page ready to send: as text, as gzip, and with a tag that changes when the page or its security rules change. Made once for each process.
       The live page also learns here if instant updates are on, so it can ask for its ticket at once. #>
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Rules)
    $text = Get-TdPageText $Path; $kept = $script:PageCache[$Path]; $push = [bool](Get-TdPushEndpoint); $key = "$push $Rules"
    $pack = $kept.Pack; if ($pack -and $pack.Key -ceq $key -and [object]::ReferenceEquals($pack.From, $text)) { return $pack }
    $send = if ($push) { $text.Replace('/*td-push*/false', 'true') } else { $text }; $bytes = [Text.Encoding]::UTF8.GetBytes($send)
    $out = [IO.MemoryStream]::new(); $zip = [IO.Compression.GZipStream]::new($out, [IO.Compression.CompressionLevel]::SmallestSize); $zip.Write($bytes, 0, $bytes.Length); $zip.Dispose()
    $tag = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes("$Rules`n$send"))).Substring(0, 32).ToLowerInvariant()
    $pack = @{ From = $text; Key = $key; Text = $send; Gzip = $out.ToArray(); ETag = "W/`"$tag`"" }; $kept.Pack = $pack; $pack
}

function Write-TdLost {
    <# Writes in the log that the data could not be read. "Still being made" is normal after a start, and the page waits for it, so that is a warning. A table that does not answer in time is another kind of error (TaskCanceledException) and stays one. #>
    param([Parameter(Mandatory)][Management.Automation.ErrorRecord]$Problem, [Parameter(Mandatory)][string]$What, [string]$Detail = $Problem.Exception.Message)
    if ($Problem.Exception -is [TimeoutException]) { Write-Warning "${What}: the list is not ready yet. That is normal for some minutes after a start. The page waits and asks again." -WarningAction Continue }
    else { Write-Error -ErrorAction Continue "$What failed: $Detail" }
}

function New-TdLostAnswer {
    <# The data could not be read. "waiting" only when somebody else is still making the list (see Get-TdSharedList): the page then waits and does not call it an error. #>
    param([Parameter(Mandatory)][Management.Automation.ErrorRecord]$Problem, [Parameter(Mandatory)][string]$Message)
    $body = [ordered]@{ message = $Message }; if ($Problem.Exception -is [TimeoutException]) { $body.waiting = $true }
    New-TdAnswer 503 $body
}

function New-TdMoveAnswer {
    <# Sends the browser to the live page, or to Settings, and keeps what came after the ?. Always to one of our own pages, and every part is written anew, so a made-up link cannot send anyone somewhere else. Never kept: a browser would remember it for good. #>
    param([Parameter(Mandatory)]$Request, [ValidateSet('/live', '/builder')][string]$To = '/live')
    $q = @(if ($Request.Query) { foreach ($k in $Request.Query.Keys) { "$([uri]::EscapeDataString("$k"))=$([uri]::EscapeDataString("$($Request.Query[$k])"))" } }) -join '&'
    $a = New-TdAnswer 302 '' 'text/plain; charset=utf-8'; $a.Headers['Location'] = "$To$(if ($q) { "?$q" })"; $a
}

function Test-TdOldPage {
    <# Until version 1.2.0 /live was the data and not the page. A page that was open during the update still asks there for data. True when a script asks and not a person who opens the address. #>
    param([Parameter(Mandatory)]$Request)
    $h = @{}; foreach ($k in $Request.Headers.Keys) { if ($k -in 'Sec-Fetch-Dest', 'Accept') { $h[$k] = "$($Request.Headers[$k])" } }
    if ($h['Sec-Fetch-Dest']) { $h['Sec-Fetch-Dest'] -eq 'empty' } else { [bool]$h['Accept'] -and $h['Accept'] -notmatch 'text/html' }          # a browser too old for the first one says what it wants
}

function New-TdPageAnswer {
    <# A page for people who may see it. -Admin: a viewer goes to the live page instead.
       A page has no names and no data in it, so the browser of that person may keep it: five minutes without asking, and after that it asks if the page is still the same. The pages for admins are never kept.
       Who may see it is checked before anything else, also before "still the same". Everything that is not a page is never kept. #>
    param([Parameter(Mandatory)]$Request, [Parameter(Mandatory)][string]$Path, [switch]$Admin)
    $me = Get-TdCaller $Request -Fresh:$Admin
    if ($me.Code -ne 200) { return New-TdAnswer $me.Code $me.Message 'text/plain; charset=utf-8' }
    if ($Admin -and $me.Role -cne 'admin') { $a = New-TdAnswer 302 '' 'text/plain; charset=utf-8'; $a.Headers['Location'] = '/live'; return $a }
    $safe = Get-TdPageHeader
    # The builder shows pictures the admin picks, before they are saved. They never come from another site.
    if ($Admin) { $safe['Content-Security-Policy'] += '; img-src data: blob:' }
    try { $page = Get-TdPagePack $Path $safe['Content-Security-Policy'] } catch {
        Write-Error -ErrorAction Continue "The page $(Split-Path (Split-Path $Path) -Leaf) could not be put together: $($_.Exception.Message)"
        return New-TdAnswer 500 'This page could not be shown. An admin has to run Deploy-TouchdownRelay.ps1 again.' 'text/plain; charset=utf-8'
    }
    $sent = @{}; foreach ($k in $Request.Headers.Keys) { if ($k -in 'Accept-Encoding', 'If-None-Match') { $sent[$k] = "$($Request.Headers[$k])" } }          # in any case, and both may be missing
    $a = New-TdAnswer 200 $page.Text 'text/html; charset=utf-8'
    foreach ($k in $safe.Keys) { $a.Headers[$k] = $safe[$k] }
    $a.Headers['Vary'] = 'Accept-Encoding'; if (-not $Admin) { $a.Headers['Cache-Control'] = "private, max-age=$script:PageSeconds"; $a.Headers['ETag'] = $page.ETag }          # an answer is no-store when nothing else is said
    if (-not $Admin -and $sent['If-None-Match'] -and $sent['If-None-Match'].Contains($page.ETag.Substring(2))) { $a.StatusCode = 304; $a.Body = '' }
    elseif ($sent['Accept-Encoding'] -match '\bgzip\b') { $a.Body = [byte[]]$page.Gzip; $a.Headers['Content-Encoding'] = 'gzip' }          # Azure does not make it smaller by itself
    $a
}
