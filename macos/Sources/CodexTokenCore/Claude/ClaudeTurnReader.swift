import Foundation

// Port of the Windows ClaudeTurnReader (pc/tokenoverlay-main e0e3e10, ClaudeDesktop.cs:15-323).
// Claude desktop "Code" tab sessions only. Regular claude.ai chats keep no local per-turn usage,
// so they are reported as unavailable instead of being estimated.
// Read-only JSONL reader for ~/.claude/projects/<dir>/<cliSessionId>.jsonl. No text is stored.

/// One main-agent response of a Claude turn, for matching telemetry to that same turn
/// (ModelRateTelemetry.cs:12 ClaudeResponse). Responses with the same request id are one request.
public struct ClaudeResponse: Equatable, Hashable, Sendable {
    public var requestID: String?
    public var output: Int64
    public var at: Date?
    public init(requestID: String?, output: Int64, at: Date? = nil) {
        self.requestID = requestID; self.output = output; self.at = at
    }
}

/// A finished turn of the recent-turn list with its responses (for telemetry).
public struct ClaudeRecentTurn: Equatable, Sendable {
    public var turn: TurnStatistics
    public var responses: [ClaudeResponse]
    public init(turn: TurnStatistics, responses: [ClaudeResponse]) { self.turn = turn; self.responses = responses }
}

/// Incremental reader of one Claude Code session log. Not thread-safe: use it from one queue.
public final class ClaudeTurnReader {
    /// Below this a fresh write is just a small chat's first request, not a rebuilt cache worth pointing out.
    public static let restoreFloor: Int64 = 20_000
    /// Bytes read per `read(path:)` call (Windows: 16 MiB per Read).
    public static let readBudget = 16 * 1024 * 1024

    private struct Usage {
        var input: Int64, output: Int64, cached: Int64
        var fast: Bool?
        var requestID: String?
        var at: Date?
    }

    private final class Turn {
        let id: String
        let started: Date?
        var last: Date?
        // One API response is logged once per content block with identical usage: count each id once.
        // Kept in first-seen order, like a .NET Dictionary that is only added to.
        var messageOrder: [String] = []
        var messages: [String: Usage] = [:]
        var done = false
        var awaitingTool = false
        var restored = false
        // Opened by a background task's notice: the app may never answer it, so it is not shown running until it does.
        var notice = false
        // Models of the main agent's responses, in order of first use.
        var models: [String] = []
        var effort: String?
        var state = "진행 중"
        var problem: String?

        init(id: String, started: Date?) { self.id = id; self.started = started }

        var usages: [Usage] { messageOrder.compactMap { messages[$0] } }
        var seconds: Double? {
            guard let started, let last else { return nil }
            return last.timeIntervalSince(started)
        }
        var fastMode: String {
            let all = usages
            // A cut-off response carries no speed; the turn's other responses still tell.
            if all.allSatisfy({ $0.fast == nil }) { return "unknown" }
            let on = all.contains { $0.fast == true }
            let off = all.contains { $0.fast == false }
            return on && off ? "mixed" : on ? "on" : "off"
        }
    }

    private var path: String?
    private var offset: UInt64 = 0
    private var pending = Data()
    private var active: Turn?
    private var previous: Turn?
    private var earlier: [Turn] = []
    // Whole-session cache facts: input and cache-read sums, and the last main-agent request with its cache lifetime.
    private var sessionInput: Int64 = 0, sessionCached: Int64 = 0, lastContext: Int64 = 0
    private var compacted = false
    // After a compaction only the summary's size is logged. The rest of the next request (tools, skills, memory, prompt)
    // is learned from this chat: the first request after the last compaction minus its summary, else the chat's first request.
    private var summary: Int64 = 0, overhead: Int64 = 0
    private var overheadLearned = false
    private var lastModelID: String?
    private var lastEffortLevel: String?
    private var folderPath: String?
    private var lastRequest: Date?
    private var ttl: Int?
    // When this session's tool calls launched the DeepSeek worker, newest last (for its rows on this session only).
    private var workerCallTimes: [Date] = []
    // Claude Code sometimes writes earlier records again further down (seen around a compaction): a record is read once.
    private var seen = Set<String>()

