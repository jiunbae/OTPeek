. C:\otpeek-test\common.ps1
Get-Process Otpeek -EA SilentlyContinue | Stop-Process -Force; Start-Sleep 2
Remove-AppxPackage (Get-AppxPackage Otpeek).PackageFullName
"R3 data dir after remove: " + (Test-Path (DataDir))
$o = & powershell -NoProfile -ExecutionPolicy Bypass -File C:\otpeek-test\v210\Install-OTPeek.ps1 2>&1; "R3 fresh install exit=$LASTEXITCODE"
Start-Process C:\otpeek-test\backup-201.otpvault; Start-Sleep 30
$w = Win 'OTPeek' 30; Front $w
"R3 dialogs: " + ((Names $w | Select-String 'Window\] id= name=|Edit\]' | % { ($_.Line -split 'name=')[1] }) -join ',')
$e = (AllOf $w 'Edit') | ? { $_.Current.Name -match 'assword' } | Select -First 1
if ($e) { SetVal $e 'BackupTest-201!'; Invoke (ById $w 'PrimaryButton'); Start-Sleep 6 }
"R3 after restore dialogs: " + ((Names $w | Select-String 'Window\] id= name=' | % { ($_.Line -split 'name=')[1] }) -join ',')
try { Invoke (ById $w 'CloseButton' 3) } catch {}
Start-Sleep 2
Codes $w 'R3 restored from 2.0.1 backup'
State 'R3'
