import Foundation

// The one turn reader OpenCode, DeepSeek Harness and Antigravity share (OpenCodeSessions.cs:14-115). Each app turns
// its own records into these rows, so all three capsules count a turn alike.
// A turn: from the first user or synthetic message after an idle row up to the next idle row, whose outcome says how
// it ended. Each assistant row is one model request with its times (Unix ms: created, firstToken, streamed = the
// answer fully in, completed = after the tools it called ran too) and tokens.

/// One message row (OpenCodeRow). `type` is "user", "synthetic", "assistant" or "idle".
public struct OpenCodeRow: Equatable, Sendable {
    public var seq: Int64
    public var type: String
    public var at: Int64
    public var created: Int64?
    public var firstToken: Int64?
    public var completed: Int64?
    public var input: Int64
    public var output: Int64
    public var reasoning: Int64
    public var cacheRead: Int64
    public var cacheWrite: Int64
    public var provider: String?
    public var model: String?
    public var outcome: String?
    public var streamed: Int64?
    public var variant: String?

    public init(seq: Int64, type: String, at: Int64, created: Int64? = nil, firstToken: Int64? = nil, completed: Int64? = nil,
                input: Int64 = 0, output: Int64 = 0, reasoning: Int64 = 0, cacheRead: Int64 = 0, cacheWrite: Int64 = 0,
                provider: String? = nil, model: String? = nil, outcome: String? = nil, streamed: Int64? = nil,
                variant: String? = nil) {
        self.seq = seq; self.type = type; self.at = at; self.created = created; self.firstToken = firstToken
        self.completed = completed; self.input = input; self.output = output; self.reasoning = reasoning
        self.cacheRead = cacheRead; self.cacheWrite = cacheWrite; self.provider = provider; self.model = model
        self.outcome = outcome; self.streamed = streamed; self.variant = variant
    }
}

/// What the rows give (OpenCodeRead): the turn to show, the finished turns newest first, the last request's context.
public struct OpenCodeRead: Equatable, Sendable {
    public var turn: TurnStatistics?
    public var recent: [TurnStatistics]
    public var context: Int64
    public var provider: String?
    public var model: String?
    public var effort: String? = nil
}

public enum OpenCodeTurns {
    private final class Turn {
        let start: Int64
        var end: Int64?
        var outcome: String?
        var requests: [OpenCodeRow] = []
        init(_ start: Int64) { self.start = start }
    }

    public static func read(_ rows: [OpenCodeRow]) -> OpenCodeRead {
        var turns: [Turn] = []
        var open: Turn?
        var last: OpenCodeRow?
        for row in rows {
            switch row.type {
            case "user", "synthetic":
                if open == nil { let turn = Turn(row.at); turns.append(turn); open = turn }
            case "assistant":
                // A request with no message before it (a compaction carrying on by itself) opens its own turn.
                if open == nil { let turn = Turn(row.created ?? row.at); turns.append(turn); open = turn }
                open!.requests.append(row)
                if row.completed != nil && row.input + row.cacheRead + row.cacheWrite > 0 { last = row }
            case "idle":
                if let turn = open { turn.end = row.at; turn.outcome = row.outcome; open = nil }
            default:
                break
            }
        }

        // A turn stopped before any request recorded a token has nothing to show; it is passed over, as 직전 and in
        // the recent list. A chat with nothing else still shows it.
        func blank(_ t: Turn) -> Bool {
            t.outcome == "interrupted"
                && t.requests.allSatisfy { $0.input + $0.output + $0.reasoning + $0.cacheRead + $0.cacheWrite == 0 }
        }
        var kept = turns.filter { !blank($0) }
        if kept.isEmpty { kept = turns }

        // While a turn runs, the last finished one stays on screen, marked running (직전).
        let running = open != nil
        let finished = kept.filter { $0.end != nil && !$0.requests.isEmpty }
        let shown: TurnStatistics?
        if running {
            shown = finished.last.map { describe($0, running: true, shownRunning: false) } ?? describe(open!, running: true, shownRunning: true)
        } else if let lastKept = kept.last {
            shown = describe(!lastKept.requests.isEmpty || finished.isEmpty ? lastKept : finished.last!, running: false, shownRunning: false)
        } else {
            shown = nil
        }
        let recent = finished.reversed().prefix(TurnHistory.size).map { describe($0, running: false, shownRunning: false) }
        let context = last.map { $0.input + $0.cacheRead + $0.cacheWrite } ?? 0
        return OpenCodeRead(turn: shown, recent: Array(recent), context: context, provider: last?.provider, model: last?.model, effort: last?.variant)
    }

