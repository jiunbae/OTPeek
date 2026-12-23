param([string]$Step)
$J = 'C:\otpeek-insttest\job.ps1'; $NEW = 'C:\otpeek-insttest\rel\Install-OTPeek.ps1'; $OLD = 'C:\otpeek-insttest\rel-old\Install-OTPeek.ps1'
switch ($Step) {
  'broker' { Start-ScheduledTask otpeek-it-broker; Start-Sleep 3; Get-Content C:\otpeek-insttest\logs\broker.log }
  'T0' { & C:\Users\tester\reset.ps1; & $J -Name T0-old-std-untrusted-mock -Installer $OLD -Mode mock }
  'T1' { & C:\Users\tester\reset.ps1; & $J -Name T1-new-std-untrusted-mock -Installer $NEW -Mode mock }
  'T2' { & C:\Users\tester\reset.ps1 -KeepCert; & $J -Name T2-new-std-pretrusted -Installer $NEW -Mode real }
  'T3' { & C:\Users\tester\reset.ps1
         $k = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
         "UAC ConsentPromptBehaviorUser before: $((Get-ItemProperty $k).ConsentPromptBehaviorUser)"
         Set-ItemProperty $k ConsentPromptBehaviorUser 0 -Type DWord
         try { & $J -Name T3-new-std-untrusted-uac-autodeny -Installer $NEW -Mode real }
         finally { Set-ItemProperty $k ConsentPromptBehaviorUser 3 -Type DWord; "UAC ConsentPromptBehaviorUser restored: $((Get-ItemProperty $k).ConsentPromptBehaviorUser)" } }
  'T4' { & C:\Users\tester\reset.ps1; & $J -Name T4-new-std-untrusted-elevated-fails -Installer $NEW -Mode fail }
  'T5' { & C:\Users\tester\reset.ps1; & $J -Name T5-new-admin-nonelevated-untrusted-mock -Installer $NEW -Mode mock -As admlimited }
  'T6' { & C:\Users\tester\reset.ps1
         $d = 'C:\otpeek-insttest\rel-mismatch'; New-Item -ItemType Directory -Force $d | Out-Null
         Copy-Item $NEW, C:\otpeek-insttest\rel\OTPeek_2.1.0.0_x64.msix $d
         $other = Get-ChildItem Cert:\LocalMachine\Root | Select -First 1
         Export-Certificate -Cert $other -FilePath "$d\Other.cer" | Out-Null; "T6 other cert $($other.Thumbprint)"
         & $J -Name T6-new-std-thumbprint-mismatch -Installer "$d\Install-OTPeek.ps1" -Mode mock
         $h = 'C:\otpeek-insttest\rel-hash'; New-Item -ItemType Directory -Force $h | Out-Null
         Copy-Item $NEW, C:\otpeek-insttest\rel\OTPeek_2.1.0.0_x64.msix, C:\otpeek-insttest\rel\OTPeek-Test.cer $h
         $f = "$h\OTPeek_2.1.0.0_x64.msix"; $b = [IO.File]::ReadAllBytes($f); "T6 flipping byte 200 of $($b.Length)"; $b[200] = $b[200] -bxor 0xFF; [IO.File]::WriteAllBytes($f, $b)
         "T6 tampered signature status: $((Get-AuthenticodeSignature $f).Status)"
         & $J -Name T6-new-std-hashmismatch -Installer "$h\Install-OTPeek.ps1" -Mode mock }
  'T7' { & C:\Users\tester\reset.ps1
         "T7 running as $(whoami) in the elevated SSH session"
         $p = Start-Process powershell.exe -ArgumentList '-NoProfile -ExecutionPolicy Bypass -File C:\otpeek-insttest\rel\Install-OTPeek.ps1' -Wait -PassThru -NoNewWindow
         "T7 exit=$($p.ExitCode)"
         & C:\otpeek-insttest\check.ps1 }
}
if ($Step -eq 'T2b') { & C:\Users\tester\reset.ps1; Start-Sleep 15; "--- after 15s"; & C:\otpeek-insttest\check.ps1
  $tp = (Get-PfxCertificate C:\otpeek-insttest\rel\OTPeek-Test.cer).Thumbprint
  if (-not (Get-ChildItem Cert:\LocalMachine\TrustedPeople | ? Thumbprint -eq $tp)) { Import-Certificate C:\otpeek-insttest\rel\OTPeek-Test.cer -CertStoreLocation Cert:\LocalMachine\TrustedPeople | Out-Null; "pre-trusted $tp by admin" }
  & $J -Name T2b-new-std-pretrusted -Installer $NEW -Mode real; Start-Sleep 10; "--- after 10s"; & C:\otpeek-insttest\check.ps1 }
