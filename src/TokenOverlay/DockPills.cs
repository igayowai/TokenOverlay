// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

using System.Diagnostics;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Runtime.InteropServices;
using System.Text;

namespace TokenOverlay;

// Limit pills on the PowerToys Command Palette dock (user, 2026-12-03: "도크 좌측부터 antigravity 5시간 / weekly 한도 잔량 % /
// codex 주간한도 % / 클로드 주간한도 % / 오픈코드 주간한도 % … 클로드 캐시처럼 알약에 색 구분되고 퍼센트 숫자"). A dock band can only
// hand PowerToys a 16 px icon and text, so the overlay draws the pills itself in a click-through window over the dock's
// empty left part. OpenCode's pill moved to its monthly window on 2026-12-05. Each pill is the cache bar's shape: a rounded track filled by the share used (user, 2026-12-04:
// "남은양보다 사용한양으로"), with a very thin bar along its bottom for the share of the window already gone ("밑에 시계대신
// 아주 얇은 바 하나를 겹쳐서 초기화시간대비 현재 얼만큼쓰고있는지"). Fill colour follows the share used. Each service starts
// with its own logo ("각 사 로고로"); Tag tells
// Antigravity's two windows apart. Name is drawn instead of the logo while the app's executable cannot be found.
internal enum PillService { Antigravity, Codex, Claude, OpenCode, SilkCompute }

internal sealed record LimitPill(PillService Service, string Name, string? Tag, double? Used, double? Elapsed, string? Text = null)
{
    public string DisplayText => Text ?? DockPillsMath.Value(Used);
    public bool IsUnknown => (Text is null && Used is null) || Text == "—";
}

internal static class DockPillsMath
{
    private static readonly TimeSpan FiveHours = TimeSpan.FromHours(5), Week = TimeSpan.FromDays(7);

    // Green below 50 % used, amber from 50 % to below 80 %, red from 80 %.
    public static CacheLevel Level(double used) =>
        used < 0.5 ? CacheLevel.Fresh : used < 0.8 ? CacheLevel.Middle : CacheLevel.Soon;

    // Whole percent; a window not quite used up is never shown as 100 %.
    public static string Value(double? used) => used is { } u
        ? $"{(u >= 1 ? 100 : Math.Min(99, Math.Round(Math.Clamp(u, 0, 1) * 100, MidpointRounding.AwayFromZero))):0}%" : "—";

    // Share of a window gone by now, from its reset time and length; null when unknown or already past (a new window
    // has not started yet, or starts with the next use).
    internal static double? Gone(DateTimeOffset? resetsAt, TimeSpan length, DateTimeOffset now) =>
        resetsAt is { } at && at > now ? Math.Clamp(1 - (at - now) / length, 0, 1) : null;

    // Antigravity's window as used share and time gone; a window past its reset is unused again.
    internal static (double? Used, double? Elapsed) Window(LimitWindow? window, TimeSpan length, DateTimeOffset now) =>
        window is null ? (null, null)
        : window.ResetsAt is { } at && at <= now ? (0, null)
        : (1 - Math.Clamp(window.Left, 0, 1), Gone(window.ResetsAt, length, now));