    private static func describe(_ t: Turn, running: Bool, shownRunning: Bool) -> TurnStatistics {
        let requests = t.requests.filter { $0.completed != nil }
        var seconds: Double?
        if !shownRunning, let end = t.end, end > t.start { seconds = Double(end - t.start) / 1000 }
        let problem = !shownRunning && !requests.isEmpty && seconds == nil ? "유효한 소요 시간 없음" : nil
        let state: String
        if requests.isEmpty { state = "집계 대기" }
        else if problem != nil { state = "기록 불완전" }
        else if shownRunning { state = "진행 중" }
        else {
            switch t.outcome {
            case "interrupted": state = "중단"
            case "failed": state = "오류"
            default: state = "완료"
            }
        }
        func sum(_ pick: (OpenCodeRow) -> Int64) -> Int64 { requests.reduce(0) { $0 + pick($1) } }
        let output = sum { $0.output + $0.reasoning }
        var models: [String] = []
        for r in requests {
            if let m = r.model, !m.isEmpty, models.last != m {
                models.removeAll { $0 == m }
                models.append(m)
            }
        }

        // 모델: each request from its start until its answer was fully in, the wait for its first piece in. 생성: from its
        // first piece. Tool time after the answer is left out; a step with no "streamed" ends at "completed".
        // Zero-token aborted/errored requests are excluded so their wall time does not dilute model/generation rates.
        func end(_ r: OpenCodeRow) -> Int64 { r.streamed ?? r.completed! }
        let ratedRequests = requests.filter { $0.input + $0.output + $0.reasoning + $0.cacheRead + $0.cacheWrite > 0 }
        let timed = ratedRequests.filter { $0.created != nil }
        let modelSeconds: Double? = timed.count == ratedRequests.count && !timed.isEmpty
            ? Double(timed.reduce(Int64(0)) { $0 + max(0, end($1) - $1.created!) }) / 1000 : nil
        let generating = ratedRequests.filter { $0.firstToken != nil || $0.output + $0.reasoning > 0 }
        let pureSeconds: Double? = !generating.isEmpty && generating.allSatisfy { $0.firstToken != nil }
            ? Double(generating.reduce(Int64(0)) { $0 + max(0, end($1) - $1.firstToken!) }) / 1000 : nil

        var stats = TurnStatistics(
            turnID: String(t.start),
            input: requests.isEmpty ? nil : sum { $0.input + $0.cacheRead + $0.cacheWrite },
            output: requests.isEmpty ? nil : output,
            cached: requests.isEmpty ? nil : sum { $0.cacheRead },
            seconds: seconds, state: state, running: running, problem: problem)
        stats.model = models.last.map { $0 + (models.count > 1 ? "+" : "") }
        stats.reasoningEffort = AppText.normalizedEffort(requests.compactMap(\.variant).last)
        // Same mark as Claude's: a request wrote more than half its context to the cache.
        stats.restored = requests.contains {
            $0.cacheWrite >= AppText.restoreFloor && $0.cacheWrite * 2 > $0.input + $0.cacheRead + $0.cacheWrite
        }
        stats.modelSeconds = modelSeconds
        stats.modelRequests = ratedRequests.count
        stats.modelNote = ratedRequests.isEmpty ? nil : modelSeconds == nil ? "요청 시작 시각 없음" : nil
        stats.pureSeconds = pureSeconds
        stats.pureNote = generating.isEmpty ? nil : pureSeconds == nil ? "첫 응답 시각 없음" : nil
        return stats
    }
}

/// One app reader's answer for the window in front (Windows: the reader's (Id, Snapshot, Error) triple).
/// `capsule` is nil when `error` says why; `contextUsed`/`contextWindow` are the snapshot's ContextUsedTokens and
/// ContextWindowTokens.
public struct AppRead: Equatable, Sendable {
    public var id: String?
    public var capsule: CapsuleData?
    public var error: String?
    public var contextUsed: Int64
    public var contextWindow: Int64

    public init(id: String?, capsule: CapsuleData?, error: String?, contextUsed: Int64 = 0, contextWindow: Int64 = 0) {
        self.id = id; self.capsule = capsule; self.error = error; self.contextUsed = contextUsed; self.contextWindow = contextWindow
    }

    static func failed(_ error: String) -> AppRead { AppRead(id: nil, capsule: nil, error: error) }

    /// The capsule a turn read gives (TokenSnapshot built the same way by each Windows reader).
    static func capsule(app: HostApp, id: String, title: String?, read: OpenCodeRead, fill: Double?, ringNote: String?,
                        ringNoteDone: Bool = false) -> CapsuleData {
        var capsule = CapsuleData(app: app, threadID: id)
        capsule.threadTitle = title
        capsule.turn = read.turn
        capsule.history = TurnHistory(turns: read.recent)
        capsule.contextFill = fill
        capsule.ringNote = ringNote
        capsule.ringNoteDone = ringNoteDone
        return capsule
    }
}
