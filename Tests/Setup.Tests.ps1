# Setup, the whole conversation, with a pretend person, Azure, Entra and Intune. Never the real ones. Run with PowerShell 7.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"
Set-StrictMode -Off
foreach ($f in 'Lib\Touchdown.Build.ps1', 'Azure\Touchdown.Deploy.ps1', 'Azure\Touchdown.Alerts.ps1', 'Azure\Touchdown.Checklist.ps1', 'Azure\Touchdown.Remove.ps1', 'Azure\Touchdown.Health.ps1', 'Azure\Touchdown.Domain.ps1', 'Azure\Touchdown.Setup.ps1') { . "$root\$f" }
$realMissing = ${function:Get-TdMissingFile}
. "$PSScriptRoot\SetupFakes.ps1"

$out = Join-Path ([IO.Path]::GetTempPath()) "td-setup-$([guid]::NewGuid())"
function Start-Fake { param([string]$Go, [hashtable]$More = @{}) $script:Exit = Start-TdSetup -Root $root -Go $Go -Output $out @More }
function Assert-Shown { param([string]$Like, [string]$Why) $t = Get-Shown; if ($t -notmatch $Like) { throw "Not on the screen: $Like. $Why`n$t" } }
function Assert-NotShown { param([string]$Like) $t = Get-Shown; if ($t -match $Like) { throw "Should not be on the screen: $Like`n$t" } }
# account, subscription 2, region, time zone, trouble email, TVs, build, link, name, arrived, company, help desk, open Intune, open the live view
$first = 'y', '2', '', '', '', '', 'y', $fakeLink, '', 'y', '', 'help.contoso.com', '', ''

