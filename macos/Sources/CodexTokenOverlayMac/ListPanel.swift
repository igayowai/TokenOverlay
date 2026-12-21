import AppKit
import CodexTokenCore

// The Ctrl list (Windows TokenStripForm.DrawPanel with ShowHistory, HistoryColumnGrowth, HistoryNameWidth,
// OverlayLayout.PanelWidth): tables sharing seven column lines, section lines between tables, footer lines.

/// Sizes of the list at scale 100 % (OverlayRenderMetrics, OverlayLayout constants).
struct ListMetrics {
    let capsule = CapsuleMetrics()
    let header = NSFont.systemFont(ofSize: 17.33, weight: .semibold)
    let panelRadius: CGFloat = 14
    let padding: CGFloat = 14
    let headerHeight: CGFloat = 22
    /// 30, or down to 24 when that makes the list fit (ListFit).
    var rowHeight: CGFloat = 30
    /// CompactPanelChromeHeightDip.
    let chrome: CGFloat = 54
    /// HistoryFixedWidthDip: the six fixed columns with the panel's padding.
    let fixedWidth: CGFloat = 406
    static let parts: [CGFloat] = [11, 14, 21, 18, 14, 15]
    var gap: CGFloat { max(4, (rowHeight / 6).rounded(.down)) }

    // The week section (TokenStripForm: LoginActionFont, DrawUsageShare's Bahnschrift SemiBold × 1.15, WeeklyDot/Gap).
    let bold = NSFont.boldSystemFont(ofSize: 13.33)
    let loginAction = NSFont.boldSystemFont(ofSize: 13.33 * 1.15)
    let figures = NSFont.monospacedDigitSystemFont(ofSize: 13.33 * 1.15, weight: .semibold)
    static let loginRedDark = NSColor(srgbRed: 255 / 255, green: 92 / 255, blue: 92 / 255, alpha: 1)
    static let loginRedLight = NSColor(srgbRed: 206 / 255, green: 32 / 255, blue: 41 / 255, alpha: 1)
    /// Other people's part of the week (PersonColor).
    static let person = NSColor(srgbRed: 214 / 255, green: 140 / 255, blue: 48 / 255, alpha: 1)
    var weekDot: CGFloat { CGFloat(WeeklySplit.dot(lineHeight: Double(capsule.textHeight(capsule.label)))) }
    var weekGap: CGFloat { CGFloat(WeeklySplit.gap(lineHeight: Double(capsule.textHeight(capsule.label)))) }

    /// Width a footer line's text needs (HistoryFooterWidth without the panel's padding and 4).
    func footerWidth(_ line: String) -> CGFloat {
        CGFloat(WeeklySplit.width(line, lineHeight: Double(capsule.textHeight(capsule.label))) { text, font in
            Double(capsule.width(text, font == .bold ? bold : font == .action ? loginAction : capsule.label))
        })
    }

    // The Claude cache sessions (TokenStripForm.MeasureSessions with the label font and the capsule's value font).
    func sessionWidth(_ text: String, _ font: SessionFont) -> Double {
        Double(capsule.width(text, font == .label ? capsule.label : capsule.value))
    }
    var valueHeight: Double { Double(capsule.textHeight(capsule.value)) }
    func sessionColumns(_ rows: [ClaudeCacheSessionRow]) -> SessionList.Columns {
        SessionList.columns(rows, valueHeight: valueHeight, measure: sessionWidth)
    }
}

/// Where the list's columns go and how big it is.
struct ListLayout {
    var size: NSSize
    /// Pixels each fixed column grows past its share so its widest text fits (HistoryColumnGrowth).
    var growth: [CGFloat]
    var nameWidth: CGFloat

