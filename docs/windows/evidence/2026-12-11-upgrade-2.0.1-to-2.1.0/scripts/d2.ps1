. C:\otpeek-test\uia.ps1
$w = Win 'OTPeek' 10
Names $w | Select -Last 45
(Root).FindAll($TS::Children, [System.Windows.Automation.Condition]::TrueCondition) | % { "TOP: [$($_.Current.ClassName)] $($_.Current.Name)" }
