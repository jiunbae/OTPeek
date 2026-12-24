"== whoami: $(whoami)  elevated: $(([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators'))"
"== otpeek packages (all users):"; Get-AppxPackage -AllUsers -Name Otpeek | % { "  $($_.PackageFullName) users=" + (($_.PackageUserInformation | % { $_.UserSecurityId.Username + ':' + $_.InstallState }) -join ',') }
"== otpeek certs:"; Get-ChildItem Cert:\LocalMachine\TrustedPeople, Cert:\LocalMachine\Root, Cert:\CurrentUser\My, Cert:\CurrentUser\TrustedPeople | ? Subject -match 'Otpeek' | % { "  $($_.PSParentPath -replace '.*::','') $($_.Thumbprint) $($_.Subject)" }
"== local users:"; Get-LocalUser | % { "  $($_.Name) enabled=$($_.Enabled)" }
"== admins:"; Get-LocalGroupMember -SID S-1-5-32-544 | % { "  $($_.Name)" }
"== profiles:"; Get-CimInstance Win32_UserProfile | ? { -not $_.Special } | % { "  $($_.LocalPath)" }
$w = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
"== winlogon AutoAdminLogon=$($w.AutoAdminLogon) DefaultUserName=$($w.DefaultUserName) HasPw=$([bool]$w.DefaultPassword)"
$p = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
"== UAC EnableLUA=$($p.EnableLUA) ConsentPromptBehaviorAdmin=$($p.ConsentPromptBehaviorAdmin) ConsentPromptBehaviorUser=$($p.ConsentPromptBehaviorUser) PromptOnSecureDesktop=$($p.PromptOnSecureDesktop)"
"== tasks otpeek*:"; Get-ScheduledTask | ? TaskName -like 'otpeek*' | % { "  $($_.TaskName)" }
"== dirs: " + ((Get-ChildItem C:\ -Directory -Filter 'otpeek*' | % Name) -join ',')
"== sdk:"; Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\bin' -Recurse -Include makeappx.exe,signtool.exe -EA SilentlyContinue | ? FullName -match '\\x64\\' | % { "  $($_.FullName)" }
"== csc: " + (Test-Path C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe)
"== C: free GB: " + [math]::Round((Get-PSDrive C).Free/1GB,2)
"== TrustedPeople key SDDL: " + (Get-Acl "HKLM:\SOFTWARE\Microsoft\SystemCertificates\TrustedPeople").Sddl
"== TrustedPeople subkeys: " + ((Get-ChildItem HKLM:\SOFTWARE\Microsoft\SystemCertificates\TrustedPeople | % PSChildName) -join ",")