    public static LimitPill[] Build((LimitWindow? FiveHours, LimitWindow? Week)? antigravity, CodexWeek? codex, WeeklyWindow? claude,
        OpenCodeGoMonitor.Window? openCode, DateTimeOffset now, double? silkBalance = null, bool silkConfigured = false)
    {
        static double Share(int percent) => Math.Clamp(percent, 0, 100) / 100.0;
        var nowMs = now.ToUnixTimeMilliseconds();
        var five = Window(antigravity?.FiveHours, FiveHours, now);
        var week = Window(antigravity?.Week, Week, now);
        (double? Used, double? Elapsed) codexPill = codex is null ? (null, null)
            : codex.ResetMs <= nowMs ? (0, null)
            : (Share(codex.Account), codex.ResetMs > codex.StartMs
                ? Math.Clamp((double)(nowMs - codex.StartMs) / (codex.ResetMs - codex.StartMs), 0, 1) : null);
        // Claude's week runs seven days from its start.
        (double? Used, double? Elapsed) claudePill = claude is null ? (null, null)
            : (Share(claude.Account), Gone(DateTimeOffset.FromUnixTimeMilliseconds(claude.StartMs) + Week, Week, now));
        // OpenCode Go's pill is its monthly window (user, 2026-12-05: "오픈코드는 월간으로 해야할듯"); the month is taken as
        // the calendar month before the reset, so the time bar fits 28 to 31 day months.
        (double? Used, double? Elapsed) openCodePill = openCode is null ? (null, null)
            : openCode.ResetsAt is { } reset && reset <= now ? (0, null)
            : (Share(openCode.Percent), openCode.ResetsAt is { } end ? Gone(end, end - end.AddMonths(-1), now) : null);
        var pills = new List<LimitPill>(6)
        {
            // No time bar on the five-hour window (user, 2026-12-04: "5시간한도에는 바 없는게맞을듯").
            new(PillService.Antigravity, "AG", "5h", five.Used, null),
            new(PillService.Antigravity, "AG", "주", week.Used, week.Elapsed),
            new(PillService.Codex, "Codex", null, codexPill.Used, codexPill.Elapsed),
            new(PillService.Claude, "Claude", null, claudePill.Used, claudePill.Elapsed),
            new(PillService.OpenCode, "OpenCode", null, openCodePill.Used, openCodePill.Elapsed),
        };
        var hasSilkBalance = silkBalance is { } balance && double.IsFinite(balance);
        if (silkConfigured || hasSilkBalance)
            pills.Add(new(PillService.SilkCompute, "Silk", null, null, null,
                hasSilkBalance ? SilkComputeMonitor.FormatBalance(silkBalance) : null));
        return pills.ToArray();
    }

    // The pills of the services switched on, in their order (user, 2026-12-05: "프로바이더별로 켰다 껐다 바로바로").
    internal static LimitPill[] Shown(IEnumerable<LimitPill> pills, Func<PillService, bool> shown) => pills.Where(p => shown(p.Service)).ToArray();

    // What changes the picture: the numbers, colours, the time bar (to the percent) and which pills have their logo.
    internal static string Key(IEnumerable<LimitPill> pills, Func<PillService, bool> hasLogo) =>
        string.Join("|", pills.Select(p => $"{p.Service}{p.Tag}{p.DisplayText}{(p.Used is { } u ? Level(u) : null)}"
            + $"{(p.Elapsed is { } e ? Math.Round(e * 100) : -1)}{hasLogo(p.Service)}"));

    internal static int LogoSize(uint dpi) => (int)Math.Round(22.0 * (dpi == 0 ? 96 : dpi) / 96.0);

