// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

using System.Text.Json;

namespace TokenOverlay;

// Paseo capsule: agent records read as Paseo writes them (made-up ids and titles), the agent in front, its sub-agents'
// block, the Claude log's spend read on from where it stopped, the window's app and the placement setting.
internal static class PaseoChecks
{
    public static object Run(string directory)
    {
        Directory.CreateDirectory(directory);
        var checks = new List<string>();
        void Check(bool passed, string name) { if (!passed) throw new InvalidOperationException(name); checks.Add(name); }

        string Record(string id, string provider, string model, string at, string title, string? parent = null, string status = "idle",
            string? plugin = null, bool made = false) => JsonSerializer.Serialize(new Dictionary<string, object?>
        {
            ["id"] = id, ["provider"] = provider, ["title"] = title, ["lastStatus"] = status, ["lastActivityAt"] = at,
            ["updatedAt"] = at, ["config"] = new { model = "config-" + model, systemPrompt = "(not read)" },
            ["runtimeInfo"] = new { provider, model, sessionId = plugin is null ? "native-" + id : "longer-" + id },
            ["labels"] = new Dictionary<string, string?>
            {
                ["paseo.parent-agent-id"] = parent, ["paseo.parent-server-id"] = made || parent is not null ? "srv_test" : null
            }.Where(l => l.Value is not null).ToDictionary(),
            ["persistence"] = plugin is null
                ? new { provider, sessionId = (object)("native-" + id), metadata = (object)new { threadId = "native-" + id } }
                : new { provider, sessionId = (object)("longer-" + id), metadata = (object)new { pluginProviderPersistence = new { version = 1, data = new { sessionId = plugin } } } }
        });

        var top = PaseoAgents.Parse(Record("top", "antigravity", "gemini-4-neon", "2026-12-03T11:31:37.591Z", "총괄 검증", plugin: "conv-1"));
        var child = PaseoAgents.Parse(Record("c1", "codex", "gpt-6.2-sol", "2026-12-03T11:30:43.097Z", "하위 하나", parent: "top", status: "running"));
        Check(top is { Provider: "antigravity", Model: "gemini-4-neon", NativeId: "conv-1", ParentId: null, Status: "idle", Running: false }
            && top.Activity == DateTimeOffset.Parse("2026-12-03T11:31:37.591Z"),
            "record: an Antigravity agent's session is its plugin's conversation id; the model is the running one");
        Check(child is { NativeId: "native-c1", ParentId: "top", Running: true, Title: "하위 하나" },
            "record: a Codex agent's session is Paseo's session id; the parent comes from its label");
        Check(PaseoAgents.Parse("{\"provider\":\"codex\"}") is null && PaseoAgents.Parse("not json") is null,
            "record: a file without an id, or not JSON, is no agent");
        Check(PaseoAgents.Parse(Record("l", "codex", "gpt-6.2-sol", "2026-12-03T11:30:00Z", "", made: true)) is { ParentId: null, AgentMade: true, Detached: true }
            && child is { AgentMade: true, Detached: false } && top is { AgentMade: false, Detached: false },
            "record: an agent another agent made and Paseo detached keeps the server label alone");

        PaseoAgent Agent(string id, string provider, string? model, int minute, string title = "", string? parent = null) =>
            new(id, provider, model, "n-" + id, parent, "idle", new DateTimeOffset(2026, 12, 3, 11, minute, 0, TimeSpan.Zero), title);
        var agents = new List<PaseoAgent>
        {
            Agent("a", "antigravity", "gemini-4-neon", 10, "총괄 검증"),
            Agent("b", "codex", "gpt-6.2-sol", 20, "", "a"),
            Agent("c", "claude", "claude-opus-5-5", 25, "", "b"),
            Agent("d", "opencode", "opencode-go/deepseek-v4.1-flash", 5, "", "a"),
            Agent("e", "codex", "gpt-6.1-sol", 30, "따로 시작")
        };
        Check(PaseoAgents.Front(agents, "총괄 검증") is ({ Id: "a" }, true) && PaseoAgents.Front(agents, "총괄 검증 - Paseo") is ({ Id: "a" }, true),
            "front: the agent whose title the window shows, alone or before \" - …\"");
        Check(PaseoAgents.Front(agents, "설정") is ({ Id: "e" }, false) && PaseoAgents.Front(agents, null) is ({ Id: "e" }, false)
            && PaseoAgents.Front([], "x") is (null, false),
            "front: a window naming no agent shows the one that moved last (user's pick)");
        Check(PaseoAgents.Front([.. agents, Agent("late-child", "codex", "gpt-6.2-sol", 50, "", "a")], "설정") is ({ Id: "e" }, false)
            && PaseoAgents.Front([Agent("only-child", "codex", null, 1, "", "gone")], null) is ({ Id: "only-child" }, false),
            "front: of those, a top agent over a sub-agent that moved later; a sub-agent when there is no other");
        Check(PaseoAgents.Front([.. agents, Agent("a2", "codex", "gpt-6.2-sol", 40, "총괄 검증")], "총괄 검증") is ({ Id: "a2" }, true),
            "front: of agents sharing the title, the newest");
        Check(PaseoAgents.Descendants(agents, "a").Select(x => x.Id).Order().SequenceEqual(["b", "c", "d"])
            && PaseoAgents.Descendants(agents, "e").Count == 0,
            "sub-agents: those it started and theirs, not another top agent");
        Check(PaseoAgents.ModelName(agents[1]) == "GPT 6.2 Sol" && PaseoAgents.ModelName(agents[2]) == "Opus 5.5"
            && PaseoAgents.ModelName(agents[0]) == "Gemini 4 Neon" && PaseoAgents.ModelName(agents[3]) == "Deepseek V4.1 Flash"
            && PaseoAgents.ModelName(Agent("x", "copilot", null, 0)) == "copilot",
            "model names as the capsules shorten them; the provider when no model is known");