Describe 'Setup, a first run' {
    It 'goes from nothing to the first computer with one yes to the build' {
        Reset-Fake $first; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal $script:Answers.Count 0; Assert-Equal $script:SignIns.Count 1 'one sign-in'
        Assert-Equal $script:Deploys.Count 1; $d = $script:Deploys[0]; Assert-Equal "$($d.TenantId) $($d.SubscriptionId) $($d.ResourceGroup) $($d.Location) $($d.TimeZone)" "$fakeCompany $fakeSub2 rg-touchdown westeurope Europe/Amsterdam"
        Assert-Shown 'LAPTOP-7F3K \(serial number 5CG1234567\) reported in'; Assert-Shown '(?s)Touchdown is ready.+First computer\s+LAPTOP-7F3K'; Assert-Shown 'Teams: IT alerts \(the test arrived\)'; Assert-Shown 'Recommended for production, not required: sign the script'; Assert-Equal ($script:Tests -join ',') 'teams-new'
        foreach ($n in 1..6) { Assert-Shown "$n of 6 .+ done" }
        Assert-True (@($script:Opened) -like 'https://intune*'); Assert-True (@($script:Opened) -like '*/live')
    }
    It 'changes nothing before the yes, and nothing after a no' {
        Reset-Fake 'y', '2', '', '', '', '', 'n'; Start-Fake; Assert-Equal $script:Exit 1; Assert-Equal ($script:Writes -join ',') ''; Assert-Shown 'Nothing was changed\.'; Assert-NotShown 'stays, and is safe'
        $t = Get-Content "$out\Touchdown-plan.txt" -Raw; Assert-True ($t -match 'about `?\$13 a month' -or $t -match 'About \$13 a month') $t; Assert-True ($t -match 'Only people you add get in')
        Assert-True ($t -match [regex]::Escape("touchdown-relay-$(Get-TdSuffix $fakeSub2 'rg-touchdown').azurewebsites.net. Leave it out of SSL inspection")) $t; Assert-True ($t -match 'another subscription or group')
    }
    It 'publishes a checklist without examples and without a policy, with the name and the help desk in it' {
        Reset-Fake $first; Start-Fake; $c = Get-FakeText 'touchdown.json' | ConvertFrom-Json
        Assert-Equal $c.brand.company 'Contoso'; Assert-Equal $c.brand.ticketUrl 'https://help.contoso.com'; Assert-True (-not $c.PSObject.Properties['accept']); Assert-Equal $c.relayUrl "https://touchdown-relay-$script:Sfx.azurewebsites.net"; Assert-Equal $c.version $fakeRel
        Assert-Equal (Get-FakeText 'builtin.json') (Get-FakeText 'touchdown.json'); Assert-Equal (Get-TdBuiltInText "$out\Touchdown-PlatformScript.ps1") (Get-FakeText 'touchdown.json') 'the same one is inside the script'
    }
    It 'asks for the websites that links may go to, and puts them in the script and not online' {
        $go = { param([string[]]$Say) Reset-Fake $first; $script:SiteAnswers.Clear(); foreach ($x in $Say) { $script:SiteAnswers.Enqueue($x) }; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); $script:SiteAnswers.Clear(); (Get-TdBuiltInText "$out\Touchdown-PlatformScript.ps1" | ConvertFrom-Json) }
        $c = & $go ''; Assert-Equal ($c.linkSites -join ',') 'contoso.com' 'the help desk is below it'; Assert-Shown 'Suggested: contoso\.com'; Assert-Equal ((Get-FakeText 'builtin.json' | ConvertFrom-Json).linkSites -join ',') 'contoso.com'; Assert-True ((Get-FakeText 'touchdown.json') -notmatch 'linkSites') 'never online'
        $c = & $go 'sharepoint.com', 'not a site!', 'https://Help.Contoso.com/new, contoso.sharepoint.com'; Assert-Equal ($c.linkSites -join ',') 'help.contoso.com,contoso.sharepoint.com'; Assert-Shown 'Anybody can have a page at sharepoint\.com'; Assert-Shown 'is not a site'
        $c = & $go 'any'; Assert-True (-not $c.PSObject.Properties['linkSites']); Assert-Shown 'Links can go to any website'
        # An update of a setup without that list asks too, suggests the sites that are used now, and only asks once.
        Reset-Fake 'y', '4', '' -Installed $fakeRel; $t = Get-FakeText 'touchdown.json' | ConvertFrom-Json; $t.brand | Add-Member ticketUrl 'https://desk.fabrikam.example/x' -Force; Set-FakeBlob 'touchdown.json' ($t | ConvertTo-Json -Depth 30) $fakeRel; $script:SiteAnswers.Enqueue(''); Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Shown 'Links can go to: contoso\.com, desk\.fabrikam\.example'
        $script:Screen.Clear(); foreach ($x in 'y', '4', '') { $script:Answers.Enqueue($x) }; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-NotShown 'Which websites'; Assert-Equal ((Get-FakeText 'builtin.json' | ConvertFrom-Json).linkSites -join ',') 'contoso.com,desk.fabrikam.example'
        Reset-Fake -Installed; Start-Fake 'update' @{ Yes = $true; TenantId = $fakeCompany }; Assert-Equal $script:Exit 0 (Get-Shown); Assert-NotShown 'Which websites'; Assert-Shown 'start Setup without -Yes'
    }
    It 'takes no website where anybody can have a page, and only plain letters' {
        foreach ($x in 'docs.google.com', 'https://forms.office.com/r/abc', 'google.com', 'office.com', 'github.com') { $r = ConvertTo-TdSite $x; Assert-Equal @($r.Sites).Count 0 $x; Assert-True ($r.Problem -match 'would open all of it, not only your own form') "$x $($r.Problem)" }
        foreach ($x in 'sharepoint.com', 'blob.core.windows.net', '*.web.core.windows.net', 'z6.web.core.windows.net', 'windows.net', 'pages.dev', 'vercel.app', 'amazonaws.com', 's3.us-east-1.amazonaws.com', 'eastus-01.azurewebsites.net', 'co.uk', 'com.au', 'nsw.gov.au', 'or.jp', 'k12.tx.us') { $r = ConvertTo-TdSite $x; Assert-Equal @($r.Sites).Count 0 $x; Assert-True ([bool]$r.Problem) $x }
        foreach ($x in 'contoso.com', 'contoso.co.uk', 'contoso.sharepoint.com', 'contoso.blob.core.windows.net', 'contoso.z6.web.core.windows.net', 'contoso.pages.dev', 'contoso-01.azurewebsites.net', 'contoso.s3.amazonaws.com', 'portal.office.com', 'support.microsoft.com', 'xn--contso-dua.com', 'co.contoso.com') { $r = ConvertTo-TdSite $x; Assert-Equal "$($r.Sites)|$($r.Problem)" "$x|" }
        foreach ($x in "c$([char]0x043E)ntoso.com", "$([char]0x212A)ontoso.com", "contoso$([char]0x3002)com", "con$([char]0x200D)toso.com", "contos$([char]0xF6).com") { $r = ConvertTo-TdSite $x; Assert-Equal @($r.Sites).Count 0 $x; Assert-True ($r.Problem -match 'not a plain one') $x }
        $g = Get-TdSiteGuess @{ CompanyText = 'Contoso (contoso.com)' } '{"brand":{"ticketUrl":"https://forms.office.com/r/abc"},"accept":{"linkUrl":"https://contoso.sharepoint.com/policy"},"items":[{"fix":{"open":["https://docs.google.com/x","ms-settings:sync"]}}]}'
        Assert-Equal "$($g.Sites -join ',')|$($g.Left -join ',')" 'contoso.com,contoso.sharepoint.com|forms.office.com,docs.google.com'
        Assert-Equal @((Get-TdSiteGuess @{ CompanyText = 'Contoso (co.uk)' } '{"brand":{},"items":[]}').Sites).Count 0
    }
    It 'never shows or saves the alert link' {
        Reset-Fake $first; Start-Fake; Assert-Equal $script:SavedLink $fakeLink; Assert-NotShown 'SECRETLINK'
        foreach ($f in Get-ChildItem $out -Filter *.txt) { Assert-True ((Get-Content $f.FullName -Raw) -notmatch 'SECRETLINK') $f.Name }
        Assert-True ('started' -in $script:SavedTypes -and 'failed' -in $script:SavedTypes -and 'daily' -notin $script:SavedTypes)
    }
    It 'skips the alert on Enter, and saves no place and sends no test' {
        Reset-Fake 'y', '2', '', '', '', '', 'y', '', '', '', '', ''; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal $script:Tests.Count 0; Assert-Equal $script:Places.Count 0; Assert-Shown 'Skipped\. You can add it later in the Configurator'; Assert-Shown 'Alerts\s+none yet'
    }
    It 'asks again for a wrong link, region, time zone and help desk address' {
        Reset-Fake 'y', '9', '2', 'Atlantis', 'East US', 'Mars/Base', 'America/New_York', '', '', 'y', 'https://teams.microsoft.com/l/channel/x', '', '', 'no spaces please', 'https://help.contoso.com', '', ''; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown)
        Assert-Equal $script:Deploys[0].Location 'eastus'; Assert-Equal $script:Deploys[0].TimeZone 'America/New_York'; Assert-Shown 'That is the address of the channel'; Assert-Shown 'not a web address'
    }
    It 'does not ask for a subscription when there is one, and asks for a region when the time zone says nothing' {
        Reset-Fake 'y', '', 'West Europe', '', '', '', 'n'; $script:Subs = @($script:Subs[1]); $script:Zone = 'Etc/UTC'; Start-Fake; Assert-Shown 'Subscription: Contoso Test'; Assert-Shown 'Azure does not know that region'; Assert-Shown 'West Europe\. About'
        Reset-Fake 'y'; $script:Subs = @(); Start-Fake; Assert-Shown 'no Azure subscription in Contoso'; Assert-Shown 'Nothing was changed'
    }
    It 'does not stop when the alert cannot be saved' {
        Reset-Fake 'y', '2', '', '', '', '', 'y', $fakeLink, '', '', '', '', ''; $script:SaveFails = 99; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Shown 'You can add it later'
    }
    It 'opens the checklist for the person only after the yes, and closes it before the waiting' {
        Reset-Fake $first; $script:Wait = ''; function Wait-TdFirstComputer { param($S) $script:Wait = $script:RightLog -join ',' }; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal $script:Wait 'open,used,close'; Assert-Equal ([array]::IndexOf($script:Writes.ToArray(), 'deploy') -lt $script:Writes.IndexOf('right')) $true; Assert-Shown 'taken away at\s+the end'
        Reset-Fake $first; function Publish-TdChecklist { throw 'It broke.' }; Start-Fake; Assert-Equal $script:Exit 1; Assert-Equal $script:Right $false 'also closed after a problem'
    }
    It 'asks who gets the email about trouble, and if TVs may open without a sign-in. Enter is no to both' {
        Reset-Fake $first; Start-Fake; Assert-True (-not $script:Deploys[0].ContainsKey('WallTv') -and -not $script:Deploys[0].ContainsKey('TroubleEmail')); Assert-Shown 'three addresses of the live view \(/tv, /tv-code and /tv-data\) open for everybody, without a Microsoft sign-in'
        Reset-Fake 'y', '2', '', '', 'nobody', 'a@contoso.com, b@contoso.com', 'it@contoso.com', 'y', 'n'; Start-Fake; Assert-Shown 'not one email address'; $t = Get-Content "$out\Touchdown-plan.txt" -Raw; Assert-True ($t -match 'an email to it@contoso\.com' -and $t -match 'without a Microsoft sign-in' -and $t -match '14\.50 a month') $t; Assert-Equal $script:Writes.Count 0
        $a = @($first); $a[4] = 'it@contoso.com'; $a[5] = 'y'; Reset-Fake $a; Start-Fake; Assert-Equal "$($script:Deploys[0].TroubleEmail) $($script:Deploys[0].WallTv)" 'it@contoso.com True'
        Reset-Fake $first; Start-Fake; Assert-Shown 'how far their setup is, no names of people'
        Reset-Fake -Installed; $script:TroubleEmail = ''; Start-Fake 'update' @{ Yes = $true; TenantId = $fakeCompany }; Assert-Equal $script:Exit 0 (Get-Shown)
    }
    It 'says after a no that the test did not arrive' { $a = @($first); $a[9] = 'n'; Reset-Fake $a; Start-Fake; Assert-Shown 'the link is the most likely reason'; Assert-Shown 'the test was sent, but not seen yet' }
    It 'shows what the build warns about, after the steps' { Reset-Fake $first; $script:DeployWarns = 'Azure does not list Watch yet.', 'Only you can open the live view and the builder now.'; Start-Fake; Assert-Shown '(?s)6 of 6 .+done.+Good to know.+Azure does not list Watch'; Assert-NotShown 'Only you can open' }
}

Describe 'Setup, waiting for the first computer' {
    It 'says who issued the certificate of a refused computer, once, and what to do' {
        $a = @($first); Reset-Fake $a; $script:Report = $null; $script:Stop = 100; $script:Refuse = @{ Times = 3; Message = 'WARNING: Refused: Not a certificate we trust (PartialChain). Issuer: CN=Microsoft Intune MDM Device CA 9, O=x' }
        Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Shown 'who issued its certificate \(Microsoft Intune MDM Device CA 9\)'; Assert-Shown 'Export-IntuneCa\.ps1'; Assert-Equal ([regex]::Matches((Get-Shown), 'A computer was refused').Count) 1; Assert-Shown 'none yet'
    }
    It 'gives the likely reasons after 30 minutes, and ends on Q' {
        Reset-Fake $first; $script:Report = $null; $script:Stop = 31 * 61; Start-Fake; Assert-Equal $script:Exit 0; Assert-Shown 'Still nothing'; Assert-Shown 'SSL inspection'; Assert-Shown 'Stopped waiting'
    }
}

