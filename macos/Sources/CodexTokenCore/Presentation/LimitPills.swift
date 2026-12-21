import Foundation

/// The limit pills (Windows DockPills.cs, pc/tokenoverlay-main e0e3e10). On Windows they sit over the PowerToys dock's
/// empty left part; on the Mac they are drawn as one picture in the menu bar (user decision 2026-12-05).
/// User rules carried over (PC notes dock-limit-pills.md): order Antigravity 5h, Antigravity week, Codex, Claude,
/// OpenCode (Antigravity = the Gemini group only); each pill shows the share USED, not left ("남은양보다 사용한양으로",
/// 2026-12-04); a thin bar under each pill shows the share of the window already gone, except on the five-hour pill
/// ("5시간한도에는 바 없는게맞을듯"); the bar spans the pill's full width; one logo per service, outside the pill, and a
/// thin divider between services. A source with no reading still shows its pill, as a dash on the empty track.
/// Services that can appear in the menu-bar limit pills (kept separate from HostApp, which tracks desktop windows).
public enum PillService: String, CaseIterable, Hashable, Sendable {
    case antigravity, codex, claude, openCode, silkCompute

    /// Corresponding desktop host app whose icon backs the pill logo, if any.
    public var hostApp: HostApp? {
        switch self {
        case .antigravity: return .antigravity
        case .codex: return .codex
        case .claude: return .claude
        case .openCode: return .openCode
        case .silkCompute: return nil
        }
    }
}

public struct LimitPill: Equatable, Sendable {
    public var service: PillService
    /// Drawn instead of the logo while the service's icon cannot be found.
    public var name: String
    /// Tells Antigravity's two windows apart ("5h", "주").
    public var tag: String?
    /// Share used, 0...1; nil when unknown or text-only (e.g. prepaid credit balance).
    public var used: Double?
    /// Share of the window gone by now, 0...1; nil = no time bar.
    public var elapsed: Double?
    /// Explicit text shown inside the pill (e.g. "$9.99") instead of formatting `used` as a percent.
    public var text: String?

    public init(service: PillService, name: String, tag: String?, used: Double?, elapsed: Double?, text: String? = nil) {
        self.service = service; self.name = name; self.tag = tag; self.used = used; self.elapsed = elapsed; self.text = text
    }

    /// The text shown inside the pill: explicit `text` when present, else `LimitPills.value(used)`.
    public var displayText: String { text ?? LimitPills.value(used) }

    /// True when the pill has neither a percentage reading nor an explicit non-dash text value.
    public var isUnknown: Bool { used == nil && (text == nil || text == "—") }
}

/// DockPillsMath.Level (CacheLevel there): green, amber, red.
public enum LimitPillLevel: String, Sendable { case fresh, middle, soon }

public enum LimitPills {
    public static let fiveHours: TimeInterval = 5 * 3600
    public static let week: TimeInterval = 7 * 86400

    /// Green below 50 % used, amber from 50 % to below 80 %, red from 80 %.
    public static func level(_ used: Double) -> LimitPillLevel {
        used < 0.5 ? .fresh : used < 0.8 ? .middle : .soon
    }

    /// Whole percent (half away from zero); a window not quite used up is never shown as 100 %. Unknown → "—".
    public static func value(_ used: Double?) -> String {
        guard let u = used else { return "—" }
        let shown = u >= 1 ? 100 : min(99, (min(max(u, 0), 1) * 100).rounded(.toNearestOrAwayFromZero))
        return "\(Int(shown))%"
    }

    /// Share of a window gone by now, from its reset time and length; nil when unknown or already past.
    public static func gone(resetsAt: Date?, length: TimeInterval, now: Date) -> Double? {
        guard let at = resetsAt, at > now else { return nil }
        return min(max(1 - at.timeIntervalSince(now) / length, 0), 1)
    }

    /// Antigravity's window as used share and time gone; a window past its reset is unused again.
    public static func window(_ window: AntigravityQuota.Window?, length: TimeInterval, now: Date) -> (used: Double?, elapsed: Double?) {
        guard let window else { return (nil, nil) }
        if let at = window.resetsAt, at <= now { return (0, nil) }
        return (1 - min(max(window.left, 0), 1), gone(resetsAt: window.resetsAt, length: length, now: now))
    }

