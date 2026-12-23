# Switches the shared monitor back to the Mac over DDC/CI. Run on the Windows PC, e.g. from a desktop shortcut:
#   powershell -ExecutionPolicy Bypass -File switch-to-mac.ps1 -Code 17
# -Code is the monitor's input code for the Mac (VCP 0x60; "macInput" in docs/shared-monitor.md).
# Sends the command to every monitor this PC drives that answers DDC; with several, limit it with -Only <index> (0-based).
param([Parameter(Mandatory)][int]$Code, [int]$Only = -1)

Add-Type @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class Ddc {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct PHYSICAL_MONITOR {
        public IntPtr Handle;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Description;
    }
    delegate bool EnumProc(IntPtr hMon, IntPtr hdc, IntPtr rect, IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, EnumProc cb, IntPtr data);
    [DllImport("dxva2.dll")] static extern bool GetNumberOfPhysicalMonitorsFromHMONITOR(IntPtr hMon, out uint n);
    [DllImport("dxva2.dll")] static extern bool GetPhysicalMonitorsFromHMONITOR(IntPtr hMon, uint n, [Out] PHYSICAL_MONITOR[] mons);
    [DllImport("dxva2.dll")] public static extern bool SetVCPFeature(IntPtr h, byte code, uint value);
    public static List<PHYSICAL_MONITOR> All() {
        var result = new List<PHYSICAL_MONITOR>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (h, dc, r, d) => {
            uint n;
            if (GetNumberOfPhysicalMonitorsFromHMONITOR(h, out n) && n > 0) {
                var mons = new PHYSICAL_MONITOR[n];
                if (GetPhysicalMonitorsFromHMONITOR(h, n, mons)) result.AddRange(mons);
            }
            return true;
        }, IntPtr.Zero);
        return result;
    }
}
"@

$monitors = [Ddc]::All()
for ($i = 0; $i -lt $monitors.Count; $i++) {
    if ($Only -ge 0 -and $i -ne $Only) { continue }
    # Some monitors drop DDC commands: send a few times.
    $ok = $false
    foreach ($try in 1..6) {
        if ([Ddc]::SetVCPFeature($monitors[$i].Handle, 0x60, [uint32]$Code)) { $ok = $true }
        Start-Sleep -Milliseconds 150
    }
    Write-Host "Monitor $i ($($monitors[$i].Description)): $(if ($ok) { 'sent' } else { 'no DDC' })"
}
