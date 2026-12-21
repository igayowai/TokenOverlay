import Foundation
import Testing
@testable import CodexTokenCore

/// AntigravityChecks.cs: its steps' protobuf metadata, a conversation's turns counted like the other capsules', the
/// window title to conversation lookup, the ring, and the quota answer. The auto-compaction checks are in
/// AntigravityCompactorTests. Left out: the drawn drafts and the dump of the PC's real conversations; the Windows
/// executable-path classification becomes the bundle-id check.
@Suite struct AntigravityChecks {
    // Protobuf pieces as Antigravity writes them.
    static func varint(_ v: UInt64) -> [UInt8] {
        var v = v, b: [UInt8] = []
        while v >= 0x80 { b.append(UInt8(truncatingIfNeeded: v | 0x80)); v >>= 7 }
        b.append(UInt8(v))
        return b
    }
    static func V(_ field: Int, _ v: Int64) -> [UInt8] { varint(UInt64(field << 3)) + varint(UInt64(bitPattern: v)) }
    static func L(_ field: Int, _ parts: [UInt8]...) -> [UInt8] {
        let body = parts.flatMap { $0 }
        return varint(UInt64(field << 3 | 2)) + varint(UInt64(body.count)) + body
    }
    static func S(_ field: Int, _ text: String) -> [UInt8] { L(field, Array(text.utf8)) }
    static func T(_ field: Int, _ ms: Int64) -> [UInt8] { L(field, V(1, ms / 1000), V(2, ms % 1000 * 1_000_000)) }
    static let B: Int64 = 1_795_000_000_000
    static func input(_ at: Int64) -> [UInt8] { T(1, B + at) }
    static func request(_ start: Int64, _ first: Int64, _ done: Int64, _ output: Int64, _ input: Int64, _ read: Int64, model: Int64 = 1669) -> [UInt8] {
        let usage = L(9, V(1, model), V(2, input), V(3, output), V(5, read), V(6, 24), S(7, "bot-x"), V(9, output / 2), V(10, output - output / 2))
        return T(1, B + start) + V(3, 2) + T(6, B + first) + T(7, B + done) + T(8, B + done) + usage
    }
    static func tool(_ start: Int64, _ done: Int64) -> [UInt8] { T(1, B + start) + V(3, 2) + L(4, S(1, "call_1"), S(2, "run_command")) + T(8, B + done) }

    // Turn 1, 0 → 8 s: two requests, 1 → 3 s (400 tokens) and 6 → 8 s (600), a tool between them ending at 5 s; each
    // waits 1 s for its first token. TPS 125; 모델 250; 생성 500. Turn 2, 20 → 23 s: one request (300 tokens). TPS 100,
    // 모델 150, 생성 300.
    static let steps: [AntigravityStep] = [
        AntigravityStep(index: 0, type: 14, metadata: input(0)),
        AntigravityStep(index: 1, type: 15, metadata: request(1000, 2000, 3000, 400, 100, 900)),
        AntigravityStep(index: 2, type: 132, metadata: tool(3000, 5000)),
        AntigravityStep(index: 3, type: 15, metadata: request(6000, 7000, 8000, 600, 100, 1900)),
        AntigravityStep(index: 4, type: 101, metadata: T(1, B + 8000) + V(3, 5)),
        AntigravityStep(index: 5, type: 14, metadata: input(20000)),
        AntigravityStep(index: 6, type: 15, metadata: request(21000, 22000, 23000, 300, 50, 2950)),
    ]
    static func named(_ e: Int64) -> String? { e == 1669 ? "gemini-flash-worker-agy" : nil }
    static func near(_ value: Double?, _ expected: Double) -> Bool { value.map { abs($0 - expected) < 0.01 } ?? false }

