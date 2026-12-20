// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

using System.IO.Compression;
using System.Text;

namespace TokenOverlay;

// OpenCode capsule: turns cut from OpenCode's message rows, their three rates and the context ring, read from a made-up
// database through Windows' SQLite the way the real one is.
internal static class OpenCodeChecks
{
    public static object Run(string directory)
    {
        Directory.CreateDirectory(directory);
        var checks = new List<string>();
        void Check(bool passed, string name) { if (!passed) throw new InvalidOperationException(name); checks.Add(name); }
        static bool Near(double? value, double expected) => value is double v && Math.Abs(v - expected) < 0.01;
        long seq = 0;
        OpenCodeRow Message(string type, long at, string? outcome = null) => new(++seq, type, at, null, null, null, 0, 0, 0, 0, 0, null, null, outcome);
        OpenCodeRow Request(long created, long? first, long? completed, long output, long reasoning, long input = 100,
            long read = 900, long write = 0, string model = "deepseek-v4.1-flash", long? streamed = null, string provider = "opencode-go") =>
            new(++seq, "assistant", created, created, first, completed, input, output, reasoning, read, write, provider, model, null, streamed);

        // Turn 1, 0 → 10 s: two requests, answers in 1 → 3 s and 6 → 8 s, each waiting 1 s for its first piece; each step
        // then runs its tools for 0.5 s before it completes. Output 300 + 100 reasoning and 500 + 100: 1000 tokens.
        // TPS 1000 ÷ 10 s = 100, 모델 ÷ 4 s = 250, 생성 ÷ 2 s = 500 (the tools' time left out).
        var turn1 = new List<OpenCodeRow>
        {
            Message("user", 0), Request(1000, 2000, 3500, 300, 100, streamed: 3000),
            Request(6000, 7000, 8500, 500, 100, read: 1900, streamed: 8000),
            Message("idle", 10_000, "succeeded")
        };
        var one = OpenCodeTurns.Read(turn1);
        Check(one.Turn is { Output: 1000, Input: 3000, Cached: 2800, Running: false, State: "완료", ModelRequests: 2 }
            && Near(one.Turn.Seconds, 10) && Near(one.Turn.TokensPerSecond, 100) && Near(one.Turn.ModelTokensPerSecond, 250)
            && Near(one.Turn.PureTokensPerSecond, 500),
            "a turn: output with reasoning over the turn (TPS), over its requests (모델) and over their generating time (생성)");
        // A step recorded before OpenCode kept "streamed" ends at "completed": 200 ÷ 3 s (모델) and ÷ 2 s (생성).
        var older = OpenCodeTurns.Read([Message("user", 0), Request(1000, 2000, 4000, 200, 0), Message("idle", 5000, "succeeded")]);
        Check(Near(older.Turn?.ModelTokensPerSecond, 200 / 3.0) && Near(older.Turn?.PureTokensPerSecond, 100),
            "a step with no streamed time counts to its completed time");
        Check(one.Context == 2000 && one.Provider == "opencode-go" && one.Model == "deepseek-v4.1-flash" && one.Turn!.Model == "deepseek-v4.1-flash",
            "context is the last request's input with its cache reads and writes, and its model");

        // Turn 2 starts and runs: a request still streaming. The finished turn stays, marked running (직전).
        var running = turn1.Concat([Message("user", 20_000), Request(21_000, 22_000, null, 50, 0, read: 5000)]).ToList();
        var two = OpenCodeTurns.Read(running);
        Check(two.Turn is { Output: 1000, Running: true } && Near(two.Turn.Seconds, 10) && two.Recent.Count == 1,
            "while a turn runs the last finished one stays on screen, marked running");
        Check(two.Context == 2000, "a request still streaming does not move the context yet");

        // A first turn still running has nothing finished to show: the waiting state.
        var first = OpenCodeTurns.Read([Message("user", 0), Request(1000, 2000, null, 10, 0)]);
        Check(first.Turn is { Running: true, Seconds: null }, "a first turn still running waits for its end");

        // A sub-agent's result (synthetic) and a message sent mid-turn stay inside the same turn.
        var steered = turn1.Take(2).Concat([Message("synthetic", 4000), Message("user", 4500), Request(5000, 5500, 7000, 200, 0),
            Message("idle", 9000, "interrupted")]).ToList();
        var three = OpenCodeTurns.Read(steered);
        Check(three.Turn is { Output: 600, State: "중단", ModelRequests: 2 } && Near(three.Turn.Seconds, 9) && three.Recent.Count == 1,
            "messages inside a turn do not start another; an interrupted turn reads 중단");
        Check(OpenCodeTurns.Read(turn1.Take(3).Append(Message("idle", 10_000, "failed")).ToList()).Turn?.State == "오류",
            "a failed turn reads 오류");

        // History: finished turns, newest first.
        var later = running.Concat([Request(23_000, 23_500, 25_000, 300, 0, read: 9000, write: 30_000), Message("idle", 30_000, "succeeded")]).ToList();
        var four = OpenCodeTurns.Read(later);
        Check(four.Recent.Count == 2 && four.Recent[0].Output == 300 && four.Recent[1].Output == 1000 && four.Turn is { Running: false, Output: 300 },
            "recent turns newest first; a request that never completed adds nothing");
        Check(four.Recent[0].Restored && !four.Recent[1].Restored, "a request writing more than half its context to the cache marks the turn rebuilt");
        Check(OpenCodeTurns.Read([Request(0, 500, 1000, 10, 0)]).Turn is { Running: true }, "a request with no message before it opens a turn of its own");

        // A turn stopped before any token was recorded (as at 2026-11-16 05:50, "직전 0 · 6초 · 0.00"): passed over, as 직전
        // while the next runs and when it is the last; a chat with nothing else still shows it.
        var blank = turn1.Concat([Message("user", 20_000), Request(20_100, 22_000, 27_000, 0, 0, input: 0, read: 0), Message("idle", 27_000, "interrupted")]).ToList();
        var skipped = OpenCodeTurns.Read(blank);
        var skippedRunning = OpenCodeTurns.Read(blank.Concat([Message("user", 30_000), Request(30_100, 31_000, null, 10, 0)]).ToList());
        Check(skipped.Turn is { Output: 1000, State: "완료", Running: false } && skipped.Recent.Count == 1
            && skippedRunning.Turn is { Output: 1000, Running: true } && skippedRunning.Recent.Count == 1,
            "an interrupted turn with no tokens recorded is passed over");
        Check(OpenCodeTurns.Read(blank.Skip(4).ToList()).Turn is { State: "중단", Output: 0 }
            && OpenCodeTurns.Read(steered).Recent.Count == 1, "only that turn: still shown; an interrupted turn with tokens stays");

        // A 0-token aborted/errored request inside an otherwise normal turn must not pollute 모델 or 생성 tok/s.
        var mixedZeroToken = new List<OpenCodeRow>
        {
            Message("user", 0),
            Request(1000, 2000, 3500, 300, 100, streamed: 3000),
            Request(4000, 5000, 20_000, 0, 0, input: 0, read: 0, write: 0, streamed: 19_000),
            Message("idle", 21_000, "interrupted")
        };
        var unpolluted = OpenCodeTurns.Read(mixedZeroToken);
        Check(unpolluted.Turn is { Output: 400, State: "중단", ModelRequests: 1 }
            && Near(unpolluted.Turn.ModelTokensPerSecond, 200) && Near(unpolluted.Turn.PureTokensPerSecond, 400),
            "a 0-token aborted request in a mixed turn does not pollute 모델 or 생성 tok/s");
        Check(ContextUsage.Note("deepseek-v4.1-flash-1017-uncensored", 524_288, "DeepSeek V4.1 Flash Uncensored") == "DeepSeek V4.1 Flash Uncensored\n524K"
            && ContextUsage.Note("deepseek-v4.1-flash", 500_000, "   ") == "Deepseek V4.1 Flash\n500K"
            && ContextUsage.Note("deepseek-v4.1-flash", 0, "Custom") is null,
            "ContextUsage.Note prefers a non-blank custom displayName and falls back to ModelNames.Short");

