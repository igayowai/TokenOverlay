import Foundation
import Testing
@testable import CodexTokenCore

// Ports of the Windows ClaudeChecks.cs turn, cache-lifetime and context-ring checks (pc/tokenoverlay-main e0e3e10).
// Log lines copy the shapes Claude Code writes; ids, times and counts are made up.

private let base = Date(timeIntervalSince1970: 1_791_158_400) // 2026-10-05T00:00:00Z

private func at(_ seconds: Double) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.string(from: base.addingTimeInterval(seconds))
}

private func json(_ object: [String: Any]) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
}

private func user(_ prompt: String, _ seconds: Double, _ text: String = "hello", side: Bool = false, meta: Bool = false) -> String {
    json(["type": "user", "isSidechain": side, "isMeta": meta, "promptId": prompt, "timestamp": at(seconds),
          "message": ["role": "user", "content": [["type": "text", "text": text]]]])
}

private func tool(_ prompt: String, _ seconds: Double) -> String {
    json(["type": "user", "isSidechain": false, "promptId": prompt, "timestamp": at(seconds),
          "message": ["role": "user", "content": [["type": "tool_result", "content": "x"]]]])
}

private func assistant(_ id: String, _ seconds: Double, _ stop: String?, _ input: Int64, _ create: Int64, _ read: Int64,
                       _ output: Int64, speed: String? = "standard", side: Bool = false) -> String {
    json(["type": "assistant", "isSidechain": side, "timestamp": at(seconds),
          "message": ["id": id, "stop_reason": stop.map { $0 as Any } ?? NSNull(),
                      "usage": ["input_tokens": input, "cache_creation_input_tokens": create, "cache_read_input_tokens": read,
                                "output_tokens": output, "speed": speed.map { $0 as Any } ?? NSNull()]]])
}

private func duration(_ seconds: Double) -> String {
    json(["type": "system", "subtype": "turn_duration", "durationMs": 1, "timestamp": at(seconds)])
}

private func synthetic(_ id: String, _ seconds: Double) -> String {
    json(["type": "assistant", "isSidechain": false, "timestamp": at(seconds),
          "message": ["id": id, "model": "<synthetic>", "stop_reason": "stop_sequence",
                      "content": [["type": "text", "text": "No response requested."]],
                      "usage": ["input_tokens": 0, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0, "output_tokens": 0]]])
}

private func compactSummary(_ prompt: String, _ seconds: Double) -> String {
    json(["type": "user", "isCompactSummary": true, "promptId": prompt, "timestamp": at(seconds),
          "message": ["role": "user", "content": "summary"]])
}

private func cached(_ id: String, _ seconds: Double, _ input: Int64, _ create: Int64, _ read: Int64,
                    _ oneHour: Int64, _ fiveMin: Int64) -> String {
    json(["type": "assistant", "timestamp": at(seconds),
          "message": ["id": id, "stop_reason": "end_turn",
                      "usage": ["input_tokens": input, "cache_creation_input_tokens": create, "cache_read_input_tokens": read,
                                "output_tokens": 10,
                                "cache_creation": ["ephemeral_1h_input_tokens": oneHour, "ephemeral_5m_input_tokens": fiveMin]]]])
}

private func feed(_ reader: ClaudeTurnReader, _ lines: [String]) { lines.forEach(reader.processLine) }

