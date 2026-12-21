import CoreGraphics
import Foundation

/// One table of the Ctrl list: its title (the panel's own title when it is the first), column header and rows
/// (Windows FreeTokenTable).
public struct HistoryTable: Equatable, Sendable {
    public var title: String
    public var header: [String]
    public var rows: [HistoryRow]
    public init(title: String, header: [String], rows: [HistoryRow]) { self.title = title; self.header = header; self.rows = rows }
}

/// An OpenCode Go account's table (OpenCodeGo.cs Build): 5시간, 주간, 월간 with share used, time to the reset, share
/// left, the window's limit as a share of the month's, whether it is reached, and the reset in KST.
public enum GoTable {
    public static let header = ["", "사용", "초기화까지", "남은 %", "한도", "상태", "초기화 시각"]
    /// A window whose limit is reached; such a row is drawn on red.
    public static let blocked = "막힘"
    static let windows: [(name: String, limit: String)] = [("5시간", "월의 20%"), ("주간", "월의 50%"), ("월간", "월 한도")]
    /// Answers that leave no numbers (Windows builds those tables with dashes).
    static let refusals = ["키가 맞지 않음", "구독 확인 안 됨"]

    /// - Parameters:
    ///   - reading: the last numbers kept, with the latest problem if the last ask failed.
    ///   - checkedAt: when it was last asked (the title's time).
    public static func build(name: String, reading: UsageReading, checkedAt: Date, now: Date) -> HistoryTable {
        let refused = reading.problem.map(refusals.contains) ?? false
        let shown = refused ? [] : reading.windows
        let when = UsageFormat.clock(checkedAt)
        let title: String
        if let problem = reading.problem {
            title = name + " · " + (refused ? problem : (reading.windows.isEmpty ? "조회 실패 " : "갱신 실패 ") + when)
        } else {
            title = name + " · " + when + " 조회"
        }
        let rows = windows.map { window -> HistoryRow in
            guard let w = shown.first(where: { $0.name == window.name }) else {
                return HistoryRow(when: window.name, tokens: "—", seconds: "—", rate: "—", model: window.limit,
                                  modelName: "—", cache: "—")
            }
            let percent = min(max(w.percent, 0), 100)
            return HistoryRow(when: w.name, tokens: "\(percent)%",
                              seconds: w.resetsAt.map { UsageFormat.until($0.timeIntervalSince(now)) } ?? "—",
                              rate: "\(100 - percent)%", model: window.limit,
                              modelName: w.resetsAt.map(UsageFormat.resetTime) ?? "—",
                              cache: w.reached ? blocked : "정상")
        }
        return HistoryTable(title: title, header: header, rows: rows)
    }
}

/// What the Ctrl list shows for one capsule (OverlayPresentation History/GoTables/HistoryFooterLines).
/// Top to bottom: the tables (OpenCode Go tables first when present; Claude drops recent turns when Go tables exist,
/// while Codex, OpenCode, DeepSeek Harness, Antigravity, and Paseo keep recent turns below Go tables; without Go keys
/// all apps show recent turns first), then the Claude cache sessions (Claude's list while the plugin runs on this Mac;
/// user, 2026-11-11: "사용량이랑 캐시세션 위에다가 최근턴을 붙여줘"), then the footer. A week line and a reset line take
/// two rows each (the bar, the time line; OverlayPresentation.HistoryPanelRows).
public struct ListContent: Equatable, Sendable {
    /// Top first. The first table's title is the panel's (`titleRow` false); each table under another has a title row.
    public var tables: [HistoryTable]
    public var footerLines: [String]
    public var title: String
    /// The "Claude 캐시 세션" rows (OverlayPresentation.Sessions): nil leaves them out, empty says "핑할 세션 없음".
    public var sessions: [ClaudeCacheSessionRow]?
    /// M6 Local Compute Monitor detail lines shown below the footer on Ctrl hover.
    public var m6Lines: [String] = []

    public static let sessionsTitle = "Claude 캐시 세션"
    public static let m6SectionTitle = "M6 로컬 최적화 모니터"

    public init(tables: [HistoryTable], footerLines: [String], title: String, sessions: [ClaudeCacheSessionRow]? = nil,
                m6Lines: [String] = []) {
        self.tables = tables; self.footerLines = footerLines; self.title = title; self.sessions = sessions; self.m6Lines = m6Lines
    }

