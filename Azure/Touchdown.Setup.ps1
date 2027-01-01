<#
  Touchdown.Setup.ps1
  The conversation of Setup, and everything it decides. Started by Start-TouchdownSetup.ps1, which loads the parts this uses:
  Lib\Touchdown.Build.ps1, Touchdown.Graph.ps1, Touchdown.Deploy.ps1, Touchdown.Alerts.ps1, Touchdown.Checklist.ps1, Touchdown.Remove.ps1, Touchdown.Health.ps1.

  Azure is the memory, this folder is not: Setup looks in Azure for what is there. So it can stop anywhere and be started again, also from another computer.
  Everything that reaches out is in the first part, or goes through Invoke-Arm, Invoke-TdGraph, Invoke-TdBlob and Invoke-TdVault. The tests replace those.
#>

# ---------------------------------------------------------------- reaching out
function Test-TdAzModule {
    <# ok, missing, or blocked: it is here, but Windows does not let it start. #>
    if (-not (Get-Module -ListAvailable Az.Accounts)) { return 'missing' }
    try { Import-Module Az.Accounts -ErrorAction Stop; 'ok' } catch { 'blocked' }
}
function Install-TdAzModule { Install-Module Az.Accounts -Scope CurrentUser -Force -AllowClobber -ErrorAction Stop }

function Connect-TdSetup {
    <# Signs in, and gives back who and where. Always a new sign-in, for this window only: a role that was switched on just now only counts after a new one, and the sign-in other scripts use stays as it is.
       Saved: use the sign-in there is, for a run nobody watches. #>
    param([string]$Tenant, [switch]$Saved)
    if ($Saved) { $c = Get-AzContext; if (-not $c -or "$($c.Tenant.Id)" -ne $Tenant) { throw 'Nobody is signed in to Azure for that company. Run Connect-AzAccount first, or start Setup without -Yes.' }; return $c }
    [void](Disable-AzContextAutosave -Scope Process)
    try { [void](Update-AzConfig -LoginExperienceV2 Off -Scope Process -WarningAction SilentlyContinue) } catch { }          # Setup asks for the subscription itself
    $a = @{}; if ($Tenant) { $a.Tenant = $Tenant }
    [void](Connect-AzAccount @a -Scope Process -WarningAction SilentlyContinue)
    $c = Get-AzContext; if (-not $c) { throw 'The sign-in did not finish.' }
    if ($Tenant -and "$($c.Tenant.Id)" -ne $Tenant) { throw "You signed in to another company ($($c.Tenant.Id))." }
    $c
}
function Set-TdSubscription { param([Parameter(Mandatory)][string]$Tenant, [Parameter(Mandatory)][string]$Id) [void](Set-AzContext -Tenant $Tenant -Subscription $Id -Scope Process) }      # so the build does not sign in again

