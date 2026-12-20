// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

using System.Globalization;
using System.Text;
using System.Text.Json;

namespace TokenOverlay;

// One reading of the account's weekly percent: when, the percent, and when that week ends.
// Local: logged with a request from one of the user's devices (so that device was busy right then);
// false for a reading asked from Codex in between, which says nothing about who was busy.
// Person: 0 for the user's own devices; 1, 2, … for a reading logged with another person's request (through the share).
// Weight: what the request logged with the reading spent, priced like the API (cached input a tenth, output eight
// times; CodexWeeklyMath.Weight); NaN when not known (a device on a version that does not share it).
internal readonly record struct CodexWeeklySample(long AtMs, int Percent, long ResetMs, bool Local = true, int Person = 0, double Weight = 0);
// The running week: when it started, the account's percent, and the part credited to this PC (together with the
// user's other devices sharing through Google Drive). ThisPcOnly: set when other devices share, this PC's part alone.
// People: other people's parts, person 1 first. Devices: the user's other devices by name with their parts of the rest
// of ThisPc (WeeklySplit.DeviceParts).
internal sealed record CodexWeek(long StartMs, long ResetMs, int Account, int ThisPc, int? ThisPcOnly = null, IReadOnlyList<int>? People = null,
    IReadOnlyList<(string Name, int Percent)>? Devices = null);

// How much of the account's Codex weekly percent was spent from this PC.
// Codex logs the percent with every request this PC sends, and the overlay also asks Codex for it about once
// a minute while this PC is busy (every ten minutes otherwise). A rise between two readings is credited to this
// PC when the two are close together and a request was logged in that stretch; any other rise was spent
// elsewhere (another device, or the web). Without the in-between readings a rise across a quiet stretch only
// shows up with this PC's next request, still as "elsewhere". Another device used during this PC's busy
// stretch is counted here too: the figure is an upper bound for this PC, and "elsewhere" a lower bound.
internal static class CodexWeeklyMath
{
    internal const long QuietMs = 15 * 60 * 1000;
    // The read percent trails real use a little: a rise may show up shortly after the request.
    internal const long LagMs = 2 * 60 * 1000;
    private const long WeekMs = 7L * 24 * 60 * 60 * 1000;
    // The same reset is reported a second apart now and then; a real new week moves it by hours or days.
    private const long SameResetMs = 60 * 60 * 1000;
    private const int DropReset = 5;

    // samples oldest first. Null when there is no reading for a week that is still running.
    // people: how many other people the samples name (Person 1 … people).
    // devices: how many of those, the last ones, are the user's own other devices. A rise while several of the user's
    // sides were busy is split by what each spent in that stretch (user, 2026-12-02: "토큰 비율로"), not all to this PC,
    // so every device shows the same split; evenly when one side's spend is not known.
    public static CodexWeek? Week(IReadOnlyList<CodexWeeklySample> samples, DateTimeOffset now, int people = 0, int devices = 0)
    {
        if (samples.Count == 0) return null;
        var reset = samples[^1].ResetMs;
        if (reset <= now.ToUnixTimeMilliseconds()) return null;
        var first = samples.Count - 1;
        while (first > 0 && Math.Abs(samples[first - 1].ResetMs - reset) < SameResetMs) first--;
        var logged = Enumerable.Range(0, people + 1)
            .Select(person => samples.Where(s => s.Local && s.Person == person).ToArray()).ToArray();
        var requests = logged.Select(list => list.Select(s => s.AtMs).ToArray()).ToArray();
        // The requests of a person logged in the stretch before a reading (a rise may show up a little after).
        (int From, int To) Within(int person, long from, long to)
        {
            var list = requests[person];
            var index = Array.BinarySearch(list, from - LagMs + 1);
            if (index < 0) index = ~index;
            var end = index;
            while (end < list.Length && list[end] <= to) end++;
            return (index, end);
        }
        bool Busy(int person, long from, long to) => Within(person, from, to) is var (a, b) && b > a;
        bool Own(int person) => person == 0 || person > people - devices;
        // Who spent the rise up to reading i: the user's sides when any was busy (as before there were people), split
        // by their spend when several were; else the people who were, evenly. Null when nobody was busy.
        double[]? Shares(int i)
        {
            if (samples[i].AtMs - samples[i - 1].AtMs > QuietMs) return null;
            var busy = Enumerable.Range(0, people + 1).Where(person => Busy(person, samples[i - 1].AtMs, samples[i].AtMs)).ToArray();
            if (busy.Length == 0) return null;
            var shares = new double[people + 1];
            var own = busy.Where(Own).ToArray();
            if (own.Length == 0) { foreach (var person in busy) shares[person] = 1.0 / busy.Length; return shares; }
            var spent = own.Select(person => Within(person, samples[i - 1].AtMs, samples[i].AtMs) is var (a, b)
                ? logged[person][a..b].Sum(s => s.Weight) : 0).ToArray();
            var total = spent.Sum();
            for (var k = 0; k < own.Length; k++)
                shares[own[k]] = double.IsNaN(total) || total <= 0 ? 1.0 / own.Length : spent[k] / total;
            return shares;
        }
        var credit = new double[people + 1];
        void Credit(double amount, int i)
        {
            if (amount > 0 && Shares(i) is { } shares)
                for (var person = 0; person <= people; person++) credit[person] += amount * shares[person];
        }
        // What the week's first reading already shows: this PC's only when this PC was busy right before it.
        if (first > 0) Credit(samples[first].Percent, first);
        var highest = samples[first].Percent;
        // Every reset seen so far (banked or for everyone) moved the end of the week; a clear drop without that
        // is taken as a reset too, starting the week at that reading. A point or two down is rounding noise.
        var start = reset - WeekMs;
        for (var i = first + 1; i < samples.Count; i++)
        {
            if (samples[i].Percent <= highest - DropReset)
            {
                // A low reading the next one takes back is a stale value, not a reset: a device logs the percent it
                // last knew with its first request after a pause (2026-12-02: the laptop's 50% at 22:00 after 56% at
                // 21:57 started a "new week" and handed it all 50%). Skipped; a drop on the last reading waits for the next.
                if (i + 1 >= samples.Count || samples[i + 1].Percent > highest - DropReset) continue;
                start = samples[i].AtMs;
                highest = samples[i].Percent;
                Array.Clear(credit);
                Credit(samples[i].Percent, i);
                continue;
            }
            var rise = samples[i].Percent - highest;
            if (rise <= 0) continue;
            Credit(rise, i);
            highest = samples[i].Percent;
        }
        return new CodexWeek(start, reset, highest, Math.Min((int)Math.Round(credit[0]), highest),
            People: people == 0 ? null : credit[1..].Select(c => (int)Math.Round(c)).ToArray());
    }

