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
    internal static readonly string[] Providers = ["codex", "antigravity", "opencode"];

    private readonly PaseoSource _source;
    private readonly AntigravityCompactor _agy = new(PaseoSource.DefaultAntigravityHome);
    private readonly OpenCodeSource _openCode = new();
    private readonly string _cli;
    private System.Threading.Timer? _timer;
    private int _busy;
    // Per agent, its last activity when a compaction was sent: one try per quiet spell, a failed one is not repeated.
    private readonly Dictionary<string, DateTimeOffset> _sent = new(StringComparer.Ordinal);

    public PaseoCompactor(string codexSessions, string? cli = null)
    {
        _source = new PaseoSource(codexSessions: codexSessions);
        _cli = cli ?? DefaultCli;
    }

    // The CLI Paseo's desktop app ships.
    internal static string DefaultCli => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
        "Paseo", "resources", "bin", "paseo.cmd");

    // The tray menu's switch (settings, on by default); off, the scan reads and sends nothing.
    public bool Enabled { get; set; } = true;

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

    public void Scan()
    {
        if (!Enabled || !File.Exists(_cli) || Interlocked.Exchange(ref _busy, 1) != 0) return;
        try
        {
            var now = DateTimeOffset.UtcNow;
            var agents = _source.Agents();
            foreach (var agent in agents)
            {
                if (!Waiting(agent, agents, now)) continue;
                if (_sent.TryGetValue(agent.Id, out var at) && at == agent.Activity) continue;
                var (context, compacted) = Read(agent);
                if (!Due(agent, agents, context, compacted, now)) continue;
                _sent[agent.Id] = agent.Activity;
                var result = Send(agent.Id);
                DiagnosticLog.Info("paseo-compact",
                    $"{Short(agent.Id)} {agent.Provider} context {context} quiet {(now - agent.Activity).TotalMinutes:0.0} min → {result}");
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or DllNotFoundException or EntryPointNotFoundException)
        {
            DiagnosticLog.Info("paseo-compact", "scan skipped: " + e.GetType().Name);
        }
        finally { Volatile.Write(ref _busy, 0); }
    }

    // For --paseo-compact-probe: each waiting agent's reading and verdict, nothing sent.
    internal object Inspect()
    {
        var now = DateTimeOffset.UtcNow;
        var agents = _source.Agents();
        return agents.Where(a => Providers.Contains(a.Provider) && now - a.Activity < AntigravityCompactor.Late + AntigravityCompactor.Quiet)
            .Select(a =>
            {
                var (context, compacted) = Read(a);
                return new
                {
                    Id = Short(a.Id), a.Provider, a.Status, Context = context, Compacted = compacted,
                    QuietMinutes = Math.Round((now - a.Activity).TotalMinutes, 1), Waiting = Waiting(a, agents, now),
                    Due = Due(a, agents, context, compacted, now), Cli = File.Exists(_cli)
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
    private string Send(string agentId)
    {
        try
        {
            var start = new ProcessStartInfo(_cli) { UseShellExecute = false, CreateNoWindow = true,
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
