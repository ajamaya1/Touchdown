# What digital signage shows to somebody who is signed in. See Get-TdWallBoard. The same sign-in and access list as the live page.
# ?site= only the setups with this group tag. ?people=1 with the user names, only when the person at the page asks for them. A TV never comes here: see TvData.
param($Request, $TriggerMetadata)
Import-Module Touchdown.Relay

$me = Get-TdCaller $Request
if ($me.Code -ne 200) { Push-OutputBinding -Name Response -Value ([HttpResponseContext](New-TdAnswer $me.Code @{ message = $me.Message })); return }
try {
    $site = Limit-TdText ([string]$Request.Query['site']) 40; if ($site -match '[@,]') { $site = '' }
    $answer = Set-TdWallBody (New-TdAnswer 200 '') (Get-TdWallPart -Site $site -Names $true -Show names -SignedIn -People:([string]$Request.Query['people'] -ceq '1')) $Request.Headers
} catch {
    Write-TdLost $_ 'Digital signage'
    $answer = New-TdLostAnswer $_ 'Could not read digital signage.'
}
Push-OutputBinding -Name Response -Value ([HttpResponseContext]$answer)
