using System.Runtime.InteropServices;
using System.Text;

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
        // "completed". A request that never answered (no first piece and no output) adds nothing to 생성.
        static long End(OpenCodeRow r) => r.Streamed ?? r.Completed!.Value;
        var timed = requests.Where(r => r.Created is not null).ToArray();
        double? modelSeconds = timed.Length == requests.Length && timed.Length > 0
            ? timed.Sum(r => Math.Max(0, End(r) - r.Created!.Value)) / 1000.0 : null;
        var generating = requests.Where(r => r.FirstToken is not null || r.Output + r.Reasoning > 0).ToArray();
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
            ModelRequests = requests.Length,
            ModelNote = requests.Length == 0 ? null : modelSeconds is null ? "요청 시작 시각 없음" : null,
            PureSeconds = pureSeconds,
            PureNote = generating.Length == 0 ? null : pureSeconds is null ? "첫 응답 시각 없음" : null
        };
    }
}

// Where OpenCode's automatic compaction starts (user, 2026-11-16: the ring's 100% is that point, as Claude's is).
// From the global config (~/.config/opencode/opencode.json, else opencode.jsonc), its "compaction" object only:
// "buffer" is the room kept free, a share ("1%" to "99%") or tokens; unset, or tokens at least the window, keep 15%
// and at least 16k free; "auto": false means no automatic compaction, so the whole window (opencode.ai/docs/compaction).
// A project's own config is not read.
internal static class OpenCodeCompaction
{
    internal readonly record struct Setting(bool Auto, double? Share, long? Tokens);
    internal static readonly Setting Default = new(true, null, null);
    private static readonly object Gate = new();
    private static (string Path, DateTime Written, Setting Value)? _cached;

    internal static string DefaultDirectory => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".config", "opencode");

    // Read again only when the file is written.
    internal static Setting Current(string directory)
    {
        foreach (var name in new[] { "opencode.json", "opencode.jsonc" })
        {
            var path = Path.Combine(directory, name);
            try
            {
                if (!File.Exists(path)) continue;
                var written = File.GetLastWriteTimeUtc(path);
                lock (Gate)
                {
                    if (_cached is { } c && c.Path == path && c.Written == written) return c.Value;
                    var value = Parse(File.ReadAllText(path));
                    _cached = (path, written, value);
                    return value;
                }
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return _cached?.Value ?? Default; }
        }
        return Default;
    }

    internal static Setting Parse(string json)
    {
        try
        {
            using var document = System.Text.Json.JsonDocument.Parse(json,
                new System.Text.Json.JsonDocumentOptions { CommentHandling = System.Text.Json.JsonCommentHandling.Skip, AllowTrailingCommas = true });
            if (document.RootElement.ValueKind != System.Text.Json.JsonValueKind.Object
                || !document.RootElement.TryGetProperty("compaction", out var c) || c.ValueKind != System.Text.Json.JsonValueKind.Object) return Default;
            var auto = !(c.TryGetProperty("auto", out var a) && a.ValueKind == System.Text.Json.JsonValueKind.False);
            if (c.TryGetProperty("buffer", out var b))
            {
                if (b.ValueKind == System.Text.Json.JsonValueKind.String && b.GetString() is { } text && text.Trim() is var share && share.EndsWith('%')
                    && double.TryParse(share[..^1], System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var percent)
                    && percent is >= 1 and <= 99)
                    return new(auto, percent / 100, null);
                if (b.ValueKind == System.Text.Json.JsonValueKind.Number && b.TryGetInt64(out var tokens) && tokens > 0)
                    return new(auto, null, tokens);
            }
            return new(auto, null, null);
        }
        catch (System.Text.Json.JsonException) { return Default; }
    }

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
    // Keeps OpenCode's route and session versions apart from Claude's and the Codex monitors'.
    private const long RouteVersionBase = 1L << 42;
    private const long SessionVersionBase = -(1L << 41);
    private const string Catalog = "models-dev:v2:catalog";

    private readonly string _database;
    private string? _sessionId;
    private long _version;
    // The shown session's rows by seq, and the newest time_updated among them: a poll reads only what changed since.
    private readonly Dictionary<long, OpenCodeRow> _rows = new();
    private string? _rowsSession;
    private long _rowsUpdated;
    private (long Count, long Updated) _probe;
    private TokenSnapshot? _snapshot;
    private readonly Dictionary<string, (long Limit, DateTime At)> _limits = new(StringComparer.Ordinal);
    private readonly string _configDirectory;
    private OpenCodeCompaction.Setting? _compaction;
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
        {

            (long Count, long Updated) probe = (0, 0);
            Sqlite.Query(db, "select count(*), coalesce(max(time_updated), 0) from session_message where session_id = ?1",
                s => Sqlite.Bind(s, 1, id), s => probe = (Sqlite.Long(s, 0) ?? 0, Sqlite.Long(s, 1) ?? 0));
            // A changed compaction setting moves the ring without a new row.
            var compaction = OpenCodeCompaction.Current(_configDirectory);
            if (_rowsSession == id && probe == _probe && _snapshot is not null && _compaction == compaction) return (id, _snapshot, null);
            _compaction = compaction;
            // Another chat, or rows taken away (a revert): read the chat again from its start.
            if (_rowsSession != id || probe.Count < _probe.Count) { _rows.Clear(); _rowsUpdated = 0; _rowsSession = id; }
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
            if (!done) { _probe = default; return (null, null, "OpenCode 기록 읽기 대기"); }
            _rowsUpdated = newest;

            var read = OpenCodeTurns.Read(_rows.Values.OrderBy(r => r.Seq).ToArray());
            var limit = Limit(db, read.Provider, read.Model);
            // The ring and its note count to where automatic compaction starts, as Claude's do.
            var point = OpenCodeCompaction.Point(limit, compaction);
            var t = read.Turn;
            _snapshot = new TokenSnapshot(id, _database, t?.Total ?? 0, t?.Input ?? 0, t?.Cached ?? 0, t?.Output ?? 0, 0,
                read.Context, limit, DateTime.UtcNow)
            {
                Turn = t, ThreadTitle = title, App = HostApp.OpenCode, History = new TurnHistory(read.Recent),
                ContextFill = point > 0 && read.Context > 0 ? (double)read.Context / point : null,
                RingNote = point > 0 ? ContextUsage.Note(read.Model, point) : null
            };
            return (id, _snapshot, null);
        }
    }

    // The model's context window from the models.dev catalogue OpenCode keeps in its own kv table; 0 when it is not there.
    private long Limit(IntPtr db, string? provider, string? model)
    {
        if (provider is null || model is null || provider.Contains('"') || model.Contains('"')) return 0;
        var key = provider + "/" + model;
        if (_limits.TryGetValue(key, out var known) && DateTime.UtcNow - known.At < TimeSpan.FromHours(1)) return known.Limit;
        long limit = 0;
        // The catalogue's body may be stored as an object or as JSON text; json_extract of it is JSON text either way.
        Sqlite.Query(db, "select json_extract(json_extract(value, '$.body'), ?1) from kv where key = ?2",
            s => { Sqlite.Bind(s, 1, $"$.\"{provider}\".models.\"{model}\".limit.context"); Sqlite.Bind(s, 2, Catalog); },
            s => limit = Sqlite.Long(s, 0) ?? 0);
        _limits[key] = (limit, DateTime.UtcNow);
        return limit;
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
