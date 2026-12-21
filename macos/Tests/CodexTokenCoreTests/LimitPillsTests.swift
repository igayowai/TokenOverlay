import Foundation
import Testing
@testable import CodexTokenCore

/// DockPillsChecks.cs (--dock-pills-tests): the pills' numbers, colours and the picture's geometry. The Windows pixel
/// checks become checks on the layout's rectangles (the drawing itself is AppKit, outside this library). Left out:
/// the dock window search, the layered window's dpi message and the topmost following (no PowerToys dock on a Mac).
@Suite struct LimitPillsChecks {
    static let now = ISO8601DateFormatter().date(from: "2026-12-04T00:00:00Z")!
    static let day: TimeInterval = 86400

    static let answer = """
        {"response":{"groups":[
          {"displayName":"Gemini Models","buckets":[
            {"bucketId":"gemini-weekly","window":"weekly","remainingFraction":0.9858943,"resetTime":"2026-12-10T12:41:23Z"},
            {"bucketId":"gemini-5h","window":"5h","resetTime":"2026-12-03T23:41:23Z"}]},
          {"displayName":"Claude and GPT models","buckets":[
            {"bucketId":"3p-5h","window":"5h","remainingFraction":0.5,"resetTime":"2026-12-04T02:00:00Z"}]}],
         "description":"x"}}
        """

    static var parsed: AntigravityQuota.Reading? { AntigravityQuota.parse(answer) }
    static let codex = LimitWindow(name: "주간", percent: 36, resetsAt: now.addingTimeInterval(5 * day))
    static let claude = LimitWindow(name: "주간", percent: 29, resetsAt: now.addingTimeInterval(6 * day))
    static let go = LimitWindow(name: "월간", percent: 12, resetsAt: now.addingTimeInterval(2 * day))
    static var pills: [LimitPill] { LimitPills.build(antigravity: parsed, codex: codex, claude: claude, openCode: go, now: now) }

    /// DockPillsChecks 77-78: a service switched off loses all its pills (Antigravity both), the rest keep their order;
    /// all four off leaves nothing.
    @Test func serviceSwitchedOffDropsItsPills() {
        let all = Self.pills
        #expect(LimitPills.shown(all, { _ in true }) == all)
        let noAntigravity = LimitPills.shown(all, { $0 != .antigravity })
        #expect(noAntigravity.map(\.service) == [.codex, .claude, .openCode])
        let noCodex = LimitPills.shown(all, { $0 != .codex })
        #expect(noCodex.map { "\($0.service.rawValue)\($0.tag ?? "")" } == ["antigravity5h", "antigravity주", "claude", "openCode"])
        #expect(LimitPills.shown(all, { $0 == .openCode }).map(\.service) == [.openCode])
        #expect(LimitPills.shown(all, { _ in false }).isEmpty)
        #expect(LimitPills.services.map(\.service) == [.antigravity, .codex, .claude, .openCode, .silkCompute], "menu in pill order")
        #expect(LimitPills.services.last?.label == "Silk Compute (잔액)")
    }

    /// Windows DockLogos.Monochrome (DockPills.cs 430-457): only Codex's mark is inked; dark strokes stay, the light tile
    /// goes; white ink on a dark bar, black on a light one. Mac addition: the icon's see-through shadow goes too.
    @Test func codexMarkInOneInk() {
        #expect(LogoInk.applies(to: .codex) && !LogoInk.applies(to: .claude) && !LogoInk.applies(to: .antigravity) && !LogoInk.applies(to: .silkCompute))
        #expect(LogoInk.keep(r: 0, g: 0, b: 0) == 1 && LogoInk.keep(r: 1, g: 1, b: 1) == 0)
        #expect(abs(LogoInk.keep(r: 0.6, g: 0.6, b: 0.6) - 0.6) < 1e-9, "(0.75 − 0.6) / 0.25")
        #expect(LogoInk.pixel((0, 0, 0, 255), dark: true) == (255, 255, 255, 255), "black stroke → white on dark")
        #expect(LogoInk.pixel((0, 0, 0, 255), dark: false) == (0, 0, 0, 255), "black stroke → black on light")
        #expect(LogoInk.pixel((255, 255, 255, 255), dark: true).a == 0, "white tile dropped")
        #expect(LogoInk.pixel((0, 0, 0, 77), dark: true).a == 0, "see-through shadow dropped")
        #expect(LogoInk.pixel((0, 0, 0, 0), dark: true).a == 0)
    }

