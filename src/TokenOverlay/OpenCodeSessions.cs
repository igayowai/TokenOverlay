// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

using System.IO.Compression;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;

namespace TokenOverlay;

// OpenCode desktop's own numbers (user, 2026-11-15: "오픈코드에서도 토큰오버레이 기능작동하게할수있냐 TPS랑 컨텍스트 등"):
// the chat in front and its turns, from OpenCode's database (~/.local/share/opencode/opencode.db, SQLite in WAL mode),
// opened read-only through Windows' own SQLite. Only ids, times and token numbers come out (json_extract), never a
// message's text; the account and credential tables are never read.
// The chat: the window title less " · OpenCode" is a main session's title (sub-agents run in sessions of their own).
// A turn: from the first user or synthetic message after an idle row up to the next idle row, whose outcome says how
// it ended. Each assistant row is one step: a model request with its times (created, firstToken, streamed = the answer
// fully in, completed = after the tools it called ran too) and tokens.
internal readonly record struct OpenCodeRow(long Seq, string Type, long At, long? Created, long? FirstToken, long? Completed,
    long Input, long Output, long Reasoning, long CacheRead, long CacheWrite, string? Provider, string? Model, string? Outcome,
    long? Streamed = null);

internal sealed record OpenCodeRead(TurnStatistics? Turn, IReadOnlyList<TurnStatistics> Recent, long Context, string? Provider, string? Model);

internal static class OpenCodeTurns
{
    private sealed class Turn(long start)
    {
        public readonly long Start = start;
        public long? End;
        public string? Outcome;
        public readonly List<OpenCodeRow> Requests = new();
    }

    public static OpenCodeRead Read(IReadOnlyList<OpenCodeRow> rows)
    {
        var turns = new List<Turn>();
        Turn? open = null;
        OpenCodeRow? last = null;
        foreach (var row in rows)
        {
            switch (row.Type)
            {
                case "user" or "synthetic":
                    if (open is null) turns.Add(open = new Turn(row.At));
                    break;
                case "assistant":
                    // A request with no message before it (a compaction carrying on by itself) opens its own turn.
                    if (open is null) turns.Add(open = new Turn(row.Created ?? row.At));
                    open.Requests.Add(row);
                    if (row.Completed is not null && row.Input + row.CacheRead + row.CacheWrite > 0) last = row;
                    break;
                case "idle":
                    if (open is not null) { open.End = row.At; open.Outcome = row.Outcome; open = null; }
                    break;
            }
        }

        // A turn stopped before any request recorded a token has nothing to show (OpenCode writes no tokens for a request
        // cut off mid-answer): it is passed over, as 직전 and in the recent list (the user, 2026-11-16, after "직전 0 · 6초
        // · 0.00"). A chat with nothing else still shows it.
        static bool Blank(Turn t) => t.Outcome == "interrupted"
            && t.Requests.All(r => r.Input + r.Output + r.Reasoning + r.CacheRead + r.CacheWrite == 0);
        var kept = turns.Where(t => !Blank(t)).ToList();
        if (kept.Count == 0) kept = turns;

        // Like the Claude capsule: while a turn runs, the last finished one stays on screen, marked 직전.
        var running = open is not null;
        var finished = kept.Where(t => t.End is not null && t.Requests.Count > 0).ToList();
        TurnStatistics? shown = running
            ? finished.Count > 0 ? Describe(finished[^1], running: true, shownRunning: false) : Describe(open!, true, true)
            : kept.Count > 0 ? Describe(kept[^1].Requests.Count > 0 || finished.Count == 0 ? kept[^1] : finished[^1], false, false) : null;
        var recent = finished.AsEnumerable().Reverse().Take(TurnHistory.Size).Select(t => Describe(t, false, false)).ToArray();
        var context = last is { } l ? l.Input + l.CacheRead + l.CacheWrite : 0;
        return new OpenCodeRead(shown, recent, context, last?.Provider, last?.Model);
    }

    private static TurnStatistics Describe(Turn t, bool running, bool shownRunning)
    {
        var requests = t.Requests.Where(r => r.Completed is not null).ToArray();
        double? seconds = shownRunning || t.End is not long end || end <= t.Start ? null : (end - t.Start) / 1000.0;
        var problem = !shownRunning && requests.Length > 0 && seconds is null ? "유효한 소요 시간 없음" : null;
        var state = requests.Length == 0 ? "집계 대기" : problem is not null ? "기록 불완전" : shownRunning ? "진행 중"
            : t.Outcome switch { "interrupted" => "중단", "failed" => "오류", _ => "완료" };
        long Sum(Func<OpenCodeRow, long> pick) => requests.Sum(pick);
        var output = Sum(r => r.Output + r.Reasoning);
        var models = new List<string>();
        foreach (var r in requests)
            if (r.Model is { Length: > 0 } m && (models.Count == 0 || models[^1] != m)) { models.Remove(m); models.Add(m); }

        // 모델: each request from its start until its answer was fully in, the wait for its first piece in. 생성: from its
        // first piece. The tools a step ran after its answer are left out, as Claude's request times leave them out
        // (user, 2026-11-16: OpenCode's own tok/s ends there too); a step recorded before "streamed" existed ends at
        // "completed". Requests with no tokens recorded (e.g. an aborted/errored step with tokens == null) are left out
        // of speed calculations so they do not drag down 모델/생성 tok/s.
        static long End(OpenCodeRow r) => r.Streamed ?? r.Completed!.Value;
        var rated = requests.Where(r => r.Input + r.Output + r.Reasoning + r.CacheRead + r.CacheWrite > 0).ToArray();
        var timed = rated.Where(r => r.Created is not null).ToArray();
        double? modelSeconds = timed.Length == rated.Length && timed.Length > 0
            ? timed.Sum(r => Math.Max(0, End(r) - r.Created!.Value)) / 1000.0 : null;
        var generating = rated.Where(r => r.FirstToken is not null || r.Output + r.Reasoning > 0).ToArray();
        double? pureSeconds = generating.Length > 0 && generating.All(r => r.FirstToken is not null)
            ? generating.Sum(r => Math.Max(0, End(r) - r.FirstToken!.Value)) / 1000.0 : null;

        return new TurnStatistics(t.Start.ToString(System.Globalization.CultureInfo.InvariantCulture),
            requests.Length > 0 ? Sum(r => r.Input + r.CacheRead + r.CacheWrite) : null,
            requests.Length > 0 ? output : null,
            requests.Length > 0 ? Sum(r => r.CacheRead) : null,
            seconds, state, running, problem)
        {
            Model = models.Count == 0 ? null : models[^1] + (models.Count > 1 ? "+" : ""),
            // Same mark as Claude's: a request wrote more than half its context to the cache.
            Restored = requests.Any(r => r.CacheWrite >= ClaudeTurnReader.RestoreFloor
                && r.CacheWrite * 2 > r.Input + r.CacheRead + r.CacheWrite),
            ModelSeconds = modelSeconds,
            ModelRequests = rated.Length,
            ModelNote = rated.Length == 0 ? null : modelSeconds is null ? "요청 시작 시각 없음" : null,
            PureSeconds = pureSeconds,
            PureNote = generating.Length == 0 ? null : pureSeconds is null ? "첫 응답 시각 없음" : null
        };
    }
}

