. C:\otpeek-test\uia.ps1
$w = Win 'OTPeek' 10; Front $w
try { Invoke (ById $w 'CloseButton' 3) } catch { try { Invoke (ById $w 'PrimaryButton' 3) } catch {} }
Start-Sleep 1
$p = Get-AppxPackage Otpeek; "pkg=$($p.Version) pfn=$($p.PackageFamilyName) sig=$($p.SignatureKind)"
"proc=" + ((Get-Process Otpeek -EA SilentlyContinue | % { "$($_.Id) $($_.Path)" }) -join ';')
Get-ChildItem (DataDir) -File | % { "{0} {1} {2}" -f $_.Name, $_.Length, (Get-FileHash $_.FullName).Hash.Substring(0,16) }
Copy-Item (DataDir) C:\otpeek-test\pre-upgrade-data -Recurse -Force
Select-Nav (ById $w 'AllAccountsNavItem'); Start-Sleep 3
$t = Now; Names $w | Select-String 'name=(alice|bob|\d{3} \d{3}|\d{4} \d{4})$' | % { $_.Line }
"expected now=$t alice=$(Totp 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ' $t 30 6) bob=$(Totp 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA' $t 60 8 'SHA256')"
