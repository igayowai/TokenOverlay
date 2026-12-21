import Foundation

// Claude prompt-cache lifetime, as raw numbers (CacheStatus.cs CacheState/RemainingMinutes/Percent, CacheWatch.cs
// Effective/ReadBridge/BridgeOf/WindowOf on pc/tokenoverlay-main e0e3e10). The capsule and list texts are formatted
// elsewhere (CacheStatus port); this file only says how long the cache has and what a lapse would cost.

/// Prompt-cache facts of one Claude session, from its log (and the plugin's bridge report when merged).
/// Input counts every input token of the session, cache reads and writes included; Cached is the part read from cache.
public struct ClaudeCacheState: Equatable, Sendable {
    public var sessionInput: Int64
    public var sessionCached: Int64
    /// Newest main-agent request (or the plugin's later ping, after `merged(with:)`).
    public var lastRequest: Date?
    /// 60 when the last cache write was the 1-hour kind (a subscription session's main agent), 5 for the 5-minute kind.
    public var ttlMinutes: Int?
    /// Context of the last request; 0 right after a compaction.
    public var lastContext: Int64
    /// The chat was compacted after its last request: the next request writes the short summary afresh.
    public var compacted: Bool

    public init(sessionInput: Int64, sessionCached: Int64, lastRequest: Date? = nil, ttlMinutes: Int? = nil,
                lastContext: Int64 = 0, compacted: Bool = false) {
        self.sessionInput = sessionInput; self.sessionCached = sessionCached; self.lastRequest = lastRequest
        self.ttlMinutes = ttlMinutes; self.lastContext = lastContext; self.compacted = compacted
    }

    /// Minutes until the cache written by the last request lapses; negative once lapsed; nil without a request time
    /// or lifetime. An estimate: the server does not say when it drops it (CacheStatus.RemainingMinutes).
    public func remainingMinutes(now: Date) -> Double? {
        guard let lastRequest, let ttlMinutes else { return nil }
        return lastRequest.addingTimeInterval(Double(ttlMinutes) * 60).timeIntervalSince(now) / 60
    }

    /// The cache still holds (minutes left > 0).
    public func isAlive(now: Date) -> Bool { (remainingMinutes(now: now) ?? 0) > 0 }

    /// The estimated lifetime is over (minutes left ≤ 0). False when no lifetime is known.
    public func isLapsed(now: Date) -> Bool { remainingMinutes(now: now).map { $0 <= 0 } ?? false }

    /// What the next message would write to the cache again once it lapsed: the last context; nil while alive, after
    /// a compaction (the summary size is not known) or without a context.
    public func contextToRebuild(now: Date) -> Int64? {
        isLapsed(now: now) && !compacted && lastContext > 0 ? lastContext : nil
    }

    /// Share of the session's input read from the cache (0...1); nil without input (CacheStatus.Percent's operands).
    public var sessionReadShare: Double? {
        sessionInput > 0 && sessionCached >= 0 ? Double(sessionCached) / Double(sessionInput) : nil
    }

    /// The log's facts with what only the plugin knows: a ping that kept the cache leaves no line in the log, so the
    /// bridge's later `lastAt` replaces the last request. Whether the session was compacted is the log's alone
    /// (CacheWatch.Effective).
    public func merged(with bridge: ClaudeCacheBridge?) -> ClaudeCacheState {
        guard let bridge, let kept = bridge.lastAt else { return self }
        var copy = self
        if lastRequest == nil || kept > lastRequest! { copy.lastRequest = kept }
        return copy
    }
}

/// What the tokenoverlay-cache plugin last wrote for a session (CacheWatch.Bridge), read from
/// `<bridge folder>/<sessionId>.json`. Times in the plugin's milliseconds since the epoch.
public struct ClaudeCacheBridge: Equatable, Sendable {
    public struct Attempt: Equatable, Sendable {
        public var at: Date
        /// auto (55 minutes idle), asked (압축), retry (asked by this overlay), turnend.
        public var by: String
        public var done: Date?
        public var via: String?
        public var ok: Bool
        public var reason: String?
    }

