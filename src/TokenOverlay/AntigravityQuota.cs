// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.Net.Http;
using System.Text;
using System.Text.Json;

namespace TokenOverlay;

// One usage limit: the share still left (0..1) and when it fills up again.
internal sealed record LimitWindow(double Left, DateTimeOffset? ResetsAt);

// Antigravity's own limits, as its local language server reports them (2026-12-03, Antigravity with Gemini 4):
// RetrieveUserQuotaSummary → {"response":{"groups":[{"displayName":"Gemini Models","buckets":[
//   {"bucketId":"gemini-weekly","window":"weekly","remainingFraction":0.98,"resetTime":"…Z"},
//   {"bucketId":"gemini-5h","window":"5h","remainingFraction":0.94,"resetTime":"…Z"}]},
//  {"displayName":"Claude and GPT models",…}]}}
// The user picked the Gemini group only (2026-12-04). A bucket with nothing left has no remainingFraction at all (protobuf
// JSON leaves zeros out), so a missing share reads as 0. The CSRF token only goes in the request header.
// When the desktop app's local server is not running, falls back to `agy usage --json` (CLI).
internal static class AntigravityQuota
{
    private const string Method = "exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary";
    private const string Body = """{"metadata":{"ideName":"antigravity","extensionName":"antigravity","locale":"en"}}""";
    private static readonly HttpClient Client = new() { Timeout = TimeSpan.FromSeconds(5) };

    // The Gemini group's five-hour and weekly windows: local language server first, then `agy usage --json` CLI fallback.
    public static (LimitWindow? FiveHours, LimitWindow? Week)? Read(string? home = null, string? cli = null, bool allowCli = true) =>
        ReadHub(home) ?? (allowCli ? ReadCli(cli) : null);

    private static (int Port, string Token)? TryHub(string? home)
    {
        try
        {
            return AntigravityCompactor.Hub(home ?? AntigravitySource.DefaultHome);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException)
        {
            return null;
        }
    }

