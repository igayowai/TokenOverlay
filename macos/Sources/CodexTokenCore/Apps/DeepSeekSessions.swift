import Foundation

// DeepSeek Harness (DSH) desktop's own numbers (DeepSeekSessions.cs): the chat in front and its turns, read-only from
// DSH's files under ~/.dsh (DSH resolves `$DSH_HOME` or `~/.dsh` on macOS too, checked in its app.asar 2026-12-05).
// The chat: the window title less " — DeepSeek Harness" is the title in the session's projection cache
// (storages/session_projcache/sessions/<id>.json, record.rows.title.val); its log is sessions/<workspace>/<id>/
// session.v4.jsonl.zstd, zstd frames appended one after another, each ending on a line break, one event per line.
// Only numbers and model names come out of it, never a message's text. The events become OpenCode rows.

public enum DeepSeekEvents {
    /// One log line as an OpenCode row, or none. `stepStart` carries the open step's start across lines; `window`
    /// takes a request/context line's context window.
    public static func row(_ line: String, seq: Int64, stepStart: inout Int64?, window: inout Int64) -> OpenCodeRow? {
        // Cheap filter before parsing: the type comes first on each line.
        let head = AppText.head(line, 48)
        guard head.contains("\"turn/") || head.contains("\"step/start\"") || head.contains("\"assistant/message\"")
                || head.contains("\"request/context\"") else { return nil }
        guard let e = AppJSON.object(line) as? [String: Any], let time = AppJSON.int64(e["time"]) else { return nil }
        let data = e["data"] as? [String: Any]
        switch e["type"] as? String {
        case "turn/start":
            stepStart = nil
            return OpenCodeRow(seq: seq, type: "user", at: time)
        case "step/start":
            stepStart = time
            return nil
        case "request/context":
            if let size = AppJSON.int64(data?["contextWindow"]), size > 0 { window = size }
            return nil
        case "turn/end":
            stepStart = nil
            let kind = (data?["reason"] as? [String: Any])?["kind"] as? String
            // DSH ends a turn completed, aborted (stopped by the user), or legacy; anything naming a failure is 오류.
            let outcome = kind == "aborted" ? "interrupted"
                : kind.map { $0.range(of: "fail", options: .caseInsensitive) != nil || $0.range(of: "error", options: .caseInsensitive) != nil } == true
                    ? "failed" : "succeeded"
            return OpenCodeRow(seq: seq, type: "idle", at: time, outcome: outcome)
        case "assistant/message":
            guard let data else { return nil }
            var input: Int64 = 0, output: Int64 = 0, read: Int64 = 0, write: Int64 = 0
            if let usage = data["usage"] as? [String: Any] {
                input = positive(usage["inputTokens"]); output = positive(usage["outputTokens"])
                read = positive(usage["cacheReadTokens"]); write = positive(usage["cacheWriteTokens"])
            }
            let source = (data["message"] as? [String: Any])?["source"] as? [String: Any]
            let provider = source?["provider"] as? String, model = source?["model"] as? String
            let first = firstPiece(data)
            // A message with no step before it starts at its first piece, else at itself.
            let started = stepStart.flatMap { $0 <= time ? $0 : nil } ?? first ?? time
            stepStart = nil
            return OpenCodeRow(seq: seq, type: "assistant", at: time, created: started,
                               firstToken: first.flatMap { $0 <= time ? $0 : nil }, completed: time,
                               input: input, output: output, reasoning: 0, cacheRead: read, cacheWrite: write,
                               provider: provider, model: model, outcome: nil, streamed: time)
        default:
            return nil
        }
    }

    private static func positive(_ value: Any?) -> Int64 {
        guard let n = AppJSON.int64(value), n > 0 else { return 0 }
        return n
    }

    /// A message's first token, as DSH times it (its isTokenDelta): the first piece carrying text, reasoning or a tool
    /// call's name or arguments. Folded runs (reasoning-, text-, tool-call-chunks) count from their "time0"; a single
    /// delta chunk from its "time". Block starts and ends, usage and finish carry no token.
    public static func firstPiece(_ data: [String: Any]) -> Int64? {
        guard let stream = data["stream"] as? [Any] else { return nil }
        var first: Int64?
        for case let piece as [String: Any] in stream {
            guard let kind = piece["type"] else { continue }
            var at: Int64?
            switch kind as? String {
            case "reasoning-chunks", "text-chunks", "tool-call-chunks":
                at = AppJSON.int64(piece["time0"])
            case "chunk":
                if let chunk = piece["chunk"] as? [String: Any], isToken(chunk) { at = AppJSON.int64(piece["time"]) }
            default:
                break
            }
            if let a = at, first == nil || a < first! { first = a }
        }
        return first
    }