    @Test func antigravityAnswer() {
        #expect(Self.parsed?.week?.left ?? 0 > 0.985 && Self.parsed?.week?.left ?? 1 < 0.986)
        // A bucket without remainingFraction is empty (0), not the other group's 0.5.
        #expect(Self.parsed?.fiveHours?.left == 0)
    }

    @Test func window() throws {
        let week = LimitPills.window(Self.parsed?.week, length: LimitPills.week, now: Self.now)
        let used = try #require(week.used), elapsed = try #require(week.elapsed)
        #expect(used > 0.014 && used < 0.015, "used is what is not left")
        #expect(elapsed > 0.067 && elapsed < 0.068, "time gone from the reset and the length (6.53 of 7 days left)")
        let past = LimitPills.window(Self.parsed?.fiveHours, length: LimitPills.fiveHours, now: Self.now)
        #expect(past.used == 0 && past.elapsed == nil, "past its reset → unused, time unknown")
        let half = try #require(LimitPills.gone(resetsAt: Self.now.addingTimeInterval(2.5 * 3600), length: LimitPills.fiveHours, now: Self.now))
        #expect(half > 0.499 && half < 0.501)
        #expect(LimitPills.gone(resetsAt: nil, length: LimitPills.week, now: Self.now) == nil)
    }

