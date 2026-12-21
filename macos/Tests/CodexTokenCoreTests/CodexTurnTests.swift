import Foundation
import Testing
import SQLite3
@testable import CodexTokenCore

// Ports of the Codex parts of the Windows TurnChecks.cs (pc/tokenoverlay-main e0e3e10), in the same order, plus
// checks of the Mac-only pieces (title route, capsule assembly). Fixtures live in temp folders.

/// A temp folder removed when the value goes away.
final class TempFolder {
    let url: URL
    var path: String { url.path }
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("CodexTurnTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    func file(_ name: String) -> String { url.appendingPathComponent(name).path }
    deinit { try? FileManager.default.removeItem(at: url) }
}

/// E(type, id, input, output, ms) of TurnChecks: a Codex event_msg at 2026-10-05T00:00:00Z with total_token_usage
/// (cached = input/2, reasoning = output/4), serialized the way System.Text.Json writes the anonymous object.
func E(_ type: String, _ id: String? = nil, input: Int64 = 0, output: Int64 = 0, ms: Int64? = nil,
       time: String = "2026-10-05T00:00:00Z", lastUsage: String? = nil) -> String {
    let turn = id.map { "\"\($0)\"" } ?? "null"
    let duration = ms.map(String.init) ?? "null"
    let last = lastUsage.map { "\"last_token_usage\":\($0)," } ?? ""
    return #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"\#(type)","turn_id":\#(turn),"duration_ms":\#(duration),"info":{\#(last)"total_token_usage":{"input_tokens":\#(input),"output_tokens":\#(output),"cached_input_tokens":\#(input / 2),"reasoning_output_tokens":\#(output / 4)}}}}"#
}

func continued(_ input: Int64, _ output: Int64, _ lastInput: Int64, _ lastOutput: Int64) -> String {
    E("token_count", input: input, output: output,
      lastUsage: #"{"input_tokens":\#(lastInput),"cached_input_tokens":\#(lastInput / 2),"output_tokens":\#(lastOutput)}"#)
}

func meta(_ id: String = "fast-session") -> String { #"{"type":"session_meta","payload":{"id":"\#(id)"}}"# }

func settings(_ tier: String?, thread: String = "fast-session") -> String {
    let value = tier.map { "\"\($0)\"" } ?? "null"
    return #"{"type":"event_msg","payload":{"type":"thread_settings_applied","thread_id":"\#(thread)","thread_settings":{"service_tier":\#(value)}}}"#
}

func context(_ id: String) -> String { #"{"type":"turn_context","payload":{"turn_id":"\#(id)"}}"# }

func sub(_ kind: String, _ agent: String, at: String = "2026-10-05T00:00:00Z") -> String {
    #"{"timestamp":"\#(at)","type":"event_msg","payload":{"type":"item_completed","thread_id":"fast-session","turn_id":"x","item":{"type":"SubAgentActivity","agent_path":"a","agent_thread_id":"\#(agent)","kind":"\#(kind)"}}}"#
}

let bulky = #"{"timestamp":"2026-10-05T00:00:00Z","ordinal":7,"type":"response_item","payload":{"type":"message","text":""#
    + String(repeating: "x", count: 3000) + #""}}"#

let t0 = CodexTime.parse("2026-10-05T00:00:00Z")!

func reader(_ lines: [String]) -> CodexTurnReader {
    let r = CodexTurnReader()
    for line in lines { r.process(line: line) }
    return r
}

func write(_ path: String, _ text: String) throws {
    try text.write(toFile: path, atomically: false, encoding: .utf8)
}

func append(_ path: String, _ text: String) throws {
    let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(text.utf8))
}

@Suite struct CodexTurns {
    @Test func turnSequence() {
        let r = CodexTurnReader()
        r.process(line: E("token_count", input: 100, output: 10))
        r.process(line: E("task_started", "a"))
        r.process(line: E("token_count", input: 1100, output: 210))
        r.process(line: E("token_count", input: 1100, output: 210))
        r.process(line: E("task_complete", "a", ms: 10000))
        var s = r.snapshot()
        // turn delta, duration, reasoning not double-counted, duplicate usage
        #expect(s?.input == 1000 && s?.output == 200 && s?.total == 1200 && s?.seconds == 10 && s?.tokensPerSecond == 20)
        r.process(line: E("task_started", "a"))
        r.process(line: E("task_complete", "a", ms: 500))
        #expect(r.snapshot()?.seconds == 10, "duplicate turn boundary ignored")
        r.process(line: E("task_started", "b"))
        s = r.snapshot()
        #expect(s?.turnID == "a" && s?.running == true && s?.tokensPerSecond == 20, "previous completed turn visible while running")
        r.process(line: E("task_complete", "b", ms: 1000))
        s = r.snapshot()
        #expect(s?.turnID == "b" && s?.state == "집계 대기" && s?.input == nil, "missing usage is pending, not zero")
        r.process(line: E("token_count", input: 1400, output: 310))
        s = r.snapshot()
        #expect(s?.input == 300 && s?.output == 100 && s?.tokensPerSecond == 100, "late usage updates the same turn")
        r.process(line: E("task_started", "c"))
        r.process(line: E("token_count", input: 10, output: 5))
        r.process(line: E("task_complete", "c", ms: 1000))
        s = r.snapshot()
        #expect(s?.input == nil && s?.state == "기록 불완전", "counter reset does not invent negative usage")
        r.process(line: E("task_started", "d"))
        r.process(line: E("token_count", input: 20, output: 10))
        r.process(line: E("turn_aborted", "d", ms: 2000))
        s = r.snapshot()
        #expect(s?.state == "중단" && s?.output == 5 && s?.seconds == 2, "interrupted turn distinguished")
        r.process(line: E("task_started", "e"))
        r.process(line: E("token_count", input: 50, output: 30))
        r.process(line: E("task_complete", "e", ms: 0))
        #expect(r.snapshot()?.tokensPerSecond == nil, "zero duration cannot produce infinite rate")
    }

    @Test func crossTurnLateCounter() {
        let crossed = reader([E("task_started", "old"), E("token_count", input: 100, output: 10),
                              E("task_complete", "old", ms: 1000), E("task_started", "new"),
                              E("token_count", "old", input: 120, output: 15), E("task_complete", "new", ms: 1000)])
        #expect(crossed.snapshot()?.problem == "턴 경계를 넘긴 지연 기록")
    }

    @Test func damagedLine() {
        let isolated = CodexTurnReader()
        #expect(isolated.snapshot() == nil, "independent session state")
        isolated.process(line: E("task_started", "z"))
        isolated.process(line: "{ broken event")
        isolated.process(line: E("token_count", input: 100, output: 10))
        isolated.process(line: E("task_complete", "z", ms: 1000))
        #expect(isolated.snapshot()?.input == nil, "malformed record is flagged")
        #expect(isolated.cache?.sessionInput == 100 && isolated.cache?.sessionCached == 50,
                "Codex cache: session totals come from the running total")
        isolated.process(line: E("task_started", "z2"))
        isolated.process(line: E("token_count", input: 150, output: 30))
        isolated.process(line: E("task_complete", "z2", ms: 1000))
        let s = isolated.snapshot()
        #expect(s?.problem == nil && s?.input == 50 && s?.output == 20, "turn after a damaged line counts again")

        // A damaged line must not wipe appliedFast for subsequent turns.
        let fast = reader([
            meta(), settings("priority"),
            E("task_started", "t1"), "{ broken event", E("token_count", input: 100, output: 10), E("task_complete", "t1", ms: 1000),
            E("task_started", "t2"), context("t2"), E("token_count", input: 200, output: 30), E("task_complete", "t2", ms: 1000),
        ])
        #expect(fast.snapshot()?.turnID == "t2" && fast.snapshot()?.problem == nil && fast.snapshot()?.fastMode == "on")

        let ultra = reader([
            meta(), settings("ultrafast"),
            E("task_started", "u1"), "{ broken event", E("token_count", input: 100, output: 10), E("task_complete", "u1", ms: 1000),
            E("task_started", "u2"), context("u2"), E("token_count", input: 200, output: 30), E("task_complete", "u2", ms: 1000),
        ])
        #expect(ultra.snapshot()?.turnID == "u2" && ultra.snapshot()?.problem == nil && ultra.snapshot()?.fastMode == "ultra")
    }

    @Test func continuedFile() {
        let next = reader([E("task_started", "next"), continued(66_177_282, 360_249, 78_964, 244),
                           continued(66_820_917, 364_612, 124_135, 2_554), E("task_complete", "next", ms: 1000)])
        let s = next.snapshot()
        #expect(s?.input == 722_599 && s?.output == 4_607 && s?.problem == nil,
                "a chat continued in a new file counts from where the earlier file's total stood")
        let fresh = reader([E("task_started", "first"), continued(5_000, 100, 5_000, 100),
                            continued(11_000, 300, 6_000, 200), E("task_complete", "first", ms: 1000)])
        #expect(fresh.snapshot()?.input == 11_000 && fresh.snapshot()?.output == 300, "a new chat's first turn counts from zero")
    }

    @Test func outputItems() throws {
        let folder = try TempFolder()
        func item(_ time: String, _ kind: String, _ role: String? = nil) -> String {
            let roleText = role.map { #","role":"\#($0)""# } ?? ""
            return #"{"timestamp":"\#(time)","ordinal":7,"type":"response_item","payload":{"type":"\#(kind)","id":"x"\#(roleText),"content":[]}}"#
        }
        func tok(_ time: String, _ output: Int64) -> String { E("token_count", input: 1000 + output, output: output, time: time) }
        let lines = [E("task_started", "items"), tok("2026-10-05T00:00:01Z", 10),
                     item("2026-10-05T00:00:10Z", "reasoning"), item("2026-10-05T00:00:30Z", "custom_tool_call"),
                     item("2026-10-05T00:00:31Z", "custom_tool_call_output"), item("2026-10-05T00:00:32Z", "agent_message"),
                     item("2026-10-05T00:00:33Z", "message", "user"), tok("2026-10-05T00:00:34Z", 50),
                     tok("2026-10-05T00:00:40Z", 80),
                     item("2026-10-05T00:00:50Z", "message", "assistant"), tok("2026-10-05T00:00:51Z", 90),
                     E("task_complete", "items", ms: 60000)]
        let path = folder.file("output-items.jsonl")
        try write(path, lines.joined(separator: "\n") + "\n")
        let fromFile = CodexTurnReader()
        _ = fromFile.read(path)
        let items = fromFile.displayedResponses
        #expect(items.count == 3)
        #expect(items.map(\.lastItem) == [CodexTime.parse("2026-10-05T00:00:30Z"), nil, CodexTime.parse("2026-10-05T00:00:50Z")],
                "each counted response keeps when the model last wrote for it")
        let byLine = reader(lines)
        #expect(byLine.snapshot() != nil && byLine.displayedResponses.map(\.lastItem) == items.map(\.lastItem),
                "lines handed over one by one give the same output times")
    }

