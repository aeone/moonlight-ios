# System tray access through UI Automation (run in the interactive session; the helper calls it).
#   -Action list                       tray icons as JSON
#   -Action open -Index N [-Right]     click icon N (name must start with -Name)
#   -Action menu                       items of the open popup menu(s) as JSON
#   -Action invoke -Index N            invoke item N of the open popup menu
param([string]$Action = 'list', [int]$Index = 0, [string]$Name = '', [switch]$Right)
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type @"
using System; using System.Runtime.InteropServices;
public class Mx { [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint x, uint y, uint d, UIntPtr e); }
"@
[Mx]::SetProcessDPIAware() | Out-Null   # UI Automation rectangles are in physical pixels
$AE = [System.Windows.Automation.AutomationElement]
$root = $AE::RootElement
function Prop($p, $v) { New-Object System.Windows.Automation.PropertyCondition($p, $v) }
function Icons {
    $tb = $root.FindFirst('Children', (Prop $AE::ClassNameProperty 'Shell_TrayWnd'))
    if (-not $tb) { return @() }
    $r = @($tb.FindAll('Descendants', (Prop $AE::AutomationIdProperty 'NotifyItemIcon')))
    # icons tucked into the overflow flyout, when it is open
    $ov = $root.FindFirst('Children', (Prop $AE::ClassNameProperty 'TopLevelWindowForOverflowXamlIsland'))
    if ($ov) { $r += @($ov.FindAll('Descendants', (Prop $AE::AutomationIdProperty 'NotifyItemIcon'))) }
    $r
}
function Menus {
    $out = @()
    foreach ($w in $root.FindAll('Children', (Prop $AE::ClassNameProperty '#32768'))) {
        $out += @($w.FindAll('Descendants', (Prop $AE::ControlTypeProperty ([System.Windows.Automation.ControlType]::MenuItem))))
    }
    $out
}
function Clean($s) { (($s -replace '\s+', ' ').Trim()) }
if ($Action -eq 'list') {
    $i = 0; $res = @()
    foreach ($e in (Icons)) { $res += [pscustomobject]@{ i = $i; name = (Clean $e.Current.Name) }; $i++ }
    ConvertTo-Json -InputObject @($res) -Compress
}
elseif ($Action -eq 'open') {
    $ic = @(Icons)
    if ($Index -ge $ic.Count) { '{"ok":false,"err":"no such icon"}'; exit }
    $e = $ic[$Index]
    if ($Name -and -not (Clean $e.Current.Name).StartsWith($Name)) { '{"ok":false,"err":"tray changed"}'; exit }
    $r = $e.Current.BoundingRectangle
    $x = [int]($r.X + $r.Width / 2); $y = [int]($r.Y + $r.Height / 2)
    [Mx]::SetCursorPos($x, $y) | Out-Null; Start-Sleep -Milliseconds 80
    if ($Right) { [Mx]::mouse_event(8, 0, 0, 0, [UIntPtr]::Zero); [Mx]::mouse_event(16, 0, 0, 0, [UIntPtr]::Zero) }
    else { [Mx]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); [Mx]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero) }
    '{"ok":true}'
}
elseif ($Action -eq 'menu') {
    $i = 0; $res = @()
    foreach ($m in (Menus)) {
        $n = Clean $m.Current.Name
        $res += [pscustomobject]@{ i = $i; name = $n; on = (-not $m.Current.IsOffscreen); sep = ($n -eq '') }
        $i++
    }
    ConvertTo-Json -InputObject @($res) -Compress
}
elseif ($Action -eq 'invoke') {
    $ms = @(Menus)
    if ($Index -ge $ms.Count) { '{"ok":false,"err":"menu closed"}'; exit }
    $m = $ms[$Index]
    try { $m.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke(); '{"ok":true}' }
    catch {
        try { $m.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern).Expand(); '{"ok":true,"expanded":true}' }
        catch { $r = $m.Current.BoundingRectangle
            [Mx]::SetCursorPos([int]($r.X + $r.Width / 2), [int]($r.Y + $r.Height / 2)); Start-Sleep -Milliseconds 80
            [Mx]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); [Mx]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero); '{"ok":true,"clicked":true}' }
    }
}