        var block = PaseoAgents.Children([(agents[1], 3_000_000), (agents[1] with { Id = "b2" }, 1_000_000), (agents[2], 410_000), (agents[3], null)]);
        Check(block is { Line: "하위 에이전트 4개 441만 토큰", Models: "GPT 6.2 Sol\nOpus 5.5\nDeepseek V4.1 Flash",
                First: "×2 400만 토큰", Second: "×1 41만 토큰", Third: "×1 — 토큰" },
            "block: count and spend, then per model its agents and tokens, most first; an unread one as —");
        Check(AutoCapsule.SplitSubLine(block!.Line) == ("하위 에이전트 4개", "441만", "토큰") && AutoCapsule.SplitSubLine(block.First!) == ("×2", "400만", "토큰"),
            "block lines split as the worker's: label at the left, the count bold, 토큰 after it");
        var many = PaseoAgents.Children([(agents[1], 5), (agents[2], 4), (agents[3], 3), (agents[0], 2), (agents[4], 1)]);
        Check(many is { Models: "GPT 6.2 Sol\nOpus 5.5\n그 외 3종", Third: "×3 6 토큰" }, "block: past three models the rest as one row");
        Check(PaseoAgents.Children([]) is null && PaseoAgents.Children([(agents[3], null)]) is { Line: "하위 에이전트 1개 — 토큰" },
            "block: none without sub-agents; — when no spend could be read");

        // A master's family: its sub-agents, the leads it created and Paseo detached, and their workers; not a lead whose
        // maker is unknown or another agent.
        var leads = new List<PaseoAgent>(agents)
        {
            Agent("L1", "antigravity", "gemini-4-neon", 12) with { AgentMade = true },
            Agent("L1w", "codex", "gpt-6.2-sol", 13, "", "L1"),
            Agent("L2", "antigravity", "gemini-4-neon", 12) with { AgentMade = true },
            Agent("L3", "antigravity", "gemini-4-neon", 12) with { AgentMade = true }
        };
        string? Maker(PaseoAgent a) => a.Id switch { "L1" => "a", "L2" => "e", _ => null };
        Check(PaseoAgents.Family(leads, "a", Maker).Select(x => x.Id).Order(StringComparer.Ordinal).SequenceEqual(["L1", "L1w", "b", "c", "d"])
            && PaseoAgents.Family(leads, "e", Maker).Select(x => x.Id).SequenceEqual(["L2"])
            && PaseoAgents.Descendants(leads, "a").Count == 3,
            "family: sub-agents and theirs, the detached leads a master created and theirs; the sub-agent block unchanged");
        string CreateRow(string name, string madeId, string inputNote) => JsonSerializer.Serialize(new
        {
            item = new
            {
                type = "tool_call", name, status = "completed",
                detail = new { type = "unknown", input = new { title = "(not read)", initialPrompt = inputNote }, output = $"availableModes_count: 3\n{{\n  \"agentId\": \"{madeId}\",\n  \"status\": \"idle\"\n}}" }
            }
        });
        Check(PaseoSource.CreatedIn(CreateRow("paseo.create_agent", "L1", ""), "L1") && !PaseoSource.CreatedIn(CreateRow("paseo.create_agent", "L9", "report to L1"), "L1")
            && !PaseoSource.CreatedIn(CreateRow("paseo.get_agent_activity", "L1", ""), "L1") && !PaseoSource.CreatedIn("{", "L1"),
            "creator: a create_agent call whose answer names the agent; not one that only mentions it, nor another tool");
        string ObjectRow(string name, object output) => JsonSerializer.Serialize(new
        {
            item = new { type = "tool_call", name, status = "completed", detail = new { type = "unknown", output } }
        });
        Check(PaseoSource.CreatedIn(CreateRow("paseo_create_agent", "L1", ""), "L1")
            && PaseoSource.CreatedIn(CreateRow("mcp__paseo__create_agent", "L1", ""), "L1")
            && PaseoSource.CreatedIn(ObjectRow("mcp__paseo__create_agent", new { structuredContent = new { agentId = "L1" } }), "L1")
            && !PaseoSource.CreatedIn(ObjectRow("mcp__paseo__create_agent", new { structuredContent = new { agentId = "L2" } }), "L1")
            && PaseoSource.CreatedIn(ObjectRow("paseo_create_agent", new { agentId = "L1" }), "L1")
            && PaseoSource.CreatedIn(ObjectRow("paseo.create_agent", new { content = new object[] { new { type = "text", text = "created L1" } } }), "L1")
            && PaseoSource.CreatedIn(ObjectRow("paseo.create_agent", new { content = new object[] { new { type = "text", text = "{\"agentId\": \"L1\"}" } } }), "L1")
            && !PaseoSource.CreatedIn(ObjectRow("paseo.create_agent", new { content = new object[] { new { type = "text", text = "{\"agentId\": \"L2\", \"note\": \"L1\"}" } } }), "L1")
            && !PaseoSource.CreatedIn(ObjectRow("paseo.create_agent", new { content = new object[] { new { type = "text", text = "{\"agentId\": \"L10\"}" } } }), "L1")
            && !PaseoSource.CreatedIn(ObjectRow("paseo.create_agent", new { content = new object[] { new { type = "text", text = "created L10" } } }), "L1")
            && !PaseoSource.CreatedIn(ObjectRow("paseo.create_agent", new { content = new object[] { new { type = "text", text = "agentId: L10" } } }), "L1")
            && !PaseoSource.CreatedIn(ObjectRow("paseo.create_agent", new { content = new object[] { new { type = "text", text = "created L1-sub" } } }), "L1")
            && !PaseoSource.CreatedIn(ObjectRow("paseo.create_agent", new { content = new object[] { new { type = "text", text = "created L1_2" } } }), "L1")
            && PaseoSource.CreatedIn(ObjectRow("paseo.create_agent", new { content = new object[] { new { type = "text", text = "created L10 and (L1)." } } }), "L1")
            && !PaseoSource.CreatedIn(ObjectRow("paseo.create_agent", 123), "L1")
            && !PaseoSource.CreatedIn("{\"item\":{\"name\":123,\"detail\":{\"output\":\"L1\"}}}", "L1")
            && !PaseoSource.CreatedIn(CreateRow("paseo.create_agent", "L1", ""), ""),
            "creator: accepts paseo_create_agent/mcp__paseo__create_agent and structured/content object outputs safely");

