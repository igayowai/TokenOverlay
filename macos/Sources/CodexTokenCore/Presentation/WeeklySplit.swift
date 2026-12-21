import Foundation

/// The week's lines in the Ctrl list's footer and how the list reads them back for its bar and time line
/// (Windows WeeklySplit and WeeklyUsageMath in WeeklyUsage.cs). The split by device (phase 8) is not made here; the
/// Mac's own week line says only the account's share (`accountLine`) until then.
public enum WeeklySplit {
    public struct Names: Equatable, Sendable {
        public var me: String, others: String
        public init(_ me: String, _ others: String) { self.me = me; self.others = others }
    }
    public static let defaultNames = Names("나1", "나2")
    static let personMark: Character = "@"
    /// More of the user's devices than this are summed up as one "내 다른 기기".
    static let mostDevices = 4

    /// A device name as the line can carry it: no " · " (the line's separator), not too long for the panel.
    public static func lineName(_ name: String) -> String {
        var text = name.replacingOccurrences(of: "·", with: "-").trimmingCharacters(in: .whitespaces)
        while text.first == personMark { text.removeFirst() }
        text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? "?" : text.count <= 16 ? text : String(text.prefix(15)) + "…"
    }

    /// When the week began, as the line shows it: "9(금)".
    public static func since(_ start: Date, zone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.day, .weekday], from: start)
        let days = Array("일월화수목금토")
        return "\(parts.day ?? 0)(\(days[(parts.weekday ?? 1) - 1]))"
    }

    /// "나 31% · 다른 곳 7% · 계정 38%"; with other devices "나1 22% · 나2 9% · …", other people "@친구1 20%" before "다른 곳".
    public static func text(account: Int, mine: Int, thisPcOnly: Int?, names: Names? = nil,
                            people: [(name: String, percent: Int)]? = nil, devices: [(name: String, percent: Int)]? = nil) -> String {
        let me = (names.map { lineName($0.me) } ?? defaultNames.me)
        let others = (names.map { lineName($0.others) } ?? defaultNames.others)
        let text: String
        if let own = thisPcOnly {
            if let devices {
                text = "\(me) \(min(own, mine))%" + devices.map { " · \(lineName($0.name)) \($0.percent)%" }.joined()
            } else {
                text = "\(me) \(min(own, mine))% · \(others) \(mine - min(own, mine))%"
            }
        } else {
            text = "나 \(mine)%"
        }
        let shared = people ?? []
        let them = shared.map { " · \(personMark)\(lineName($0.name)) \($0.percent)%" }.joined()
        return "\(text)\(them) · 다른 곳 \(max(0, account - mine - shared.reduce(0) { $0 + $1.percent }))% · 계정 \(account)%"
    }

    /// The week of an account other than the user's own, under its name; this PC's part reads "이 PC", not "나", there.
    public static func named(_ who: String, _ line: String) -> String {
        "\(lineName(who)) · \(line.replacingOccurrences(of: "~ · 나 ", with: "~ · 이 PC "))"
    }

    /// The week's place while another account is in use and its week is not known yet.
    public static func unknown(_ who: String, app: String) -> String {
        "\(lineName(who)) 계정 사용 중 · 주간 사용량은 \(app) 기록이 쌓이면 보임"
    }

    // MARK: reading the lines back

    public struct Part: Equatable, Sendable {
        public var name: String, percent: Int
        public init(_ name: String, _ percent: Int) { self.name = name; self.percent = percent }
    }

    /// The weekly line read back for the list's bar: who spent what share of the limit, and the account's total.
    /// `people`: how many of the parts just before "다른 곳" are other people's. `who`: the account's name when it is
    /// not the user's own. `parts` is empty for the Mac's account-only line (no split known yet).
    public struct Bar: Equatable, Sendable {
        public var since: String, parts: [Part], account: Int, people = 0, who: String? = nil
    }

    private static let barLine = try! NSRegularExpression(pattern:
        #"^(?:([^·]+?) · )?이번주 (\S+~) · ((?:[^·]+? \d+% · ){1,8})다른 곳 (\d+)% · 계정 (\d+)%$"#)
    private static let barPart = try! NSRegularExpression(pattern: #"([^·]+?) (\d+)% · "#)
    /// The Mac's line before the split by device exists (phase 8): the account's share only.
    private static let accountOnly = try! NSRegularExpression(pattern: #"^(?:([^·]+?) · )?이번주 (\S+~) · 계정 (\d+)%$"#)

    private static func groups(_ regex: NSRegularExpression, _ line: String) -> [String?]? {
        let ns = line as NSString
        guard let m = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)) }
    }

    public static func parseLine(_ line: String) -> Bar? {
        if let g = groups(accountOnly, line), let acc = Int(g[3] ?? "") {
            return Bar(since: g[2] ?? "", parts: [], account: acc, who: g[1])
        }
        guard let g = groups(barLine, line), let run = g[3], let other = Int(g[4] ?? ""), let acc = Int(g[5] ?? "") else { return nil }
        let ns = run as NSString
        var parts: [Part] = []
        var people = 0
        for m in barPart.matches(in: run, range: NSRange(location: 0, length: ns.length)) {
            var name = ns.substring(with: m.range(at: 1))
            if name.first == personMark { people += 1; while name.first == personMark { name.removeFirst() } }
            parts.append(Part(name, Int(ns.substring(with: m.range(at: 2))) ?? 0))
        }
        return Bar(since: g[2] ?? "", parts: parts + [Part("다른 곳", other)], account: acc, people: people, who: g[1])
    }

    /// The reset line as a graph: when it starts over, how long is left, and the share of the 7-day week gone by.
    /// `extra`: what Codex's line carries after the time left (" · 리셋 크레딧 2개"), kept in the text.
    public struct Reset: Equatable, Sendable {
        public var when: String, left: String, elapsed: Double, extra = ""
    }

    private static let resetText = try! NSRegularExpression(pattern:
        #"^(초기화 .+?) · ((?:(\d+)일 (\d+)시간|(\d+)시간 (\d+)분|(\d+)분) 남음)( · 리셋 크레딧 \d+개)?$"#)

    public static func parseReset(_ line: String) -> Reset? {
        guard let g = groups(resetText, line) else { return nil }
        func n(_ i: Int) -> Double { g[i].flatMap { Double($0) } ?? 0 }
        let minutes = n(3) * 1440 + (n(4) + n(5)) * 60 + n(6) + n(7)
        return Reset(when: g[1] ?? "", left: g[2] ?? "", elapsed: min(max(1 - minutes / (7 * 1440), 0), 1), extra: g[8] ?? "")
    }

    /// "경과 34%": the share of the week gone by, rounded half to even like Windows' Math.Round.
    public static func elapsedText(_ reset: Reset) -> String { "\(Int((reset.elapsed * 100).rounded(.toNearestOrEven)))%" }

    /// The line `WeeklyLines.stale` writes; with it the week's bar is drawn grey, so an old percent is not taken for today's.
    public static func isStale(_ line: String) -> Bool { line.contains(" 이후 갱신 안 됨 · ") }

    /// A line ending so opens Claude Code's sign-in when clicked (the stale line or `WeeklyLines.login`).
    public static let loginAction = "눌러서 다시 로그인"
    public static func isLogin(_ line: String) -> Bool { line.hasSuffix(" · " + loginAction) }

    /// What a footer line takes in the list: a week line and a reset line take two rows (bar, time line), others one.
    public static func rows(_ line: String) -> Int { parseLine(line) != nil || parseReset(line) != nil ? 2 : 1 }

    // MARK: width (TokenStripForm.HistoryFooterWidth, WeeklyHeadWidth, LoginLineWidth)

    /// The fonts a footer line is measured in: the label font, its bold, and the login action's (bold, 1.15×).
    public enum Font: Sendable { case label, bold, action }
    /// The dot before each part and the gap between parts, from the label font's line height.
    public static func dot(lineHeight: Double) -> Double { max(6, (lineHeight * 9 / 20).rounded(.down)) }
    public static func gap(lineHeight: Double) -> Double { max(6, (lineHeight * 3 / 5).rounded(.down)) }

    /// Width one footer line needs, text only (the panel adds its padding and 4).
    public static func width(_ line: String, lineHeight: Double, measure: (String, Font) -> Double) -> Double {
        let dot = dot(lineHeight: lineHeight), gap = gap(lineHeight: lineHeight)
        if let bar = parseLine(line) {
            return measure("이번주 " + bar.since, .label) + 2
                + (bar.who.map { measure($0 + " · ", .bold) + 2 } ?? 0)
                + bar.parts.reduce(0) { $0 + gap + dot + (dot / 2).rounded(.down) + measure("\($1.name) \($1.percent)%", .label) + 2 }
                + gap + measure("계정 ", .label) + 2 + measure("\(bar.account)%", .bold) + 2
        }
        if parseReset(line) != nil {
            return measure(line, .label) + 2 + gap + measure("경과 ", .label) + 2 + measure("100%", .bold) + 2
        }
        if isLogin(line) {
            return measure(String(line.dropLast(loginAction.count)), .label) + 2 + measure(loginAction, .action) + 2
        }
        return measure(line, .label)
    }
}

