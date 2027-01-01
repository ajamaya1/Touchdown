<#
  Touchdown.Domain.ps1
  An own name for the live view, like touchdown.contoso.example, with the free certificate of Azure. Loaded by Deploy-TouchdownRelay.ps1. Only used with -CustomDomain.

  The name Azure gives (touchdown-live-....azurewebsites.net) always keeps working. The relay has no own name: computers use the address in their script.
  Two DNS records are needed, and only the company can make them:
    CNAME  <name>          points at the live view. Azure needs it straight, without another name in between, also to renew the certificate
    TXT    asuid.<name>    proves that the name belongs to this subscription, so nobody else can take it over
#>
$script:DomainApi = '2023-12-01'

function Resolve-TdOwnName {
    <# The name as Azure wants it, or an error in plain words. #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Name)
    $n = $Name.Trim().TrimEnd('.').ToLowerInvariant()
    if ($n -cnotmatch '\A([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.){2,}[a-z][a-z0-9-]*[a-z0-9]\z') { throw "'$Name' cannot be the name of the live view. Use a name under a domain of your company, like touchdown.contoso.example, without https:// and without a path. Nothing was changed." }
    if ($n.Length -gt 64) { throw "'$n' is too long. The free certificate allows at most 64 characters. Nothing was changed." }
    if ($n -match '\.(azurewebsites\.net|trafficmanager\.net|cloudapp\.net|azure\.com)\z') { throw "'$n' is a name of Microsoft. Use a name under a domain of your company. Nothing was changed." }
    $n
}

function Get-TdOwnNameState {
    <# What Azure sees now: the two DNS records, and if the name and its certificate are on the live view already. Only reads. Azure looks the records up itself, so it does not matter what DNS says inside your network. #>
    param([Parameter(Mandatory)][string]$Site, [Parameter(Mandatory)][string]$Name)
    $app = Get-TdArmThing "${Site}?api-version=$script:DomainApi"; if (-not $app) { throw "There is no live view yet, so it cannot get an own name. Run this once without -CustomDomain, and then again with it. Nothing was changed." }
    $p = $app.properties; $see = (Invoke-Arm GET "$Site/analyzeCustomHostname?hostName=$Name&api-version=$script:DomainApi").Data.properties
    $host0 = [string]$p.defaultHostName; $id = [string]$p.customDomainVerificationId
    $ssl = @($p.hostNameSslStates | Where-Object { $_.name -eq $Name })[0]
    [pscustomobject]@{
        Name = $Name; Target = $host0; VerifyId = $id; Location = [string]$app.location; Plan = [string]$p.serverFarmId
        Cname = @($see.cNameRecords | Where-Object { "$_".TrimEnd('.') -eq $host0 }).Count -gt 0
        Txt = [bool]$id -and @(@($see.txtRecords) + @($see.alternateTxtRecords) | Where-Object { "$_".Trim('" ') -eq $id }).Count -gt 0
        Passed = [string]$see.customDomainVerificationTest -eq 'Passed'
        Taken = -not $ssl -and ($see.hasConflictAcrossSubscription -eq $true -or $see.hasConflictOnScaleUnit -eq $true)
        Bound = [bool]$ssl; Secure = [string]$ssl.sslState -eq 'SniEnabled' -and [bool]$ssl.thumbprint
    }
}

function Get-TdOwnNameText {
    <# The two records, ready to copy. #>
    param([Parameter(Mandatory)]$State)
    'Make these two DNS records where your company manages its domain:'
    "  CNAME   $($State.Name)   ->   $($State.Target)$(if ($State.Cname) { '   (Azure sees it)' })"
    "  TXT     asuid.$($State.Name)   ->   $($State.VerifyId)$(if ($State.Txt) { '   (Azure sees it)' })"
    '  The CNAME has to point straight at that address, without a proxy or another name in between.'
    '  Does your domain have CAA records? Then digicert.com has to be allowed: 0 issue "digicert.com".'
}

