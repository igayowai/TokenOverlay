import Foundation
import Testing
@testable import CodexTokenCore

// Ported from the Windows self-checks OpenAiFreeChecks.cs (OpenCode Go table, WithTables, table rows); the Go answer
// is the one recorded there (pistonex/opencode-go-usage docs/RESEARCH.md, 2026-09-13, reset times set).
@Suite struct GoTableChecks {
    let now = ISO8601DateFormatter().date(from: "2026-11-11T15:30:00Z")!
    var reading: UsageReading {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return UsageReading(windows: [
            LimitWindow(name: "5시간", percent: 0, resetsAt: ISO8601DateFormatter().date(from: "2026-11-11T17:10:00Z")),
            LimitWindow(name: "주간", percent: 4, resetsAt: ISO8601DateFormatter().date(from: "2026-11-12T22:00:00Z")),
            LimitWindow(name: "월간", percent: 100, resetsAt: iso.date(from: "2026-11-21T03:44:20.699Z"), reached: true),
        ], readAt: now)
    }

    @Test func tableRowsAndTitle() {
        let table = GoTable.build(name: "OpenCode Go", reading: reading, checkedAt: now, now: now)
        #expect(table.title == "OpenCode Go · 00:30 조회")
        #expect(table.rows[0] == HistoryRow(when: "5시간", tokens: "0%", seconds: "2시간", rate: "100%", model: "월의 20%",
                                            modelName: "11-12 (목) 02:10", cache: "정상"))
        #expect(table.rows[1] == HistoryRow(when: "주간", tokens: "4%", seconds: "31시간", rate: "96%", model: "월의 50%",
                                            modelName: "11-13 (금) 07:00", cache: "정상"))
        #expect(table.rows[2] == HistoryRow(when: "월간", tokens: "100%", seconds: "9일", rate: "0%", model: "월 한도",
                                            modelName: "11-21 (토) 12:44", cache: "막힘"))
        #expect(table.header == ["", "사용", "초기화까지", "남은 %", "한도", "상태", "초기화 시각"])
    }

    @Test func refusedKeyShowsDashes() {
        var refused = reading
        refused.problem = "키가 맞지 않음"
        let table = GoTable.build(name: "OpenCode Go", reading: refused, checkedAt: now, now: now)
        #expect(table.title == "OpenCode Go · 키가 맞지 않음")
        #expect(table.rows.count == 3 && table.rows.allSatisfy { $0.tokens == "—" })
        #expect(table.rows.map(\.model) == ["월의 20%", "월의 50%", "월 한도"])
    }

    @Test func failedReadKeepsNumbersAndSaysWhen() {
        var failed = reading
        failed.problem = "조회 실패"
        let kept = GoTable.build(name: "OpenCode Go 2", reading: failed, checkedAt: now, now: now)
        #expect(kept.title == "OpenCode Go 2 · 갱신 실패 00:30" && kept.rows[1].tokens == "4%")
        let none = GoTable.build(name: "OpenCode Go", reading: UsageReading(problem: "조회 실패"), checkedAt: now, now: now)
        #expect(none.title == "OpenCode Go · 조회 실패 00:30" && none.rows.allSatisfy { $0.tokens == "—" })
    }

    private static let nonClaudeApps: [HostApp] = [.codex, .openCode, .deepSeekHarness, .antigravity, .paseo]

    private func capsuleLines(app: HostApp, turnCount: Int) -> CapsuleLines {
        var data = CapsuleData(app: app, threadID: "s")
        let turns = (0..<turnCount).map { idx -> TurnStatistics in
            let i = idx + 1
            var turn = TurnStatistics(turnID: "t\(i)", input: Int64(800 + i * 100), output: Int64(100 + i * 10),
                                      cached: 0, seconds: Double(i), state: "완료", running: false, problem: nil)
            turn.model = app == .claude ? "claude-opus-5-5" : "gpt-5.4"
            return turn
        }
        data.turn = turns.first
        data.history = turns.isEmpty ? nil : TurnHistory(turns: turns)
        return TurnPresentation.create(data)
    }

    @Test func claudeGoTablesReplaceTurns() {
        let lines = capsuleLines(app: .claude, turnCount: 1)
        let withoutKey = ListContent.make(lines, go: [])
        #expect(withoutKey?.tables.count == 1 && withoutKey?.title == "최근 턴" && withoutKey?.rowCount == 2)
        let one = GoTable.build(name: "OpenCode Go", reading: reading, checkedAt: now, now: now)
        let withKey = ListContent.make(lines, go: [one])
        #expect(withKey?.tables == [one] && withKey?.title == "OpenCode Go · 00:30 조회")
    }

    @Test func nonClaudeKeepsRecentTurnsBelowGoTables() {
        let one = GoTable.build(name: "OpenCode Go", reading: reading, checkedAt: now, now: now)
        let two = GoTable.build(name: "OpenCode Go 2", reading: reading, checkedAt: now, now: now)
        let week = "이번주 17(토)~ · PC 35% · 다른 곳 0% · 계정 35%\n초기화 11-14 (토) 20:00 · 2일 18시간 남음"

        for app in Self.nonClaudeApps {
            let lines = capsuleLines(app: app, turnCount: 5)
            let turnsTable = HistoryTable(title: lines.historyTitle, header: lines.historyHeader, rows: lines.history)
            #expect(turnsTable.rows.count == 5)

            let singleGo = ListContent.make(lines, go: [one], week: app == .codex ? week : nil)!
            #expect(singleGo.tables == [one, turnsTable])
            #expect(singleGo.title == one.title)
            #expect(!singleGo.titleRow(0) && singleGo.headerRow(0) == 0)
            #expect(singleGo.titleRow(1) && singleGo.tables[1].title == "최근 턴" && singleGo.headerRow(1) == 5)
            #expect(singleGo.tableRows == 11)
            if app == .codex {
                #expect(singleGo.footerRow(0) == 11 && singleGo.footerRow(1) == 13 && singleGo.rowCount == 15)
            } else {
                #expect(singleGo.rowCount == 11)
            }

            let multiGo = ListContent.make(lines, go: [one, two], week: app == .codex ? week : nil)!
            #expect(multiGo.tables == [one, two, turnsTable])
            #expect(multiGo.title == one.title)
            #expect(!multiGo.titleRow(0) && multiGo.headerRow(0) == 0)
            #expect(multiGo.titleRow(1) && multiGo.headerRow(1) == 5)
            #expect(multiGo.titleRow(2) && multiGo.tables[2].title == "최근 턴" && multiGo.headerRow(2) == 10)
            #expect(multiGo.tableRows == 16)
            if app == .codex {
                #expect(multiGo.footerRow(0) == 16 && multiGo.footerRow(1) == 18 && multiGo.rowCount == 20)
            } else {
                #expect(multiGo.rowCount == 16)
            }
        }
    }

    @Test func nonClaudeWithGoAndEmptyHistoryShowsOnlyGoTables() {
        let one = GoTable.build(name: "OpenCode Go", reading: reading, checkedAt: now, now: now)
        for app in Self.nonClaudeApps {
            let lines = capsuleLines(app: app, turnCount: 0)
            #expect(lines.history.isEmpty)
            let list = ListContent.make(lines, go: [one])!
            #expect(list.tables == [one])
            #expect(list.title == one.title)
            #expect(!list.titleRow(0) && list.headerRow(0) == 0 && list.tableRows == 4 && list.rowCount == 4)
        }
    }

    @Test func nonClaudeWithoutGoShowsRecentTurnsFirst() {
        for app in Self.nonClaudeApps {
            let lines = capsuleLines(app: app, turnCount: 5)
            let turnsTable = HistoryTable(title: lines.historyTitle, header: lines.historyHeader, rows: lines.history)
            let list = ListContent.make(lines, go: [])!
            #expect(list.tables == [turnsTable])
            #expect(list.title == "최근 턴")
            #expect(!list.titleRow(0) && list.headerRow(0) == 0 && list.tableRows == 6 && list.rowCount == 6)
        }
    }

    /// OpenAiFreeChecks.cs: one account → table rows 4; two → second header at row 5, 9 rows; three → 5, 10, 14 rows.
    @Test func tableRowsLikeWindows() {
        let one = GoTable.build(name: "OpenCode Go", reading: reading, checkedAt: now, now: now)
        var lines = TurnPresentation.create(nil)
        lines.historyFooter = "이번주 17(토)~ · PC 35% · 다른 곳 0% · 계정 35%\n초기화 11-14 (토) 20:00 · 2일 18시간 남음"
        let single = ListContent.make(lines, go: [one])!
        #expect(!single.titleRow(0) && single.headerRow(0) == 0 && single.tableRows == 4)
        let two = ListContent.make(lines, go: [one, one])!
        #expect(two.titleRow(1) && two.headerRow(1) == 5 && two.tableRows == 9)
        let three = ListContent.make(lines, go: [one, one, one])!
        #expect(three.headerRow(1) == 5 && three.headerRow(2) == 10 && three.tableRows == 14)
        // The weekly bar and reset lines take a second row each (OverlayPresentation.HistoryPanelRows).
        #expect(single.rowCount == 8 && single.footerRow(0) == 4 && single.footerRow(1) == 6)
    }

    @Test func nothingToShow() {
        #expect(ListContent.make(TurnPresentation.create(nil), go: []) == nil)
    }

    @Test func m6LinesStandaloneAndAppendedBelowFooter() throws {
        let m6 = [
            "1h 감사 · 셸 20 · m6조율 6 · 회귀 0",
            "disk0 쓰기 0.4MB/s · disk4 쓰기 1.2MB/s · sccache 대기/미확인",
            "가용 RAM 16.4G · 압박 정상 · 참고 QoS bg 0%",
        ]
        // Standalone M6 lines when no tables, footer, or sessions exist
        let solo = try #require(ListContent.make(TurnPresentation.create(nil), go: [], m6Lines: m6))
        #expect(solo.title == ListContent.m6SectionTitle)
        #expect(!solo.m6Title && solo.m6TopRow == 0 && solo.m6Rows == 3 && solo.rowCount == 3)
        #expect(solo.m6Lines == m6)

        // Appended below tables and footer: gets a section title row
        let one = GoTable.build(name: "OpenCode Go", reading: reading, checkedAt: now, now: now)
        var lines = TurnPresentation.create(nil)
        lines.historyFooter = "이번주 17(토)~ · PC 35% · 다른 곳 0% · 계정 35%\n초기화 11-14 (토) 20:00 · 2일 18시간 남음"
        let base = try #require(ListContent.make(lines, go: [one]))
        #expect(!base.m6Title && base.m6Rows == 0 && base.rowCount == 8)

        let combined = try #require(ListContent.make(lines, go: [one], m6Lines: m6))
        #expect(combined.m6Title)
        #expect(combined.m6TopRow == 8)
        #expect(combined.m6Rows == 4)
        #expect(combined.rowCount == 12)
        #expect(combined.m6Lines == m6)
    }

    @Test func openCodeRecentTurnsFitWithGoAndM6() throws {
        let lines = capsuleLines(app: .openCode, turnCount: 5)
        let table = GoTable.build(name: "OpenCode Go", reading: reading, checkedAt: now, now: now)
        let content = try #require(ListContent.make(lines, go: [table, table, table], m6Lines: ["CPU", "RAM", "디스크"]))
        #expect(content.tables.last?.rows == lines.history && content.headerRow(3) == 15)
        #expect(content.m6TopRow == 21 && content.rowCount == 25)
        for height in [690, 350] {
            let screen = CGRect(x: 0, y: 0, width: 1371, height: height)
            let placed = try #require(ListContent.placeWithM6Fallback(
                content: content, capsule: CGRect(x: 950, y: 10, width: 270, height: 120),
                screen: screen, up: true, measureWidth: { _, pct in CGFloat(700 * pct / 100) }))
            #expect(placed.content.tables.last?.rows == lines.history)
            #expect(placed.content.m6Lines.isEmpty == (height == 350))
            #expect(screen.contains(placed.fit.frame))
        }
    }

    @Test func compactScreenDropsM6LinesSoPrimaryListStillOpensM11() throws {
        // 23 turn rows + 1 header = 24 primary rows; + 1 M6 title + 3 M6 lines = 28 total rows
        let lines = capsuleLines(app: .paseo, turnCount: 23)
        let m6 = [
            "1h Paseo 추정 · 셸 20 · m6조율 6 · 회귀 0",
            "disk0 쓰기 0.4MB/s · disk4 쓰기 1.2MB/s · sccache 대기/미확인",
            "가용 RAM 16.4G · 압박 정상 · 참고 QoS bg 0%",
        ]
        let full = try #require(ListContent.make(lines, go: [], m6Lines: m6))
        #expect(full.rowCount == 28)

        let screen = CGRect(x: 0, y: 0, width: 1200, height: 400)
        let capsule = CGRect(x: 900, y: 20, width: 270, height: 119)
        // At 400pt height, 28 rows do NOT fit even at minimum scale (60%), whereas 24 rows DO fit!
        #expect(ListFit.place(capsule: capsule, screen: screen, rows: full.rowCount, up: true, scale: 100, width: { CGFloat(500 * $0 / 100) }) == nil)

        let placed = try #require(ListContent.placeWithM6Fallback(
            content: full,
            capsule: capsule,
            screen: screen,
            up: true,
            scale: 100,
            measureWidth: { _, pct in CGFloat(500 * pct / 100) }
        ))
        #expect(placed.content.m6Lines.isEmpty, "M6 lines must gracefully drop on 400pt compact screens")
        #expect(placed.content.rowCount == 24)
        #expect(placed.fit.frame.height <= screen.height)
    }
}