    private static func isToken(_ chunk: [String: Any]) -> Bool {
        func filled(_ name: String) -> Bool { (chunk[name] as? String).map { !$0.isEmpty } ?? false }
        switch chunk["type"] as? String {
        case "text-delta", "reasoning-delta": return filled("text")
        case "tool-call-delta": return filled("argumentsDelta") || chunk["name"] != nil
        default: return false
        }
    }

    /// The end of each complete zstd frame (RFC 8878 headers only); a frame still being written is left for later.
    public static func frameEnds(_ bytes: [UInt8]) -> [Int] { Zstd.frameEnds(bytes) }

    /// The session's lines, frame after frame. A frame still being written ends the read; the lines before it count.
    static func lines(_ compressed: [UInt8]) -> [String] {
        splitLines(Zstd.decompress(compressed))
    }

    static func splitLines(_ content: [UInt8]) -> [String] {
        var lines: [String] = []
        var start = 0
        for (i, byte) in content.enumerated() where byte == 10 {
            var end = i
            if end > start && content[end - 1] == 13 { end -= 1 }
            lines.append(String(decoding: content[start..<end], as: UTF8.self))
            start = i + 1
        }
        if start < content.count { lines.append(String(decoding: content[start...], as: UTF8.self)) }
        return lines
    }
}

/// Where DSH's automatic compaction starts (dsh-compaction-basic): floor(min(W × thresholdRatio, W − O − headroom)),
/// W the route's context window, O its output cap per request; "auto: false" leaves the whole window. The settings are
/// the desktop profile's own (~/.dsh/profiles/desktop/cordis.patch.yml, the "compaction-basic" entry).
public enum DeepSeekCompaction {
    public struct Setting: Equatable, Sendable {
        public var auto: Bool
        public var ratio: Double
        public var headroom: Int64
        public init(auto: Bool, ratio: Double, headroom: Int64) { self.auto = auto; self.ratio = ratio; self.headroom = headroom }
    }

    public static let `default` = Setting(auto: true, ratio: 0.8, headroom: 65_536)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: (path: String, written: Date, value: Setting)?

    public static var defaultHome: String {
        defaultHome(environment: ProcessInfo.processInfo.environment)
    }

