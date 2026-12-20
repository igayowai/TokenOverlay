// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

using System.Runtime.InteropServices;
using System.Text;

namespace TokenOverlay;

internal sealed partial class OverlayContext
{
    private PaseoSource? _paseo;
    // Paseo's agents keep their own sessions: Antigravity's in the agy CLI's store, Codex's under any app name (and in
    // archived_sessions once the agent is closed); OpenCode's and Claude's where the desktop apps' are.
    private readonly AntigravitySource _paseoAntigravity = new(PaseoSource.DefaultAntigravityHome);
    private readonly OpenCodeSource _paseoOpenCode = new();
    private TokenLogMonitor? _paseoCodex, _paseoCodexArchived;

    // The Codex desktop chat's numbers from its log: the turn, its history and cache, the ring and the compaction hint.
    private TokenSnapshot CodexDetails(TokenSnapshot snapshot)
    {
        var turnReader = TurnReaderFor(snapshot.LogPath);
        var turn = turnReader.Read(snapshot.LogPath);
        CodexCacheLog.Append(turnReader.TakeRequests());
        if (turn is { Seconds: not null })
            turn = turn.With(_telemetry.CodexTurn(turn.TurnId, turnReader.DisplayedResponses));
        var history = new TurnHistory(turnReader.Recent(TurnHistory.Size)
            .Select(recent => recent.Turn.Seconds is null
                ? recent.Turn
                : recent.Turn.With(_telemetry.CodexTurn(recent.Turn.TurnId, recent.Responses))).ToArray());
        snapshot = snapshot with { Turn = turn, ThreadTitle = _titles.Read(snapshot.ThreadId), History = history,
            HistoryFooter = CacheStatus.JoinLines(CacheStatus.Line(turnReader.Cache, DateTimeOffset.UtcNow), _codexWeekly.Footer),
            CacheNote = CacheStatus.CapsuleNote(turnReader.Cache, DateTimeOffset.UtcNow),
            CacheAlert = CacheStatus.CapsuleAlert(turnReader.Cache, DateTimeOffset.UtcNow),
            CacheBar = CacheStatus.CapsuleBar(turnReader.Cache, DateTimeOffset.UtcNow),
            ContextFill = ContextUsage.CodexFill(snapshot), RingNote = ContextUsage.Note(turn?.Model, snapshot.ContextWindowTokens) };
        var now = DateTimeOffset.UtcNow;
        return CodexCompactHint.Apply(snapshot, turnReader.LiveSubAgents(now), now);
    }

    private void StartPaseo(string sessionRoot)
    {
        _paseo = new PaseoSource(codexSessions: sessionRoot);
    }

    private (TokenSnapshot? Snapshot, long Version, string? ThreadId, ActiveThreadRouteStatus RouteStatus, string? VisibleTitle,
        HostApp App, IReadOnlyList<ClaudePane> Panes) PollPaseo(CodexWindowTarget foreground)
    {
        var paseo = _paseo!;
        var window = PaseoWindowText(foreground.HostWindow.Handle);
        var (front, _, children, sessionVersion, routeVersion) = paseo.Poll(window,
            agent => agent.NativeId is { } id ? _paseoOpenCode.SpentTokens(id) : null);
        TokenSnapshot? shown = null;
        string? error = null;
        if (front?.Provider == "claude") _weekly.NotePresence(DateTimeOffset.UtcNow);
        if (front is null) error = "Paseo 에이전트 없음";
        else if (front.NativeId is not { Length: > 0 } native) error = "Paseo 에이전트의 세션 확인 대기";
        else
        {
            var title = front.Title.Length > 0 ? front.Title : null;
            switch (front.Provider)
            {
                case "antigravity":
                    (_, shown, error) = _paseoAntigravity.ReadById(native, title, front.Running);
                    break;
                case "opencode":
                    (_, shown, error) = _paseoOpenCode.ReadById(native, title);
                    break;
                case "claude":
                    shown = _claude.ReadById(native, title);
                    if (shown is null) error = "Claude 세션 로그를 찾을 수 없음";
                    break;
                case "codex":
                    shown = PaseoCodex(native);
                    if (shown is null) error = "Codex 세션 로그를 찾을 수 없음";
                    else if (title is not null) shown = shown with { ThreadTitle = title };
                    break;
                default:
                    error = $"Paseo의 {front.Provider} 에이전트는 숫자를 읽지 못함";
                    break;
            }
        }
        // Paseo's own mark and app: the provider's app may not have been seen this run (no icon), and its own controls
        // (Claude's ping and compaction, its session list) belong to its desktop app's chats.
        if (shown is not null) shown = shown with { App = HostApp.Paseo, Children = children };
        var route = PaseoAgents.Route(shown, routeVersion, error);
        return (shown, sessionVersion, route.ThreadId, route, paseo.VisibleTitle, HostApp.Paseo, Array.Empty<ClaudePane>());
    }

    // A Codex thread Paseo runs: its live log, else (the agent closed) the archived one.
    private TokenSnapshot? PaseoCodex(string threadId)
    {
        var roots = _paseo!.CodexRoots().ToArray();
        _paseoCodex ??= new TokenLogMonitor(roots[0]) { AnyApp = true };
        _paseoCodexArchived ??= new TokenLogMonitor(roots[1]) { AnyApp = true };
        _paseoCodex.PreferredThreadId = threadId;
        var snapshot = _paseoCodex.Poll();
        if (snapshot is null)
        {
            _paseoCodexArchived.PreferredThreadId = threadId;
            snapshot = _paseoCodexArchived.Poll();
        }
        return snapshot is null ? null : CodexDetails(snapshot);
    }

    private static string? PaseoWindowText(IntPtr handle)
    {
        var text = new StringBuilder(1024);
        return PaseoGetWindowText(handle, text, text.Capacity) > 0 ? text.ToString() : null;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "GetWindowTextW")]
    private static extern int PaseoGetWindowText(IntPtr windowHandle, StringBuilder text, int maximumCount);
}
