import Foundation
import Testing
@testable import CodexTokenCore

// Ported from the Windows self-checks on the week section of the Ctrl list: ClaudeChecks.cs (week line, reset line,
// stale and login lines, panel rows), AutoCapsuleChecks.cs (week's time line, Codex's credits, widths), AccountChecks.cs
// (another account's week) and TurnChecks.cs (Codex reset credits).
@Suite struct WeekSectionChecks {
    let seoul = TimeZone(identifier: "Asia/Seoul")!
    let utc = TimeZone(identifier: "UTC")!
    func clock(_ text: String) -> Date {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = text.contains(".") ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return iso.date(from: text)!
    }
    var resetAt: Date { clock("2026-10-17T10:59:59.566+00:00") }

    /// A list with one recent turn (its column header and row) and the given footer.
    func list(_ footer: String?) -> ListContent? {
        var data = CapsuleData(app: .claude, threadID: "s")
        let turn = TurnStatistics(turnID: "t", input: 900, output: 100, cached: 0, seconds: 1, state: "완료", running: false, problem: nil)
        data.turn = turn
        data.history = TurnHistory(turns: [turn])
        data.historyFooter = footer
        return ListContent.make(TurnPresentation.create(data), go: [])
    }
    var weekLine: String { WeeklyLines.line(start: clock("2026-10-17T11:00:00Z"), account: 38, mine: 31, zone: seoul) }

    @Test func sinceIsDayAndWeekday() {
        #expect(WeeklySplit.since(clock("2026-10-09T11:00:00+00:00"), zone: seoul) == "9(금)")
        #expect(WeeklySplit.since(clock("2026-10-04T15:30:00+00:00"), zone: seoul) == "5(월)")
    }

    @Test func resetLine() {
        #expect(WeeklyLines.resetLine(resetAt, now: clock("2026-10-12T12:00:00+00:00"), zone: seoul) == "초기화 10-17 (토) 20:00 · 4일 23시간 남음")
        // Hours and minutes on the last day.
        #expect(WeeklyLines.resetLine(resetAt, now: clock("2026-10-17T05:30:00+00:00"), zone: seoul) == "초기화 10-17 (토) 20:00 · 5시간 30분 남음")
        #expect(WeeklyLines.resetLine(resetAt, now: clock("2026-10-17T10:50:00+00:00"), zone: seoul) == "초기화 10-17 (토) 20:00 · 10분 남음")
        // A stored time that has passed moves on by whole weeks and is marked as an estimate.
        #expect(WeeklyLines.resetLine(resetAt, now: clock("2026-10-17T12:00:00+00:00"), zone: seoul) == "초기화 10-24 (토) 20:00 (추정) · 6일 23시간 남음")
        #expect(WeeklyLines.resetLine(resetAt, now: clock("2026-11-01T00:00:00+00:00"), zone: seoul).hasPrefix("초기화 11-07 (토) 20:00 (추정)"))
    }

    /// AutoCapsuleChecks: the reset line gives how long is left and the share of the week gone by.
    @Test func resetReadsBackForTheTimeLine() throws {
        let r1 = try #require(WeeklySplit.parseReset("초기화 10-31 (토) 20:00 · 4일 15시간 남음"))
        #expect(r1.when == "초기화 10-31 (토) 20:00" && r1.left == "4일 15시간 남음" && abs(r1.elapsed - (1 - Double(4 * 24 + 15) / 168)) < 1e-9)
        let r2 = try #require(WeeklySplit.parseReset("초기화 10-31 (토) 20:00 (추정) · 3시간 20분 남음"))
        #expect(r2.when == "초기화 10-31 (토) 20:00 (추정)" && abs(r2.elapsed - (1 - 200.0 / 10080)) < 1e-9)
        #expect((WeeklySplit.parseReset("초기화 10-31 (토) 20:00 · 5분 남음")?.elapsed ?? 0) > 0.99)
        let codex = try #require(WeeklySplit.parseReset("초기화 11-02 (월) 09:14 · 4일 15시간 남음 · 리셋 크레딧 2개"))
        #expect(codex.left == "4일 15시간 남음" && codex.extra == " · 리셋 크레딧 2개")
        #expect(WeeklySplit.parseReset("초기화 10-31 (토) 20:00 · 4일 15시간 남음 · 다른 것") == nil)
        #expect(WeeklySplit.parseReset("캐시 유지 · 60분 남음 · 세션 캐시 읽기 99%") == nil)
        #expect(WeeklySplit.parseReset(WeeklyLines.resetLine(clock("2026-10-31T11:00:00Z"), now: clock("2026-10-27T10:00:00Z")))?.left == "4일 1시간 남음")
        #expect(WeeklySplit.elapsedText(r1) == "34%")
    }

