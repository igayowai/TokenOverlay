import Foundation
import Testing
@testable import CodexTokenCore

/// AntigravityChecks.cs, its auto-compaction part (AntigravityCompactor): the tail, the due rule, the request body —
/// plus, Mac only, a whole scan over made-up files with a fake transport (no request ever leaves the test), the
/// request's headers, the switch, and the summary's time. The capsule's "압축됨" note is in AntigravityChecks.
@Suite struct AntigravityCompactorChecks {
    typealias A = AntigravityChecks
    static let B = A.B

    static func step(_ idx: Int64, _ type: Int, _ ms: Int64) -> AntigravityStep { AntigravityStep(index: idx, type: type, metadata: A.T(1, B + ms)) }

    /// Records each request instead of sending it.
    final class FakeTransport: AntigravityCompactTransport {
        var requests: [URLRequest] = []
        var answer = "HTTP 200"
        func send(_ request: URLRequest) -> String { requests.append(request); return answer }
    }

    @Test func tailAndDue() throws {
        let answered = AntigravityCompactor.tail([Self.step(4, 15, 60_000), Self.step(3, 132, 50_000), Self.step(2, 15, 40_000),
                                                  Self.step(1, 14, 30_000), Self.step(0, 15, 1_000)])
        let unanswered = AntigravityCompactor.tail([Self.step(2, 14, 60_000), Self.step(1, 15, 40_000), Self.step(0, 14, 30_000)])
        let compacted = AntigravityCompactor.tail([Self.step(3, 23, 60_000), Self.step(2, 14, 59_000), Self.step(1, 15, 40_000), Self.step(0, 14, 30_000)])
        #expect(answered == AntigravityCompactor.Tail(newestIndex: 4, newestType: 15, lastAtMs: Self.B + 60_000, answered: true)
                && unanswered?.answered == false && compacted?.newestType == 23 && AntigravityCompactor.tail([]) == nil,
                "compaction: a chat's tail — newest step, last time, last input answered")

