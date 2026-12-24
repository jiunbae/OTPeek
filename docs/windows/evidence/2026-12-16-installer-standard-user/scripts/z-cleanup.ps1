# Disposable test VM only: removes everything this installer test created.
$tp = 'D5E88487D3F04F9C5425E12907B41DD52740EA62'
Get-ScheduledTask otpeek-it-* -EA SilentlyContinue | % { Stop-ScheduledTask $_.TaskName -EA SilentlyContinue; Unregister-ScheduledTask $_.TaskName -Confirm:$false; "task removed $($_.TaskName)" }
Get-AppxPackage -AllUsers -Name Otpeek | % { Remove-AppxPackage -Package $_.PackageFullName -AllUsers; "package removed $($_.PackageFullName)" }
Get-ChildItem Cert:\LocalMachine\TrustedPeople, Cert:\LocalMachine\My, Cert:\CurrentUser\My, Cert:\LocalMachine\Root, Cert:\CurrentUser\TrustedPeople | ? { $_.Thumbprint -eq $tp -or $_.Subject -eq 'CN=Otpeek' } | % {
  $path = $_.PSPath; $store = $_.PSParentPath -replace '.*::',''
  Remove-Item $path -DeleteKey -EA SilentlyContinue; if (Test-Path $path) { Remove-Item $path }; "cert removed $($_.Thumbprint) from $store" }
$k = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
Set-ItemProperty $k AutoAdminLogon '0'; Set-ItemProperty $k DefaultUserName 'tester'; Set-ItemProperty $k DefaultDomainName 'TESTVM'
Remove-ItemProperty $k DefaultPassword -EA SilentlyContinue
$s = (query user 2>$null | Select-String 'otpstd') ; if ($s) { $id = ($s.Line -split '\s+' | ? { $_ -match '^\d+$' } | Select -First 1); logoff $id; "logged off otpstd session $id" }
$t0 = Get-Date; while ((Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" | ? { (Invoke-CimMethod -InputObject $_ -MethodName GetOwner).User -eq 'otpstd' }) -and ((Get-Date)-$t0).TotalSeconds -lt 60) { Start-Sleep 2 }
Start-Sleep 5
$sid = (Get-LocalUser otpstd -EA SilentlyContinue).SID.Value
if ($sid) { Get-CimInstance Win32_UserProfile | ? SID -eq $sid | % { Remove-CimInstance $_; "profile removed $($_.LocalPath)" }; Remove-LocalUser otpstd; "user removed otpstd" }
Remove-Item C:\otpeek-insttest -Recurse -Force
's0-state','s1-build','Install-OTPeek.old','Install-OTPeek.new','broker','runner','s2-setup','job','check','reset','t-run','diag','diag2','diag3','diag4','s3-autologon' | % { Remove-Item "C:\Users\tester\$_.ps1" -EA SilentlyContinue }
"--- verify"
"packages: " + @(Get-AppxPackage -AllUsers Otpeek).Count
"otpeek certs: " + @(Get-ChildItem Cert:\LocalMachine\TrustedPeople, Cert:\LocalMachine\My, Cert:\CurrentUser\My, Cert:\LocalMachine\Root | ? { $_.Subject -match 'Otpeek' }).Count
"tasks: " + @(Get-ScheduledTask otpeek* -EA SilentlyContinue).Count
"user otpstd: " + [bool](Get-LocalUser otpstd -EA SilentlyContinue)
"profile dir C:\Users\otpstd: " + (Test-Path C:\Users\otpstd)
"profiles: " + ((Get-CimInstance Win32_UserProfile | ? { -not $_.Special } | % LocalPath) -join ',')
"test dir: " + (Test-Path C:\otpeek-insttest)
$w = Get-ItemProperty $k; "winlogon AutoAdminLogon=$($w.AutoAdminLogon) DefaultUserName=$($w.DefaultUserName) DefaultDomainName=$($w.DefaultDomainName) HasPw=$([bool]$w.DefaultPassword)"
$p = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'; "UAC ConsentPromptBehaviorUser=$($p.ConsentPromptBehaviorUser) PromptOnSecureDesktop=$($p.PromptOnSecureDesktop)"
"WindowsApps otpeek dirs: " + @(Get-ChildItem 'C:\Program Files\WindowsApps' -Directory -Filter 'Otpeek*' -EA SilentlyContinue).Count
"leftover tester scripts: " + ((Get-ChildItem C:\Users\tester -File -Filter *.ps1 | % Name) -join ',')