    /// The weekly line reads back into its shares (one device, two devices); other footer lines are left as text.
    @Test func weekLineReadsBack() throws {
        let week = try #require(WeeklySplit.parseLine(weekLine))
        #expect(week.account == 38 && week.parts == [.init("나", 31), .init("다른 곳", 7)] && week.since.hasSuffix("~"))
        let shared = WeeklyLines.line(start: clock("2026-10-17T11:00:00Z"), account: 38, mine: 31, thisPcOnly: 22)
        #expect(WeeklySplit.parseLine(shared)?.parts == [.init("나1", 22), .init("나2", 9), .init("다른 곳", 7)])
        #expect(WeeklySplit.parseLine("초기화 10-24 (토) 20:00 · 3일 22시간 남음") == nil)
        #expect(WeeklySplit.parseLine("캐시 유지 · 58분 남음") == nil)
        // This PC and the other device as the device manager names them, and still read back.
        let named = WeeklyLines.line(start: clock("2026-10-17T11:00:00Z"), account: 38, mine: 31, thisPcOnly: 22,
                                     names: .init("PC", "랩탑 · 2"))
        #expect(named.hasSuffix("~ · PC 22% · 랩탑 - 2 9% · 다른 곳 7% · 계정 38%"))
        #expect(WeeklySplit.parseLine(named)?.parts == [.init("PC", 22), .init("랩탑 - 2", 9), .init("다른 곳", 7)])
        #expect(WeeklySplit.lineName("아주아주아주아주아주긴기기이름입니다") == "아주아주아주아주아주긴기기이름…")
    }

    /// ClaudeChecks "weekly people": the line marks other people for the bar; a device name cannot pass for one.
    @Test func peopleOnTheLine() throws {
        let start = Date(timeIntervalSince1970: 0)
        let person = WeeklyLines.line(start: start, account: 38, mine: 10, people: [("친구1", 20)])
        #expect(person.hasSuffix("~ · 나 10% · @친구1 20% · 다른 곳 8% · 계정 38%"))
        let read = try #require(WeeklySplit.parseLine(person))
        #expect(read.account == 38 && read.people == 1 && read.parts == [.init("나", 10), .init("친구1", 20), .init("다른 곳", 8)])
        let two = WeeklyLines.line(start: start, account: 38, mine: 31, thisPcOnly: 22, names: .init("PC", "@랩탑"),
                                   people: [("친구1", 5), ("친구2", 1)])
        let both = try #require(WeeklySplit.parseLine(two))
        #expect(both.people == 2 && both.parts == [.init("PC", 22), .init("랩탑", 9), .init("친구1", 5), .init("친구2", 1), .init("다른 곳", 1)])
    }

    /// AccountChecks: another account's week leads with its name; while not known, a plain line says so.
    @Test func anotherAccountsWeek() throws {
        let plain = "이번주 5(목)~ · 나 3% · 다른 곳 1% · 계정 4%"
        let named = try #require(WeeklySplit.parseLine(WeeklySplit.named("동생", plain)))
        #expect(named.who == "동생" && named.account == 4 && named.since == "5(목)~" && named.parts.first == .init("이 PC", 3))
        #expect(WeeklySplit.parseLine(plain)?.who == nil)
        #expect(WeeklySplit.parseLine(WeeklySplit.unknown("동생", app: "Codex")) == nil)
    }

