<#
  Touchdown.Records.ps1
  The checklist kept online, and the policy records. Loaded by Touchdown.Relay.psm1.

  Both live in their own storage account (TOUCHDOWN_RECORDS), apart from the one the
  Functions need for themselves. There the relay can only read the checklist, and only
  read and add records. It has no right to change or delete one.
#>
$script:ConfigContainer = 'touchdown-config'
$script:ConfigBlob      = 'touchdown.json'
$script:RecordContainer = 'policy-records'
$script:Checklist       = $null
$script:PolicyTexts     = @{}                 # policy texts read from the checklist and its older copies, by fingerprint
$script:CopiesRead      = @{}
$script:MaxDocumentBytes = 20MB

# ---------------------------------------------------------------- blobs
function Get-TdBlobUri {
    param([string]$Container, [string]$Name)
    "https://$(Get-TdSetting TOUCHDOWN_RECORDS).blob.core.windows.net/$Container/$Name"
}

function Get-TdBlobBytes {
    <# One file, or $null when it is not there. #>
    param([Parameter(Mandatory)][string]$Container, [Parameter(Mandatory)][string]$Name, [int]$TimeoutSec = 15)
    $r = Invoke-WebRequest -Uri (Get-TdBlobUri $Container $Name) -Headers (Get-TdStorageHeader) -SkipHttpErrorCheck -TimeoutSec $TimeoutSec
    if ($r.StatusCode -eq 404) { return $null }
    if ($r.StatusCode -ne 200) { throw "Reading $Container failed (HTTP $($r.StatusCode))." }
    , $r.RawContentStream.ToArray()
}

function Get-TdBlobText {
    <# The text of one file, or $null when it is not there. #>
    param([Parameter(Mandatory)][string]$Container, [Parameter(Mandatory)][string]$Name, [int]$TimeoutSec = 15)
    $b = Get-TdBlobBytes $Container $Name $TimeoutSec
    if ($null -ne $b) { [Text.Encoding]::UTF8.GetString($b).TrimStart([char]0xFEFF) }
}

function Get-TdBlobList {
    <# The files whose names start this way, with their sizes. Up to 5000, which is one answer from Azure. #>
    param([Parameter(Mandatory)][string]$Container, [Parameter(Mandatory)][string]$Prefix, [int]$TimeoutSec = 5)
    $x = Get-TdBlobText $Container "?restype=container&comp=list&prefix=$([uri]::EscapeDataString($Prefix))" $TimeoutSec
    if ($x) { foreach ($b in ([xml]$x).SelectNodes('/EnumerationResults/Blobs/Blob')) { [pscustomobject]@{ Name = $b.SelectSingleNode('Name').InnerText; Size = [long]$b.SelectSingleNode('Properties/Content-Length').InnerText } } }
}

function Add-TdBlobOnce {
    <# Saves a new file. $true when it was saved, $false when one was already there. Never overwrites. #>
    param([Parameter(Mandatory)][string]$Container, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)]$Content, [Parameter(Mandatory)][string]$ContentType, [int]$TimeoutSec = 15)
    [byte[]]$bytes = if ($Content -is [byte[]]) { $Content } else { [Text.Encoding]::UTF8.GetBytes([string]$Content) }          # without [byte[]] the "if" makes a plain list of it, and the file is saved as a row of numbers
    $h = Get-TdStorageHeader
    $h['x-ms-blob-type'] = 'BlockBlob'; $h['If-None-Match'] = '*'
    $r = Invoke-WebRequest -Method Put -Uri (Get-TdBlobUri $Container $Name) -Headers $h -Body $bytes -ContentType $ContentType -SkipHttpErrorCheck -TimeoutSec $TimeoutSec
    if ($r.StatusCode -eq 201) { return $true }
    # The relay may only add, so Azure can answer "not allowed" (403) for a file that exists.
    if ($r.StatusCode -in 403, 409, 412 -and $null -ne (Get-TdBlobBytes $Container $Name)) { return $false }
    throw "Saving to $Container failed (HTTP $($r.StatusCode))."
}

