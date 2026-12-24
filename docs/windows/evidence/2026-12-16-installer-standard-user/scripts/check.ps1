# Admin-side state: who has OTPeek registered, and is the test certificate trusted.
"--- check $(Get-Date -f s)"
foreach ($u in 'otpstd', 'tester') {
  $pk = @(Get-AppxPackage -User "$env:COMPUTERNAME\$u" -Name Otpeek -EA SilentlyContinue)
  "Get-AppxPackage -User $u : " + $(if ($pk.Count) { ($pk | % { "$($_.PackageFullName) [$($_.SignatureKind)]" }) -join ',' } else { '(none)' })
}
"AllUsers: " + ((Get-AppxPackage -AllUsers -Name Otpeek | % { $_.PackageFullName + ' -> ' + (($_.PackageUserInformation | % { $_.UserSecurityId.Username + ':' + $_.InstallState }) -join ',') }) -join ' | ')
$tp = @(Get-ChildItem Cert:\LocalMachine\TrustedPeople | ? Subject -eq 'CN=Otpeek' | % Thumbprint)
"TrustedPeople CN=Otpeek: " + $(if ($tp.Count) { $tp -join ',' } else { '(none)' })
"broker log tail:"; Get-Content C:\otpeek-insttest\logs\broker.log -Tail 4 -EA SilentlyContinue | % { "  $_" }
