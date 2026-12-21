import Foundation

// Shared turn model for every host app. Mirrors the Windows overlay (pc/tokenoverlay-main e0e3e10):
// TurnStatistics.cs:9-37 (TurnStatistics, CountedResponse), :494-503 (TurnHistory, HistoryRow),
// ModelRateTelemetry.cs:16 (ModelRate), TokenLogMonitor.cs:7-45 (what one capsule shows).
// Readers (Codex, Claude, OpenCode, DeepSeek Harness, Antigravity, Paseo) fill these; the presentation layer turns
// them into capsule lines; the app draws them.

/// The desktop app a capsule sits on.
public enum HostApp: String, CaseIterable, Sendable {
    case codex, claude, openCode, deepSeekHarness, antigravity, paseo

    /// Bundle id of the macOS app the capsule follows.
    public var bundleID: String {
        switch self {
        case .codex: return "com.openai.codex"            // ChatGPT.app holds Codex on a Mac
        case .claude: return "com.anthropic.claudefordesktop"
        case .openCode: return "ai.opencode.desktop"
        case .deepSeekHarness: return "com.deepseek.dsh"
        case .antigravity: return "com.google.antigravity"
        case .paseo: return "sh.paseo.desktop"
        }
    }
}

/// One response the session log counted: when its token record was written, how much output it added, and when
/// the log wrote the last thing the model produced for it, if it did.
public struct CountedResponse: Equatable, Sendable {
    public var at: Date
    public var output: Int64
    public var lastItem: Date?
    public init(at: Date, output: Int64, lastItem: Date? = nil) {
        self.at = at; self.output = output; self.lastItem = lastItem
    }
}

/// Model request timing for one turn, from local telemetry (ModelRateTelemetry.cs ModelRate).
public struct ModelRate: Equatable, Sendable {
    public var seconds: Double?
    public var requests: Int
    public var note: String?
    /// Set when only some requests were collected: their output, which the rates divide instead of the whole turn's.
    public var output: Int64?
    public var partial: String?
    public var worstOffsetMs: Double?
    /// The same requests less each one's wait for the first piece; nil when a wait was not recorded.
    public var pureSeconds: Double?
    public var pureNote: String?

    public init(seconds: Double?, requests: Int, note: String?, output: Int64? = nil, partial: String? = nil,
                worstOffsetMs: Double? = nil, pureSeconds: Double? = nil, pureNote: String? = nil) {
        self.seconds = seconds; self.requests = requests; self.note = note; self.output = output
        self.partial = partial; self.worstOffsetMs = worstOffsetMs; self.pureSeconds = pureSeconds; self.pureNote = pureNote
    }
}

/// One turn as a session log records it (TurnStatistics.cs:11-37). Counts are nil when the log did not give them.
public struct TurnStatistics: Equatable, Sendable {
    public var turnID: String
    public var input: Int64?
    public var output: Int64?
    public var cached: Int64?
    public var seconds: Double?
    /// "완료", "중단", "기록 불완전", "집계 대기", "로그 읽기 대기", or an app's own word.
    public var state: String
    /// A newer turn is running; these numbers are the previous, finished turn.
    public var running: Bool
    public var problem: String?
    /// "on", "ultra", "off", "mixed" or "unknown".
    public var fastMode: String = "unknown"
    /// A request wrote more than half its context to the cache (cache rebuilt).
    public var restored: Bool = false
    /// Model id as the log names it; "+" appended when the turn used more than one.
    public var model: String?
    /// Reasoning / thinking effort level when recorded by the provider (e.g. "high", "xhigh", "medium", "low").
    public var reasoningEffort: String? = nil
    public var endedAt: Date?
    public var modelSeconds: Double?
    public var modelRequests: Int = 0
    public var modelNote: String?
    public var modelWorstOffsetMs: Double?
    public var modelOutput: Int64?
    public var modelPartial: String?
    public var pureSeconds: Double?
    public var pureNote: String?

    public init(turnID: String, input: Int64?, output: Int64?, cached: Int64?, seconds: Double?, state: String,
                running: Bool, problem: String?) {
        self.turnID = turnID; self.input = input; self.output = output; self.cached = cached
        self.seconds = seconds; self.state = state; self.running = running; self.problem = problem
    }

