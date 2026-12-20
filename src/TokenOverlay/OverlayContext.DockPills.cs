// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

namespace TokenOverlay;

// The limit pills over the PowerToys dock (DockPills.cs): refreshed from the overlay's own weekly readers and, on a worker,
// Antigravity's limits (local server or `agy usage --json` CLI fallback: every minute while active, every 5 minutes when idle,
// and immediately on resuming activity). Redrawn only when a number, the dpi or the theme changes.
internal sealed partial class OverlayContext
{
    private static readonly TimeSpan AntigravityQuotaEvery = TimeSpan.FromSeconds(60);
    private static readonly TimeSpan AntigravityIdleEvery = TimeSpan.FromMinutes(5);
    private static readonly TimeSpan AntigravityActivityCheckEvery = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan DockSearchEvery = TimeSpan.FromSeconds(3);
    private DockPillsForm? _dockPills;
    private OverlayThemePalette _dockPalette = OverlayThemePalette.For(OverlayThemeKind.Dark);
    private volatile Tuple<LimitWindow?, LimitWindow?>? _antigravityQuota;
    private DateTime _antigravityQuotaAt = DateTime.MinValue;
    private int _antigravityQuotaBusy;
    private bool _antigravityActive;
    private bool _antigravityWasActive;
    private DateTime _antigravityActivityAt = DateTime.MinValue;
    private PowerToysDock.Found? _dock;
    private DateTime _dockSearchedAt = DateTime.MinValue;
    private string? _dockPillsDrawn;

    private void UpdateDockPills()
    {
        if (!_settings.DockPillsEnabled)
        {
            _dockPills?.HideNow();
            _dockPillsDrawn = null;
            return;
        }
        var now = DateTime.UtcNow;
        if (now - _antigravityActivityAt >= AntigravityActivityCheckEvery)
        {
            _antigravityActivityAt = now;
            _antigravityActive = AntigravityQuota.HubExists() || AntigravityQuota.WorkedRecently();
            if (_antigravityActive && !_antigravityWasActive) _antigravityQuotaAt = DateTime.MinValue;
            _antigravityWasActive = _antigravityActive;
        }
        var interval = _antigravityActive ? AntigravityQuotaEvery : AntigravityIdleEvery;
        if (now - _antigravityQuotaAt >= interval && Interlocked.CompareExchange(ref _antigravityQuotaBusy, 1, 0) == 0)
        {
            _antigravityQuotaAt = now;
            Task.Run(() =>
            {
                try
                {
                    // Antigravity closed: keep the last reading (a passed reset still shows as full again).
                    if (AntigravityQuota.Read() is { } read) _antigravityQuota = Tuple.Create(read.FiveHours, read.Week);
                }
                catch (Exception e) { DiagnosticLog.Info("dock-pills", "antigravity limits not read: " + e.GetType().Name); }
                finally { Volatile.Write(ref _antigravityQuotaBusy, 0); }
            });
        }

        _dock = _dock is { } known ? PowerToysDock.Refresh(known) : null;
        if (_dock is null && now - _dockSearchedAt >= DockSearchEvery)
        {
            _dockSearchedAt = now;
            _dock = PowerToysDock.Find();
        }
        if (_dock is null && _dockSearchedAt == now) DiagnosticLog.Change("dock-pills", "no dock");
        else if (_dock is { } seen) DiagnosticLog.Change("dock-pills", $"dock {seen.Bounds.Width}x{seen.Bounds.Height} at {seen.Dpi} dpi");
        if (_dock is not { } dock || PowerToysDock.FullScreenInFront(dock.Bounds))
        {
            _dockPills?.HideNow();
            _dockPillsDrawn = null;
            return;
        }

        var quota = _antigravityQuota;
        var silkBalance = _silkCompute.Balance;
        var pills = DockPillsMath.Shown(DockPillsMath.Build(quota is null ? null : (quota.Item1, quota.Item2), _codexWeekly.Current,
            _weekly.Current, _openCodeGo2.Month ?? _openCodeGo.Month ?? _openCodeGo3.Month, DateTimeOffset.UtcNow,
            silkBalance, _silkCompute.HasKey || silkBalance is not null), _settings.DockPillShown);
        // Every service switched off: nothing to draw.
        if (pills.Length == 0)
        {
            _dockPills?.HideNow();
            _dockPillsDrawn = null;
            return;
        }
        var dpi = dock.Dpi == 0 ? 96 : dock.Dpi;
        var logoSize = DockPillsMath.LogoSize(dpi);
        var drawn = DockPillsMath.Key(pills, service => DockLogos.Get(service, logoSize) is not null)
            + $"|{dpi}|{dock.Bounds}|{_dockPalette.Background.ToArgb()}";
        _dockPills ??= new DockPillsForm();
        if (drawn != _dockPillsDrawn)
        {
            var dark = _dockPalette.Background.R < 128;
            using var picture = DockPillsMath.Render(pills, dock.Dpi, _dockPalette, (service, size) => DockLogos.Get(service, size, dark));
            var margin = (int)Math.Round(12.0 * dpi / 96);
            _dockPills.Present(picture, new Point(dock.Bounds.Left + margin, dock.Bounds.Top + (dock.Bounds.Height - picture.Height) / 2), dock.Handle);
            _dockPillsDrawn = drawn;
        }
        else _dockPills.Follow(dock.Handle);
    }
}
