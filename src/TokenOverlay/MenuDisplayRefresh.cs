// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

using System.Runtime.InteropServices;

namespace TokenOverlay;

// Parsec remote play switches this PC's screen from 4K at 250 % to FHD at 150 % and back while the overlay runs
// (user, 2026-12-04: "parsec 원격할땐 fhd로 돌아가"). A submenu window made in between keeps the item heights it measured
// then while its text follows the new scale, so every line of 설정 showed cut in half. When the menu opens after the
// screens changed (size or scale), each submenu gets a new window and its items move over unchanged (handlers, checks,
// nested submenus), so they are measured again at the scale in use. The tray menu itself rescales on its own.
internal static class MenuDisplayRefresh
{
    private static string? _seen;

    // Call from the menu's Opening (UI thread). True when the submenus were renewed.
    public static bool OnOpening(ToolStrip menu)
    {
        var now = DisplayKey();
        var changed = _seen is not null && _seen != now;
        _seen = now;
        if (!changed) return false;
        var renewed = Renew(menu.Items);
        DiagnosticLog.Info("menu", $"screens changed: {renewed} submenu(s) renewed");
        return true;
    }

    // Each screen's bounds and scale.
    internal static string DisplayKey() => string.Join(";", Screen.AllScreens.Select(s =>
    {
        var monitor = MonitorFromPoint(new PointStruct(s.Bounds.Left + 1, s.Bounds.Top + 1), 2);
        var dpi = GetDpiForMonitor(monitor, 0, out var x, out _) == 0 ? x : 0;
        return $"{s.Bounds}@{dpi}";
    }));

    // New dropdown windows for every submenu below these items; the items are moved, not copied.
    internal static int Renew(ToolStripItemCollection items)
    {
        var renewed = 0;
        foreach (var item in items.OfType<ToolStripDropDownItem>().ToArray())
        {
            if (!item.HasDropDownItems) continue;
            var old = item.DropDown;
            var moved = old.Items.Cast<ToolStripItem>().ToArray();
            var fresh = new ToolStripDropDownMenu();
            if (old is ToolStripDropDownMenu menu)
            {
                fresh.ShowCheckMargin = menu.ShowCheckMargin;
                fresh.ShowImageMargin = menu.ShowImageMargin;
            }
            fresh.Items.AddRange(moved);
            item.DropDown = fresh;
            fresh.OwnerItem = item; // not set by the DropDown setter; the submenu closes and places itself through it
            old.Dispose();
            renewed += 1 + Renew(fresh.Items);
        }
        return renewed;
    }

    [StructLayout(LayoutKind.Sequential)] private struct PointStruct(int x, int y) { public int X = x, Y = y; }
    [DllImport("user32.dll")] private static extern IntPtr MonitorFromPoint(PointStruct point, uint flags);
    [DllImport("shcore.dll")] private static extern int GetDpiForMonitor(IntPtr monitor, int type, out uint x, out uint y);
}
