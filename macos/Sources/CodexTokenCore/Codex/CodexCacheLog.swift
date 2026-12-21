import Foundation

/// The prompt-cache numbers of the Codex chat on screen, raw (CacheState with HitOnly in the Windows overlay).
/// Codex keeps a signed-in user's cache with no expiry, so there is no lifetime, countdown or bar: only the last
/// request's own hit share and the session's cache-read share. The text ("캐시히트 99.1%", "세션 캐시 읽기 50%")
/// is made by the presentation layer.
public struct CodexCacheNumbers: Equatable, Sendable {
    /// Every input token of the session so far; Codex counts cached input inside input.
    public var sessionInput: Int64
    /// The part of `sessionInput` read from the cache.
    public var sessionCached: Int64
    /// When the last request that counted new input was logged.
    public var lastRequest: Date?
    /// That request's whole input (its context).
    public var lastInput: Int64
    /// The part of `lastInput` read from the cache.
    public var lastCached: Int64

    public init(sessionInput: Int64, sessionCached: Int64, lastRequest: Date?, lastInput: Int64, lastCached: Int64) {
        self.sessionInput = sessionInput; self.sessionCached = sessionCached; self.lastRequest = lastRequest
        self.lastInput = lastInput; self.lastCached = lastCached
    }

    /// sessionCached ÷ sessionInput (0…1); nil without input.
    public var sessionShare: Double? {
        sessionInput > 0 && sessionCached >= 0 ? Double(sessionCached) / Double(sessionInput) : nil
    }

    /// lastCached ÷ lastInput (0…1); nil when the last request's own use was not logged.
    public var lastShare: Double? {
        lastInput > 0 && lastCached >= 0 ? Double(lastCached) / Double(lastInput) : nil
    }
}

/// One Codex model request as its session log counted it: when, how long after the request before it, and how
/// much of its input was read from the cache. No conversation text.
public struct CodexRequest: Equatable, Sendable {
    public var at: Date
    public var session: String?
    public var model: String?
    public var gapMinutes: Double?
    public var previousInput: Int64
    public var input: Int64
    public var cached: Int64

    public init(at: Date, session: String?, model: String?, gapMinutes: Double?, previousInput: Int64,
                input: Int64, cached: Int64) {
        self.at = at; self.session = session; self.model = model; self.gapMinutes = gapMinutes
        self.previousInput = previousInput; self.input = input; self.cached = cached
    }
}

/// codex-cache.jsonl in the overlay's folder (port of CodexCacheLog.cs): every request of the Codex chats the overlay
/// read, one line each, so whether a chat resumed after hours still hits the cache can be judged from this file
/// alone. A request already written (same chat, not newer than its last line) is skipped, also after a restart.
/// Past 16 MB the file is moved to codex-cache.old.jsonl and a new one begun. Thread-safe.
public final class CodexCacheLog {
    public static let sizeLimit: Int64 = 16 * 1024 * 1024
    /// ~/Library/Application Support/TokenOverlay
    public static var defaultFolder: String {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("TokenOverlay").path
    }
    public static let shared = CodexCacheLog(folder: defaultFolder)

    public let path: String
    private let lock = NSLock()
    private var written: [String: Date]?

    public init(folder: String) {
        path = (folder as NSString).appendingPathComponent("codex-cache.jsonl")
    }

    public func append(_ requests: [CodexRequest]) {
        guard !requests.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var known = written ?? Self.load(path)
        var text = ""
        for request in requests {
            let key = request.session ?? ""
            if let last = known[key], request.at <= last { continue }
            known[key] = request.at
            text += Self.line(request) + "\n"
        }
        written = known
        guard !text.isEmpty else { return }
        let files = FileManager.default
        do {
            try files.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                      withIntermediateDirectories: true)
            if let size = (try? files.attributesOfItem(atPath: path))?[.size] as? NSNumber,
               size.int64Value >= Self.sizeLimit {
                let old = ((path as NSString).deletingPathExtension as NSString).appendingPathExtension("old.jsonl")!
                _ = try? files.removeItem(atPath: old)
                try files.moveItem(atPath: path, toPath: old)
            }
            if !files.fileExists(atPath: path) { files.createFile(atPath: path, contents: nil) }
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
        } catch {
            // The record is a side file: a failed write never stops the capsule.
        }
    }

    /// {"at":"o-format","session":..,"model":..,"gapMin":round1|null,"prevInput":..,"input":..,"cached":..,"hit":round1|null}
    static func line(_ r: CodexRequest) -> String {
        func text(_ value: String?) -> String { value.map(CodexJSON.quoted) ?? "null" }
        func round1(_ value: Double) -> String { CodexJSON.number((value * 10).rounded(.toNearestOrEven) / 10) }
        let gap = r.gapMinutes.map(round1) ?? "null"
        let hit = r.input > 0 ? round1(100.0 * Double(r.cached) / Double(r.input)) : "null"
        return "{\"at\":\(CodexJSON.quoted(CodexTime.roundTrip(r.at))),\"session\":\(text(r.session)),"
            + "\"model\":\(text(r.model)),\"gapMin\":\(gap),\"prevInput\":\(r.previousInput),"
            + "\"input\":\(r.input),\"cached\":\(r.cached),\"hit\":\(hit)}"
    }

    /// The newest request already written for each chat.
    private static func load(_ path: String) -> [String: Date] {
        var written: [String: Date] = [:]
        guard let data = FileManager.default.contents(atPath: path) else { return written }
        for raw in data.split(separator: UInt8(ascii: "\n")) {
            guard let root = try? JSONSerialization.jsonObject(with: Data(raw)) as? [String: Any],
                  let at = CodexTime.parse(root["at"] as? String) else { continue }
            let key = root["session"] as? String ?? ""
            if let last = written[key], at <= last { continue }
            written[key] = at
        }
        return written
    }
}
