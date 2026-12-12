Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class M { [DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y);
 [DllImport("user32.dll")] public static extern void mouse_event(uint f,uint x,uint y,uint d,UIntPtr e);
 [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
 public static void Click(int x,int y){ SetCursorPos(x,y); mouse_event(2,0,0,0,UIntPtr.Zero); mouse_event(4,0,0,0,UIntPtr.Zero);} }
'@
$A = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]
function Root { $A::RootElement }
function Win([string]$title = 'OTPeek', [int]$wait = 60) {
  for ($i = 0; $i -lt $wait; $i++) {
    $c = New-Object System.Windows.Automation.PropertyCondition($A::NameProperty, $title)
    $w = (Root).FindFirst($TS::Children, $c); if ($w) { return $w }; Start-Sleep 1 }
  throw "window '$title' not found" }
function ById($root, [string]$id, [int]$wait = 15) {
  for ($i = 0; $i -lt $wait; $i++) {
    $e = $root.FindFirst($TS::Descendants, (New-Object System.Windows.Automation.PropertyCondition($A::AutomationIdProperty, $id)))
    if ($e) { return $e }; Start-Sleep 1 }
  throw "id '$id' not found" }
function ByName($root, [string]$name, [int]$wait = 15) {
  for ($i = 0; $i -lt $wait; $i++) {
    $e = $root.FindFirst($TS::Descendants, (New-Object System.Windows.Automation.PropertyCondition($A::NameProperty, $name)))
    if ($e) { return $e }; Start-Sleep 1 }
  throw "name '$name' not found" }
function AllOf($root, [string]$type) {
  $ct = [System.Windows.Automation.ControlType]::$type
  $root.FindAll($TS::Descendants, (New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, $ct))) }
function Invoke($e) { $e.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() }
function SetVal($e, [string]$v) { $e.SetFocus(); $e.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue($v) }
function ClickEl($e) { $r = $e.Current.BoundingRectangle; [M]::Click([int]($r.X + $r.Width/2), [int]($r.Y + $r.Height/2)) }
function Names($root) { $root.FindAll($TS::Descendants, [System.Windows.Automation.Condition]::TrueCondition) | % { $_.Current } | ? { $_.Name } | % { "[$($_.ControlType.ProgrammaticName -replace 'ControlType.','')] id=$($_.AutomationId) name=$($_.Name)" } }
function Totp([string]$b32, [long]$t, [int]$period = 30, [int]$digits = 6, [string]$alg = 'SHA1') {
  $alpha = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'; $bits = ''
  foreach ($ch in $b32.ToUpper().ToCharArray()) { $bits += [Convert]::ToString($alpha.IndexOf($ch), 2).PadLeft(5, '0') }
  $key = for ($i = 0; $i + 8 -le $bits.Length; $i += 8) { [Convert]::ToByte($bits.Substring($i, 8), 2) }
  $ctr = [BitConverter]::GetBytes([long][math]::Floor($t / $period)); [Array]::Reverse($ctr)
  $h = switch ($alg) { 'SHA256' { New-Object Security.Cryptography.HMACSHA256 } default { New-Object Security.Cryptography.HMACSHA1 } }
  $h.Key = [byte[]]$key; $d = $h.ComputeHash($ctr); $o = $d[$d.Length - 1] -band 15
  $v = (([int]($d[$o] -band 0x7f)) -shl 24) -bor (([int]$d[$o+1]) -shl 16) -bor (([int]$d[$o+2]) -shl 8) -bor ([int]$d[$o+3])
  ($v % [math]::Pow(10, $digits)).ToString().PadLeft($digits, '0') }
function Now { [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }
$PFN = 'Otpeek_w79tjv2bqb53c'
function DataDir { Join-Path $env:LOCALAPPDATA "Packages\$PFN\LocalCache\Local\Otpeek" }
function Launch { Start-Process "shell:AppsFolder\$PFN!App" }
function Snap([string]$path) { $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds; $bmp = New-Object Drawing.Bitmap $b.Width, $b.Height; [Drawing.Graphics]::FromImage($bmp).CopyFromScreen(0,0,0,0,$bmp.Size); $bmp.Save($path); $bmp.Dispose() }
function Select-Nav($e) { $e.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select() }
function Front($w) { $h = [IntPtr]$w.Current.NativeWindowHandle; Add-Type -Name W2 -Namespace U -MemberDefinition '[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h,int c);' -EA SilentlyContinue; [U.W2]::ShowWindow($h, 9) | Out-Null; [M]::SetForegroundWindow($h) | Out-Null; try { $w.SetFocus() } catch {}; Start-Sleep 1 }
function Combo-Get($c) { ($c.GetCurrentPattern([System.Windows.Automation.SelectionPattern]::Pattern).Current.GetSelection() | % { $_.Current.Name }) -join ',' }
function Combo-Set($w, $c, [string]$name) { $ec = $c.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern); $ec.Expand(); Start-Sleep 1
  $it = AllOf $c 'ListItem' | ? { $_.Current.Name -eq $name } | Select -First 1
  $it.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select(); Start-Sleep 1; try { $ec.Collapse() } catch {}; Start-Sleep 1 }
function Toggle-Get($e) { $e.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Current.ToggleState }
function Toggle-Flip($e) { $e.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Toggle() }
function SettingsState($w) { "clipboard=$(Combo-Get (ById $w 'ClipboardClearCombo')) theme=$(Combo-Get (ById $w 'ThemeCombo')) favicons=$(Toggle-Get (ById $w 'ShowFaviconsToggle')) copyOnClick=$(Toggle-Get (ById $w 'CopyCodeOnClickToggle')) tray=$(Toggle-Get (ById $w 'MinimizeToTrayToggle'))" }
