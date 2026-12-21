import Darwin
import Foundation

// Port of the Windows CacheWatch (src/TokenOverlay/CacheWatch.cs, pc/tokenoverlay-main; spec docs/port-spec/cache.md
// §2.2, §2.3, §2.6, §2.7). Claude sessions left uncompacted with a large context whose cache is about to lapse: the next
// message would write all of it again at twice the price. Every session log written in the last hour gets a reader of
// its own, and each lapse is told once, until that session's next request.
// The partner plugin (tokenoverlay-cache, inside each Claude Code session) meets the overlay in the bridge folder
// (ClaudeCacheBridge.defaultFolder): it writes <session>.json and reads <session>.ping / .keep / .compact, which this
// file writes. Nothing here sends a request to Claude: the plugin does, and only where it is installed (off by default).
//
// Not thread-safe: run `check` and `turnEnds` from one serial queue. `sessions` may be read from any thread.
public final class ClaudeCacheWatch {
    public static let warnMinutes = 10.0
    /// Below this a lapse costs little more than a compacted session's fresh start, so it is not worth a notice.
    public static let largeContext: Int64 = 150_000
    /// The plugin writes every 30 seconds while its session's process runs (PartnerFresh).
    static let partnerFresh: TimeInterval = ClaudeCacheBridge.freshFor

    // Turn-end compaction (Windows 2026-11-09, the user's "압축이 제일 중요"): a session whose main turn has ended
    // answered with a context of 300k or more is compacted then, before a next message carries it past the engine's own
    // threshold mid-turn. The overlay decides and asks through <session>.compact, which every plugin from build 4 takes
    // up. It waits for 2 minutes of quiet after the answer (the user's "보낸 말이 기다림", 2026-11-10) and not while
    // background work the main loop started has no end notification yet ("일이 남았는데 압축됨"), unless the context is
    // within 30k of the engine's own threshold. 400k → 350k → 300k on 2026-11-10 ("30만으로 바꾸자").
    public static let turnEndAt: Int64 = 300_000
    /// Builds 8 and 9 compact 1 second after an answer of this size by themselves.
    public static let ownTurnEndAt: Int64 = 400_000
    public static let turnEndOwnCode = 8
    public static let turnEndAskedAgainCode = 10
    public static let turnEndPrefix = "turnend-"
    public static let turnEndWait: TimeInterval = 2 * 60
    /// After an answer that ends a line with "지금 /compact 하기 좋음": 3 minutes of quiet (the user, 2026-11-15:
    /// "3분 여유좀 줘"). Within 30k of the threshold still at once.
    public static let pauseWait: TimeInterval = 3 * 60
    public static let turnEndNearThreshold: Int64 = 30_000
    /// How often the turn-end scan runs.
    public static let turnEndEvery: TimeInterval = 5
    /// Without the stop hooks' closing line, a turn counts as ended once its log is this quiet.
    static let turnEndQuiet: TimeInterval = 10
    static let turnEndTail = 1 << 20
    /// A turn-end request not taken up when its session made a request this long after it (or compacted) is withdrawn.
    public static let turnEndStaleAfter: TimeInterval = 2

    /// 유지: build 3 and up ping by themselves 10 minutes before each lapse while <session>.keep names a later time.
    public static let keepCodeNeeded = 3
    /// 압축: build 4 and up compact on <session>.compact once not answering.
    public static let compactCodeNeeded = 4
    /// A retry (`retry-<id>`) is taken the other way by build 5 and up.
    public static let retryCodeNeeded = 5
    /// The plugin build this overlay carries (`code` in src/claude-mod's register.ts; Windows CacheWatch.ModCode).
    public static let modCode = 14
    /// The last build whose change is worth a /reload-plugins (13: the overtaken-compaction veto). Build 14 only adds
    /// the Mac paths, which no running Windows session needs.
    public static let reloadHintCode = 13
    public static let keepFor: TimeInterval = 8 * 3600

    /// An attempt that answered is looked for in the log this long; one that never answered, a little longer.
    public static let confirmWithin: TimeInterval = 3 * 60
    public static let runningAtMost: TimeInterval = 10 * 60
    /// A failed attempt is told until the session's next request, or this long.
    static let failedFor: TimeInterval = 12 * 3600