private func scratchFolder(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("claude-turns-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite struct ClaudeTurns {
    @Test func modelNamesAreShortened() {
        #expect(ClaudeContext.shortModelName("claude-opus-5-5") == "Opus 5.5")
        #expect(ClaudeContext.shortModelName("claude-haiku-4-5-20251001") == "Haiku 4.5")
        #expect(ClaudeContext.shortModelName("gpt-6-astra") == "6 Astra")
        #expect(ClaudeContext.shortModelName("claude-fable-5-1[1m]+") == "Fable 5.1+")
        #expect(ClaudeContext.shortModelName(nil) == nil)
        #expect(ClaudeContext.shortModelName("<synthetic>") == "<synthetic>")
    }

    @Test func turnSequence() {
        let r = ClaudeTurnReader()
        #expect(r.snapshot() == nil, "empty session has no turn")
        r.processLine(user("a", 0))
        var s = r.snapshot()
        #expect(s?.turnID == "a" && s?.running == true && s?.seconds == nil && s?.state == "집계 대기",
                "first running turn shows no partial rate")
        feed(r, [assistant("m1", 2, "tool_use", 2, 100, 1000, 50), assistant("m1", 2, "tool_use", 2, 100, 1000, 50),
                 tool("a", 3), assistant("side", 4, "end_turn", 9, 9, 9, 999, side: true)])
        s = r.snapshot()
        #expect(s?.running == true && s?.seconds == nil, "tool call and sub-agent reply do not end the turn")
        r.processLine(assistant("m2", 10, "end_turn", 3, 0, 1100, 150))
        s = r.snapshot()
        #expect(s?.turnID == "a" && s?.input == 2205 && s?.cached == 2100 && s?.output == 200 && s?.total == 2405
                && s?.seconds == 10 && s?.tokensPerSecond == 20 && s?.state == "완료" && s?.running == false
                && s?.fastMode == "off", "per-response usage counted once, cache included in input, whole-turn seconds")
        r.processLine(user("a", 10.5, meta: true))
        s = r.snapshot()
        #expect(s?.turnID == "a" && s?.running == false, "meta record is not a prompt")
        r.processLine(user("b", 20))
        s = r.snapshot()
        #expect(s?.turnID == "a" && s?.running == true && s?.tokensPerSecond == 20, "previous completed turn visible while running")
        feed(r, [assistant("m3", 21, "tool_use", 1, 0, 10, 5, speed: "fast"), user("b", 22, "[Request interrupted by user]")])
        s = r.snapshot()
        #expect(s?.turnID == "b" && s?.state == "중단" && s?.output == 5 && s?.seconds == 2 && s?.fastMode == "on",
                "interrupted turn distinguished, fast speed read from that turn")
        feed(r, [user("c", 30), assistant("m4", 31, "tool_use", 1, 0, 10, 5, speed: "fast"), tool("c", 32),
                 assistant("m5", 34, nil, 1, 0, 10, 15, speed: "standard")])
        s = r.snapshot()
        #expect(s?.turnID == "b" && s?.running == true, "unknown stop reason keeps turn open")
        r.processLine(duration(34.1))
        s = r.snapshot()
        #expect(s?.turnID == "c" && s?.state == "완료" && s?.output == 20 && s?.seconds == 4 && s?.fastMode == "mixed",
                "turn_duration closes turn; mixed speed flagged")
        feed(r, [user("d", 40), assistant("m6", 41, "end_turn", 1, 0, 10, 5, speed: nil)])
        s = r.snapshot()
        #expect(s?.turnID == "d" && s?.fastMode == "unknown", "missing speed is unknown, not OFF")
        feed(r, [user("e", 50), assistant("m7", 50, "end_turn", 1, 0, 10, 5)])
        s = r.snapshot()
        #expect(s?.turnID == "e" && s?.tokensPerSecond == nil && s?.state == "기록 불완전", "zero duration cannot produce infinite rate")
    }

    @Test func peerMessageStartsItsOwnTurn() {
        let peer = ClaudeTurnReader()
        feed(peer, [user("p1", 0), assistant("pm1", 10, "end_turn", 1, 0, 0, 100),
                    json(["type": "user", "isMeta": true, "promptId": "p2", "origin": ["kind": "peer"], "timestamp": at(100),
                          "message": ["role": "user", "content": "from another session"]]),
                    assistant("pm2", 104, "end_turn", 1, 0, 0, 40)])
        let s = peer.snapshot()
        #expect(s?.turnID == "p2" && s?.output == 40 && s?.seconds == 4)
    }

    @Test func damagedLineSpoilsOnlyItsTurn() {
        let broken = ClaudeTurnReader()
        feed(broken, [user("z", 0), "{ broken record", assistant("m", 1, "end_turn", 1, 0, 0, 5)])
        #expect(broken.snapshot()?.input == nil, "malformed record is flagged")
        feed(broken, [user("y", 2), assistant("m2", 3, "end_turn", 1, 0, 0, 7)])
        let s = broken.snapshot()
        #expect(s?.problem == nil && s?.output == 7, "the next turn counts again")
        // A damaged trailing line after a completed turn must not invalidate the completed turn's totals.
        broken.processLine("{ damaged trailing metadata")
        let afterDone = broken.snapshot()
        #expect(afterDone?.turnID == "y" && afterDone?.problem == nil && afterDone?.input == 1
                && afterDone?.output == 7 && afterDone?.state == "완료")
    }

    @Test func localCommandSystemClosesEmptyTurn() {
        let reader = ClaudeTurnReader()
        feed(reader, [
            user("k1", 0),
            assistant("m1", 10, "end_turn", 1, 0, 0, 100),
            user("kc", 20, "<command-name>/compact</command-name>"),
        ])
        #expect(reader.snapshot()?.running == true)
        reader.processLine(json(["type": "system", "subtype": "local_command", "timestamp": at(21)]))
        let after = reader.snapshot()
        #expect(after?.turnID == "k1" && after?.running == false && after?.output == 100
                && after?.state == "완료" && reader.recent(5).count == 1)
        // A local_command record must not close a turn that already has assistant messages.
        feed(reader, [user("k2", 30), assistant("m2", 32, "tool_use", 1, 0, 0, 10)])
        reader.processLine(json(["type": "system", "subtype": "local_command", "timestamp": at(33)]))
        #expect(reader.snapshot()?.running == true)
    }

    @Test func turnWithoutEndDoesNotLeak() {
        let lost = ClaudeTurnReader()
        feed(lost, [user("p", 0), assistant("m", 1, "tool_use", 1, 0, 0, 5), user("q", 9),
                    assistant("n", 10, "end_turn", 1, 0, 0, 5), user("r", 20)])
        let s = lost.snapshot()
        #expect(s?.turnID == "q" && s?.running == true && s?.output == 5)
    }

    @Test func compactionKeepsTheLastRealTurn() {
        let compact = ClaudeTurnReader()
        feed(compact, [user("k1", 0), assistant("k1m", 10, "end_turn", 1, 0, 0, 100), compactSummary("ks", 20),
                       user("kc", 21, "<command-name>/compact</command-name>"),
                       user("ko", 21, "<local-command-stdout>Compacted</local-command-stdout>")])
        var s = compact.snapshot()
        #expect(s?.turnID == "k1" && s?.running == false && s?.output == 100, "after /compact the last real turn stays on display")
        compact.processLine(user("k2", 30))
        s = compact.snapshot()
        #expect(s?.turnID == "k1" && s?.running == true && s?.seconds == 10 && compact.recent(5).count == 1,
                "the command adds no history row")
        feed(compact, [assistant("k2m", 31, "tool_use", 1, 0, 0, 5), compactSummary("ks2", 32),
                       assistant("k2n", 34, "end_turn", 1, 0, 0, 15)])
        s = compact.snapshot()
        #expect(s?.turnID == "k2" && s?.output == 20 && s?.seconds == 4, "automatic compaction inside a turn does not split it")
    }

    @Test func taskNoticesAndStandInReplies() {
        let notice = ClaudeTurnReader()
        feed(notice, [user("n1", 0), assistant("n1m", 10, "end_turn", 1, 0, 0, 100),
                      user("n2", 100, "<task-notification> <task-id>x</task-id>")])
        var s = notice.snapshot()
        #expect(s?.turnID == "n1" && s?.running == false, "an unanswered task notice is not shown running")
        notice.processLine(synthetic("n2s", 100 + 8 * 3600))
        s = notice.snapshot()
        #expect(s?.turnID == "n1" && s?.running == false && s?.seconds == 10 && notice.recent(5).count == 1
                && notice.cache?.lastRequest == base.addingTimeInterval(10), "a stand-in reply adds no turn, row or cache refresh")
        notice.processLine(user("n3", 100 + 8 * 3600, "<task-notification> <task-id>y</task-id>"))
        s = notice.snapshot()
        #expect(s?.turnID == "n1" && s?.running == false, "a second unanswered notice stays idle")
        feed(notice, [user("n4", 40000, "<task-notification> <task-id>z</task-id>"), assistant("n4m", 40002, "tool_use", 1, 0, 0, 5)])
        s = notice.snapshot()
        #expect(s?.turnID == "n1" && s?.running == true, "a notice the model answers runs like any turn")
        feed(notice, [tool("n4", 40003), assistant("n4n", 40005, "end_turn", 1, 0, 0, 15)])
        s = notice.snapshot()
        #expect(s?.turnID == "n4" && s?.output == 20 && s?.seconds == 5 && s?.running == false, "an answered notice is timed from the notice")

        let standIn = ClaudeTurnReader()
        feed(standIn, [user("f1", 0), assistant("f1m", 3, "tool_use", 1, 0, 0, 30), tool("f1", 4), synthetic("f1s", 60)])
        s = standIn.snapshot()
        #expect(s?.turnID == "f1" && s?.running == false && s?.output == 30 && s?.seconds == 3,
                "a stand-in reply after real work ends the turn at its last real reply")
    }

    @Test func replayedRecordsAreReadOnce() {
        func once(_ line: String, _ uuid: String) -> String { "{\"uuid\":\"\(uuid)\"," + line.dropFirst() }
        let replay = ClaudeTurnReader()
        let replayed = [once(user("r1", 0), "u1"), once(assistant("r1m", 10, "end_turn", 1, 0, 0, 100), "u2")]
        feed(replay, replayed)
        feed(replay, [once(user("r2", 9000), "u3"), once(assistant("r2m", 9100, "tool_use", 1, 0, 0, 5), "u4")])
        feed(replay, replayed)
        feed(replay, [once(compactSummary("r2", 9200), "u5"), once(assistant("r2n", 9300, "end_turn", 1, 0, 0, 15), "u6")])
        let s = replay.snapshot()
        #expect(s?.turnID == "r2" && s?.output == 20 && s?.seconds == 300 && replay.recent(5).count == 2)
    }

    @Test func workerCallIsRemembered() {
        let caller = ClaudeTurnReader()
        caller.processLine(user("w1", 0))
        func toolCall(_ id: String, _ second: Double, _ command: String) -> String {
            json(["type": "assistant", "timestamp": at(second),
                  "message": ["id": id, "role": "assistant", "model": "claude-opus-5-5", "stop_reason": "tool_use",
                              "usage": ["input_tokens": 1, "output_tokens": 5],
                              "content": [["type": "tool_use", "id": id + "t", "name": "Bash", "input": ["command": command]]]]])
        }
        caller.processLine(toolCall("w1a", 5, "cat ~/Documents/Claude/dsh-worker/README.md"))
        caller.processLine(toolCall("w1b", 8, "pwsh -NoProfile -File ~/Documents/Claude/dsh-worker/run-worker.ps1 -Name r1"))
        #expect(caller.workerCalls == [base.addingTimeInterval(8)] && ClaudeTurnReader().workerCalls.isEmpty)
    }

    @Test func fileIsReadIncrementally() throws {
        let folder = try scratchFolder("file")
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("claude-turn-fixture.jsonl").path
        try (user("disk", 0) + "\n").write(toFile: path, atomically: false, encoding: .utf8)
        let disk = ClaudeTurnReader()
        _ = disk.read(path: path)
        let reply = assistant("m", 4, "end_turn", 10, 0, 90, 20)
        let half = reply.index(reply.startIndex, offsetBy: reply.count / 2)
        try append(String(reply[..<half]), to: path)
        #expect(disk.read(path: path)?.input == nil, "partial appended JSON retained until newline")
        try append(String(reply[half...]) + "\n", to: path)
        let s = disk.read(path: path)
        #expect(s?.total == 120 && s?.tokensPerSecond == 5, "incremental completion parsed")
        #expect(ClaudeTurnReader().read(path: path) == disk.read(path: path), "restart reconstruction equals incremental result")
        try (user("replaced", 0) + "\n").write(toFile: path, atomically: false, encoding: .utf8)
        #expect(disk.read(path: path)?.turnID == "replaced", "file truncation resets cursor")
        #expect(ClaudeTurnReader().read(path: path + ".missing")?.state == "로그 읽기 대기")
    }

    @Test func longLogIsReadInSlices() throws {
        let folder = try scratchFolder("slices")
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("long.jsonl").path
        // Over one 16 MiB slice: the first read is not caught up and shows nothing.
        let filler = json(["type": "progress", "data": String(repeating: "x", count: 1 << 20)])
        var text = user("t1", 0) + "\n" + assistant("m1", 2, "end_turn", 1, 0, 0, 10) + "\n"
        for _ in 0..<17 { text += filler + "\n" }
        text += user("t2", 10) + "\n" + assistant("m2", 14, "end_turn", 1, 0, 0, 40) + "\n"
        try text.write(toFile: path, atomically: false, encoding: .utf8)
        let reader = ClaudeTurnReader()
        #expect(reader.read(path: path) == nil && !reader.caughtUp && reader.recent(5).isEmpty && reader.context == 0)
        let s = reader.read(path: path)
        #expect(reader.caughtUp && s?.turnID == "t2" && s?.output == 40 && s?.seconds == 4 && reader.recent(5).count == 2)
    }

    @Test func reasoningEffortFromApiRequestBlob() {
        func blob(_ effort: String, side: Bool = false) -> String {
            json(["type": "api-request-blob", "isSidechain": side,
                  "message": ["output_config": ["effort": effort]]])
        }
        let r = ClaudeTurnReader()
        #expect(r.lastEffort == nil)
        feed(r, [user("t1", 0), blob("medium"), blob("low", side: true), assistant("m1", 4, "end_turn", 10, 0, 90, 40)])
        #expect(r.lastEffort == "medium")
        #expect(r.snapshot()?.turnID == "t1" && r.snapshot()?.reasoningEffort == "medium")

        feed(r, [user("t2", 10), assistant("m2", 12, "end_turn", 10, 0, 90, 20)])
        #expect(r.lastEffort == "medium" && r.snapshot()?.turnID == "t2" && r.snapshot()?.reasoningEffort == "medium")

        feed(r, [user("t3", 20), blob("High"), assistant("m3", 25, "end_turn", 10, 0, 90, 50)])
        #expect(r.lastEffort == "high")
        #expect(r.snapshot()?.turnID == "t3" && r.snapshot()?.reasoningEffort == "high")
        #expect(r.recent(5).map { "\($0.turn.turnID):\($0.turn.reasoningEffort ?? "-")" } == ["t3:high", "t2:medium", "t1:medium"])
    }

    private func append(_ text: String, to path: String) throws {
        let handle = try #require(FileHandle(forWritingAtPath: path))
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }
}