    @Test func value() {
        #expect(LimitPills.value(0.014) == "1%" && LimitPills.value(0.996) == "99%" && LimitPills.value(1) == "100%" && LimitPills.value(0) == "0%",
                "rounded, never 100 % before it is")
        #expect(LimitPills.value(0.005) == "1%", "half away from zero")
        #expect(LimitPills.value(nil) == "—")
    }

    @Test func level() {
        #expect(LimitPills.level(0.14) == .fresh && LimitPills.level(0.5.nextDown) == .fresh, "below 50 % used is green")
        #expect(LimitPills.level(0.5) == .middle && LimitPills.level(0.61) == .middle && LimitPills.level(0.8.nextDown) == .middle,
                "from 50 % to below 80 % used is amber")
        #expect(LimitPills.level(0.8) == .soon && LimitPills.level(1) == .soon, "80 % used and above is red")
    }

    @Test func colours() {
        // DockPillsChecks "vivid usage colours" and the track colours, both themes.
        let dark = LimitPillPalette.dark, light = LimitPillPalette.light
        #expect(dark.fill(.fresh) == PillRGBA(46, 174, 108) && dark.fill(.middle) == PillRGBA(218, 146, 24) && dark.fill(.soon) == PillRGBA(232, 72, 64))
        #expect(light.fill(.fresh) == PillRGBA(66, 198, 126) && light.fill(.middle) == PillRGBA(242, 168, 34) && light.fill(.soon) == PillRGBA(242, 100, 92))
        #expect(dark.track == PillRGBA(50, 53, 62) && light.track == PillRGBA(255, 255, 255, 252))
        #expect(dark.divider.a == 62 && light.divider.a == 52 && dark.timeTrack.a == 56 && light.timeTrack.a == 46)
        #expect(LimitPillPalette.of(dark: true) == dark && LimitPillPalette.of(dark: false) == light)
    }

    @Test func build() throws {
        let pills = Self.pills
        #expect(pills.map { $0.service.rawValue + ($0.tag ?? "") } == ["antigravity5h", "antigravity주", "codex", "claude", "openCode"],
                "order, services and Antigravity's tags")
        #expect(pills.map { LimitPills.value($0.used) }.suffix(3) == ["36%", "29%", "12%"], "used percent as read")
        let codex = try #require(pills[2].elapsed), claude = try #require(pills[3].elapsed), openCode = try #require(pills[4].elapsed)
        #expect(codex > 0.285 && codex < 0.286 && claude > 0.142 && claude < 0.143 && openCode > 0.933 && openCode < 0.934,
                "time gone (Codex 2 of 7 days, Claude 1 of 7, OpenCode monthly: 28 of 30 days, Nov 6 → Dec 6)")
        // OpenCode's month is the calendar month before its reset (Windows d6e25f5): 28 days to Mar 1, 31 to Jan 1.
        let iso = ISO8601DateFormatter()
        #expect(LimitPills.monthBefore(iso.date(from: "2027-03-01T00:00:00Z")!) == 28 * Self.day)
        #expect(LimitPills.monthBefore(iso.date(from: "2027-01-01T00:00:00Z")!) == 31 * Self.day)

        let running = LimitPills.build(antigravity: .init(fiveHours: .init(left: 0.5, resetsAt: Self.now.addingTimeInterval(7200)),
                                                          week: .init(left: 0.5, resetsAt: Self.now.addingTimeInterval(3 * Self.day))),
                                       codex: nil, claude: nil, openCode: nil, now: Self.now)
        let weekGone = try #require(running[1].elapsed)
        #expect(running[0].elapsed == nil && running[0].used == 0.5 && weekGone > 0.57 && weekGone < 0.58,
                "the five-hour pill has no time bar, the weekly one has")

        let codexOver = LimitWindow(name: "주간", percent: 36, resetsAt: Self.now.addingTimeInterval(-0.001))
        let goOver = LimitWindow(name: "주간", percent: 12, resetsAt: Self.now.addingTimeInterval(-60))
        let over = LimitPills.build(antigravity: nil, codex: codexOver, claude: nil, openCode: goOver, now: Self.now)
        #expect(over[2].used == 0 && over[4].used == 0 && over[2].elapsed == nil, "a week past its reset is unused again")
        #expect(over[0].used == nil && over[1].used == nil && over[3].used == nil, "nothing known → dashes")
        #expect(over.count == 5, "a pill without data stays in place")
        let claudeOver = LimitPills.build(antigravity: nil, codex: nil, claude: LimitWindow(name: "주간", percent: 29, resetsAt: Self.now.addingTimeInterval(-60)),
                                          openCode: nil, now: Self.now)
        #expect(claudeOver[3].used == 0.29 && claudeOver[3].elapsed == nil, "Claude keeps its reading past the reset (Windows rule)")
    }

    @Test func key() {
        let pills = Self.pills
        #expect(LimitPills.key(pills, hasLogo: { _ in true })
                != LimitPills.key(pills.map { var p = $0; p.elapsed = p.elapsed.map { $0 + 0.011 }; return p }, hasLogo: { _ in true }),
                "the time bar moving a percent redraws")
        for threshold in [0.5, 0.8] {
            var below = pills[1], at = pills[1]
            below.used = threshold.nextDown
            at.used = threshold
            #expect(LimitPills.value(below.used) == LimitPills.value(at.used))
            #expect(LimitPills.key([below], hasLogo: { _ in true }) != LimitPills.key([at], hasLogo: { _ in true }),
                    "crossing a usage threshold redraws even when the displayed percent is unchanged")
        }
        #expect(LimitPills.key(pills, hasLogo: { _ in true }) != LimitPills.key(pills, hasLogo: { $0 != .codex }), "a logo appearing redraws")
    }

    @Test func openCodeAccount() {
        let one = LimitWindow(name: "주간", percent: 1, resetsAt: nil), two = LimitWindow(name: "주간", percent: 2, resetsAt: nil)
        let three = LimitWindow(name: "주간", percent: 3, resetsAt: nil)
        #expect(LimitPills.openCodeMonth([(1, one), (2, two), (3, three)]) == two, "Go 2 first")
        #expect(LimitPills.openCodeMonth([(3, three), (1, one), (2, nil)]) == one, "then Go (1)")
        #expect(LimitPills.openCodeMonth([(3, three), (4, LimitWindow(name: "주간", percent: 4, resetsAt: nil))]) == three, "then Go 3")
        #expect(LimitPills.openCodeMonth([]) == nil)
    }

    // MARK: geometry (the Windows render checks, on rectangles)

    /// Stand-in text sizes small enough that the 64-unit minimum pill width decides, as with Segoe UI on Windows.
    static func measure(scale: CGFloat) -> (String, LimitPillsLayout.TextStyle) -> CGSize {
        { text, _ in CGSize(width: CGFloat(text.count) * 6 * scale, height: 14 * scale) }
    }

    static var states: [LimitPill] {
        var s = pills
        s[0].used = 0.01; s[0].elapsed = nil
        s[1].used = 0.61; s[1].elapsed = 0.75
        s[2].used = 0.8; s[2].elapsed = 0.95
        s[3].used = nil; s[3].elapsed = nil
        s[4].used = 0; s[4].elapsed = 0
        return s
    }

    @Test func pictureSize() {
        let small = LimitPillsLayout.make(Self.states, scale: 1, hasLogo: { _ in true }, measure: Self.measure(scale: 1))
        let big = LimitPillsLayout.make(Self.states, scale: 2.5, hasLogo: { _ in true }, measure: Self.measure(scale: 2.5))
        let zero = LimitPillsLayout.make(Self.states, scale: 0, hasLogo: { _ in true }, measure: Self.measure(scale: 1))
        #expect(small.height == 28 && big.height == 69, "exact 27.5-unit picture height")
        #expect(small.width == 495 && big.width == 1238, "widths scale and the first two pills share a logo")
        #expect(zero.width == 495 && zero.height == 28 && LimitPillsLayout.logoSize(scale: 0) == 22, "zero scale falls back to 1")
    }

    @Test func logoDividerAndBars() throws {
        let big = LimitPillsLayout.make(Self.states, scale: 2.5, hasLogo: { _ in true }, measure: Self.measure(scale: 2.5))
        let i = big.items
        // Centred 22-unit logo outside the pill, none for the joined pill, no divider inside Antigravity's pair.
        #expect(i[0].logo == CGRect(x: 0, y: 0.625, width: 55, height: 55) && i[0].pill.minX == 70)
        #expect(i[1].logo == nil && i[1].divider == nil && i[1].pill.minX == i[0].pill.maxX + 15)
        let divider = try #require(i[2].divider)
        #expect(abs(divider.minX - 427.5) < 0.001 && divider.width == 2.5 && divider.minY == 6.25 && abs(divider.maxY - 61.25) < 0.001,
                "service divider centred in the 19-unit gap, short of the top and bottom")
        #expect(i[3].divider != nil && i[4].divider != nil && i[0].divider == nil)
        // 5h and unknown omit bars; zero elapsed has only the time track.
        #expect(i[0].bar == nil && i[3].bar == nil && i[4].bar != nil && i[4].barFill == nil)
        // The time bar spans the pill's full width, just under it.
        let bar = try #require(i[1].bar)
        #expect(bar.minX == i[1].pill.minX && bar.width == i[1].pill.width && bar.width == 160 && bar.minY == i[1].pill.maxY + 5 && bar.height == 6.25)
        let barFill = try #require(i[1].barFill)
        #expect(barFill.width == 120, "elapsed 75 % of the bar")
        #expect(big.items.allSatisfy { ($0.bar?.maxY ?? 0) < big.height }, "bottom row stays clear")
    }

    @Test func fills() throws {
        let big = LimitPillsLayout.make(Self.states, scale: 2.5, hasLogo: { _ in true }, measure: Self.measure(scale: 2.5))
        let low = try #require(big.items[0].fill)
        #expect(low.width == 7, "minimum low-percent fill (2.8 units)")
        let amber = try #require(big.items[1].fill)
        #expect(abs(amber.width - big.items[1].outer.width * 0.61) < 0.001)
        #expect(big.items[3].fill == nil && big.items[4].fill == nil, "unknown and 0 % show the bare track")
        #expect(big.items[0].outer == big.items[0].pill.insetBy(dx: 1.25, dy: 1.25))
        // Value: centred without a tag, right-aligned beside one.
        let codex = big.items[2]
        #expect(abs(codex.value.x - (codex.pill.midX - 3 * 6 * 2.5 / 2)) < 0.001)
        #expect(abs(big.items[0].value.x - (big.items[0].pill.maxX - 17.5 - 2 * 6 * 2.5)) < 0.001 && big.items[0].tag?.x == big.items[0].pill.minX + 17.5)
        #expect(big.items[1].tagStyle == .tagKorean && big.items[0].tagStyle == .tag)
    }

    @Test func missingLogoAndLongTag() {
        var longNames = Array(Self.states.prefix(2))
        longNames[0].name = "Antigravity fallback"
        longNames[1].name = "Joined name does not occupy space"
        let m = Self.measure(scale: 2.5)
        let named = LimitPillsLayout.make(longNames, scale: 2.5, hasLogo: { _ in false }, measure: m)
        let marked = LimitPillsLayout.make(longNames, scale: 2.5, hasLogo: { _ in true }, measure: m)
        let shortJoined = LimitPillsLayout.make([longNames[0], Self.states[1]], scale: 2.5, hasLogo: { _ in false }, measure: m)
        #expect(named.width > marked.width && named.width == shortJoined.width && named.items[0].name != nil && named.items[1].name == nil,
                "missing logo expands the lead once per service")
        var tagged = longNames
        tagged[0].tag = "긴 태그가 들어가는 경우"
        let longTag = LimitPillsLayout.make(tagged, scale: 2.5, hasLogo: { _ in false }, measure: m)
        let w = longTag.items[1].pill.width
        #expect(w > 160 && longTag.items[0].pill.width == w && abs(longTag.width - named.width - 2 * (w - 160)) <= 2,
                "widest tag expands both pills")
    }

    @Test func summary() {
        #expect(LimitPills.summary(Self.pills) == "AG 5h 0% · AG 주 1% · Codex 36% · Claude 29% · OpenCode 12%")
    }

    @Test func silkComputePillBehavior() throws {
        // Without a Silk Compute key or cached balance, no Silk Compute pill is added.
        #expect(Self.pills.count == 5 && !Self.pills.contains { $0.service == .silkCompute })

        // Configured with balance: crisp text, no percentage fill bar, no elapsed bar.
        let withBalance = LimitPills.build(antigravity: Self.parsed, codex: Self.codex, claude: Self.claude, openCode: Self.go,
                                           silkComputeBalance: 9.99109, includeSilkCompute: true, now: Self.now)
        #expect(withBalance.count == 6)
        let silk = try #require(withBalance.last)
        #expect(silk.service == .silkCompute && silk.name == "Silk" && silk.tag == nil)
        #expect(silk.used == nil && silk.elapsed == nil && silk.text == "$9.99")
        #expect(silk.displayText == "$9.99" && !silk.isUnknown)
        #expect(LimitPills.summary(withBalance).hasSuffix(" · Silk $9.99"))

        // Configured while loading/failed: unknown dash pill, no fill or elapsed bar.
        let loading = LimitPills.build(antigravity: nil, codex: nil, claude: nil, openCode: nil,
                                       silkComputeBalance: nil, includeSilkCompute: true, now: Self.now)
        let silkLoading = try #require(loading.last)
        #expect(silkLoading.service == .silkCompute && silkLoading.displayText == "—" && silkLoading.isUnknown)
        #expect(silkLoading.used == nil && silkLoading.elapsed == nil)

        // Cached balance still shows even if includeSilkCompute is false; toggle off hides it.
        let cachedOnly = LimitPills.build(antigravity: nil, codex: nil, claude: nil, openCode: nil,
                                          silkComputeBalance: 125.4, includeSilkCompute: false, now: Self.now)
        #expect(cachedOnly.last?.displayText == "$125.40")
        #expect(LimitPills.shown(cachedOnly, { $0 != .silkCompute }).count == 5)

        // Layout has no fill bar and no elapsed bar for Silk Compute, and key changes when balance changes.
        let layout = LimitPillsLayout.make(withBalance, scale: 1, hasLogo: { _ in true }, measure: Self.measure(scale: 1))
        let silkItem = try #require(layout.items.last)
        #expect(silkItem.divider != nil && silkItem.logo != nil && silkItem.fill == nil && silkItem.bar == nil)
        let keyA = LimitPills.key(withBalance, hasLogo: { _ in true })
        let keyB = LimitPills.key(loading, hasLogo: { _ in true })
        #expect(keyA != keyB)
    }

    /// Windows takes the Codex pill from the weekly reader's week (logs and asked readings); before it knows a week the
    /// asked reading stands in.
    @Test func codexPillFromTheWeek() {
        let asked = LimitWindow(name: "주간", percent: 58, resetsAt: Self.now.addingTimeInterval(4 * Self.day))
        #expect(LimitPills.codexWindow(week: nil, asked: asked) == asked)
        #expect(LimitPills.codexWindow(week: nil, asked: nil) == nil)
        let reset = Self.now.addingTimeInterval(3 * Self.day)
        let week = CodexWeek(startMs: reset.addingTimeInterval(-7 * Self.day).milliseconds, resetMs: reset.milliseconds, account: 63, thisPc: 10)
        let shown = LimitPills.codexWindow(week: week, asked: asked)
        #expect(shown?.percent == 63)
        #expect(shown?.resetsAt == Date(milliseconds: reset.milliseconds))
        let pill = LimitPills.build(antigravity: nil, codex: shown, claude: nil, openCode: nil, now: Self.now)[2]
        #expect(pill.used == 0.63)
        #expect(abs((pill.elapsed ?? -1) - 4.0 / 7) < 0.0001)
    }

    /// Windows `resumed = active && !_wasActive`: once on the turn into use, not while in use, again after a pause.
    @Test func resumedOnceOnComingBack() {
        var watch = ResumeWatch()
        #expect(watch.resumed(false) == false)
        #expect(watch.resumed(true) == true)
        #expect(watch.resumed(true) == false)
        #expect(watch.resumed(false) == false)
        #expect(watch.resumed(true) == true)
        var fresh = ResumeWatch()
        #expect(fresh.resumed(true) == true)   // in use at start: the first reading is due anyway
    }
}
