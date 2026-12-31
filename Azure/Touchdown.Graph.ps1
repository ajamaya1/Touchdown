<#
  Touchdown.Graph.ps1
  Every call to Entra (Microsoft Graph) from the scripts in this folder goes through here, with the Azure sign-in.
  So there is one sign-in, and no Graph module to install.
#>
$script:GraphAt = 'https://graph.microsoft.com/v1.0'

function Get-TdLogin { param([Parameter(Mandatory)][string]$For) $t = (Get-AzAccessToken -ResourceUrl $For).Token; if ($t -is [securestring]) { $t } else { ConvertTo-SecureString $t -AsPlainText -Force } }

function Invoke-TdGraph {
    <# One call to Entra. Gives back the answer, with every page of a list in "value". Path starts with a slash, like /me.
       Allow: codes that are fine, and then nothing comes back. Need: the role to name when Entra does not allow it. Beta: for the few things that only the beta of Graph has. #>
    param([Parameter(Mandatory)][string]$Method, [Parameter(Mandatory)][string]$Path, $Body, [int[]]$Allow = @(), [string]$Need = 'Global Administrator', [switch]$Beta)
    try { $key = Get-TdLogin 'https://graph.microsoft.com' } catch { throw "The Azure sign-in did not work for Entra. Run Disconnect-AzAccount, then run this again. $($_.Exception.Message)" }
    $a = @{ Method = $Method; Authentication = 'Bearer'; Token = $key; SkipHttpErrorCheck = $true; TimeoutSec = 60 }
    if ($null -ne $Body) { $a.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 20 -Compress)); $a.ContentType = 'application/json; charset=utf-8' }
    $uri = "$(if ($Beta) { $script:GraphAt -replace '/v1\.0\z', '/beta' } else { $script:GraphAt })$Path"; $first = $null; $many = $false; $all = [Collections.Generic.List[object]]::new()
    while ($uri) {
        for ($n = 1; ; $n++) {
            $r = Invoke-WebRequest @a -Uri $uri; $code = [int]$r.StatusCode
            # Too busy: nothing was done, so asking again is safe. The other two only for reading.
            if ($n -ge 5 -or -not ($code -eq 429 -or ($code -in 503, 504 -and $Method -eq 'GET'))) { break }
            Start-Sleep 5
        }
        $text = if ($r.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($r.Content) } else { [string]$r.Content }
        $data = $(if ($text) { try { $text | ConvertFrom-Json -Depth 40 } catch { } })
        if ($code -in $Allow) { return }
        if ($code -ge 400) { throw (Get-TdGraphProblem $code ([string]$data.error.message) $Need) }
        if (-not $first) { $first = $data }
        $uri = $null; $next = if ($Method -eq 'GET') { [string]$data.'@odata.nextLink' } else { '' }
        if ($next) { $many = $true }
        if ($many) { foreach ($x in $data.value) { $all.Add($x) } }
        if ($next.StartsWith('https://graph.microsoft.com/', [StringComparison]::Ordinal)) { $uri = $next }          # the sign-in goes nowhere else
    }
    if ($many) { $first.value = $all.ToArray() }
    $first
}

function Get-TdGraphProblem {
    <# Why Entra said no, and what to do about it. #>
    param([int]$Code, [string]$Said, [string]$Need)
    $end = if ($Said) { " Entra says: $Said" } else { '' }
    if ($Code -eq 401) { return "Entra did not take the sign-in (HTTP 401). Run Disconnect-AzAccount, then run this again.$end" }
    if ($Code -eq 403) { return "Your account is not allowed to do this in Entra (HTTP 403). You need the role $Need. If your company uses PIM, switch the role on first. Then run Disconnect-AzAccount and run this again, because a role only counts after a new sign-in.$end" }
    "Entra said no (HTTP $Code).$end"
}

function Assert-TdEntraRole {
    <# Stops when the person clearly does not have the roles for a first run. When Entra does not say which roles there are, it goes on. #>
    $names = @{ '62e90394-69f5-4237-9190-012177145e10' = 'global'; 'e8611ab8-c189-46e8-94e1-60213ab1f814' = 'roles'; '158c047a-c907-4556-b7ef-446551a6b5f7' = 'apps'; '9b895d92-2cd3-44c7-9d02-a6ac2d5ea5c3' = 'apps' }
    try { $mine = @((Invoke-TdGraph GET '/me/transitiveMemberOf?$select=displayName,roleTemplateId&$top=999').value | Where-Object roleTemplateId) } catch { return }
    $has = @($mine | ForEach-Object { $names["$($_.roleTemplateId)"] } | Where-Object { $_ })
    if ('global' -in $has -or ('roles' -in $has -and 'apps' -in $has)) { return }
    $miss = @(if ('roles' -notin $has) { 'Privileged Role Administrator' }; if ('apps' -notin $has) { 'Cloud Application Administrator' })
    throw "Entra: you still need $($miss -join ' and '). Global Administrator has both. Active now: $(if ($mine.Count) { $mine.displayName -join ', ' } else { 'no role' }). If your company uses PIM, switch the roles on first, run Disconnect-AzAccount, then run this again. Nothing was changed."
}
