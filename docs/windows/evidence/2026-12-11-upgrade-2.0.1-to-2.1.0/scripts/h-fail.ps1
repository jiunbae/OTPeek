. C:\otpeek-test\uia.ps1
function State([string]$label) {
  $p = Get-AppxPackage Otpeek
  $h = (Get-ChildItem (DataDir) -File | ? Name -ne 'startup.log' | % { "$($_.Name):$((Get-FileHash $_.FullName).Hash.Substring(0,12))" }) -join ' '
  "[$label] pkg=$($p.Version) status=$($p.Status) proc=$((Get-Process Otpeek -EA SilentlyContinue).Id) $h" }
$d = 'C:\otpeek-test\v210'
State 'start'
"trusted test cert? " + [bool](Get-ChildItem Cert:\LocalMachine\TrustedPeople | ? Thumbprint -eq '118A982864DFFFDA77B1E7A4DE6A6D75E74BA4B5')
# F1: signature not trusted
try { Add-AppxPackage -Path "$d\OTPeek_2.1.0.0_x64.msixbundle" -ForceApplicationShutdown -EA Stop; 'F1 unexpectedly installed' }
catch { 'F1 failed as expected: ' + ($_.Exception.Message -split "`n")[0] + ' HRESULT=0x{0:X8}' -f $_.Exception.HResult }
State 'after F1'
# F2: corrupted bundle (one byte flipped in the middle)
$bad = 'C:\otpeek-test\corrupt\OTPeek_2.1.0.0_x64.msixbundle'; New-Item -ItemType Directory -Force (Split-Path $bad) | Out-Null
Copy-Item "$d\OTPeek_2.1.0.0_x64.msixbundle" $bad -Force; Copy-Item "$d\OTPeek-Test.cer", "$d\Install-OTPeek.ps1" (Split-Path $bad) -Force
$fs = [IO.File]::Open($bad, 'Open', 'ReadWrite'); $fs.Position = 40000000; $b = $fs.ReadByte(); $fs.Position = 40000000; $fs.WriteByte($b -bxor 0xFF); $fs.Close()
"F2 signature status: $((Get-AuthenticodeSignature $bad).Status)"
$o = & powershell -NoProfile -ExecutionPolicy Bypass -File "$(Split-Path $bad)\Install-OTPeek.ps1" 2>&1; "F2 installer script: exit=$LASTEXITCODE " + (($o | Out-String).Trim() -split "`n" | Select -First 1)
State 'after F2 script'
Import-Certificate -FilePath "$d\OTPeek-Test.cer" -CertStoreLocation Cert:\LocalMachine\TrustedPeople | Out-Null
try { Add-AppxPackage -Path $bad -ForceApplicationShutdown -EA Stop; 'F2 direct unexpectedly installed' }
catch { 'F2 direct failed as expected: ' + ($_.Exception.Message -split "`n")[0] + ' HRESULT=0x{0:X8}' -f $_.Exception.HResult }
Get-ChildItem Cert:\LocalMachine\TrustedPeople | ? Thumbprint -eq '118A982864DFFFDA77B1E7A4DE6A6D75E74BA4B5' | Remove-Item
State 'after F2 direct'
if (-not (Get-Process Otpeek -EA SilentlyContinue)) { Launch; Start-Sleep 20 }
$w = Win 'OTPeek' 30; $t = Now
"after failures UI: " + ((Names $w | Select-String 'name=(alice|bob|\d{3} \d{3}|\d{4} \d{4}|Vault is locked)$' | % { ($_.Line -split 'name=')[1] }) -join ', ')
"expected alice=$(Totp 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ' $t 30 6) bob=$(Totp 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA' $t 60 8 'SHA256')"
Remove-Item C:\otpeek-test\corrupt -Recurse -Force