    @Test func staleAndLoginLines() {
        #expect(WeeklyLines.staleLine(last: Date(timeIntervalSince1970: 0), status: "사용량 조회 거절 (HTTP 401)", zone: utc)
                == "01-01 00:00 이후 갱신 안 됨 · 조회 실패")
        let gone = WeeklyLines.staleLine(last: clock("2026-11-04T17:49:00Z"), status: ClaudeUsage.noLogin, zone: seoul)
        #expect(gone == "11-05 02:49 이후 갱신 안 됨 · 눌러서 다시 로그인")
        #expect(WeeklySplit.isStale(gone) && WeeklySplit.isLogin(gone) && !WeeklySplit.isStale(weekLine) && !WeeklySplit.isLogin(weekLine))
        let now = clock("2026-11-06T05:00:00+09:00")
        #expect(WeeklyLines.loginLine(end: now.addingTimeInterval(2 * 86400 + 5 * 3600 + 60), now: now) == "로그인 2일 5시간 후 만료 · 눌러서 다시 로그인")
        #expect(WeeklyLines.loginLine(end: now.addingTimeInterval(90 * 60), now: now) == "로그인 1시간 30분 후 만료 · 눌러서 다시 로그인")
        #expect(WeeklyLines.loginLine(end: now.addingTimeInterval(-60), now: now) == "로그인 만료됨 · 눌러서 다시 로그인")
        let login = WeeklyLines.loginLine(end: now.addingTimeInterval(3600), now: now)
        #expect(WeeklySplit.isLogin(login) && !WeeklySplit.isStale(login))
    }

    /// "list panel gives each footer line its own row"; "the weekly bar takes a row of its own under its line";
    /// "weekly: the footer takes two more panel rows (its line and its bar) only when present".
    @Test func panelRowsLikeWindows() {
        #expect(list("a\nb")?.rowCount == 4 && list("a")?.rowCount == 3 && list(nil)?.rowCount == 2)
        #expect(list("캐시 유지 · 58분 남음\n" + weekLine)?.rowCount == 1 + 1 + 2 + 1)
        #expect(list(weekLine)?.rowCount == 4)
        // Bar 2 rows, reset 2 rows, the stale line 1 (the Windows draft's footer: cache, week, reset, stale).
        let stale = "캐시 유지 · 60분 남음 · 세션 캐시 읽기 99%\n이번주 31(토)~ · PC 47% · LAPTOP-1 0% · 다른 곳 0% · 계정 47%\n"
            + "초기화 11-07 (토) 20:00 · 1일 15시간 남음\n11-05 02:49 이후 갱신 안 됨 · 눌러서 다시 로그인"
        let full = list(stale)
        #expect(full?.rowCount == 2 + 1 + 2 + 2 + 1 && full?.footerRow(1) == 3 && full?.footerRow(2) == 5 && full?.footerRow(3) == 7)
        // Chat not known yet: the list holds only the week, with no column header.
        let waiting = ListContent.make(TurnPresentation.create(nil), go: [], week: weekLine)
        #expect(waiting?.tables.isEmpty == true && waiting?.rowCount == 2 && waiting?.title == "주간 사용량")
    }

    /// Widths with a stand-in for the fonts (8 per character, bold 9, the login action 10).
    func width(_ line: String) -> Double {
        WeeklySplit.width(line, lineHeight: 16) { text, font in
            Double(text.count) * (font == .label ? 8 : font == .bold ? 9 : 10)
        }
    }

    @Test func widthsLikeWindows() {
        // Another account's week: the same rows, the panel wide enough for the name.
        let plain = "이번주 31(토)~ · 나 5% · 다른 곳 20% · 계정 25%"
        let named = WeeklySplit.named("동생", plain)
        #expect(list(named)?.rowCount == list(plain)?.rowCount && width(named) > width(plain))
        // Codex: the reset line with its credits gets the time line too, the panel wide enough for them.
        let codex = "세션 캐시 읽기 96%\n이번주 26(월)~ · PC 3% · LAPTOP-1 1% · 다른 곳 51% · 계정 55%\n초기화 11-02 (월) 09:14 · 4일 15시간 남음 · 리셋 크레딧 2개"
        let without = codex.replacingOccurrences(of: " · 리셋 크레딧 2개", with: "")
        #expect(list(codex)?.rowCount == list(without)?.rowCount)
        #expect(width("초기화 11-02 (월) 09:14 · 4일 15시간 남음 · 리셋 크레딧 2개") > width("초기화 11-02 (월) 09:14 · 4일 15시간 남음"))
        // The reset line leaves room for "경과 100%"; the login line for its larger action.
        #expect(width("초기화 11-02 (월) 09:14 · 4일 15시간 남음") > Double("초기화 11-02 (월) 09:14 · 4일 15시간 남음".count) * 8)
        let login = "로그인 2일 5시간 후 만료 · 눌러서 다시 로그인"
        #expect(width(login) > Double(login.count) * 8 && width("캐시 유지 · 58분 남음") == Double("캐시 유지 · 58분 남음".count) * 8)
    }

    /// TurnChecks: Codex's reset credits from the app-server answer; nothing when Codex did not say.
    @Test func codexResetCredits() {
        #expect(CodexRateLimits.parseCredits(#"{"id":1,"result":{"rateLimits":{},"rateLimitResetCredits":{"availableCount":2,"credits":null}}}"#) == 2)
        #expect(CodexRateLimits.parseCredits(#"{"id":1,"result":{"rateLimits":{}}}"#) == nil)
        #expect(CodexRateLimits.parseCredits("nope") == nil)
    }
}