    /// Responses of the turn the last `snapshot()` described, for matching telemetry to that same turn.
    public private(set) var displayedResponses: [ClaudeResponse] = []
    /// False while the log is not read to its end; `read` then returns nil (never a half-read history).
    public private(set) var caughtUp = true

    public init() {}

    /// Reads what was appended since the last call (at most `readBudget` bytes) and returns the turn to show.
    /// nil while not caught up or when the session has no turn yet.
    public func read(path: String) -> TurnStatistics? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return Self.waitingForFile }
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { return Self.waitingForFile }
        if self.path != path || UInt64(info.st_size) < offset { reset(path: path) }
        do {
            try handle.seek(toOffset: offset)
            var budget = Self.readBudget
            while budget > 0 {
                guard let chunk = try handle.read(upToCount: min(1 << 20, budget)), !chunk.isEmpty else { break }
                offset += UInt64(chunk.count); budget -= chunk.count
                consume(chunk)
            }
        } catch {
            return Self.waitingForFile
        }
        var after = stat()
        let length = fstat(handle.fileDescriptor, &after) == 0 ? UInt64(after.st_size) : offset
        caughtUp = offset >= length
        if !caughtUp { return nil }
        return snapshot()
    }

    private static let waitingForFile = TurnStatistics(turnID: "", input: nil, output: nil, cached: nil, seconds: nil,
                                                       state: "로그 읽기 대기", running: false, problem: "파일 접근 대기")

    private func reset(path: String) {
        self.path = path; offset = 0; pending.removeAll(keepingCapacity: true); caughtUp = false
        active = nil; previous = nil; earlier.removeAll()
        sessionInput = 0; sessionCached = 0; lastContext = 0; lastRequest = nil; ttl = nil; compacted = false
        lastModelID = nil; lastEffortLevel = nil; folderPath = nil
        summary = 0; overhead = 0; overheadLearned = false; workerCallTimes.removeAll(); seen.removeAll()
    }

    private func consume(_ chunk: Data) {
        var start = chunk.startIndex
        while let newline = chunk[start...].firstIndex(of: UInt8(ascii: "\n")) {
            pending.append(chunk[start..<newline])
            processLine(String(decoding: pending, as: UTF8.self))
            pending.removeAll(keepingCapacity: true)
            start = chunk.index(after: newline)
        }
        if start < chunk.endIndex { pending.append(chunk[start...]) }
    }

    /// One log record (one JSON line without its newline).
    public func processLine(_ line: String) {
        if line.allSatisfy(\.isWhitespace) { return }
        guard let parsed = try? JSONSerialization.jsonObject(with: Data(line.utf8), options: [.fragmentsAllowed]),
              let root = parsed as? [String: Any] else {
            if let open = active, !open.done { open.problem = "손상된 기록 포함" }
            return
        }
        let type = ClaudeLogJSON.text(root, "type")
        if type == "api-request-blob" {
            guard !ClaudeLogJSON.isTrue(root["isSidechain"]) else { return }
            if let message = root["message"] as? [String: Any],
               let oc = message["output_config"] as? [String: Any],
               let effort = AppText.normalizedEffort(ClaudeLogJSON.text(oc, "effort")) {
                lastEffortLevel = effort
                active?.effort = effort
            }
            return
        }
        guard type == "user" || type == "assistant" || type == "system" else { return }
        // Sub-agent traffic is not the main agent's turn.
        if ClaudeLogJSON.isTrue(root["isSidechain"]) { return }
        if let uuid = ClaudeLogJSON.text(root, "uuid"), !uuid.isEmpty, !seen.insert(uuid).inserted { return }
        let at = ClaudeLogJSON.date(ClaudeLogJSON.text(root, "timestamp"))
        if folderPath == nil { folderPath = ClaudeLogJSON.text(root, "cwd") }

        if type == "system" {
            let subtype = ClaudeLogJSON.text(root, "subtype")
            // The compaction request itself is not logged; until the next request the old context size is stale.
            if subtype == "compact_boundary" {
                compacted = true; lastContext = 0
                summary = (root["compactMetadata"] as? [String: Any]).flatMap { ClaudeLogJSON.number($0, "postTokens") } ?? 0
                return
            }
            if subtype == "local_command", let open = active, !open.done, open.messages.isEmpty {
                open.done = true; open.state = "완료"
                return
            }
            if subtype == "turn_duration", let open = active, !open.done, !open.messages.isEmpty {
                open.done = true; open.state = "완료"
            }
            return
        }

        guard let message = root["message"] as? [String: Any] else { return }
        if type == "user" {
            // Meta records are not prompts, except a message another session sent: that starts a turn.
            if ClaudeLogJSON.isTrue(root["isMeta"]),
               !((root["origin"] as? [String: Any]).map { ClaudeLogJSON.text($0, "kind") == "peer" } ?? false) { return }
            // A compaction summary is not a prompt: an automatic compaction continues the turn it fell in.
            if ClaudeLogJSON.isTrue(root["isCompactSummary"]) { return }
            let (toolResult, text) = Self.describeUserContent(message)
            // A local command (/compact, /model) answers without the model: its turn ends with no reply.
            if let text, text.hasPrefix("<local-command-stdout>") || text.hasPrefix("<local-command-stderr>") {
                if let open = active, !open.done, open.messages.isEmpty { open.done = true; open.state = "완료" }
                return
            }
            if toolResult {
                if let open = active { open.done = false; open.state = "진행 중"; open.awaitingTool = false }
                return
            }
            if let text, text.hasPrefix("[Request interrupted") {
                if let open = active, !open.done {
                    open.done = true; open.state = "중단"; open.last = at ?? open.last
                }
                return
            }
            let id = ClaudeLogJSON.text(root, "promptId") ?? ClaudeLogJSON.text(root, "uuid") ?? ""
            if let open = active, !open.done {
                // A queued message delivered inside the same prompt continues the turn.
                if open.id == id { return }
                open.done = true; open.state = "중단"
                if open.awaitingTool { open.problem = "종료 기록 없음" }
            }
            // A turn with no reply (a local command, a prompt stopped at once) has nothing to show as the previous turn.
            if let open = active, !open.messages.isEmpty {
                previous = open
                earlier.append(open)
                if earlier.count > 16 { earlier.removeFirst() }
            }
            // Each response carries its own usage, so a damaged line only spoils the turn it fell in.
            let turn = Turn(id: id, started: at)
            turn.notice = text?.hasPrefix("<task-notification>") == true
            turn.effort = lastEffortLevel
            active = turn
            return
        }

        if let at, let blocks = message["content"] as? [Any] {
            for case let block as [String: Any] in blocks
            where ClaudeLogJSON.text(block, "type") == "tool_use" {
                if let input = block["input"] as? [String: Any], let command = ClaudeLogJSON.text(input, "command"),
                   Self.startsWorker(command) {
                    workerCallTimes.append(at)
                    if workerCallTimes.count > 32 { workerCallTimes.removeFirst() }
                }
            }
        }
        guard let open = active else { return }
        let model = ClaudeLogJSON.text(message, "model")
        // The app's own stand-in reply ("No response requested.", an API error) is no request: it ends the turn but adds
        // no usage, time or cache refresh. Seen 2026-10-21: one written 8 hours after a notice made an 8-hour 0-token turn.
        if model == "<synthetic>" {
            open.done = true; open.awaitingTool = false
            if !open.messages.isEmpty && open.state == "진행 중" { open.state = "완료" }
            return
        }
        if let model, !model.isEmpty, !model.hasPrefix("<"), !open.models.contains(model) { open.models.append(model) }
        if let messageID = ClaudeLogJSON.text(message, "id"), let usage = message["usage"] as? [String: Any] {
            let cached = ClaudeLogJSON.number(usage, "cache_read_input_tokens") ?? 0
            let created = ClaudeLogJSON.number(usage, "cache_creation_input_tokens") ?? 0
            let input = (ClaudeLogJSON.number(usage, "input_tokens") ?? 0) &+ created &+ cached
            let fast: Bool?
            switch ClaudeLogJSON.text(usage, "speed") {
            case "fast": fast = true
            case "standard": fast = false
            default: fast = nil
            }
            if let before = open.messages[messageID] {
                sessionInput -= before.input; sessionCached -= before.cached
            } else {
                open.messageOrder.append(messageID)
            }
            open.messages[messageID] = Usage(input: input, output: ClaudeLogJSON.number(usage, "output_tokens") ?? 0, cached: cached,
                                             fast: fast, requestID: ClaudeLogJSON.text(root, "requestId"), at: at)
            sessionInput += input; sessionCached += cached
            if created * 2 > input && input >= Self.restoreFloor { open.restored = true }
            if let creation = usage["cache_creation"] as? [String: Any] {
                if (ClaudeLogJSON.number(creation, "ephemeral_1h_input_tokens") ?? 0) > 0 { ttl = 60 }
                else if (ClaudeLogJSON.number(creation, "ephemeral_5m_input_tokens") ?? 0) > 0 { ttl = 5 }
            }
            if let at, lastRequest == nil || at > lastRequest! { lastRequest = at }
            // A synthetic reply with no usage is not a request: it neither sizes the context nor ends a compaction.
            if input > 0 {
                if compacted && summary > 0 && input > summary { overhead = input - summary; overheadLearned = true }
                else if !overheadLearned && overhead == 0 { overhead = input }
                lastContext = input; compacted = false
            }
            if let model, !model.isEmpty, !model.hasPrefix("<") { lastModelID = model }
        }
        if let at { open.last = at }
        let stop = ClaudeLogJSON.text(message, "stop_reason")
        open.awaitingTool = stop == "tool_use" || stop == "pause_turn"
        let finished = stop != nil && !open.awaitingTool
        open.done = finished
        open.state = finished ? "완료" : "진행 중"
    }

    /// Context of the last main-agent request. Right after a compaction, until the next request, the summary plus this
    /// chat's learned overhead; 0 when either is unknown (and while the log is not caught up).
    public var context: Int64 {
        guard caughtUp else { return 0 }
        if !compacted { return lastContext }
        return summary > 0 && overhead > 0 ? summary + overhead : 0
    }
    /// Model of the last main-agent request.
    public var lastModel: String? { lastModelID }
    /// Reasoning effort level of the last main-agent request (from `api-request-blob`).
    public var lastEffort: String? { lastEffortLevel }
    /// The folder the session works in (first `cwd` seen), for naming a session the app has no title for.
    public var folder: String? { folderPath }
    /// When this session's tool calls started the DeepSeek worker.
    public var workerCalls: [Date] { caughtUp ? workerCallTimes : [] }

    /// Whole-session prompt-cache facts; nil until a request with input was read.
    public var cache: ClaudeCacheState? {
        guard caughtUp && sessionInput > 0 else { return nil }
        return ClaudeCacheState(sessionInput: sessionInput, sessionCached: sessionCached, lastRequest: lastRequest,
                                ttlMinutes: ttl, lastContext: lastContext, compacted: compacted)
    }

    /// The turn to show: the last finished one while a newer one runs (then `running` is true).
    public func snapshot() -> TurnStatistics? {
        let running = active.map { !$0.done && !($0.notice && $0.messages.isEmpty) } ?? false
        let shown: Turn?
        if running || (active.map { $0.messages.isEmpty } ?? false) { shown = previous ?? active } else { shown = active }
        displayedResponses = shown.map(Self.responses) ?? []
        guard let shown else { return nil }
        return describe(shown, running: running, shownRunning: shown === active && running)
    }

    /// Finished turns, newest first, each with its responses for matching telemetry.
    public func recent(_ count: Int) -> [ClaudeRecentTurn] {
        guard caughtUp else { return [] }
        var turns = earlier
        if let open = active, open.done, !open.messages.isEmpty { turns.append(open) }
        return turns.reversed().prefix(max(0, count)).map {
            ClaudeRecentTurn(turn: describe($0, running: false, shownRunning: false), responses: Self.responses($0))
        }
    }

    private static func responses(_ t: Turn) -> [ClaudeResponse] {
        t.usages.filter { $0.requestID != nil || $0.output > 0 }
            .map { ClaudeResponse(requestID: $0.requestID, output: $0.output, at: $0.at) }
    }

    private func describe(_ t: Turn, running: Bool, shownRunning: Bool) -> TurnStatistics {
        let valid = t.problem == nil && !t.messages.isEmpty
        let seconds = shownRunning ? nil : t.seconds
        let problem = t.problem ?? (!shownRunning && !((seconds ?? 0) > 0) ? "유효한 소요 시간 없음" : nil)
        let all = t.usages
        var stats = TurnStatistics(
            turnID: t.id,
            input: valid ? all.reduce(0) { $0 + $1.input } : nil,
            output: valid ? all.reduce(0) { $0 + $1.output } : nil,
            cached: valid ? all.reduce(0) { $0 + $1.cached } : nil,
            seconds: seconds,
            state: problem != nil ? "기록 불완전" : t.messages.isEmpty ? "집계 대기" : t.state,
            running: running, problem: problem)
        stats.fastMode = t.fastMode
        stats.restored = t.restored
        stats.model = t.models.last.map { $0 + (t.models.count > 1 ? "+" : "") }
        stats.reasoningEffort = t.effort ?? lastEffortLevel
        return stats
    }

    private static func describeUserContent(_ message: [String: Any]) -> (toolResult: Bool, text: String?) {
        guard let content = message["content"] else { return (false, nil) }
        if let text = content as? String { return (false, text) }
        guard let blocks = content as? [Any] else { return (false, nil) }
        var first: String?
        for case let block as [String: Any] in blocks {
            let kind = ClaudeLogJSON.text(block, "type")
            if kind == "tool_result" { return (true, nil) }
            if kind == "text", first == nil { first = ClaudeLogJSON.text(block, "text") }
        }
        return (false, first)
    }

    /// DeepSeekRateSource.StartsWorker (DeepSeekRate.cs:132): a command that runs the DeepSeek worker.
    static func startsWorker(_ command: String) -> Bool {
        func has(_ part: String) -> Bool { command.range(of: part, options: .caseInsensitive) != nil }
        return has("dsh-worker") && (has("run-worker") || has("dsh.cmd") || has("bin.js"))
    }
}