    public struct Warning: Equatable, Sendable {
        public var name: String
        public var minutesLeft: Double
        public var context: Int64
        public var id: String
        public var partner: Bool
        public init(name: String, minutesLeft: Double, context: Int64, id: String = "", partner: Bool = false) {
            self.name = name; self.minutesLeft = minutesLeft; self.context = context; self.id = id; self.partner = partner
        }
    }

    /// What became of the plugin's last compaction attempt, as far as the session's log tells.
    public enum Compaction: Equatable, Sendable { case none, running, checking, retrying, failed }

    /// A large uncompacted session whose cache is still alive; or one whose cache lapsed after a compaction the plugin
    /// tried did not reach the log.
    public struct Session: Equatable, Sendable {
        public var id: String
        public var name: String
        public var lapsesAt: Date
        public var context: Int64
        public var bridge: ClaudeCacheBridge?
        public var partner: Bool
        public var compaction: Compaction
        public init(id: String, name: String, lapsesAt: Date, context: Int64, bridge: ClaudeCacheBridge?, partner: Bool,
                    compaction: Compaction = .none) {
            self.id = id; self.name = name; self.lapsesAt = lapsesAt; self.context = context; self.bridge = bridge
            self.partner = partner; self.compaction = compaction
        }
        public func shown(now: Date) -> Bool { lapsesAt > now || compaction != .none }
    }

    public enum TurnEnd: Equatable, Sendable { case underWay, waiting, heldForWork, due }

    public struct NotASession: Error {}

    /// Diagnostics lines (Windows DiagnosticLog.Info("cache", …)); never carries a title or a path.
    public var onLog: ((String) -> Void)?

    private var retried: [String: (attempt: Date, at: Date)] = [:]
    private var readers: [String: ClaudeTurnReader] = [:]
    private var told: [String: Date] = [:]
    private var turnEndAsked: [String: Date] = [:]
    private var turnEndHeld: [String: Date] = [:]
    private var logs: [String: String] = [:]
    private let lock = NSLock()
    private var _sessions: [Session] = []

    public init() {}

    /// As of the last scan, soonest lapse first.
    public var sessions: [Session] { lock.withLock { _sessions } }

    /// For pictures and checks: the sessions as if a scan had found them.
    public func showSessions(_ sessions: [Session]) { lock.withLock { _sessions = sessions } }

    // MARK: lapse watch (CacheWatch.Check)

