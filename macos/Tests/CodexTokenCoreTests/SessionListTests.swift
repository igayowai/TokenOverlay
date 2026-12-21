import CoreGraphics
import Foundation
import Testing
@testable import CodexTokenCore

// Ported from the Windows self-checks AutoCapsuleChecks.cs ("cache list (…): one row per session (or the line saying
// none) above the footer, 압축, 유지 then 핑 inside the panel"; "핑, 유지 and 압축 act on their own session, a greyed one
// does nothing, none pins the list"; "login line (…): a click on it asks for the sign-in, a click on the bar does not")
// and ClaudeChecks.cs:620 ("login: the sign-in window runs Claude Code's own browser sign-in, path quoted"), with the
// rows of the Windows draft.
@Suite struct SessionListChecks {
    static let rows: [ClaudeCacheSessionRow] = [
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
    static let footer = "캐시 유지 · 60분 남음 · 세션 캐시 읽기 99%\n이번주 17(토)~ · PC 26% · LAPTOP-1 6% · 랩탑 3% · 다른 곳 0% · 계정 35%\n초기화 10-31 (토) 20:00 · 6일 2시간 남음"

    /// One recent turn (its column header and row), as the Windows check's list.
    static var oneTurn: CapsuleLines {
        var data = CapsuleData(app: .claude, threadID: "s")
        var turn = TurnStatistics(turnID: "t", input: 4_720_000, output: 9_820, cached: 0, seconds: 251, state: "완료", running: false, problem: nil)
        turn.model = "claude-opus-5-5"
        data.turn = turn
        data.history = TurnHistory(turns: [turn])
        return TurnPresentation.create(data)
    }

    /// A stand-in for the fonts: 8 points a character in the label font, 9 in the value font.
    static func measure(_ text: String, _ font: SessionFont) -> Double { Double(text.count) * (font == .label ? 8 : 9) }

    @Test func sessionsUnderTheTurnsAboveTheFooter() throws {
        for shown in [Self.rows, []] {
            let list = try #require(ListContent.make(Self.oneTurn, go: [], week: Self.footer, sessions: shown))
            #expect(list.title == "최근 턴" && list.sessionTitle)
            #expect(list.sessionsTopRow == 3)
            #expect(list.rowCount == 3 + max(1, shown.count) + 5)
            #expect(list.footerRow(0) == list.sessionsTopRow + max(1, shown.count))
        }
        // No sessions: the list as before; no table: the sessions take the panel's title and no title row of their own.
        let plain = try #require(ListContent.make(Self.oneTurn, go: [], week: Self.footer))
        #expect(plain.sessionRows == 0 && plain.sessionsTopRow == plain.tableRows && plain.rowCount == 2 + 5)
        var bare = Self.oneTurn
        bare.history = []
        bare.historyFooter = nil
        let alone = try #require(ListContent.make(bare, go: [], sessions: []))
        #expect(alone.title == ListContent.sessionsTitle && !alone.sessionTitle && alone.sessionsTopRow == 0 && alone.rowCount == 1)
        #expect(ListContent.make(bare, go: []) == nil)
    }

    @Test func buttonsCompactKeepPingInsideThePanel() throws {
        let list = try #require(ListContent.make(Self.oneTurn, go: [], week: Self.footer, sessions: Self.rows))
        let rowHeight = 30.0, padding = 14.0, valueHeight = 19.0
        let columns = SessionList.columns(Self.rows, valueHeight: valueHeight, measure: Self.measure)
        let width = SessionList.width(Self.rows, valueHeight: valueHeight, measure: Self.measure) + 2 * padding
        let height = 54 + Double(list.rowCount) * rowHeight
        let panel = CGRect(x: 0, y: 0, width: width, height: height)
        let top = height - padding - rowHeight * Double(list.rowCount)
        let sessionsTop = top + Double(list.sessionsTopRow) * rowHeight
        let buttons = SessionList.buttons(Self.rows, columns: columns, right: width - padding, top: sessionsTop, rowHeight: rowHeight)
        #expect(buttons.count == 3 * Self.rows.count)
        #expect(buttons.allSatisfy { panel.contains($0.rect) && $0.rect.minY >= sessionsTop })
        for (index, row) in stride(from: 0, to: buttons.count, by: 3).map({ Array(buttons[$0..<$0 + 3]) }).enumerated() {
            #expect(row.map(\.kind) == [.compact, .keep, .ping])
            #expect(row[0].rect.maxX < row[1].rect.minX && row[1].rect.maxX < row[2].rect.minX)
            #expect(row.allSatisfy { $0.id == Self.rows[index].id })
            // The buttons stay right of the state text.
            #expect(row[0].rect.minX >= padding + columns.name + columns.left + columns.state + 2 * columns.gap)
        }
        // 유지 filled while on, 압축 while armed.
        #expect(buttons.filter(\.filled).map { "\($0.id.suffix(1))\($0.kind.title)" } == ["2유지", "6압축"])
        // None: the panel is as wide as the line saying so.
        #expect(SessionList.width([], valueHeight: valueHeight, measure: Self.measure) == Self.measure(ClaudeCachePings.noneText, .label) + 4)
    }

    @Test func eachButtonActsOnItsOwnSessionAGreyedOneDoesNothing() {
        let columns = SessionList.columns(Self.rows, valueHeight: 19, measure: Self.measure)
        let buttons = SessionList.buttons(Self.rows, columns: columns, right: 900, top: 100, rowHeight: 30)
        var pinged: [String] = [], kept: [String] = [], compacted: [String] = [], other = 0
        for button in buttons {
            switch ListClick.at(CGPoint(x: button.rect.midX, y: button.rect.midY), buttons: buttons, loginLine: nil) {
            case .session(let id, .ping): pinged.append(id)
            case .session(let id, .keep): kept.append(id)
            case .session(let id, .compact): compacted.append(id)
            case .nothing: break
            case .login, .other: other += 1
            }
        }
        #expect(pinged == Self.rows.filter(\.canPing).map(\.id))
        #expect(kept == Self.rows.filter(\.canKeep).map(\.id))
        #expect(compacted == Self.rows.filter(\.canCompact).map(\.id))
        // None pins the list (a pin is the list's own click, `.other`).
        #expect(other == 0)
        #expect(ListClick.at(CGPoint(x: 20, y: 110), buttons: buttons, loginLine: nil) == .other)
    }

    @Test func loginLineClickOpensSignInBarDoesNot() throws {
        let stale = "이번주 31(토)~ · 계정 58%\n초기화 11-07 (토) 20:00 · 1일 15시간 남음\n11-05 02:49 이후 갱신 안 됨 · " + WeeklySplit.loginAction
        let list = try #require(ListContent.make(Self.oneTurn, go: [], week: stale, sessions: Array(Self.rows.prefix(2))))
        // The login line is the panel's last row.
        let row = try #require(list.loginRow)
        #expect(row == list.rowCount - 1)
        let rowHeight = 30.0, top = 40.0
        let line = CGRect(x: 14, y: top + Double(row) * rowHeight, width: 300, height: rowHeight)
        #expect(ListClick.at(CGPoint(x: 14 + rowHeight, y: line.midY), buttons: [], loginLine: line) == .login)
        #expect(ListClick.at(CGPoint(x: 14 + rowHeight, y: line.midY - 4 * rowHeight), buttons: [], loginLine: line) == .other)
        #expect(ListContent.make(Self.oneTurn, go: [], week: Self.footer)?.loginRow == nil)
    }
}

@Suite struct ClaudeLoginChecks {
    @Test func signInRunsClaudeCodesOwnBrowserSignInPathQuoted() {
        let folder = URL(fileURLWithPath: "/Users/a b/Library/Application Support/TokenOverlay/renew")
        let script = ClaudeLogin.script(cli: "/Users/a b/Library/Application Support/Claude/claude-code/2.1/x/claude.app/Contents/MacOS/claude",
                                        folder: folder)
        #expect(script.hasPrefix("#!/bin/zsh\n"))
        #expect(script.contains("'/Users/a b/Library/Application Support/Claude/claude-code/2.1/x/claude.app/Contents/MacOS/claude' auth login --claudeai"))
        #expect(script.contains("cd '/Users/a b/Library/Application Support/TokenOverlay/renew' || exit 1"))
        #expect(script.contains(ClaudeLogin.quote(ClaudeLogin.intro)))
        #expect(ClaudeLogin.quote("it's") == "'it'\\''s'")
        #expect(ClaudeLogin.openArguments(script: URL(fileURLWithPath: "/tmp/x.command")) == ["-a", "Terminal", "/tmp/x.command"])
    }

