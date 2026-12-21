import Foundation

/// One finished DeepSeek Harness worker task (DeepSeekRate.cs DeepSeekTurn), counted the way the Claude capsule counts
/// a turn: TPS = output ÷ the whole turn; 모델 = output ÷ its requests' times added up (step start → committed message,
/// the first-piece wait in); 생성 = output ÷ their generating time only (first token → committed message).
public struct DeepSeekTurn: Equatable, Sendable {
    public var output: Int64
    public var seconds: Double
    public var requestSeconds: Double
    public var modelSeconds: Double
    public var requests: Int
    public var model: String?
    public var at: Date
    /// Input the API read from its cache, and input that missed it (DSH's inputTokens is the part not read from it).
    public var cacheRead: Int64 = 0
    public var cacheMiss: Int64 = 0
    /// The provider routes the task's requests went through, as DSH names them, the most used first.
    public var providers: [String] = []
    /// When the task began (its turn/start), for matching it to the Claude session that started the worker.
    public var started: Date = .distantPast

    public init(output: Int64, seconds: Double, requestSeconds: Double, modelSeconds: Double, requests: Int, model: String?, at: Date) {
        self.output = output; self.seconds = seconds; self.requestSeconds = requestSeconds; self.modelSeconds = modelSeconds
        self.requests = requests; self.model = model; self.at = at
    }

    public var tokensPerSecond: Double { Double(output) / seconds }
    public var requestTokensPerSecond: Double { Double(output) / requestSeconds }
    public var modelTokensPerSecond: Double { Double(output) / modelSeconds }

    /// "DeepSeek V4.1 Flash 141.07 TPS": the name is drawn at the left, the rate under Claude's.
    public var line: String {
        "DeepSeek " + (DeepSeekRateSource.shortModel(model).map { $0 + " " } ?? "") + AppText.fixed(tokensPerSecond, 2) + " TPS"
    }
    public var ttftLine: String { "모델 " + AppText.fixed(requestTokensPerSecond, 2) + " TPS" }
    public var pureLine: String { "생성 " + AppText.fixed(modelTokensPerSecond, 2) + " TPS" }

    /// "캐시히트 96.7%": never 100.0% while some input missed the cache; none without cache numbers.
    public var cacheLine: String? {
        guard cacheRead + cacheMiss > 0 else { return nil }
        let share = (100.0 * Double(cacheRead) / Double(cacheRead + cacheMiss) * 10).rounded(.toNearestOrAwayFromZero) / 10
        return "캐시히트 " + AppText.fixed(min(cacheMiss > 0 ? 99.9 : 100, share), 1) + "%"
    }

    public var providerLines: String? { providers.isEmpty ? nil : providers.joined(separator: "\n") }

    /// The capsule's worker section as rows (TurnPresentation.ChooseLines + AutoCapsule.WorkerRows): first the name row
    /// ("DeepSeek V4.1 Flash" · "141.07 TPS"), then one row per provider at the left beside 모델, 생성 and the cache
    /// line at the right, as many rows as the longer list. `cache`/`provider`: the settings "딥식 캐시히트 줄 표시" and
    /// "딥식 제공처 표시".
    public func workerLines(cache: Bool = true, provider: Bool = true) -> [WorkerLine] {
        WorkerRows.lines(header: line, right: [ttftLine, pureLine, cache ? cacheLine : nil],
                         left: provider ? providerLines : nil)
    }
}

/// The worker section's rows, shared by the DeepSeek worker and Paseo's sub-agent block.
public enum WorkerRows {
    /// "모델 71.50 TPS" → ("모델", "71.50", "TPS"); split from the end, so a label of several words keeps "TPS" last.
    public static func splitSubLine(_ line: String) -> (label: String, value: String, unit: String) {
        let parts = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        switch parts.count {
        case 1: return (parts[0], "", "")
        case 2: return (parts[0], parts[1], "")
        default: return (parts.dropLast(2).joined(separator: " "), parts[parts.count - 2], parts[parts.count - 1])
        }
    }