    /// Reads every live session log and returns the sessions due a notice now (each once per last request).
    @discardableResult
    public func check(now: Date, root: URL, titleOf: (String) -> String?,
                      bridgeFolder: URL = ClaudeCacheBridge.defaultFolder) -> [Warning] {
        let bridgePath = bridgeFolder.path
        let bridgeBase = bridgePath.hasSuffix("/") ? bridgePath : bridgePath + "/"
        var live: [(file: String, modified: Date?)] = []
        var ids = Set<String>()
        // A project folder linked to another shows the same logs again: each session is read once, from a real folder
        // before a linked one (Windows: junctions, seen 2026-11-28).
        for folder in Self.projectFolders(root) {
            guard let handle = opendir(folder) else { continue }
            let fd = dirfd(handle)
            var entries: [(name: String, modified: Date?)] = []
            while let entry = readdir(handle) {
                let len = Int(entry.pointee.d_namlen)
                withUnsafePointer(to: entry.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { namePtr in
                        if AppDirent.isDotOrDotDot(namePtr, len: len) { return }
                        guard AppDirent.hasExactJsonlSuffix(namePtr, len: len) else { return }
                        var st = stat()
                        let modified: Date?
                        if fstatat(fd, namePtr, &st, AT_SYMLINK_NOFOLLOW) == 0 {
                            modified = AppFileStamp.from(st).modified
                        } else {
                            modified = nil
                        }
                        entries.append((String(cString: namePtr), modified))
                    }
                }
            }
            closedir(handle)
            entries.sort { $0.name < $1.name }
            for item in entries {
                let file = folder + "/" + item.name
                let id = String(item.name.dropLast(6))
                let fresh = item.modified.map { now.timeIntervalSince($0) < 65 * 60 } ?? false
                if (fresh || access(bridgeBase + id + ".json", F_OK) == 0)
                    && ids.insert(id).inserted { live.append((file, item.modified)) }
            }
        }
        let liveSet = Set(live.map(\.file))
        for gone in Array(readers.keys) where !liveSet.contains(gone) { readers.removeValue(forKey: gone); told.removeValue(forKey: gone) }

        var due: [Warning] = []
        var sessions: [Session] = []
        for (file, modified) in live {
            let id = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
            let bridge = ClaudeCacheBridge.read(path: bridgeBase + id + ".json")
            // A ping keeps the cache without a line in the log: no reader is needed for an old log the plugin has not
            // pinged, nor tried to compact.
            let old = modified.map { now.timeIntervalSince($0) >= 65 * 60 } ?? true
            let kept = bridge?.lastAt.map { now.timeIntervalSince($0) / 60 < 60 } ?? false
            let tried = bridge?.attempt.map { now.timeIntervalSince($0.at) < Self.failedFor } ?? false
            if old && !kept && !tried { continue }
            let reader = readers[file] ?? ClaudeTurnReader()
            readers[file] = reader
            // A long log is read in several pieces; read on until it is caught up.
            for _ in 0..<64 { _ = reader.read(path: file); if reader.caughtUp { break } }
            guard let state = reader.cache?.merged(with: bridge), state.ttlMinutes == 60, !state.compacted,
                  state.lastContext >= Self.largeContext,
                  let left = CacheStatusText.remainingMinutes(lastRequest: state.lastRequest, ttlMinutes: state.ttlMinutes, now: now)
            else { continue }
            var compaction = Self.outcome(state, bridge: bridge, now: now)
            if compaction == .failed, let bridge, retry(id: id, bridge: bridge, now: now, bridgeFolder: bridgeFolder) {
                compaction = .retrying
            }
            if left <= 0 && compaction == .none { continue }
            let folderName = reader.folder.flatMap { path -> String? in
                var trimmed = path
                while trimmed.hasSuffix("/") || trimmed.hasSuffix("\\") { trimmed.removeLast() }
                let last = trimmed.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
                return last.flatMap { $0.isEmpty ? nil : $0 }
            }
            let name = Self.short(titleOf(id) ?? folderName ?? String(id.prefix(8)))
            let partner = bridge?.isFresh(now: now) == true
            sessions.append(Session(id: id, name: name, lapsesAt: now.addingTimeInterval(left * 60), context: state.lastContext,
                                    bridge: bridge, partner: partner, compaction: compaction))
            guard Self.due(state, now: now) != nil, let last = state.lastRequest else { continue }
            if told[file] == last { continue }
            told[file] = last
            due.append(Warning(name: name, minutesLeft: left, context: state.lastContext, id: id, partner: partner))
        }
        let ordered = sessions.enumerated().sorted { ($0.element.lapsesAt, $0.offset) < ($1.element.lapsesAt, $1.offset) }.map(\.element)
        lock.withLock { _sessions = ordered }
        return due
    }

    /// Minutes left when the session should be told: an hour-long cache, not compacted, large, and lapsing within 10.
    public static func due(_ state: ClaudeCacheState?, now: Date) -> Double? {
        guard let state, state.ttlMinutes == 60, !state.compacted, state.lastContext >= largeContext,
              let left = CacheStatusText.remainingMinutes(lastRequest: state.lastRequest, ttlMinutes: state.ttlMinutes, now: now),
              left > 0, left <= warnMinutes else { return nil }
        return left
    }

    /// The notice (Windows tray balloon): one line per session (three at most), then what to do.
    public static func notice(_ due: [Warning]) -> (title: String, text: String) {
        let ordered = due.enumerated().sorted { ($0.element.minutesLeft, $0.offset) < ($1.element.minutesLeft, $1.offset) }.map(\.element)
        let lines = ordered.prefix(3).map {
            "\($0.name) · \(DotNetFormat.fixed($0.minutesLeft.rounded(.up), decimals: 0))분 뒤 \(OverlayFormat.contextCount($0.context)) 다시 저장"
        }
        let more = due.count > 3 ? "\n그 밖에 \(due.count - 3)개" : ""
        let help = due.contains { $0.partner }
            ? "\n눌러서 핑할 세션 고르기 · 그냥 두면 만료 5분 전 자동 압축"
            : "\n자리를 비울 거면 그 세션에서 /compact"
        return ("Claude 캐시 곧 만료 · 압축 안 한 세션", lines.joined(separator: "\n") + more + help)
    }

