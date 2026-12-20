// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

namespace TokenOverlay;

// --menu-refresh-tests <json>: renewing the submenu windows (MenuDisplayRefresh) keeps every item as it was.
internal static class MenuChecks
{
    public static object Run()
    {
        var results = new List<object>();
        void Check(string name, bool ok, object? seen = null) => results.Add(new { name, ok, seen });

        using var menu = new ContextMenuStrip();
        var settings = new ToolStripMenuItem("설정");
        var clicked = 0;
        var toggle = new ToolStripMenuItem("도크 한도 알약") { Checked = true };
        toggle.Click += (_, _) => clicked++;
        var theme = new ToolStripMenuItem("테마");
        var dark = new ToolStripMenuItem("어둡게") { Checked = true };
        theme.DropDownItems.Add(dark);
        var opened = 0;
        theme.DropDownOpening += (_, _) => opened++;
        settings.DropDownItems.AddRange([toggle, new ToolStripSeparator(), theme]);
        menu.Items.AddRange([new ToolStripMenuItem("잠시 숨기기"), settings]);
        _ = settings.DropDown.Handle;
        _ = theme.DropDown.Handle;
        var oldSettings = settings.DropDown;
        var oldTheme = theme.DropDown;

        var renewed = MenuDisplayRefresh.Renew(menu.Items);
        Check("both submenus renewed", renewed == 2, renewed);
        Check("new windows, old ones disposed", !ReferenceEquals(settings.DropDown, oldSettings) && !ReferenceEquals(theme.DropDown, oldTheme)
            && oldSettings.IsDisposed && oldTheme.IsDisposed);
        Check("same items, same order", settings.DropDownItems.Count == 3 && ReferenceEquals(settings.DropDownItems[0], toggle)
            && settings.DropDownItems[1] is ToolStripSeparator && ReferenceEquals(settings.DropDownItems[2], theme));
        Check("nested item moved too", theme.DropDownItems.Count == 1 && ReferenceEquals(theme.DropDownItems[0], dark));
        Check("checks kept", toggle.Checked && dark.Checked);
        toggle.PerformClick();
        Check("click handler kept", clicked == 1, clicked);
        Check("owner set", ReferenceEquals(settings.DropDown.OwnerItem, settings) && ReferenceEquals(theme.DropDown.OwnerItem, theme));
        Check("item event on the submenu's owner kept", theme.DropDown is not null && opened == 0);
        Check("a second renew works the same", MenuDisplayRefresh.Renew(menu.Items) == 2 && settings.DropDownItems.Count == 3);
        Check("display key names every screen", MenuDisplayRefresh.DisplayKey().Split(';').Length == Screen.AllScreens.Length
            && MenuDisplayRefresh.DisplayKey().Contains('@'), MenuDisplayRefresh.DisplayKey().Split(';').Length);
        Check("first opening only notes the screens", !MenuDisplayRefresh.OnOpening(menu) && !MenuDisplayRefresh.OnOpening(menu));

        return new { passed = results.Count(r => (bool)r.GetType().GetProperty("ok")!.GetValue(r)!), total = results.Count, results };
    }
}
