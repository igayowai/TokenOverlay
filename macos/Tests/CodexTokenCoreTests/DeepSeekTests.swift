import Foundation
import Testing
@testable import CodexTokenCore

/// The events DeepSeekChecks.cs builds (Event, Message), as text; ZstdTests.swift holds the same text as real frames.
enum DeepSeekFixtureText {
    static func message(_ time: Int64, _ output: Int64, model: String? = "deepseek-flash", firstPiece: Int64? = nil) -> String {
        "{\"type\":\"assistant/message\",\"seq\":0,\"time\":\(time),\"data\":{\"message\":{\"role\":\"assistant\""
            + (model.map { ",\"source\":{\"kind\":\"model\",\"provider\":\"" + ($0 == "deepseek-flash" ? "deepseek-official" : "openrouter") + "\",\"model\":\"" + $0 + "\"}" } ?? "")
            + "},\"usage\":{\"outputTokens\":\(output),\"inputTokens\":100,\"cacheReadTokens\":900},\"stream\":[{\"type\":\"reasoning-chunks\",\"time0\":\(firstPiece ?? time - 1000)},{\"type\":\"chunk\",\"time\":\(time - 100)}]}}"
    }

    static func event(_ type: String, _ time: Int64) -> String { "{\"type\":\"\(type)\",\"seq\":0,\"time\":\(time),\"data\":{}}" }

    static let task1 = [event("turn/start", 0), event("step/start", 1000), message(3000, 400), event("step/end", 3000),
                        event("step/start", 6000), message(8000, 600), event("step/end", 8000), event("turn/end", 10000)].joined(separator: "\n") + "\n"
    static let task2 = [event("turn/start", 20000), event("step/start", 21000), message(23000, 300, model: "deepseek-v4-pro"),
                        event("turn/end", 25000)].joined(separator: "\n") + "\n"
    static let running = event("turn/start", 30000) + "\n" + event("step/start", 30100) + "\n" + message(31000, 900) + "\n"
    static let task3 = [event("turn/start", 40000), event("step/start", 41000), message(43000, 100, model: "deepseek-v4-pro"),
                        event("step/start", 44000), message(46000, 100), event("step/start", 47000), message(49000, 100, model: "deepseek-v4-pro"),
                        event("turn/end", 50000)].joined(separator: "\n") + "\n"
    static let context = "{\"type\":\"request/context\",\"seq\":0,\"time\":500,\"data\":{\"provider\":\"deepseek-official\",\"model\":\"deepseek-flash\",\"contextWindow\":1000000}}\n"
    static let runningStart = event("turn/start", 30000) + "\n" + event("step/start", 30100) + "\n"
    static let rest = message(32000, 50) + "\n" + "{\"type\":\"turn/end\",\"seq\":0,\"time\":33000,\"data\":{\"turn\":3,\"reason\":{\"kind\":\"aborted\"}}}\n"

    static let all: [(String, String)] = [("task1", task1), ("task2", task2), ("running", running), ("task3", task3),
                                          ("context", context), ("runningStart", runningStart), ("rest", rest)]
}

/// DeepSeekChecks.cs: DSH's multi-frame session files, a worker task's rates counted like a Claude turn, its rows on
/// the Claude capsule, and the DSH desktop capsule. Left out: the drawn capsule images at two DPIs and the "no worker
/// rows on a waiting capsule" presentation check (drawing group), and the dump of this PC's real sessions (no check).
@Suite struct DeepSeekChecks {
    static func frame(_ name: String) -> [UInt8] { ZstdFixtures.frame(name) }
    static func near(_ value: Double?, _ expected: Double) -> Bool { value.map { abs($0 - expected) < 0.01 } ?? false }
    static var two: [UInt8] { frame("task1") + frame("task2") }