# ---------------------------------------------------------------- the checklist
function Get-TdChecklist {
    <# The uploaded checklist and its fingerprint, or $null when nothing is uploaded. Read again after a minute. #>
    param([int]$TimeoutSec = 15)
    if ($script:Checklist -and $script:Checklist.Expires -gt [DateTime]::UtcNow) { return $script:Checklist.Value }
    $text = Get-TdBlobText $script:ConfigContainer $script:ConfigBlob $TimeoutSec
    $value = $null
    if ($null -ne $text) {
        try { $json = $text | ConvertFrom-Json -AsHashtable -DateKind String } catch { throw 'The uploaded checklist is not valid JSON.' }
        if ($json -isnot [Collections.IDictionary]) { throw 'The uploaded checklist is not valid.' }
        $value = [pscustomobject]@{ Text = $text; ETag = '"' + (Get-TdSha256 $text) + '"'; Json = $json }
    }
    $script:Checklist = @{ Value = $value; Expires = [DateTime]::UtcNow.AddMinutes(1) }
    $value
}

function Test-TdHasPolicy {
    <# False when the checklist has no policy, so nothing says that one is still open. When the checklist is not there: true, the way it always was. Unknown: the answer when it cannot be read. #>
    param([bool]$Unknown = $true)
    try { $c = Get-TdChecklist 5 } catch { Write-Warning "Could not see whether there is a policy: $($_.Exception.Message)"; return $Unknown }
    -not $c -or [bool](Get-TdProp $c.Json 'accept')
}

function Get-TdGiveUpHours {
    <# After how many hours a computer that nobody signs in to may stop reporting: giveUpHours of the checklist that is online. 48, as in the starter, when there is none or it cannot be read. #>
    try { $n = Get-TdProp (Get-TdProp (Get-TdChecklist 5).Json 'timing') 'giveUpHours'; if ($n -in 1..336) { return [int]$n } } catch { Write-Warning "Could not see after how many hours a computer may stop reporting: $($_.Exception.Message)" }
    48
}

function Test-TdMustAccept {
    <# True when the checklist says that the policy has to be answered. When that cannot be read: false, because nobody knows it. #>
    try { $c = Get-TdChecklist 5 } catch { Write-Warning "Could not see whether the policy has to be answered: $($_.Exception.Message)"; return $false }
    [bool]($c -and (Get-TdProp (Get-TdProp $c.Json 'accept') 'mustAnswer') -eq $true)
}

function Test-TdETagMatch {
    param([string]$IfNoneMatch, [string]$ETag)
    foreach ($t in $IfNoneMatch -split ',') { $t = $t.Trim() -creplace '^W/', ''; if ($t -eq '*' -or $t -ceq $ETag) { return $true } }
    $false
}

function Get-TdWording {
    <# The owner's title and body for one message type. A checklist that cannot be read must not stop a message. #>
    param([Parameter(Mandatory)][string]$Type)
    try { $c = Get-TdChecklist } catch { Write-Warning "Using the standard wording: $($_.Exception.Message)"; return $null }
    if (-not $c) { return $null }
    $w = Get-TdProp (Get-TdProp $c.Json 'messages') $Type
    $title = Get-TdProp $w 'title'; $body = Get-TdProp $w 'body'
    [pscustomobject]@{ Title = $(if ($title -is [string]) { $title } else { '' }); Body = $(if ($body -is [string]) { $body } else { '' }) }
}

# ---------------------------------------------------------------- policy records
function Get-TdRecordId {
    <# The same decision always gets the same number, so a repeated delivery finds the first record. The month in it says which folder it is in. #>
    param([Parameter(Mandatory)][string]$DeviceId, [Parameter(Mandatory)][string]$RunId, [Parameter(Mandatory)][int]$Seq, [Parameter(Mandatory)][string]$TimeUtc)
    'TD-{0}-{1}' -f $TimeUtc.Substring(0, 7).Replace('-', ''), (Get-TdSha256 "$DeviceId|$RunId|$Seq").Substring(0, 20).ToUpperInvariant()
}