    public var total: Int64? {
        guard let input, let output else { return nil }
        return input + output
    }
    public var tokensPerSecond: Double? {
        guard let seconds, seconds > 0, let output else { return nil }
        return Double(output) / seconds
    }
    public var ratedOutput: Int64? { modelOutput ?? output }
    public var modelTokensPerSecond: Double? {
        guard let modelSeconds, modelSeconds > 0, let rated = ratedOutput, rated > 0 else { return nil }
        return Double(rated) / modelSeconds
    }
    public var pureTokensPerSecond: Double? {
        guard let pureSeconds, pureSeconds > 0, let rated = ratedOutput, rated > 0 else { return nil }
        return Double(rated) / pureSeconds
    }

    /// TurnStatistics.With(ModelRate).
    public func with(_ rate: ModelRate) -> TurnStatistics {
        var copy = self
        copy.modelSeconds = rate.seconds; copy.modelRequests = rate.requests; copy.modelNote = rate.note
        copy.modelWorstOffsetMs = rate.worstOffsetMs; copy.pureSeconds = rate.pureSeconds; copy.pureNote = rate.pureNote
        copy.modelOutput = rate.output; copy.modelPartial = rate.partial
        return copy
    }
}

/// The recent finished turns, newest first (TurnHistory, Size 5).
public struct TurnHistory: Equatable, Sendable {
    public static let size = 5
    public var turns: [TurnStatistics]
    public init(turns: [TurnStatistics]) { self.turns = turns }
}

/// A row of the recent-turn table (HistoryRow).
public struct HistoryRow: Equatable, Sendable {
    public var when: String, tokens: String, seconds: String, rate: String, model: String
    public var modelName: String = "—"
    public var cache: String = "—"
    public init(when: String, tokens: String, seconds: String, rate: String, model: String,
                modelName: String = "—", cache: String = "—") {
        self.when = when; self.tokens = tokens; self.seconds = seconds; self.rate = rate; self.model = model
        self.modelName = modelName; self.cache = cache
    }
}

/// The Claude cache countdown bar on the capsule (CacheStatus.cs CacheBar).
public struct CacheBar: Equatable, Sendable {
    public enum Level: String, Sendable { case fresh, middle, soon }
    public var fill: Double
    public var level: Level
    public init(fill: Double, level: Level) { self.fill = fill; self.level = level }
}

/// One outside worker (DeepSeek Harness task) or Paseo child shown under the main rows.
public struct WorkerLine: Equatable, Sendable {
    public var label: String
    public var rate: String
    public var lines: [String]
    public init(label: String, rate: String, lines: [String] = []) { self.label = label; self.rate = rate; self.lines = lines }
}

/// Everything one capsule shows for the chat in one window (TokenSnapshot + its init-only extras).
public struct CapsuleData: Equatable, Sendable {
    public var app: HostApp
    public var threadID: String
    public var threadTitle: String?
    public var turn: TurnStatistics?
    public var history: TurnHistory?
    /// Extra lines under the recent-turn list (cache line, weekly share).
    public var historyFooter: String?
    public var cacheNote: String?
    public var cacheAlert: Bool = false
    public var cacheBar: CacheBar?
    /// Share of the context limit in use (1 = full).
    public var contextFill: Double?
    /// "Opus 5.5\n600K"
    public var ringNote: String?
    /// Last ring-note line is the Codex "압축 좋음" notice (amber).
    public var ringNoteAlert: Bool = false
    /// Last ring-note line is "압축됨" (green, Antigravity).
    public var ringNoteDone: Bool = false
    /// Outside worker rows (DeepSeek on Claude).
    public var workers: [WorkerLine] = []
    /// When a waiting state replaces the numbers ("현재 채팅 확인 중…").
    public var status: String?
    public var updatedAt: Date

    public init(app: HostApp, threadID: String, updatedAt: Date = Date()) {
        self.app = app; self.threadID = threadID; self.updatedAt = updatedAt
    }
}
