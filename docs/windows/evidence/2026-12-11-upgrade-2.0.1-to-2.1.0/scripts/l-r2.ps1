. C:\otpeek-test\common.ps1
Copy-Item (DataDir) C:\otpeek-test\post-210-data -Recurse -Force
State 'R2 before'
Add-AppxPackage -Path C:\otpeek-test\v201\OTPeek_2.0.1.0_x64.msixbundle -ForceUpdateFromAnyVersion -ForceApplicationShutdown
State 'R2 after forced downgrade'
$w = OpenApp; Start-Sleep 3
Codes $w 'R2 2.0.1 reading 2.1.0-written vault'
"R2 count: " + (ById $w 'AllAccountsNavItem').Current.Name
"R2 dialogs: " + ((Names $w | Select-String 'Window\] id= name=' | % { ($_.Line -split 'name=')[1] }) -join ',')
Select-Nav (ById $w 'SettingsItem'); Start-Sleep 4; "R2 settings: " + (SettingsState $w)
Select-Nav (ById $w 'AllAccountsNavItem'); Start-Sleep 2
# U2: forward again with the release script
$o = & powershell -NoProfile -ExecutionPolicy Bypass -File C:\otpeek-test\v210\Install-OTPeek.ps1 2>&1; "U2 installer exit=$LASTEXITCODE :: " + (($o | Out-String).Trim() -replace "`r?`n", ' / ')
$w = OpenApp; Start-Sleep 3
Codes $w 'U2 2.1.0 again'
State 'U2'
