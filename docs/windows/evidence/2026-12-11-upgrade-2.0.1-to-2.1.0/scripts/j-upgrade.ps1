. C:\otpeek-test\common.ps1
Get-AppxPackage -AllUsers Otpeek | % { "allusers: $($_.PackageFullName) users=" + (($_.PackageUserInformation | % { "$($_.UserSecurityId.Username):$($_.InstallState)" }) -join ',') }
Get-AppxPackage -AllUsers -Name Otpeek | ? Version -eq '2.1.0.0' | % { Remove-AppxPackage -Package $_.PackageFullName -AllUsers; "removed staged $($_.PackageFullName)" }
"WindowsApps 2.1.0 dir present: " + [bool](Get-ChildItem 'C:\Program Files\WindowsApps' -Directory -Filter 'Otpeek_2.1.0.0_x64*')
"test cert trusted before: " + [bool](Get-ChildItem Cert:\LocalMachine\TrustedPeople | ? Thumbprint -eq '118A982864DFFFDA77B1E7A4DE6A6D75E74BA4B5')
$w = OpenApp; State 'U1 before (2.0.1 running)'
$o = & powershell -NoProfile -ExecutionPolicy Bypass -File C:\otpeek-test\v210\Install-OTPeek.ps1 2>&1; "U1 installer exit=$LASTEXITCODE :: " + (($o | Out-String).Trim() -replace "`r?`n", ' / ')
State 'U1 after install'
"installed signer: " + (Get-AuthenticodeSignature (Join-Path (Get-AppxPackage Otpeek).InstallLocation 'Otpeek.exe')).Status
$w = OpenApp
Start-Sleep 3
Codes $w 'U1 2.1.0 first launch'
"modules: " + ((Get-Process Otpeek).Modules | ? ModuleName -match 'coreclr|Microsoft.UI.Xaml.dll|otpeek_ffi' | % ModuleName) -join ','
Select-Nav (ById $w 'SettingsItem'); Start-Sleep 4; "U1 settings: " + (SettingsState $w)
"version text: " + (ById $w 'VersionText').Current.Name
Select-Nav (ById $w 'AllAccountsNavItem'); Start-Sleep 2
State 'U1 after launch'