    private static (LimitWindow? FiveHours, LimitWindow? Week)? ReadHub(string? home)
    {
        if (TryHub(home) is not { } hub) return null;
        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Post, $"http://127.0.0.1:{hub.Port}/{Method}")
            {
                Content = new StringContent(Body, Encoding.UTF8, "application/json")
            };
            request.Headers.Add("Connect-Protocol-Version", "1");
            request.Headers.Add("x-antigravity-csrf-token", hub.Token);
            using var response = Client.Send(request);
            if (!response.IsSuccessStatusCode) return null;
            using var reader = new StreamReader(response.Content.ReadAsStream());
            return Parse(reader.ReadToEnd());
        }
        catch (Exception e) when (e is HttpRequestException or TaskCanceledException or IOException or UriFormatException)
        {
            return null;
        }
    }

    internal static bool HubExists(string? home = null) => TryHub(home) is not null;

    // O(1) mtime check on 6 fixed summary/WAL/proto files (-shm excluded: readers touch it without activity).
    internal static bool WorkedRecently(DateTimeOffset? now = null, string? appHome = null, string? cliHome = null, TimeSpan? window = null)
    {
        var nowUtc = (now ?? DateTimeOffset.UtcNow).UtcDateTime;
        var limit = window ?? TimeSpan.FromMinutes(3);
        var cliDir = cliHome ?? PaseoSource.DefaultAntigravityHome;
        var appDir = appHome ?? AntigravitySource.DefaultHome;

        bool Fresh(string dir, string file)
        {
            if (string.IsNullOrWhiteSpace(dir)) return false;
            try
            {
                var path = Path.Combine(dir, file);
                if (!File.Exists(path)) return false;
                var elapsed = nowUtc - File.GetLastWriteTimeUtc(path);
                return elapsed >= TimeSpan.FromSeconds(-5) && elapsed < limit;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
            {
                return false;
            }
        }

        return Fresh(cliDir, "conversation_summaries.db")
            || Fresh(cliDir, "conversation_summaries.db-wal")
            || Fresh(cliDir, "jetbox_summaries_proto.pb")
            || Fresh(appDir, "conversation_summaries.db")
            || Fresh(appDir, "conversation_summaries.db-wal")
            || Fresh(appDir, "agyhub_summaries_proto.pb");
    }

    internal static string? FindCli(string? pathEnv = null, string? userProfile = null, string? localAppData = null, string? appData = null)
    {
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
            && FirstExisting(Path.Combine(userProfile, ".local", "bin"), "agy.exe", "agy.cmd") is { } localBin)
            return localBin;
        if (!string.IsNullOrWhiteSpace(localAppData)
            && FirstExisting(Path.Combine(localAppData, "Programs", "Antigravity", "bin"), "agy.exe", "agy.cmd") is { } programBin)
            return programBin;
        if (!string.IsNullOrWhiteSpace(appData)
            && FirstExisting(Path.Combine(appData, "npm"), "agy.cmd") is { } npmBin)
            return npmBin;

        if (!string.IsNullOrWhiteSpace(pathEnv))
        {
            foreach (var entry in pathEnv.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
            {
                var dir = entry.Trim().Trim('"').Trim();
                if (FirstExisting(dir, "agy.exe", "agy.cmd", "agy.bat") is { } onPath)
                    return onPath;
            }
        }
        return null;
    }

    internal static (LimitWindow? FiveHours, LimitWindow? Week)? ReadCli(string? cli = null, TimeSpan? timeout = null)
    {
        cli ??= FindCli();
        if (string.IsNullOrWhiteSpace(cli)) return null;
        try
        {
            var start = new ProcessStartInfo(cli)
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                RedirectStandardInput = true,
                StandardOutputEncoding = Encoding.UTF8,
                WorkingDirectory = Path.GetTempPath()
            };
            start.ArgumentList.Add("usage");
            start.ArgumentList.Add("--json");

            using var process = Process.Start(start);
            if (process is null) return null;
            try { process.StandardInput.Close(); } catch (IOException) { }

            var stdoutTask = process.StandardOutput.ReadToEndAsync();
            var stderrTask = process.StandardError.ReadToEndAsync();
            var wait = timeout ?? TimeSpan.FromSeconds(15);
            var waitMs = (int)Math.Clamp(wait.TotalMilliseconds, 0.0, int.MaxValue);
            if (!process.WaitForExit(waitMs))
            {
                try { process.Kill(true); }
                catch (InvalidOperationException) { }
                catch (Win32Exception) { }
                return null;
            }
            if (process.ExitCode != 0) return null;
            if (!stdoutTask.Wait(2000)) return null;
            _ = stderrTask;
            return ParseCli(stdoutTask.Result);
        }
        catch (Exception e) when (e is Win32Exception or InvalidOperationException or IOException or UnauthorizedAccessException or AggregateException)
        {
            return null;
        }
    }

    internal static (LimitWindow? FiveHours, LimitWindow? Week)? Parse(string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind != JsonValueKind.Object
                || !doc.RootElement.TryGetProperty("response", out var response) || response.ValueKind != JsonValueKind.Object
                || !response.TryGetProperty("groups", out var groups) || groups.ValueKind != JsonValueKind.Array) return null;
            foreach (var group in groups.EnumerateArray())
            {
                if (group.ValueKind != JsonValueKind.Object
                    || !group.TryGetProperty("displayName", out var name) || name.ValueKind != JsonValueKind.String
                    || name.GetString() is not { } title
                    || !title.StartsWith("Gemini", StringComparison.OrdinalIgnoreCase)
                    || !group.TryGetProperty("buckets", out var buckets) || buckets.ValueKind != JsonValueKind.Array) continue;
                LimitWindow? five = null, week = null;
                foreach (var bucket in buckets.EnumerateArray())
                {
                    if (bucket.ValueKind != JsonValueKind.Object) continue;
                    var window = bucket.TryGetProperty("window", out var w) && w.ValueKind == JsonValueKind.String ? w.GetString() : null;
                    if (window is not ("5h" or "weekly")) continue;
                    var left = bucket.TryGetProperty("remainingFraction", out var f) && f.ValueKind == JsonValueKind.Number && f.TryGetDouble(out var share) ? share : 0;
                    DateTimeOffset? resets = bucket.TryGetProperty("resetTime", out var r) && r.ValueKind == JsonValueKind.String
                        && DateTimeOffset.TryParse(r.GetString(), CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var at) ? at : null;
                    var read = new LimitWindow(Math.Clamp(left, 0, 1), resets);
                    if (window == "5h") five = read;
                    else week = read;
                }
                return five is null && week is null ? null : (five, week);
            }
            return null;
        }
        catch (JsonException)
        {
            return null;
        }
    }

    internal static (LimitWindow? FiveHours, LimitWindow? Week)? ParseCli(string json)
    {
        if (string.IsNullOrWhiteSpace(json)) return null;
        JsonDocument doc;
        try
        {
            doc = JsonDocument.Parse(json);
        }
        catch (JsonException)
        {
            var start = json.IndexOf('{');
            var end = json.LastIndexOf('}');
            if (start < 0 || end <= start) return null;
            try
            {
                doc = JsonDocument.Parse(json[start..(end + 1)]);
            }
            catch (JsonException)
            {
                return null;
            }
        }

        using (doc)
        {
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;
            if (root.TryGetProperty("status", out var status) && status.ValueKind == JsonValueKind.String
                && !string.Equals(status.GetString(), "SUCCESS", StringComparison.Ordinal))
                return null;
            if (!root.TryGetProperty("command", out var command) || command.ValueKind != JsonValueKind.Object
                || !command.TryGetProperty("data", out var data) || data.ValueKind != JsonValueKind.Object
                || !data.TryGetProperty("groups", out var groups) || groups.ValueKind != JsonValueKind.Array)
                return null;

            foreach (var group in groups.EnumerateArray())
            {
                if (group.ValueKind != JsonValueKind.Object) continue;
                string? title = null;
                if (group.TryGetProperty("name", out var nameProp) && nameProp.ValueKind == JsonValueKind.String)
                    title = nameProp.GetString();
                else if (group.TryGetProperty("displayName", out var displayProp) && displayProp.ValueKind == JsonValueKind.String)
                    title = displayProp.GetString();
                if (title is null || !title.StartsWith("Gemini", StringComparison.OrdinalIgnoreCase)
                    || !group.TryGetProperty("buckets", out var buckets) || buckets.ValueKind != JsonValueKind.Array)
                    continue;

                LimitWindow? five = null, week = null;
                foreach (var bucket in buckets.EnumerateArray())
                {
                    if (bucket.ValueKind != JsonValueKind.Object) continue;
                    var window = bucket.TryGetProperty("window", out var w) && w.ValueKind == JsonValueKind.String ? w.GetString() : null;
                    if (window is not ("5h" or "weekly")) continue;

                    double left = 0;
                    if (bucket.TryGetProperty("remaining_fraction", out var rf) && rf.ValueKind == JsonValueKind.Number && rf.TryGetDouble(out var share))
                        left = share;
                    else if (bucket.TryGetProperty("remainingFraction", out var rfCamel) && rfCamel.ValueKind == JsonValueKind.Number && rfCamel.TryGetDouble(out var shareCamel))
                        left = shareCamel;

                    DateTimeOffset? resets = null;
                    string? resetText = null;
                    if (bucket.TryGetProperty("reset_time", out var rt) && rt.ValueKind == JsonValueKind.String)
                        resetText = rt.GetString();
                    else if (bucket.TryGetProperty("resetTime", out var rtCamel) && rtCamel.ValueKind == JsonValueKind.String)
                        resetText = rtCamel.GetString();
                    if (resetText is not null
                        && DateTimeOffset.TryParse(resetText, CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var at))
                        resets = at;

                    var read = new LimitWindow(Math.Clamp(left, 0, 1), resets);
                    if (window == "5h") five = read;
                    else week = read;
                }
                return five is null && week is null ? null : (five, week);
            }
            return null;
        }
    }
}
