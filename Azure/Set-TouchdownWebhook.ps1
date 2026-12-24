#Requires -Version 7.4
#Requires -Modules Az.Accounts
<#
  Adds, changes, tests or removes a Teams or Slack channel. No redeploy needed.
  The address is typed in hidden and stored in Key Vault. The relay picks it up within 5 minutes.

  Add:     Set-TouchdownWebhook.ps1 -VaultName touchdown-ab12 -Name it-team -Kind teams
  Failures only:  ... -Name service-desk -Kind slack -Events failed
  Test:    ... -Name it-team -Test
  List:    ... -List
  Remove:  ... -Name it-team -Remove
#>
[CmdletBinding(DefaultParameterSetName = 'Set')]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9-]{3,24}$')][string]$VaultName,
    [Parameter(Mandatory, ParameterSetName = 'Set')][Parameter(Mandatory, ParameterSetName = 'Remove')][Parameter(Mandatory, ParameterSetName = 'Test')]
    [ValidatePattern('^[a-z0-9-]{2,40}$')][string]$Name,
    [Parameter(Mandatory, ParameterSetName = 'Set')][ValidateSet('teams', 'slack')][string]$Kind,
    [Parameter(ParameterSetName = 'Set')][ValidateSet('started', 'completed', 'failed')][string[]]$Events = @('started', 'completed', 'failed'),
    [Parameter(Mandatory, ParameterSetName = 'Remove')][switch]$Remove,
    [Parameter(Mandatory, ParameterSetName = 'Test')][switch]$Test,
    [Parameter(Mandatory, ParameterSetName = 'List')][switch]$List
)
$ErrorActionPreference = 'Stop'
if (-not (Get-AzContext)) { Connect-AzAccount | Out-Null }
$tok = (Get-AzAccessToken -ResourceUrl 'https://vault.azure.net').Token
if ($tok -isnot [securestring]) { $tok = ConvertTo-SecureString $tok -AsPlainText -Force }
$uri = "https://$VaultName.vault.azure.net/secrets/touchdown-webhooks?api-version=7.4"
$auth = @{ Authentication = 'Bearer'; Token = $tok }

$status = 0
$r = Invoke-RestMethod $uri @auth -SkipHttpErrorCheck -StatusCodeVariable status
if ($status -notin 200, 404) { throw "Key Vault said no (HTTP $status). New permissions can take a few minutes to start working." }
$all = @(if ($status -eq 200) { $r.value | ConvertFrom-Json })
function Save { Invoke-RestMethod $uri -Method Put @auth -ContentType 'application/json' -Body (@{ value = (ConvertTo-Json @($all) -Compress -Depth 4) } | ConvertTo-Json) | Out-Null }

switch ($PSCmdlet.ParameterSetName) {
    'List'   { $all | Select-Object name, kind, @{ n = 'events'; e = { $_.events -join ', ' } } }
    'Remove' { $all = @($all | Where-Object name -ne $Name); Save; "Removed $Name." }
    'Test' {
        $h = $all | Where-Object name -eq $Name; if (-not $h) { throw "There is no channel called $Name." }
        Import-Module "$PSScriptRoot\..\Relay\Modules\Touchdown.Relay" -Force
        $m = [pscustomobject]@{ Title = 'Touchdown test message'; Tone = 'accent'; Facts = [ordered]@{ Channel = $Name; Gets = $h.events -join ', ' } }
        $b = if ($h.kind -eq 'slack') { ConvertTo-TdSlackBody $m } else { ConvertTo-TdTeamsBody $m }
        Invoke-WebRequest $h.url -Method Post -ContentType 'application/json; charset=utf-8' -Body ($b | ConvertTo-Json -Depth 12) | Out-Null
        "Sent. Check the channel."
    }
    'Set' {
        $secret = Read-Host "Paste the $Kind webhook address (it stays hidden)" -AsSecureString
        $url = ConvertFrom-SecureString $secret -AsPlainText
        $u = $null
        if (-not [uri]::TryCreate($url.Trim(), 'Absolute', [ref]$u) -or $u.Scheme -ne 'https') { throw 'That is not an https address.' }
        $all = @($all | Where-Object name -ne $Name) + [pscustomobject]@{ name = $Name; kind = $Kind; url = $url.Trim(); events = @($Events) }
        Save; "Saved $Name. It gets: $($Events -join ', ')."
    }
}