@Suite struct ClaudeSessionLookup {
    private let known = [ClaudeSessionEntry(cliSessionID: "1", title: "토큰"), ClaudeSessionEntry(cliSessionID: "2", title: "토큰 오버레이"),
                         ClaudeSessionEntry(cliSessionID: "3", title: "headphone")]

    @Test func splitPaneLabels() {
        #expect(ClaudeSessions.matchLabelTitle(known, label: "토큰 오버레이, 세션 이름 바꾸기") == "토큰 오버레이")
        #expect(ClaudeSessions.matchLabelTitle(known, label: "토큰, rename session") == "토큰")
        #expect(ClaudeSessions.matchLabelTitle(known, label: "headphone-lottery") == "headphone")
        #expect(ClaudeSessions.matchLabelTitle(known, label: "headphones") == nil)
        #expect(ClaudeSessions.matchLabelTitle(known, label: "토큰") == nil)
        #expect(ClaudeSessions.matchLabelTitle(known, label: "터미널") == nil)
    }

    @Test func documentTitles() {
        #expect(ClaudeSessions.sessionTitle(fromDocument: "작업 - Claude Code") == "작업")
        #expect(ClaudeSessions.sessionTitle(fromDocument: "일반 채팅 - Claude") == nil)
        #expect(ClaudeSessions.sessionTitle(fromDocument: " - Claude Code") == nil)
        #expect(ClaudeSessions.visibleTitle(documentNames: ["작업 - Claude Code", "작업 - Claude Code"], windowName: "Claude") == ("작업", nil))
        #expect(ClaudeSessions.visibleTitle(documentNames: ["팝아웃"], windowName: "팝아웃") == ("팝아웃", nil),
                "a popped-out session window carries the bare title")
        #expect(ClaudeSessions.visibleTitle(documentNames: [], windowName: "Claude") == (nil, "현재 화면 채팅 확인 대기"))
        #expect(ClaudeSessions.visibleTitle(documentNames: ["일반 채팅"], windowName: "Claude")
                == (nil, "Claude Code 탭 세션이 아님 · 로컬 턴 기록 없음"))
        #expect(ClaudeSessions.visibleTitle(documentNames: ["a - Claude Code", "b - Claude Code"], windowName: "Claude").title == nil)
    }

    @Test func uniqueTitle() {
        let entries = [ClaudeSessionEntry(cliSessionID: "1", title: "same"), ClaudeSessionEntry(cliSessionID: "2", title: "same"),
                       ClaudeSessionEntry(cliSessionID: "3", title: "only")]
        #expect(ClaudeSessions.matchUniqueTitle(entries, title: "only") == "3", "unique title connects")
        #expect(ClaudeSessions.matchUniqueTitle(entries, title: "same") == nil, "duplicate title waits instead of guessing")
        #expect(ClaudeSessions.matchUniqueTitle(entries, title: "none") == nil, "unknown title waits")
        #expect(ClaudeSessions.find(windowTitle: "only - Claude Code", in: entries)?.cliSessionID == "3")
        #expect(ClaudeSessions.find(windowTitle: "only", in: entries)?.cliSessionID == "3")
        #expect(ClaudeSessions.find(windowTitle: "same - Claude Code", in: entries) == nil)
    }

    @Test func noTitleFallsBackToTheMostRecentlyShownSession() {
        let old = Date(timeIntervalSince1970: 1_000)
        let entries = [ClaudeSessionEntry(cliSessionID: "a", title: "a", lastFocusedAt: old.addingTimeInterval(50), written: old.addingTimeInterval(900)),
                       ClaudeSessionEntry(cliSessionID: "b", title: "b", lastFocusedAt: old.addingTimeInterval(100), written: old),
                       ClaudeSessionEntry(cliSessionID: "c", title: "c", written: old.addingTimeInterval(80))]
        #expect(ClaudeSessions.find(windowTitle: nil, in: entries)?.cliSessionID == "b")
        #expect(ClaudeSessions.find(windowTitle: "  ", in: entries)?.cliSessionID == "b")
        #expect(ClaudeSessions.find(windowTitle: nil, in: []) == nil)
    }

    @Test func sessionIDs() {
        let id = "0b8e5f1c-3a4d-4e2f-9c1a-2b3c4d5e6f70"
        #expect(ClaudeSessions.isSessionID(id) && ClaudeSessions.isSessionID(id.uppercased()))
        #expect(ClaudeSessions.isSessionID("{" + id + "}") && ClaudeSessions.isSessionID(id.replacingOccurrences(of: "-", with: "")))
        #expect(!ClaudeSessions.isSessionID("../x") && !ClaudeSessions.isSessionID(id + "/") && !ClaudeSessions.isSessionID(""))
    }

    @Test func sourceFollowsTheWindowTitle() throws {
        let root = try scratchFolder("source")
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appendingPathComponent("claude-code-sessions/acct/org")
        let projects = root.appendingPathComponent("projects")
        let bridge = root.appendingPathComponent("bridge")
        for folder in [sessions, projects.appendingPathComponent("-work-a"), projects.appendingPathComponent("-work-b"), bridge] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let shown = UUID().uuidString.lowercased(), other = UUID().uuidString.lowercased(), archived = UUID().uuidString.lowercased()
        func meta(_ name: String, _ id: String, _ title: String, focused: Int64, archived: Bool = false) throws {
            try json(["cliSessionId": id, "title": title, "isArchived": archived, "lastFocusedAt": focused, "model": "claude-opus-5-5"])
                .write(to: sessions.appendingPathComponent("local_\(name).json"), atomically: true, encoding: .utf8)
        }
        try meta("1", shown, "토큰 오버레이", focused: 2_000)
        try meta("2", other, "다른 작업", focused: 1_000)
        try meta("3", archived, "보관됨", focused: 3_000, archived: true)
        let log = [user("t1", 0), json(["type": "assistant", "timestamp": at(4), "requestId": "req_1",
                                        "message": ["id": "m1", "model": "claude-opus-5-5", "stop_reason": "end_turn",
                                                    "usage": ["input_tokens": 10, "cache_creation_input_tokens": 0,
                                                              "cache_read_input_tokens": 199_990, "output_tokens": 40]]]),
                   user("t2", 10), assistant("m2", 12, "tool_use", 1, 0, 199_999, 5)].joined(separator: "\n") + "\n"
        let logPath = projects.appendingPathComponent("-work-a/\(shown).jsonl")
        try log.write(to: logPath, atomically: true, encoding: .utf8)
        let settings = root.appendingPathComponent("settings.json")
        try #"{"modelSettings":{"claude-opus-5-5":{"autoCompactWindow":400000}}}"#.write(to: settings, atomically: true, encoding: .utf8)

        let index = ClaudeSessionIndex(sessionRoots: [root.appendingPathComponent("claude-code-sessions")], projectsRoot: projects)
        #expect(index.entries().count == 2, "archived sessions are left out")
        #expect(index.findLog(shown) == logPath.path && index.findLog(other) == nil && index.findLog("../x") == nil)
        #expect(index.title(of: shown) == "토큰 오버레이")

        let source = ClaudeSessionSource(index: index, bridgeFolder: bridge, settingsPath: settings.path)
        var seen: [String: Int] = [:]
        source.modelRate = { responses in
            seen[responses.first?.requestID ?? "-", default: 0] += 1
            return ModelRate(seconds: 2, requests: responses.count, note: nil)
        }
        let now = base.addingTimeInterval(60)
        let result = source.poll(windowTitle: "토큰 오버레이 - Claude Code", now: now)
        #expect(result.sessionID == shown && result.error == nil && !result.byFallback && result.title == "토큰 오버레이")
        let capsule = try #require(result.snapshot?.capsule)
        #expect(capsule.app == .claude && capsule.threadID == shown && capsule.threadTitle == "토큰 오버레이")
        #expect(capsule.turn?.turnID == "t1" && capsule.turn?.running == true && capsule.turn?.output == 40
                && capsule.turn?.modelSeconds == 2, "the finished turn shows while t2 runs, with its telemetry")
        #expect(capsule.history?.turns.map(\.turnID) == ["t1"] && capsule.history?.turns.first?.modelSeconds == 2)
        #expect(result.snapshot?.displayedResponses == [ClaudeResponse(requestID: "req_1", output: 40, at: base.addingTimeInterval(4))])
        #expect(capsule.contextFill == 200_000.0 / 400_000 && capsule.ringNote == "Opus 5.5\n400K")
        #expect(capsule.cacheNote == nil && capsule.cacheBar == nil && capsule.historyFooter == nil)
        #expect(seen["req_1"] == 2)

        // The plugin's fresh report moves the ring window and the cache's last request.
        try json(["v": 1, "aliveAt": Int64(now.timeIntervalSince1970 * 1000) - 20_000, "window": 800_000,
                  "lastAt": Int64(base.addingTimeInterval(30).timeIntervalSince1970 * 1000)])
            .write(to: bridge.appendingPathComponent(shown + ".json"), atomically: true, encoding: .utf8)
        let bridged = try #require(source.poll(windowTitle: "토큰 오버레이 - Claude Code", now: now).snapshot)
        #expect(bridged.capsule.contextFill == 0.25 && bridged.capsule.ringNote == "Opus 5.5\n800K" && bridged.bridgeWindow == 800_000)
        #expect(bridged.cache?.lastRequest == base.addingTimeInterval(30))

        let unknown = source.poll(windowTitle: "모르는 제목 - Claude Code", now: now)
        #expect(unknown.sessionID == nil && unknown.error == "현재 화면 제목과 일치하는 유일한 로컬 Claude 세션을 확인할 수 없음"
                && unknown.sessionVersion != result.sessionVersion)
        let noLog = source.poll(windowTitle: "다른 작업 - Claude Code", now: now)
        #expect(noLog.sessionID == nil && noLog.error == "세션 로그를 찾을 수 없음")
        let fallback = source.poll(windowTitle: nil, now: now)
        #expect(fallback.sessionID == shown && fallback.byFallback && fallback.title == "토큰 오버레이")
        let viaDocuments = source.poll(documentNames: ["토큰 오버레이 - Claude Code"], windowName: "Claude", now: now)
        #expect(viaDocuments.sessionID == shown && !viaDocuments.byFallback)
        let chat = source.poll(documentNames: ["일반 채팅"], windowName: "Claude", now: now)
        #expect(chat.sessionID == nil && chat.error == "Claude Code 탭 세션이 아님 · 로컬 턴 기록 없음")
        #expect(source.read(sessionID: shown, title: nil, now: now)?.capsule.turn?.turnID == "t1")
    }

    @Test func sourceUsesLogEffortBeforeSettingsFallback() throws {
        let root = try scratchFolder("source-effort")
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appendingPathComponent("claude-code-sessions/acct/org")
        let projects = root.appendingPathComponent("projects")
        let bridge = root.appendingPathComponent("bridge")
        for folder in [sessions, projects.appendingPathComponent("-work-a"), bridge] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let id = UUID().uuidString.lowercased()
        try json(["cliSessionId": id, "title": "Effort 세션", "isArchived": false, "lastFocusedAt": 2_000, "model": "claude-opus-5-5"])
            .write(to: sessions.appendingPathComponent("local_1.json"), atomically: true, encoding: .utf8)
        let logPath = projects.appendingPathComponent("-work-a/\(id).jsonl")
        let initialLog = [
            user("t1", 0),
            json(["type": "assistant", "timestamp": at(4),
                  "message": ["id": "m1", "model": "claude-opus-5-5", "stop_reason": "end_turn",
                              "usage": ["input_tokens": 10, "cache_creation_input_tokens": 0,
                                        "cache_read_input_tokens": 199_990, "output_tokens": 40]]]),
        ].joined(separator: "\n") + "\n"
        try initialLog.write(to: logPath, atomically: true, encoding: .utf8)
        let settings = root.appendingPathComponent("settings.json")
        try #"{"effortLevel":"medium","modelSettings":{"claude-opus-5-5":{"autoCompactWindow":400000}}}"#
            .write(to: settings, atomically: true, encoding: .utf8)

        let index = ClaudeSessionIndex(sessionRoots: [root.appendingPathComponent("claude-code-sessions")], projectsRoot: projects)
        let source = ClaudeSessionSource(index: index, bridgeFolder: bridge, settingsPath: settings.path)
        let now = base.addingTimeInterval(60)

        let fallbackSnap = try #require(source.read(sessionID: id, title: "Effort 세션", now: now))
        #expect(fallbackSnap.capsule.turn?.reasoningEffort == nil)
        #expect(fallbackSnap.capsule.ringNote == "Opus 5.5\n400K\n(medium)")

        let updatedLog = initialLog + [
            user("t2", 10),
            json(["type": "api-request-blob", "message": ["output_config": ["effort": "high"]]]),
            json(["type": "assistant", "timestamp": at(14),
                  "message": ["id": "m2", "model": "claude-opus-5-5", "stop_reason": "end_turn",
                              "usage": ["input_tokens": 10, "cache_creation_input_tokens": 0,
                                        "cache_read_input_tokens": 199_990, "output_tokens": 50]]]),
        ].joined(separator: "\n") + "\n"
        try updatedLog.write(to: logPath, atomically: true, encoding: .utf8)

        let observedSnap = try #require(source.read(sessionID: id, title: "Effort 세션", now: now))
        #expect(observedSnap.capsule.turn?.reasoningEffort == "high")
        #expect(observedSnap.capsule.ringNote == "Opus 5.5\n400K\n(high)")
    }
}