    /// A provider at the left ("" when none) beside a rate or cache line at the right ("" when none).
    public static func rows(right: [String?], left: String?) -> [(left: String, right: String)] {
        let r = right.compactMap { $0 }.filter { !$0.isEmpty }
        let l = (left?.isEmpty ?? true) ? [] : left!.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return (0..<max(l.count, r.count)).map { ($0 < l.count ? l[$0] : "", $0 < r.count ? r[$0] : "") }
    }

    static func lines(header: String, right: [String?], left: String?) -> [WorkerLine] {
        let split = splitSubLine(header)
        let rate = [split.value, split.unit].filter { !$0.isEmpty }.joined(separator: " ")
        return [WorkerLine(label: split.label, rate: rate)] + rows(right: right, left: left).map { WorkerLine(label: $0.left, rate: $0.right) }
    }
}

/// The latest finished task of the DSH worker started from the Claude session on screen, for its worker rows.
/// DSH does not record who called it, so a task belongs to a session whose log started the worker just before it
/// began. Read-only; only numbers are kept.
public final class DeepSeekRateSource {
    /// A task that ended longer ago than this is no longer shown.
    public static let showFor: TimeInterval = 10 * 60
    static let scanEvery: TimeInterval = 2
    /// A task starts this long at most after the tool call that launched the worker.
    public static let startWithin: TimeInterval = 60
    private static let sessionFile = "session.v4.jsonl.zstd"

    private let roots: [String]
    private var files: [String: (size: Int64, written: Date, last: DeepSeekTurn?)] = [:]
    private var scannedAt = Date.distantPast
    private var agentLogs: [String: (size: Int64, written: Date, calls: [Date])] = [:]
    private var agentCalls: (log: String, at: Date, calls: [Date])?

    public init(roots: [String]) { self.roots = roots }

    /// The worker's session folders on this Mac. Windows reads `~/Documents/Claude/dsh-worker/home/sessions`; on this
    /// Mac the worker lives in `~/Projects/claude-config/dsh-worker`, and since 2026-11-16 it runs from `home-ocgo`
    /// (OpenCode Go keys) or `home-claude` as well as the old `home`, so all three homes are read.
    public static func forThisMac(home: String = NSHomeDirectory()) -> DeepSeekRateSource {
        var roots: [String] = []
        for worker in [AppPaths.join(home, "Projects", "claude-config", "dsh-worker"), AppPaths.join(home, "Documents", "Claude", "dsh-worker")] {
            for name in ["home", "home-ocgo", "home-claude"] { roots.append(AppPaths.join(worker, name, "sessions")) }
        }
        return DeepSeekRateSource(roots: roots)
    }

    /// The newest recent task that began within a minute after one of the session's worker calls; none without
    /// calls. Call it on each Claude capsule poll with the shown session's worker-call times (its own log's plus
    /// `subagentCalls`); the folders are scanned at most every 2 s.
    public func latest(now: Date, calls: [Date]) -> DeepSeekTurn? {
        guard !calls.isEmpty else { return nil }
        if Date().timeIntervalSince(scannedAt) >= Self.scanEvery { scan(now) }
        var best: DeepSeekTurn?
        for (_, _, last) in files.values {
            guard let last, now.timeIntervalSince(last.at) <= Self.showFor, best == nil || last.at > best!.at,
                  calls.contains(where: { last.started >= $0 && last.started.timeIntervalSince($0) <= Self.startWithin }) else { continue }
            best = last
        }
        return best
    }