function Get-TdRecordPath {
    <# Folder and name without the ending, or $null when it is not a record number. #>
    param([string]$RecordId)
    if ($RecordId -cnotmatch '\ATD-([0-9]{4})([0-9]{2})-[0-9A-F]{20}\z') { return $null }
    '{0}/{1}/{2}' -f $Matches[1], $Matches[2], $RecordId
}

function Get-TdPrimaryUser {
    <# The person Intune has for the computer. Asks again when there was none a moment ago. Never throws: an answer to the policy must be kept either way. #>
    param([Parameter(Mandatory)][string]$DeviceId, [Parameter(Mandatory)]$Device)
    $name = Limit-TdText (Get-TdProp $Device 'userPrincipalName'); $failed = $false
    if (-not $name) {
        try { $name = Limit-TdText (Get-TdProp (Get-TdDevice $DeviceId -Fresh) 'userPrincipalName') }
        catch { $failed = $true; Write-Warning "Could not ask Intune for the primary user: $($_.Exception.Message)" }
    }
    [pscustomobject]@{ Name = $name; Failed = $failed }
}

function Compare-TdUser {
    <# The name the computer sent, next to the one Intune has. #>
    param([string]$Claimed, [Parameter(Mandatory)]$Primary)
    $result, $note = if ($Primary.Failed) { 'lookupFailed', 'Not checked. Intune could not be asked for the primary user.' }
        elseif (-not $Primary.Name) { 'noPrimaryUser', 'Not checked. Intune has no primary user for this computer yet.' }
        elseif ($Claimed -notmatch '^[^@\s\\]+@[^@\s\\]+$') { 'cannotCompare', 'Not checked. The computer did not send a sign-in name that can be compared.' }
        elseif ($Claimed -eq $Primary.Name) { 'match', 'Yes. The name from the computer is the primary user in Intune.' }
        else { 'different', 'No. The name from the computer is not the primary user in Intune. This is normal on a shared computer.' }
    [ordered]@{ result = $result; note = $note; claimedByComputer = $Claimed; primaryUserInIntune = $Primary.Name }
}

function Get-TdClockCheck {
    <# How far off the computer's clock was, from when it says it sent the report. Older clients do not say. #>
    param([string]$SentUtc, [Parameter(Mandatory)][string]$ReceivedUtc)
    if (-not $SentUtc) { return [ordered]@{ sentUtc = ''; secondsBehind = $null; note = 'Not known. The computer did not say when it sent this.' } }
    $s = [long]([DateTimeOffset]$ReceivedUtc - [DateTimeOffset]$SentUtc).TotalSeconds; $n = [Math]::Abs($s)
    $size = if ($n -lt 120) { "$n seconds" } elseif ($n -lt 7200) { "$([Math]::Round($n / 60)) minutes" } elseif ($n -lt 172800) { "$([Math]::Round($n / 3600)) hours" } else { "$([Math]::Round($n / 86400)) days" }
    $note = if ($n -le 30) { 'Right, to within 30 seconds.' } else { "About $size $(if ($s -gt 0) { 'behind' } else { 'ahead' }). Times from the computer are off by about that much." }
    [ordered]@{ sentUtc = $SentUtc; secondsBehind = $s; note = $note }
}

# ---------------------------------------------------------------- what the policy said
# The computer only sends a fingerprint. The words, or the document, come from the owner's own copy with the same fingerprint, never from the computer.
function Add-TdPolicyText {
    <# Remembers the policy text of one checklist, and where it was. #>
    param($Json, [Parameter(Mandatory)][string]$Source)
    $text = Get-TdProp (Get-TdProp $Json 'accept') 'text'
    if ($text -isnot [string] -or -not $text) { return }
    $sha = Get-TdSha256 $text
    if (-not $script:PolicyTexts.ContainsKey($sha)) { $script:PolicyTexts[$sha] = [pscustomobject]@{ Text = $text; Source = $Source } }
}

