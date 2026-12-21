import Foundation
import Testing
import zlib
@testable import CodexTokenCore

/// OpenCodeChecks.cs: turns cut from OpenCode's message rows, their three rates and the context ring, read from a
/// made-up database through the system SQLite the way the real one is. The presentation check (#17) is the drawing
/// group's; its numbers are checked here as the "0.00" texts the capsule shows.
@Suite struct OpenCodeChecks {
    static func near(_ value: Double?, _ expected: Double) -> Bool { value.map { abs($0 - expected) < 0.01 } ?? false }

    final class Rows {
        var seq: Int64 = 0
        func message(_ type: String, _ at: Int64, _ outcome: String? = nil) -> OpenCodeRow {
            seq += 1
            return OpenCodeRow(seq: seq, type: type, at: at, outcome: outcome)
        }
        func request(_ created: Int64, _ first: Int64?, _ completed: Int64?, _ output: Int64, _ reasoning: Int64, input: Int64 = 100,
                     read: Int64 = 900, write: Int64 = 0, provider: String = "opencode-go", model: String = "deepseek-v4.1-flash",
                     streamed: Int64? = nil, variant: String? = nil) -> OpenCodeRow {
            seq += 1
            return OpenCodeRow(seq: seq, type: "assistant", at: created, created: created, firstToken: first, completed: completed,
                               input: input, output: output, reasoning: reasoning, cacheRead: read, cacheWrite: write,
                               provider: provider, model: model, outcome: nil, streamed: streamed, variant: variant)
        }
    }

    // Turn 1, 0 → 10 s: two requests, answers in 1 → 3 s and 6 → 8 s, each waiting 1 s for its first piece; each step
    // then runs its tools for 0.5 s. Output 300 + 100 reasoning and 500 + 100: 1000 tokens. TPS 100, 모델 250, 생성 500.
    static func turn1(_ r: Rows) -> [OpenCodeRow] {
        [r.message("user", 0), r.request(1000, 2000, 3500, 300, 100, streamed: 3000),
         r.request(6000, 7000, 8500, 500, 100, read: 1900, streamed: 8000), r.message("idle", 10_000, "succeeded")]
    }

