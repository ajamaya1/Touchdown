#Requires -Version 7.5
#Requires -Modules Az.Accounts
<#
  Adds, changes, tests or removes a Teams or Slack channel, or an email. No redeploy needed.
  Add-TouchdownAlerts.ps1 is easier for Teams and email: it only asks questions.
  The address is typed in hidden and stored in Key Vault. The relay picks it up within 5 minutes.

  Add:     Set-TouchdownWebhook.ps1 -VaultName touchdown-ab12 -Name it-team -Kind teams
  Only some messages:  ... -Name service-desk -Kind slack -Types failed, overdue
  Alert people by name in Teams:  ... -Name it-team -Kind teams -Mention sam@contoso.com
  started comes during Autopilot. completed comes when the person has finished or closed the window.
  For HR, no technical details:  ... -Name hr -Kind teams -Types accepted, declined -HideDetails
  A reason for declining can be private, so a channel only gets declined when you ask for it.
  Email:   ... -Name it-mail -Kind email -From touchdown@contoso.com -To servicedesk@contoso.com
           Run Set-TouchdownMailbox.ps1 first. It lets the relay send from that one mailbox.
  A summary of the day before, every morning:  ... -Name daily-it -Kind email -From touchdown@contoso.com -To servicedesk@contoso.com -Types daily
           Send-TouchdownReport.ps1 sends one right away.
  Test:    ... -Name it-team -Test          (not for email: use Add-TouchdownAlerts.ps1)
  List:    ... -List
  Remove:  ... -Name it-team -Remove
#>
[CmdletBinding(DefaultParameterSetName = 'Set')]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9-]{3,24}$')][string]$VaultName,
    [Parameter(Mandatory, ParameterSetName = 'Set')][Parameter(Mandatory, ParameterSetName = 'Remove')][Parameter(Mandatory, ParameterSetName = 'Test')]
    [ValidatePattern('^[a-z0-9-]{2,40}$')][string]$Name,
    [Parameter(Mandatory, ParameterSetName = 'Set')][ValidateSet('teams', 'slack', 'email')][string]$Kind,
    [Parameter(ParameterSetName = 'Set')][string]$From, [Parameter(ParameterSetName = 'Set')][string[]]$To,          # only for email
    [Parameter(ParameterSetName = 'Set')][string[]]$Mention,          # only for Teams
    [Parameter(ParameterSetName = 'Set')][Alias('Events')][ValidateSet('started', 'completed', 'overdue', 'failed', 'accepted', 'declined', 'daily')][string[]]$Types = @('started', 'completed', 'overdue', 'failed', 'accepted'),
    [Parameter(ParameterSetName = 'Set')][switch]$HideDetails,
    [Parameter(Mandatory, ParameterSetName = 'Remove')][switch]$Remove,
    [Parameter(Mandatory, ParameterSetName = 'Test')][switch]$Test,
    [Parameter(Mandatory, ParameterSetName = 'List')][switch]$List
)
$ErrorActionPreference = 'Stop'
if ($PSCmdlet.ParameterSetName -eq 'Set') {
    if (($Kind -eq 'email') -ne [bool]($From -and $To)) { throw 'Email needs -From and -To. Teams and Slack do not use them.' }
    if ($Types -contains 'daily' -and $Kind -ne 'email') { throw 'The daily summary only goes by email.' }
    if ($Mention -and $Kind -ne 'teams') { throw 'Only Teams can use -Mention.' }
    foreach ($x in @($From) + @($To) + @($Mention) | Where-Object { $_ }) { if ($x -notmatch '\A[^@\s,;<>"]+@[^@\s,;<>"]+\.[^@\s,;<>"]+\z') { throw "That is not an email address: $x" } }
}
if (-not (Get-AzContext)) { Connect-AzAccount | Out-Null }
$tok = (Get-AzAccessToken -ResourceUrl 'https://vault.azure.net').Token
if ($tok -isnot [securestring]) { $tok = ConvertTo-SecureString $tok -AsPlainText -Force }
$uri = "https://$VaultName.vault.azure.net/secrets/touchdown-webhooks?api-version=7.4"
$auth = @{ Authentication = 'Bearer'; Token = $tok }

$status = 0
$r = Invoke-RestMethod $uri @auth -SkipHttpErrorCheck -StatusCodeVariable status
if ($status -notin 200, 404) { throw "Key Vault said no (HTTP $status). New permissions can take a few minutes to start working." }
$all = @(if ($status -eq 200) { $r.value | ConvertFrom-Json })
# Entries from before the six choices only have "events". There, completed also means accepted, and failed also means overdue.
function Get-HookType($h) { if ($h.PSObject.Properties['types']) { $h.types } else { foreach ($e in $h.events) { $e; if ($e -eq 'completed') { 'accepted' } elseif ($e -eq 'failed') { 'overdue' } } } }
function Save { Invoke-RestMethod $uri -Method Put @auth -ContentType 'application/json' -Body (@{ value = (ConvertTo-Json @($all) -Compress -Depth 4) } | ConvertTo-Json) | Out-Null }

switch ($PSCmdlet.ParameterSetName) {
    'List'   { $all | Select-Object name, kind, @{ n = 'gets'; e = { (Get-HookType $_) -join ', ' } }, @{ n = 'technical details'; e = { if ($_.details -eq $false) { 'no' } else { 'yes' } } } }
    'Remove' { $all = @($all | Where-Object name -ne $Name); Save; "Removed $Name." }
    'Test' {
        $h = $all | Where-Object name -eq $Name; if (-not $h) { throw "There is no channel called $Name." }
        if ($h.kind -eq 'email') { throw 'Only the relay can send email. Run Add-TouchdownAlerts.ps1 and pick the test.' }
        Import-Module "$PSScriptRoot\..\Relay\Modules\Touchdown.Relay" -Force
        $m = [pscustomobject]@{ Title = 'Touchdown test message'; Tone = 'accent'; Groups = @([pscustomobject]@{ Title = 'Details'; Rows = [ordered]@{ Channel = $Name; Gets = (Get-HookType $h) -join ', ' } }) }
        $b = if ($h.kind -eq 'slack') { ConvertTo-TdSlackBody $m } else { ConvertTo-TdTeamsBody $m @($h.mention) }
        Invoke-WebRequest $h.url -Method Post -ContentType 'application/json; charset=utf-8' -Body ($b | ConvertTo-Json -Depth 20) | Out-Null
        "Sent. Check the channel."
    }
    'Set' {
        if ($Kind -eq 'email') {
            $all = @($all | Where-Object name -ne $Name) + [pscustomobject]@{ name = $Name; kind = 'email'; from = $From; to = @($To); types = @($Types); details = -not $HideDetails }
            Save; "Saved $Name. From $From to $($To -join ', '). It gets: $($Types -join ', ')$(if ($HideDetails) { ', without technical details' })."; break
        }
        $secret = Read-Host "Paste the $Kind webhook address (it stays hidden)" -AsSecureString
        $url = ConvertFrom-SecureString $secret -AsPlainText
        $u = $null
        if (-not [uri]::TryCreate($url.Trim(), 'Absolute', [ref]$u) -or $u.Scheme -ne 'https') { throw 'That is not an https address.' }
        $all = @($all | Where-Object name -ne $Name) + [pscustomobject]@{ name = $Name; kind = $Kind; url = $url.Trim(); types = @($Types); details = -not $HideDetails }
        if ($Mention) { $all[-1] | Add-Member mention @($Mention) }
        Save; "Saved $Name. It gets: $($Types -join ', ')$(if ($HideDetails) { ', without technical details' })."
    }
}
