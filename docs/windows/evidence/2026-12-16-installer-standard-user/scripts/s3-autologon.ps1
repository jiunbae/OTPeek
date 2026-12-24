param([Parameter(Mandatory)][string]$Pw)
$k = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
$w = Get-ItemProperty $k
"before: AutoAdminLogon=$($w.AutoAdminLogon) DefaultUserName=$($w.DefaultUserName) DefaultDomainName=$($w.DefaultDomainName) HasPw=$([bool]$w.DefaultPassword) AutoLogonCount=$($w.AutoLogonCount)"
Set-ItemProperty $k AutoAdminLogon '1'; Set-ItemProperty $k DefaultUserName 'otpstd'; Set-ItemProperty $k DefaultDomainName '.'; Set-ItemProperty $k DefaultPassword $Pw
Unregister-ScheduledTask otpeek-it-std -Confirm:$false
$pr = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\otpstd" -LogonType Interactive -RunLevel Limited
$a = New-ScheduledTaskAction -Execute powershell.exe -Argument "-NoProfile -ExecutionPolicy Bypass -File C:\otpeek-insttest\runner.ps1"
Register-ScheduledTask -TaskName otpeek-it-std -Action $a -Principal $pr -Settings (New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 10)) | Out-Null
$t = Get-ScheduledTask otpeek-it-std; "task otpeek-it-std logon=$($t.Principal.LogonType) run=$($t.Principal.RunLevel)"
Restart-Computer -Force