function Find-TdPolicyText {
    <# The text with this fingerprint, from the checklist online now or a copy kept from before. Stops after a few seconds. #>
    param([Parameter(Mandatory)][string]$Sha256, [int]$Seconds = 8)
    if ($script:PolicyTexts.ContainsKey($Sha256)) { return [pscustomobject]@{ Hit = $script:PolicyTexts[$Sha256]; Complete = $true } }
    $end = [DateTime]::UtcNow.AddSeconds($Seconds); $complete = $true
    try { $c = Get-TdChecklist -TimeoutSec 5; if ($c) { Add-TdPolicyText $c.Json $script:ConfigBlob } } catch { $complete = $false; Write-Warning "Looking for the policy text: $($_.Exception.Message)" }
    if (-not $script:PolicyTexts.ContainsKey($Sha256)) {
        try {
            foreach ($b in @(Get-TdBlobList $script:ConfigContainer 'history/' | Sort-Object Name -Descending)) {
                if ($script:CopiesRead[$b.Name] -or $b.Size -gt 1MB) { continue }
                if ([DateTime]::UtcNow -gt $end) { $complete = $false; break }
                $text = Get-TdBlobText $script:ConfigContainer $b.Name 5
                try { Add-TdPolicyText ($text | ConvertFrom-Json -AsHashtable -DateKind String) $b.Name } catch { Write-Warning "$($b.Name) is not a checklist." }
                $script:CopiesRead[$b.Name] = $true
                if ($script:PolicyTexts.ContainsKey($Sha256)) { break }
            }
        } catch { $complete = $false; Write-Warning "Looking for the policy text in older copies: $($_.Exception.Message)" }
    }
    [pscustomobject]@{ Hit = $script:PolicyTexts[$Sha256]; Complete = $complete }
}

function Copy-TdPolicyDocument {
    <# Keeps the owner's document with the records, once for each fingerprint. Returns its name there, or nothing when no uploaded document has this fingerprint. #>
    param([Parameter(Mandatory)][string]$Sha256)
    $have = Get-TdBlobList $script:RecordContainer "policies/$Sha256" | Select-Object -First 1
    if ($have) { return $have.Name }
    $from = Get-TdBlobList $script:ConfigContainer "policies/$Sha256" | Select-Object -First 1
    if (-not $from) { return }
    if ($from.Name -notmatch '\Apolicies/[0-9a-f]{64}\.(pdf|docx|doc|html|htm|txt)\z') { throw 'The uploaded document has a name that is not expected.' }
    $type = @{ pdf = 'application/pdf'; docx = 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'; doc = 'application/msword' }[$Matches[1]]
    if ($from.Size -gt $script:MaxDocumentBytes) { throw 'The uploaded document is too large to copy.' }
    $bytes = Get-TdBlobBytes $script:ConfigContainer $from.Name 8
    if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([byte[]]$bytes)) -ne $Sha256) { throw 'The uploaded document does not have the fingerprint in its name.' }
    [void](Add-TdBlobOnce $script:RecordContainer $from.Name ([byte[]]$bytes) $(if ($type) { $type } else { 'application/octet-stream' }) 8)
    $from.Name
}