        // The capsule: Paseo's app and mark, its own rate lines, and the block where the worker's rows go, kept whole by
        // the settings that drop a worker's cache and provider lines.
        var snapshot = new TokenSnapshot("x", "x", 0, 0, 0, 0, 0, 0, 0, default)
        {
            App = HostApp.Paseo,
            Turn = new TurnStatistics("t", 4_700_800, 19_200, 0, 290, "완료", false, null) { ModelSeconds = 251.2, ModelRequests = 30, PureSeconds = 205.6 },
            Children = block
        };
        var shown = TurnPresentation.ChooseLines(TurnPresentation.Create(snapshot), cache: false, provider: false);
        Check(shown is { App: HostApp.Paseo, ChildRows: true, WorkerLine: "하위 에이전트 4개 441만 토큰" } && shown.SubLine2 is not null
            && AutoCapsule.WorkerRows(shown) is [("GPT 6.2 Sol", "×2 400만 토큰"), ("Opus 5.5", "×1 41만 토큰"), ("Deepseek V4.1 Flash", "×1 — 토큰")],
            "capsule: the block under a divider, a row per model, not cut by the worker line settings");
        Check(TurnPresentation.Create(snapshot with { Turn = null }).WorkerLine is null && TurnPresentation.Create(snapshot with { Children = null }).WorkerLine is null,
            "capsule: no block while waiting or without sub-agents");

        // The route names the snapshot's own session (the provider's id, not the Paseo agent's), so the capsule shows its
        // numbers; an agent id there left every Paseo capsule on "채팅 … 집계 대기…" (2026-12-05).
        var read = snapshot with { ThreadId = "conv-1" };
        var routed = PaseoAgents.Route(read, 7, null);
        Check(routed is { ThreadId: "conv-1", IsConnected: true, ActiveWindowCount: 1, Version: 7 } && OverlayContext.ShownFor(routed, read) == read
            && OverlayContext.ShownFor(routed with { ThreadId = "top" }, read) is null
            && PaseoAgents.Route(null, 7, "Paseo 에이전트 없음") is { ThreadId: null, IsConnected: false, LastError: "Paseo 에이전트 없음" },
            "route: names the snapshot's session, so the capsule shows it; an agent id would leave it waiting");

