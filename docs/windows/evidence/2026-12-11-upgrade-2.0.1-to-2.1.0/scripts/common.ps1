. C:\otpeek-test\uia.ps1
function State([string]$label) {
  $p = Get-AppxPackage Otpeek
  $h = (Get-ChildItem (DataDir) -File | ? Name -ne 'startup.log' | % { "$($_.Name):$((Get-FileHash $_.FullName).Hash.Substring(0,12))" }) -join ' '
  "[$label] pkg=$($p.Version) pfn=$($p.PackageFamilyName) status=$($p.Status) proc=$((Get-Process Otpeek -EA SilentlyContinue | % { $_.Id }) -join ',') $h" }
$SA = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ'; $SB = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA'
function Codes($w, [string]$label) {
  for ($i = 0; $i -lt 3; $i++) {
    $t = Now; $ui = (Names $w | Select-String 'name=(alice|bob|carol|\d{3} \d{3}|\d{4} \d{4}|Vault is locked|No accounts yet)$' | % { ($_.Line -split 'name=')[1] }) -join ', '
    $exp = "alice=$(Totp $SA $t 30 6) bob=$(Totp $SB $t 60 8 'SHA256') carol=$(Totp $SA $t 30 6)"
    if ((Now) / 30 -eq [math]::Floor($t / 30) -or $true) { return "[$label] UI: $ui | expected $exp" } }
}
function OpenApp { if (-not (Get-Process Otpeek -EA SilentlyContinue)) { Launch; Start-Sleep 25 }; $w = Win 'OTPeek' 30; Front $w; $w }