@Suite struct ClaudeCacheLifetime {
    private let lastAt = Date(timeIntervalSince1970: 1_791_158_400 + 62) // 2026-10-05T00:01:02Z

    private func cacheReader() -> ClaudeTurnReader {
        let r = ClaudeTurnReader()
        feed(r, [user("c1", 0), cached("r1", 2, 10, 100_000, 0, 100_000, 0), cached("r1", 2, 10, 100_000, 0, 100_000, 0),
                 user("c2", 60), cached("r2", 62, 10, 1_000, 100_000, 1_000, 0)])
        return r
    }

    @Test func sessionSumsAndLifetime() throws {
        let r = cacheReader()
        let state = try #require(r.cache)
        #expect(state == ClaudeCacheState(sessionInput: 201_020, sessionCached: 100_000, lastRequest: lastAt, ttlMinutes: 60,
                                          lastContext: 101_010, compacted: false),
                "session sums count each response once; lifetime from the 1-hour write; last request and its context")
        let turns = r.recent(5).map(\.turn)
        #expect(turns[0].restored == false && turns[1].restored == true, "a turn that wrote most of its context is marked rebuilt")
        #expect(state.sessionReadShare.map { ($0 * 100).rounded() } == 50)
    }

    @Test func minutesLeftAndLapse() throws {
        let state = try #require(cacheReader().cache)
        #expect(abs(state.remainingMinutes(now: lastAt.addingTimeInterval(13 * 60))! - 47) < 1e-9)
        #expect(abs(state.remainingMinutes(now: lastAt.addingTimeInterval(52.5 * 60))! - 7.5) < 1e-9)
        #expect(state.isAlive(now: lastAt.addingTimeInterval(13 * 60)) && !state.isLapsed(now: lastAt.addingTimeInterval(13 * 60)))
        #expect(state.contextToRebuild(now: lastAt.addingTimeInterval(13 * 60)) == nil)
        #expect(state.isLapsed(now: lastAt.addingTimeInterval(61 * 60)) && state.contextToRebuild(now: lastAt.addingTimeInterval(61 * 60)) == 101_010)
        let timeless = ClaudeCacheState(sessionInput: 1000, sessionCached: 960)
        #expect(timeless.remainingMinutes(now: lastAt) == nil && !timeless.isLapsed(now: lastAt) && !timeless.isAlive(now: lastAt))
        #expect(timeless.sessionReadShare == 0.96 && ClaudeCacheState(sessionInput: 0, sessionCached: 0).sessionReadShare == nil)
    }

    @Test func compactionThenLapse() throws {
        let compacted = ClaudeTurnReader()
        feed(compacted, [user("k1", 0), cached("p1", 2, 10, 1_000, 300_000, 1_000, 0),
                         json(["type": "system", "subtype": "compact_boundary", "timestamp": at(30)])])
        let after = try #require(compacted.cache)
        #expect(after.compacted && after.lastContext == 0)
        #expect(after.isLapsed(now: lastAt.addingTimeInterval(61 * 60)) && after.contextToRebuild(now: lastAt.addingTimeInterval(61 * 60)) == nil)
        #expect(after.sessionReadShare == 300_000.0 / 301_010 && Int((after.sessionReadShare! * 100).rounded()) == 100)
        #expect(Int(after.remainingMinutes(now: lastAt.addingTimeInterval(13 * 60))!.rounded(.up)) == 46,
                "a compacted chat whose cache is alive still has its minutes")
        feed(compacted, [user("k2", 40), cached("p2", 41, 10, 30_000, 0, 30_000, 0)])
        #expect(compacted.cache?.compacted == false && compacted.cache?.lastContext == 30_010,
                "the first request after a compaction brings the usual countdown back")
    }

    @Test func fiveMinuteWrite() {
        let sub = ClaudeTurnReader()
        feed(sub, [user("s1", 0), cached("q1", 1, 10, 30_000, 0, 0, 30_000)])
        #expect(sub.cache?.ttlMinutes == 5)
    }

    @Test func pluginPingKeepsTheCache() throws {
        let folder = try scratchFolder("bridge")
        defer { try? FileManager.default.removeItem(at: folder) }
        let wallNow = Date()
        func ms(_ minutesAgo: Double) -> Int64 { Int64((wallNow.timeIntervalSince1970 - minutesAgo * 60) * 1000) }
        let pinged = UUID().uuidString.lowercased()
        try json(["v": 1, "sessionId": pinged, "aliveAt": ms(0.2), "busy": false, "lastAt": ms(30), "context": 301_010,
                  "compacted": false, "handled": "r1", "pid": 4321,
                  "ping": ["request": "r1", "at": ms(30), "ok": true, "read": 300_000, "write": 0]])
            .write(to: folder.appendingPathComponent(pinged + ".json"), atomically: true, encoding: .utf8)
        let bridge = try #require(ClaudeCacheBridge.of(sessionID: pinged, folder: folder))
        #expect(bridge.handled == "r1" && bridge.pingOK && bridge.pingRead == 300_000 && bridge.context == 301_010 && bridge.pid == 4321)
        #expect(bridge.isFresh(now: wallNow) && !bridge.isFresh(now: wallNow.addingTimeInterval(5 * 60)))
        #expect(ClaudeCacheBridge.read(path: folder.appendingPathComponent("none.json").path) == nil)
        #expect(ClaudeCacheBridge.of(sessionID: "../x", folder: folder) == nil)
        let hourAgo = ClaudeCacheState(sessionInput: 1, sessionCached: 1, lastRequest: wallNow.addingTimeInterval(-3600),
                                       ttlMinutes: 60, lastContext: 301_010)
        let kept = hourAgo.merged(with: bridge)
        #expect(abs(kept.remainingMinutes(now: wallNow)! - 30) < 0.1, "the plugin's ping keeps an old log alive")
        var reportedCompaction = bridge
        reportedCompaction.compacted = true; reportedCompaction.compactedAt = wallNow
        #expect(hourAgo.merged(with: reportedCompaction).compacted == false, "whether the session was compacted is the log's alone")
        #expect(hourAgo.merged(with: nil) == hourAgo)
        var older = bridge; older.lastAt = wallNow.addingTimeInterval(-7200)
        #expect(hourAgo.merged(with: older) == hourAgo, "an older plugin time does not move the log's")
    }

    @Test func bridgeFieldsAreRead() throws {
        let folder = try scratchFolder("bridge-fields")
        defer { try? FileManager.default.removeItem(at: folder) }
        let wallNow = Date()
        func ms(_ minutesAgo: Double) -> Int64 { Int64((wallNow.timeIntervalSince1970 - minutesAgo * 60) * 1000) }
        func write(_ name: String, _ object: [String: Any]) throws {
            try json(object).write(to: folder.appendingPathComponent(name + ".json"), atomically: true, encoding: .utf8)
        }
        try write("code3", ["v": 1, "code": 3, "aliveAt": ms(0.2), "handled": "", "ping": ["request": "keep-1", "at": ms(10), "ok": true, "auto": true]])
        try write("code4", ["v": 1, "code": 4, "aliveAt": ms(0.2), "busy": true, "handled": "", "compactHandled": "c1",
                            "compact": ["request": "c1", "at": ms(1), "ok": true]])
        try write("code5", ["v": 1, "code": 5, "aliveAt": ms(0.2), "handled": "",
                            "attempt": ["at": ms(19), "by": "auto", "done": ms(18.9), "via": "api", "ok": true]])
        func read(_ name: String) -> ClaudeCacheBridge? { ClaudeCacheBridge.read(path: folder.appendingPathComponent(name + ".json").path) }
        let c3 = try #require(read("code3")), c4 = try #require(read("code4")), c5 = try #require(read("code5"))
        #expect(c3.code == 3 && c3.pingAuto && c3.pingOK && !c3.busy && c3.compactHandled == "" && c3.compactAt == nil && !c3.compactOK)
        #expect(c4.code == 4 && c4.busy && c4.compactHandled == "c1" && c4.compactOK && c4.compactAt != nil && c4.attempt == nil)
        let attempt = try #require(c5.attempt)
        #expect(attempt.by == "auto" && attempt.via == "api" && attempt.ok && attempt.reason == nil && attempt.done != nil
                && abs(attempt.at.timeIntervalSince(wallNow) / 60 + 19) < 0.01)
    }
}

