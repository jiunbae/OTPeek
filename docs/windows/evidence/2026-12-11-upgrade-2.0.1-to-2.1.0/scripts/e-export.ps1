. C:\otpeek-test\uia.ps1
$w = Win 'OTPeek' 10; Front $w
Select-Nav (ByName $w 'Backup & Restore'); Start-Sleep 4
Invoke (ById $w 'ExportButton'); Start-Sleep 3
Names $w | Select-String 'Window|Edit|Button\] id=(Primary|Close|Secondary)|Text\] id= name=[A-Z]' | % { $_.Line } | Select -Last 25
