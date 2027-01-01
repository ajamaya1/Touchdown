# A pretend person, Azure, Entra and Intune for the tests of Setup and of the health check. Loaded after the real files, so these take the place of everything that reaches out.
# $script:Screen has every line that was shown, with the answers. $script:Writes has everything that would change something.
$fakeCompany = 'aaaaaaaa-0000-0000-0000-000000000001'; $fakeSub = 'bbbbbbbb-0000-0000-0000-000000000001'; $fakeSub2 = 'bbbbbbbb-0000-0000-0000-000000000002'
# The release of this folder, so that a new number needs no change in the tests. fakeRelX is for a pattern.
$fakeRel = (Get-Content "$root\VERSION" -TotalCount 1).Trim(); $fakeRelX = [regex]::Escape($fakeRel)
$fakeStart = "2027_01_01_x_docker.log:`n$([DateTime]::UtcNow.AddHours(-3).ToString('yyyy-MM-ddTHH:mm:ss')).1234567Z Site startup probe succeeded after 58.7 seconds."
$fakeLink = 'https://prod-00.westeurope.logic.azure.com/workflows/abc/triggers/manual/paths/invoke?sig=SECRETLINK'

function New-FakeCa {
    param([int]$Days = 1800, [string]$Name = 'Microsoft Intune Root Certification Authority')
    $k = [Security.Cryptography.RSA]::Create(2048)
    [Security.Cryptography.X509Certificates.CertificateRequest]::new("CN=$Name", $k, 'SHA256', [Security.Cryptography.RSASignaturePadding]::Pkcs1).CreateSelfSigned([DateTimeOffset]::UtcNow.AddDays(-4000), [DateTimeOffset]::UtcNow.AddDays($Days)).ExportCertificatePem()
}
if (-not $global:TdFakePem) { $global:TdFakePem = New-FakeCa }

