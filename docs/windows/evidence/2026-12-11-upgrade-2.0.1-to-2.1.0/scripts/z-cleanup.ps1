# WARNING (added after the run): disposable test VM only. This removes every OTPeek package,
# deletes both certificates by thumbprint (including the release certificate from the trust stores)
# and changes Winlogon settings. Do not run it on a machine that holds real OTPeek data or keys.
Get-Process Otpeek -EA SilentlyContinue | Stop-Process -Force; Start-Sleep 2
Get-AppxPackage -AllUsers Otpeek | % { Remove-AppxPackage -Package $_.PackageFullName -AllUsers; "removed $($_.PackageFullName)" }
foreach ($t in 'C8A1591FC2AF937E235321535A34BC688B63BD97','118A982864DFFFDA77B1E7A4DE6A6D75E74BA4B5') {
  Get-ChildItem Cert:\LocalMachine\TrustedPeople, Cert:\CurrentUser\My, Cert:\LocalMachine\Root, Cert:\CurrentUser\TrustedPeople | ? Thumbprint -eq $t | % { Remove-Item $_.PSPath -DeleteKey -EA SilentlyContinue; if (Test-Path $_.PSPath) { Remove-Item $_.PSPath }; "cert removed $t from $($_.PSParentPath -replace '.*::','')" } }
Unregister-ScheduledTask -TaskName otpeek-ut -Confirm:$false -EA SilentlyContinue
Set-Clipboard -Value ' '
Remove-Item C:\otpeek-test -Recurse -Force
$k = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
Set-ItemProperty $k AutoAdminLogon '0'; Remove-ItemProperty $k DefaultPassword -EA SilentlyContinue
Remove-Item $HOME\state.ps1, $HOME\chk.ps1, $HOME\dn.ps1 -EA SilentlyContinue
"--- verify"
"packages: " + @(Get-AppxPackage -AllUsers Otpeek).Count
"otpeek certs: " + @(Get-ChildItem Cert:\LocalMachine\TrustedPeople, Cert:\CurrentUser\My, Cert:\LocalMachine\Root | ? Subject -match 'Otpeek').Count
"pkg data dir: " + (Test-Path "$env:LOCALAPPDATA\Packages\Otpeek_w79tjv2bqb53c")
"test dir: " + (Test-Path C:\otpeek-test)
$w = Get-ItemProperty $k; "AutoAdminLogon=$($w.AutoAdminLogon) HasPw=$([bool]$w.DefaultPassword) Domain=$($w.DefaultDomainName)"
"WindowsApps otpeek dirs: " + @(Get-ChildItem 'C:\Program Files\WindowsApps' -Directory -Filter 'Otpeek*').Count
"dotnet desktop: " + ((Get-ChildItem 'C:\Program Files\dotnet\shared\Microsoft.WindowsDesktop.App' | % Name) -join ',')
