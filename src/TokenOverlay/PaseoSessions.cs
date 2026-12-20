// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

using System.Text;
using System.Text.Json;

namespace TokenOverlay;

// Paseo (desktop app over its own daemon, ~/.paseo) spends no tokens itself: each of its agents runs a real Codex, Claude
// Code, OpenCode or Antigravity (agy CLI) session, and ~/.paseo/agents/<folder>/<agent id>.json names that session. The
// capsule shows the agent in front with its provider's own reader, and one block for the agents it started (user's pick,
// 2026-12-03: "앞 에이전트 + 하위 합계"; when the window names no agent, the one that moved last). Only ids, providers,
// models, times and statuses are read from the records; a title is only compared with the window's.
// AgentMade: another agent created it ("paseo.parent-server-id"); with no ParentId, Paseo has since detached it from its
// creator (the label of the creator's id is dropped, the server's kept), so it shows as a top agent of its own.
internal sealed record PaseoAgent(string Id, string Provider, string? Model, string? NativeId, string? ParentId, string Status,
    DateTimeOffset Activity, string Title, bool AgentMade = false)
{
    public bool Running => Status == "running";
    public bool Detached => AgentMade && ParentId is null;
}

// The block under the capsule's own lines: "하위 에이전트 4개 365만 토큰", then per model its agents and tokens. Total: the
// same for everything a top agent set going, itself, the agents it created and later detached and theirs included
// (user, 2026-12-05: on the top master, the sub-sessions' values all summed in one more block at the bottom).
internal sealed record PaseoChildren(string Line, string Models, string? First, string? Second, string? Third)
{
    public PaseoChildren? Total { get; init; }
}

