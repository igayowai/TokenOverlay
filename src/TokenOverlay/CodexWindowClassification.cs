// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

namespace TokenOverlay;

internal sealed record WindowCandidateFacts(
    IntPtr Handle,
    uint ProcessId,
    bool IsCodexProcess,
    bool IsVisible,
    bool IsMinimized,
    IntPtr OwnerHandle,
    long ExtendedStyle,
    IntRect Bounds,
    string ClassName)
{
    public HostApp App { get; init; } = HostApp.Codex;
}

internal sealed record CodexWindowCandidateSelection(WindowCandidateFacts Host);

internal static class CodexWindowClassifier
{
    internal const long WsExToolWindow = 0x00000080L;
    internal const long WsExLayered = 0x00080000L;
    internal const long WsExTransparent = 0x00000020L;
    internal const long WsExNoActivate = 0x08000000L;
    private const string ChromiumTopLevelClass = "Chrome_WidgetWin_1";

    public static CodexWindowCandidateSelection? Select(
        IReadOnlyList<WindowCandidateFacts> candidates,
        IntPtr foregroundHandle)
    {
        ArgumentNullException.ThrowIfNull(candidates);
        var foreground = candidates.FirstOrDefault(item => item.Handle == foregroundHandle);
        if (foreground is null || !foreground.IsCodexProcess || !foreground.IsVisible)
        {
            return null;
        }

        var sameProcess = candidates
            .Where(item => item.ProcessId == foreground.ProcessId && item.IsCodexProcess)
            .ToArray();
        var host = sameProcess
            .Where(IsHost)
            .OrderByDescending(Area)
            .ThenBy(item => item.Handle.ToInt64())
            .FirstOrDefault();
        // Claude can pop a session out into its own full window; that window is a host in its own right.
        if (foreground.App == HostApp.Claude && IsHost(foreground))
        {
            return new CodexWindowCandidateSelection(foreground);
        }

        if (host is null || host.Handle != foregroundHandle)
        {
            return null;
        }

        return new CodexWindowCandidateSelection(host);
    }

    private static bool IsHost(WindowCandidateFacts item) =>
        item.IsVisible &&
        !item.IsMinimized &&
        item.OwnerHandle == IntPtr.Zero &&
        item.ClassName.Equals(ChromiumTopLevelClass, StringComparison.Ordinal) &&
        item.Bounds.Width >= 500 &&
        item.Bounds.Height >= 400 &&
        // Claude desktop's main frame is itself layered; Codex uses that style only for its pet window.
        (item.ExtendedStyle & (item.App == HostApp.Claude
            // ...and it adds a full-screen click-through layer while it drives the screen.
            ? WsExToolWindow | WsExTransparent | WsExNoActivate
            : WsExToolWindow | WsExLayered)) == 0;

    private static long Area(WindowCandidateFacts item) =>
        (long)item.Bounds.Width * item.Bounds.Height;
}

internal sealed class WindowClassificationProbeRequest
{
    public IReadOnlyList<WindowClassificationProbeCaseRequest> Cases { get; init; } = [];
}

internal sealed class WindowClassificationProbeCaseRequest
{
    public string Name { get; init; } = string.Empty;
    public long ForegroundHandle { get; init; }
    public IReadOnlyList<WindowCandidateFactsProbe> Candidates { get; init; } = [];
}

internal sealed class WindowCandidateFactsProbe
{
    public long Handle { get; init; }
    public uint ProcessId { get; init; }
    public bool IsCodexProcess { get; init; }
    public bool IsVisible { get; init; }
    public bool IsMinimized { get; init; }
    public long OwnerHandle { get; init; }
    public long ExtendedStyle { get; init; }
    public IntRect Bounds { get; init; }
    public string ClassName { get; init; } = string.Empty;

    public WindowCandidateFacts ToModel() => new(
        new IntPtr(Handle),
        ProcessId,
        IsCodexProcess,
        IsVisible,
        IsMinimized,
        new IntPtr(OwnerHandle),
        ExtendedStyle,
        Bounds,
        ClassName);
}

internal sealed record WindowClassificationProbeCaseResult(
    string Name,
    long? HostHandle);

internal sealed record WindowClassificationProbeResult(
    IReadOnlyList<WindowClassificationProbeCaseResult> Cases);

internal static class WindowClassificationProbe
{
    public static WindowClassificationProbeResult Execute(WindowClassificationProbeRequest request)
    {
        ArgumentNullException.ThrowIfNull(request);

        var cases = request.Cases.Select(item =>
        {
            var selection = CodexWindowClassifier.Select(
                item.Candidates.Select(candidate => candidate.ToModel()).ToArray(),
                new IntPtr(item.ForegroundHandle));
            return new WindowClassificationProbeCaseResult(
                item.Name,
                selection?.Host.Handle.ToInt64());
        }).ToArray();

        return new WindowClassificationProbeResult(cases);
    }
}
