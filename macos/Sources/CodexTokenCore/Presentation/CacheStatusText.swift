import Foundation

/// Prompt-cache words on the capsule and under the recent-turn list (Windows CacheStatus.cs), as pure functions of the
/// cache facts a session reader keeps (Windows CacheState). Callers hand over the fields; a missing state is the
/// caller's nil (every Windows function returns null / false for a null state).
///
/// Fields, as CacheState has them:
/// - `sessionInput`, `sessionCached`: every input token of the session (cache reads and writes included) and the part
///   read from cache.
/// - `lastRequest`, `ttlMinutes`: when the last request wrote the cache and the lifetime it wrote (Claude 60 or 5);
///   no lifetime for Codex.
/// - `lastContext`, `lastCached`: the last request's context and its part read from cache.
/// - `hitOnly`: Codex (no countdown; the last request's hit share instead).
/// - `compacted`: the chat was compacted after its last request.
public enum CacheStatusText {
    public static let soonMinutes = 15
    public static let freshMinutes = 30

    /// "{100·cached/input:0}%" ("99%"), nil without input.
    public static func percent(cached: Int64?, input: Int64?) -> String? {
        guard let input, input > 0, let cached, cached >= 0 else { return nil }
        return DotNetFormat.fixed(100.0 * Double(cached) / Double(input), decimals: 0) + "%"
    }

    /// "99.1%": one decimal, half away from zero, and never 100% while any token missed (99.9 at most).
    public static func hitPercent(cached: Int64, input: Int64) -> String? {
        guard input > 0, cached >= 0 else { return nil }
        let share = min(cached < input ? 99.9 : 100, DotNetFormat.roundAway(100.0 * Double(cached) / Double(input), digits: 1))
        return DotNetFormat.fixed(share, decimals: 1) + "%"
    }

    /// Minutes until the cache the last request wrote lapses (an estimate). Counted in 100 ns ticks like .NET's
    /// DateTimeOffset, so whole-second times give exact minutes.
    public static func remainingMinutes(lastRequest: Date?, ttlMinutes: Int?, now: Date) -> Double? {
        guard let lastRequest, let ttlMinutes else { return nil }
        let seconds = lastRequest.timeIntervalSince(now) + Double(ttlMinutes) * 60
        return (seconds * 10_000_000).rounded() / 600_000_000
    }

    /// Line under the recent-turn list: is the cache still warm, and how much of the session's input came from it.
    /// "캐시 유지 · 47분 남음 · 세션 캐시 읽기 50%", "마지막 요청 캐시히트 99.1% · 세션 캐시 읽기 50%".
    public static func line(sessionInput: Int64, sessionCached: Int64, lastRequest: Date? = nil, ttlMinutes: Int? = nil,
                            lastContext: Int64 = 0, hitOnly: Bool = false, compacted: Bool = false, lastCached: Int64 = 0,
                            now: Date) -> String? {
        var parts: [String] = []
        if hitOnly, let hit = hitPercent(cached: lastCached, input: lastContext) { parts.append("마지막 요청 캐시히트 \(hit)") }
        let remaining = remainingMinutes(lastRequest: lastRequest, ttlMinutes: ttlMinutes, now: now)
        if let left = remaining {
            if left > Double(soonMinutes) {
                parts.append("캐시 유지 · \(minutes(left))분 남음")
            } else if left > 0 {
                parts.append("캐시 곧 만료 · \(minutes(left))분 남음")
            } else if compacted {
                parts.append("캐시 만료(추정) · 압축됨 · 다시 보내면 요약부터 새로 저장")
            } else {
                parts.append("캐시 만료(추정) · 다시 보내면 \(OverlayFormat.contextCount(lastContext)) 전체 재저장")
            }
        }
        // Without a lifetime (C# null <= 0 is false) a compacted chat still says so.
        if compacted && !(remaining.map { $0 <= 0 } ?? false) { parts.append("압축됨 · 다음 요청 때 새로 저장") }
        if let share = percent(cached: sessionCached, input: sessionInput) { parts.append("세션 캐시 읽기 \(share)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Lower left of the capsule: "캐시 47분 남음" while alive, "캐시 만료 · 압축됨" once lapsed after a compaction,
    /// "캐시 만료 101.0k" (the rebuild) once lapsed, Codex "캐시히트 99.1%".
    public static func capsuleNote(lastRequest: Date?, ttlMinutes: Int?, lastContext: Int64 = 0, hitOnly: Bool = false,
                                   compacted: Bool = false, lastCached: Int64 = 0, now: Date) -> String? {
        if hitOnly { return hitPercent(cached: lastCached, input: lastContext).map { "캐시히트 \($0)" } }
        guard let left = remainingMinutes(lastRequest: lastRequest, ttlMinutes: ttlMinutes, now: now) else { return nil }
        if left > 0 { return "캐시 \(minutes(left))분 남음" }
        if compacted { return "캐시 만료 · 압축됨" }
        if lastContext > 0 { return "캐시 만료 \(OverlayFormat.contextCount(lastContext))" }
        return nil
    }

    /// Bar behind the note while the cache is alive: fill = time left ÷ lifetime; green above 30 minutes, amber above
    /// 15, red after that; nil once lapsed.
    public static func capsuleBar(lastRequest: Date?, ttlMinutes: Int?, now: Date) -> CacheBar? {
        guard let left = remainingMinutes(lastRequest: lastRequest, ttlMinutes: ttlMinutes, now: now), left > 0,
              let ttlMinutes else { return nil }
        let level: CacheBar.Level = left > Double(freshMinutes) ? .fresh : left > Double(soonMinutes) ? .middle : .soon
        return CacheBar(fill: min(max(left / Double(ttlMinutes), 0), 1), level: level)
    }

    /// The note in the accent colour: 15 minutes or less left, or already lapsed.
    public static func capsuleAlert(lastRequest: Date?, ttlMinutes: Int?, now: Date) -> Bool {
        guard let left = remainingMinutes(lastRequest: lastRequest, ttlMinutes: ttlMinutes, now: now) else { return false }
        return left <= Double(soonMinutes)
    }

    /// The lines that are not nil or empty, joined with "\n" (CacheStatus.JoinLines).
    public static func joinLines(_ lines: String?...) -> String? {
        OverlayFormat.joinLines(lines)
    }

    /// C# `{Math.Ceiling(left):0}`.
    private static func minutes(_ left: Double) -> String {
        DotNetFormat.fixed(left.rounded(.up), decimals: 0)
    }
}