internal readonly record struct ModelKey(string Provider, string Model)
{
    public bool Equals(ModelKey other) =>
        string.Equals(Provider, other.Provider, StringComparison.Ordinal)
        && string.Equals(Model, other.Model, StringComparison.Ordinal);

    public override int GetHashCode() =>
        HashCode.Combine(
            StringComparer.Ordinal.GetHashCode(Provider ?? ""),
            StringComparer.Ordinal.GetHashCode(Model ?? ""));
}

internal readonly record struct OpenCodeModelConfig(long Limit, string? Name);

// Global OpenCode config (~/.config/opencode/opencode.json, else opencode.jsonc): compaction setting and custom
// provider model limits/display names. A project's own config is not read.
internal static class OpenCodeConfig
{
    internal readonly record struct Value(
        OpenCodeCompaction.Setting Compaction,
        IReadOnlyDictionary<ModelKey, OpenCodeModelConfig> Models)
    {
        public bool SameAs(Value other)
        {
            if (Compaction != other.Compaction) return false;
            if (ReferenceEquals(Models, other.Models)) return true;
            if (Models.Count != other.Models.Count) return false;
            foreach (var (key, config) in Models)
                if (!other.Models.TryGetValue(key, out var otherConfig) || otherConfig != config)
                    return false;
            return true;
        }
    }

    internal static readonly IReadOnlyDictionary<ModelKey, OpenCodeModelConfig> EmptyModels =
        new Dictionary<ModelKey, OpenCodeModelConfig>();
    internal static readonly Value Default = new(OpenCodeCompaction.Default, EmptyModels);

    private static readonly object Gate = new();
    private static (string Path, DateTime Written, long Length, OpenCodeCompaction.Setting Compaction, IReadOnlyDictionary<ModelKey, OpenCodeModelConfig> Models)? _cached;

    // Read again only when the file is written.
    internal static Value Current(string directory)
    {
        foreach (var name in new[] { "opencode.json", "opencode.jsonc" })
        {
            var path = Path.Combine(directory, name);
            try
            {
                if (!File.Exists(path)) continue;
                var info = new FileInfo(path);
                var written = info.LastWriteTimeUtc;
                var length = info.Length;
                lock (Gate)
                {
                    if (_cached is { } c && c.Path == path && c.Written == written && c.Length == length)
                        return new Value(c.Compaction, c.Models);
                    var parsed = Parse(File.ReadAllText(path));
                    _cached = (path, written, length, parsed.Compaction, parsed.Models);
                    return parsed;
                }
            }
            catch (FileNotFoundException) { continue; }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                lock (Gate)
                {
                    return _cached is { } c && c.Path == path ? new Value(c.Compaction, c.Models) : Default;
                }
            }
        }
        lock (Gate)
        {
            if (_cached is { } c && (c.Path == Path.Combine(directory, "opencode.json") || c.Path == Path.Combine(directory, "opencode.jsonc")))
                _cached = null;
        }
        return Default;
    }

    internal static Value Parse(string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json,
                new JsonDocumentOptions { CommentHandling = JsonCommentHandling.Skip, AllowTrailingCommas = true });
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return Default;
            var compaction = ParseCompaction(root);
            var models = ParseModels(root);
            return compaction == OpenCodeCompaction.Default && models.Count == 0 ? Default : new Value(compaction, models);
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException) { return Default; }
    }

    private static OpenCodeCompaction.Setting ParseCompaction(JsonElement root)
    {
        if (!root.TryGetProperty("compaction", out var c) || c.ValueKind != JsonValueKind.Object)
            return OpenCodeCompaction.Default;
        var auto = !(c.TryGetProperty("auto", out var a) && a.ValueKind == JsonValueKind.False);
        if (c.TryGetProperty("buffer", out var b))
        {
            if (b.ValueKind == JsonValueKind.String && b.GetString() is { } text && text.Trim() is var share && share.EndsWith('%')
                && double.TryParse(share[..^1], System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var percent)
                && percent is >= 1 and <= 99)
                return new(auto, percent / 100, null);
            if (b.ValueKind == JsonValueKind.Number && b.TryGetInt64(out var tokens) && tokens > 0)
                return new(auto, null, tokens);
        }
        return new(auto, null, null);
    }

    private static IReadOnlyDictionary<ModelKey, OpenCodeModelConfig> ParseModels(JsonElement root)
    {
        if (!root.TryGetProperty("provider", out var providers) || providers.ValueKind != JsonValueKind.Object)
            return EmptyModels;
        Dictionary<ModelKey, OpenCodeModelConfig>? models = null;
        foreach (var providerProp in providers.EnumerateObject())
        {
            if (string.IsNullOrEmpty(providerProp.Name) || providerProp.Value.ValueKind != JsonValueKind.Object) continue;
            if (!providerProp.Value.TryGetProperty("models", out var modelMap) || modelMap.ValueKind != JsonValueKind.Object) continue;
            foreach (var modelProp in modelMap.EnumerateObject())
            {
                if (string.IsNullOrEmpty(modelProp.Name) || modelProp.Value.ValueKind != JsonValueKind.Object) continue;
                long limit = 0;
                if (modelProp.Value.TryGetProperty("limit", out var limitObj) && limitObj.ValueKind == JsonValueKind.Object
                    && limitObj.TryGetProperty("context", out var ctxEl) && ctxEl.ValueKind == JsonValueKind.Number
                    && ctxEl.TryGetInt64(out var ctx) && ctx > 0)
                    limit = ctx;
                string? name = null;
                if (modelProp.Value.TryGetProperty("name", out var nameEl) && nameEl.ValueKind == JsonValueKind.String
                    && nameEl.GetString() is { } rawName && rawName.Trim() is { Length: > 0 } trimmed)
                    name = trimmed;
                if (limit > 0 || name is not null)
                {
                    models ??= new Dictionary<ModelKey, OpenCodeModelConfig>();
                    models[new ModelKey(providerProp.Name, modelProp.Name)] = new OpenCodeModelConfig(limit, name);
                }
            }
        }
        return models ?? EmptyModels;
    }
}

// Where OpenCode's automatic compaction starts (user, 2026-11-16: the ring's 100% is that point, as Claude's is).
// From the global config (~/.config/opencode/opencode.json, else opencode.jsonc), its "compaction" object:
// "buffer" is the room kept free, a share ("1%" to "99%") or tokens; unset, or tokens at least the window, keep 15%
// and at least 16k free; "auto": false means no automatic compaction, so the whole window (opencode.ai/docs/compaction).
// A project's own config is not read.
internal static class OpenCodeCompaction
{
    internal readonly record struct Setting(bool Auto, double? Share, long? Tokens);
    internal static readonly Setting Default = new(true, null, null);

    internal static string DefaultDirectory => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".config", "opencode");

    // Read again only when the file is written.
    internal static Setting Current(string directory) => OpenCodeConfig.Current(directory).Compaction;

    internal static Setting Parse(string json) => OpenCodeConfig.Parse(json).Compaction;

    // Where automatic compaction starts in a window of `limit` tokens; the whole window without it.
    internal static long Point(long limit, Setting setting)
    {
        if (limit <= 0 || !setting.Auto) return limit;
        var free = setting.Share is double share ? (long)Math.Round(limit * share)
            : setting.Tokens is long tokens && tokens < limit ? tokens
            : Math.Max((long)Math.Round(limit * 0.15), 16_000);
        return free < limit ? limit - free : limit;
    }
}

