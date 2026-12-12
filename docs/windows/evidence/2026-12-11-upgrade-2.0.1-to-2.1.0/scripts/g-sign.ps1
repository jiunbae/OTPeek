$ErrorActionPreference = 'Stop'
$d = 'C:\otpeek-test\v210'; New-Item -ItemType Directory -Force $d | Out-Null
Move-Item C:\otpeek-test\Otpeek.App_2.1.0.0_x64.msixbundle "$d\OTPeek_2.1.0.0_x64.msixbundle" -Force
Move-Item C:\otpeek-test\Install-OTPeek.ps1, C:\otpeek-test\RELEASE-README.txt $d -Force
"unsigned sha256=" + (Get-FileHash "$d\OTPeek_2.1.0.0_x64.msixbundle").Hash
$cert = New-SelfSignedCertificate -Type Custom -Subject 'CN=Otpeek' -FriendlyName 'OTPeek upgrade test (throwaway, VM 220 only)' `
  -KeyUsage DigitalSignature -KeyExportPolicy NonExportable -CertStoreLocation Cert:\CurrentUser\My -NotAfter (Get-Date).AddDays(7) `
  -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.3', '2.5.29.19={text}')
"test cert: $($cert.Thumbprint) subject=$($cert.Subject) notAfter=$($cert.NotAfter)"
Export-Certificate -Cert $cert -FilePath "$d\OTPeek-Test.cer" | Out-Null
$st = 'C:\Program Files (x86)\Windows Kits\10\bin\10.0.26100.0\x64\signtool.exe'
& $st sign /fd SHA256 /sha1 $cert.Thumbprint "$d\OTPeek_2.1.0.0_x64.msixbundle" 2>&1 | Select -Last 2
$s = Get-AuthenticodeSignature "$d\OTPeek_2.1.0.0_x64.msixbundle"
"signed by $($s.SignerCertificate.Thumbprint) status=$($s.Status)"
Get-ChildItem $d | Select Name, Length | Format-Table -Auto | Out-String
