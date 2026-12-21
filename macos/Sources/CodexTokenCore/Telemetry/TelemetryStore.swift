import Darwin
import Foundation

// Port of ModelRateTelemetry.cs (pc/tokenoverlay-main e0e3e10): ClaudeResponse, ModelRate.None/Waiting, TelemetryStore.

// ClaudeResponse (request id, output, time) is defined once, in Claude/ClaudeTurnReader.swift.

extension ModelRate {
    /// ModelRate.Waiting.
    public static let waiting = "계측 수집 대기"
    /// ModelRate.None: nothing collected for the turn yet.
    public static let empty = ModelRate(seconds: nil, requests: 0, note: waiting)
}

/// In-memory, allow-listed view of local OTLP telemetry. Only ids, durations and token counts are kept:
/// no prompt text, tool arguments, e-mail or account/organization ids.
public final class TelemetryStore: @unchecked Sendable {
    static let maxClaudeRequests = 20000
    static let maxStreams = 20000
    static let maxCodexWaits = 20000
    static let maxUnresolved = 2000
    // As many as are kept in memory: with a dozen sessions busy, 5000 was about two hours (seen 2026-11-18).
    static let maxSavedClaude = maxClaudeRequests
    static let maxSavedCodex = 2000
    static let maxSavedPending = 300

    /// A request the overlay did not receive is usually lost for good; once the missing ones are past the time
    /// telemetry takes to arrive and most of the turn was collected, the rates are taken over the requests that were.
    public static let claudeArrival: TimeInterval = 30
    /// Order inside a turn: request ends → its tools run → the log writes that response's token record.
    static let clockSlackMs = 200.0
    /// The first response of a turn may take an orphan request that ended up to this long before it.
    static let orphanLeadMs = 120_000.0