// Ported from ClaudeChecks.cs (OverlayContext.CodexAnchor): Codex's bottom right goes top right on the home screen and
// in a window that is not maximized; other choices kept. The Mac stands in for IsZoomed with "fills the screen".
@Suite struct CodexPlacementChecks {
    @Test func anchorRuleLikeWindows() {
        #expect(CodexPlacement.movesToTopRight(chosenBottomRight: true, home: false, maximized: false))
        #expect(!CodexPlacement.movesToTopRight(chosenBottomRight: true, home: false, maximized: true))
        #expect(CodexPlacement.movesToTopRight(chosenBottomRight: true, home: true, maximized: true))
        #expect(!CodexPlacement.movesToTopRight(chosenBottomRight: false, home: false, maximized: false))
        #expect(!CodexPlacement.movesToTopRight(chosenBottomRight: false, home: true, maximized: false))
    }

    /// This Mac on 2026-12-05: screen 1680x945, Codex window 1280x820 at (225, 35) — not maximized.
    @Test func fillsScreen() {
        let visible = CGRect(x: 0, y: 0, width: 1680, height: 912)
        #expect(!CodexPlacement.fills(window: CGRect(x: 225, y: 35, width: 1280, height: 820), visible: visible))
        #expect(CodexPlacement.fills(window: visible, visible: visible))
        #expect(CodexPlacement.fills(window: CGRect(x: 0, y: 0, width: 1680, height: 945), visible: visible)) // full screen
        #expect(!CodexPlacement.fills(window: CGRect(x: 0, y: 0, width: 840, height: 912), visible: visible)) // left half
    }
}
