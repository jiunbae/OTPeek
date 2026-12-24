param([switch]$KeepCert)
# Between tests: remove the test package for every user and (unless -KeepCert) untrust the test cert.
Get-AppxPackage -AllUsers -Name Otpeek | % { Remove-AppxPackage -Package $_.PackageFullName -AllUsers; "reset: removed $($_.PackageFullName)" }
if (-not $KeepCert) { Get-ChildItem Cert:\LocalMachine\TrustedPeople | ? Subject -eq 'CN=Otpeek' | % { Remove-Item $_.PSPath; "reset: untrusted $($_.Thumbprint)" } }
& C:\otpeek-insttest\check.ps1
