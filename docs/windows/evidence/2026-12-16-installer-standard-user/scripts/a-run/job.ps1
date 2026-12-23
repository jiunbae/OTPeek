param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][ValidateSet('otpadm','otpstd')][string]$As,
      [string]$Installer = 'C:\otpeek-insttest\rel\Install-OTPeek.ps1')
# Runs one test in the user's interactive session, records every powershell.exe started while it
# runs (with owner and the start of its command line), then prints the transcript and the admin-side check.
$root = 'C:\otpeek-insttest'
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class TokElev {
  [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint a, bool i, int pid);
  [DllImport("advapi32.dll")] static extern bool OpenProcessToken(IntPtr p, uint a, out IntPtr t);
  [DllImport("advapi32.dll")] static extern bool GetTokenInformation(IntPtr t, int c, out int v, int l, out int r);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  public static string Get(int pid) {
    IntPtr p = OpenProcess(0x1000, false, pid); if (p == IntPtr.Zero) return "unknown";
    IntPtr t; if (!OpenProcessToken(p, 8, out t)) { CloseHandle(p); return "unknown"; }
    int e, r; bool ok = GetTokenInformation(t, 20, out e, 4, out r); int ty; GetTokenInformation(t, 18, out ty, 4, out r);
    CloseHandle(t); CloseHandle(p); return ok ? ("elevated=" + (e != 0) + " type=" + (ty == 1 ? "Default" : ty == 2 ? "Full" : "Limited")) : "unknown";
  }
}
'@
@{ Name = $Name; Installer = $Installer } | ConvertTo-Json | Set-Content "$root\job.json"
$task = "otpeek-it-$As"
"=== $Name  (task $task, $(Get-Date -f s))"
Remove-Item "$root\logs\proc-watch.txt" -EA SilentlyContinue
$seen = @{}; Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | % { $seen[$_.ProcessId] = 1 }
Get-EventSubscriber -SourceIdentifier otpeek-pst -EA SilentlyContinue | Unregister-Event
Register-CimIndicationEvent -ClassName Win32_ProcessStartTrace -SourceIdentifier otpeek-pst -Action {
  $e = $Event.SourceEventArgs.NewEvent
  if ($e.ProcessName -eq 'powershell.exe') { Add-Content 'C:\otpeek-insttest\logs\proc-start.txt' "start-trace: $($e.ProcessName) pid=$($e.ProcessID) parent=$($e.ParentProcessID) session=$($e.SessionID)" }
} | Out-Null
Remove-Item "$root\logs\proc-start.txt" -EA SilentlyContinue
Start-ScheduledTask -TaskName $task
$t0 = Get-Date
do {
  foreach ($pr in Get-CimInstance Win32_Process -Filter "Name='powershell.exe'") {
    if ($seen[$pr.ProcessId]) { continue }; $seen[$pr.ProcessId] = 1
    $o = Invoke-CimMethod -InputObject $pr -MethodName GetOwner
    $cl = "$($pr.CommandLine)"; $short = if ($cl.Length -gt 140) { $cl.Substring(0,140) + "... ($($cl.Length) chars)" } else { $cl }
    $elev = [TokElev]::Get([int]$pr.ProcessId)
    Add-Content "$root\logs\proc-watch.txt" "pid=$($pr.ProcessId) parent=$($pr.ParentProcessId) owner=$($o.Domain)\$($o.User) session=$($pr.SessionId) $elev cmd=$short"
  }
  Start-Sleep -Milliseconds 100
} while (((Get-ScheduledTask -TaskName $task).State -eq 'Running' -or ((Get-Date) - $t0).TotalSeconds -lt 3) -and ((Get-Date) - $t0).TotalSeconds -lt 300)
Start-Sleep 2; Unregister-Event -SourceIdentifier otpeek-pst
"task result: $((Get-ScheduledTaskInfo -TaskName $task).LastTaskResult)"
"process start trace (powershell.exe):"; Get-Content "$root\logs\proc-start.txt" -EA SilentlyContinue | % { "  $_" }
$log = "$root\logs\$Name.log"
if (Test-Path $log) { Get-Content $log | ? { $_ -notmatch '^\*{5,}|^(Windows PowerShell|Start time|Username|RunAs|Configuration|Machine|Host Application|Process ID|PSVersion|PSEdition|PSCompatible|BuildVersion|CLRVersion|WSManStack|PSRemoting|Serialization|End time|Transcript started)' } } else { 'no transcript' }
& "$root\check.ps1"
