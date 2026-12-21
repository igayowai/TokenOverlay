import Darwin
import Foundation
import Testing
@testable import CodexTokenCore

/// PaseoChecks.cs: agent records read as Paseo writes them (made-up ids and titles), the agent in front, its
/// sub-agents' block, the Claude log's spend read on from where it stopped, and the source over a made-up ~/.paseo.
/// Left out: the Windows executable-path check (bundle id: AntigravityTests.bundleIdentity) and the per-app placement
/// setting (settings group); the presentation check becomes the WorkerLine rows.
@Suite struct PaseoChecks {
    static func record(_ id: String, _ provider: String, _ model: String, _ at: String, _ title: String, parent: String? = nil,
                       status: String = "idle", plugin: String? = nil, made: Bool = false,
                       runtimeThinking: String? = nil, configThinking: String? = nil) -> String {
        let persistence: [String: Any] = plugin == nil
            ? ["provider": provider, "sessionId": "native-" + id, "metadata": ["threadId": "native-" + id]]
            : ["provider": provider, "sessionId": "longer-" + id,
               "metadata": ["pluginProviderPersistence": ["version": 1, "data": ["sessionId": plugin!]]]]
        var config: [String: Any] = ["model": "config-" + model, "systemPrompt": "(not read)"]
        if let configThinking { config["thinkingOptionId"] = configThinking }
        var runtimeInfo: [String: Any] = ["provider": provider, "model": model, "sessionId": plugin == nil ? "native-" + id : "longer-" + id]
        if let runtimeThinking { runtimeInfo["thinkingOptionId"] = runtimeThinking }
        let root: [String: Any] = [
            "id": id, "provider": provider, "title": title, "lastStatus": status, "lastActivityAt": at, "updatedAt": at,
            "config": config,
            "runtimeInfo": runtimeInfo,
            "labels": (parent.map { ["paseo.parent-agent-id": $0] } ?? [String: String]())
                .merging(made || parent != nil ? ["paseo.parent-server-id": "srv_test"] : [:]) { a, _ in a },
            "persistence": persistence,
        ]
        return String(decoding: try! JSONSerialization.data(withJSONObject: root), as: UTF8.self)
    }

    static func agent(_ id: String, _ provider: String, _ model: String?, _ minute: Int, _ title: String = "", parent: String? = nil) -> PaseoAgent {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = 3; parts.hour = 11; parts.minute = minute
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return PaseoAgent(id: id, provider: provider, model: model, nativeID: "n-" + id, parentID: parent, status: "idle",
                          activity: calendar.date(from: parts)!, title: title)
    }

    static let agents = [
        agent("a", "antigravity", "gemini-4-neon", 10, "총괄 검증"),
        agent("b", "codex", "gpt-6.2-sol", 20, parent: "a"),
        agent("c", "claude", "claude-opus-5-5", 25, parent: "b"),
        agent("d", "opencode", "opencode-go/deepseek-v4.1-flash", 5, parent: "a"),
        agent("e", "codex", "gpt-6.1-sol", 30, "따로 시작"),
    ]