function Reset-Fake {
    <# A company with two subscriptions and nothing of Touchdown. The person is Owner and Global Administrator, and this computer is in Intune. #>
    param([string[]]$Answer = @(), [switch]$Installed, [switch]$Locked, [string]$Version = '1.1.9')
    $script:Screen = [Collections.Generic.List[string]]::new(); $script:Half = ''; $script:Writes = [Collections.Generic.List[string]]::new(); $script:Opened = @(); $script:Answers = [Collections.Generic.Queue[string]]::new([string[]]$Answer); $script:SignIns = @(); $script:Locked = $Locked -or -not $Installed; $script:Right = $false; $script:RightLog = @()
    $script:Module = 'ok'; $script:Companies = @(@{ Id = $fakeCompany; Name = 'Contoso'; Domain = 'contoso.com'; Who = 'sam@contoso.com' }); $script:Zone = 'Europe/Amsterdam'; $script:Pem = $global:TdFakePem; $script:PcCompany = $fakeCompany; $script:Stop = 0; $script:Polls = 0
    $script:Subs = @(@{ id = "/subscriptions/$fakeSub"; subscriptionId = $fakeSub; displayName = 'Contoso Production'; state = 'Enabled'; tenantId = $fakeCompany }, @{ id = "/subscriptions/$fakeSub2"; subscriptionId = $fakeSub2; displayName = 'Contoso Test'; state = 'Enabled'; tenantId = $fakeCompany })
    $script:Rights = @(@{ actions = @('*'); notActions = @() }); $script:GroupRights = $null; $script:Off = @('Microsoft.Web'); $script:Roles = @(@{ displayName = 'Global Administrator'; roleTemplateId = '62e90394-69f5-4237-9190-012177145e10' }); $script:Taken = @(); $script:GoneVault = $null
    $script:Things = @(); $script:GroupThere = $false; $script:Code = $false; $script:Settings = @{}; $script:Blobs = @{}; $script:Places = @(); $script:Tests = @(); $script:SaveFails = 0; $script:Queues = @{}; $script:CertOn = $true
    $script:Deploys = @(); $script:DeployFails = @(); $script:DeployWarns = @(); $script:Report = @{ DeviceName = 'LAPTOP-7F3K'; Serial = '5CG1234567' }; $script:Refuse = $null; $script:Last = @{ Last = [DateTime]::UtcNow.AddHours(-2).ToString('o'); Setups = 14; Failed = 1 }
    $script:Web = @{ relay = 403; live = 401 }; $script:IntuneScripts = $null; $script:InApp = @('id-sam'); $script:AppRights = @{ relay = @('read', 'tags'); live = @() }; $script:AppRefused = $false; $script:AppAnswer = ''; $script:LeftRights = @(); $script:StartLog = @{ relay = $fakeStart; live = $fakeStart }; $script:RecordLocks = @(); $script:OpenPaths = ''; $script:Dns = @{}; $script:DnsTxt = @{}; $script:DnsJson = $false; $script:TvRefused = $false; $script:Dead = @(); $script:Behind = @(); $script:NotThere = @(); $script:NewAlarm = $false; $script:TroubleEmail = 'it@contoso.com'; $script:Tags = @{}; $script:NoTags = $false; $script:Ran = $false; $script:Runs = $null; $script:MoreSettings = @{}; $script:People = @(@{ name = 'sam@contoso.com'; id = 'id-sam'; kind = 'user'; role = 'admin' })
    if ($Installed) {
        $script:Sfx = Get-TdSuffix $fakeSub2 'rg-touchdown'; Set-FakeBuilt $Version; $script:Off = @()
        $c = New-TdStarterText -Path "$root\touchdown.starter.json" -Company 'Contoso' -HelpDesk 'https://help.contoso.com' -RelayUrl "https://touchdown-relay-$script:Sfx.azurewebsites.net" -Version '1.1.9'
        Set-FakeBlob 'touchdown.json' ($c -replace 'Finishing your setup', 'Almost there') ; Set-FakeBlob 'builtin.json' $c '1.1.9'; Set-FakeBlob 'access.json' (@{ people = $script:People } | ConvertTo-Json -Depth 5)
        $script:Places = @([pscustomobject]@{ id = 'teams-it'; name = 'IT alerts'; kind = 'teams' })
    }
}
function Set-FakeBuilt { param([string]$Version) $script:GroupThere = $true; $script:Code = $true; $script:Things = @("touchdown-relay-$script:Sfx", "touchdown-live-$script:Sfx", "touchdownrec$script:Sfx", "touchdown$script:Sfx", "touchdown-$script:Sfx", 'touchdown-logs', 'touchdown-plan'); $script:Settings = @{ TOUCHDOWN_VERSION = $Version; TOUCHDOWN_TIMEZONE = 'Europe/Amsterdam'; TOUCHDOWN_INTUNE_CA = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($global:TdFakePem)); TOUCHDOWN_VAULT = "touchdown-$script:Sfx"; TOUCHDOWN_RECORDS = "touchdownrec$script:Sfx" } }
function Set-FakeBlob { param([string]$Name, [string]$Text, [string]$Release) $script:Blobs[$Name] = [pscustomobject]@{ Bytes = [Text.Encoding]::UTF8.GetBytes($Text); ETag = "`"$([guid]::NewGuid())`""; Release = $Release; Modified = [DateTime]'2026-12-28T09:00:00Z' } }
function Get-FakeText { param([string]$Name) if ($script:Blobs[$Name]) { [Text.Encoding]::UTF8.GetString($script:Blobs[$Name].Bytes) } }
function Get-FakeType { param([string]$Name) switch -Regex ($Name) { '^touchdown-(relay|live)-' { return 'Microsoft.Web/sites' } '-plan$' { return 'Microsoft.Web/serverfarms' } '-logs$' { return 'Microsoft.OperationalInsights/workspaces' } '^touchdown-' { return 'Microsoft.KeyVault/vaults' } default { return 'Microsoft.Storage/storageAccounts' } } }
function Get-Shown { ($script:Screen -join "`n") + $script:Half }

# ---------------------------------------------------------------- the person and the screen
function Write-Host { param([Parameter(Position = 0)]$Object = '', $ForegroundColor, [switch]$NoNewline) $t = $script:Half + "$Object"; if ($NoNewline) { $script:Half = $t } else { $script:Half = ''; foreach ($l in $t -split "`n") { $script:Screen.Add($l) } } }
# The question about the websites has its own answers, so the lists of answers stay the same everywhere else. None left: any.
$script:SiteAnswers = [Collections.Generic.Queue[string]]::new()
# So does the question of a first run about looking up apps. Nothing said: Enter, and that is no.
$script:AppAnswer = ''
function Read-Host { param([Parameter(Position = 0)][string]$Prompt, [switch]$AsSecureString) if ($Prompt -match 'type any for every website') { $a = if ($script:SiteAnswers.Count) { $script:SiteAnswers.Dequeue() } else { 'any' }; $script:Screen.Add("${Prompt}: $a"); return $a }; if ($Prompt -match 'Turn looking up apps on') { $script:Screen.Add("${Prompt}: $script:AppAnswer"); return $script:AppAnswer }; if (-not $script:Answers.Count) { throw "Nobody answers: $Prompt" }; $a = $script:Answers.Dequeue(); foreach ($l in "$($script:Half)${Prompt}: $a" -split "`n") { $script:Screen.Add($l) }; $script:Half = ''; $a }
function Read-TdHidden { param($Ask) if (-not $script:Answers.Count) { throw "Nobody answers: $Ask" }; $a = $script:Answers.Dequeue(); $script:Screen.Add("${Ask}: $('*' * [Math]::Min(12, $a.Length))"); $a }
function Open-TdThing { param($What) $script:Opened += $What }
function Test-TdStopKey { $script:Polls++; $script:Stop -and $script:Polls -ge $script:Stop }
function Start-Sleep { }
function Get-AzContext { [pscustomobject]@{ Tenant = [pscustomobject]@{ Id = $fakeCompany } } }
function Get-TdClock { '9:18 AM' }
function Get-TdLocalZone { $script:Zone }

# ---------------------------------------------------------------- this computer and the sign-in
function Test-TdAzModule { $script:Module }
function Install-TdAzModule { $script:Writes.Add('module'); $script:Module = 'ok' }
function Get-TdMissingFile { }
function Get-TdRelease { $fakeRel }
function Get-TdLocalCa { $script:Pem }
$realLocalCompany = ${function:Get-TdLocalCompany}          # the tests try the real one on a key of their own
function Get-TdLocalCompany { $script:PcCompany }
function Connect-TdSetup { param($Tenant, [switch]$Saved) $n = [Math]::Min($script:SignIns.Count, $script:Companies.Count - 1); $script:SignIns += "$Tenant"; $script:At = $script:Companies[$n]; if ($Tenant -and $Tenant -ne $script:At.Id) { throw "You signed in to another company ($($script:At.Id)). Nothing was changed." }; [pscustomobject]@{ Account = [pscustomobject]@{ Id = $script:At.Who }; Tenant = [pscustomobject]@{ Id = $script:At.Id } } }
function Set-TdSubscription { }

# ---------------------------------------------------------------- Azure
. "$PSScriptRoot\DnsFake.ps1"; ${function:Find-TdTxtRecord} = ${function:Find-FakeTxt}
function Invoke-AzRestMethod {
    param($Method = 'GET', $Path, $Uri, $Payload)
    $say = { param($Code, $Data) [pscustomobject]@{ StatusCode = $Code; Content = ($Data | ConvertTo-Json -Depth 40) } }
    $at = ($Path -split '\?')[0]; $names = { param($Folder) @(Get-ChildItem "$root\$Folder" -Directory | Where-Object { Test-Path "$($_.FullName)\function.json" } | ForEach-Object { @{ name = "x/$($_.Name)" } }) }
    # Azure wants a POST for these, but they only read.
    if ($Method -ne 'GET' -and $at -notmatch 'appsettings/list$|/query$|/containerlogs$|(?i:checknameavailability)$') { $script:Writes.Add("$Method $at") }
    switch -Regex ($at) {
        '^/tenants$' { return & $say 200 @{ value = @($script:Companies | ForEach-Object { @{ tenantId = $_.Id; displayName = $_.Name; defaultDomain = $_.Domain } }) } }
        '^/subscriptions$' { return & $say 200 @{ value = $script:Subs } }
        '/locations$' { return & $say 200 @{ value = @(@{ name = 'westeurope'; displayName = 'West Europe' }, @{ name = 'eastus'; displayName = 'East US' }, @{ name = 'southcentralus'; displayName = 'South Central US' }) } }
        '/permissions$' { return & $say 200 @{ value = $(if ($at -match '/resourceGroups/' -and $script:GroupRights) { $script:GroupRights } else { $script:Rights }) } }
        '^/subscriptions/[^/]+/providers/(Microsoft\.\w+)$' { return & $say 200 @{ registrationState = $(if (($at -split '/')[-1] -in $script:Off) { 'NotRegistered' } else { 'Registered' }) } }
        '(?i)checknameavailability$' { $n = ($Payload | ConvertFrom-Json).name; return & $say 200 @{ nameAvailable = $n -notin $script:Taken } }
        '/deletedVaults$' { return & $say 200 @{ value = @($script:GoneVault | Where-Object { $_ }) } }
        '^/subscriptions/([^/]+)/resources$' { return & $say 200 @{ value = @(if ($Matches[1] -eq $fakeSub2) { foreach ($n in $script:Things) { $type = Get-FakeType $n; @{ id = "/subscriptions/$fakeSub2/resourceGroups/rg-touchdown/providers/$type/$n"; name = $n; type = $type; location = 'West Europe' } } }) } }
        '^/subscriptions/([^/]+)/resourcegroups$' { return & $say 200 @{ value = @(if ($Matches[1] -eq $fakeSub2 -and $script:GroupThere -and $script:Tags['touchdown-setup'] -eq 'removing') { @{ id = "/subscriptions/$fakeSub2/resourceGroups/rg-touchdown" } }) } }
        '/providers/Microsoft\.Resources/tags/default$' { if ($script:NoTags) { return & $say 403 @{} }; $p = $Payload | ConvertFrom-Json; foreach ($t in $p.properties.tags.PSObject.Properties) { if ($p.operation -eq 'Delete') { $script:Tags.Remove($t.Name) } else { $script:Tags[$t.Name] = $t.Value } }; return & $say 200 @{} }
        '/resourceGroups/[^/]+$' {
            if ($Method -eq 'PUT') { if ($script:NoTags) { return & $say 403 @{} }; $script:GroupThere = $true; $script:Tags = @{}; foreach ($t in ($Payload | ConvertFrom-Json).tags.PSObject.Properties) { $script:Tags[$t.Name] = $t.Value } }
            return & $say $(if ($script:GroupThere) { 200 } else { 404 }) @{ location = 'westeurope'; tags = $script:Tags }
        }
        '/resourceGroups/[^/]+/resources$' { return & $say 200 @{ value = @($script:Things | ForEach-Object { @{ name = $_; location = 'westeurope' } }) } }
        'appsettings/list$' { return & $say $(if ($script:Settings.Count) { 200 } else { 404 }) @{ properties = $script:Settings + $script:MoreSettings } }
        'authsettingsV2/list$' { return & $say 200 @{ properties = $(if ($script:SignInSet) { $script:SignInSet } else { @{ platform = @{ enabled = $true }; globalValidation = @{ requireAuthentication = $true; unauthenticatedClientAction = 'RedirectToLoginPage' }; identityProviders = @{ azureActiveDirectory = @{ registration = @{ clientId = 'app-id'; openIdIssuer = 'https://login.microsoftonline.com/aaaaaaaa-0000-0000-0000-000000000001/v2.0' }; validation = @{ allowedAudiences = @('app-id') } } } } }) } }
        '/hostruntime/admin/host/status$' { return $(if ($script:Code -and -not @($script:Dead | Where-Object { $at -match "touchdown-$_-" }).Count) { & $say 200 @{ state = 'Running' } } else { & $say 503 @{} }) }
        '/hostruntime/admin/functions$' { return $(if ($script:Code) { & $say 200 @(& $names $(if ($at -match 'touchdown-relay') { 'Relay' } else { 'LiveView' }) | ForEach-Object { @{ name = ($_.name -split '/')[-1] } } | Where-Object { $_.name -notin $script:NotThere }) } else { & $say 404 @{} }) }
        '/scheduledQueryRules/touchdown-alerts-unsent$' { return $(if ($script:GroupThere -and $script:TroubleEmail -and -not $script:NewAlarm) { & $say 200 @{ properties = @{} } } else { & $say 404 @{} }) }
        '/functions$' { return $(if ($script:Code) { & $say 200 @{ value = @(& $names $(if ($at -match 'touchdown-relay') { 'Relay' } else { 'LiveView' }) | Where-Object { ($_.name -split '/')[-1] -notin $script:Behind }) } } else { & $say 404 @{} }) }
        '/queues/([^/]+)$' { $q = ($at -split '/')[-1]; return $(if ($script:Queues.ContainsKey($q)) { & $say 200 @{ properties = @{ approximateMessageCount = $script:Queues[$q] } } } else { & $say 404 @{} }) }
        '/sites/touchdown-(relay|live)-\w+$' { return & $say 200 @{ identity = @{ principalId = "id-$($Matches[1])" }; properties = @{ state = 'Running'; clientCertEnabled = $script:CertOn; clientCertMode = 'Required'; defaultHostName = "$(($at -split '/')[-1]).azurewebsites.net"; customDomainVerificationId = 'ABC123'; hostNameSslStates = @(); clientCertExclusionPaths = $script:OpenPaths } } }
        '/analyzeCustomHostname$' { return Get-FakeNameAnswer }
        '/actionGroups/touchdown-trouble$' { return $(if ($script:GroupThere -and $script:TroubleEmail) { & $say 200 @{ properties = @{ emailReceivers = @(@{ emailAddress = $script:TroubleEmail }) } } } else { & $say 404 @{} }) }
        '/immutabilityPolicies/default$' { return $(if ($script:GroupThere) { & $say 200 @{ properties = @{ immutabilityPeriodSinceCreationInDays = 365; state = 'Unlocked' } } } else { & $say 404 @{} }) }
        '^(.+)/providers/Microsoft\.Authorization/locks$' { $b = $Matches[1]; return & $say 200 @{ value = @($script:RecordLocks | ForEach-Object { @{ id = "$b/providers/Microsoft.Authorization/locks/$_"; name = $_; properties = @{ level = 'CanNotDelete' } } }) } }
        '/sites/touchdown-(relay|live)-\w+/containerlogs$' { $l = $script:StartLog[$Matches[1]]; return [pscustomobject]@{ StatusCode = $(if ($null -eq $l) { 403 } else { 200 }); Content = [string]$l } }          # text, not JSON
        '/roleAssignments$' { return & $say 200 @{ value = @($script:LeftRights) } }
        '/query$' {
            $q = ($Payload | ConvertFrom-Json).query; $row = if ($q -match 'take 1 ') { if ($script:Ran) { @{ RunId = 'r' } } } elseif ($q -match 'Running Touchdown') { if ($null -ne $script:Runs) { $script:Runs } elseif ($script:Settings.TOUCHDOWN_VERSION) { @{ TimeGenerated = [DateTime]::UtcNow.AddMinutes(-5).ToString('o'); Message = "INFORMATION: Running Touchdown $($script:Settings.TOUCHDOWN_VERSION)." } } } elseif ($q -match 'Refused') { $script:Refuse } elseif ($q -match 'DeviceName') { $script:Report } else { $script:Last }
            return & $say 200 @{ tables = @(@{ columns = @(if ($row) { $row.Keys | ForEach-Object { @{ name = $_ } } }); rows = @(if ($row) { , @($row.Values) }) }) }
        }
    }
    & $say 404 @{ error = @{ code = 'ResourceNotFound'; message = "Nobody pretends $Method $at" } }
}
function Invoke-TdGraph {
    param($Method, $Path, $Body, $Allow, $Need)
    if ($Method -ne 'GET') { $script:Writes.Add("Graph $Method $Path") }
    if ($Path -like '/me/transitiveMemberOf*') { return [pscustomobject]@{ value = @($script:Roles | ForEach-Object { [pscustomobject]$_ }) } }
    if ($Path -like '/servicePrincipals[?]*00000003-0000*') { return [pscustomobject]@{ value = @([pscustomobject]@{ id = 'graph'; appRoles = @(@('read', 'DeviceManagementManagedDevices.Read.All'), @('tags', 'DeviceManagementServiceConfig.Read.All'), @('write', 'DeviceManagementServiceConfig.ReadWrite.All'), @('apps', 'DeviceManagementApps.Read.All') | ForEach-Object { [pscustomobject]@{ id = $_[0]; value = $_[1] } }) }) } }
    if ($Path -match '^/servicePrincipals/id-(relay|live)/appRoleAssignments') { return [pscustomobject]@{ value = @($script:AppRights[$Matches[1]] | ForEach-Object { [pscustomobject]@{ appRoleId = $_; resourceId = 'graph'; resourceDisplayName = 'Microsoft Graph' } }) } }
    if ($Path -match '^/users/[^/]+\?') { return [pscustomobject]@{ userPrincipalName = 'sam@contoso.com' } }
    if ($Path -like '/servicePrincipals[?]*') { return [pscustomobject]@{ value = @([pscustomobject]@{ id = 'sp-id' }) } }
    if ($Path -like '*/appRoleAssignedTo') { return [pscustomobject]@{ value = @($script:InApp | ForEach-Object { [pscustomobject]@{ principalId = $_ } }) } }
    if ($Path -like '/users/*/appRoleAssignments*') { return [pscustomobject]@{ value = @() } }
    if ($Path -like '*deviceManagementScripts*') { if ($null -eq $script:IntuneScripts) { throw 'Your account is not allowed to do this in Entra (HTTP 403).' }; if ($Path -like '*expand*') { return [pscustomobject]$script:IntuneScripts[0] }; return [pscustomobject]@{ value = @($script:IntuneScripts | ForEach-Object { [pscustomobject]$_ }) } }
    throw "Nobody pretends $Method $Path"
}
# Owner in Azure is not enough to open files and links. Locked: this person has no right of their own, like after every build.
function Start-TdRight { param($Suffix, $Group, $UserId) $script:Right = $true; $script:RightLog += 'open' }
function Stop-TdRight { if ($script:Right) { $script:RightLog += 'close' }; $script:Right = $false }
function Test-FakeOpen { if (-not $script:Locked) { return $true }; if ($script:Right -and $script:RightLog[-1] -eq 'open') { $script:RightLog += 'used'; $script:Writes.Add('right') }; $script:Right }
function Get-TdRawAnswer { param($Server, $Path) [pscustomobject]@{ Code = $(if ($Path -eq '/tv' -and $script:Settings['TOUCHDOWN_TV'] -eq 'on') { 200 } else { 401 }); Own = $false } }
function Get-TdWebCode { param($Uri, $Method) if ($Uri -match 'touchdown-relay') { $script:Web.relay } else { $script:Web.live } }
function Invoke-TdBlob {
    param($Storage, $Method, $Name, $Container = 'touchdown-config', $Header = @{}, $Body)
    if ($Container -eq 'touchdown-access') { $Name = "touchdown-access/$Name" }; $b = $script:Blobs[$Name]; $no = { param($c) [pscustomobject]@{ Code = $c; Bytes = $null; ETag = ''; Who = ''; Release = ''; Modified = $null } }
    if (-not (Test-FakeOpen)) { return & $no 403 }

    if ($Method -eq 'Get') { if (-not $b) { return & $no 404 }; return [pscustomobject]@{ Code = 200; Bytes = $b.Bytes; ETag = $b.ETag; Who = ''; Release = $b.Release; Modified = $b.Modified } }
    $script:Writes.Add("Blob $Name"); if (($b -and $Header['If-None-Match']) -or ($Header['If-Match'] -and $Header['If-Match'] -ne $b.ETag)) { return & $no 412 }
    Set-FakeBlob $Name ([Text.Encoding]::UTF8.GetString($Body)) $Header['x-ms-meta-release']; & $no 201
}
function Start-TdDeployScript {
    <# Says what the real one says. DeployFails: one entry per run, the step where it stops, or nothing. #>
    param($Root, $Arguments)
    $script:Deploys += , ($Arguments.Clone()); $script:Writes.Add('deploy'); $script:DeployPem = [IO.File]::ReadAllText($Arguments.IntuneCaPath); $fail = @($script:DeployFails)[$script:Deploys.Count - 1]; $script:Sfx = Get-TdSuffix $Arguments.SubscriptionId $Arguments.ResourceGroup
    $say = { param($t) Microsoft.PowerShell.Utility\Write-Host $t }; $script:GroupThere = $true
    foreach ($s in 'Signing in', 'Reading what is there now', 'Getting the subscription and resource group ready', 'Setting up sign-in for the live view', 'Building in Azure (a few minutes)', 'Letting the relay look up devices in Intune (read only)', 'Choosing who is an admin', 'Uploading the code', 'Getting the list of alert places ready') {
        & $say "`n$s"; & $say '  something about it'
        if ($s -like 'Building*' -and $fail) { $script:Things = @("touchdown$script:Sfx", "touchdown-relay-$script:Sfx"); throw $fail }
        if ($s -like 'Uploading*') { foreach ($w in $script:DeployWarns) { Write-Warning $w } }
    }
    $had = $script:Settings; Set-FakeBuilt $fakeRel; foreach ($k in 'TOUCHDOWN_TV', 'TOUCHDOWN_LIVE_HOST') { if ($had[$k]) { $script:Settings[$k] = $had[$k] } }
    if ($Arguments.ContainsKey('WallTv')) { $script:Settings.TOUCHDOWN_TV = $(if ($Arguments.WallTv -and -not $script:TvRefused) { 'on' } else { 'off' }) }; if ($Arguments.ContainsKey('AppSearch') -and -not $script:AppRefused) { $script:AppRights.live = @(if ($Arguments.AppSearch) { 'apps' }) }; if ($Arguments.CustomDomain) { $script:Settings.TOUCHDOWN_LIVE_HOST = $Arguments.CustomDomain -replace '^off$' }; if ($Arguments.TroubleEmail) { $script:TroubleEmail = $Arguments.TroubleEmail -replace '^off$' }
    [pscustomobject]@{ RelayUrl = "https://touchdown-relay-$script:Sfx.azurewebsites.net"; LiveView = "https://touchdown-live-$script:Sfx.azurewebsites.net/live"; Builder = "https://touchdown-live-$script:Sfx.azurewebsites.net/builder"; KeyVault = "touchdown-$script:Sfx"; Records = "touchdownrec$script:Sfx"; Version = $fakeRel; First = $true }
}

# ---------------------------------------------------------------- alerts
function Get-TdAlert { param($Vault, $Storage) if (-not (Test-FakeOpen)) { throw 'Your account is not allowed to open the container touchdown-access (HTTP 403).' }; $script:Places }
function Select-TdAlertName { param($In, $Name, $Kind) if ($In.name -contains $Name) { "$Name-2" } else { $Name } }
function Save-TdAlert { param($Vault, $Storage, $Entry) if ($script:SaveFails -gt 0) { $script:SaveFails--; throw 'Key Vault said no (HTTP 403). A new role can take a few minutes to start working.' }; $script:Writes.Add("alert $($Entry.name)"); $script:SavedLink = $Entry.url; $script:SavedTypes = @($Entry.types); $script:Places += [pscustomobject]@{ id = 'teams-new'; name = $Entry.name; kind = $Entry.kind }; 'teams-new' }
function Get-TdAlertLink { param($Vault, $Place) if ($Place.broken) { throw 'There is no link (HTTP 404).' }; $fakeLink }
function Send-TdTestAlert { param($Relay, $Name) $script:Tests += $Name }