    @Test func scriptWrittenExecutableInTheEmptyFolderThenOpened() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("login-\(UUID().uuidString)/renew", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        var opened: [URL] = []
        #expect(ClaudeLogin.open(cli: "/opt/claude", folder: folder) { opened.append($0) })
        let file = folder.appendingPathComponent(ClaudeLogin.scriptName)
        #expect(opened == [file])
        #expect(FileManager.default.isExecutableFile(atPath: file.path))
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
        #expect(try String(contentsOf: file, encoding: .utf8).contains("'/opt/claude' auth login --claudeai"))
        // No Claude Code: nothing written or opened (the app then shows the Windows notice).
        var none = 0
        #expect(!ClaudeLogin.open(cli: nil, folder: folder) { _ in none += 1 })
        #expect(none == 0)
        // A failed open says so.
        #expect(!ClaudeLogin.open(cli: "/opt/claude", folder: folder) { _ in throw CocoaError(.executableLoad) })
        #expect(ClaudeLogin.notFound == "Claude 앱에 포함된 Claude Code를 찾지 못했음. Claude 데스크톱 앱의 Code 탭을 한 번 연 뒤 다시 시도.")
    }

    @Test func atMostOneSignInWindowEveryTenSeconds() {
        var gate = ClaudeLogin.Gate()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let taken = [0, 9.9, 10, 15].map { gate.take(now: start.addingTimeInterval($0)) }
        #expect(taken == [true, false, true, false])
    }
}

@Suite("Claude 로그인… menu item")
struct ClaudeLoginMenuTests {
    @Test func offeredOnlyWithoutALogin() {
        #expect(ClaudeLogin.offered(lastProblem: ClaudeUsage.noLogin))
        #expect(ClaudeLogin.offered(lastProblem: ClaudeUsage.fetch(now: Date(), credentials: { nil }).problem))
        #expect(!ClaudeLogin.offered(lastProblem: nil), "a reading came: logged in")
        #expect(!ClaudeLogin.offered(lastProblem: "로그인 정보 형식 오류"))
        #expect(ClaudeUsage.noLogin.contains("'Claude 로그인…'"), "the line says where to sign in, as Windows' NoLogin")
    }
}