    /// Length of the calendar month that ends at `end` (Windows `end - end.AddMonths(-1)`), in UTC.
    static func monthBefore(_ end: Date) -> TimeInterval {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let start = calendar.date(byAdding: .month, value: -1, to: end) else { return 30 * 86400 }
        return end.timeIntervalSince(start)
    }

    /// Codex's pill window as Windows takes it (DockPills: `_codexWeekly.Current`): the week the weekly reader worked
    /// out from Codex's own logs (every request logs the percent) and the asked readings, so a turn shows within a
    /// minute; before that reader knows a week, the last asked reading.
    public static func codexWindow(week: CodexWeek?, asked: LimitWindow?) -> LimitWindow? {
        guard let week else { return asked }
        return LimitWindow(name: "주간", percent: week.account, resetsAt: Date(milliseconds: week.resetMs))
    }

    static func share(_ percent: Int) -> Double { Double(min(max(percent, 0), 100)) / 100 }

    /// DockPillsMath.Build. `codex`, `claude` are each service's weekly window ("주간"); `openCode` is Go's monthly window
    /// ("월간", Windows d6e25f5 — user 2026-12-05 "오픈코드는 월간으로 해야할듯").
    /// Codex and OpenCode past their reset read as unused again; Claude's reading is kept as is (Windows rule).
    /// Silk Compute is appended at the end ONLY when configured (`includeSilkCompute`) or a cached balance exists;
    /// it shows prepaid credit balance text only (`used = nil`, `elapsed = nil`).
    public static func build(antigravity: AntigravityQuota.Reading?, codex: LimitWindow?, claude: LimitWindow?,
                             openCode: LimitWindow?, silkComputeBalance: Double? = nil,
                             includeSilkCompute: Bool = false, now: Date) -> [LimitPill] {
        let five = window(antigravity?.fiveHours, length: fiveHours, now: now)
        let weekly = window(antigravity?.week, length: week, now: now)
        func pill(_ w: LimitWindow?, resetMeansUnused: Bool) -> (used: Double?, elapsed: Double?) {
            guard let w else { return (nil, nil) }
            if resetMeansUnused, let at = w.resetsAt, at <= now { return (0, nil) }
            return (share(w.percent), gone(resetsAt: w.resetsAt, length: week, now: now))
        }
        let c = pill(codex, resetMeansUnused: true)
        let cl = pill(claude, resetMeansUnused: false)
        // The month is the calendar month before the reset, so the time bar fits 28- to 31-day months.
        var o = pill(openCode, resetMeansUnused: true)
        if o.elapsed != nil, let end = openCode?.resetsAt { o.elapsed = gone(resetsAt: end, length: monthBefore(end), now: now) }
        var pills = [
            LimitPill(service: .antigravity, name: "AG", tag: "5h", used: five.used, elapsed: nil),
            LimitPill(service: .antigravity, name: "AG", tag: "주", used: weekly.used, elapsed: weekly.elapsed),
            LimitPill(service: .codex, name: "Codex", tag: nil, used: c.used, elapsed: c.elapsed),
            LimitPill(service: .claude, name: "Claude", tag: nil, used: cl.used, elapsed: cl.elapsed),
            LimitPill(service: .openCode, name: "OpenCode", tag: nil, used: o.used, elapsed: o.elapsed),
        ]
        let finiteBalance = silkComputeBalance.flatMap { $0.isFinite ? $0 : nil }
        if includeSilkCompute || finiteBalance != nil {
            pills.append(LimitPill(service: .silkCompute, name: "Silk", tag: nil, used: nil, elapsed: nil,
                                   text: finiteBalance.map { SilkCompute.formatBalance($0) }))
        }
        return pills
    }

    /// The services that have pills, in pill order, with their menu labels (Windows 설정 ▸ 도크 한도 알약 submenu).
    public static let services: [(service: PillService, label: String)] = [
        (.antigravity, "Antigravity (5시간·주간)"), (.codex, "Codex (주간)"), (.claude, "Claude (주간)"),
        (.openCode, "OpenCode (월간)"), (.silkCompute, "Silk Compute (잔액)"),
    ]