    @Test func cacheNumbersAndRequests() {
        func at(_ time: String, _ input: Int64, _ output: Int64) -> String { E("token_count", input: input, output: output, time: time) }
        let timed = reader([at("2026-10-05T01:00:00Z", 100, 10), at("2026-10-05T01:02:00Z", 100, 10)])
        let requestAt = CodexTime.parse("2026-10-05T01:00:00Z")!
        #expect(timed.cache?.lastRequest == requestAt, "the last request is the last record that counted new input")
        timed.process(line: E("token_count", input: 300, output: 20, time: "2026-10-05T01:05:00Z",
                              lastUsage: #"{"input_tokens":41082,"cached_input_tokens":40715}"#))
        let cache = timed.cache
        #expect(cache == CodexCacheNumbers(sessionInput: 300, sessionCached: 150, lastRequest: requestAt.addingTimeInterval(300),
                                           lastInput: 41_082, lastCached: 40_715))
        #expect(cache?.sessionShare == 0.5)
        let requests = timed.takeRequests()
        // The first record carried no per-request usage, so only the second request is recorded.
        #expect(requests.count == 1 && requests.first?.input == 41_082 && requests.first?.cached == 40_715
                && requests.first?.previousInput == 0 && requests.first?.gapMinutes == 5)
        #expect(timed.takeRequests().isEmpty, "taken once")
    }

    @Test func cacheRecordFile() throws {
        let folder = try TempFolder()
        let requestAt = CodexTime.parse("2026-10-05T01:00:00Z")!
        let first = CodexRequest(at: requestAt, session: "s", model: "gpt-6-astra", gapMinutes: nil, previousInput: 0, input: 1000, cached: 0)
        let resumed = CodexRequest(at: requestAt.addingTimeInterval(9 * 3600), session: "s", model: "gpt-6-astra",
                                   gapMinutes: 540, previousInput: 1000, input: 1200, cached: 237)
        var other = resumed
        other.session = "other"
        let log = CodexCacheLog(folder: folder.path)
        log.append([first])
        log.append([first, resumed])
        CodexCacheLog(folder: folder.path).append([first, resumed, other]) // as after a restart
        let lines = try String(contentsOfFile: log.path, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lines.count == 3)
        #expect(lines[1].contains(#""gapMin":540"#) && lines[1].contains(#""hit":19.8"#) && lines[1].contains(#""cached":237"#))
        #expect(lines[0].contains(#""gapMin":null"#) && lines[2].contains(#""session":"other""#))
        // Same bytes as System.Text.Json writes on Windows ('+' escaped by the default encoder).
        #expect(lines[0] == #"{"at":"2026-10-05T01:00:00.0000000"# + "\\u002B" + #"00:00","session":"s","model":"gpt-6-astra","gapMin":null,"prevInput":0,"input":1000,"cached":0,"hit":0}"#)
    }

    @Test func staleDamage() {
        let stale = reader([E("task_started", "s1"), E("token_count", input: 100, output: 10), "{ broken event",
                            E("task_complete", "s1", ms: 1000), E("task_started", "s2")])
        #expect(stale.snapshot()?.turnID == "s1" && stale.snapshot()?.problem == "손상된 기록 포함", "turn holding the damaged line is flagged")
        stale.process(line: E("token_count", input: 200, output: 40))
        stale.process(line: E("task_complete", "s2", ms: 1000))
        #expect(stale.snapshot()?.turnID == "s2" && stale.snapshot()?.problem == "손상된 기록 포함",
                "turn whose starting total may be stale stays flagged")
    }

    @Test func incrementalFile() throws {
        let folder = try TempFolder()
        let path = folder.file("turn-fixture.jsonl")
        try write(path, E("task_started", "utf8") + "\n")
        let disk = CodexTurnReader()
        _ = disk.read(path)
        let usage = E("token_count", input: 100, output: 20)
        let half = usage.index(usage.startIndex, offsetBy: usage.count / 2)
        try append(path, String(usage[..<half]))
        #expect(disk.read(path)?.input == nil, "partial appended JSON retained until newline")
        try append(path, String(usage[half...]) + "\n" + E("task_complete", "utf8", ms: 2000) + "\n")
        let done = disk.read(path)
        #expect(done?.total == 120 && done?.tokensPerSecond == 10, "incremental completion parsed")
        #expect(CodexTurnReader().read(path) == disk.read(path), "restart reconstruction equals incremental result")
        try write(path, E("task_started", "replaced") + "\n")
        #expect(disk.read(path)?.turnID == "replaced", "file truncation resets cursor")
        #expect(CodexTurnReader().read(folder.file("missing.jsonl"))?.state == "로그 읽기 대기")
    }

    @Test func fastMode() {
        let fast = reader([meta(), settings("priority"), E("task_started", "fast"), context("fast"),
                           E("token_count", input: 100, output: 20), E("task_complete", "fast", ms: 1000)])
        #expect(fast.snapshot()?.fastMode == "on", "priority tier marks completed turn Fast ON")
        fast.process(line: settings("default"))
        fast.process(line: E("task_started", "standard"))
        let running = fast.snapshot()
        #expect(running?.turnID == "fast" && running?.fastMode == "on" && running?.running == true,
                "new OFF turn does not relabel previous ON result")
        fast.process(line: context("standard"))
        fast.process(line: E("task_complete", "standard", ms: 1000))
        #expect(fast.snapshot()?.fastMode == "off", "default tier marks Fast OFF")
        fast.process(line: settings("fast"))
        fast.process(line: E("task_started", "mixed"))
        fast.process(line: settings("default"))
        #expect(fast.snapshot()?.fastMode == "off", "settings change preserves completed turn")
        fast.process(line: context("mixed"))
        fast.process(line: E("task_complete", "mixed", ms: 1000))
        #expect(fast.snapshot()?.fastMode == "mixed", "applied context change within turn marks mixed")
        fast.process(line: settings("ultrafast"))
        fast.process(line: E("task_started", "ultra"))
        fast.process(line: context("ultra"))
        fast.process(line: E("task_complete", "ultra", ms: 1000))
        #expect(fast.snapshot()?.fastMode == "ultra", "ultrafast tier is its own mode")
        fast.process(line: E("task_started", "fast-to-ultra"))
        fast.process(line: settings("priority"))
        fast.process(line: context("fast-to-ultra"))
        fast.process(line: E("task_complete", "fast-to-ultra", ms: 1000))
        #expect(fast.snapshot()?.fastMode == "mixed", "Ultrafast then Fast inside one turn is mixed")
        #expect(fast.snapshot()?.endedAt == t0, "a finished turn keeps when the log closed it")
        for tier in [nil, "auto", "new-tier"] as [String?] {
            fast.process(line: settings(tier))
            let id = "unknown-\(tier ?? "")"
            fast.process(line: E("task_started", id))
            fast.process(line: E("task_complete", id, ms: 1000))
            #expect(fast.snapshot()?.fastMode == "unknown", "missing or unrecognized tier remains unknown")
        }
        fast.process(line: settings("default"))
        fast.process(line: settings("priority", thread: "different-session"))
        fast.process(line: E("task_started", "isolated-fast"))
        fast.process(line: settings("priority"))
        fast.process(line: E("task_complete", "isolated-fast", ms: 1000))
        #expect(fast.snapshot()?.fastMode == "off", "foreign session and future toggle cannot relabel active result")
    }

    @Test func subAgents() {
        #expect(CodexTurnReader.relevant(Array(sub("started", "s1").utf8)))
        let commandItem = #"{"timestamp":"2026-10-05T00:00:00Z","type":"event_msg","payload":{"type":"item_completed","thread_id":"x","turn_id":"x","item":{"type":"CommandExecution","id":"c"}}}"#
        #expect(!CodexTurnReader.relevant(Array(commandItem.utf8)), "of the finished items only a sub-agent's are read")
        let subs = reader([sub("started", "s1"), sub("interacted", "s1")])
        #expect(subs.liveSubAgents(now: t0.addingTimeInterval(300)) == 1, "a started sub-agent is background work")
        subs.process(line: sub("completed", "s1"))
        #expect(subs.liveSubAgents(now: t0.addingTimeInterval(300)) == 0, "a completed sub-agent is not")
        subs.process(line: sub("started", "s2"))
        #expect(subs.liveSubAgents(now: t0.addingTimeInterval(59 * 60)) == 1 && subs.liveSubAgents(now: t0.addingTimeInterval(61 * 60)) == 0,
                "a sub-agent whose end never comes stops holding the notice after an hour")
    }

    @Test func compactHint() {
        var answered = TurnStatistics(turnID: "h", input: 1, output: 1, cached: 0, seconds: 10, state: "완료", running: false, problem: nil)
        answered.endedAt = t0
        answered.model = "gpt-6.2-sol"
        let quiet = t0.addingTimeInterval(CodexCompactHint.quiet)
        #expect(CodexCompactHint.show(turn: answered, context: 300_000, liveSubAgents: 0, now: quiet))
        #expect(!CodexCompactHint.show(turn: answered, context: 299_999, liveSubAgents: 0, now: quiet), "no notice below 300k")
        #expect(!CodexCompactHint.show(turn: answered, context: 400_000, liveSubAgents: 0, now: quiet.addingTimeInterval(-1)))
        #expect(!CodexCompactHint.show(turn: answered, context: 400_000, liveSubAgents: 1, now: quiet), "no notice while a sub-agent is going")
        var running = answered
        running.running = true
        #expect(!CodexCompactHint.show(turn: running, context: 400_000, liveSubAgents: 0, now: quiet))
        var stopped = answered
        stopped.state = "중단"
        var unended = answered
        unended.endedAt = nil
        #expect(!CodexCompactHint.show(turn: stopped, context: 400_000, liveSubAgents: 0, now: quiet)
                && !CodexCompactHint.show(turn: unended, context: 400_000, liveSubAgents: 0, now: quiet))
        var ringed = CapsuleData(app: .codex, threadID: "x", updatedAt: t0)
        ringed.turn = answered
        ringed.ringNote = "6.2 Sol\n612K"
        let hinted = CodexCompactHint.apply(ringed, context: 436_000, liveSubAgents: 0, now: quiet)
        #expect(hinted.ringNoteAlert && hinted.ringNote == "6.2 Sol\n압축 좋음", "the notice takes the ring note's last line")
        let shown = TurnPresentation.create(hinted)
        #expect(shown.ringNoteAlert && shown.ringNote == hinted.ringNote && !shown.ringNoteDone, "the notice takes the ring note's last line, in amber")
        #expect(!TurnPresentation.create(hinted, ringEnabled: false).ringNoteAlert, "the ring switched off drops the notice with it")
        #expect(CodexCompactHint.apply(ringed, context: 436_000, liveSubAgents: 0, now: quiet.addingTimeInterval(-1)) == ringed)
        var answeredWithEffort = answered
        answeredWithEffort.reasoningEffort = "high"
        var ringedEffort = ringed
        ringedEffort.turn = answeredWithEffort
        ringedEffort.ringNote = "6.2 Sol\n612K\n(high)"
        let hintedEffort = CodexCompactHint.apply(ringedEffort, context: 436_000, liveSubAgents: 0, now: quiet)
        #expect(hintedEffort.ringNoteAlert && hintedEffort.ringNote == "6.2 Sol\n압축 좋음\n(high)")
    }

    @Test func reasoningEffort() {
        let settingsUltra = #"{"type":"event_msg","payload":{"type":"thread_settings_applied","thread_id":"fast-session","thread_settings":{"service_tier":"priority","reasoning_effort":"ultra"}}}"#
        let foreignEffort = #"{"type":"event_msg","payload":{"type":"thread_settings_applied","thread_id":"other-session","thread_settings":{"reasoning_effort":"low"}}}"#
        let contextHigh = #"{"type":"turn_context","payload":{"turn_id":"t2","model":"gpt-6.2-sol","effort":"high"}}"#
        let r = reader([
            meta(),
            E("task_started", "t1"), E("token_count", input: 100, output: 10), E("task_complete", "t1", ms: 1000),
            foreignEffort,
        ])
        #expect(r.snapshot()?.reasoningEffort == nil, "foreign session settings do not fill effort")
        r.process(line: settingsUltra)
        #expect(r.snapshot()?.turnID == "t1" && r.snapshot()?.reasoningEffort == "ultra",
                "first thread_settings_applied backfills earlier turn without effort")
        for line in [E("task_started", "t2"), contextHigh, E("token_count", input: 200, output: 30), E("task_complete", "t2", ms: 1000)] {
            r.process(line: line)
        }
        #expect(r.snapshot()?.turnID == "t2" && r.snapshot()?.reasoningEffort == "high",
                "turn_context effort overrides applied settings for that turn")
        for line in [E("task_started", "t3"), E("token_count", input: 300, output: 40), E("task_complete", "t3", ms: 1000)] {
            r.process(line: line)
        }
        #expect(r.snapshot()?.turnID == "t3" && r.snapshot()?.reasoningEffort == "ultra",
                "subsequent turn inherits thread_settings reasoning_effort")
        #expect(r.recent(5).map { "\($0.turn.turnID):\($0.turn.reasoningEffort ?? "-")" } == ["t3:ultra", "t2:high", "t1:ultra"])
    }

    @Test func stoppedTurns() {
        let stopped = reader([E("task_started", "done"), E("token_count", input: 1000, output: 200), E("task_complete", "done", ms: 10000),
                              E("task_started", "stopped-empty"), E("token_count", input: 1000, output: 200),
                              E("turn_aborted", "stopped-empty", ms: 10425)])
        let shown = stopped.snapshot()
        #expect(shown?.turnID == "done" && shown?.total == 1200 && shown?.tokensPerSecond == 20 && shown?.running == false,
                "turn stopped before any response keeps the previous result on display")
        #expect(stopped.recent(5).map(\.turn.turnID) == ["done"], "empty stopped turn is left out of the recent-turn list")
        stopped.process(line: E("task_started", "stopped-partial"))
        stopped.process(line: E("token_count", input: 1500, output: 260))
        stopped.process(line: E("turn_aborted", "stopped-partial", ms: 3000))
        let partial = stopped.snapshot()
        #expect(partial?.turnID == "stopped-partial" && partial?.state == "중단" && partial?.output == 60 && partial?.seconds == 3)
        #expect(stopped.recent(5).map(\.turn.turnID) == ["stopped-partial", "done"])
        let lonely = reader([E("task_started", "lonely"), E("turn_aborted", "lonely", ms: 2000)])
        #expect(lonely.snapshot()?.turnID == "lonely" && ["집계 대기", "중단"].contains(lonely.snapshot()?.state ?? ""))

        // Zero-duration immediate abort (no tokens, no responses) keeps the previous completed turn on display.
        let immediate = reader([
            E("task_started", "done"), E("token_count", input: 1000, output: 200), E("task_complete", "done", ms: 10000),
            E("task_started", "abort-0ms"), E("turn_aborted", "abort-0ms", ms: 0),
            E("task_started", "abort-0ms-dup"), E("token_count", input: 1000, output: 200), E("turn_aborted", "abort-0ms-dup", ms: 0),
        ])
        let kept = immediate.snapshot()
        #expect(kept?.turnID == "done" && kept?.state == "완료" && kept?.problem == nil && kept?.total == 1200)
        #expect(immediate.recent(5).map(\.turn.turnID) == ["done"])

        // A 0ms abort that DID spend tokens is not empty and is surfaced as incomplete.
        immediate.process(line: E("task_started", "abort-0ms-used"))
        immediate.process(line: E("token_count", input: 1100, output: 220))
        immediate.process(line: E("turn_aborted", "abort-0ms-used", ms: 0))
        #expect(immediate.snapshot()?.turnID == "abort-0ms-used" && immediate.snapshot()?.state == "기록 불완전")
    }

    @Test func perResponse() {
        let r = reader([E("token_count", input: 100, output: 10), E("task_started", "multi"),
                        E("token_count", input: 600, output: 40), E("token_count", input: 900, output: 40),
                        E("token_count", input: 1500, output: 95), E("task_complete", "multi", ms: 9000)])
        _ = r.snapshot()
        #expect(r.displayedResponses.map(\.output) == [30, 55] && r.snapshot()?.output == 85,
                "a record with no new output (cut-off request, compaction) is not a response")
        #expect(r.recent(5).first?.responses.count == 2, "recent-turn list carries the same responses")
    }

    @Test func firstSettingsInference() {
        let fresh = reader([meta(), E("task_started", "first"), context("first"), E("token_count", input: 100, output: 20),
                            E("task_complete", "first", ms: 1000)])
        #expect(fresh.snapshot()?.fastMode == "unknown", "new chat: first turn has no settings record yet")
        fresh.process(line: settings("priority", thread: "different-session"))
        #expect(fresh.snapshot()?.fastMode == "unknown", "another chat's settings do not fill it in")
        fresh.process(line: settings("priority"))
        #expect(fresh.snapshot()?.turnID == "first" && fresh.snapshot()?.fastMode == "on")
        #expect(fresh.recent(5).first?.turn.fastMode == "on")
        for line in [E("task_started", "second"), context("second"), E("task_complete", "second", ms: 1000),
                     settings("default"), E("task_started", "third"), E("task_complete", "third", ms: 1000)] {
            fresh.process(line: line)
        }
        let tiers = Dictionary(uniqueKeysWithValues: fresh.recent(5).map { ($0.turn.turnID, $0.turn.fastMode) })
        #expect(tiers == ["first": "on", "second": "on", "third": "off"], "later settings never relabel earlier turns")
        let freshOff = reader([meta(), E("task_started", "a1"), E("task_complete", "a1", ms: 1000),
                               E("task_started", "a2"), E("task_complete", "a2", ms: 1000), settings("default")])
        #expect(freshOff.recent(5).allSatisfy { $0.turn.fastMode == "off" })
        let freshUnknown = reader([meta(), E("task_started", "u1"), E("task_complete", "u1", ms: 1000),
                                   settings("new-tier"), settings("priority")])
        #expect(freshUnknown.snapshot()?.fastMode == "unknown")
    }

    @Test func fastHistoryAfterRestart() throws {
        let folder = try TempFolder()
        let path = folder.file("fast-fixture.jsonl")
        try write(path, [meta(), settings("priority"), E("task_started", "preview-fast"), context("preview-fast"),
                         E("token_count", input: 232_355, output: 1216), E("task_complete", "preview-fast", ms: 44034), ""]
            .joined(separator: "\n"))
        #expect(CodexTurnReader().read(path)?.fastMode == "on")
    }

    @Test func relevantPrefilter() {
        func kept(_ line: String) -> Bool { CodexTurnReader.relevant(Array(line.utf8)) }
        #expect(!kept(bulky) && !kept(#"{"timestamp":"t","type":"event_msg","payload":{"type":"item_completed","item":{"type":"token_count"}}}"#),
                "bulk records the reader never uses are skipped without parsing")
        #expect(kept(E("token_count", input: 1, output: 1)) && kept(E("task_complete", "k", ms: 1)) && kept(meta())
                && kept(context("k")) && kept(settings("priority")), "every record the reader uses is still parsed")
        #expect(kept("{ broken event") && kept(#"{"payload":{"type":"token_count"},"type":"event_msg"}"#)
                && kept(#"{"type":"event_msg","timestamp":"t","payload":{"type":"token_count"}}"#),
                "a record shaped differently from the usual head is parsed rather than skipped")
    }

    @Test func sliceReading() throws {
        let folder = try TempFolder()
        let path = folder.file("long-fixture.jsonl")
        var log = [E("task_started", "old"), E("token_count", input: 100, output: 10), E("task_complete", "old", ms: 1000)]
        log += Array(repeating: bulky, count: 1200)
        log += [E("task_started", "new"), E("token_count", input: 300, output: 50), E("task_complete", "new", ms: 2000)]
        try write(path, log.joined(separator: "\n") + "\n")
        let slow = CodexTurnReader()
        slow.readSliceMs = 0
        #expect(slow.read(path) == nil && !slow.caughtUp && slow.recent(5).isEmpty,
                "a log still being read through shows no turns")
        var late: TurnStatistics?
        for _ in 0..<50 where late == nil { late = slow.read(path) }
        #expect(late?.turnID == "new" && late?.output == 40 && late?.seconds == 2 && slow.caughtUp
                && slow.recent(5).map(\.turn.turnID) == ["new", "old"])
        #expect(CodexTurnReader().read(path) == late, "reading in one go gives the same result as reading in slices")
    }

    @Test func largeLog() throws {
        let folder = try TempFolder()
        let path = folder.file("huge-fixture.jsonl")
        var huge = Data((#"{"type":"session_meta","payload":{"id":"s"}}"# + "\n").utf8)
        var turnLines: [String: Int64] = [:]
        for t in 0..<10 {
            turnLines["t\(t)"] = Int64(huge.count)
            var text = E("task_started", "t\(t)") + "\n"
            for _ in 0..<40 { text += bulky + "\n" }
            text += E("token_count", input: Int64(1000 * (t + 1)), output: Int64(100 * (t + 1))) + "\n"
                + E("task_complete", "t\(t)", ms: Int64(1000 * (t + 1))) + "\n"
            huge.append(Data(text.utf8))
        }
        try huge.write(to: URL(fileURLWithPath: path))
        let whole = CodexTurnReader()
        let wholeLast = whole.read(path)
        func rows(_ r: CodexTurnReader) -> String {
            r.recent(TurnHistory.size).map { "\($0.turn.turnID):\($0.turn.output ?? -1):\($0.turn.seconds ?? -1)" }.joined(separator: " ")
        }
        let fd = open(path, O_RDONLY)
        defer { close(fd) }
        #expect(CodexTurnReader.recentTurnsStart(fd: fd, length: Int64(huge.count), count: TurnHistory.size + 2,
                                                 searchBytes: 1 << 30) == turnLines["t3"],
                "large log: reading starts at the line of the seventh latest turn start")
        let tail = CodexTurnReader()
        tail.largeLogBytes = 1024
        let tailLast = tail.read(path)
        #expect(tailLast == wholeLast && tailLast?.turnID == "t9" && tailLast?.output == 100 && tailLast?.seconds == 10
                && rows(tail) == rows(whole), "large log: the latest turn and the recent list match reading the whole log")
        let short = CodexTurnReader()
        short.largeLogBytes = 1024
        short.largeLogSearchBytes = Int64(3 * bulky.utf8.count * 40)
        #expect(short.read(path) == wholeLast, "few turns in the searched stretch: the latest turn is still right")
    }
}