        // Auto compaction (PaseoCompactor, 2026-12-05): Antigravity's rule, sent as Paseo's queued /compact.
        var quietAt = new DateTimeOffset(2026, 12, 3, 11, 10, 0, TimeSpan.Zero);
        bool Due(PaseoAgent agent, IReadOnlyList<PaseoAgent> all, double minutes, long? context = 400_000, bool compacted = false) =>
            PaseoCompactor.Due(agent, all, context, compacted, quietAt.AddMinutes(minutes));
        var lone = Agent("p", "antigravity", "gemini-4-neon", 10);
        Check(Due(lone, [lone], 10) && Due(lone, [lone], 19.9) && !Due(lone, [lone], 9.9) && !Due(lone, [lone], 20),
            "compaction: due after 10 and before 20 quiet minutes");
        Check(!Due(lone, [lone], 12, 299_999) && !Due(lone, [lone], 12, null) && !Due(lone, [lone], 12, compacted: true),
            "compaction: not below 300k, not when the context is unread, not right after a compaction");
        Check(!Due(lone with { Status = "running" }, [lone], 12) && !Due(lone with { Status = "closed" }, [lone], 12)
            && !Due(lone with { NativeId = null }, [lone], 12),
            "compaction: only an idle agent with a session");
        var busyChild = Agent("q", "codex", null, 11, "", "p") with { Status = "running" };
        Check(!Due(lone, [lone, busyChild], 12) && Due(lone, [lone, busyChild with { Status = "idle" }], 12),
            "compaction: not while an agent it started is still running");
        Check(Due(Agent("r", "codex", null, 10), [], 12) && Due(Agent("s", "opencode", null, 10), [], 12)
            && !Due(Agent("t", "claude", null, 10), [], 12) && !Due(Agent("u", "copilot", null, 10), [], 12),
            "compaction: Codex, Antigravity and OpenCode agents; Claude (the mod's) and others left alone");
        Check(PaseoCompactor.Arguments("agent-1") is ["send", "agent-1", "--behavior", "queue", "--no-wait", "--json", "--prompt", "/compact"],
            "compaction: sent through Paseo's CLI as a queued /compact, never cutting a turn short");
        var pCliRoot = Path.Combine(Path.GetTempPath(), "TokenOverlay-paseo-cli-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(pCliRoot);
        try
        {
            var pPf = Path.Combine(pCliRoot, "pf");
            var pLocalApp = Path.Combine(pCliRoot, "localapp");
            var pProfile = Path.Combine(pCliRoot, "home");
            var pAppData = Path.Combine(pCliRoot, "appdata");
            var pPathDir = Path.Combine(pCliRoot, "pathbin");
            Directory.CreateDirectory(Path.Combine(pPf, "Paseo", "resources", "bin"));
            Directory.CreateDirectory(Path.Combine(pLocalApp, "Programs", "Paseo", "resources", "bin"));
            Directory.CreateDirectory(Path.Combine(pProfile, ".local", "bin"));
            Directory.CreateDirectory(Path.Combine(pAppData, "npm"));
            Directory.CreateDirectory(pPathDir);
            var pPathBin = Path.Combine(pPathDir, "paseo.bat");
            var pNpmBin = Path.Combine(pAppData, "npm", "paseo.cmd");
            var pLocalBin = Path.Combine(pProfile, ".local", "bin", "paseo.exe");
            var pLocalProgBin = Path.Combine(pLocalApp, "Programs", "Paseo", "resources", "bin", "paseo.cmd");
            var pPfBin = Path.Combine(pPf, "Paseo", "resources", "bin", "paseo.cmd");
            Check(PaseoCompactor.FindCli(pPathDir, pPf, pLocalApp, pProfile, pAppData, includeRunning: false) is null,
                "compaction CLI: returns null when none installed");
            File.WriteAllText(pPathBin, "");
            Check(PaseoCompactor.FindCli(pPathDir, pPf, pLocalApp, pProfile, pAppData, includeRunning: false) == pPathBin,
                "compaction CLI: finds paseo.bat on PATH");
            File.WriteAllText(pNpmBin, "");
            Check(PaseoCompactor.FindCli(pPathDir, pPf, pLocalApp, pProfile, pAppData, includeRunning: false) == pNpmBin,
                "compaction CLI: prefers AppData npm over PATH");
            File.WriteAllText(pLocalBin, "");
            Check(PaseoCompactor.FindCli(pPathDir, pPf, pLocalApp, pProfile, pAppData, includeRunning: false) == pLocalBin,
                "compaction CLI: prefers .local/bin over npm");
            File.WriteAllText(pLocalProgBin, "");
            Check(PaseoCompactor.FindCli(pPathDir, pPf, pLocalApp, pProfile, pAppData, includeRunning: false) == pLocalProgBin,
                "compaction CLI: prefers LocalAppData Programs over .local/bin");
            File.WriteAllText(pPfBin, "");
            Check(PaseoCompactor.FindCli(pPathDir, pPf, pLocalApp, pProfile, pAppData, includeRunning: false) == pPfBin,
                "compaction CLI: prefers ProgramFiles over LocalAppData Programs");
        }
        finally
        {
            try { if (Directory.Exists(pCliRoot)) Directory.Delete(pCliRoot, true); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }

        // The Claude log's spend: each message once (its last line), new lines read on, a half line kept for the next read.
        var log = Path.Combine(directory, "claude-spend.jsonl");
        string Usage(string id, int input, int output, int read = 0, int write = 0) =>
            $"{{\"type\":\"assistant\",\"message\":{{\"id\":\"{id}\",\"content\":[{{\"type\":\"text\",\"text\":\"(not read)\"}}],"
            + $"\"usage\":{{\"input_tokens\":{input},\"output_tokens\":{output},\"cache_read_input_tokens\":{read},\"cache_creation_input_tokens\":{write}}}}}}}";
        File.WriteAllText(log, Usage("m1", 10, 5, 100, 20) + "\n" + Usage("m1", 10, 50, 100, 20) + "\n{\"type\":\"user\"}\n" + Usage("m2", 1, 2)[..30]);
        var spent = new ClaudeSpent(log);
        Check(spent.Read() == 180, "Claude spend: a message's last line counts once; a half-written line waits");
        File.AppendAllText(log, Usage("m2", 1, 2)[30..] + "\n" + Usage("m3", 1, 1) + "\n");
        Check(spent.Read() == 185, "Claude spend: read on from where it stopped");
        File.WriteAllText(log, Usage("m9", 7, 0) + "\n");
        Check(spent.Read() == 7, "Claude spend: a shorter file is read again from its start");

        // The source over a made-up ~/.paseo: records found in their folders, the block's tokens through the given reader,
        // and a new version when another agent comes to front.
        var home = Path.Combine(directory, "paseo-home");
        if (Directory.Exists(home)) Directory.Delete(home, true);
        var folder = Path.Combine(home, "agents", "C-work-project");
        Directory.CreateDirectory(folder);
        File.WriteAllText(Path.Combine(folder, "top.json"), Record("top", "antigravity", "gemini-4-neon", "2026-12-03T11:31:00Z", "총괄 검증", plugin: "conv-1"));
        File.WriteAllText(Path.Combine(folder, "k1.json"), Record("k1", "opencode", "opencode-go/deepseek-v4.1-flash", "2026-12-03T11:20:00Z", "", parent: "top"));
        File.WriteAllText(Path.Combine(folder, "k2.json"), Record("k2", "opencode", "opencode-go/deepseek-v4.1-flash", "2026-12-03T11:21:00Z", "", parent: "top"));
        File.WriteAllText(Path.Combine(folder, "broken.json"), "{");
        var source = new PaseoSource(home, Path.Combine(directory, "no-codex", "sessions"), Path.Combine(directory, "no-agy"));
        var asked = new List<string>();
        long? Spend(PaseoAgent a) { asked.Add(a.Id); return a.Id == "k1" ? 2_000_000 : 500_000; }
        var first = source.Poll("총괄 검증", Spend);
        Check(source.Agents().Count == 3 && first is { Front.Id: "top", Matched: true, Children: { Line: "하위 에이전트 2개 250만 토큰", Models: "Deepseek V4.1 Flash", First: "×2 250만 토큰" } },
            "source: the front agent from its folder's records and its sub-agents' spend; a broken record is skipped");
        var again = source.Poll("총괄 검증", Spend);
        Check(asked.Count == 2 && again.SessionVersion == first.SessionVersion, "source: an unchanged finished agent is not counted again");
        var other = source.Poll("설정", Spend);
        Check(other is { Front.Id: "top", Matched: false } && other.SessionVersion == first.SessionVersion,
            "source: no titled agent keeps the one that moved last");
        File.WriteAllText(Path.Combine(folder, "late.json"), Record("late", "claude", "claude-opus-5-5", "2026-12-03T11:40:00Z", "다른 작업"));
        var moved = source.Poll("설정", Spend);
        Check(moved is { Front.Id: "late", Children: null } && moved.SessionVersion != first.SessionVersion && moved.RouteVersion != first.RouteVersion,
            "source: another agent in front is another session");

        // A lead the master created and Paseo detached, found in a made-up paseo.db: the master's capsule gets the total
        // block (itself, its sub-agents, the lead and the lead's worker); the lead's own capsule does not.
        File.WriteAllText(Path.Combine(folder, "lead.json"), Record("lead", "opencode", "opencode-go/deepseek-v4.1-flash", "2026-12-03T11:25:00Z", "맥 총괄", made: true));
        File.WriteAllText(Path.Combine(folder, "lw.json"), Record("lw", "opencode", "opencode-go/deepseek-v4.1-flash", "2026-12-03T11:26:00Z", "", parent: "lead"));
        var noDatabase = source.Poll("총괄 검증", Spend);
        Check(noDatabase.Children is { Line: "하위 에이전트 2개 250만 토큰", Total: null } && source.Creator(source.Agents().First(a => a.Id == "lead")) is null,
            "total: none while the lead's maker is unknown (no paseo.db yet)");
        var database = OpenCodeSource.Sqlite.Open(Path.Combine(home, "paseo.db"), write: true);
        try
        {
            Check(OpenCodeSource.Sqlite.Execute(database, "create table timeline_scopes (id text primary key, agent_id text)")
                && OpenCodeSource.Sqlite.Execute(database, "create table timeline_rows (scope_id text, seq_start integer, span_start integer, item_type text, row text)")
                && OpenCodeSource.Sqlite.Execute(database, "insert into timeline_scopes values ('s-top', 'top'), ('s-k1', 'k1'), ('s-k2', 'k2')"),
                "total: made-up paseo.db");
            void Row(string scope, int at, string row) => OpenCodeSource.Sqlite.Query(database,
                "insert into timeline_rows values (?1, ?2, ?2, 'tool_call', ?3)",
                s => { OpenCodeSource.Sqlite.Bind(s, 1, scope); OpenCodeSource.Sqlite.Bind(s, 2, at); OpenCodeSource.Sqlite.Bind(s, 3, row); }, _ => { });
            Row("s-k2", 1, CreateRow("paseo.create_agent", "other", "lead에 보고"));
            Row("s-k1", 2, CreateRow("paseo.get_agent_activity", "lead", ""));
            Row("s-top", 3, CreateRow("paseo.create_agent", "lead", ""));
        }
        finally { OpenCodeSource.Sqlite.Close(database); }
        var unknownYet = source.Poll("총괄 검증", Spend);
        Check(unknownYet.Children?.Total is null, "total: a maker not found is looked for again only after a minute");
        var withLead = new PaseoSource(home, Path.Combine(directory, "no-codex", "sessions"), Path.Combine(directory, "no-agy")).Poll("총괄 검증", Spend);
        Check(withLead.Children is { Line: "하위 에이전트 2개 250만 토큰", Total: { Line: "총합 에이전트 5개 350만 토큰", Models: "Deepseek V4.1 Flash\nGemini 4 Neon", First: "×4 350만 토큰", Second: "×1 — 토큰" } },
            "total: the master, its sub-agents, the lead it created and the lead's worker; its own unread spend as —");
        var leadSource = new PaseoSource(home, Path.Combine(directory, "no-codex", "sessions"), Path.Combine(directory, "no-agy"));
        Check(leadSource.Poll("맥 총괄", Spend) is { Front.Id: "lead", Children: { Line: "하위 에이전트 1개 50만 토큰", Total: null } }
            && leadSource.Creator(leadSource.Agents().First(a => a.Id == "lead")) == "top",
            "total: not on the lead itself, whose maker is the master");
        var totalShown = TurnPresentation.Create(snapshot with { Children = withLead.Children });
        var withoutTotal = TurnPresentation.Create(snapshot with { Children = withLead.Children! with { Total = null } });
        var big = AutoCapsule.Measure(totalShown, 144, 100);
        var small = AutoCapsule.Measure(withoutTotal, 144, 100);
        Check(totalShown is { TotalLine: "총합 에이전트 5개 350만 토큰", TotalModels: "Deepseek V4.1 Flash\nGemini 4 Neon", TotalRates: "×4 350만 토큰\n×1 — 토큰" }
            && AutoCapsule.TotalRows(totalShown) is [("Deepseek V4.1 Flash", "×4 350만 토큰"), ("Gemini 4 Neon", "×1 — 토큰")]
            && withoutTotal.TotalLine is null && small.TotalGap == 0 && big.TotalGap > 0
            && big.Size.Height - small.Size.Height == big.TotalGap + 3 * big.SubHeight + 2 * big.LineGap,
            "total: drawn at the bottom under its own divider, a row per model, the capsule taller by just that");

        // Long worker/sub-agent model names wrap onto two lines instead of stretching the capsule horizontally.
        int CharWidth(string s) => s.Length;
        Check(AutoCapsule.SplitTwoLines("Deepseek V4.1 Flash 1017 Uncensored", CharWidth) is ["Deepseek V4.1 Flash", "1017 Uncensored"]
            && AutoCapsule.SplitTwoLines("aa bb cc", CharWidth) is ["aa bb", "cc"]
            && AutoCapsule.SplitTwoLines("deepseek-v4.1-flash-1214-uncensored", CharWidth) is ["deepseek-v4.1-flash-", "1214-uncensored"]
            && AutoCapsule.SplitTwoLines("provider/model_name", CharWidth) is ["provider/", "model_name"]
            && AutoCapsule.SplitTwoLines("deep_seek_v4", CharWidth) is ["deep_", "seek_v4"]
            && AutoCapsule.SplitTwoLines("DeepseekV41Flash1017Uncensored", CharWidth) is ["DeepseekV41Flas", "h1017Uncensored"]
            && AutoCapsule.SplitTwoLines("abcde", CharWidth) is ["abc", "de"]
            && AutoCapsule.SplitTwoLines("", CharWidth) is null
            && AutoCapsule.SplitTwoLines("   ", CharWidth) is null
            && AutoCapsule.SplitTwoLines("a", CharWidth) is null
            && AutoCapsule.SplitTwoLines(" x ", CharWidth) is null
            && AutoCapsule.SplitTwoLines("😀", CharWidth) is null
            && AutoCapsule.SplitTwoLines("ab", _ => 10) is null,
            "wrap: SplitTwoLines prefers balanced space, then separator, then grapheme splits (wider left on ties); null when unsplittable");

        var emojiMid = new string('A', 16) + "😀" + new string('B', 16);
        var emojiSplit = AutoCapsule.SplitTwoLines(emojiMid, CharWidth);
        Check(emojiSplit is [var eLeft, var eRight]
            && eLeft == new string('A', 16) + "😀" && eRight == new string('B', 16)
            && !char.IsHighSurrogate(eLeft[^1]) && !char.IsLowSurrogate(eRight[0]),
            "wrap: SplitTwoLines never splits a UTF-16 surrogate pair mid-emoji");

        int Ascii7(string s) => s.Length * 7;
        var lopsidedUnder = "_" + new string('B', 33);
        var (lopsidedUnderRow, lopsidedUnderW) = AutoCapsule.LayoutWorkerRow(lopsidedUnder, "×2 250만 토큰", 300,
            Ascii7(lopsidedUnder) + 146, lines => lines.Max(Ascii7) + 146, 20, 16, Ascii7);
        var lopsidedSpace = "X " + new string('B', 32);
        var (lopsidedSpaceRow, lopsidedSpaceW) = AutoCapsule.LayoutWorkerRow(lopsidedSpace, "×2 250만 토큰", 300,
            Ascii7(lopsidedSpace) + 146, lines => lines.Max(Ascii7) + 146, 20, 16, Ascii7);
        Check(lopsidedUnderRow.Lines is [var u1, var u2] && u1 == "_" + new string('B', 16) && u2 == new string('B', 17) && lopsidedUnderW == 265
            && lopsidedSpaceRow.Lines is [var s1, var s2] && s1 == "X " + new string('B', 15) && s2 == new string('B', 17) && lopsidedSpaceW == 265,
            "wrap: lopsided space or separator splits fall through to a balanced split that fits within wrapLimit");

        var (normalRow, normalW) = AutoCapsule.LayoutWorkerRow("GPT 6.2 Sol", "×2 400만 토큰", 300, 220, _ => 999, 20, 16, CharWidth);
        var (emptyLeftRow, emptyLeftW) = AutoCapsule.LayoutWorkerRow("", "모델 1.00 TPS", 300, 350, _ => 200, 20, 16, CharWidth);
        var (wrappedRow, wrappedW) = AutoCapsule.LayoutWorkerRow("Deepseek V4.1 Flash 1017 Uncensored", "×2 250만 토큰", 300, 380,
            lines => lines.Max(CharWidth) * 8 + 120, 20, 16, CharWidth);
        var (clampedRow, clampedW) = AutoCapsule.LayoutWorkerRow("Deepseek V4.1 Flash 1017 Uncensored", "×2 250만 토큰", 300, 420,
            _ => 340, 20, 16, CharWidth);
        Check(normalRow.Lines is ["GPT 6.2 Sol"] && normalRow.Right == "×2 400만 토큰" && normalRow.Height == 20 && normalW == 220
            && emptyLeftRow.Lines.Length == 0 && emptyLeftRow.Height == 20 && emptyLeftW == 350
            && wrappedRow.Lines is ["Deepseek V4.1 Flash", "1017 Uncensored"] && wrappedRow.Height == 32 && wrappedW == 272 && wrappedW <= 300
            && clampedRow.Lines.Length == 2 && clampedRow.Height == 32 && clampedW == 300,
            "wrap: LayoutWorkerRow keeps normal rows single-line and wraps long rows to two lines clamped to wrapLimit");

        const string longModel = "Deepseek V4.1 Flash 1017 Uncensored";
        var normalChildren = new PaseoChildren("하위 에이전트 3개 291만 토큰", "Deepseek V4.1 Flash\nGPT 6.2 Sol", "×2 250만 토큰", "×1 41만 토큰", null);
        var longChildren = new PaseoChildren("하위 에이전트 3개 291만 토큰", $"{longModel}\nGPT 6.2 Sol", "×2 250만 토큰", "×1 41만 토큰", null);
        var longWithTotal = longChildren with
        {
            Total = new PaseoChildren("총합 에이전트 5개 350만 토큰", $"{longModel}\nGemini 4 Neon", "×4 350만 토큰", "×1 — 토큰", null)
        };
        var normalMeasured = AutoCapsule.Measure(TurnPresentation.Create(snapshot with { Children = normalChildren }), 144, 100);
        var longMeasured = AutoCapsule.Measure(TurnPresentation.Create(snapshot with { Children = longChildren }), 144, 100);
        var longTotalMeasured = AutoCapsule.Measure(TurnPresentation.Create(snapshot with { Children = longWithTotal }), 144, 100);
        using var wrapLabelFont = AutoCapsule.LabelFont(144, 100);
        using var wrapValueFont = AutoCapsule.ValueFont(144, 100);
        var wrapMetrics = OverlayRenderMetrics.Create(144, 100);
        var unwrappedWorkerWidth = AutoCapsule.Width(longModel, wrapLabelFont) + AutoCapsule.ItemGap(wrapMetrics)
            + AutoCapsule.SubLineWidth("×2 250만 토큰", wrapLabelFont, wrapValueFont, wrapMetrics.CompactMetricGap)
            + wrapMetrics.CompactMetricGap + 2 + 2 * wrapMetrics.HorizontalPadding;
        var unwrappedTotalWidth = AutoCapsule.Width(longModel, wrapLabelFont) + AutoCapsule.ItemGap(wrapMetrics)
            + AutoCapsule.SubLineWidth("×4 350만 토큰", wrapLabelFont, wrapValueFont, wrapMetrics.CompactMetricGap)
            + wrapMetrics.CompactMetricGap + 2 + 2 * wrapMetrics.HorizontalPadding;
        var expectedWrappedHeight = Math.Max(longMeasured.SubHeight, 2 * longMeasured.LabelHeight);
        Check(longMeasured.LabelHeight > 0
            && longMeasured.WorkerRows.Count == 2
            && longMeasured.WorkerRows[0].Lines.Length == 2
            && longMeasured.WorkerRows[0].Height == expectedWrappedHeight
            && longMeasured.WorkerRows[1].Lines is ["GPT 6.2 Sol"]
            && longMeasured.WorkerRows[1].Height == longMeasured.SubHeight
            && normalMeasured.WorkerRows.All(r => r.Lines.Length == 1 && r.Height == normalMeasured.SubHeight)
            && longMeasured.Size.Width < unwrappedWorkerWidth
            && longMeasured.Size.Height > normalMeasured.Size.Height
            && longMeasured.Size.Height - normalMeasured.Size.Height == expectedWrappedHeight - longMeasured.SubHeight,
            "wrap: Measure wraps long sub-agent model name onto two lines, keeps capsule narrower than unwrapped, and grows height");
        Check(longTotalMeasured.TotalGap > 0
            && longTotalMeasured.WorkerRows.Count == 2
            && longTotalMeasured.WorkerRows[0].Height == expectedWrappedHeight
            && longTotalMeasured.TotalRows.Count == 2
            && longTotalMeasured.TotalRows[0].Lines.Length == 2
            && longTotalMeasured.TotalRows[0].Height == expectedWrappedHeight
            && longTotalMeasured.TotalRows[1].Lines is ["Gemini 4 Neon"]
            && longTotalMeasured.TotalRows[1].Height == longTotalMeasured.SubHeight
            && longTotalMeasured.Size.Width < unwrappedTotalWidth
            && longTotalMeasured.Size.Height - longMeasured.Size.Height
                == longTotalMeasured.TotalGap + longTotalMeasured.SubHeight + longTotalMeasured.TotalRows.Sum(r => longTotalMeasured.LineGap + r.Height),
            "wrap: Measure wraps long model name in Paseo total block onto two lines and grows total block height");

        Check(CodexWindowLocator.ClassifyExecutablePath(@"C:\Program Files\Paseo\Paseo.exe") == HostApp.Paseo
            && CodexWindowLocator.ClassifyExecutablePath(@"C:\Users\u\Downloads\Paseo.exe") == HostApp.None,
            "window: Paseo's installed desktop app, not a stray copy");

        var older = OverlaySettings.ParseJson("{\"SettingsVersion\":1,\"ClaudeAnchorMode\":3,\"CodexAnchorMode\":1}").Settings;
        older.SetAnchor(HostApp.Paseo, AnchorMode.InsideTopRight);
        var reread = OverlaySettings.ParseJson(older.Serialize()).Settings;
        Check(OverlaySettings.ParseJson("{\"SettingsVersion\":1,\"ClaudeAnchorMode\":3}").Settings.AnchorFor(HostApp.Paseo) == AnchorMode.TitleBarTopRight
            && reread.AnchorFor(HostApp.Paseo) == AnchorMode.InsideTopRight && reread.AnchorFor(HostApp.Claude) == AnchorMode.TitleBarTopRight
            && OverlaySettings.CreateDefault().AnchorFor(HostApp.Paseo) == AnchorMode.InsideBottomRight,
            "settings: Paseo keeps its own placement; an older file gives it Claude's; new ones start bottom right");

        // Regression: finished agent with null tokens retries after 30s (not stuck forever), while non-null stays cached;
        // PaseoCompactor rechecks Enabled mid-scan and prunes _sent (24h / 500 cap).
        var parityRoot = Path.Combine(Path.GetTempPath(), "TokenOverlay-paseo-parity-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(parityRoot);
        try
        {
            var retryHome = Path.Combine(parityRoot, "retry-home");
            var retryAgents = Path.Combine(retryHome, "agents", "proj");
            Directory.CreateDirectory(retryAgents);
            File.WriteAllText(Path.Combine(retryAgents, "main.json"), Record("main", "antigravity", "gemini-4-neon", "2026-12-03T11:31:00Z", "메인", plugin: "conv-1"));
            File.WriteAllText(Path.Combine(retryAgents, "sub.json"), Record("sub", "opencode", "opencode-go/deepseek-v4.1-flash", "2026-12-03T11:20:00Z", "", parent: "main", status: "idle"));
            var retrySource = new PaseoSource(retryHome, Path.Combine(parityRoot, "no-codex"), Path.Combine(parityRoot, "no-agy"));
            var calls = 0;
            long? Flaky(PaseoAgent a) { calls++; return calls == 1 ? null : 250_000; }
            var t0 = new DateTime(2026, 12, 3, 12, 0, 0, DateTimeKind.Utc);
            var r1 = retrySource.Poll("메인", Flaky, t0);
            var r2 = retrySource.Poll("메인", Flaky, t0.AddSeconds(10));
            var r3 = retrySource.Poll("메인", Flaky, t0 + PaseoSource.NilTokenRetry);
            var r4 = retrySource.Poll("메인", Flaky, t0 + PaseoSource.NilTokenRetry + TimeSpan.FromMinutes(2));
            Check(r1.Children?.Line == "하위 에이전트 1개 — 토큰" && r2.Children?.Line == "하위 에이전트 1개 — 토큰"
                && r3.Children?.Line == "하위 에이전트 1개 25만 토큰" && r4.Children?.Line == "하위 에이전트 1개 25만 토큰" && calls == 2,
                "tokens: finished idle agent retries null read after 30s, then permanently caches non-null tokens");

            var compHome = Path.Combine(parityRoot, "comp-home");
            var compAgents = Path.Combine(compHome, "agents", "proj");
            var compCodex = Path.Combine(parityRoot, "codex", "sessions", "2026", "12", "03");
            Directory.CreateDirectory(compAgents);
            Directory.CreateDirectory(compCodex);
            var usageJson = "{\"input_tokens\":400000,\"cached_input_tokens\":0,\"output_tokens\":10,\"reasoning_output_tokens\":0,\"total_tokens\":400010}";
            var rolloutLine = "{\"timestamp\":\"2026-12-03T11:10:00Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":"
                + usageJson + ",\"last_token_usage\":" + usageJson + ",\"model_context_window\":1000000}}}";
            foreach (var (aid, tid) in new[] { ("c1", "019a0000-0000-7000-8000-000000000011"), ("c2", "019a0000-0000-7000-8000-000000000012") })
            {
                File.WriteAllText(Path.Combine(compAgents, aid + ".json"),
                    Record(aid, "codex", "gpt-6.2-sol", "2026-12-03T11:10:00Z", "").Replace("native-" + aid, tid));
                File.WriteAllText(Path.Combine(compCodex, $"rollout-{tid}.jsonl"), rolloutLine + "\n");
            }
            var fakeCli = Path.Combine(parityRoot, "paseo.cmd");
            File.WriteAllText(fakeCli, "@exit /b 0\n");
            var compSource = new PaseoSource(compHome, Path.Combine(parityRoot, "codex", "sessions"), Path.Combine(parityRoot, "no-agy"));
            var sentIds = new List<string>();
            PaseoCompactor? compactor = null;
            compactor = new PaseoCompactor(compSource, new AntigravityCompactor(Path.Combine(parityRoot, "no-agy")),
                new OpenCodeSource(Path.Combine(parityRoot, "no.db")), fakeCli, id =>
                {
                    sentIds.Add(id);
                    compactor!.Enabled = false;
                    return "exit 0";
                });
            var scanAt = new DateTimeOffset(2026, 12, 3, 11, 22, 0, TimeSpan.Zero);
            compactor.Scan(scanAt);
            Check(sentIds.Count == 1, "compaction: disabling Enabled mid-scan stops remaining Paseo agents");
            compactor._sent.Clear();
            compactor._sent["stale"] = (scanAt, scanAt - PaseoCompactor.HistoryRetention - TimeSpan.FromMinutes(1));
            for (var i = 0; i < PaseoCompactor.HistoryMaxEntries + 15; i++)
                compactor._sent["a-" + i] = (scanAt, scanAt.AddSeconds(-i));
            compactor.PruneHistory(scanAt);
            Check(!compactor._sent.ContainsKey("stale") && compactor._sent.Count == PaseoCompactor.HistoryMaxEntries
                && compactor._sent.ContainsKey("a-0") && !compactor._sent.ContainsKey("a-" + (PaseoCompactor.HistoryMaxEntries + 14)),
                "compaction: PaseoCompactor prunes _sent past 24h and caps at 500 newest entries");

            // PaseoAgentTitles: resolves PASEO_HOME, refreshes changed files, respects rescan cooldown, and falls back
            // to parent agent titles (multi-hop + cycle guard) when a sub-agent has an empty/whitespace title.
            var titlesHome = Path.Combine(parityRoot, "titles-home");
            var titlesWs = Path.Combine(titlesHome, "agents", "ws-a");
            Directory.CreateDirectory(titlesWs);
            const string idRoot = "aaaaaaaa-1111-4000-8000-000000000001";
            const string idMid = "bbbbbbbb-2222-4000-8000-000000000002";
            const string idLeaf = "cccccccc-3333-4000-8000-000000000003";
            const string idNamedSub = "dddddddd-4444-4000-8000-000000000004";
            const string idNew = "eeeeeeee-5555-4000-8000-000000000005";
            const string idCycA = "ffffffff-6666-4000-8000-000000000006";
            const string idCycB = "ffffffff-6666-4000-8000-000000000007";
            File.WriteAllText(Path.Combine(titlesWs, idRoot + ".json"), Record(idRoot, "antigravity", "gemini-4-neon", "2026-12-03T11:31:00Z", "  상위 에이전트  "));
            File.WriteAllText(Path.Combine(titlesWs, idMid + ".json"), Record(idMid, "codex", "gpt-6.2-sol", "2026-12-03T11:32:00Z", "   ", parent: idRoot));
            File.WriteAllText(Path.Combine(titlesWs, idLeaf + ".json"), Record(idLeaf, "claude", "claude-opus-5-5", "2026-12-03T11:33:00Z", "", parent: idMid));
            File.WriteAllText(Path.Combine(titlesWs, idNamedSub + ".json"), Record(idNamedSub, "codex", "gpt-6.2-sol", "2026-12-03T11:34:00Z", " 하위 제목 ", parent: idRoot));
            File.WriteAllText(Path.Combine(titlesWs, idCycA + ".json"), Record(idCycA, "codex", "gpt-6.2-sol", "2026-12-03T11:35:00Z", "", parent: idCycB));
            File.WriteAllText(Path.Combine(titlesWs, idCycB + ".json"), Record(idCycB, "codex", "gpt-6.2-sol", "2026-12-03T11:36:00Z", "", parent: idCycA));
            var nowClock = 100.0;
            var titleReader = new PaseoAgentTitles(titlesHome, () => nowClock);
            Check(PaseoAgentTitles.DefaultHomeFrom("  C:\\custom\\.paseo  ") == "C:\\custom\\.paseo"
                && PaseoAgentTitles.DefaultHomeFrom("   ").EndsWith(Path.Combine(".paseo"), StringComparison.OrdinalIgnoreCase)
                && titleReader.ReadInfo(idNamedSub) == new CpuTop.PaseoAgentInfo("하위 제목", "codex")
                && titleReader.ReadInfo(idMid) == new CpuTop.PaseoAgentInfo("상위 에이전트", "codex")
                && titleReader.ReadInfo(idLeaf) == new CpuTop.PaseoAgentInfo("상위 에이전트", "claude")
                && titleReader.ReadInfo(idCycA) == new CpuTop.PaseoAgentInfo(null, "codex"),
                "titles: PaseoAgentTitles resolves sub-agent titles, walks parent chain on empty title, and guards cycles");
            // File rename updates immediately on stamp change.
            File.WriteAllText(Path.Combine(titlesWs, idNamedSub + ".json"), Record(idNamedSub, "codex", "gpt-6.2-sol", "2026-12-03T11:37:00Z", "바뀐 하위 제목입니다", parent: idRoot));
            Check(titleReader.ReadInfo(idNamedSub) == new CpuTop.PaseoAgentInfo("바뀐 하위 제목입니다", "codex"),
                "titles: PaseoAgentTitles refreshes immediately when an agent file changes");
            // Newly created file waits for RescanSeconds cooldown.
            File.WriteAllText(Path.Combine(titlesWs, idNew + ".json"), Record(idNew, "opencode", "opencode-go/deepseek-v4.1-flash", "2026-12-03T11:38:00Z", "새 에이전트"));
            Check(titleReader.Read(idNew) is null, "titles: PaseoAgentTitles skips rescan before cooldown");
            nowClock += PaseoAgentTitles.RescanSeconds;
            Check(titleReader.ReadInfo(idNew) == new CpuTop.PaseoAgentInfo("새 에이전트", "opencode"),
                "titles: PaseoAgentTitles discovers new agent files once rescan interval passes");
        }
        finally
        {
            try { if (Directory.Exists(parityRoot)) Directory.Delete(parityRoot, true); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }

        return new { passed = true, checks = checks.Select(name => new { name, passed = true }).ToArray() };
    }
}