/// The week's text lines (Windows WeeklyUsageMath.Line, ResetLine, StaleLine, LoginLine) and the Mac's footer built
/// from the readings it has (the usage APIs' weekly percent and reset; the split by device comes in phase 8).
public enum WeeklyLines {
    static let week: TimeInterval = 7 * 86400
    /// The usage API failing this long with no newer reading makes the week stale (WeeklyUsageMonitor.StaleAfter).
    public static let staleAfter: TimeInterval = 10 * 60
    /// The login's last days, when its expiry shows under the week (WeeklyUsageMonitor.LoginWarning).
    public static let loginWarning: TimeInterval = 3 * 86400

    /// "이번주 17(토)~ · 나 31% · 다른 곳 7% · 계정 38%"
    public static func line(start: Date, account: Int, mine: Int, thisPcOnly: Int? = nil, names: WeeklySplit.Names? = nil,
                            people: [(name: String, percent: Int)]? = nil, zone: TimeZone = .current) -> String {
        "이번주 \(WeeklySplit.since(start, zone: zone))~ · "
            + WeeklySplit.text(account: account, mine: mine, thisPcOnly: thisPcOnly, names: names, people: people)
    }

    /// The Mac's week line until the split by device exists: "이번주 17(토)~ · 계정 38%".
    public static func accountLine(start: Date, account: Int, zone: TimeZone = .current) -> String {
        "이번주 \(WeeklySplit.since(start, zone: zone))~ · 계정 \(account)%"
    }