    // This PC / the user's other devices by name (or just "나" without them) / other people / "다른 곳", as WeeklySplit words it.
    public static string Line(CodexWeek week, WeeklySplit.Names? names = null, IReadOnlyList<string>? people = null) =>
        string.Create(CultureInfo.InvariantCulture,
            $"이번주 {WeeklySplit.Since(week.StartMs)}~ · {WeeklySplit.Text(week.Account, week.ThisPc, week.ThisPcOnly, names, WeeklyUsageMath.Parts(people, week.People), week.Devices)}");

    // A token_count line → its Codex weekly reading, or null. Other limits (per model, premium) are left out.
    // {"timestamp":"…","payload":{"type":"token_count","rate_limits":{"limit_id":"codex",
    //   "primary":{"used_percent":33.0,"window_minutes":10080,"resets_at":<s>},"secondary":null}}}
    public static CodexWeeklySample? ParseLine(string line)
    {
        try
        {
            using var doc = JsonDocument.Parse(line);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object
                || !root.TryGetProperty("payload", out var payload) || payload.ValueKind != JsonValueKind.Object
                || !payload.TryGetProperty("rate_limits", out var limits) || limits.ValueKind != JsonValueKind.Object
                || !limits.TryGetProperty("limit_id", out var id) || id.ValueKind != JsonValueKind.String || id.GetString() != "codex"
                || !root.TryGetProperty("timestamp", out var stamp) || stamp.ValueKind != JsonValueKind.String
                || !DateTimeOffset.TryParse(stamp.GetString(), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var at))
                return null;
            foreach (var name in new[] { "primary", "secondary" })
            {
                if (limits.TryGetProperty(name, out var window) && window.ValueKind == JsonValueKind.Object
                    && window.TryGetProperty("window_minutes", out var minutes) && minutes.ValueKind == JsonValueKind.Number
                    && minutes.GetInt64() == 7 * 24 * 60
                    && window.TryGetProperty("used_percent", out var used) && used.ValueKind == JsonValueKind.Number
                    && window.TryGetProperty("resets_at", out var resets) && resets.ValueKind == JsonValueKind.Number)
                    return new CodexWeeklySample(at.ToUnixTimeMilliseconds(), (int)Math.Round(used.GetDouble()), resets.GetInt64() * 1000,
                        Weight: payload.TryGetProperty("info", out var info) ? Weight(info) : 0);
            }
            return null;
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException or FormatException) { return null; }
    }

    // A request's spend from token_count's "info":{"last_token_usage":{"input_tokens","cached_input_tokens",
    // "output_tokens",…}}, priced like the API: cached input a tenth of the rest, output eight times (reasoning is in
    // output_tokens). Only a ratio between the user's devices, not a percent. 0 without usage (a line at a turn's start).
    internal static double Weight(JsonElement info)
    {
        if (info.ValueKind != JsonValueKind.Object || !info.TryGetProperty("last_token_usage", out var last) || last.ValueKind != JsonValueKind.Object)
            return 0;
        long N(string name) => last.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.Number && v.TryGetInt64(out var n) ? Math.Max(0, n) : 0;
        var cached = Math.Min(N("cached_input_tokens"), N("input_tokens"));
        return N("input_tokens") - cached + cached / 10.0 + 8.0 * N("output_tokens");
    }
}