    /// Drops the pills of services switched off; the rest keep their order. Nothing left = nothing shown.
    public static func shown(_ pills: [LimitPill], _ isOn: (PillService) -> Bool) -> [LimitPill] {
        pills.filter { isOn($0.service) }
    }

    /// Which Go account's month the OpenCode pill shows: Go 2, then Go (1), then Go 3, then any other
    /// (OverlayContext.DockPills: `_openCodeGo2.Month ?? _openCodeGo.Month ?? _openCodeGo3.Month`).
    /// `number` is GoKeys.number of the key's name (1 for "OpenCode Go").
    public static func openCodeMonth(_ accounts: [(number: Int, month: LimitWindow?)]) -> LimitWindow? {
        let preferred = [2, 1, 3]
        let ordered = accounts.sorted { a, b in
            let ra = preferred.firstIndex(of: a.number) ?? preferred.count + a.number
            let rb = preferred.firstIndex(of: b.number) ?? preferred.count + b.number
            return ra < rb
        }
        return ordered.lazy.compactMap(\.month).first
    }

    /// What changes the picture: numbers/text, colours, the time bar (to the percent) and which pills have their logo.
    public static func key(_ pills: [LimitPill], hasLogo: (PillService) -> Bool) -> String {
        pills.map { p in
            "\(p.service.rawValue)\(p.tag ?? "")\(p.displayText)\(p.isUnknown ? "u" : "v")\(p.used.map { level($0).rawValue } ?? "")"
                + "\(p.elapsed.map { Int(($0 * 100).rounded()) } ?? -1)\(hasLogo(p.service))"
        }.joined(separator: "|")
    }

    /// Short text for the status item's tooltip: "AG 5h 1% · AG 주 61% · Codex 36% · Claude — · OpenCode 12% · Silk $9.99".
    public static func summary(_ pills: [LimitPill]) -> String {
        pills.map { "\($0.name)\($0.tag.map { " " + $0 } ?? "") \($0.displayText)" }.joined(separator: " · ")
    }
}

/// Codex's mark on the pills in one ink (Windows DockLogos.Monochrome): white on a dark bar, black on a light one, so
/// it reads on both. Each pixel keeps its dark strokes and drops the light tile and rim:
/// lightness = 0.2126 R + 0.7152 G + 0.0722 B (0...1), keep = clamp((0.75 − lightness) / 0.25, 0, 1),
/// alpha out = alpha in × keep, colour = the ink. On the Mac the icon's see-through shadow is dropped too (see `pixel`).
public enum LogoInk {
    /// Only Codex's mark changes; the other services keep their own colours.
    public static func applies(to service: PillService) -> Bool { service == .codex }

    /// How much of a pixel stays, from its un-premultiplied colour (each 0...1).
    public static func keep(r: Double, g: Double, b: Double) -> Double {
        let lightness = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return min(max((0.75 - lightness) / 0.25, 0), 1)
    }

    /// One RGBA8 premultiplied pixel turned into the ink (white when `dark`, else black), premultiplied.
    public static func pixel(_ p: (r: UInt8, g: UInt8, b: UInt8, a: UInt8), dark: Bool) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        guard p.a > 0 else { return (0, 0, 0, 0) }
        let a = Double(p.a) / 255
        let k = keep(r: Double(p.r) / 255 / a, g: Double(p.g) / 255 / a, b: Double(p.b) / 255 / a)
        // Mac only: an app icon carries a soft dark shadow round its tile, which the lightness rule would keep as a faint
        // square; the shadow is see-through, the tile is not, so see-through pixels fade out (alpha 0.6 → 0.95).
        let solid = min(max((a - 0.6) / 0.35, 0), 1)
        let out = UInt8((solid * k * 255).rounded())
        return dark ? (out, out, out, out) : (0, 0, 0, out)
    }
}

// MARK: colours

/// DockPillsMath.Render's colours, RGBA 0...255.
public struct PillRGBA: Equatable, Sendable {
    public let r: Int, g: Int, b: Int, a: Int
    public init(_ r: Int, _ g: Int, _ b: Int, _ a: Int = 255) { self.r = r; self.g = g; self.b = b; self.a = a }
}

