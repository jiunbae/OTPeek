# Removes the test-only Deny ACE (Administrators: CreateSubKey,SetValue) from the LocalMachine TrustedPeople store key.
$sub = 'SOFTWARE\Microsoft\SystemCertificates\TrustedPeople'
$rights = [Security.AccessControl.RegistryRights]'ChangePermissions,ReadPermissions'
$k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($sub, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree, $rights)
$acl = $k.GetAccessControl()
"before: " + $acl.Sddl
$rule = New-Object System.Security.AccessControl.RegistryAccessRule('BUILTIN\Administrators', 'CreateSubKey,SetValue', 'ContainerInherit', 'None', 'Deny')
[void]$acl.RemoveAccessRuleSpecific($rule)
$k.SetAccessControl($acl); $k.Close()
"after:  " + (Get-Acl "HKLM:\$sub").Sddl
foreach ($c in 'Certificates','CRLs','CTLs') { "$c : " + (Get-Acl "HKLM:\$sub\$c").Sddl }
