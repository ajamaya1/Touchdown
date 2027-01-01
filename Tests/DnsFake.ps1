# What Azure answers about an own name, in the form it really uses, and a pretend DNS. Loaded by Azure.Tests.ps1 and SetupFakes.ps1.
# $script:Dns has what Azure sees. A part that is not in there is not in the answer: the real one had no TxtRecords at all, although the record was there.
# $script:DnsTxt has the TXT records in DNS, by name. $script:DnsJson gives the answer in JSON, the way Azure documents it.
$script:DnsTxt = @{}; $script:DnsJson = $false

function Get-FakeNameAnswer {
    if ($script:DnsJson) { return [pscustomobject]@{ StatusCode = 200; Content = (@{ properties = $script:Dns } | ConvertTo-Json -Depth 5) } }
    $list = { param($Tag, $Key) if ($script:Dns.ContainsKey($Key)) { "<$Tag xmlns:d2p1=`"http://schemas.microsoft.com/2003/10/Serialization/Arrays`">$(-join @($script:Dns[$Key] | ForEach-Object { "<d2p1:string>$_</d2p1:string>" }))</$Tag>" } }
    $yes = { param($Key) if ($script:Dns[$Key]) { 'true' } else { 'false' } }
    [pscustomobject]@{ StatusCode = 200; Content = '<CustomHostnameAnalysisResult xmlns="http://schemas.microsoft.com/windowsazure" xmlns:i="http://www.w3.org/2001/XMLSchema-instance">' +
        '<ARecords xmlns:d2p1="http://schemas.microsoft.com/2003/10/Serialization/Arrays"><d2p1:string>192.0.2.10</d2p1:string></ARecords>' + (& $list 'AlternateTxtRecords' 'alternateTxtRecords') + (& $list 'CNameRecords' 'cNameRecords') +
        "<CustomDomainVerificationTest>$($script:Dns.customDomainVerificationTest ?? 'Failed')</CustomDomainVerificationTest><HasConflictAcrossSubscription>$(& $yes 'hasConflictAcrossSubscription')</HasConflictAcrossSubscription>" +
        "<HasConflictOnScaleUnit>$(& $yes 'hasConflictOnScaleUnit')</HasConflictOnScaleUnit><IsHostnameAlreadyVerified>false</IsHostnameAlreadyVerified>$(& $list 'TxtRecords' 'txtRecords')</CustomHostnameAnalysisResult>" }
}
function Find-FakeTxt { param($Name) $script:DnsTxt[$Name] }
