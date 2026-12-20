// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

using System.Globalization;
using System.Net.Http;
using System.Text;
using System.Text.Json;

namespace TokenOverlay;

// Antigravity chats compacted before Gemini's cache goes cold (user, 2026-12-03: "식기 전에 압축되게", "직접 조작해도 됨",
// then picked "앱 내부 서버로 직접" and 10 minutes). Gemini's implicit cache is best effort with no kept time; on this PC's
// chats a request after more than 20 quiet minutes read nothing from cache (0 of 7), after 3–20 minutes 65–78% did.
// So a chat whose context is at least 300k, whose last turn ended in an answer, with nothing still running and 10 quiet
// minutes, gets Antigravity's own /compact while its cache is likely warm (the compaction request itself then reads the
// chat from cache). Past 20 quiet minutes it is left alone: the cache is likely gone and a cold compaction was judged not
// worth it. Sent the way the app's slash menu sends it: SendUserCascadeMessage carrying the compact command item, to
// Antigravity's local language server (port and CSRF token from the newest daemon/hub_*.json; the token only ever goes in
// the header). No window is touched, so it works for chats not on screen too. A compaction ends in a checkpoint step
// (type 23); a chat whose newest step is one has nothing to do. Tried on a throwaway chat 2026-12-03 00:16: 200 {}, a
// checkpoint step, no extra answer, and the app showed the compact chip like its own.
internal sealed class AntigravityCompactor : IDisposable
{
    internal const long At = 300_000;
    internal static readonly TimeSpan Quiet = TimeSpan.FromMinutes(10);
    internal static readonly TimeSpan Late = TimeSpan.FromMinutes(20);
    internal const int Checkpoint = 23;
    internal static readonly TimeSpan HistoryRetention = TimeSpan.FromHours(24);
    internal const int HistoryMaxEntries = 500;
    private static readonly TimeSpan Every = TimeSpan.FromMinutes(1);
    private const string Method = "exa.language_server_pb.LanguageServerService/SendUserCascadeMessage";
    private const string Body = "{{\"cascadeId\":{0},\"items\":[{{\"item\":{{\"slashCommand\":{{\"info\":"
        + "{{\"name\":\"compact\",\"type\":\"SLASH_COMMAND_TYPE_SYSTEM\",\"icon\":\"collapse_all\"}}}}}}}}]}}";
    private static readonly HttpClient Client = new() { Timeout = TimeSpan.FromSeconds(20) };

    private readonly string _home;
    private readonly Func<string, string>? _customSend;
    private System.Threading.Timer? _timer;
    private int _busy;
    private volatile bool _enabled = true;
    // Per chat, its newest step when a compaction was sent: one try per quiet spell, a failed one is not repeated.
    internal readonly Dictionary<string, (long NewestIdx, DateTimeOffset At)> _sent = new(StringComparer.Ordinal);
    // Per chat, its newest step when "no server file" was logged: avoids log spam while still retrying if the server appears.
    internal readonly Dictionary<string, (long NewestIdx, DateTimeOffset At)> _noServerLogged = new(StringComparer.Ordinal);

    public AntigravityCompactor(string? home = null) : this(home, null) { }

    internal AntigravityCompactor(string? home, Func<string, string>? send)
    {
        _home = home ?? AntigravitySource.DefaultHome;
        _customSend = send;
    }

    // The tray menu's switch (settings, on by default); off, the scan reads and sends nothing.
    public bool Enabled { get => _enabled; set => _enabled = value; }

    public void Start() => _timer ??= new System.Threading.Timer(_ => Scan(), null, TimeSpan.FromSeconds(40), Every);

    public void Dispose() => _timer?.Dispose();

    // What a chat's newest steps say: the newest step's type and index, when the chat last moved, and whether its last
    // input was answered (a model request after it).
    internal readonly record struct Tail(long NewestIdx, int NewestType, long LastAtMs, bool Answered);

