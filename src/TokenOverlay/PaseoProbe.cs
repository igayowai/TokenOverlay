// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

using System.Diagnostics;

namespace TokenOverlay;

// For --paseo-probe: what the capsule would read on this PC now, without a window of its own. Ids cut short, providers,
// models, statuses and numbers only; no title is written (the window's only as its length and whether an agent matched).
internal static class PaseoProbe
{
    // With a folder: the capsule as it would show, light and dark at 144 dpi (Paseo's own mark, its sub-agents' block).
    public static object Run(string? pictures = null)
    {
        if (Process.GetProcessesByName("Paseo").Select(p => { try { return p.MainModule?.FileName; } catch { return null; } })
                .FirstOrDefault(p => p is not null) is { } exe)
            AppIconCache.Remember(HostApp.Paseo, exe);
        var source = new PaseoSource();
        var agents = source.Agents();
        var window = Process.GetProcessesByName("Paseo").Select(p => p.MainWindowTitle).FirstOrDefault(t => !string.IsNullOrEmpty(t));
        var openCode = new OpenCodeSource();
        var clock = Stopwatch.StartNew();
        var poll = source.Poll(window, a => a.NativeId is { } id ? openCode.SpentTokens(id) : null);
        var pollMs = clock.ElapsedMilliseconds;
        (TokenSnapshot? Shown, string? Error) Read(PaseoAgent agent, string native)
        {
            TokenSnapshot? shown = null;
            string? error = null;
            switch (agent.Provider)
            {
                case "antigravity": (_, shown, error) = new AntigravitySource(source.AntigravityHome).ReadById(native, null, agent.Running); break;
                case "opencode": (_, shown, error) = openCode.ReadById(native, null); break;
                case "claude": shown = new ClaudeDesktopSource().ReadById(native, null); break;
                case "codex":
                    foreach (var root in source.CodexRoots())
                    {
                        using var monitor = new TokenLogMonitor(root) { AnyApp = true, PreferredThreadId = native };
                        if ((shown = monitor.Poll()) is not null) break;
                    }
                    // The turn and ring as the overlay adds them (CodexDetails), without the telemetry part.
                    if (shown is not null)
                    {
                        var reader = new TurnStatisticsReader();
                        var turn = reader.Read(shown.LogPath);
                        for (var reads = 1; !reader.CaughtUp && reads < 100_000; reads++) turn = reader.Read(shown.LogPath);
                        shown = shown with { Turn = turn, ContextFill = ContextUsage.CodexFill(shown) };
                    }
                    break;
            }
            return (shown, error);
        }
        // Every agent that moved in the last three hours, read the way the capsule would read it when in front.
        var since = DateTimeOffset.UtcNow.AddHours(-3);
        var recent = agents.Where(a => a.Activity >= since && a.NativeId is not null).OrderByDescending(a => a.Activity).Select(a =>
        {
            var (shown, error) = Read(a, a.NativeId!);
            return new
            {
                id = a.Id[..Math.Min(8, a.Id.Length)], a.Provider, a.Status, parent = a.ParentId?[..Math.Min(8, a.ParentId.Length)],
                read = shown is not null, error, sameThread = shown?.ThreadId is { } t ? string.Equals(t, a.NativeId, StringComparison.OrdinalIgnoreCase) : (bool?)null,
                turnOutput = shown?.Turn?.Output, turnSeconds = shown?.Turn?.Seconds, tps = shown?.Turn?.TokensPerSecond,
                turnModel = shown?.Turn?.Model, contextFill = shown?.ContextFill, ringNote = shown?.RingNote?.Replace('\n', ' '),
                total = shown?.TotalTokens, children = PaseoAgents.Descendants(agents, a.Id).Count
            };
        }).ToArray();
        object? front = null;
        if (poll.Front is { NativeId: { } native } f)
        {
            clock.Restart();
            var (shown, error) = Read(f, native);
            if (pictures is not null && shown is not null)
                Draw(shown with { App = HostApp.Paseo, Children = poll.Children }, pictures);
            front = new
            {
                id = f.Id[..Math.Min(8, f.Id.Length)], f.Provider, f.Model, f.Status, matchedByTitle = poll.Matched,
                read = shown is not null, error, readMs = clock.ElapsedMilliseconds,
                turnOutput = shown?.Turn?.Output, turnSeconds = shown?.Turn?.Seconds, tps = shown?.Turn?.TokensPerSecond,
                turnModel = shown?.Turn?.Model, contextFill = shown?.ContextFill, ringNote = shown?.RingNote, total = shown?.TotalTokens
            };
        }
        return new
        {
            agents = agents.OrderByDescending(a => a.Activity).Select(a => new
            {
                id = a.Id[..Math.Min(8, a.Id.Length)], a.Provider, model = PaseoAgents.ModelName(a), a.Status,
                child = a.ParentId is not null, nativeId = a.NativeId is not null, at = a.Activity.ToLocalTime().ToString("MM-dd HH:mm:ss"),
                detached = a.Detached, creator = source.Creator(a) is { } c ? c[..Math.Min(8, c.Length)] : null
            }).ToArray(),
            windowTitleLength = window?.Length, pollMs, front,
            children = poll.Children,
            recent
        };
    }

    private static void Draw(TokenSnapshot snapshot, string folder)
    {
        Directory.CreateDirectory(folder);
        var shown = TurnPresentation.Create(snapshot);
        var host = new CodexWindowInfo(new IntPtr(1), new IntRect(0, 0, 4000, 1200), new IntRect(0, 0, 4000, 1200), null,
            new IntRect(0, 0, 4000, 1200), 144, new WindowChromeMetrics(36, 24, 4, 4, 4));
        foreach (var kind in new[] { OverlayThemeKind.Dark, OverlayThemeKind.Light })
        {
            using var form = new TokenStripForm();
            _ = form.Handle;
            form.SetPresentation(shown);
            form.ApplyTheme(OverlayThemePalette.For(kind));
            form.ApplyLayout(OverlayLayoutCalculator.Calculate(new(host, AnchorMode.InsideTopRight, false, 0, shown.ShowContextProgress, Presentation: shown)));
            using var bitmap = new Bitmap(form.Width, form.Height);
            form.DrawToBitmap(bitmap, new Rectangle(0, 0, form.Width, form.Height));
            using (var g = Graphics.FromImage(bitmap))
                for (var py = 0; py < bitmap.Height; py++)
                    for (var px = 0; px < bitmap.Width; px++)
                        if (form.Region is { } cut && !cut.IsVisible(px, py, g)) bitmap.SetPixel(px, py, Color.Transparent);
            bitmap.Save(Path.Combine(folder, $"paseo-{(kind == OverlayThemeKind.Light ? "light" : "dark")}.png"));
        }
    }
}