    static func measure(_ c: ListContent, m: ListMetrics = ListMetrics()) -> ListLayout {
        let label = m.capsule.label, value = m.capsule.value
        func w(_ s: String, _ f: NSFont) -> CGFloat { m.capsule.width(s, f) }
        var growth = Array(repeating: CGFloat(0), count: ListMetrics.parts.count)
        var name: CGFloat = 0
        if !c.tables.isEmpty {
            let rows = c.tables.flatMap(\.rows)
            name = (c.tables.flatMap { $0.rows.map(\.modelName) + [$0.header[6]] }.map { w($0, label) }.max() ?? 0) + 4
            let whole = m.fixedWidth - 2 * m.padding
            let gap = m.gap
            let slot = w(" 00초", value)
            func head(_ i: Int) -> CGFloat { c.tables.map { w($0.header[i], label) }.max() ?? 0 }
            func numbers(_ pick: (HistoryRow) -> String, _ i: Int) -> CGFloat {
                max(rows.map { w(pick($0), value) }.max() ?? 0, head(i)) + 2 * gap + 2
            }
            func time(_ text: String) -> CGFloat {
                guard let split = text.lastIndex(of: " ") else { return w(text, value) + 2 * gap + 2 }
                return w(String(text[..<split]), value) + 2 * gap + slot + 2
            }
            let need: [CGFloat] = [
                max(rows.map { w($0.when, label) }.max() ?? 0, head(0)) + gap + 2,
                numbers(\.tokens, 1),
                max(rows.map { time($0.seconds) }.max() ?? 0, head(2) + 2 * gap + 2),
                numbers(\.rate, 3),
                numbers(\.model, 4),
                numbers(\.cache, 5),
            ]
            for i in growth.indices { growth[i] = max(0, need[i] - (whole * ListMetrics.parts[i] / 95).rounded(.down)) }
        }
        let tableWidth = c.tables.isEmpty ? 0 : m.fixedWidth + growth.reduce(0, +) + name
        let footerWidth = c.footerLines.isEmpty ? 0
            : (c.footerLines.map { m.footerWidth($0) }.max() ?? 0) + 4 + 2 * m.padding
        let titleWidth = (c.tables.map { w($0.title, m.header) } + [w(c.title + " · 고정됨", m.header)]).max().map { $0 + 2 * m.padding } ?? 0
        // The session list is as wide as its rows (OverlayLayout.PanelWidth: the wider of the sessions, the footer and
        // the table), its section title too.
        let sessionWidth = c.sessions.map {
            max(CGFloat(SessionList.width($0, valueHeight: m.valueHeight, measure: m.sessionWidth)) + 2 * m.padding,
                c.sessionTitle ? w(ListContent.sessionsTitle, m.header) + 2 * m.padding : 0)
        } ?? 0
        let m6Width: CGFloat = c.m6Lines.isEmpty ? 0 : max(
            (c.m6Lines.map { w($0, label) }.max() ?? 0) + 4 + 2 * m.padding,
            c.m6Title ? w(ListContent.m6SectionTitle, m.header) + 2 * m.padding : 0
        )
        let width = ceil(max(tableWidth, footerWidth, titleWidth, sessionWidth, m6Width))
        let height = m.chrome + CGFloat(c.rowCount) * m.rowHeight
        return ListLayout(size: NSSize(width: width, height: height), growth: growth, nameWidth: name)
    }
}

final class ListView: NSView {
    var content: ListContent? { didSet { if oldValue != content { relayout() } } }
    var pinned = false { didSet { if oldValue != pinned { needsDisplay = true } } }
    var theme = CapsuleTheme.dark { didSet { needsDisplay = true } }
    /// A click anywhere else on the list (pins it, or closes a pinned one).
    var onClick: (() -> Void)?
    /// A session's 압축, 유지 or 핑 that can be pressed (a greyed one does nothing).
    var onSession: ((String, SessionButton) -> Void)?
    /// The week's login line ("… · 눌러서 다시 로그인").
    var onLogin: (() -> Void)?
    private(set) var layout = ListLayout(size: NSSize(width: 200, height: 54), growth: [], nameWidth: 0)
    private var m = ListMetrics()
    /// ListFit's row height (unscaled points).
    var rowHeight: CGFloat = 30 { didSet { if oldValue != rowHeight { m.rowHeight = rowHeight; relayout() } } }

