#Requires -Version 7.4
<#
  Lets the Touchdown relay send email from ONE mailbox, and no other. For the person who manages Exchange Online.

      .\Set-TouchdownMailbox.ps1 -Mailbox touchdown@contoso.example -RelayAppId <id> -RelayObjectId <id> -TenantId <id>
      .\Set-TouchdownMailbox.ps1 -Remove -RelayObjectId <id> -TenantId <id>

  The Configurator shows the first line with your own values: Alerts, Add an email, Allow Touchdown to send. Add-TouchdownAlerts.ps1 also runs this for you.
  It signs you in, shows what it would change, and changes nothing until you type Y. Safe to run again. This one file is all you need.
  You need to be an Exchange Administrator. No password or secret is made, asked for or stored: the relay has its own identity in Azure.

  What it makes in Exchange: a pointer to the relay, a rule for exactly one mailbox ("Touchdown mailbox only"), and the role Application Mail.Send with that rule.
  Then it asks Exchange itself: may the relay send from this mailbox, and is another one refused?

  -Remove        takes all three away again. The mailbox and the emails in it stay
  -OtherMailbox  the mailbox that has to be refused. Left out: any other one
  -Yes           do not ask, except when Touchdown already sends from another mailbox
  -TenantId      stop if you signed in to another company

  Never give the relay Mail.Send in Entra as well. The two add up, and it could then send as anyone. Exchange cannot see that one.
