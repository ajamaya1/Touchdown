# Plain checks, so the tests run on the old Pester that ships with Windows and on new ones.
function Assert-Equal { param($Actual, $Expected, [string]$Why = '') if ("$Actual" -cne "$Expected") { throw "Expected '$Expected' but got '$Actual'. $Why" } }
function Assert-True  { param($Value, [string]$Why = 'Expected true.') if (-not $Value) { throw $Why } }
function Assert-Throws { param([scriptblock]$Code, [string]$Like = '*') try { & $Code | Out-Null } catch { if ("$($_.Exception.Message)" -like $Like) { return }; throw "Wrong error: $($_.Exception.Message)" }; throw 'Expected an error.' }