internal sealed class OpenCodeSource
{
    internal const string TitleSuffix = " · OpenCode";
    internal const string ClaudeAgentModelsKey = "plugin:006f00700065006e0063006f00640065002e00700072006f00760069006400650072002e0063006c0061007500640065002d006100670065006e0074:models";
    // Keeps OpenCode's route and session versions apart from Claude's and the Codex monitors'.
    private const long RouteVersionBase = 1L << 42;
    private const long SessionVersionBase = -(1L << 41);
    private const int MaxCatalogBytes = 64 * 1024 * 1024;
    private const long MaxPluginCatalogBytes = 1_048_576;
    private const long FastPathLargeRowBytes = 2 * 1024 * 1024;
    private static readonly TimeSpan FastPathRevalidateTtl = TimeSpan.FromSeconds(60);
    private static readonly string[] CanonicalFallbackProviders = ["google", "anthropic", "openai", "xai", "deepseek", "opencode", "opencode-go", "google-vertex"];
    private static readonly HashSet<string> LocalProviderTokens = new(StringComparer.OrdinalIgnoreCase)
    {
        "ollama", "lmstudio", "llamacpp", "vllm", "sglang", "mlx", "koboldcpp", "local", "localhost", "selfhosted"
    };
    private static readonly char[] ProviderTokenSeparators = ['-', '_', '.', '/', ':', ' ', '\t', '\r', '\n'];

    private readonly record struct CatalogStamp(string Key, long? UpdatedAt, string? Digest, long? Length)
    {
        public bool IsCacheable => UpdatedAt is not null || Digest is not null;
    }
    private readonly record struct CatalogRowStamp(string Key, long RowId, long TimeUpdated);
    private readonly record struct CatalogEntry(int Version, CatalogStamp Stamp, bool HasBase);
    private readonly record struct ClaudeAgentProbe(bool Present, string? Raw, long Length);
    private readonly record struct ClaudeAgentEntry(long? ContextWindow, string? ResolvedModel);
    private sealed record ClaudeAgentCatalog(string? PriceSource, Dictionary<string, ClaudeAgentEntry> Models);

    private readonly string _database;
    private string? _sessionId;
    private long _version;
    // The shown session's rows by seq, and the newest time_updated among them: a poll reads only what changed since.
    private readonly Dictionary<long, OpenCodeRow> _rows = new();
    private string? _rowsSession;
    private long _rowsUpdated;
    private (long Count, long Updated, long MaxSeq) _probe;
    private TokenSnapshot? _snapshot;
    private readonly Dictionary<ModelKey, (long Limit, DateTime At)> _limits = new();
    private string? _catalogSignature;
    private IReadOnlyList<CatalogEntry>? _catalogEntries;
    private List<CatalogRowStamp>? _catalogRowStamps;
    private List<CatalogEntry>? _catalogEntriesCache;
    private DateTime _catalogFastPathAt;
    private ClaudeAgentProbe? _claudeAgentProbe;
    private readonly Dictionary<string, (CatalogStamp Stamp, Dictionary<ModelKey, long> Limits)> _compressedCatalog = new(StringComparer.Ordinal);
    private readonly string _configDirectory;
    private OpenCodeConfig.Value? _config;
    public string? VisibleTitle { get; private set; }

    public OpenCodeSource(string? database = null, string? configDirectory = null)
    {
        _database = database ?? DefaultDatabase;
        _configDirectory = configDirectory ?? OpenCodeCompaction.DefaultDirectory;
    }

