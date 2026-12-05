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
internal static class AntigravityQuota
{
    private const string Method = "exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary";
    private const string Body = """{"metadata":{"ideName":"antigravity","extensionName":"antigravity","locale":"en"}}""";
    private static readonly HttpClient Client = new() { Timeout = TimeSpan.FromSeconds(5) };

    // The Gemini group's five-hour and weekly windows, or null when the app (its server) is not running or answered oddly.
    public static (LimitWindow? FiveHours, LimitWindow? Week)? Read(string? home = null)
    {
        if (AntigravityCompactor.Hub(home ?? AntigravitySource.DefaultHome) is not { } hub) return null;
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
        catch (Exception e) when (e is HttpRequestException or TaskCanceledException or IOException)
        {
            return null;
        }
    }

    internal static (LimitWindow? FiveHours, LimitWindow? Week)? Parse(string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (!doc.RootElement.TryGetProperty("response", out var response)
                || !response.TryGetProperty("groups", out var groups) || groups.ValueKind != JsonValueKind.Array) return null;
            foreach (var group in groups.EnumerateArray())
            {
                if (!group.TryGetProperty("displayName", out var name) || name.GetString() is not { } title
                    || !title.StartsWith("Gemini", StringComparison.OrdinalIgnoreCase)
                    || !group.TryGetProperty("buckets", out var buckets) || buckets.ValueKind != JsonValueKind.Array) continue;
                LimitWindow? five = null, week = null;
                foreach (var bucket in buckets.EnumerateArray())
                {
                    var window = bucket.TryGetProperty("window", out var w) ? w.GetString() : null;
                    var left = bucket.TryGetProperty("remainingFraction", out var f) && f.TryGetDouble(out var share) ? share : 0;
                    DateTimeOffset? resets = bucket.TryGetProperty("resetTime", out var r) && r.ValueKind == JsonValueKind.String
                        && DateTimeOffset.TryParse(r.GetString(), out var at) ? at : null;
                    var read = new LimitWindow(Math.Clamp(left, 0, 1), resets);
                    if (window == "5h") five = read;
                    else if (window == "weekly") week = read;
                }
                return (five, week);
            }
            return null;
        }
        catch (JsonException)
        {
            return null;
        }
    }
}