    /// "초기화 10-17 (토) 20:00 · 4일 3시간 남음". The limit starts over at the same weekday and time every week, so a
    /// reported time that has already passed is moved on by whole weeks and marked as an estimate.
    public static func resetLine(_ reset: Date, now: Date, zone: TimeZone = .current) -> String {
        let weekMs: Int64 = 7 * 24 * 60 * 60 * 1000
        let nowMs = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
        var resetMs = Int64((reset.timeIntervalSince1970 * 1000).rounded(.down))
        let estimated = resetMs <= nowMs
        if estimated { resetMs += ((nowMs - resetMs) / weekMs + 1) * weekMs }
        // The service reports 19:59:59.5 for what it shows as 20:00.
        let minute = (resetMs + 30_000) / 60_000 * 60_000
        let local = Date(timeIntervalSince1970: Double(minute) / 1000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "MM-dd"
        let date = formatter.string(from: local)
        formatter.dateFormat = "HH:mm"
        let time = formatter.string(from: local)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let day = Array("일월화수목금토")[calendar.component(.weekday, from: local) - 1]
        return "초기화 \(date) (\(day)) \(time)\(estimated ? " (추정)" : "") · \(remaining(minute - nowMs)) 남음"
    }

    /// "4일 3시간", "5시간 30분", "10분" (at least 1분).
    static func remaining(_ ms: Int64) -> String {
        let minutes = Double(ms) / 60_000
        if minutes >= 1440 { return "\(Int(minutes / 1440))일 \(Int(minutes / 60) % 24)시간" }
        if minutes >= 60 { return "\(Int(minutes / 60))시간 \(Int(minutes) % 60)분" }
        return "\(max(1, Int(minutes.rounded(.up))))분"
    }

    /// Under the week while the usage API keeps failing: the percent above is the last one read, at `last`.
    /// "11-05 02:12 이후 갱신 안 됨 · 눌러서 다시 로그인" when the login is gone or ran out, else "· 조회 실패".
    public static func staleLine(last: Date, status: String, zone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "MM-dd HH:mm"
        return "\(formatter.string(from: last)) 이후 갱신 안 됨 · \(status.hasPrefix("로그인") ? WeeklySplit.loginAction : "조회 실패")"
    }

    /// In the login's last days: "로그인 2일 5시간 후 만료 · 눌러서 다시 로그인", or "로그인 만료됨 · …" once passed.
    public static func loginLine(end: Date, now: Date) -> String {
        let ms = Int64(((end.timeIntervalSince1970 - now.timeIntervalSince1970) * 1000).rounded(.down))
        return "로그인 \(ms <= 0 ? "만료됨" : remaining(ms) + " 후 만료") · \(WeeklySplit.loginAction)"
    }

    /// Codex's reset line ends with the reset credits the account still has, when Codex said.
    public static func credits(_ count: Int?) -> String { count.map { " · 리셋 크레딧 \($0)개" } ?? "" }

    /// The week's footer lines from one service's weekly window: the account line, the reset line (with Codex's
    /// credits), and for Claude the stale line while the usage API keeps failing. Nil without a weekly window.
    /// - Parameters:
    ///   - reading: the latest reading (its `readAt` is the last good one; a `problem` means the last ask failed).
    ///   - staleWhenFailing: Claude's rule (WeeklyUsageMonitor); Codex has no stale line.
    public static func footer(_ reading: UsageReading, credits: Int? = nil, staleWhenFailing: Bool, now: Date,
                              zone: TimeZone = .current) -> String? {
        guard let week = reading.window("주간") else { return nil }
        let percent = min(max(week.percent, 0), 100)
        var lines: [String] = []
        if let reset = week.resetsAt {
            var start = reset.addingTimeInterval(-Self.week)
            // A reset that has passed (an old reading): the running week began at the last reset before now.
            while start.addingTimeInterval(Self.week) <= now { start.addTimeInterval(Self.week) }
            lines.append(accountLine(start: start, account: percent, zone: zone))
            lines.append(resetLine(reset, now: now, zone: zone) + Self.credits(credits))
        } else {
            lines.append("주간 사용량 · 계정 \(percent)%")
        }
        if staleWhenFailing, let problem = reading.problem, let last = reading.readAt, now.timeIntervalSince(last) > staleAfter {
            lines.append(staleLine(last: last, status: problem, zone: zone))
        }
        return lines.joined(separator: "\n")
    }
}