function Get-TdLocalCa {
    <# The Intune certificates of this computer, or nothing when it is not in Intune. They are public. #>
    param([Parameter(Mandatory)][string]$Root)
    $f = Join-Path ([IO.Path]::GetTempPath()) "touchdown-$([guid]::NewGuid()).pem"
    try { [void](& "$Root\Azure\Export-IntuneCa.ps1" -OutFile $f); [IO.File]::ReadAllText($f) } catch { } finally { Remove-Item $f -Force -ErrorAction SilentlyContinue }
}
function Get-TdLocalCompany {
    <# The ID of the company whose Intune gave this computer its certificate. Windows keeps it with the enrollment, and everyone may read it. Nothing when it is not certain: then Setup says nothing about it. #>
    param([string]$Key = 'HKLM:\SOFTWARE\Microsoft\Enrollments', [string]$Thumbprint = (Get-ChildItem Cert:\LocalMachine\My -ErrorAction SilentlyContinue | Where-Object { $_.Issuer -match 'Microsoft Intune.*MDM Device CA' } | Sort-Object NotAfter -Descending | Select-Object -First 1).Thumbprint)
    if (-not $Thumbprint) { return }
    $ids = @(Get-ChildItem -LiteralPath $Key -ErrorAction SilentlyContinue | ForEach-Object {
        $thumb = "$($_.GetValue('DMPCertThumbPrint'))"; $id = [guid]::Empty
        if ($thumb -eq $Thumbprint -and [guid]::TryParse("$($_.GetValue('AADTenantID'))", [ref]$id) -and $id -ne [guid]::Empty) { "$id" }
    } | Select-Object -Unique)
    if ($ids.Count -eq 1) { $ids[0] }
}
function Start-TdDeployScript { param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][hashtable]$Arguments) & "$Root\Azure\Deploy-TouchdownRelay.ps1" @Arguments -PassThru }
function Open-TdThing { param([Parameter(Mandatory)][string]$What) try { if (Test-Path -LiteralPath $What) { Start-Process explorer.exe "/select,`"$What`"" } else { Start-Process $What } } catch { Write-Host "  Open it yourself: $What" } }
function Read-TdHidden { param([Parameter(Mandatory)][string]$Ask) "$(ConvertFrom-SecureString (Read-Host $Ask -AsSecureString) -AsPlainText)".Trim() }
function Test-TdStopKey {
    <# Did someone press Q? Without a keyboard there is nobody waiting, so that counts as Q. #>
    try { while ([Console]::KeyAvailable) { if ([Console]::ReadKey($true).Key -eq 'Q') { return $true } }; $false } catch { $true }
}
function Get-TdLocalZone { try { Resolve-TdTimeZone ([TimeZoneInfo]::Local.Id) } catch { '' } }
function Get-TdClock { (Get-Date).ToString('h:mm tt', [Globalization.CultureInfo]::InvariantCulture) }

# ---------------------------------------------------------------- words
function Format-TdLine {
    <# A word in front, and the text in lines of at most 110 letters behind it. #>
    param([string]$Mark, [Parameter(Mandatory)][AllowEmptyString()][string]$Text, [int]$Indent = 8, [int]$Width = 110)
    $line = "  $Mark".PadRight($Indent); $new = $true
    foreach ($w in $Text -split ' ') {
        if (-not $new -and $line.Length + 1 + $w.Length -gt $Width) { $line; $line = ' ' * $Indent; $new = $true }
        $line += $(if ($new) { '' } else { ' ' }) + $w; $new = $false
    }
    $line
}

function Get-TdPlainError {
    <# An error in one plain sentence, and what Azure itself said. #>
    param([string]$Message)
    $code = if ($Message -match '\((?:HTTP )?(\d{3})\)') { $Matches[1] } else { '' }
    $said = [regex]::Matches($Message, '"message"\s*:\s*"((?:[^"\\]|\\.)+)"') | ForEach-Object { try { '"' + $_.Groups[1].Value + '"' | ConvertFrom-Json } catch { } } | Where-Object { $_ -and $_ -notmatch '^\s*\{' } | Select-Object -Last 1          # the last one is the deepest, and says the most
    $own = ($Message -split '\{|\r?\n')[0].Trim(); $plain = switch -Regex ($Message) {
        'RequestDisallowedByPolicy' { 'A policy of your company in Azure does not allow this. Show the text below to the person who looks after Azure policies.'; break }
        'quota|SkuNotAvailable|not available in (the )?(location|region)|capacity' { 'Azure has no room for this in your subscription and region. Ask for more quota in the Azure portal: Quotas, App Service.'; break }
        'AuthorizationFailed|\((HTTP )?403\)' { if ($own -and $own -notmatch '^Azure said no') { $own } else { 'Your account is not allowed to do this. If your company uses PIM, the role may have run out. Switch it on again.' }; break }
        '\((HTTP )?401\)|token.*expired|expired.*token' { 'The sign-in has run out.'; break }
        '\((HTTP )?(429|50[0234])\)' { 'Azure is too busy, or has a problem.'; break }
        'No such host|could not be resolved|connection|timed? ?out' { 'Azure did not answer. Is this computer online?'; break }
        default { if ($said -or -not $own) { 'Azure could not finish this step.' } else { $own } }
    }
    $said = "$(if ($said) { $said } elseif ($own -ne $plain) { $own })" -replace '\s+', ' '
    if ($said.Length -gt 400) { $said = $said.Substring(0, 400) + ' (more in Output\Touchdown-build.txt)' }
    [pscustomobject]@{ Code = $code; Plain = ($plain -replace '\s*Nothing was changed\.'); Said = $said }
}

function Stop-TdSetup {
    <# Stops with a reason, and what to do next. Setup adds whether something was changed. #>
    param([Parameter(Mandatory)][string]$Why, [string]$Next, [switch]$Shown)
    $e = [InvalidOperationException]::new($Why); $e.Data['next'] = $Next; $e.Data['td'] = $true; $e.Data['shown'] = [bool]$Shown; throw $e
}

function Read-TdNumber {
    <# A number from a list, or 0 for just Enter. #>
    param([Parameter(Mandatory)][int]$To, [string]$OrEnter)
    while ($true) {
        $n = 0; $said = "$(Read-Host "Type a number, 1 to $To$(if ($OrEnter) { ", or press Enter $OrEnter" })")".Trim()
        if (-not $said -and $OrEnter) { return 0 }
        if ([int]::TryParse($said, [ref]$n) -and $n -ge 1 -and $n -le $To) { return $n }
        Write-Host '  That number is not in the list.'
    }
}

# ---------------------------------------------------------------- deciding
function Get-TdMissingFile {
    param([Parameter(Mandatory)][string]$Root)
    foreach ($f in 'VERSION', 'touchdown.starter.json', 'touchdown.schema.json', 'Client\Install-Touchdown.ps1', 'Client\touchdown.schema.json', 'Relay\host.json', 'LiveView\host.json', 'Azure\azuredeploy.json', 'Azure\Deploy-TouchdownRelay.ps1', 'Azure\Touchdown.Domain.ps1', 'Azure\Export-IntuneCa.ps1') { if (-not (Test-Path -LiteralPath (Join-Path $Root $f))) { $f } }
}

function Get-TdRegionGuess {
    <# The Azure region near a time zone. Nothing when it is not clear. #>
    param([string]$Zone)
    $near = [ordered]@{
        'Europe/London|Europe/Jersey|Europe/Guernsey|Europe/Isle' = 'uksouth'; 'Europe/Dublin' = 'northeurope'; 'Europe/' = 'westeurope'
        'America/(Chicago|Mexico|Winnipeg|Costa_Rica|Guatemala|Indiana/Knox|Menominee|Matamoros|Monterrey)' = 'southcentralus'; 'America/(Denver|Phoenix|Boise|Edmonton)' = 'westus3'; 'America/(Los_Angeles|Vancouver|Tijuana|Anchorage)' = 'westus2'
        'America/(Toronto|Montreal|Halifax|St_Johns)' = 'canadacentral'; 'America/(New_York|Detroit|Indiana|Kentucky|Bogota|Lima|Panama|Puerto_Rico)' = 'eastus'; 'America/(Sao_Paulo|Bahia|Argentina|Buenos_Aires|Montevideo)' = 'brazilsouth'
        'Asia/(Kolkata|Calcutta|Colombo)' = 'centralindia'; 'Asia/Tokyo' = 'japaneast'; 'Asia/Seoul' = 'koreacentral'; 'Asia/(Singapore|Kuala_Lumpur|Jakarta|Bangkok|Manila|Ho_Chi_Minh|Saigon)' = 'southeastasia'; 'Asia/(Hong_Kong|Taipei)' = 'eastasia'
        'Asia/(Dubai|Muscat)' = 'uaenorth'; 'Asia/(Jerusalem|Tel_Aviv)' = 'israelcentral'; 'Australia/|Pacific/Auckland' = 'australiaeast'; 'Africa/(Johannesburg|Harare|Maputo)' = 'southafricanorth'; 'Pacific/Honolulu' = 'westus2'
    }
    foreach ($k in $near.Keys) { if ($Zone -match "^($k)") { return $near[$k] } }
}

function Find-TdRegion { param([object[]]$In, [string]$Text) $t = ($Text -replace '\s').ToLowerInvariant(); if ($t) { @($In | Where-Object { $_.name -eq $t -or ($_.displayName -replace '\s') -eq $t })[0] } }
function Get-TdSuffix { param([Parameter(Mandatory)][string]$Subscription, [Parameter(Mandatory)][string]$Group) [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes("$Subscription/$Group".ToLowerInvariant()))).Substring(0, 8).ToLowerInvariant() }      # the same as in Deploy-TouchdownRelay.ps1

function Test-TdAllowed {
    <# Do these rights in Azure allow an action? Each entry has actions and notActions, like Owner has "*". #>
    param([object[]]$Rights, [Parameter(Mandatory)][string]$Action)
    foreach ($r in $Rights) { if (@($r.actions | Where-Object { $Action -like $_ }).Count -and -not @($r.notActions | Where-Object { $Action -like $_ }).Count) { return $true } }
    $false
}

function New-TdCheck { param([Parameter(Mandatory)][ValidateSet('OK', 'WARN', 'STOP')][string]$Mark, [Parameter(Mandatory)][string]$Text) [pscustomobject]@{ Mark = $Mark; Text = $Text } }

function Get-TdAzureCheck {
    <# May this person build here? Owner on the group is enough when the group is there and the services are on. #>
    param([Parameter(Mandatory)]$S, [string[]]$Off)
    $need = 'Microsoft.Resources/deployments/write', 'Microsoft.Web/sites/write', 'Microsoft.Authorization/roleAssignments/write', 'Microsoft.Authorization/roleDefinitions/write'
    $may = { param($At) $r = @((Invoke-Arm GET "$At/providers/Microsoft.Authorization/permissions?api-version=2022-04-01").Data.value); -not @($need | Where-Object { -not (Test-TdAllowed $r $_) }).Count }
    $pim = ' If your company uses PIM, switch the role on first. Then start Setup again.'
    try {
        if (& $may $S.SubPath) { return New-TdCheck OK "Azure: you are Owner of $($S.Subscription), or have the same rights." }
        if ($S.GroupThere -and (& $may $S.Group)) {
            if ($Off.Count) { return New-TdCheck STOP "Azure: you are Owner of the group $($S.GroupName), but these services are off in the subscription: $($Off -join ', '). Ask an Owner of $($S.Subscription) to switch them on under Resource providers, then start Setup again." }
            return New-TdCheck OK "Azure: you are Owner of the group $($S.GroupName), or have the same rights."
        }
    } catch { return New-TdCheck WARN 'Azure: your rights could not be checked. The build stops by itself if you are not allowed.' }
    if ($S.GroupThere) { New-TdCheck STOP "Azure: you need Owner on the group $($S.GroupName) in $($S.Subscription), and you do not have it now.$pim" }
    else { New-TdCheck STOP "Azure: you need Owner on the subscription $($S.Subscription), and you do not have it now. Or ask an Owner to make an empty resource group called $($S.GroupName) and make you Owner of that.$pim" }
}

function Get-TdEntraCheck {
    <# Only roles that are active now count. Update: they are only needed when something has to be made again. #>
    param([switch]$Update)
    $name = @{ '62e90394-69f5-4237-9190-012177145e10' = 'global'; 'e8611ab8-c189-46e8-94e1-60213ab1f814' = 'roles'; '158c047a-c907-4556-b7ef-446551a6b5f7' = 'apps'; '9b895d92-2cd3-44c7-9d02-a6ac2d5ea5c3' = 'apps' }
    try { $mine = @((Invoke-TdGraph -Method GET -Path '/me/transitiveMemberOf?$select=displayName,roleTemplateId&$top=999').value | Where-Object roleTemplateId) } catch { return New-TdCheck WARN 'Entra: your roles could not be read. The build stops by itself if you are not allowed.' }
    $has = @($mine | ForEach-Object { $name["$($_.roleTemplateId)"] })
    if ('global' -in $has) { return New-TdCheck OK 'Entra: you are Global Administrator.' }
    if ('roles' -in $has -and 'apps' -in $has) { return New-TdCheck OK 'Entra: you have both roles that are needed.' }
    if ($Update) { return New-TdCheck WARN 'Entra: you do not have the roles for a first setup. An update usually does not need them.' }
    $miss = @(if ('roles' -notin $has) { 'Privileged Role Administrator' }; if ('apps' -notin $has) { 'Cloud Application Administrator' }) -join ' and '
    New-TdCheck STOP "Entra: you need Global Administrator, or both Privileged Role Administrator and Cloud Application Administrator. Missing now: $miss. Active now: $(if ($mine.Count) { @($mine.displayName) -join ', ' } else { 'no role' }). If your company uses PIM, switch the roles on first. Then start Setup again."
}

$script:TdServices = 'Microsoft.Web', 'Microsoft.Storage', 'Microsoft.KeyVault', 'Microsoft.OperationalInsights', 'Microsoft.Insights'
function Get-TdServiceOff { param([Parameter(Mandatory)][string]$SubPath) foreach ($p in $script:TdServices) { if ((Invoke-Arm GET "$SubPath/providers/${p}?api-version=2021-04-01").Data.registrationState -ne 'Registered') { $p } } }

function Get-TdNameCheck {
    <# The names are made from the subscription and the group, so they are nearly always free. A Key Vault that was deleted keeps its name for a while. Off: services that cannot be asked yet. #>
    param([Parameter(Mandatory)]$S, [object[]]$There, [string[]]$Off)
    $taken = @(foreach ($x in @{ P = 'Microsoft.Storage'; N = "touchdown$($S.Suffix)"; U = 'checkNameAvailability?api-version=2023-05-01'; T = 'Microsoft.Storage/storageAccounts' }, @{ P = 'Microsoft.Storage'; N = "touchdownlive$($S.Suffix)"; U = 'checkNameAvailability?api-version=2023-05-01'; T = 'Microsoft.Storage/storageAccounts' }, @{ P = 'Microsoft.Storage'; N = "touchdownrec$($S.Suffix)"; U = 'checkNameAvailability?api-version=2023-05-01'; T = 'Microsoft.Storage/storageAccounts' }, @{ P = 'Microsoft.Web'; N = "touchdown-relay-$($S.Suffix)"; U = 'checknameavailability?api-version=2023-12-01'; T = 'Microsoft.Web/sites' }, @{ P = 'Microsoft.Web'; N = "touchdown-live-$($S.Suffix)"; U = 'checknameavailability?api-version=2023-12-01'; T = 'Microsoft.Web/sites' }) {
        if ($x.N -in $There.Name -or $x.P -in $Off) { continue }
        $r = Invoke-Arm POST "$($S.SubPath)/providers/$($x.P)/$($x.U)" @{ name = $x.N; type = $x.T } -Allow 400, 403, 404, 409          # Azure wants a POST for this question. Nothing is made
        if ($r.Code -eq 200 -and $r.Data.nameAvailable -eq $false) { $x.N }
    })
    if ($taken.Count) { return New-TdCheck STOP "Azure says these names are taken: $($taken -join ', '). Start Setup again with another group name, like: Setup -ResourceGroup rg-touchdown-2" }
    if ('Microsoft.KeyVault' -notin $Off -and "touchdown-$($S.Suffix)" -notin $There.Name -and (Get-TdDeletedVault -Subscription $S.SubPath -Name "touchdown-$($S.Suffix)" 3>$null)) { return New-TdCheck WARN "The Key Vault touchdown-$($S.Suffix) was deleted before. The build asks if it may bring it back." }
    New-TdCheck OK 'The names Touchdown uses are free.'
}

function Get-TdCaCheck {
    <# The Intune certificates from this computer and from the file in this folder, together, and what the relay has now. Without them the relay refuses everybody. #>
    param([Parameter(Mandatory)][string]$Root, [string]$Saved, [string]$Tenant, [string]$Company)
    $file = Join-Path $Root 'intune-ca.pem'; $from = @(); $parts = @()
    $pc = Get-TdLocalCa $Root; if ($pc) { $from += 'this computer'; $parts += $pc }
    if (Test-Path -LiteralPath $file) { $from += 'intune-ca.pem in this folder'; $parts += [IO.File]::ReadAllText($file) }
    if ($Saved) { $parts += try { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Saved)) } catch { '' } }
    $all = Get-TdCertificateList (($parts | ForEach-Object { "$_".TrimEnd() }) -join "`n"); $good = @($all | Where-Object { $_.NotAfter -gt (Get-Date) })
    $how = 'On any computer that is in Intune, run Azure\Export-IntuneCa.ps1. Copy the file it makes into this folder, and start Setup again.'
    $check = if (-not $parts.Count) { New-TdCheck STOP "Intune certificates: this computer is not in Intune, and there is no intune-ca.pem in this folder. $how" }
    elseif (-not @($good | Where-Object { $_.Subject -eq $_.Issuer }).Count) { New-TdCheck STOP "Intune certificates: the ones from $(if ($from.Count) { $from -join ' and ' } else { 'the relay' }) are not complete, or have run out. $how" }
    else { New-TdCheck OK "Intune certificates: $($good.Count), from $(if ($from.Count) { $from -join ' and ' } else { 'the relay' }). The first one runs out on $(Get-TdDayText @($good | Sort-Object NotAfter)[0].NotAfter)." }
    # Certificates from a computer of another company mostly work too, because Intune shares them. That is not certain, so this only warns.
    $mine = if ($pc -and $Tenant -and $check.Mark -eq 'OK') { Get-TdLocalCompany }
    $other = if ($mine -and $mine -eq $Tenant) { $check.Text += " This computer is in the Intune of $Company." }
    elseif ($mine) { New-TdCheck WARN "Intune certificates: this computer is in the Intune of another company (tenant $mine), not of $Company. Setup can go on. To be sure, $(if ($from.Count -gt 1) { "check that intune-ca.pem in this folder was made on a computer of $Company." } else { "run Azure\Export-IntuneCa.ps1 on a computer of $Company and copy the file it makes into this folder." })" }
    [pscustomobject]@{ Check = @($check; if ($other) { $other }); Pem = (@($good | ForEach-Object { $_.ExportCertificatePem() }) -join "`n") + "`n" }
}

function Get-TdPlanText {
    <# Everything the build makes, for the screen and for the security team. #>
    param([Parameter(Mandatory)]$S)
    $n = { param($Name, $Text) "  $($Name.PadRight(29)) $Text" }; $x = $S.Suffix
    "This is what Setup will make in $($S.Company)"; ''
    "In Azure: subscription $($S.Subscription), group $($S.GroupName), $($S.RegionText). About `$$(if ($S.TroubleEmail) { '14.50' } else { '13' }) a month."
    & $n "touchdown-relay-$x" 'takes in the reports from your computers'
    & $n "touchdown-live-$x" 'the live view, with the pages Metrics and Configurator'
    & $n 'touchdown-plan' 'the server both run on'
    & $n "touchdown$x" 'the setups on the live view, and alerts that wait to be sent'
    & $n "touchdownlive$x" 'storage the live view needs to run'
    & $n "touchdownrec$x" 'the checklist, and policy records (protected for 365 days)'
    & $n "touchdown-$x" 'Key Vault, for the alert links'
    & $n 'touchdown-logs' 'the history, kept for 365 days'
    & $n 'touchdown-events' 'brings the reports to the history'
    if ($S.TroubleEmail) { & $n 'touchdown-trouble' "an email to $($S.TroubleEmail) when Touchdown itself has a problem" }
    if ($S.WallTv) { & $n '/tv, /tv-code and /tv-data' 'pages for TVs, on touchdown-live. These three open without a Microsoft sign-in' }
    & $n 'A few roles of its own' 'so each part can only reach what it needs, inside this group'
    ''; 'For your network team'
    "  Relay address: $(([uri]$S.Made.RelayUrl).Host). Leave it out of SSL inspection in your web filter."
    '  It stays the same, unless you start Setup again with another subscription or group.'
    ''; 'In Entra'
    if ($S.AppSearch) { & $n "touchdown-live-$x" 'may read the apps in Intune, with their settings and who they are for. Read only' }
    & $n 'Touchdown live view' 'the sign-in for the live view. Only people you add get in. You are the first.'
    '  The relay may read devices and Autopilot group tags in Intune. Read only. This permission stays.'
    ''; 'For you'; '  Your account can change the checklist and the alert links while Setup runs. That access is taken away at the end.'
    ''; "Times in alerts are in $($S.Zone)."
    'Not touched: Intune, Teams, Exchange, and everything else in your Azure.'
}

function Get-TdSummaryText {
    param([Parameter(Mandatory)]$S)
    $n = { param($Name, $Text) "  $($Name.PadRight(16)) $Text" }; $relay = ([uri]$S.Made.RelayUrl).Host
    'Touchdown is ready'; ''
    & $n 'Live view' $S.Made.LiveView
    & $n 'Configurator' "$($S.Made.Builder)     checklist, alerts and people"
    & $n 'Alerts' $S.AlertText
    & $n 'Script' $(if ($S.ScriptVersion) { "Output\Touchdown-PlatformScript.ps1, Touchdown $($S.ScriptVersion)" } else { 'no new one was made. See above.' })
    & $n 'First computer' $(if ($S.FirstText) { $S.FirstText } else { 'none yet. Setup -Check says when the last one reported.' })
    ''; 'Still for you to do'
    if (-not $S.FirstText) { '  - Add the script in Intune, if you did not do that yet, and assign it to a small group of new test computers.' }
    '  - Add the people who may see the live view: in the Configurator under People, and in Entra under'
    '    Enterprise applications, Touchdown live view, Users and groups. They need both.'
    "  - Do you use Zscaler or another web filter? Turn off SSL inspection for $relay"
    '  - Recommended for production, not required: sign the script. Computers can then refuse a changed script. See README, "Move to production".'
    ''; 'Start Setup again at any time. It updates what is there and changes nothing else.'
}

# ---------------------------------------------------------------- steps
function Write-TdText { param([Parameter(ValueFromPipeline)][AllowEmptyString()][string]$Line) process { Write-Host $Line } }
function Save-TdText { param([Parameter(Mandatory)]$S, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][AllowEmptyString()][string[]]$Text) [void](New-Item -ItemType Directory $S.Output -Force); [IO.File]::WriteAllText((Join-Path $S.Output $Name), ($Text -join "`r`n") + "`r`n") }
function Write-TdCheck { param([Parameter(Mandatory)]$Check) $c = @{ STOP = 'Red'; WARN = 'Yellow'; FAIL = 'Red' }[$Check.Mark]; $a = @{}; if ($c) { $a.ForegroundColor = $c }; Format-TdLine $Check.Mark $Check.Text | ForEach-Object { Write-Host $_ @a } }
function Write-TdTitle { param([Parameter(Mandatory)][string]$Text) Write-Host "`n$Text" -ForegroundColor Cyan }

function Open-TdAccess {
    <# Being Owner does not open files or links in Azure. This lets the person in while Setup runs: Start-TdRight gives a right when Azure says no, and Close-TdAccess takes it away.
       Ask: nobody said yes to a change yet, so this asks first, and only when it is needed. Gives back false after a no. #>
    param([Parameter(Mandatory)]$S, [switch]$Ask)
    if ($S.Access) { return $true }
    if ($Ask -and -not $S.Yes) {
        try { [void](Get-TdOnlineFile $S.Made.Records 'touchdown.json'); return $true } catch { if ($_.Exception.Message -notmatch '\(HTTP 403\)') { throw } }
        Write-Host "`nThe checklist, the alert places and the list of people are closed, also for an Owner in Azure."
        Write-Host 'Setup can give your account access to them, and take it away again when it is done.'
        if (-not (Read-TdYes 'Give your account access while Setup runs?')) { return $false }
    }
    Start-TdRight -Suffix $S.Suffix -Group $S.Group; $S.Access = $true; $true
}
function Close-TdAccess { param([Parameter(Mandatory)]$S) if ($S.Access) { $S.Access = $false; Stop-TdRight } }

function Test-TdComputer {
    <# Is everything here that Setup needs? #>
    param([Parameter(Mandatory)]$S)
    Write-TdTitle 'Checking this computer'
    Write-TdCheck (New-TdCheck OK "PowerShell $($PSVersionTable.PSVersion.Major).$($PSVersionTable.PSVersion.Minor)")
    $gone = @(Get-TdMissingFile $S.Root); if ($gone.Count) { Stop-TdSetup "Some files of Touchdown are missing: $($gone -join ', ')." 'Unpack the whole ZIP into a new folder and start Setup from there.' }
    $az = Test-TdAzModule
    if ($az -eq 'missing') {
        Write-Host '  MISSING  Azure sign-in module (Az.Accounts)'
        if ($S.Yes -or -not (Read-TdYes 'It is free and comes from Microsoft. Install it now, for your account only?')) { Stop-TdSetup 'Setup cannot sign in to Azure without that module.' 'To install it yourself: Install-Module Az.Accounts -Scope CurrentUser' }
        try { Install-TdAzModule; $az = Test-TdAzModule } catch { $az = 'blocked' }
    }
    if ($az -ne 'ok') { Stop-TdSetup 'Windows did not allow the Azure sign-in module on this computer.' 'Ask the person who looks after this computer to allow Az.Accounts, or run Setup on another computer.' }
    Write-TdCheck (New-TdCheck OK 'Azure sign-in module (Az.Accounts)'); Write-TdCheck (New-TdCheck OK 'The Touchdown files are complete')
}

function Connect-TdCompany {
    <# The one sign-in, and a yes that this is the right company. #>
    param([Parameter(Mandatory)]$S)
    if ($S.Yes) { $c = Connect-TdSetup $S.Tenant -Saved }
    else {
        Write-Host "`nSigning in. A browser window opens once."
        for ($n = 1; ; $n++) {
            try { $c = Connect-TdSetup $S.Tenant } catch {
                if ($_.Exception.Message -match 'window handle') { Stop-TdSetup 'Setup cannot open the sign-in from here, because there is no window.' "Start Setup in a normal PowerShell window. Or check with the Azure sign-in you have already: .\Start-TouchdownSetup.ps1 -Check -Yes -TenantId $(if ($S.Tenant) { $S.Tenant } else { '<ID of your company>' })" }
                Stop-TdSetup (Get-TdPlainError $_.Exception.Message).Plain 'Start Setup again and sign in with the account you use for Azure and Intune.'
            }
            $S.CompanyText = Get-TdCompanyText $c.Tenant.Id; Write-Host "  You are $($c.Account.Id) in $($S.CompanyText)."
            if (Read-TdYes 'Is this the right account and company?') { break }
            if ($n -ge 2) { Stop-TdSetup 'This is not the right account or company.' 'Start Setup again with the ID of the right company: Setup -TenantId <ID>. You find the ID in the Entra admin center, on the Overview page.' }
            Write-Host 'Choose the other account in the browser window.'
        }
    }
    $S.Tenant = "$($c.Tenant.Id)"; $S.CompanyText = Get-TdCompanyText $S.Tenant; $S.Company = $S.CompanyText -replace ' \([^()]*\)$'
}

function Find-TdLeftover {
    <# Groups where parts of Touchdown are left without a relay, in the same shape as Get-TdRelayApp gives. Left: their names. Half: more than the storage of the policy records, which stays on purpose after a removal. #>
    param([Parameter(Mandatory)]$S)
    foreach ($sub in (Invoke-Arm GET '/subscriptions?api-version=2022-12-01').Data.value | Where-Object state -eq 'Enabled') {
        $all = @(try { Get-TdArmList "$($sub.id)/resources?`$filter=substringof('touchdown', name)&api-version=2021-04-01" } catch { Get-TdArmList "$($sub.id)/resources?api-version=2021-04-01" })
        $begun = @(try { Get-TdArmList "$($sub.id)/resourcegroups?`$filter=tagName eq 'touchdown-setup' and tagValue eq 'removing'&api-version=2021-04-01" | ForEach-Object { [string]$_.id } } catch { })          # perhaps only the group and the sign-in app are left
        foreach ($g in @(@($all | ForEach-Object { "$($_.id)" -replace '/providers/.*$' }) + $begun | Where-Object { $_ } | Sort-Object -Unique)) {
            $name = ($g -split '/')[-1]; if ($S.GivenGroup -and $name -ne $S.GivenGroup) { continue }
            $x = Get-TdSuffix ($g -split '/')[2] $name; $known = @(Get-TdRemoveName $x) + [pscustomobject]@{ Name = "touchdownrec$x"; Type = 'Microsoft.Storage/storageAccounts' }
            $left = @($all | Where-Object { "$($_.id)" -like "$g/providers/*" } | Where-Object { $r = $_; @($known | Where-Object { $_.Name -eq $r.name -and $_.Type -eq $r.type }).Count } | ForEach-Object { [string]$_.name })
            if ("touchdown-relay-$x" -in $left -or (-not $left.Count -and $g -notin $begun)) { continue }
            [pscustomobject]@{ Id = "$g/providers/Microsoft.Web/sites/touchdown-relay-$x"; Name = "touchdown-relay-$x"; Suffix = $x; Group = $g; Location = ''; Subscription = $sub.displayName; Left = $left; Half = $g -in $begun -or [bool]@($left | Where-Object { $_ -ne "touchdownrec$x" }).Count }
        }
    }
}

function Select-TdSetupRelay {
    <# The Touchdown that is there already, or nothing. To remove one, a group where a removal stopped halfway counts too. #>
    param([Parameter(Mandatory)]$S, [string]$Go)
    $all = @(Get-TdRelayApp | Where-Object { -not $S.GivenGroup -or ($_.Group -split '/')[-1] -eq $S.GivenGroup })
    if ($Go -eq 'remove') { $some = $all.Count; $all += @(Find-TdLeftover $S | Where-Object { $_.Half -or -not $some }) }
    if ($all.Count -gt 1) {
        if ($S.Yes) { Stop-TdSetup "There are $($all.Count) Touchdowns in this company." 'Say which one with -ResourceGroup.' }
        return Read-TdChoice 'There is more than one Touchdown. Which one?' $all { "$(($_.Group -split '/')[-1]) in $($_.Subscription)$(if ($_.PSObject.Properties['Left']) { ' (partly removed)' })" }
    }
    if ($all.Count) { $all[0] }
}

function Set-TdRelayOf { param([Parameter(Mandatory)]$S, [Parameter(Mandatory)]$Relay) $id = $Relay.Id -split '/'; Set-TdPlaceOf $S $id[2] $Relay.Subscription $id[4]; $S.Relay = $Relay; $S.Made.RelayUrl = "https://$($Relay.Name).azurewebsites.net" }

function Set-TdPlaceOf {
    <# Fills in where Touchdown is. #>
    param([Parameter(Mandatory)]$S, [Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][string]$SubscriptionName, [Parameter(Mandatory)][string]$GroupName)
    $S.SubId = $SubscriptionId; $S.Subscription = $SubscriptionName; $S.GroupName = $GroupName; $S.SubPath = "/subscriptions/$SubscriptionId"; $S.Group = "$($S.SubPath)/resourceGroups/$GroupName"; $S.Suffix = Get-TdSuffix $SubscriptionId $GroupName
    $x = $S.Suffix; $S.Made = [pscustomobject]@{ RelayUrl = "https://touchdown-relay-$x.azurewebsites.net"; LiveView = "https://touchdown-live-$x.azurewebsites.net/live"; Builder = "https://touchdown-live-$x.azurewebsites.net/builder"; KeyVault = "touchdown-$x"; Records = "touchdownrec$x"; Version = ''; First = $false }
    $S.Relay = [pscustomobject]@{ Id = "$($S.Group)/providers/Microsoft.Web/sites/touchdown-relay-$x"; Name = "touchdown-relay-$x"; Suffix = $x; Group = $S.Group; Location = ''; Subscription = $SubscriptionName }
    Set-TdSubscription $S.Tenant $SubscriptionId
}

function Select-TdPlace {
    <# The questions of a first run: which subscription, which region, which time zone. What is there already is not asked. #>
    param([Parameter(Mandatory)]$S)
    Write-TdTitle 'Where should Touchdown live?'
    if (-not $S.SubId) {
        $subs = @((Invoke-Arm GET '/subscriptions?api-version=2022-12-01').Data.value | Where-Object { $_.state -eq 'Enabled' -and (-not $_.tenantId -or $_.tenantId -eq $S.Tenant) } | Sort-Object displayName)
        if (-not $subs.Count) { Stop-TdSetup "Your account has no Azure subscription in $($S.Company)." 'Ask the person who looks after Azure to make you Owner of one, then start Setup again.' }
        $one = if ($subs.Count -eq 1) { Write-Host "Subscription: $($subs[0].displayName)"; $subs[0] } else { Read-TdChoice 'Subscription' $subs { $_.displayName } }
        Set-TdPlaceOf $S $one.subscriptionId $one.displayName $(if ($S.GivenGroup) { $S.GivenGroup } else { 'rg-touchdown' })
    }
    $S.GroupThere = (Invoke-Arm GET "$($S.Group)?api-version=2021-04-01" -Allow 404).Code -eq 200
    $S.There = @(if ($S.GroupThere) { Get-TdPlace -Group $S.Group -Suffix $S.Suffix })
    $all = @((Invoke-Arm GET "$($S.SubPath)/locations?api-version=2022-12-01").Data.value)
    if ($S.There.Count) { $S.Region = Select-TdRegion -There $S.There -Given $S.GivenRegion; $r = Find-TdRegion $all $S.Region; $S.RegionText = if ($r) { $r.displayName } else { $S.Region }; Write-Host "Region: $($S.RegionText), where a part of Touchdown is already." }
    else {
        $r = Find-TdRegion $all $S.GivenRegion; if ($S.GivenRegion -and -not $r) { Stop-TdSetup "Azure has no region called '$($S.GivenRegion)' for this subscription." 'Start Setup again without -Location. It suggests one.' }
        if (-not $r) {
            $near = Find-TdRegion $all (Get-TdRegionGuess $S.LocalZone)
            if ($near) { Write-Host "`nRegion: $($near.displayName) ($($near.name)), picked from this computer's time zone."; $ask = 'Azure cannot move it later. Press Enter to keep it, or type another region' }
            else { Write-Host "`nRegion: the place where Azure keeps everything. Azure cannot move it later."; $ask = 'Type a region near you, like West Europe or East US' }
            do { $said = "$(Read-Host $ask)".Trim(); $r = if (-not $said) { $near } else { Find-TdRegion $all $said }; if (-not $r) { Write-Host '  Azure does not know that region. The names are on the page "Azure geographies" of Microsoft, like West Europe.' } } until ($r)
        }
        $S.Region = $r.name; $S.RegionText = $r.displayName
    }
    if ($S.GivenZone) { $S.Zone = Resolve-TdTimeZone $S.GivenZone; return }
    $was = if ($S.There.Count) { (Get-TdArmProperty "$($S.Relay.Id)/config/appsettings/list?api-version=2023-12-01" -Method POST).TOUCHDOWN_TIMEZONE }; if ($was) { $S.Zone = $was; return }
    if ($S.LocalZone) { Write-Host "`nTime zone for the times in alerts: $($S.LocalZone)."; $ask = 'Press Enter to keep it, or type another, like America/Chicago' } else { $ask = 'Time zone for the times in alerts, like America/Chicago' }
    do { $said = "$(Read-Host $ask)".Trim(); $S.Zone = try { if ($said) { Resolve-TdTimeZone $said } else { $S.LocalZone } } catch { }; if (-not $S.Zone) { Write-Host '  That time zone is not known. Write it like Europe/Amsterdam, with the same capitalization.' } } until ($S.Zone)
}

function Read-TdTroubleEmail {
    <# Who should know when Touchdown itself has a problem? Nothing typed is fine. #>
    param([Parameter(Mandatory)]$S)
    Write-Host "`nAzure can send an email when Touchdown itself has a problem, also when it cannot send alerts. That costs about `$1.50 a month."
    $S.TroubleEmail = Read-TdEmail 'Email address, or Enter for none'
}

function Read-TdEmail {
    <# One email address, or nothing. Off: the word "off" is fine too. #>
    param([Parameter(Mandatory)][string]$Ask, [switch]$Off)
    do {
        $said = "$(Read-Host $Ask)".Trim(); $ok = -not $said -or ($Off -and $said -eq 'off') -or $said -match '\A[^@\s,;<>"'']+@[^@\s,;<>"'']+\.[^@\s,;<>"'']+\z'
        if (-not $ok) { Write-Host '  That is not one email address. Write it like it@contoso.example.' }
    } until ($ok)
    $said
}

function Read-TdExtra {
    <# The three things a first run can add. What is there already is not asked. #>
    param([Parameter(Mandatory)]$S)
    $now = if ($S.There.Count) { Get-TdDeploySetting -Group $S.Group -Suffix $S.Suffix } else { @{} }
    if (-not $now.troubleEmail) { Read-TdTroubleEmail $S }
    if (-not $now.wallTvOn) { Write-Host "`n$script:TvText"; $S.WallTv = Read-TdYes 'Turn that on? Enter is no' }
    if ($S.There.Count -and (Test-TdAppSearch $S.Group $S.Suffix)) { return }
    Write-Host "`n$script:AppText"
    $S.AppSearch = Read-TdYes 'Turn looking up apps on? Enter is no'
}
$script:AppText = 'Look up apps in Intune: admins can pick apps from Intune in the Configurator, so they do not have to type them in. For that the live view gets one right in Microsoft Graph, DeviceManagementApps.Read.All. It reads every app in your Intune, with its settings and install commands, app policies and who it is assigned to. It can change nothing. Without it, everything else works.'
$script:TvText = 'Digital signage: a TV on the wall can show your computers and how far their setup is, no names of people unless an admin turns them on for that TV, with an 8-digit code, but then three addresses of the live view (/tv, /tv-code and /tv-data) open for everybody, without a Microsoft sign-in.'

function Get-TdOptionText {
    <# The four things an admin can change with an update, as they are in Azure. #>
    param([Parameter(Mandatory)][hashtable]$Set)
    [ordered]@{ WallTv = $(if ($Set.wallTvOn) { 'on' } else { 'off' }); CustomDomain = $(if ($Set.liveHost) { $Set.liveHost } else { 'none' }); TroubleEmail = $(if ($Set.troubleEmail) { $Set.troubleEmail } else { 'none' }); AppSearch = $(if ($null -eq $Set.appSearch) { 'not known' } elseif ($Set.appSearch) { 'on' } else { 'off' }) }
}
# Azure knows most of them. Who may read apps in Intune is in Entra.
function Get-TdOptionNow { param([Parameter(Mandatory)]$S) $set = Get-TdDeploySetting -Group $S.Group -Suffix $S.Suffix; $set.appSearch = Test-TdAppSearch $S.Group $S.Suffix; $set }
$script:OptionName = [ordered]@{ WallTv = 'Digital signage on a TV'; CustomDomain = 'Own address of the live view'; TroubleEmail = 'Email when Touchdown has a problem'; AppSearch = 'Look up apps in Intune' }

function Read-TdChange {
    <# What should be different after this update? Enter goes on, and then only the code is new. Fills S.Change, with the switches of Deploy-TouchdownRelay.ps1. Changes nothing in Azure. #>
    param([Parameter(Mandatory)]$S, [Parameter(Mandatory)][hashtable]$Set)
    $now = Get-TdOptionText $Set; $keys = @($script:OptionName.Keys)
    while ($true) {
        Write-TdTitle 'What do you want to change?'
        for ($i = 0; $i -lt $keys.Count; $i++) { $k = $keys[$i]; Write-Host "  $($i + 1). $($script:OptionName[$k].PadRight(36)) now: $($now[$k])$(if ($S.Change.ContainsKey($k)) { ", will be: $(Get-TdChangeText $S.Change[$k])" })" }
        $n = Read-TdNumber $keys.Count $(if ($S.Change.Count) { 'to go on' } else { 'for the update only' }); if (-not $n) { return }
        $k = $keys[$n - 1]; if ($S.Change.ContainsKey($k)) { $S.Change.Remove($k); Write-Host "  That stays as it is: $($now[$k])."; continue }
        switch ($k) {
            'WallTv' {
                if ($Set.wallTvOn) { if (Read-TdYes 'Turn digital signage on a TV off? TVs then show nothing. You can turn it on again later') { $S.Change.WallTv = $false } }
                else { Write-Host "`n$script:TvText"; if (Read-TdYes 'Turn that on? Enter is no') { $S.Change.WallTv = $true } }
            }
            'TroubleEmail' {
                Write-Host "`nAzure sends it, also when Touchdown cannot send alerts. That costs about `$1.50 a month."
                $said = Read-TdEmail $(if ($Set.troubleEmail) { 'Another email address, off for none, or Enter to leave it' } else { 'Email address, or Enter to leave it' }) -Off:([bool]$Set.troubleEmail)
                if ($said -and $said -ne $Set.troubleEmail) { $S.Change.TroubleEmail = $said }
            }
            'CustomDomain' { Read-TdOwnAddress $S ([string]$Set.liveHost) }
            'AppSearch' {
                if ($null -eq $Set.appSearch) { Write-TdCheck (New-TdCheck WARN 'Entra does not say if this is on, so Setup leaves it as it is.') }
                elseif ($Set.appSearch) { if (Read-TdYes 'Turn it off? Setup then takes the right to read apps in Intune away. Your checklist stays as it is') { $S.Change.AppSearch = $false } }
                else { Write-Host "`n$script:AppText"; Write-Host 'You need to be Privileged Role Administrator or Global Administrator for this.'; if (Read-TdYes 'Turn that on? Enter is no') { $S.Change.AppSearch = $true } }
            }
        }
    }
}
function Get-TdChangeText { param($Value) if ($Value -is [bool]) { if ($Value) { 'on' } else { 'off' } } elseif ($Value -eq 'off') { 'none' } else { [string]$Value } }

function Read-TdOwnAddress {
    <# An own address needs two DNS records first. Setup looks if Azure sees them. If not, it shows them and leaves the address as it is, and the update can go on. #>
    param([Parameter(Mandatory)]$S, [string]$Now)
    Write-Host "`nA short name for the pages, like touchdown.contoso.example. The long address keeps working. TVs have to be added again under the new name."
    while ($true) {
        $said = "$(Read-Host $(if ($Now) { 'Another name, off for none, or Enter to leave it' } else { 'Name, or Enter to leave it' }))".Trim(); if (-not $said) { return }
        if ($Now -and $said -eq 'off') { $S.Change.CustomDomain = 'off'; return }
        try { $name = Resolve-TdOwnName $said; break } catch { Format-TdLine '' ($_.Exception.Message -replace '\s*Nothing was changed\.') -Indent 2 | Write-TdText }
    }
    if ($name -eq $Now) { Write-Host '  That is the name it has now.'; return }
    try {
        $state = Get-TdOwnNameState "$($S.Group)/providers/Microsoft.Web/sites/touchdown-live-$($S.Suffix)" $name; $say = @(Get-TdOwnNameText $state)
        $ready = try { Assert-TdOwnName $state; $true } catch { $why = $_.Exception.Message; $false }
    } catch { Write-TdCheck (New-TdCheck WARN "The name could not be checked, so it stays as it is. $((Get-TdPlainError $_.Exception.Message).Plain)"); return }
    if ($ready) { $S.Change.CustomDomain = $name; Write-Host '  The DNS records are right.'; return }
    if ($state.Taken) { Write-TdCheck (New-TdCheck WARN ($why -replace '\s*Nothing was changed\.')); return }
    Write-Host ''; $say | Write-TdText; Save-TdText $S 'Touchdown-dns.txt' $say
    Write-TdCheck (New-TdCheck WARN "Azure does not see both records yet, so the address stays as it is for now. They are saved as Output\Touchdown-dns.txt, for the person who manages your DNS. A new record can take an hour. Then start Setup again and choose this again.")
}

function Test-TdBeforeBuild {
    <# Every check at once, so nobody has to come back three times. Stops when one says STOP. #>
    param([Parameter(Mandatory)]$S, [switch]$Update)
    Write-TdTitle 'Checking what is needed. Nothing is changed.'
    $off = @(Get-TdServiceOff $S.SubPath); $all = @(Get-TdAzureCheck $S $off; Get-TdEntraCheck -Update:$Update)
    $all += New-TdCheck OK "Azure services: $($script:TdServices.Count - $off.Count) are on$(if ($off.Count) { ", $($off.Count) will be switched on ($($off -join ', '))" })."
    if (-not $Update) { $all += Get-TdNameCheck $S $S.There $off }
    $saved = if ($S.There.Count) { (Get-TdArmProperty "$($S.Relay.Id)/config/appsettings/list?api-version=2023-12-01" -Method POST).TOUCHDOWN_INTUNE_CA }
    $ca = Get-TdCaCheck $S.Root $saved $S.Tenant $S.Company; $all += $ca.Check; $S.Pem = $ca.Pem
    $all | ForEach-Object { Write-TdCheck $_ }
    if (@($all | Where-Object Mark -eq 'STOP').Count) { Stop-TdSetup 'Not everything is ready.' -Shown }
}

function Invoke-TdBuild {
    <# Runs Deploy-TouchdownRelay.ps1 and shows it as six steps. Everything it says is kept in Output\Touchdown-build.txt. #>
    param([Parameter(Mandatory)]$S, [switch]$Update)
    $steps = @('Azure services and the resource group', 'subscription and resource group'), @('Sign-in for the live view', 'sign-in for the live'), @('Relay, live view, storage, Key Vault and logs', '^Building in Azure'),
             @('The relay may read Intune devices', 'look up devices'), @($(if ($Update) { 'The list of admins stays' } else { 'You are the first admin' }), 'who is an admin'), @('The code', 'Uploading the code')
    Write-TdTitle "$(if ($Update) { 'Updating' } else { 'Building' }). This takes about 6 to 15 minutes. You can leave this window open and do something else."
    $file = Join-Path ([IO.Path]::GetTempPath()) "touchdown-$([guid]::NewGuid()).pem"; $log = [Collections.Generic.List[string]]::new(); $warn = [Collections.Generic.List[string]]::new(); $at = @{ N = -1 }; $made = $null
    $open  = { param($i) Write-Host "  $($i + 1) of 6  $($steps[$i][0].PadRight(46)) " -NoNewline; $at.N = $i }
    $done  = { Write-Host 'done' -ForegroundColor Green }
    $go    = @{ TenantId = $S.Tenant; SubscriptionId = $S.SubId; IntuneCaPath = $file; ResourceGroup = $S.GroupName }; if (-not $Update) { $go.Location = $S.Region; $go.TimeZone = $S.Zone }; if ($S.TroubleEmail) { $go.TroubleEmail = $S.TroubleEmail }; if ($S.WallTv) { $go.WallTv = $true }; if ($S.AppSearch) { $go.AppSearch = $true }; foreach ($k in $S.Change.Keys) { $go[$k] = $S.Change[$k] }          # left out: the build keeps what is there
    $S.Changed = $true
    try {
        [IO.File]::WriteAllText($file, $S.Pem)
        & $open 0
        Start-TdDeployScript $S.Root $go 3>&1 6>&1 | ForEach-Object {
            if ($_ -is [Management.Automation.WarningRecord]) { $warn.Add($_.Message); $log.Add("WARNING: $($_.Message)"); return }
            if ($_ -isnot [string] -and $_ -isnot [Management.Automation.InformationRecord]) { if ($_.PSObject.Properties['RelayUrl']) { $made = $_ }; return }
            $t = "$_"; $log.Add($t); $t = $t.Trim()
            if ($t -match 'was deleted on') { Write-Host "`n  $t" }          # the build asks something after this
            for ($i = $at.N + 1; $i -lt $steps.Count; $i++) { if ($t -match $steps[$i][1]) { while ($at.N -lt $i) { & $done; & $open ($at.N + 1) } } }
        }
        if (-not $made) { throw 'The build ended without a result.' }
        while ($at.N -lt $steps.Count - 1) { & $done; & $open ($at.N + 1) }; & $done
    }
    catch {
        $log.Add("STOPPED: $($_.Exception.Message)"); $e = Get-TdPlainError $_.Exception.Message
        Write-Host 'FAILED' -ForegroundColor Red
        Format-TdLine '' $e.Plain -Indent 10 | Write-TdText; if ($e.Said) { Format-TdLine '' "Azure says: $($e.Said)" -Indent 10 | Write-TdText }
        Stop-TdSetup $e.Plain -Shown
    }
    finally { Remove-Item $file -Force -ErrorAction SilentlyContinue; Save-TdText $S 'Touchdown-build.txt' $log.ToArray() }
    $S.Made = $made
    $say = @($warn | Where-Object { $_ -notmatch '^Only you can open|^Nobody else' }); if ($say.Count) { Write-Host "`nGood to know"; $say | ForEach-Object { Write-TdCheck (New-TdCheck WARN $_) } }
}

function Add-TdTeamsPlace {
    <# One pasted link, a name and a test. Alerts are never a reason to stop: they can be added later. #>
    param([Parameter(Mandatory)]$S)
    $later = 'You can add it later in the Configurator, under Alerts.'
    Write-Host 'To make a link:'
    Write-Host '  1. In Teams, open the menu (...) next to the channel, then Workflows.'
    Write-Host '  2. Pick "Send webhook alerts to a channel" and follow the steps.'
    Write-Host "  3. Copy the link it gives you.`n"
    while ($true) {
        $link = Read-TdHidden 'Paste the link here (it stays hidden), or press Enter to skip'
        if (-not $link) { Write-Host "  Skipped. $later"; return }
        $why = Get-TdLinkProblem teams $link -New; if (-not $why) { break }; Write-Host "  $why"
    }
    $name = ConvertTo-TdPlaceName "$(Read-Host 'What should this alert place be called? Press Enter for "IT alerts"')"; if (-not $name) { $name = 'IT alerts' }
    try {
        $name = Select-TdAlertName -In @(Get-TdAlert $S.Made.KeyVault $S.Made.Records | Where-Object { $_ }) -Name $name -Kind teams          # never replaces one without asking
        $entry = [ordered]@{ name = $name; kind = 'teams'; url = $link; types = @($script:PlaceTypes | Where-Object { $_ -ne 'daily' }); details = $true; mention = @() }
        $key = Save-TdAlert $S.Made.KeyVault $S.Made.Records $entry; $S.Changed = $true; $S.AlertText = "Teams: $name (no test sent yet)"
        Send-TdTestSoon $S $key
    } catch { $e = Get-TdPlainError $_.Exception.Message; Write-TdCheck (New-TdCheck WARN "$($e.Plain) $(if ($S.AlertText -like "Teams: $name*") { 'The link is saved.' } else { $later })"); return }
    $S.AlertText = "Teams: $name $(Read-TdArrived)"
}

function Send-TdTestSoon {
    <# The relay can still be starting right after the build. #>
    param([Parameter(Mandatory)]$S, [Parameter(Mandatory)][string]$Key)
    for ($n = 1; ; $n++) { try { Send-TdTestAlert $S.Relay $Key; break } catch { if ($n -ge 6) { throw 'The relay did not take the test yet. Send it again in a few minutes, in the Configurator under Alerts.' }; if ($n -eq 1) { Write-Host '  The relay is still starting. Trying again.' }; Start-Sleep 20 } }
    Write-Host '  Saved. A test message is on its way.'
}

function Read-TdArrived {
    if (Read-TdYes 'Did it arrive in Teams?') { return '(the test arrived)' }
    Write-Host '  It can take a minute. If it never comes, the link is the most likely reason. Make a new one in Teams,'
    Write-Host '  then replace it in the Configurator, under Alerts. Setup continues.'
    '(the test was sent, but not seen yet)'
}

function New-TdSetupScript {
    <# Makes the script for Intune. With the checklist that is online when there is one, because that is the one the company uses. #>
    param([Parameter(Mandatory)]$S, [string]$Text)
    $was = Get-TdOnlineFile $S.Made.Records 'builtin.json'; $url = $S.Made.RelayUrl.TrimEnd('/')
    $Text = Set-TdChecklistValue (Read-TdSite $S (Add-TdLinkSite $Text "$($was.Text)")) 'relayUrl' $url
    $before = if ($was) { $was.Text } elseif (Test-TdHigherVersion ($Text | ConvertFrom-Json).version $S.Release) { $Text }          # a file with a higher number was in a script already, and computers keep the higher one
    $v = Get-TdScriptVersion -Release $S.Release -Text $Text -BuiltIn "$before" -BuiltInRelease "$($was.Release)"
    $Text = Set-TdChecklistValue $Text 'version' $v
    $bad = @(Test-TdConfigText $Text "$($S.Root)\touchdown.schema.json" "$($S.Root)\Client\Checks")
    if ($bad.Count) { Stop-TdSetup "The checklist has a problem, so no script was made. $($bad[0])" 'Repair it in the Configurator and publish. Then start Setup again and choose Make the script for Intune again.' }
    $p = New-TdPackage -Text $Text -Root $S.Root -OutputFolder $S.Output -ScriptOnly
    if ($p.Script.TooBig) { Stop-TdSetup "The script is too big for Intune: $([Math]::Ceiling($p.Script.Length / 1KB)) KB, and it has to be less than 200 KB." 'Use a smaller logo or icon in the Configurator and publish. Then start Setup again and choose Make the script for Intune again.' }
    $S.ScriptVersion = $v; $S.Script = $p.Script; $Text
}

function Show-TdScriptStep {
    <# How to add the script, or replace it. Setup never does this itself, and never assigns anything. #>
    param([Parameter(Mandatory)]$S, [switch]$Again)
    Write-TdTitle 'The script for Intune is ready'
    Write-Host "  $($S.Script.FullName)"
    Write-Host "  Touchdown $($S.ScriptVersion), $([Math]::Round($S.Script.Length / 1KB)) KB, not signed (fine for testing)`n"
    if ($Again) {
        Write-Host 'One thing left for you'
        Write-Host '  In Intune, open the platform script "Touchdown", then Properties, Edit, and choose the new file.'
        Write-Host '  Intune then runs it once more on the computers it is assigned to. Computers already in use skip it.'
        Write-Host '  Do you sign your scripts? Then use Build-TouchdownPackage.ps1. See README, "Move to production".'
    } else {
        Write-Host 'Add it in Intune. Setup never assigns anything to computers. You choose them.'
        Write-Host '  1. Intune admin center, Devices, Scripts and remediations, Platform scripts, Add, Windows 10 and later'
        Write-Host '  2. Name: Touchdown'
        Write-Host '  3. Script file: the file above. Its folder opens now.'
        Write-Host '  4. Run this script using the logged on credentials: No'
        Write-Host '     Enforce script signature check: No'
        Write-Host '     Run script in 64 bit PowerShell Host: Yes'
        Write-Host '  5. Assign it to a small group of new test computers.'
    }
    if ($S.Yes) { return }
    [void](Read-Host "`nPress Enter to open Intune in your browser"); Open-TdThing $S.Script.FullName; Open-TdThing 'https://intune.microsoft.com/#view/Microsoft_Intune_DeviceSettings/DevicesMenu/~/overview'
}

function Wait-TdFirstComputer {
    <# Looks every 30 seconds for the first report since Setup started, and says why when a computer is refused. #>
    param([Parameter(Mandatory)]$S)
    Write-TdTitle 'Waiting for the first computer'
    Write-Host 'Set up one test computer with Autopilot now. Press Q to stop waiting. Nothing is lost, and Setup can look again later.'
    Write-Host "  $(Get-TdClock)  Nothing yet. A report shows up here after a few minutes."
    $since = $S.StartUtc.ToString('yyyy-MM-ddTHH:mm:ssZ'); $told = ''; $blind = $false
    for ($n = 1; ; $n++) {
        for ($i = 0; $i -lt 30; $i++) { if (Test-TdStopKey) { Write-Host '  Stopped waiting.'; return }; Start-Sleep 1 }
        try {
            $r = @(Invoke-TdLogQuery $S.Group "TouchdownEvents_CL | where TimeGenerated > datetime($since) and isnotempty(DeviceName) | summarize arg_min(TimeGenerated, DeviceName, Serial) by DeviceId | top 1 by TimeGenerated asc | project DeviceName, Serial")
            if ($r.Count) { $S.FirstText = "$($r[0].DeviceName), at $(Get-TdClock)"; Write-Host "  $(Get-TdClock)  $($r[0].DeviceName) (serial number $($r[0].Serial)) reported in." -ForegroundColor Green; return }
            $x = Get-TdRefused $S.Group $S.StartUtc
            if ($x -and "$($x.Kind)$($x.Issuer)" -ne $told) { $told = "$($x.Kind)$($x.Issuer)"; $t = Get-TdRefusedText $x; Write-Host "  $(Get-TdClock)  A computer was refused: $($t.Why)"; Format-TdLine '' $t.Fix -Indent 11 | Write-TdText }
        } catch { if (-not $blind) { $blind = $true; Write-Host "  $(Get-TdClock)  The history cannot be read now: $((Get-TdPlainError $_.Exception.Message).Plain) Setup keeps trying. You can also watch the live view." } }
        if ($n -eq 60) {
            Write-Host "  $(Get-TdClock)  Still nothing. The most likely reasons:"
            Write-Host '           - The script is not assigned to that computer, or the computer was already in use. Those are skipped.'
            Write-Host "           - A web filter with SSL inspection, like Zscaler. Turn inspection off for $($S.Relay.Name).azurewebsites.net"
            Write-Host '           Setup keeps looking. Press Q to stop.'
        }
    }
}

# ---------------------------------------------------------------- where links in the checklist may go
# Not complete, and it cannot be: these are the well-known ones. Below the first ones anybody can have a name of their own, so only the company's own name there is fine.
$script:SharedSites = 'sharepoint.com', 'service-now.com', 'zendesk.com', 'atlassian.net', 'freshservice.com', 'freshdesk.com', 'github.io', 'gitlab.io', 'pages.dev', 'workers.dev', 'vercel.app', 'netlify.app', 'web.app', 'firebaseapp.com', 'appspot.com', 'run.app', 'herokuapp.com', 'onrender.com', 'fly.dev', 'azurewebsites.net', 'azurestaticapps.net',
    'blob.core.windows.net', 'web.core.windows.net', 'file.core.windows.net', 'azureedge.net', 'azurefd.net', 'trafficmanager.net', 'cloudapp.net', 'cloudapp.azure.com', 'azurecontainerapps.io', 'amazonaws.com', 'cloudfront.net', 'awsapps.com', 'blogspot.com', 'wordpress.com', 'wixsite.com', 'weebly.com', 'myshopify.com', 'notion.site', 'ngrok.io', 'ngrok.app', 'ngrok-free.app', 'trycloudflare.com', 'devtunnels.ms', 'uk.com', 'us.com', 'eu.com', 'de.com', 'co.com'
# On these, anybody can make a page, a form or a file at the same name. A site is always the whole name, so no part of it can be allowed alone.
$script:OpenSites = 'docs.google.com', 'forms.google.com', 'drive.google.com', 'sites.google.com', 'script.google.com', 'storage.googleapis.com', 'forms.gle', 'forms.office.com', 'forms.microsoft.com', 'forms.cloud.microsoft', 'sway.office.com', 'sway.cloud.microsoft', 'onedrive.live.com', '1drv.ms', 'www.dropbox.com', 'dl.dropboxusercontent.com', 'github.com', 'gist.github.com', 'raw.githubusercontent.com', 'www.surveymonkey.com', 'www.jotform.com', 'form.jotform.com', 'www.notion.so', 'medium.com', 'pastebin.com', 'linktr.ee', 'bit.ly', 'tinyurl.com', 't.co'
# Endings where a country gives out names, like co.uk, and a part of a shared name that is the same for many companies, like z6.web.core.windows.net.
$script:PublicEnding = '\A((co|com|net|org|gov|edu|ac|gob|gouv|govt|mil)\.[a-z]{2}|(or|ne|go|ad|gr|lg|ed)\.jp|(or|go|ne|re|pe)\.kr|(me|ltd|plc|nhs|sch|police)\.uk|(asn|id)\.au|(or|gv)\.at|(or|in|go)\.th|(or|go|web|sch|my)\.id|(firm|gen|ind|nic|res)\.in|(school|geek|gen|kiwi|maori|iwi|health|cri)\.nz|(info|biz|waw)\.pl|(asso|nom)\.fr|(web|gen|bel|k12|av|dr)\.tr|idv\.(tw|hk)|(nom|web|law|school)\.za|(k12\.)?[a-z]{2}\.us|(nsw|vic|qld|sa|wa|tas|act|nt)\.(edu|gov)\.au)\z'
$script:SharedPart   = '\A(z[0-9]+\.(web|blob)\.(core\.windows|storage\.azure)\.net|(((north|south|east|west|central)[a-z0-9]*|[a-z]+(north|south|east|west|central)[0-9]?)-[0-9]{2}|scm)\.azurewebsites\.net|([a-z0-9]+\.)?[0-9]+\.azurestaticapps\.net|[a-z0-9]+\.cloudapp\.azure\.com|[a-z0-9]+\.azurecontainerapps\.io|(s3|execute-api)([.-][a-z0-9-]+)*\.amazonaws\.com|[a-z0-9]+\.devtunnels\.ms|([a-z]|[a-z]+-[a-z]+[0-9]+)\.run\.app)\z'

function ConvertTo-TdSite {
    <# Sites the way people type them: "contoso.com, https://help.contoso.com/new". Sites: the clean ones. Problem: what is wrong, in words. #>
    param([string]$Text)
    $good = @(); $why = ''
    foreach ($w in $Text -split '[,;\s]+' | Where-Object { $_ }) {
        $h = (($w -replace '\A(https?://)?(\*\.)?') -split '[/?#:]')[0].TrimEnd('.')
        # Looked at before it is made lower case: a few letters of other alphabets look like a plain one, and some even become one.
        if ($h -cmatch '[^\x00-\x7F]') { $why = "'$w' has a letter that is not a plain one. Write the name with a to z only. For a name with special letters, that is the form that begins with xn--."; continue }
        $h = $h.ToLowerInvariant(); $below = { param($List) $List | Where-Object { $_ -ceq $h -or $_.EndsWith(".$h", [StringComparison]::Ordinal) } | Select-Object -First 1 }
        if ($h.Length -gt 253 -or $h -cnotmatch '\A[a-z0-9-]+(\.[a-z0-9-]+)+\z' -or $h -cmatch '\A[0-9.]+\z') { $why = "'$w' is not a site. Write it like contoso.com." }
        elseif ($o = & $below $script:OpenSites) { $why = "Anybody can make a page, a form or a file at $o$(if ($o -cne $h) { ", and that is part of $h" }). Allowing it would open all of it, not only your own form or file. Leave it out, and link to a page of your own that has the link." }
        elseif ($h -cmatch $script:SharedPart) { $why = "Many companies share $h. Write the whole name of your own, with what stands before it." }
        elseif ($h -cmatch $script:PublicEnding) { $why = "Anybody can get a name that ends in $h. Write only your own, like contoso.$h." }
        elseif ($o = & $below $script:SharedSites) { $why = "Anybody can have a page at $h. Write only your own part, like contoso.$o." }
        elseif ($h -notin $good) { $good += $h }
    }
    if ($good.Count -gt 30) { $why = 'There is room for 30 sites.' }
    [pscustomobject]@{ Sites = $good; Problem = $why }
}

function Get-TdSiteGuess {
    <# The company's own domain, and the sites that the checklist links to now. Sites: what to suggest. Left: the names that are never suggested, because anybody can have a page there. #>
    param([Parameter(Mandatory)]$S, [Parameter(Mandatory)][string]$Text)
    $c = $Text | ConvertFrom-Json; $left = @(); $out = @(if ("$($S.CompanyText)" -match '\(([^()\s]+\.[^()\s]+)\)\z' -and $Matches[1] -notlike '*.onmicrosoft.com') { (ConvertTo-TdSite $Matches[1]).Sites })
    foreach ($l in @($c.brand.ticketUrl; $c.accept.linkUrl; $c.items | ForEach-Object { $_.fix.open }) | Where-Object { "$_" -match '\Ahttps://' }) {
        $x = ConvertTo-TdSite $l; if ($x.Problem) { $left += ($l -split '[/?#]')[2] }
        foreach ($h in $x.Sites) { if (-not @($out | Where-Object { $h -eq $_ -or $h.EndsWith(".$_") }).Count) { $out += $h } }
    }
    [pscustomobject]@{ Sites = $out; Left = @($left | Select-Object -Unique) }
}

function Read-TdSite {
    <# The checklist with the sites its links may go to (linkSites). Asked only when there is no such list yet. Without it, somebody with a stolen admin sign-in could link to any site. #>
    param([Parameter(Mandatory)]$S, [Parameter(Mandatory)][string]$Text)
    if (($Text | ConvertFrom-Json).PSObject.Properties['linkSites']) { return $Text }
    if ($S.Yes) { Write-Host '  Links in the checklist can go to any website. To allow only your own, start Setup without -Yes and make the script again.'; return $Text }
    $g = Get-TdSiteGuess $S $Text; $guess = @($g.Sites)
    Write-Host "`nWhich websites may the checklist send people to?"
    Write-Host 'Other links are then refused, also when somebody steals the sign-in of an admin. contoso.com also allows help.contoso.com.'
    if ($guess.Count) { Write-Host "Suggested: $($guess -join ', ')" }
    if ($g.Left.Count) { Write-Host "Not suggested, because anybody can have a page there: $($g.Left -join ', '). The links that are in the checklist now keep working, but the Configurator refuses new ones." }
    $ask = "$(if ($guess.Count) { 'Press Enter for these, or type your own list' } else { 'Type them' }) with a comma between them, or type any for every website"
    while ($true) {
        $said = "$(Read-Host $ask)".Trim(); if ($said -eq 'any') { Write-Host '  Links can go to any website. Setup asks again the next time it makes the script.'; return $Text }
        $x = if ($said) { ConvertTo-TdSite $said } else { [pscustomobject]@{ Sites = $guess; Problem = '' } }
        if ($x.Problem) { Write-Host "  $($x.Problem)" } elseif ($x.Sites.Count) { break }
    }
    Write-Host "  Links can go to: $($x.Sites -join ', ')"
    Add-TdLinkSite $Text (ConvertTo-Json @{ linkSites = @($x.Sites) })
}

# ---------------------------------------------------------------- when there is no checklist online
function Read-TdStarter {
    <# The starter checklist, with the name and the help desk of the company in it. #>
    param([Parameter(Mandatory)]$S)
    $short = ConvertTo-TdPlaceName $S.Company; $ask = "Your company's name, as people should see it. Press Enter for `"$short`""
    $name = ConvertTo-TdPlaceName "$(Read-Host $ask)"; if (-not $name) { $name = $short }
    do { $said = "$(Read-Host 'Your help desk website, or press Enter for none')".Trim(); $web = ConvertTo-TdHelpDeskUrl $said; if ($said -and -not $web) { Write-Host '  That is not a web address. Write it like https://help.contoso.com' } } until (-not $said -or $web)
    New-TdStarterText -Path "$($S.Root)\touchdown.starter.json" -Company $name -HelpDesk "$web" -RelayUrl $S.Made.RelayUrl -Version $S.Release
}

function Get-TdOwnChecklist {
    <# touchdown.json in this folder, when it is not the example that comes with Touchdown. That one still has CHANGE-ME in it. #>
    param([Parameter(Mandatory)][string]$Root)
    $f = Join-Path $Root 'touchdown.json'; if (-not (Test-Path -LiteralPath $f)) { return }
    $c = try { [IO.File]::ReadAllText($f) | ConvertFrom-Json } catch { }; if ($c -and -not @(Find-TdPlaceholder $c | Where-Object { $_ -ne 'relayUrl' }).Count) { $f }
}

function Read-TdChecklistFile {
    <# The checklist in a file the person names, or nothing. #>
    param([Parameter(Mandatory)]$S)
    $own = Get-TdOwnChecklist $S.Root
    Write-Host "`n  Give the checklist your computers have now: your own touchdown.json, or the script file that is in Intune."
    $said = "$(Read-Host $(if ($own) { 'The file, or press Enter for touchdown.json in this folder' } else { 'The file, or press Enter to go back' }))".Trim().Trim('"')
    $file = if ($said) { if ([IO.Path]::IsPathRooted($said)) { $said } else { Join-Path $S.Root $said } } else { $own }; if (-not $file) { return }
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { Write-Host '  There is no file with that name.'; return }
    try { Get-TdBuiltInText $file } catch { Write-Host '  There is no checklist in that file.' }
}

function Publish-TdFirstChecklist {
    <# Puts a checklist online and makes the script with the same one inside. Gives back false, with the reason on the screen, when it is not right. #>
    param([Parameter(Mandatory)]$S, [Parameter(Mandatory)][string]$Text)
    $was = Get-TdOnlineFile $S.Made.Records 'builtin.json'
    $bad = @(try {
        $Text = Set-TdChecklistValue (Add-TdLinkSite $Text "$($was.Text)") 'relayUrl' $S.Made.RelayUrl.TrimEnd('/'); $rule = "$($S.Root)\touchdown.schema.json", "$($S.Root)\Client\Checks"
        Test-TdConfigText $Text @rule; Test-TdConfigText (ConvertTo-TdOnlineText $Text) @rule $(if ($was) { $was.Text } else { $Text }); Get-TdPictureProblem $Text
    } catch { "The file is not a checklist. $($_.Exception.Message)" })
    if ($bad.Count) { Write-Host '  This checklist cannot go online:'; $bad | Select-Object -Unique -First 5 | ForEach-Object { Format-TdLine '' $_ | Write-TdText }; return $false }
    $S.Changed = $true; $new = New-TdSetupScript $S $Text
    [void](Publish-TdChecklist -Storage $S.Made.Records -Text $new -BuiltInText $new -Release $S.Release)
    Write-Host '  The checklist is online.'; $true
}

function Resolve-TdNoneOnline {
    <# Touchdown was there already, and nothing is online. Computers then use the checklist inside their script, and one that goes online takes its place. So nothing is put online unless the person chooses it.
       Makes the script too, when it is known what has to be inside. #>
    param([Parameter(Mandatory)]$S)
    $built = Get-TdOnlineFile $S.Made.Records 'builtin.json'
    Write-TdTitle 'Your checklist'
    Write-Host 'There is no checklist online. That is fine: your computers use the one inside the script they got from Intune.'
    if ($S.Yes) { Write-Host 'Setup changed nothing about that. To put a checklist online, start Setup without -Yes.' }
    else {
        Write-Host 'You can keep it that way. Or put a checklist online, and change it in the Configurator from then on.'
        Write-Host "New computers then switch to the one online within about 15 minutes.`n"
        $do = @(if ($built) { @{ Do = 'built'; Text = 'Put the checklist from the last script online' } }; @{ Do = 'file'; Text = 'Put a checklist from a file online' }; @{ Do = 'starter'; Text = 'Put the starter checklist online. It has four apps and no policy' })
        while ($true) {
            for ($i = 0; $i -lt $do.Count; $i++) { Write-Host "  $($i + 1). $($do[$i].Text)" }
            $n = Read-TdNumber $do.Count 'to keep it that way'; if (-not $n) { break }
            $text = switch ($do[$n - 1].Do) {
                'built' { $built.Text }
                'file' { Read-TdChecklistFile $S }
                'starter' {
                    Write-Host "`n  Be careful. The starter checklist takes the place of your own one:" -ForegroundColor Yellow
                    Write-Host '  New computers switch to it within about 15 minutes. They then show only Company Portal, OneDrive,'
                    Write-Host '  Microsoft 365 Apps and Teams. Your own steps and your policy are gone from the window.'
                    if (Read-TdYes 'Put the starter checklist online?') { Read-TdStarter $S }
                }
            }
            if ($text -and (Publish-TdFirstChecklist $S $text)) { return }
            Write-Host ''
        }
        Write-Host '  It stays that way. Nothing was put online.'
    }
    if ($built) { $S.Changed = $true; [void](Publish-TdSetupScript $S $built.Text); Write-Host '  The new script has the same checklist inside as the last one.'; return }
    Write-Host "`nNo new script was made, because Setup does not know the checklist inside yours. The script you have keeps working."
    Write-Host 'To make a new one, put your own checklist in touchdown.json in this folder and run this in PowerShell 7:'
    Write-Host "  .\Build-TouchdownPackage.ps1 -RelayUrl $($S.Made.RelayUrl.TrimEnd('/'))"
}

# ---------------------------------------------------------------- the roads
function Test-TdAnyReport { param([Parameter(Mandatory)]$S) try { [bool]@(Invoke-TdLogQuery $S.Group 'TouchdownEvents_CL | take 1 | project RunId').Count } catch { $_.Exception.Message -notmatch '\(HTTP 404\)' } }          # when nobody can tell, it counts as yes. 404: there is no history yet

function Get-TdSetupState {
    <# How far Touchdown is. code and checklist: a first setup by Setup stopped there. broken: Touchdown was there, and some of its code is not. done: it is there.
       Setup marks the resource group before its first build, and takes the mark away when the checklist is online. Only that mark, with no report of a computer yet, means "stopped halfway".
       "Nothing online" does not: with Deploy-TouchdownRelay.ps1 that is normal. #>
    param([Parameter(Mandatory)]$S)
    $half = (Get-TdGroupMark $S.Group) -eq 'started' -and -not (Test-TdAnyReport $S)
    foreach ($a in 'relay', 'live') { $f = Invoke-Arm GET "$($S.Group)/providers/Microsoft.Web/sites/touchdown-$a-$($S.Suffix)/functions?api-version=2023-12-01" -Allow 400, 404, 409, 502, 503; if ($f.Code -ne 200 -or -not @($f.Data.value).Count) { return $(if ($half) { 'code' } else { 'broken' }) } }
    # Closed is normal: Setup takes its access away at the end. Nobody said yes to anything yet, so it does not open it here. What comes next looks again.
    $S.Online = try { Get-TdOnlineFile $S.Made.Records 'touchdown.json' } catch { if ($_.Exception.Message -notmatch '\(HTTP 403\)') { throw } }
    if (-not $half -or $S.Online) { 'done' } elseif (Test-TdHigherVersion $S.Release $S.Now) { 'code' } else { 'checklist' }
}

function Start-TdFirstRun {
    <# From the questions to the summary. State: where a run before this one stopped. #>
    param([Parameter(Mandatory)]$S, [string]$State)
    $was = $false          # was a Touchdown here before, that Setup did not begin itself?
    if ($State -ne 'checklist') {
        Select-TdPlace $S; Read-TdExtra $S
        $was = $State -ne 'code' -and @($S.There | Where-Object Name -ne "touchdownrec$($S.Suffix)").Count -and (Get-TdGroupMark $S.Group) -ne 'started'          # with only the storage of the policy records, it was removed before
        Test-TdBeforeBuild $S
        $plan = @(Get-TdPlanText $S); Save-TdText $S 'Touchdown-plan.txt' $plan; Write-Host ''; $plan | Write-TdText
        Write-Host "This list is saved as Output\Touchdown-plan.txt, for your security team.`n"
        if (-not (Read-TdYes 'Build it now?')) { Stop-TdSetup 'You chose not to build.' 'Start Setup again when you are ready.' }
        if (-not $was) { Set-TdFirstMark $S }
        Invoke-TdBuild $S; if ($was) { Set-TdGroupMark $S.Group '' }; [void](Open-TdAccess $S)
    }
    elseif (-not (Open-TdAccess $S -Ask)) { Stop-TdSetup 'Without that access, Setup cannot put the checklist online.' 'Start Setup again when you are ready.' }

    Write-TdTitle 'Alerts in Teams'
    $S.AlertText = 'none yet. Add them in the Configurator, under Alerts.'
    $have = @(try { Get-TdAlert $S.Made.KeyVault $S.Made.Records | Where-Object { $_ } } catch { })
    if ($have.Count) { $S.AlertText = @($have | ForEach-Object name) -join ', '; Write-Host "  There are alert places already: $($S.AlertText)." }
    else { Write-Host "You can skip this now and add it later in the Configurator, under Alerts.`n"; Add-TdTeamsPlace $S }

    Write-TdTitle 'The checklist people see'
    $S.Online = Get-TdOnlineFile $S.Made.Records 'touchdown.json'
    if ($S.Online) { $S.Changed = $true; [void](Publish-TdSetupScript $S $S.Online.Text); Write-Host '  There is a checklist online already. It stays as it is.' }
    elseif ($was) { Resolve-TdNoneOnline $S }
    else {
        $text = (Get-TdOnlineFile $S.Made.Records 'builtin.json').Text          # Setup stopped right before it was online
        if (-not $text) {
            Write-Host 'It starts with Company Portal, OneDrive, Microsoft 365 Apps and Teams.'
            Write-Host "Apps, wording, logo and a policy are changed later in the Configurator. No new script is needed for that.`n"
            $text = Read-TdStarter $S
        }
        $S.Changed = $true; $text = New-TdSetupScript $S $text
        [void](Publish-TdChecklist -Storage $S.Made.Records -Text $text -BuiltInText $text -Release $S.Release)
        Write-Host '  The checklist is online.'
    }
    Set-TdGroupMark $S.Group ''
    Close-TdAccess $S          # everything is online, and the waiting can take long
    if ($S.Script) { Show-TdScriptStep $S }
    Wait-TdFirstComputer $S
    $sum = @(Get-TdSummaryText $S); Save-TdText $S 'Touchdown-summary.txt' $sum; Write-Host ''; $sum | Write-TdText
    Write-Host 'This summary is saved as Output\Touchdown-summary.txt.'
    [void](Read-Host "`nPress Enter to open the live view"); Open-TdThing $S.Made.LiveView
}

function Set-TdFirstMark {
    <# The mark that a first setup by Setup begins. Setup makes the group for it when there is none, with the tag that lets Touchdown.Remove.ps1 see that the group may go too. #>
    param([Parameter(Mandatory)]$S)
    $S.Changed = $true
    if ($S.GroupThere) { Set-TdGroupMark $S.Group 'started'; return }
    try { [void](Invoke-Arm PUT "$($S.Group)?api-version=2021-04-01" @{ location = $S.Region; tags = @{ 'made-by' = 'Touchdown'; 'touchdown-setup' = 'started' } }); $S.GroupThere = $true } catch { }          # the build tries again, and says what is wrong
}

function Assert-TdNoQuestion {
    <# With -Yes nobody is there to answer. The build has two questions, so this stops before anything is changed when one would come. #>
    param([Parameter(Mandatory)]$S, [Parameter(Mandatory)][hashtable]$Now)
    $run = "Run this and answer the question: .\Start-TouchdownSetup.ps1 -Update -TenantId $($S.Tenant) -ResourceGroup $($S.GroupName)"
    $odd = @(Get-TdUnknownSetting -TemplateText ([IO.File]::ReadAllText("$($S.Root)\Azure\azuredeploy.json")) -Name $Now.settingNames)
    if ($odd.Count) { Stop-TdSetup "Somebody added app settings in Azure that Touchdown does not know: $($odd -join ', '). An update removes them, and Setup does not do that without asking." "Write down their values if you need them. $run" }
    if ("touchdown-$($S.Suffix)" -notin $S.There.Name -and (Get-TdDeletedVault -Subscription $S.SubPath -Name "touchdown-$($S.Suffix)" 3>$null)) { Stop-TdSetup "The Key Vault touchdown-$($S.Suffix) was deleted. An update brings it back, and Setup does not do that without asking." $run }
}

function Publish-TdSetupScript {
    <# Makes the script from a checklist that is online, and saves what is inside it for the Configurator. #>
    param([Parameter(Mandatory)]$S, [Parameter(Mandatory)][string]$Text)
    $new = New-TdSetupScript $S $Text; Publish-TdBuiltIn -Storage $S.Made.Records -Text $new -Release $S.Release; $new
}

function Stop-TdOlder { param([Parameter(Mandatory)]$S) Stop-TdSetup "Azure has Touchdown $($S.Now), and this folder has the older $($S.Release). Setup does not go back to an older version." 'Download the newest Touchdown and start Setup from that folder.' }

function Start-TdUpdate {
    param([Parameter(Mandatory)]$S)
    $same = $S.Now -eq $S.Release; $from = if ($S.Now) { " from $($S.Now)" } else { '' }
    if ($S.Now -and (Test-TdHigherVersion $S.Now $S.Release)) { Stop-TdOlder $S }
    $S.There = @(Get-TdPlace -Group $S.Group -Suffix $S.Suffix); $S.GroupThere = $true
    Test-TdBeforeBuild $S -Update
    $set = Get-TdOptionNow $S; if ($S.Yes) { Assert-TdNoQuestion $S $set }
    $keep = @(Get-TdKeptText (Select-TdDeploySetting -Now $set)); $opt = Get-TdOptionText $set
    if (-not $S.Yes) { Read-TdChange $S $set }
    Write-TdTitle $(if ($same) { "Repair Touchdown $($S.Release)" } else { "Update Touchdown$from to $($S.Release)" })
    Write-Host "`nStays as it is"
    Write-Host "  Your checklist$(if ($S.Online) { " (published $(Get-TdDayText $S.Online.Modified))" }), alerts, people, policy records and history"
    Write-Host "  Region, time zone, and what you changed in Azure$(if ($keep.Count) { ':' })"; $keep | ForEach-Object { Write-Host "    $_" }
    foreach ($k in $opt.Keys) { if (-not $S.Change.ContainsKey($k)) { Write-Host "  $($script:OptionName[$k]): $($opt[$k])" } }
    Write-Host "`nChanges"
    foreach ($k in $opt.Keys) { if ($S.Change.ContainsKey($k)) { Write-Host "  $($script:OptionName[$k]): from $($opt[$k]) to $(Get-TdChangeText $S.Change[$k])" } }
    if ($set.troubleAlarmNew -and $S.Change['TroubleEmail'] -ne 'off') { Write-Host "  $script:TdAlarmText" }
    if ($S.Change['WallTv']) { Write-Host '  /tv, /tv-code and /tv-data then open without a Microsoft sign-in' }
    if ($S.Change['AppSearch']) { Write-Host '  The live view may then read all apps in Intune, with their settings, install commands and who they are assigned to. Read only' }
    Write-Host '  The code of the relay and the live view'
    Write-Host "  The script for Intune is made again, $(if ($S.Online) { 'with your online checklist inside' } else { 'if Setup can find your checklist' })"
    Write-Host "  Your account can open the checklist and the alerts while Setup runs. That access is taken away at the end.`n"
    if (-not $S.Yes -and -not (Read-TdYes $(if ($same) { 'Repair now?' } else { 'Update now?' }))) { Stop-TdSetup "You chose not to $(if ($same) { 'repair' } else { 'update' })." 'Start Setup again when you are ready.' }
    Invoke-TdBuild $S -Update; Set-TdGroupMark $S.Group ''; [void](Open-TdAccess $S)
    $S.Online = Get-TdOnlineFile $S.Made.Records 'touchdown.json'
    if ($S.Online) { [void](Publish-TdSetupScript $S $S.Online.Text) } else { Resolve-TdNoneOnline $S }
    Close-TdAccess $S
    Write-Host "`n$(if ($same) { "Touchdown $($S.Release) is repaired." } else { "Updated to $($S.Release)." })" -ForegroundColor Green
    if ($S.Change.Count) {
        # What Azure has now, not what was asked: the build leaves something off when it is not safe or not ready.
        $new = Get-TdOptionText (Get-TdOptionNow $S)
        foreach ($k in $opt.Keys) { if ($S.Change.ContainsKey($k)) { $ok = $new[$k] -eq (Get-TdChangeText $S.Change[$k]); Write-TdCheck (New-TdCheck $(if ($ok) { 'OK' } else { 'WARN' }) "$($script:OptionName[$k]): $($new[$k])$(if (-not $ok) { '. That is not what you chose. See "Good to know" above' })") } }
        if ($S.Change['WallTv'] -and $new.WallTv -eq 'on') { Write-Host "  To add a TV, open $($S.Made.LiveView -replace '/live\z')/wall-tvs" }
        if ($S.Change['AppSearch'] -and $new.AppSearch -eq 'on') { Write-Host '  It can take some hours before the Configurator shows your apps. Until then it says so.' }
    }
    if ($S.Script) { Show-TdScriptStep $S -Again }
}

function Start-TdAlertMenu {
    param([Parameter(Mandatory)]$S)
    $set = Get-TdRelaySetting $S.Relay; $S.Made.KeyVault = $set.TOUCHDOWN_VAULT; $S.Made.Records = $set.TOUCHDOWN_RECORDS
    if (-not (Open-TdAccess $S -Ask)) { Stop-TdSetup 'Without that access, Setup cannot open the alert places.' 'You can also add and test alerts in the Configurator, under Alerts.' }
    $have = @(Get-TdAlert $S.Made.KeyVault $S.Made.Records | Where-Object { $_ })
    Write-TdTitle 'Add or test alerts'
    Write-Host '  1. Add a Teams channel'
    for ($i = 0; $i -lt $have.Count; $i++) { Write-Host "  $($i + 2). Send a test to $($have[$i].name)" }
    Write-Host '  Slack is added in the Configurator, under Alerts. Email is added with Azure\Add-TouchdownAlerts.ps1.'
    $n = Read-TdNumber ($have.Count + 1) 'to leave'; if (-not $n) { return }
    if ($n -eq 1) { Write-Host ''; Add-TdTeamsPlace $S; return }
    try { Send-TdTestAlert $S.Relay (Get-TdAlertKey $have[$n - 2]) } catch { Stop-TdSetup "The relay did not take the test. $((Get-TdPlainError $_.Exception.Message).Plain)" 'Start Setup again and choose Check that everything works.' }
    Write-Host "  The test is on its way to $($have[$n - 2].name). It should show up within a minute."
}

function Show-TdHealth {
    <# Shows the list, saves it, and gives back the exit code. #>
    param([Parameter(Mandatory)]$S)
    $open = Open-TdAccess $S -Ask
    Write-Host "`nChecking. This takes about a minute$(if ($S.Access) { ', or a few when Azure is slow with the access' })."
    if (-not $open) { Write-Host 'What is closed for your account is a WARN below.' }
    $all = @(Get-TdHealth -Relay $S.Relay -Root $S.Root); $title = "$($S.Company), $($S.GroupName)"
    $c = @{ '  FAIL' = 'Red'; '  WARN' = 'Yellow' }; Write-Host ''
    Get-TdHealthText $all $title | ForEach-Object { $a = @{}; foreach ($k in $c.Keys) { if ($_.StartsWith($k)) { $a.ForegroundColor = $c[$k] } }; Write-Host $_ @a }
    Save-TdText $S 'Touchdown-check.txt' (@("Checked $([DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm')) UTC", '') + @(Get-TdHealthText $all $title -NoNames)); Write-Host 'Saved as Output\Touchdown-check.txt.'
    [int][bool]@($all | Where-Object Mark -eq 'FAIL').Count
}

function Start-TdRemove {
    <# The removing itself is in Touchdown.Remove.ps1, with its own questions. #>
    param([Parameter(Mandatory)]$S)
    Close-TdAccess $S          # it opens and closes its own
    if (@(Invoke-TdRemoval $S)[-1]) { 0 } else { 1 }
}

function Read-TdHalfRemoved {
    <# Says that Touchdown is only partly there, and asks what to do. 1: finish removing it. 2: build it again. 0: leave. #>
    param([Parameter(Mandatory)]$S, [string[]]$Left)
    Write-Host "`nTouchdown in $($S.Company) is only partly there. Most likely, somebody began to remove it and that stopped halfway."
    if ($Left.Count) { Format-TdLine '' "Still in the group $($S.GroupName) in $($S.Subscription): $($Left -join ', ')." -Indent 2 | Write-TdText } else { Write-Host "  The group $($S.GroupName) in $($S.Subscription) is still there." }
    Write-Host "`n  1. Finish removing it"
    Write-Host '  2. Build it again'
    Read-TdNumber 2 'to leave'
}

function Start-TdTalk {
    <# The whole conversation. Gives back the exit code. #>
    param([Parameter(Mandatory)]$S, [string]$Go)
    Write-Host "Touchdown setup $($S.Release)" -ForegroundColor Cyan
    if ($S.Yes -and ($Go -notin 'check', 'update' -or -not $S.Tenant)) { Stop-TdSetup '-Yes only works together with -TenantId, and with -Check or -Update.' 'Start Setup without -Yes to answer the questions yourself.' }
    if ($Go -ne 'check') { Write-Host 'Nothing is changed until you say yes.' }
    Test-TdComputer $S; Connect-TdCompany $S
    $S.LocalZone = Get-TdLocalZone
    $relay = Select-TdSetupRelay $S $Go
    if (-not $relay) {
        if ($Go) { Stop-TdSetup "There is no Touchdown in the subscriptions of $($S.Company) that you can see." 'Start Setup without a switch to make one, or sign in with another account.' }
        # Parts without a relay: a removal that stopped halfway, or a first setup that did. The second one has the mark of Setup, and just goes on.
        $left = @(Find-TdLeftover $S | Where-Object { $_.Half -and (Get-TdGroupMark $_.Group) -ne 'started' })
        if ($left.Count) {
            $one = if ($left.Count -gt 1) { Read-TdChoice 'There is more than one group with parts of Touchdown. Which one?' $left { "$(($_.Group -split '/')[-1]) in $($_.Subscription)" } } else { $left[0] }
            Set-TdRelayOf $S $one
            switch (Read-TdHalfRemoved $S $one.Left) { 0 { return 0 } 1 { return Start-TdRemove $S } }
        }
        Start-TdFirstRun $S; return 0
    }
    Set-TdRelayOf $S $relay
    if ($Go -eq 'check') { return Show-TdHealth $S }
    if ($Go -eq 'remove') { return Start-TdRemove $S }
    $S.Now = [string](Get-TdArmProperty "$($relay.Id)/config/appsettings/list?api-version=2023-12-01" -Method POST).TOUCHDOWN_VERSION
    if (-not $Go -and (Get-TdGroupMark $S.Group) -eq 'removing') { switch (Read-TdHalfRemoved $S @((Get-TdPlace -Group $S.Group -Suffix $S.Suffix).Name)) { 0 { return 0 } 1 { return Start-TdRemove $S } 2 { Start-TdUpdate $S; return 0 } } }
    $state = Get-TdSetupState $S
    if ($state -in 'code', 'checklist') {
        if ($S.Yes) { Stop-TdSetup 'The first setup of Touchdown did not finish.' 'Start Setup without -Yes to finish it.' }
        if (Test-TdHigherVersion $S.Now $S.Release) { Stop-TdOlder $S }
        Write-Host "`nTouchdown is in $($S.Company) already, but the setup did not finish. Setup continues where it stopped."
        Start-TdFirstRun $S $state; return 0
    }
    if ($state -eq 'broken' -and -not $Go) { Write-Host "`nTouchdown is in $($S.Company) already, but some of its code is missing in Azure. An update repairs that." }
    if ($Go -eq 'update' -or $state -eq 'broken') { Start-TdUpdate $S; return 0 }

    Write-Host "`nTouchdown$(if ($S.Now) { " $($S.Now)" }) is in $($S.Company): group $($S.GroupName), $($relay.Location). This folder has $($S.Release).`n"
    Write-Host "  1. $(if ($S.Now -eq $S.Release) { 'Repair: build everything again' } else { "Update to $($S.Release)" }), or change digital signage, own address or email about problems"
    Write-Host '  2. Check that everything works'
    Write-Host '  3. Add or test alerts'
    Write-Host '  4. Make the script for Intune again'
    Write-Host '  5. Remove Touchdown'
    switch (Read-TdNumber 5 'to leave') {
        1 { Start-TdUpdate $S }
        2 { return Show-TdHealth $S }
        3 { Start-TdAlertMenu $S }
        4 {
            if (Test-TdHigherVersion $S.Release $S.Now) { Write-Host "`nAzure has an older Touchdown than this folder, and the new script needs the new one. So Setup updates Azure first."; Start-TdUpdate $S; return 0 }
            if (-not (Open-TdAccess $S -Ask)) { Stop-TdSetup 'Without that access, Setup cannot read the checklist that goes into the script.' 'Start Setup again when you are ready.' }
            $S.Online = Get-TdOnlineFile $S.Made.Records 'touchdown.json'
            if ($S.Online) { $S.Changed = $true; [void](Publish-TdSetupScript $S $S.Online.Text) } else { Resolve-TdNoneOnline $S }
            Close-TdAccess $S; if ($S.Script) { Show-TdScriptStep $S -Again }
        }
        5 { return Start-TdRemove $S }
    }
    0
}

function Start-TdSetup {
    <# Runs the conversation. Whatever goes wrong ends in a plain sentence, what to do next, and whether something was changed. Gives back the exit code. #>
    param([Parameter(Mandatory)][string]$Root, [string]$Go, [string]$TenantId, [string]$ResourceGroup, [string]$Location, [string]$TimeZone, [string]$Output, [switch]$Yes)
    $S = [pscustomobject]@{
        Root = $Root; Output = $(if ($Output) { $Output } else { Join-Path $Root 'Output' }); Release = (Get-TdRelease $Root); Yes = [bool]$Yes; StartUtc = [DateTime]::UtcNow; Changed = $false
        Tenant = $TenantId; Company = ''; CompanyText = ''; GivenGroup = $ResourceGroup; GivenRegion = $Location; GivenZone = $TimeZone; LocalZone = ''; Zone = ''; Region = ''; RegionText = ''
        SubId = ''; Subscription = ''; SubPath = ''; Group = ''; GroupName = ''; GroupThere = $false; There = @(); Suffix = ''; Relay = $null; Made = $null; Pem = ''; Now = ''
        Online = $null; Access = $false; Script = $null; ScriptVersion = ''; TroubleEmail = ''; WallTv = $false; AppSearch = $false; Change = @{}; AlertText = ''; FirstText = ''
    }
    try { @(Start-TdTalk $S $Go)[-1] }
    catch {
        $e = $_.Exception
        if (-not $e.Data['shown']) {
            Write-Host ''
            if ($e.Data['td']) { $why = $e.Message } else { $x = Get-TdPlainError $e.Message; $why = "$($x.Plain)$(if ($x.Said) { " Azure says: $($x.Said)" })" }
            Format-TdLine 'STOP' ($why -replace '\s*Nothing was changed\.') | ForEach-Object { Write-Host $_ -ForegroundColor Red }
            $next = if ($e.Data['next']) { $e.Data['next'] } elseif (-not $e.Data['td']) { 'Start Setup again. If it stops at the same place, show this text to the person who gave you Touchdown.' }
            if ($next) { Format-TdLine '' $next | Write-TdText }
        }
        Write-Host $(if ($S.Changed) { "`nWhat was made so far stays, and is safe to leave. Start Setup again to continue from here." } else { "`nNothing was changed." })
        1
    }
    finally { Close-TdAccess $S }
}