function Get-TdPolicyShown {
    <# What the person was shown, as far as the relay can prove it. Never throws: the answer is saved either way. #>
    param($Policy)
    $out = [ordered]@{ result = ''; note = ''; source = ''; text = ''; document = ''; address = '' }
    $end = { param($result, $note) $out.result = $result; $out.note = $note; $out }
    if (-not $Policy) { return & $end 'notSent' 'The computer did not say which policy it showed.' }
    $sha = $Policy.sha256
    if ($Policy.mode -eq 'link') {
        try {
            $a = Get-TdProp (Get-TdProp (Get-TdChecklist -TimeoutSec 5) 'Json') 'accept'
            if ((Get-TdProp $a 'mode') -ne 'text') { $out.address = [string](Get-TdProp $a 'linkUrl') }
        } catch { Write-Warning "Looking for the policy address: $($_.Exception.Message)" }
        if (-not $sha) { return & $end 'addressOnly' 'The policy was a link. The computer could not make a fingerprint of it, so only the address is kept.' }
        try { $out.document = [string](Copy-TdPolicyDocument $sha) } catch { Write-Warning "Keeping the policy document: $($_.Exception.Message)"; return & $end 'notChecked' 'The policy was a link. The document could not be copied when this was saved. It can still be found by its fingerprint.' }
        if ($out.document) { return & $end 'matched' 'The policy was a document. A copy is kept with the records. The relay checked that its fingerprint is the one the computer sent.' }
        return & $end 'addressOnly' 'The policy was a link. No uploaded document has this fingerprint, so only the address and the fingerprint are kept.'
    }
    if (-not $sha) { return & $end 'notMatched' 'The text could not be matched. The computer did not send a fingerprint.' }
    try { $f = Find-TdPolicyText $sha } catch { Write-Warning "Looking for the policy text: $($_.Exception.Message)"; $f = [pscustomobject]@{ Hit = $null; Complete = $false } }
    if ($f.Hit) { $out.source = $f.Hit.Source; $out.text = $f.Hit.Text; return & $end 'matched' 'This is the exact text, from the relay''s own copy of the checklist. Its fingerprint is the one the computer sent.' }
    if (-not $f.Complete) { return & $end 'notChecked' 'The text could not be matched, because not every checklist could be read when this was saved. It can still be found by its fingerprint.' }
    & $end 'notMatched' 'The text could not be matched. No checklist kept online has this fingerprint. The computer may have used its built-in checklist.'
}

function New-TdPolicyRecord {
    <# Everything known about one decision, sorted by who says so. #>
    param([Parameter(Mandatory)]$Event, [Parameter(Mandatory)]$Report, [Parameter(Mandatory)]$Run, [Parameter(Mandatory)]$Device, [Parameter(Mandatory)]$Certificate, [Parameter(Mandatory)]$Primary, [Parameter(Mandatory)][string]$NowUtc)
    $a = $Run.AboutJson | ConvertFrom-Json -DateKind String
    [ordered]@{
        schema = 1
        recordId = Get-TdRecordId -DeviceId $Certificate.DeviceId -RunId $Report.RunId -Seq $Event.Seq -TimeUtc $Event.TimeUtc
        decision = $Event.Type
        userCheck = Compare-TdUser $Report.User $Primary
        seenByRelay = [ordered]@{
            note = 'Checked by the relay itself. The certificate proves which computer sent this, not which person was using it.'
            receivedUtc = $NowUtc
            intuneDeviceId = $Certificate.DeviceId
            certificateSha256 = $Certificate.Thumbprint; certificateIssuer = $Certificate.Issuer; certificateExpiresUtc = $Certificate.NotAfterUtc
            computerClock = Get-TdClockCheck $Report.SentUtc $NowUtc
        }
        fromIntune = [ordered]@{
            note = 'Looked up in Intune by the relay when this arrived.'
            deviceName = Limit-TdText (Get-TdProp $Device 'deviceName'); serial = Limit-TdText (Get-TdProp $Device 'serialNumber'); primaryUser = $Primary.Name
        }
        policyShown = Get-TdPolicyShown $Event.Policy
        reportedByComputer = [ordered]@{
            note = 'Sent by the computer. The relay cannot check these.'
            user = $Report.User; email = [string](Get-TdProp $a 'email'); deviceName = $Report.DeviceName; serial = $Report.Serial
            deviceType = [string](Get-TdProp $a 'deviceType'); manufacturer = [string](Get-TdProp $a 'manufacturer'); model = [string](Get-TdProp $a 'model')
            windows = [string](Get-TdProp $a 'windows'); build = $Report.OsBuild; touchdownVersion = $Report.AppVersion
            runId = $Report.RunId; eventNumber = $Event.Seq; eventUtc = $Event.TimeUtc
            policy = $Event.Policy              # empty for computers with an older Touchdown
            detail = $Event.Detail
        }
    }
}