internal static class PaseoAgents
{
    internal static PaseoAgent? Parse(string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            string? Text(JsonElement e, params string[] path)
            {
                foreach (var name in path)
                    if (e.ValueKind != JsonValueKind.Object || !e.TryGetProperty(name, out e)) return null;
                return e.ValueKind == JsonValueKind.String ? e.GetString() : null;
            }
            if (Text(root, "id") is not { Length: > 0 } id || Text(root, "provider") is not { Length: > 0 } provider) return null;
            var native = Text(root, "persistence", "metadata", "pluginProviderPersistence", "data", "sessionId")
                ?? Text(root, "persistence", "sessionId") ?? Text(root, "runtimeInfo", "sessionId");
            var model = Text(root, "runtimeInfo", "model") ?? Text(root, "config", "model");
            var parent = Text(root, "labels", "paseo.parent-agent-id");
            var made = Text(root, "labels", "paseo.parent-server-id") is { Length: > 0 };
            var at = Text(root, "lastActivityAt") ?? Text(root, "updatedAt") ?? Text(root, "createdAt");
            return new PaseoAgent(id, provider, model, native, string.IsNullOrWhiteSpace(parent) ? null : parent.Trim(),
                Text(root, "lastStatus") ?? "", DateTimeOffset.TryParse(at, out var when) ? when : DateTimeOffset.MinValue,
                Text(root, "title") ?? "", made);
        }
        catch (JsonException) { return null; }
    }

    // A window title showing this agent: the title itself, or the title then " - …".
    internal static bool TitleMatches(string window, string title) =>
        title.Length > 0 && (window == title || window.StartsWith(title + " - ", StringComparison.Ordinal));

    // The agent the window shows (its title; the newest of several), else the agent that moved last among those the user
    // started: a sub-agent keeps moving while its parent waits for it (seen 2026-12-03: the two closed in the same
    // second), so the last mover is mostly a sub-agent, not the chat on screen. Matched: by title.
    internal static (PaseoAgent? Agent, bool Matched) Front(IReadOnlyList<PaseoAgent> agents, string? window)
    {
        var titled = string.IsNullOrWhiteSpace(window) ? [] : agents.Where(a => TitleMatches(window, a.Title)).ToArray();
        if (titled.Length > 0) return (titled.MaxBy(a => a.Activity), true);
        var tops = agents.Where(a => a.ParentId is null).ToArray();
        return ((tops.Length > 0 ? tops : agents).MaxBy(a => a.Activity), false);
    }

    // The agents an agent started, and theirs, in any depth.
    internal static List<PaseoAgent> Descendants(IReadOnlyList<PaseoAgent> agents, string id)
    {
        var found = new List<PaseoAgent>();
        var seen = new HashSet<string>(StringComparer.Ordinal) { id };
        var queue = new Queue<string>([id]);
        while (queue.TryDequeue(out var parent))
            foreach (var child in agents.Where(a => a.ParentId == parent && seen.Add(a.Id)))
            {
                found.Add(child);
                queue.Enqueue(child.Id);
            }
        return found;
    }

    // Everything a top agent set going, in any depth: its sub-agents and theirs, and the agents it created that Paseo
    // later detached (seen 2026-12-05: a master created two leads with paseo.create_agent; both then showed as top agents
    // with their own workers), with theirs. Null creator: not known (the record of its creation not found).
    internal static List<PaseoAgent> Family(IReadOnlyList<PaseoAgent> agents, string id, Func<PaseoAgent, string?> creator)
    {
        var found = new List<PaseoAgent>();
        var seen = new HashSet<string>(StringComparer.Ordinal) { id };
        var queue = new Queue<string>([id]);
        var detached = agents.Where(a => a.Detached).ToArray();
        while (queue.TryDequeue(out var parent))
            foreach (var child in agents.Where(a => a.ParentId == parent)
                         .Concat(detached.Where(a => creator(a) == parent)).Where(a => seen.Add(a.Id)))
            {
                found.Add(child);
                queue.Enqueue(child.Id);
            }
        return found;
    }

    // The route names the chat the snapshot is for, its provider's session id: the capsule shows a snapshot only for the
    // chat its route names (OverlayContext.ShownFor). Naming the Paseo agent instead kept every Paseo capsule on
    // "채팅 … 집계 대기…" (user, 2026-12-05: "파세오에서는 왜 제대로 안되는것같냐", answer "집계 대기").
    internal static ActiveThreadRouteStatus Route(TokenSnapshot? shown, long version, string? error) =>
        new(shown?.ThreadId, shown is null ? 0 : 1, shown is not null, version, error);

    // "GPT 6.2 Sol", "Opus 5.5", "Gemini 4 Neon", "Deepseek V4.1 Flash".
    internal static string ModelName(PaseoAgent agent)
    {
        var model = agent.Model is { } m && m.LastIndexOf('/') is var slash && slash >= 0 ? m[(slash + 1)..] : agent.Model;
        var name = agent.Provider == "antigravity" ? AntigravityModels.Display(model) : ModelNames.Short(model);
        if (name is null) return agent.Provider;
        return agent.Provider == "codex" && model?.StartsWith("gpt-", StringComparison.OrdinalIgnoreCase) == true ? "GPT " + name : name;
    }

    // The block for the agents under the shown one: their count and tokens, then up to three models, most tokens first
    // (a fourth and more as "그 외 n종"). Null when there are none.
    internal static PaseoChildren? Children(IReadOnlyList<(PaseoAgent Agent, long? Tokens)> children, string head = "하위 에이전트")
    {
        if (children.Count == 0) return null;
        var known = children.Where(c => c.Tokens is not null).ToArray();
        var total = known.Sum(c => c.Tokens!.Value);
        var line = $"{head} {children.Count}개 " + (known.Length == 0 ? "— 토큰" : OverlayPresentationBuilder.FormatTokenCount(total) + " 토큰");
        var models = children.GroupBy(c => ModelName(c.Agent))
            .Select(g => (Name: g.Key, Count: g.Count(), Tokens: g.Sum(c => c.Tokens ?? 0), Known: g.Any(c => c.Tokens is not null)))
            .OrderByDescending(g => g.Tokens).ThenBy(g => g.Name, StringComparer.Ordinal).ToList();
        if (models.Count > 3)
        {
            var rest = models.Skip(2).ToArray();
            models = [.. models.Take(2), ($"그 외 {rest.Length}종", rest.Sum(r => r.Count), rest.Sum(r => r.Tokens), rest.Any(r => r.Known))];
        }
        string Row((string Name, int Count, long Tokens, bool Known) m) =>
            $"×{m.Count} " + (m.Known ? OverlayPresentationBuilder.FormatTokenCount(m.Tokens) : "—") + " 토큰";
        var rows = models.Select(Row).ToArray();
        return new PaseoChildren(line, string.Join('\n', models.Select(m => m.Name)),
            rows.ElementAtOrDefault(0), rows.ElementAtOrDefault(1), rows.ElementAtOrDefault(2));
    }
}

