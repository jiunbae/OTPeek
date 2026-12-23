# Disposable test VM only: creates a temporary administrator (otpadm) and standard user (otpstd),
# one Interactive RunLevel Limited runner task for each, and sets autologon to otpadm.
param([Parameter(Mandatory)][string]$PwFile)
$ErrorActionPreference = 'Stop'
$root = 'C:\otpeek-insttest'
$pw = Get-Content $PwFile; Remove-Item $PwFile
New-Item -ItemType Directory -Force "$root\logs" | Out-Null
Copy-Item "C:\otpeek-insttest\h\runner.ps1", "C:\otpeek-insttest\h\job.ps1", "C:\otpeek-insttest\h\check.ps1" $root -Force
New-LocalUser -Name otpadm -Password (ConvertTo-SecureString $pw[0] -AsPlainText -Force) -Description 'OTPeek installer test admin (temporary)' -PasswordNeverExpires -AccountNeverExpires | Out-Null
Add-LocalGroupMember -SID S-1-5-32-544 -Member otpadm
New-LocalUser -Name otpstd -Password (ConvertTo-SecureString $pw[1] -AsPlainText -Force) -Description 'OTPeek installer test (temporary)' -PasswordNeverExpires -AccountNeverExpires | Out-Null
Add-LocalGroupMember -SID S-1-5-32-545 -Member otpstd -EA SilentlyContinue
foreach ($u in 'otpadm','otpstd') { "$u groups: " + ((Get-LocalGroup | ? { (Get-LocalGroupMember $_ -EA SilentlyContinue | ? Name -match "\\$u$") } | % Name) -join ',') }
icacls "$root\logs" /grant 'otpstd:(OI)(CI)M' 'otpadm:(OI)(CI)M' | Out-Null
$a = New-ScheduledTaskAction -Execute powershell.exe -Argument "-NoProfile -ExecutionPolicy Bypass -File $root\runner.ps1"
$st = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
foreach ($u in 'otpadm','otpstd') {
  $pr = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\$u" -LogonType Interactive -RunLevel Limited
  Register-ScheduledTask -TaskName "otpeek-it-$u" -Action $a -Principal $pr -Settings $st | Out-Null }
Get-ScheduledTask otpeek-it-* | % { "task $($_.TaskName) user=$($_.Principal.UserId) logon=$($_.Principal.LogonType) run=$($_.Principal.RunLevel)" }
$k = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
$w = Get-ItemProperty $k
"winlogon before: AutoAdminLogon=$($w.AutoAdminLogon) DefaultUserName=$($w.DefaultUserName) DefaultDomainName=$($w.DefaultDomainName) HasPw=$([bool]$w.DefaultPassword) AutoLogonCount=$($w.AutoLogonCount)"
Set-Content "$root\autologon-pw.txt" $pw[1]   # otpstd, used by a-switch.ps1 later
icacls "$root\autologon-pw.txt" /inheritance:r /grant 'Administrators:F' 'SYSTEM:F' | Out-Null
Set-ItemProperty $k AutoAdminLogon '1'; Set-ItemProperty $k DefaultUserName 'otpadm'; Set-ItemProperty $k DefaultDomainName '.'; Set-ItemProperty $k DefaultPassword $pw[0]
"autologon set to otpadm; rebooting"
Restart-Computer -Force