@Suite struct ClaudeContextRing {
    @Test func limitsFromSettings() throws {
        let folder = try scratchFolder("ring")
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = folder.appendingPathComponent("settings.json").path
        try #"{"model":"x","modelSettings":{"claude-opus-5-5":{"autoCompactWindow":400000},"claude-sonnet-5-5[1m]":{"autoCompactWindow":800000},"bad":{"autoCompactWindow":"x"}}}"#
            .write(toFile: settings, atomically: true, encoding: .utf8)
        #expect(ClaudeContext.claudeLimit(model: "claude-opus-5-5", settingsPath: settings) == 400_000)
        #expect(ClaudeContext.claudeLimit(model: "claude-sonnet-5-5", settingsPath: settings) == 800_000)
        #expect(ClaudeContext.claudeLimit(model: "bad", settingsPath: settings) == ClaudeContext.defaultClaudeWindow)
        #expect(ClaudeContext.claudeLimit(model: "claude-opus-5-5", settingsPath: settings + ".missing") == ClaudeContext.defaultClaudeWindow)
        #expect(ClaudeContext.claudeFill(context: 200_000, model: "claude-opus-5-5", settingsPath: settings) == 0.5)
        #expect(ClaudeContext.claudeFill(context: 0, model: "claude-opus-5-5", settingsPath: settings) == nil)
        #expect(ClaudeContext.claudeNote(model: "claude-opus-5-5", settingsPath: settings) == "Opus 5.5\n400K")
        #expect(ClaudeContext.claudeNote(model: nil, settingsPath: settings) == "1M")
    }

