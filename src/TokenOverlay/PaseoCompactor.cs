// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

using System.Diagnostics;

namespace TokenOverlay;

// Paseo's agents compacted by the rule Antigravity's chats are (user, 2026-12-05: "파세오에도 /compact 지원하는데 이거
// 오버레이에 구현 돼있나?", then picked "한 번 시험 후 자동"). Paseo turns a "/compact" prompt into the provider's own
// compaction, with no answer turn: Codex thread/compact/start, OpenCode session.compact, and agy's built-in compact command
// over ACP (read in Paseo's code 2026-12-05). Tried 2026-12-05 16:47 on an idle, finished Codex sub-agent: `paseo send <id>
// --behavior queue --prompt /compact` came back in 0.3 s and a compacted item was in its rollout 8 s later, no answer.
// An agent is due when it is idle with nothing it started still running, its context is at least 300k, it was not just
// compacted, and it has been quiet 10 to 20 minutes (later, the cache is likely cold; not worth it). Sent with
// --behavior queue so it never cuts a turn short, through Paseo's own CLI so it works for agents not on screen too.
// Claude agents are left out: not tried, and Claude's compaction is the Claude mod's.
internal sealed class PaseoCompactor : IDisposable
{
    private static readonly TimeSpan Every = TimeSpan.FromMinutes(1);
    private static readonly TimeSpan SendLimit = TimeSpan.FromSeconds(60);
    internal static readonly TimeSpan HistoryRetention = TimeSpan.FromHours(24);
    internal const int HistoryMaxEntries = 500;
    internal static readonly string[] Providers = ["codex", "antigravity", "opencode"];

    private readonly PaseoSource _source;
    private readonly AntigravityCompactor _agy;
    private readonly OpenCodeSource _openCode;
    private readonly string? _explicitCli;
    private string? _resolvedCli;
    private readonly Func<string, string>? _customSend;
    private System.Threading.Timer? _timer;
    private int _busy;
    private volatile bool _enabled = true;
    // Per agent, its last activity when a compaction was sent: one try per quiet spell, a failed one is not repeated.
    internal readonly Dictionary<string, (DateTimeOffset Activity, DateTimeOffset At)> _sent = new(StringComparer.Ordinal);

    public PaseoCompactor(string codexSessions, string? cli = null)
        : this(new PaseoSource(codexSessions: codexSessions), new AntigravityCompactor(PaseoSource.DefaultAntigravityHome), new OpenCodeSource(), cli, null)
    {
    }

    internal PaseoCompactor(PaseoSource source, AntigravityCompactor agy, OpenCodeSource openCode, string? cli, Func<string, string>? send)
    {
        _source = source;
        _agy = agy;
        _openCode = openCode;
        _explicitCli = cli;
        _resolvedCli = cli;
        _customSend = send;
    }

