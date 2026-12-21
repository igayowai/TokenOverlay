import Foundation
import Darwin

/// A finished turn of the recent-turn list with the responses its log counted (for telemetry matching).
public struct CodexRecentTurn: Equatable, Sendable {
    public var turn: TurnStatistics
    public var responses: [CountedResponse]
}

/// Port of the Windows TurnStatisticsReader (TurnStatistics.cs:44-491): an incremental, read-only reader of one
/// Codex rollout JSONL. Only complete lines advance the state machine; a partial line is kept until its newline
/// arrives. No conversation text is stored.
///
/// Not thread-safe: use one reader from one queue (the app's background poll, every 350 ms).
public final class CodexTurnReader {
    public private(set) var logPath: String?
    private var offset: Int64 = 0
    private var partial: [UInt8] = []
    private var buffer = [UInt8](repeating: 0, count: 1 << 20)
    /// False while a long log is still being read through: nothing from it is shown until the end is reached.
    public private(set) var caughtUp = true
    /// How long one `read` call keeps reading before it returns (the next call continues).
    public var readSliceMs = 300
    /// Past this size a log is read from a few turns before the latest, not from its start.
    public var largeLogBytes: Int64 = 256 * 1024 * 1024
    /// How far back a large log is searched for its recent turns before reading from that point regardless.
    public var largeLogSearchBytes: Int64 = 1024 * 1024 * 1024

    private var turns: [String: Turn] = [:]
    private var last: Usage?
    private var active: Turn?
    private var finished: Turn?
    private var parseFailure = false
    public private(set) var sessionID: String?
    private var appliedFast: String?
    private var appliedEffort: String?
    /// Start of the turn the last `snapshot()` describes, for matching telemetry to that same turn.
    public private(set) var displayedStarted: Date?
    public private(set) var displayedResponses: [CountedResponse] = []
    private var lastRequestAt: Date?
    private var lastContext: Int64 = 0
    private var lastCached: Int64 = 0
    private var requests: [CodexRequest] = []
    private var lastOutputAt: Date?
    private var liveSubAgentStarts: [String: Date] = [:]
    public static let subAgentForgetAfter: TimeInterval = 3600
    private var order: [Turn] = []
    private var sawSettings = false

    public init() {}

    /// The session's running totals and its last request (Codex counts cached input inside input). Nil until the
    /// log was read to its end or before any input was counted.
    public var cache: CodexCacheNumbers? {
        guard caughtUp, let last, last.input > 0 else { return nil }
        return CodexCacheNumbers(sessionInput: last.input, sessionCached: last.cached, lastRequest: lastRequestAt,
                                 lastInput: lastContext, lastCached: lastCached)
    }

    /// Each request read since the last call, for the cache record file (CodexCacheLog).
    public func takeRequests() -> [CodexRequest] {
        defer { requests.removeAll() }
        return requests
    }

    /// Sub-agents this chat started and has not seen finish; one whose end never comes stops counting after an hour.
    public func liveSubAgents(now: Date) -> Int {
        liveSubAgentStarts.values.filter { now.timeIntervalSince($0) < Self.subAgentForgetAfter }.count
    }

    private struct Usage: Equatable {
        var input: Int64, output: Int64, cached: Int64
        static let zero = Usage(input: 0, output: 0, cached: 0)
    }

    private final class Turn {
        let id: String
        let started: Date?
        var baseline: Usage?
        var end: Usage?
        var seconds: Double?
        var endedAt: Date?
        var state = "진행 중"
        var closed = false
        var problem: String?
        var sawFast = false, sawUltra = false, sawStandard = false, sawUnknown = false
        var sawKnown: Bool { sawFast || sawUltra || sawStandard }
        var model: String?
        var effort: String?
        var responses: [CountedResponse] = []
        /// Started before this chat logged any applied settings (Codex records none ahead of a new chat's first turn).
        var awaitingFirstSettings = false

        init(id: String, started: Date?, baseline: Usage?) {
            self.id = id; self.started = started; self.baseline = baseline
        }

        /// tier: "fast", "ultra" or "standard" as read from service_tier; nil when the record names none we know.
        func observeFast(_ tier: String?) {
            switch tier {
            case "fast": sawFast = true
            case "ultra": sawUltra = true
            case "standard": sawStandard = true
            default: sawUnknown = true
            }
        }

