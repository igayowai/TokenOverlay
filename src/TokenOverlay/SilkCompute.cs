// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

using System.Globalization;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text.Json;

namespace TokenOverlay;

// Silk Compute API prepaid credit balance (GET https://api.silkcompute.com/v1/balance) for the PowerToys dock pills.
// Polls every 60 seconds only when an API key is configured (manual DPAPI key, OpenCode global config, or OpenCode
// auth.json); zero network calls without a key. The dock pill displays only the prepaid credit balance in USD, while
// plan.remaining and plan.resets_at are kept for the tray menu's status lines. Raw API keys are never logged.
internal sealed class SilkComputeMonitor : IDisposable
{
    private const string Url = "https://api.silkcompute.com/v1/balance";
    private const string SilkHost = "api.silkcompute.com";
    private const string LogTag = "silk-compute";
    private static readonly TimeSpan Every = TimeSpan.FromSeconds(60);
    private static readonly TimeSpan DefaultRateLimitBackoff = TimeSpan.FromSeconds(300);
    private static readonly TimeSpan MinRateLimitBackoff = TimeSpan.FromSeconds(60);
    private static readonly TimeSpan MaxRateLimitBackoff = TimeSpan.FromSeconds(900);
    private static readonly JsonDocumentOptions LenientJson = new()
    {
        CommentHandling = JsonCommentHandling.Skip,
        AllowTrailingCommas = true
    };
    private static readonly HttpClient Client = new(new HttpClientHandler { AllowAutoRedirect = false })
    {
        Timeout = TimeSpan.FromSeconds(15)
    };

    internal enum KeySource { None, Manual, OpenCodeConfig, OpenCodeAuth }

    internal sealed record Reading(double Balance, string Currency, double? PlanRemaining, DateTimeOffset? PlanResetsAt);

    internal sealed record StateSnapshot(
        Reading? Reading,
        DateTimeOffset? LastUpdated,
        string? Problem,
        KeySource Source);

    private readonly KeyFile _manualKey;
    private readonly string _openCodeConfigDir;
    private readonly string _openCodeAuthFile;
    private readonly Func<string, string?> _getEnv;
    private readonly object _stateLock = new();
    private System.Threading.Timer? _timer;
    private int _busy;
    private int _refreshRequested;
    private int _generation;
    private int _disposed;
    private long _nextAllowedTicks;
    private volatile StateSnapshot _state;

    internal static string DefaultOpenCodeAuthPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "share", "opencode", "auth.json");

    public SilkComputeMonitor(
        string? manualKeyFile = null,
        string? openCodeConfigDir = null,
        string? openCodeAuthFile = null,
        Func<string, string?>? getEnv = null)
    {
        _manualKey = new(manualKeyFile ?? KeyFile.InAppData("silk-compute-key.dpapi"), LogTag);
        _openCodeConfigDir = openCodeConfigDir ?? OpenCodeCompaction.DefaultDirectory;
        _openCodeAuthFile = openCodeAuthFile ?? DefaultOpenCodeAuthPath;
        _getEnv = getEnv ?? (static name => Environment.GetEnvironmentVariable(name));
        var (_, source) = ResolveKey();
        _state = new StateSnapshot(null, null, null, source);
    }

    public StateSnapshot Current => _state;
    public double? Balance => _state.Reading?.Balance;
    public bool HasKey => _state.Source != KeySource.None;
    public bool HasManualKey => _manualKey.Exists;
    internal int CurrentGeneration { get { lock (_stateLock) return _generation; } }
    internal DateTimeOffset NextAllowed
    {
        get
        {
            var ticks = Volatile.Read(ref _nextAllowedTicks);
            return ticks == 0 ? default : new DateTimeOffset(ticks, TimeSpan.Zero);
        }
    }

    public void Start() => _timer ??= new System.Threading.Timer(_ => Refresh(), null, TimeSpan.FromSeconds(4), Every);

    public void RefreshNow()
    {
        if (Volatile.Read(ref _disposed) != 0) return;
        lock (_stateLock) Volatile.Write(ref _nextAllowedTicks, 0);
        Volatile.Write(ref _refreshRequested, 1);
        _ = Task.Run(Refresh);
    }

    public bool SaveManualKey(string rawKey, bool refresh = true)
    {
        var trimmed = rawKey.Trim();
        if (!LooksLikeKey(trimmed)) return false;
        _manualKey.Save(trimmed);
        lock (_stateLock)
        {
            _generation++;
            Volatile.Write(ref _nextAllowedTicks, 0);
            _state = new StateSnapshot(null, null, null, KeySource.Manual);
        }
        DiagnosticLog.Info(LogTag, "manual api key saved");
        if (refresh) RefreshNow();
        return true;
    }

    public void DeleteManualKey(bool refresh = true)
    {
        _manualKey.Delete();
        var (_, fallbackSource) = ResolveKey();
        lock (_stateLock)
        {
            _generation++;
            Volatile.Write(ref _nextAllowedTicks, 0);
            _state = new StateSnapshot(null, null, null, fallbackSource);
        }
        DiagnosticLog.Info(LogTag, "manual api key deleted");
        if (refresh && fallbackSource != KeySource.None) RefreshNow();
    }

    public void Refresh()
    {
        if (Volatile.Read(ref _disposed) != 0) return;
        if (Interlocked.Exchange(ref _busy, 1) != 0) return;
        try
        {
            do
            {
                Volatile.Write(ref _refreshRequested, 0);
                if (Volatile.Read(ref _disposed) != 0) break;
                RefreshOnce();
            }
            while (Volatile.Read(ref _refreshRequested) != 0 && Volatile.Read(ref _disposed) == 0);
        }
        catch (Exception e) { DiagnosticLog.Error(LogTag, e); }
        finally
        {
            Volatile.Write(ref _busy, 0);
            if (Interlocked.Exchange(ref _refreshRequested, 0) != 0 && Volatile.Read(ref _disposed) == 0)
                _ = Task.Run(Refresh);
        }
    }

    private void RefreshOnce()
    {
        int generation;
        lock (_stateLock) generation = _generation;
        var (key, source) = ResolveKey();
        if (key is null)
        {
            lock (_stateLock)
            {
                if (_generation == generation)
                {
                    _state = new StateSnapshot(null, null, null, KeySource.None);
                    Volatile.Write(ref _nextAllowedTicks, 0);
                }
            }
            return;
        }

        lock (_stateLock)
        {
            if (_generation != generation) return;
            if (_state.Source != source) _state = _state with { Source = source };
        }

        var now = DateTimeOffset.UtcNow;
        var nextAllowed = NextAllowed;
        if (nextAllowed != default && now < nextAllowed) return;

        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, Url);
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
            request.Headers.UserAgent.ParseAdd("TokenOverlay");
            using var response = Client.Send(request);
            string? body = null;
            if (response.IsSuccessStatusCode)
            {
                using var reader = new StreamReader(response.Content.ReadAsStream());
                body = reader.ReadToEnd();
            }
            ApplyResponse(response.StatusCode, body, response.Headers.RetryAfter, now, source, expectedGeneration: generation);
        }
        catch (Exception e) when (e is HttpRequestException or TaskCanceledException or InvalidOperationException)
        {
            if (ApplyNetworkFailure(now, source, expectedGeneration: generation))
                DiagnosticLog.Info(LogTag, "balance not read: " + e.GetType().Name);
        }
    }

    internal static TimeSpan RateLimitBackoff(RetryConditionHeaderValue? retryAfter, DateTimeOffset now)
    {
        TimeSpan? raw = retryAfter?.Delta is { } delta ? delta
            : retryAfter?.Date is { } date ? date - now
            : null;
        if (raw is not { } delay) return DefaultRateLimitBackoff;
        return delay < MinRateLimitBackoff ? MinRateLimitBackoff
            : delay > MaxRateLimitBackoff ? MaxRateLimitBackoff
            : delay;
    }

    internal bool ApplyNetworkFailure(DateTimeOffset now, KeySource? sourceOverride = null, int? expectedGeneration = null)
    {
        lock (_stateLock)
        {
            if (expectedGeneration is { } expected && _generation != expected) return false;
            var current = _state;
            var source = sourceOverride ?? current.Source;
            var at = now.ToOffset(TimeSpan.FromHours(9)).ToString("HH:mm", CultureInfo.InvariantCulture);
            _state = current with { Problem = "조회 실패 " + at, Source = source };
            return true;
        }
    }

    internal void ApplyResponse(
        HttpStatusCode status,
        string? body,
        RetryConditionHeaderValue? retryAfter,
        DateTimeOffset now,
        KeySource? sourceOverride = null,
        int? expectedGeneration = null)
    {
        // Parse outside the lock; state & backoff mutation is serialized with SaveManualKey/DeleteManualKey via _stateLock.
        Reading? parsed = (int)status is >= 200 and < 300 ? Parse(body ?? "") : null;
        string? logMessage = null;

        lock (_stateLock)
        {
            if (expectedGeneration is { } expected && _generation != expected) return;
            var current = _state;
            var source = sourceOverride ?? current.Source;

            if (status is HttpStatusCode.Unauthorized or HttpStatusCode.Forbidden)
            {
                Volatile.Write(ref _nextAllowedTicks, 0);
                _state = new StateSnapshot(null, null, "키가 맞지 않음", source);
                logMessage = "balance refused: " + (int)status;
            }
            else if (status == HttpStatusCode.TooManyRequests)
            {
                var wait = RateLimitBackoff(retryAfter, now);
                Volatile.Write(ref _nextAllowedTicks, (now + wait).UtcTicks);
                _state = current with { Problem = "요청 제한 (HTTP 429)", Source = source };
                logMessage = $"balance rate limited: 429 (backoff {wait.TotalSeconds:0}s)";
            }
            else if ((int)status is < 200 or >= 300)
            {
                _state = current with { Problem = $"조회 실패 (HTTP {(int)status})", Source = source };
                logMessage = "balance failed: HTTP " + (int)status;
            }
            else if (parsed is null)
            {
                _state = current with { Problem = "응답 형식이 달라짐", Source = source };
                logMessage = "balance response shape changed";
            }
            else
            {
                Volatile.Write(ref _nextAllowedTicks, 0);
                _state = new StateSnapshot(parsed, now, null, source);
            }
        }

        if (logMessage is not null) DiagnosticLog.Info(LogTag, logMessage);
    }

    internal static Reading? Parse(string json)
    {
        if (string.IsNullOrWhiteSpace(json)) return null;
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;
            if (!root.TryGetProperty("balance", out var balEl)
                || balEl.ValueKind != JsonValueKind.Number
                || !balEl.TryGetDouble(out var balance)
                || !double.IsFinite(balance))
                return null;

            var currency = root.TryGetProperty("currency", out var curEl)
                && curEl.ValueKind == JsonValueKind.String
                && curEl.GetString() is { } cur
                && !string.IsNullOrWhiteSpace(cur)
                ? cur.Trim()
                : "usd";

            double? planRemaining = null;
            DateTimeOffset? planResetsAt = null;
            if (root.TryGetProperty("plan", out var planEl) && planEl.ValueKind == JsonValueKind.Object)
            {
                if (planEl.TryGetProperty("remaining", out var remEl)
                    && remEl.ValueKind == JsonValueKind.Number
                    && remEl.TryGetDouble(out var rem)
                    && double.IsFinite(rem))
                    planRemaining = rem;
                if (planEl.TryGetProperty("resets_at", out var rstEl)
                    && rstEl.ValueKind == JsonValueKind.String
                    && DateTimeOffset.TryParse(rstEl.GetString(), CultureInfo.InvariantCulture,
                        DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out var resetsAt))
                    planResetsAt = resetsAt;
            }

            return new Reading(balance, currency, planRemaining, planResetsAt);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    // Dollar formatting (CultureInfo.InvariantCulture, half-away-from-zero parity with macOS):
    // null/non-finite → "—", rounded magnitude >= $1000 → whole dollars ("$1000", "$1235", "-$1235"),
    // otherwise 2 decimals ("$9.99", "$1.13", "$0.00", "$125.40", "-$0.12").
    internal static string FormatBalance(double? balance)
    {
        if (balance is not { } amount || !double.IsFinite(amount)) return "—";
        var negative = amount < 0;
        var magnitude = Math.Abs(amount);
        if (magnitude < 1000)
        {
            var cents = (long)Math.Round(magnitude * 100.0, MidpointRounding.AwayFromZero);
            if (cents == 0) return "$0.00";
            if (cents < 100_000)
            {
                var dollars = cents / 100;
                var rem = cents % 100;
                return string.Create(CultureInfo.InvariantCulture, $"{(negative ? "-" : "")}${dollars}.{rem:00}");
            }
        }
        var whole = Math.Round(magnitude, 0, MidpointRounding.AwayFromZero);
        return (negative ? "-$" : "$") + whole.ToString("0", CultureInfo.InvariantCulture);
    }

    internal static bool LooksLikeKey(string? value)
    {
        if (string.IsNullOrEmpty(value) || value.Length < 10 || value.Length > 500) return false;
        foreach (var ch in value)
            if (char.IsWhiteSpace(ch) || char.IsControl(ch) || ch is '"' or '\'' or '\\')
                return false;
        return true;
    }

    internal static string? ResolveEnvReference(string? raw, Func<string, string?>? getEnv = null)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var value = raw.Trim();
        if (value.StartsWith("{env:", StringComparison.Ordinal) && value.EndsWith('}') && value.Length > 6)
        {
            var name = value[5..^1].Trim();
            if (name.Length == 0) return null;
            var resolved = getEnv is not null ? getEnv(name) : Environment.GetEnvironmentVariable(name);
            return resolved?.Trim();
        }
        return value;
    }

    internal (string? Key, KeySource Source) ResolveKey()
    {
        // Priority 1: manual DPAPI key file.
        if (_manualKey.Read() is { } manual && LooksLikeKey(manual))
            return (manual, KeySource.Manual);

        // Priority 2: OpenCode global config (opencode.json, else opencode.jsonc).
        if (ReadOpenCodeConfigKey(_openCodeConfigDir, _getEnv) is { } configKey)
            return (configKey, KeySource.OpenCodeConfig);

        // Priority 3: OpenCode auth.json fallback.
        if (ReadOpenCodeAuthKey(_openCodeAuthFile, _getEnv) is { } authKey)
            return (authKey, KeySource.OpenCodeAuth);

        return (null, KeySource.None);
    }

    internal static string? ReadOpenCodeConfigKey(string directory, Func<string, string?>? getEnv = null)
    {
        foreach (var fileName in new[] { "opencode.json", "opencode.jsonc" })
        {
            var path = Path.Combine(directory, fileName);
            try
            {
                if (!File.Exists(path)) continue;
                if (ParseOpenCodeConfigKey(File.ReadAllText(path), getEnv) is { } key)
                    return key;
            }
            catch (FileNotFoundException) { continue; }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { continue; }
        }
        return null;
    }

    internal static string? ParseOpenCodeConfigKey(string json, Func<string, string?>? getEnv = null)
    {
        try
        {
            using var doc = JsonDocument.Parse(json, LenientJson);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;
            if (!TryGetPropertyIgnoreCase(root, "provider", out var providers) || providers.ValueKind != JsonValueKind.Object)
                return null;

            // First check an explicit "silkcompute" provider (case-insensitive).
            foreach (var prop in providers.EnumerateObject())
            {
                if (!prop.Name.Equals("silkcompute", StringComparison.OrdinalIgnoreCase)) continue;
                if (ExtractProviderApiKey(prop.Value, getEnv) is { } direct) return direct;
            }

            // Otherwise check any provider whose options.baseURL/baseUrl points to api.silkcompute.com.
            foreach (var prop in providers.EnumerateObject())
            {
                if (prop.Value.ValueKind != JsonValueKind.Object) continue;
                if (!TryGetPropertyIgnoreCase(prop.Value, "options", out var options) || options.ValueKind != JsonValueKind.Object)
                    continue;
                if (!HasSilkComputeBaseUrl(options)) continue;
                if (ExtractProviderApiKey(prop.Value, getEnv) is { } matched) return matched;
            }
            return null;
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException)
        {
            return null;
        }
    }

    private static bool HasSilkComputeBaseUrl(JsonElement options)
    {
        foreach (var prop in options.EnumerateObject())
        {
            if (!prop.Name.Equals("baseURL", StringComparison.OrdinalIgnoreCase)) continue;
            if (prop.Value.ValueKind != JsonValueKind.String) continue;
            var raw = prop.Value.GetString()?.Trim();
            if (Uri.TryCreate(raw, UriKind.Absolute, out var uri)
                && uri.Host.Equals(SilkHost, StringComparison.OrdinalIgnoreCase))
                return true;
        }
        return false;
    }

    private static string? ExtractProviderApiKey(JsonElement providerObj, Func<string, string?>? getEnv)
    {
        if (providerObj.ValueKind != JsonValueKind.Object) return null;
        if (!TryGetPropertyIgnoreCase(providerObj, "options", out var options) || options.ValueKind != JsonValueKind.Object)
            return null;
        if (!TryGetPropertyIgnoreCase(options, "apiKey", out var apiKeyEl) || apiKeyEl.ValueKind != JsonValueKind.String)
            return null;
        var resolved = ResolveEnvReference(apiKeyEl.GetString(), getEnv);
        return LooksLikeKey(resolved) ? resolved : null;
    }

    internal static string? ReadOpenCodeAuthKey(string path, Func<string, string?>? getEnv = null)
    {
        try
        {
            if (!File.Exists(path)) return null;
            return ParseOpenCodeAuthKey(File.ReadAllText(path), getEnv);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    internal static string? ParseOpenCodeAuthKey(string json, Func<string, string?>? getEnv = null)
    {
        try
        {
            using var doc = JsonDocument.Parse(json, LenientJson);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;
            foreach (var prop in root.EnumerateObject())
            {
                if (!prop.Name.Equals("silkcompute", StringComparison.OrdinalIgnoreCase)) continue;
                if (prop.Value.ValueKind != JsonValueKind.Object) continue;
                foreach (var field in new[] { "key", "apiKey", "token" })
                {
                    if (!TryGetPropertyIgnoreCase(prop.Value, field, out var el) || el.ValueKind != JsonValueKind.String)
                        continue;
                    var resolved = ResolveEnvReference(el.GetString(), getEnv);
                    if (LooksLikeKey(resolved)) return resolved;
                }
            }
            return null;
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException)
        {
            return null;
        }
    }

    private static bool TryGetPropertyIgnoreCase(JsonElement obj, string name, out JsonElement value)
    {
        if (obj.TryGetProperty(name, out value)) return true;
        foreach (var prop in obj.EnumerateObject())
        {
            if (prop.Name.Equals(name, StringComparison.OrdinalIgnoreCase))
            {
                value = prop.Value;
                return true;
            }
        }
        value = default;
        return false;
    }

    internal static (string Primary, string? Secondary) MenuStatusLines(StateSnapshot state)
    {
        var sourceLabel = state.Source switch
        {
            KeySource.Manual => "직접 저장",
            KeySource.OpenCodeConfig => "OpenCode 설정",
            KeySource.OpenCodeAuth => "OpenCode 인증",
            _ => null
        };
        var sourceSuffix = sourceLabel is not null ? $" ({sourceLabel})" : "";

        string primary;
        if (state.Reading is { } reading)
        {
            var detail = state.Problem
                ?? (state.LastUpdated is { } at
                    ? at.ToOffset(TimeSpan.FromHours(9)).ToString("HH:mm", CultureInfo.InvariantCulture) + " 조회"
                    : "조회됨");
            primary = $"크레딧 {FormatBalance(reading.Balance)} · {detail}{sourceSuffix}";
        }
        else if (state.Problem is { } problem)
        {
            primary = $"{problem}{sourceSuffix}";
        }
        else if (sourceLabel is not null)
        {
            primary = $"잔액 확인 중…{sourceSuffix}";
        }
        else
        {
            primary = "API 키 없음 (OpenCode 설정 또는 직접 저장)";
        }

        string? secondary = null;
        if (state.Reading is { PlanRemaining: { } planRemaining } && double.IsFinite(planRemaining))
        {
            var resetPart = state.Reading.PlanResetsAt is { } resetsAt
                ? $" · {resetsAt.ToOffset(TimeSpan.FromHours(9)).ToString("MM/dd", CultureInfo.InvariantCulture)} 초기화"
                : "";
            secondary = $"플랜 잔액 {FormatBalance(planRemaining)}{resetPart}";
        }

        return (primary, secondary);
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
        _timer?.Dispose();
    }
}