    override var isFlipped: Bool { true }
    override var fittingSize: NSSize { layout.size }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) {
        switch click(at: convert(event.locationInWindow, from: nil)) {
        case .session(let id, let button): onSession?(id, button)
        case .nothing: break
        case .login: onLogin?()
        case .other: onClick?()
        }
    }

    /// What a click at this point (in the view's bounds) does (TokenStripForm.OnMouseUp).
    func click(at point: NSPoint) -> ListClick {
        ListClick.at(point, buttons: sessionButtons(), loginLine: loginLine())
    }

    /// The first row's top (rows are counted from it, under the panel's title).
    private var rowsTop: CGFloat { bounds.maxY - m.padding - m.rowHeight * CGFloat(content?.rowCount ?? 0) }

    /// Where each session's 압축, 유지 and 핑 are: drawn there and clicked there (TokenStripForm.SessionButtons).
    func sessionButtons() -> [SessionList.Button] {
        guard let c = content, let rows = c.sessions, !rows.isEmpty else { return [] }
        return SessionList.buttons(rows, columns: m.sessionColumns(rows), right: Double(bounds.maxX - m.padding),
                                   top: Double(rowsTop + CGFloat(c.sessionsTopRow) * m.rowHeight), rowHeight: Double(m.rowHeight))
    }

    /// The login line's text, the whole of which opens the sign-in (TokenStripForm._loginLine).
    func loginLine() -> NSRect? {
        guard let c = content, let row = c.loginRow, let line = c.footerLines.first(where: WeeklySplit.isLogin) else { return nil }
        let left = bounds.minX + m.padding, width = bounds.width - 2 * m.padding
        return NSRect(x: left, y: rowsTop + CGFloat(row) * m.rowHeight, width: min(width, m.footerWidth(line)), height: m.rowHeight)
    }

    private func relayout() {
        if let content { layout = ListLayout.measure(content, m: m) }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let c = content else { return }
        let t = theme
        let bounds = self.bounds
        t.background.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: m.panelRadius, yRadius: m.panelRadius).fill()
        let content = bounds.insetBy(dx: m.padding, dy: m.padding)
        let label = m.capsule.label, value = m.capsule.value
        cell(pinned ? c.title + " · 고정됨" : c.title, m.header, t.value,
             NSRect(x: content.minX, y: content.minY, width: content.width, height: m.headerHeight), align: .left)

        let rowH = m.rowHeight
        let top = bounds.maxY - m.padding - rowH * CGFloat(c.rowCount)
        let fixed = content.width - layout.nameWidth - layout.growth.reduce(0, +)
        func edge(_ part: CGFloat) -> CGFloat { content.minX + (fixed * part / 95).rounded(.down) }
        var lines: [CGFloat] = []
        var part: CGFloat = 0, grown: CGFloat = 0
        for i in ListMetrics.parts.indices {
            part += ListMetrics.parts[i]
            grown += layout.growth.isEmpty ? 0 : layout.growth[i]
            lines.append(edge(part) + grown)
        }
        let gap = m.gap

        func hLine(_ y: CGFloat, from x0: CGFloat, to x1: CGFloat, color: NSColor, width: CGFloat = 1) {
            color.setStroke()
            let p = NSBezierPath()
            p.move(to: NSPoint(x: x0, y: y.rounded(.down) + width / 2))
            p.line(to: NSPoint(x: x1, y: y.rounded(.down) + width / 2))
            p.lineWidth = width
            p.stroke()
        }
        func number(_ s: String, _ font: NSFont, _ color: NSColor, _ left: CGFloat, _ right: CGFloat, _ y: CGFloat, header: Bool) {
            if header { cell(s, font, color, NSRect(x: left, y: y, width: right - left, height: rowH), align: .center) }
            else { cell(s, font, color, NSRect(x: left + gap, y: y, width: right - left - 2 * gap, height: rowH), align: .right) }
        }
        func row(_ index: Int, _ r: HistoryRow, header: Bool) {
            let y = top + CGFloat(index) * rowH
            let font = header ? label : value
            if !header { hLine(y, from: content.minX, to: content.maxX, color: t.divider) }
            cell(r.when, label, t.label, NSRect(x: content.minX, y: y, width: lines[0] - gap - content.minX, height: rowH), align: .left)
            number(r.tokens, font, header ? t.label : t.value, lines[0], lines[1], y, header: header)
            let secondsColor = header ? t.label : t.value
            if !header, let split = r.seconds.lastIndex(of: " ") {
                // "11분 38초" over "3분 1초": the seconds get a two-digit slot so 분 and 초 each line up.
                let slot = m.capsule.width(" 00초", font)
                number(String(r.seconds[r.seconds.index(after: split)...]), font, secondsColor, lines[2] - slot - 2 * gap, lines[2], y, header: false)
                number(String(r.seconds[..<split]), font, secondsColor, lines[1], lines[2] - slot, y, header: false)
            } else {
                number(r.seconds, font, secondsColor, lines[1], lines[2], y, header: header)
            }
            number(r.rate, font, header ? t.label : t.accent, lines[2], lines[3], y, header: header)
            number(r.model, font, header ? t.label : t.value, lines[3], lines[4], y, header: header)
            number(r.cache, font, header ? t.label : t.value, lines[4], lines[5], y, header: header)
            cell(r.modelName, label, t.label, NSRect(x: lines[5] + gap, y: y, width: content.maxX - lines[5] - gap, height: rowH), align: .left)
        }
        // Between sections: a line across the whole panel, thicker and stronger than the table's ("섹션별 구분선좀 두껍고
        // 진하게", 2026-11-12).
        func sectionLine(_ y: CGFloat) { hLine(y, from: bounds.minX + 1, to: bounds.maxX - 2, color: t.label.withAlphaComponent(230 / 255), width: 2.5) }

        for (index, table) in c.tables.enumerated() {
            let headerRow = c.headerRow(index)
            if c.titleRow(index) {
                let y = top + CGFloat(headerRow - 1) * rowH
                sectionLine(y)
                cell(table.title, m.header, t.value, NSRect(x: content.minX, y: y, width: content.width, height: rowH), align: .left)
            }
            row(headerRow, HistoryRow(when: table.header[0], tokens: table.header[1], seconds: table.header[2], rate: table.header[3],
                                      model: table.header[4], modelName: table.header[6], cache: table.header[5]), header: true)
            for (i, r) in table.rows.enumerated() {
                if r.cache == GoTable.blocked {
                    // A window whose limit is reached: the whole row on red ("막힘있으면 그 줄은 빨간배경으로", 2026-11-14).
                    let light = t.background == CapsuleTheme.light.background
                    (light ? NSColor(srgbRed: 206 / 255, green: 32 / 255, blue: 41 / 255, alpha: 70 / 255)
                           : NSColor(srgbRed: 200 / 255, green: 40 / 255, blue: 40 / 255, alpha: 120 / 255)).setFill()
                    NSRect(x: content.minX, y: top + CGFloat(headerRow + i + 1) * rowH, width: content.width, height: rowH).fill()
                }
                row(headerRow + i + 1, r, header: false)
            }
            t.divider.setStroke()
            for x in lines {
                let p = NSBezierPath()
                p.move(to: NSPoint(x: x.rounded(.down) + 0.5, y: top + CGFloat(headerRow) * rowH))
                p.line(to: NSPoint(x: x.rounded(.down) + 0.5, y: top + CGFloat(headerRow + table.rows.count + 1) * rowH))
                p.lineWidth = 1
                p.stroke()
            }
        }
        // Under the tables the sessions are their own section.
        if c.sessionTitle {
            let y = top + CGFloat(c.tableRows) * rowH
            sectionLine(y)
            cell(ListContent.sessionsTitle, m.header, t.value, NSRect(x: content.minX, y: y, width: content.width, height: rowH), align: .left)
        }
        if let sessions = c.sessions {
            drawSessions(sessions, left: content.minX, right: content.maxX, top: top + CGFloat(c.sessionsTopRow) * rowH)
        }
        let stale = c.footerLines.contains(where: WeeklySplit.isStale)
        var usage = (bar: NSRect.zero, label: NSRect.zero)
        for (index, line) in c.footerLines.enumerated() {
            let y = top + CGFloat(c.footerRow(index)) * rowH
            // The footer under the tables is a section of its own; under the Claude sessions it keeps the thin line
            // (user, 2026-11-12: "클로드 캐시 세션쪽은 구분선 기존처럼").
            if index == 0 && c.sessions != nil { hLine(y, from: content.minX, to: content.maxX, color: t.divider) }
            else if index == 0 && !c.tables.isEmpty { sectionLine(y) }
            if let week = WeeklySplit.parseLine(line) {
                // The week (usage and reset) is its own section: a line across the whole panel above it. Under the
                // Claude sessions every line stays as it was (user, 2026-11-12: "클로드 캐시 세션 이라는 제목 밑에있는 모든
                // 구분선은 기존처럼"): a thin one, Label α110.
                if index > 0 && c.sessions != nil {
                    hLine(y, from: bounds.minX + 1, to: bounds.maxX - 2, color: t.label.withAlphaComponent(110 / 255))
                } else if index > 0 { sectionLine(y) }
                usage = drawWeeklyBar(week, left: content.minX, right: content.maxX, y: y, stale: stale)
                continue
            }
            if let reset = WeeklySplit.parseReset(line) {
                // The week's time line right under the usage bar, its text on the row after.
                drawWeekTime(reset, left: content.minX, right: content.maxX, y: y, usage: usage)
                drawResetLine(reset, left: content.minX, right: content.maxX, y: y + rowH)
                continue
            }
            if WeeklySplit.isLogin(line) {
                // What happened in grey, then the action in large bold red (LoginActionFont, LoginRedLight/Dark).
                let said = String(line.dropLast(WeeklySplit.loginAction.count))
                cell(said, label, t.label, NSRect(x: content.minX, y: y, width: content.width, height: rowH), align: .left)
                let actionLeft = content.minX + m.capsule.width(said, label) + 2
                cell(WeeklySplit.loginAction, m.loginAction, isLight ? ListMetrics.loginRedLight : ListMetrics.loginRedDark,
                     NSRect(x: actionLeft, y: y, width: content.maxX - actionLeft, height: rowH), align: .left)
                continue
            }
            cell(line, label, WeeklySplit.isStale(line) ? t.label : t.value,
                 NSRect(x: content.minX, y: y, width: content.width, height: rowH), align: .left)
        }
        if !c.m6Lines.isEmpty {
            var m6Row = c.m6TopRow
            if c.m6Title {
                let titleY = top + CGFloat(m6Row) * rowH
                sectionLine(titleY)
                cell(ListContent.m6SectionTitle, m.header, t.value,
                     NSRect(x: content.minX, y: titleY, width: content.width, height: rowH), align: .left)
                m6Row += 1
            }
            for (index, line) in c.m6Lines.enumerated() {
                let y = top + CGFloat(m6Row + index) * rowH
                if index > 0 {
                    hLine(y, from: content.minX, to: content.maxX, color: t.divider)
                }
                let color = (index == 0 && !line.contains("미확인")) ? t.value : t.m6Muted
                cell(line, label, color, NSRect(x: content.minX, y: y, width: content.width, height: rowH), align: .left)
            }
        }
    }

    /// The Claude sessions whose cache is alive, one row each (TokenStripForm.DrawSessions): name, time left and size
    /// (accent when close), what the plugin will do or did, and 압축 · 유지 · 핑 at the right edge as pill outlines in
    /// the accent colour, the divider colour when they cannot be pressed; 유지 filled while on, 압축 while it waits for
    /// its second press. None: the one line "핑할 세션 없음".
    private func drawSessions(_ sessions: [ClaudeCacheSessionRow], left: CGFloat, right: CGFloat, top: CGFloat) {
        let t = theme, rowH = m.rowHeight, label = m.capsule.label, value = m.capsule.value
        func text(_ s: String, _ font: NSFont, _ color: NSColor, _ x: CGFloat, _ width: CGFloat, _ y: CGFloat) {
            cell(s, font, color, NSRect(x: x, y: y, width: width, height: rowH), align: .left)
        }
        guard !sessions.isEmpty else {
            text(ClaudeCachePings.noneText, label, t.label, left, right - left, top)
            return
        }
        let columns = m.sessionColumns(sessions)
        let gap = CGFloat(columns.gap)
        for (index, row) in sessions.enumerated() {
            let y = top + CGFloat(index) * rowH
            if index > 0 {
                t.divider.setStroke()
                let p = NSBezierPath()
                p.move(to: NSPoint(x: left, y: y.rounded(.down) + 0.5))
                p.line(to: NSPoint(x: right, y: y.rounded(.down) + 0.5))
                p.lineWidth = 1
                p.stroke()
            }
            var x = left
            text(row.name, value, t.value, x, CGFloat(columns.name), y)
            x += CGFloat(columns.name) + gap
            text(row.left, value, row.soon ? t.accent : t.value, x, CGFloat(columns.left), y)
            x += CGFloat(columns.left) + gap
            text(row.state, label, t.label, x, CGFloat(columns.state), y)
        }
        for button in sessionButtons() {
            let color = button.enabled ? t.accent : t.divider
            let line = max(1, rowH / 22)
            let box = NSRect(x: button.rect.minX, y: button.rect.minY, width: button.rect.width, height: button.rect.height)
            let shape = NSBezierPath(roundedRect: box.insetBy(dx: line / 2, dy: line / 2), xRadius: (box.height - line) / 2,
                                     yRadius: (box.height - line) / 2)
            if button.filled { color.setFill(); shape.fill() }
            shape.lineWidth = line
            color.setStroke()
            shape.stroke()
            cell(button.kind.title, value, button.filled ? t.background : button.enabled ? t.accent : t.label, box, align: .center)
        }
    }

    private var isLight: Bool { theme.background == CapsuleTheme.light.background }
    /// Text width as Windows' Width helper counts it (AutoCapsule.Width + 2).
    private func textWidth(_ s: String, _ font: NSFont) -> CGFloat { m.capsule.width(s, font) + 2 }

    /// The weekly line as a bar (TokenStripForm.DrawWeeklyBar): "이번주 17(토)~" at the left, each part's dot and share
    /// then "계정 38%" from the right, and on the next row the bar across the panel (its right end is the limit), 70 % of
    /// a row tall with the account's share written in it. This PC's part in the accent colour, other devices lighter,
    /// people amber, elsewhere grey; the Mac's account-only line (no split yet) fills the account's share in the accent.
    /// Stale: the percent is an old one, so the bar and its dots are one grey. Returns the bar and where the share went.
    private func drawWeeklyBar(_ week: WeeklySplit.Bar, left: CGFloat, right: CGFloat, y: CGFloat, stale: Bool) -> (bar: NSRect, label: NSRect) {
        let t = theme, rowH = m.rowHeight, font = m.capsule.label, bold = m.bold
        func text(_ s: String, _ f: NSFont, _ color: NSColor, _ x0: CGFloat, _ x1: CGFloat) {
            cell(s, f, color, NSRect(x: x0, y: y, width: max(0, x1 - x0), height: rowH), align: .left)
        }
        let parts = week.parts.isEmpty ? [WeeklySplit.Part("계정", week.account)] : week.parts
        let firstPerson = parts.count - 1 - week.people
        func color(_ index: Int) -> NSColor {
            if stale { return t.label }
            if week.parts.isEmpty || index == 0 { return t.accent }
            if index == parts.count - 1 { return t.label.withAlphaComponent(150 / 255) }
            if index >= firstPerson {
                return ListMetrics.person.withAlphaComponent((index - firstPerson) % 2 == 0 ? 1 : 150 / 255)
            }
            return t.accent.withAlphaComponent((index - 1) % 2 == 0 ? 160 / 255 : 80 / 255)
        }
        var head = left
        if let who = week.who {
            // Another account's week leads with its name, in bold, so it is not taken for the user's own.
            text(who + " · ", bold, t.accent, head, right)
            head += textWidth(who + " · ", bold)
        }
        text("이번주 " + week.since, font, t.value, head, right)
        var x = right
        let total = "\(week.account)%"
        text(total, bold, t.value, x - textWidth(total, bold), x)
        x -= textWidth(total, bold)
        text("계정 ", font, t.label, x - textWidth("계정 ", font), x)
        x -= textWidth("계정 ", font)
        let dot = m.weekDot, gap = m.weekGap
        for (index, part) in week.parts.enumerated().reversed() {
            x -= gap
            let share = "\(part.name) \(part.percent)%"
            text(share, font, t.value, x - textWidth(share, font), x)
            x -= textWidth(share, font) + (dot / 2).rounded(.down)
            color(index).setFill()
            NSBezierPath(ovalIn: NSRect(x: x - dot, y: y + ((rowH - dot) / 2).rounded(.down), width: dot, height: dot)).fill()
            x -= dot
        }

        // Thick enough for the account's share written in it.
        let barHeight = max(6, (rowH * 7 / 10).rounded(.down))
        let room = ((rowH - barHeight) / 2).rounded(.down)
        let bar = NSRect(x: left, y: y + rowH + room - min((rowH / 6).rounded(.down), room), width: right - left, height: barHeight)
        let shape = NSBezierPath(roundedRect: bar, xRadius: barHeight / 2, yRadius: barHeight / 2)
        t.track.setFill()
        shape.fill()
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        var from = bar.minX
        for (index, part) in parts.enumerated() {
            let width = bar.width * CGFloat(min(max(part.percent, 0), 100)) / 100
            color(index).setFill()
            NSRect(x: from, y: bar.minY, width: width, height: bar.height).fill()
            from += width
        }
        NSGraphicsContext.restoreGraphicsState()
        // The share in the bar: at the end of the used part when it fits there, else just after it.
        let used = left + (bar.width * CGFloat(min(max(week.account, 0), 100)) / 100).rounded(.down)
        let number = "\(week.account)%"
        let width = textWidth(number, m.figures)
        let inside = used - bar.minX >= width + bar.height / 2
        let at = inside ? used - width - (bar.height / 4).rounded(.down) : used + (bar.height / 4).rounded(.down)
        let label = NSRect(x: at, y: bar.minY, width: width, height: bar.height)
        cell(number, m.figures, inside ? t.background : t.value, label, align: .left)
        return (bar, label)
    }

    /// The reset line's text (DrawResetLine): when and how long is left at the left, "경과 34%" at the right.
    private func drawResetLine(_ reset: WeeklySplit.Reset, left: CGFloat, right: CGFloat, y: CGFloat) {
        let t = theme, font = m.capsule.label, bold = m.bold
        let share = WeeklySplit.elapsedText(reset)
        let x = right - textWidth(share, bold)
        func text(_ s: String, _ f: NSFont, _ color: NSColor, _ x0: CGFloat, _ x1: CGFloat) {
            cell(s, f, color, NSRect(x: x0, y: y, width: max(0, x1 - x0), height: m.rowHeight), align: .left)
        }
        text(share, bold, t.value, x, right)
        text("경과 ", font, t.label, x - textWidth("경과 ", font), x)
        text("\(reset.when) · \(reset.left)\(reset.extra)", font, t.value, left, x - textWidth("경과 ", font))
    }

    /// The week's time as a line of its own (DrawWeekTime): a thin track with a tick at each day, the part gone thicker,
    /// and a clock where the week stands now, with a dotted guide from it up through the usage bar.
    private func drawWeekTime(_ reset: WeeklySplit.Reset, left: CGFloat, right: CGFloat, y: CGFloat, usage: (bar: NSRect, label: NSRect)) {
        let t = theme, rowH = m.rowHeight
        let height = max(6, (rowH * 2 / 5).rounded(.down))
        let mid = y + ((rowH - height) / 2).rounded(.down) - (rowH / 6).rounded(.down) + height / 2
        let past = t.label.withAlphaComponent(150 / 255)
        let now = left + ((right - left) * CGFloat(reset.elapsed)).rounded()
        func line(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ color: NSColor, _ width: CGFloat, round: Bool = false) {
            let p = NSBezierPath()
            p.move(to: NSPoint(x: x0, y: y0))
            p.line(to: NSPoint(x: x1, y: y1))
            p.lineWidth = width
            if round { p.lineCapStyle = .round }
            color.setStroke()
            p.stroke()
        }
        let stroke = max(2, height / 3)
        line(left, mid, right, mid, t.track, stroke)
        for day in 0...7 {
            let x = left + (right - left) * CGFloat(day) / 7
            line(x, mid - height * 0.6, x, mid + height * 0.6, past, 1)
        }
        line(left, mid, now, mid, past, stroke, round: true)
        if usage.bar != .zero {
            // The guide breaks around the share written in the bar.
            NSGraphicsContext.saveGraphicsState()
            let keep = NSBezierPath(rect: bounds)
            keep.append(NSBezierPath(rect: usage.label.insetBy(dx: -3, dy: 0)))
            keep.windingRule = .evenOdd
            keep.addClip()
            let guide = NSBezierPath()
            guide.move(to: NSPoint(x: now.rounded(.down) + 0.5, y: usage.bar.minY - 2))
            guide.line(to: NSPoint(x: now.rounded(.down) + 0.5, y: mid))
            guide.lineWidth = 1
            guide.setLineDash([1, 1], count: 2, phase: 0)
            t.value.setStroke()
            guide.stroke()
            NSGraphicsContext.restoreGraphicsState()
        }
        drawClock(at: NSPoint(x: now, y: mid), size: rowH * 0.78)
    }

    /// A clock with its hands at 10:10: outlined on the light theme, filled with the hands cut out on the dark one
    /// (user's picks 2026-10-27: light draft 1, dark draft 3).
    private func drawClock(at centre: NSPoint, size: CGFloat) {
        let t = theme, dark = !isLight
        let line = max(1.5, size / 12), r = size / 2
        func disc(_ radius: CGFloat) -> NSRect { NSRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius) }
        func at(_ degrees: CGFloat, _ length: CGFloat) -> NSPoint {
            NSPoint(x: centre.x + length * sin(degrees * .pi / 180), y: centre.y - length * cos(degrees * .pi / 180))
        }
        (dark ? t.value : t.background).setFill()
        NSBezierPath(ovalIn: disc(r)).fill()
        if !dark {
            let rim = NSBezierPath(ovalIn: disc(r - line / 2))
            rim.lineWidth = line
            t.value.setStroke()
            rim.stroke()
        }
        let hands = dark ? t.background : t.value
        hands.setStroke()
        for (degrees, length, width) in [(CGFloat(10 * 30 + 5), r * 0.45, line * 1.1), (60, r * 0.68, line * 0.8)] {
            let hand = NSBezierPath()
            hand.move(to: centre)
            hand.line(to: at(degrees, length))
            hand.lineWidth = width
            hand.lineCapStyle = .round
            hand.stroke()
        }
        hands.setFill()
        NSBezierPath(ovalIn: disc(line * 0.8)).fill()
    }

    /// Text centred vertically in its box.
    private func cell(_ s: String, _ font: NSFont, _ color: NSColor, _ box: NSRect, align: NSTextAlignment) {
        guard !s.isEmpty, box.width > 0 else { return }
        let style = NSMutableParagraphStyle()
        style.alignment = align
        style.lineBreakMode = .byTruncatingTail
        let height = m.capsule.textHeight(font)
        (s as NSString).draw(with: NSRect(x: box.minX, y: box.minY + (box.height - height) / 2, width: box.width, height: height),
                             options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                             attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }
}