    @Test func notes() {
        #expect(ClaudeContext.note(model: "gpt-6-astra", limit: 272_000) == "6 Astra\n272K")
        #expect(ClaudeContext.note(model: "claude-opus-5-5", limit: 0) == nil)
        #expect(ClaudeContext.note(model: nil, limit: 999_400) == "999K")
        #expect(ClaudeContext.note(model: nil, limit: 1_048_576) == "1M")
        #expect(ClaudeContext.note(model: nil, limit: 1_500_000) == "1.5M")
    }

    @Test func effortsFromSettingsAndPrecedence() throws {
        let folder = try scratchFolder("effort-settings")
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = folder.appendingPathComponent("settings.json").path
        try #"{"effortLevel":"medium","modelSettings":{"claude-opus-5-5":{"autoCompactWindow":400000,"effortLevel":"High"},"claude-sonnet-5-5[1m]":{"autoCompactWindow":800000,"effortLevel":"max"},"claude-haiku-4-5":{"autoCompactWindow":200000,"effortLevel":"default"}}}"#
            .write(toFile: settings, atomically: true, encoding: .utf8)

        #expect(ClaudeContext.claudeEffort(model: "claude-opus-5-5", settingsPath: settings) == "high")
        #expect(ClaudeContext.claudeEffort(model: "claude-sonnet-5-5", settingsPath: settings) == "max")
        #expect(ClaudeContext.claudeEffort(model: "claude-haiku-4-5", settingsPath: settings) == "medium",
                "default model effort falls back to top-level effortLevel")
        #expect(ClaudeContext.claudeEffort(model: "claude-unknown", settingsPath: settings) == "medium")
        #expect(ClaudeContext.claudeEffort(model: nil, settingsPath: settings) == "medium")
        #expect(ClaudeContext.claudeEffort(model: "claude-opus-5-5", settingsPath: settings + ".missing") == nil)