#>
[CmdletBinding(DefaultParameterSetName = 'Allow')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Allow')][ValidatePattern('\A[^@\s,;<>"'']+@[^@\s,;<>"'']+\z')][string]$Mailbox,
    [Parameter(Mandatory, ParameterSetName = 'Allow')][guid]$RelayAppId, [Parameter(Mandatory)][guid]$RelayObjectId,          # from Enterprise applications in Entra, not App registrations
    [Parameter(ParameterSetName = 'Allow')][string]$OtherMailbox, [Parameter(Mandatory, ParameterSetName = 'Remove')][switch]$Remove,
    [switch]$Yes, [guid]$TenantId
)
$ErrorActionPreference = 'Stop'; $scope = 'Touchdown mailbox only'; $role = 'Application Mail.Send'
function Confirm-TdPlan {
    <# Shows what would change and waits for a yes. #>
    param([string[]]$Plan, [bool]$Sure)
    Write-Host "`nThis would change in Exchange:" -ForegroundColor Cyan; foreach ($p in $Plan) { Write-Host "  - $p" }
    if (-not $Yes -and -not $Sure -and (Read-Host 'Go ahead? (Y or N)') -notmatch '^\s*y') { throw 'Nothing was changed.' }
}
try {
    if (-not (Get-Module ExchangeOnlineManagement -ListAvailable)) {
        if ((Read-Host "This needs Microsoft's Exchange module, for your account only. Install it now? (Y or N)") -notmatch '^\s*y') { throw 'The Exchange module is needed. Nothing was changed.' }
        Install-Module ExchangeOnlineManagement -Scope CurrentUser -Force
    }
    Import-Module ExchangeOnlineManagement; Connect-ExchangeOnline -ShowBanner:$false
    $me = Get-ConnectionInformation | Where-Object State -eq 'Connected' | Select-Object -First 1
    if ($TenantId -and "$($me.TenantID)" -ne "$TenantId") { throw 'You signed in to another company. Nothing was changed.' }
    Write-Host "  Signed in to Exchange Online$(if ($me.UserPrincipalName) { " as $($me.UserPrincipalName)" })."
    # What is there now. Exchange gives back every rule when it does not know the name, so the name is checked here.
    $rule = Get-ManagementScope -Identity $scope -ErrorAction SilentlyContinue | Where-Object Name -eq $scope
    $app = Get-ServicePrincipal -Identity "$RelayObjectId" -ErrorAction SilentlyContinue

    if ($Remove) {
        $all = @(Get-ManagementRoleAssignment -ErrorAction SilentlyContinue | Where-Object { "$RelayObjectId" -in "$($_.RoleAssigneeName)", "$($_.RoleAssignee)", "$($_.App)" })
        $mine = @($all | Where-Object { "$($_.Role)" -eq $role }); $plan = @(
            foreach ($a in $mine) { "Take away the role $role ($($a.Name))" }
            if ($rule) { "Delete the rule '$scope'" }
            if ($app -and $all.Count -eq $mine.Count) { 'Delete the pointer to the Touchdown relay' })
        if (-not $plan.Count) { Write-Host '  There is nothing from Touchdown in Exchange. Nothing was changed.'; return }
        Confirm-TdPlan ($plan + 'Email from Touchdown stops. This can take up to 2 hours. The mailbox and the emails in it stay')
        foreach ($a in $mine) { Remove-ManagementRoleAssignment -Identity $a.Name -Confirm:$false }
        if ($rule) { Remove-ManagementScope -Identity $scope -Confirm:$false }
        if ($app -and $all.Count -eq $mine.Count) { Remove-ServicePrincipal -Identity "$RelayObjectId" -Confirm:$false }
        elseif ($app) { Write-Host '  The pointer to the relay stays, because somebody gave it other roles too.' }
        if (@(Get-ManagementRoleAssignment -ErrorAction SilentlyContinue | Where-Object { "$RelayObjectId" -in "$($_.RoleAssigneeName)", "$($_.RoleAssignee)", "$($_.App)" -and "$($_.Role)" -eq $role }).Count) { throw 'Exchange still shows the role. Run this again in a few minutes.' }
        Write-Host '  Removed. Also remove the email places in the Configurator, so the relay does not keep trying.'; return
    }

    $domain = ($Mailbox -split '@')[1]
    if ($domain -notin @(Get-AcceptedDomain | ForEach-Object { "$($_.DomainName)" })) { throw "$domain does not belong to the company you signed in to. Nothing was changed." }
    $box = Get-Mailbox -Identity $Mailbox -ErrorAction SilentlyContinue; $moved = $fits = $false
    # There is one rule, for one mailbox. Is it for another one now?
    if ($rule) {
        if (-not $rule.RecipientFilter) { throw "Cannot see which mailbox '$scope' is for in Exchange. Nothing was changed." }
        $in = @(Get-Recipient -Filter $rule.RecipientFilter); $used = @($in | Where-Object { -not $box -or "$($_.ExternalDirectoryObjectId)" -ne "$($box.ExternalDirectoryObjectId)" } | ForEach-Object { "$($_.PrimarySmtpAddress)" }); $fits = $in.Count -eq 1 -and -not $used.Count
        if ($used.Count) {
            Write-Host "  Touchdown sends from $($used -join ', ') now, and it can only use one mailbox. If you change it to $Mailbox, every alert and summary from $($used -join ', ') stops until you set it up again with the new one."
            if ((Read-Host "Change it to ${Mailbox}? (Y or N)") -notmatch '^\s*y') { throw "Touchdown still sends from $($used -join ', '). Nothing was changed. Use that mailbox for this alert too." }
            $moved = $true
        }
    }
    # What Exchange itself says about one mailbox. Any role that can send counts, not only ours.
    $may = { param($Who) if (Get-ServicePrincipal -Identity "$RelayObjectId" -ErrorAction SilentlyContinue) { @(Test-ServicePrincipalAuthorization -Identity "$RelayObjectId" -Resource "$Who" | Where-Object { "$($_.RoleName)" -match '\AApplication (Mail\.Send|Mail Full Access|Exchange Full Access)\z' }) } }
    $has = [bool]@(if ($app -and $box) { & $may $box.PrimarySmtpAddress | Where-Object RoleName -eq $role }).Count
    $plan = @(
        if (-not $box) { "Make the shared mailbox $Mailbox. It needs no license" }
        if (-not $app) { "Add a pointer to the Touchdown relay ($RelayAppId)" }
        if (-not $rule) { "Make the rule '$scope', for $Mailbox and nothing else" } elseif (-not $fits) { "Point the rule '$scope' at $Mailbox" }
        if (-not $has) { "Give the relay the role $role, only inside that rule" })
    if ($plan.Count) { Confirm-TdPlan $plan -Sure $moved } else { Write-Host '  Everything is there already. Checking it.' }          # a move was asked about already

    if (-not $box) {
        [void](New-Mailbox -Shared -Name 'Touchdown alerts' -PrimarySmtpAddress $Mailbox -Alias ($Mailbox -split '@')[0])
        for ($n = 0; -not $box -and $n -lt 12; $n++) { Start-Sleep 5; $box = Get-Mailbox -Identity $Mailbox -ErrorAction SilentlyContinue }
        if (-not $box) { throw 'The mailbox was made, but Exchange does not show it yet. Run this again in a few minutes.' }
    }
    # The rule goes by the mailbox alias, so it must point at exactly this one.
    $only = "Alias -eq '$("$($box.Alias)".Replace("'", "''"))'"; $hit = @(Get-Recipient -Filter $only)
    if ($hit.Count -ne 1 -or "$($hit[0].ExternalDirectoryObjectId)" -ne "$($box.ExternalDirectoryObjectId)") { throw "The rule would match $($hit.Count) mailboxes instead of only this one. No permission was given." }
    if (-not $app) { [void](New-ServicePrincipal -AppId "$RelayAppId" -ObjectId "$RelayObjectId" -DisplayName 'Touchdown relay') }
    if (-not $rule) { [void](New-ManagementScope -Name $scope -RecipientRestrictionFilter $only) } elseif (-not $fits) { Set-ManagementScope -Identity $scope -RecipientRestrictionFilter $only }
    if (-not @(& $may $box.PrimarySmtpAddress | Where-Object RoleName -eq $role).Count) { [void](New-ManagementRoleAssignment -App "$RelayObjectId" -Role $role -CustomResourceScope $scope) }

    # Two questions to Exchange: yes for this mailbox, and no for another one.
    if (-not @(& $may $box.PrimarySmtpAddress | Where-Object { "$($_.InScope)" -eq 'True' }).Count) { throw 'Exchange does not let Touchdown send from this mailbox yet. Run this again in a few minutes.' }
    Write-Host "  Allowed: Touchdown can send from $Mailbox."
    $other = if ($OtherMailbox) { Get-Mailbox -Identity $OtherMailbox -ErrorAction SilentlyContinue } else { Get-Mailbox -ResultSize 5 -WarningAction SilentlyContinue | Where-Object { "$($_.ExternalDirectoryObjectId)" -ne "$($box.ExternalDirectoryObjectId)" } | Select-Object -First 1 }
    if (-not $other -or "$($other.ExternalDirectoryObjectId)" -eq "$($box.ExternalDirectoryObjectId)") { throw "There is no other mailbox to check with, so nobody can say yet that the others are refused. Run this again with -OtherMailbox and the address of one." }
    if (@(& $may $other.PrimarySmtpAddress | Where-Object { "$($_.InScope)" -eq 'True' }).Count) { throw "Touchdown could also send from other mailboxes. In Exchange, remove its role assignment that does not have the scope '$scope'." }
    Write-Host "  Refused: $($other.PrimarySmtpAddress), as it should be for every other mailbox."
    if ($plan.Count) { Write-Host '  Exchange can take up to 2 hours before the first email works. Then send a test from the Configurator.' }
} catch { Write-Host "  $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
finally { if (Get-Command Disconnect-ExchangeOnline -ErrorAction SilentlyContinue) { try { Disconnect-ExchangeOnline -Confirm:$false } catch { } } }
