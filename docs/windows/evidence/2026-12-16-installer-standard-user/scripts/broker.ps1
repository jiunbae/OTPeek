# Test-only stand-in for the UAC approval step. Runs as the administrator account (tester), elevated,
# from a scheduled task. For each request file dropped by the mocked Start-Process -Verb RunAs, it
# runs powershell.exe with exactly the requested argument string and writes back the exit code.
$ErrorActionPreference = 'Stop'
$dir = 'C:\otpeek-insttest\broker'
$log = 'C:\otpeek-insttest\logs\broker.log'
$p = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
Add-Content $log "$(Get-Date -f s) broker start as $(whoami) elevated=$($p.IsInRole('Administrators'))"
$t0 = Get-Date
while (((Get-Date) - $t0).TotalMinutes -lt 40) {
  foreach ($req in Get-ChildItem $dir -Filter 'req-*.txt') {
    $id = $req.BaseName.Substring(4)
    $j = Get-Content $req.FullName -Raw | ConvertFrom-Json
    Remove-Item $req.FullName
    Add-Content $log "$(Get-Date -f s) request $id file=$($j.FilePath) argsLen=$($j.Args.Length)"
    Add-Content $log "  args: $($j.Args)"
    $proc = Start-Process -FilePath $j.FilePath -ArgumentList $j.Args -Wait -PassThru
    Add-Content $log "$(Get-Date -f s) request $id exit=$($proc.ExitCode)"
    Set-Content "$dir\res-$id.tmp" $proc.ExitCode
    Rename-Item "$dir\res-$id.tmp" "res-$id.txt"
  }
  Start-Sleep -Milliseconds 500
}
