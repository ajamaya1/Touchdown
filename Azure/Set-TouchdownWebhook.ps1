#Requires -Version 7.5
#Requires -Modules Az.Accounts
<#
  Adds, changes, tests or removes one alert place: a Teams or Slack channel, or email addresses. No redeploy needed.
  Add-TouchdownAlerts.ps1 is easier for Teams and email: it only asks questions.
  The link is typed in hidden and stored in Key Vault. The relay picks it up within 5 minutes.
  You can also do this on the Alerts tab of the builder page. This script changes the same list.
  A name that is used already means: replace that alert place. It says so when it did.
  You need Owner on the Touchdown resource group. Your account gets access to the alert links only while this runs.

  Add:     Set-TouchdownWebhook.ps1 -VaultName touchdown-ab12 -Name it-team -Kind teams
  Only some messages:  ... -Name service-desk -Kind slack -Types failed, overdue
  Alert people by name in Teams:  ... -Name it-team -Kind teams -Mention sam@contoso.com
  started comes during Autopilot. provisioned comes when pre-provisioning is done and nobody signed in yet, and continued when that computer is switched on again. completed comes when the person has finished or closed the window.
  For HR, no technical details:  ... -Name hr -Kind teams -Types accepted, declined -HideDetails
  A reason for declining can be private, so a channel only gets declined when you ask for it.
  Email:   ... -Name it-mail -Kind email -From touchdown@contoso.com -To servicedesk@contoso.com
           Run Set-TouchdownMailbox.ps1 first. It lets the relay send from that one mailbox.
  A summary of the day before, every morning:  ... -Name daily-it -Kind email -From touchdown@contoso.com -To servicedesk@contoso.com -Types daily
           Send-TouchdownReport.ps1 sends one right away.
  Test:    ... -Name it-team -Test          (not for email: use Add-TouchdownAlerts.ps1)
  List:    ... -List
  Remove:  ... -Name it-team -Remove
  In more than one company?  ... -TenantId <company>      stops when you sign in to another one
#>
[CmdletBinding(DefaultParameterSetName = 'Set')]
param(
    [Parameter(Mandatory)][ValidatePattern('^touchdown-[a-z0-9]+$')][string]$VaultName,
    [Parameter(Mandatory, ParameterSetName = 'Set')][Parameter(Mandatory, ParameterSetName = 'Remove')][Parameter(Mandatory, ParameterSetName = 'Test')]
    [ValidatePattern('^[a-z0-9-]{2,40}$')][string]$Name,
    [Parameter(Mandatory, ParameterSetName = 'Set')][ValidateSet('teams', 'slack', 'email')][string]$Kind,
    [Parameter(ParameterSetName = 'Set')][string]$From, [Parameter(ParameterSetName = 'Set')][string[]]$To,          # only for email
    [Parameter(ParameterSetName = 'Set')][string[]]$Mention,          # only for Teams
    [Parameter(ParameterSetName = 'Set')][Alias('Events')][ValidateSet('started', 'provisioned', 'continued', 'completed', 'overdue', 'failed', 'quiet', 'accepted', 'declined', 'daily')][string[]]$Types = @('started', 'provisioned', 'continued', 'completed', 'overdue', 'failed', 'quiet', 'accepted'),
    [Parameter(ParameterSetName = 'Set')][switch]$HideDetails,
    [Parameter(Mandatory, ParameterSetName = 'Remove')][switch]$Remove,
    [Parameter(Mandatory, ParameterSetName = 'Test')][switch]$Test,
    [Parameter(Mandatory, ParameterSetName = 'List')][switch]$List,
    [guid]$TenantId
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Touchdown.Deploy.ps1"; . "$PSScriptRoot\Touchdown.Alerts.ps1"
if ($PSCmdlet.ParameterSetName -eq 'Set') {
    if (($Kind -eq 'email') -ne [bool]($From -and $To)) { throw 'Email needs -From and -To. Teams and Slack do not use them.' }
    if ($Types -contains 'daily' -and $Kind -ne 'email') { throw 'The daily summary only goes by email.' }
    if ($Mention -and $Kind -ne 'teams') { throw 'Only Teams can use -Mention.' }
    foreach ($x in @($From) + @($To) + @($Mention) | Where-Object { $_ }) { if ($x -notmatch '\A[^@\s,;<>"]+@[^@\s,;<>"]+\.[^@\s,;<>"]+\z') { throw "That is not an email address: $x" } }
}
[void](Connect-TdAzure "$TenantId")
$storage = 'touchdownrec' + $VaultName.Substring(10)          # both names end the same way. See azuredeploy.json

Start-TdRight -Suffix $VaultName.Substring(10)
try {
if ($PSCmdlet.ParameterSetName -eq 'Remove') { Remove-TdAlert $VaultName $storage $Name; "Removed $Name."; Write-Host 'Was it a Teams or Slack channel? Then also delete the webhook there, because the old link keeps working.'; return }
if ($PSCmdlet.ParameterSetName -ne 'Set') {
    $all = @(Get-TdAlert $VaultName $storage)
    if ($List) { return $all | Select-Object name, kind, @{ n = 'gets'; e = { (Get-TdOldType $_) -join ', ' } }, @{ n = 'technical details'; e = { if ($_.details -eq $false) { 'no' } else { 'yes' } } } }
    $h = Find-TdAlert $all $Name; if (-not $h) { throw "There is no alert place called $Name." }
    if ($h.kind -eq 'email') { throw 'Only the relay can send email. Run Add-TouchdownAlerts.ps1 and pick the test.' }
    Import-Module "$PSScriptRoot\..\Relay\Modules\Touchdown.Relay" -Force
    $m = [pscustomobject]@{ Title = 'Touchdown test message'; Tone = 'accent'; Groups = @([pscustomobject]@{ Title = 'Details'; Rows = [ordered]@{ Channel = $h.name; Gets = (Get-TdOldType $h) -join ', ' } }) }
    $b = if ($h.kind -eq 'slack') { ConvertTo-TdSlackBody $m } else { ConvertTo-TdTeamsBody $m @($h.mention) }
    $link = Get-TdAlertLink $VaultName $h
    # The real error can hold the link, so it is not shown.
    try { $code = [int](Invoke-WebRequest $link -Method Post -ContentType 'application/json; charset=utf-8' -Body ($b | ConvertTo-Json -Depth 20) -MaximumRedirection 0).StatusCode } catch { $code = 0; try { $code = [int]$_.Exception.Response.StatusCode } catch { } }
    if ($code -lt 200 -or $code -ge 300) { throw "The test could not be sent ($(if ($code) { "HTTP $code" } else { 'no answer' }))." }
    return 'Sent. Check the channel.'
}
$entry = [ordered]@{ name = $Name; kind = $Kind; types = @($Types); details = -not $HideDetails }
if ($Kind -eq 'email') { $entry.from = $From; $entry.to = @($To) }
else {
    $entry.url = (ConvertFrom-SecureString (Read-Host "Paste the $Kind link here (it stays hidden)" -AsSecureString) -AsPlainText).Trim()
    if ($Mention) { $entry.mention = @($Mention) }
}
$was = Find-TdAlert @(Get-TdAlert $VaultName $storage) $Name
[void](Save-TdAlert $VaultName $storage $entry)
if ($was) { "This took the place of the $($was.kind) alert place called $($was.name) that was there. It got: $(@(Get-TdOldType $was) -join ', ')." }
"Saved $Name.$(if ($Kind -eq 'email') { " From $From to $($To -join ', ')." }) It gets: $($Types -join ', ')$(if ($HideDetails) { ', without technical details' })."
} finally { Stop-TdRight }