    // The CLI Paseo's desktop app ships.
    internal static string DefaultCli => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
        "Paseo", "resources", "bin", "paseo.cmd");

    // Running Paseo app first, then standard desktop installs, standalone CLI bins, and PATH.
    internal static string? FindCli(string? pathEnv = null, string? programFiles = null, string? localAppData = null,
        string? userProfile = null, string? appData = null, bool includeRunning = true)
    {
        if (includeRunning)
        {
            try
            {
                foreach (var process in Process.GetProcessesByName("Paseo"))
                {
                    using (process)
                    {
                        try
                        {
                            if (process.MainModule?.FileName is { } exe
                                && Path.GetDirectoryName(exe) is { } dir
                                && Path.Combine(dir, "resources", "bin", "paseo.cmd") is var runningCli
                                && File.Exists(runningCli))
                                return runningCli;
                        }
                        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException or NotSupportedException) { }
                    }
                }
            }
            catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { }
        }

        programFiles ??= Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        localAppData ??= Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        userProfile ??= Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        appData ??= Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        pathEnv ??= Environment.GetEnvironmentVariable("PATH");

        static string? FirstExisting(string dir, params string[] names)
        {
            if (string.IsNullOrWhiteSpace(dir)) return null;
            foreach (var name in names)
            {
                var candidate = Path.Combine(dir, name);
                if (File.Exists(candidate)) return candidate;
            }
            return null;
        }

        if (!string.IsNullOrWhiteSpace(programFiles)
            && FirstExisting(Path.Combine(programFiles, "Paseo", "resources", "bin"), "paseo.cmd") is { } pfCli)
            return pfCli;
        if (!string.IsNullOrWhiteSpace(localAppData)
            && FirstExisting(Path.Combine(localAppData, "Programs", "Paseo", "resources", "bin"), "paseo.cmd") is { } localProgramCli)
            return localProgramCli;
        if (!string.IsNullOrWhiteSpace(userProfile)
            && FirstExisting(Path.Combine(userProfile, ".local", "bin"), "paseo.exe", "paseo.cmd") is { } localBin)
            return localBin;
        if (!string.IsNullOrWhiteSpace(appData)
            && FirstExisting(Path.Combine(appData, "npm"), "paseo.cmd") is { } npmBin)
            return npmBin;

        if (!string.IsNullOrWhiteSpace(pathEnv))
        {
            foreach (var entry in pathEnv.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
            {
                var dir = entry.Trim().Trim('"').Trim();
                if (FirstExisting(dir, "paseo.exe", "paseo.cmd", "paseo.bat") is { } onPath)
                    return onPath;
            }
        }
        return null;
    }

    private string? ResolveCli()
    {
        if (_explicitCli is not null) return File.Exists(_explicitCli) ? _explicitCli : null;
        var cached = Volatile.Read(ref _resolvedCli);
        if (cached is not null && File.Exists(cached)) return cached;
        var found = FindCli();
        Volatile.Write(ref _resolvedCli, found);
        return found;
    }

    // The tray menu's switch (settings, on by default); off, the scan reads and sends nothing.
    public bool Enabled { get => _enabled; set => _enabled = value; }

    public void Start() => _timer ??= new System.Threading.Timer(_ => Scan(), null, TimeSpan.FromSeconds(50), Every);

    public void Dispose() => _timer?.Dispose();

    // Due by the agent's record alone: a provider whose /compact Paseo hands on, idle, with a session, nothing it started
    // still running, and quiet 10 to 20 minutes.
    internal static bool Waiting(PaseoAgent agent, IReadOnlyList<PaseoAgent> agents, DateTimeOffset now)
    {
        if (!Providers.Contains(agent.Provider) || agent.Status != "idle" || agent.NativeId is not { Length: > 0 }) return false;
        var quiet = now - agent.Activity;
        if (quiet < AntigravityCompactor.Quiet || quiet >= AntigravityCompactor.Late) return false;
        return !PaseoAgents.Descendants(agents, agent.Id).Any(a => a.Running);
    }

    // Due once its chat is read too: at least 300k and not just compacted.
    internal static bool Due(PaseoAgent agent, IReadOnlyList<PaseoAgent> agents, long? context, bool compacted, DateTimeOffset now) =>
        Waiting(agent, agents, now) && !compacted && context >= AntigravityCompactor.At;

    internal static string[] Arguments(string agentId) =>
        ["send", agentId, "--behavior", "queue", "--no-wait", "--json", "--prompt", "/compact"];

    public void Scan() => Scan(DateTimeOffset.UtcNow);

    internal void Scan(DateTimeOffset now)
    {
        if (!Enabled || Interlocked.Exchange(ref _busy, 1) != 0) return;
        try
        {
            var cli = ResolveCli();
            if (cli is null) return;
            var agents = _source.Agents();
            foreach (var agent in agents)
            {
                if (!Enabled) break;
                if (!Waiting(agent, agents, now)) continue;
                if (_sent.TryGetValue(agent.Id, out var at) && at.Activity == agent.Activity) continue;
                var (context, compacted) = Read(agent);
                if (!Due(agent, agents, context, compacted, now)) continue;
                if (!Enabled) break;
                _sent[agent.Id] = (agent.Activity, now);
                var result = _customSend is not null ? _customSend(agent.Id) : Send(cli, agent.Id);
                DiagnosticLog.Info("paseo-compact",
                    $"{Short(agent.Id)} {agent.Provider} context {context} quiet {(now - agent.Activity).TotalMinutes:0.0} min → {result}");
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or DllNotFoundException or EntryPointNotFoundException)
        {
            DiagnosticLog.Info("paseo-compact", "scan skipped: " + e.GetType().Name);
        }
        finally
        {
            PruneHistory(now);
            Volatile.Write(ref _busy, 0);
        }
    }

    internal void PruneHistory(DateTimeOffset now)
    {
        foreach (var key in _sent.Where(kv => now - kv.Value.At > HistoryRetention).Select(kv => kv.Key).ToArray())
            _sent.Remove(key);
        if (_sent.Count <= HistoryMaxEntries) return;
        var excess = _sent.Count - HistoryMaxEntries;
        foreach (var key in _sent.OrderBy(kv => kv.Value.At).Take(excess).Select(kv => kv.Key).ToArray())
            _sent.Remove(key);
    }

    // For --paseo-compact-probe: each waiting agent's reading and verdict, nothing sent.
    internal object Inspect()
    {
        var now = DateTimeOffset.UtcNow;
        var agents = _source.Agents();
        var hasCli = ResolveCli() is not null;
        return agents.Where(a => Providers.Contains(a.Provider) && now - a.Activity < AntigravityCompactor.Late + AntigravityCompactor.Quiet)
            .Select(a =>
            {
                var (context, compacted) = Read(a);
                return new
                {
                    Id = Short(a.Id), a.Provider, a.Status, Context = context, Compacted = compacted,
                    QuietMinutes = Math.Round((now - a.Activity).TotalMinutes, 1), Waiting = Waiting(a, agents, now),
                    Due = Due(a, agents, context, compacted, now), Cli = hasCli
                };
            }).ToArray();
    }

    // The agent's context now, and whether its newest entry is a compaction.
    private (long? Context, bool Compacted) Read(PaseoAgent agent)
    {
        var id = agent.NativeId!;
        switch (agent.Provider)
        {
            case "codex":
                // After a compaction the newest token count's context reads 0 (seen 2026-12-05).
                return (_source.CodexLog(id) is { } path ? TokenLogMonitor.ReadLatest(path)?.ContextUsedTokens : null, false);
            case "antigravity":
                return _agy.ReadChat(id) is { } chat
                    ? (chat.Context, chat.Tail.NewestType == AntigravityCompactor.Checkpoint || !chat.Tail.Answered)
                    : (null, false);
            case "opencode":
                var compacted = _openCode.CompactedLast(id);
                return (_openCode.ReadById(id, null).Snapshot?.ContextUsedTokens, compacted != false);
            default:
                return (null, false);
        }
    }

    // Paseo's CLI, no window; returns its exit code (or the failure's kind), never its output.
    private static string Send(string cli, string agentId)
    {
        try
        {
            var start = new ProcessStartInfo(cli) { UseShellExecute = false, CreateNoWindow = true,
                RedirectStandardOutput = true, RedirectStandardError = true };
            foreach (var argument in Arguments(agentId)) start.ArgumentList.Add(argument);
            using var process = Process.Start(start);
            if (process is null) return "not started";
            var output = process.StandardOutput.ReadToEndAsync();
            var error = process.StandardError.ReadToEndAsync();
            if (!process.WaitForExit(SendLimit))
            {
                try { process.Kill(true); } catch (InvalidOperationException) { }
                return "timed out";
            }
            return "exit " + process.ExitCode;
        }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException or IOException)
        {
            return e.GetType().Name;
        }
    }

    private static string Short(string id) => id.Length > 8 ? id[..8] : id;
}
