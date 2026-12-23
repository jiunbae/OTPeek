# Runs Install-OTPeek.ps1 as the task's user. job.json: { Installer, Mode, Args }.
#   Mode real : no mock, the installer calls the real Start-Process.
#   Mode mock : Start-Process -Verb RunAs is replaced by a hand-off to broker.ps1 (elevated admin).
#   Mode fail : Start-Process -Verb RunAs returns ExitCode 2 without running anything.
$job = Get-Content 'C:\otpeek-insttest\job.json' -Raw | ConvertFrom-Json
$log = "C:\otpeek-insttest\logs\$($job.Name).log"
Start-Transcript -Path $log | Out-Null
$p = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
"runner: user=$(whoami) adminRoleInToken=$($p.IsInRole('Administrators')) mode=$($job.Mode) installer=$($job.Installer)"
if ($job.Mode -in 'mock', 'fail') {
  $global:MockMode = $job.Mode
  function global:Start-Process {
    param([string]$FilePath, [string]$Verb, [object[]]$ArgumentList, [switch]$Wait, [switch]$PassThru, [string]$WindowStyle)
    if ($Verb -ne 'RunAs') { throw "mock: unexpected Start-Process without -Verb RunAs" }
    # Windows PowerShell 5.1 Start-Process joins an array ArgumentList with spaces.
    $line = ($ArgumentList | % { "$_" }) -join ' '
    "mock: Start-Process -Verb RunAs $FilePath (argument string $($line.Length) chars)"
    if ($global:MockMode -eq 'fail') { return [pscustomobject]@{ ExitCode = 2 } }
    $id = [guid]::NewGuid().ToString('N')
    $d = 'C:\otpeek-insttest\broker'
    @{ FilePath = $FilePath; Args = $line } | ConvertTo-Json -Compress | Set-Content "$d\req-$id.tmp"
    Rename-Item "$d\req-$id.tmp" "req-$id.txt"
    $t0 = Get-Date
    while (-not (Test-Path "$d\res-$id.txt")) {
      if (((Get-Date) - $t0).TotalSeconds -gt 120) { throw 'mock: broker timeout' }
      Start-Sleep -Milliseconds 300
    }
    $code = [int](Get-Content "$d\res-$id.txt" | Select -First 1)
    "mock: broker exit code $code"
    return [pscustomobject]@{ ExitCode = $code }
  }
}
$rc = 0
try { if (@($job.Args | ? { $_ }).Count) { & $job.Installer @($job.Args) } else { & $job.Installer }; "runner: installer returned normally" }
catch { "runner: INSTALLER THREW: $($_.Exception.Message)"; $rc = 1 }
"runner: Get-AppxPackage (own) = " + ((Get-AppxPackage -Name Otpeek | % PackageFullName) -join ',')
Stop-Transcript | Out-Null
exit $rc