public struct LimitPillPalette: Equatable, Sendable {
    public let track, outline, divider, value, tag, unknown, timeTrack, timeFill: PillRGBA
    public let fresh, middle, soon: PillRGBA

    public func fill(_ level: LimitPillLevel) -> PillRGBA {
        switch level { case .fresh: return fresh; case .middle: return middle; case .soon: return soon }
    }

    public static let dark = LimitPillPalette(
        track: PillRGBA(50, 53, 62), outline: PillRGBA(255, 255, 255, 52), divider: PillRGBA(255, 255, 255, 62),
        value: PillRGBA(255, 255, 255), tag: PillRGBA(255, 255, 255, 225), unknown: PillRGBA(255, 255, 255, 130),
        timeTrack: PillRGBA(255, 255, 255, 56), timeFill: PillRGBA(245, 246, 249, 208),
        fresh: PillRGBA(46, 174, 108), middle: PillRGBA(218, 146, 24), soon: PillRGBA(232, 72, 64))

    public static let light = LimitPillPalette(
        track: PillRGBA(255, 255, 255, 252), outline: PillRGBA(0, 0, 0, 48), divider: PillRGBA(0, 0, 0, 52),
        value: PillRGBA(18, 20, 24), tag: PillRGBA(18, 20, 24, 190), unknown: PillRGBA(18, 20, 24, 110),
        timeTrack: PillRGBA(0, 0, 0, 46), timeFill: PillRGBA(24, 26, 31, 178),
        fresh: PillRGBA(66, 198, 126), middle: PillRGBA(242, 168, 34), soon: PillRGBA(242, 100, 92))

    public static func of(dark: Bool) -> LimitPillPalette { dark ? .dark : .light }
}

// MARK: layout

/// DockPillsMath.Render's geometry, in points with the origin at the top left (y down). `scale` is Windows' dpi / 96;
/// in the menu bar it is the bar's thickness / 28 (the picture is 27.5 units tall at scale 1).
public struct LimitPillsLayout: Equatable, Sendable {
    public enum TextStyle: Sendable { case value, tag, tagKorean, name }

    public struct Item: Equatable, Sendable {
        public var divider: CGRect?
        public var logo: CGRect?
        public var name: CGPoint?
        public var pill: CGRect
        /// The pill's outline and track, inset by half the stroke.
        public var outer: CGRect
        /// The used share's fill, nil when nothing is used or unknown.
        public var fill: CGRect?
        public var tag: CGPoint?
        public var tagStyle: TextStyle
        public var value: CGPoint
        public var bar: CGRect?
        public var barFill: CGRect?
    }

    public var width: CGFloat
    public var height: CGFloat
    public var logoSize: CGFloat
    public var radius: CGFloat
    public var stroke: CGFloat
    public var barRadius: CGFloat
    public var fonts: (value: CGFloat, tag: CGFloat, tagKorean: CGFloat)
    public var items: [Item]

    public static func == (a: LimitPillsLayout, b: LimitPillsLayout) -> Bool {
        a.width == b.width && a.height == b.height && a.items == b.items
    }

    /// Font sizes in points at this scale (Windows pixels at 96 dpi = points): value 11.5 semibold, tag 9.5 semibold,
    /// a Korean tag 8.6 bold.
    public static func fontSizes(scale: CGFloat) -> (value: CGFloat, tag: CGFloat, tagKorean: CGFloat) {
        let s = scale > 0 ? scale : 1
        return (11.5 * s, 9.5 * s, 8.6 * s)
    }

    public static func logoSize(scale: CGFloat) -> CGFloat { ((scale > 0 ? scale : 1) * 22).rounded() }

    static func isKorean(_ text: String) -> Bool { text.unicodeScalars.contains { $0.value >= 0xAC00 && $0.value <= 0xD7A3 } }