    @Test func tasksFromFrames() throws {
        let one = try #require(DeepSeekRateSource.lastTurn(Self.frame("task1")))
        #expect(one.output == 1000 && one.requests == 2)
        #expect(Self.near(one.tokensPerSecond, 100) && Self.near(one.requestTokensPerSecond, 250) && Self.near(one.modelTokensPerSecond, 500))
        let last = try #require(DeepSeekRateSource.lastTurn(Self.two))
        #expect(last.output == 300 && last.model == "deepseek-v4-pro")
        #expect(Self.near(last.tokensPerSecond, 60) && Self.near(last.requestTokensPerSecond, 150) && Self.near(last.modelTokensPerSecond, 300),
                "the last finished task of a two-frame file is read (frames are joined, not just the first)")
        #expect(DeepSeekRateSource.lastTurn(Self.two + Self.frame("running"))?.output == 300, "a task still running leaves the last finished one")
        #expect(DeepSeekRateSource.lastTurn(Self.two + Self.frame("task1").prefix(12))?.output == 300,
                "a frame still being written leaves the lines before it")

        var flash = last
        flash.model = "deepseek-flash"
        var none = last
        none.model = nil
        #expect(last.line == "DeepSeek V4 Pro 60.00 TPS" && last.ttftLine == "모델 150.00 TPS" && last.pureLine == "생성 300.00 TPS")
        #expect(flash.line == "DeepSeek V4.1 Flash 60.00 TPS" && none.line == "DeepSeek 60.00 TPS")

        func cache(_ read: Int64, _ miss: Int64) -> String? {
            var t = last
            t.cacheRead = read
            t.cacheMiss = miss
            return t.cacheLine
        }
        #expect(one.cacheRead == 1800 && one.cacheMiss == 200 && one.cacheLine == "캐시히트 90.0%")
        #expect(last.cacheRead == 900 && last.cacheMiss == 100)
        #expect(cache(41_280, 1_410) == "캐시히트 96.7%" && cache(99_999, 1) == "캐시히트 99.9%")
        #expect(cache(900, 0) == "캐시히트 100.0%" && cache(0, 0) == nil)

        var noRoutes = last
        noRoutes.providers = []
        #expect(one.providerLines == "deepseek-official" && last.providerLines == "openrouter")
        #expect(DeepSeekRateSource.lastTurn(Self.two + Self.frame("task3"))?.providerLines == "openrouter\ndeepseek-official")
        #expect(noRoutes.providerLines == nil, "provider: the task's routes, the most used first, one per line")
    }

    @Test func workerRows() {
        let stacked = WorkerRows.rows(right: ["모델 1.00 TPS", "생성 2.00 TPS", nil], left: "a\nb\nc\nd")
        #expect(stacked.map(\.left) == ["a", "b", "c", "d"])
        #expect(stacked.map(\.right) == ["모델 1.00 TPS", "생성 2.00 TPS", "", ""])
        let cacheOnly = WorkerRows.rows(right: ["모델 1.00 TPS", nil, "캐시히트 9.0%"], left: nil)
        #expect(cacheOnly.map(\.left) == ["", ""])
        #expect(cacheOnly.map(\.right) == ["모델 1.00 TPS", "캐시히트 9.0%"])
        #expect(WorkerRows.splitSubLine("DeepSeek V4 Pro 60.00 TPS") == ("DeepSeek V4 Pro", "60.00", "TPS"))
        #expect(WorkerRows.splitSubLine("모델 71.50 TPS") == ("모델", "71.50", "TPS"))
        #expect(WorkerRows.splitSubLine("모델 —") == ("모델", "—", ""))

        // The rows the Claude capsule gets (Mac: WorkerLine values), with the two settings.
        var task = DeepSeekTurn(output: 2277, seconds: 16.18, requestSeconds: 14.0, modelSeconds: 10.42, requests: 6,
                                model: "deepseek-flash", at: Date())
        task.cacheRead = 41_280
        task.cacheMiss = 1_410
        task.providers = ["deepseek-official", "openrouter-key2"]
        let expected = [WorkerLine(label: "DeepSeek V4.1 Flash", rate: "140.73 TPS"),
                        WorkerLine(label: "deepseek-official", rate: "모델 162.64 TPS"),
                        WorkerLine(label: "openrouter-key2", rate: "생성 218.52 TPS"),
                        WorkerLine(label: "", rate: "캐시히트 96.7%")]
        #expect(task.workerLines() == expected)
        #expect(task.workerLines(cache: false, provider: false).map(\.rate) == ["140.73 TPS", "모델 162.64 TPS", "생성 218.52 TPS"])
    }

    @Test func latestTaskOfTheCallingSession() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-deepseek-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: root) }
        let session = AppPaths.join(root, "--C-work--", "session-1")
        try FileManager.default.createDirectory(atPath: session, withIntermediateDirectories: true)
        try Data(Self.two).write(to: URL(fileURLWithPath: AppPaths.join(session, "session.v4.jsonl.zstd")))
        let at = Date(timeIntervalSince1970: 25)
        // Task 2 began at 20 s; the session that started the worker logged its call at 19 s.
        let called = [Date(timeIntervalSince1970: -300), Date(timeIntervalSince1970: 19)]
        let shown = DeepSeekRateSource(roots: [root, AppPaths.join(root, "missing")]).latest(now: at.addingTimeInterval(60), calls: called)
        #expect(shown?.output == 300 && shown?.started == Date(timeIntervalSince1970: 20))
        #expect(DeepSeekRateSource(roots: [root]).latest(now: at.addingTimeInterval(660), calls: called) == nil, "older than 10 minutes")
        #expect(DeepSeekRateSource(roots: [root]).latest(now: at.addingTimeInterval(60), calls: []) == nil)
        #expect(DeepSeekRateSource(roots: [root]).latest(now: at.addingTimeInterval(60), calls: [Date(timeIntervalSince1970: -60)]) == nil)
        #expect(DeepSeekRateSource(roots: [root]).latest(now: at.addingTimeInterval(60), calls: [Date(timeIntervalSince1970: 21)]) == nil,
                "a task that began more than a minute after the call, or before it, belongs to another session")

        #expect(DeepSeekRateSource.startsWorker(#"pwsh -NoProfile -File 'C:\Users\x\Documents\Claude\dsh-worker\run-worker.ps1' -WorkDir 'C:\w' -TaskFile 't.txt'"#))
        #expect(DeepSeekRateSource.startsWorker(#"& 'C:\Users\x\Documents\Claude\dsh-worker\node_modules\.bin\dsh.cmd' --profile headless --json "fix""#))
        #expect(!DeepSeekRateSource.startsWorker(#"Get-Content C:\Users\x\Documents\Claude\dsh-worker\README.md"#))
        #expect(!DeepSeekRateSource.startsWorker("pwsh -File run-worker.ps1"))
        // Mac: the worker's folder and its run script or node_modules/.bin/dsh.
        #expect(DeepSeekRateSource.startsWorker("pwsh -NoProfile -File ~/Projects/claude-config/dsh-worker/run-worker.ps1 -Worker ocgo"))
        #expect(DeepSeekRateSource.startsWorker("~/Projects/claude-config/dsh-worker/node_modules/.bin/dsh --profile headless --json fix"))
        #expect(!DeepSeekRateSource.startsWorker("cat ~/Projects/claude-config/dsh-worker/README.md"))

        // A sub-agent of the session launched the worker: its log sits in <session>/subagents/; another session has none.
        let claudeLogs = AppPaths.join(root, "claude")
        try FileManager.default.createDirectory(atPath: AppPaths.join(claudeLogs, "s1", "subagents"), withIntermediateDirectories: true)
        let agentCall = #"{"type":"assistant","isSidechain":true,"timestamp":"2026-10-20T10:11:01Z","message":{"role":"assistant","content":[{"type":"tool_use","name":"PowerShell","input":{"command":"pwsh -NoProfile -File 'C:\\Users\\x\\Documents\\Claude\\dsh-worker\\run-worker.ps1' -WorkDir 'C:\\w' -TaskFile 't.txt'"}}]}}"#
        try ("{\"type\":\"user\"}\n" + agentCall + "\n").write(toFile: AppPaths.join(claudeLogs, "s1", "subagents", "agent-a1.jsonl"),
                                                                atomically: true, encoding: .utf8)
        let agentTime = try #require(DeepSeekRateSource.parseDate("2026-10-20T10:11:01Z"))
        // The made-up log was written now, not on 2026-10-20: its recency is checked against the real clock.
        let sources = DeepSeekRateSource(roots: [root])
        #expect(sources.subagentCalls(mainLog: AppPaths.join(claudeLogs, "s1.jsonl"), now: Date()) == [agentTime])
        #expect(sources.subagentCalls(mainLog: AppPaths.join(claudeLogs, "s2.jsonl"), now: Date()).isEmpty,
                "a worker launched by one of the session's sub-agents counts for that session, not for another")
        #expect(DeepSeekRateSource.forThisMac(home: AppPaths.join(root, "nobody")).latest(now: Date(), calls: [Date()]) == nil)
    }

    @Test func frameWalkCompactionAndFirstToken() {
        #expect(DeepSeekEvents.frameEnds(Self.two) == [Self.frame("task1").count, Self.two.count])
        #expect(DeepSeekEvents.frameEnds(Self.two + Self.frame("task1").prefix(12)).count == 2 && DeepSeekEvents.frameEnds([]).isEmpty)

        let d = DeepSeekCompaction.default
        var low = d
        low.ratio = 0.476837158203125
        var off = d
        off.auto = false
        #expect(DeepSeekCompaction.point(1_000_000, d, outputCap: 256_000) == 678_464)
        #expect(DeepSeekCompaction.point(1_000_000, d, outputCap: 384_000) == 550_464)
        #expect(DeepSeekCompaction.point(1_048_576, d, outputCap: 256_000) == 727_040)
        #expect(DeepSeekCompaction.point(1_048_576, low, outputCap: 256_000) == 500_000)
        #expect(DeepSeekCompaction.point(1_000_000, low, outputCap: 384_000) == 476_837)
        #expect(DeepSeekCompaction.point(1_000_000, off, outputCap: 256_000) == 1_000_000)
        #expect(DeepSeekCompaction.point(0, d, outputCap: 256_000) == 0)
        #expect(DeepSeekCompaction.outputCap(provider: "opencode-go", model: "deepseek-v4.1-flash") == 384_000)
        #expect(DeepSeekCompaction.outputCap(provider: "deepseek-official", model: "deepseek-flash") == 256_000)
        let yaml: String = ["- id: agent-default-model\n  config:\n    thresholdRatio: 0.3\n# note: thresholdRatio: 0.2\n",
                            "- id: \"compaction-basic\"\n  name: \"@deepseek-ai/dsh-compaction-basic\"\n  config:\n    thresholdRatio: 0.476837158203125 # 500k\n",
                            "    headroomTokens: 32768\n    auto: false\n- id: locale\n  config:\n    auto: true\n"].joined()
        #expect(DeepSeekCompaction.parse(yaml) == DeepSeekCompaction.Setting(auto: false, ratio: 0.476837158203125, headroom: 32_768))
        #expect(DeepSeekCompaction.parse("- id: compaction-basic\r\n  config:\r\n    thresholdRatio: 1.5\r\n") == d)
        #expect(DeepSeekCompaction.parse("") == d)

        // The first token as DSH times it: block starts, usage and empty deltas are no token; a folded run counts from
        // its first piece.
        func streamed(_ pieces: String) -> String {
            "{\"type\":\"assistant/message\",\"seq\":0,\"time\":5000,\"data\":{\"usage\":{\"outputTokens\":10},\"stream\":[" + pieces + "]}}"
        }
        var stepAt: Int64? = 1000
        var noWindow: Int64 = 0
        let foldedLine = streamed("{\"type\":\"chunk\",\"time\":1500,\"chunk\":{\"type\":\"block-start\",\"index\":0}},"
            + "{\"type\":\"tool-call-chunks\",\"time0\":2500,\"index\":0},{\"type\":\"text-chunks\",\"time0\":3000,\"index\":1}")
        let folded = DeepSeekEvents.row(foldedLine, seq: 1, stepStart: &stepAt, window: &noWindow)
        stepAt = 1000
        let singleLine = streamed("{\"type\":\"chunk\",\"time\":1500,\"chunk\":{\"type\":\"text-delta\",\"text\":\"\"}},"
            + "{\"type\":\"chunk\",\"time\":1800,\"chunk\":{\"type\":\"usage\"}},{\"type\":\"chunk\",\"time\":2200,\"chunk\":{\"type\":\"reasoning-delta\",\"text\":\"a\"}}")
        let single = DeepSeekEvents.row(singleLine, seq: 2, stepStart: &stepAt, window: &noWindow)
        #expect(folded?.firstToken == 2500 && folded?.created == 1000 && folded?.completed == 5000)
        #expect(single?.firstToken == 2200)

        #expect(DeepSeekSessionReader.sessionTitle("긴 문서 요약 — DeepSeek Harness") == "긴 문서 요약")
        #expect(DeepSeekSessionReader.sessionTitle("DeepSeek Harness") == nil && DeepSeekSessionReader.sessionTitle(" — DeepSeek Harness") == nil)
        #expect(DeepSeekSessionReader.sessionTitle("x - DeepSeek Harness") == nil)
    }

    @Test func desktopCapsule() throws {
        let dsh = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-dsh-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dsh) }
        let projcache = AppPaths.join(dsh, "storages", "session_projcache", "sessions")
        try FileManager.default.createDirectory(atPath: projcache, withIntermediateDirectories: true)
        func cached(_ title: String) -> String { "{\"version\":7,\"record\":{\"rows\":{\"title\":{\"ver\":1,\"seq\":3,\"val\":\"" + title + "\"}}}}" }
        try cached("긴 문서 요약").write(toFile: AppPaths.join(projcache, "session-a.json"), atomically: true, encoding: .utf8)
        try cached("두 개").write(toFile: AppPaths.join(projcache, "session-b.json"), atomically: true, encoding: .utf8)
        try cached("두 개").write(toFile: AppPaths.join(projcache, "c.json"), atomically: true, encoding: .utf8)
        try "{ not json".write(toFile: AppPaths.join(projcache, "broken.json"), atomically: true, encoding: .utf8)
        let chat = AppPaths.join(dsh, "sessions", "--C-work--", "session-a")
        try FileManager.default.createDirectory(atPath: chat, withIntermediateDirectories: true)
        let logFile = AppPaths.join(chat, "session.v4.jsonl.zstd")
        try Data(Self.frame("context") + Self.frame("task1")).write(to: URL(fileURLWithPath: logFile))
        let profile = AppPaths.join(dsh, "cordis.patch.yml")
        try "- id: compaction-basic\n  config:\n    thresholdRatio: 0.476837158203125\n".write(toFile: profile, atomically: true, encoding: .utf8)

        let harness = DeepSeekSessionReader(home: dsh, profile: profile)
        let shown = harness.read(title: "긴 문서 요약")
        let snap = try #require(shown.capsule)
        let turn = try #require(snap.turn)
        #expect(shown.id == "session-a" && shown.error == nil && snap.app == .deepSeekHarness && snap.threadTitle == "긴 문서 요약")
        #expect(turn.output == 1000 && !turn.running)
        #expect(Self.near(turn.tokensPerSecond, 100) && Self.near(turn.modelTokensPerSecond, 250) && Self.near(turn.pureTokensPerSecond, 500))
        let fill: Double = snap.contextFill ?? 0
        #expect(shown.contextUsed == 1000 && shown.contextWindow == 1_000_000 && snap.ringNote == "Deepseek V4.1 Flash\n477K")
        #expect(abs(fill - 1000.0 / 476_837.0) < 1e-12)
        #expect(AppText.fixed(turn.modelTokensPerSecond!, 2) == "250.00" && AppText.fixed(turn.pureTokensPerSecond!, 2) == "500.00")
        #expect(AppText.fixed(turn.tokensPerSecond!, 2) == "100.00")

        // A new turn runs: the finished one stays, marked running; half a frame is left for the next read.
        let append = try FileHandle(forWritingTo: URL(fileURLWithPath: logFile))
        try append.seekToEnd()
        try append.write(contentsOf: Data(Self.frame("runningStart") + Self.frame("task2").prefix(10)))
        try append.close()
        let running = harness.read(windowTitle: "긴 문서 요약 — DeepSeek Harness").capsule?.turn
        #expect(running?.output == 1000 && running?.running == true)
        try Data(Self.frame("context") + Self.frame("task1") + Self.frame("runningStart") + Self.frame("rest")).write(to: URL(fileURLWithPath: logFile))
        let stopped = harness.read(title: "긴 문서 요약").capsule
        #expect(stopped?.turn?.output == 50 && stopped?.turn?.state == "중단" && stopped?.turn?.running == false)
        #expect(stopped?.history?.turns.count == 2,
                "new frames are read on; a turn the user stopped (aborted) reads 중단; the earlier turn moves to the list")

        try "- id: compaction-basic\n  config:\n    auto: false\n".write(toFile: profile, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: profile)
        #expect(harness.read(title: "긴 문서 요약").capsule?.ringNote == "Deepseek V4.1 Flash\n1M", "a changed profile moves the ring without a new line")
        #expect(harness.read(title: "두 개") == AppRead(id: nil, capsule: nil, error: "같은 제목의 DSH 세션이 여럿임"))
        #expect(harness.read(title: "없는 제목").error == "현재 화면 제목과 일치하는 DSH 세션 없음")
        #expect(harness.read(windowTitle: "DeepSeek Harness").error == "현재 화면 채팅 확인 대기")
        // No title readable (Mac only): the session whose log was written last.
        #expect(DeepSeekSessionReader(home: dsh, profile: profile).read(windowTitle: nil).capsule?.threadTitle == "긴 문서 요약")
        #expect(DeepSeekSessionReader(home: AppPaths.join(dsh, "none")).read(windowTitle: nil).error == "DSH 세션 기록 파일 없음")
    }

    @Test func dshHomeEnvironmentSupport() throws {
        let custom = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-dsh-env-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: custom) }

        #expect(DeepSeekCompaction.defaultHome(environment: ["DSH_HOME": "  \(custom) \n"]) == custom)
        #expect(DeepSeekCompaction.defaultHome(environment: ["DSH_HOME": "   "]) == AppPaths.join(AppPaths.home, ".dsh"))
        #expect(DeepSeekCompaction.defaultProfile(environment: ["DSH_HOME": custom])
                == AppPaths.join(custom, "profiles", "desktop", "cordis.patch.yml"))

        let projcache = AppPaths.join(custom, "storages", "session_projcache", "sessions")
        let chat = AppPaths.join(custom, "sessions", "ws", "s-env")
        let profileDir = AppPaths.join(custom, "profiles", "desktop")
        try FileManager.default.createDirectory(atPath: projcache, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: chat, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: profileDir, withIntermediateDirectories: true)
        try "{\"version\":7,\"record\":{\"rows\":{\"title\":{\"ver\":1,\"seq\":1,\"val\":\"환경 테스트\"}}}}"
            .write(toFile: AppPaths.join(projcache, "s-env.json"), atomically: true, encoding: .utf8)
        try Data(Self.frame("context") + Self.frame("task1")).write(to: URL(fileURLWithPath: AppPaths.join(chat, "session.v4.jsonl.zstd")))
        try "- id: compaction-basic\n  config:\n    auto: false\n"
            .write(toFile: AppPaths.join(profileDir, "cordis.patch.yml"), atomically: true, encoding: .utf8)

        let reader = DeepSeekSessionReader(environment: ["DSH_HOME": " \(custom) "])
        let read = reader.read(title: "환경 테스트")
        #expect(read.id == "s-env" && read.capsule?.turn?.output == 1000 && read.capsule?.ringNote == "Deepseek V4.1 Flash\n1M")
    }

    @Test func failedZstdFrameDoesNotAdvanceConsumed() throws {
        let dsh = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-dsh-corrupt-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dsh) }
        let projcache = AppPaths.join(dsh, "storages", "session_projcache", "sessions")
        let chat = AppPaths.join(dsh, "sessions", "ws", "s-corrupt")
        try FileManager.default.createDirectory(atPath: projcache, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: chat, withIntermediateDirectories: true)
        try "{\"version\":7,\"record\":{\"rows\":{\"title\":{\"ver\":1,\"seq\":1,\"val\":\"프레임 복구\"}}}}"
            .write(toFile: AppPaths.join(projcache, "s-corrupt.json"), atomically: true, encoding: .utf8)

        let logFile = AppPaths.join(chat, "session.v4.jsonl.zstd")
        let goodPrefix = Self.frame("context") + Self.frame("task1")
        let validTask2 = Self.frame("task2")
        // Corrupt only the trailing checksum byte so frameEnds still sees a complete frame boundary, but decode fails.
        var badTask2 = validTask2
        badTask2[badTask2.count - 1] ^= 0xFF
        #expect(DeepSeekEvents.frameEnds(goodPrefix + badTask2).count == 3)
        #expect(Zstd.decodeFrame(badTask2, at: 0) == nil)

        try Data(goodPrefix + badTask2).write(to: URL(fileURLWithPath: logFile))
        let reader = DeepSeekSessionReader(home: dsh, profile: AppPaths.join(dsh, "none.yml"))
        let first = reader.read(title: "프레임 복구")
        #expect(first.capsule?.turn?.output == 1000 && first.capsule?.history?.turns.count == 1)

        // Replace with valid task2 of identical byte length: because consumed did not advance past badTask2, it recovers!
        try Data(goodPrefix + validTask2).write(to: URL(fileURLWithPath: logFile))
        let second = reader.read(title: "프레임 복구")
        #expect(second.capsule?.turn?.output == 300 && second.capsule?.history?.turns.count == 2)
    }
}
