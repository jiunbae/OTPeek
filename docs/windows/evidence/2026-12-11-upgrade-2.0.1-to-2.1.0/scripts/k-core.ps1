. C:\otpeek-test\common.ps1
$w = OpenApp
# C1 add account via clipboard paste
Set-Clipboard -Value 'otpauth://totp/UpgradeTest:carol?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=UpgradeTest'
ClickEl (ById $w 'PasteUriNavItem'); Start-Sleep 3
try { Invoke (ById $w 'SaveButton' 10); Start-Sleep 3; 'C1 carol saved' } catch { "C1 save failed: $_" }
Codes $w 'C1 after add'
State 'C1 vault rewritten?'
# C2 copy code
while ((Now) % 30 -gt 20) { Start-Sleep 1 }
Set-Clipboard -Value 'sentinel'
$row = AllOf $w 'ListItem' | ? { $_.FindFirst($TS::Descendants, (New-Object System.Windows.Automation.PropertyCondition($A::NameProperty, 'alice'))) } | Select -First 1
Invoke ($row.FindFirst($TS::Descendants, (New-Object System.Windows.Automation.PropertyCondition($A::NameProperty, 'Copy one-time code')))); Start-Sleep 2
$t = Now; "C2 clipboard=$(Get-Clipboard) expected alice=$(Totp $SA $t 30 6)"
# C3 export backup (2.1.0 asks to confirm)
Select-Nav (ByName $w 'Backup & Restore'); Start-Sleep 3
Invoke (ById $w 'ExportButton'); Start-Sleep 3
$dlg = (AllOf $w 'Edit') | ? { $_.Current.Name -match 'assword' }
"C3 password fields: " + (($dlg | % { $_.Current.Name }) -join ', ')
$dlg | % { SetVal $_ 'BackupTest-210!' }
Invoke (ById $w 'PrimaryButton'); Start-Sleep 5
[System.Windows.Forms.SendKeys]::SendWait('C:\otpeek-test\backup-210.otpvault'); Start-Sleep 1; [System.Windows.Forms.SendKeys]::SendWait('{ENTER}'); Start-Sleep 5
"C3 backup-210: " + (Get-Item C:\otpeek-test\backup-210.otpvault -EA SilentlyContinue).Length + " / dialog: " + ((Names $w | Select-String 'Window\] id= name=' | % { ($_.Line -split 'name=')[1] }) -join ',')
try { Invoke (ById $w 'CloseButton' 3) } catch { try { Invoke (ById $w 'PrimaryButton' 3) } catch {} }
Start-Sleep 2
# C4 import the pre-upgrade 2.0.1 backup (merge)
Invoke (ById $w 'ImportButton'); Start-Sleep 5
[System.Windows.Forms.SendKeys]::SendWait('C:\otpeek-test\backup-201.otpvault'); Start-Sleep 1; [System.Windows.Forms.SendKeys]::SendWait('{ENTER}'); Start-Sleep 4
$pw = (AllOf $w 'Edit') | ? { $_.Current.Name -match 'assword' }
"C4 dialog fields: " + (($pw | % { $_.Current.Name }) -join ', ')
$pw | Select -First 1 | % { SetVal $_ 'BackupTest-201!' }
Invoke (ById $w 'PrimaryButton'); Start-Sleep 6
"C4 result: " + ((Names $w | Select-String 'Window\] id= name=|Text\] id= name=(Imported|Import|Restored|\d+ account)' | % { ($_.Line -split 'name=')[1] }) -join ' | ')
try { Invoke (ById $w 'CloseButton' 3) } catch { try { Invoke (ById $w 'PrimaryButton' 3) } catch {} }
Select-Nav (ById $w 'AllAccountsNavItem'); Start-Sleep 3
"C4 all accounts: " + (ById $w 'AllAccountsNavItem').Current.Name
Codes $w 'C4 after import'
# C5 restart persistence
Get-Process Otpeek | Stop-Process -Force; Start-Sleep 3
$w = OpenApp
Codes $w 'C5 after restart'
State 'C5'