    // The strip as one transparent picture at the dock's dpi, with one logo or name per service.
    public static Bitmap Render(IReadOnlyList<LimitPill> pills, uint dpi, OverlayThemePalette palette, Func<PillService, int, Bitmap?> logo)
    {
        float Px(double dip) => (float)(dip * (dpi == 0 ? 96 : dpi) / 96.0);
        var pillH = Px(22.5);
        var barGap = Px(2.0);
        var barH = Px(2.5);
        var height = (int)Math.Ceiling(Px(22.5 + 2.0 + 2.5 + 0.5));
        var radius = Px(4.5);
        var stroke = Px(1.0);
        var logoSize = LogoSize(dpi);
        var logoGap = Px(6.0);
        var innerGap = Px(6.0);
        var serviceGap = Px(19.0);
        var padX = Px(7.0);

        using var valueFont = new Font("Segoe UI Semibold", Px(11.5), FontStyle.Regular, GraphicsUnit.Pixel);
        using var tagAscii = new Font("Segoe UI Semibold", Px(9.5), FontStyle.Regular, GraphicsUnit.Pixel);
        using var tagKo = new Font("Malgun Gothic", Px(8.6), FontStyle.Bold, GraphicsUnit.Pixel);
        using var format = (StringFormat)StringFormat.GenericTypographic.Clone();
        format.FormatFlags |= StringFormatFlags.MeasureTrailingSpaces | StringFormatFlags.NoWrap;

        bool Joined(int i) => i > 0 && pills[i].Service == pills[i - 1].Service;
        float GapBefore(int i) => i == 0 ? 0 : Joined(i) ? innerGap : serviceGap;

        var pillW = Px(64);
        var parts = new (Bitmap? Logo, SizeF NameSize, float Lead, Font TagFont, SizeF TagSize, string Value, SizeF ValueSize)[pills.Count];
        using (var probe = new Bitmap(1, 1))
        using (var g = Graphics.FromImage(probe))
        {
            g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
            SizeF Measure(string text, Font font) => g.MeasureString(text, font, PointF.Empty, format);
            for (var i = 0; i < pills.Count; i++)
            {
                var pill = pills[i];
                var joined = Joined(i);
                var mark = joined ? null : logo(pill.Service, logoSize);
                var nameSize = !joined && mark is null ? Measure(pill.Name, tagAscii) : SizeF.Empty;
                var lead = joined ? 0 : (mark is null ? nameSize.Width : logoSize) + logoGap;
                var tagFont = pill.Tag?.Any(c => c is >= '\uAC00' and <= '\uD7A3') == true ? tagKo : tagAscii;
                var tagSize = pill.Tag is { } tag ? Measure(tag, tagFont) : SizeF.Empty;
                var value = pill.DisplayText;
                var valueSize = Measure(value, valueFont);
                pillW = Math.Max(pillW, tagSize.Width + valueSize.Width + 2 * padX);
                parts[i] = (mark, nameSize, lead, tagFont, tagSize, value, valueSize);
            }
        }

        var width = Math.Max(1, (int)Math.Ceiling(Enumerable.Range(0, pills.Count).Sum(i => GapBefore(i) + parts[i].Lead + pillW)));
        var bitmap = new Bitmap(width, height, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
        using var graphics = Graphics.FromImage(bitmap);
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
        graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
        graphics.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;

        var dark = palette.Background.R < 128;
        using var track = new SolidBrush(dark ? Color.FromArgb(255, 50, 53, 62) : Color.FromArgb(252, 255, 255, 255));
        using var outline = new Pen(dark ? Color.FromArgb(52, 255, 255, 255) : Color.FromArgb(48, 0, 0, 0), stroke);
        using var divider = new SolidBrush(dark ? Color.FromArgb(62, 255, 255, 255) : Color.FromArgb(52, 0, 0, 0));
        using var valueBrush = new SolidBrush(dark ? Color.FromArgb(255, 255, 255, 255) : Color.FromArgb(255, 18, 20, 24));
        using var tagBrush = new SolidBrush(dark ? Color.FromArgb(225, 255, 255, 255) : Color.FromArgb(190, 18, 20, 24));
        using var unknownBrush = new SolidBrush(dark ? Color.FromArgb(130, 255, 255, 255) : Color.FromArgb(110, 18, 20, 24));
        using var timeTrack = new SolidBrush(dark ? Color.FromArgb(56, 255, 255, 255) : Color.FromArgb(46, 0, 0, 0));
        using var timeFill = new SolidBrush(dark ? Color.FromArgb(208, 245, 246, 249) : Color.FromArgb(178, 24, 26, 31));

        var x = 0f;
        for (var i = 0; i < pills.Count; i++)
        {
            var pill = pills[i];
            var part = parts[i];
            if (i > 0 && !Joined(i))
                graphics.FillRectangle(divider, x + (serviceGap - stroke) / 2f, Px(2.5), stroke, pillH + barGap + barH - Px(5.0));
            x += GapBefore(i);

            if (!Joined(i))
            {
                if (part.Logo is { } mark)
                    graphics.DrawImage(mark, new RectangleF(x, (pillH - logoSize) / 2f, logoSize, logoSize));
                else
                    graphics.DrawString(pill.Name, tagAscii, tagBrush, x, (pillH - part.NameSize.Height) / 2f + Px(0.35), format);
            }

            var box = new RectangleF(x + part.Lead, 0, pillW, pillH);
            var outer = new RectangleF(box.Left + stroke / 2f, box.Top + stroke / 2f, box.Width - stroke, box.Height - stroke);
            using var shape = RoundedRect(outer, radius);
            graphics.FillPath(track, shape);
            if (pill.Used is { } share && share > 0)
            {
                var fillW = Math.Max(Px(2.8), outer.Width * (float)Math.Clamp(share, 0, 1));
                var state = graphics.Save();
                graphics.SetClip(shape);
                graphics.IntersectClip(new RectangleF(outer.Left, outer.Top, fillW, outer.Height));
                using var fill = new SolidBrush(UsageFill(dark, Level(share)));
                graphics.FillPath(fill, shape);
                graphics.Restore(state);
            }
            graphics.DrawPath(outline, shape);

            if (pill.Tag is { } tag)
            {
                var tagY = box.Top + (box.Height - part.TagSize.Height) / 2f + (part.TagFont == tagKo ? Px(0.1) : Px(0.35));
                graphics.DrawString(tag, part.TagFont, tagBrush, box.Left + padX, tagY, format);
            }
            var valueX = pill.Tag is null ? box.Left + (box.Width - part.ValueSize.Width) / 2f : box.Right - padX - part.ValueSize.Width;
            var valueY = box.Top + (box.Height - part.ValueSize.Height) / 2f;
            graphics.DrawString(part.Value, valueFont, pill.IsUnknown ? unknownBrush : valueBrush, valueX, valueY, format);

            if (pill.Elapsed is { } gone)
            {
                var bar = new RectangleF(box.Left, box.Bottom + barGap, box.Width, barH);
                using var barShape = RoundedRect(bar, barH / 2f);
                graphics.FillPath(timeTrack, barShape);
                if (gone > 0)
                {
                    var elapsed = bar with { Width = Math.Max(barH, bar.Width * (float)Math.Clamp(gone, 0, 1)) };
                    using var elapsedShape = RoundedRect(elapsed, barH / 2f);
                    graphics.FillPath(timeFill, elapsedShape);
                }
            }

            x = box.Right;
        }
        return bitmap;
    }

    private static Color UsageFill(bool dark, CacheLevel level) => (dark, level) switch
    {
        (true, CacheLevel.Fresh) => Color.FromArgb(255, 46, 174, 108),
        (true, CacheLevel.Middle) => Color.FromArgb(255, 218, 146, 24),
        (true, _) => Color.FromArgb(255, 232, 72, 64),
        (false, CacheLevel.Fresh) => Color.FromArgb(255, 66, 198, 126),
        (false, CacheLevel.Middle) => Color.FromArgb(255, 242, 168, 34),
        (false, _) => Color.FromArgb(255, 242, 100, 92),
    };

    private static GraphicsPath RoundedRect(RectangleF box, float radius)
    {
        var path = new GraphicsPath();
        var diameter = Math.Min(radius * 2f, Math.Min(box.Width, box.Height));
        path.AddArc(box.Left, box.Top, diameter, diameter, 180, 90);
        path.AddArc(box.Right - diameter, box.Top, diameter, diameter, 270, 90);
        path.AddArc(box.Right - diameter, box.Bottom - diameter, diameter, diameter, 0, 90);
        path.AddArc(box.Left, box.Bottom - diameter, diameter, diameter, 90, 90);
        path.CloseFigure();
        return path;
    }
}

// The PowerToys Command Palette dock: its top-level window (WinUI) along a screen's bottom edge, nearly as wide as the screen.
internal static class PowerToysDock
{
    internal readonly record struct Found(IntPtr Handle, Rectangle Bounds, uint Dpi);