    public var aliveAt: Date
    public var lastAt: Date?
    public var handled: String
    public var pingAt: Date?
    public var pingOK: Bool
    public var pingReason: String?
    public var pingRead: Int64
    public var pingWrite: Int64
    public var compactedAt: Date?
    /// The compaction window the session measures against (feeds the context ring while fresh).
    public var window: Int64 = 0
    public var code: Int = 0
    public var pingAuto: Bool = false
    public var busy: Bool = false
    public var compactHandled: String = ""
    public var compactAt: Date?
    public var compactOK: Bool = false
    public var attempt: Attempt?
    public var context: Int64 = 0
    public var compacted: Bool = false
    public var threshold: Int64 = 0
    public var pid: Int64 = 0

    /// The plugin writes every 30 seconds while its session's process runs.
    public static let freshFor: TimeInterval = 120

    /// `~/Library/Application Support/TokenOverlay/cache-bridge` (Windows: %APPDATA%\TokenOverlay\cache-bridge).
    public static var defaultFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TokenOverlay/cache-bridge", isDirectory: true)
    }

    /// Still written by a running session, so what it says about that session's process holds.
    public func isFresh(now: Date) -> Bool { now.timeIntervalSince(aliveAt) < Self.freshFor }

    /// Reads one report; nil when missing or unreadable (CacheWatch.ReadBridge).
    public static func read(path: String) -> ClaudeCacheBridge? {
        guard FileManager.default.fileExists(atPath: path),
              let data = FileManager.default.contents(atPath: path),
              let r = (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) as? [String: Any]
        else { return nil }
        func at(_ e: [String: Any], _ key: String) -> Date? {
            guard let ms = ClaudeLogJSON.number(e, key), ms > 0 else { return nil }
            return Date(timeIntervalSince1970: Double(ms) / 1000)
        }
        func count(_ e: [String: Any], _ key: String) -> Int64 { ClaudeLogJSON.number(e, key) ?? 0 }
        let ping = r["ping"] as? [String: Any]
        let compact = r["compact"] as? [String: Any]
        var bridge = ClaudeCacheBridge(
            aliveAt: at(r, "aliveAt") ?? .distantPast, lastAt: at(r, "lastAt"),
            handled: ClaudeLogJSON.text(r, "handled") ?? "",
            pingAt: ping.flatMap { at($0, "at") }, pingOK: ClaudeLogJSON.isTrue(ping?["ok"]),
            pingReason: ping.flatMap { ClaudeLogJSON.text($0, "reason") },
            pingRead: ping.map { count($0, "read") } ?? 0, pingWrite: ping.map { count($0, "write") } ?? 0,
            compactedAt: at(r, "compactedAt"))
        bridge.window = count(r, "window")
        bridge.code = Int(truncatingIfNeeded: count(r, "code"))
        bridge.pingAuto = ClaudeLogJSON.isTrue(ping?["auto"])
        bridge.busy = ClaudeLogJSON.isTrue(r["busy"])
        bridge.compactHandled = ClaudeLogJSON.text(r, "compactHandled") ?? ""
        bridge.compactAt = compact.flatMap { at($0, "at") }
        bridge.compactOK = ClaudeLogJSON.isTrue(compact?["ok"])
        if let a = r["attempt"] as? [String: Any], let tried = at(a, "at") {
            bridge.attempt = Attempt(at: tried, by: ClaudeLogJSON.text(a, "by") ?? "", done: at(a, "done"),
                                     via: ClaudeLogJSON.text(a, "via"), ok: ClaudeLogJSON.isTrue(a["ok"]),
                                     reason: ClaudeLogJSON.text(a, "reason"))
        }
        bridge.context = count(r, "context")
        bridge.compacted = ClaudeLogJSON.isTrue(r["compacted"])
        bridge.threshold = count(r, "threshold")
        bridge.pid = count(r, "pid")
        return bridge
    }

    /// The report for a session; nil for an id that is not a session id (never used as a path) or without a report.
    public static func of(sessionID: String, folder: URL = defaultFolder) -> ClaudeCacheBridge? {
        guard ClaudeSessions.isSessionID(sessionID) else { return nil }
        return read(path: folder.appendingPathComponent(sessionID + ".json").path)
    }

    /// The compaction window a running session measures against, as its plugin last wrote it; nil without a fresh one.
    public static func window(sessionID: String, now: Date, folder: URL = defaultFolder) -> Int64? {
        guard let bridge = of(sessionID: sessionID, folder: folder), bridge.window > 0, bridge.isFresh(now: now) else { return nil }
        return bridge.window
    }
}