    internal static string DefaultDatabase => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "share", "opencode", "opencode.db");

    internal static string? SessionTitle(string? windowTitle) =>
        windowTitle is not null && windowTitle.Length > TitleSuffix.Length && windowTitle.EndsWith(TitleSuffix, StringComparison.Ordinal)
            ? windowTitle[..^TitleSuffix.Length] : null;

    public ClaudePollResult Poll(CodexWindowTarget target)
    {
        var title = SessionTitle(WindowText(target.HostWindow.Handle));
        VisibleTitle = title;
        string? id = null, error;
        TokenSnapshot? snapshot = null;
        if (title is null) error = "현재 화면 채팅 확인 대기";
        else (id, snapshot, error) = Read(title);
        if (_sessionId != id) { _sessionId = id; _version++; }
        var route = new ActiveThreadRouteStatus(id, id is null ? 0 : 1, id is not null, RouteVersionBase + _version, error);
        return new ClaudePollResult(route, snapshot, SessionVersionBase - _version);
    }

    internal (string? Id, TokenSnapshot? Snapshot, string? Error) Read(string title)
    {
        if (!File.Exists(_database)) return (null, null, "OpenCode 기록 파일 없음");
        IntPtr db = IntPtr.Zero;
        try
        {
            db = Sqlite.Open(_database);
            if (db == IntPtr.Zero) return (null, null, "OpenCode 기록 읽기 대기");
            var ids = new List<string>();
            Sqlite.Query(db, "select id from session_v2 where title = ?1 and parent_id is null and time_archived is null",
                s => Sqlite.Bind(s, 1, title), s => { if (Sqlite.Text(s, 0) is { Length: > 0 } found) ids.Add(found); });
            if (ids.Count != 1)
                return (null, null, ids.Count == 0 ? "현재 화면 제목과 일치하는 OpenCode 세션 없음" : "같은 제목의 OpenCode 세션이 여럿임");
            return ReadSession(db, ids[0], title);
        }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException)
        {
            return (null, null, "Windows SQLite 없음");
        }
        finally
        {
            if (db != IntPtr.Zero) Sqlite.Close(db);
        }
    }

    // A session known by its id (Paseo names the OpenCode session it runs).
    internal (string? Id, TokenSnapshot? Snapshot, string? Error) ReadById(string id, string? title)
    {
        if (!File.Exists(_database)) return (null, null, "OpenCode 기록 파일 없음");
        IntPtr db = IntPtr.Zero;
        try
        {
            db = Sqlite.Open(_database);
            if (db == IntPtr.Zero) return (null, null, "OpenCode 기록 읽기 대기");
            string? listed = null;
            Sqlite.Query(db, "select title from session_v2 where id = ?1", s => Sqlite.Bind(s, 1, id), s => listed = Sqlite.Text(s, 0));
            return ReadSession(db, id, title ?? listed ?? "");
        }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException)
        {
            return (null, null, "Windows SQLite 없음");
        }
        finally
        {
            if (db != IntPtr.Zero) Sqlite.Close(db);
        }
    }

    // All tokens a session's requests spent (input, output, reasoning, cache read and write); null when unreadable.
    internal long? SpentTokens(string id)
    {
        if (!File.Exists(_database)) return null;
        IntPtr db = IntPtr.Zero;
        try
        {
            db = Sqlite.Open(_database);
            if (db == IntPtr.Zero) return null;
            long? total = null;
            var done = Sqlite.Query(db, "select coalesce(sum(coalesce(json_extract(data, '$.tokens.input'), 0) + coalesce(json_extract(data, '$.tokens.output'), 0)"
                + " + coalesce(json_extract(data, '$.tokens.reasoning'), 0) + coalesce(json_extract(data, '$.tokens.cache.read'), 0)"
                + " + coalesce(json_extract(data, '$.tokens.cache.write'), 0)), 0) from session_message where session_id = ?1 and type = 'assistant'",
                s => Sqlite.Bind(s, 1, id), s => total = Sqlite.Long(s, 0));
            return done ? total : null;
        }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException) { return null; }
        finally
        {
            if (db != IntPtr.Zero) Sqlite.Close(db);
        }
    }

    // Whether a session's newest model row is a compaction: a compaction is a row of its own ('compaction'), which the
    // turn reader skips, so the last answer's context still reads as before it (seen 2026-12-05 in opencode.db). Null
    // when unreadable.
    internal bool? CompactedLast(string id)
    {
        if (!File.Exists(_database)) return null;
        IntPtr db = IntPtr.Zero;
        try
        {
            db = Sqlite.Open(_database);
            if (db == IntPtr.Zero) return null;
            string? newest = null;
            var done = Sqlite.Query(db, "select type from session_message where session_id = ?1 and type in ('assistant', 'compaction')"
                + " order by seq desc limit 1", s => Sqlite.Bind(s, 1, id), s => newest = Sqlite.Text(s, 0));
            return done ? newest == "compaction" : null;
        }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException) { return null; }
        finally
        {
            if (db != IntPtr.Zero) Sqlite.Close(db);
        }
    }

    private (string? Id, TokenSnapshot? Snapshot, string? Error) ReadSession(IntPtr db, string id, string title)
    {
        (long Count, long Updated, long MaxSeq) probe = (0, 0, 0);
        var probeDone = Sqlite.Query(db, "select count(*), coalesce(max(time_updated), 0), coalesce(max(seq), 0) from session_message where session_id = ?1",
            s => Sqlite.Bind(s, 1, id), s => probe = (Sqlite.Long(s, 0) ?? 0, Sqlite.Long(s, 1) ?? 0, Sqlite.Long(s, 2) ?? 0));
        if (!probeDone)
            return _rowsSession == id && _snapshot is not null
                ? (id, _snapshot, null)
                : (null, null, "OpenCode 기록 읽기 대기");
        // A changed compaction/provider config, kv catalogue, or claude-agent plugin row refreshes the ring and model name without a new row.
        var config = OpenCodeConfig.Current(_configDirectory);
        var catalogEntries = ReadCatalogEntries(db);
        var claudeProbe = ReadClaudeAgentProbe(db);
        if (_rowsSession == id && probe == _probe && _snapshot is not null
            && _config is { } prev && prev.SameAs(config)
            && CatalogEntriesMatch(_catalogEntries, catalogEntries)
            && claudeProbe is not null && _claudeAgentProbe == claudeProbe)
            return (id, _snapshot, null);
        // Another chat, or rows deleted / time_updated rolled back (a revert): read the chat again from its start.
        if (_rowsSession != id)
        {
            _rows.Clear();
            _rowsUpdated = 0;
            _rowsSession = id;
            _snapshot = null;
            _probe = default;
        }
        else if (probe != _probe && _rows.Count > 0)
        {
            var liveSeqs = new HashSet<long>();
            var seqsDone = Sqlite.Query(db,
                "select seq from session_message where session_id = ?1 and type in ('user', 'synthetic', 'assistant', 'idle')",
                s => Sqlite.Bind(s, 1, id),
                s => { if (Sqlite.Long(s, 0) is long seq) liveSeqs.Add(seq); });
            if (!seqsDone)
                return _snapshot is not null ? (id, _snapshot, null) : (null, null, "OpenCode 기록 읽기 대기");
            if (_rows.Keys.Any(seq => !liveSeqs.Contains(seq)) || probe.Updated < _probe.Updated)
            {
                _rows.Clear();
                _rowsUpdated = 0;
            }
        }
        _config = config;
        _catalogEntries = catalogEntries;
        _claudeAgentProbe = claudeProbe;
        _probe = probe;

        const string rowsSql = "select seq, type, time_created, time_updated,"
            + " json_extract(data, '$.time.created'), json_extract(data, '$.time.firstToken'), json_extract(data, '$.time.completed'),"
            + " json_extract(data, '$.tokens.input'), json_extract(data, '$.tokens.output'), json_extract(data, '$.tokens.reasoning'),"
            + " json_extract(data, '$.tokens.cache.read'), json_extract(data, '$.tokens.cache.write'),"
            + " json_extract(data, '$.model.providerID'), json_extract(data, '$.model.id'), json_extract(data, '$.outcome'),"
            + " json_extract(data, '$.time.streamed')"
            + " from session_message where session_id = ?1 and type in ('user', 'synthetic', 'assistant', 'idle') and time_updated >= ?2";
        var newest = _rowsUpdated;
        var done = Sqlite.Query(db, rowsSql, s => { Sqlite.Bind(s, 1, id); Sqlite.Bind(s, 2, _rowsUpdated); }, s =>
        {
            var row = new OpenCodeRow(Sqlite.Long(s, 0) ?? 0, Sqlite.Text(s, 1) ?? "", Sqlite.Long(s, 2) ?? 0,
                Sqlite.Long(s, 4), Sqlite.Long(s, 5), Sqlite.Long(s, 6),
                Sqlite.Long(s, 7) ?? 0, Sqlite.Long(s, 8) ?? 0, Sqlite.Long(s, 9) ?? 0, Sqlite.Long(s, 10) ?? 0, Sqlite.Long(s, 11) ?? 0,
                Sqlite.Text(s, 12), Sqlite.Text(s, 13), Sqlite.Text(s, 14), Sqlite.Long(s, 15));
            _rows[row.Seq] = row;
            newest = Math.Max(newest, Sqlite.Long(s, 3) ?? 0);
        });
        if (!done) { _probe = default; _config = null; _catalogEntries = null; _claudeAgentProbe = null; return (null, null, "OpenCode 기록 읽기 대기"); }
        _rowsUpdated = newest;

        var read = OpenCodeTurns.Read(_rows.Values.OrderBy(r => r.Seq).ToArray());
        var (limit, limitComplete) = Limit(db, read.Provider, read.Model, config, catalogEntries, claudeProbe);
        var displayName = read.Provider is { Length: > 0 } p && read.Model is { Length: > 0 } m
            && config.Models.TryGetValue(new ModelKey(p, m), out var modelConfig)
            ? modelConfig.Name : null;
        // The ring and its note count to where automatic compaction starts, as Claude's do.
        var point = OpenCodeCompaction.Point(limit, config.Compaction);
        var t = read.Turn;
        _snapshot = new TokenSnapshot(id, _database, t?.Total ?? 0, t?.Input ?? 0, t?.Cached ?? 0, t?.Output ?? 0, 0,
            read.Context, limit, DateTime.UtcNow)
        {
            Turn = t, ThreadTitle = title, App = HostApp.OpenCode, History = new TurnHistory(read.Recent),
            ContextFill = point > 0 && read.Context > 0 ? (double)read.Context / point : null,
            RingNote = point > 0 ? ContextUsage.Note(read.Model, point, displayName) : null
        };
        if (!limitComplete)
        {
            // Never freeze a transient catalog-body or plugin lookup failure into the early-return cache.
            _catalogEntries = null;
            _claudeAgentProbe = null;
        }
        return (id, _snapshot, null);
    }

    // Lists catalogue keys via primary-key index (GLOB) with a lightweight (key, rowid, time_updated) fast path for
    // huge legacy rows (> 2 MiB) while still probing compact rows (such as v7 compressed catalogues) directly so even
    // same-time_updated in-place updates are seen immediately. Falls back to per-key json_extract on minimal schemas.
    private List<CatalogEntry>? ReadCatalogEntries(IntPtr db)
    {
        var candidateKeys = new List<(int Version, string Key)>();
        var rowStampsByKey = new Dictionary<string, CatalogRowStamp>(StringComparer.Ordinal);
        var allHaveRowStamp = true;

        var listedWithMeta = Sqlite.Query(db, "select key, rowid, time_updated from kv where key glob 'models-dev:v*:catalog'",
            null,
            s =>
            {
                var key = Sqlite.Text(s, 0);
                if (!TryParseCatalogVersion(key, out var version)) return;
                candidateKeys.Add((version, key!));
                if (Sqlite.Long(s, 1) is long rowId && Sqlite.Long(s, 2) is long timeUpdated)
                    rowStampsByKey[key!] = new CatalogRowStamp(key!, rowId, timeUpdated);
                else
                    allHaveRowStamp = false;
            });

        if (listedWithMeta && allHaveRowStamp)
        {
            candidateKeys.Sort((a, b) =>
            {
                var cmp = b.Version.CompareTo(a.Version);
                return cmp != 0 ? cmp : StringComparer.Ordinal.Compare(a.Key, b.Key);
            });
            var sortedStamps = new List<CatalogRowStamp>(candidateKeys.Count);
            foreach (var (_, key) in candidateKeys)
                if (rowStampsByKey.TryGetValue(key, out var stamp))
                    sortedStamps.Add(stamp);

            var now = DateTime.UtcNow;
            if (sortedStamps.Count == candidateKeys.Count
                && _catalogRowStamps is not null
                && _catalogEntriesCache is not null
                && _catalogEntriesCache.Count == candidateKeys.Count
                && CatalogRowStampsMatch(_catalogRowStamps, sortedStamps)
                && _catalogEntriesCache.All(e => e.Stamp.IsCacheable)
                && now - _catalogFastPathAt < FastPathRevalidateTtl)
            {
                // Revalidate compact rows (<= 2 MiB) directly; skip re-parsing huge (> 2 MiB) legacy rows within TTL.
                var merged = new List<CatalogEntry>(_catalogEntriesCache.Count);
                var allFresh = true;
                foreach (var prev in _catalogEntriesCache)
                {
                    if (prev.Stamp.Length is long len && len > FastPathLargeRowBytes)
                    {
                        merged.Add(prev);
                    }
                    else if (ProbeCatalogEntry(db, prev.Version, prev.Stamp.Key) is { } fresh)
                    {
                        merged.Add(fresh);
                    }
                    else
                    {
                        allFresh = false;
                        break;
                    }
                }
                if (allFresh)
                {
                    _catalogEntriesCache = merged;
                    return merged;
                }
                _catalogRowStamps = null;
                _catalogEntriesCache = null;
            }

            var probed = ProbeCatalogEntries(db, candidateKeys);
            if (probed.Count == candidateKeys.Count)
            {
                _catalogRowStamps = sortedStamps;
                _catalogEntriesCache = probed;
                _catalogFastPathAt = now;
            }
            else
            {
                _catalogRowStamps = null;
                _catalogEntriesCache = null;
            }
            return probed;
        }

        _catalogRowStamps = null;
        _catalogEntriesCache = null;
        candidateKeys.Clear();
        var listed = Sqlite.Query(db, "select key from kv where key glob 'models-dev:v*:catalog'",
            null,
            s =>
            {
                var key = Sqlite.Text(s, 0);
                if (TryParseCatalogVersion(key, out var version))
                    candidateKeys.Add((version, key!));
            });
        if (!listed) return null;
        candidateKeys.Sort((a, b) =>
        {
            var cmp = b.Version.CompareTo(a.Version);
            return cmp != 0 ? cmp : StringComparer.Ordinal.Compare(a.Key, b.Key);
        });
        return ProbeCatalogEntries(db, candidateKeys);
    }

    private static List<CatalogEntry> ProbeCatalogEntries(IntPtr db, List<(int Version, string Key)> candidateKeys)
    {
        var entries = new List<CatalogEntry>(candidateKeys.Count);
        foreach (var (version, key) in candidateKeys)
            if (ProbeCatalogEntry(db, version, key) is { } valid)
                entries.Add(valid);
        return entries;
    }

    private static CatalogEntry? ProbeCatalogEntry(IntPtr db, int version, string key)
    {
        CatalogEntry? entry = null;
        var ok = Sqlite.Query(db,
            "select json_extract(value, '$.updatedAt'), json_extract(value, '$.digest'),"
            + " json_extract(value, '$.base') is not null, length(value)"
            + " from kv where key = ?1",
            s => Sqlite.Bind(s, 1, key),
            s => entry = new CatalogEntry(
                version,
                new CatalogStamp(key, Sqlite.Long(s, 0), Sqlite.Text(s, 1), Sqlite.Long(s, 3)),
                (Sqlite.Long(s, 2) ?? 0) != 0));
        return ok ? entry : null;
    }

    private static bool CatalogRowStampsMatch(IReadOnlyList<CatalogRowStamp> previous, IReadOnlyList<CatalogRowStamp> current)
    {
        if (previous.Count != current.Count) return false;
        for (var i = 0; i < previous.Count; i++)
            if (previous[i] != current[i]) return false;
        return true;
    }

    private static bool CatalogEntriesMatch(IReadOnlyList<CatalogEntry>? previous, IReadOnlyList<CatalogEntry>? current)
    {
        if (previous is null || current is null || previous.Count != current.Count) return false;
        for (var i = 0; i < previous.Count; i++)
        {
            if (previous[i] != current[i]) return false;
            if (!current[i].Stamp.IsCacheable) return false;
        }
        return true;
    }

    private static ClaudeAgentProbe? ReadClaudeAgentProbe(IntPtr db)
    {
        var found = new ClaudeAgentProbe(false, null, 0);
        var ok = Sqlite.Query(db,
            "select case when length(value) <= ?2 then value else null end, length(value) from kv where key = ?1",
            s => { Sqlite.Bind(s, 1, ClaudeAgentModelsKey); Sqlite.Bind(s, 2, MaxPluginCatalogBytes); },
            s => found = new ClaudeAgentProbe(true, Sqlite.Text(s, 0), Sqlite.Long(s, 1) ?? 0));
        return ok ? found : null;
    }

    private static ClaudeAgentCatalog? ParseClaudeAgentCatalog(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        try
        {
            using var doc = JsonDocument.Parse(raw);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;
            string? priceSource = null;
            if (root.TryGetProperty("priceSource", out var psEl) && psEl.ValueKind == JsonValueKind.String
                && psEl.GetString() is { } psRaw && psRaw.Trim() is { Length: > 0 } psTrimmed)
                priceSource = psTrimmed;

            var models = new Dictionary<string, ClaudeAgentEntry>(StringComparer.Ordinal);
            if (root.TryGetProperty("models", out var modelsEl) && modelsEl.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in modelsEl.EnumerateArray())
                {
                    if (item.ValueKind != JsonValueKind.Object) continue;
                    var id = ReadNonEmptyString(item, "id");
                    if (id is null) continue;
                    long? contextWindow = null;
                    if (item.TryGetProperty("contextWindow", out var cwEl) && cwEl.ValueKind == JsonValueKind.Number
                        && cwEl.TryGetInt64(out var cw) && cw > 0)
                        contextWindow = cw;
                    string? resolvedModel = null;
                    if (item.TryGetProperty("resolvedModel", out var rmEl) && rmEl.ValueKind == JsonValueKind.String
                        && rmEl.GetString() is { } rmRaw && rmRaw.Trim() is { Length: > 0 } rmTrimmed)
                        resolvedModel = rmTrimmed;
                    models[id] = new ClaudeAgentEntry(contextWindow, resolvedModel);
                }
            }
            return new ClaudeAgentCatalog(priceSource, models);
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException)
        {
            return null;
        }
    }

    private static bool HasOneMillionSuffix(string model) =>
        model.EndsWith("[1m]", StringComparison.OrdinalIgnoreCase);

    private static string NormalizeClaudeAgentModel(string model)
    {
        var value = model.Trim();
        if (value.EndsWith("[1m]", StringComparison.OrdinalIgnoreCase))
            value = value[..^4];
        if (value.StartsWith("anthropic.", StringComparison.OrdinalIgnoreCase))
            value = value["anthropic.".Length..];
        return value;
    }

    private static bool IsLocalProvider(string provider)
    {
        var lower = provider.Trim().ToLowerInvariant();
        if (lower.Length == 0) return false;
        if (lower.Contains("llama.cpp", StringComparison.Ordinal)
            || lower.Contains("lm-studio", StringComparison.Ordinal)
            || lower.Contains("lm_studio", StringComparison.Ordinal)
            || lower.Contains("self-hosted", StringComparison.Ordinal)
            || lower.Contains("127.0.0.1", StringComparison.Ordinal)
            || lower.Contains("::1", StringComparison.Ordinal))
            return true;
        foreach (var token in lower.Split(ProviderTokenSeparators, StringSplitOptions.RemoveEmptyEntries))
            if (LocalProviderTokens.Contains(token))
                return true;
        return false;
    }

    // The model's context window: custom provider config in opencode.json(c) first, then claude-agent's kv plugin
    // storage and [1m] suffix, then exact and aliased entries in the newest models.dev catalogue (v7+ gzip+base64
    // $.base, falling back to legacy v2..v4 $.body), and finally canonical first-party provider fallback for non-local
    // synthetic providers; 0 when absent.
    private (long Limit, bool Complete) Limit(IntPtr db, string? provider, string? model, OpenCodeConfig.Value config,
        IReadOnlyList<CatalogEntry>? catalogEntries, ClaudeAgentProbe? claudeProbe)
    {
        if (provider is not { Length: > 0 } || model is not { Length: > 0 }) return (0, true);
        var modelKey = new ModelKey(provider, model);
        if (config.Models.TryGetValue(modelKey, out var custom) && custom.Limit > 0) return (custom.Limit, true);

        var isClaudeAgent = string.Equals(provider, "claude-agent", StringComparison.Ordinal);
        ClaudeAgentCatalog? claudeCatalog = null;
        var complete = true;
        if (isClaudeAgent)
        {
            string? resolvedModel = null;
            if (claudeProbe is { } cp)
            {
                if (cp.Present)
                {
                    claudeCatalog = ParseClaudeAgentCatalog(cp.Raw);
                    if (claudeCatalog is not null && claudeCatalog.Models.TryGetValue(model, out var agentModel))
                    {
                        if (agentModel.ContextWindow is long cw && cw > 0)
                            return (cw, true);
                        resolvedModel = agentModel.ResolvedModel;
                    }
                }
            }
            else
            {
                complete = false;
            }
            if (HasOneMillionSuffix(model) || (resolvedModel is not null && HasOneMillionSuffix(resolvedModel)))
                return (1_000_000, complete);
        }

        if (catalogEntries is null) return (0, false);

        var catalogSig = catalogEntries.Count == 0
            ? ""
            : string.Join("\n", catalogEntries.Select(c =>
                $"{c.Stamp.Key}\0{c.Stamp.UpdatedAt?.ToString(System.Globalization.CultureInfo.InvariantCulture) ?? "-"}"
                + $"\0{(c.Stamp.Digest is null ? "-" : "+" + c.Stamp.Digest)}"
                + $"\0{c.Stamp.Length?.ToString(System.Globalization.CultureInfo.InvariantCulture) ?? "-"}"
                + $"\0{(c.HasBase ? '1' : '0')}"));
        var claudeSig = claudeProbe is not { } probeStamp
            ? "err"
            : !probeStamp.Present
                ? "absent"
                : $"present\0{probeStamp.Length.ToString(System.Globalization.CultureInfo.InvariantCulture)}\0{(probeStamp.Raw is null ? "-" : "+" + probeStamp.Raw)}";
        var signature = catalogSig + "\n\0claude\0" + claudeSig;
        if (!string.Equals(_catalogSignature, signature, StringComparison.Ordinal))
        {
            _catalogSignature = signature;
            _limits.Clear();
            if (_compressedCatalog.Count > 0)
            {
                var liveKeys = new HashSet<string>(catalogEntries.Where(c => c.HasBase).Select(c => c.Stamp.Key), StringComparer.Ordinal);
                foreach (var stale in _compressedCatalog.Keys.Where(k => !liveKeys.Contains(k)).ToArray())
                    _compressedCatalog.Remove(stale);
            }
        }

        var hasUnstamped = catalogEntries.Any(c => !c.Stamp.IsCacheable);
        var canUseCache = !hasUnstamped && (!isClaudeAgent || claudeProbe is not null);
        var now = DateTime.UtcNow;
        if (canUseCache && _limits.TryGetValue(modelKey, out var known)
            && now - known.At < (known.Limit > 0 ? TimeSpan.FromHours(1) : TimeSpan.FromSeconds(60)))
            return (known.Limit, true);

        static void AppendUnique(List<ModelKey> list, string p, string m)
        {
            if (p.Length == 0 || m.Length == 0) return;
            var key = new ModelKey(p, m);
            if (!list.Contains(key)) list.Add(key);
        }

        // Stage A: exact (provider, model) + explicit OpenCode synthetic provider aliases, newest catalogue first.
        var stageA = new List<ModelKey> { modelKey };
        if (string.Equals(provider, "google-ai-plan", StringComparison.Ordinal))
        {
            AppendUnique(stageA, "google", model);
            AppendUnique(stageA, "google-vertex", model);
        }
        else if (isClaudeAgent)
        {
            string? resolvedModel = null;
            if (claudeCatalog is not null && claudeCatalog.Models.TryGetValue(model, out var agentEntry))
                resolvedModel = agentEntry.ResolvedModel;
            var lookupModel = NormalizeClaudeAgentModel(resolvedModel ?? model);
            if (claudeCatalog?.PriceSource is { Length: > 0 } priceSource
                && !string.Equals(priceSource, "claude-agent", StringComparison.Ordinal))
                AppendUnique(stageA, priceSource, lookupModel);
            AppendUnique(stageA, "anthropic", lookupModel);
        }

        long limit = 0;
        foreach (var entry in catalogEntries)
        {
            limit = LookupCandidates(db, entry, stageA, ref complete);
            if (limit > 0) break;
        }

        // Stage B: canonical first-party provider fallback for unknown/future non-local synthetic providers.
        if (limit == 0 && !IsLocalProvider(provider))
        {
            var stageB = new List<ModelKey>();
            foreach (var canonical in CanonicalFallbackProviders)
            {
                var candidate = new ModelKey(canonical, model);
                if (!stageA.Contains(candidate))
                    AppendUnique(stageB, canonical, model);
            }
            if (stageB.Count > 0)
            {
                foreach (var entry in catalogEntries)
                {
                    limit = LookupCandidates(db, entry, stageB, ref complete);
                    if (limit > 0) break;
                }
            }
        }

        if (canUseCache && complete) _limits[modelKey] = (limit, now);
        return (limit, complete);
    }

    private long LookupCandidates(IntPtr db, CatalogEntry entry, List<ModelKey> candidates, ref bool complete)
    {
        if (candidates.Count == 0) return 0;
        if (entry.HasBase)
        {
            var canCacheStamp = entry.Stamp.IsCacheable;
            Dictionary<ModelKey, long>? catalogLimits;
            if (canCacheStamp
                && _compressedCatalog.TryGetValue(entry.Stamp.Key, out var cached)
                && cached.Stamp == entry.Stamp)
            {
                catalogLimits = cached.Limits;
            }
            else
            {
                if (!canCacheStamp) _compressedCatalog.Remove(entry.Stamp.Key);
                catalogLimits = LoadCompressedCatalog(db, entry.Stamp.Key);
                if (catalogLimits is null) { complete = false; return 0; }
                if (canCacheStamp) _compressedCatalog[entry.Stamp.Key] = (entry.Stamp, catalogLimits);
            }
            foreach (var candidate in candidates)
                if (catalogLimits.TryGetValue(candidate, out var found) && found > 0)
                    return found;
            return 0;
        }

        var valid = new List<ModelKey>(candidates.Count);
        foreach (var candidate in candidates)
            if (!candidate.Provider.Contains('"') && !candidate.Model.Contains('"'))
                valid.Add(candidate);
        if (valid.Count == 0) return 0;

        var selects = string.Join(", ", Enumerable.Range(0, valid.Count).Select(i => $"json_extract(b, ?{i + 2})"));
        var sql = $"select {selects} from (select json_extract(value, '$.body') as b from kv where key = ?1)";
        long foundLimit = 0;
        // The legacy catalogue's body may be stored as an object or as JSON text; json_extract of it is JSON text either way.
        var ok = Sqlite.Query(db, sql,
            s =>
            {
                Sqlite.Bind(s, 1, entry.Stamp.Key);
                for (var i = 0; i < valid.Count; i++)
                    Sqlite.Bind(s, i + 2, $"$.\"{valid[i].Provider}\".models.\"{valid[i].Model}\".limit.context");
            },
            s =>
            {
                for (var i = 0; i < valid.Count; i++)
                {
                    if (Sqlite.Long(s, i) is long value && value > 0)
                    {
                        foundLimit = value;
                        break;
                    }
                }
            });
        if (!ok) { complete = false; return 0; }
        return foundLimit;
    }

    private static bool TryParseCatalogVersion(string? key, out int version)
    {
        version = 0;
        const string prefix = "models-dev:v";
        const string suffix = ":catalog";
        if (key is null || key.Length <= prefix.Length + suffix.Length
            || !key.StartsWith(prefix, StringComparison.Ordinal)
            || !key.EndsWith(suffix, StringComparison.Ordinal))
            return false;
        var span = key.AsSpan(prefix.Length, key.Length - prefix.Length - suffix.Length);
        foreach (var ch in span)
            if (ch is < '0' or > '9') return false;
        return int.TryParse(span, System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out version);
    }

    // Null on SQLite failure, corrupt/oversized payload, or invalid JSON (never cached in _compressedCatalog).
    private static Dictionary<ModelKey, long>? LoadCompressedCatalog(IntPtr db, string key)
    {
        string? base64 = null;
        var ok = Sqlite.Query(db, "select json_extract(value, '$.base') from kv where key = ?1",
            s => Sqlite.Bind(s, 1, key),
            s => base64 = Sqlite.Text(s, 0));
        if (!ok || string.IsNullOrWhiteSpace(base64)) return null;

        try
        {
            var compressed = Convert.FromBase64String(base64);
            using var input = new MemoryStream(compressed, writable: false);
            using var gzip = new GZipStream(input, CompressionMode.Decompress);
            using var output = new MemoryStream();
            var buffer = new byte[16 * 1024];
            int bytesRead;
            while ((bytesRead = gzip.Read(buffer, 0, buffer.Length)) > 0)
            {
                if (output.Length + bytesRead > MaxCatalogBytes) return null;
                output.Write(buffer, 0, bytesRead);
            }
            output.Position = 0;
            using var doc = JsonDocument.Parse(output);
            return ParseCatalogLimits(doc.RootElement);
        }
        catch (Exception e) when (e is FormatException or InvalidDataException or IOException or JsonException or InvalidOperationException)
        {
            return null;
        }
    }

    private static Dictionary<ModelKey, long>? ParseCatalogLimits(JsonElement root)
    {
        var limits = new Dictionary<ModelKey, long>();
        if (root.ValueKind == JsonValueKind.Array)
        {
            foreach (var entry in root.EnumerateArray())
            {
                if (entry.ValueKind != JsonValueKind.Object) continue;
                string? infoProvider = null;
                if (entry.TryGetProperty("info", out var info) && info.ValueKind == JsonValueKind.Object)
                    infoProvider = ReadNonEmptyString(info, "id");
                infoProvider ??= ReadNonEmptyString(entry, "id");
                if (entry.TryGetProperty("models", out var modelsEl))
                    CollectCatalogModels(modelsEl, infoProvider, limits);
            }
            return limits;
        }
        if (root.ValueKind == JsonValueKind.Object)
        {
            foreach (var providerProp in root.EnumerateObject())
            {
                if (providerProp.Value.ValueKind != JsonValueKind.Object) continue;
                string? defaultProvider = null;
                if (providerProp.Value.TryGetProperty("info", out var info) && info.ValueKind == JsonValueKind.Object)
                    defaultProvider = ReadNonEmptyString(info, "id");
                defaultProvider ??= ReadNonEmptyString(providerProp.Value, "id")
                    ?? (!string.IsNullOrEmpty(providerProp.Name) ? providerProp.Name : null);
                if (providerProp.Value.TryGetProperty("models", out var modelsEl))
                    CollectCatalogModels(modelsEl, defaultProvider, limits);
            }
            return limits;
        }
        return null;
    }

    private static void CollectCatalogModels(JsonElement modelsEl, string? defaultProvider, Dictionary<ModelKey, long> limits)
    {
        if (modelsEl.ValueKind == JsonValueKind.Array)
        {
            foreach (var modelEl in modelsEl.EnumerateArray())
            {
                if (modelEl.ValueKind != JsonValueKind.Object) continue;
                var provider = ReadNonEmptyString(modelEl, "providerID") ?? defaultProvider;
                var modelId = ReadNonEmptyString(modelEl, "id") ?? ReadNonEmptyString(modelEl, "modelID");
                if (provider is { Length: > 0 } && modelId is { Length: > 0 } && TryReadContextLimit(modelEl, out var ctx))
                    limits[new ModelKey(provider, modelId)] = ctx;
            }
        }
        else if (modelsEl.ValueKind == JsonValueKind.Object)
        {
            foreach (var modelProp in modelsEl.EnumerateObject())
            {
                if (modelProp.Value.ValueKind != JsonValueKind.Object) continue;
                var provider = ReadNonEmptyString(modelProp.Value, "providerID") ?? defaultProvider;
                if (provider is not { Length: > 0 } || !TryReadContextLimit(modelProp.Value, out var ctx)) continue;
                var explicitId = ReadNonEmptyString(modelProp.Value, "id") ?? ReadNonEmptyString(modelProp.Value, "modelID");
                if (!string.IsNullOrEmpty(modelProp.Name))
                    limits[new ModelKey(provider, modelProp.Name)] = ctx;
                if (explicitId is { Length: > 0 } && !string.Equals(explicitId, modelProp.Name, StringComparison.Ordinal))
                    limits[new ModelKey(provider, explicitId)] = ctx;
            }
        }
    }

    private static string? ReadNonEmptyString(JsonElement obj, string property) =>
        obj.TryGetProperty(property, out var el) && el.ValueKind == JsonValueKind.String
        && el.GetString() is { Length: > 0 } text ? text : null;

    private static bool TryReadContextLimit(JsonElement obj, out long context)
    {
        context = 0;
        return obj.TryGetProperty("limit", out var limitEl) && limitEl.ValueKind == JsonValueKind.Object
            && limitEl.TryGetProperty("context", out var ctxEl) && ctxEl.ValueKind == JsonValueKind.Number
            && ctxEl.TryGetInt64(out context) && context > 0;
    }

    private static string? WindowText(IntPtr handle)
    {
        var text = new StringBuilder(1024);
        return GetWindowText(handle, text, text.Capacity) > 0 ? text.ToString() : null;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetWindowText(IntPtr windowHandle, StringBuilder text, int maximumCount);

    // Windows' own SQLite (winsqlite3.dll), as CodexThreadTitles uses it. Writing is only for the checks' made-up databases.
    internal static class Sqlite
    {
        private const int Ok = 0, Row = 100, Done = 101, OpenReadOnly = 0x1, OpenReadWrite = 0x2, OpenCreate = 0x4, Null = 5;
        private static readonly IntPtr Transient = new(-1);

        public static IntPtr Open(string path, bool write = false)
        {
            if (sqlite3_open_v2(Utf8(path), out var db, write ? OpenReadWrite | OpenCreate : OpenReadOnly, IntPtr.Zero) != Ok)
            {
                if (db != IntPtr.Zero) sqlite3_close_v2(db);
                return IntPtr.Zero;
            }
            sqlite3_busy_timeout(db, 200);
            return db;
        }

        public static void Close(IntPtr db) => sqlite3_close_v2(db);

        public static bool Execute(IntPtr db, string sql) => sqlite3_exec(db, Utf8(sql), IntPtr.Zero, IntPtr.Zero, IntPtr.Zero) == Ok;

        // Runs one statement; false when it could not be prepared or stopped before its end.
        public static bool Query(IntPtr db, string sql, Action<IntPtr>? bind, Action<IntPtr> row)
        {
            if (sqlite3_prepare_v2(db, Utf8(sql), -1, out var statement, IntPtr.Zero) != Ok) return false;
            try
            {
                bind?.Invoke(statement);
                int step;
                while ((step = sqlite3_step(statement)) == Row) row(statement);
                return step == Done;
            }
            finally { sqlite3_finalize(statement); }
        }

        public static void Bind(IntPtr statement, int index, string text) => sqlite3_bind_text(statement, index, Utf8(text), -1, Transient);
        public static void Bind(IntPtr statement, int index, long value) => sqlite3_bind_int64(statement, index, value);
        public static long? Long(IntPtr statement, int column) =>
            sqlite3_column_type(statement, column) == Null ? null : sqlite3_column_int64(statement, column);
        public static string? Text(IntPtr statement, int column) =>
            sqlite3_column_type(statement, column) == Null ? null : Marshal.PtrToStringUTF8(sqlite3_column_text(statement, column));
        public static byte[] Blob(IntPtr statement, int column)
        {
            var at = sqlite3_column_blob(statement, column);
            var size = sqlite3_column_bytes(statement, column);
            if (at == IntPtr.Zero || size <= 0) return [];
            var bytes = new byte[size];
            Marshal.Copy(at, bytes, 0, size);
            return bytes;
        }
        public static void Bind(IntPtr statement, int index, byte[] blob) => sqlite3_bind_blob(statement, index, blob, blob.Length, Transient);

        private static byte[] Utf8(string text) => Encoding.UTF8.GetBytes(text + "\0");

        [DllImport("winsqlite3.dll")] private static extern int sqlite3_open_v2(byte[] filename, out IntPtr db, int flags, IntPtr vfs);
        [DllImport("winsqlite3.dll")] private static extern int sqlite3_busy_timeout(IntPtr db, int ms);
        [DllImport("winsqlite3.dll")] private static extern int sqlite3_exec(IntPtr db, byte[] sql, IntPtr callback, IntPtr argument, IntPtr error);
        [DllImport("winsqlite3.dll")] private static extern int sqlite3_prepare_v2(IntPtr db, byte[] sql, int bytes, out IntPtr statement, IntPtr tail);
        [DllImport("winsqlite3.dll")] private static extern int sqlite3_bind_text(IntPtr statement, int index, byte[] text, int bytes, IntPtr destructor);
        [DllImport("winsqlite3.dll")] private static extern int sqlite3_bind_int64(IntPtr statement, int index, long value);
        [DllImport("winsqlite3.dll")] private static extern int sqlite3_step(IntPtr statement);
        [DllImport("winsqlite3.dll")] private static extern int sqlite3_column_type(IntPtr statement, int column);
        [DllImport("winsqlite3.dll")] private static extern long sqlite3_column_int64(IntPtr statement, int column);
        [DllImport("winsqlite3.dll")] private static extern IntPtr sqlite3_column_text(IntPtr statement, int column);
        [DllImport("winsqlite3.dll")] private static extern IntPtr sqlite3_column_blob(IntPtr statement, int column);
        [DllImport("winsqlite3.dll")] private static extern int sqlite3_column_bytes(IntPtr statement, int column);
        [DllImport("winsqlite3.dll")] private static extern int sqlite3_bind_blob(IntPtr statement, int index, byte[] blob, int bytes, IntPtr destructor);
        [DllImport("winsqlite3.dll")] private static extern int sqlite3_finalize(IntPtr statement);
        [DllImport("winsqlite3.dll")] private static extern int sqlite3_close_v2(IntPtr db);
    }
}
