$ErrorActionPreference = 'Stop'
$d = 'C:\otpeek-test\v201'
Expand-Archive C:\otpeek-test\OTPeek-Windows-x64-v2.0.1.zip -DestinationPath $d -Force
(Get-FileHash C:\otpeek-test\OTPeek-Windows-x64-v2.0.1.zip).Hash
$sig = Get-AuthenticodeSignature "$d\OTPeek_2.0.1.0_x64.msixbundle"
"bundle signer: $($sig.SignerCertificate.Subject) $($sig.SignerCertificate.Thumbprint) status=$($sig.Status)"
& powershell -NoProfile -ExecutionPolicy Bypass -File "$d\Install-OTPeek.ps1"
"installer exit: $LASTEXITCODE"
Get-AppxPackage Otpeek | Select Name, Version, PackageFamilyName, SignatureKind | Format-List | Out-String
Get-ChildItem Cert:\LocalMachine\TrustedPeople | ? Subject -eq 'CN=Otpeek' | % { "trusted: $($_.Thumbprint)" }