    /// What became of the plugin's last attempt for a session the log shows uncompacted (CacheWatch.Outcome).
    public static func outcome(_ state: ClaudeCacheState, bridge: ClaudeCacheBridge?, now: Date) -> Compaction {
        guard let a = bridge?.attempt, !state.compacted, !(state.lastRequest.map { $0 > a.at } ?? false),
              now.timeIntervalSince(a.at) < failedFor else { return .none }
        let retry = a.by == "retry"
        if a.done == nil { return now.timeIntervalSince(a.at) < runningAtMost ? (retry ? .retrying : .running) : .failed }
        if a.ok && now.timeIntervalSince(a.at) < confirmWithin { return retry ? .retrying : .checking }
        return .failed
    }

    /// Asks the plugin once to try a failed attempt again the other way. True while that retry is asked and not yet
    /// taken up. Not after a veto ("skipped") or a stopped session's refusal, not while answering, not for build < 5.
    private func retry(id: String, bridge: ClaudeCacheBridge, now: Date, bridgeFolder: URL) -> Bool {
        guard let attempt = bridge.attempt else { return false }
        // The plugin looks every 30 seconds; much longer means its session's process is not running it.
        if let asked = retried[id], asked.attempt == attempt.at { return now.timeIntervalSince(asked.at) < 120 }
        if attempt.by == "retry" || attempt.reason == "skipped" || attempt.reason == "stopped"
            || bridge.code < Self.retryCodeNeeded || !bridge.isFresh(now: now) || bridge.busy { return false }
        guard (try? Self.requestCompact(sessionID: id, bridgeFolder: bridgeFolder, retry: true)) != nil else { return false }
        retried[id] = (attempt.at, now)
        onLog?("compact retried (\(attempt.by), \(attempt.via ?? "?"), \(attempt.ok ? "answered" : attempt.reason ?? "failed"))")
        return true
    }

    // MARK: turn-end compaction (CacheWatch.TurnEnds)

