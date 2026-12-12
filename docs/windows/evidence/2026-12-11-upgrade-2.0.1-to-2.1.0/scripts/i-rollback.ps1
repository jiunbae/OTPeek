. C:\otpeek-test\common.ps1
State 'start (2.1.0 via staged reuse)'
try { Add-AppxPackage -Path C:\otpeek-test\v201\OTPeek_2.0.1.0_x64.msixbundle -ForceApplicationShutdown -EA Stop; 'R1 plain downgrade unexpectedly worked' }
catch { 'R1 plain downgrade refused: HRESULT=0x{0:X8} ' -f $_.Exception.HResult + ($_.Exception.Message -split "`n")[0].Substring(0, 60) }
State 'after refused downgrade'
Add-AppxPackage -Path C:\otpeek-test\v201\OTPeek_2.0.1.0_x64.msixbundle -ForceUpdateFromAnyVersion -ForceApplicationShutdown
State 'after forced downgrade'
$w = OpenApp
Codes $w 'R1 2.0.1 after rollback'
Select-Nav (ById $w 'SettingsItem'); Start-Sleep 4; "R1 settings: " + (SettingsState $w)
Select-Nav (ById $w 'AllAccountsNavItem'); Start-Sleep 2
