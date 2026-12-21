import AppKit
import CodexTokenCore

/// Drafts of the "Claude 캐시 세션" rows (Windows AutoCapsuleChecks cache-list-dark/light/empty): the Claude Ctrl list
/// with its recent turns, the sessions under them and the week, and the sessions window. Made-up rows; reads nothing.
extension CapsuleSamples {
    /// Windows' draft rows: every state a row's buttons can be in.
    static let sessionRows: [ClaudeCacheSessionRow] = [
        .init(id: "00000000-0000-0000-0000-000000000001", name: "오버레이 캐시 알림", left: "7분 남음 · 351K", soon: true,
              state: "18:12 자동 압축 예정", canPing: true, keeping: false, canKeep: true, canCompact: true),
        .init(id: "00000000-0000-0000-0000-000000000002", name: "블로그 글 퇴고", left: "24분 남음 · 212K", soon: false,
              state: "17:21 자동 핑함 · 다음 18:11 · 유지 ~01:21", canPing: true, keeping: true, canKeep: true, canCompact: true),
        .init(id: "00000000-0000-0000-0000-000000000006", name: "보고서 정리", left: "33분 남음 · 287K", soon: false,
              state: ClaudeCachePings.armText, canPing: true, keeping: false, canKeep: true, canCompact: true, arming: true),
        .init(id: "00000000-0000-0000-0000-000000000007", name: "코드 리뷰", left: "38분 남음 · 176K", soon: false,
              state: "압축 요청함…", canPing: true, keeping: false, canKeep: true, canCompact: false),
        .init(id: "00000000-0000-0000-0000-000000000003", name: "dsh-worker", left: "41분 남음 · 168K", soon: false,
              state: "핑 보내는 중…", canPing: false, keeping: false, canKeep: true, canCompact: true),
        .init(id: "00000000-0000-0000-0000-000000000005", name: "어제 연 세션", left: "45분 남음 · 240K", soon: false,
              state: ClaudeCachePings.updateText, canPing: true, keeping: false, canKeep: false),
        .init(id: "00000000-0000-0000-0000-000000000004", name: "터미널 세션", left: "48분 남음 · 190K", soon: false,
              state: "확장 없음", canPing: false),
    ]

    /// `<prefix>list` (turns, sessions, week), `<prefix>list-empty` ("핑할 세션 없음") and `<prefix>list-login` (two
    /// sessions, the week stale with its red login line), each drawn dark and light by `renderList`.
    static func sessionLists(prefix: String, now: Date = Date()) -> [(name: String, lines: CapsuleLines, list: ListContent)] {
        let reset = Date(timeIntervalSince1970: ((now.timeIntervalSince1970 + 4 * 86400 + 3 * 3600) / 3600).rounded(.down) * 3600)
        func week(_ percent: Int, problem: String? = nil, readAt: Date? = nil) -> String? {
            WeeklyLines.footer(UsageReading(windows: [LimitWindow(name: "주간", percent: percent, resetsAt: reset)], problem: problem,
                                            readAt: readAt ?? now), staleWhenFailing: true, now: now)
        }
        let claude = turnList.lines
        func list(_ footer: String?, _ rows: [ClaudeCacheSessionRow]) -> ListContent {
            ListContent.make(claude, go: [], week: footer, sessions: rows)!
        }
        return [
            ("\(prefix)list", claude, list(week(38), sessionRows)),
            ("\(prefix)list-empty", claude, list(week(38), [])),
            ("\(prefix)list-login", claude, list(week(47, problem: ClaudeUsage.expired, readAt: now.addingTimeInterval(-7200)),
                                                 Array(sessionRows.prefix(2)))),
        ]
    }

    /// The window with the same rows and empty, dark and light: `<prefix>window-dark.png` and so on.
    static func renderSessionsWindow(prefix: String, to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (theme, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            CacheSessionsWindow.renderDraft(rows: sessionRows, appearance: appearance,
                                            to: folder.appendingPathComponent("\(prefix)window-\(theme).png"))
            CacheSessionsWindow.renderDraft(rows: [], appearance: appearance,
                                            to: folder.appendingPathComponent("\(prefix)window-empty-\(theme).png"))
        }
    }
}