// The Mac's week footer from the readings it has (the split by device comes in phase 8).
@Suite struct MacWeekFooterChecks {
    let seoul = TimeZone(identifier: "Asia/Seoul")!
    let reset = ISO8601DateFormatter().date(from: "2026-12-12T11:00:00Z")!
    let now = ISO8601DateFormatter().date(from: "2026-12-08T03:00:00Z")!

    @Test func claudeWeek() throws {
        let reading = UsageReading(windows: [LimitWindow(name: "5시간", percent: 10, resetsAt: nil),
                                             LimitWindow(name: "주간", percent: 38, resetsAt: reset)], readAt: now)
        let footer = try #require(WeeklyLines.footer(reading, staleWhenFailing: true, now: now, zone: seoul))
        let lines = footer.components(separatedBy: "\n")
        #expect(lines == ["이번주 5(토)~ · 계정 38%", "초기화 12-12 (토) 20:00 · 4일 8시간 남음"])
        let bar = try #require(WeeklySplit.parseLine(lines[0]))
        #expect(bar.parts.isEmpty && bar.account == 38 && bar.since == "5(토)~")
        #expect(abs((WeeklySplit.parseReset(lines[1])?.elapsed ?? 0) - (1 - Double(4 * 24 + 8) / 168)) < 1e-9)
    }

    @Test func codexWeekEndsWithCredits() {
        let reading = UsageReading(windows: [LimitWindow(name: "주간", percent: 55, resetsAt: reset)], readAt: now)
        let footer = WeeklyLines.footer(reading, credits: 2, staleWhenFailing: false, now: now, zone: seoul)
        #expect(footer?.hasSuffix(" · 4일 8시간 남음 · 리셋 크레딧 2개") == true)
        #expect(WeeklySplit.parseReset(footer!.components(separatedBy: "\n")[1])?.extra == " · 리셋 크레딧 2개")
        // A failing Codex never gets the stale line.
        var failing = reading
        failing.problem = "Codex 응답 없음"
        #expect(WeeklyLines.footer(failing, staleWhenFailing: false, now: now.addingTimeInterval(3600), zone: seoul)?.contains("갱신 안 됨") == false)
    }

    /// WeeklyUsageMonitor: a failure with a reading 6 minutes old says nothing yet; past 10 minutes the week goes stale.
    @Test func claudeStaleAfterTenMinutes() throws {
        var reading = UsageReading(windows: [LimitWindow(name: "주간", percent: 47, resetsAt: reset)], problem: ClaudeUsage.expired, readAt: now)
        #expect(WeeklyLines.footer(reading, staleWhenFailing: true, now: now.addingTimeInterval(6 * 60), zone: seoul)?.contains("갱신 안 됨") == false)
        let footer = try #require(WeeklyLines.footer(reading, staleWhenFailing: true, now: now.addingTimeInterval(11 * 60), zone: seoul))
        #expect(footer.components(separatedBy: "\n").last == "12-08 12:00 이후 갱신 안 됨 · 눌러서 다시 로그인")
        reading.problem = "사용량 조회 실패 · 네트워크"
        #expect(WeeklyLines.footer(reading, staleWhenFailing: true, now: now.addingTimeInterval(11 * 60), zone: seoul)?.hasSuffix("· 조회 실패") == true)
        // The list: bar 2 + reset 2 + stale 1.
        let list = ListContent.make(TurnPresentation.create(nil), go: [], week: footer)
        #expect(list?.rowCount == 5)
    }

    @Test func oldResetRollsForward() throws {
        let later = reset.addingTimeInterval(86400)
        let footer = try #require(WeeklyLines.footer(UsageReading(windows: [LimitWindow(name: "주간", percent: 90, resetsAt: reset)]),
                                                     staleWhenFailing: false, now: later, zone: seoul))
        #expect(footer.hasPrefix("이번주 12(토)~ · 계정 90%\n초기화 12-19 (토) 20:00 (추정) · 6일 0시간 남음"))
    }

    @Test func noWeekNoFooter() {
        #expect(WeeklyLines.footer(UsageReading(windows: [LimitWindow(name: "5시간", percent: 1, resetsAt: nil)]),
                                   staleWhenFailing: true, now: now) == nil)
        #expect(WeeklyLines.footer(UsageReading(problem: "로그인 정보 없음"), staleWhenFailing: true, now: now) == nil)
    }
}
