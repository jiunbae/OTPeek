# Runs Install-OTPeek.ps1 as the task's user with the real Start-Process (no mock). job.json: { Name, Installer }.
$job = Get-Content 'C:\otpeek-insttest\job.json' -Raw | ConvertFrom-Json
$log = "C:\otpeek-insttest\logs\$($job.Name).log"
Start-Transcript -Path $log | Out-Null
$p = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
"runner: user=$(whoami) adminRoleInToken=$($p.IsInRole('Administrators')) mock=none installer=$($job.Installer)"
"runner: Start-Process resolves to " + (Get-Command Start-Process).CommandType + ' ' + (Get-Command Start-Process).Source
$rc = 0
try { & $job.Installer; "runner: installer returned normally" }
catch { "runner: INSTALLER THREW: $($_.Exception.Message)"; $rc = 1 }
"runner: Get-AppxPackage (own) = " + ((Get-AppxPackage -Name Otpeek | % PackageFullName) -join ',')
Stop-Transcript | Out-Null
exit $rc
