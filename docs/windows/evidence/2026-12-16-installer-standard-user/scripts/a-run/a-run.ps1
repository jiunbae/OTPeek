param([Parameter(Mandatory)][ValidateSet('A1','A2','T3')][string]$Step, [string]$Suffix = '')
# A1/A2: temporary administrator otpadm in its non-elevated (split-token) autologon session, real
# Start-Process -Verb RunAs, UAC set to elevate administrators without prompting
# (ConsentPromptBehaviorAdmin=0, restored afterwards). T3: standard user otpstd, UAC set to
# deny standard-user elevation (ConsentPromptBehaviorUser=0, restored afterwards).
$J = 'C:\otpeek-insttest\job.ps1'; $uac = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
& "C:\otpeek-insttest\h\reset.ps1"
"installer sha256 " + (Get-FileHash C:\otpeek-insttest\rel\Install-OTPeek.ps1).Hash
"sessions:"; query user 2>&1 | % { "  $_" }
if ($Step -eq 'T3') {
  $orig = (Get-ItemProperty $uac).ConsentPromptBehaviorUser; "UAC ConsentPromptBehaviorUser before: $orig"
  Set-ItemProperty $uac ConsentPromptBehaviorUser 0 -Type DWord
  try { & $J -Name T3-final-std-untrusted-uac-autodeny -As otpstd }
  finally { Set-ItemProperty $uac ConsentPromptBehaviorUser $orig -Type DWord; "UAC ConsentPromptBehaviorUser restored: $((Get-ItemProperty $uac).ConsentPromptBehaviorUser)" }
  return
}
$orig = (Get-ItemProperty $uac).ConsentPromptBehaviorAdmin; "UAC ConsentPromptBehaviorAdmin before: $orig"
Set-ItemProperty $uac ConsentPromptBehaviorAdmin 0 -Type DWord
$regPath = 'HKLM:\SOFTWARE\Microsoft\SystemCertificates\TrustedPeople'
$acl0 = $null
try {
  if ($Step -eq 'A1') { & $J -Name A1-final-admin-splittoken-untrusted-realrunas -As otpadm }
  else {
    # Make the elevated child's store write fail: deny Administrators creating subkeys or values
    # under the LocalMachine TrustedPeople store key for the duration of this test.
    if (-not (Test-Path "$regPath\Certificates")) { New-Item "$regPath\Certificates" | Out-Null; "created $regPath\Certificates" }
    $acl0 = (Get-Acl $regPath).Sddl; "TrustedPeople key SDDL before: $acl0"
    $rule = New-Object System.Security.AccessControl.RegistryAccessRule('BUILTIN\Administrators', 'CreateSubKey,SetValue', 'ContainerInherit', 'None', 'Deny')
    $k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\Microsoft\SystemCertificates\TrustedPeople', [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree, [Security.AccessControl.RegistryRights]'ChangePermissions,ReadPermissions')
    $acl = $k.GetAccessControl(); $acl.AddAccessRule($rule); $k.SetAccessControl($acl); $k.Close()
    "deny ACE added (Administrators: CreateSubKey,SetValue, inherited by Certificates)"
    try { $x = [System.Security.Cryptography.X509Certificates.X509Store]::new('TrustedPeople','LocalMachine'); $x.Open('ReadWrite'); $x.Add((Get-PfxCertificate C:\otpeek-insttest\rel\OTPeek-Test.cer)); $x.Close(); "precheck: admin store write SUCCEEDED (deny not effective)" }
    catch { "precheck: admin store write fails as intended: $($_.Exception.Message)" }
    Get-ChildItem Cert:\LocalMachine\TrustedPeople | ? Subject -eq 'CN=Otpeek' | % { "precheck left a cert?! $($_.Thumbprint)" }
    & $J -Name "A2-final-admin-splittoken-child-store-write-fails$Suffix" -As otpadm
  }
} finally {
  if ($acl0) {
    $k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\Microsoft\SystemCertificates\TrustedPeople', [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree, [Security.AccessControl.RegistryRights]'ChangePermissions,ReadPermissions')
    $acl = $k.GetAccessControl(); [void]$acl.RemoveAccessRuleSpecific($rule); $k.SetAccessControl($acl); $k.Close()
    "TrustedPeople key SDDL restored, matches before: $((Get-Acl $regPath).Sddl -eq $acl0)"
  }
  Set-ItemProperty $uac ConsentPromptBehaviorAdmin $orig -Type DWord
  "UAC ConsentPromptBehaviorAdmin restored: $((Get-ItemProperty $uac).ConsentPromptBehaviorAdmin)"
}