function ConvertTo-TdRecordHtml {
    <# A page made for printing on Letter or A4. Built from the saved data, and every value is encoded. No script, and nothing comes from another site. #>
    param([Parameter(Mandatory)]$Record)
    $e = { param($t) [Net.WebUtility]::HtmlEncode([string]$t) }
    $time = { param($t) if ($t) { "$(Get-TdLocalTime $t) ($t)" } }
    $table = { param($rows) '<table>' + (@(foreach ($k in $rows.Keys) { if ("$($rows[$k])") { "<tr><th>$(& $e $k)</th><td>$(& $e $rows[$k])</td></tr>" } }) -join '') + '</table>' }
    $r = $Record.reportedByComputer; $s = $Record.seenByRelay; $i = $Record.fromIntune; $u = $Record.userCheck; $p = $r.policy
    $yes = $Record.decision -eq 'accepted'; $foot = [string]$Record.recordId -replace '[^A-Za-z0-9-]'
    $word = if ($yes) { 'Policy accepted' } else { 'Policy declined' }
    $said = [ordered]@{ Person = $r.user; Email = $r.email }
    if ($p) {
        $said['Policy'] = $p.name; $said['Shown as'] = switch ($p.mode) { 'text' { 'Text in the Touchdown window' } 'link' { 'A link to open' } default { '' } }
        $said['Sentence beside the box'] = $p.wording; $said['Address opened'] = [string](Get-TdProp $p 'address'); $said['Opened'] = & $time $p.openedUtc; $said['Decided'] = & $time $p.decidedUtc; $said["Received by the computer's own service"] = & $time (Get-TdProp $p 'collectedUtc')
        if (-not $yes) { $said['Reason'] = if ($p.reason) { $p.reason } else { 'None given' }; if ($p.timesDeclined) { $said['Times declined'] = $p.timesDeclined } }
        $said['Fingerprint of the policy (SHA-256)'] = if ($p.sha256) { $p.sha256 } else { 'Not available' }
    } else { $said['Decided'] = & $time $r.eventUtc; $said['Policy details'] = 'Not sent. This computer may have an older Touchdown.' }
    $said['Note'] = $r.detail
    $said['Computer name'] = $r.deviceName; $said['Serial number'] = $r.serial; $said['Type'] = $r.deviceType; $said['Model'] = Get-TdModelName $r.manufacturer $r.model
    $said['Windows'] = "$($r.windows) $($r.build)".Trim(); $said['Touchdown version'] = $r.touchdownVersion; $said['Setup ID'] = "$($r.runId), event $($r.eventNumber)"
    $who = [ordered]@{ 'Name from the computer' = $u.claimedByComputer; 'Primary user in Intune' = $(if ($u.primaryUserInIntune) { $u.primaryUserInIntune } else { 'None' }); 'Do they match?' = $u.note }
    $relay = [ordered]@{
        Received = & $time $s.receivedUtc; 'Computer clock' = $s.computerClock.note; 'Intune device ID' = $s.intuneDeviceId
        'Certificate fingerprint (SHA-256)' = $s.certificateSha256; 'Certificate from' = $s.certificateIssuer; 'Certificate valid until' = & $time $s.certificateExpiresUtc
    }
    $w = Get-TdProp $Record 'policyShown'
    $shown = if ($w) {
        $facts = [ordered]@{ 'Address in the online checklist' = $w.address; 'Copy kept with the records' = $w.document; 'Found in' = $w.source; 'Fingerprint (SHA-256)' = $(if ($p) { $p.sha256 } else { '' }) }
        $words = if ($w.text) { '<div class="policy">' + (& $e $w.text) + '</div>' }
        "<section><h2>The policy</h2><p>$(& $e $w.note)</p>$(& $table $facts)</section>$words"
    }
    $intune = [ordered]@{ 'Computer name' = $i.deviceName; 'Serial number' = $i.serial; 'Primary user' = $i.primaryUser }
@"
<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="color-scheme" content="light"><title>$word, $(& $e $Record.recordId)</title><style>
body{font:14px/1.45 "Segoe UI Variable Text","Segoe UI",system-ui,-apple-system,sans-serif;color:#15181c;background:#fff;max-width:720px;margin:32px auto 48px;padding:0 24px}
header{display:flex;justify-content:space-between;align-items:flex-end;gap:16px;padding-bottom:12px;border-bottom:1px solid #e0e3e7}header p{margin:0;overflow-wrap:anywhere}.brand{display:flex;align-items:center;gap:8px;font-size:16px;font-weight:600;color:#15181c}.brand svg{color:#1a5fd0}.id{text-align:right}
svg{fill:none;stroke:currentColor;stroke-width:1.5;stroke-linecap:round;stroke-linejoin:round;flex:none}.title{display:flex;gap:10px;margin-top:24px}.title svg{margin-top:1px}.yes svg{color:#17754a}.no svg{color:#855300}.title p{margin:2px 0 0}
h1{font-size:20px;line-height:1.2;font-weight:600;margin:0}h2{font-size:16px;line-height:1.2;font-weight:600;margin:0 0 4px}p{margin:0 0 8px;color:#565e67}section{margin-top:24px}
table{width:100%;border-collapse:collapse;table-layout:fixed}th,td{padding:7px 0;border-top:1px solid #e0e3e7;vertical-align:top;text-align:left;overflow-wrap:anywhere}th{width:36%;padding-right:20px;box-sizing:border-box;font-weight:400;color:#565e67}
.policy{margin-top:14px;padding:14px 16px;border:1px solid #e0e3e7;white-space:pre-wrap;overflow-wrap:anywhere}
@page{margin:18mm;@bottom-left{content:"Record $foot \B7  printed from Touchdown";font:9pt "Segoe UI",sans-serif}@bottom-right{content:"Page " counter(page) " of " counter(pages);font:9pt "Segoe UI",sans-serif}}
@media print{body{font-size:10.5pt;margin:0;padding:0;max-width:none}h1{font-size:15pt}.brand,h2{font-size:12pt}h2{break-after:avoid}h2+p{break-after:avoid}section{margin-top:18pt}th,td{padding:4pt 0}table,tr{break-inside:avoid}.policy{orphans:3;widows:3}}
</style></head><body><header><p class="brand"><svg width="22" height="22" viewBox="0 0 16 16" aria-hidden="true"><rect x="2" y="2" width="12" height="12" rx="3.5"/><path d="M5 7.5l3 3 3-5"/></svg>Touchdown</p><p class="id">Policy record<br>$(& $e $Record.recordId)</p></header>
<div class="title $(if ($yes) { 'yes' } else { 'no' })"><svg width="22" height="22" viewBox="0 0 16 16" aria-hidden="true"><circle cx="8" cy="8" r="5.5"/><path d="$(if ($yes) { 'M5.5 8.2l1.7 1.7 3.3-3.6' } else { 'M5.5 8h5' })"/></svg><div><h1>$word</h1><p>$(& $e (& $time $(if ($p -and $p.decidedUtc) { $p.decidedUtc } else { $r.eventUtc })))</p></div></div>
<section><h2>Is the name right?</h2>$(& $table $who)</section>
<section><h2>Seen by the relay</h2><p>$(& $e $s.note)</p>$(& $table $relay)</section>
<section><h2>From Intune</h2><p>$(& $e $i.note)</p>$(& $table $intune)</section>
$shown
<section><h2>Reported by the computer</h2><p>$(& $e $r.note)</p>$(& $table $said)</section>
</body></html>
"@
}

function Save-TdPolicyRecord {
    <# Saves the data copy, then the printable page. The page is always made from the saved copy, so the two agree even if the first try stopped halfway. #>
    param([Parameter(Mandatory)]$Record)
    $path = Get-TdRecordPath $Record.recordId
    $json = $Record | ConvertTo-Json -Depth 6
    if (-not (Add-TdBlobOnce $script:RecordContainer "$path.json" $json 'application/json; charset=utf-8')) { $json = Get-TdBlobText $script:RecordContainer "$path.json" }
    [void](Add-TdBlobOnce $script:RecordContainer "$path.html" (ConvertTo-TdRecordHtml ($json | ConvertFrom-Json -DateKind String)) 'text/html; charset=utf-8')
}

function Get-TdRecordPage {
    <# The printable page for the live view, or $null. #>
    param([string]$RecordId)
    $path = Get-TdRecordPath $RecordId
    if ($path) { Get-TdBlobText $script:RecordContainer "$path.html" }
}