    internal static Tail? TailOf(IReadOnlyList<AntigravityStep> newestFirst)
    {
        if (newestFirst.Count == 0) return null;
        long last = 0;
        var answered = false;
        var seenInput = false;
        foreach (var step in newestFirst)
        {
            var m = step.Metadata.AsSpan();
            foreach (var f in new[] { 1, 6, 7, 8 })
                if (AntigravityProto.Time(m, f) is long t && t > last) last = t;
            if (seenInput) continue;
            if (step.Type == AntigravitySteps.PlannerResponse) answered = true;
            else if (step.Type == AntigravitySteps.UserInput) seenInput = true;
        }
        return new Tail(newestFirst[0].Index, newestFirst[0].Type, last, answered);
    }

    // Whether a chat is due: idle with nothing left running, its last input answered, not already a checkpoint, its
    // context at least 300k, and quiet for 10 to 20 minutes.
    internal static bool Due(string? status, bool notFullyIdle, Tail tail, long context, DateTimeOffset now)
    {
        if (status != "CASCADE_RUN_STATUS_IDLE" || notFullyIdle) return false;
        if (tail.NewestType == Checkpoint || !tail.Answered || tail.LastAtMs <= 0 || context < At) return false;
        var quiet = now - DateTimeOffset.FromUnixTimeMilliseconds(tail.LastAtMs);
        return quiet >= Quiet && quiet < Late;
    }

    internal static string RequestBody(string conversationId) =>
        string.Format(CultureInfo.InvariantCulture, Body, JsonSerializer.Serialize(conversationId));

    public void Scan() => Scan(DateTimeOffset.UtcNow);