/// JSON helpers matching System.Text.Json's typed reads in the Windows readers.
enum ClaudeLogJSON {
    static func text(_ object: [String: Any], _ key: String) -> String? { object[key] as? String }

    /// A JSON integer (TryGetInt64); booleans and fractions are not numbers here.
    static func number(_ object: [String: Any], _ key: String) -> Int64? {
        guard let value = object[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              !CFNumberIsFloatType(value) else { return nil }
        return value.int64Value
    }

    /// JSON `true` only.
    static func isTrue(_ value: Any?) -> Bool {
        guard let value = value as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
        return value.boolValue
    }

    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()

    /// ISO 8601 timestamp ("2026-10-05T00:00:00.123Z", any number of fraction digits, Z or ±hh:mm).
    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        if let fast = fastDate(text) { return fast }
        return fractional.date(from: text) ?? plain.date(from: text)
    }

    private static func fastDate(_ text: String) -> Date? {
        let b = Array(text.utf8)
        guard b.count >= 20, b[4] == 45, b[7] == 45, b[10] == 84 || b[10] == 116 || b[10] == 32, b[13] == 58, b[16] == 58
        else { return nil }
        func digits(_ from: Int, _ count: Int) -> Int? {
            var value = 0
            for i in from..<(from + count) {
                guard i < b.count, b[i] >= 48, b[i] <= 57 else { return nil }
                value = value * 10 + Int(b[i] - 48)
            }
            return value
        }
        guard let year = digits(0, 4), let month = digits(5, 2), let day = digits(8, 2), let hour = digits(11, 2),
              let minute = digits(14, 2), let second = digits(17, 2),
              (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 60 else { return nil }
        var i = 19
        var fraction = 0.0
        if i < b.count, b[i] == 46 {
            i += 1
            var scale = 0.1
            let begin = i
            while i < b.count, b[i] >= 48, b[i] <= 57 { fraction += Double(b[i] - 48) * scale; scale /= 10; i += 1 }
            if i == begin { return nil }
        }
        var offsetSeconds = 0
        guard i < b.count else { return nil }
        if b[i] == 90 || b[i] == 122 {
            i += 1
        } else if b[i] == 43 || b[i] == 45 {
            guard let oh = digits(i + 1, 2), i + 3 < b.count, b[i + 3] == 58, let om = digits(i + 4, 2) else { return nil }
            offsetSeconds = (oh * 3600 + om * 60) * (b[i] == 45 ? -1 : 1)
            i += 6
        } else { return nil }
        guard i == b.count else { return nil }
        // Days from civil (Howard Hinnant), proleptic Gregorian.
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146097 + doe - 719468
        let whole = days * 86400 + hour * 3600 + minute * 60 + second - offsetSeconds
        return Date(timeIntervalSince1970: Double(whole) + fraction)
    }
}