    public static Found? Find()
    {
        var ids = new HashSet<uint>();
        foreach (var process in Process.GetProcessesByName("Microsoft.CmdPal.UI"))
            using (process) ids.Add((uint)process.Id);
        if (ids.Count == 0) return null;
        Found? found = null;
        Native.EnumWindows((handle, _) =>
        {
            Native.GetWindowThreadProcessId(handle, out var pid);
            if (!ids.Contains(pid) || !Native.IsWindowVisible(handle) || Native.IsIconic(handle)) return true;
            var name = new StringBuilder(64);
            Native.GetClassName(handle, name, name.Capacity);
            if (name.ToString() != "WinUIDesktopWin32WindowClass" || !Native.GetWindowRect(handle, out var r)) return true;
            var bounds = Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom);
            var screen = Screen.FromRectangle(bounds).Bounds;
            if (bounds.Bottom >= screen.Bottom - 2 && bounds.Width >= screen.Width * 0.9 && bounds.Height > 0 && bounds.Height < screen.Height / 5)
            {
                found = new Found(handle, bounds, Native.GetDpiForWindow(handle));
                return false;
            }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    // Still the same dock window where it was (cheap; the full search runs only every few seconds). The dpi is read again
    // too: a display scale change (Parsec: 4K 250 % → FHD 150 %) keeps the same dock window.
    public static Found? Refresh(Found dock) =>
        Native.IsWindow(dock.Handle) && Native.IsWindowVisible(dock.Handle) && !Native.IsIconic(dock.Handle) && Native.GetWindowRect(dock.Handle, out var r)
            ? dock with { Bounds = Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom), Dpi = Native.GetDpiForWindow(dock.Handle) } : null;

    // A full-screen window (video, game, presentation) in front on that screen: the pills step aside.
    public static bool FullScreenInFront(Rectangle dock)
    {
        var front = Native.GetForegroundWindow();
        if (front == IntPtr.Zero || !Native.GetWindowRect(front, out var r)) return false;
        var name = new StringBuilder(64);
        Native.GetClassName(front, name, name.Capacity);
        if (name.ToString() is "Progman" or "WorkerW" or "Shell_TrayWnd") return false;
        var screen = Screen.FromRectangle(dock).Bounds;
        return r.Left <= screen.Left && r.Top <= screen.Top && r.Right >= screen.Right && r.Bottom >= screen.Bottom;
    }

    internal static class Native
    {
        public delegate bool EnumProc(IntPtr handle, IntPtr state);
        [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
        [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc proc, IntPtr state);
        [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr handle, out uint pid);
        [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr handle);
        [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr handle);
        [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr handle);
        [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr handle, out Rect rect);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr handle, StringBuilder name, int size);
        [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr handle);
        [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    }
}

// Click-through, never activated, per-pixel alpha (so the pill edges blend into the dock's acrylic).
internal sealed class DockPillsForm : Form
{
    private const int WsExLayered = 0x00080000, WsExTransparent = 0x20, WsExToolWindow = 0x80, WsExNoActivate = 0x08000000, WsExTopmost = 0x8;
    private const int SwHide = 0, SwShowNoActivate = 4;
    private const uint NoSize = 0x1, NoMove = 0x2, NoActivate = 0x10;
    private const int GwlExStyle = -20;
    private static readonly IntPtr Topmost = new(-1), NotTopmost = new(-2);
    private bool _shown;
    private bool? _placed;

    public DockPillsForm()
    {
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        StartPosition = FormStartPosition.Manual;
        _ = Handle;
    }

    protected override bool ShowWithoutActivation => true;

    protected override CreateParams CreateParams
    {
        get
        {
            var p = base.CreateParams;
            p.ExStyle |= WsExLayered | WsExTransparent | WsExToolWindow | WsExNoActivate | WsExTopmost;
            return p;
        }
    }

    public void Present(Bitmap picture, Point at, IntPtr dock)
    {
        var screen = GetDC(IntPtr.Zero);
        var memory = CreateCompatibleDC(screen);
        var bitmap = picture.GetHbitmap(Color.FromArgb(0));
        var old = SelectObject(memory, bitmap);
        try
        {
            var size = new SizeStruct(picture.Width, picture.Height);
            var source = new PointStruct(0, 0);
            var target = new PointStruct(at.X, at.Y);
            var blend = new BlendFunction { Op = 0, Flags = 0, Alpha = 255, Format = 1 };
            UpdateLayeredWindow(Handle, screen, ref target, ref size, memory, ref source, 0, ref blend, 2);
        }
        finally
        {
            SelectObject(memory, old);
            DeleteObject(bitmap);
            DeleteDC(memory);
            ReleaseDC(IntPtr.Zero, screen);
        }
        if (!_shown) { ShowWindow(Handle, SwShowNoActivate); _shown = true; }
        _placed = null;
        Follow(dock);
    }

    public void HideNow()
    {
        if (!_shown) return;
        ShowWindow(Handle, SwHide);
        _shown = false;
    }

    // The pills sit right above the dock and share its always-on-top state (the user turned the dock's off, 2026-12-04):
    // with it on they stay in the always-on-top band; with it off they are an ordinary window just above the dock, so a
    // window moved over the dock covers both, and clicking the dock (which lifts it) puts the pills back above it.
    public void Follow(IntPtr dock)
    {
        if (!_shown) return;
        var dockTopmost = (GetWindowLong(dock, GwlExStyle) & WsExTopmost) != 0;
        if (_placed != dockTopmost)
        {
            SetWindowPos(Handle, dockTopmost ? Topmost : NotTopmost, 0, 0, 0, 0, NoMove | NoSize | NoActivate);
            _placed = dockTopmost;
        }
        if (!DockAbove(dock) && (dockTopmost || DockRightBelow(dock))) return;
        if (dockTopmost) { SetWindowPos(Handle, Topmost, 0, 0, 0, 0, NoMove | NoSize | NoActivate); return; }
        // Just below whatever is right above the dock; the top of the ordinary band when only always-on-top windows are.
        var above = GetWindow(dock, 3);
        while (above == Handle) above = GetWindow(above, 3);
        var after = above == IntPtr.Zero || (GetWindowLong(above, GwlExStyle) & WsExTopmost) != 0 ? IntPtr.Zero : above;
        SetWindowPos(Handle, after, 0, 0, 0, 0, NoMove | NoSize | NoActivate);
    }

    // No visible window over the pills' area between them and the dock (a window there would be covered by the pills).
    private bool DockRightBelow(IntPtr dock)
    {
        if (!GetWindowRect(Handle, out var mine)) return true;
        for (var below = GetWindow(Handle, 2); below != IntPtr.Zero; below = GetWindow(below, 2))
        {
            if (below == dock) return true;
            if (IsWindowVisible(below) && GetWindowRect(below, out var r)
                && r.Left < mine.Right && r.Right > mine.Left && r.Top < mine.Bottom && r.Bottom > mine.Top) return false;
        }
        return true;
    }

    private bool DockAbove(IntPtr dock)
    {
        for (var above = GetWindow(Handle, 3); above != IntPtr.Zero; above = GetWindow(above, 3))
            if (above == dock) return true;
        return false;
    }

    [StructLayout(LayoutKind.Sequential)] private struct PointStruct(int x, int y) { public int X = x, Y = y; }
    [StructLayout(LayoutKind.Sequential)] private struct SizeStruct(int cx, int cy) { public int Cx = cx, Cy = cy; }
    [StructLayout(LayoutKind.Sequential, Pack = 1)] private struct BlendFunction { public byte Op, Flags, Alpha, Format; }
    [DllImport("user32.dll")] private static extern bool UpdateLayeredWindow(IntPtr handle, IntPtr dst, ref PointStruct at, ref SizeStruct size,
        IntPtr src, ref PointStruct from, int key, ref BlendFunction blend, int flags);
    [DllImport("user32.dll")] private static extern IntPtr GetDC(IntPtr handle);
    [DllImport("user32.dll")] private static extern int ReleaseDC(IntPtr handle, IntPtr dc);
    [DllImport("gdi32.dll")] private static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] private static extern bool DeleteDC(IntPtr dc);
    [DllImport("gdi32.dll")] private static extern IntPtr SelectObject(IntPtr dc, IntPtr item);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(IntPtr item);
    [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr handle, int command);
    [DllImport("user32.dll")] private static extern IntPtr GetWindow(IntPtr handle, uint command);
    [DllImport("user32.dll")] private static extern int GetWindowLong(IntPtr handle, int index);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr handle);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr handle, out PowerToysDock.Native.Rect rect);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr handle, IntPtr after, int x, int y, int cx, int cy, uint flags);
}

