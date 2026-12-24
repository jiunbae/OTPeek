# Disposable test VM only: removes everything this test created and restores autologon.
param([Parameter(Mandatory)][string]$Tp)
Get-ScheduledTask otpeek-it-* -EA SilentlyContinue | % { Stop-ScheduledTask $_.TaskName -EA SilentlyContinue; Unregister-ScheduledTask $_.TaskName -Confirm:$false; "task removed $($_.TaskName)" }
Get-AppxPackage -AllUsers -Name Otpeek | % { Remove-AppxPackage -Package $_.PackageFullName -AllUsers; "package removed $($_.PackageFullName)" }
Get-ChildItem Cert:\LocalMachine\TrustedPeople, Cert:\LocalMachine\My, Cert:\CurrentUser\My, Cert:\LocalMachine\Root, Cert:\CurrentUser\TrustedPeople | ? { $_.Thumbprint -eq $Tp -or $_.Subject -eq 'CN=Otpeek' } | % {
  $path = $_.PSPath; $store = $_.PSParentPath -replace '.*::',''
  Remove-Item $path -DeleteKey -EA SilentlyContinue; if (Test-Path $path) { Remove-Item $path }; "cert removed $($_.Thumbprint) from $store" }
$k = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
Set-ItemProperty $k AutoAdminLogon '0'; Set-ItemProperty $k DefaultUserName 'tester'; Set-ItemProperty $k DefaultDomainName 'TESTVM'
Remove-ItemProperty $k DefaultPassword -EA SilentlyContinue
foreach ($u in 'otpadm','otpstd') {
  $s = (query user 2>$null | Select-String $u); if ($s) { $id = ($s.Line -split '\s+' | ? { $_ -match '^\d+$' } | Select -First 1); logoff $id; "logged off $u session $id" } }
$t0 = Get-Date; while ((Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" | ? { (Invoke-CimMethod -InputObject $_ -MethodName GetOwner).User -in 'otpadm','otpstd' }) -and ((Get-Date)-$t0).TotalSeconds -lt 60) { Start-Sleep 2 }
Start-Sleep 5
foreach ($u in 'otpadm','otpstd') {
  $sid = (Get-LocalUser $u -EA SilentlyContinue).SID.Value
  if ($sid) { Get-CimInstance Win32_UserProfile | ? SID -eq $sid | % { Remove-CimInstance $_; "profile removed $($_.LocalPath)" }; Remove-LocalUser $u; "user removed $u" } }
Remove-Item C:\otpeek-insttest -Recurse -Force
"--- verify"
"packages: " + @(Get-AppxPackage -AllUsers Otpeek).Count
"otpeek certs: " + @(Get-ChildItem Cert:\LocalMachine\TrustedPeople, Cert:\LocalMachine\My, Cert:\CurrentUser\My, Cert:\LocalMachine\Root | ? { $_.Subject -match 'Otpeek' }).Count
"tasks: " + @(Get-ScheduledTask otpeek* -EA SilentlyContinue).Count
"users otpadm/otpstd: " + [bool](Get-LocalUser otpadm -EA SilentlyContinue) + '/' + [bool](Get-LocalUser otpstd -EA SilentlyContinue)
"profile dirs: " + (Test-Path C:\Users\otpadm) + '/' + (Test-Path C:\Users\otpstd)
"profiles: " + ((Get-CimInstance Win32_UserProfile | ? { -not $_.Special } | % LocalPath) -join ',')
"test dir: " + (Test-Path C:\otpeek-insttest)
$w = Get-ItemProperty $k; "winlogon AutoAdminLogon=$($w.AutoAdminLogon) DefaultUserName=$($w.DefaultUserName) DefaultDomainName=$($w.DefaultDomainName) HasPw=$([bool]$w.DefaultPassword)"
$p = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'; "UAC ConsentPromptBehaviorAdmin=$($p.ConsentPromptBehaviorAdmin) ConsentPromptBehaviorUser=$($p.ConsentPromptBehaviorUser) PromptOnSecureDesktop=$($p.PromptOnSecureDesktop)"
"TrustedPeople key SDDL: " + (Get-Acl 'HKLM:\SOFTWARE\Microsoft\SystemCertificates\TrustedPeople').Sddl
"WindowsApps otpeek dirs: " + @(Get-ChildItem 'C:\Program Files\WindowsApps' -Directory -Filter 'Otpeek*' -EA SilentlyContinue).Count
"C:\Users\tester *.ps1 (not created by this run): " + ((Get-ChildItem C:\Users\tester -File -Filter *.ps1 | % Name) -join ',')