        var fastMode: String {
            let kinds = (sawFast ? 1 : 0) + (sawUltra ? 1 : 0) + (sawStandard ? 1 : 0)
            if kinds > 1 { return "mixed" }
            if sawUnknown { return "unknown" }
            return sawFast ? "on" : sawUltra ? "ultra" : sawStandard ? "off" : "unknown"
        }
    }

    private static let accessWait = TurnStatistics(turnID: "", input: nil, output: nil, cached: nil, seconds: nil,
                                                   state: "로그 읽기 대기", running: false, problem: "파일 접근 대기")

    // MARK: reading

    /// Reads what was appended since the last call (for at most `readSliceMs`) and returns the turn to show, or nil
    /// while the log is not read through or has no turn yet.
    public func read(_ path: String) -> TurnStatistics? {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return Self.accessWait }
        defer { close(fd) }
        guard let length = Self.size(fd) else { return Self.accessWait }
        if logPath != path || length < offset {
            reset(path)
            if length > largeLogBytes {
                // A chat logged for weeks reaches many gigabytes; only its id is taken from the first line, then
                // reading starts a couple of turns before the shown ones (the oldest turn read lacks its starting
                // totals and is never shown). Settings recorded before that point are not seen.
                if let first = Self.firstLine(fd, length: length) { process(line: first) }
                sawSettings = true
                offset = Self.recentTurnsStart(fd: fd, length: length, count: TurnHistory.size + 2,
                                               searchBytes: largeLogSearchBytes)
            }
        }
        let started = DispatchTime.now().uptimeNanoseconds
        repeat {
            let read = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, off_t(offset)) }
            if read < 0 { return Self.accessWait }
            if read == 0 { break }
            offset += Int64(read)
            consume(count: read)
        } while Int((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000) < readSliceMs
        guard let now = Self.size(fd) else { return Self.accessWait }
        caughtUp = offset >= now
        if !caughtUp { return nil } // never present a partially scanned history as latest
        return snapshot()
    }

    private func reset(_ path: String) {
        logPath = path; offset = 0; partial.removeAll(); turns.removeAll(); order.removeAll(); sawSettings = false
        liveSubAgentStarts.removeAll()
        caughtUp = false
        last = nil; active = nil; finished = nil; parseFailure = false
        sessionID = nil; appliedFast = nil; appliedEffort = nil; lastRequestAt = nil; lastContext = 0; lastCached = 0; lastOutputAt = nil
        requests.removeAll()
    }

    private func consume(count: Int) {
        buffer.withUnsafeBufferPointer { all in
            let chunk = UnsafeBufferPointer(rebasing: all[0..<count])
            var start = 0
            while let end = chunk.index(of: UInt8(ascii: "\n"), from: start) {
                if partial.isEmpty {
                    processBytes(UnsafeBufferPointer(rebasing: chunk[start..<end]))
                } else {
                    partial.append(contentsOf: chunk[start..<end])
                    let line = partial
                    partial.removeAll(keepingCapacity: true)
                    line.withUnsafeBufferPointer { processBytes($0) }
                }
                start = end + 1
            }
            partial.append(contentsOf: chunk[start..<count])
        }
    }

    private static func size(_ fd: Int32) -> Int64? {
        var info = stat()
        return fstat(fd, &info) == 0 ? Int64(info.st_size) : nil
    }

    private static func readAt(_ fd: Int32, into buffer: inout [UInt8], count: Int, offset: Int64) -> Int {
        var total = 0
        while total < count {
            let got = buffer.withUnsafeMutableBytes { raw in
                pread(fd, raw.baseAddress! + total, count - total, off_t(offset) + off_t(total))
            }
            if got <= 0 { break }
            total += got
        }
        return total
    }

    private static func firstLine(_ fd: Int32, length: Int64) -> String? {
        var head = [UInt8](repeating: 0, count: Int(min(length, 1 << 20)))
        let read = readAt(fd, into: &head, count: head.count, offset: 0)
        return head.withUnsafeBufferPointer { all in
            let part = UnsafeBufferPointer(rebasing: all[0..<read])
            guard let end = part.index(of: UInt8(ascii: "\n")), end > 0 else { return nil }
            return part.string(from: 0, to: end)
        }
    }

    private static let turnMarkers = [Array(#""payload":{"type":"task_started""#.utf8),
                                      Array(#""payload":{"type":"turn_started""#.utf8)]
    private static let recordHead = Array(#"{"timestamp":"#.utf8)

    /// Where the line of the count-th latest turn start begins, searched backwards from the end of the log. Only a
    /// record's own type counts: the marker must sit in the head of a line that is a log record.
    static func recentTurnsStart(fd: Int32, length: Int64, count: Int, searchBytes: Int64) -> Int64 {
        let block = 4 << 20, overlap: Int64 = 64 << 10
        var starts = Set<Int64>()
        var buffer = [UInt8](repeating: 0, count: block)
        let floor = max(0, length - searchBytes)
        var end = length
        while end > floor && starts.count < count {
            let start = max(floor, end - Int64(block))
            let read = readAt(fd, into: &buffer, count: Int(end - start), offset: start)
            buffer.withUnsafeBufferPointer { all in
                let span = UnsafeBufferPointer(rebasing: all[0..<read])
                for marker in turnMarkers {
                    var from = 0
                    while let hit = span.index(of: marker, from: from) {
                        from = hit + marker.count
                        let lineStart = (span.lastIndex(of: UInt8(ascii: "\n"), before: hit) ?? -1) + 1
                        // A line begun before this block is judged in the earlier block, which overlaps this one.
                        if lineStart == 0 && start > 0 { continue }
                        if hit - lineStart > 256 || !span.hasPrefix(recordHead, at: lineStart) { continue }
                        starts.insert(start + Int64(lineStart))
                    }
                }
            }
            if start == floor { break }
            end = start + overlap
        }
        let sorted = starts.sorted()
        if sorted.count >= count || floor == 0 {
            return sorted.isEmpty ? 0 : sorted.suffix(count).min()!
        }
        // Fewer turns than wanted within the searched stretch: begin at the earliest start found, or the stretch's
        // first line.
        if let first = sorted.first { return first }
        var tail = [UInt8](repeating: 0, count: Int(min(Int64(block), length - floor)))
        let got = readAt(fd, into: &tail, count: tail.count, offset: floor)
        let newline = tail.withUnsafeBufferPointer {
            UnsafeBufferPointer(rebasing: $0[0..<got]).index(of: UInt8(ascii: "\n"))
        }
        return newline.map { floor + Int64($0) + 1 } ?? length
    }

    private func processBytes(_ line: UnsafeBufferPointer<UInt8>) {
        // Model output records carry long text; only their time is needed, and it is read from the line's head.
        if let at = Self.outputItemAt(line) {
            lastOutputAt = at
            return
        }
        if Self.relevant(line) { process(line: String(decoding: line, as: UTF8.self)) }
    }

    // What the model itself writes into a response. Tool results, user/developer messages and messages from other
    // agents arrive on their own schedule and say nothing about when the model stopped.
    private static let modelOutputKinds: Set<String> =
        ["reasoning", "function_call", "custom_tool_call", "local_shell_call", "web_search_call", "message"]
    private static let outputPrefix = Array(#"{"timestamp":""#.utf8)
    private static let outputMarker = Array(#""type":"response_item","payload":{"type":""#.utf8)
    private static let assistantRole = Array(#""role":"assistant""#.utf8)

    /// The time of a response_item line the model produced, read from the first bytes of the line; nil otherwise.
    static func outputItemAt(_ line: UnsafeBufferPointer<UInt8>) -> Date? {
        let head = UnsafeBufferPointer(rebasing: line[0..<min(line.count, 320)])
        guard head.hasPrefix(outputPrefix), let at = head.index(of: outputMarker), at >= outputPrefix.count,
              head.index(of: UInt8(ascii: "{"), from: outputPrefix.count, to: at) == nil else { return nil }
        let kindStart = at + outputMarker.count
        guard let close = head.index(of: UInt8(ascii: "\""), from: kindStart) else { return nil }
        let kind = head.string(from: kindStart, to: close)
        guard modelOutputKinds.contains(kind) else { return nil }
        if kind == "message", head.index(of: assistantRole, from: kindStart) == nil { return nil }
        guard let end = head.index(of: UInt8(ascii: "\""), from: outputPrefix.count), end > outputPrefix.count else {
            return nil
        }
        return CodexTime.parse(head.string(from: outputPrefix.count, to: end))
    }

    static func outputItemAt(_ line: [UInt8]) -> Date? { line.withUnsafeBufferPointer { outputItemAt($0) } }

    private static let typeKey = Array(#""type":""#.utf8)
    private static let payloadOpening = Array(#"","payload":{"type":""#.utf8)
    private static let subAgentItem = Array(#""item":{"type":"SubAgentActivity""#.utf8)
    private static let usedKinds: [[UInt8]] = ["token_count", "thread_settings_applied", "task_started", "turn_started",
                                               "task_complete", "turn_completed", "turn_aborted"].map { Array($0.utf8) }

    /// Nearly all of a Codex log is message and tool output this reader never uses. A line is left unparsed only
    /// when its own head names a record this reader ignores; anything shaped differently is parsed.
    static func relevant(_ line: UnsafeBufferPointer<UInt8>) -> Bool {
        let head = UnsafeBufferPointer(rebasing: line[0..<min(line.count, 256)])
        // The first "type" is the record's own only if no nested object opens before it.
        guard let at = head.index(of: typeKey), at >= 1,
              head.index(of: UInt8(ascii: "{"), from: 1, to: at) == nil else { return true }
        let nameStart = at + 8
        guard let close = head.index(of: UInt8(ascii: "\""), from: nameStart) else { return true }
        if head.equals(Array("session_meta".utf8), from: nameStart, to: close)
            || head.equals(Array("turn_context".utf8), from: nameStart, to: close) { return true }
        if !head.equals(Array("event_msg".utf8), from: nameStart, to: close) { return false }
        guard head.hasPrefix(payloadOpening, at: close) else { return true }
        let kindStart = close + payloadOpening.count
        guard let kindEnd = head.index(of: UInt8(ascii: "\""), from: kindStart) else { return true }
        // Of the many finished items only a sub-agent's start and end are read (the compaction notice waits for them).
        if head.equals(Array("item_completed".utf8), from: kindStart, to: kindEnd) {
            let wide = UnsafeBufferPointer(rebasing: line[0..<min(line.count, 512)])
            return wide.index(of: subAgentItem) != nil
        }
        return usedKinds.contains { head.equals($0, from: kindStart, to: kindEnd) }
    }

    static func relevant(_ line: [UInt8]) -> Bool { line.withUnsafeBufferPointer { relevant($0) } }

    // MARK: state machine

    func process(line: String) {
        if line.allSatisfy(\.isWhitespace) { return }
        do {
            let root = try CodexJSON.parse(Data(line.utf8))
            guard let p = try CodexJSON.object(root)["payload"] else { return }
            let rowType = try CodexJSON.text(root, "type")
            if rowType == "session_meta" {
                sessionID = try CodexJSON.text(p, "id")
                return
            }
            if rowType == "turn_context" {
                if let contextID = try CodexJSON.text(p, "turn_id"), let turn = turns[contextID], !turn.closed {
                    turn.observeFast(appliedFast)
                    turn.model = try CodexJSON.text(p, "model") ?? turn.model
                    turn.effort = try CodexJSON.text(p, "effort") ?? CodexJSON.text(p, "reasoning_effort") ?? turn.effort
                }
                return
            }
            if rowType == "response_item" {
                if let at = Self.outputItemAt(Array(line.utf8)) { lastOutputAt = at }
                return
            }
            if rowType != "event_msg" { return }
            let type = try CodexJSON.text(p, "type")
            switch type {
            case "thread_settings_applied":
                try applySettings(p)
            case "item_completed":
                // Sub-agents this chat started and has not seen finish: background work the compaction notice waits for.
                guard let item = try CodexJSON.object(p)["item"] as? [String: Any],
                      try CodexJSON.text(item, "type") == "SubAgentActivity",
                      let agent = try CodexJSON.text(item, "agent_thread_id") else { return }
                let kind = try CodexJSON.text(item, "kind")
                if kind == "started", let startedAt = try timestamp(root, p, "") {
                    liveSubAgentStarts[agent] = startedAt
                } else if kind == "completed" {
                    liveSubAgentStarts.removeValue(forKey: agent)
                }
            case "task_started", "turn_started":
                guard let id = try CodexJSON.text(p, "turn_id"), !id.isEmpty, turns[id] == nil else { return }
                if let open = active, !open.closed {
                    open.closed = true; open.state = "종료 기록 없음"
                    open.problem = "종료 기록 없음"; finished = open
                }
                let turn = Turn(id: id, started: try timestamp(root, p, "started_at"), baseline: last ?? .zero)
                active = turn
                turn.observeFast(appliedFast)
                turn.effort = appliedEffort
                turn.awaitingFirstSettings = !sawSettings
                if parseFailure { turn.problem = "손상된 기록 포함" }
                turns[id] = turn
                order.append(turn)
            case "token_count":
                try countTokens(root, p)
            case "task_complete", "turn_completed", "turn_aborted":
                let id = try CodexJSON.text(p, "turn_id")
                guard let target = id == nil ? active : turns[id!], !target.closed else { return }
                target.closed = true
                target.state = type == "turn_aborted" ? "중단" : "완료"
                let ms = try CodexJSON.number(p, "duration_ms")
                let end = try timestamp(root, p, "completed_at")
                target.endedAt = end
                if let ms {
                    target.seconds = Double(ms) / 1000
                } else if let end, let started = target.started {
                    target.seconds = end.timeIntervalSince(started)
                } else {
                    target.seconds = nil
                }
                if let seconds = target.seconds, seconds <= 0 { target.problem = "유효한 소요 시간 없음" }
                // A turn stopped before any response finished used no tokens: it is not a result worth showing,
                // so the previous completed turn stays on display.
                if !Self.isEmptyAbort(target) || finished == nil { finished = target }
            default:
                return
            }
        } catch {
            parseFailure = true
            active?.problem = "손상된 기록 포함"
        }
    }

    private func applySettings(_ p: Any) throws {
        // Applied settings belong to this session. Never read the current global/UI toggle.
        guard let session = sessionID, try CodexJSON.text(p, "thread_id") == session else { return }
        if let settings = try CodexJSON.object(p)["thread_settings"] as? [String: Any] {
            // The Codex app's own reading: priority or fast → Fast, ultrafast → Ultrafast (two bolts).
            switch try CodexJSON.text(settings, "service_tier") {
            case "priority", "fast": appliedFast = "fast"
            case "ultrafast": appliedFast = "ultra"
            case "default": appliedFast = "standard"
            default: appliedFast = nil
            }
            appliedEffort = try CodexJSON.text(settings, "reasoning_effort") ?? CodexJSON.text(settings, "effort")
        } else {
            appliedFast = nil
            appliedEffort = nil
        }
        if !sawSettings {
            // The chat's first settings record is the only evidence for the turns before it. It is taken as their
            // tier (an inference). Later records never relabel earlier turns.
            sawSettings = true
            for earlier in order where earlier.awaitingFirstSettings {
                earlier.awaitingFirstSettings = false
                if earlier.effort == nil { earlier.effort = appliedEffort }
                guard let initial = appliedFast, !earlier.sawKnown else { continue }
                earlier.sawUnknown = false
                earlier.observeFast(initial)
            }
        }
    }

    private func countTokens(_ root: Any, _ p: Any) throws {
        guard let info = try CodexJSON.object(p)["info"] as? [String: Any],
              let total = info["total_token_usage"] else { return }
        let totals = try CodexJSON.object(total)
        guard let inputValue = totals["input_tokens"], let outputValue = totals["output_tokens"] else { return }
        let value = Usage(input: try CodexJSON.int64(inputValue), output: try CodexJSON.int64(outputValue),
                          cached: try CodexJSON.number(total, "cached_input_tokens") ?? 0)
        let outputAt = lastOutputAt
        lastOutputAt = nil
        let explicitID = try CodexJSON.text(p, "turn_id")
        let owner = explicitID.map { turns[$0] } ?? active
        if explicitID != nil, let open = active, owner !== open {
            // A late counter crossing a new turn boundary cannot safely fix its baseline.
            open.problem = "턴 경계를 넘긴 지연 기록"
            return
        }
        // A chat continued in a second file keeps counting from its first file, so the file's first turn starts where
        // that count stood before this request: the running total less the request's own use.
        if last == nil, let owner, owner.end == nil, owner.baseline == .zero,
           let firstUsage = info["last_token_usage"] as? [String: Any] {
            owner.baseline = Usage(
                input: max(0, value.input - (try CodexJSON.number(firstUsage, "input_tokens") ?? 0)),
                output: max(0, value.output - (try CodexJSON.number(firstUsage, "output_tokens") ?? 0)),
                cached: max(0, value.cached - (try CodexJSON.number(firstUsage, "cached_input_tokens") ?? 0)))
        }
        if let last, value.input < last.input || value.output < last.output {
            owner?.problem = "누적 카운터 변경 · 집계 불완전"
        }
        if let owner, let last, value.output > last.output,
           let countedAt = CodexTime.parse(try CodexJSON.text(root, "timestamp")) {
            owner.responses.append(CountedResponse(at: countedAt, output: value.output - last.output, lastItem: outputAt))
        }
        // More input counted means a request reached the model and used or refreshed the cache.
        if value.input > (last?.input ?? 0), let requestAt = CodexTime.parse(try CodexJSON.text(root, "timestamp")) {
            let previousAt = lastRequestAt
            let previousContext = lastContext
            lastRequestAt = requestAt
            // That request's whole input and the part of it read from the cache.
            let lastUsage = info["last_token_usage"] as? [String: Any]
            lastContext = try lastUsage.map { try CodexJSON.number($0, "input_tokens") ?? 0 } ?? 0
            lastCached = try lastUsage.map { try CodexJSON.number($0, "cached_input_tokens") ?? 0 } ?? 0
            if lastContext > 0 {
                requests.append(CodexRequest(
                    at: requestAt, session: sessionID, model: owner?.model,
                    gapMinutes: previousAt.map { requestAt.timeIntervalSince($0) / 60 },
                    previousInput: previousContext, input: lastContext, cached: lastCached))
            }
        }
        last = value
        // A fresh running total: the next turn's starting point no longer depends on a damaged line.
        parseFailure = false
        if let owner {
            owner.end = value
            if owner.closed && !Self.isEmptyAbort(owner) { finished = owner }
        }
    }

    // MARK: results

    /// The turn to show: the last finished one, or the running one before any finished. `running` is set while a
    /// newer turn runs (the numbers are then the previous turn's).
    public func snapshot() -> TurnStatistics? {
        let shown = finished ?? active
        displayedStarted = shown?.started
        displayedResponses = shown?.responses ?? []
        guard let shown else { return nil }
        return Self.describe(shown, running: active.map { !$0.closed } ?? false)
    }

    /// Completed turns, newest first, each with the responses it counted.
    public func recent(_ count: Int) -> [CodexRecentTurn] {
        guard caughtUp else { return [] }
        return order.filter { $0.closed && !Self.isEmptyAbort($0) }.reversed().prefix(count)
            .map { CodexRecentTurn(turn: Self.describe($0, running: false), responses: $0.responses) }
    }

    private static func isEmptyAbort(_ t: Turn) -> Bool {
        guard t.state == "중단",
              t.problem == nil || t.problem == "유효한 소요 시간 없음",
              t.responses.isEmpty else { return false }
        guard let end = t.end, let baseline = t.baseline else { return true }
        return end.output == baseline.output && end.input == baseline.input && end.cached == baseline.cached
    }

    private static func describe(_ t: Turn, running: Bool) -> TurnStatistics {
        let valid = t.problem == nil && t.end != nil && t.baseline != nil
        let state = t.problem != nil ? "기록 불완전" : t.end == nil ? "집계 대기" : t.state
        var turn = TurnStatistics(
            turnID: t.id,
            input: valid ? t.end!.input - t.baseline!.input : nil,
            output: valid ? t.end!.output - t.baseline!.output : nil,
            cached: valid ? t.end!.cached - t.baseline!.cached : nil,
            seconds: t.seconds, state: state, running: running, problem: t.problem)
        turn.fastMode = t.fastMode
        turn.model = t.model
        turn.reasoningEffort = AppText.normalizedEffort(t.effort)
        turn.endedAt = t.endedAt
        return turn
    }

    private func timestamp(_ root: Any, _ p: Any, _ key: String) throws -> Date? {
        // Millisecond event timestamps preserve precision when duration_ms is unavailable.
        if let date = CodexTime.parse(try CodexJSON.text(root, "timestamp")) { return date }
        return try CodexJSON.number(p, key).map { Date(timeIntervalSince1970: Double($0)) }
    }
}