    @Test func records() throws {
        let top = try #require(PaseoAgents.parse(Self.record("top", "antigravity", "gemini-4-neon", "2026-12-03T11:31:37.591Z", "총괄 검증", plugin: "conv-1")))
        let child = try #require(PaseoAgents.parse(Self.record("c1", "codex", "gpt-6.2-sol", "2026-12-03T11:30:43.097Z", "하위 하나", parent: "top", status: "running")))
        #expect(top.provider == "antigravity" && top.model == "gemini-4-neon" && top.nativeID == "conv-1" && top.parentID == nil
                && top.status == "idle" && !top.running && top.activity == DeepSeekRateSource.parseDate("2026-12-03T11:31:37.591Z"))
        #expect(child.nativeID == "native-c1" && child.parentID == "top" && child.running && child.title == "하위 하나")
        #expect(PaseoAgents.parse("{\"provider\":\"codex\"}") == nil && PaseoAgents.parse("not json") == nil)
    }

    @Test func frontAndSubAgents() {
        let agents = Self.agents
        #expect(PaseoAgents.front(agents, window: "총괄 검증").agent?.id == "a" && PaseoAgents.front(agents, window: "총괄 검증").matched)
        #expect(PaseoAgents.front(agents, window: "총괄 검증 - Paseo").agent?.id == "a")
        let other = PaseoAgents.front(agents, window: "설정")
        #expect(other.agent?.id == "e" && !other.matched && PaseoAgents.front(agents, window: nil).agent?.id == "e")
        #expect(PaseoAgents.front([], window: "x").agent == nil)
        #expect(PaseoAgents.front(agents + [Self.agent("late-child", "codex", "gpt-6.2-sol", 50, parent: "a")], window: "설정").agent?.id == "e")
        #expect(PaseoAgents.front([Self.agent("only-child", "codex", nil, 1, parent: "gone")], window: nil).agent?.id == "only-child")
        let shared = PaseoAgents.front(agents + [Self.agent("a2", "codex", "gpt-6.2-sol", 40, "총괄 검증")], window: "총괄 검증")
        #expect(shared.agent?.id == "a2" && shared.matched, "of agents sharing the title, the newest")
        #expect(PaseoAgents.descendants(agents, of: "a").map(\.id).sorted() == ["b", "c", "d"] && PaseoAgents.descendants(agents, of: "e").isEmpty)
    }

    @Test func sourceOverMadeUpHome() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-paseo-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let home = AppPaths.join(directory, "paseo-home")
        let folder = AppPaths.join(home, "agents", "C-work-project")
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try Self.record("top", "antigravity", "gemini-4-neon", "2026-12-03T11:31:00Z", "총괄 검증", plugin: "conv-1")
            .write(toFile: AppPaths.join(folder, "top.json"), atomically: true, encoding: .utf8)
        try Self.record("k1", "opencode", "opencode-go/deepseek-v4.1-flash", "2026-12-03T11:20:00Z", "", parent: "top")
            .write(toFile: AppPaths.join(folder, "k1.json"), atomically: true, encoding: .utf8)
        try Self.record("k2", "opencode", "opencode-go/deepseek-v4.1-flash", "2026-12-03T11:21:00Z", "", parent: "top")
            .write(toFile: AppPaths.join(folder, "k2.json"), atomically: true, encoding: .utf8)
        try "{".write(toFile: AppPaths.join(folder, "broken.json"), atomically: true, encoding: .utf8)
        let source = PaseoSource(home: home, codexSessions: AppPaths.join(directory, "no-codex", "sessions"),
                                 antigravityHome: AppPaths.join(directory, "no-agy"), claudeProjects: AppPaths.join(directory, "no-claude"),
                                 openCodeDatabase: AppPaths.join(directory, "no-opencode.db"))
        let first = source.poll(windowTitle: "총괄 검증")
        #expect(source.agents().count == 3 && first.front?.id == "top" && first.matched,
                "the front agent from its folder's records; a broken record is skipped")
        let again = source.poll(windowTitle: "총괄 검증")
        #expect(again.sessionVersion == first.sessionVersion)
        let other = source.poll(windowTitle: "설정")
        #expect(other.front?.id == "top" && !other.matched && other.sessionVersion == first.sessionVersion)
        try Self.record("late", "claude", "claude-opus-5-5", "2026-12-03T11:40:00Z", "다른 작업").write(toFile: AppPaths.join(folder, "late.json"), atomically: true, encoding: .utf8)
        let moved = source.poll(windowTitle: "설정")
        #expect(moved.front?.id == "late" && moved.sessionVersion != first.sessionVersion && moved.routeVersion != first.routeVersion,
                "another agent in front is another session")

        // The capsule (OverlayContext.Paseo.cs): the front agent through its provider's reader, shown as Paseo's.
        let claudeShown = source.read(windowTitle: "다른 작업", claude: { id, title in
            var capsule = CapsuleData(app: .claude, threadID: id)
            capsule.threadTitle = title
            return capsule
        })
        #expect(claudeShown.id == "late" && claudeShown.capsule?.app == .paseo && claudeShown.capsule?.threadTitle == "다른 작업"
                && claudeShown.capsule?.threadID == "native-late" && claudeShown.error == nil)
        #expect(source.read(windowTitle: "다른 작업").error == "Claude 세션 로그를 찾을 수 없음")
        #expect(source.read(windowTitle: "총괄 검증").error == "Antigravity 대화 기록 파일 없음")
        #expect(PaseoSource(home: AppPaths.join(directory, "none")).read(windowTitle: nil).error == "Paseo 에이전트 없음")
    }

    /// An Antigravity agent's conversation in the agy CLI store (subagent token counting removed; workers stays empty).
    @Test func antigravityAgentCapsule() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-paseo-agy-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let conversation = "11111111-2222-3333-4444-555555555555"
        let folder = AppPaths.join(directory, "paseo", "agents", "p")
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: AppPaths.join(directory, "agy", "conversations"), withIntermediateDirectories: true)
        try Self.record("top", "antigravity", "gemini-4-neon", "2026-12-03T11:31:00Z", "총괄 검증", plugin: conversation)
            .write(toFile: AppPaths.join(folder, "top.json"), atomically: true, encoding: .utf8)
        try Self.record("sub", "antigravity", "gemini-4-neon", "2026-12-03T11:30:00Z", "", parent: "top", plugin: conversation)
            .write(toFile: AppPaths.join(folder, "sub.json"), atomically: true, encoding: .utf8)
        try AntigravityChecks.database(AppPaths.join(directory, "agy", "conversations", conversation + ".db"),
                                       "create table steps (idx integer primary key, step_type integer, status integer, metadata blob);"
                                       + "create table gen_metadata (idx integer primary key, data blob);" + AntigravityChecks.stepsSQL(AntigravityChecks.steps))
        let source = PaseoSource(home: AppPaths.join(directory, "paseo"), codexSessions: AppPaths.join(directory, "none", "sessions"),
                                 antigravityHome: AppPaths.join(directory, "agy"))
        let read = source.read(windowTitle: "총괄 검증 - Paseo")
        #expect(read.id == "top" && read.capsule?.app == .paseo && read.capsule?.turn?.output == 300 && read.capsule?.threadTitle == "총괄 검증")
        #expect(read.capsule?.workers.isEmpty == true, "Paseo subagent token counting is removed")
    }

    @Test func detachedRecordAndDescendants() throws {
        let lead = try #require(PaseoAgents.parse(Self.record("l", "codex", "gpt-6.2-sol", "2026-12-03T11:30:00Z", "", made: true)))
        let child = try #require(PaseoAgents.parse(Self.record("c", "codex", "gpt-6.2-sol", "2026-12-03T11:30:00Z", "", parent: "a")))
        let top = try #require(PaseoAgents.parse(Self.record("t", "codex", "gpt-6.2-sol", "2026-12-03T11:30:00Z", "")))
        #expect(lead.parentID == nil && lead.agentMade && lead.detached, "made by an agent, detached: the server label alone")
        #expect(child.agentMade && !child.detached && !top.agentMade && !top.detached)

        var made = [Self.agent("L1", "antigravity", "gemini-4-neon", 12), Self.agent("L2", "antigravity", "gemini-4-neon", 12),
                    Self.agent("L3", "antigravity", "gemini-4-neon", 12)]
        for i in made.indices { made[i].agentMade = true }
        let leads = Self.agents + [made[0], Self.agent("L1w", "codex", "gpt-6.2-sol", 13, parent: "L1"), made[1], made[2]]
        #expect(PaseoAgents.descendants(leads, of: "a").count == 3, "descendants preserved for PaseoCompactor")
    }

    // MARK: auto compaction (Windows 174ed1b)

    @Test func compactionRule() {
        let quietAt = Self.agent("p", "antigravity", "gemini-4-neon", 10).activity
        func due(_ agent: PaseoAgent, _ all: [PaseoAgent], _ minutes: Double, context: Int64? = 400_000, compacted: Bool = false) -> Bool {
            PaseoCompactor.due(agent, all, context: context, compacted: compacted, now: quietAt.addingTimeInterval(minutes * 60))
        }
        let lone = Self.agent("p", "antigravity", "gemini-4-neon", 10)
        #expect(due(lone, [lone], 10) && due(lone, [lone], 19.9) && !due(lone, [lone], 9.9) && !due(lone, [lone], 20),
                "due after 10 and before 20 quiet minutes")
        #expect(!due(lone, [lone], 12, context: 299_999) && !due(lone, [lone], 12, context: nil) && !due(lone, [lone], 12, compacted: true),
                "not below 300k, not when the context is unread, not right after a compaction")
        var running = lone; running.status = "running"
        var closed = lone; closed.status = "closed"
        var noSession = lone; noSession.nativeID = nil
        #expect(!due(running, [lone], 12) && !due(closed, [lone], 12) && !due(noSession, [lone], 12), "only an idle agent with a session")
        var busyChild = Self.agent("q", "codex", nil, 11, parent: "p"); busyChild.status = "running"
        var idleChild = busyChild; idleChild.status = "idle"
        #expect(!due(lone, [lone, busyChild], 12) && due(lone, [lone, idleChild], 12), "not while an agent it started is still running")
        #expect(due(Self.agent("r", "codex", nil, 10), [], 12) && due(Self.agent("s", "opencode", nil, 10), [], 12)
                && !due(Self.agent("t", "claude", nil, 10), [], 12) && !due(Self.agent("u", "copilot", nil, 10), [], 12),
                "Codex, Antigravity and OpenCode agents; Claude (the mod's) and others left alone")
        #expect(PaseoCompactor.arguments("agent-1") == ["send", "agent-1", "--behavior", "queue", "--no-wait", "--json", "--prompt", "/compact"],
                "a queued /compact through Paseo's CLI, never cutting a turn short")
    }

    /// The scan over a made-up home: a quiet Codex agent at 400k gets one /compact, once per quiet spell; switched off or
    /// with no CLI, nothing is sent.
    @Test func compactionScan() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-paseo-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let home = AppPaths.join(directory, "paseo-home")
        let folder = AppPaths.join(home, "agents", "C-work-project")
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let thread = "019a0000-0000-7000-8000-000000000001"
        try Self.record("cx", "codex", "gpt-6.2-sol", "2026-12-03T11:10:00Z", "")
            .replacingOccurrences(of: "native-cx", with: thread).write(toFile: AppPaths.join(folder, "cx.json"), atomically: true, encoding: .utf8)
        let sessions = AppPaths.join(directory, "codex", "sessions", "2026", "12", "03")
        try FileManager.default.createDirectory(atPath: sessions, withIntermediateDirectories: true)
        let usage = #"{"input_tokens":400000,"cached_input_tokens":0,"output_tokens":10,"reasoning_output_tokens":0,"total_tokens":400010}"#
        let line = #"{"timestamp":"2026-12-03T11:10:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":"#
            + usage + #","last_token_usage":"# + usage + #","model_context_window":1000000}}}"#
        try (line + "\n").write(toFile: AppPaths.join(sessions, "rollout-2026-12-03T11-00-00-\(thread).jsonl"), atomically: true, encoding: .utf8)
        let cli = AppPaths.join(directory, "paseo")
        try "#!/bin/sh\nexit 0\n".write(toFile: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli)
        let source = PaseoSource(home: home, codexSessions: AppPaths.join(directory, "codex", "sessions"), antigravityHome: AppPaths.join(directory, "no-agy"))
        var sent: [String] = []
        let log = AppPaths.join(directory, "paseo-compact.log")
        let compactor = PaseoCompactor(source: source, antigravityHome: AppPaths.join(directory, "no-agy"),
                                       openCodeDatabase: AppPaths.join(directory, "no.db"), cli: cli, logPath: log) { sent.append($0); return "exit 0" }
        let at = Self.agent("x", "codex", nil, 10).activity
        #expect(compactor.inspect(now: at.addingTimeInterval(12 * 60)).first?.context == 400_010)
        #expect(compactor.scan(now: at.addingTimeInterval(5 * 60)).isEmpty && sent.isEmpty, "not yet quiet 10 minutes")
        let lines = compactor.scan(now: at.addingTimeInterval(12 * 60))
        #expect(sent == ["cx"] && lines == ["cx codex context 400010 quiet 12.0 min → exit 0"])
        #expect(compactor.scan(now: at.addingTimeInterval(13 * 60)).isEmpty && sent.count == 1, "once per quiet spell")
        #expect((try? String(contentsOfFile: log, encoding: .utf8))?.contains("cx codex context 400010") == true)
        compactor.enabled = false
        #expect(PaseoCompactor(source: source, cli: AppPaths.join(directory, "none")) { _ in "exit 0" }.scan(now: at.addingTimeInterval(12 * 60)).isEmpty,
                "no CLI: nothing sent")
    }

    /// OpenCodeSource.CompactedLast: the newest model row being a compaction is told apart from an answer.
    @Test func openCodeCompactedLast() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-oc-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: directory) }
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let path = AppPaths.join(directory, "opencode.db")
        do {
            let db = try #require(AppSQLite.openForWriting(path))
            #expect(db.execute("create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);"
                + "insert into session_message values ('m1', 'ses_main', 'user', 1, 1, 1, '{}'), ('m2', 'ses_main', 'assistant', 2, 2, 2, '{}');"))
        }
        let reader = OpenCodeSessionReader(database: path)
        #expect(reader.compactedLast(id: "ses_main") == false && reader.compactedLast(id: "ses_none") == false)
        do {
            let db = try #require(AppSQLite.openForWriting(path))
            #expect(db.execute("insert into session_message values ('m3', 'ses_main', 'compaction', 3, 3, 3, '{}');"))
        }
        #expect(reader.compactedLast(id: "ses_main") == true)
        #expect(OpenCodeSessionReader(database: AppPaths.join(directory, "none.db")).compactedLast(id: "ses_main") == nil)
    }

    @Test func walkFilesSkipsSymlinkDirsAndSpecialFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-walk-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: root) }
        let sub = AppPaths.join(root, "sub")
        try FileManager.default.createDirectory(atPath: sub, withIntermediateDirectories: true)
        let realJSON = AppPaths.join(sub, "agent.json")
        try "{}".write(toFile: realJSON, atomically: true, encoding: .utf8)
        // Symlink cycle pointing back to root must never loop or duplicate files.
        try FileManager.default.createSymbolicLink(atPath: AppPaths.join(sub, "loop"), withDestinationPath: root)
        // Named pipe (FIFO) ending in .json must be skipped so reading it never blocks.
        let fifo = AppPaths.join(sub, "pipe.json")
        #expect(mkfifo(fifo, 0o600) == 0)
        #expect(AppFileStamp.of(fifo) == nil, "non-regular files are ignored by AppFileStamp")
        let walked = AppPaths.walkFiles(under: root, suffix: ".json")
        #expect(walked.map(\.path) == [realJSON])
    }

    @Test func findCLIFromPATH() throws {
        final class ScopedFileManager: FileManager {
            let root: String
            init(root: String) { self.root = root }
            override func fileExists(atPath path: String, isDirectory: UnsafeMutablePointer<ObjCBool>?) -> Bool {
                guard path.hasPrefix(root + "/") else { return false }
                return super.fileExists(atPath: path, isDirectory: isDirectory)
            }
            override func isExecutableFile(atPath path: String) -> Bool {
                path.hasPrefix(root + "/") && super.isExecutableFile(atPath: path)
            }
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-paseo-bin-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let dirWithFolder = AppPaths.join(dir, "bad")
        let dirWithBin = AppPaths.join(dir, "good")
        try FileManager.default.createDirectory(atPath: AppPaths.join(dirWithFolder, "paseo"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: dirWithBin, withIntermediateDirectories: true)

        let cli = AppPaths.join(dirWithBin, "paseo")
        try "#!/bin/sh\nexit 0\n".write(toFile: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli)

        let fm = ScopedFileManager(root: dir)
        #expect(PaseoCompactor.findCLI(fileManager: fm, environment: ["PATH": "\(dirWithFolder):\(dirWithBin)"]) == cli,
                "skips directory named paseo and finds executable in PATH")
        #expect(PaseoCompactor.findCLI(fileManager: fm, environment: ["PATH": "/nonexistent"]) == nil)
    }

    @Test func sqliteReadOnlyFollowsSymlinkWithWAL() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-sqlite-wal-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let realDir = AppPaths.join(dir, "real")
        let linkDir = AppPaths.join(dir, "link")
        try FileManager.default.createDirectory(atPath: realDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: linkDir, withIntermediateDirectories: true)

        let realDB = AppPaths.join(realDir, "state.db")
        let linkDB = AppPaths.join(linkDir, "state.db")
        let writer = try #require(AppSQLite.openForWriting(realDB))
        #expect(writer.execute("pragma journal_mode = wal; pragma wal_autocheckpoint = 0; create table t (id integer primary key, v text); insert into t values (1, 'base');"))
        #expect(writer.execute("pragma wal_checkpoint(truncate);"))
        // Keep WAL write uncheckpointed while writer remains open.
        #expect(writer.execute("insert into t values (2, 'from-wal');"))
        #expect(FileManager.default.fileExists(atPath: realDB + "-wal"))

        try FileManager.default.createSymbolicLink(atPath: linkDB, withDestinationPath: realDB)
        #expect(!FileManager.default.fileExists(atPath: linkDB + "-wal"))

        let reader = try #require(AppSQLite.openReadOnly(linkDB))
        var values: [String] = []
        #expect(reader.query("select v from t order by id") { if let v = $0.text(0) { values.append(v) } })
        #expect(values == ["base", "from-wal"])
    }

    @Test func walkFilesTraversesSymlinkDirsSafelyWithoutCycles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-walk-symlink-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let root = AppPaths.join(dir, "root")
        let external = AppPaths.join(dir, "external")
        let nested = AppPaths.join(external, "nested")
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: nested, withIntermediateDirectories: true)

        let extFile = AppPaths.join(nested, "ext.json")
        try "{}".write(toFile: extFile, atomically: true, encoding: .utf8)
        let linkedDir = AppPaths.join(root, "linked")
        try FileManager.default.createSymbolicLink(atPath: linkedDir, withDestinationPath: external)
        // Second symlink to the same directory + cyclic symlink back to root.
        try FileManager.default.createSymbolicLink(atPath: AppPaths.join(root, "linked-dup"), withDestinationPath: external)
        try FileManager.default.createSymbolicLink(atPath: AppPaths.join(nested, "back-to-root"), withDestinationPath: root)

        let walked = AppPaths.walkFiles(under: root, suffix: ".json")
        #expect(walked.count == 1, "external symlinked directory is visited once without cycles or duplication")
        #expect(walked.first?.path.hasSuffix("/nested/ext.json") == true)
    }

    @Test func paseoHomeEnvironmentAndCodexSymlink() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-paseo-env-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let customHome = AppPaths.join(dir, "custom-paseo")
        #expect(PaseoAgentTitles.defaultHome(environment: ["PASEO_HOME": "  \(customHome)  "]) == customHome)
        #expect(PaseoAgentTitles.defaultHome(environment: ["PASEO_HOME": "   "]) == AppPaths.join(AppPaths.home, ".paseo"))

        let envSource = PaseoSource(environment: ["PASEO_HOME": customHome])
        #expect(envSource.agentsFolder == AppPaths.join(customHome, "agents"))
        #expect(envSource.database == AppPaths.join(customHome, "paseo.db"))

        let source = PaseoSource(home: customHome, codexSessions: AppPaths.join(dir, "codex", "sessions"),
                                 antigravityHome: AppPaths.join(dir, "no-agy"), claudeProjects: AppPaths.join(dir, "no-claude"),
                                 openCodeDatabase: AppPaths.join(dir, "no-opencode.db"))

        // codexLog finds rollout inside symlinked subdirectory.
        let codexSessions = AppPaths.join(dir, "codex", "sessions")
        let realRollouts = AppPaths.join(dir, "external-rollouts", "2026", "12")
        try FileManager.default.createDirectory(atPath: codexSessions, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: realRollouts, withIntermediateDirectories: true)
        let threadID = "019a0000-0000-7000-8000-000000000099"
        let rollout = AppPaths.join(realRollouts, "rollout-2026-12-03-\(threadID).jsonl")
        try "{}\n".write(toFile: rollout, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: AppPaths.join(codexSessions, "linked-2026"), withDestinationPath: AppPaths.join(dir, "external-rollouts"))
        #expect(source.codexLog(threadID)?.hasSuffix("rollout-2026-12-03-\(threadID).jsonl") == true)
    }

    @Test func paseoCompactorMidScanDisablePruneAndLogRotation() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-paseo-comp-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let home = AppPaths.join(dir, "paseo-home")
        let folder = AppPaths.join(home, "agents", "proj")
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let sessions = AppPaths.join(dir, "codex", "sessions", "2026", "12", "03")
        try FileManager.default.createDirectory(atPath: sessions, withIntermediateDirectories: true)
        let usage = #"{"input_tokens":400000,"cached_input_tokens":0,"output_tokens":10,"reasoning_output_tokens":0,"total_tokens":400010}"#
        let line = #"{"timestamp":"2026-12-03T11:10:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":"#
            + usage + #","last_token_usage":"# + usage + #","model_context_window":1000000}}}"#
        for (id, tid) in [("c1", "019a0000-0000-7000-8000-000000000011"), ("c2", "019a0000-0000-7000-8000-000000000012")] {
            try Self.record(id, "codex", "gpt-6.2-sol", "2026-12-03T11:10:00Z", "")
                .replacingOccurrences(of: "native-\(id)", with: tid)
                .write(toFile: AppPaths.join(folder, "\(id).json"), atomically: true, encoding: .utf8)
            try (line + "\n").write(toFile: AppPaths.join(sessions, "rollout-\(tid).jsonl"), atomically: true, encoding: .utf8)
        }
        let cli = AppPaths.join(dir, "paseo")
        try "#!/bin/sh\nexit 0\n".write(toFile: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli)

        let logPath = AppPaths.join(dir, "paseo-compact.log")
        try Data(repeating: 65, count: Int(AppPaths.maxLogBytes) + 128).write(to: URL(fileURLWithPath: logPath))

        let source = PaseoSource(home: home, codexSessions: AppPaths.join(dir, "codex", "sessions"), antigravityHome: AppPaths.join(dir, "no-agy"))
        var sent: [String] = []
        var compactor: PaseoCompactor!
        compactor = PaseoCompactor(source: source, antigravityHome: AppPaths.join(dir, "no-agy"),
                                   openCodeDatabase: AppPaths.join(dir, "no.db"), cli: cli, logPath: logPath) { id in
            sent.append(id)
            compactor.enabled = false
            return "exit 0"
        }
        let at = Self.agent("x", "codex", nil, 10).activity.addingTimeInterval(12 * 60)
        let lines = compactor.scan(now: at)
        #expect(sent.count == 1 && lines.count == 1, "turning enabled off mid-scan prevents compacting remaining agents")
        #expect(FileManager.default.fileExists(atPath: logPath + ".old"), "oversized log rotated to .old")
        #expect((AppFileStamp.of(logPath)?.size ?? 0) < 1024, "fresh log contains only the new line")

        // Prune removes entries older than 24h and caps total at historyMaxEntries.
        compactor.sent.removeAll()
        compactor.sent["stale"] = (at, at.addingTimeInterval(-(PaseoCompactor.historyRetention + 60)))
        for i in 0..<(PaseoCompactor.historyMaxEntries + 15) {
            compactor.sent["a-\(i)"] = (at, at.addingTimeInterval(TimeInterval(-i)))
        }
        compactor.pruneHistory(now: at)
        #expect(compactor.sent["stale"] == nil)
        #expect(compactor.sent.count == PaseoCompactor.historyMaxEntries)
        #expect(compactor.sent["a-0"] != nil && compactor.sent["a-\(PaseoCompactor.historyMaxEntries + 14)"] == nil)
    }

    @Test func rescanIntervalThrottlesWalkWhileTrackingHotFilesAndUnseenTitles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-paseo-throttle-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let home = AppPaths.join(dir, "paseo-home")
        let hotFolder = AppPaths.join(home, "agents", "ws-hot")
        let coldFolder = AppPaths.join(home, "agents", "ws-cold")
        try FileManager.default.createDirectory(atPath: hotFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: coldFolder, withIntermediateDirectories: true)

        let hotPath = AppPaths.join(hotFolder, "a1.json")
        try Self.record("a1", "antigravity", "gemini-4-neon", "2026-12-03T11:00:00Z", "작업 하나", status: "running")
            .write(toFile: hotPath, atomically: false, encoding: .utf8)

        var nowTick: TimeInterval = 100.0
        let source = PaseoSource(home: home, codexSessions: AppPaths.join(dir, "no-codex"),
                                 antigravityHome: AppPaths.join(dir, "no-agy"),
                                 openCodeDatabase: AppPaths.join(dir, "no.db"),
                                 clock: { nowTick })
        source.rescanInterval = 3.0

        // Initial poll runs full scan.
        let p1 = source.poll(windowTitle: "작업 하나")
        #expect(p1.front?.id == "a1" && p1.front?.status == "running" && source.fullScanCount == 1)

        // (a) Fast poll within rescanInterval picks up in-place hot file changes immediately WITHOUT a full walk.
        nowTick = 100.5
        try Self.record("a1", "antigravity", "gemini-4-neon", "2026-12-03T11:05:00Z", "작업 하나 (갱신됨)", status: "idle")
            .write(toFile: hotPath, atomically: false, encoding: .utf8)
        let p2 = source.poll(windowTitle: "작업 하나")
        #expect(p2.front?.id == "a1" && p2.front?.title == "작업 하나 (갱신됨)" && p2.front?.status == "idle")
        #expect(source.fullScanCount == 1, "in-place hot file update must not trigger a full directory walk")

        // (b) New file created in a cold subdirectory is deferred on same title, then discovered immediately on unseen title.
        nowTick = 101.0
        let secondPath = AppPaths.join(coldFolder, "a2.json")
        try Self.record("a2", "codex", "gpt-6.2-sol", "2026-12-03T11:10:00Z", "새 창 제목", status: "running")
            .write(toFile: secondPath, atomically: false, encoding: .utf8)
        let p3 = source.poll(windowTitle: "작업 하나")
        #expect(p3.front?.id == "a1" && source.fullScanCount == 1, "new file in cold subdir with unchanged title stays on fast path")

        let p4 = source.poll(windowTitle: "새 창 제목 - Paseo")
        #expect(p4.front?.id == "a2" && p4.matched && source.fullScanCount == 2, "unseen window title triggers immediate rescan")

        // Another new file in an unrelated cold subdir is discovered once rescanInterval elapses.
        let thirdFolder = AppPaths.join(home, "agents", "ws-other")
        try FileManager.default.createDirectory(atPath: thirdFolder, withIntermediateDirectories: true)
        nowTick = 101.5
        _ = source.poll(windowTitle: "새 창 제목 - Paseo")
        let scansAfterNewRoot = source.fullScanCount
        let thirdPath = AppPaths.join(thirdFolder, "a3.json")
        try Self.record("a3", "claude", "claude-opus-5-5", "2026-12-03T11:20:00Z", "세 번째 작업", status: "idle")
            .write(toFile: thirdPath, atomically: false, encoding: .utf8)
        nowTick = 102.0
        _ = source.poll(windowTitle: "새 창 제목 - Paseo")
        #expect(source.fullScanCount == scansAfterNewRoot)
        nowTick = 105.0
        _ = source.poll(windowTitle: "새 창 제목 - Paseo")
        #expect(source.fullScanCount == scansAfterNewRoot + 1)

        // (c) Deleting a hot file drops it promptly.
        nowTick = 105.5
        try FileManager.default.removeItem(atPath: secondPath)
        let p5 = source.poll(windowTitle: "새 창 제목 - Paseo")
        #expect(p5.front?.id == "a3" && !p5.matched, "deleted hot file is removed promptly")
    }

    @Test func hotSubdirNewAgentDetectedImmediatelyWithinRescanInterval() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-paseo-hotsubdir-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let home = AppPaths.join(dir, "paseo-home")
        let activeWorkspace = AppPaths.join(home, "agents", "ws-active")
        try FileManager.default.createDirectory(atPath: activeWorkspace, withIntermediateDirectories: true)

        let agent1 = AppPaths.join(activeWorkspace, "a1.json")
        try Self.record("a1", "claude", "claude-opus-5-5", "2026-12-03T11:00:00Z", "기존 작업", status: "running")
            .write(toFile: agent1, atomically: false, encoding: .utf8)

        var nowTick: TimeInterval = 200.0
        let source = PaseoSource(home: home, codexSessions: AppPaths.join(dir, "no-codex"),
                                 antigravityHome: AppPaths.join(dir, "no-agy"),
                                 openCodeDatabase: AppPaths.join(dir, "no.db"),
                                 clock: { nowTick })
        source.rescanInterval = 3.0

        let p1 = source.poll(windowTitle: nil)
        #expect(p1.front?.id == "a1" && source.fullScanCount == 1)

        // Steady poll within rescanInterval stays on fast path (0 full scans).
        nowTick = 200.35
        let p2 = source.poll(windowTitle: nil)
        #expect(p2.front?.id == "a1" && source.fullScanCount == 1)

        // Create a brand-new agent inside the active workspace (hotSubdir) within rescanInterval and with unchanged nil title.
        nowTick = 200.70
        let agent2 = AppPaths.join(activeWorkspace, "a2.json")
        try Self.record("a2", "codex", "gpt-6.2-sol", "2026-12-03T11:05:00Z", "새 활성 에이전트", status: "running")
            .write(toFile: agent2, atomically: false, encoding: .utf8)
        let p3 = source.poll(windowTitle: nil)
        #expect(p3.front?.id == "a2" && source.fullScanCount == 2,
                "new agent created inside hotSubdirs must trigger an immediate rescan within rescanInterval")
    }

    @Test func pollMemoizesFrontForSameGenerationAndTitleAndRecomputesOnChange() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-paseo-memo-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let home = AppPaths.join(dir, "paseo-home")
        let folder = AppPaths.join(home, "agents", "ws-1")
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

        let pathA = AppPaths.join(folder, "a1.json")
        let pathB = AppPaths.join(folder, "a2.json")
        try Self.record("a1", "antigravity", "gemini-4-neon", "2026-12-03T11:00:00Z", "에이전트 A", status: "running")
            .write(toFile: pathA, atomically: true, encoding: .utf8)
        try Self.record("a2", "claude", "claude-opus-5-5", "2026-12-03T11:05:00Z", "에이전트 B", status: "idle")
            .write(toFile: pathB, atomically: true, encoding: .utf8)

        var nowTick: TimeInterval = 500.0
        let source = PaseoSource(home: home, codexSessions: AppPaths.join(dir, "no-codex"),
                                 antigravityHome: AppPaths.join(dir, "no-agy"),
                                 openCodeDatabase: AppPaths.join(dir, "no.db"),
                                 clock: { nowTick })
        source.rescanInterval = 10.0

        // First poll scans and computes front once.
        let p1 = source.poll(windowTitle: "에이전트 A - Paseo")
        #expect(p1.front?.id == "a1" && p1.matched)
        #expect(source.frontComputeCount == 1)

        // Repeated poll with unchanged files and same windowTitle reuses memoized front (O(1)).
        nowTick = 500.5
        let p2 = source.poll(windowTitle: "에이전트 A - Paseo")
        #expect(p2.front?.id == "a1" && p2.matched)
        #expect(source.frontComputeCount == 1, "same generation and windowTitle must reuse cached front")

        // Changing windowTitle recomputes front even without a full scan.
        nowTick = 501.0
        let p3 = source.poll(windowTitle: "에이전트 B - Paseo")
        #expect(p3.front?.id == "a2" && p3.matched)
        #expect(source.frontComputeCount == 2)
        #expect(source.fullScanCount == 1)

        // Modifying a hot file bumps agentsGeneration and recomputes front.
        nowTick = 501.5
        try Self.record("a2", "claude", "claude-opus-5-5", "2026-12-03T11:10:00Z", "에이전트 B 수정됨", status: "running")
            .write(toFile: pathB, atomically: true, encoding: .utf8)
        let p4 = source.poll(windowTitle: "에이전트 B - Paseo")
        #expect(source.frontComputeCount == 3)
        #expect(p4.front?.id == "a2" && p4.front?.title == "에이전트 B 수정됨" && p4.front?.status == "running")
    }

    @Test func thinkingOptionIdParseAndRingNoteFallbackAndClaudeOverride() throws {
        // Parse priority: runtimeInfo.thinkingOptionId over config.thinkingOptionId; nil when absent.
        let both = try #require(PaseoAgents.parse(Self.record("t1", "codex", "gpt-6.2-sol", "2026-12-03T11:30:00Z", "둘 다",
                                                              runtimeThinking: "xhigh", configThinking: "medium")))
        let configOnly = try #require(PaseoAgents.parse(Self.record("t2", "codex", "gpt-6.2-sol", "2026-12-03T11:30:00Z", "설정만",
                                                                    configThinking: "high")))
        let none = try #require(PaseoAgents.parse(Self.record("t3", "codex", "gpt-6.2-sol", "2026-12-03T11:30:00Z", "없음")))
        #expect(both.thinkingOptionId == "xhigh")
        #expect(configOnly.thinkingOptionId == "high")
        #expect(none.thinkingOptionId == nil)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-paseo-thinking-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let home = AppPaths.join(dir, "paseo-home")
        let folder = AppPaths.join(home, "agents", "ws-thinking")
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

        try Self.record("cx", "codex", "gpt-6.2-sol", "2026-12-03T11:30:00Z", "코덱스 작업", runtimeThinking: "high")
            .write(toFile: AppPaths.join(folder, "cx.json"), atomically: true, encoding: .utf8)
        try Self.record("cl", "claude", "claude-opus-5-5", "2026-12-03T11:31:00Z", "클로드 작업", configThinking: "medium")
            .write(toFile: AppPaths.join(folder, "cl.json"), atomically: true, encoding: .utf8)

        let source = PaseoSource(home: home, codexSessions: AppPaths.join(dir, "no-codex"),
                                 antigravityHome: AppPaths.join(dir, "no-agy"),
                                 openCodeDatabase: AppPaths.join(dir, "no.db"))

        // 1. Native ringNote without effort gets Paseo thinkingOptionId appended.
        let codexAppended = source.read(windowTitle: "코덱스 작업", codex: { id in
            var c = CapsuleData(app: .codex, threadID: id)
            c.ringNote = "6.2 Sol\n1M"
            return c
        })
        #expect(codexAppended.capsule?.ringNote == "6.2 Sol\n1M\n(high)")

        // 2. Native ringNote that already carries effort keeps its own effort.
        let codexKept = source.read(windowTitle: "코덱스 작업", codex: { id in
            var c = CapsuleData(app: .codex, threadID: id)
            c.ringNote = "6.2 Sol\n1M\n(xhigh)"
            return c
        })
        #expect(codexKept.capsule?.ringNote == "6.2 Sol\n1M\n(xhigh)")

        // 3. Claude with turn?.reasoningEffort == nil (global settings.json fallback) replaces with Paseo thinkingOptionId.
        let claudeReplaced = source.read(windowTitle: "클로드 작업", claude: { id, title in
            var c = CapsuleData(app: .claude, threadID: id)
            c.threadTitle = title
            c.turn = TurnStatistics(turnID: "1", input: 100, output: 50, cached: 0, seconds: 1, state: "완료", running: false, problem: nil)
            c.ringNote = "Opus 5.5\n850K\n(high)"
            return c
        })
        #expect(claudeReplaced.capsule?.ringNote == "Opus 5.5\n850K\n(medium)")

        // 4. Claude with explicit session turn?.reasoningEffort preserves native effort.
        let claudeNativeKept = source.read(windowTitle: "클로드 작업", claude: { id, title in
            var c = CapsuleData(app: .claude, threadID: id)
            c.threadTitle = title
            var turn = TurnStatistics(turnID: "1", input: 100, output: 50, cached: 0, seconds: 1, state: "완료", running: false, problem: nil)
            turn.reasoningEffort = "xhigh"
            c.turn = turn
            c.ringNote = "Opus 5.5\n850K\n(xhigh)"
            return c
        })
        #expect(claudeNativeKept.capsule?.ringNote == "Opus 5.5\n850K\n(xhigh)")
    }
}
