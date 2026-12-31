#Requires -Version 7.4
<#
  Lets the Touchdown relay send email from ONE mailbox, and no other. No password is made or stored.
  Another mailbox takes the place of the first, so it asks before it does that.
  Add-TouchdownAlerts.ps1 runs this for you. Safe to run again. You need to be an Exchange Administrator.

  -Device    sign in with a code on your phone or another computer
  -Yes       make the mailbox without asking, if it does not exist
  -TenantId  stop if you signed in to another company

  Never give the relay Mail.Send in Entra as well. The two add up, and it could then send as anyone.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('\A[^@\s,;<>"'']+@[^@\s,;<>"'']+\z')][string]$Mailbox,
    [Parameter(Mandatory)][guid]$RelayAppId, [Parameter(Mandatory)][guid]$RelayObjectId,          # from Enterprise applications in Entra, not App registrations
    [switch]$Device, [switch]$Yes, [guid]$TenantId
)
$ErrorActionPreference = 'Stop'; $scope = 'Touchdown mailbox only'
try {
    if (-not (Get-Module ExchangeOnlineManagement -ListAvailable)) {
        if ((Read-Host "This needs Microsoft's Exchange module, for your account only. Install it now? (Y or N)") -notmatch '^\s*y') { throw 'The Exchange module is needed. Nothing was changed.' }
        Install-Module ExchangeOnlineManagement -Scope CurrentUser -Force
    }
    Import-Module ExchangeOnlineManagement; Connect-ExchangeOnline -ShowBanner:$false -Device:$Device
    if ($TenantId -and "$((Get-ConnectionInformation | Where-Object State -eq 'Connected' | Select-Object -First 1).TenantID)" -ne "$TenantId") { throw 'You signed in to another company. Nothing was changed.' }
    $domain = ($Mailbox -split '@')[1]
    if ($domain -notin @(Get-AcceptedDomain | ForEach-Object { "$($_.DomainName)" })) { throw "$domain does not belong to the company you signed in to. Nothing was changed." }

    $box = Get-Mailbox -Identity $Mailbox -ErrorAction SilentlyContinue
    # There is one rule, for one mailbox. Is it for another one now? Exchange gives back every rule when it does not know the name, so the name is checked here.
    $rule = Get-ManagementScope -Identity $scope -ErrorAction SilentlyContinue | Where-Object Name -eq $scope
    if ($rule) {
        if (-not $rule.RecipientFilter) { throw "Cannot see which mailbox '$scope' is for in Exchange. Nothing was changed." }
        $used = @(Get-Recipient -Filter $rule.RecipientFilter | Where-Object { -not $box -or "$($_.ExternalDirectoryObjectId)" -ne "$($box.ExternalDirectoryObjectId)" } | ForEach-Object { "$($_.PrimarySmtpAddress)" })
        if ($used.Count) {
            Write-Host "  Touchdown sends from $($used -join ', ') now, and it can only use one mailbox. If you change it to $Mailbox, every alert and summary from $($used -join ', ') stops until you set it up again with the new one."
            if ((Read-Host "Change it to ${Mailbox}? (Y or N)") -notmatch '^\s*y') { throw "Touchdown still sends from $($used -join ', '). Nothing was changed. Use that mailbox for this alert too." }
        }
    }
    if (-not $box) {
        if (-not $Yes -and (Read-Host "$Mailbox does not exist. Make it as a shared mailbox? It needs no license (Y or N)") -notmatch '^\s*y') { throw 'There is no mailbox to send from. Nothing was changed.' }
        [void](New-Mailbox -Shared -Name 'Touchdown alerts' -PrimarySmtpAddress $Mailbox -Alias ($Mailbox -split '@')[0])
        for ($n = 0; -not $box -and $n -lt 12; $n++) { Start-Sleep 5; $box = Get-Mailbox -Identity $Mailbox -ErrorAction SilentlyContinue }
        if (-not $box) { throw 'The mailbox was made, but Exchange does not show it yet. Run this again in a few minutes.' }
    }

    # The rule goes by the mailbox alias, so it must point at exactly this one.
    $filter = "Alias -eq '$("$($box.Alias)".Replace("'", "''"))'"; $hit = @(Get-Recipient -Filter $filter)
    if ($hit.Count -ne 1 -or "$($hit[0].ExternalDirectoryObjectId)" -ne "$($box.ExternalDirectoryObjectId)") { throw "The rule would match $($hit.Count) mailboxes instead of only this one. No permission was given." }

    if (-not (Get-ServicePrincipal -Identity "$RelayObjectId" -ErrorAction SilentlyContinue)) { [void](New-ServicePrincipal -AppId "$RelayAppId" -ObjectId "$RelayObjectId" -DisplayName 'Touchdown relay') }
    if ($rule) { Set-ManagementScope -Identity $scope -RecipientRestrictionFilter $filter }
    else { [void](New-ManagementScope -Name $scope -RecipientRestrictionFilter $filter) }
    # What Exchange itself says about one mailbox.
    $may = { param($Who) @(Test-ServicePrincipalAuthorization -Identity "$RelayObjectId" -Resource "$Who" | Where-Object RoleName -eq 'Application Mail.Send') }
    if (-not @(& $may $box.PrimarySmtpAddress).Count) { [void](New-ManagementRoleAssignment -App "$RelayObjectId" -Role 'Application Mail.Send' -CustomResourceScope $scope) }

    if (-not @(& $may $box.PrimarySmtpAddress | Where-Object { "$($_.InScope)" -eq 'True' }).Count) { throw 'Exchange does not let Touchdown send from this mailbox yet. Run this again in a few minutes.' }
    $other = Get-Mailbox -ResultSize 5 -WarningAction SilentlyContinue | Where-Object { "$($_.ExternalDirectoryObjectId)" -ne "$($box.ExternalDirectoryObjectId)" } | Select-Object -First 1
    if ($other -and @(& $may $other.PrimarySmtpAddress | Where-Object { "$($_.InScope)" -eq 'True' }).Count) { throw "Touchdown could also send from other mailboxes. In Exchange, remove its role assignment that does not have the scope '$scope'." }
    Write-Host "  Touchdown can send from $Mailbox$(if ($other) { '. Exchange says no for another mailbox, as it should' })."
} catch { Write-Host "  $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
finally { if (Get-Command Disconnect-ExchangeOnline -ErrorAction SilentlyContinue) { try { Disconnect-ExchangeOnline -Confirm:$false } catch { } } }
