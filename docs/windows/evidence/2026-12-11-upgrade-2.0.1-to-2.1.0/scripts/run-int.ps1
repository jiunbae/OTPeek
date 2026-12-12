param([string]$Script, [switch]$Highest, [int]$TimeoutSec = 300)
$ErrorActionPreference = 'Stop'
$log = "C:\otpeek-test\logs\$([IO.Path]::GetFileNameWithoutExtension($Script))-$(Get-Date -f HHmmss).log"
$null = New-Item -ItemType Directory -Force C:\otpeek-test\logs
$arg = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command `"& { Start-Transcript -Path '$log' | Out-Null; try { & '$Script' } catch { Write-Output ('FATAL: ' + `$_) } finally { Stop-Transcript | Out-Null } }`""
$action = New-ScheduledTaskAction -Execute powershell.exe -Argument $arg
$principal = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\$env:USERNAME" -LogonType Interactive -RunLevel $(if ($Highest) {'Highest'} else {'Limited'})
Unregister-ScheduledTask -TaskName otpeek-ut -Confirm:$false -EA SilentlyContinue
Register-ScheduledTask -TaskName otpeek-ut -Action $action -Principal $principal -Settings (New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 30)) | Out-Null
Start-ScheduledTask -TaskName otpeek-ut
$t0 = Get-Date
Start-Sleep 2
while ((Get-ScheduledTask -TaskName otpeek-ut).State -eq 'Running' -and ((Get-Date) - $t0).TotalSeconds -lt $TimeoutSec) { Start-Sleep 2 }
"task state: $((Get-ScheduledTask -TaskName otpeek-ut).State) result: $((Get-ScheduledTaskInfo -TaskName otpeek-ut).LastTaskResult)"
Unregister-ScheduledTask -TaskName otpeek-ut -Confirm:$false
if (Test-Path $log) { Get-Content $log | ? { $_ -notmatch '^\*{5,}|^(Windows PowerShell|Start time|Username|RunAs|Configuration|Machine|Host Application|Process ID|PSVersion|PSEdition|PSCompatible|BuildVersion|CLRVersion|WSManStack|PSRemoting|Serialization|End time|Transcript started)' } } else { 'no log' }