Describe 'Setup, when something is not right' {
    It 'says how to get PowerShell 7 when there is none' {
        Assert-True ([IO.File]::ReadAllBytes("$root\Setup.cmd") | Where-Object { $_ -gt 127 } | Measure-Object).Count.Equals(0); $p = $env:Path; $f = $env:ProgramFiles
        try { $env:Path = "$env:SystemRoot\System32"; $env:ProgramFiles = 'C:\Nowhere'; $say = '' | & "$env:SystemRoot\System32\cmd.exe" /c "set ProgramFiles=C:\Nowhere&& `"$root\Setup.cmd`""; $code = $LASTEXITCODE } finally { $env:Path = $p; $env:ProgramFiles = $f }
        Assert-Equal $code 1 "$say"; Assert-True ("$say" -match 'winget install Microsoft\.PowerShell' -and "$say" -match 'Nothing was changed') "$say"
    }
    It 'says the same in the old Windows PowerShell' {
        $say = "$(powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$root\Start-TouchdownSetup.ps1")"; Assert-Equal $LASTEXITCODE 1; Assert-True ($say -match '7\.5 or newer' -and $say -match 'winget' -and $say -match 'Nothing was changed') $say
        Assert-Equal @([IO.File]::ReadAllBytes("$root\Start-TouchdownSetup.ps1") | Where-Object { $_ -gt 127 }).Count 0
    }
    It 'offers to install the Azure module, and stops when Windows blocks it' {
        Reset-Fake 'y', 'y', '2', '', '', '', '', 'n'; $script:Module = 'missing'; Start-Fake; Assert-Equal ($script:Writes -join ',') 'module'; Assert-Shown 'MISSING'
        Reset-Fake 'n'; $script:Module = 'missing'; Start-Fake; Assert-Equal $script:Exit 1; Assert-Equal $script:SignIns.Count 0; Assert-Shown 'Nothing was changed'
        Reset-Fake; $script:Module = 'blocked'; Start-Fake; Assert-Equal $script:Exit 1; Assert-Shown 'Windows did not allow'; Assert-Shown 'allow Az\.Accounts'
    }
    It 'signs in once more for a wrong company, and then stops' {
        Reset-Fake 'n', 'y', '2', '', '', '', '', 'n'; $script:Companies = @(@{ Id = 'other'; Name = 'Fabrikam'; Domain = 'fabrikam.com'; Who = 'sam@fabrikam.com' }, $script:Companies[0]); Start-Fake; Assert-Equal $script:SignIns.Count 2; Assert-Shown 'in Fabrikam'; Assert-Shown 'will make in Contoso'
        Reset-Fake 'n', 'n'; Start-Fake; Assert-Equal $script:Exit 1; Assert-Shown 'Setup -TenantId'; Assert-Shown 'Nothing was changed'; Assert-Equal $script:Writes.Count 0
        Reset-Fake; Start-Fake '' @{ TenantId = 'something-else' }; Assert-Shown 'signed in to another company'
    }
    It 'names the missing roles, in Azure and in Entra at the same time, before anything is made' {
        Reset-Fake 'y', '2', '', '', '', ''; $script:Rights = @(@{ actions = @('*'); notActions = @('Microsoft.Authorization/*/Delete', 'Microsoft.Authorization/*/Write') }); $script:Roles = @(@{ displayName = 'Privileged Role Administrator'; roleTemplateId = 'e8611ab8-c189-46e8-94e1-60213ab1f814' }); Start-Fake
        Assert-Equal $script:Exit 1; Assert-Shown 'STOP\s+Azure: you need Owner on the subscription Contoso Test'; Assert-Shown 'STOP\s+Entra: '; $t = (Get-Shown) -replace '\s+', ' '; Assert-True ($t -match 'Missing now: Cloud Application Administrator\. Active now: Privileged Role Administrator' -and $t -match 'PIM') $t
        Assert-Equal $script:Writes.Count 0; Assert-Shown 'Nothing was changed'
    }
    It 'says how to check without a window to sign in with' {
        Reset-Fake -Installed; function Connect-TdSetup { throw 'InteractiveBrowserCredential authentication failed: A window handle must be configured. See https://aka.ms/msal-net-wam' }
        Start-Fake 'check'; Assert-Equal $script:Exit 1; Assert-Shown 'there is no window'; Assert-True (((Get-Shown) -replace '\s+', ' ') -match '-Check -Yes -TenantId <ID of your company>') (Get-Shown); Assert-Equal $script:Writes.Count 0
        Start-Fake 'check' @{ TenantId = $fakeCompany }; Assert-True (((Get-Shown) -replace '\s+', ' ') -match "-Check -Yes -TenantId $fakeCompany")
    }
    It 'stops without Intune certificates, before anything is made' { $real = ${function:Get-TdCaCheck}; function Get-TdCaCheck { param($Root, $Saved, $Tenant, $Company) & $real "$TestDrive\none" $Saved $Tenant $Company }          # this folder can have an intune-ca.pem of its own
        Reset-Fake 'y', '2', '', '', '', ''; $script:Pem = ''; Start-Fake; Assert-Shown 'no\s+intune-ca\.pem'; Assert-Shown 'Export-IntuneCa'; Assert-Equal $script:Writes.Count 0 }
    It 'stops when a name is taken' { Reset-Fake 'y', '2', '', '', '', ''; $script:Off = @(); $script:Taken = "touchdown-relay-$(Get-TdSuffix $fakeSub2 'rg-touchdown')"; Start-Fake; Assert-Shown 'names are taken'; Assert-Equal $script:Writes.Count 0 }
    It 'fails in the middle in plain words, and continues on the next run without asking twice' {
        Reset-Fake 'y', '2', '', '', '', '', 'y'; $script:DeployFails = @('The build failed: {"code":"DeploymentFailed","message":"At least one resource failed.","details":[{"message":"Operation cannot be completed without additional quota."}]}'); Start-Fake
        Assert-Equal $script:Exit 1; Assert-Shown '3 of 6 .+ FAILED'; Assert-Shown 'Ask for more quota'; Assert-Shown 'Azure says: Operation cannot be completed'; Assert-Shown 'What was made so far stays, and is safe to leave'; Assert-NotShown 'Nothing was changed\.\s*$'; Assert-True ((Get-Content "$out\Touchdown-build.txt" -Raw) -match 'DeploymentFailed')
        $script:Screen.Clear(); foreach ($x in 'y', '', 'y', '', '', '', '', '') { $script:Answers.Enqueue($x) }; $script:Settings = @{ TOUCHDOWN_TIMEZONE = 'Europe/Amsterdam' }; Start-Fake
        Assert-Equal $script:Exit 0 (Get-Shown); Assert-Shown 'continues where it stopped'; Assert-NotShown 'Type a number'; Assert-Shown 'where a part of Touchdown is already'; Assert-Equal $script:Deploys.Count 2; Assert-Equal $script:Deploys[1].Location 'westeurope'; Assert-Shown 'Touchdown is ready'
    }
    It 'continues after the build when only the checklist is missing' {
        Reset-Fake 'y', '', '', '', '' -Installed $fakeRel; $script:Tags['touchdown-setup'] = 'started'; $script:Blobs.Remove('touchdown.json'); $script:Blobs.Remove('builtin.json'); Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal $script:Deploys.Count 0; Assert-Shown 'There are alert places already: IT alerts'; Assert-True (Get-FakeText 'touchdown.json'); Assert-Equal $script:Tags.Count 0 'the mark is gone'
        Reset-Fake 'y', 'y', '', '', '', '' -Installed $fakeRel -Locked; $script:Tags['touchdown-setup'] = 'started'; $script:Blobs.Remove('touchdown.json'); $script:Blobs.Remove('builtin.json'); Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Shown 'continues where it stopped'; Assert-True (Get-FakeText 'touchdown.json') 'also when the checklist is closed'
    }
    It 'puts the checklist of the script online when it stopped right between the two' {
        Reset-Fake 'y', '', '' -Installed $fakeRel; $script:Tags['touchdown-setup'] = 'started'; $script:Blobs.Remove('touchdown.json'); Set-FakeBlob 'builtin.json' ((Get-FakeText 'builtin.json') -replace 'Finishing your setup', 'Our own words') $fakeRel; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-True ((Get-FakeText 'touchdown.json') -match 'Our own words')
    }
    It 'builds again when a newer Touchdown finishes a first setup' {
        Reset-Fake 'y', '', 'y', '', '', '', '' -Installed '1.1.9'; $script:Tags['touchdown-setup'] = 'started'; $script:Blobs.Remove('touchdown.json'); $script:Blobs.Remove('builtin.json'); Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal $script:Deploys.Count 1
        Reset-Fake 'y' -Installed '99.0.0'; $script:Tags['touchdown-setup'] = 'started'; $script:Blobs.Remove('touchdown.json'); Start-Fake; Assert-Equal $script:Exit 1; Assert-Shown 'does not go back'; Assert-Equal $script:Writes.Count 0
    }
    It 'marks the group before the first build, and takes the mark away when the checklist is online' {
        Reset-Fake $first; $real = ${function:Start-TdDeployScript}; function Start-TdDeployScript { param($Root, $Arguments) $script:MarkThen = "$($script:Tags['touchdown-setup']) $($script:Tags['made-by'])"; & $real $Root $Arguments }; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal $script:MarkThen 'started Touchdown'; Assert-Equal ($script:Tags.Keys -join ',') 'made-by'
        Reset-Fake $first; $script:NoTags = $true; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown) 'a company that does not allow the tag'
    }
    It 'finds files that are missing' { $r = "$TestDrive\half"; [void](New-Item -ItemType Directory $r); $m = @(& $realMissing $r); Assert-True ('VERSION' -in $m -and 'touchdown.starter.json' -in $m); foreach ($f in & $realMissing $root) { Assert-Equal $f 'VERSION' 'only the file that comes from another copy may be missing here' } }
}

Describe 'Setup, when Touchdown is there' {
    It 'shows the menu, and Enter leaves without a change' { Reset-Fake 'y', '' -Installed; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Shown "Touchdown 1\.1\.9 is in Contoso: group rg-touchdown, West Europe\. This folder has $fakeRelX"; Assert-Shown "1\. Update to $fakeRelX"; Assert-Shown '5\. Remove'; Assert-Equal $script:Writes.Count 0 }
    It 'updates: keeps the region and the checklist, and puts the online checklist in the script' {
        Reset-Fake 'y', '1', '', 'y', '' -Installed; $online = Get-FakeText 'touchdown.json'; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal (Get-FakeText 'touchdown.json') $online 'the online one stays'
        Assert-True (-not $script:Deploys[0].ContainsKey('Location') -and -not $script:Deploys[0].ContainsKey('TimeZone')); Assert-Shown 'published 2026-12-28'; Assert-Shown "Updated to $fakeRelX"; Assert-Shown 'choose the new file'
        $in = Get-TdBuiltInText "$out\Touchdown-PlatformScript.ps1" | ConvertFrom-Json; Assert-Equal $in.brand.title 'Almost there'; Assert-Equal $in.version $fakeRel; Assert-Equal ((Get-FakeText 'builtin.json') | ConvertFrom-Json).brand.title 'Almost there'
    }
    It 'changes digital signage, the own address and the email with an update, and says so first' {
        Reset-Fake 'y', '1', '', 'n' -Installed; Start-Fake; Assert-Shown '1\. Digital signage on a TV\s+now: off'; Assert-Shown '2\. Own address of the live view\s+now: none'; Assert-Shown '3\. Email when Touchdown has a problem\s+now: it@contoso\.com'; Assert-Equal $script:Writes.Count 0
        Reset-Fake 'y', '1', '', 'y', '' -Installed; $script:Settings.TOUCHDOWN_TV = 'on'; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); foreach ($k in 'WallTv', 'CustomDomain', 'TroubleEmail') { Assert-Equal $script:Deploys[0].ContainsKey($k) $false "$k stays" }; Assert-Equal $script:Settings.TOUCHDOWN_TV 'on'
        $ready = { $script:Dns = @{ cNameRecords = @("touchdown-live-$script:Sfx.azurewebsites.net"); customDomainVerificationTest = 'Passed' }; $script:DnsTxt = @{ 'asuid.touchdown.contoso.example' = 'ABC123' } }
        Reset-Fake 'y', '1', '1', 'y', '2', 'https://x', 'Touchdown.Contoso.Example', '3', 'nobody', 'help@contoso.example', '', 'y', '' -Installed; . $ready; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown)
        $d = $script:Deploys[0]; Assert-Equal "$($d.WallTv) $($d.CustomDomain) $($d.TroubleEmail)" 'True touchdown.contoso.example help@contoso.example'; Assert-Shown 'cannot be the name'; Assert-Shown 'it@contoso\.example'
        Assert-Shown '(?s)Changes\n  Digital signage on a TV: from off to on\n  Own address of the live view: from none to touchdown\.contoso\.example\n  Email when Touchdown has a problem: from it@contoso\.com to help@contoso\.example\n.+without a Microsoft sign-in.+Update now.+OK\s+Digital signage on a TV: on.+/wall-tvs'
        foreach ($x in 'y', '1', '1', 'y', '2', 'off', '3', 'off', '', 'y', '') { $script:Answers.Enqueue($x) }; Start-Fake; $d = $script:Deploys[1]; Assert-Equal "$($d.WallTv) $($d.CustomDomain) $($d.TroubleEmail)" 'False off off' (Get-Shown); Assert-Shown 'OK\s+Own address of the live view: none'
    }
    It 'asks a first run about looking up apps in Intune, says what the right reads, and Enter is no' {
        Reset-Fake $first; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal $script:Deploys[0].ContainsKey('AppSearch') $false; Assert-Shown 'DeviceManagementApps\.Read\.All.+every app in your Intune.+change nothing'; Assert-True ((Get-Content "$out\Touchdown-plan.txt" -Raw) -notmatch 'apps in Intune')
        Reset-Fake $first; $script:AppAnswer = 'y'; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal $script:Deploys[0].AppSearch $true; Assert-True ((Get-Content "$out\Touchdown-plan.txt" -Raw) -match 'touchdown-live-\w+\s+may read the apps in Intune'); Assert-Equal @($script:Writes -like 'Graph *').Count 0 'only the build gives it'
    }
    It 'turns looking up apps on and off with an update, sees what is there, and says when it did not work' {
        Reset-Fake 'y', '1', '4', 'y', '', 'y', '' -Installed; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal $script:Deploys[0].AppSearch $true; Assert-Shown '4\. Look up apps in Intune\s+now: off'; Assert-Shown '(?s)Look up apps in Intune: from off to on.+Read only.+Update now.+OK\s+Look up apps in Intune: on.+some hours'
        foreach ($x in 'y', '1', '', 'y', '') { $script:Answers.Enqueue($x) }; Start-Fake; Assert-Equal $script:Deploys[1].ContainsKey('AppSearch') $false; Assert-Shown 'Look up apps in Intune\s+now: on'; Assert-Equal "$($script:AppRights.live)" 'apps'
        foreach ($x in 'y', '1', '4', 'y', '', 'y', '') { $script:Answers.Enqueue($x) }; Start-Fake; Assert-Equal $script:Deploys[2].AppSearch $false; Assert-Equal @($script:AppRights.live).Count 0; Assert-Shown 'OK\s+Look up apps in Intune: off'
        Reset-Fake 'y', '1', '4', 'y', '', 'y', '' -Installed; $script:AppRefused = $true; Start-Fake; Assert-Shown 'WARN\s+Look up apps in Intune: off\. That is not what you chose'
        Reset-Fake 'y', '1', '4', '', 'n' -Installed; $real = ${function:Invoke-TdGraph}; function Invoke-TdGraph { param($Method, $Path, $Body, $Allow, $Need) if ($Path -like '*id-live*') { throw 'no (HTTP 403).' }; & $real $Method $Path $Body $Allow $Need }; Start-Fake; Assert-Shown 'now: not known'; Assert-Shown 'leaves it as it is'; Assert-Equal $script:Deploys.Count 0
    }
    It 'changes nothing of that after a no, a second choice of the same line, or Enter' {
        Reset-Fake 'y', '1', '1', '', '2', '', '3', '', '1', 'y', '1', '', 'y', '' -Installed; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal $script:Answers.Count 0; Assert-Shown 'now: off, will be: on'; foreach ($k in 'WallTv', 'CustomDomain', 'TroubleEmail') { Assert-Equal $script:Deploys[0].ContainsKey($k) $false $k }
    }
    It 'shows the DNS records when they are not there yet, and can go on with the update' {
        Reset-Fake 'y', '1', '2', 'touchdown.contoso.example', '', 'y', '' -Installed; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal $script:Deploys[0].ContainsKey('CustomDomain') $false; Assert-Shown 'asuid\.touchdown\.contoso\.example'; Assert-True ((Get-Content "$out\Touchdown-dns.txt" -Raw) -match 'CNAME\s+touchdown\.contoso\.example\s+->\s+touchdown-live-')
        Reset-Fake 'y', '1', '2', 'touchdown.contoso.example', '', 'n' -Installed; $script:Dns = @{ hasConflictAcrossSubscription = $true }; Start-Fake; Assert-Shown 'Another web app'; Assert-Equal $script:Writes.Count 0
    }
    It 'says that an alarm is added for the email that is on already, before the yes' {
        Reset-Fake 'y', '1', '', 'n' -Installed; $script:NewAlarm = $true; Start-Fake; Assert-Shown '(?s)Changes\n.*third alarm.+0\.50 a month more.+Update now'; Assert-Equal $script:Writes.Count 0
        Reset-Fake 'y', '1', '3', 'off', '', 'n' -Installed; $script:NewAlarm = $true; Start-Fake; Assert-NotShown 'third alarm'; Reset-Fake 'y', '1', '', 'n' -Installed; Start-Fake; Assert-NotShown 'third alarm'
    }
    It 'says so when the build switched digital signage off again' { Reset-Fake 'y', '1', '1', 'y', '', 'y', '' -Installed; $script:TvRefused = $true; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Shown 'WARN\s+Digital signage on a TV: off\. That is not what you chose'; Assert-NotShown 'To add a TV' }
    It 'changes nothing on a no to the update, and does not go back to an older version' {
        Reset-Fake 'y', '1', '', 'n' -Installed; Start-Fake; Assert-Equal $script:Writes.Count 0; Assert-Shown 'Nothing was changed'
        Reset-Fake 'y', '1' -Installed '99.0.0'; Start-Fake; Assert-Equal $script:Exit 1; Assert-Shown 'does not go back'; Assert-Equal $script:Writes.Count 0
        Reset-Fake 'y', '1', '', 'n' -Installed $fakeRel; Start-Fake; Assert-Shown '1\. Repair'
    }
    It 'updates with the certificates of the relay when this computer has none' { Reset-Fake 'y', '1', '', 'y', '' -Installed; $script:Pem = ''; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-True ($script:DeployPem -match 'BEGIN CERTIFICATE') }
    It 'updates without a question with -Yes, and only for check and update' {
        Reset-Fake -Installed; Start-Fake 'update' @{ Yes = $true; TenantId = $fakeCompany }; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal $script:Deploys.Count 1; Assert-Equal $script:Opened.Count 0
        foreach ($g in '', 'remove') { Reset-Fake -Installed; Start-Fake $g @{ Yes = $true; TenantId = $fakeCompany }; Assert-Equal $script:Exit 1; Assert-Equal $script:Writes.Count 0; Assert-Shown 'only works together' }
    }
    It 'adds and tests alerts' {
        Reset-Fake 'y', '3', '2' -Installed; Start-Fake; Assert-Equal ($script:Tests -join ',') 'teams-it'; Assert-Shown 'on its way to IT alerts'
        Reset-Fake 'y', '3', '1', $fakeLink, 'Service desk', 'y' -Installed; Start-Fake; Assert-Equal $script:Places.Count 2; Assert-Equal $script:Places[1].name 'Service desk'
    }
    It 'makes the script again with a higher version when the checklist is different, and the same when it is not' {
        Reset-Fake 'y', '4', '' -Installed $fakeRel; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal (Get-FakeText 'builtin.json' | ConvertFrom-Json).version $fakeRel
        foreach ($x in 'y', '4', '') { $script:Answers.Enqueue($x) }; Start-Fake; Assert-Equal (Get-FakeText 'builtin.json' | ConvertFrom-Json).version $fakeRel 'nothing is different'
        Set-FakeBlob 'touchdown.json' ((Get-FakeText 'touchdown.json') -replace 'Almost there', 'Nearly there'); foreach ($x in 'y', '4', '') { $script:Answers.Enqueue($x) }; Start-Fake; Assert-Equal (Get-FakeText 'builtin.json' | ConvertFrom-Json).version (Get-TdNextVersion $fakeRel Patch)
    }
    It 'asks before it opens the checklist, and changes nothing after a no' {
        foreach ($x in @('2', 0), @('3', 1), @('4', 1)) { Reset-Fake 'y', $x[0], 'n' -Installed $fakeRel -Locked; Start-Fake; Assert-Equal $script:Exit $x[1] (Get-Shown); Assert-Equal $script:Writes.Count 0 $x[0]; Assert-Shown 'Give your account access while Setup runs' }
        Reset-Fake 'y', 'y' -Installed -Locked; Start-Fake 'check'; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal ($script:RightLog -join ',') 'open,used,close'; Assert-Shown 'The checklist is online'
        Reset-Fake -Installed -Locked; Start-Fake 'check' @{ Yes = $true; TenantId = $fakeCompany }; Assert-Shown 'The checklist is online'; Assert-Equal $script:Right $false
        Reset-Fake 'y', '4', 'y', '' -Installed $fakeRel -Locked; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal $script:Right $false
    }
    It 'updates with one yes when the checklist is closed' {
        Reset-Fake 'y', '1', '', 'y', '' -Installed -Locked; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal ($script:RightLog -join ',') 'open,used,close'
    }
    It 'updates Azure first when somebody only asks for the script and Azure is older' { Reset-Fake 'y', '4', '', 'y', '' -Installed; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal $script:Deploys.Count 1; Assert-Shown 'So Setup updates Azure first' }
    It 'repairs an installation without code, and never takes it for a first setup' { Reset-Fake 'y', '', 'y', '' -Installed $fakeRel; $script:Code = $false; $script:Blobs.Remove('touchdown.json'); $script:Blobs.Remove('builtin.json'); Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Shown 'some of its code is missing'; Assert-Equal $script:Deploys.Count 1; Assert-Equal (Get-FakeText 'touchdown.json') $null }
    It 'keeps the list of allowed sites in a script made from the online checklist' {
        Reset-Fake 'y', '4', '' -Installed $fakeRel; Set-FakeBlob 'builtin.json' ((Get-FakeText 'builtin.json') -replace '^\s*\{', '{ "linkSites": ["contoso.com"],') $fakeRel; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown)
        $in = Get-TdBuiltInText "$out\Touchdown-PlatformScript.ps1" | ConvertFrom-Json; Assert-Equal ($in.linkSites -join ',') 'contoso.com'; Assert-Equal $in.brand.title 'Almost there'; Assert-Equal ((Get-FakeText 'builtin.json' | ConvertFrom-Json).linkSites -join ',') 'contoso.com'; Assert-True ((Get-FakeText 'touchdown.json') -notmatch 'linkSites')
    }
    It 'stops with -Yes, before anything is changed, when the build would ask something' {
        $go = { Start-Fake 'update' @{ Yes = $true; TenantId = $fakeCompany }; Assert-Equal $script:Exit 1 (Get-Shown); Assert-Equal $script:Writes.Count 0; Assert-Shown 'Nothing was changed'; Assert-True (((Get-Shown) -replace '\s+', ' ') -match "Start-TouchdownSetup\.ps1 -Update -TenantId $fakeCompany -ResourceGroup rg-touchdown") (Get-Shown) }
        Reset-Fake -Installed; $script:MoreSettings = @{ MY_PROXY = 'secret-value' }; & $go; Assert-Shown 'MY_PROXY'; Assert-NotShown 'secret-value'
        Reset-Fake -Installed; $script:Things = @($script:Things | Where-Object { $_ -ne "touchdown-$script:Sfx" }); $script:GoneVault = @{ name = "touchdown-$script:Sfx" }; & $go; Assert-Shown 'Key Vault \S+ was deleted'
    }
    It 'does not replace an alert place with the same name by itself' { Reset-Fake 'y', '3', '1', $fakeLink, '', 'y' -Installed; Start-Fake; Assert-Equal ($script:Places.name -join ',') 'IT alerts,IT alerts-2' }
    It 'hands removing over, with what that part needs, and says with the exit code if it is done' {
        foreach ($x in @($true, 0), @($false, 1)) { $script:Gone = $x[0]; function Invoke-TdRemoval { param($Setup) $script:Got = $Setup; $script:Gone }; Reset-Fake 'y', '5' -Installed -Locked; Start-Fake; Assert-Equal $script:Exit $x[1] (Get-Shown); Assert-Equal "$($script:Got.Company) $($script:Got.Suffix) $($script:Got.Group)" "Contoso $script:Sfx /subscriptions/$fakeSub2/resourceGroups/rg-touchdown"; Assert-Equal $script:Writes.Count 0 }
    }
    It 'checks, and says with the exit code if something fails' {
        Reset-Fake 'y' -Installed; Start-Fake 'check'; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal $script:Writes.Count 0; Assert-Shown '\d+ OK, \d+ WARN, 0 FAIL'
        Reset-Fake 'y', '2' -Installed; $script:CertOn = $false; Start-Fake; Assert-Equal $script:Exit 1; Assert-Shown 'FAIL  The relay does not ask for a certificate'
    }
    It 'says so when there is nothing to check, update or remove' { foreach ($g in 'check', 'update', 'remove') { Reset-Fake 'y'; Start-Fake $g; Assert-Equal $script:Exit 1; Assert-Shown 'There is no Touchdown' } }
}

Describe 'Setup, when Touchdown was there and nothing is online' {
    function Set-FakeOffline { param([switch]$NoScript) $script:Blobs.Remove('touchdown.json'); if ($NoScript) { $script:Blobs.Remove('builtin.json') }; Remove-Item "$out\Touchdown-PlatformScript.ps1" -Force -ErrorAction SilentlyContinue }
    $yes = @{ Yes = $true; TenantId = $fakeCompany }; $own = [IO.File]::ReadAllText("$root\touchdown.json").Replace('CHANGE-ME', 'contoso')
    It 'builds the code, puts nothing online on Enter, and makes no script from the starter' {
        foreach ($v in '', '1.1.9', $fakeRel) { foreach ($lock in $true, $false) {
            Reset-Fake 'y', '1', '', 'y', '' -Installed $v -Locked:$lock; Set-FakeOffline -NoScript; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal $script:Answers.Count 0; Assert-Equal $script:Deploys.Count 1 "'$v'"
            foreach ($f in 'touchdown.json', 'builtin.json') { Assert-Equal (Get-FakeText $f) $null $f }; Assert-True (-not (Test-Path "$out\Touchdown-PlatformScript.ps1")); Assert-Shown 'your computers use the one inside the script they got from Intune'; Assert-Shown 'No new script was made'; Assert-Shown 'Build-TouchdownPackage\.ps1 -RelayUrl https://touchdown-relay-'; Assert-NotShown 'setup did not finish|company''s name'
        } }
    }
    It 'changes nothing about the checklist with -Yes, and says so' {
        Reset-Fake -Installed '' -Locked; Set-FakeOffline -NoScript; Start-Fake 'update' $yes; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal $script:Deploys.Count 1; Assert-Equal @($script:Writes -like 'Blob *').Count 0; Assert-Shown 'Setup changed nothing about that'
        Reset-Fake -Installed; Set-FakeOffline; Start-Fake 'update' $yes; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal (Get-FakeText 'touchdown.json') $null; Assert-Equal (Get-TdBuiltInText "$out\Touchdown-PlatformScript.ps1" | ConvertFrom-Json).brand.title 'Finishing your setup' 'the script has what the last one had'
    }
    It 'puts the checklist of the last script online when somebody chooses that' {
        Reset-Fake 'y', '1', '', 'y', '1', '' -Installed; Set-FakeOffline; Set-FakeBlob 'builtin.json' ((Get-FakeText 'builtin.json') -replace 'Finishing your setup', 'Our own words') '1.1.9'; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal (Get-FakeText 'touchdown.json' | ConvertFrom-Json).brand.title 'Our own words'; Assert-Shown 'The checklist is online'
    }
    It 'takes a file, says what is wrong with it, and keeps its policy and its sites' {
        $good = "$TestDrive\own.json"; [IO.File]::WriteAllText($good, ($own -replace '^\s*\{', '{ "linkSites": ["contoso.service-now.com", "contoso.sharepoint.com"],').Replace('"version": "1.0.0"', '"version": "9.4.0"')); [IO.File]::WriteAllText("$TestDrive\bad.json", '{ "a": 1 }')
        Reset-Fake 'y', '1', '', 'y', '1', "$TestDrive\none.json", '1', "$TestDrive\bad.json", '1', "$root\touchdown.json", '1', '', '1', "`"$good`"", '' -Installed ''; Set-FakeOffline -NoScript; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Shown 'no file with that name'; Assert-Shown 'cannot go online'; Assert-Shown 'still an example address'
        $on = Get-FakeText 'touchdown.json' | ConvertFrom-Json; Assert-Equal $on.accept.mustAnswer $true; Assert-Equal $on.relayUrl "https://touchdown-relay-$script:Sfx.azurewebsites.net"; Assert-True (-not $on.PSObject.Properties['linkSites']); $in = Get-TdBuiltInText "$out\Touchdown-PlatformScript.ps1" | ConvertFrom-Json; Assert-Equal $in.linkSites.Count 2; Assert-Equal $in.version '9.4.1' 'computers keep the higher number'
        Reset-Fake 'y', '1', '', 'y', '1', "$out\Touchdown-PlatformScript.ps1", '' -Installed ''; $script:Blobs.Remove('touchdown.json'); $script:Blobs.Remove('builtin.json'); Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal (Get-FakeText 'touchdown.json' | ConvertFrom-Json).accept.mustAnswer $true 'the script file works too'
    }
    It 'refuses a file that the computers would refuse' {
        $c = $own | ConvertFrom-Json; $c.items[0] | Add-Member -NotePropertyName fix -NotePropertyValue ([pscustomobject]@{ label = 'Open'; open = @('C:\Windows\System32\calc.exe') }) -Force; [IO.File]::WriteAllText("$TestDrive\calc.json", ($c | ConvertTo-Json -Depth 30))
        Reset-Fake 'y', '1', '', 'y', '2', "$TestDrive\calc.json", '', '' -Installed; Set-FakeOffline; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Shown 'Every computer would refuse this'; Assert-Equal (Get-FakeText 'touchdown.json') $null
    }
    It 'refuses a JPEG that says it is a PNG, and takes a real PNG' {
        $make = { param($Bytes, $Name) $c = $own | ConvertFrom-Json; $c.brand | Add-Member logo ('data:image/png;base64,' + [Convert]::ToBase64String([byte[]]$Bytes)) -Force; [IO.File]::WriteAllText("$TestDrive\$Name", ($c | ConvertTo-Json -Depth 30)) }
        & $make (0xFF, 0xD8, 0xFF, 0xE0, 0, 16, 74, 70, 73, 70) 'jpeg.json'; & $make (0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2) 'png.json'
        Reset-Fake 'y', '1', '', 'y', '1', "$TestDrive\jpeg.json", '', '' -Installed ''; Set-FakeOffline -NoScript; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Shown 'The logo is not a real PNG picture'; foreach ($f in 'touchdown.json', 'builtin.json') { Assert-Equal (Get-FakeText $f) $null $f }
        Reset-Fake 'y', '1', '', 'y', '1', "$TestDrive\png.json", '' -Installed ''; Set-FakeOffline -NoScript; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-NotShown 'not a real PNG'; Assert-Equal (Get-FakeText 'touchdown.json' | ConvertFrom-Json).brand.logo ($(Get-Content "$TestDrive\png.json" -Raw | ConvertFrom-Json).brand.logo)
    }
    It 'puts the starter online only after a warning and a yes' {
        Reset-Fake 'y', '1', '', 'y', '3', 'n', '', '' -Installed; Set-FakeOffline; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Shown 'within about 15 minutes'; Assert-Shown 'your policy are gone'; Assert-Equal (Get-FakeText 'touchdown.json') $null
        Reset-Fake 'y', '1', '', 'y', '2', 'y', '', '', '' -Installed ''; Set-FakeOffline -NoScript; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal (Get-FakeText 'touchdown.json' | ConvertFrom-Json).items.Count 4
    }
    It 'asks the same when somebody only wants the script' { Reset-Fake 'y', '4', '' -Installed $fakeRel; Set-FakeOffline -NoScript; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal (Get-FakeText 'touchdown.json') $null; Assert-Shown 'It stays that way'; Assert-Equal $script:Deploys.Count 0 }
    It 'does not believe the mark when a computer reported already' { Reset-Fake 'y', '' -Installed $fakeRel; $script:Tags['touchdown-setup'] = 'started'; $script:Ran = $true; Set-FakeOffline; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Shown '4\. Make the script'; Assert-Equal $script:Writes.Count 0 }
    It 'knows the example touchdown.json from your own' {
        Assert-Equal (Get-TdOwnChecklist $root) $null; $r = "$TestDrive\mine"; [void](New-Item -ItemType Directory $r); Assert-Equal (Get-TdOwnChecklist $r) $null; [IO.File]::WriteAllText("$r\touchdown.json", $own.Replace('https://contoso.azurewebsites.net', 'https://CHANGE-ME.azurewebsites.net')); Assert-Equal (Get-TdOwnChecklist $r) "$r\touchdown.json"
    }
}

Describe 'Setup, when removing stopped halfway' {
    $half = { param([string[]]$Answer, [string[]]$Left = @('touchdown-plan', "touchdown$script:Sfx")) Reset-Fake $Answer -Installed $fakeRel -Locked; $script:Things = @($Left); $script:Got = $null }
    function Invoke-TdRemoval { param($Setup) $script:Got = $Setup; $true }
    It 'continues with -Remove when the relay is gone' {
        & $half 'y'; Start-Fake 'remove'; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal "$($script:Got.Suffix) $($script:Got.Group)" "$script:Sfx /subscriptions/$fakeSub2/resourceGroups/rg-touchdown"
        & $half 'y' @(); $script:Tags['touchdown-setup'] = 'removing'; Start-Fake 'remove'; Assert-Equal $script:Exit 0 (Get-Shown); Assert-True $script:Got 'only the group is left'
        & $half 'y' "touchdownrec$script:Sfx"; Start-Fake 'remove'; Assert-True $script:Got
        & $half 'y'; Start-Fake 'remove' @{ ResourceGroup = 'rg-other' }; Assert-Equal $script:Exit 1; Assert-Equal $script:Got $null
    }
    It 'says so in a plain Setup, and offers to finish it' {
        & $half 'y', '1'; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-True $script:Got; Assert-Shown 'only partly there'; Assert-Shown 'touchdown-plan'; Assert-Shown '1\. Finish removing it'; Assert-Equal $script:Deploys.Count 0
        & $half 'y', ''; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal $script:Got $null; Assert-Equal $script:Writes.Count 0
        Reset-Fake 'y', '1' -Installed $fakeRel; $script:Tags['touchdown-setup'] = 'removing'; Start-Fake; Assert-Shown 'only partly there' 'the relay can still be there too'
    }
    It 'builds it again when somebody chooses that, and does not put the starter online by itself' {
        & $half 'y', '2', 'y', '', '', ''; $script:Settings = @{}; $script:Blobs.Clear(); $script:Zone = 'Europe/Amsterdam'; $script:Answers.Clear(); foreach ($a in 'y', '2', '', '', 'y', '', '') { $script:Answers.Enqueue($a) }; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Equal $script:Deploys.Count 1; Assert-Equal (Get-FakeText 'touchdown.json') $null; Assert-Shown 'no new one was made'
    }
    It 'just goes on with a first setup that has no relay yet, and after a removal that is complete' {
        & $half 'y'; $script:Tags['touchdown-setup'] = 'started'; Start-Fake; Assert-NotShown 'only partly there'; Assert-Shown 'Where should Touchdown live'
        & $half 'y' "touchdownrec$script:Sfx"; Start-Fake; Assert-NotShown 'only partly there'; Assert-Shown 'Where should Touchdown live'
    }
}

Describe 'Setup, small decisions' {
    It 'guesses a region from the time zone' { foreach ($x in @('Europe/Amsterdam', 'westeurope'), @('America/Chicago', 'southcentralus'), @('Europe/London', 'uksouth'), @('Asia/Tokyo', 'japaneast'), @('Etc/UTC', '')) { Assert-Equal (Get-TdRegionGuess $x[0]) $x[1] } }
    It 'makes the same names as the deploy script' { $t = Get-Content "$root\Azure\Deploy-TouchdownRelay.ps1" -Raw; Assert-True ($t -match [regex]::Escape('GetBytes("$SubscriptionId/$ResourceGroup".ToLowerInvariant())')) 'the deploy script makes its names in another way now'; Assert-Equal (Get-TdSuffix 'A' 'B').Length 8 }
    It 'follows the steps of the real deploy script' { $t = Get-Content "$root\Azure\Deploy-TouchdownRelay.ps1" -Raw; $s = Get-Content "$root\Azure\Touchdown.Setup.ps1" -Raw; foreach ($m in 'subscription and resource group', 'sign-in for the live', '^Building in Azure', 'look up devices', 'who is an admin', 'Uploading the code') { Assert-True $s.Contains("'$m'"); Assert-True ($t -match "Step '$($m.TrimStart('^').Replace('sign-in for', '[^'']*sign-in for'))" -or $t -match "Step '[^']*$($m.TrimStart('^'))") $m } }
    It 'knows Owner from less' {
        Assert-True (Test-TdAllowed @(@{ actions = '*'; notActions = @() }) 'Microsoft.Authorization/roleAssignments/write'); Assert-True (-not (Test-TdAllowed @(@{ actions = '*'; notActions = 'Microsoft.Authorization/*/Write' }) 'Microsoft.Authorization/roleAssignments/write'))
        Assert-True (Test-TdAllowed @(@{ actions = '*'; notActions = 'Microsoft.Authorization/*/Write' }, @{ actions = 'Microsoft.Authorization/*' }) 'Microsoft.Authorization/roleAssignments/write') 'Contributor and User Access Administrator together'
    }
    It 'accepts Owner on the group only when the services are on' {
        $s = [pscustomobject]@{ SubPath = '/subscriptions/x'; Group = '/subscriptions/x/resourceGroups/g'; GroupName = 'g'; GroupThere = $true; Subscription = 'Test' }; Reset-Fake; $script:GroupRights = $script:Rights; $script:Rights = @(@{ actions = '*/read' })
        Assert-Equal (Get-TdAzureCheck $s @()).Mark 'OK'; Assert-Equal (Get-TdAzureCheck $s 'Microsoft.Web').Mark 'STOP'; $s.GroupThere = $false; Assert-Equal (Get-TdAzureCheck $s @()).Mark 'STOP'
    }
    It 'puts the certificates of this computer and of the file together' {
        $r = "$TestDrive\ca"; [void](New-Item -ItemType Directory $r); [IO.File]::WriteAllText("$r\intune-ca.pem", (New-FakeCa 900 'Another root')); Reset-Fake; $c = Get-TdCaCheck $r; Assert-Equal $c.Check.Mark 'OK'; Assert-True ($c.Check.Text -match 'certificates: 2, from this computer and intune-ca\.pem') $c.Check.Text; Assert-Equal @(Get-TdCertificateList $c.Pem).Count 2
        [IO.File]::WriteAllText("$r\intune-ca.pem", 'rubbish'); $script:Pem = ''; Assert-Equal (Get-TdCaCheck $r).Check.Mark 'STOP'
    }
    It 'says which company this computer belongs to, and only warns when it is another one' {
        $r = "$TestDrive\pc"; [void](New-Item -ItemType Directory $r); Reset-Fake
        $c = @((Get-TdCaCheck $r '' $fakeCompany 'Contoso').Check); Assert-Equal $c.Count 1; Assert-Equal $c[0].Mark 'OK'; Assert-True ($c[0].Text -match 'in the Intune of Contoso\.$') $c[0].Text
        $script:PcCompany = $fakeSub; $x = Get-TdCaCheck $r '' $fakeCompany 'Contoso'; $c = @($x.Check); Assert-Equal ($c.Mark -join ',') 'OK,WARN'; Assert-True ($c[1].Text -match "another company \(tenant $fakeSub\), not of Contoso.+Export-IntuneCa") $c[1].Text; Assert-Equal @(Get-TdCertificateList $x.Pem).Count 1
        [IO.File]::WriteAllText("$r\intune-ca.pem", (New-FakeCa 900 'Another root')); Assert-True (@((Get-TdCaCheck $r '' $fakeCompany 'Contoso').Check)[1].Text -match 'check that intune-ca\.pem')
        $script:PcCompany = $null; Assert-Equal @((Get-TdCaCheck $r '' $fakeCompany 'Contoso').Check).Count 1 'not known: nothing is said'
        $script:PcCompany = $fakeSub; $script:Pem = ''; Assert-Equal @((Get-TdCaCheck $r '' $fakeCompany 'Contoso').Check).Count 1 'only the file is used: this computer does not matter'
    }
    It 'goes on with a computer of another company' {
        Reset-Fake $first; $script:PcCompany = $fakeSub; Start-Fake; Assert-Equal $script:Exit 0 (Get-Shown); Assert-Shown 'WARN\s+Intune certificates: this computer is in the Intune of another'; Assert-Equal $script:Deploys.Count 1
    }
    It 'reads the company of this computer only from the enrollment that has its certificate' {
        $k = "HKCU:\Software\TouchdownTest-$([guid]::NewGuid())"; $add = { param($Name, $Thumb, $Id) [void](New-Item "$k\$Name" -Force); Set-ItemProperty "$k\$Name" DMPCertThumbPrint $Thumb; Set-ItemProperty "$k\$Name" AADTenantID $Id }
        try {
            & $add 'old' 'BBBB' $fakeSub2; & $add 'now' 'AAAA' $fakeCompany; [void](New-Item "$k\empty")
            Assert-Equal (& $realLocalCompany -Key $k -Thumbprint 'aaaa') $fakeCompany
            foreach ($t in 'CCCC', '') { Assert-True (-not (& $realLocalCompany -Key $k -Thumbprint $t)) "nothing for '$t'" }
            & $add 'twice' 'AAAA' $fakeSub; Assert-True (-not (& $realLocalCompany -Key $k -Thumbprint 'AAAA')) 'two answers are no answer'
            & $add 'odd' 'DDDD' 'rubbish'; Assert-True (-not (& $realLocalCompany -Key $k -Thumbprint 'DDDD'))
            Assert-True (-not (& $realLocalCompany -Key "$k\gone" -Thumbprint 'AAAA'))
        } finally { Remove-Item -LiteralPath $k -Recurse -Force }
    }
    It 'says errors in plain words' {
        $e = Get-TdPlainError 'Azure said no (HTTP 403): {"error":{"code":"AuthorizationFailed","message":"The client does not have authorization."}}'; Assert-True ($e.Plain -match 'not allowed'); Assert-Equal $e.Said 'The client does not have authorization.'
        $e = Get-TdPlainError 'The time zone is not known. Nothing was changed.'; Assert-Equal $e.Plain 'The time zone is not known.'; Assert-Equal (Get-TdPlainError 'x {"message":"RequestDisallowedByPolicy because"}').Plain.Substring(0, 8) 'A policy'
    }
    It 'reads help desk addresses the way people type them' { foreach ($x in @('help.contoso.com', 'https://help.contoso.com'), @('https://a.b/c?d=1', 'https://a.b/c?d=1'), @('http://a.b', ''), @('javascript:x', ''), @('help desk', ''), @('', '')) { Assert-Equal (ConvertTo-TdHelpDeskUrl $x[0]) $x[1] $x[0] } }
}
Remove-Item $out -Recurse -Force -ErrorAction SilentlyContinue