// Reads the weekly readings out of this PC's Codex logs (read-only), off the UI thread, about once a minute,
// and asks Codex itself for the current percent in between (see CodexUsageApi). The first pass reads the last
// eight days of logs; later passes only what was added. The asked readings are kept in a small file of its own.
// accounts: which account Codex was on when (AccountBook). The user's week and what goes to the share leave out the
// readings taken while another account was in use; while one is, the footer is that account's week.
internal sealed class CodexWeeklyMonitor(IReadOnlyList<string> roots, Func<DriveShare?>? shareSource = null,
    Func<DateTimeOffset, UsageApiResult>? api = null, string? store = null, AccountBook? accounts = null) : IDisposable
{
    private bool Mine(long ms) => accounts?.IsMine(AccountBook.Codex, ms) ?? true;

    internal static string DefaultStorePath => Path.Combine(AppPaths.DataFolder, "codex-weekly.json");
    private static readonly TimeSpan Tick = TimeSpan.FromMinutes(1);
    private static readonly TimeSpan ApiActiveInterval = TimeSpan.FromSeconds(55);
    private static readonly TimeSpan ApiIdleInterval = TimeSpan.FromMinutes(10);
    private static readonly TimeSpan ApiBackoff = TimeSpan.FromMinutes(15);
    private static readonly TimeSpan ApiRetry = TimeSpan.FromMinutes(1);
    private static readonly TimeSpan ActiveWithin = TimeSpan.FromMinutes(3);
    private static readonly TimeSpan SaveInterval = TimeSpan.FromMinutes(5);
    private readonly object _loadGate = new();
    private readonly object _saveGate = new();
    private readonly object _sync = new();
    private readonly List<CodexWeeklySample> _apiSamples = new();
    private DateTimeOffset _apiNext;
    private int _apiResetVersion;
    private int _accountSwitchVersion;
    private bool _wasActive;
    private bool _apiEnabled = true;
    private bool _userSet;
    private string _apiStatus = "대기";
    // Reset credits the account can still use (banked resets), from the last reading; null = not known.
    private int? _resetCredits;
    private bool _loaded;
    private bool _dirty;
    private int _dirtyVersion;
    private DateTimeOffset _saved;
    private static readonly TimeSpan Kept = TimeSpan.FromDays(8);
    private static readonly byte[] Mark = Encoding.UTF8.GetBytes("\"rate_limits\"");
    private readonly Dictionary<string, long> _offsets = new(StringComparer.OrdinalIgnoreCase);
    // Keyed by (time, normalized rollout filename): moving a rollout to archived_sessions is idempotent, while distinct
    // sessions that record at the same millisecond still aggregate their weights.
    private readonly Dictionary<(long AtMs, string FileName), CodexWeeklySample> _samplesBySource = new();
    private volatile CodexWeeklySample[] _samples = [];
    private System.Threading.Timer? _timer;
    private int _busy;
    private volatile string? _footer;

    private DriveShare? _sharedTo;
    private (int Count, long LastAtMs, int LastPercent, ulong Hash, long WeightSum)? _sharedSignature;
    private int _sharedCount = -1;
    private bool _scanSucceeded;
    private bool _explicitAccountReset;

    public CodexWeeklyMonitor(string sessionRoot, Func<DriveShare?>? shareSource, AccountBook? accounts = null) : this(
        [sessionRoot, Path.Combine(Directory.GetParent(sessionRoot)?.FullName ?? sessionRoot, "archived_sessions")], shareSource,
        CodexUsageApi.Fetch, DefaultStorePath, accounts) { }

    private void MarkDirtyLocked()
    {
        _dirty = true;
        _dirtyVersion++;
    }

    // One-minute readings asked from Codex. Off: only the percent Codex logs with this PC's requests.
    public bool ApiEnabled { get { lock (_sync) return _apiEnabled; } }
    public string ApiStatus
    {
        get
        {
            lock (_sync) return _apiEnabled ? _apiStatus : "꺼짐 · 요청 기록에 남는 값만 사용";
        }
    }
    public void SetApiEnabled(bool value)
    {
        lock (_sync)
        {
            _apiEnabled = value;
            _userSet = true;
            _apiNext = DateTimeOffset.MinValue;
            _apiResetVersion++;
            MarkDirtyLocked();
        }
    }
    internal IReadOnlyList<CodexWeeklySample> ApiSamples { get { lock (_sync) return _apiSamples.ToArray(); } }
    // For bug reports: what the last pass wrote to the share and read from each other device there.
    internal string ShareNote { get; private set; } = "not read yet";

    // The list's bottom lines, or null while no week is known.
    public string? Footer => _footer;

    // The week of the account in use now (the user's own, or the other account's while that one is in), for the dock pills.
    internal CodexWeek? Current { get; private set; }
    internal IReadOnlyList<CodexWeeklySample> Samples => _samples;

    public void Start() => _timer ??= new System.Threading.Timer(_ => Refresh(), null, TimeSpan.FromSeconds(5), Tick);

    public void Dispose()
    {
        _timer?.Dispose(); _timer = null;
        if (Interlocked.CompareExchange(ref _busy, 1, 0) != 0) return;
        try { if (_loaded) Save(DateTimeOffset.UtcNow, force: true); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        finally { Interlocked.Exchange(ref _busy, 0); }
    }

    // Resets account-scoped readings and allows the next Update to clear any stale own Drive share file.
    public void ResetForAccountSwitch()
    {
        Load();
        lock (_sync)
        {
            _apiSamples.Clear();
            _resetCredits = null;
            Current = null;
            _footer = null;
            _sharedSignature = null;
            _sharedCount = -1;
            _explicitAccountReset = true;
            _apiNext = DateTimeOffset.MinValue;
            _apiResetVersion++;
            _accountSwitchVersion++;
            MarkDirtyLocked();
        }
        try { Save(DateTimeOffset.UtcNow, force: true); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    public void Refresh()
    {
        if (Interlocked.CompareExchange(ref _busy, 1, 0) != 0) return;
        try { Update(DateTimeOffset.UtcNow); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { DiagnosticLog.Change("codex-weekly-read", e.GetType().Name + ": " + e.Message); }
        // A timer thread must not end the overlay: anything else is logged for a bug report.
        catch (Exception e) { DiagnosticLog.Error("codex-weekly", e); }
        finally { Interlocked.Exchange(ref _busy, 0); }
    }

    internal void Update(DateTimeOffset now)
    {
        Load();
        var since = (now - Kept).UtcDateTime;
        var scanned = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var recentFile = false;
        var nowUtc = now.UtcDateTime;
        var primarySucceeded = false;
        for (var i = 0; i < roots.Count; i++)
        {
            var root = roots[i];
            if (string.IsNullOrWhiteSpace(root) || !Directory.Exists(root)) continue;
            try
            {
                foreach (var file in Directory.EnumerateFiles(root, "*.jsonl", SearchOption.AllDirectories))
                {
                    try
                    {
                        var written = File.GetLastWriteTimeUtc(file);
                        if (written < since) continue;
                        if (IsRecentWrite(written, nowUtc, ActiveWithin)) recentFile = true;
                        scanned.Add(file);
                        ScanFile(file);
                    }
                    catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
                }
                if (i == 0) primarySucceeded = true;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
        _scanSucceeded = primarySucceeded;
        // A file that went quiet (or was deleted) drops its read position; written again, it is read from the
        // start, which only finds the same readings again.
        if (primarySucceeded)
            foreach (var path in _offsets.Keys.Where(path => !scanned.Contains(path)).ToArray()) _offsets.Remove(path);
        var oldest = (now - Kept).ToUnixTimeMilliseconds();
        foreach (var key in _samplesBySource.Keys.Where(k => k.AtMs < oldest).ToArray()) _samplesBySource.Remove(key);
        var byTime = new SortedDictionary<long, CodexWeeklySample>();
        foreach (var sample in _samplesBySource.Values)
        {
            byTime[sample.AtMs] = byTime.TryGetValue(sample.AtMs, out var existing)
                ? existing with
                {
                    Percent = Math.Max(existing.Percent, sample.Percent),
                    ResetMs = Math.Max(existing.ResetMs, sample.ResetMs),
                    Weight = existing.Weight + sample.Weight
                }
                : sample;
        }
        var all = byTime.Values.ToArray();
        _samples = all;
        lock (_sync)
        {
            if (_apiSamples.RemoveAll(s => s.AtMs < oldest) > 0) MarkDirtyLocked();
        }
        // Asked as often while anyone is using Codex here: the answer is for the account in use.
        AskApi(now, all, recentFile);
        var own = all.Where(s => Mine(s.AtMs)).ToArray();
        var merged = new SortedDictionary<long, CodexWeeklySample>(own.ToDictionary(s => s.AtMs));
        CodexWeeklySample[] apiSamplesSnapshot;
        lock (_sync) apiSamplesSnapshot = _apiSamples.ToArray();
        foreach (var sample in apiSamplesSnapshot.Where(s => Mine(s.AtMs))) merged.TryAdd(sample.AtMs, sample);
        // The same time line where only this PC's requests count as busy: this PC's part alone.
        var alone = new SortedDictionary<long, CodexWeeklySample>(merged);
        var mine = false;
        var people = new List<string>();
        // The user's other devices by shown name, each with its readings: in the second time line each one is busy
        // with its own requests, after other people.
        var devices = new Dictionary<string, List<CodexWeeklySample>>(StringComparer.OrdinalIgnoreCase);
        var share = shareSource?.Invoke();
        bool explicitReset;
        int sharedCount;
        (int Count, long LastAtMs, int LastPercent, ulong Hash, long WeightSum)? sharedSignature;
        int capturedAccountVersion;
        lock (_sync)
        {
            if (share != _sharedTo) { _sharedTo = share; _sharedSignature = null; _sharedCount = -1; }
            explicitReset = _explicitAccountReset;
            sharedCount = _sharedCount;
            sharedSignature = _sharedSignature;
            capturedAccountVersion = _accountSwitchVersion;
        }
        var note = new System.Text.StringBuilder(share is null ? "no share" : $"wrote samples {own.Length} (last {DriveShare.When(own.LastOrDefault().AtMs)})");
        if (share is not null)
        {
            if (own.Length > 0)
            {
                var signature = ShareSignature(own);
                if (signature != sharedSignature || explicitReset)
                {
                    // The spend goes in a list of its own: a version that reads only three numbers a sample keeps working.
                    if (share.Write("codex", new { device = share.Device, name = share.Name, samples = own.Select(s => new[] { s.AtMs, s.Percent, s.ResetMs }),
                        tokens = own.Where(s => s.Weight > 0).Select(s => new[] { s.AtMs, (long)Math.Round(s.Weight) }) }))
                    {
                        lock (_sync)
                        {
                            if (_accountSwitchVersion == capturedAccountVersion)
                            {
                                _sharedSignature = signature;
                                _sharedCount = own.Length;
                                _explicitAccountReset = false;
                            }
                        }
                    }
                }
            }
            else if (explicitReset || (_scanSucceeded && sharedCount > 0))
            {
                if (share.HasOwnFile("codex") || sharedCount > 0)
                {
                    if (share.Write("codex", new { device = share.Device, name = share.Name, samples = Array.Empty<long[]>(), tokens = Array.Empty<long[]>() }))
                    {
                        lock (_sync)
                        {
                            if (_accountSwitchVersion == capturedAccountVersion)
                            {
                                _sharedSignature = ShareSignature(own);
                                _sharedCount = 0;
                                _explicitAccountReset = false;
                            }
                        }
                    }
                }
                else
                {
                    lock (_sync)
                    {
                        if (_accountSwitchVersion == capturedAccountVersion) _explicitAccountReset = false;
                    }
                }
            }
            foreach (var file in share.ReadShared("codex", now))
            {
                using (file.Document)
                {
                    // Another person's requests are theirs in both time lines; the user's other devices are "me"
                    // in the first and each their own in the second (one merged into this PC is this PC there).
                    var person = 0;
                    if (file.Person is { } name)
                    {
                        person = people.FindIndex(known => known.Equals(name, StringComparison.OrdinalIgnoreCase)) + 1;
                        if (person == 0) { people.Add(name); person = people.Count; }
                    }
                    else mine = true;
                    List<CodexWeeklySample>? apart = null;
                    if (file.Person is null && file.Device is { } device && !devices.TryGetValue(device, out apart)) devices[device] = apart = [];
                    var (read, lastRead) = (0, 0L);
                    // What each request spent; NaN for a device whose version does not share it (split evenly then).
                    var spent = new Dictionary<long, double>();
                    var weighed = file.Document.RootElement.ValueKind == JsonValueKind.Object && file.Document.RootElement.TryGetProperty("tokens", out _);
                    foreach (var row in DriveShare.Rows(file.Document, "tokens"))
                        if (row.Length == 2 && row[1] >= 0) spent[row[0]] = row[1];
                    // Another device's numbers: a percent and a reset within the week after the reading, or skipped.
                    foreach (var row in DriveShare.Rows(file.Document, "samples"))
                        if (row.Length == 3 && row[0] >= oldest && row[0] <= now.ToUnixTimeMilliseconds() + 60 * 60_000
                            && row[1] is >= 0 and <= 100 && row[2] > row[0] && row[2] - row[0] <= 8L * 24 * 60 * 60_000)
                        {
                            var weight = weighed ? spent.GetValueOrDefault(row[0]) : double.NaN;
                            merged.TryAdd(row[0], new CodexWeeklySample(row[0], (int)row[1], row[2], Person: person, Weight: weight));
                            if (apart is not null) apart.Add(new CodexWeeklySample(row[0], (int)row[1], row[2], Weight: weight));
                            else alone.TryAdd(row[0], new CodexWeeklySample(row[0], (int)row[1], row[2], Person: person, Weight: weight));
                            read++; lastRead = Math.Max(lastRead, row[0]);
                        }
                    note.Append($" | {(file.Person is { } who ? "@" + who + " " : "")}{DriveShare.Label(file.Document)}: samples {read} (last {DriveShare.When(lastRead)})");
                }
            }
        }
        ShareNote = note.ToString();
        var week = CodexWeeklyMath.Week(merged.Values.ToArray(), now, people.Count);
        var named = devices.OrderByDescending(pair => pair.Value.Select(s => s.AtMs).DefaultIfEmpty().Max()).ToArray();
        for (var d = 0; d < named.Length; d++)
            foreach (var sample in named[d].Value) alone.TryAdd(sample.AtMs, sample with { Person = people.Count + 1 + d });
        if (mine && week is not null && CodexWeeklyMath.Week(alone.Values.ToArray(), now, people.Count + named.Length, named.Length) is { } ownWeek)
        {
            var pcAlone = Math.Min(ownWeek.ThisPc, week.ThisPc);
            var parted = ownWeek.People?.Skip(people.Count).ToArray() ?? [];
            var start = week.StartMs;
            var parts = WeeklySplit.DeviceParts(week.ThisPc, pcAlone, named.Select((pair, d) =>
                (pair.Key, d < parted.Length ? (double)parted[d] : 0, pair.Value.Any(s => s.AtMs >= start))).ToArray());
            week = week with { ThisPcOnly = pcAlone, Devices = parts };
        }
        Current = week;
        bool apiEnabled;
        int? resetCredits;
        lock (_sync) { apiEnabled = _apiEnabled; resetCredits = _resetCredits; }
        _footer = week is null ? null : CodexWeeklyMath.Line(week, mine ? share?.SplitNames() : null, people.Count == 0 ? null : people)
            + "\n" + WeeklyUsageMath.ResetLine(week.ResetMs, now)
            + (apiEnabled && resetCredits is int credits ? $" · 리셋 크레딧 {credits}개" : "");
        ShowOther(now);
        if (week is not null) DiagnosticLog.Change("codex-week", $"started {DateTimeOffset.FromUnixTimeMilliseconds(week.StartMs).ToLocalTime():MM-dd HH:mm} · ends {DateTimeOffset.FromUnixTimeMilliseconds(week.ResetMs).ToLocalTime():MM-dd HH:mm}");
        DiagnosticLog.Change("codex-weekly", week is null ? $"no running week ({own.Length} readings)" : $"week known · {merged.Count} readings · other devices {(mine ? "yes" : "no")}");
        DiagnosticLog.Change("codex-weekly-api", ApiStatus);
        DiagnosticLog.Change("codex-weekly-line", _footer?.Split('\n')[0] ?? "none");
        Save(now, force: false);
    }

    private static (int Count, long LastAtMs, int LastPercent, ulong Hash, long WeightSum) ShareSignature(CodexWeeklySample[] own)
    {
        if (own.Length == 0) return default;
        const ulong offset = 14695981039346656037UL;
        const ulong prime = 1099511628211UL;
        var hash = offset;
        long weightSum = 0;
        static ulong Mix(ulong h, ulong value) => unchecked((h ^ value) * prime);
        foreach (var s in own)
        {
            var roundedWeight = (long)Math.Round(s.Weight);
            weightSum = unchecked(weightSum + roundedWeight);
            hash = Mix(hash, unchecked((ulong)s.AtMs));
            hash = Mix(hash, unchecked((ulong)s.Percent));
            hash = Mix(hash, unchecked((ulong)s.ResetMs));
            hash = Mix(hash, unchecked((ulong)roundedWeight));
        }
        var last = own[^1];
        return (own.Length, last.AtMs, last.Percent, hash, weightSum);
    }

    // While another account is in use the footer is its week: the readings logged and asked while it was in use.
    private void ShowOther(DateTimeOffset now)
    {
        if (accounts is not { } book || book.MineNow(AccountBook.Codex) || book.Current(AccountBook.Codex) is not { } other) return;
        bool Theirs(long ms) => book.At(AccountBook.Codex, ms)?.Key == other.Key;
        var theirs = new SortedDictionary<long, CodexWeeklySample>(_samples.Where(s => Theirs(s.AtMs)).ToDictionary(s => s.AtMs));
        CodexWeeklySample[] apiSamplesSnapshot;
        bool apiEnabled;
        int? resetCredits;
        lock (_sync)
        {
            apiSamplesSnapshot = _apiSamples.ToArray();
            apiEnabled = _apiEnabled;
            resetCredits = _resetCredits;
        }
        foreach (var sample in apiSamplesSnapshot.Where(s => Theirs(s.AtMs))) theirs.TryAdd(sample.AtMs, sample);
        Current = CodexWeeklyMath.Week(theirs.Values.ToArray(), now);
        _footer = Current is { } week
            ? WeeklySplit.Named(other.Name, CodexWeeklyMath.Line(week)) + "\n" + WeeklyUsageMath.ResetLine(week.ResetMs, now)
                + (apiEnabled && resetCredits is int credits ? $" · 리셋 크레딧 {credits}개" : "")
            : WeeklySplit.Unknown(other.Name, "Codex");
    }

    private static bool IsRecentWrite(DateTime writtenUtc, DateTime nowUtc, TimeSpan window)
    {
        var elapsed = nowUtc - writtenUtc;
        return elapsed >= TimeSpan.FromSeconds(-5) && elapsed < window;
    }

    // Auxiliary activity signal: a recently modified session log (including Paseo/CLI mid-turn writes), guarding future mtimes.
    internal static bool WorkedRecently(IEnumerable<string> roots, DateTimeOffset now, TimeSpan? window = null)
    {
        var nowUtc = now.UtcDateTime;
        var limit = window ?? ActiveWithin;
        foreach (var root in roots)
        {
            if (string.IsNullOrWhiteSpace(root) || !Directory.Exists(root)) continue;
            try
            {
                foreach (var file in Directory.EnumerateFiles(root, "*.jsonl", SearchOption.AllDirectories))
                {
                    try
                    {
                        if (IsRecentWrite(File.GetLastWriteTimeUtc(file), nowUtc, limit)) return true;
                    }
                    catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
                }
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
        return false;
    }

    private void AskApi(DateTimeOffset now, CodexWeeklySample[] own, bool workedRecently)
    {
        if (api is null) return;
        var active = (own.Length > 0 && own[^1].AtMs >= (now - ActiveWithin).ToUnixTimeMilliseconds()) || workedRecently;
        // Coming back from a pause: read at once, so what was spent elsewhere meanwhile is not mixed with this PC's.
        int capturedResetVersion;
        int capturedAccountVersion;
        lock (_sync)
        {
            if (!_apiEnabled) return;
            var resumed = active && !_wasActive;
            _wasActive = active;
            if (now < _apiNext && !resumed) return;
            capturedResetVersion = _apiResetVersion;
            capturedAccountVersion = _accountSwitchVersion;
        }
        var result = api(now);
        lock (_sync)
        {
            if (_accountSwitchVersion != capturedAccountVersion) return;
            _apiStatus = result.Status;
            if (result.WeeklyPercent is int percent && result.ResetMs is long reset)
            {
                _resetCredits = result.ResetCredits;
                var sample = new CodexWeeklySample(now.ToUnixTimeMilliseconds(), percent, reset, Local: false);
                // Keeps the first and the last reading of every unchanged run: all that attribution needs.
                if (_apiSamples.Count >= 2 && _apiSamples[^1] is var last && _apiSamples[^2] is var before
                    && last.Percent == percent && before.Percent == percent && last.ResetMs == reset && before.ResetMs == reset)
                    _apiSamples[^1] = sample;
                else _apiSamples.Add(sample);
                MarkDirtyLocked();
                if (_apiResetVersion == capturedResetVersion)
                    _apiNext = now + (active ? ApiActiveInterval : ApiIdleInterval);
            }
            else if (_apiResetVersion == capturedResetVersion)
                _apiNext = now + (result.RetryLater ? ApiBackoff : ApiRetry);
        }
    }

    private sealed record StoreFile(int Version, bool? Api, long[][]? Samples);
    private static readonly JsonSerializerOptions StoreJson = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };

    private void Load()
    {
        lock (_loadGate)
        {
            if (_loaded) return;
            _loaded = true;
            try
            {
                if (store is null || !File.Exists(store)) return;
                var file = JsonSerializer.Deserialize<StoreFile>(File.ReadAllText(store), StoreJson);
                if (file is null) return;
                var loadedSamples = (file.Samples ?? []).Where(s => s.Length == 3)
                    .Select(s => new CodexWeeklySample(s[0], (int)s[1], s[2], Local: false)).OrderBy(s => s.AtMs).ToArray();
                lock (_sync)
                {
                    if (file.Api is bool enabled && !_userSet) _apiEnabled = enabled;
                    _apiSamples.InsertRange(0, loadedSamples);
                }
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { }
        }
    }

    private void Save(DateTimeOffset now, bool force)
    {
        if (store is null) return;
        lock (_saveGate)
        {
            bool apiEnabled;
            long[][] samples;
            int capturedVersion;
            lock (_sync)
            {
                if (!force && !(_dirty && now - _saved >= SaveInterval)) return;
                capturedVersion = _dirtyVersion;
                apiEnabled = _apiEnabled;
                samples = _apiSamples.Select(s => new[] { s.AtMs, s.Percent, s.ResetMs }).ToArray();
            }
            Directory.CreateDirectory(Path.GetDirectoryName(store)!);
            var temp = store + ".tmp";
            File.WriteAllText(temp, JsonSerializer.Serialize(new StoreFile(1, apiEnabled, samples), StoreJson));
            File.Move(temp, store, overwrite: true);
            lock (_sync)
            {
                if (_dirtyVersion == capturedVersion) _dirty = false;
                _saved = now;
            }
        }
    }

    private static string SourceKey(string path)
    {
        var name = Path.GetFileName(path);
        return (string.IsNullOrEmpty(name) ? path : name).ToLowerInvariant();
    }

    // Continues where the last pass stopped and never consumes a line that is still being written.
    private void ScanFile(string path)
    {
        using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 1 << 16);
        var offset = _offsets.GetValueOrDefault(path);
        if (file.Length < offset) offset = 0;
        if (file.Length == offset) return;
        file.Position = offset;
        var sourceKey = SourceKey(path);
        // Sized to what was added (most passes see a few lines), up to 1 MB; a longer line grows it.
        var buffer = new byte[(int)Math.Clamp(file.Length - offset, 4096, 1 << 20)];
        var filled = 0;
        while (true)
        {
            if (filled == buffer.Length) Array.Resize(ref buffer, buffer.Length * 2);
            var read = file.Read(buffer, filled, buffer.Length - filled);
            if (read == 0) break;
            filled += read;
            var lineStart = 0;
            while (true)
            {
                var newline = Array.IndexOf(buffer, (byte)'\n', lineStart, filled - lineStart);
                if (newline < 0) break;
                var line = buffer.AsSpan(lineStart, newline - lineStart);
                if (line.IndexOf(Mark) >= 0 && CodexWeeklyMath.ParseLine(Encoding.UTF8.GetString(line)) is { } sample)
                    _samplesBySource[(sample.AtMs, sourceKey)] = sample;
                lineStart = newline + 1;
            }
            offset += lineStart;
            Buffer.BlockCopy(buffer, lineStart, buffer, 0, filled - lineStart);
            filled -= lineStart;
        }
        _offsets[path] = offset;
    }
}

// The account's Codex weekly percent straight from Codex, with the Codex app's own bundled command-line tool:
// it is started hidden as "codex app-server", asked once ("account/rateLimits/read") and closed. Codex does its
// own login; the overlay never sees a token. Only the percent and the reset time are kept from the answer.
// The method is marked experimental by Codex, so any failure just leaves the logged readings to do the work.
internal static class CodexUsageApi
{
    private const int TimeoutMs = 20_000;
    internal const string AppClosed = "Codex 앱이 꺼져 있음 · 켜지면 다시 읽음";

    public static UsageApiResult Fetch(DateTimeOffset now)
    {
        if (FindCli() is not { } cli) return new(null, AppClosed);
        try
        {
            var answer = Ask(cli);
            if (answer is null) return new(null, "Codex 응답 없음", RetryLater: true);
            var (percent, reset, problem) = Parse(answer);
            return percent is int p ? new(p, "정상", ResetMs: reset, ResetCredits: ParseCredits(answer)) : new(null, problem ?? "주간 한도 없음", RetryLater: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.ComponentModel.Win32Exception
            or InvalidOperationException or JsonException or FormatException)
        {
            DiagnosticLog.Change("codex-usage-api", e.GetType().Name + ": " + e.Message);
            return new(null, "Codex 조회 실패", RetryLater: true);
        }
    }

    // Running Codex app first, then installed Store package, then standalone CLI installs and PATH.
    internal static string? FindCli(string? pathEnv = null, string? userProfile = null, string? localAppData = null,
        string? appData = null, bool includeRunning = true, bool includePackage = true)
    {
        if (includeRunning)
        {
            foreach (var name in new[] { "ChatGPT", "Codex" })
            {
                System.Diagnostics.Process[] processes;
                try { processes = System.Diagnostics.Process.GetProcessesByName(name); }
                catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { continue; }
                foreach (var process in processes)
                {
                    using (process)
                    {
                        try
                        {
                            if (process.MainModule?.FileName is { } exe
                                && Path.GetDirectoryName(exe) is { } dir
                                && Path.Combine(dir, "resources", "codex.exe") is var cli && File.Exists(cli))
                                return cli;
                        }
                        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException or NotSupportedException) { }
                    }
                }
            }
        }

        if (includePackage && FindPackageCli() is { } packageCli) return packageCli;

        userProfile ??= Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        localAppData ??= Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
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

        if (!string.IsNullOrWhiteSpace(userProfile)
            && FirstExisting(Path.Combine(userProfile, ".local", "bin"), "codex.exe", "codex.cmd") is { } localBin)
            return localBin;

        if (!string.IsNullOrWhiteSpace(localAppData))
        {
            var programs = Path.Combine(localAppData, "Programs");
            if (Directory.Exists(programs))
            {
                try
                {
                    var found = Directory.EnumerateFiles(programs, "codex.exe",
                            new EnumerationOptions { RecurseSubdirectories = true, MaxRecursionDepth = 2, IgnoreInaccessible = true })
                        .OrderByDescending(File.GetLastWriteTimeUtc).FirstOrDefault();
                    if (found is not null) return found;
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
            }
        }

        if (!string.IsNullOrWhiteSpace(appData)
            && FirstExisting(Path.Combine(appData, "npm"), "codex.cmd") is { } npmBin)
            return npmBin;

        if (!string.IsNullOrWhiteSpace(pathEnv))
        {
            foreach (var entry in pathEnv.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
            {
                var dir = entry.Trim().Trim('"').Trim();
                if (FirstExisting(dir, "codex.exe", "codex.cmd", "codex.bat") is { } onPath)
                    return onPath;
            }
        }
        return null;
    }

    // The newest installed Windows Store Codex package's bundled CLI: <PackageRootFolder>\app\resources\codex.exe.
    private static string? FindPackageCli()
    {
        try
        {
            using var packages = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(
                @"Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\Repository\Packages");
            if (packages is null) return null;
            return packages.GetSubKeyNames().Where(name => name.StartsWith("OpenAI.Codex_", StringComparison.OrdinalIgnoreCase))
                .Select(name =>
                {
                    using var key = packages.OpenSubKey(name);
                    return key?.GetValue("PackageRootFolder") is string root ? Path.Combine(root, "app", "resources", "codex.exe") : null;
                })
                .OfType<string>().Where(File.Exists)
                .OrderByDescending(File.GetLastWriteTimeUtc).FirstOrDefault();
        }
        catch (Exception e) when (e is System.Security.SecurityException or IOException or UnauthorizedAccessException or PlatformNotSupportedException)
        {
            return null;
        }
    }

    private static bool TryGetInt64OrRoundedDouble(JsonElement element, out long value)
    {
        if (element.ValueKind != JsonValueKind.Number) { value = 0; return false; }
        if (element.TryGetInt64(out value)) return true;
        if (element.TryGetDouble(out var number) && double.IsFinite(number) && number is >= long.MinValue and <= long.MaxValue)
        {
            value = (long)Math.Round(number);
            return true;
        }
        value = 0;
        return false;
    }

    // {"id":1,"result":{"rateLimits":{…},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":36,
    //   "windowDurationMins":10080,"resetsAt":1792649651}}}}} → (36, reset in ms); an error → its message.
    internal static (int? Percent, long? ResetMs, string? Problem) Parse(string line)
    {
        using var doc = JsonDocument.Parse(line);
        var root = doc.RootElement;
        if (root.ValueKind != JsonValueKind.Object) return (null, null, null);
        if (root.TryGetProperty("error", out var error) && error.ValueKind != JsonValueKind.Null)
            return (null, null, "Codex 거절: " + (error.ValueKind == JsonValueKind.Object
                && error.TryGetProperty("message", out var m) && m.ValueKind == JsonValueKind.String ? m.GetString() : "알 수 없음"));
        if (!root.TryGetProperty("result", out var result) || result.ValueKind != JsonValueKind.Object) return (null, null, null);
        var snapshots = new List<JsonElement>();
        if (result.TryGetProperty("rateLimitsByLimitId", out var buckets) && buckets.ValueKind == JsonValueKind.Object
            && buckets.TryGetProperty("codex", out var codex) && codex.ValueKind == JsonValueKind.Object) snapshots.Add(codex);
        if (result.TryGetProperty("rateLimits", out var single) && single.ValueKind == JsonValueKind.Object
            && (!single.TryGetProperty("limitId", out var id) || id.ValueKind != JsonValueKind.String || id.GetString() == "codex")) snapshots.Add(single);
        foreach (var snapshot in snapshots)
        {
            foreach (var name in new[] { "primary", "secondary" })
            {
                if (snapshot.TryGetProperty(name, out var window) && window.ValueKind == JsonValueKind.Object
                    && window.TryGetProperty("windowDurationMins", out var minutes)
                    && TryGetInt64OrRoundedDouble(minutes, out var mins) && mins == 7 * 24 * 60
                    && window.TryGetProperty("usedPercent", out var used) && used.ValueKind == JsonValueKind.Number && used.TryGetDouble(out var pct)
                    && window.TryGetProperty("resetsAt", out var resets)
                    && TryGetInt64OrRoundedDouble(resets, out var resetSec))
                    return ((int)Math.Round(pct), resetSec * 1000, null);
            }
        }
        return (null, null, null);
    }

    // {"result":{"rateLimitResetCredits":{"availableCount":2,…}}} → 2; null when Codex did not say.
    internal static int? ParseCredits(string line)
    {
        using var doc = JsonDocument.Parse(line);
        return doc.RootElement.ValueKind == JsonValueKind.Object
            && doc.RootElement.TryGetProperty("result", out var result) && result.ValueKind == JsonValueKind.Object
            && result.TryGetProperty("rateLimitResetCredits", out var credits) && credits.ValueKind == JsonValueKind.Object
            && credits.TryGetProperty("availableCount", out var count) && count.ValueKind == JsonValueKind.Number && count.TryGetInt32(out var n)
            ? n : null;
    }

    // The answer to request 1; notifications and the initialize answer are passed over.
    internal static bool IsAnswer(string line)
    {
        try
        {
            using var doc = JsonDocument.Parse(line);
            return doc.RootElement.ValueKind == JsonValueKind.Object && doc.RootElement.TryGetProperty("id", out var id)
                && id.ValueKind == JsonValueKind.Number && id.TryGetInt32(out var n) && n == 1;
        }
        catch (JsonException) { return false; }
    }

    // One question over stdin/stdout (newline-delimited JSON-RPC), then the tool is closed.
    private static string? Ask(string cli)
    {
        // An empty folder of the overlay's own: no project files or project settings get involved.
        var folder = Path.Combine(AppPaths.DataFolder, "renew");
        Directory.CreateDirectory(folder);
        var start = new System.Diagnostics.ProcessStartInfo(cli)
        {
            UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = folder,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8
        };
        start.ArgumentList.Add("app-server");
        using var process = System.Diagnostics.Process.Start(start);
        if (process is null) return null;
        process.ErrorDataReceived += (_, _) => { };
        process.BeginErrorReadLine();
        try
        {
            var input = process.StandardInput;
            input.WriteLine(JsonSerializer.Serialize(new { method = "initialize", id = 0,
                @params = new { clientInfo = new { name = "token_overlay", title = "TokenOverlay", version = AppVersion.Text } } }));
            input.WriteLine("""{"method":"initialized"}""");
            input.WriteLine("""{"method":"account/rateLimits/read","id":1}""");
            input.Flush();
            var deadline = Environment.TickCount64 + TimeoutMs;
            while (Environment.TickCount64 < deadline)
            {
                var read = process.StandardOutput.ReadLineAsync();
                if (!read.Wait(TimeSpan.FromMilliseconds(Math.Max(1, deadline - Environment.TickCount64))) || read.Result is not { } line) return null;
                if (IsAnswer(line)) return line;
            }
            return null;
        }
        finally
        {
            try { process.StandardInput.Close(); } catch (IOException) { }
            try { if (!process.WaitForExit(2000)) process.Kill(entireProcessTree: true); } catch (InvalidOperationException) { }
        }
    }
}