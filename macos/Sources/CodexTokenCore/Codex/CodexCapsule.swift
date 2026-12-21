import Foundation

/// What the Codex capsule shows for one chat, plus the raw cache numbers the presentation layer turns into the
/// lower-left note ("캐시히트 99.1%") and the recent-turn footer line.
public struct CodexDetails: Equatable, Sendable {
    /// `cacheNote` and `historyFooter` are left nil here: the cache text and the weekly line are made elsewhere.
    /// `cacheAlert` is false and `cacheBar` nil by rule (Codex counts no cache lifetime).
    public var capsule: CapsuleData
    public var cache: CodexCacheNumbers?
    public var liveSubAgents: Int
}

/// Builds the Codex capsule from a log snapshot (port of the Windows OverlayContext.CodexDetails): the turn, its
/// history and cache, the context ring and the compaction notice. Keeps one turn reader per recently shown chat
/// (4), so looking at another chat for a moment keeps how far each was read. Not thread-safe: use from the poll queue.
public final class CodexCapsuleBuilder {
    /// The telemetry store's Codex model rate for a turn (TelemetryStore.CodexTurn); nil until telemetry is ported.
    public typealias RateLookup = (_ turnID: String, _ responses: [CountedResponse]) -> ModelRate

    public let titles: CodexThreadTitles
    public let cacheLog: CodexCacheLog?
    public var rate: RateLookup?
    private var readers: [CodexTurnReader] = []
    static let readerCount = 4

    public init(titles: CodexThreadTitles, cacheLog: CodexCacheLog? = .shared, rate: RateLookup? = nil) {
        self.titles = titles
        self.cacheLog = cacheLog
        self.rate = rate
    }

    func reader(for path: String) -> CodexTurnReader {
        let found = readers.firstIndex { $0.logPath?.caseInsensitiveCompare(path) == .orderedSame }
        let reader = found.map { readers.remove(at: $0) } ?? CodexTurnReader()
        readers.insert(reader, at: 0)
        if readers.count > Self.readerCount { readers.removeLast(readers.count - Self.readerCount) }
        return reader
    }

    public func details(for snapshot: TokenSnapshot, now: Date = Date()) -> CodexDetails {
        let reader = reader(for: snapshot.logPath)
        var turn = reader.read(snapshot.logPath)
        cacheLog?.append(reader.takeRequests())
        if let rate, let shown = turn, shown.seconds != nil {
            turn = shown.with(rate(shown.turnID, reader.displayedResponses))
        }
        let history = TurnHistory(turns: reader.recent(TurnHistory.size).map { recent in
            guard let rate, recent.turn.seconds != nil else { return recent.turn }
            return recent.turn.with(rate(recent.turn.turnID, recent.responses))
        })
        var capsule = CapsuleData(app: .codex, threadID: snapshot.threadID, updatedAt: snapshot.updatedAt)
        capsule.threadTitle = titles.read(snapshot.threadID)
        capsule.turn = turn
        capsule.history = history
        capsule.contextFill = Self.contextFill(used: snapshot.contextUsedTokens, window: snapshot.contextWindowTokens)
        capsule.ringNote = CodexText.contextNote(model: turn?.model, limit: snapshot.contextWindowTokens, effort: turn?.reasoningEffort)
        let live = reader.liveSubAgents(now: now)
        capsule = CodexCompactHint.apply(capsule, context: snapshot.contextUsedTokens, liveSubAgents: live, now: now)
        return CodexDetails(capsule: capsule, cache: reader.cache, liveSubAgents: live)
    }

    /// ContextUsage.CodexFill: the last request's whole use against the model's context window; nil when unknown.
    public static func contextFill(used: Int64, window: Int64) -> Double? {
        window > 0 && used > 0 ? Double(used) / Double(window) : nil
    }
}