@Suite struct CodexTitles {
    @Test func matchUniqueTitle() {
        var titles = ["visible": "Visible chat", "background": "Other subscribed chat"]
        #expect(CodexThreadTitles.matchUniqueTitle(titles, "Visible chat") == "visible")
        #expect(CodexThreadTitles.matchUniqueTitle(titles, "Unknown chat") == nil, "unknown title never substitutes another chat")
        titles["duplicate"] = "Visible chat"
        #expect(CodexThreadTitles.matchUniqueTitle(titles, "Visible chat") == nil, "duplicate titles fail closed")
        titles["duplicate"] = "Renamed chat"
        #expect(CodexThreadTitles.matchUniqueTitle(titles, "Renamed chat") == "duplicate")
        titles["long"] = "A long chat title that the window cuts short"
        titles["long2"] = "A long chat title with a different ending"
        #expect(CodexThreadTitles.matchUniqueTitle(titles, "A long chat title that the win…") == "long"
                && CodexThreadTitles.matchUniqueTitle(titles, "A long chat title…") == nil
                && CodexThreadTitles.matchUniqueTitle(titles, "A long chat title that the win") == nil,
                "a title cut with … matches the one chat it starts; two candidates or no … do not match")
        // Korean titles may come composed or decomposed; both spellings are the same title.
        let composed = "작업 정리"
        let decomposed = composed.decomposedStringWithCanonicalMapping
        #expect(CodexThreadTitles.matchUniqueTitle(["k": composed], decomposed) == "k")
    }

    static func makeStateDB(_ path: String, rows: [(String, String, String, Int)]) {
        var db: OpaquePointer?
        sqlite3_open(path, &db)
        defer { sqlite3_close(db) }
        sqlite3_exec(db, "create table threads (id text primary key, rollout_path text, title text, name text, archived integer)", nil, nil, nil)
        for (id, title, name, archived) in rows {
            sqlite3_exec(db, "insert into threads values ('\(id)', '', '\(title)', '\(name)', \(archived))", nil, nil, nil)
        }
    }

    @Test func titleReader() throws {
        let home = try TempFolder()
        try write(home.file("session_index.jsonl"), [
            #"{"id":"aaaa1111-0000-0000-0000-000000000001","thread_name":"Index only","updated_at":"x"}"#,
            #"{"id":"aaaa1111-0000-0000-0000-000000000002","thread_name":"Old name"}"#,
            "not json", "[1,2]", #"{"id":"","thread_name":"empty id"}"#].joined(separator: "\n") + "\n")
        Self.makeStateDB(home.file("state_2.sqlite"), rows: [("aaaa1111-0000-0000-0000-000000000002", "Old name", "Renamed", 0)])
        Self.makeStateDB(home.file("state_10.sqlite"), rows: [
            ("aaaa1111-0000-0000-0000-000000000002", "Old name", "Renamed in db", 0),
            ("aaaa1111-0000-0000-0000-000000000003", "Db only", "", 0),
            ("aaaa1111-0000-0000-0000-000000000004", "Archived", "", 1)])
        #expect(CodexStateTitles.latest(codexHome: home.path) == home.file("state_10.sqlite"), "the highest-numbered database")
        var now: TimeInterval = 100
        let titles = CodexThreadTitles(codexHome: home.path, clock: { now })
        #expect(titles.read("aaaa1111-0000-0000-0000-000000000001") == "Index only")
        #expect(titles.read("aaaa1111-0000-0000-0000-000000000002") == "Renamed in db", "the database wins (renames)")
        #expect(titles.read("aaaa1111-0000-0000-0000-000000000003") == "Db only", "name empty: title")
        #expect(titles.read("aaaa1111-0000-0000-0000-000000000004") == "aaaa…000004", "archived chats are left out; short id instead")
        #expect(titles.resolveUniqueTitle("Renamed in db") == "aaaa1111-0000-0000-0000-000000000002")
        #expect(titles.resolveUniqueTitle("Old name") == nil, "the index's old name is replaced by the database's")
        #expect(titles.resolveUniqueTitle("  ") == nil)
        // A chat added after the last database read is found once 3 s have passed.
        var db: OpaquePointer?
        sqlite3_open(home.file("state_10.sqlite"), &db)
        sqlite3_exec(db, "insert into threads values ('aaaa1111-0000-0000-0000-000000000005', '', 'New chat', '', 0)", nil, nil, nil)
        sqlite3_close(db)
        now += 1
        #expect(titles.resolveUniqueTitle("New chat") == nil, "the database is read again at most every 3 s")
        now += 3
        #expect(titles.resolveUniqueTitle("New chat") == "aaaa1111-0000-0000-0000-000000000005")
    }

    @Test func route() throws {
        let home = try TempFolder()
        Self.makeStateDB(home.file("state_5.sqlite"), rows: [("t-1", "First", "", 0), ("t-2", "Second", "", 0)])
        let route = CodexTitleRoute(titles: CodexThreadTitles(codexHome: home.path))
        let first = route.poll(visibleTitle: "First")
        #expect(first.threadID == "t-1" && first.isConnected && first.activeWindowCount == 1 && first.lastError == nil)
        #expect(route.poll(visibleTitle: "First").version == first.version, "same chat: same version")
        let unknown = route.poll(visibleTitle: "Nobody")
        #expect(unknown.threadID == nil && !unknown.isConnected && unknown.lastError == CodexTitleRoute.unmatched
                && unknown.version == first.version + 1)
        let none = route.poll(visibleTitle: nil)
        #expect(none.threadID == nil && none.lastError == nil && none.version == unknown.version)
        #expect(route.poll(visibleTitle: "Second", readFailed: true).lastError == CodexTitleRoute.waiting)
        #expect(CodexThreadTitles.isHomeTitle("ChatGPT") && CodexThreadTitles.isHomeTitle("Codex") && !CodexThreadTitles.isHomeTitle("First"))
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.codex")))
    func liveStateDatabaseReadOnly() {
        // Live check on this Mac (skipped where Codex is not installed): titles read through the system SQLite,
        // read-only. Nothing of them is printed.
        let home = NSHomeDirectory() + "/.codex"
        guard CodexStateTitles.latest(codexHome: home) != nil else { return }
        #expect((CodexStateTitles.read(codexHome: home)?.count ?? 0) > 0)
    }
}

@Suite struct CodexTexts {
    @Test func shortModelNames() {
        #expect(CodexText.shortModelName("claude-opus-5-5") == "Opus 5.5")
        #expect(CodexText.shortModelName("claude-haiku-4-5-20251001") == "Haiku 4.5")
        #expect(CodexText.shortModelName("gpt-6-astra") == "6 Astra")
        #expect(CodexText.shortModelName("gpt-6.2-sol") == "6.2 Sol")
        #expect(CodexText.shortModelName("claude-fable-5-1[1m]+") == "Fable 5.1+")
        #expect(CodexText.shortModelName(nil) == nil && CodexText.shortModelName("<synthetic>") == "<synthetic>")
    }

    @Test func ringNotes() {
        #expect(CodexText.contextNote(model: "gpt-6-astra", limit: 272_000) == "6 Astra\n272K")
        #expect(CodexText.contextNote(model: nil, limit: 1_000_000) == "1M")
        #expect(CodexText.contextNote(model: nil, limit: 0) == nil)
        #expect(CodexText.contextNote(model: nil, limit: 999_400) == "999K")
        #expect(CodexText.contextNote(model: nil, limit: 1_048_576) == "1M")
        #expect(CodexText.contextNote(model: nil, limit: 1_500_000) == "1.5M")
        #expect(CodexText.contextNote(model: "gpt-6-astra", limit: 272_000, effort: "high") == "6 Astra\n272K\n(high)")
        #expect(CodexText.contextNote(model: nil, limit: 1_000_000, effort: "XHigh") == "1M\n(xhigh)")
        #expect(CodexText.contextNote(model: "gpt-6-astra", limit: 272_000, effort: "default") == "6 Astra\n272K")
        #expect(CodexText.contextNote(model: "gpt-6-astra", limit: 0, effort: "high") == nil)
        #expect(CodexCapsuleBuilder.contextFill(used: 64_000, window: 256_000) == 0.25)
        #expect(CodexCapsuleBuilder.contextFill(used: 64_000, window: 0) == nil)
    }

    @Test func shortThreadIDs() {
        #expect(CodexText.shortThreadID("01a0b8a7-0000-7000-8000-00000000000a") == "01a0…00000a")
        #expect(CodexText.shortThreadID("short") == "short")
    }

    @Test func times() {
        let at = CodexTime.parse("2026-10-05T00:00:00.123Z")!
        #expect(CodexTime.roundTrip(at) == "2026-10-05T00:00:00.1230000+00:00")
        #expect(CodexTime.parse(CodexTime.roundTrip(at)) == at, "a written time reads back as the same Date")
        #expect(CodexTime.parse("2026-10-05T09:00:00+09:00") == t0)
        #expect(CodexTime.parse("t") == nil && CodexTime.parse(nil) == nil)
    }
}

@Suite struct CodexCapsules {
    static let thread = "01a0b8a7-0000-7000-8000-0000000000aa"

    static func rollout(_ folder: TempFolder, context: Int64) throws -> String {
        let sessions = folder.url.appendingPathComponent("sessions/2026/10/05")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let path = sessions.appendingPathComponent("rollout-2026-10-05T00-00-00-\(thread).jsonl").path
        let count = #"{"timestamp":"2026-10-05T00:00:05Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1100,"cached_input_tokens":990,"output_tokens":210,"reasoning_output_tokens":0,"total_tokens":1310},"last_token_usage":{"input_tokens":1000,"cached_input_tokens":990,"output_tokens":200,"total_tokens":\#(context)},"model_context_window":612000}}}"#
        try write(path, [
            #"{"timestamp":"2026-10-05T00:00:00Z","type":"session_meta","payload":{"id":"\#(thread)","originator":"Codex Desktop","source":"vscode"}}"#,
            #"{"timestamp":"2026-10-05T00:00:00Z","type":"event_msg","payload":{"type":"task_started","turn_id":"t1"}}"#,
            #"{"timestamp":"2026-10-05T00:00:00Z","type":"turn_context","payload":{"turn_id":"t1","model":"gpt-6.2-sol"}}"#,
            E("token_count", input: 100, output: 10, time: "2026-10-05T00:00:01Z"),
            count,
            #"{"timestamp":"2026-10-05T00:00:10Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"t1","duration_ms":10000}}"#,
        ].joined(separator: "\n") + "\n")
        try write(folder.file("session_index.jsonl"), #"{"id":"\#(thread)","thread_name":"Port the overlay"}"# + "\n")
        return folder.url.appendingPathComponent("sessions").path
    }

    @Test func assemblesCodexCapsule() throws {
        let folder = try TempFolder()
        let sessions = try Self.rollout(folder, context: 436_000)
        let records = try TempFolder()
        var asked: [String] = []
        let source = CodexSource(sessionRoot: sessions, cacheLog: CodexCacheLog(folder: records.path), rate: { turn, responses in
            asked.append(turn)
            return ModelRate(seconds: 2, requests: responses.count, note: nil)
        })
        let ended = t0.addingTimeInterval(10)
        let early = source.poll(visibleTitle: "Port the overlay", now: ended.addingTimeInterval(60))
        #expect(early.route.threadID == Self.thread && early.threadID == Self.thread)
        let capsule = try #require(early.details?.capsule)
        #expect(capsule.app == .codex && capsule.threadID == Self.thread && capsule.threadTitle == "Port the overlay")
        #expect(capsule.turn?.turnID == "t1" && capsule.turn?.output == 210 && capsule.turn?.seconds == 10
                && capsule.turn?.model == "gpt-6.2-sol" && capsule.turn?.modelSeconds == 2 && capsule.turn?.modelRequests == 1)
        #expect(capsule.history?.turns.map(\.turnID) == ["t1"] && capsule.history?.turns.first?.modelSeconds == 2)
        #expect(asked == ["t1", "t1"])
        #expect(capsule.contextFill == 436_000.0 / 612_000 && capsule.ringNote == "6.2 Sol\n612K" && !capsule.ringNoteAlert)
        #expect(capsule.cacheNote == nil && capsule.cacheBar == nil && !capsule.cacheAlert && capsule.historyFooter == nil)
        #expect(early.details?.cache == CodexCacheNumbers(sessionInput: 1100, sessionCached: 990,
                                                          lastRequest: t0.addingTimeInterval(5), lastInput: 1000, lastCached: 990))
        // Two minutes after the answer, ≥ 300k and nothing in the background: the notice replaces the limit line.
        let later = source.poll(visibleTitle: "Port the overlay", now: ended.addingTimeInterval(120))
        #expect(later.details?.capsule.ringNote == "6.2 Sol\n압축 좋음" && later.details?.capsule.ringNoteAlert == true)
        let recorded = try String(contentsOfFile: records.file("codex-cache.jsonl"), encoding: .utf8)
        #expect(recorded.split(separator: "\n").count == 1 && recorded.contains(#""session":"\#(Self.thread)""#)
                && recorded.contains(#""model":"gpt-6.2-sol""#) && recorded.contains(#""hit":99"#))
        // Unknown title: no capsule, the route says why.
        let unknown = source.poll(visibleTitle: "Another chat", now: ended)
        #expect(unknown.details == nil && unknown.route.lastError == CodexTitleRoute.unmatched)
    }

    /// OverlayContext.Paseo.cs PaseoCodex: a Codex thread Paseo ran (any app name), its log moved to archived_sessions
    /// once the agent closed, gets the Codex capsule with its ring and the "압축 좋음" notice.
    @Test func paseoCodexThreads() throws {
        let folder = try TempFolder()
        let sessions = try Self.rollout(folder, context: 436_000)
        let archived = folder.file("archived_sessions")
        try FileManager.default.createDirectory(atPath: archived, withIntermediateDirectories: true)
        let live = sessions + "/2026/10/05/rollout-2026-10-05T00-00-00-\(Self.thread).jsonl"
        let text = try String(contentsOfFile: live, encoding: .utf8).replacingOccurrences(of: "Codex Desktop", with: "paseo_codex")
        try FileManager.default.removeItem(atPath: live)
        try write(archived + "/rollout-2026-10-05T00-00-00-\(Self.thread).jsonl", text)
        let records = try TempFolder()
        let source = PaseoCodexSource(roots: [sessions, archived], cacheLog: CodexCacheLog(folder: records.path))
        let ended = t0.addingTimeInterval(10)
        let capsule = source.capsule(threadID: Self.thread, now: ended.addingTimeInterval(120))
        #expect(capsule?.turn?.output == 210 && capsule?.contextFill == 436_000.0 / 612_000
                && capsule?.ringNote == "6.2 Sol\n압축 좋음" && capsule?.ringNoteAlert == true)
        #expect(source.capsule(threadID: "01a0b8a7-0000-7000-8000-0000000000bb") == nil, "a thread with no log: nothing")
    }

    @Test func assemblesCodexCapsuleWithEffort() throws {
        let folder = try TempFolder()
        let sessions = folder.url.appendingPathComponent("sessions/2026/10/05")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let path = sessions.appendingPathComponent("rollout-2026-10-05T00-00-00-\(Self.thread).jsonl").path
        let count = #"{"timestamp":"2026-10-05T00:00:05Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1100,"cached_input_tokens":990,"output_tokens":210,"reasoning_output_tokens":0,"total_tokens":1310},"last_token_usage":{"input_tokens":1000,"cached_input_tokens":990,"output_tokens":200,"total_tokens":436000},"model_context_window":612000}}}"#
        try write(path, [
            #"{"timestamp":"2026-10-05T00:00:00Z","type":"session_meta","payload":{"id":"\#(Self.thread)","originator":"Codex Desktop","source":"vscode"}}"#,
            #"{"timestamp":"2026-10-05T00:00:00Z","type":"event_msg","payload":{"type":"thread_settings_applied","thread_id":"\#(Self.thread)","thread_settings":{"reasoning_effort":"ultra"}}}"#,
            #"{"timestamp":"2026-10-05T00:00:00Z","type":"event_msg","payload":{"type":"task_started","turn_id":"t1"}}"#,
            #"{"timestamp":"2026-10-05T00:00:00Z","type":"turn_context","payload":{"turn_id":"t1","model":"gpt-6.2-sol","effort":"high"}}"#,
            E("token_count", input: 100, output: 10, time: "2026-10-05T00:00:01Z"),
            count,
            #"{"timestamp":"2026-10-05T00:00:10Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"t1","duration_ms":10000}}"#,
        ].joined(separator: "\n") + "\n")
        try write(folder.file("session_index.jsonl"), #"{"id":"\#(Self.thread)","thread_name":"Effort chat"}"# + "\n")
        let records = try TempFolder()
        let source = CodexSource(sessionRoot: folder.url.appendingPathComponent("sessions").path,
                                 cacheLog: CodexCacheLog(folder: records.path))
        let ended = t0.addingTimeInterval(10)
        let early = try #require(source.poll(visibleTitle: "Effort chat", now: ended.addingTimeInterval(60)).details?.capsule)
        #expect(early.turn?.reasoningEffort == "high")
        #expect(early.ringNote == "6.2 Sol\n612K\n(high)" && !early.ringNoteAlert)
        let later = try #require(source.poll(visibleTitle: "Effort chat", now: ended.addingTimeInterval(120)).details?.capsule)
        #expect(later.ringNote == "6.2 Sol\n압축 좋음\n(high)" && later.ringNoteAlert)
    }
}
