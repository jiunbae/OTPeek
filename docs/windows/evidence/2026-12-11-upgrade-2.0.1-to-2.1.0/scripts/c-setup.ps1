. C:\otpeek-test\uia.ps1
$w = Win 'OTPeek' 10
$uris = @(
 'otpauth://totp/UpgradeTest:alice?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=UpgradeTest&algorithm=SHA1&digits=6&period=30',
 'otpauth://totp/UpgradeTest:bob?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA&issuer=UpgradeTest&algorithm=SHA256&digits=8&period=60')
foreach ($u in $uris) {
  Set-Clipboard -Value $u
  $w = Win 'OTPeek' 10
  [M]::SetForegroundWindow([IntPtr]$w.Current.NativeWindowHandle) | Out-Null; Start-Sleep 1
  ClickEl (ById $w 'PasteUriNavItem'); Start-Sleep 3
  try { Invoke (ById $w 'SaveButton' 10); Start-Sleep 3; "saved $($u.Split('?')[0])" } catch { "save failed: $_"; Names $w | Select -Last 30 }
}
Start-Sleep 2
Names $w | Select-String 'alice|bob|UpgradeTest|^\[Text\] id=\S* name=\d' | % { $_.Line }
$t = Now; "now=$t alice=$(Totp 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ' $t 30 6) bob=$(Totp 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA' $t 60 8 'SHA256')"
Get-ChildItem (DataDir) | Select Name, Length | Format-Table -Auto | Out-String
