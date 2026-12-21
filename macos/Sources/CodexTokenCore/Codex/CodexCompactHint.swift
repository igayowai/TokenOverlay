import Foundation

/// The Codex capsule's "압축 좋음" notice (port of CodexCompactHint.cs). The overlay cannot start a compaction in the
/// Codex app, so it says when one would be cheap, by the rule the Claude mod compacts with: the chat's context is at
/// least 300k, its last turn finished with an answer, two minutes have passed with nothing new, and no background
/// work (a sub-agent the chat started and has not seen finish) is still going. The user types the compaction.
/// Codex's own setting (model_post_turn_compact_threshold_percent = 70) is the backstop past this.
public enum CodexCompactHint {
    public static let at: Int64 = 300_000
    public static let quiet: TimeInterval = 120
    public static let text = "압축 좋음"

    public static func show(turn: TurnStatistics?, context: Int64, liveSubAgents: Int, now: Date) -> Bool {
        guard context >= at, liveSubAgents == 0, let turn, !turn.running, turn.state == "완료",
              let ended = turn.endedAt else { return false }
        return now.timeIntervalSince(ended) >= quiet
    }

    /// The notice takes the ring note's last line (the compaction point); the model's name above it stays.
    public static func apply(_ capsule: CapsuleData, context: Int64, liveSubAgents: Int, now: Date) -> CapsuleData {
        guard show(turn: capsule.turn, context: context, liveSubAgents: liveSubAgents, now: now) else { return capsule }
        var hinted = capsule
        hinted.ringNote = [CodexText.shortModelName(capsule.turn?.model), text, AppText.effortLine(capsule.turn?.reasoningEffort)]
            .compactMap { $0 }.joined(separator: "\n")
        hinted.ringNoteAlert = true
        return hinted
    }
}