        Check(OpenCodeSource.SessionTitle("긴 문서 요약 · OpenCode") == "긴 문서 요약" && OpenCodeSource.SessionTitle("OpenCode") is null
            && OpenCodeSource.SessionTitle(" · OpenCode") is null && OpenCodeSource.SessionTitle(null) is null,
            "the window title less \" · OpenCode\" is the chat's title");

        // The same rows in a made-up database, read through Windows' SQLite with json_extract, numbers only.
        var path = Path.Combine(directory, "opencode-fixture.db");
        foreach (var file in new[] { path, path + "-wal", path + "-shm", path + "-journal" }) File.Delete(file);
        var db = OpenCodeSource.Sqlite.Open(path, write: true);
        Check(db != IntPtr.Zero, "a made-up database opens");
        try
        {
            Check(OpenCodeSource.Sqlite.Execute(db,
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer);"
                + "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);"
                + "create table kv (key text primary key, value text);"
                + "insert into session_v2 values ('ses_main', '긴 문서 요약', null, null), ('ses_child', '긴 문서 요약', 'ses_main', null),"
                + " ('ses_a', '두 개', null, null), ('ses_b', '두 개', null, null), ('ses_old', '보관됨', null, 1);"
                + "insert into kv values ('models-dev:v2:catalog', json_object('updatedAt', 1, 'body',"
                + " json_quote(json_object('opencode-go', json_object('models', json_object('deepseek-v4.1-flash', json_object('limit', json_object('context', 1000000, 'output', 384000)))))))) ;"),
                "fixture tables");
            var rowsSql = string.Join(";", turn1.Select(r => Insert(r, r.At)));
            Check(OpenCodeSource.Sqlite.Execute(db, rowsSql), "fixture rows");
        }
        finally { OpenCodeSource.Sqlite.Close(db); }

        // OpenCode's compaction setting (user, 2026-11-16): the ring counts to where automatic compaction starts.
        var config = Path.Combine(directory, "opencode-config");
        Directory.CreateDirectory(config);
        foreach (var file in Directory.GetFiles(config)) File.Delete(file);
        var w = OpenCodeCompaction.Default;
        Check(OpenCodeCompaction.Point(1_000_000, w) == 850_000 && OpenCodeCompaction.Point(64_000, w) == 48_000
            && OpenCodeCompaction.Point(1_000_000, OpenCodeCompaction.Parse("""{"compaction":{"buffer":"50%"}}""")) == 500_000
            && OpenCodeCompaction.Point(128_000, OpenCodeCompaction.Parse("""{"compaction":{"buffer":"20%"}}""")) == 102_400
            && OpenCodeCompaction.Point(1_000_000, OpenCodeCompaction.Parse("""{"compaction":{"buffer":"12.5%"}}""")) == 875_000
            && OpenCodeCompaction.Point(1_000_000, OpenCodeCompaction.Parse("""{"compaction":{"buffer":20000}}""")) == 980_000
            && OpenCodeCompaction.Point(16_000, OpenCodeCompaction.Parse("""{"compaction":{"buffer":20000}}""")) == 16_000
            && OpenCodeCompaction.Point(1_000_000, OpenCodeCompaction.Parse("""{"compaction":{"buffer":2000000}}""")) == 850_000
            && OpenCodeCompaction.Point(1_000_000, OpenCodeCompaction.Parse("""{"compaction":{"auto":false,"buffer":"50%"}}""")) == 1_000_000
            && OpenCodeCompaction.Parse("""{"compaction":{"buffer":"150%"}}""") == w && OpenCodeCompaction.Parse("{ not json") == w
            && OpenCodeCompaction.Parse("""{"mcp":{}}""") == w && OpenCodeCompaction.Parse("[1]") == w
            && OpenCodeCompaction.Parse("{\n // a comment\n \"compaction\": { \"buffer\": \"60%\", },\n}") == new OpenCodeCompaction.Setting(true, 0.6, null),
            "compaction: a buffer share or tokens kept free, 15% and at least 16k when unset or too large, the whole window when auto is off; comments and trailing commas read");
        var source = new OpenCodeSource(path, config);
        var read = source.Read("긴 문서 요약");
        Check(read is { Id: "ses_main", Error: null, Snapshot: { App: HostApp.OpenCode, ThreadTitle: "긴 문서 요약" } snap }
            && snap.Turn is { Output: 1000 } t && Near(t.TokensPerSecond, 100) && Near(t.ModelTokensPerSecond, 250) && Near(t.PureTokensPerSecond, 500),
            "the database read gives the same turn as the rows (Windows' SQLite has json_extract)");
        Check(read.Snapshot!.ContextUsedTokens == 2000 && read.Snapshot.ContextFill is double fill && Math.Abs(fill - 2000 / 850_000.0) < 1e-9
            && read.Snapshot.RingNote == "Deepseek V4.1 Flash\n850K" && read.Snapshot.ContextWindowTokens == 1_000_000,
            "the ring: last context against where compaction starts in the model's window from OpenCode's own catalogue (stored as JSON text); 15% free without a config");
        File.WriteAllText(Path.Combine(config, "opencode.json"), """{"$schema":"https://opencode.ai/config.json","compaction":{"auto":true,"keep":{"tokens":24000},"buffer":"50%"}}""");
        var moved = source.Read("긴 문서 요약").Snapshot;
        Check(moved is { RingNote: "Deepseek V4.1 Flash\n500K", ContextFill: double half } && Math.Abs(half - 0.004) < 1e-9,
            "a changed compaction setting moves the ring without a new row");
        Check(source.Read("두 개") is { Id: null, Error: "같은 제목의 OpenCode 세션이 여럿임" }
            && source.Read("없는 제목") is { Id: null, Error: "현재 화면 제목과 일치하는 OpenCode 세션 없음" }
            && source.Read("보관됨").Id is null,
            "a title shared by two chats, a missing one and an archived one are not guessed");

        // A later poll reads only what changed: turn 2's rows, then a row updated in place.
        var next = later.Skip(turn1.Count).ToArray();
        db = OpenCodeSource.Sqlite.Open(path, write: true);
        try { Check(OpenCodeSource.Sqlite.Execute(db, string.Join(";", next.Select(r => Insert(r, r.At)))), "more fixture rows"); }
        finally { OpenCodeSource.Sqlite.Close(db); }
        var again = source.Read("긴 문서 요약");
        Check(again.Snapshot?.Turn is { Output: 300, Running: false } && again.Snapshot.History?.Turns.Count == 2,
            "rows added since the last read are taken in");
        Check(TurnPresentation.Create(read.Snapshot) is { SubLine: "모델 250.00 TPS", SubLine2: "생성 500.00 TPS", RingNote: "Deepseek V4.1 Flash\n850K" } shown
            && shown.Secondary.Value == "100.00",
            "the capsule shows TPS, 모델 and 생성 for OpenCode, and the ring's note");

        // A compaction is a row of its own the turn reader skips; PaseoCompactor asks whether it is the newest (2026-12-05).
        var answeredLast = source.CompactedLast("ses_main");
        db = OpenCodeSource.Sqlite.Open(path, write: true);
        try
        {
            Check(OpenCodeSource.Sqlite.Execute(db, "insert into session_message values ('msg_9999', 'ses_main', 'compaction', 9999, 1, 1,"
                + " json_object('tokens', json_object('input', 460922, 'output', 3146), 'summary', '본문'))"), "compaction fixture row");
        }
        finally { OpenCodeSource.Sqlite.Close(db); }
        Check(answeredLast == false && source.CompactedLast("ses_main") == true && source.CompactedLast("ses_none") == false,
            "compaction: the newest model row being a compaction is told apart from an answer");
        File.Delete(path);