    /// `measure` gives a text's size in the style's font at this scale; `hasLogo` whether the service's icon is there.
    public static func make(_ pills: [LimitPill], scale: CGFloat, hasLogo: (PillService) -> Bool,
                            measure: (String, TextStyle) -> CGSize) -> LimitPillsLayout {
        let s = scale > 0 ? scale : 1
        func px(_ dip: CGFloat) -> CGFloat { dip * s }
        let pillH = px(22.5), barGap = px(2.0), barH = px(2.5)
        let height = (px(22.5 + 2.0 + 2.5 + 0.5)).rounded(.up)
        let radius = px(4.5), stroke = px(1.0)
        let logoSize = logoSize(scale: s)
        let logoGap = px(6), innerGap = px(6), serviceGap = px(19), padX = px(7)

        func joined(_ i: Int) -> Bool { i > 0 && pills[i].service == pills[i - 1].service }
        func gapBefore(_ i: Int) -> CGFloat { i == 0 ? 0 : joined(i) ? innerGap : serviceGap }

        var pillW = px(64)
        var parts: [(logo: Bool, nameSize: CGSize, lead: CGFloat, tagStyle: TextStyle, tagSize: CGSize, valueSize: CGSize)] = []
        for (i, pill) in pills.enumerated() {
            let isJoined = joined(i)
            let logo = !isJoined && hasLogo(pill.service)
            let nameSize = !isJoined && !logo ? measure(pill.name, .name) : .zero
            let lead = isJoined ? 0 : (logo ? logoSize : nameSize.width) + logoGap
            let tagStyle: TextStyle = pill.tag.map(isKorean) == true ? .tagKorean : .tag
            let tagSize = pill.tag.map { measure($0, tagStyle) } ?? .zero
            let valueSize = measure(pill.displayText, .value)
            pillW = max(pillW, tagSize.width + valueSize.width + 2 * padX)
            parts.append((logo, nameSize, lead, tagStyle, tagSize, valueSize))
        }
        let total = pills.indices.reduce(CGFloat(0)) { $0 + gapBefore($1) + parts[$1].lead + pillW }
        let width = max(1, total.rounded(.up))

        var items: [Item] = []
        var x: CGFloat = 0
        for (i, pill) in pills.enumerated() {
            let part = parts[i]
            var divider: CGRect?
            if i > 0 && !joined(i) {
                divider = CGRect(x: x + (serviceGap - stroke) / 2, y: px(2.5), width: stroke, height: pillH + barGap + barH - px(5))
            }
            x += gapBefore(i)
            var logo: CGRect?, name: CGPoint?
            if !joined(i) {
                if part.logo { logo = CGRect(x: x, y: (pillH - logoSize) / 2, width: logoSize, height: logoSize) }
                else { name = CGPoint(x: x, y: (pillH - part.nameSize.height) / 2 + px(0.35)) }
            }
            let box = CGRect(x: x + part.lead, y: 0, width: pillW, height: pillH)
            let outer = box.insetBy(dx: stroke / 2, dy: stroke / 2)
            var fill: CGRect?
            if let share = pill.used, share > 0 {
                fill = CGRect(x: outer.minX, y: outer.minY, width: max(px(2.8), outer.width * min(max(share, 0), 1)), height: outer.height)
            }
            var tag: CGPoint?
            if pill.tag != nil {
                tag = CGPoint(x: box.minX + padX,
                              y: box.minY + (box.height - part.tagSize.height) / 2 + (part.tagStyle == .tagKorean ? px(0.1) : px(0.35)))
            }
            let valueX = pill.tag == nil ? box.minX + (box.width - part.valueSize.width) / 2 : box.maxX - padX - part.valueSize.width
            let value = CGPoint(x: valueX, y: box.minY + (box.height - part.valueSize.height) / 2)
            var bar: CGRect?, barFill: CGRect?
            if let gone = pill.elapsed {
                let b = CGRect(x: box.minX, y: box.maxY + barGap, width: box.width, height: barH)
                bar = b
                if gone > 0 { barFill = CGRect(x: b.minX, y: b.minY, width: max(barH, b.width * min(max(gone, 0), 1)), height: barH) }
            }
            items.append(Item(divider: divider, logo: logo, name: name, pill: box, outer: outer, fill: fill, tag: tag,
                              tagStyle: part.tagStyle, value: value, bar: bar, barFill: barFill))
            x = box.maxX
        }
        return LimitPillsLayout(width: width, height: height, logoSize: logoSize, radius: radius, stroke: stroke,
                                barRadius: barH / 2, fonts: fontSizes(scale: s), items: items)
    }
}