    /// Sub-agents a session started log their tool calls beside it (<session>/subagents/agent-*.jsonl); a worker one
    /// of them launched counts for that session too. Each log is read again only when it changed.
    public func subagentCalls(mainLog: String, now: Date) -> [Date] {
        if let known = agentCalls, known.log == mainLog, Date().timeIntervalSince(known.at) < Self.scanEvery { return known.calls }
        var calls: [Date] = []
        let folder = AppPaths.join((mainLog as NSString).deletingPathExtension, "subagents")
        for name in AppPaths.children(folder) where name.hasPrefix("agent-") && name.hasSuffix(".jsonl") {
            let path = AppPaths.join(folder, name)
            guard let stamp = AppFileStamp.of(path),
                  stamp.modified >= now.addingTimeInterval(-Self.showFor - Self.startWithin) else { continue }
            if let log = agentLogs[path], log.size == stamp.size, log.written == stamp.modified {
                calls += log.calls
                continue
            }
            guard let data = FileManager.default.contents(atPath: path) else { continue }
            let found = Self.callsIn(data)
            agentLogs[path] = (stamp.size, stamp.modified, found)
            calls += found
        }
        agentCalls = (mainLog, Date(), calls)
        return calls
    }

    /// Times of the tool calls in a Claude log that launch the worker.
    public static func callsIn(_ log: Data) -> [Date] {
        var calls: [Date] = []
        for line in String(decoding: log, as: UTF8.self).split(whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            guard line.range(of: "dsh-worker", options: .caseInsensitive) != nil,
                  let e = AppJSON.object(String(line)) as? [String: Any], e["type"] as? String == "assistant",
                  let stamp = e["timestamp"] as? String, let at = parseDate(stamp),
                  let message = e["message"] as? [String: Any], let blocks = message["content"] as? [Any] else { continue }
            for case let block as [String: Any] in blocks {
                if block["type"] as? String == "tool_use", let input = block["input"] as? [String: Any],
                   let command = input["command"] as? String, startsWorker(command) {
                    calls.append(at)
                }
            }
        }
        return calls
    }

    /// A tool call that launches the worker: its command names the worker's folder and one of its entry points.
    /// Windows' entry points (run-worker.ps1, dsh.cmd, bin.js) plus the Mac's `node_modules/.bin/dsh`.
    public static func startsWorker(_ command: String) -> Bool {
        func has(_ text: String) -> Bool { command.range(of: text, options: .caseInsensitive) != nil }
        return has("dsh-worker") && (has("run-worker") || has("dsh.cmd") || has("bin.js") || has(".bin/dsh"))
    }

    /// The session keeps only the request ID. "deepseek-flash" is DSH's catalog's DeepSeek-V4.1-Flash; other ids read
    /// as they are: "deepseek-v4-pro" → "V4 Pro".
    public static func shortModel(_ model: String?) -> String? {
        guard let model, !model.allSatisfy(\.isWhitespace) else { return nil }
        if model.lowercased() == "deepseek-flash" { return "V4.1 Flash" }
        let name = model.lowercased().hasPrefix("deepseek-") ? String(model.dropFirst("deepseek-".count)) : model
        return name.split(separator: "-", omittingEmptySubsequences: true).map { part -> String in
            let chars = Array(part)
            if chars.count > 1, chars[0] == "v" || chars[0] == "V", AppText.isDigit(chars[1]) { return part.uppercased() }
            return AppText.upperFirst(String(part))
        }.joined(separator: " ")
    }

    private func scan(_ now: Date) {
        scannedAt = Date()
        // Only sessions written to while a task could still be shown; a file is read again only when it changed.
        let since = now.addingTimeInterval(-Self.showFor)
        for root in roots where AppPaths.isDirectory(root) {
            for path in Self.sessionFiles(root) {
                guard let stamp = AppFileStamp.of(path), stamp.modified >= since else { continue }
                if let known = files[path], known.size == stamp.size, known.written == stamp.modified { continue }
                guard let data = FileManager.default.contents(atPath: path) else { continue }
                files[path] = (stamp.size, stamp.modified, Self.lastTurn([UInt8](data)))
            }
        }
    }