// The apps' logos for the pills, read from their executables even while they are closed: Antigravity and OpenCode at their
// per-user install folders, Claude and Codex (Store apps whose folder changes with each version) through the package
// repository in the registry. A miss is tried again a minute later (an app installed meanwhile). UI thread only.
internal static class DockLogos
{
    private static readonly Dictionary<(PillService Service, int Size), Bitmap?> Icons = new();
    private static readonly Dictionary<PillService, DateTime> Missed = new();

    private static readonly Dictionary<(PillService Service, int Size, bool Dark), Bitmap?> Inked = new();

    // The logo for the theme: OpenAI's mark comes in black and white only (its brand guide, "Logo Color": White, Black),
    // and the app's own icon is a dark grey knot with a faint white rim that vanished on the dark dock (user, 2026-12-05:
    // "GPT로고 블랙테마에서 안보이는데 … 시인성 좋게"). So Codex's mark is drawn white on dark and black on light; the
    // others keep their own colours.
    public static Bitmap? Get(PillService service, int size, bool dark)
    {
        if (service != PillService.Codex) return Get(service, size);
        if (Inked.TryGetValue((service, size, dark), out var known) && known is not null) return known;
        if (Get(service, size) is not { } icon) return null;
        return Inked[(service, size, dark)] = Monochrome(icon, dark ? Color.White : Color.Black);
    }

