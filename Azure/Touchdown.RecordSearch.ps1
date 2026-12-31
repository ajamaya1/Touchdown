<#
  Touchdown.RecordSearch.ps1
  The parts of Get-TouchdownRecord.ps1 that decide something, so they can be tested without Azure. Loaded by that script. It only reads.
#>
function Get-TdSearchLogin {
    <# The sign-in for storage. Asked for each time, because a long search can outlive one. Az keeps it, so this is quick. #>
    $t = (Get-AzAccessToken -ResourceUrl 'https://storage.azure.com/').Token
    if ($t -isnot [securestring]) { $t = ConvertTo-SecureString $t -AsPlainText -Force }
    @{ Authentication = 'Bearer'; Token = $t }
}

function Read-TdRecordStore {
    <# One GET from the policy-records container. $null when the file is not there. Every other problem is said in plain words. #>
    param([Parameter(Mandatory)][string]$StorageName, [Parameter(Mandatory)][string]$What)
    $login = Get-TdSearchLogin
    try { $r = Invoke-WebRequest -Method Get -Uri "https://$StorageName.blob.core.windows.net/policy-records$What" @login -Headers @{ 'x-ms-version' = '2020-12-06' } -SkipHttpErrorCheck -TimeoutSec 60 }
    catch { throw "Could not reach the storage account '$StorageName'. Check the name (it is behind Records at the end of Deploy-TouchdownRelay.ps1) and your network. $($_.Exception.Message)" }
    if ($r.StatusCode -eq 200) { return , $r.RawContentStream.ToArray() }
    $code = [string]@($r.Headers['x-ms-error-code'])[0]
    if ($r.StatusCode -eq 404 -and $code -ne 'ContainerNotFound') { return $null }
    if ($code -eq 'ContainerNotFound') { throw "The storage account '$StorageName' has no policy records. You need the records account, touchdownrec followed by 8 letters and numbers." }
    if ($code -eq 'AuthorizationFailure') { throw "The network rules of '$StorageName' do not let this computer in. Try from an allowed network, or ask an Azure administrator." }
    if ($r.StatusCode -eq 403) { throw "Your account is not allowed to read the policy records. It needs the role ""Storage Blob Data Reader"" on the container policy-records in '$StorageName'. Being Owner is not enough. An Azure administrator can give it to you, and it can take 10 minutes to work." }
    if ($r.StatusCode -eq 401) { throw 'Azure did not accept your sign-in for this storage account. It can belong to another company. Run Connect-AzAccount -Tenant <tenant ID> and try again.' }
    throw "Azure said no (HTTP $($r.StatusCode) $code)."
}

function ConvertTo-TdRecordPath {
    <# TD-202612-... as /2026/12/TD-202612-..., or an error in plain words. Nothing else ever becomes part of an address. #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$RecordId)
    $id = $RecordId.Trim().ToUpperInvariant()
    if ($id -cnotmatch '\ATD-([0-9]{4})([0-9]{2})-[0-9A-F]{20}\z') { throw "'$RecordId' is not a record number. It looks like TD-202612-0123456789ABCDEF0123." }
    "/$($Matches[1])/$($Matches[2])/$id"
}

function ConvertTo-TdSearchDay {
    <# The start of a day on this computer's clock, in UTC, or $null when nothing was given. #>
    param([string]$Text, [string]$Name, [int]$AddDays)
    if (-not $Text) { return $null }
    $d = [DateTime]::MinValue
    if (-not [DateTime]::TryParseExact($Text.Trim(), 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$d)) { throw "'$Text' is not a day for -$Name. Write it like 2026-12-27." }
    [DateTime]::SpecifyKind($d.AddDays($AddDays), 'Local').ToUniversalTime()
}

function Get-TdRecordList {
    <# Every record that arrived in this time, by the storage account's own clock. Azure gives up to 5000 files at a time, so this asks until there are no more. #>
    param([Parameter(Mandatory)][string]$StorageName, $FromUtc, $ToUtc)
    $next = ''
    do {
        $bytes = Read-TdRecordStore $StorageName ('?restype=container&comp=list' + $(if ($next) { "&marker=$([uri]::EscapeDataString($next))" }))
        if ($null -eq $bytes) { throw "The list of records in '$StorageName' could not be read." }
        $x = [xml][Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF)
        foreach ($b in $x.SelectNodes('/EnumerationResults/Blobs/Blob')) {
            $file = $b.SelectSingleNode('Name').InnerText
            if ($file -cnotmatch '\A[0-9]{4}/[0-9]{2}/(TD-[0-9]{6}-[0-9A-F]{20})\.json\z') { continue }          # not the printable pages, and not the copies of policy documents
            $id = $Matches[1]; $at = [DateTimeOffset]::Parse($b.SelectSingleNode('Properties/Last-Modified').InnerText, [Globalization.CultureInfo]::InvariantCulture).UtcDateTime
            if (($FromUtc -and $at -lt $FromUtc) -or ($ToUtc -and $at -ge $ToUtc)) { continue }
            [pscustomobject]@{ RecordId = $id; ReceivedUtc = $at }
        }
        $more = $x.SelectSingleNode('/EnumerationResults/NextMarker'); $next = if ($more) { $more.InnerText } else { '' }
    } while ($next)
}