    /// ~/Library/Application Support/TokenOverlay/model-rate-cache.json
    public static var defaultCacheURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("TokenOverlay", isDirectory: true).appendingPathComponent("model-rate-cache.json")
    }

    private struct ClaudeTiming: Equatable {
        var ms: Double
        var ttft: Double?
    }

    // endMs: when the span ended (Unix ms), 0 for entries cached by a build that did not keep it.
    private struct SpanInfo {
        var parent: String?
        var turnID: String?
        var stream: Bool
        var milliseconds: Double
        var endMs: Double
    }

    // Codex reports each finished request's wait for the first piece in a log record of its own, with no link to the
    // request's span. It is written the moment the request ends (measured 2026-10-21: within 0.1 ms of the span's end).
    private struct CodexWait: Equatable {
        var atMs: Double
        var ttftMs: Double
        var output: Int64?
    }

    private let maxSpans: Int
    private let lock = NSLock()
    private var claude: [String: ClaudeTiming] = [:]
    private var claudeOrder = TelemetryQueue<String>()
    private var spans: [String: SpanInfo] = [:]
    private var spanOrder = TelemetryQueue<String>()
    private var streams: [String] = []
    // Requests whose turn is not known yet: their ancestors arrive later, and must be read before they are evicted.
    private var unresolvedStreams: [String] = []
    private var codexWaits: [CodexWait] = []
    private var dirty = false
    private var changeVersion: UInt64 = 0

    public init(maxSpans: Int = 100_000) {
        self.maxSpans = maxSpans
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    public var isDirty: Bool { locked { dirty } }
    public var claudeRequests: Int { locked { claude.count } }
    public var claudeRequestsWithTtft: Int { locked { claude.values.filter { $0.ttft != nil }.count } }
    public var codexStreams: Int { locked { streams.count } }

    // MARK: cache (model-rate-cache.json)

    /// The cache text: request/turn ids, durations and token counts only, the same allow-listed fields as in memory.
    public func export() -> String {
        locked { exportLocked() }
    }

    private func exportLocked() -> String {
        let claudeRows: [TelemetryJSON] = claudeOrder.elements.filter { claude[$0] != nil }.suffix(Self.maxSavedClaude).map { id in
            let timing = claude[id]!
            var row: [TelemetryJSON] = [.string(id), TelemetryJSON.number(timing.ms)]
            if let wait = timing.ttft { row.append(TelemetryJSON.number(wait)) }
            return .array(row)
        }
        // Only requests already tied to a turn are worth keeping; the span tree itself is not saved.
        let tied = streams.compactMap { id -> (String, String)? in
            guard let turn = resolveTurn(id) else { return nil }
            return (id, turn)
        }.suffix(Self.maxSavedCodex)
        let streamRows: [TelemetryJSON] = tied.map { id, turn in
            let info = spans[id]!
            return .array([.string(id), .string(turn), TelemetryJSON.number(info.milliseconds), TelemetryJSON.number(info.endMs)])
        }
        // Requests of a turn still running do not know their turn yet (its span arrives when the turn ends).
        // Keep them and the ancestors seen so far, so a restart in the middle of a turn does not lose them.
        var pending: [TelemetryJSON] = []
        var seen = Set<String>()
        for id in unresolvedStreams.suffix(Self.maxSavedPending) {
            var current: String? = id
            var hop = 0
            while hop < 64, let key = current, let info = spans[key], seen.insert(key).inserted {
                pending.append(.array([.string(key), .string(info.parent ?? ""), .string(info.turnID ?? ""),
                                       TelemetryJSON.number(Int64(info.stream ? 1 : 0)),
                                       TelemetryJSON.number(info.milliseconds), TelemetryJSON.number(info.endMs)]))
                current = info.parent
                hop += 1
            }
        }
        let waits: [TelemetryJSON] = codexWaits.suffix(Self.maxSavedCodex).map {
            .array([TelemetryJSON.number($0.atMs), TelemetryJSON.number($0.ttftMs), TelemetryJSON.number($0.output ?? -1)])
        }
        let root: TelemetryJSON = .object([
            .init(key: "version", value: .number("1")),
            .init(key: "claude", value: .array(claudeRows)),
            .init(key: "codexStreams", value: .array(streamRows)),
            .init(key: "codexPending", value: .array(pending)),
            .init(key: "codexWaits", value: .array(waits)),
        ])
        return root.compactText()
    }

    struct CacheFormatError: Error {}

    /// Reads a cache written by `export` (or by the Windows overlay). Throws on a damaged file; rows read before the
    /// damage stay, as on Windows.
    public func importCache(_ text: String) throws {
        let root = try TelemetryJSON.parse(Data(text.utf8))
        guard root.isObject, let version = root["version"] else { return }
        guard try Self.int32(version) == 1 else { return }
        try locked {
            for row in Self.rows(root, "claude", width: 2) {
                if let id = try Self.string(row[0]), !id.isEmpty {
                    let ms = try Self.double(row[1])
                    let ttft = row.count > 2 ? try Self.double(row[2]) : nil
                    rememberClaude(id, ms, ttft, overwrite: false)
                }
            }
            for row in Self.rows(root, "codexStreams", width: 3) {
                guard let id = try Self.string(row[0]), !id.isEmpty, let turn = try Self.string(row[1]), !turn.isEmpty,
                      spans[id] == nil else { continue }
                spans[id] = SpanInfo(parent: nil, turnID: turn, stream: true, milliseconds: try Self.double(row[2]),
                                     endMs: row.count > 3 ? try Self.double(row[3]) : 0)
                streams.append(id)
            }
            for row in Self.rows(root, "codexPending", width: 6) {
                guard let id = try Self.string(row[0]), !id.isEmpty, spans[id] == nil else { continue }
                let stream = try Self.int32(row[3]) != 0
                let parent = try Self.string(row[1])
                let turn = try Self.string(row[2])
                spans[id] = SpanInfo(parent: (parent?.isEmpty ?? true) ? nil : parent, turnID: (turn?.isEmpty ?? true) ? nil : turn,
                                     stream: stream, milliseconds: try Self.double(row[4]), endMs: try Self.double(row[5]))
                if stream {
                    streams.append(id)
                    unresolvedStreams.append(id)
                } else {
                    spanOrder.enqueue(id)
                }
            }
            for row in Self.rows(root, "codexWaits", width: 3) {
                let output = try Self.int64(row[2])
                rememberCodexWait(try Self.double(row[0]), try Self.double(row[1]), output >= 0 ? output : nil)
            }
            dirty = false
            changeVersion &+= 1
        }
    }

    private static func rows(_ root: TelemetryJSON, _ name: String, width: Int) -> [[TelemetryJSON]] {
        guard let rows = root[name]?.arrayItems else { return [] }
        return rows.compactMap { row in
            guard let items = row.arrayItems, items.count >= width else { return nil }
            return items
        }
    }

    // JsonElement.GetString / GetDouble / GetInt32 / GetInt64: a wrong kind throws.
    private static func string(_ value: TelemetryJSON) throws -> String? {
        switch value {
        case .string(let text): return text
        case .null: return nil
        default: throw CacheFormatError()
        }
    }

    private static func double(_ value: TelemetryJSON) throws -> Double {
        guard case .number(let raw) = value, let number = Double(raw), number.isFinite else { throw CacheFormatError() }
        return number
    }

    private static func int32(_ value: TelemetryJSON) throws -> Int32 {
        guard case .number(let raw) = value, let number = Int32(raw) else { throw CacheFormatError() }
        return number
    }

    private static func int64(_ value: TelemetryJSON) throws -> Int64 {
        guard case .number(let raw) = value, let number = Int64(raw) else { throw CacheFormatError() }
        return number
    }

    /// Writes the cache through a unique temporary file that replaces the old one.
    /// Clears `isDirty` only after the disk replace succeeds and no newer ingest arrived in the meantime.
    public func save(to url: URL = TelemetryStore.defaultCacheURL) throws {
        let (json, capturedVersion) = locked { (exportLocked(), changeVersion) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tempPath = url.path + ".\(UUID().uuidString).tmp"
        let temporary = URL(fileURLWithPath: tempPath)
        var createdTemp = false
        do {
            try Data(json.utf8).write(to: temporary)
            createdTemp = true
            if rename(tempPath, url.path) != 0 {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
        } catch {
            if createdTemp { _ = unlink(tempPath) }
            throw error
        }
        locked {
            if changeVersion == capturedVersion {
                dirty = false
            }
        }
    }

    /// False when the file is missing or damaged: a damaged cache only means the model line starts empty.
    @discardableResult
    public func load(from url: URL = TelemetryStore.defaultCacheURL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else { return false }
        do {
            try importCache(String(decoding: data, as: UTF8.self))
            return true
        } catch {
            return false
        }
    }

    // MARK: ingest

    /// One OTLP/JSON export body (traces or logs).
    public func ingest(_ data: Data) throws {
        ingest(try TelemetryJSON.parse(data))
    }

    func ingest(_ root: TelemetryJSON) {
        guard root.isObject else { return }
        locked {
            for span in Self.leaves(root, "resourceSpans", "scopeSpans", "spans") {
                ingestSpan(span)
                dirty = true
                changeVersion &+= 1
            }
            unresolvedStreams.removeAll { spans[$0] == nil || resolveTurn($0) != nil }
            if unresolvedStreams.count > Self.maxUnresolved {
                unresolvedStreams.removeFirst(unresolvedStreams.count - Self.maxUnresolved)
            }
            evictNonStreamSpans()
            for log in Self.leaves(root, "resourceLogs", "scopeLogs", "logRecords") {
                ingestLog(log)
                dirty = true
                changeVersion &+= 1
            }
        }
    }

    private func ingestSpan(_ span: TelemetryJSON) {
        let name = Self.text(span, "name") ?? ""
        if name == "claude_code.llm_request" {
            // duration_ms covers the whole request including retries; the id is the answered attempt's.
            if let requestID = Self.attribute(span, "request_id"), !requestID.isEmpty, let ms = Self.number(span, "duration_ms") {
                rememberClaude(requestID, ms, Self.number(span, "ttft_ms"), overwrite: true)
            }
            return
        }
        if name.hasPrefix("claude_code.") { return }
        guard let id = Self.text(span, "spanId"), !id.isEmpty, spans[id] == nil else { return }
        // Only the real transport span counts. run_sampling_request also contains the tool wait.
        let stream = name.hasSuffix(".stream_request")
        let turn = Self.attribute(span, "turn_id") ?? Self.attribute(span, "turn.id")
        let ended = Self.nanos(span, "endTimeUnixNano")
        let elapsed = (ended - Self.nanos(span, "startTimeUnixNano")) / Decimal(1_000_000)
        let parent = Self.text(span, "parentSpanId")
        spans[id] = SpanInfo(parent: (parent?.isEmpty ?? true) ? nil : parent, turnID: (turn?.isEmpty ?? true) ? nil : turn,
                             stream: stream, milliseconds: Self.double(elapsed), endMs: Self.double(ended / Decimal(1_000_000)))
        // The surrounding span tree is large (thousands of spans per request) and only needed until a request
        // knows its turn, so it is evicted on its own budget; the requests themselves are kept much longer.
        if stream {
            streams.append(id)
            unresolvedStreams.append(id)
            while streams.count > Self.maxStreams {
                spans[streams[0]] = nil
                streams.removeFirst()
            }
        } else {
            spanOrder.enqueue(id)
            if spanOrder.count > maxSpans + 4096 {
                evictNonStreamSpans()
            }
        }
    }

    private func evictNonStreamSpans() {
        guard spanOrder.count > maxSpans else { return }
        if unresolvedStreams.isEmpty {
            while spanOrder.count > maxSpans, let old = spanOrder.dequeue() {
                spans[old] = nil
            }
            return
        }
        // Protect ancestor chains of currently unresolved streams so high span volume
        // cannot sever a stream's parent link before its turn span arrives.
        var protected = Set<String>()
        for streamID in unresolvedStreams {
            var current = spans[streamID]?.parent
            var hop = 0
            while hop < 64, let key = current, let info = spans[key], protected.insert(key).inserted {
                current = info.parent
                hop += 1
            }
        }
        var attempts = spanOrder.count
        while spanOrder.count > maxSpans && attempts > 0, let old = spanOrder.dequeue() {
            attempts -= 1
            if protected.contains(old) {
                spanOrder.enqueue(old)
            } else {
                spans[old] = nil
            }
        }
    }

    private func ingestLog(_ log: TelemetryJSON) {
        let name = Self.attribute(log, "event.name")
        if name == "api_request" || name == "claude_code.api_request" {
            if let requestID = Self.attribute(log, "request_id"), !requestID.isEmpty, let ms = Self.number(log, "duration_ms") {
                rememberClaude(requestID, ms, Self.number(log, "ttft_ms"), overwrite: false)
            }
        } else if name == "codex.sse_event", Self.attribute(log, "event.kind") == "response.completed",
                  let ttft = Self.number(log, "ttft_ms") {
            let time = Self.nanos(log, "timeUnixNano")
            let at = time > 0 ? time : Self.nanos(log, "observedTimeUnixNano")
            guard at > 0 else { return }
            let output = Self.number(log, "output_token_count").map { Self.truncatedInt64($0) }
            rememberCodexWait(Self.double(at / Decimal(1_000_000)), ttft, output)
        }
    }

    private func rememberCodexWait(_ atMs: Double, _ ttftMs: Double, _ output: Int64?) {
        let wait = CodexWait(atMs: atMs, ttftMs: ttftMs, output: output)
        if codexWaits.contains(wait) { return } // re-sent
        codexWaits.append(wait)
        if codexWaits.count > Self.maxCodexWaits { codexWaits.removeFirst(codexWaits.count - Self.maxCodexWaits) }
    }

    // The span and the event of one request may each carry the first-piece wait; whichever has it keeps it.
    private func rememberClaude(_ requestID: String, _ milliseconds: Double, _ ttft: Double?, overwrite: Bool) {
        if let known = claude[requestID] {
            claude[requestID] = ClaudeTiming(ms: overwrite ? milliseconds : known.ms,
                                             ttft: (overwrite ? ttft : known.ttft) ?? known.ttft ?? ttft)
            return
        }
        claude[requestID] = ClaudeTiming(ms: milliseconds, ttft: ttft)
        claudeOrder.enqueue(requestID)
        while claudeOrder.count > Self.maxClaudeRequests, let old = claudeOrder.dequeue() { claude[old] = nil }
    }

    // MARK: Claude

    /// requestIDs: one per main-agent response of the turn, exactly as the session log lists them.
    public func claudeTurn(requestIDs: [String?]) -> ModelRate {
        claudeTurn(requestIDs.map { ClaudeResponse(requestID: $0, output: 0) })
    }

    public func claudeTurn(_ responses: [ClaudeResponse], now: Date? = nil) -> ModelRate {
        // A response logged once per content block, or repeated, is one request.
        var order: [String] = []
        var grouped: [String: ClaudeResponse] = [:]
        for response in responses {
            guard let id = response.requestID else { continue }
            if var known = grouped[id] {
                known.output = max(known.output, response.output)
                if let at = response.at { known.at = known.at.map { max($0, at) } ?? at }
                grouped[id] = known
            } else {
                grouped[id] = response
                order.append(id)
            }
        }
        let wanted = order.map { grouped[$0]! } + responses.filter { $0.requestID == nil }
        if wanted.isEmpty { return .empty }
        return locked {
            // Whole request times, and the same less each one's wait for the first piece (generating time only).
            var total = 0.0, pure = 0.0
            var found = 0, timed = 0
            var output: Int64 = 0
            var late = false
            let cut = (now ?? Date()).addingTimeInterval(-Self.claudeArrival)
            for response in wanted {
                if let id = response.requestID, let request = claude[id] {
                    found += 1
                    total += request.ms
                    output += response.output
                    if let wait = request.ttft {
                        pure += request.ms - min(wait, request.ms)
                        timed += 1
                    }
                } else if let at = response.at, at <= cut {
                    // long past: lost for good
                } else {
                    late = true
                }
            }
            if found == 0 {
                var none = ModelRate.empty
                none.pureNote = ModelRate.waiting
                return none
            }
            var partial: String?
            if found < wanted.count {
                let note = "계측 일부 누락 (\(found)/\(wanted.count))"
                if late || found * 2 < wanted.count || output <= 0 {
                    return ModelRate(seconds: nil, requests: found, note: note, pureNote: note)
                }
                partial = "요청 \(wanted.count)건 중 \(found)건 기준 · 나머지는 계측 누락"
            }
            var rate = ModelRate(seconds: total / 1000, requests: found, note: nil,
                                 output: partial == nil ? nil : output, partial: partial)
            if timed < found {
                rate.pureNote = "첫 토큰 대기 계측 없음 (\(found - timed)/\(found))"
            } else {
                rate.pureSeconds = pure / 1000
            }
            return rate
        }
    }

    // MARK: Codex

    /// A turn's requests are the transport spans below a span that names the turn. Each response the session log
    /// counted is paired with the request that ended at that moment. Requests with no counted response (cut off, or a
    /// context compaction) are left out. A request lasts until the later of its span's end and the last output the log
    /// wrote for its response (Codex may close the span once the reply starts streaming).
    public func codexTurn(_ turnID: String, responses: [CountedResponse]) -> ModelRate {
        locked {
            var own: [SpanInfo] = []
            // Requests whose turn could not be found (seen 2026-11-19: a parent two levels up never arrived).
            var orphans: [SpanInfo] = []
            for id in streams {
                let owner = resolveTurn(id)
                guard let info = spans[id] else { continue }
                if owner == turnID { own.append(info) } else if owner == nil && info.endMs > 0 { orphans.append(info) }
            }
            if own.isEmpty || responses.isEmpty { return .empty }
            if own.contains(where: { $0.endMs <= 0 }) {
                // Cached by an older build without end times: only an exact one-to-one count can be trusted.
                return own.count == responses.count
                    ? ModelRate(seconds: own.reduce(0) { $0 + $1.milliseconds } / 1000, requests: own.count, note: nil,
                                pureNote: "첫 토큰 대기 계측 없음")
                    : ModelRate(seconds: nil, requests: own.count, note: "계측 일부 누락 (요청 \(own.count) · 응답 \(responses.count))")
            }
            var total = 0.0, pure = 0.0, worst = 0.0
            var matched = 0, timed = 0
            var used = [Bool](repeating: false, count: own.count)
            var usedOrphans = Set<Int>()
            var takenWaits = Set<Int>()
            var previousAt = Double.nan
            // OrderBy is stable: equal times keep the log's order.
            let ordered = responses.enumerated().sorted { a, b in
                a.element.at != b.element.at ? a.element.at < b.element.at : a.offset < b.offset
            }.map(\.element)
            for response in ordered {
                let at = Self.unixMilliseconds(response.at)
                let after = previousAt.isNaN ? at - Self.orphanLeadMs : previousAt
                previousAt = at
                var best = -1
                var bestEnd = -Double.greatestFiniteMagnitude
                for (index, stream) in own.enumerated() where stream.endMs <= at + Self.clockSlackMs && stream.endMs > bestEnd {
                    best = index
                    bestEnd = stream.endMs
                }
                let chosen: SpanInfo
                if best >= 0 && !used[best] {
                    used[best] = true
                    chosen = own[best]
                } else {
                    let orphan = findOrphan(orphans, usedOrphans, after: after, at: at, output: response.output)
                    guard orphan >= 0 else { continue }
                    usedOrphans.insert(orphan)
                    chosen = orphans[orphan]
                    bestEnd = chosen.endMs
                }
                let bestGap = abs(at - bestEnd)
                let spanEnd = chosen.endMs
                let lastOutput = response.lastItem.map(Self.unixMilliseconds) ?? spanEnd
                let request = chosen.milliseconds + min(max(lastOutput - spanEnd, 0), max(0, at + Self.clockSlackMs - spanEnd))
                total += request
                let wait = findCodexWait(spanEnd: spanEnd, at: at, output: response.output, taken: takenWaits)
                if wait >= 0 {
                    takenWaits.insert(wait)
                    pure += request - min(codexWaits[wait].ttftMs, request)
                    timed += 1
                }
                worst = max(worst, bestGap)
                matched += 1
            }
            if matched < responses.count {
                let note = "계측 일부 누락 (\(matched)/\(responses.count))"
                return ModelRate(seconds: nil, requests: matched, note: note, worstOffsetMs: worst, pureNote: note)
            }
            return timed < matched
                ? ModelRate(seconds: total / 1000, requests: matched, note: nil, worstOffsetMs: worst,
                            pureNote: "첫 토큰 대기 계측 없음 (\(matched - timed)/\(matched))")
                : ModelRate(seconds: total / 1000, requests: matched, note: nil, worstOffsetMs: worst, pureSeconds: pure / 1000)
        }
    }

    // The wait recorded when this request ended: between its span's end and its token record, with the same output.
    private func findCodexWait(spanEnd: Double, at: Double, output: Int64, taken: Set<Int>) -> Int {
        var found = -1
        for index in stride(from: codexWaits.count - 1, through: 0, by: -1) {
            let wait = codexWaits[index]
            if taken.contains(index) || wait.atMs < spanEnd - Self.clockSlackMs
                || wait.atMs > max(spanEnd, at) + Self.clockSlackMs { continue }
            if let counted = wait.output, counted != output { continue }
            if found < 0 || abs(wait.atMs - spanEnd) < abs(codexWaits[found].atMs - spanEnd) { found = index }
        }
        return found
    }

    // A response the turn's own requests do not cover may take a request whose turn is unknown, only if that request
    // ended after the turn's previous response was counted and Codex's own record of it ended at the same moment with
    // exactly this response's output (requests of other chats running at the same time are unknown too).
    private func findOrphan(_ orphans: [SpanInfo], _ used: Set<Int>, after: Double, at: Double, output: Int64) -> Int {
        var found = -1
        for (index, orphan) in orphans.enumerated() {
            let end = orphan.endMs
            if used.contains(index) || end <= after || end > at + Self.clockSlackMs || (found >= 0 && end <= orphans[found].endMs) {
                continue
            }
            if codexWaits.contains(where: { $0.output == output && abs($0.atMs - end) <= Self.clockSlackMs }) { found = index }
        }
        return found
    }

    private func resolveTurn(_ spanID: String) -> String? {
        var current: String? = spanID
        var hop = 0
        while hop < 64, let key = current, let info = spans[key] {
            if let turn = info.turnID {
                // Remember it on the request itself, so it no longer depends on the ancestors staying in memory.
                if var me = spans[spanID], me.stream, hop > 0 || me.parent != nil {
                    me.turnID = turn
                    me.parent = nil
                    spans[spanID] = me
                }
                return turn
            }
            current = info.parent
            hop += 1
        }
        return nil
    }

    // MARK: OTLP/JSON reading helpers

    private static func leaves(_ root: TelemetryJSON, _ resources: String, _ scopes: String, _ items: String) -> [TelemetryJSON] {
        guard let all = root[resources]?.arrayItems else { return [] }
        var found: [TelemetryJSON] = []
        for resource in all {
            guard resource.isObject, let scopeList = resource[scopes]?.arrayItems else { continue }
            for scope in scopeList {
                guard scope.isObject, let list = scope[items]?.arrayItems else { continue }
                found.append(contentsOf: list.filter(\.isObject))
            }
        }
        return found
    }

    private static func text(_ element: TelemetryJSON, _ key: String) -> String? {
        element[key]?.stringValue
    }

    /// Unix nanoseconds, given as a JSON number or a decimal string; 0 when missing or unreadable.
    private static func nanos(_ element: TelemetryJSON, _ key: String) -> Decimal {
        switch element[key] {
        case .number(let raw)?:
            return Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")) ?? 0
        case .string(let text)?:
            return decimalText(text) ?? 0
        default:
            return 0
        }
    }

    /// decimal.TryParse (NumberStyles.Number): optional sign, digits with ',' group separators, one '.'.
    private static func decimalText(_ text: String) -> Decimal? {
        var body = Substring(text.trimmingCharacters(in: .whitespaces))
        var sign = ""
        if let first = body.first, first == "-" || first == "+" {
            sign = first == "-" ? "-" : ""
            body = body.dropFirst()
        }
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, body.first != ",",
              parts[0].allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ",") }),
              parts.count == 1 || parts[1].allSatisfy({ $0.isASCII && $0.isNumber }),
              body.contains(where: \.isNumber) else { return nil }
        return Decimal(string: sign + body.replacingOccurrences(of: ",", with: ""), locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func attributeValue(_ element: TelemetryJSON, _ key: String) -> TelemetryJSON? {
        guard let attributes = element["attributes"]?.arrayItems else { return nil }
        for attribute in attributes {
            if attribute.isObject, text(attribute, "key") == key, let value = attribute["value"], value.isObject { return value }
        }
        return nil
    }

    /// First property of the OTLP AnyValue (stringValue, intValue, doubleValue, boolValue) as text.
    private static func attribute(_ element: TelemetryJSON, _ key: String) -> String? {
        guard let first = attributeValue(element, key)?.objectMembers?.first else { return nil }
        switch first.value {
        case .string(let text): return text
        case .number(let raw): return raw
        case .bool(let value): return value ? "True" : "False" // JsonElement.ToString
        default: return nil
        }
    }

    /// double.TryParse(NumberStyles.Float, InvariantCulture).
    private static func number(_ element: TelemetryJSON, _ key: String) -> Double? {
        guard let text = attribute(element, key) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.allSatisfy({ $0.isASCII && ($0.isNumber || "+-.eE".contains($0)) }) else { return nil }
        return Double(trimmed)
    }

    private static func double(_ value: Decimal) -> Double {
        NSDecimalNumber(decimal: value).doubleValue
    }

    private static func truncatedInt64(_ value: Double) -> Int64 {
        guard value.isFinite else { return 0 }
        if value >= 9.2e18 { return Int64.max }
        if value <= -9.2e18 { return Int64.min }
        return Int64(value.rounded(.towardZero))
    }

    /// DateTimeOffset.ToUnixTimeMilliseconds, read at microsecond precision so a Date's binary rounding does not drop
    /// a whole millisecond.
    static func unixMilliseconds(_ date: Date) -> Double {
        floor((date.timeIntervalSince1970 * 1_000_000).rounded() / 1000)
    }
}

/// First-in first-out list that drops from the front without moving the rest each time.
struct TelemetryQueue<Element> {
    private var storage: [Element] = []
    private var head = 0

    var count: Int { storage.count - head }
    var elements: ArraySlice<Element> { storage[head...] }

    mutating func enqueue(_ element: Element) { storage.append(element) }

    mutating func dequeue() -> Element? {
        guard head < storage.count else { return nil }
        let element = storage[head]
        head += 1
        if head > 1024 && head * 2 > storage.count {
            storage.removeFirst(head)
            head = 0
        }
        return element
    }
}