// Paseo agent titles and providers by agent id, for the CPU lines (off the UI thread; not thread-safe).
// Each agent record lives at $PASEO_HOME\agents\<folder>\<id>.json (or %USERPROFILE%\.paseo\agents\…)
// and is parsed again only when its file stamp changes.
internal sealed class PaseoAgentTitles
{
    internal const double RescanSeconds = 3;
    private readonly string _agentsFolder;
    private readonly Func<double> _clock;
    private readonly Dictionary<string, (long Length, DateTime At, PaseoAgent? Agent)> _records = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, string> _byId = new(StringComparer.Ordinal);
    private double? _lastScanAt;

    public PaseoAgentTitles(string? home = null, Func<double>? clock = null)
    {
        _agentsFolder = Path.Combine(home ?? DefaultHome, "agents");
        _clock = clock ?? (() => Environment.TickCount64 / 1000.0);
    }

    internal static string DefaultHome => DefaultHomeFrom(Environment.GetEnvironmentVariable("PASEO_HOME"));

    internal static string DefaultHomeFrom(string? configured) =>
        string.IsNullOrWhiteSpace(configured)
            ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".paseo")
            : configured.Trim();

    internal PaseoAgent? Read(string id)
    {
        if (string.IsNullOrEmpty(id)) return null;
        if (_byId.TryGetValue(id, out var path))
        {
            var info = new FileInfo(path);
            if (info.Exists)
            {
                if (!_records.TryGetValue(path, out var known) || known.Length != info.Length || known.At != info.LastWriteTimeUtc)
                {
                    try
                    {
                        known = (info.Length, info.LastWriteTimeUtc, PaseoAgents.Parse(File.ReadAllText(path)));
                        _records[path] = known;
                    }
                    catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
                }
                if (_records.TryGetValue(path, out var current) && current.Agent is { } agent && agent.Id == id) return agent;
            }
            else
            {
                _records.Remove(path);
                _byId.Remove(id);
            }
        }
        if (!ScanDue()) return null;
        Scan();
        return _byId.TryGetValue(id, out var found) && _records.TryGetValue(found, out var rec) ? rec.Agent : null;
    }

    internal CpuTop.PaseoAgentInfo? ReadInfo(string id)
    {
        if (Read(id) is not { } agent) return null;
        string? resolved = string.IsNullOrWhiteSpace(agent.Title) ? null : agent.Title.Trim();
        if (resolved is null)
        {
            var visited = new HashSet<string>(StringComparer.Ordinal) { agent.Id };
            var parentId = agent.ParentId;
            for (var hop = 0; hop < 8 && !string.IsNullOrWhiteSpace(parentId) && visited.Add(parentId); hop++)
            {
                if (Read(parentId) is not { } parent) break;
                if (!string.IsNullOrWhiteSpace(parent.Title))
                {
                    resolved = parent.Title.Trim();
                    break;
                }
                parentId = parent.ParentId;
            }
        }
        return new CpuTop.PaseoAgentInfo(resolved, agent.Provider);
    }

    private bool ScanDue() => _lastScanAt is not { } at || _clock() - at >= RescanSeconds;

    private void Scan()
    {
        _lastScanAt = _clock();
        if (!Directory.Exists(_agentsFolder))
        {
            _records.Clear();
            _byId.Clear();
            return;
        }
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var nextById = new Dictionary<string, string>(StringComparer.Ordinal);
        try
        {
            foreach (var file in Directory.EnumerateFiles(_agentsFolder, "*.json", SearchOption.AllDirectories))
            {
                seen.Add(file);
                try
                {
                    var info = new FileInfo(file);
                    if (!_records.TryGetValue(file, out var known) || known.Length != info.Length || known.At != info.LastWriteTimeUtc)
                    {
                        known = (info.Length, info.LastWriteTimeUtc, PaseoAgents.Parse(File.ReadAllText(file)));
                        _records[file] = known;
                    }
                    if (known.Agent is { } agent) nextById[agent.Id] = file;
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        foreach (var gone in _records.Keys.Where(k => !seen.Contains(k)).ToArray()) _records.Remove(gone);
        _byId.Clear();
        foreach (var (agentId, file) in nextById) _byId[agentId] = file;
    }
}

internal sealed class PaseoSource
{
    // Keeps Paseo's route and session versions apart from the other apps'.
    internal const long RouteVersionBase = 1L << 45;
    internal const long SessionVersionBase = -(1L << 40);
    // A running agent's tokens are counted again at most this often; a finished one's only when its record moves
    // (or after NilTokenRetry when the prior read returned null).
    private static readonly TimeSpan RunningRecount = TimeSpan.FromSeconds(5);
    internal static readonly TimeSpan NilTokenRetry = TimeSpan.FromSeconds(30);
    private static readonly HashSet<string> CreateAgentTools = new(StringComparer.Ordinal)
    {
        "paseo.create_agent",
        "paseo_create_agent",
        "mcp__paseo__create_agent"
    };

    private readonly string _agents;
    private readonly string _database;
    private readonly Dictionary<string, (string? Creator, DateTime At)> _creators = new(StringComparer.Ordinal);
    private readonly string _codexSessions;
    private readonly string _antigravityHome;
    private readonly Dictionary<string, (long Length, DateTime At, PaseoAgent? Agent)> _records = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, (DateTimeOffset Activity, string Status, DateTime CountedAt, long? Tokens)> _tokens = new(StringComparer.Ordinal);
    private readonly Dictionary<string, string> _codexLogs = new(StringComparer.Ordinal);
    private readonly Dictionary<string, ClaudeSpent> _claudeLogs = new(StringComparer.Ordinal);
    private readonly ClaudeSessionIndex _claudeIndex = new();
    private string? _frontId;
    private long _version;
    public string? VisibleTitle { get; private set; }

    public PaseoSource(string? home = null, string? codexSessions = null, string? antigravityHome = null)
    {
        var user = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        _agents = Path.Combine(home ?? Path.Combine(user, ".paseo"), "agents");
        _database = Path.Combine(home ?? Path.Combine(user, ".paseo"), "paseo.db");
        _codexSessions = codexSessions ?? SessionPathResolver.Resolve();
        _antigravityHome = antigravityHome ?? DefaultAntigravityHome;
    }

    // The agy CLI's own store, where Paseo's Antigravity agents keep their conversations (not the app's ~/.gemini/antigravity).
    internal static string DefaultAntigravityHome => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".gemini", "antigravity-cli");

    internal string AntigravityHome => _antigravityHome;

    // Every agent record, each file parsed again only when it changed.
    internal IReadOnlyList<PaseoAgent> Agents()
    {
        if (!Directory.Exists(_agents)) return [];
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var list = new List<PaseoAgent>();
        try
        {
            foreach (var file in Directory.EnumerateFiles(_agents, "*.json", SearchOption.AllDirectories))
            {
                seen.Add(file);
                var info = new FileInfo(file);
                if (!_records.TryGetValue(file, out var known) || known.Length != info.Length || known.At != info.LastWriteTimeUtc)
                {
                    PaseoAgent? agent;
                    try { agent = PaseoAgents.Parse(File.ReadAllText(file)); }
                    catch (Exception e) when (e is IOException or UnauthorizedAccessException) { continue; }
                    known = (info.Length, info.LastWriteTimeUtc, agent);
                    _records[file] = known;
                }
                if (known.Agent is { } a) list.Add(a);
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        foreach (var gone in _records.Keys.Where(k => !seen.Contains(k)).ToArray()) _records.Remove(gone);
        return list;
    }

    // The agent in front and the block for its sub-agents; the session version moves when another agent comes to front.
    internal (PaseoAgent? Front, bool Matched, PaseoChildren? Children, long SessionVersion, long RouteVersion) Poll(string? windowTitle,
        Func<PaseoAgent, long?>? openCodeTokens = null) =>
        Poll(windowTitle, openCodeTokens, DateTime.UtcNow);

    internal (PaseoAgent? Front, bool Matched, PaseoChildren? Children, long SessionVersion, long RouteVersion) Poll(string? windowTitle,
        Func<PaseoAgent, long?>? openCodeTokens, DateTime now)
    {
        VisibleTitle = windowTitle;
        var agents = Agents();
        var (front, matched) = PaseoAgents.Front(agents, windowTitle);
        if (_frontId != front?.Id) { _frontId = front?.Id; _version++; }
        PaseoChildren? children = null;
        if (front is not null)
        {
            children = PaseoAgents.Children(PaseoAgents.Descendants(agents, front.Id)
                .Select(c => (c, Tokens(c, now, openCodeTokens))).ToArray());
            // On a top agent that created agents Paseo later detached: one more block, the whole of what it set going
            // with its own spend. Not when the family is just its sub-agents (the block above already says that).
            if (front.ParentId is null && !front.Detached && agents.Any(a => a.Detached && Creator(a) == front.Id))
            {
                var family = PaseoAgents.Family(agents, front.Id, Creator);
                var total = PaseoAgents.Children([(front, Tokens(front, now, openCodeTokens)),
                    .. family.Select(c => (c, Tokens(c, now, openCodeTokens)))], "총합 에이전트");
                children = children is null ? total : children with { Total = total };
            }
        }
        return (front, matched, children, SessionVersionBase - _version, RouteVersionBase + _version);
    }

    // Who created a detached agent: the agent whose paseo.create_agent call answered with its id, in Paseo's own timeline
    // (paseo.db). Only the call's name and the id in its answer are looked at. Found once for good; not found, looked for
    // again at most once a minute (the call's row may land after the agent's record).
    internal string? Creator(PaseoAgent agent)
    {
        if (!agent.Detached) return null;
        var now = DateTime.UtcNow;
        if (_creators.TryGetValue(agent.Id, out var known) && (known.Creator is not null || now - known.At < CreatorRetry))
            return known.Creator;
        string? creator = null;
        try { creator = FindCreator(_database, agent.Id); }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException) { }
        _creators[agent.Id] = (creator, now);
        return creator;
    }

    private static readonly TimeSpan CreatorRetry = TimeSpan.FromMinutes(1);

    internal static string? FindCreator(string database, string id)
    {
        if (!File.Exists(database)) return null;
        var handle = OpenCodeSource.Sqlite.Open(database);
        if (handle == IntPtr.Zero) return null;
        string? found = null;
        try
        {
            OpenCodeSource.Sqlite.Query(handle,
                "select s.agent_id, r.row from timeline_rows r join timeline_scopes s on s.id = r.scope_id "
                + "where r.item_type = 'tool_call' and instr(r.row, 'create_agent') > 0 and instr(r.row, ?1) > 0 and s.agent_id <> ?1 "
                + "order by r.span_start",
                s => OpenCodeSource.Sqlite.Bind(s, 1, id),
                s =>
                {
                    if (found is null && OpenCodeSource.Sqlite.Text(s, 0) is { Length: > 0 } caller
                        && OpenCodeSource.Sqlite.Text(s, 1) is { } row && CreatedIn(row, id))
                        found = caller;
                });
        }
        finally { OpenCodeSource.Sqlite.Close(handle); }
        return found;
    }

    // A timeline row of a create_agent tool call whose answer names this id as the agent it made.
    internal static bool CreatedIn(string row, string id)
    {
        if (string.IsNullOrEmpty(id)) return false;
        try
        {
            using var document = JsonDocument.Parse(row);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object
                || !root.TryGetProperty("item", out var item) || item.ValueKind != JsonValueKind.Object
                || !item.TryGetProperty("name", out var name) || name.ValueKind != JsonValueKind.String
                || name.GetString() is not { } toolName || !CreateAgentTools.Contains(toolName)
                || !item.TryGetProperty("detail", out var detail) || detail.ValueKind != JsonValueKind.Object
                || !detail.TryGetProperty("output", out var output))
                return false;
            var pattern = "\"agentId\"\\s*:\\s*\"" + System.Text.RegularExpressions.Regex.Escape(id) + "\"";
            if (output.ValueKind == JsonValueKind.String)
                return System.Text.RegularExpressions.Regex.IsMatch(output.GetString()!, pattern);
            if (output.ValueKind == JsonValueKind.Object)
            {
                if (output.TryGetProperty("structuredContent", out var structured) && structured.ValueKind == JsonValueKind.Object
                    && structured.TryGetProperty("agentId", out var createdId) && createdId.ValueKind == JsonValueKind.String)
                    return createdId.GetString() == id;
                if (output.TryGetProperty("agentId", out var directId) && directId.ValueKind == JsonValueKind.String)
                    return directId.GetString() == id;
                if (output.TryGetProperty("content", out var content) && content.ValueKind == JsonValueKind.Array)
                {
                    foreach (var entry in content.EnumerateArray())
                    {
                        if (entry.ValueKind != JsonValueKind.Object
                            || !entry.TryGetProperty("text", out var textEl) || textEl.ValueKind != JsonValueKind.String
                            || textEl.GetString() is not { } text)
                            continue;
                        if (TryMatchJsonAgentId(text, id, out var matchedJson))
                        {
                            if (matchedJson) return true;
                            continue;
                        }
                        if (System.Text.RegularExpressions.Regex.IsMatch(text, pattern)) return true;
                        if (!System.Text.RegularExpressions.Regex.IsMatch(text, "\"agentId\"\\s*:") && MatchesIdToken(text, id))
                            return true;
                    }
                }
            }
            return false;
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException) { return false; }
    }

    private static bool TryMatchJsonAgentId(string text, string id, out bool matched)
    {
        matched = false;
        var trimmed = text.TrimStart();
        if (trimmed.Length == 0 || trimmed[0] != '{') return false;
        try
        {
            using var doc = JsonDocument.Parse(text);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return false;
            if (root.TryGetProperty("structuredContent", out var structured) && structured.ValueKind == JsonValueKind.Object
                && structured.TryGetProperty("agentId", out var structuredId))
            {
                matched = structuredId.ValueKind == JsonValueKind.String && string.Equals(structuredId.GetString(), id, StringComparison.Ordinal);
                return true;
            }
            if (root.TryGetProperty("agentId", out var directId))
            {
                matched = directId.ValueKind == JsonValueKind.String && string.Equals(directId.GetString(), id, StringComparison.Ordinal);
                return true;
            }
            return false;
        }
        catch (JsonException)
        {
            return false;
        }
    }

    private static bool MatchesIdToken(string text, string id)
    {
        static bool IsIdChar(char c) => char.IsLetterOrDigit(c) || c is '-' or '_';
        var index = 0;
        while ((index = text.IndexOf(id, index, StringComparison.Ordinal)) >= 0)
        {
            var beforeOk = index == 0 || !IsIdChar(text[index - 1]);
            var after = index + id.Length;
            var afterOk = after == text.Length || !IsIdChar(text[after]);
            if (beforeOk && afterOk) return true;
            index++;
        }
        return false;
    }

    private long? Tokens(PaseoAgent agent, DateTime now, Func<PaseoAgent, long?>? openCodeTokens)
    {
        if (_tokens.TryGetValue(agent.Id, out var known) && known.Activity == agent.Activity && known.Status == agent.Status)
        {
            if (!agent.Running && known.Tokens is not null) return known.Tokens;
            var retry = agent.Running ? RunningRecount : NilTokenRetry;
            if (now - known.CountedAt < retry) return known.Tokens;
        }
        long? tokens = null;
        try
        {
            tokens = agent.NativeId is not { Length: > 0 } id ? null : agent.Provider switch
            {
                "codex" => CodexTokens(id),
                "claude" => ClaudeTokens(id),
                "antigravity" => AntigravityTokens(id),
                "opencode" => openCodeTokens?.Invoke(agent),
                _ => null
            };
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or DllNotFoundException or EntryPointNotFoundException)
        {
            tokens = known.Tokens;
        }
        _tokens[agent.Id] = (agent.Activity, agent.Status, now, tokens);
        return tokens;
    }

    // A Codex thread's whole spend: the newest token count's total in its rollout, which moves to archived_sessions
    // when Paseo closes the agent.
    private long? CodexTokens(string threadId) => CodexLog(threadId) is { } path ? TokenLogMonitor.ReadLatest(path)?.TotalTokens : null;

    // A Codex thread's rollout, live or archived (the newest when both are there).
    internal string? CodexLog(string threadId)
    {
        if (!Guid.TryParse(threadId, out _)) return null;
        if (!_codexLogs.TryGetValue(threadId, out var path) || !File.Exists(path))
        {
            path = CodexRoots().SelectMany(root => Directory.Exists(root)
                    ? Directory.EnumerateFiles(root, $"*{threadId}*.jsonl", SearchOption.AllDirectories) : [])
                .OrderByDescending(File.GetLastWriteTimeUtc).FirstOrDefault();
            if (path is null) return null;
            _codexLogs[threadId] = path;
        }
        return path;
    }

    internal IEnumerable<string> CodexRoots() =>
        [_codexSessions, Path.Combine(Directory.GetParent(_codexSessions)?.FullName ?? _codexSessions, "archived_sessions")];

    private long? ClaudeTokens(string sessionId)
    {
        if (_claudeIndex.FindLog(sessionId) is not { } log) return null;
        if (!_claudeLogs.TryGetValue(sessionId, out var spent) || spent.Path != log) _claudeLogs[sessionId] = spent = new ClaudeSpent(log);
        return spent.Read();
    }

    // An agy CLI conversation's requests: input, output and cache read and write of each, summed.
    private long? AntigravityTokens(string conversationId)
    {
        if (!Guid.TryParse(conversationId, out _)) return null;
        var database = Path.Combine(_antigravityHome, "conversations", conversationId + ".db");
        if (!File.Exists(database)) return null;
        var steps = new List<AntigravityStep>();
        var handle = OpenCodeSource.Sqlite.Open(database);
        if (handle == IntPtr.Zero) return null;
        try
        {
            if (!OpenCodeSource.Sqlite.Query(handle, "select idx, step_type, metadata from steps", null,
                    s => steps.Add(new AntigravityStep(OpenCodeSource.Sqlite.Long(s, 0) ?? 0, (int)(OpenCodeSource.Sqlite.Long(s, 1) ?? 0),
                        OpenCodeSource.Sqlite.Blob(s, 2)))))
                return null;
        }
        finally { OpenCodeSource.Sqlite.Close(handle); }
        return AntigravitySteps.Rows(steps, false, _ => null)
            .Sum(r => r.Input + r.Output + r.Reasoning + r.CacheRead + r.CacheWrite);
    }
}

// A Claude Code log's whole spend, read on from where the last read ended: each assistant message's usage (input, cache
// write, cache read, output) counted once by message id, its last line winning. Numbers only; no text is kept.
internal sealed class ClaudeSpent(string path)
{
    public string Path { get; } = path;
    private long _offset;
    private readonly Dictionary<string, long> _messages = new(StringComparer.Ordinal);
    private readonly MemoryStream _partial = new();

    public long? Read()
    {
        using var stream = new FileStream(Path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        if (stream.Length < _offset) { _offset = 0; _messages.Clear(); _partial.SetLength(0); }
        stream.Seek(_offset, SeekOrigin.Begin);
        var buffer = new byte[64 * 1024];
        int read;
        while ((read = stream.Read(buffer, 0, buffer.Length)) > 0)
        {
            var start = 0;
            for (var i = 0; i < read; i++)
            {
                if (buffer[i] != (byte)'\n') continue;
                _partial.Write(buffer, start, i - start);
                Line(_partial.GetBuffer().AsSpan(0, (int)_partial.Length));
                _partial.SetLength(0);
                start = i + 1;
            }
            _partial.Write(buffer, start, read - start);
            _offset += read;
        }
        return _messages.Count == 0 ? null : _messages.Values.Sum();
    }

    private static readonly byte[] UsageKey = Encoding.UTF8.GetBytes("\"usage\"");

    private void Line(ReadOnlySpan<byte> line)
    {
        if (line.IndexOf(UsageKey) < 0) return;
        try
        {
            var reader = new Utf8JsonReader(line);
            using var document = JsonDocument.ParseValue(ref reader);
            if (!document.RootElement.TryGetProperty("message", out var message) || message.ValueKind != JsonValueKind.Object
                || !message.TryGetProperty("id", out var id) || id.ValueKind != JsonValueKind.String
                || !message.TryGetProperty("usage", out var usage) || usage.ValueKind != JsonValueKind.Object)
                return;
            long Count(string name) => usage.TryGetProperty(name, out var v) && v.TryGetInt64(out var n) && n > 0 ? n : 0;
            _messages[id.GetString()!] = Count("input_tokens") + Count("cache_creation_input_tokens")
                + Count("cache_read_input_tokens") + Count("output_tokens");
        }
        catch (JsonException) { }
    }
}