/// One poll of the Codex capsule.
public struct CodexPoll: Equatable, Sendable {
    /// Nil while the chat on screen is not known or its log has no token count yet.
    public var details: CodexDetails?
    public var route: ActiveThreadRouteStatus
    /// Changes when the log followed changes (TokenLogMonitor.activeSessionVersion).
    public var sessionVersion: UInt64
    public var threadID: String?
    public var visibleTitle: String?
    /// The session log read (nil while no chat is known); the limits' fallback reads its rate-limit lines.
    public var logPath: String? = nil
}

/// The whole Codex path of the Windows background poll (OverlayContext.cs:486-500): visible title → chat → its log →
/// capsule. Call `poll` from one background queue on each tick (Windows: every 350 ms, one poll in flight).
public final class CodexSource {
    public let monitor: TokenLogMonitor
    public let titles: CodexThreadTitles
    public let route: CodexTitleRoute
    public let builder: CodexCapsuleBuilder

    public init(sessionRoot: String = SessionPathResolver.resolveSessions(),
                cacheLog: CodexCacheLog? = .shared,
                rate: CodexCapsuleBuilder.RateLookup? = nil) {
        monitor = TokenLogMonitor(sessionRoot: sessionRoot)
        titles = CodexThreadTitles(sessionRoot: sessionRoot)
        route = CodexTitleRoute(titles: titles)
        builder = CodexCapsuleBuilder(titles: titles, cacheLog: cacheLog, rate: rate)
    }

    /// "채팅 고정": ignore route switches and keep the chat being read.
    public var pinActiveSession: Bool {
        get { monitor.pinActiveSession }
        set { monitor.pinActiveSession = newValue }
    }

    /// - Parameters:
    ///   - visibleTitle: the chat title of the Codex window in front (Accessibility); nil when none is in front.
    ///   - readFailed: reading the title failed.
    public func poll(visibleTitle: String?, readFailed: Bool = false, now: Date = Date()) -> CodexPoll {
        let status = route.poll(visibleTitle: visibleTitle, readFailed: readFailed)
        let known = status.isConnected && status.activeWindowCount == 1
            && !(status.threadID?.allSatisfy(\.isWhitespace) ?? true)
        monitor.preferredThreadID = known ? status.threadID : nil
        let snapshot = known ? monitor.poll() : nil
        return CodexPoll(details: snapshot.map { builder.details(for: $0, now: now) }, route: status,
                         sessionVersion: monitor.activeSessionVersion,
                         threadID: known ? monitor.activeThreadID : nil, visibleTitle: route.visibleTitle,
                         logPath: snapshot?.logPath)
    }
}

/// Codex threads Paseo runs (OverlayContext.Paseo.cs PaseoCodex): the thread's live log, else (the agent closed) its
/// archived one, root sessions of any app; the same capsule as a Codex desktop chat's, its ring and "압축 좋음" notice
/// included. Not thread-safe: use from the poll queue.
public final class PaseoCodexSource {
    private let roots: [String]
    private lazy var monitors: [TokenLogMonitor] = roots.map { root in
        let monitor = TokenLogMonitor(sessionRoot: root)
        monitor.anyApp = true
        return monitor
    }
    public let builder: CodexCapsuleBuilder

    /// - Parameter roots: the live sessions folder, then archived_sessions (PaseoSource.codexRoots).
    public init(roots: [String], cacheLog: CodexCacheLog? = .shared, rate: CodexCapsuleBuilder.RateLookup? = nil) {
        self.roots = roots
        builder = CodexCapsuleBuilder(titles: CodexThreadTitles(sessionRoot: roots.first ?? SessionPathResolver.resolveSessions()),
                                      cacheLog: cacheLog, rate: rate)
    }

    /// The thread's capsule; nil when neither folder has its log with a token count.
    public func capsule(threadID: String, now: Date = Date()) -> CapsuleData? {
        for monitor in monitors {
            monitor.preferredThreadID = threadID
            if let snapshot = monitor.poll(), snapshot.threadID.caseInsensitiveCompare(threadID) == .orderedSame {
                return builder.details(for: snapshot, now: now).capsule
            }
        }
        return nil
    }
}
