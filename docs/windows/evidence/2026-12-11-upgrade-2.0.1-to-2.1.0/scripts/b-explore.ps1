. C:\otpeek-test\uia.ps1
Launch; Start-Sleep 30
(Root).FindAll($TS::Children, [System.Windows.Automation.Condition]::TrueCondition) | % { "TOP: [$($_.Current.ClassName)] $($_.Current.Name) pid=$($_.Current.ProcessId)" }
$w = Win 'OTPeek' 10
Names $w | Select -First 40
Get-Process Otpeek* | Select Name, Id, @{n='mods';e={($_.Modules | ? ModuleName -match 'coreclr|Microsoft.UI.Xaml.dll|otpeek_ffi' | % ModuleName) -join ','}} | Format-List | Out-String