        let end = Date(timeIntervalSince1970: Double(Self.B + 60_000) / 1000)
        let idle = "CASCADE_RUN_STATUS_IDLE"
        func due(_ status: String, _ busy: Bool, _ tail: AntigravityCompactor.Tail, _ context: Int64, _ minutes: Double) -> Bool {
            AntigravityCompactor.due(status: status, notFullyIdle: busy, tail: tail, context: context, now: end.addingTimeInterval(minutes * 60))
        }
        let a = try #require(answered), u = try #require(unanswered), c = try #require(compacted)
        #expect(due(idle, false, a, 300_000, 10) && due(idle, false, a, 900_000, 19.9)
                && !due(idle, false, a, 299_999, 12) && !due(idle, false, a, 400_000, 9.9) && !due(idle, false, a, 400_000, 20)
                && !due("CASCADE_RUN_STATUS_RUNNING", false, a, 400_000, 12) && !due(idle, true, a, 400_000, 12)
                && !due(idle, false, u, 400_000, 12) && !due(idle, false, c, 400_000, 12),
                "compaction: due at ≥300k after 10 and before 20 quiet minutes, idle, answered, not just compacted")
    }

    @Test func requestShape() throws {
        let body = try #require(JSONSerialization.jsonObject(with: Data(AntigravityCompactor.requestBody("ab\"c").utf8)) as? [String: Any])
        let items = try #require(body["items"] as? [[String: Any]])
        let info = ((items.first?["item"] as? [String: Any])?["slashCommand"] as? [String: Any])?["info"] as? [String: Any]
        #expect(body["cascadeId"] as? String == "ab\"c" && info?["name"] as? String == "compact"
                && info?["type"] as? String == "SLASH_COMMAND_TYPE_SYSTEM" && info?["icon"] as? String == "collapse_all",
                "compaction: the request carries the chat id and the compact command item as the app's menu sends it")
        let request = try #require(AntigravityCompactor.request(conversationID: "c1", port: 49155, token: "made-up"))
        #expect(request.url?.absoluteString == "http://127.0.0.1:49155/exa.language_server_pb.LanguageServerService/SendUserCascadeMessage"
                && request.httpMethod == "POST" && request.value(forHTTPHeaderField: "Connect-Protocol-Version") == "1"
                && request.value(forHTTPHeaderField: "x-antigravity-csrf-token") == "made-up" && request.timeoutInterval == 20
                && request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/json") == true,
                "Mac: the local server's address, the Connect header and the CSRF token in the header only")
    }

    @Test func summaryTimes() {
        let t = AntigravityCompactor.summaryTime
        #expect(t("2026-12-03 00:16:05.5+09:00") == Date(timeIntervalSince1970: 1_796_224_565.5)
                && t("2026-12-02T15:16:05Z") == Date(timeIntervalSince1970: 1_796_224_565)
                && t("2026-12-02 15:16:05") == Date(timeIntervalSince1970: 1_796_224_565)
                && t("0001-01-01 00:00:00+00:00") == nil && t("어제") == nil,
                "Mac: the summary's datetime in Go's and RFC 3339 forms; the zero time reads as none")
    }

    /// A made-up ~/.gemini/antigravity with chats in every state, a hub file, and the scan run at fixed times.
    @Test func scanOverMadeUpFiles() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-agy-compact-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: home) }
        for folder in ["conversations", "daemon"] {
            try FileManager.default.createDirectory(atPath: AppPaths.join(home, folder), withIntermediateDirectories: true)
        }
        // Every chat's last answer ends at B + 60 s; the scan runs 12 minutes later.
        let now = Date(timeIntervalSince1970: Double(Self.B + 60_000) / 1000 + 12 * 60)
        func stamp(_ date: Date) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 9 * 3600)
            f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSxxx"
            return f.string(from: date)
        }
        let recent = stamp(now.addingTimeInterval(-11 * 60)), old = stamp(now.addingTimeInterval(-31 * 60))
        func summary(_ id: String, status: String = "CASCADE_RUN_STATUS_IDLE", busy: Int = 0, modified: String, source: String = "",
                     agent: String = "", parent: String = "") -> String {
            "insert into conversation_summaries values (\(A.q(id)), \(A.q(status)), \(busy), \(A.q(modified)), \(A.q(source)), \(A.q(agent)), \(A.q(parent)))"
        }
        let rows = [
            "create table conversation_summaries (conversation_id text primary key, status text, not_fully_idle numeric, last_modified_time datetime, source text, agent_name text, parent_conversation_id text)",
            summary("due-gen-0001", modified: recent),                      // ≥300k by its newest gen row: sent
            summary("due-usage-02", modified: "0001-01-01 00:00:00+00:00"),  // ≥300k by its last request, zero time: sent
            summary("small-000003", modified: recent),                      // 299,999: not
            summary("busy-0000004", busy: 1, modified: recent),             // something still running: not
            summary("running-0005", status: "CASCADE_RUN_STATUS_RUNNING", modified: recent),
            summary("unanswered-6", modified: recent),
            summary("compacted-07", modified: recent),
            summary("old-00000008", modified: old),                         // changed over 30 minutes ago: not read
            summary("cli-00000009", modified: recent, source: AntigravitySessionReader.cliSource),
            summary("sub-00000010", modified: recent, agent: "self"),
            summary("child-000011", modified: recent, parent: "due-gen-0001"),
        ]
        try A.database(AppPaths.join(home, "conversation_summaries.db"), rows.joined(separator: ";"))
        let tables = "create table steps (idx integer primary key, step_type integer, status integer, metadata blob);"
            + "create table gen_metadata (idx integer primary key, data blob, size integer not null default 0)"
        // input 100 + cache read <read>: the last request's context when no gen row counts it.
        let answered = { (read: Int64) in [AntigravityStep(index: 0, type: 14, metadata: A.input(0)),
                                            AntigravityStep(index: 1, type: 15, metadata: A.request(1_000, 2_000, 60_000, 10, 100, read))] }
        func chat(_ id: String, _ steps: [AntigravityStep], gen context: Int64? = nil) throws {
            var sql = [tables, A.stepsSQL(steps)]
            if let context {
                sql.append("insert into gen_metadata (idx, data) values (1, \(A.hex(A.L(1, A.V(3, 1669), A.L(9, A.L(10, A.V(1, context), A.V(4, 512_000)))))))")
            }
            try A.database(AppPaths.join(home, "conversations", id + ".db"), sql.joined(separator: ";"))
        }
        let every = ["due-gen-0001", "small-000003", "busy-0000004", "running-0005", "old-00000008", "cli-00000009", "sub-00000010", "child-000011"]
        for id in every { try chat(id, answered(10), gen: id == "small-000003" ? 299_999 : 450_000) }
        try chat("due-usage-02", answered(320_000))
        try chat("unanswered-6", answered(10) + [AntigravityStep(index: 2, type: 14, metadata: A.input(60_000))], gen: 450_000)
        try chat("compacted-07", answered(10) + [AntigravityStep(index: 2, type: 23, metadata: A.T(1, Self.B + 60_000))], gen: 450_000)

        let transport = FakeTransport()
        let log = AppPaths.join(home, "log", "antigravity-compact.log")
        let compactor = AntigravityCompactor(home: home, transport: transport, logPath: log)
        let none = compactor.scan(now: now)
        #expect(none.map(\.result) == ["no server file", "no server file"] && transport.requests.isEmpty,
                "no hub file: nothing goes out")
        #expect(compactor.scan(now: now.addingTimeInterval(30)).isEmpty && transport.requests.isEmpty,
                "repeated scans with no hub file do not spam the log")

        try #"{"pid":2,"httpsPort":2,"httpPort":49155,"lsVersion":"2.38.0","csrfToken":"made-up-token"}"#
            .write(toFile: AppPaths.join(home, "daemon", "hub_2.json"), atomically: true, encoding: .utf8)
        compactor.enabled = false
        #expect(compactor.scan(now: now).isEmpty && transport.requests.isEmpty, "switched off: a scan sends nothing")
        compactor.enabled = true
        let sent = compactor.scan(now: now)
        let ids = transport.requests.compactMap { $0.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["cascadeId"] as? String }
        #expect(Set(ids) == ["due-gen-0001", "due-usage-02"] && transport.requests.allSatisfy {
            $0.url?.port == 49155 && $0.value(forHTTPHeaderField: "x-antigravity-csrf-token") == "made-up-token" },
                "same compactor retries once hub_2.json appears and sends only idle, answered, ≥300k chats quiet 10–20 min")
        #expect(Set(sent.map(\.context)) == [450_000, 320_100] && sent.allSatisfy { $0.result == "HTTP 200" && abs($0.quietMinutes - 12) < 0.01 },
                "the context from the newest gen row, else the last request's input and cache")
        #expect(compactor.scan(now: now.addingTimeInterval(60)).isEmpty && transport.requests.count == 2, "one try per chat per newest step")
        #expect(AntigravityCompactor(home: home, transport: transport).scan(now: now.addingTimeInterval(8 * 60)).isEmpty
                && transport.requests.count == 2, "past 20 quiet minutes nothing is sent")
        let written = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
        let noServerCount = written.components(separatedBy: "no server file").count - 1
        #expect(written.contains("due-gen- context 450000 quiet 12.0 min → HTTP 200") && noServerCount == 2
                && !written.contains("made-up-token"), "each try is logged once with the chat's short id, never the token")
    }

    @Test func readChatHandlesManyStepsAfterPlannerResponse() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-agy-steps-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: home) }
        try FileManager.default.createDirectory(atPath: AppPaths.join(home, "conversations"), withIntermediateDirectories: true)
        let tables = "create table steps (idx integer primary key, step_type integer, status integer, metadata blob);"
            + "create table gen_metadata (idx integer primary key, data blob);"

        // 270 tool steps after a plannerResponse (well beyond old limit 60 and even 250).
        var answeredSteps: [AntigravityStep] = [
            AntigravityStep(index: 0, type: 14, metadata: A.input(0)),
            AntigravityStep(index: 1, type: 15, metadata: A.request(1_000, 2_000, 3_000, 10, 100, 350_000)),
        ]
        for i in 2...271 {
            answeredSteps.append(AntigravityStep(index: Int64(i), type: 132, metadata: A.tool(Int64(i * 100), Int64(i * 100 + 50))))
        }
        try A.database(AppPaths.join(home, "conversations", "many-answered.db"), [tables, A.stepsSQL(answeredSteps)].joined(separator: ";"))

        // 270 tool steps after an unanswered userInput must remain answered == false.
        var unansweredSteps: [AntigravityStep] = [
            AntigravityStep(index: 0, type: 14, metadata: A.input(0)),
            AntigravityStep(index: 1, type: 15, metadata: A.request(1_000, 2_000, 3_000, 10, 100, 350_000)),
            AntigravityStep(index: 2, type: 14, metadata: A.input(4_000)),
        ]
        for i in 3...272 {
            unansweredSteps.append(AntigravityStep(index: Int64(i), type: 132, metadata: A.tool(Int64(i * 100), Int64(i * 100 + 50))))
        }
        try A.database(AppPaths.join(home, "conversations", "many-unanswered.db"), [tables, A.stepsSQL(unansweredSteps)].joined(separator: ";"))

        let compactor = AntigravityCompactor(home: home, transport: FakeTransport())
        let answered = try #require(compactor.readChat("many-answered"))
        #expect(answered.tail.answered == true && answered.tail.newestIndex == 271 && answered.context == 350_100)
        let unanswered = try #require(compactor.readChat("many-unanswered"))
        #expect(unanswered.tail.answered == false && unanswered.tail.newestIndex == 272)
    }

    @Test func scanRechecksEnabledPrunesHistoryAndRotatesLog() throws {
        final class DisablingTransport: AntigravityCompactTransport {
            var count = 0
            weak var compactor: AntigravityCompactor?
            func send(_ request: URLRequest) -> String {
                count += 1
                compactor?.enabled = false
                return "HTTP 200"
            }
        }

        let home = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-agy-midstop-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: home) }
        for folder in ["conversations", "daemon"] {
            try FileManager.default.createDirectory(atPath: AppPaths.join(home, folder), withIntermediateDirectories: true)
        }
        let now = Date(timeIntervalSince1970: Double(Self.B + 60_000) / 1000 + 12 * 60)
        try #"{"pid":2,"httpPort":49155,"csrfToken":"tok"}"#
            .write(toFile: AppPaths.join(home, "daemon", "hub_2.json"), atomically: true, encoding: .utf8)
        let summaries = [
            "create table conversation_summaries (conversation_id text primary key, status text, not_fully_idle numeric, last_modified_time datetime, source text, agent_name text, parent_conversation_id text)",
            "insert into conversation_summaries values ('chat-one', 'CASCADE_RUN_STATUS_IDLE', 0, '0001-01-01 00:00:00+00:00', '', '', '')",
            "insert into conversation_summaries values ('chat-two', 'CASCADE_RUN_STATUS_IDLE', 0, '0001-01-01 00:00:00+00:00', '', '', '')",
        ]
        try A.database(AppPaths.join(home, "conversation_summaries.db"), summaries.joined(separator: ";"))
        let tables = "create table steps (idx integer primary key, step_type integer, status integer, metadata blob);"
            + "create table gen_metadata (idx integer primary key, data blob);"
        let steps = [AntigravityStep(index: 0, type: 14, metadata: A.input(0)),
                     AntigravityStep(index: 1, type: 15, metadata: A.request(1_000, 2_000, 60_000, 10, 100, 350_000))]
        for id in ["chat-one", "chat-two"] {
            try A.database(AppPaths.join(home, "conversations", id + ".db"), [tables, A.stepsSQL(steps)].joined(separator: ";"))
        }

        let logPath = AppPaths.join(home, "log", "antigravity-compact.log")
        try FileManager.default.createDirectory(atPath: AppPaths.join(home, "log"), withIntermediateDirectories: true)
        try Data(repeating: 66, count: Int(AppPaths.maxLogBytes) + 64).write(to: URL(fileURLWithPath: logPath))

        let transport = DisablingTransport()
        let compactor = AntigravityCompactor(home: home, transport: transport, logPath: logPath)
        transport.compactor = compactor

        let sent = compactor.scan(now: now)
        #expect(transport.count == 1 && sent.count == 1, "turning enabled off mid-scan stops remaining chats")
        #expect(FileManager.default.fileExists(atPath: logPath + ".old"))
        #expect((AppFileStamp.of(logPath)?.size ?? 0) < 1024)

        // Prune removes >24h entries and trims both dictionaries to historyMaxEntries.
        compactor.sent.removeAll()
        compactor.noServerLogged.removeAll()
        compactor.sent["expired"] = (1, now.addingTimeInterval(-(AntigravityCompactor.historyRetention + 10)))
        compactor.noServerLogged["expired"] = (1, now.addingTimeInterval(-(AntigravityCompactor.historyRetention + 10)))
        for i in 0..<(AntigravityCompactor.historyMaxEntries + 10) {
            let at = now.addingTimeInterval(TimeInterval(-i))
            compactor.sent["c-\(i)"] = (Int64(i), at)
            compactor.noServerLogged["n-\(i)"] = (Int64(i), at)
        }
        compactor.pruneHistory(now: now)
        #expect(compactor.sent["expired"] == nil && compactor.noServerLogged["expired"] == nil)
        #expect(compactor.sent.count == AntigravityCompactor.historyMaxEntries)
        #expect(compactor.noServerLogged.count == AntigravityCompactor.historyMaxEntries)
        #expect(compactor.sent["c-0"] != nil && compactor.sent["c-\(AntigravityCompactor.historyMaxEntries + 9)"] == nil)
    }

    @Test func appendLogNeverDeletesExistingDotOldDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-applog-b6-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        let logPath = AppPaths.join(dir, "compact.log")
        let oldDir = logPath + ".old"
        let sentinel = AppPaths.join(oldDir, "keep.txt")
        try FileManager.default.createDirectory(atPath: oldDir, withIntermediateDirectories: true)
        try Data("do-not-delete".utf8).write(to: URL(fileURLWithPath: sentinel))
        try Data(repeating: 65, count: 64).write(to: URL(fileURLWithPath: logPath))

        AppPaths.appendLog(Data("new-line\n".utf8), to: logPath, maxBytes: 16)
        #expect(AppPaths.isDirectory(oldDir) && FileManager.default.fileExists(atPath: sentinel),
                "appendLog must never delete an existing .old directory during rotation")
        let content = try String(contentsOfFile: logPath, encoding: .utf8)
        #expect(content.hasSuffix("new-line\n"))
    }

    @Test func fileTimeUsesResolvedWalForSymlinkedDatabase() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-agy-comp-symwal-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: root) }
        let backing = AppPaths.join(root, "backing")
        let home = AppPaths.join(root, "home")
        for folder in [backing, AppPaths.join(home, "conversations"), AppPaths.join(home, "daemon")] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        let now = Date(timeIntervalSince1970: Double(Self.B + 60_000) / 1000 + 12 * 60)
        try #"{"pid":3,"httpPort":49156,"csrfToken":"tok"}"#
            .write(toFile: AppPaths.join(home, "daemon", "hub_3.json"), atomically: true, encoding: .utf8)
        try A.database(
            AppPaths.join(home, "conversation_summaries.db"),
            "create table conversation_summaries (conversation_id text primary key, status text, not_fully_idle numeric, last_modified_time datetime, source text, agent_name text, parent_conversation_id text);"
            + "insert into conversation_summaries values ('sym-chat', 'CASCADE_RUN_STATUS_IDLE', 0, '0001-01-01 00:00:00+00:00', '', '', '');"
        )

        let realConv = AppPaths.join(backing, "sym-chat.db")
        let linkedConv = AppPaths.join(home, "conversations", "sym-chat.db")
        let tables = "create table steps (idx integer primary key, step_type integer, status integer, metadata blob);"
            + "create table gen_metadata (idx integer primary key, data blob);"
        let steps = [
            AntigravityStep(index: 0, type: 14, metadata: A.input(0)),
            AntigravityStep(index: 1, type: 15, metadata: A.request(1_000, 2_000, 60_000, 10, 100, 350_000)),
        ]
        try A.database(realConv, [tables, A.stepsSQL(steps)].joined(separator: ";"))
        // Make the main .db file look 2 hours old (outside candidate window), while backing .db-wal is recent.
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-2 * 3600)], ofItemAtPath: realConv)
        let realWal = realConv + "-wal"
        try Data().write(to: URL(fileURLWithPath: realWal))
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-12 * 60)], ofItemAtPath: realWal)
        try FileManager.default.createSymbolicLink(atPath: linkedConv, withDestinationPath: realConv)

        let transport = FakeTransport()
        let compactor = AntigravityCompactor(home: home, transport: transport)
        let sent = compactor.scan(now: now)
        #expect(sent.count == 1 && transport.requests.count == 1,
                "compactor fileTime must check resolvedPath + -wal for symlinked conversation DBs")
    }
}