    /// Builds the Ctrl list with `go` tables first, then appends recent turns when `lines.history` is non-empty and
    /// either no Go tables exist (all apps show recent turns first) or `lines.app != .claude` (Codex, OpenCode,
    /// DeepSeek Harness, Antigravity, and Paseo keep recent turns below Go tables; Claude drops recent turns when Go
    /// tables exist).
    /// - Parameters:
    ///   - week: the app's week lines (`WeeklyLines.footer`), under the capsule's own footer (the cache line).
    ///   - sessions: Claude's cache sessions (`CacheBridgeLink.sessionRows`); nil for the other apps, and for Claude
    ///     while the plugin runs in no session on this Mac.
    ///   - m6Lines: optional M6 monitor detail lines appended below the footer.
    public static func make(_ lines: CapsuleLines, go: [HistoryTable], week: String? = nil,
                            sessions: [ClaudeCacheSessionRow]? = nil, m6Lines: [String] = []) -> ListContent? {
        var tables = go
        if !lines.history.isEmpty && (go.isEmpty || lines.app != .claude) {
            tables.append(HistoryTable(title: lines.historyTitle, header: lines.historyHeader, rows: lines.history))
        }
        let footer = lines.historyFooterLines + OverlayFormat.footerLines(week)
        guard !tables.isEmpty || !footer.isEmpty || sessions != nil || !m6Lines.isEmpty else { return nil }
        let title = tables.first?.title ?? (sessions != nil ? sessionsTitle : (!footer.isEmpty ? "주간 사용량" : m6SectionTitle))
        return ListContent(tables: tables, footerLines: footer, title: title, sessions: sessions, m6Lines: m6Lines)
    }

    /// Table i gets a title row of its own when a table is above it.
    public func titleRow(_ index: Int) -> Bool { index > 0 }
    /// The row of table i's column header (rows counted from the first under the panel title).
    public func headerRow(_ index: Int) -> Int {
        var row = 0
        for i in 0..<index { row += (titleRow(i) ? 1 : 0) + tables[i].rows.count + 1 }
        return row + (titleRow(index) ? 1 : 0)
    }
    public var tableRows: Int { tables.isEmpty ? 0 : headerRow(tables.count - 1) + tables[tables.count - 1].rows.count + 1 }
    /// Under a table the sessions get a title row of their own, since the panel's title then names the table.
    public var sessionTitle: Bool { sessions != nil && !tables.isEmpty }
    /// The first session row.
    public var sessionsTopRow: Int { tableRows + (sessionTitle ? 1 : 0) }
    /// One row per session, or one for the line saying there are none; none without sessions.
    public var sessionRows: Int { sessions.map { max(1, $0.count) } ?? 0 }
    /// The first row of footer line i (rows counted as for `headerRow`).
    public func footerRow(_ index: Int) -> Int {
        sessionsTopRow + sessionRows + footerLines.prefix(index).reduce(0) { $0 + WeeklySplit.rows($1) }
    }
    /// The row of the week's login line ("… · 눌러서 다시 로그인"); a click anywhere on its text opens the sign-in.
    public var loginRow: Int? { footerLines.firstIndex(where: WeeklySplit.isLogin).map(footerRow) }
    /// Under other sections, M6 detail lines get a section title row of their own.
    public var m6Title: Bool { !m6Lines.isEmpty && (!tables.isEmpty || !footerLines.isEmpty || sessions != nil) }
    /// First row of the M6 section, right after `footerLines`.
    public var m6TopRow: Int { footerRow(footerLines.count) }
    /// Number of rows occupied by the M6 section (title row when needed + detail lines).
    public var m6Rows: Int { m6Lines.isEmpty ? 0 : (m6Title ? 1 : 0) + m6Lines.count }
    public var rowCount: Int { footerRow(footerLines.count) + m6Rows }

    /// M11: Places the Ctrl list with graceful M6 degradation on compact screens.
    /// If the full list including `m6Lines` does not fit, retries with `m6Lines` dropped so primary
    /// tables, sessions, and weekly footer stay accessible.
    public static func placeWithM6Fallback(
        content: ListContent,
        capsule: CGRect,
        screen: CGRect,
        up: Bool,
        scale: Int = 100,
        measureWidth: (ListContent, Int) -> CGFloat
    ) -> (content: ListContent, fit: ListFit)? {
        if let fit = ListFit.place(capsule: capsule, screen: screen, rows: content.rowCount, up: up, scale: scale,
                                   width: { measureWidth(content, $0) }) {
            return (content, fit)
        }
        guard !content.m6Lines.isEmpty else { return nil }
        var fallback = content
        fallback.m6Lines = []
        guard fallback.rowCount > 0 else { return nil }
        guard let fit = ListFit.place(capsule: capsule, screen: screen, rows: fallback.rowCount, up: up, scale: scale,
                                      width: { measureWidth(fallback, $0) }) else {
            return nil
        }
        return (fallback, fit)
    }
}