/// The list's window: like the capsule's, but it takes clicks (a click pins it, the next closes it).
final class ListPanel: NSPanel {
    let view = ListView()

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 200, height: 54),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        alphaValue = 0.97
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = .normal
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        contentView = view
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Opens where the capsule's anchor says (above for bottom-right anchors), its right edge on the capsule's; when
    /// it does not fit there, ListFit's adaptive order (other side, then the list alone over the capsule, then smaller).
    /// Nil when even the smallest list does not fit (the list stays shut, as on Windows).
    /// `scale`: OverlayScalePercent, the size the list opens at (smaller only when shown alone).
    @discardableResult
    func show(_ content: ListContent, capsule: NSRect, direction: ListDirection, relativeTo window: Int,
              scale: Int = 100, hostWindow: TrackedWindow? = nil, ownZIndex: Int? = nil) -> ListFit? {
        view.content = content
        let theme = CapsuleTheme.current
        if theme.background != view.theme.background { view.theme = theme }
        let screen: NSRect
        if let hostWindow {
            let hostRect = WindowTracker.appKitRect(hostWindow.bounds)
            screen = WindowTracker.screen(for: hostRect).map { WindowTracker.usableFrame(for: hostRect, on: $0) } ?? hostRect
        } else {
            screen = WindowTracker.screen(for: capsule)?.visibleFrame ?? capsule
        }
        // Measured at normal rows: the width does not depend on the row height.
        // M11: on compact screens where M6 detail lines prevent fitting, gracefully drop M6 lines first
        // so the primary Ctrl list (recent turns / Go tables / Claude sessions) still opens.
        view.rowHeight = ListFit.normalRow
        let normalMetrics = ListMetrics()
        guard let placed = ListContent.placeWithM6Fallback(
            content: content,
            capsule: capsule,
            screen: screen,
            up: direction == .up,
            scale: scale,
            measureWidth: { candidate, pct in
                let natural = ListLayout.measure(candidate, m: normalMetrics).size
                return (natural.width * CGFloat(pct) / 100).rounded(.up)
            }
        ) else {
            hide()
            return nil
        }
        view.content = placed.content
        let fit = placed.fit
        view.rowHeight = fit.rowHeight * 100 / CGFloat(fit.scale)
        let frame = NSRect(x: fit.frame.minX.rounded(), y: fit.frame.minY.rounded(), width: fit.frame.width, height: fit.frame.height)
        let sizeChanged = frame.size != self.frame.size
        let frameChanged = frame != self.frame
        if frameChanged { setFrame(frame, display: false) }
        // The view draws at 100 % in its bounds; a smaller frame shrinks it (step 3, text a step smaller).
        let bounds = NSSize(width: frame.width * 100 / CGFloat(fit.scale), height: frame.height * 100 / CGFloat(fit.scale))
        if view.bounds.size != bounds { view.setBoundsSize(bounds); view.needsDisplay = true }
        if sizeChanged { view.needsDisplay = true }
        if frameChanged { displayIfNeeded() }
        let alone = fit.capsuleHidden
        let relWindow = alone ? (hostWindow.map { Int($0.number) } ?? window) : window
        if !isVisible || (hostWindow != nil && ownZIndex.map { $0 > hostWindow!.zIndex } ?? true) {
            order(.above, relativeTo: relWindow)
        }
        return fit
    }

    func hide() { if isVisible { orderOut(nil) } }
}