        // Custom provider config (opencode.json) and OpenCode v2.5.1 compressed models-dev:v7:catalog (gzip + base64).
        static string GzipBase64(string text)
        {
            using var ms = new MemoryStream();
            using (var gzip = new GZipStream(ms, CompressionLevel.Optimal, leaveOpen: true))
            {
                var bytes = Encoding.UTF8.GetBytes(text);
                gzip.Write(bytes, 0, bytes.Length);
            }
            return Convert.ToBase64String(ms.ToArray());
        }

        var tempDir = Path.Combine(Path.GetTempPath(), $"TokenOverlay-opencode-{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempDir);
        try
        {
            // 1) Custom provider in opencode.json: limit.context, display name, compaction buffer, and immediate refresh.
            var customDb = Path.Combine(tempDir, "custom.db");
            var customConfig = Path.Combine(tempDir, "custom-config");
            Directory.CreateDirectory(customConfig);
            var customRows = new List<OpenCodeRow>
            {
                Message("user", 0),
                Request(1000, 2000, 3500, 300, 100, input: 100_000, read: 162_144, model: "deepseek-v4.1-flash-1017-uncensored",
                    streamed: 3000, provider: "silkcompute"),
                Message("idle", 4000, "succeeded")
            };
            db = OpenCodeSource.Sqlite.Open(customDb, write: true);
            Check(db != IntPtr.Zero, "custom provider fixture database opens");
            try
            {
                Check(OpenCodeSource.Sqlite.Execute(db,
                    "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer);"
                    + "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);"
                    + "create table kv (key text primary key, value text);"
                    + "insert into session_v2 values ('ses_custom', '커스텀 프로바이더', null, null);"),
                    "custom provider fixture tables");
                Check(OpenCodeSource.Sqlite.Execute(db, string.Join(";", customRows.Select(r => Insert(r, r.At, "ses_custom")))),
                    "custom provider fixture rows");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var customConfigFile = Path.Combine(customConfig, "opencode.json");
            File.WriteAllText(customConfigFile, """
                {
                  "compaction": { "buffer": "50%" },
                  "provider": {
                    "silkcompute": {
                      "models": {
                        "deepseek-v4.1-flash-1017-uncensored": {
                          "name": "DeepSeek V4.1 Flash Uncensored",
                          "limit": { "context": 1048576 }
                        }
                      }
                    }
                  }
                }
                """);
            var customSource = new OpenCodeSource(customDb, customConfig);
            var customRead = customSource.Read("커스텀 프로바이더");
            Check(customRead is { Id: "ses_custom", Error: null, Snapshot: { ContextWindowTokens: 1_048_576, ContextUsedTokens: 262_144,
                    RingNote: "DeepSeek V4.1 Flash Uncensored\n524K", ContextFill: double customFill } }
                && Math.Abs(customFill - 262_144 / 524_288.0) < 1e-9,
                "custom provider in opencode.json supplies context limit, custom display name and compaction fill");

            // Editing opencode.json updates limit and display name immediately without a new message row.
            File.WriteAllText(customConfigFile, """
                {
                  "compaction": { "buffer": "50%" },
                  "provider": {
                    "silkcompute": {
                      "models": {
                        "deepseek-v4.1-flash-1017-uncensored": {
                          "name": "DeepSeek V4.1 Custom",
                          "limit": { "context": 2097152 }
                        }
                      }
                    }
                  }
                }
                """);
            File.SetLastWriteTimeUtc(customConfigFile, File.GetLastWriteTimeUtc(customConfigFile).AddSeconds(2));
            var refreshedCustom = customSource.Read("커스텀 프로바이더");
            Check(refreshedCustom is { Id: "ses_custom", Error: null, Snapshot: { ContextWindowTokens: 2_097_152,
                    RingNote: "DeepSeek V4.1 Custom\n1M", ContextFill: double refreshedFill } }
                && Math.Abs(refreshedFill - 262_144 / 1_048_576.0) < 1e-9,
                "updating custom provider model config in opencode.json refreshes ring and model name without a new row");

            // Deleting opencode.json reverts to defaults and empty custom model map.
            File.Delete(customConfigFile);
            var deletedCustom = customSource.Read("커스텀 프로바이더");
            Check(deletedCustom is { Id: "ses_custom", Error: null, Snapshot: { ContextWindowTokens: 0, RingNote: null, ContextFill: null } },
                "deleting opencode.json reverts to default compaction and clears custom provider models");

            // 2) OpenCode v2.5.1 models-dev:v7:catalog (gzip + base64 JSON array) and corrupt payload safe fallback.
            var v7Db = Path.Combine(tempDir, "v7.db");
            var v7Config = Path.Combine(tempDir, "v7-config");
            Directory.CreateDirectory(v7Config);
            var v7Rows = new List<OpenCodeRow>
            {
                Message("user", 0),
                Request(1000, 2000, 3500, 300, 100, input: 1000, read: 1000, model: "deepseek-v4.1-flash", streamed: 3000, provider: "opencode-go"),
                Message("idle", 4000, "succeeded")
            };
            var v7Base = GzipBase64("""[{"info":{"id":"opencode-go"},"models":[{"id":"deepseek-v4.1-flash","limit":{"context":1000000}}]}]""");
            db = OpenCodeSource.Sqlite.Open(v7Db, write: true);
            Check(db != IntPtr.Zero, "v7 catalog fixture database opens");
            try
            {
                Check(OpenCodeSource.Sqlite.Execute(db,
                    "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer);"
                    + "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);"
                    + "create table kv (key text primary key, value text);"
                    + "insert into session_v2 values ('ses_v7', 'V7 카탈로그', null, null);"),
                    "v7 catalog fixture tables");
                Check(OpenCodeSource.Sqlite.Execute(db, string.Join(";", v7Rows.Select(r => Insert(r, r.At, "ses_v7")))),
                    "v7 catalog fixture rows");
                Check(OpenCodeSource.Sqlite.Query(db,
                    "insert into kv values ('models-dev:v7:catalog', json_object('updatedAt', 100, 'digest', 'd1', 'base', ?1))",
                    s => OpenCodeSource.Sqlite.Bind(s, 1, v7Base), _ => { }),
                    "v7 catalog fixture row");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var v7Read = new OpenCodeSource(v7Db, v7Config).Read("V7 카탈로그");
            Check(v7Read is { Id: "ses_v7", Error: null, Snapshot: { ContextWindowTokens: 1_000_000,
                    RingNote: "Deepseek V4.1 Flash\n850K", ContextFill: double v7Fill } }
                && Math.Abs(v7Fill - 2000 / 850_000.0) < 1e-9,
                "models-dev:v7:catalog gzip+base64 JSON array provides model context window");

            // Corrupt base64 in v7 falls back safely to legacy v4 $.body.
            db = OpenCodeSource.Sqlite.Open(v7Db, write: true);
            try
            {
                Check(OpenCodeSource.Sqlite.Execute(db,
                    "insert or replace into kv values ('models-dev:v7:catalog', json_object('updatedAt', 101, 'digest', 'bad-b64', 'base', '!!!not-base64!!!'));"
                    + "insert or replace into kv values ('models-dev:v4:catalog', json_object('updatedAt', 50, 'body',"
                    + " json_quote(json_object('opencode-go', json_object('models', json_object('deepseek-v4.1-flash', json_object('limit', json_object('context', 512000))))))));"),
                    "corrupt v7 base64 with v4 fallback rows");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var fallbackRead = new OpenCodeSource(v7Db, v7Config).Read("V7 카탈로그");
            Check(fallbackRead is { Id: "ses_v7", Error: null, Snapshot: { ContextWindowTokens: 512_000, RingNote: "Deepseek V4.1 Flash\n435K" } },
                "corrupt v7 base64 safely falls back to lower catalog version (v4)");

            // Valid base64 of non-gzip bytes with no legacy catalog returns 0 safely without throwing.
            var badGzip = Convert.ToBase64String(Encoding.UTF8.GetBytes("not a gzip payload"));
            db = OpenCodeSource.Sqlite.Open(v7Db, write: true);
            try
            {
                Check(OpenCodeSource.Sqlite.Execute(db, "delete from kv where key = 'models-dev:v4:catalog';")
                    && OpenCodeSource.Sqlite.Query(db,
                        "insert or replace into kv values ('models-dev:v7:catalog', json_object('updatedAt', 102, 'digest', 'bad-gz', 'base', ?1))",
                        s => OpenCodeSource.Sqlite.Bind(s, 1, badGzip), _ => { }),
                    "corrupt v7 gzip row");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var corruptGzipRead = new OpenCodeSource(v7Db, v7Config).Read("V7 카탈로그");
            Check(corruptGzipRead is { Id: "ses_v7", Error: null, Snapshot: { ContextWindowTokens: 0, RingNote: null, ContextFill: null } },
                "corrupt v7 gzip payload fails safely to 0 without throwing");

            // 3) Same OpenCodeSource instance: kv catalog added/updated without new messages, malformed JSON rows
            //    coexisting with a valid catalog, and unstamped (no updatedAt/digest) v7 recovering from corrupt base.
            var liveDb = Path.Combine(tempDir, "catalog-live.db");
            var liveConfig = Path.Combine(tempDir, "catalog-live-config");
            Directory.CreateDirectory(liveConfig);
            var liveRows = new List<OpenCodeRow>
            {
                Message("user", 0),
                Request(1000, 2000, 3500, 300, 100, input: 1000, read: 1000, model: "deepseek-v4.1-flash", streamed: 3000, provider: "opencode-go"),
                Message("idle", 4000, "succeeded")
            };
            db = OpenCodeSource.Sqlite.Open(liveDb, write: true);
            Check(db != IntPtr.Zero, "live catalog fixture database opens");
            try
            {
                Check(OpenCodeSource.Sqlite.Execute(db,
                    "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer);"
                    + "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);"
                    + "create table kv (key text primary key, value text);"
                    + "insert into session_v2 values ('ses_live', '카탈로그 갱신', null, null);"),
                    "live catalog fixture tables");
                Check(OpenCodeSource.Sqlite.Execute(db, string.Join(";", liveRows.Select(r => Insert(r, r.At, "ses_live")))),
                    "live catalog fixture rows");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var liveSource = new OpenCodeSource(liveDb, liveConfig);
            var noCatalog = liveSource.Read("카탈로그 갱신");
            Check(noCatalog is { Id: "ses_live", Error: null, Snapshot: { ContextWindowTokens: 0, RingNote: null, ContextFill: null } },
                "missing kv catalog yields 0 context window on initial read");

            var liveV7Small = GzipBase64("""[{"info":{"id":"opencode-go"},"models":[{"id":"deepseek-v4.1-flash","limit":{"context":512000}}]}]""");
            db = OpenCodeSource.Sqlite.Open(liveDb, write: true);
            try
            {
                Check(OpenCodeSource.Sqlite.Query(db,
                    "insert into kv values ('models-dev:v7:catalog', json_object('updatedAt', 100, 'digest', 'd1', 'base', ?1))",
                    s => OpenCodeSource.Sqlite.Bind(s, 1, liveV7Small), _ => { }),
                    "insert initial v7 catalog into kv");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var afterAdd = liveSource.Read("카탈로그 갱신");
            Check(afterAdd is { Id: "ses_live", Error: null, Snapshot: { ContextWindowTokens: 512_000,
                    RingNote: "Deepseek V4.1 Flash\n435K", ContextFill: double addFill } }
                && Math.Abs(addFill - 2000 / 435_200.0) < 1e-9,
                "adding kv catalog refreshes ring and context window on the same source without a new message row");

            var liveV7Large = GzipBase64("""[{"info":{"id":"opencode-go"},"models":[{"id":"deepseek-v4.1-flash","limit":{"context":1000000}}]}]""");
            db = OpenCodeSource.Sqlite.Open(liveDb, write: true);
            try
            {
                Check(OpenCodeSource.Sqlite.Query(db,
                    "insert or replace into kv values ('models-dev:v7:catalog', json_object('updatedAt', 101, 'digest', 'd2', 'base', ?1))",
                    s => OpenCodeSource.Sqlite.Bind(s, 1, liveV7Large), _ => { }),
                    "update v7 catalog limit in kv");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var afterUpdate = liveSource.Read("카탈로그 갱신");
            Check(afterUpdate is { Id: "ses_live", Error: null, Snapshot: { ContextWindowTokens: 1_000_000,
                    RingNote: "Deepseek V4.1 Flash\n850K", ContextFill: double updateFill } }
                && Math.Abs(updateFill - 2000 / 850_000.0) < 1e-9,
                "updating kv catalog limit refreshes ring and context window on the same source without a new message row");

            // Malformed JSON rows in models-dev:vnext:catalog and models-dev:v9:catalog must not break valid v4 lookup.
            db = OpenCodeSource.Sqlite.Open(liveDb, write: true);
            try
            {
                Check(OpenCodeSource.Sqlite.Execute(db,
                    "delete from kv;"
                    + "insert into kv values ('models-dev:vnext:catalog', '{');"
                    + "insert into kv values ('models-dev:v9:catalog', '{');"
                    + "insert into kv values ('models-dev:v4:catalog', json_object('updatedAt', 50, 'body',"
                    + " json_quote(json_object('opencode-go', json_object('models', json_object('deepseek-v4.1-flash', json_object('limit', json_object('context', 640000))))))));"),
                    "malformed vnext/v9 catalog rows alongside valid v4");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var pastMalformed = liveSource.Read("카탈로그 갱신");
            Check(pastMalformed is { Id: "ses_live", Error: null, Snapshot: { ContextWindowTokens: 640_000,
                    RingNote: "Deepseek V4.1 Flash\n544K", ContextFill: double v4Fill } }
                && Math.Abs(v4Fill - 2000 / 544_000.0) < 1e-9,
                "malformed JSON in vnext and v9 catalog rows does not prevent fallback to valid v4 catalog");

            // Unstamped v7 catalog (no updatedAt, no digest): corrupt base must not stick when overwritten with valid base.
            db = OpenCodeSource.Sqlite.Open(liveDb, write: true);
            try
            {
                Check(OpenCodeSource.Sqlite.Execute(db,
                    "delete from kv;"
                    + "insert into kv values ('models-dev:v7:catalog', json_object('base', '!!!corrupt-base64!!!'));"),
                    "unstamped corrupt v7 catalog row");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var unstampedCorrupt = liveSource.Read("카탈로그 갱신");
            Check(unstampedCorrupt is { Id: "ses_live", Error: null, Snapshot: { ContextWindowTokens: 0, RingNote: null, ContextFill: null } },
                "unstamped corrupt v7 catalog yields 0 without poisoning cache");

            db = OpenCodeSource.Sqlite.Open(liveDb, write: true);
            try
            {
                Check(OpenCodeSource.Sqlite.Query(db,
                    "insert or replace into kv values ('models-dev:v7:catalog', json_object('base', ?1))",
                    s => OpenCodeSource.Sqlite.Bind(s, 1, liveV7Large), _ => { }),
                    "overwrite unstamped v7 catalog with valid base");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var unstampedRecovered = liveSource.Read("카탈로그 갱신");
            Check(unstampedRecovered is { Id: "ses_live", Error: null, Snapshot: { ContextWindowTokens: 1_000_000,
                    RingNote: "Deepseek V4.1 Flash\n850K", ContextFill: double recoveredFill } }
                && Math.Abs(recoveredFill - 2000 / 850_000.0) < 1e-9,
                "overwriting unstamped v7 catalog from corrupt to valid base recovers limit on the same source");

            // 4) Revert/delete + more inserts (count grows while an older seq disappears) and probe query failure.
            var revDb = Path.Combine(tempDir, "revert.db");
            var revConfig = Path.Combine(tempDir, "revert-config");
            Directory.CreateDirectory(revConfig);
            var revBase = new List<OpenCodeRow>
            {
                new(1, "user", 0, null, null, null, 0, 0, 0, 0, 0, null, null, null),
                new(2, "assistant", 1000, 1000, 1500, 3000, 100, 400, 0, 900, 0, "opencode-go", "deepseek-v4.1-flash", null, 3000),
                new(3, "idle", 4000, null, null, null, 0, 0, 0, 0, 0, null, null, "succeeded")
            };
            db = OpenCodeSource.Sqlite.Open(revDb, write: true);
            Check(db != IntPtr.Zero, "revert fixture database opens");
            try
            {
                Check(OpenCodeSource.Sqlite.Execute(db,
                    "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer);"
                    + "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);"
                    + "create table kv (key text primary key, value text);"
                    + "insert into session_v2 values ('ses_rev', '되돌리기', null, null), ('ses_other', '다른 세션', null, null);"),
                    "revert fixture tables");
                Check(OpenCodeSource.Sqlite.Execute(db, string.Join(";", revBase.Select(r => Insert(r, r.At + 10_000, "ses_rev")))),
                    "revert initial rows");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var revSource = new OpenCodeSource(revDb, revConfig);
            var revInitial = revSource.Read("되돌리기");
            Check(revInitial is { Id: "ses_rev", Error: null, Snapshot.Turn.Output: 400 },
                "revert fixture initial turn read");

            // Delete seq 2 and 3 and insert seq 4..7 so total row count grows (3 -> 5), max seq grows, and max time_updated grows.
            var revReplacement = new List<OpenCodeRow>
            {
                new(4, "assistant", 2000, 2000, 2500, 3500, 100, 150, 0, 900, 0, "opencode-go", "deepseek-v4.1-flash", null, 3500),
                new(5, "idle", 5000, null, null, null, 0, 0, 0, 0, 0, null, null, "succeeded"),
                new(6, "user", 6000, null, null, null, 0, 0, 0, 0, 0, null, null, null),
                new(7, "idle", 7000, null, null, null, 0, 0, 0, 0, 0, null, null, "succeeded")
            };
            db = OpenCodeSource.Sqlite.Open(revDb, write: true);
            try
            {
                Check(OpenCodeSource.Sqlite.Execute(db,
                    "delete from session_message where session_id = 'ses_rev' and seq in (2, 3);"
                    + string.Join(";", revReplacement.Select(r => Insert(r, r.At + 20_000, "ses_rev")))),
                    "delete older seqs and insert more rows");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var revAfterDelete = revSource.Read("되돌리기");
            Check(revAfterDelete is { Id: "ses_rev", Error: null, Snapshot: { Turn.Output: 150, History.Turns.Count: 1 } },
                "liveSeqs check reloads session when a row is deleted even if total count grew");

            // Rolling back time_updated on an existing row also triggers a full reload.
            db = OpenCodeSource.Sqlite.Open(revDb, write: true);
            try
            {
                Check(OpenCodeSource.Sqlite.Execute(db,
                    "update session_message set time_updated = 100, data = json_set(data, '$.tokens.output', 222) where session_id = 'ses_rev' and seq = 4;"
                    + "update session_message set time_updated = 100 where session_id = 'ses_rev' and seq in (5, 6, 7);"),
                    "rollback time_updated fixture");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var revAfterRollback = revSource.Read("되돌리기");
            Check(revAfterRollback is { Id: "ses_rev", Error: null, Snapshot: { Turn.Output: 222, History.Turns.Count: 1 } },
                "time_updated rollback triggers a full session reload");

            // Probe query failure (missing session_message table): keeps cached snapshot for same session, fails closed for another.
            db = OpenCodeSource.Sqlite.Open(revDb, write: true);
            try { Check(OpenCodeSource.Sqlite.Execute(db, "drop table session_message;"), "drop session_message for probe failure"); }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var revProbeFailSame = revSource.ReadById("ses_rev", null);
            var revProbeFailOther = revSource.ReadById("ses_other", null);
            Check(revProbeFailSame is { Id: "ses_rev", Error: null } && ReferenceEquals(revProbeFailSame.Snapshot, revAfterRollback.Snapshot)
                && revProbeFailOther is { Id: null, Snapshot: null, Error: "OpenCode 기록 읽기 대기" },
                "failed probe query preserves same session snapshot and fails closed for a different session");

            // Session switch where body query fails (malformed JSON) and next poll's probe also fails:
            // must never return the previous session's cached snapshot under the new session's id.
            var swDb = Path.Combine(tempDir, "switch-fail.db");
            db = OpenCodeSource.Sqlite.Open(swDb, write: true);
            Check(db != IntPtr.Zero, "switch-fail fixture database opens");
            try
            {
                Check(OpenCodeSource.Sqlite.Execute(db,
                    "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer);"
                    + "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);"
                    + "create table kv (key text primary key, value text);"
                    + "insert into session_v2 values ('ses_sw_a', '세션 A', null, null), ('ses_sw_b', '세션 B', null, null);"),
                    "switch-fail fixture tables");
                Check(OpenCodeSource.Sqlite.Execute(db,
                    string.Join(";", revBase.Select(r => Insert(r, r.At + 10_000, "ses_sw_a")))
                    + ";insert into session_message values ('msg_bad', 'ses_sw_b', 'assistant', 1, 1000, 1000, '{not-json');"),
                    "switch-fail fixture rows");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var swSource = new OpenCodeSource(swDb, revConfig);
            var swA = swSource.ReadById("ses_sw_a", null);
            Check(swA is { Id: "ses_sw_a", Error: null, Snapshot.Turn.Output: 400 },
                "switch-fail: initial session A reads normally");
            var swBBodyFail = swSource.ReadById("ses_sw_b", null);
            Check(swBBodyFail is { Id: null, Snapshot: null, Error: "OpenCode 기록 읽기 대기" },
                "switch-fail: switching to session B fails closed when body query fails");
            db = OpenCodeSource.Sqlite.Open(swDb, write: true);
            try { Check(OpenCodeSource.Sqlite.Execute(db, "drop table session_message;"), "drop session_message after switch failure"); }
            finally { OpenCodeSource.Sqlite.Close(db); }
            var swBProbeFail = swSource.ReadById("ses_sw_b", null);
            Check(swBProbeFail is { Id: null, Snapshot: null, Error: "OpenCode 기록 읽기 대기" },
                "switch-fail: subsequent probe failure on session B never leaks session A snapshot");
        }
        finally
        {
            try { if (Directory.Exists(tempDir)) Directory.Delete(tempDir, recursive: true); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }

        // 5) Synthetic/aliased provider context-window resolution (google-ai-plan, claude-agent kv/[1m]/anthropic,
        //    canonical fallback vs local exclusion) and kv (key, rowid, time_updated) fast path.
        var aliasTempDir = Path.Combine(Path.GetTempPath(), $"TokenOverlay-opencode-aliases-{Guid.NewGuid():N}");
        Directory.CreateDirectory(aliasTempDir);
        try
        {
            var emptyAliasConfig = Path.Combine(aliasTempDir, "empty-config");
            Directory.CreateDirectory(emptyAliasConfig);

            // 5a, 5b, 5e) google-ai-plan + gemini-4-carbon via v7 catalog (with kv.time_updated fast path & invalidation),
            //             opencode.json explicit override, and legacy v4 $.body fallback.
            var googleDb = Path.Combine(aliasTempDir, "google-plan-v7.db");
            var googleConfig = Path.Combine(aliasTempDir, "google-plan-config");
            Directory.CreateDirectory(googleConfig);
            var googleRows = new List<OpenCodeRow>
            {
                Message("user", 0),
                Request(1000, 2000, 3500, 936, 341, input: 2416, read: 419_912, model: "gemini-4-carbon", streamed: 3000, provider: "google-ai-plan"),
                Message("idle", 4000, "succeeded")
            };
            var googleV7Base = GzipBase64("""[{"info":{"id":"google"},"models":[{"id":"gemini-4-carbon","providerID":"google","name":"Gemini 4 Carbon","limit":{"context":1048576,"output":32768}}]}]""");
            db = OpenCodeSource.Sqlite.Open(googleDb, write: true);
            Check(db != IntPtr.Zero, "google-ai-plan v7 fixture database opens");
            try
            {
                Check(OpenCodeSource.Sqlite.Execute(db,
                    "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer);"
                    + "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);"
                    + "create table kv (key text primary key, value text, time_created integer not null, time_updated integer not null);"
                    + "insert into session_v2 values ('ses_gplan', '구글 플랜', null, null);"),
                    "google-ai-plan v7 fixture tables");
                Check(OpenCodeSource.Sqlite.Execute(db, string.Join(";", googleRows.Select(r => Insert(r, r.At, "ses_gplan")))),
                    "google-ai-plan v7 fixture rows");
                Check(OpenCodeSource.Sqlite.Query(db,
                    "insert into kv values ('models-dev:v7:catalog', json_object('updatedAt', 100, 'digest', 'g1', 'base', ?1), 100, 100)",
                    s => OpenCodeSource.Sqlite.Bind(s, 1, googleV7Base), _ => { }),
                    "google-ai-plan v7 catalog row with time_updated");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var googleSource = new OpenCodeSource(googleDb, googleConfig);
            var firstGoogle = googleSource.Read("구글 플랜");
            Check(firstGoogle is { Id: "ses_gplan", Error: null, Snapshot: { ContextWindowTokens: 1_048_576,
                    RingNote: "Gemini 4 Carbon\n891K", ContextFill: double googleFill } }
                && Math.Abs(googleFill - 422_328 / 891_290.0) < 1e-9,
                "google-ai-plan resolves gemini-4-carbon via google in models-dev:v7:catalog (1048576 -> 891K)");

            // Second poll hits the (key, rowid, time_updated) fast path and returns cached snapshot.
            var cachedGoogle = googleSource.Read("구글 플랜");
            Check(cachedGoogle is { Id: "ses_gplan", Error: null } && ReferenceEquals(cachedGoogle.Snapshot, firstGoogle.Snapshot),
                "kv table with time_updated hits fast path on unchanged poll");

            // Updating kv with a new time_updated invalidates the fast path immediately without new messages.
            var googleV7Updated = GzipBase64("""[{"info":{"id":"google"},"models":[{"id":"gemini-4-carbon","providerID":"google","name":"Gemini 4 Carbon","limit":{"context":2000000,"output":32768}}]}]""");
            db = OpenCodeSource.Sqlite.Open(googleDb, write: true);
            try
            {
                Check(OpenCodeSource.Sqlite.Query(db,
                    "update kv set value = json_object('updatedAt', 200, 'digest', 'g2', 'base', ?1), time_updated = 200 where key = 'models-dev:v7:catalog'",
                    s => OpenCodeSource.Sqlite.Bind(s, 1, googleV7Updated), _ => { }),
                    "update v7 catalog with new time_updated");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var refreshedGoogle = googleSource.Read("구글 플랜");
            Check(refreshedGoogle is { Id: "ses_gplan", Error: null, Snapshot: { ContextWindowTokens: 2_000_000,
                    RingNote: "Gemini 4 Carbon\n1.7M", ContextFill: double googleUpdatedFill } }
                && Math.Abs(googleUpdatedFill - 422_328 / 1_700_000.0) < 1e-9,
                "updating kv.time_updated invalidates catalog fast path immediately without new messages");

            // Same-time_updated in-place UPDATE on compact v7 row is still detected immediately (Major 2).
            var googleV7SameTs = GzipBase64("""[{"info":{"id":"google"},"models":[{"id":"gemini-4-carbon","providerID":"google","name":"Gemini 4 Carbon","limit":{"context":1500000,"output":32768}}]}]""");
            db = OpenCodeSource.Sqlite.Open(googleDb, write: true);
            try
            {
                Check(OpenCodeSource.Sqlite.Query(db,
                    "update kv set value = json_object('updatedAt', 201, 'digest', 'g3', 'base', ?1) where key = 'models-dev:v7:catalog'",
                    s => OpenCodeSource.Sqlite.Bind(s, 1, googleV7SameTs), _ => { }),
                    "update v7 catalog with unchanged time_updated");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var sameTsGoogle = googleSource.Read("구글 플랜");
            Check(sameTsGoogle is { Id: "ses_gplan", Error: null, Snapshot: { ContextWindowTokens: 1_500_000,
                    RingNote: "Gemini 4 Carbon\n1.3M" } },
                "same-time_updated in-place UPDATE on compact v7 catalog refreshes immediately");

            // Transient catalog body failure must not freeze a stale 0 limit in the early-return cache (Major 1).
            db = OpenCodeSource.Sqlite.Open(googleDb, write: true);
            try
            {
                Check(OpenCodeSource.Sqlite.Execute(db,
                    "update kv set value = json_object('updatedAt', 202, 'digest', 'g4', 'base', '!!!not-base64!!!'), time_updated = 202 where key = 'models-dev:v7:catalog'"),
                    "corrupt v7 catalog body");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var failedBodyGoogle = googleSource.Read("구글 플랜");
            Check(failedBodyGoogle is { Id: "ses_gplan", Error: null, Snapshot: { ContextWindowTokens: 0,
                    RingNote: null } },
                "corrupt v7 catalog body returns 0 limit without throwing");

            db = OpenCodeSource.Sqlite.Open(googleDb, write: true);
            try
            {
                Check(OpenCodeSource.Sqlite.Query(db,
                    "update kv set value = json_object('updatedAt', 202, 'digest', 'g4', 'base', ?1) where key = 'models-dev:v7:catalog'",
                    s => OpenCodeSource.Sqlite.Bind(s, 1, googleV7Base), _ => { }),
                    "restore valid v7 catalog body with identical stamp");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var recoveredGoogle = googleSource.Read("구글 플랜");
            Check(recoveredGoogle is { Id: "ses_gplan", Error: null, Snapshot: { ContextWindowTokens: 1_048_576,
                    RingNote: "Gemini 4 Carbon\n891K" } },
                "catalog recovers immediately after transient body failure even with identical updatedAt/digest/time_updated");

            // Explicit opencode.json override for google-ai-plan / gemini-4-carbon takes precedence over catalog alias.
            File.WriteAllText(Path.Combine(googleConfig, "opencode.json"),
                """{"provider":{"google-ai-plan":{"models":{"gemini-4-carbon":{"name":"Carbon Custom","limit":{"context":500000}}}}}}""");
            var overriddenGoogle = googleSource.Read("구글 플랜");
            Check(overriddenGoogle is { Id: "ses_gplan", Error: null, Snapshot: { ContextWindowTokens: 500_000,
                    RingNote: "Carbon Custom\n425K", ContextFill: double googleOverrideFill } }
                && Math.Abs(googleOverrideFill - 422_328 / 425_000.0) < 1e-9,
                "opencode.json override for google-ai-plan/gemini-4-carbon takes precedence over catalog alias");

            // Legacy v4 $.body fallback also resolves google-ai-plan -> google in a single query.
            var googleLegacyDb = Path.Combine(aliasTempDir, "google-plan-v4.db");
            db = OpenCodeSource.Sqlite.Open(googleLegacyDb, write: true);
            Check(db != IntPtr.Zero, "google-ai-plan legacy v4 fixture database opens");
            try
            {
                Check(OpenCodeSource.Sqlite.Execute(db,
                    "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer);"
                    + "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);"
                    + "create table kv (key text primary key, value text);"
                    + "insert into session_v2 values ('ses_gplan_v4', '구글 플랜 v4', null, null);"
                    + "insert into kv values ('models-dev:v4:catalog', json_object('updatedAt', 1, 'body',"
                    + " json_object('google', json_object('models', json_object('gemini-4-carbon', json_object('limit', json_object('context', 1048576)))))));"),
                    "google-ai-plan legacy v4 fixture tables");
                Check(OpenCodeSource.Sqlite.Execute(db, string.Join(";", googleRows.Select(r => Insert(r, r.At, "ses_gplan_v4")))),
                    "google-ai-plan legacy v4 fixture rows");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var legacyGoogleRead = new OpenCodeSource(googleLegacyDb, emptyAliasConfig).Read("구글 플랜 v4");
            Check(legacyGoogleRead is { Id: "ses_gplan_v4", Error: null, Snapshot: { ContextWindowTokens: 1_048_576,
                    RingNote: "Gemini 4 Carbon\n891K" } },
                "google-ai-plan resolves gemini-4-carbon via google in legacy v4 $.body catalog");

            // 5c) claude-agent: anthropic catalog fallback when kv absent, plugin kv contextWindow + live refresh,
            //     resolvedModel normalization, and [1m] suffix fallback.
            var multiV7Base = GzipBase64("""
                [
                  {"info":{"id":"anthropic"},"models":[
                    {"id":"claude-opus-5-5","providerID":"anthropic","limit":{"context":200000}},
                    {"id":"claude-sonnet-4-6","providerID":"anthropic","limit":{"context":200000}}
                  ]},
                  {"info":{"id":"openai"},"models":[
                    {"id":"gpt-6.3-astra","providerID":"openai","limit":{"context":1050000}}
                  ]},
                  {"info":{"id":"opencode-go"},"models":[
                    {"id":"deepseek-v4.1-flash","providerID":"opencode-go","limit":{"context":1000000}}
                  ]}
                ]
                """);

            var claudeDb = Path.Combine(aliasTempDir, "claude-agent.db");
            var claudeRows = new List<OpenCodeRow>
            {
                Message("user", 0),
                Request(1000, 2000, 3000, 200, 0, input: 1000, read: 50_000, model: "claude-opus-5-5", streamed: 2800, provider: "claude-agent"),
                Message("idle", 3500, "succeeded")
            };
            var claudeAliasRows = new List<OpenCodeRow>
            {
                Message("user", 0),
                Request(1000, 2000, 3000, 200, 0, input: 1000, read: 50_000, model: "sonnet-alias", streamed: 2800, provider: "claude-agent"),
                Message("idle", 3500, "succeeded")
            };
            db = OpenCodeSource.Sqlite.Open(claudeDb, write: true);
            Check(db != IntPtr.Zero, "claude-agent fixture database opens");
            try
            {
                Check(OpenCodeSource.Sqlite.Execute(db,
                    "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer);"
                    + "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);"
                    + "create table kv (key text primary key, value text);"
                    + "insert into session_v2 values ('ses_ca', '클로드 에이전트', null, null), ('ses_ca_res', '클로드 별칭', null, null);"),
                    "claude-agent fixture tables");
                Check(OpenCodeSource.Sqlite.Execute(db, string.Join(";", claudeRows.Select(r => Insert(r, r.At, "ses_ca")))
                    + ";" + string.Join(";", claudeAliasRows.Select(r => Insert(r, r.At, "ses_ca_res")))),
                    "claude-agent fixture rows");
                Check(OpenCodeSource.Sqlite.Query(db,
                    "insert into kv values ('models-dev:v7:catalog', json_object('updatedAt', 1, 'digest', 'c1', 'base', ?1))",
                    s => OpenCodeSource.Sqlite.Bind(s, 1, multiV7Base), _ => { }),
                    "claude-agent v7 catalog row");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var claudeSource = new OpenCodeSource(claudeDb, emptyAliasConfig);
            var claudeAnthropicFallback = claudeSource.Read("클로드 에이전트");
            Check(claudeAnthropicFallback is { Id: "ses_ca", Error: null, Snapshot: { ContextWindowTokens: 200_000,
                    RingNote: "Opus 5.5\n170K", ContextFill: double caFallbackFill } }
                && Math.Abs(caFallbackFill - 51_000 / 170_000.0) < 1e-9,
                "claude-agent falls back to anthropic catalog when plugin kv row is absent");

            // Insert claude-agent plugin kv row: live-refreshes contextWindow without new messages.
            var pluginJson1M = """{"priceSource":"anthropic","models":[{"id":"claude-opus-5-5","name":"Opus 5.5","contextWindow":1000000,"resolvedModel":"claude-opus-5-5"}]}""";
            db = OpenCodeSource.Sqlite.Open(claudeDb, write: true);
            try
            {
                Check(OpenCodeSource.Sqlite.Query(db,
                    "insert into kv values (?1, ?2)",
                    s => { OpenCodeSource.Sqlite.Bind(s, 1, OpenCodeSource.ClaudeAgentModelsKey); OpenCodeSource.Sqlite.Bind(s, 2, pluginJson1M); },
                    _ => { }),
                    "insert claude-agent plugin kv row");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var claudeFromKv = claudeSource.Read("클로드 에이전트");
            Check(claudeFromKv is { Id: "ses_ca", Error: null, Snapshot: { ContextWindowTokens: 1_000_000,
                    RingNote: "Opus 5.5\n850K" } },
                "claude-agent reads contextWindow from plugin kv row and refreshes live without new messages");

            // Update claude-agent plugin kv row: live-updates contextWindow and supplies resolvedModel aliases.
            var pluginJsonUpdated = """{"priceSource":"anthropic","models":[{"id":"claude-opus-5-5","contextWindow":500000},{"id":"sonnet-alias","resolvedModel":"anthropic.claude-sonnet-4-6[1m]"},{"id":"sonnet-std","resolvedModel":"anthropic.claude-sonnet-4-6"}]}""";
            var claudeStdAliasRows = new List<OpenCodeRow>
            {
                Message("user", 0),
                Request(1000, 2000, 3000, 200, 0, input: 1000, read: 50_000, model: "sonnet-std", streamed: 2800, provider: "claude-agent"),
                Message("idle", 3500, "succeeded")
            };
            db = OpenCodeSource.Sqlite.Open(claudeDb, write: true);
            try
            {
                Check(OpenCodeSource.Sqlite.Query(db,
                    "insert or replace into kv values (?1, ?2)",
                    s => { OpenCodeSource.Sqlite.Bind(s, 1, OpenCodeSource.ClaudeAgentModelsKey); OpenCodeSource.Sqlite.Bind(s, 2, pluginJsonUpdated); },
                    _ => { }),
                    "update claude-agent plugin kv row");
                Check(OpenCodeSource.Sqlite.Execute(db,
                    "insert into session_v2 values ('ses_ca_std', '클로드 표준별칭', null, null);"
                    + string.Join(";", claudeStdAliasRows.Select(r => Insert(r, r.At, "ses_ca_std")))),
                    "claude-agent standard alias session");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var claudeUpdatedKv = claudeSource.Read("클로드 에이전트");
            Check(claudeUpdatedKv is { Id: "ses_ca", Error: null, Snapshot: { ContextWindowTokens: 500_000,
                    RingNote: "Opus 5.5\n425K" } },
                "updating claude-agent plugin kv row refreshes contextWindow live without new messages");

            var claudeResolved1mRead = new OpenCodeSource(claudeDb, emptyAliasConfig).Read("클로드 별칭");
            Check(claudeResolved1mRead is { Id: "ses_ca_res", Error: null, Snapshot: { ContextWindowTokens: 1_000_000,
                    RingNote: "Sonnet Alias\n850K" } },
                "claude-agent resolvedModel with [1m] suffix resolves to 1_000_000 (macOS parity)");

            var claudeResolvedStdRead = new OpenCodeSource(claudeDb, emptyAliasConfig).Read("클로드 표준별칭");
            Check(claudeResolvedStdRead is { Id: "ses_ca_std", Error: null, Snapshot: { ContextWindowTokens: 200_000,
                    RingNote: "Sonnet Std\n170K" } },
                "claude-agent normalizes resolvedModel (anthropic. prefix) for catalog lookup");

            // [1m] suffix fallback when plugin kv row is absent.
            var claude1mDb = Path.Combine(aliasTempDir, "claude-1m.db");
            var claude1mRows = new List<OpenCodeRow>
            {
                Message("user", 0),
                Request(1000, 2000, 3000, 200, 0, input: 1000, read: 50_000, model: "claude-opus-5-5[1m]", streamed: 2800, provider: "claude-agent"),
                Message("idle", 3500, "succeeded")
            };
            db = OpenCodeSource.Sqlite.Open(claude1mDb, write: true);
            Check(db != IntPtr.Zero, "claude-agent [1m] fixture database opens");
            try
            {
                Check(OpenCodeSource.Sqlite.Execute(db,
                    "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer);"
                    + "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);"
                    + "create table kv (key text primary key, value text);"
                    + "insert into session_v2 values ('ses_ca1m', '클로드 1M', null, null);"),
                    "claude-agent [1m] fixture tables");
                Check(OpenCodeSource.Sqlite.Execute(db, string.Join(";", claude1mRows.Select(r => Insert(r, r.At, "ses_ca1m")))),
                    "claude-agent [1m] fixture rows");
                Check(OpenCodeSource.Sqlite.Query(db,
                    "insert into kv values ('models-dev:v7:catalog', json_object('updatedAt', 1, 'digest', 'c1', 'base', ?1))",
                    s => OpenCodeSource.Sqlite.Bind(s, 1, multiV7Base), _ => { }),
                    "claude-agent [1m] v7 catalog row");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var claude1mRead = new OpenCodeSource(claude1mDb, emptyAliasConfig).Read("클로드 1M");
            Check(claude1mRead is { Id: "ses_ca1m", Error: null, Snapshot: { ContextWindowTokens: 1_000_000,
                    RingNote: "Opus 5.5\n850K" } },
                "claude-agent falls back to 1_000_000 for [1m] model suffix when plugin kv row is absent");

            // 5d) Future unknown non-local provider falls back to canonical provider (openai), while local provider (ollama) does not.
            var fallbackDb = Path.Combine(aliasTempDir, "canonical-vs-local.db");
            var planRows = new List<OpenCodeRow>
            {
                Message("user", 0),
                Request(1000, 2000, 3000, 200, 0, input: 1000, read: 50_000, model: "gpt-6.3-astra", streamed: 2800, provider: "openai-ai-plan"),
                Message("idle", 3500, "succeeded")
            };
            var localRows = new List<OpenCodeRow>
            {
                Message("user", 0),
                Request(1000, 2000, 3000, 200, 0, input: 1000, read: 50_000, model: "deepseek-v4.1-flash", streamed: 2800, provider: "ollama"),
                Message("idle", 3500, "succeeded")
            };
            var customLocalRows = new List<OpenCodeRow>
            {
                Message("user", 0),
                Request(1000, 2000, 3000, 200, 0, input: 1000, read: 50_000, model: "deepseek-v4.1-flash", streamed: 2800, provider: "ollama-local"),
                Message("idle", 3500, "succeeded")
            };
            db = OpenCodeSource.Sqlite.Open(fallbackDb, write: true);
            Check(db != IntPtr.Zero, "canonical-vs-local fixture database opens");
            try
            {
                Check(OpenCodeSource.Sqlite.Execute(db,
                    "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer);"
                    + "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);"
                    + "create table kv (key text primary key, value text);"
                    + "insert into session_v2 values ('ses_plan', '오픈AI 플랜', null, null), ('ses_local', '로컬 올라마', null, null), ('ses_custom_local', '커스텀 로컬', null, null);"),
                    "canonical-vs-local fixture tables");
                Check(OpenCodeSource.Sqlite.Execute(db, string.Join(";", planRows.Select(r => Insert(r, r.At, "ses_plan")))
                    + ";" + string.Join(";", localRows.Select(r => Insert(r, r.At, "ses_local")))
                    + ";" + string.Join(";", customLocalRows.Select(r => Insert(r, r.At, "ses_custom_local")))),
                    "canonical-vs-local fixture rows");
                Check(OpenCodeSource.Sqlite.Query(db,
                    "insert into kv values ('models-dev:v7:catalog', json_object('updatedAt', 1, 'digest', 'c2', 'base', ?1))",
                    s => OpenCodeSource.Sqlite.Bind(s, 1, multiV7Base), _ => { }),
                    "canonical-vs-local v7 catalog row");
            }
            finally { OpenCodeSource.Sqlite.Close(db); }

            var fbSource = new OpenCodeSource(fallbackDb, emptyAliasConfig);
            var planRead = fbSource.Read("오픈AI 플랜");
            // 1,050,000 * 0.85 = 892,500 -> banker's rounding (Math.Round) -> 892K.
            Check(planRead is { Id: "ses_plan", Error: null, Snapshot: { ContextWindowTokens: 1_050_000,
                    RingNote: "6.3 Astra\n892K" } },
                "unknown non-local provider (openai-ai-plan) falls back to canonical openai catalog entry");

            var localRead = fbSource.Read("로컬 올라마");
            Check(localRead is { Id: "ses_local", Error: null, Snapshot: { ContextWindowTokens: 0,
                    RingNote: null, ContextFill: null } },
                "local provider (ollama) does not fall back to cloud catalog entries");

            var customLocalRead = fbSource.Read("커스텀 로컬");
            Check(customLocalRead is { Id: "ses_custom_local", Error: null, Snapshot: { ContextWindowTokens: 0,
                    RingNote: null, ContextFill: null } },
                "custom local provider (ollama-local) does not fall back to cloud catalog entries");
        }
        finally
        {
            try { if (Directory.Exists(aliasTempDir)) Directory.Delete(aliasTempDir, recursive: true); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }

        return new { passed = true, checks = checks.Select(name => new { name, passed = true }).ToArray() };
    }

    // One fixture row: the numbers where OpenCode keeps them in a message's data, plus a text field never read.
    private static string Insert(OpenCodeRow r, long updated, string sessionId = "ses_main")
    {
        var data = r.Type switch
        {
            "assistant" => "json_object('time', json_object('created', " + r.Created
                + (r.FirstToken is null ? "" : ", 'firstToken', " + r.FirstToken) + (r.Streamed is null ? "" : ", 'streamed', " + r.Streamed)
                + (r.Completed is null ? "" : ", 'completed', " + r.Completed)
                + "), 'model', json_object('id', '" + r.Model + "', 'providerID', '" + r.Provider + "'), 'content', json_array(json_object('type', 'text', 'text', '본문')),"
                + " 'tokens', json_object('input', " + r.Input + ", 'output', " + r.Output + ", 'reasoning', " + r.Reasoning
                + ", 'cache', json_object('read', " + r.CacheRead + ", 'write', " + r.CacheWrite + ")))",
            "idle" => "json_object('time', json_object('created', " + r.At + "), 'outcome', '" + r.Outcome + "')",
            _ => "json_object('time', json_object('created', " + r.At + "), 'text', '본문')"
        };
        return $"insert into session_message values ('msg_{r.Seq}', '{sessionId}', '{r.Type}', {r.Seq}, {r.At}, {updated}, {data})";
    }
}
