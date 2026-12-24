# Switches the temporary autologon from otpadm to otpstd and reboots.
$root = 'C:\otpeek-insttest'; $k = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
Set-ItemProperty $k DefaultUserName 'otpstd'; Set-ItemProperty $k DefaultPassword (Get-Content "$root\autologon-pw.txt")
Remove-Item "$root\autologon-pw.txt"
"autologon set to otpstd; rebooting"
Restart-Computer -Force