function Assert-TdOwnName {
    <# Stops when the name cannot be added yet. Nothing was changed by then. #>
    param([Parameter(Mandatory)]$State)
    if ($State.Taken) { throw "Another web app in Azure uses $($State.Name) already. Take the name off there first, or choose another one. Nothing was changed." }
    if (-not $State.Cname -or (-not $State.Txt -and -not $State.Passed -and -not $State.Bound)) { throw "The DNS records for $($State.Name) are not right yet. See above. A new record can take an hour. Then run this again. Nothing was changed." }
    if (-not $State.Txt) { Write-Warning "Azure does not show the TXT record asuid.$($State.Name). Make sure it is there. Without it, somebody else could take the name over later." }
}

function Get-TdOwnCertificate { param([Parameter(Mandatory)][string]$Site, [Parameter(Mandatory)][string]$Name) "$($Site -replace '/sites/[^/]+\z')/certificates/$(($Site -split '/')[-1])-$Name" }          # one for each name, so an old one works until the new one does

function Add-TdOwnName {
    <# Puts the name on the live view, asks Azure for the free certificate, waits for it, and uses it. Safe to run again: what is there already stays. #>
    param([Parameter(Mandatory)][string]$Site, [Parameter(Mandatory)]$State, [int]$Tries = 60, [int]$Seconds = 10)
    if ($State.Secure) { Write-Host "  $($State.Name) is there already, with its certificate."; return }
    $bind = "$Site/hostNameBindings/$($State.Name)?api-version=$script:DomainApi"; $who = ($Site -split '/')[-1]
    if (-not $State.Bound) { [void](Invoke-Arm PUT $bind @{ properties = @{ siteName = $who; hostNameType = 'Verified'; customHostNameDnsRecordType = 'CName' } }); Write-Host "  $($State.Name) is added." }
    $cert = "$(Get-TdOwnCertificate $Site $State.Name)?api-version=$script:DomainApi"
    $print = [string](Get-TdArmProperty $cert).thumbprint
    if (-not $print) {
        Write-Host '  Asking Azure for the free certificate. This can take 10 minutes.'
        [void](Invoke-Arm PUT $cert @{ location = $State.Location; properties = @{ canonicalName = $State.Name; hostNames = @($State.Name); serverFarmId = $State.Plan; domainValidationMethod = 'http-token' } })
        for ($n = 1; ; $n++) {
            $print = [string](Get-TdArmProperty $cert).thumbprint; if ($print) { break }
            if ($n -ge $Tries) { throw "Azure did not make a certificate for $($State.Name) within $([Math]::Ceiling($Tries * $Seconds / 60)) minutes. Check that the CNAME points straight at $($State.Target) and that CAA records allow digicert.com. Then run this again." }
            Start-Sleep $Seconds
        }
    }
    [void](Invoke-Arm PUT $bind @{ properties = @{ siteName = $who; hostNameType = 'Verified'; customHostNameDnsRecordType = 'CName'; sslState = 'SniEnabled'; thumbprint = $print } })
    Write-Host "  $($State.Name) has its certificate. Azure renews it by itself, as long as the CNAME stays."
}

function Remove-TdOwnName {
    <# Takes the name and its certificate off the live view. #>
    param([Parameter(Mandatory)][string]$Site, [Parameter(Mandatory)][string]$Name)
    [void](Invoke-Arm DELETE "$Site/hostNameBindings/${Name}?api-version=$script:DomainApi" -Allow 404)
    [void](Invoke-Arm DELETE "$(Get-TdOwnCertificate $Site $Name)?api-version=$script:DomainApi" -Allow 404)
    Write-Host "  $Name is taken off the live view."
    Write-Warning "Delete the two DNS records now: the CNAME $Name and the TXT asuid.$Name. A CNAME that points at nothing can be misused."
}
