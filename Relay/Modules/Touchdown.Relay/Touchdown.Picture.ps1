<#
  Touchdown.Picture.ps1
  Checks the pictures in a checklist before it is published. Loaded by Touchdown.Builder.ps1 for the Configurator, and by Azure\Touchdown.Checklist.ps1 for Setup and Set-TouchdownChecklist.ps1.
  Not in the package for computers: there the window checks a picture itself, and leaves out one that is not right.
#>

function Get-TdPictureProblem {
    <# Pictures that say they are a PNG but do not start with the 8 bytes of one. Nothing means good. #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    try { $brand = ($Text | ConvertFrom-Json -AsHashtable -Depth 30)['brand'] } catch { return }          # not a checklist: the other checks say so
    if ($brand -isnot [Collections.IDictionary]) { return }
    foreach ($p in @(@('logo', 'The logo'), @('logoDark', 'The logo for dark mode'), @('icon', 'The picture on the taskbar'))) {
        $v = $brand[$p[0]]; if ($v -isnot [string] -or -not $v.StartsWith('data:image/png;base64,', [StringComparison]::Ordinal)) { continue }          # the other checks refuse anything else
        $head = ''; try { $b = [Convert]::FromBase64String($v.Substring(22)); if ($b.Length -ge 8) { $head = [Convert]::ToHexString($b, 0, 8) } } catch { }
        if ($head -cne '89504E470D0A1A0A') { "$($p[1]) is not a real PNG picture. Upload it again." }
    }
}