    @Test func protobufAndTurns() throws {
        #expect(AntigravityProto.time(Self.steps[1].metadata, 6) == Self.B + 2000)
        #expect(AntigravityProto.number(AntigravityProto.field(Self.steps[1].metadata, 9), 3) == 400)
        #expect(AntigravityProto.number([0xFF], 1) == nil && AntigravityProto.field([0x0A, 0x05, 0x01], 1).isEmpty)

        let idle = OpenCodeTurns.read(AntigravitySteps.rows(Self.steps, running: false, model: Self.named))
        let shown = try #require(idle.turn)
        #expect(shown.output == 300 && !shown.running && shown.state == "완료" && shown.seconds == 3)
        #expect(Self.near(shown.tokensPerSecond, 100) && Self.near(shown.modelTokensPerSecond, 150) && Self.near(shown.pureTokensPerSecond, 300))
        #expect(shown.model == "gemini-flash-worker-agy")
        #expect(idle.recent.count == 2 && idle.recent[0].output == 300 && idle.recent[1].output == 1000 && idle.recent[1].seconds == 8)
        #expect(Self.near(idle.recent[1].tokensPerSecond, 125) && Self.near(idle.recent[1].modelTokensPerSecond, 250)
                && Self.near(idle.recent[1].pureTokensPerSecond, 500) && idle.context == 3000,
                "a turn ends at its last step (the tool's end counts), not at the next input")
        let running = OpenCodeTurns.read(AntigravitySteps.rows(Self.steps, running: true, model: Self.named))
        #expect(running.turn?.output == 1000 && running.turn?.running == true && running.recent.count == 1)
        let generating = Array(Self.steps.prefix(6)) + [AntigravityStep(index: 6, type: 15, metadata: Self.T(1, Self.B + 21000) + Self.V(3, 1))]
        let still = OpenCodeTurns.read(AntigravitySteps.rows(generating, running: true, model: Self.named)).turn
        #expect(still?.output == 1000 && still?.running == true, "a request still generating (no end yet) adds nothing")
        #expect(AntigravitySteps.lastModel(Self.steps) == 1669 && AntigravitySteps.lastModel(Array(Self.steps.prefix(1))) == nil)
    }

    @Test func modelNames() {
        let display = AntigravityModels.display
        #expect(display("gemini-pro-orchestrator-g1-pro") == "Orchestrator (Argon)" && display("gemini-pro-orchestrator-neon") == "Orchestrator (Neon)")
        #expect(display("gemini-pro-orchestrator-g2") == "Orchestrator" && display("gemini-orchestrator") == "Orchestrator")
        #expect(display("gemini-4-argon-trial") == "Gemini 4 Argon" && display("gemini-4-argon") == "Gemini 4 Argon")
        #expect(display("gemini-4-hydrogen-tiered-high") == "Gemini 4 Hydrogen" && display("gemini-3.8-flash-low") == "Gemini 3.8 Flash")
        #expect(display("gemini-3.5-flash-lite") == "Gemini 3.5 Flash Lite" && display("gemini-3-flash-a") == "Gemini 3 Flash")
        #expect(display("claude-opus-5-5") == "Opus 5.5" && display("gemini-flash-worker-agy") == "Flash Worker" && display(nil) == nil)

        // An orchestrator request (1668) then worker requests (1669): all read as the picked Orchestrator (Argon).
        let mixed = Self.steps.map { s -> AntigravityStep in
            var s = s
            if s.index == 1 { s.metadata = Self.request(1000, 2000, 3000, 400, 100, 900, model: 1668) }
            return s
        }
        let namer = AntigravityModels.namer(mixed) { e in e == 1668 ? "gemini-pro-orchestrator-g1-pro" : e == 1669 ? "gemini-flash-worker-agy" : nil }
        #expect(namer(1669) == "Orchestrator (Argon)" && namer(1668) == "Orchestrator (Argon)" && namer(5) == nil)
        let recent = OpenCodeTurns.read(AntigravitySteps.rows(mixed, running: false, model: namer)).recent
        #expect(recent.count == 2 && recent[1].model == "Orchestrator (Argon)", "one model for the turn, no \"+\"")
    }

    @Test func windowTitles() {
        let matches = AntigravitySessionReader.titleMatches
        #expect(matches("긴 문서 요약 작업과 그림 정리하고 마무리...", "긴 문서 요약 작업과 그림 정리하고 마무리하기"))
        #expect(matches("짧은 제목", "짧은 제목") && !matches("짧은 제목", "짧은 제목 둘"))
        #expect(!matches("짧은...", "짧은") && !matches("...", "아무거나") && !matches("x", ""))
        #expect(AntigravitySessionReader.conversationTitle("Antigravity") == nil && AntigravitySessionReader.conversationTitle(" ") == nil
                && AntigravitySessionReader.conversationTitle("짧은 제목") == "짧은 제목")
        // From Antigravity 2.36 the window reads "<title> - <more>" cut as a whole to 25 characters and "...".
        func win(_ full: String) -> String {
            full.utf16.count > 25 ? String(decoding: Array(full.utf16.prefix(25)), as: UTF16.self) + "..." : full
        }
        func shows(_ title: String) -> Bool { matches(win(title + " - Antigravity"), title) }
        #expect(shows("그림 정리 작업 마무리") && shows("가나다라마바사아자차카타파하 일이삼사오육칠") && shows("가나다라마바사아자차카타파하 일이삼사오육칠팔"))
        #expect(shows("가나다라마바사아자차카타파하 일이삼사오육칠팔구") && shows("가나다라마바사아자차카타파하 일이삼사오육칠팔구십")
                && shows("가나다라마바사아자차카타파하 일이삼사오육칠팔구십 더 긴 제목"))
        #expect(matches("짧은 제목 - Antigravity", "짧은 제목"))
        #expect(!matches(win("그림 정리 작업 마무리 - Antigravity"), "그림 정리 작업")
                && !matches(win("그림 정리 작업 마무리 - Antigravity"), "그림 정리 작업 마무리하기")
                && !matches(win("그림 정리 작업 마무리 - Antigravity"), "그림 정리 작업 마무리 -"))
        #expect(AntigravitySessionReader.viewedAtIn("title:\"x\" last_user_view_time:{seconds:1795093541 nanos:440000000}") == 1_795_093_541_440)
        #expect(AntigravitySessionReader.viewedAtIn("last_user_view_time: { seconds: 12 }") == 12_000
                && AntigravitySessionReader.viewedAtIn("title:\"x\"") == nil)
    }

    static let gen = L(1, V(3, 1669), L(4, V(1, 1669), V(3, 10)), L(9, L(10, V(1, 3000), V(4, 512_000))), S(19, "gemini-flash-worker-agy"))

    @Test func genRows() {
        let model = AntigravitySessionReader.modelIn(Self.gen)
        #expect(model?.enumValue == 1669 && model?.name == "gemini-flash-worker-agy" && model?.budget == 512_000)
        let bare = AntigravitySessionReader.modelIn(Self.L(1, Self.V(3, 1417)))
        #expect(bare?.enumValue == 1417 && bare?.name == nil && bare?.budget == 0 && AntigravitySessionReader.modelIn([]) == nil)
        #expect(AntigravitySessionReader.contextIn(Self.gen) == 3000 && AntigravitySessionReader.contextIn(Self.L(1, Self.V(3, 1417))) == nil
                && AntigravitySessionReader.contextIn([]) == nil)
    }

    static func hex(_ b: [UInt8]) -> String { "X'" + b.map { String(format: "%02X", $0) }.joined() + "'" }
    static func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }
    static func stepsSQL(_ rows: [AntigravityStep]) -> String {
        rows.map { "insert into steps values (\($0.index), \($0.type), 3, \(hex($0.metadata)))" }.joined(separator: ";")
    }
    static func database(_ path: String, _ sql: String) throws {
        let db = try #require(AppSQLite.openForWriting(path))
        #expect(db.execute(sql), "fixture \((path as NSString).lastPathComponent)")
    }

    @Test func fixtureConversations() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-antigravity-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: home) }
        try FileManager.default.createDirectory(atPath: AppPaths.join(home, "conversations"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: AppPaths.join(home, "annotations"), withIntermediateDirectories: true)
        let longTitle = "긴 문서 요약 작업과 그림 정리하고 마무리하기까지 한 번에"
        let cut = String(decoding: Array(longTitle.utf16.prefix(25)), as: UTF16.self)
        let window = cut + "..."
        func summary(_ id: String, _ title: String, status: String = "CASCADE_RUN_STATUS_IDLE", source: String = "", agent: String = "",
                     parent: String = "", modified: String = "2026-12-05T00:00:00Z") -> String {
            "insert into conversation_summaries values (\(Self.q(id)), \(Self.q(title)), \(Self.q(status)), \(Self.q(source)), \(Self.q(agent)), \(Self.q(parent)), \(Self.q(modified)))"
        }
        let summaries = AppPaths.join(home, "conversation_summaries.db")
        let summarySQL: [String] = [
            "create table conversation_summaries (conversation_id text primary key, title text, status text, source text, agent_name text, parent_conversation_id text, last_modified_time text)",
            summary("conv-a", longTitle, modified: "2026-12-05T01:00:00Z"), summary("conv-old", cut + " 예전 것"),
            summary("conv-cli", longTitle, source: AntigravitySessionReader.cliSource, modified: "2026-12-05T09:00:00Z"),
            summary("conv-sub", longTitle, agent: "self", modified: "2026-12-05T09:00:00Z"), summary("conv-c", "짧은 제목"),
            summary("conv-d", "두 개"), summary("conv-e", "두 개"),
        ]
        try Self.database(summaries, summarySQL.joined(separator: ";"))
        try "title:\"x\" last_user_view_time:{seconds:1795000100 nanos:0}".write(toFile: AppPaths.join(home, "annotations", "conv-a.pbtxt"), atomically: true, encoding: .utf8)
        try "title:\"y\" last_user_view_time:{seconds:1795000000 nanos:0}".write(toFile: AppPaths.join(home, "annotations", "conv-old.pbtxt"), atomically: true, encoding: .utf8)
        let tables = "create table steps (idx integer primary key, step_type integer, status integer, metadata blob);"
            + "create table gen_metadata (idx integer primary key, data blob, size integer not null default 0)"
        let convA = AppPaths.join(home, "conversations", "conv-a.db")
        // The newest gen row carries the whole prompt; another model's id in it must not be read.
        let bigRow = Self.L(1, Self.V(3, 1669), Self.S(19, "wrong")) + Self.L(8, [UInt8](repeating: 0, count: 300_000))
        try Self.database(convA, [tables, Self.stepsSQL(Self.steps), "insert into gen_metadata (idx, data) values (1, \(Self.hex(Self.gen)))",
                                  "insert into gen_metadata (idx, data) values (2, \(Self.hex(bigRow)))"].joined(separator: ";"))
        // conv-c's only gen row for its model is a big one (≥256 KB): readContext still extracts its budget.
        let convC = AppPaths.join(home, "conversations", "conv-c.db")
        let cRow = Self.L(1, Self.V(3, 1417), Self.L(9, Self.L(10, Self.V(4, 256_000)))) + Self.L(8, [UInt8](repeating: 0, count: 300_000))
        try Self.database(convC, [tables, Self.stepsSQL([AntigravityStep(index: 0, type: 14, metadata: Self.input(0)),
                                                         AntigravityStep(index: 1, type: 15, metadata: Self.request(1000, 2000, 3000, 10, 10, 10, model: 1417))]),
                                  "insert into gen_metadata (idx, data) values (1, \(Self.hex(cRow)))"].joined(separator: ";"))

        let source = AntigravitySessionReader(home: home)
        let read = source.read(title: window)
        let snap = try #require(read.capsule)
        #expect(read.id == "conv-a" && read.error == nil && snap.app == .antigravity && snap.threadTitle == longTitle
                && snap.turn?.output == 300 && snap.turn?.running == false,
                "the window's cut title finds its conversation; CLI and sub-agent ones are left out; the one viewed last wins")
        let fill: Double = snap.contextFill ?? 0
        #expect(read.contextUsed == 3000 && read.contextWindow == 512_000 && snap.ringNote == "Flash Worker\n512K" && snap.history?.turns.count == 2)
        #expect(abs(fill - 3000.0 / 512_000.0) < 1e-12)
        let turn = try #require(snap.turn)
        #expect(AppText.fixed(turn.modelTokensPerSecond!, 2) == "150.00" && AppText.fixed(turn.pureTokensPerSecond!, 2) == "300.00"
                && AppText.fixed(turn.tokensPerSecond!, 2) == "100.00")
        #expect(source.read(windowTitle: window) == read, "unchanged files are not read again (the same capsule, its time too)")
        let short = source.read(title: "짧은 제목")
        #expect(short.id == "conv-c" && short.contextWindow == 256_000 && short.capsule?.ringNote == "256K"
                && short.capsule?.contextFill != nil && short.capsule?.turn?.output == 10)
        #expect(source.read(title: "두 개") == AppRead(id: nil, capsule: nil, error: "같은 제목의 Antigravity 대화가 여럿임"))
        #expect(source.read(title: "없는 제목").error == "현재 화면 제목과 일치하는 Antigravity 대화 없음")
        #expect(source.read(windowTitle: "Antigravity").error == "현재 화면 대화 확인 대기")

        try Self.database(summaries, "update conversation_summaries set status = 'CASCADE_RUN_STATUS_RUNNING' where conversation_id = 'conv-a'")
        let running = source.read(title: window).capsule?.turn
        #expect(running?.output == 1000 && running?.running == true, "the summary's status turns the conversation running")
        // A newer big gen row with its own count after the prompt: the ring follows it.
        let newer = Self.L(1, Self.V(3, 1669), Self.L(2, [UInt8](repeating: 0, count: 300_000)), Self.L(9, Self.L(10, Self.V(1, 45_000), Self.V(4, 512_000))))
        try Self.database(convA, "insert into gen_metadata (idx, data) values (3, \(Self.hex(newer)))")
        let s45 = source.read(title: window)
        let fill45: Double = s45.capsule?.contextFill ?? 0
        #expect(s45.contextUsed == 45_000 && s45.contextWindow == 512_000 && s45.capsule?.ringNote == "Flash Worker\n512K")
        #expect(abs(fill45 - 45_000.0 / 512_000.0) < 1e-12)

        // Just compacted: the newest step a checkpoint → "압축됨" (green) where the limit was; the next step ends it.
        try Self.database(summaries, "update conversation_summaries set status = 'CASCADE_RUN_STATUS_IDLE' where conversation_id = 'conv-a'")
        try Self.database(convA, Self.stepsSQL([AntigravityStep(index: 7, type: AntigravitySteps.checkpoint, metadata: Self.T(1, Self.B + 900_000))]))
        let done = source.read(title: window)
        #expect(done.capsule?.ringNote == "Flash Worker\n압축됨" && done.capsule?.ringNoteDone == true
                && done.capsule?.ringNoteAlert == false && done.contextWindow == 512_000)
        try Self.database(convA, Self.stepsSQL([AntigravityStep(index: 8, type: 14, metadata: Self.input(960_000))]))
        let after = source.read(title: window).capsule
        #expect(after?.ringNote == "Flash Worker\n512K" && after?.ringNoteDone == false, "the next step after the checkpoint brings the limit back")

        // No window title readable (Mac only): the app conversation modified last; CLI and sub-agent ones left out.
        #expect(AntigravitySessionReader(home: home).read(windowTitle: nil).id == "conv-a")
        // Paseo's agy CLI conversations by id.
        #expect(AntigravitySessionReader(home: home).read(id: "conv-c", title: nil, running: false).capsule?.threadTitle == "짧은 제목")
        #expect(AntigravitySessionReader(home: AppPaths.join(home, "none")).read(title: "x").error == "Antigravity 기록 파일 없음")
        #expect(source.read(id: "missing", title: "x", running: false).error == "Antigravity 대화 기록 파일 없음")
    }

    @Test func quotaAnswerAndHub() throws {
        let json = #"{"response":{"groups":[{"displayName":"Claude and GPT models","buckets":[{"window":"5h","remainingFraction":0.1}]},"#
            + #"{"displayName":"Gemini Models","buckets":[{"bucketId":"gemini-weekly","window":"weekly","remainingFraction":0.98,"resetTime":"2026-12-10T03:00:00Z"},"#
            + #"{"bucketId":"gemini-5h","window":"5h","resetTime":"2026-12-05T08:00:00.123456789Z"}]}]}}"#
        let reading = try #require(AntigravityQuota.parse(json))
        #expect(reading.week?.left == 0.98 && reading.week?.resetsAt == DeepSeekRateSource.parseDate("2026-12-10T03:00:00Z"))
        #expect(reading.fiveHours?.left == 0 && reading.fiveHours?.resetsAt != nil, "a bucket with nothing left has no share: 0")
        #expect(AntigravityQuota.parse(#"{"response":{"groups":[]}}"#) == nil && AntigravityQuota.parse("nope") == nil)
        #expect(AntigravityQuota.parse(#"{"response":{"groups":[{"displayName":"Gemini Models","buckets":[]}]}}"#) == nil, "empty Gemini buckets must not succeed")
        #expect(AntigravityQuota.parse(#"{"response":{"groups":[{"displayName":"gemini","buckets":[{"window":"5h","remainingFraction":1.5}]}]}}"#)?.fiveHours?.left == 1)

        let home = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-agy-hub-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: home) }
        try FileManager.default.createDirectory(atPath: AppPaths.join(home, "daemon"), withIntermediateDirectories: true)
        try #"{"pid":1,"httpPort":1111,"csrfToken":"old"}"#.write(toFile: AppPaths.join(home, "daemon", "hub_1.json"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: AppPaths.join(home, "daemon", "hub_1.json"))
        try #"{"pid":2,"httpsPort":2,"httpPort":49155,"lsVersion":"2.38.0","csrfToken":"made-up"}"#
            .write(toFile: AppPaths.join(home, "daemon", "hub_2.json"), atomically: true, encoding: .utf8)
        let hub = AntigravityQuota.hub(home: home)
        #expect(hub?.port == 49155 && hub?.token == "made-up", "the newest hub file")
        #expect(AntigravityQuota.hub(home: AppPaths.join(home, "none")) == nil)
        // AntigravityQuota.read sends a request to the local server; it is not called here.
    }

    @Test func quotaParseCLI() throws {
        let normal = #"{"conversation_id":"","status":"SUCCESS","command":{"name":"usage","data":{"groups":["#
            + #"{"name":"Claude and GPT models","buckets":[{"id":"claude-5h","window":"5h","remaining_fraction":0.1,"reset_time":"2026-12-13T10:00:00Z"}]},"#
            + #"{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.976,"reset_time":"2026-12-20T06:46:54Z"},"#
            + #"{"id":"gemini-5h","window":"5h","remaining_fraction":0.930,"reset_time":"2026-12-13T11:38:54Z"}]}]}}}"#
        let reading = try #require(AntigravityQuota.parseCLI(normal))
        #expect(reading.week?.left == 0.976 && reading.week?.resetsAt == DeepSeekRateSource.parseDate("2026-12-20T06:46:54Z"))
        #expect(reading.fiveHours?.left == 0.930 && reading.fiveHours?.resetsAt == DeepSeekRateSource.parseDate("2026-12-13T11:38:54Z"))

        let zeroAndNoReset = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":["#
            + #"{"name":"Gemini Models","buckets":[{"id":"gemini-5h","window":"5h"},{"id":"gemini-weekly","window":"weekly","remaining_fraction":1.5}]}]}}}"#
        let edge = try #require(AntigravityQuota.parseCLI(zeroAndNoReset))
        #expect(edge.fiveHours?.left == 0 && edge.fiveHours?.resetsAt == nil)
        #expect(edge.week?.left == 1 && edge.week?.resetsAt == nil)

        let failedStatus = #"{"status":"ERROR","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"5h","remaining_fraction":0.5}]}]}}}"#
        #expect(AntigravityQuota.parseCLI(failedStatus) == nil)

        let emptyBuckets = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[]}]}}}"#
        #expect(AntigravityQuota.parseCLI(emptyBuckets) == nil)

        let noisy = "WARN: telemetry disabled\n" + normal + "\ncompleted in 1.2s\n"
        let extracted = try #require(AntigravityQuota.parseCLI(noisy))
        #expect(extracted == reading)

        #expect(AntigravityQuota.parseCLI("not json at all") == nil)
        #expect(AntigravityQuota.parseCLI("{broken json") == nil)
    }

    @Test func quotaWorkedRecently() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-agy-recent-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: root) }
        let appHome = AppPaths.join(root, "app")
        let cliHome = AppPaths.join(root, "cli")
        try FileManager.default.createDirectory(atPath: appHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: cliHome, withIntermediateDirectories: true)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let recent = now.addingTimeInterval(-30)
        let stale = now.addingTimeInterval(-600)

        func touch(_ path: String, at date: Date) throws {
            try Data("x".utf8).write(to: URL(fileURLWithPath: path))
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
        }

        // Empty directories → false.
        #expect(!AntigravityQuota.workedRecently(now: now, appHome: appHome, cliHome: cliHome))

        // Only recent -shm files must be ignored (SQLite reads can update -shm).
        try touch(AppPaths.join(cliHome, "conversation_summaries.db-shm"), at: recent)
        try touch(AppPaths.join(appHome, "conversation_summaries.db-shm"), at: recent)
        #expect(!AntigravityQuota.workedRecently(now: now, appHome: appHome, cliHome: cliHome))

        // Stale watched files → false.
        let cliWal = AppPaths.join(cliHome, "conversation_summaries.db-wal")
        let cliProto = AppPaths.join(cliHome, "jetbox_summaries_proto.pb")
        let appProto = AppPaths.join(appHome, "agyhub_summaries_proto.pb")
        try touch(cliWal, at: stale)
        try touch(cliProto, at: stale)
        try touch(appProto, at: stale)
        #expect(!AntigravityQuota.workedRecently(now: now, appHome: appHome, cliHome: cliHome))

        // Recent conversation_summaries.db-wal → true.
        try touch(cliWal, at: recent)
        #expect(AntigravityQuota.workedRecently(now: now, appHome: appHome, cliHome: cliHome))

        // Reset wal to stale; recent jetbox_summaries_proto.pb → true.
        try touch(cliWal, at: stale)
        try touch(cliProto, at: recent)
        #expect(AntigravityQuota.workedRecently(now: now, appHome: appHome, cliHome: cliHome))

        // Reset cli proto to stale; recent agyhub_summaries_proto.pb → true.
        try touch(cliProto, at: stale)
        try touch(appProto, at: recent)
        #expect(AntigravityQuota.workedRecently(now: now, appHome: appHome, cliHome: cliHome))

        // Far-future mtime (clock skew/corrupted stamp) must not look active.
        try touch(appProto, at: now.addingTimeInterval(3600))
        #expect(!AntigravityQuota.workedRecently(now: now, appHome: appHome, cliHome: cliHome))
    }

    @Test func quotaFindCLI() throws {
        final class ScopedFileManager: FileManager {
            let root: String
            init(root: String) { self.root = root }
            override func isExecutableFile(atPath path: String) -> Bool {
                path.hasPrefix(root + "/") && super.isExecutableFile(atPath: path)
            }
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-agy-bin-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        let agy = AppPaths.join(dir, "agy")
        try "#!/bin/sh\nexit 0\n".write(toFile: agy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agy)

        let fm = ScopedFileManager(root: dir)
        #expect(AntigravityQuota.findCLI(fileManager: fm, environment: ["PATH": "/nonexistent:\(dir)"]) == agy)
        #expect(AntigravityQuota.findCLI(fileManager: fm, environment: ["PATH": "/nonexistent"]) == nil)
    }

    @Test func quotaReadCLIFallback() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-agy-cli-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: root) }
        let emptyHome = AppPaths.join(root, "home")
        try FileManager.default.createDirectory(atPath: emptyHome, withIntermediateDirectories: true)

        let okScript = AppPaths.join(root, "agy-ok")
        let payload = #"{"conversation_id":"","status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.976,"reset_time":"2026-12-20T06:46:54Z"},{"id":"gemini-5h","window":"5h","remaining_fraction":0.930,"reset_time":"2026-12-13T11:38:54Z"}]}]}}}"#
        try "#!/bin/sh\nprintf '%s\\n' '\(payload)'\n".write(toFile: okScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: okScript)

        let reading = try #require(await AntigravityQuota.read(home: emptyHome, cli: okScript, allowCLI: true))
        #expect(reading.week?.left == 0.976 && reading.fiveHours?.left == 0.930)

        let failScript = AppPaths.join(root, "agy-fail")
        try "#!/bin/sh\nexit 1\n".write(toFile: failScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failScript)
        #expect(await AntigravityQuota.read(home: emptyHome, cli: failScript, allowCLI: true) == nil)

        #expect(await AntigravityQuota.read(home: emptyHome, cli: okScript, allowCLI: false) == nil)

        // Timeout returns nil promptly without leaking or hanging on stdout.
        let slowScript = AppPaths.join(root, "agy-slow")
        try "#!/bin/sh\nsleep 10\n".write(toFile: slowScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slowScript)
        #expect(AntigravityQuota.readCLI(cli: slowScript, timeout: 0.2) == nil)
    }

    @Test func largeNewestGenRowModelAndTitleProbeRefresh() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-agy-biggen-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: home) }
        try FileManager.default.createDirectory(atPath: AppPaths.join(home, "conversations"), withIntermediateDirectories: true)

        let summaries = AppPaths.join(home, "conversation_summaries.db")
        try Self.database(summaries,
                          "create table conversation_summaries (conversation_id text primary key, title text, status text, source text, agent_name text, parent_conversation_id text, last_modified_time text);"
                          + "insert into conversation_summaries values ('conv-big', '초기 제목', 'CASCADE_RUN_STATUS_IDLE', '', '', '', '2026-12-05T00:00:00Z');")

        let conv = AppPaths.join(home, "conversations", "conv-big.db")
        let bigGen = Self.L(1, Self.V(3, 1777), Self.L(9, Self.L(10, Self.V(1, 120_000), Self.V(4, 1_000_000))), Self.S(19, "gemini-4-neon"))
            + Self.L(8, [UInt8](repeating: 0, count: 300_000))
        try Self.database(conv,
                          "create table steps (idx integer primary key, step_type integer, status integer, metadata blob);"
                          + "create table gen_metadata (idx integer primary key, data blob);"
                          + Self.stepsSQL([
                              AntigravityStep(index: 0, type: 14, metadata: Self.input(0)),
                              AntigravityStep(index: 1, type: 15, metadata: Self.request(1000, 2000, 3000, 200, 50, 950, model: 1777)),
                          ])
                          + ";insert into gen_metadata (idx, data) values (1, \(Self.hex(bigGen)));")

        let reader = AntigravitySessionReader(home: home)
        let first = reader.read(id: "conv-big", title: "초기 제목", running: false)
        #expect(first.contextUsed == 120_000 && first.contextWindow == 1_000_000)
        #expect(first.capsule?.ringNote == "Gemini 4 Neon\n1M")
        #expect(first.capsule?.threadTitle == "초기 제목")

        // Without touching conversations/conv-big.db, updating only the title refreshes threadTitle.
        try Self.database(summaries, "update conversation_summaries set title = '갱신된 제목' where conversation_id = 'conv-big'")
        let renamed = reader.read(id: "conv-big", title: nil, running: false)
        #expect(renamed.capsule?.threadTitle == "갱신된 제목")
        #expect(renamed.capsule?.ringNote == "Gemini 4 Neon\n1M")
    }

    @Test func symlinkedConversationDatabaseTracksResolvedWalStamp() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-agy-symwal-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: root) }
        let backing = AppPaths.join(root, "backing")
        let home = AppPaths.join(root, "home")
        try FileManager.default.createDirectory(atPath: backing, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: AppPaths.join(home, "conversations"), withIntermediateDirectories: true)

        let realConv = AppPaths.join(backing, "conv-sym.db")
        let linkedConv = AppPaths.join(home, "conversations", "conv-sym.db")

        let writer = try #require(AppSQLite.openForWriting(realConv))
        #expect(writer.execute("pragma journal_mode=WAL; pragma wal_autocheckpoint=0;"))
        #expect(writer.execute(
            "create table steps (idx integer primary key, step_type integer, status integer, metadata blob);"
            + "create table gen_metadata (idx integer primary key, data blob);"
            + Self.stepsSQL([
                AntigravityStep(index: 0, type: 14, metadata: Self.input(0)),
                AntigravityStep(index: 1, type: 15, metadata: Self.request(1000, 2000, 3000, 200, 50, 950)),
            ])
        ))
        // Symlink only the .db file (not the -wal file); SQLite puts the WAL next to the resolved backing file.
        try FileManager.default.createSymbolicLink(atPath: linkedConv, withDestinationPath: realConv)
        #expect(FileManager.default.fileExists(atPath: realConv + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: linkedConv + "-wal"))

        let reader = AntigravitySessionReader(home: home)
        let first = reader.read(id: "conv-sym", title: "심볼릭 WAL", running: false)
        #expect(first.capsule?.turn?.output == 200)

        // Append a second turn strictly into the backing WAL without checkpointing the main .db file.
        #expect(writer.execute(Self.stepsSQL([
            AntigravityStep(index: 2, type: 14, metadata: Self.input(10_000)),
            AntigravityStep(index: 3, type: 15, metadata: Self.request(11_000, 12_000, 13_000, 444, 300, 1000)),
        ])))
        let second = reader.read(id: "conv-sym", title: "심볼릭 WAL", running: false)
        #expect(second.capsule?.turn?.output == 444 && second.capsule?.history?.turns.count == 2,
                "symlinked conversation DB must track resolvedPath + -wal stamp so WAL writes invalidate the cache")
    }

    @Test func bundleIdentity() {
        #expect(HostApp.antigravity.bundleID == "com.google.antigravity" && HostApp.paseo.bundleID == "sh.paseo.desktop"
                && HostApp.openCode.bundleID == "ai.opencode.desktop" && HostApp.deepSeekHarness.bundleID == "com.deepseek.dsh")
    }

    @Test func summariesStampCacheHitsAndInvalidatesOnChangeOrDeletion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-agy-sumcache-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createDirectory(atPath: AppPaths.join(root, "conversations"), withIntermediateDirectories: true)

        let summariesPath = AppPaths.join(root, "conversation_summaries.db")
        let convPath = AppPaths.join(root, "conversations", "c-cache.db")

        let sumDB = try #require(AppSQLite.openForWriting(summariesPath))
        #expect(sumDB.execute("pragma journal_mode=WAL; pragma wal_autocheckpoint=0;"))
        #expect(sumDB.execute(
            "create table conversation_summaries (conversation_id text primary key, title text, status text, source text, agent_name text, parent_conversation_id text, last_modified_time integer);"
            + "insert into conversation_summaries values ('c-cache', '캐시 대화', 'CASCADE_RUN_STATUS_IDLE', 'APP', '', '', 100);"
        ))

        let convDB = try #require(AppSQLite.openForWriting(convPath))
        #expect(convDB.execute(
            "create table steps (idx integer primary key, step_type integer, status integer, metadata blob);"
            + "create table gen_metadata (idx integer primary key, data blob);"
            + Self.stepsSQL([
                AntigravityStep(index: 0, type: 14, metadata: Self.input(0)),
                AntigravityStep(index: 1, type: 15, metadata: Self.request(1000, 2000, 3000, 150, 40, 800)),
            ])
        ))

        let reader = AntigravitySessionReader(home: root)

        // 1. read(id:title:running:) hits cache on unchanged DB/WAL.
        let id1 = reader.read(id: "c-cache", title: nil, running: false)
        #expect(id1.capsule?.threadTitle == "캐시 대화" && id1.capsule?.turn?.running == false)
        #expect(reader.summaryQueryCount == 1)
        let id2 = reader.read(id: "c-cache", title: nil, running: false)
        #expect(id2.capsule?.threadTitle == "캐시 대화")
        #expect(reader.summaryQueryCount == 1, "unchanged summaries DB/WAL must reuse cached (listedTitle, status)")

        // 2. read(title:) hits cache on unchanged DB/WAL.
        let t1 = reader.read(title: "캐시 대화")
        #expect(t1.id == "c-cache" && reader.summaryQueryCount == 2)
        let t2 = reader.read(title: "캐시 대화")
        #expect(t2.id == "c-cache" && reader.summaryQueryCount == 2, "unchanged summaries DB/WAL must reuse conversations() result")

        // 3. readMostRecent() hits cache on unchanged DB/WAL.
        let r1 = reader.read(windowTitle: nil)
        #expect(r1.id == "c-cache" && reader.summaryQueryCount == 3)
        let r2 = reader.read(windowTitle: nil)
        #expect(r2.id == "c-cache" && reader.summaryQueryCount == 3, "unchanged summaries DB/WAL must reuse readMostRecent() result")

        // 4. Updating summaries in WAL invalidates all three caches.
        #expect(sumDB.execute("update conversation_summaries set title = '갱신된 대화', status = 'CASCADE_RUN_STATUS_RUNNING', last_modified_time = 200 where conversation_id = 'c-cache';"))
        let id3 = reader.read(id: "c-cache", title: nil, running: false)
        #expect(id3.capsule?.threadTitle == "갱신된 대화" && id3.capsule?.turn?.running == true)
        #expect(reader.summaryQueryCount == 4)

        let t3 = reader.read(title: "갱신된 대화")
        #expect(t3.id == "c-cache" && reader.summaryQueryCount == 5)

        let r3 = reader.read(windowTitle: nil)
        #expect(r3.id == "c-cache" && reader.visibleTitle == "갱신된 대화" && reader.summaryQueryCount == 6)

        // 5. Deleting conversation_summaries.db invalidates caches immediately.
        try FileManager.default.removeItem(atPath: summariesPath)
        let deletedTitle = reader.read(title: "갱신된 대화")
        #expect(deletedTitle.capsule == nil && deletedTitle.error == "Antigravity 기록 파일 없음")
        let deletedRecent = reader.read(windowTitle: nil)
        #expect(deletedRecent.capsule == nil && deletedRecent.error == "Antigravity 기록 파일 없음")
        let deletedByID = reader.read(id: "c-cache", title: "폴백 제목", running: false)
        #expect(deletedByID.capsule?.threadTitle == "폴백 제목" && deletedByID.capsule?.turn?.running == false)
    }

    @Test func summariesCacheDetectsSameSizeMtimeReplacementAndExpiresEmptyResults() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-agy-m10-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createDirectory(atPath: AppPaths.join(root, "conversations"), withIntermediateDirectories: true)

        let summariesPath = AppPaths.join(root, "conversation_summaries.db")
        let stagingPath = AppPaths.join(root, "replacement.db")
        let convPath = AppPaths.join(root, "conversations", "c-swap.db")

        let convDB = try #require(AppSQLite.openForWriting(convPath))
        #expect(convDB.execute(
            "create table steps (idx integer primary key, step_type integer, status integer, metadata blob);"
            + "create table gen_metadata (idx integer primary key, data blob);"
            + Self.stepsSQL([
                AntigravityStep(index: 0, type: 14, metadata: Self.input(0)),
                AntigravityStep(index: 1, type: 15, metadata: Self.request(1000, 2000, 3000, 150, 40, 800)),
            ])
        ))

        let schema = "create table conversation_summaries (conversation_id text primary key, title text, status text, source text, agent_name text, parent_conversation_id text, last_modified_time integer);"
        let fixedMtime = Date(timeIntervalSince1970: 1_800_000_000)

        // 1. Write DB #1 (title 'AAAA'), read it, then replace with DB #2 (title 'BBBB') having IDENTICAL size and mtime but different inode.
        try Self.database(summariesPath, schema + "insert into conversation_summaries values ('c-swap', 'AAAA', 'CASCADE_RUN_STATUS_IDLE', 'APP', '', '', 100);")
        try FileManager.default.setAttributes([.modificationDate: fixedMtime], ofItemAtPath: summariesPath)

        var nowTick: TimeInterval = 100.0
        let reader = AntigravitySessionReader(home: root, clock: { nowTick })
        let first = reader.read(id: "c-swap", title: nil, running: false)
        #expect(first.capsule?.threadTitle == "AAAA" && reader.summaryQueryCount == 1)

        try Self.database(stagingPath, schema + "insert into conversation_summaries values ('c-swap', 'BBBB', 'CASCADE_RUN_STATUS_IDLE', 'APP', '', '', 100);")
        try FileManager.default.setAttributes([.modificationDate: fixedMtime], ofItemAtPath: stagingPath)
        #expect(AppFileStamp.of(summariesPath) == AppFileStamp.of(stagingPath),
                "precondition: replacement DB has identical size and mtime")
        #expect(rename(stagingPath, summariesPath) == 0)

        let afterSwap = reader.read(id: "c-swap", title: nil, running: false)
        #expect(afterSwap.capsule?.threadTitle == "BBBB" && reader.summaryQueryCount == 2,
                "replacing summaries DB with identical size/mtime on a new inode must invalidate cache")

        // 2. Empty results must only be cached up to emptySummaryCacheTTL (2.0 s).
        let miss1 = reader.read(title: "존재하지 않는 대화")
        #expect(miss1.capsule == nil && reader.summaryQueryCount == 3)
        nowTick = 101.0
        let miss2 = reader.read(title: "존재하지 않는 대화")
        #expect(miss2.capsule == nil && reader.summaryQueryCount == 3, "within 2s TTL empty result reuses cache")
        nowTick = 102.5
        let miss3 = reader.read(title: "존재하지 않는 대화")
        #expect(miss3.capsule == nil && reader.summaryQueryCount == 4, "after 2s TTL empty result must re-query")

        // Same TTL behavior for read(id:) miss and readMostRecent() empty table.
        let idMiss1 = reader.read(id: "c-swap", title: "x", running: false)
        _ = idMiss1
        let uncachedID1 = reader.read(id: "missing-id", title: nil, running: false)
        #expect(uncachedID1.capsule == nil && reader.summaryQueryCount == 5)
        nowTick = 103.5
        _ = reader.read(id: "missing-id", title: nil, running: false)
        #expect(reader.summaryQueryCount == 5)
        nowTick = 105.0
        _ = reader.read(id: "missing-id", title: nil, running: false)
        #expect(reader.summaryQueryCount == 6, "empty read(id:) summary result expires after 2s TTL")
    }

    @Test func modelEffortExtraction() {
        #expect(AntigravityModels.effort(label: "Gemini Neon (High)", id: nil) == "high")
        #expect(AntigravityModels.effort(label: "Gemini 4 Neon (XHigh)", id: "gemini-4-neon") == "xhigh")
        #expect(AntigravityModels.effort(label: "Gemini Helium (Medium)", id: nil) == "medium")
        #expect(AntigravityModels.effort(label: "Orchestrator (Neon)", id: nil) == nil)
        #expect(AntigravityModels.effort(label: "Orchestrator (Neon)", id: "gemini-pro-orchestrator-neon") == nil)
        #expect(AntigravityModels.effort(label: nil, id: "gemini-4-hydrogen-tiered-high") == "high")
        #expect(AntigravityModels.effort(label: nil, id: "gemini-3.8-flash-low") == "low")
        #expect(AntigravityModels.effort(label: nil, id: "gemini-4-argon-trial") == nil)
        #expect(AntigravityModels.effort(label: nil, id: "gemini-3-flash-a") == nil)
        #expect(AntigravityModels.effort(label: "Orchestrator (Neon)", id: "gemini-4-hydrogen-tiered-high") == "high")

        let labeledGen = Self.L(1, Self.V(3, 2001), Self.L(9, Self.L(10, Self.V(1, 3000), Self.V(4, 512_000))),
                                Self.S(19, "gemini-4-neon"), Self.S(21, "Gemini Neon (High)"))
        let parsed = AntigravitySessionReader.modelIn(labeledGen)
        #expect(parsed?.enumValue == 2001 && parsed?.name == "gemini-4-neon" && parsed?.effort == "high" && parsed?.budget == 512_000)
        #expect(AntigravitySessionReader.modelIn(Self.gen)?.effort == nil)
    }

    @Test func ringNoteIncludesEffortAndUpdatesOnEnumChangeAndCompaction() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-agy-effort-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: home) }
        try FileManager.default.createDirectory(atPath: AppPaths.join(home, "conversations"), withIntermediateDirectories: true)

        let summaries = AppPaths.join(home, "conversation_summaries.db")
        try Self.database(summaries,
                          "create table conversation_summaries (conversation_id text primary key, title text, status text, source text, agent_name text, parent_conversation_id text, last_modified_time text);"
                          + "insert into conversation_summaries values ('conv-eff', '추론 레벨', 'CASCADE_RUN_STATUS_IDLE', '', '', '', '2026-12-05T00:00:00Z');")

        let conv = AppPaths.join(home, "conversations", "conv-eff.db")
        let genXHigh = Self.L(1, Self.V(3, 2001), Self.L(9, Self.L(10, Self.V(1, 10_000), Self.V(4, 512_000))),
                              Self.S(19, "gemini-4-neon"), Self.S(21, "Gemini 4 Neon (XHigh)"))
        try Self.database(conv,
                          "create table steps (idx integer primary key, step_type integer, status integer, metadata blob);"
                          + "create table gen_metadata (idx integer primary key, data blob);"
                          + Self.stepsSQL([
                              AntigravityStep(index: 0, type: 14, metadata: Self.input(0)),
                              AntigravityStep(index: 1, type: 15, metadata: Self.request(1000, 2000, 3000, 200, 50, 950, model: 2001)),
                          ])
                          + ";insert into gen_metadata (idx, data) values (1, \(Self.hex(genXHigh)));")

        let reader = AntigravitySessionReader(home: home)
        let first = reader.read(title: "추론 레벨")
        #expect(first.capsule?.ringNote == "Gemini 4 Neon\n512K\n(xhigh)")
        #expect(first.capsule?.turn?.reasoningEffort == "xhigh")

        // Switch model enum from XHigh (2001) to High (2002): ringNote and reasoningEffort follow the latest enum.
        let genHigh = Self.L(1, Self.V(3, 2002), Self.L(9, Self.L(10, Self.V(1, 20_000), Self.V(4, 512_000))),
                             Self.S(19, "gemini-4-neon"), Self.S(21, "Gemini Neon (High)"))
        try Self.database(conv,
                          Self.stepsSQL([
                              AntigravityStep(index: 2, type: 14, metadata: Self.input(10_000)),
                              AntigravityStep(index: 3, type: 15, metadata: Self.request(11_000, 12_000, 13_000, 300, 60, 1940, model: 2002)),
                          ])
                          + ";insert into gen_metadata (idx, data) values (2, \(Self.hex(genHigh)));")
        let switched = reader.read(title: "추론 레벨")
        #expect(switched.capsule?.ringNote == "Gemini 4 Neon\n512K\n(high)")
        #expect(switched.capsule?.turn?.reasoningEffort == "high")

        // Compacted checkpoint preserves the effort line under "압축됨".
        try Self.database(conv, Self.stepsSQL([
            AntigravityStep(index: 4, type: AntigravitySteps.checkpoint, metadata: Self.T(1, Self.B + 20_000)),
        ]))
        let compacted = reader.read(title: "추론 레벨")
        #expect(compacted.capsule?.ringNote == "Gemini 4 Neon\n압축됨\n(high)")
        #expect(compacted.capsule?.ringNoteDone == true)
        #expect(compacted.capsule?.turn?.reasoningEffort == "high")
    }
}
