<#
  Touchdown.Checklist.ps1
  Reads the online checklist and publishes a new one. Used by Set-TouchdownChecklist.ps1 and by Setup. Loaded after Lib\Touchdown.Build.ps1.

  In the container touchdown-config, in the records account:
    touchdown.json   the checklist computers ask for
    builtin.json     the checklist inside the last script or package. The builder page compares with it, because computers do too
    history/         every checklist that was online before
#>
. "$PSScriptRoot\..\Relay\Modules\Touchdown.Relay\Touchdown.Picture.ps1"          # the picture check of the Configurator

function Get-TdStorageToken {
    $t = (Get-AzAccessToken -ResourceUrl 'https://storage.azure.com/').Token
    if ($t -is [securestring]) { $t } else { ConvertTo-SecureString $t -AsPlainText -Force }
}

function Invoke-TdBlob {
    <# One request to the records account, as the person who runs this. The only place here that reaches out. #>
    param([Parameter(Mandatory)][string]$Storage, [Parameter(Mandatory)][ValidateSet('Get', 'Put')][string]$Method, [Parameter(Mandatory)][string]$Name, [string]$Container = 'touchdown-config', [hashtable]$Header = @{}, $Body)
    $a = @{ Method = $Method; Uri = "https://$Storage.blob.core.windows.net/$Container/$Name"; Authentication = 'Bearer'; Token = (Get-TdStorageToken); SkipHttpErrorCheck = $true; Headers = @{ 'x-ms-version' = '2020-12-06' } + $Header }
    if ($null -ne $Body) { $a.Body = [byte[]]$Body; $a.ContentType = 'application/json; charset=utf-8'; $a.Headers['x-ms-blob-type'] = 'BlockBlob' }
    # With Start-TdRight before this, a right that is missing is given first. AuthorizationFailure is the network limit of the account, and no right helps against that.
    $r = (Wait-TdRight $(if ($Container -eq 'touchdown-access') { 'access' } else { 'config' }) { $r = Invoke-WebRequest @a; [pscustomobject]@{ Code = [int]$r.StatusCode; Net = (Get-TdStoreError $r) -eq 'AuthorizationFailure'; Answer = $r } }).Answer; $head = { param($n) [string]@($r.Headers[$n])[0] }; $good = $r.StatusCode -eq 200 -and $Method -eq 'Get'
    [pscustomobject]@{
        Code = [int]$r.StatusCode; Bytes = $(if ($good) { , $r.RawContentStream.ToArray() }); ETag = & $head 'ETag'; Who = & $head 'x-ms-meta-who'; Release = & $head 'x-ms-meta-release'
        Modified = $(if ($good) { [DateTimeOffset]::Parse((& $head 'Last-Modified'), [Globalization.CultureInfo]::InvariantCulture).UtcDateTime })
    }
}

function Get-TdStorageProblem {
    param([Parameter(Mandatory)][int]$Code)
    if ($Code -eq 403) { 'Your account cannot open the container with the checklist (HTTP 403). It needs Storage Blob Data Contributor on the container touchdown-config. A new role can take a few minutes to start working.' }
    else { "Azure said no (HTTP $Code)." }
}

function Get-TdOnlineFile {
    <# A file with its text, or nothing when it is not there. #>
    param([Parameter(Mandatory)][string]$Storage, [Parameter(Mandatory)][string]$Name, [string]$Container = 'touchdown-config')
    $r = Invoke-TdBlob $Storage Get $Name -Container $Container
    if ($r.Code -eq 404) { return }
    if ($r.Code -ne 200) { throw (Get-TdStorageProblem $r.Code) }
    $r | Add-Member -NotePropertyName Text -NotePropertyValue ([Text.Encoding]::UTF8.GetString($r.Bytes).TrimStart([char]0xFEFF)) -PassThru
}

function Remove-TdLinkSite {
    <# The checklist without linkSites. Computers only use the list built into their package, and an older Touchdown refuses a checklist that has it. The rest stays as it was written. #>
    param([Parameter(Mandatory)][string]$Text)
    if (-not $Text.Contains('"linkSites"')) { return $Text }
    $was = $Text | ConvertFrom-Json; if (-not $was.PSObject.Properties['linkSites']) { return $Text }
    $list = '"linkSites"\s*:\s*\[[^\]]*\]'; $new = [regex]::new("$list\s*,\s*").Replace($Text, '', 1); if ($new -ceq $Text) { $new = [regex]::new("\s*,\s*$list").Replace($Text, '', 1) }
    $was.PSObject.Properties.Remove('linkSites')
    if (($new | ConvertFrom-Json | ConvertTo-Json -Depth 30 -Compress) -cne ($was | ConvertTo-Json -Depth 30 -Compress)) { throw 'linkSites could not be left out of the checklist. Nothing was published.' }
    $new
}

