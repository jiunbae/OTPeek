. C:\otpeek-test\uia.ps1
$w = Win 'OTPeek' 10; Front $w
SetVal (ByName $w 'Password') 'BackupTest-201!'
Invoke (ById $w 'PrimaryButton'); Start-Sleep 5
[System.Windows.Forms.SendKeys]::SendWait('C:\otpeek-test\backup-201.otpvault'); Start-Sleep 1
[System.Windows.Forms.SendKeys]::SendWait('{ENTER}'); Start-Sleep 5
Get-Item C:\otpeek-test\backup-201.otpvault -EA SilentlyContinue | Select Name, Length | Format-List | Out-String
Names $w | Select-String 'InfoBar|success|Success|exported|Exported|Window\]' | % { $_.Line }
