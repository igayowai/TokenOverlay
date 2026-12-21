import Foundation

/// Windows WeeklyUsage.cs / CodexWeekly.cs `resumed = active && !_wasActive`: coming back from a pause, the reader asks
/// at once instead of waiting out the idle wait it set while nobody worked (20 min for Claude, 10 for Codex), so what
/// was spent elsewhere meanwhile shows when the user is back (user, 2026-12-05: "왜 업데이트가 늦는것같지").
public struct ResumeWatch: Sendable {
    private var wasActive = false
    public init() {}

    /// True once, on the tick where `active` turns on.
    public mutating func resumed(_ active: Bool) -> Bool {
        defer { wasActive = active }
        return active && !wasActive
    }
}