function Remove-TdGlass {
    <# The checklist without brand.glass when that is true. True is what computers do when it is left out, and a Touchdown from before 1.2.0 refuses a checklist that has it. #>
    param([Parameter(Mandatory)][string]$Text)
    if (-not $Text.Contains('"glass"')) { return $Text }
    $was = $Text | ConvertFrom-Json; if ($was.brand.glass -isnot [bool] -or -not $was.brand.glass) { return $Text }
    $was.brand.PSObject.Properties.Remove('glass'); $want = $was | ConvertTo-Json -Depth 30 -Compress
    foreach ($rx in '"glass"\s*:\s*true\s*,\s*', '\s*,\s*"glass"\s*:\s*true', '"glass"\s*:\s*true') { $new = [regex]::new($rx).Replace($Text, '', 1); if ($(try { $new | ConvertFrom-Json | ConvertTo-Json -Depth 30 -Compress } catch { }) -ceq $want) { return $new } }
    $was | ConvertTo-Json -Depth 30          # written in another way, and it means the same
}

function ConvertTo-TdOnlineText { param([Parameter(Mandatory)][string]$Text) Remove-TdGlass (Remove-TdLinkSite $Text) }          # what goes online: without the settings that do nothing there and that an older Touchdown refuses

function Test-TdPlainWindow { param([string]$Text) if ($Text.Contains('"glass"')) { try { ($Text | ConvertFrom-Json).brand.glass -eq $false } catch { $false } } else { $false } }          # is the see-through window switched off?