    internal void Scan(DateTimeOffset now)
    {
        if (!Enabled || Interlocked.Exchange(ref _busy, 1) != 0) return;
        try
        {
            foreach (var (id, status, notFullyIdle) in Candidates(now))
            {
                if (!Enabled) break;
                // The context (a read of the newest gen row, up to a few MB) only once all else says due.
                var read = ReadChat(id, tail => Due(status, notFullyIdle, tail, long.MaxValue, now));
                if (read is not { } chat) continue;
                if (!Due(status, notFullyIdle, chat.Tail, chat.Context, now)) continue;
                if (_sent.TryGetValue(id, out var at) && at.NewestIdx == chat.Tail.NewestIdx) continue;
                if (!Enabled) break;
                var quiet = (now - DateTimeOffset.FromUnixTimeMilliseconds(chat.Tail.LastAtMs)).TotalMinutes;
                var result = _customSend is not null ? _customSend(id) : Send(id);
                if (result == "no server file")
                {
                    if (!_noServerLogged.TryGetValue(id, out var loggedAt) || loggedAt.NewestIdx != chat.Tail.NewestIdx)
                    {
                        _noServerLogged[id] = (chat.Tail.NewestIdx, now);
                        DiagnosticLog.Info("antigravity-compact",
                            $"{Short(id)} context {chat.Context} quiet {quiet:0.0} min → {result}");
                    }
                    continue;
                }
                _noServerLogged.Remove(id);
                _sent[id] = (chat.Tail.NewestIdx, now);
                DiagnosticLog.Info("antigravity-compact",
                    $"{Short(id)} context {chat.Context} quiet {quiet:0.0} min → {result}");
            }
        }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException or IOException or UnauthorizedAccessException)
        {
            DiagnosticLog.Info("antigravity-compact", "scan skipped: " + e.GetType().Name);
        }
        finally
        {
            PruneHistory(now);
            Volatile.Write(ref _busy, 0);
        }
    }

    internal void PruneHistory(DateTimeOffset now)
    {
        Prune(_sent, now);
        Prune(_noServerLogged, now);
    }

    private static void Prune(Dictionary<string, (long NewestIdx, DateTimeOffset At)> map, DateTimeOffset now)
    {
        foreach (var key in map.Where(kv => now - kv.Value.At > HistoryRetention).Select(kv => kv.Key).ToArray())
            map.Remove(key);
        if (map.Count <= HistoryMaxEntries) return;
        var excess = map.Count - HistoryMaxEntries;
        foreach (var key in map.OrderBy(kv => kv.Value.At).Take(excess).Select(kv => kv.Key).ToArray())
            map.Remove(key);
    }

    // For --antigravity-compact-probe: each recent chat's reading and verdict, nothing sent.
    internal object Inspect()
    {
        var now = DateTimeOffset.UtcNow;
        return Candidates(now).Select(c =>
        {
            var chat = ReadChat(c.Id, _ => true);
            return new
            {
                Id = Short(c.Id), c.Status, c.NotFullyIdle, chat?.Tail.NewestType, chat?.Tail.Answered, Context = chat?.Context,
                QuietMinutes = chat is { } x ? Math.Round((now - DateTimeOffset.FromUnixTimeMilliseconds(x.Tail.LastAtMs)).TotalMinutes, 1) : (double?)null,
                Due = chat is { } y && Due(c.Status, c.NotFullyIdle, y.Tail, y.Context, now),
                Server = Hub() is { Port: > 0 }
            };
        }).ToArray();
    }

    private static string Short(string id) => id.Length > 8 ? id[..8] : id;

    // App chats (not the CLI's, not sub-agents') that changed within the last half hour.
    private List<(string Id, string? Status, bool NotFullyIdle)> Candidates(DateTimeOffset now)
    {
        var found = new List<(string, string?, bool)>();
        var summaries = Path.Combine(_home, "conversation_summaries.db");
        if (!File.Exists(summaries)) return found;
        var handle = OpenCodeSource.Sqlite.Open(summaries);
        if (handle == IntPtr.Zero) return found;
        try
        {
            OpenCodeSource.Sqlite.Query(handle,
                "select conversation_id, status, not_fully_idle, last_modified_time from conversation_summaries"
                + " where source <> ?1 and agent_name = '' and coalesce(parent_conversation_id, '') = ''",
                s => OpenCodeSource.Sqlite.Bind(s, 1, AntigravitySource.CliSource),
                s =>
                {
                    if (OpenCodeSource.Sqlite.Text(s, 0) is not { Length: > 0 } id) return;
                    if (!DateTimeOffset.TryParse(OpenCodeSource.Sqlite.Text(s, 3), CultureInfo.InvariantCulture,
                            DateTimeStyles.AssumeUniversal, out var changed) || now - changed > Late + Quiet) return;
                    found.Add((id, OpenCodeSource.Sqlite.Text(s, 1), (OpenCodeSource.Sqlite.Long(s, 2) ?? 0) != 0));
                });
        }
        finally { OpenCodeSource.Sqlite.Close(handle); }
        return found;
    }

    // A chat's tail and context, read whatever it says (PaseoCompactor reads the agy CLI's chats through a compactor whose
    // home is the CLI's store; nothing is sent from there).
    internal (Tail Tail, long Context)? ReadChat(string id) => ReadChat(id, _ => true);

    // A chat's newest steps and its context: Antigravity's own count from the newest gen row (what the ring shows), or
    // the last request's input and cache when that row has none.
    private (Tail Tail, long Context)? ReadChat(string id, Func<Tail, bool> worth)
    {
        var database = Path.Combine(_home, "conversations", id + ".db");
        if (!File.Exists(database)) return null;
        var handle = OpenCodeSource.Sqlite.Open(database);
        if (handle == IntPtr.Zero) return null;
        try
        {
            var steps = new List<AntigravityStep>();
            if (!OpenCodeSource.Sqlite.Query(handle, "select idx, step_type, metadata from steps order by idx desc limit 250", null,
                    s => steps.Add(new AntigravityStep(OpenCodeSource.Sqlite.Long(s, 0) ?? 0, (int)(OpenCodeSource.Sqlite.Long(s, 1) ?? 0),
                        OpenCodeSource.Sqlite.Blob(s, 2)))))
                return null;
            if (steps.Count > 0 && !steps.Any(s => s.Type is AntigravitySteps.UserInput or AntigravitySteps.PlannerResponse))
            {
                var oldestIdx = steps[^1].Index;
                OpenCodeSource.Sqlite.Query(handle,
                    "select idx, step_type, metadata from steps where idx < ?1 and step_type in (?2, ?3) order by idx desc limit 1",
                    s =>
                    {
                        OpenCodeSource.Sqlite.Bind(s, 1, oldestIdx);
                        OpenCodeSource.Sqlite.Bind(s, 2, AntigravitySteps.UserInput);
                        OpenCodeSource.Sqlite.Bind(s, 3, AntigravitySteps.PlannerResponse);
                    },
                    s => steps.Add(new AntigravityStep(OpenCodeSource.Sqlite.Long(s, 0) ?? 0, (int)(OpenCodeSource.Sqlite.Long(s, 1) ?? 0),
                        OpenCodeSource.Sqlite.Blob(s, 2))));
            }
            if (TailOf(steps) is not { } tail || !worth(tail)) return null;
            long context = 0;
            OpenCodeSource.Sqlite.Query(handle, "select data from gen_metadata order by idx desc limit 1", null,
                s => context = AntigravitySource.ContextIn(OpenCodeSource.Sqlite.Blob(s, 0)) ?? 0);
            if (context <= 0)
            {
                var last = steps.FirstOrDefault(s => s.Type == AntigravitySteps.PlannerResponse);
                if (last.Metadata is { } meta)
                {
                    var usage = AntigravityProto.Field(meta, 9);
                    context = (AntigravityProto.Number(usage, 2) ?? 0) + (AntigravityProto.Number(usage, 4) ?? 0)
                        + (AntigravityProto.Number(usage, 5) ?? 0);
                }
            }
            return (tail, context);
        }
        finally { OpenCodeSource.Sqlite.Close(handle); }
    }

    // The compact command to the local server; returns what came back (status code or the failure's kind), never the token.
    private string Send(string conversationId)
    {
        var hub = Hub();
        if (hub is not { } h) return "no server file";
        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Post, $"http://127.0.0.1:{h.Port}/{Method}")
            {
                Content = new StringContent(RequestBody(conversationId), Encoding.UTF8, "application/json")
            };
            request.Headers.Add("Connect-Protocol-Version", "1");
            request.Headers.Add("x-antigravity-csrf-token", h.Token);
            using var response = Client.Send(request);
            return "HTTP " + (int)response.StatusCode;
        }
        catch (Exception e) when (e is HttpRequestException or TaskCanceledException or IOException or UriFormatException)
        {
            return e.GetType().Name;
        }
    }

    private (int Port, string Token)? Hub() => Hub(_home);

    // The running server's http port and CSRF token, from the newest hub file (also used by the limits reader).
    internal static (int Port, string Token)? Hub(string home)
    {
        var folder = Path.Combine(home, "daemon");
        if (!Directory.Exists(folder)) return null;
        try
        {
            var newest = new DirectoryInfo(folder).GetFiles("hub_*.json").OrderByDescending(f => f.LastWriteTimeUtc).FirstOrDefault();
            if (newest is null) return null;
            using var doc = JsonDocument.Parse(File.ReadAllText(newest.FullName));
            var root = doc.RootElement;
            return root.ValueKind == JsonValueKind.Object
                && root.TryGetProperty("httpPort", out var p) && p.ValueKind == JsonValueKind.Number && p.TryGetInt32(out var port) && port is > 0 and <= 65535
                && root.TryGetProperty("csrfToken", out var t) && t.ValueKind == JsonValueKind.String && t.GetString() is { Length: > 0 } token
                ? (port, token) : null;
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException or IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }
}
