. C:\otpeek-test\uia.ps1
$w = Win 'OTPeek' 10; Front $w
Select-Nav (ById $w 'SettingsItem'); Start-Sleep 4
"before: " + (SettingsState $w)
$f = Join-Path (DataDir) 'settings.dat'; "settings.dat exists=$(Test-Path $f)"
Combo-Set $w (ById $w 'ClipboardClearCombo') '1 minute'
Combo-Set $w (ById $w 'ThemeCombo') 'Dark'
Toggle-Flip (ById $w 'ShowFaviconsToggle'); Start-Sleep 2
"after: " + (SettingsState $w)
Get-ChildItem (DataDir) -File | Select Name, Length, LastWriteTime | Format-Table -Auto | Out-String