    @Test func aTurnsThreeRates() {
        let one = OpenCodeTurns.read(Self.turn1(Rows()))
        let t = one.turn!
        #expect(t.output == 1000 && t.input == 3000 && t.cached == 2800 && !t.running && t.state == "완료" && t.modelRequests == 2)
        #expect(Self.near(t.seconds, 10) && Self.near(t.tokensPerSecond, 100) && Self.near(t.modelTokensPerSecond, 250)
                && Self.near(t.pureTokensPerSecond, 500))
        let r = Rows()
        let older = OpenCodeTurns.read([r.message("user", 0), r.request(1000, 2000, 4000, 200, 0), r.message("idle", 5000, "succeeded")])
        #expect(Self.near(older.turn?.modelTokensPerSecond, 200 / 3.0) && Self.near(older.turn?.pureTokensPerSecond, 100),
                "a step with no streamed time counts to its completed time")
        #expect(one.context == 2000 && one.provider == "opencode-go" && one.model == "deepseek-v4.1-flash" && t.model == "deepseek-v4.1-flash")
    }

    @Test func runningTurnsAndOutcomes() {
        let r = Rows()
        let turn1 = Self.turn1(r)
        let running = turn1 + [r.message("user", 20_000), r.request(21_000, 22_000, nil, 50, 0, read: 5000)]
        let two = OpenCodeTurns.read(running)
        #expect(two.turn?.output == 1000 && two.turn?.running == true && Self.near(two.turn?.seconds, 10) && two.recent.count == 1,
                "while a turn runs the last finished one stays on screen, marked running")
        #expect(two.context == 2000, "a request still streaming does not move the context yet")

        let f = Rows()
        let first = OpenCodeTurns.read([f.message("user", 0), f.request(1000, 2000, nil, 10, 0)])
        #expect(first.turn?.running == true && first.turn?.seconds == nil, "a first turn still running waits for its end")

        let steered = Array(turn1.prefix(2)) + [r.message("synthetic", 4000), r.message("user", 4500), r.request(5000, 5500, 7000, 200, 0),
                                                r.message("idle", 9000, "interrupted")]
        let three = OpenCodeTurns.read(steered)
        #expect(three.turn?.output == 600 && three.turn?.state == "중단" && three.turn?.modelRequests == 2
                && Self.near(three.turn?.seconds, 9) && three.recent.count == 1,
                "messages inside a turn do not start another; an interrupted turn reads 중단")
        #expect(OpenCodeTurns.read(Array(turn1.prefix(3)) + [r.message("idle", 10_000, "failed")]).turn?.state == "오류")

        let later = running + [r.request(23_000, 23_500, 25_000, 300, 0, read: 9000, write: 30_000), r.message("idle", 30_000, "succeeded")]
        let four = OpenCodeTurns.read(later)
        #expect(four.recent.count == 2 && four.recent[0].output == 300 && four.recent[1].output == 1000
                && four.turn?.running == false && four.turn?.output == 300,
                "recent turns newest first; a request that never completed adds nothing")
        #expect(four.recent[0].restored && !four.recent[1].restored)
        let alone = Rows()
        #expect(OpenCodeTurns.read([alone.request(0, 500, 1000, 10, 0)]).turn?.running == true,
                "a request with no message before it opens a turn of its own")
    }

    @Test func blankInterruptedTurnsArePassedOver() {
        let r = Rows()
        let turn1 = Self.turn1(r)
        let blank = turn1 + [r.message("user", 20_000), r.request(20_100, 22_000, 27_000, 0, 0, input: 0, read: 0),
                             r.message("idle", 27_000, "interrupted")]
        let skipped = OpenCodeTurns.read(blank)
        let skippedRunning = OpenCodeTurns.read(blank + [r.message("user", 30_000), r.request(30_100, 31_000, nil, 10, 0)])
        #expect(skipped.turn?.output == 1000 && skipped.turn?.state == "완료" && skipped.turn?.running == false && skipped.recent.count == 1
                && skippedRunning.turn?.output == 1000 && skippedRunning.turn?.running == true && skippedRunning.recent.count == 1)
        let only = OpenCodeTurns.read(Array(blank.dropFirst(4)))
        #expect(only.turn?.state == "중단" && only.turn?.output == 0, "only that turn: still shown")
        let steered = Array(turn1.prefix(2)) + [r.message("synthetic", 4000), r.message("user", 4500), r.request(5000, 5500, 7000, 200, 0),
                                                r.message("idle", 9000, "interrupted")]
        #expect(OpenCodeTurns.read(steered).recent.count == 1, "an interrupted turn with tokens stays")
    }

    /// The Windows helpers the readers use (ModelNames.Short, ContextUsage.Note, FormatTokenCount, "0.00").
    @Test func textHelpers() {
        #expect(AppText.shortModel("claude-opus-5-5") == "Opus 5.5" && AppText.shortModel("claude-haiku-4-5-20251001") == "Haiku 4.5")
        #expect(AppText.shortModel("gpt-6-astra") == "6 Astra" && AppText.shortModel("deepseek-v4.1-flash") == "Deepseek V4.1 Flash")
        #expect(AppText.shortModel("claude-opus-5-5[1m]+") == "Opus 5.5+" && AppText.shortModel(" ") == nil && AppText.shortModel(nil) == nil)
        #expect(AppText.ringNote(model: "claude-opus-5-5", limit: 600_000) == "Opus 5.5\n600K" && AppText.ringNote(model: nil, limit: 1_000_000) == "1M")
        #expect(AppText.ringNote(model: nil, limit: 1_500_000) == "1.5M" && AppText.ringNote(model: nil, limit: 476_837) == "477K"
                && AppText.ringNote(model: "x", limit: 0) == nil)
        #expect(AppText.tokenCount(4800) == "4,800" && AppText.tokenCount(2_070_000) == "207만" && AppText.tokenCount(4_410_000) == "441만")
        #expect(AppText.tokenCount(123_456_789) == "1.2억" && AppText.tokenCount(0) == "0")
        #expect(AppText.fixed(140.725, 2) == "140.73" && AppText.fixed(2.675, 2) == "2.68" && AppText.fixed(60, 2) == "60.00")
    }

    @Test func sessionTitle() {
        #expect(OpenCodeSessionReader.sessionTitle("긴 문서 요약 · OpenCode") == "긴 문서 요약")
        #expect(OpenCodeSessionReader.sessionTitle("OpenCode") == nil && OpenCodeSessionReader.sessionTitle(" · OpenCode") == nil
                && OpenCodeSessionReader.sessionTitle(nil) == nil)
    }

    @Test func compactionPoint() {
        let w = OpenCodeCompaction.default
        func parse(_ json: String) -> OpenCodeCompaction.Setting { OpenCodeCompaction.parse(json) }
        #expect(OpenCodeCompaction.point(1_000_000, w) == 850_000 && OpenCodeCompaction.point(64_000, w) == 48_000)
        #expect(OpenCodeCompaction.point(1_000_000, parse(#"{"compaction":{"buffer":"50%"}}"#)) == 500_000)
        #expect(OpenCodeCompaction.point(128_000, parse(#"{"compaction":{"buffer":"20%"}}"#)) == 102_400)
        #expect(OpenCodeCompaction.point(1_000_000, parse(#"{"compaction":{"buffer":"12.5%"}}"#)) == 875_000)
        #expect(OpenCodeCompaction.point(1_000_000, parse(#"{"compaction":{"buffer":20000}}"#)) == 980_000)
        #expect(OpenCodeCompaction.point(16_000, parse(#"{"compaction":{"buffer":20000}}"#)) == 16_000)
        #expect(OpenCodeCompaction.point(1_000_000, parse(#"{"compaction":{"buffer":2000000}}"#)) == 850_000)
        #expect(OpenCodeCompaction.point(1_000_000, parse(#"{"compaction":{"auto":false,"buffer":"50%"}}"#)) == 1_000_000)
        #expect(parse(#"{"compaction":{"buffer":"150%"}}"#) == w && parse("{ not json") == w && parse(#"{"mcp":{}}"#) == w && parse("[1]") == w)
        #expect(parse("{\n // a comment\n \"compaction\": { \"buffer\": \"60%\", },\n}") == OpenCodeCompaction.Setting(auto: true, share: 0.6, tokens: nil))
        #expect(parse("{\n // tokens\n \"compaction\": { \"buffer\": 20000, },\n}") == OpenCodeCompaction.Setting(auto: true, share: nil, tokens: 20000))
    }

    /// The fixture database of OpenCodeChecks.cs:90-98, rows with a text field that is never read.
    static func insert(_ r: OpenCodeRow, updated: Int64) -> String {
        let data: String
        switch r.type {
        case "assistant":
            data = "json_object('time', json_object('created', \(r.created!)" + (r.firstToken.map { ", 'firstToken', \($0)" } ?? "")
                + (r.streamed.map { ", 'streamed', \($0)" } ?? "") + (r.completed.map { ", 'completed', \($0)" } ?? "")
                + "), 'model', json_object('id', '\(r.model!)', 'providerID', '\(r.provider!)'"
                + (r.variant.map { ", 'variant', '\($0)'" } ?? "")
                + "), 'content', json_array(json_object('type', 'text', 'text', '본문')),"
                + " 'tokens', json_object('input', \(r.input), 'output', \(r.output), 'reasoning', \(r.reasoning)"
                + ", 'cache', json_object('read', \(r.cacheRead), 'write', \(r.cacheWrite))))"
        case "idle":
            data = "json_object('time', json_object('created', \(r.at)), 'outcome', '\(r.outcome!)')"
        default:
            data = "json_object('time', json_object('created', \(r.at)), 'text', '본문')"
        }
        return "insert into session_message values ('msg_\(r.seq)', 'ses_main', '\(r.type)', \(r.seq), \(r.at), \(updated), \(data))"
    }

    @Test func runeSelectionNeedsConsistentLocalEvidence() {
        func screen(_ tabs: [String], page: String = "session", body: String? = "session-body-ses_main",
                    header: String? = "session-header-ses_main") -> OpenCodeScreen {
            OpenCodeScreen.resolve(page: page, selectedTabs: tabs, body: body, header: header)
        }
        let main = OpenCodeScreen.session(id: "ses_main", root: nil)
        #expect(screen(["t-ses_main"]) == main)
        #expect(screen(["sec-tab-ses_main"]) == main)
        #expect(screen([]) == main)
        #expect(screen([], header: nil) == .waiting)
        #expect(screen(["t-ses_main"], body: nil) == .waiting)
        #expect(screen(["t-ses_main"], header: "session-header-ses_other") == .waiting)
        #expect(screen(["t-ses_main", "t-ses_other"]) == .waiting)
        #expect(screen(["t-ses_main~deadbeef"]) == .remote)
        #expect(screen(["sec-tab-ses_main~deadbeef"]) == .remote)
        #expect(screen(["t-draft"]) == .waiting)
        #expect(screen(["t-ses_main"], page: "unknown") == .waiting)
        for page in ["home-region", "settings-page", "draft", "automations-panel"] {
            #expect(screen(["t-ses_main"], page: page) == .nonSession)
        }
    }

    @Test func runeCurrentTranscriptAndMenuIgnoreNewerUnfinishedChat() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("opencode.db").path
        let r = Rows()
        do {
            let db = try #require(AppSQLite.openForWriting(path))
            #expect(db.execute("""
                create table session_v2(id text primary key, title text, parent_id text, time_archived integer, time_updated integer);
                create table session_message(id text, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);
                create table kv(key text primary key, value text);
                insert into session_v2 values ('ses_main','중복',null,null,1), ('ses_bg','중복',null,null,9),
                    ('ses_child','하위','ses_main',null,2), ('ses_leaf','하위2','ses_child',null,3);
                insert into session_message values ('m','ses_bg','user',1,1,1,'{}');
                """))
            let rows = Self.turn1(r) + [r.message("user", 11_000), r.request(12_000, 13_000, 15_000, 100, 0),
                                        r.message("idle", 16_000, "succeeded"), r.message("user", 17_000)]
            #expect(db.execute(rows.map { Self.insert($0, updated: $0.at) }.joined(separator: ";")))
        }
        let reader = OpenCodeSessionReader(database: path, configDirectory: directory.path)
        let fallback = reader.read(windowTitle: nil)
        #expect(fallback.id == "ses_bg" && fallback.capsule?.history?.turns.isEmpty == true)
        #expect(reader.read(windowTitle: "중복 · OpenCode").id == nil)
        func read(_ tab: String, _ body: String) -> AppRead {
            reader.read(screen: .resolve(page: "session", selectedTabs: ["t-" + tab],
                                         body: "session-body-" + body, header: "session-header-" + body))
        }
        let snap = try #require(read("ses_main", "ses_main").capsule)
        let lines = TurnPresentation.create(snap)
        #expect(snap.threadID == "ses_main" && lines.running && lines.history.count == 2)
        let menu = TurnPresentation.openCodeMenuTurns(lines)
        #expect(menu.count == 2 && menu[0].hasPrefix("직전 턴") && menu[1].hasPrefix("2턴 전"))
        #expect(menu[0].contains(lines.history[0].tokens) && menu[0].contains(lines.history[0].seconds))
        #expect(TurnPresentation.openCodeMenuTurns(TurnPresentation.create(fallback.capsule)) == ["작업 중 · 완료 후 표시"])
        #expect(read("ses_bg", "ses_main").id == nil)
        #expect(read("ses_main", "ses_child").id == "ses_child")
        #expect(read("ses_main", "ses_leaf").id == "ses_leaf")
        #expect(read("ses_main", "ses_missing").id == nil)
        #expect(read("ses_missing", "ses_missing").id == nil)
        #expect(read("ses_main~deadbeef", "ses_main").id == nil)
        #expect(reader.read(screen: .nonSession).capsule == nil && reader.visibleTitle == nil)
    }

    @Test func fixtureDatabase() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-opencode-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let path = AppPaths.join(folder, "opencode-fixture.db")
        let r = Rows()
        let turn1 = Self.turn1(r)
        do {
            let db = try #require(AppSQLite.openForWriting(path))
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text);",
                "insert into session_v2 values ('ses_main', '긴 문서 요약', null, null, 5), ('ses_child', '긴 문서 요약', 'ses_main', null, 9),",
                " ('ses_a', '두 개', null, null, 1), ('ses_b', '두 개', null, null, 2), ('ses_old', '보관됨', null, 1, 3);",
                "insert into kv values ('models-dev:v2:catalog', json_object('updatedAt', 1, 'body',",
                " json_quote(json_object('opencode-go', json_object('models', json_object('deepseek-v4.1-flash', json_object('limit', json_object('context', 1000000, 'output', 384000))))))));"
            ].joined()
            #expect(db.execute(schema))
            #expect(db.execute(turn1.map { Self.insert($0, updated: $0.at) }.joined(separator: ";")))
        }

        let config = AppPaths.join(folder, "opencode-config")
        try FileManager.default.createDirectory(atPath: config, withIntermediateDirectories: true)
        let source = OpenCodeSessionReader(database: path, configDirectory: config)
        let read = source.read(title: "긴 문서 요약")
        let snap = try #require(read.capsule)
        #expect(read.id == "ses_main" && read.error == nil && snap.app == .openCode && snap.threadTitle == "긴 문서 요약")
        let t = try #require(snap.turn)
        #expect(t.output == 1000 && Self.near(t.tokensPerSecond, 100) && Self.near(t.modelTokensPerSecond, 250) && Self.near(t.pureTokensPerSecond, 500))
        let fill: Double = snap.contextFill ?? 0
        #expect(read.contextUsed == 2000 && read.contextWindow == 1_000_000)
        #expect(abs(fill - 2000.0 / 850_000.0) < 1e-9)
        #expect(snap.ringNote == "Deepseek V4.1 Flash\n850K",
                "the ring: last context against where compaction starts in the catalogue's window; 15% free without a config")
        // The capsule's numbers as its lines show them (TurnPresentation, drawing group).
        #expect(AppText.fixed(t.modelTokensPerSecond!, 2) == "250.00" && AppText.fixed(t.pureTokensPerSecond!, 2) == "500.00"
                && AppText.fixed(t.tokensPerSecond!, 2) == "100.00")

        try #"{"$schema":"https://opencode.ai/config.json","compaction":{"auto":true,"keep":{"tokens":24000},"buffer":"50%"}}"#
            .write(toFile: AppPaths.join(config, "opencode.json"), atomically: true, encoding: .utf8)
        let moved = source.read(title: "긴 문서 요약").capsule
        #expect(moved?.ringNote == "Deepseek V4.1 Flash\n500K" && abs((moved?.contextFill ?? 0) - 0.004) < 1e-9,
                "a changed compaction setting moves the ring without a new row")
        #expect(source.read(title: "두 개") == AppRead(id: nil, capsule: nil, error: "같은 제목의 OpenCode 세션이 여럿임"))
        #expect(source.read(title: "없는 제목").error == "현재 화면 제목과 일치하는 OpenCode 세션 없음" && source.read(title: "보관됨").id == nil)
        // A trusted but empty / bare title is not permission to guess the last updated session.
        #expect(source.read(windowTitle: "OpenCode").id == nil)
        #expect(source.read(windowTitle: "  ").id == nil)
        #expect(source.read(windowTitle: " · OpenCode").error == "현재 화면 채팅 확인 대기")
        #expect(source.read(windowTitle: "Settings").error == "현재 화면 채팅 확인 대기")

        let later = turn1 + [r.message("user", 20_000), r.request(21_000, 22_000, nil, 50, 0, read: 5000),
                             r.request(23_000, 23_500, 25_000, 300, 0, read: 9000, write: 30_000), r.message("idle", 30_000, "succeeded")]
        do {
            let db = try #require(AppSQLite.openForWriting(path))
            #expect(db.execute(later.dropFirst(turn1.count).map { Self.insert($0, updated: $0.at) }.joined(separator: ";")))
        }
        let again = source.read(windowTitle: "긴 문서 요약 · OpenCode")
        #expect(again.capsule?.turn?.output == 300 && again.capsule?.turn?.running == false && again.capsule?.history?.turns.count == 2,
                "rows added since the last read are taken in")
        #expect(source.visibleTitle == "긴 문서 요약")

        // No window title (no Accessibility permission): the main session updated last (Mac only).
        #expect(OpenCodeSessionReader(database: path, configDirectory: config).read(windowTitle: nil).id == "ses_main")
        let firstTurn: Int64 = turn1.reduce(Int64(0)) { $0 + $1.input + $1.output + $1.reasoning + $1.cacheRead + $1.cacheWrite }
        let secondTurn: Int64 = 50 + 100 + 5000 + 300 + 100 + 9000 + 30_000
        #expect(source.spentTokens(id: "ses_main") == firstTurn + secondTurn)
        #expect(OpenCodeSessionReader(database: AppPaths.join(folder, "none.db")).read(title: "x").error == "OpenCode 기록 파일 없음")
    }

    /// Mac only: OpenCode 1.x here keeps its catalogue under a newer key with the same body.
    @Test func newerCatalogueKey() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-opencode4-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let path = AppPaths.join(folder, "opencode.db")
        let r = Rows()
        do {
            let db = try #require(AppSQLite.openForWriting(path))
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text);",
                "insert into session_v2 values ('ses_main', '긴 문서 요약', null, null, 5);",
                "insert into kv values ('models-dev:v4:catalog', json_object('updatedAt', 1, 'body',",
                " json_object('opencode-go', json_object('models', json_object('deepseek-v4.1-flash', json_object('limit', json_object('context', 1000000)))))));",
                Self.turn1(r).map { Self.insert($0, updated: $0.at) }.joined(separator: ";")
            ].joined()
            #expect(db.execute(schema))
        }
        let read = OpenCodeSessionReader(database: path, configDirectory: AppPaths.join(folder, "none")).read(title: "긴 문서 요약")
        #expect(read.contextWindow == 1_000_000 && read.capsule?.ringNote == "Deepseek V4.1 Flash\n850K")
    }

    /// This Mac's real database opens read-only (no rows are printed).
    @Test func realDatabaseOpensReadOnly() {
        let path = OpenCodeSessionReader.defaultDatabase
        guard AppPaths.isFile(path) else { return }
        let read = OpenCodeSessionReader().read(windowTitle: nil)
        #expect(read.error != "OpenCode 기록 읽기 대기")
    }

    private static func gzip(_ data: Data) -> Data? {
        var stream = z_stream()
        let status = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            16 + MAX_WBITS,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard status == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        var output = Data()
        let chunkSize = 16 * 1024
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        return data.withUnsafeBytes { rawBuffer -> Data? in
            if let base = rawBuffer.bindMemory(to: Bytef.self).baseAddress {
                stream.next_in = UnsafeMutablePointer(mutating: base)
                stream.avail_in = uInt(rawBuffer.count)
            }
            var ret: Int32 = Z_OK
            while ret != Z_STREAM_END {
                ret = chunk.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return deflate(&stream, Z_FINISH)
                }
                guard ret == Z_OK || ret == Z_STREAM_END || ret == Z_BUF_ERROR else { return nil }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 { output.append(chunk, count: produced) }
            }
            return output
        }
    }

    @Test func customProviderConfigAndLiveReload() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-opencode-custom-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }

        let dbPath = AppPaths.join(folder, "opencode.db")
        let configDir = AppPaths.join(folder, "config")
        try FileManager.default.createDirectory(atPath: configDir, withIntermediateDirectories: true)

        let r = Rows()
        let rows = [
            r.message("user", 0),
            r.request(1000, 2000, 3500, 300, 100, input: 1000, read: 51_428,
                      provider: "silkcompute", model: "deepseek-v4.1-flash-1017-uncensored", streamed: 3000),
            r.message("idle", 4000, "succeeded")
        ]
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text);",
                "insert into session_v2 values ('ses_main', '커스텀 모델', null, null, 5);",
                rows.map { Self.insert($0, updated: $0.at) }.joined(separator: ";")
            ].joined()
            #expect(db.execute(schema))
        }

        let configPath = AppPaths.join(configDir, "opencode.json")
        let initialConfig = """
        {
          "compaction": { "auto": true, "buffer": "50%" },
          "provider": {
            "silkcompute": {
              "models": {
                "deepseek-v4.1-flash-1017-uncensored": {
                  "name": "DeepSeek V4.1 Flash Uncensored",
                  "limit": { "context": 1048576, "output": 131072 }
                }
              }
            }
          }
        }
        """
        try initialConfig.write(toFile: configPath, atomically: true, encoding: .utf8)

        let reader = OpenCodeSessionReader(database: dbPath, configDirectory: configDir)
        let first = reader.read(title: "커스텀 모델")
        let snap1 = try #require(first.capsule)
        #expect(first.contextUsed == 52_428 && first.contextWindow == 1_048_576)
        #expect(abs((snap1.contextFill ?? 0) - 52_428.0 / 524_288.0) < 1e-9)
        #expect(snap1.ringNote == "DeepSeek V4.1 Flash Uncensored\n524K")
        #expect(snap1.turn?.model == "deepseek-v4.1-flash-1017-uncensored", "TurnStatistics.model keeps raw model id")

        // Modifying opencode.json updates limit & display name immediately without any new DB row.
        let updatedConfig = """
        {
          "compaction": { "auto": true, "buffer": "50%" },
          "provider": {
            "silkcompute": {
              "models": {
                "deepseek-v4.1-flash-1017-uncensored": {
                  "name": "  DeepSeek Custom Renamed  ",
                  "limit": { "context": 2000000 }
                }
              }
            }
          }
        }
        """
        try updatedConfig.write(toFile: configPath, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(10)], ofItemAtPath: configPath)

        let second = reader.read(title: "커스텀 모델")
        let snap2 = try #require(second.capsule)
        #expect(second.contextWindow == 2_000_000)
        #expect(abs((snap2.contextFill ?? 0) - 52_428.0 / 1_000_000.0) < 1e-9)
        #expect(snap2.ringNote == "DeepSeek Custom Renamed\n1M")

        // Deleting opencode.json resets custom models + compaction back to defaults.
        try FileManager.default.removeItem(atPath: configPath)
        let third = reader.read(title: "커스텀 모델")
        #expect(third.contextWindow == 0 && third.capsule?.contextFill == nil && third.capsule?.ringNote == nil)
    }

    @Test func v7CompressedCatalogAndFallback() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-opencode-v7-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }

        let dbPath = AppPaths.join(folder, "opencode.db")
        let configDir = AppPaths.join(folder, "empty-config")
        try FileManager.default.createDirectory(atPath: configDir, withIntermediateDirectories: true)

        let catalogJSON = """
        [
          {
            "info": { "id": "opencode-go" },
            "models": [
              { "id": "deepseek-v4.1-flash", "providerID": "opencode-go", "limit": { "context": 1000000, "output": 384000 } },
              { "modelID": "fallback-id-model", "limit": { "context": 262144 } }
            ]
          }
        ]
        """
        let gz = try #require(Self.gzip(Data(catalogJSON.utf8)))
        let b64 = gz.base64EncodedString()

        let r = Rows()
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text);",
                "insert into session_v2 values ('ses_main', '카탈로그 테스트', null, null, 5);",
                "insert into kv values ('models-dev:v7:catalog', json_object('updatedAt', 100, 'digest', 'd1', 'base', '\(b64)'));",
                "insert into kv values ('models-dev:vnext:catalog', json_object('updatedAt', 999, 'base', 'invalid!!!'));",
                Self.turn1(r).map { Self.insert($0, updated: $0.at) }.joined(separator: ";")
            ].joined()
            #expect(db.execute(schema))
        }

        let reader = OpenCodeSessionReader(database: dbPath, configDirectory: configDir)
        let read = reader.read(title: "카탈로그 테스트")
        #expect(read.contextWindow == 1_000_000 && read.capsule?.ringNote == "Deepseek V4.1 Flash\n850K")
        #expect(OpenCodeSessionReader.catalogVersion("models-dev:v7:catalog") == 7)
        #expect(OpenCodeSessionReader.catalogVersion("models-dev:v12:catalog") == 12)
        #expect(OpenCodeSessionReader.catalogVersion("models-dev:vnext:catalog") == nil)
        #expect(OpenCodeSessionReader.gunzip(gz, maxBytes: 16) == nil, "decompression aborts safely when exceeding maxBytes")

        // Invalid base64 in v7 falls back cleanly to v4 without crashing.
        let badBase64Path = AppPaths.join(folder, "bad-b64.db")
        do {
            let db = try #require(AppSQLite.openForWriting(badBase64Path))
            let r2 = Rows()
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text);",
                "insert into session_v2 values ('ses_main', '폴백', null, null, 5);",
                "insert into kv values ('models-dev:v7:catalog', json_object('updatedAt', 200, 'digest', 'bad1', 'base', '%%%not-base64%%%'));",
                "insert into kv values ('models-dev:v4:catalog', json_object('updatedAt', 100, 'body',",
                " json_object('opencode-go', json_object('models', json_object('deepseek-v4.1-flash', json_object('limit', json_object('context', 512000)))))));",
                Self.turn1(r2).map { Self.insert($0, updated: $0.at) }.joined(separator: ";")
            ].joined()
            #expect(db.execute(schema))
        }
        let fallback1 = OpenCodeSessionReader(database: badBase64Path, configDirectory: configDir).read(title: "폴백")
        #expect(fallback1.contextWindow == 512_000)

        // Valid base64 containing corrupted gzip bytes falls back safely to 0 when no lower catalog exists.
        let badGzipPath = AppPaths.join(folder, "bad-gzip.db")
        let corruptGzipB64 = Data([0x1f, 0x8b, 0x08, 0x00, 0xde, 0xad, 0xbe, 0xef]).base64EncodedString()
        do {
            let db = try #require(AppSQLite.openForWriting(badGzipPath))
            let r3 = Rows()
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text);",
                "insert into session_v2 values ('ses_main', '손상', null, null, 5);",
                "insert into kv values ('models-dev:v7:catalog', json_object('updatedAt', 200, 'digest', 'bad2', 'base', '\(corruptGzipB64)'));",
                Self.turn1(r3).map { Self.insert($0, updated: $0.at) }.joined(separator: ";")
            ].joined()
            #expect(db.execute(schema))
        }
        let fallback2 = OpenCodeSessionReader(database: badGzipPath, configDirectory: configDir).read(title: "손상")
        #expect(fallback2.contextWindow == 0 && fallback2.error == nil)
    }

    @Test func zeroTokenAbortedRequestDoesNotDiluteRates() throws {
        let r = Rows()
        // Normal request: 1 → 3 s (model 2 s), firstToken at 2 s (pure 1 s), 400 output tokens → model 200 TPS, pure 400 TPS.
        // Followed by a 0-token errored/aborted request taking 18 s (firstToken 2 s later → 16 s pure).
        let rows = [
            r.message("user", 0),
            r.request(1000, 2000, 3500, 300, 100, input: 100, read: 900, streamed: 3000),
            r.request(4000, 6000, 22_000, 0, 0, input: 0, read: 0, write: 0),
            r.message("idle", 22_000, "interrupted")
        ]
        let read = OpenCodeTurns.read(rows)
        let turn = try #require(read.turn)
        #expect(turn.state == "중단" && turn.output == 400 && turn.modelRequests == 1)
        #expect(Self.near(turn.modelTokensPerSecond, 200) && Self.near(turn.pureTokensPerSecond, 400),
                "0-token interrupted request duration must not dilute model or pure TPS")
    }

    @Test func catalogAddedAndUpdatedWithoutNewMessages() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-opencode-kvrefresh-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }

        let dbPath = AppPaths.join(folder, "opencode.db")
        let configDir = AppPaths.join(folder, "empty-config")
        try FileManager.default.createDirectory(atPath: configDir, withIntermediateDirectories: true)

        let r = Rows()
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text);",
                "insert into session_v2 values ('ses_main', '카탈로그 갱신', null, null, 5);",
                Self.turn1(r).map { Self.insert($0, updated: $0.at) }.joined(separator: ";")
            ].joined()
            #expect(db.execute(schema))
        }

        let reader = OpenCodeSessionReader(database: dbPath, configDirectory: configDir)
        let initial = reader.read(title: "카탈로그 갱신")
        #expect(initial.contextWindow == 0 && initial.capsule?.contextFill == nil && initial.capsule?.ringNote == nil)

        // Add catalog to kv without inserting any new message rows.
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            #expect(db.execute(
                "insert into kv values ('models-dev:v4:catalog', json_object('updatedAt', 1, 'body',"
                + " json_object('opencode-go', json_object('models', json_object('deepseek-v4.1-flash', json_object('limit', json_object('context', 1000000)))))));"
            ))
        }
        let afterAdd = reader.read(title: "카탈로그 갱신")
        #expect(afterAdd.contextWindow == 1_000_000 && afterAdd.capsule?.ringNote == "Deepseek V4.1 Flash\n850K")
        #expect(abs((afterAdd.capsule?.contextFill ?? 0) - 2000.0 / 850_000.0) < 1e-9)

        // Update catalog limit in kv without inserting any new message rows.
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            #expect(db.execute(
                "replace into kv values ('models-dev:v4:catalog', json_object('updatedAt', 2, 'body',"
                + " json_object('opencode-go', json_object('models', json_object('deepseek-v4.1-flash', json_object('limit', json_object('context', 2000000)))))));"
            ))
        }
        let afterUpdate = reader.read(title: "카탈로그 갱신")
        #expect(afterUpdate.contextWindow == 2_000_000 && afterUpdate.capsule?.ringNote == "Deepseek V4.1 Flash\n1.7M")
        #expect(abs((afterUpdate.capsule?.contextFill ?? 0) - 2000.0 / 1_700_000.0) < 1e-9)
    }

    @Test func malformedCatalogRowDoesNotBreakValidCatalogs() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-opencode-malformed-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }

        let dbPath = AppPaths.join(folder, "opencode.db")
        let configDir = AppPaths.join(folder, "empty-config")
        try FileManager.default.createDirectory(atPath: configDir, withIntermediateDirectories: true)

        let r = Rows()
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text);",
                "insert into session_v2 values ('ses_main', '손상 격리', null, null, 5);",
                "insert into kv values ('models-dev:vnext:catalog', '{');",
                "insert into kv values ('models-dev:v9:catalog', '{');",
                "insert into kv values ('models-dev:v4:catalog', json_object('updatedAt', 1, 'body',",
                " json_object('opencode-go', json_object('models', json_object('deepseek-v4.1-flash', json_object('limit', json_object('context', 1000000)))))));",
                Self.turn1(r).map { Self.insert($0, updated: $0.at) }.joined(separator: ";")
            ].joined()
            #expect(db.execute(schema))
        }

        let read = OpenCodeSessionReader(database: dbPath, configDirectory: configDir).read(title: "손상 격리")
        #expect(read.contextWindow == 1_000_000 && read.capsule?.ringNote == "Deepseek V4.1 Flash\n850K")
    }

    @Test func unstampedV7CatalogRecoversAfterCorruptBaseIsReplaced() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-opencode-unstamped-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }

        let dbPath = AppPaths.join(folder, "opencode.db")
        let configDir = AppPaths.join(folder, "empty-config")
        try FileManager.default.createDirectory(atPath: configDir, withIntermediateDirectories: true)

        let validJSON = #"[{"info":{"id":"opencode-go"},"models":[{"id":"deepseek-v4.1-flash","providerID":"opencode-go","limit":{"context":1000000}}]}]"#
        let validB64 = try #require(Self.gzip(Data(validJSON.utf8))).base64EncodedString()
        let corruptB64 = Data([0x1f, 0x8b, 0x08, 0x00, 0xde, 0xad, 0xbe, 0xef]).base64EncodedString()

        let r = Rows()
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text);",
                "insert into session_v2 values ('ses_main', '무스탬프 복구', null, null, 5);",
                "insert into kv values ('models-dev:v7:catalog', json_object('base', '\(corruptB64)'));",
                Self.turn1(r).map { Self.insert($0, updated: $0.at) }.joined(separator: ";")
            ].joined()
            #expect(db.execute(schema))
        }

        let reader = OpenCodeSessionReader(database: dbPath, configDirectory: configDir)
        let first = reader.read(title: "무스탬프 복구")
        #expect(first.contextWindow == 0 && first.error == nil)

        // Overwrite the same key (still no updatedAt/digest) with valid gzipped base64 without new message rows.
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            #expect(db.execute("replace into kv values ('models-dev:v7:catalog', json_object('base', '\(validB64)'));"))
        }

        let recovered = reader.read(title: "무스탬프 복구")
        #expect(recovered.contextWindow == 1_000_000 && recovered.capsule?.ringNote == "Deepseek V4.1 Flash\n850K")
    }

    @Test func multiMemberGzipCatalogAndCorruptSecondMemberFallback() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-opencode-multigz-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }

        let configDir = AppPaths.join(folder, "empty-config")
        try FileManager.default.createDirectory(atPath: configDir, withIntermediateDirectories: true)

        let part1 = #"[{"info":{"id":"opencode-go"},"models":[{"id":"deepseek-v4.1-flash","#
        let part2 = #""providerID":"opencode-go","limit":{"context":1000000}}]}]"#
        let gz1 = try #require(Self.gzip(Data(part1.utf8)))
        let gz2 = try #require(Self.gzip(Data(part2.utf8)))
        let multiValid = gz1 + gz2
        let multiValidB64 = multiValid.base64EncodedString()

        let validPath = AppPaths.join(folder, "multi-valid.db")
        do {
            let db = try #require(AppSQLite.openForWriting(validPath))
            let r = Rows()
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text);",
                "insert into session_v2 values ('ses_main', '멀티멤버', null, null, 5);",
                "insert into kv values ('models-dev:v7:catalog', json_object('updatedAt', 100, 'digest', 'm1', 'base', '\(multiValidB64)'));",
                Self.turn1(r).map { Self.insert($0, updated: $0.at) }.joined(separator: ";")
            ].joined()
            #expect(db.execute(schema))
        }
        let okRead = OpenCodeSessionReader(database: validPath, configDirectory: configDir).read(title: "멀티멤버")
        #expect(okRead.contextWindow == 1_000_000 && okRead.capsule?.ringNote == "Deepseek V4.1 Flash\n850K")

        // Corrupt second gzip member must return nil from gunzip and fall back to v4.
        let multiCorrupt = gz1 + Data([0x1f, 0x8b, 0x08, 0x00, 0xde, 0xad, 0xbe, 0xef])
        #expect(OpenCodeSessionReader.gunzip(multiCorrupt) == nil)
        let multiCorruptB64 = multiCorrupt.base64EncodedString()

        let corruptPath = AppPaths.join(folder, "multi-corrupt.db")
        do {
            let db = try #require(AppSQLite.openForWriting(corruptPath))
            let r = Rows()
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text);",
                "insert into session_v2 values ('ses_main', '멀티손상', null, null, 5);",
                "insert into kv values ('models-dev:v7:catalog', json_object('updatedAt', 200, 'digest', 'm2', 'base', '\(multiCorruptB64)'));",
                "insert into kv values ('models-dev:v4:catalog', json_object('updatedAt', 100, 'body',",
                " json_object('opencode-go', json_object('models', json_object('deepseek-v4.1-flash', json_object('limit', json_object('context', 512000)))))));",
                Self.turn1(r).map { Self.insert($0, updated: $0.at) }.joined(separator: ";")
            ].joined()
            #expect(db.execute(schema))
        }
        let fallbackRead = OpenCodeSessionReader(database: corruptPath, configDirectory: configDir).read(title: "멀티손상")
        #expect(fallbackRead.contextWindow == 512_000)
    }

    @Test func probeFailurePreservesCachedRowsAndSameCountRevertReloads() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-opencode-probe-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }

        let dbPath = AppPaths.join(folder, "opencode.db")
        let configDir = AppPaths.join(folder, "empty-config")
        try FileManager.default.createDirectory(atPath: configDir, withIntermediateDirectories: true)

        let r = Rows()
        let turn1 = Self.turn1(r) // seq 1..4, output 1000
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text);",
                "insert into session_v2 values ('ses_main', '프로브 테스트', null, null, 5), ('ses_other', '다른 세션', null, null, 6);",
                turn1.map { Self.insert($0, updated: $0.at) }.joined(separator: ";")
            ].joined()
            #expect(db.execute(schema))
        }

        let reader = OpenCodeSessionReader(database: dbPath, configDirectory: configDir)
        let initial = reader.read(title: "프로브 테스트")
        #expect(initial.capsule?.turn?.output == 1000)

        // Simulate transient probe failure (e.g. locked/unavailable table) without touching session_v2.
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            #expect(db.execute("alter table session_message rename to session_message_bak;"))
        }
        let duringFailure = reader.read(title: "프로브 테스트")
        #expect(duringFailure == initial, "probe failure keeps cached capsule for the same session")
        let otherDuringFailure = reader.read(title: "다른 세션")
        #expect(otherDuringFailure.error == "OpenCode 기록 읽기 대기", "probe failure for a different session does not leak previous cache")

        // Restore table and append a new turn: prior rows must still be intact.
        let turn2 = [
            r.message("user", 20_000),
            r.request(21_000, 22_000, 24_000, 250, 0, read: 3000, streamed: 23_500),
            r.message("idle", 25_000, "succeeded")
        ]
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            #expect(db.execute("alter table session_message_bak rename to session_message;"))
            #expect(db.execute(turn2.map { Self.insert($0, updated: $0.at) }.joined(separator: ";")))
        }
        let afterRecover = reader.read(title: "프로브 테스트")
        #expect(afterRecover.capsule?.turn?.output == 250 && afterRecover.capsule?.history?.turns.count == 2,
                "existing cached rows survived the failed probe")

        // Revert 2 rows (seq 6, 7) and insert 2 replacement rows with higher seqs (seq 8, 9): same count(*) == 7!
        let replacement = [
            r.request(26_000, 27_000, 29_000, 777, 0, read: 4000, streamed: 28_500),
            r.message("idle", 30_000, "succeeded")
        ]
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            #expect(db.execute("delete from session_message where session_id = 'ses_main' and seq in (6, 7);"))
            #expect(db.execute(replacement.map { Self.insert($0, updated: $0.at) }.joined(separator: ";")))
        }
        let afterSameCountRevert = reader.read(title: "프로브 테스트")
        #expect(afterSameCountRevert.capsule?.turn?.output == 777 && afterSameCountRevert.capsule?.history?.turns.count == 2,
                "same-count revert + replacement is detected via live seqs and stale rows are discarded")
    }

    @Test func deleteAndInsertMoreRowsAndLargeSeqNoOverflow() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-opencode-m7-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }

        let configDir = AppPaths.join(folder, "empty-config")
        try FileManager.default.createDirectory(atPath: configDir, withIntermediateDirectories: true)

        // Part 1: Delete 2 rows (seq 6, 7) and insert 3 rows (seq 8, 9, 10) -> count grows 7 -> 8, maxSeq grows 7 -> 10.
        let dbPath = AppPaths.join(folder, "opencode-grow.db")
        let r = Rows()
        let turn1 = Self.turn1(r) // seq 1..4 (turn 1, output 1000)
        let turn2 = [
            r.message("user", 20_000),                                        // seq 5
            r.request(21_000, 22_000, 24_000, 500, 0, read: 3000, streamed: 23_500), // seq 6 (will be deleted!)
            r.message("idle", 25_000, "succeeded"),                           // seq 7 (will be deleted!)
        ]
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text);",
                "insert into session_v2 values ('ses_main', '삭제후증가', null, null, 5);",
                (turn1 + turn2).map { Self.insert($0, updated: $0.at) }.joined(separator: ";"),
            ].joined()
            #expect(db.execute(schema))
        }

        let reader = OpenCodeSessionReader(database: dbPath, configDirectory: configDir)
        let before = reader.read(title: "삭제후증가")
        #expect(before.capsule?.turn?.output == 500 && before.capsule?.history?.turns.count == 2)

        // Delete seq 6 & 7 and add seq 8, 9, 10 (net +1 row, higher maxSeq, higher sumSeq).
        let replacement3 = [
            r.request(26_000, 27_000, 28_000, 100, 0, read: 3100, streamed: 27_800), // seq 8
            r.request(29_000, 30_000, 31_000, 200, 0, read: 3200, streamed: 30_800), // seq 9
            r.message("idle", 32_000, "succeeded"),                                  // seq 10
        ]
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            #expect(db.execute("delete from session_message where session_id = 'ses_main' and seq in (6, 7);"))
            #expect(db.execute(replacement3.map { Self.insert($0, updated: $0.at) }.joined(separator: ";")))
        }

        let after = reader.read(title: "삭제후증가")
        // Turn 2 output must be 100 + 200 = 300 (NOT 500 + 100 + 200 = 800 from stale seq 6!).
        #expect(after.capsule?.turn?.output == 300 && after.capsule?.history?.turns.count == 2,
                "deleting 2 rows and inserting 3 rows must detect deleted seqs and drop stale rows")

        // Part 2: Large seq values near Int64.max must never trigger SQLite sum(seq) integer overflow.
        let bigPath = AppPaths.join(folder, "opencode-bigseq.db")
        let bigBase = Int64.max - 5
        let bigRows = [
            OpenCodeRow(seq: bigBase, type: "user", at: 1000),
            OpenCodeRow(seq: bigBase + 1, type: "assistant", at: 3000, created: 1500, firstToken: 2000, completed: 3000,
                        input: 100, output: 420, reasoning: 0, cacheRead: 900, cacheWrite: 0,
                        provider: "opencode-go", model: "deepseek-v4.1-flash", outcome: nil, streamed: 2800),
            OpenCodeRow(seq: bigBase + 2, type: "idle", at: 3500, outcome: "succeeded"),
        ]
        do {
            let db = try #require(AppSQLite.openForWriting(bigPath))
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text);",
                "insert into session_v2 values ('ses_main', '대형시퀀스', null, null, 5);",
                bigRows.map { Self.insert($0, updated: $0.at) }.joined(separator: ";"),
            ].joined()
            #expect(db.execute(schema))
        }
        let bigReader = OpenCodeSessionReader(database: bigPath, configDirectory: configDir)
        let bigRead = bigReader.read(title: "대형시퀀스")
        #expect(bigRead.error == nil && bigRead.capsule?.turn?.output == 420,
                "huge seq values near Int64.max must not overflow SQLite probe query")
    }

    @Test func googleAIPlanAliasAndConfigOverrideAndLegacyCatalog() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-opencode-google-plan-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }

        let configDir = AppPaths.join(folder, "config")
        try FileManager.default.createDirectory(atPath: configDir, withIntermediateDirectories: true)

        let v7JSON = """
        [
          {
            "info": { "id": "google" },
            "models": [
              { "id": "gemini-4-carbon", "providerID": "google", "name": "Gemini 4 Carbon", "limit": { "context": 1048576, "output": 32768 } }
            ]
          }
        ]
        """
        let v7B64 = try #require(Self.gzip(Data(v7JSON.utf8))).base64EncodedString()

        let dbPath = AppPaths.join(folder, "opencode-v7.db")
        let r = Rows()
        let rows = [
            r.message("user", 0),
            r.request(1000, 2000, 3500, 936, 341, input: 2416, read: 419_912,
                      provider: "google-ai-plan", model: "gemini-4-carbon", streamed: 3000),
            r.message("idle", 4000, "succeeded"),
        ]
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text, time_created integer not null, time_updated integer not null);",
                "insert into session_v2 values ('ses_main', '구글 플랜', null, null, 5);",
                "insert into kv values ('models-dev:v7:catalog', json_object('updatedAt', 100, 'digest', 'g1', 'base', '\(v7B64)'), 100, 100);",
                rows.map { Self.insert($0, updated: $0.at) }.joined(separator: ";"),
            ].joined()
            #expect(db.execute(schema))
        }

        let reader = OpenCodeSessionReader(database: dbPath, configDirectory: configDir)
        let first = reader.read(title: "구글 플랜")
        #expect(first.contextWindow == 1_048_576)
        #expect(first.capsule?.ringNote == "Gemini 4 Carbon\n891K")
        let fill = try #require(first.capsule?.contextFill)
        #expect(abs(fill - 422_328.0 / 891_290.0) < 1e-6)

        // Second poll hits the (key, rowid, time_updated) fast path cleanly.
        let cached = reader.read(title: "구글 플랜")
        #expect(cached == first)

        // Updating kv with a new time_updated invalidates the fast path without new messages.
        let v7Updated = """
        [
          {
            "info": { "id": "google" },
            "models": [
              { "id": "gemini-4-carbon", "providerID": "google", "name": "Gemini 4 Carbon", "limit": { "context": 2000000, "output": 32768 } }
            ]
          }
        ]
        """
        let v7UpdatedB64 = try #require(Self.gzip(Data(v7Updated.utf8))).base64EncodedString()
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            #expect(db.execute("update kv set value = json_object('updatedAt', 200, 'digest', 'g2', 'base', '\(v7UpdatedB64)'), time_updated = 200 where key = 'models-dev:v7:catalog';"))
        }
        let refreshed = reader.read(title: "구글 플랜")
        #expect(refreshed.contextWindow == 2_000_000 && refreshed.capsule?.ringNote == "Gemini 4 Carbon\n1.7M")

        // Same-time_updated in-place UPDATE on compact v7 row is still detected immediately (Major 2).
        let v7SameTs = """
        [
          {
            "info": { "id": "google" },
            "models": [
              { "id": "gemini-4-carbon", "providerID": "google", "name": "Gemini 4 Carbon", "limit": { "context": 1500000, "output": 32768 } }
            ]
          }
        ]
        """
        let v7SameTsB64 = try #require(Self.gzip(Data(v7SameTs.utf8))).base64EncodedString()
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            #expect(db.execute("update kv set value = json_object('updatedAt', 201, 'digest', 'g3', 'base', '\(v7SameTsB64)') where key = 'models-dev:v7:catalog';"))
        }
        let sameTsRead = reader.read(title: "구글 플랜")
        #expect(sameTsRead.contextWindow == 1_500_000 && sameTsRead.capsule?.ringNote == "Gemini 4 Carbon\n1.3M")

        // Transient catalog body failure must not freeze a stale 0 limit in the early-return cache (Major 1).
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            #expect(db.execute("update kv set value = json_object('updatedAt', 202, 'digest', 'g4', 'base', '!!!not-base64!!!'), time_updated = 202 where key = 'models-dev:v7:catalog';"))
        }
        let failedBodyRead = reader.read(title: "구글 플랜")
        #expect(failedBodyRead.contextWindow == 0 && failedBodyRead.capsule?.ringNote == nil)
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            // Keep updatedAt/digest/time_updated identical to simulate recovery after transient failure.
            #expect(db.execute("update kv set value = json_object('updatedAt', 202, 'digest', 'g4', 'base', '\(v7B64)') where key = 'models-dev:v7:catalog';"))
        }
        let recoveredRead = reader.read(title: "구글 플랜")
        #expect(recoveredRead.contextWindow == 1_048_576 && recoveredRead.capsule?.ringNote == "Gemini 4 Carbon\n891K")

        // Explicit opencode.json override takes precedence over catalog alias.
        try #"{"provider":{"google-ai-plan":{"models":{"gemini-4-carbon":{"name":"Carbon Custom","limit":{"context":500000}}}}}}"#
            .write(toFile: AppPaths.join(configDir, "opencode.json"), atomically: true, encoding: .utf8)
        let overridden = reader.read(title: "구글 플랜")
        #expect(overridden.contextWindow == 500_000 && overridden.capsule?.ringNote == "Carbon Custom\n425K")

        // Legacy v4 $.body fallback also resolves google-ai-plan -> google in a single scan.
        let legacyPath = AppPaths.join(folder, "opencode-v4.db")
        do {
            let db = try #require(AppSQLite.openForWriting(legacyPath))
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text);",
                "insert into session_v2 values ('ses_main', '구글 플랜 v4', null, null, 5);",
                "insert into kv values ('models-dev:v4:catalog', json_object('updatedAt', 1, 'body',",
                " json_object('google', json_object('models', json_object('gemini-4-carbon', json_object('limit', json_object('context', 1048576)))))));",
                rows.map { Self.insert($0, updated: $0.at) }.joined(separator: ";"),
            ].joined()
            #expect(db.execute(schema))
        }
        let legacyRead = OpenCodeSessionReader(database: legacyPath, configDirectory: AppPaths.join(folder, "no-config")).read(title: "구글 플랜 v4")
        #expect(legacyRead.contextWindow == 1_048_576 && legacyRead.capsule?.ringNote == "Gemini 4 Carbon\n891K")
    }

    @Test func claudeAgentPluginKvAndCanonicalFallbackAndLocalExclusion() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-opencode-plugins-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }

        let emptyConfig = AppPaths.join(folder, "empty-config")
        try FileManager.default.createDirectory(atPath: emptyConfig, withIntermediateDirectories: true)

        let v7JSON = """
        [
          {
            "info": { "id": "anthropic" },
            "models": [
              { "id": "claude-opus-5-5", "providerID": "anthropic", "limit": { "context": 200000 } }
            ]
          },
          {
            "info": { "id": "openai" },
            "models": [
              { "id": "gpt-6.3-astra", "providerID": "openai", "limit": { "context": 1050000 } }
            ]
          },
          {
            "info": { "id": "opencode-go" },
            "models": [
              { "id": "deepseek-v4.1-flash", "providerID": "opencode-go", "limit": { "context": 1000000 } }
            ]
          }
        ]
        """
        let v7B64 = try #require(Self.gzip(Data(v7JSON.utf8))).base64EncodedString()

        // 1. claude-agent: plugin kv contextWindow + live refresh without new messages.
        let claudeDB = AppPaths.join(folder, "claude-agent.db")
        let r1 = Rows()
        let claudeRows = [
            r1.message("user", 0),
            r1.request(1000, 2000, 3000, 200, 0, input: 1000, read: 50_000,
                       provider: "claude-agent", model: "claude-opus-5-5", streamed: 2800),
            r1.message("idle", 3500, "succeeded"),
        ]
        do {
            let db = try #require(AppSQLite.openForWriting(claudeDB))
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text);",
                "insert into session_v2 values ('ses_main', '클로드 에이전트', null, null, 5);",
                "insert into kv values ('models-dev:v7:catalog', json_object('updatedAt', 1, 'digest', 'c1', 'base', '\(v7B64)'));",
                claudeRows.map { Self.insert($0, updated: $0.at) }.joined(separator: ";"),
            ].joined()
            #expect(db.execute(schema))
        }
        let claudeReader = OpenCodeSessionReader(database: claudeDB, configDirectory: emptyConfig)
        // Without plugin kv row, falls back to anthropic catalog (200K -> 170K).
        let fallbackAnthropic = claudeReader.read(title: "클로드 에이전트")
        #expect(fallbackAnthropic.contextWindow == 200_000 && fallbackAnthropic.capsule?.ringNote == "Opus 5.5\n170K")

        // Adding plugin kv row updates contextWindow live without new messages.
        do {
            let db = try #require(AppSQLite.openForWriting(claudeDB))
            let pluginJSON = #"{"priceSource":"anthropic","models":[{"id":"claude-opus-5-5","name":"Opus 5.5","contextWindow":1000000,"resolvedModel":"claude-opus-5-5"}]}"#
            #expect(db.execute("insert into kv values ('\(OpenCodeSessionReader.claudeAgentModelsKey)', '\(pluginJSON)');"))
        }
        let fromPluginKV = claudeReader.read(title: "클로드 에이전트")
        #expect(fromPluginKV.contextWindow == 1_000_000 && fromPluginKV.capsule?.ringNote == "Opus 5.5\n850K")

        // Updating plugin kv row with resolvedModel aliases: [1m] -> 1M, plain anthropic. prefix -> 200K.
        let rAlias = Rows()
        let alias1mRows = [
            rAlias.message("user", 0),
            rAlias.request(1000, 2000, 3000, 200, 0, input: 1000, read: 50_000,
                           provider: "claude-agent", model: "sonnet-alias-1m", streamed: 2800),
            rAlias.message("idle", 3500, "succeeded"),
        ]
        let aliasStdRows = [
            rAlias.message("user", 0),
            rAlias.request(1000, 2000, 3000, 200, 0, input: 1000, read: 50_000,
                           provider: "claude-agent", model: "opus-alias-std", streamed: 2800),
            rAlias.message("idle", 3500, "succeeded"),
        ]
        do {
            let db = try #require(AppSQLite.openForWriting(claudeDB))
            let pluginUpdated = #"{"priceSource":"anthropic","models":[{"id":"claude-opus-5-5","contextWindow":500000},{"id":"sonnet-alias-1m","resolvedModel":"anthropic.claude-opus-5-5[1m]"},{"id":"opus-alias-std","resolvedModel":"anthropic.claude-opus-5-5"}]}"#
            let a1SQL = alias1mRows.map { Self.insert($0, updated: $0.at).replacingOccurrences(of: "'ses_main'", with: "'ses_a1'").replacingOccurrences(of: "'msg_", with: "'a1_") }.joined(separator: ";")
            let a2SQL = aliasStdRows.map { Self.insert($0, updated: $0.at).replacingOccurrences(of: "'ses_main'", with: "'ses_a2'").replacingOccurrences(of: "'msg_", with: "'a2_") }.joined(separator: ";")
            #expect(db.execute("insert or replace into kv values ('\(OpenCodeSessionReader.claudeAgentModelsKey)', '\(pluginUpdated)');"
                + "insert into session_v2 values ('ses_a1', '별칭 1M', null, null, 6), ('ses_a2', '별칭 표준', null, null, 7);"
                + a1SQL + ";" + a2SQL))
        }
        let alias1mRead = OpenCodeSessionReader(database: claudeDB, configDirectory: emptyConfig).read(title: "별칭 1M")
        #expect(alias1mRead.contextWindow == 1_000_000 && alias1mRead.capsule?.ringNote == "Sonnet Alias 1m\n850K")
        let aliasStdRead = OpenCodeSessionReader(database: claudeDB, configDirectory: emptyConfig).read(title: "별칭 표준")
        #expect(aliasStdRead.contextWindow == 200_000 && aliasStdRead.capsule?.ringNote == "Opus Alias Std\n170K")

        // [1m] suffix fallback when plugin kv row is absent.
        let claude1mDB = AppPaths.join(folder, "claude-1m.db")
        let r1m = Rows()
        let rows1m = [
            r1m.message("user", 0),
            r1m.request(1000, 2000, 3000, 200, 0, input: 1000, read: 50_000,
                        provider: "claude-agent", model: "claude-opus-5-5[1m]", streamed: 2800),
            r1m.message("idle", 3500, "succeeded"),
        ]
        do {
            let db = try #require(AppSQLite.openForWriting(claude1mDB))
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text);",
                "insert into session_v2 values ('ses_main', '클로드 1M', null, null, 5);",
                "insert into kv values ('models-dev:v7:catalog', json_object('updatedAt', 1, 'digest', 'c1', 'base', '\(v7B64)'));",
                rows1m.map { Self.insert($0, updated: $0.at) }.joined(separator: ";"),
            ].joined()
            #expect(db.execute(schema))
        }
        let read1m = OpenCodeSessionReader(database: claude1mDB, configDirectory: emptyConfig).read(title: "클로드 1M")
        #expect(read1m.contextWindow == 1_000_000 && read1m.capsule?.ringNote == "Opus 5.5\n850K")

        // 2. Future unknown non-local provider falls back to canonical provider (openai), while local provider (ollama) does not.
        let fallbackDB = AppPaths.join(folder, "canonical-vs-local.db")
        let r2 = Rows()
        let planRows = [
            r2.message("user", 0),
            r2.request(1000, 2000, 3000, 200, 0, input: 1000, read: 50_000,
                       provider: "openai-ai-plan", model: "gpt-6.3-astra", streamed: 2800),
            r2.message("idle", 3500, "succeeded"),
        ]
        let localRows = [
            OpenCodeRow(seq: 1, type: "user", at: 0),
            OpenCodeRow(seq: 2, type: "assistant", at: 1000, created: 1000, firstToken: 2000, completed: 3000,
                        input: 1000, output: 200, reasoning: 0, cacheRead: 50_000, cacheWrite: 0,
                        provider: "ollama", model: "deepseek-v4.1-flash", outcome: nil, streamed: 2800),
            OpenCodeRow(seq: 3, type: "idle", at: 3500, outcome: "succeeded"),
        ]
        let customLocalRows = [
            OpenCodeRow(seq: 1, type: "user", at: 0),
            OpenCodeRow(seq: 2, type: "assistant", at: 1000, created: 1000, firstToken: 2000, completed: 3000,
                        input: 1000, output: 200, reasoning: 0, cacheRead: 50_000, cacheWrite: 0,
                        provider: "ollama-local", model: "deepseek-v4.1-flash", outcome: nil, streamed: 2800),
            OpenCodeRow(seq: 3, type: "idle", at: 3500, outcome: "succeeded"),
        ]
        do {
            let db = try #require(AppSQLite.openForWriting(fallbackDB))
            let localSQL = localRows.map { r -> String in
                Self.insert(r, updated: r.at).replacingOccurrences(of: "'ses_main'", with: "'ses_local'").replacingOccurrences(of: "'msg_", with: "'lmsg_")
            }.joined(separator: ";")
            let customLocalSQL = customLocalRows.map { r -> String in
                Self.insert(r, updated: r.at).replacingOccurrences(of: "'ses_main'", with: "'ses_custom_local'").replacingOccurrences(of: "'msg_", with: "'clmsg_")
            }.joined(separator: ";")
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text);",
                "insert into session_v2 values ('ses_main', '오픈AI 플랜', null, null, 5), ('ses_local', '로컬 올라마', null, null, 6), ('ses_custom_local', '커스텀 로컬', null, null, 7);",
                "insert into kv values ('models-dev:v7:catalog', json_object('updatedAt', 1, 'digest', 'c2', 'base', '\(v7B64)'));",
                planRows.map { Self.insert($0, updated: $0.at) }.joined(separator: ";"),
                ";",
                localSQL,
                ";",
                customLocalSQL,
            ].joined()
            #expect(db.execute(schema))
        }
        let fbReader = OpenCodeSessionReader(database: fallbackDB, configDirectory: emptyConfig)
        let planRead = fbReader.read(title: "오픈AI 플랜")
        // 1,050,000 * 0.85 = 892,500 -> banker's rounding (toNearestOrEven) -> 892K.
        #expect(planRead.contextWindow == 1_050_000 && planRead.capsule?.ringNote == "6.3 Astra\n892K")
        let localRead = fbReader.read(title: "로컬 올라마")
        #expect(localRead.contextWindow == 0 && localRead.capsule?.ringNote == nil && localRead.capsule?.contextFill == nil)
        let customLocalRead = fbReader.read(title: "커스텀 로컬")
        #expect(customLocalRead.contextWindow == 0 && customLocalRead.capsule?.ringNote == nil && customLocalRead.capsule?.contextFill == nil)
    }

    @Test func appTextEffortHelpers() {
        #expect(AppText.normalizedEffort("High") == "high")
        #expect(AppText.normalizedEffort(" (XHigh) ") == "xhigh")
        #expect(AppText.normalizedEffort("default") == nil && AppText.normalizedEffort(" ") == nil && AppText.normalizedEffort(nil) == nil)
        #expect(AppText.ringNote(model: "claude-opus-5-5", limit: 600_000, effort: "high") == "Opus 5.5\n600K\n(high)")
        #expect(AppText.ringNote(model: "claude-opus-5-5", displayName: "Custom", limit: 600_000, effort: "XHigh") == "Custom\n600K\n(xhigh)")
        #expect(AppText.ringNote(model: "claude-opus-5-5", limit: 600_000, effort: "default") == "Opus 5.5\n600K")
        #expect(AppText.ringNote(model: "claude-opus-5-5", status: "압축됨", effort: "high") == "Opus 5.5\n압축됨\n(high)")
        #expect(AppText.appendingEffort("high", to: "Opus 5.5\n600K") == "Opus 5.5\n600K\n(high)")
        #expect(AppText.appendingEffort("low", to: "Opus 5.5\n600K\n(high)") == "Opus 5.5\n600K\n(high)")
        #expect(AppText.appendingEffort("default", to: "Opus 5.5\n600K") == "Opus 5.5\n600K")
        #expect(AppText.appendingEffort("high", to: nil) == nil)
        #expect(AppText.replacingEffort("medium", in: "Opus 5.5\n600K\n(high)") == "Opus 5.5\n600K\n(medium)")
        #expect(AppText.replacingEffort("medium", in: "Opus 5.5\n600K") == "Opus 5.5\n600K\n(medium)")
        #expect(AppText.replacingEffort("default", in: "Opus 5.5\n600K\n(high)") == "Opus 5.5\n600K\n(high)")
        #expect(AppText.replacingEffort("medium", in: nil) == nil)
    }

    @Test func modelVariantShowsReasoningEffortInRingNoteAndTurn() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-opencode-variant-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }

        let dbPath = AppPaths.join(folder, "opencode.db")
        let configDir = AppPaths.join(folder, "empty-config")
        try FileManager.default.createDirectory(atPath: configDir, withIntermediateDirectories: true)

        let r = Rows()
        let rows = [
            r.message("user", 0),
            r.request(1000, 2000, 3500, 300, 100, input: 1000, read: 50_000,
                      provider: "opencode-go", model: "deepseek-v4.1-flash", streamed: 3000, variant: "high"),
            r.message("idle", 4000, "succeeded"),
        ]
        do {
            let db = try #require(AppSQLite.openForWriting(dbPath))
            let schema: String = [
                "create table session_v2 (id text primary key, title text, parent_id text, time_archived integer, time_updated integer);",
                "create table session_message (id text primary key, session_id text, type text, seq integer, time_created integer, time_updated integer, data text);",
                "create table kv (key text primary key, value text);",
                "insert into session_v2 values ('ses_main', '추론 변형', null, null, 5);",
                "insert into kv values ('models-dev:v4:catalog', json_object('updatedAt', 1, 'body',",
                " json_object('opencode-go', json_object('models', json_object('deepseek-v4.1-flash', json_object('limit', json_object('context', 1000000)))))));",
                rows.map { Self.insert($0, updated: $0.at) }.joined(separator: ";"),
            ].joined()
            #expect(db.execute(schema))
        }

        let reader = OpenCodeSessionReader(database: dbPath, configDirectory: configDir)
        let read = reader.read(title: "추론 변형")
        let snap = try #require(read.capsule)
        #expect(snap.ringNote == "Deepseek V4.1 Flash\n850K\n(high)")
        #expect(snap.turn?.reasoningEffort == "high")
    }
}