    // A one-colour mark from an icon: its dark strokes in the ink, keeping their edges' alpha; light parts (a rim, a
    // highlight) dropped.
    internal static Bitmap Monochrome(Bitmap icon, Color ink)
    {
        var result = new Bitmap(icon.Width, icon.Height, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
        for (var y = 0; y < icon.Height; y++)
            for (var x = 0; x < icon.Width; x++)
            {
                var c = icon.GetPixel(x, y);
                var light = (0.2126 * c.R + 0.7152 * c.G + 0.0722 * c.B) / 255;
                var keep = Math.Clamp((0.75 - light) / 0.25, 0, 1);
                var alpha = (int)Math.Round(c.A * keep);
                result.SetPixel(x, y, alpha == 0 ? Color.Transparent : Color.FromArgb(alpha, ink));
            }
        return result;
    }

    public static Bitmap? Get(PillService service, int size)
    {
        if (Icons.TryGetValue((service, size), out var known) && known is not null) return known;
        if (service == PillService.SilkCompute) return Icons[(service, size)] = RenderSilkComputeLogo(size);
        if (Missed.TryGetValue(service, out var at) && DateTime.UtcNow - at < TimeSpan.FromMinutes(1)) return null;
        Bitmap? bitmap = null;
        if (Find(service) is { } path)
            try
            {
                using var icon = Icon.ExtractIcon(path, 0, Math.Clamp(size, 16, 256));
                bitmap = icon?.ToBitmap();
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or System.ComponentModel.Win32Exception)
            {
            }
        if (bitmap is null) Missed[service] = DateTime.UtcNow; else Missed.Remove(service);
        return Icons[(service, size)] = bitmap;
    }

    // Official Silk Compute SVG mark (viewBox="0 0 1038 1038", translate(0, 178.5)), rendered in #E46925 with
    // FillMode.Alternate so the inner square figure cuts cleanly out of the outer contour.
    internal static Bitmap RenderSilkComputeLogo(int size)
    {
        var dim = Math.Max(1, size);
        var bitmap = new Bitmap(dim, dim, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
        using var graphics = Graphics.FromImage(bitmap);
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
        graphics.Clear(Color.Transparent);

        var scale = dim / 1038f;
        const float offsetY = 178.5f;
        using var path = new GraphicsPath(FillMode.Alternate);
        float cx = 0f, cy = 0f;
        void Move(float x, float y) { path.StartFigure(); cx = x; cy = y; }
        void Line(float x, float y)
        {
            path.AddLine(cx * scale, (cy + offsetY) * scale, x * scale, (y + offsetY) * scale);
            cx = x;
            cy = y;
        }
        void Cubic(float x1, float y1, float x2, float y2, float x3, float y3)
        {
            path.AddBezier(
                cx * scale, (cy + offsetY) * scale,
                x1 * scale, (y1 + offsetY) * scale,
                x2 * scale, (y2 + offsetY) * scale,
                x3 * scale, (y3 + offsetY) * scale);
            cx = x3;
            cy = y3;
        }

        Move(0f, 273.63f);
        Cubic(0f, 269.39f, 1.69f, 265.31f, 4.69f, 262.31f);
        Line(35.31f, 231.69f);
        Cubic(38.31f, 228.69f, 42.39f, 227f, 46.63f, 227f);
        Line(191f, 227f);
        Cubic(210.88f, 227f, 227f, 210.88f, 227f, 191f);
        Line(227f, 46.63f);
        Cubic(227f, 42.39f, 228.69f, 38.31f, 231.69f, 35.31f);
        Line(262.31f, 4.69f);
        Cubic(265.31f, 1.69f, 269.39f, 0f, 273.63f, 0f);
        Line(407.37f, 0f);
        Cubic(411.61f, 0f, 415.69f, 1.69f, 418.69f, 4.69f);
        Line(449.31f, 35.31f);
        Cubic(452.31f, 38.31f, 454f, 42.39f, 454f, 46.63f);
        Line(454f, 191f);
        Cubic(454f, 210.88f, 470.12f, 227f, 490f, 227f);
        Line(634.37f, 227f);
        Cubic(638.61f, 227f, 642.69f, 228.69f, 645.69f, 231.69f);
        Line(676.31f, 262.31f);
        Cubic(679.31f, 265.31f, 681f, 269.39f, 681f, 273.63f);
        Line(681f, 418f);
        Cubic(681f, 437.88f, 697.12f, 454f, 717f, 454f);
        Line(718f, 454f);
        Cubic(737.88f, 454f, 754f, 437.88f, 754f, 418f);
        Line(754f, 46.63f);
        Cubic(754f, 42.39f, 755.69f, 38.31f, 758.69f, 35.31f);
        Line(789.31f, 4.69f);
        Cubic(792.31f, 1.69f, 796.39f, 0f, 800.63f, 0f);
        Line(991.37f, 0f);
        Cubic(995.61f, 0f, 999.69f, 1.69f, 1002.69f, 4.69f);
        Line(1033.31f, 35.31f);
        Cubic(1036.31f, 38.31f, 1038f, 42.39f, 1038f, 46.63f);
        Line(1038f, 107.37f);
        Cubic(1038f, 111.61f, 1036.31f, 115.69f, 1033.31f, 118.69f);
        Line(1002.69f, 149.31f);
        Cubic(999.69f, 152.31f, 995.61f, 154f, 991.37f, 154f);
        Line(944f, 154f);
        Cubic(924.12f, 154f, 908f, 170.12f, 908f, 190f);
        Line(908f, 567.5f);
        Cubic(908f, 630.19f, 857.19f, 681f, 794.5f, 681f);
        Line(46.63f, 681f);
        Cubic(42.39f, 681f, 38.31f, 679.31f, 35.31f, 676.31f);
        Line(4.69f, 645.69f);
        Cubic(1.69f, 642.69f, 0f, 638.61f, 0f, 634.37f);
        path.CloseFigure();

        Move(252f, 288f);
        Cubic(252f, 268.12f, 268.12f, 252f, 288f, 252f);
        Line(393f, 252f);
        Cubic(412.88f, 252f, 429f, 268.12f, 429f, 288f);
        Line(429f, 393f);
        Cubic(429f, 412.88f, 412.88f, 429f, 393f, 429f);
        Line(288f, 429f);
        Cubic(268.12f, 429f, 252f, 412.88f, 252f, 393f);
        path.CloseFigure();

        using var brush = new SolidBrush(Color.FromArgb(255, 228, 105, 37));
        graphics.FillPath(brush, path);
        return bitmap;
    }

    internal static string? Find(PillService service)
    {
        var programs = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs");
        return service switch
        {
            PillService.Antigravity => Existing(Path.Combine(programs, "Antigravity", "Antigravity.exe")),
            PillService.OpenCode => Existing(Path.Combine(programs, "ai.opencode.desktop", "OpenCode.exe")),
            PillService.Claude => Package("Claude_", Path.Combine("app", "claude.exe")),
            PillService.Codex => Package("OpenAI.Codex_", Path.Combine("app", "ChatGPT.exe")),
            _ => null
        };
    }

    private static string? Existing(string path) => File.Exists(path) ? path : null;

    // The newest installed version of a Store package whose file is there.
    private static string? Package(string prefix, string file)
    {
        try
        {
            using var packages = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(
                @"Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\Repository\Packages");
            if (packages is null) return null;
            return packages.GetSubKeyNames().Where(name => name.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
                .Select(name =>
                {
                    using var key = packages.OpenSubKey(name);
                    return key?.GetValue("PackageRootFolder") is string root ? Path.Combine(root, file) : null;
                })
                .OfType<string>().Where(File.Exists)
                .OrderByDescending(File.GetLastWriteTimeUtc).FirstOrDefault();
        }
        catch (Exception e) when (e is System.Security.SecurityException or IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }
}
