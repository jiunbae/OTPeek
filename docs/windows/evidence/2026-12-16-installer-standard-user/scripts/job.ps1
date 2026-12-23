param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Installer, [ValidateSet('real','mock','fail')][string]$Mode = 'real',
      [ValidateSet('std','admlimited')][string]$As = 'std', [string[]]$InstallerArgs = @())
# Runs one test as otpstd (or tester non-elevated) and prints the transcript plus the admin-side check.
$root = 'C:\otpeek-insttest'
@{ Name = $Name; Installer = $Installer; Mode = $Mode; Args = $InstallerArgs } | ConvertTo-Json | Set-Content "$root\job.json"
$task = "otpeek-it-$As"
"=== $Name  (task $task, mode $Mode, $(Get-Date -f s))"
Start-ScheduledTask -TaskName $task
$t0 = Get-Date; Start-Sleep 2
while ((Get-ScheduledTask -TaskName $task).State -eq 'Running' -and ((Get-Date) - $t0).TotalSeconds -lt 300) { Start-Sleep 1 }
"task result: $((Get-ScheduledTaskInfo -TaskName $task).LastTaskResult)"
$log = "$root\logs\$Name.log"
if (Test-Path $log) { Get-Content $log | ? { $_ -notmatch '^\*{5,}|^(Windows PowerShell|Start time|Username|RunAs|Configuration|Machine|Host Application|Process ID|PSVersion|PSEdition|PSCompatible|BuildVersion|CLRVersion|WSManStack|PSRemoting|Serialization|End time|Transcript started)' } } else { 'no transcript' }
& "$root\check.ps1"