function Add-TdLinkSite {
    <# The checklist with the linkSites of the one before it. That list is never online, so a script made from the online checklist would lose it, and with it the limit on where links may go. #>
    param([Parameter(Mandatory)][string]$Text, [string]$From)
    $was = try { $From | ConvertFrom-Json } catch { }; if (-not $was -or -not $was.PSObject.Properties['linkSites'] -or ($Text | ConvertFrom-Json).PSObject.Properties['linkSites']) { return $Text }
    $at = $Text.IndexOf('{') + 1; $Text.Substring(0, $at) + "`n  `"linkSites`": $(ConvertTo-Json -InputObject @($was.linkSites) -Compress)," + $Text.Substring($at)
}

function Publish-TdChecklist {
    <# Publishes a checklist that was checked already. The one before is kept first. Nobody else's change is ever written over.
       The built-in one is saved after that, so when it says that nothing was published, nothing at all was changed.
       Written: when the file was last changed. Somebody published a newer one in the Configurator? Then it asks first, unless Force is given.
       Same: the checklist could only be compared with itself, so it never replaces a built-in one that is there. Release: the version of Touchdown that made the built-in one. #>
    param([Parameter(Mandatory)][string]$Storage, [Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][string]$BuiltInText, [switch]$Same, [string]$Release, [Nullable[DateTime]]$Written, [switch]$Force)
    $base = { try { Publish-TdBuiltIn -Storage $Storage -Text $BuiltInText -Release $Release -OnlyNew:$Same } catch { throw "The checklist is online, but the built-in one that the Configurator compares with is not saved. $($_.Exception.Message) Run this again." } }
    $plain = Test-TdPlainWindow $Text; $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-TdOnlineText $Text)); $copy = ''; $only = @{ 'If-None-Match' = '*' }
    $now = Invoke-TdBlob $Storage Get 'touchdown.json'
    if ($now.Code -eq 200) {
        if ([Convert]::ToBase64String($now.Bytes) -ceq [Convert]::ToBase64String($bytes)) { & $base; return [pscustomobject]@{ Changed = $false; Copy = '' } }
        if ($now.Who -and $Written -and $now.Modified -gt $Written -and -not $Force) {
            Write-Warning "Somebody published a newer checklist in the Configurator, on $($now.Modified.ToString('yyyy-MM-dd HH:mm')) UTC. Your file is from $($Written.ToString('yyyy-MM-dd HH:mm')) UTC, so it does not have those changes."
            if ("$(Read-Host 'Replace the newer one with your file? It is kept under history. (Y or N)')" -notmatch '^\s*y') { throw 'The newer checklist stays online. Nothing was published. To keep both, download that one in the Configurator and make your changes in it.' }
        }
        # Named by when it was published and its contents, so running this twice keeps one copy. 409 or 412: that copy is there already.
        $copy = 'history/touchdown-{0}-{1}.json' -f $now.Modified.ToString('yyyyMMdd-HHmmss'), [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([byte[]]$now.Bytes)).Substring(0, 8).ToLowerInvariant()
        $keep = @{ 'If-None-Match' = '*' }; if ($now.Who) { $keep['x-ms-meta-who'] = $now.Who }          # who published that one on the builder page
        $r = Invoke-TdBlob $Storage Put $copy -Header $keep -Body $now.Bytes
        if ($r.Code -notin 201, 409, 412) { throw "Could not keep a copy of the current checklist (HTTP $($r.Code)). Nothing was published." }
        $only = @{ 'If-Match' = $now.ETag }          # stops if someone else changed it in between
    }
    elseif ($now.Code -ne 404) { throw "$(Get-TdStorageProblem $now.Code) Nothing was published." }
    $r = Invoke-TdBlob $Storage Put 'touchdown.json' -Header $only -Body $bytes
    if ($r.Code -in 409, 412) { throw 'Someone else changed the checklist just now. Nothing was published. Run this again.' }
    if ($r.Code -ne 201) { throw "The checklist could not be published. $(Get-TdStorageProblem $r.Code)" }
    & $base
    if ($plain -and -not ($now.Code -eq 200 -and (Test-TdPlainWindow ([Text.Encoding]::UTF8.GetString($now.Bytes))))) { Write-Warning 'This is the first time the see-through window is switched off (brand.glass). Computers with a Touchdown from before 1.2.0 cannot read that. They skip everything you publish and keep the last checklist that worked, until they get the newest Touchdown. Update Touchdown on your computers first.' }
    [pscustomobject]@{ Changed = $true; Copy = $copy }
}

function Publish-TdBuiltIn {
    <# Saves the checklist that is inside the script or package computers get. #>
    param([Parameter(Mandatory)][string]$Storage, [Parameter(Mandatory)][string]$Text, [string]$Release, [switch]$OnlyNew)
    $h = @{}; if ($OnlyNew) { $h['If-None-Match'] = '*' }; if ($Release) { $h['x-ms-meta-release'] = $Release }
    $r = Invoke-TdBlob $Storage Put 'builtin.json' -Header $h -Body ([Text.Encoding]::UTF8.GetBytes($Text))
    if ($r.Code -notin 201, 409, 412) { throw "The built-in checklist could not be saved. $(Get-TdStorageProblem $r.Code)" }
}

# ---------------------------------------------------------------- the first checklist
function ConvertTo-TdHelpDeskUrl {
    <# What someone typed as a web address, with https in front. Empty when it is not one. #>
    param([string]$Text)
    $t = $Text.Trim(); if ($t -and $t -notmatch '^[A-Za-z][A-Za-z0-9+.-]*:') { $t = "https://$t" }
    $u = $null; if ($t.Length -le 500 -and $t -match '^https://' -and $t -notmatch '[\s"<>\\\x00-\x1F\x7F]' -and [uri]::TryCreate($t, 'Absolute', [ref]$u) -and $u.Host -match '\.[A-Za-z]' -and -not $u.UserInfo) { $t }
}

function New-TdStarterText {
    <# The checklist for a first setup: the starter file, with the company's name, the help desk website and the relay in it. #>
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Company, [string]$HelpDesk, [Parameter(Mandatory)][string]$RelayUrl, [Parameter(Mandatory)][string]$Version)
    $c = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    $c.version = $Version; $c.brand.company = $Company
    if ($HelpDesk) { $c.brand | Add-Member -NotePropertyName ticketUrl -NotePropertyValue $HelpDesk -Force }
    $c | Add-Member -NotePropertyName relayUrl -NotePropertyValue $RelayUrl.TrimEnd('/') -Force
    $c | ConvertTo-Json -Depth 30
}