function Test-TdRecordMatch {
    <# Part of the text is enough, and capitals do not matter. It is looked for as typed, so * and ? are ordinary signs. #>
    param([Parameter(Mandatory)]$Record, [string]$Person, [string]$ComputerName, [string]$Serial)
    $r = $Record.reportedByComputer; $i = $Record.fromIntune
    $has = { param($Want, $Values) foreach ($v in $Values) { if ($v -and ([string]$v).Contains($Want.Trim(), [StringComparison]::OrdinalIgnoreCase)) { return $true } }; $false }
    if ($Person -and -not (& $has $Person @($r.user, $r.email, $i.primaryUser))) { return $false }
    if ($ComputerName -and -not (& $has $ComputerName @($i.deviceName, $r.deviceName))) { return $false }
    if ($Serial -and -not (& $has $Serial @($i.serial, $r.serial))) { return $false }
    $true
}

function ConvertTo-TdRecordRow {
    <# One line of the list. Name and serial number from Intune win over what the computer said. #>
    param([Parameter(Mandatory)]$Record)
    $r = $Record.reportedByComputer; $i = $Record.fromIntune; $p = $r.policy; $when = if ($p -and $p.decidedUtc) { $p.decidedUtc } else { $r.eventUtc }; $at = [DateTimeOffset]::MinValue
    [pscustomobject][ordered]@{
        Answered = $(if ([DateTimeOffset]::TryParse([string]$when, [Globalization.CultureInfo]::InvariantCulture, 'AssumeUniversal', [ref]$at)) { $at.LocalDateTime.ToString('yyyy-MM-dd HH:mm') } else { '' })
        Answer = $Record.decision; Person = $r.user; Computer = $(if ($i.deviceName) { $i.deviceName } else { $r.deviceName }); Serial = $(if ($i.serial) { $i.serial } else { $r.serial })
        Policy = [string]$(if ($p) { $p.name }); NameCheck = $Record.userCheck.result; Record = $Record.recordId
    }
}

function Find-TdRecord {
    <# The records that fit everything that was asked. By number it opens only those. Anything else opens each record that arrived in that time. #>
    param([Parameter(Mandatory)][string]$StorageName, [string[]]$RecordId, [string]$Person, [string]$ComputerName, [string]$Serial, $FromUtc, $ToUtc)
    $files = @(if ($RecordId) { foreach ($id in $RecordId) { [pscustomobject]@{ Path = (ConvertTo-TdRecordPath $id); Asked = $true } } }
        else { Get-TdRecordList $StorageName $FromUtc $ToUtc | Sort-Object ReceivedUtc | ForEach-Object { [pscustomobject]@{ Path = (ConvertTo-TdRecordPath $_.RecordId); Asked = $false } } })
    $n = 0
    foreach ($f in $files) {
        $n++; if ($files.Count -gt 20) { Write-Progress -Activity 'Reading policy records' -Status "$n of $($files.Count)" -PercentComplete (100 * $n / $files.Count) }
        $bytes = Read-TdRecordStore $StorageName "$($f.Path).json"; $name = ($f.Path -split '/')[-1]
        if ($null -eq $bytes) { Write-Warning "There is no record $name."; continue }
        try { $j = [Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF) | ConvertFrom-Json -DateKind String; if (-not $j.reportedByComputer) { throw 'not a record' }; $hit = Test-TdRecordMatch $j $Person $ComputerName $Serial }
        catch { Write-Warning "Record $name could not be read, so it was skipped. Look at it in the Azure portal."; continue }
        if ($hit) { ConvertTo-TdRecordRow $j }
    }
    if ($files.Count -gt 20) { Write-Progress -Activity 'Reading policy records' -Completed }
}

function Save-TdRecordFile {
    <# Downloads the page to print and the data, exactly as they are kept. Never writes over a different file. Gives back what is in the folder now. #>
    param([Parameter(Mandatory)][string]$StorageName, [Parameter(Mandatory)][string]$RecordId, [Parameter(Mandatory)][string]$Folder)
    $path = ConvertTo-TdRecordPath $RecordId; $name = ($path -split '/')[-1]
    foreach ($end in 'html', 'json') {
        $bytes = Read-TdRecordStore $StorageName "$path.$end"; $to = Join-Path $Folder "$name.$end"
        if ($null -eq $bytes) { Write-Warning "$name.$end is not in the storage account."; continue }
        if (Test-Path -LiteralPath $to) {
            if ([Convert]::ToBase64String([IO.File]::ReadAllBytes($to)) -cne [Convert]::ToBase64String($bytes)) { Write-Warning "$to is already there and is different, so it was left alone. Use an empty folder."; continue }
        }
        else { [IO.File]::WriteAllBytes($to, $bytes) }
        $to
    }
}