        #expect(ClaudeContext.note(model: "claude-opus-5-5", limit: 400_000, effort: "xhigh") == "Opus 5.5\n400K\n(xhigh)")
        #expect(ClaudeContext.note(model: nil, limit: 1_000_000, effort: "high") == "1M\n(high)")
        #expect(ClaudeContext.note(model: "claude-opus-5-5", limit: 0, effort: "high") == nil)

        #expect(ClaudeContext.claudeNote(model: "claude-opus-5-5", settingsPath: settings) == "Opus 5.5\n400K\n(high)")
        #expect(ClaudeContext.claudeNote(model: "claude-sonnet-5-5", settingsPath: settings) == "Sonnet 5.5\n800K\n(max)")
        #expect(ClaudeContext.claudeNote(model: nil, settingsPath: settings) == "1M\n(medium)")
        #expect(ClaudeContext.claudeNote(model: "claude-opus-5-5", effort: "low", settingsPath: settings) == "Opus 5.5\n400K\n(low)",
                "explicit effort argument beats settings.json")
    }

    @Test func pluginWindowBeatsSettings() throws {
        let folder = try scratchFolder("ringbridge")
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = folder.appendingPathComponent("settings.json").path
        try #"{"modelSettings":{"claude-opus-5-5":{"autoCompactWindow":400000}}}"#.write(toFile: settings, atomically: true, encoding: .utf8)
        let session = UUID().uuidString.lowercased()
        let now = Date()
        try json(["v": 1, "aliveAt": Int64(now.timeIntervalSince1970 * 1000) - 20_000, "window": 600_000, "threshold": 567_000])
            .write(to: folder.appendingPathComponent(session + ".json"), atomically: true, encoding: .utf8)
        let window = ClaudeCacheBridge.window(sessionID: session, now: now, folder: folder)
        #expect(window == 600_000)
        #expect(ClaudeCacheBridge.window(sessionID: session, now: now.addingTimeInterval(5 * 60), folder: folder) == nil)
        #expect(ClaudeCacheBridge.window(sessionID: UUID().uuidString, now: now, folder: folder) == nil)
        #expect(ClaudeContext.claudeFill(context: 528_000, model: "claude-opus-5-5", window: window, settingsPath: settings) == 0.88)
        #expect(ClaudeContext.claudeNote(model: "claude-opus-5-5", window: window, settingsPath: settings) == "Opus 5.5\n600K")
    }

    @Test func levels() {
        #expect(ClaudeContext.level(0.49) == .fresh && ClaudeContext.level(0.5) == .middle && ClaudeContext.level(0.8) == .soon)
    }

    @Test func contextAfterCompaction() {
        let ring = ClaudeTurnReader()
        feed(ring, [user("g1", 0), json(["type": "assistant", "timestamp": at(1),
                                         "message": ["id": "m1", "model": "claude-opus-5-5", "stop_reason": "end_turn",
                                                     "usage": ["input_tokens": 10, "cache_creation_input_tokens": 1_000,
                                                               "cache_read_input_tokens": 150_000, "output_tokens": 5]]])])
        #expect(ring.context == 151_010 && ring.lastModel == "claude-opus-5-5")
        ring.processLine(json(["type": "system", "subtype": "compact_boundary", "timestamp": at(2)]))
        #expect(ring.context == 0, "nothing after a compaction that logs no summary size")

        func boundary(_ post: Int64, _ second: Double) -> String {
            json(["type": "system", "subtype": "compact_boundary", "timestamp": at(second),
                  "compactMetadata": ["trigger": "manual", "preTokens": 300_000, "postTokens": post]])
        }
        func reply(_ id: String, _ context: Int64, _ second: Double, _ model: String = "claude-opus-5-5") -> String {
            json(["type": "assistant", "timestamp": at(second),
                  "message": ["id": id, "model": model, "stop_reason": "end_turn",
                              "usage": ["input_tokens": 0, "cache_creation_input_tokens": 0, "cache_read_input_tokens": context,
                                        "output_tokens": 5]]])
        }
        let learn = ClaudeTurnReader()
        feed(learn, [user("h1", 0), reply("r1", 60_000, 1), user("h2", 2), reply("r2", 250_000, 3), boundary(10_000, 4)])
        let fromFirst = learn.context
        feed(learn, [user("h3", 5), reply("r3", 74_000, 6)])
        let afterFirst = learn.context
        feed(learn, [user("h4", 7), reply("r4", 200_000, 8), boundary(12_000, 9)])
        let fromLearned = learn.context
        feed(learn, [user("h5", 10), reply("r5", 0, 11, "<synthetic>")])
        #expect(fromFirst == 70_000 && afterFirst == 74_000 && fromLearned == 76_000 && learn.context == 76_000)
    }
}