    /// Asks each running session due a turn-end compaction; returns how many were asked.
    @discardableResult
    public func turnEnds(now: Date, root: URL, bridgeFolder: URL = ClaudeCacheBridge.defaultFolder) -> Int {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: bridgeFolder.path) else { return 0 }
        var asked = 0
        for name in names.sorted() where name.hasSuffix(".json") {
            let report = bridgeFolder.appendingPathComponent(name).path
            guard let written = Self.modified(report), now.timeIntervalSince(written) < Self.partnerFresh else { continue }
            let id = String(name.dropLast(5))
            guard ClaudeSessions.isSessionID(id), let bridge = ClaudeCacheBridge.read(path: report) else { continue }
            if Self.withdrawStale(id: id, bridge: bridge, bridgeFolder: bridgeFolder) {
                onLog?("turn-end compaction withdrawn: a new turn or a compaction came first (build \(bridge.code), \(bridge.context / 1000)K)")
            }
            guard turnEndDue(id: id, bridge: bridge, now: now, bridgeFolder: bridgeFolder), let last = bridge.lastAt else { continue }
            // Large (300k): the turn-end rule. Pausable (150k): the answer said the work pauses. Either on a build that
            // takes 압축 and will not compact this turn by itself (builds 8 and 9 do at 400k).
            let leftToUs = !Self.compactsItself(bridge.code) || bridge.context < Self.ownTurnEndAt
            let large = bridge.context >= Self.turnEndAt && leftToUs
            let pausable = bridge.context >= Self.largeContext && leftToUs
            guard large || pausable, let log = logOf(root: root, id: id) else { continue }
            let near = large && Self.nearThreshold(bridge)
            let (state, paused) = Self.turnEndState(log: log, now: now,
                                                    wait: near ? 0 : large ? Self.turnEndWait : .infinity,
                                                    holdForWork: !near, pausable: pausable)
            if state == .heldForWork && turnEndHeld[id] != last {
                turnEndHeld[id] = last
                onLog?("turn-end compaction held: background work under way (build \(bridge.code), \(bridge.context / 1000)K)")
            }
            guard state == .due else { continue }
            guard (try? Self.request(sessionID: id, extension: ".compact", bridgeFolder: bridgeFolder, prefix: Self.turnEndPrefix)) != nil
            else { continue }
            turnEndAsked[id] = last
            asked += 1
            let why = near ? "near the threshold, at once" : paused ? "the answer said to compact, after 3 min quiet" : "after 2 min quiet"
            onLog?("compact asked at turn end (build \(bridge.code), \(bridge.context / 1000)K, \(why))")
        }
        return asked
    }

    /// Builds 8 and 9 compact 1 second after an answer of 400k or more by themselves.
    public static func compactsItself(_ code: Int) -> Bool { code >= turnEndOwnCode && code < turnEndAskedAgainCode }

    /// What the plugin's report says: an uncompacted session on a build that takes 압축, not answering, with no
    /// compaction tried since its last request, none asked and not yet taken up, and not asked already for this request.
    func turnEndDue(id: String, bridge: ClaudeCacheBridge, now: Date, bridgeFolder: URL) -> Bool {
        guard !bridge.busy, !bridge.compacted, let last = bridge.lastAt, bridge.code >= Self.compactCodeNeeded,
              bridge.isFresh(now: now) else { return false }
        if let tried = bridge.attempt, tried.at >= last { return false }
        if turnEndAsked[id] == last { return false }
        let waiting = bridgeFolder.appendingPathComponent(id + ".compact").path
        guard FileManager.default.fileExists(atPath: waiting) else { return true }
        guard let text = try? String(contentsOfFile: waiting, encoding: .utf8) else { return false }
        return text.trimmingCharacters(in: .whitespacesAndNewlines) == bridge.compactHandled
    }

    /// A turn-end request not taken up when its session made another request (> 2 s after it) or was compacted after
    /// it is withdrawn (Windows 2026-11-13, the user's "압축이 중복으로"). True when one was deleted.
    public static func withdrawStale(id: String, bridge: ClaudeCacheBridge, bridgeFolder: URL) -> Bool {
        let waiting = bridgeFolder.appendingPathComponent(id + ".compact").path
        guard FileManager.default.fileExists(atPath: waiting),
              let text = try? String(contentsOfFile: waiting, encoding: .utf8), let askedAt = modified(waiting) else { return false }
        let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard request.hasPrefix(turnEndPrefix), request != bridge.compactHandled else { return false }
        let later = bridge.lastAt.map { $0 > askedAt.addingTimeInterval(turnEndStaleAfter) } ?? false
        let compacted = bridge.compactedAt.map { $0 > askedAt } ?? false
        guard later || compacted else { return false }
        return (try? FileManager.default.removeItem(atPath: waiting)) != nil
    }

    private func logOf(root: URL, id: String) -> String? {
        if let known = logs[id], FileManager.default.fileExists(atPath: known) { return known }
        for folder in Self.projectFolders(root) {
            let path = folder + "/" + id + ".jsonl"
            if FileManager.default.fileExists(atPath: path) { logs[id] = path; return path }
        }
        return nil
    }

    public static func nearThreshold(_ bridge: ClaudeCacheBridge) -> Bool {
        bridge.threshold > 0 && bridge.context >= bridge.threshold - turnEndNearThreshold
    }

    /// Whether the session's main turn has ended answered, from the end of its log (see `ended`).
    public static func turnEnded(log: String, now: Date) -> Bool {
        turnEndState(log: log, now: now, wait: 0, holdForWork: false, pausable: false).state == .due
    }

    /// The turn ended (see `ended`), then the log quiet for `wait` (`.infinity` = never), and with `holdForWork` no
    /// background work under way. With `pausable`, an answer that says the work pauses waits `pauseWait` instead (or
    /// nothing when `wait` is already nothing).
    public static func turnEndState(log: String, now: Date, wait: TimeInterval, holdForWork: Bool,
                                    pausable: Bool) -> (state: TurnEnd, paused: Bool) {
        guard let handle = FileHandle(forReadingAtPath: log) else { return (.underWay, false) }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return (.underWay, false) }
        let start = size > UInt64(turnEndTail) ? size - UInt64(turnEndTail) : 0
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() ?? Data() else { return (.underWay, false) }
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        guard let modified = modified(log), let ended = try? ended(lines, start: start, modified: modified, now: now), ended
        else { return (.underWay, false) }
        var wait = wait
        var paused = false
        if pausable && self.paused(lines) { paused = true; if wait != 0 { wait = pauseWait } }
        if wait == .infinity || now.timeIntervalSince(modified) < wait { return (.waiting, paused) }
        return (holdForWork && workUnderWay(lines) ? .heldForWork : .due, paused)
    }

    /// Going back from the last line: the main loop's last word is an answer that ended the turn (stop_reason
    /// end_turn), followed by the stop hooks' closing line or a quiet log; or a slash command that ran on its own
    /// (local_command). A prompt, a tool's result or any other stop means a turn is under way. A line that is not JSON
    /// throws (Windows: JsonException → under way).
    static func ended(_ lines: [String], start: UInt64, modified: Date, now: Date) throws -> Bool {
        var closed = false
        let first = start > 0 ? 1 : 0
        var i = lines.count - 1
        while i >= first {
            defer { i -= 1 }
            let line = lines[i].trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.utf16.count > 200_000 { continue }
            let parsed = try JSONSerialization.jsonObject(with: Data(line.utf8), options: [.fragmentsAllowed])
            guard let r = parsed as? [String: Any], let type = r["type"] as? String else { continue }
            if ClaudeLogJSON.isTrue(r["isSidechain"]) { continue }
            if type == "system" {
                let subtype = r["subtype"] as? String
                if subtype == "local_command" { return true }
                if subtype == "stop_hook_summary" { closed = true }
                continue
            }
            if type == "user" {
                if ClaudeLogJSON.isTrue(r["isMeta"]) { continue }
                return false
            }
            if type != "assistant" { continue }
            let stop = (r["message"] as? [String: Any])?["stop_reason"] as? String
            return stop == "end_turn" && (closed || now.timeIntervalSince(modified) >= turnEndQuiet)
        }
        return false
    }

    private static let pauseLine = try! NSRegularExpression(pattern: #"지금 /compact 하기 좋음\.?(?:\\n|")"#)

    /// Whether this turn's answer (the main loop's words since the person's last message; a stop hook's feedback is
    /// not the person's) ends a line with "지금 /compact 하기 좋음". Only where a line ends: in the log's JSON the phrase
    /// is then followed by "\n" or the string's closing quote, while a quoted phrase is followed by an escaped quote.
    public static func paused(_ lines: [String]) -> Bool {
        for line in lines.reversed() {
            if line.isEmpty || line.contains("\"isSidechain\":true") { continue }
            if line.contains("\"type\":\"user\"") && !line.contains("\"isMeta\":true") && !line.contains("\"tool_result\"") {
                return false
            }
            if line.contains("\"type\":\"assistant\"") && matches(pauseLine, line) { return true }
        }
        return false
    }

    // As written in the log's JSON: "\n" between the agent's two lines is two characters there.
    private static let workStarted = try! NSRegularExpression(pattern:
        #"(?:running in background with ID: |Async agent launched successfully\.[^"]*?agentId: |Monitor started \(task )(?<id>[A-Za-z0-9_-]+)"#)
    private static let workEnded = try! NSRegularExpression(pattern:
        #"<task-id>(?<id>[A-Za-z0-9_-]+)</task-id>(?:(?!<task-id>).)*?<status>(?:completed|failed|stopped|killed)</status>"#)

    /// Background work the main loop started (a command run in the background, an agent sent off, a Monitor) whose
    /// end notification (completed, failed, stopped or killed) is not in the log yet.
    public static func workUnderWay(_ lines: [String]) -> Bool {
        var open = Set<String>()
        for line in lines {
            if line.contains("\"isSidechain\":true") { continue }
            for id in ids(workStarted, line) { open.insert(id) }
            if !open.isEmpty { for id in ids(workEnded, line) { open.remove(id) } }
        }
        return !open.isEmpty
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func ids(_ regex: NSRegularExpression, _ text: String) -> [String] {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(withName: "id"), in: text).map { String(text[$0]) }
        }
    }

    // MARK: bridge requests (CacheWatch.RequestPing / RequestCompact / SetKeep / KeepUntil / PartnerRunning)

    /// Until when 유지 is on for a session (a time still ahead), else nil.
    public static func keepUntil(sessionID: String, now: Date, bridgeFolder: URL = ClaudeCacheBridge.defaultFolder) -> Date? {
        guard ClaudeSessions.isSessionID(sessionID),
              let data = FileManager.default.contents(atPath: bridgeFolder.appendingPathComponent(sessionID + ".keep").path),
              let r = (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) as? [String: Any],
              let ms = ClaudeLogJSON.number(r, "until") else { return nil }
        let until = Date(timeIntervalSince1970: Double(ms) / 1000)
        return until > now ? until : nil
    }

    /// Switches 유지 for a session: `{"until": ms}` = now + 8 h, or the file deleted. Throws for a non-session id or a
    /// file error.
    public static func setKeep(sessionID: String, on: Bool, now: Date, bridgeFolder: URL = ClaudeCacheBridge.defaultFolder) throws {
        guard ClaudeSessions.isSessionID(sessionID) else { throw NotASession() }
        let path = bridgeFolder.appendingPathComponent(sessionID + ".keep")
        if !on {
            if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
            return
        }
        try FileManager.default.createDirectory(at: bridgeFolder, withIntermediateDirectories: true)
        let ms = Int64((now.timeIntervalSince1970 + keepFor) * 1000)
        try Data("{\"until\":\(ms)}".utf8).write(to: path)
    }

    /// Whether the plugin runs in any Claude session on this Mac: each one rewrites its report every 30 seconds.
    public static func partnerRunning(now: Date, bridgeFolder: URL = ClaudeCacheBridge.defaultFolder) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: bridgeFolder.path) else { return false }
        return names.contains { name in
            name.hasSuffix(".json") && (modified(bridgeFolder.appendingPathComponent(name).path)
                .map { now.timeIntervalSince($0) < partnerFresh } ?? false)
        }
    }

    /// Asks the session's plugin for one ping (it looks within 30 seconds). Returns the request id.
    @discardableResult
    public static func requestPing(sessionID: String, bridgeFolder: URL = ClaudeCacheBridge.defaultFolder) throws -> String {
        try request(sessionID: sessionID, extension: ".ping", bridgeFolder: bridgeFolder)
    }

    /// Asks the session's plugin to compact it, once a reply under way ends. A retry is taken the other way.
    @discardableResult
    public static func requestCompact(sessionID: String, bridgeFolder: URL = ClaudeCacheBridge.defaultFolder,
                                      retry: Bool = false) throws -> String {
        try request(sessionID: sessionID, extension: ".compact", bridgeFolder: bridgeFolder, prefix: retry ? "retry-" : "")
    }

    static func request(sessionID: String, extension: String, bridgeFolder: URL, prefix: String = "") throws -> String {
        guard ClaudeSessions.isSessionID(sessionID) else { throw NotASession() }
        try FileManager.default.createDirectory(at: bridgeFolder, withIntermediateDirectories: true)
        // .NET Guid "N": 32 lowercase hex digits.
        let request = prefix + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        try Data(request.utf8).write(to: bridgeFolder.appendingPathComponent(sessionID + `extension`))
        return request
    }

    // MARK: helpers

    /// The project folders, real ones before symbolic links (each named path, not resolved).
    static func projectFolders(_ root: URL) -> [String] {
        let rootPath = root.path
        guard let handle = opendir(rootPath) else { return [] }
        defer { closedir(handle) }
        let fd = dirfd(handle)
        var real: [String] = [], linked: [String] = []
        while let entry = readdir(handle) {
            let kind = Int32(entry.pointee.d_type)
            let len = Int(entry.pointee.d_namlen)
            withUnsafePointer(to: entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { namePtr in
                    if AppDirent.isDotOrDotDot(namePtr, len: len) { return }
                    if kind == DT_DIR {
                        real.append(String(cString: namePtr))
                    } else if kind == DT_LNK {
                        var st = stat()
                        if fstatat(fd, namePtr, &st, 0) == 0, (st.st_mode & S_IFMT) == S_IFDIR {
                            linked.append(String(cString: namePtr))
                        }
                    } else if kind == DT_UNKNOWN {
                        var lst = stat()
                        guard fstatat(fd, namePtr, &lst, AT_SYMLINK_NOFOLLOW) == 0 else { return }
                        let mode = lst.st_mode & S_IFMT
                        if mode == S_IFDIR {
                            real.append(String(cString: namePtr))
                        } else if mode == S_IFLNK {
                            var st = stat()
                            if fstatat(fd, namePtr, &st, 0) == 0, (st.st_mode & S_IFMT) == S_IFDIR {
                                linked.append(String(cString: namePtr))
                            }
                        }
                    }
                }
            }
        }
        real.sort()
        linked.sort()
        return real.map { rootPath + "/" + $0 } + linked.map { rootPath + "/" + $0 }
    }

    static func modified(_ path: String) -> Date? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return AppFileStamp.from(st).modified
    }

    /// ≤ 24 UTF-16 units, else 23 and "…" (C# name[..23]).
    static func short(_ name: String) -> String {
        let units = Array(name.utf16)
        return units.count <= 24 ? name : String(decoding: units.prefix(23), as: UTF16.self) + "…"
    }
}