    static func defaultHome(environment: [String: String]) -> String {
        let configured = environment["DSH_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return configured.flatMap { $0.isEmpty ? nil : $0 } ?? AppPaths.join(AppPaths.home, ".dsh")
    }

    public static var defaultProfile: String {
        defaultProfile(environment: ProcessInfo.processInfo.environment)
    }

    static func defaultProfile(environment: [String: String]) -> String {
        AppPaths.join(defaultHome(environment: environment), "profiles", "desktop", "cordis.patch.yml")
    }

    public static func current(_ path: String) -> Setting {
        guard let stamp = AppFileStamp.of(path) else { return `default` }
        lock.lock(); defer { lock.unlock() }
        if let c = cached, c.path == path, c.written == stamp.modified { return c.value }
        guard let data = FileManager.default.contents(atPath: path) else { return cached?.value ?? `default` }
        let value = parse(String(decoding: data, as: UTF8.self))
        cached = (path, stamp.modified, value)
        return value
    }

    /// The patch file is a YAML list of entries ("- id: …"); only the compaction entry's three plain values are read.
    public static func parse(_ yaml: String) -> Setting {
        var setting = `default`
        var inside = false
        for raw in yaml.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(raw)
            while line.hasSuffix("\r") { line.removeLast() }
            if let hash = line.firstIndex(of: "#") { line = String(line[..<hash]) }
            if line.hasPrefix("- ") {
                let first = line.dropFirst(2).trimmingCharacters(in: .whitespacesAndNewlines)
                inside = first.hasPrefix("id:") && trimQuotes(first.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)) == "compaction-basic"
            }
            guard inside else { continue }
            let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let ratio = value(text, "thresholdRatio"), let r = Double(ratio), r > 0, r < 1 {
                setting.ratio = r
            } else if let headroom = value(text, "headroomTokens"), let h = Int64(headroom.replacingOccurrences(of: "_", with: "")), h >= 0 {
                setting.headroom = h
            } else if let auto = value(text, "auto") {
                setting.auto = auto.lowercased() != "false"
            }
        }
        return setting
    }

    private static func value(_ line: String, _ key: String) -> String? {
        guard line.hasPrefix(key + ":") else { return nil }
        return trimQuotes(line.dropFirst(key.count + 1).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func trimQuotes(_ text: String) -> String { text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }

    /// A request's output cap on the route (O): DSH's DeepSeek adapter default 256,000; opencode-go's
    /// deepseek-v4.1-flash 384,000 in its catalog.
    public static func outputCap(provider: String?, model: String?) -> Int64 {
        provider == "opencode-go" && model == "deepseek-v4.1-flash" ? 384_000 : 256_000
    }

    public static func point(_ window: Int64, _ setting: Setting, outputCap: Int64) -> Int64 {
        if window <= 0 || !setting.auto { return window }
        let byRatio = Int64((Double(window) * setting.ratio).rounded(.down))
        let room = window - outputCap - setting.headroom
        return room > 0 ? min(byRatio, room) : byRatio
    }
}

/// The DSH desktop capsule's reader. Call `read(windowTitle:)` on every foreground poll of a DSH window; it reads only
/// the whole frames appended since the last read.
public final class DeepSeekSessionReader {
    public static let titleSuffix = " — DeepSeek Harness"

    private let home: String
    private let profile: String
    private var titles: [String: (written: Date, title: String?)] = [:]
    private var logPath: String?
    private var consumed: Int = 0
    private var lineCount: Int64 = 0
    private var rows: [OpenCodeRow] = []
    private var stepStart: Int64?
    private var window: Int64 = 0
    private var cached: AppRead?
    private var compaction: DeepSeekCompaction.Setting?
    public private(set) var visibleTitle: String?

    public init(home: String? = nil, profile: String? = nil) {
        self.home = home ?? DeepSeekCompaction.defaultHome
        self.profile = profile ?? DeepSeekCompaction.defaultProfile
    }

    init(environment: [String: String], profile: String? = nil) {
        self.home = DeepSeekCompaction.defaultHome(environment: environment)
        self.profile = profile ?? DeepSeekCompaction.defaultProfile(environment: environment)
    }

    public static func sessionTitle(_ windowTitle: String?) -> String? {
        guard let windowTitle, windowTitle.utf16.count > titleSuffix.utf16.count, windowTitle.hasSuffix(titleSuffix) else { return nil }
        return String(decoding: Array(windowTitle.utf16.dropLast(titleSuffix.utf16.count)), as: UTF16.self)
    }

    /// The capsule for the window in front; `windowTitle` nil (no title readable): the session whose log was written
    /// last (Mac only).
    public func read(windowTitle: String?) -> AppRead {
        guard let windowTitle else {
            guard let (id, log) = newestLog() else { visibleTitle = nil; return .failed("DSH 세션 기록 파일 없음") }
            let title = sessionTitles().first { $0.id == id }?.title
            visibleTitle = title
            return read(id: id, log: log, title: title ?? "")
        }
        let title = Self.sessionTitle(windowTitle)
        visibleTitle = title
        guard let title else { return .failed("현재 화면 채팅 확인 대기") }
        return read(title: title)
    }

    public func read(title: String) -> AppRead {
        let ids = sessionTitles().filter { $0.title == title }.map(\.id)
        guard ids.count == 1 else {
            return .failed(ids.isEmpty ? "현재 화면 제목과 일치하는 DSH 세션 없음" : "같은 제목의 DSH 세션이 여럿임")
        }
        guard let log = logOf(ids[0]) else { return .failed("DSH 세션 기록 파일 없음") }
        return read(id: ids[0], log: log, title: title)
    }

    private func read(id: String, log: String, title: String) -> AppRead {
        guard let handle = FileHandle(forReadingAtPath: log) else { return .failed("DSH 기록 읽기 대기") }
        defer { try? handle.close() }
        guard let length = try? handle.seekToEnd() else { return .failed("DSH 기록 읽기 대기") }
        // Another chat, or a log that got shorter (rewritten): read it again from its start.
        if logPath != log || Int(length) < consumed {
            logPath = log; consumed = 0; lineCount = 0; rows = []; stepStart = nil; window = 0; cached = nil
        }
        let setting = DeepSeekCompaction.current(profile)
        if Int(length) == consumed, let cached, compaction == setting { return cached }
        compaction = setting
        if Int(length) > consumed {
            do {
                try handle.seek(toOffset: UInt64(consumed))
                let fresh = [UInt8](try handle.read(upToCount: Int(length) - consumed) ?? Data())
                var start = 0
                var decoded = 0
                for end in DeepSeekEvents.frameEnds(fresh) {
                    let slice = Array(fresh[start..<end])
                    guard let frame = Zstd.decodeFrame(slice, at: 0), frame.end == slice.count else { break }
                    for line in DeepSeekEvents.splitLines(frame.content) {
                        lineCount += 1
                        if let row = DeepSeekEvents.row(line, seq: lineCount, stepStart: &stepStart, window: &window) { rows.append(row) }
                    }
                    start = end
                    decoded = end
                }
                consumed += decoded
            } catch {
                return .failed("DSH 기록 읽기 대기")
            }
        }

        let read = OpenCodeTurns.read(rows)
        let model = read.model == "deepseek-flash" ? "deepseek-v4.1-flash" : read.model
        let point = DeepSeekCompaction.point(window, compaction ?? DeepSeekCompaction.default,
                                             outputCap: DeepSeekCompaction.outputCap(provider: read.provider, model: read.model))
        // The ring and its note count to where automatic compaction starts, as Claude's and OpenCode's do.
        let capsule = AppRead.capsule(app: .deepSeekHarness, id: id, title: title, read: read,
                                      fill: point > 0 && read.context > 0 ? Double(read.context) / Double(point) : nil,
                                      ringNote: point > 0 ? AppText.ringNote(model: model, limit: point) : nil)
        let result = AppRead(id: id, capsule: capsule, error: nil, contextUsed: read.context, contextWindow: window)
        cached = result
        return result
    }

    /// Every projection-cache file's session id and title; a file is parsed again only when it changed.
    private func sessionTitles() -> [(id: String, title: String?)] {
        let folder = AppPaths.join(home, "storages", "session_projcache", "sessions")
        var found: [(id: String, title: String?)] = []
        for name in AppPaths.children(folder) where name.hasSuffix(".json") {
            let path = AppPaths.join(folder, name)
            guard let stamp = AppFileStamp.of(path) else { continue }
            if titles[path]?.written != stamp.modified {
                guard let data = FileManager.default.contents(atPath: path) else { continue }
                titles[path] = (stamp.modified, Self.titleIn(data))
            }
            found.append((String(name.dropLast(5)), titles[path]?.title ?? nil))
        }
        return found
    }

    static func titleIn(_ json: Data) -> String? {
        let root = AppJSON.object(json) as? [String: Any]
        let record = root?["record"] as? [String: Any]
        let rows = record?["rows"] as? [String: Any]
        return (rows?["title"] as? [String: Any])?["val"] as? String
    }

    /// sessions/<workspace>/<id>/session.v4.jsonl.zstd, in whichever workspace folder holds it.
    private func logOf(_ id: String) -> String? {
        let sessions = AppPaths.join(home, "sessions")
        for workspace in AppPaths.children(sessions) {
            let path = AppPaths.join(sessions, workspace, id, "session.v4.jsonl.zstd")
            if AppPaths.isFile(path) { return path }
        }
        return nil
    }

    private func newestLog() -> (String, String)? {
        let sessions = AppPaths.join(home, "sessions")
        var best: (id: String, path: String, at: Date)?
        for workspace in AppPaths.children(sessions) {
            for id in AppPaths.children(AppPaths.join(sessions, workspace)) {
                let path = AppPaths.join(sessions, workspace, id, "session.v4.jsonl.zstd")
                if let stamp = AppFileStamp.of(path), best == nil || stamp.modified > best!.at { best = (id, path, stamp.modified) }
            }
        }
        return best.map { ($0.id, $0.path) }
    }
}