    /// session.v4.jsonl.zstd files at most two folders below the root (Windows: MaxRecursionDepth 2).
    private static func sessionFiles(_ root: String) -> [String] {
        var found: [String] = []
        func walk(_ folder: String, _ depth: Int) {
            for name in AppPaths.children(folder) {
                let path = AppPaths.join(folder, name)
                if name == sessionFile, AppPaths.isFile(path) { found.append(path) }
                else if depth < 2, AppPaths.isDirectory(path) { walk(path, depth + 1) }
            }
        }
        walk(root, 0)
        return found
    }

    public static func lastTurn(_ compressed: [UInt8]) -> DeepSeekTurn? {
        var last: DeepSeekTurn?
        var turnStart: Int64?, stepStart: Int64?
        var output: Int64 = 0, modelMs: Int64 = 0, requestMs: Int64 = 0, cacheRead: Int64 = 0, cacheMiss: Int64 = 0
        var requests = 0
        var model: String?
        var providers: [(name: String, count: Int)] = []
        for line in DeepSeekEvents.lines(compressed) {
            // Cheap filter before parsing: the type comes first on each line.
            let head = AppText.head(line, 40)
            guard head.contains("\"turn/") || head.contains("\"step/start\"") || head.contains("\"assistant/message\""),
                  let e = AppJSON.object(line) as? [String: Any], let time = AppJSON.int64(e["time"]) else { continue }
            switch e["type"] as? String {
            case "turn/start":
                turnStart = time; stepStart = nil; output = 0; modelMs = 0; requestMs = 0; requests = 0; model = nil
                cacheRead = 0; cacheMiss = 0; providers = []
            case "step/start":
                stepStart = time
            case "assistant/message":
                guard turnStart != nil, let data = e["data"] as? [String: Any] else { continue }
                if let usage = data["usage"] as? [String: Any] {
                    if let tokens = AppJSON.int64(usage["outputTokens"]) { output += tokens }
                    if let r = AppJSON.int64(usage["cacheReadTokens"]) { cacheRead += r }
                    if let i = AppJSON.int64(usage["inputTokens"]) { cacheMiss += i }
                }
                // From the first streamed piece; a message without stream times counts from its step's start.
                if let started = DeepSeekEvents.firstPiece(data) ?? stepStart, time >= started {
                    modelMs += time - started
                    requestMs += time - (stepStart.flatMap { $0 <= started ? $0 : nil } ?? started)
                    requests += 1
                }
                stepStart = nil
                if let source = (data["message"] as? [String: Any])?["source"] as? [String: Any] {
                    if let m = source["model"] as? String { model = m }
                    if let p = source["provider"] as? String, !p.isEmpty {
                        if let index = providers.firstIndex(where: { $0.name == p }) { providers[index].count += 1 }
                        else { providers.append((p, 1)) }
                    }
                }
            case "turn/end":
                guard let began = turnStart else { continue }
                // Too short to time gives no rate rather than a wild one; the earlier task stays on screen.
                if output > 0 && modelMs >= 200 && time - began >= 200 {
                    var turn = DeepSeekTurn(output: output, seconds: Double(time - began) / 1000, requestSeconds: Double(requestMs) / 1000,
                                            modelSeconds: Double(modelMs) / 1000, requests: requests, model: model,
                                            at: Date(timeIntervalSince1970: Double(time) / 1000))
                    turn.started = Date(timeIntervalSince1970: Double(began) / 1000)
                    turn.cacheRead = cacheRead
                    turn.cacheMiss = cacheMiss
                    // Most used first; a stable sort keeps first-seen order among equals, as LINQ's OrderByDescending.
                    turn.providers = providers.enumerated().sorted { a, b in
                        a.element.count != b.element.count ? a.element.count > b.element.count : a.offset < b.offset
                    }.map(\.element.name)
                    last = turn
                }
                turnStart = nil
            default:
                break
            }
        }
        return last
    }

    static func parseDate(_ text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }
}
