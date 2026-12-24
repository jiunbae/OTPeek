param([Parameter(Mandatory)][string]$Pw)
# Disposable test VM only: creates the standard user otpstd and the test scheduled tasks.
$ErrorActionPreference = 'Stop'
$root = 'C:\otpeek-insttest'
New-Item -ItemType Directory -Force "$root\broker", "$root\logs" | Out-Null
Copy-Item C:\Users\tester\broker.ps1, C:\Users\tester\runner.ps1, C:\Users\tester\job.ps1, C:\Users\tester\check.ps1 $root -Force
$sec = ConvertTo-SecureString $Pw -AsPlainText -Force
New-LocalUser -Name otpstd -Password $sec -Description 'OTPeek installer test (temporary)' -PasswordNeverExpires -AccountNeverExpires | Out-Null
Add-LocalGroupMember -SID S-1-5-32-545 -Member otpstd -EA SilentlyContinue
"otpstd groups: " + ((Get-LocalGroup | ? { (Get-LocalGroupMember $_ -EA SilentlyContinue | ? Name -match 'otpstd') } | % Name) -join ',')
foreach ($d in "$root\broker", "$root\logs") { icacls $d /grant 'otpstd:(OI)(CI)M' | Out-Null }
$runnerAction = New-ScheduledTaskAction -Execute powershell.exe -Argument "-NoProfile -ExecutionPolicy Bypass -File $root\runner.ps1"
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 10) -AllowStartIfOnBatteries
Register-ScheduledTask -TaskName otpeek-it-std -Action $runnerAction -User "$env:COMPUTERNAME\otpstd" -Password $Pw -RunLevel Limited -Settings $settings | Out-Null
$pl = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\tester" -LogonType S4U -RunLevel Limited
Register-ScheduledTask -TaskName otpeek-it-admlimited -Action $runnerAction -Principal $pl -Settings $settings | Out-Null
$ph = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\tester" -LogonType S4U -RunLevel Highest
$brokerAction = New-ScheduledTaskAction -Execute powershell.exe -Argument "-NoProfile -ExecutionPolicy Bypass -File $root\broker.ps1"
Register-ScheduledTask -TaskName otpeek-it-broker -Action $brokerAction -Principal $ph -Settings (New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 45)) | Out-Null
Get-ScheduledTask otpeek-it-* | % { "task $($_.TaskName) user=$($_.Principal.UserId) logon=$($_.Principal.LogonType) run=$($_.Principal.RunLevel)" }
