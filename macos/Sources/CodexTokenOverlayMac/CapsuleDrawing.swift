import AppKit
import CodexTokenCore

// The collapsed capsule as Windows draws it (pc/tokenoverlay-main e0e3e10): AutoCapsule.Measure for the size,
// TokenStripForm.Drawing.cs DrawCapsule for the rows, OverlayLayout.WithRing for the context-ring module.
// Sizes are Windows DIPs, one Mac point each; fonts are Windows points × 4/3 (docs/port-spec/ui.md §2.2).

/// Colours of the light and dark themes (WindowsTheme.cs).
struct CapsuleTheme {
    let background: NSColor, label: NSColor, value: NSColor, accent: NSColor, divider: NSColor, track: NSColor
    /// Semantic M6 Local Compute Monitor colours (WCAG AA >= 4.5:1 on both dark and light backgrounds).
    let m6Ok: NSColor, m6Warn: NSColor, m6Crit: NSColor, m6Muted: NSColor

    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 255) -> NSColor {
        NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a / 255)
    }

    static let dark = CapsuleTheme(background: rgb(36, 38, 45), label: rgb(157, 161, 170), value: rgb(245, 245, 247),
                                   accent: rgb(185, 174, 255), divider: rgb(80, 84, 93), track: rgb(70, 74, 83),
                                   m6Ok: rgb(88, 214, 141), m6Warn: rgb(250, 190, 74), m6Crit: rgb(255, 134, 130),
                                   m6Muted: rgb(174, 179, 190))
    static let light = CapsuleTheme(background: rgb(244, 244, 246), label: rgb(92, 96, 105), value: rgb(28, 29, 33),
                                    accent: rgb(91, 72, 190), divider: rgb(208, 210, 216), track: rgb(221, 222, 227),
                                    m6Ok: rgb(10, 106, 54), m6Warn: rgb(138, 76, 0), m6Crit: rgb(176, 26, 26),
                                    m6Muted: rgb(84, 88, 98))

    private static func srgbToLinear(_ c: Double) -> Double {
        c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    private static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        0.2126 * srgbToLinear(r) + 0.7152 * srgbToLinear(g) + 0.0722 * srgbToLinear(b)
    }

    /// WCAG 2.1 contrast ratio between two opaque sRGB colours.
    static func contrastRatio(_ fg: NSColor, _ bg: NSColor) -> Double {
        let f = fg.usingColorSpace(.sRGB) ?? fg
        let b = bg.usingColorSpace(.sRGB) ?? bg
        let l1 = relativeLuminance(r: Double(f.redComponent), g: Double(f.greenComponent), b: Double(f.blueComponent))
        let l2 = relativeLuminance(r: Double(b.redComponent), g: Double(b.greenComponent), b: Double(b.blueComponent))
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    /// B05: WCAG 2.1 contrast ratio after compositing an `alpha`-translucent window (`NSWindow.alphaValue = 0.97`)
    /// over `backdrop`, supporting both sRGB-channel and linear-light compositing models.
    static func compositedContrastRatio(_ fg: NSColor, _ bg: NSColor, alpha: Double, backdrop: NSColor, linearLight: Bool) -> Double {
        let f = fg.usingColorSpace(.sRGB) ?? fg
        let b = bg.usingColorSpace(.sRGB) ?? bg
        let k = backdrop.usingColorSpace(.sRGB) ?? backdrop
        let a = min(max(alpha, 0.0), 1.0)
        let inv = 1.0 - a

        let l1: Double
        let l2: Double
        if linearLight {
            let kr = srgbToLinear(Double(k.redComponent))
            let kg = srgbToLinear(Double(k.greenComponent))
            let kb = srgbToLinear(Double(k.blueComponent))
            let fr = a * srgbToLinear(Double(f.redComponent)) + inv * kr
            let fgC = a * srgbToLinear(Double(f.greenComponent)) + inv * kg
            let fb = a * srgbToLinear(Double(f.blueComponent)) + inv * kb
            let br = a * srgbToLinear(Double(b.redComponent)) + inv * kr
            let bgC = a * srgbToLinear(Double(b.greenComponent)) + inv * kg
            let bb = a * srgbToLinear(Double(b.blueComponent)) + inv * kb
            l1 = 0.2126 * fr + 0.7152 * fgC + 0.0722 * fb
            l2 = 0.2126 * br + 0.7152 * bgC + 0.0722 * bb
        } else {
            let kr = Double(k.redComponent), kg = Double(k.greenComponent), kb = Double(k.blueComponent)
            l1 = relativeLuminance(
                r: a * Double(f.redComponent) + inv * kr,
                g: a * Double(f.greenComponent) + inv * kg,
                b: a * Double(f.blueComponent) + inv * kb
            )
            l2 = relativeLuminance(
                r: a * Double(b.redComponent) + inv * kr,
                g: a * Double(b.greenComponent) + inv * kg,
                b: a * Double(b.blueComponent) + inv * kb
            )
        }
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    /// Cache bar and ring colours, the same in both themes (white text on them).
    /// Meter bars (TokenStripForm CpuBlue, RamPurple, PageGreen), the same in both themes.
    static let meterColors = [rgb(108, 179, 226), rgb(178, 120, 218), rgb(112, 190, 96)]

    static func level(_ level: CacheBar.Level) -> NSColor {
        switch level {
        case .fresh: return rgb(46, 158, 99)
        case .middle: return rgb(201, 134, 26)
        case .soon: return rgb(217, 68, 59)
        }
    }

    /// Follows the system's light/dark setting (Windows "자동" follows AppsUseLightTheme).
    static var current: CapsuleTheme {
        NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua ? .light : .dark
    }
}

/// Fonts and spacing at scale 100 % (OverlayRenderMetrics + AutoCapsule fonts).
struct CapsuleMetrics {
    let label = NSFont.systemFont(ofSize: 13.33)
    let labelBold = NSFont.monospacedDigitSystemFont(ofSize: 13.33, weight: .bold)
    let value = NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
    /// Segoe UI Semibold 8 × 2.8 / 2 pt.
    let ring = NSFont.monospacedDigitSystemFont(ofSize: 14.93, weight: .semibold)
    /// The number inside a meter bar (Segoe UI Semibold 11 pt).
    let meter = NSFont.monospacedDigitSystemFont(ofSize: 14.67, weight: .semibold)
    /// Hardware spec caption under each meter bar.
    let meterCaption = NSFont.systemFont(ofSize: 10.5, weight: .medium)
    /// Option B M6 Local Compute Monitor fonts & fixed 44pt strip height (0pt vertical jitter across all states).
    let m6Row1 = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
    let m6Row1Bold = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
    let m6Row2 = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .regular)
    let m6Row2Bold = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .semibold)
    let m6StripHeight: CGFloat = 44
    let m6MinStatusWidth: CGFloat = 240
    let radius: CGFloat = 10
    let padding: CGFloat = 10
    let gap: CGFloat = 8
    /// CompactMetricGap: between a label and its value.
    let compactGap: CGFloat = 4
    let minHeight: CGFloat = 34
    let lineGapPercent: CGFloat = 15

    /// Height of "가Ag" in the value font: one capsule line.
    var line: CGFloat { ceil(value.ascender - value.descender + value.leading) }
    /// ItemGap = max(5, gap × 4 / 3) (integer division, as Windows).
    var itemGap: CGFloat { max(5, (gap * 4 / 3).rounded(.down)) }
    var valueGap: CGFloat { max(4, gap) }
    var icon: CGFloat { (line * 9 / 10).rounded(.down) }
    var ringMargin: CGFloat { max(2, (line / 10).rounded(.down)) }
    var ringDisc: CGFloat { (2.8 * line).rounded() + 2 * ringMargin }

    func width(_ text: String, _ font: NSFont) -> CGFloat {
        text.isEmpty ? 0 : ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
    func textHeight(_ font: NSFont) -> CGFloat { ceil(font.ascender - font.descender + font.leading) }
}

/// Where everything goes, in the panel's flipped coordinates (top-left origin).
struct CapsuleLayout {
    var size: NSSize
    var capsule: NSRect
    /// Context-ring module above the capsule's right end (zero when none).
    var module: NSRect = .zero
    var ring: NSRect = .zero
    var ringNote: NSRect = .zero
    var ringNoteLines: [String] = []
    /// The meters (CapsuleLines.cpuMeter): CPU, memory and GPU bars in the row, and up to four CPU lines over it. With
    /// them the row (`module`) runs the capsule's full width and the whole is one rounded rectangle.
    var bars: [NSRect] = []
    var topLine: NSRect = .zero
    var topLineRows: Int = 0
    var fullTopRow: Bool { !bars.isEmpty }
    /// The capsule with the row (and the CPU lines) on it, as one rectangle.
    var capsuleWithRow: NSRect {
        NSRect(x: capsule.minX, y: topLine == .zero ? module.minY : topLine.minY, width: capsule.width,
               height: capsule.maxY - (topLine == .zero ? module.minY : topLine.minY))
    }
    // AutoCapsule.CapsuleMeasurements
    var primary: CGFloat = 0, middle: CGFloat = 0, secondary: CGFloat = 0
    var iconSize: CGFloat = 0, dot: CGFloat = 0, shift: CGFloat = 0, countRight: CGFloat = 0
    var mainHeight: CGFloat = 0, subHeight: CGFloat = 0, subLines = 0, extraHeight: CGFloat = 0
    var lineGap: CGFloat = 0, extraGap: CGFloat = 0
    var workerRows: [WorkerWrap.MeasuredRow] = []
    /// Option B M6 Local Compute Monitor fixed 44pt strip at the bottom of `capsule` (`.zero` when off or auto-omitted).
    var m6MonitorRect: NSRect = .zero

    static func measure(_ p: CapsuleLines, m: CapsuleMetrics = CapsuleMetrics()) -> CapsuleLayout {
        func metric(_ metric: CapsuleMetric) -> CGFloat {
            let (prefix, unit) = metric.split
            var total = m.width(metric.value, m.value) + 2
            if !prefix.isEmpty { total += m.width(prefix, m.label) + m.compactGap }
            if !unit.isEmpty { total += m.width(unit, m.label) + m.compactGap }
            return total
        }
        func subLineWidth(_ line: String) -> CGFloat {
            let parts = SubLineParts(line)
            return m.width(parts.label, m.label) + (parts.value.isEmpty ? 0 : m.compactGap + m.width(parts.value, m.value))
                + (parts.unit.isEmpty ? 0 : m.compactGap + m.width(parts.unit, m.label)) + 2
        }
        var out = CapsuleLayout(size: .zero, capsule: .zero)
        out.primary = metric(p.primary)
        out.middle = m.width(p.middle.value, m.value) + 2
        out.secondary = metric(p.secondary)
        let gap = m.itemGap
        let textHeight = m.line
        out.iconSize = p.app == nil ? 0 : m.icon
        out.dot = p.running ? max(4, (textHeight / 3).rounded(.down)) : 0
        let lead = (out.iconSize > 0 ? out.iconSize + gap : 0) + (out.dot > 0 ? out.dot + m.compactGap : 0)
        let noteCount = (p.subLine ?? "").isEmpty || p.subLineLeftBar != nil ? nil : SubLineParts.noteCount(p.subLineLeft)
        if let (noteLabel, count) = noteCount {
            out.shift = max(0, m.width(noteLabel, m.label) + m.compactGap + m.width(count, m.value) + 2 - lead - out.primary)
        }
        var width = out.primary + out.middle + out.secondary + 2 * m.valueGap + 2 * m.padding + lead + out.shift
        if let status = p.statusText, !status.isEmpty {
            width = m.width(status, m.label) + 2 * m.padding + 2 + (out.iconSize > 0 ? out.iconSize + gap : 0)
        }
        var height = max(m.minHeight, textHeight + 2 * m.gap)
        let lineGap = (textHeight * m.lineGapPercent / 100).rounded()
        if let sub = p.subLine, !sub.isEmpty, p.statusText == nil {
            out.subLines = (p.subLine2 ?? "").isEmpty ? 1 : 2
            out.subHeight = textHeight
            let share = noteCount == nil && p.subLineLeftBar == nil ? SubLineParts.notePercent(p.subLineLeft) : nil
            var left: CGFloat = 0
            if let note = p.subLineLeft, !note.isEmpty {
                if let (shareLabel, shareValue) = share {
                    left = m.width(shareLabel, m.label) + m.compactGap + m.width(shareValue, m.value) + 2 + gap
                } else if noteCount != nil {
                    left = lead + out.shift + out.primary + gap
                } else if p.subLineLeftBar == nil {
                    left = m.width(note, m.label) + gap
                } else {
                    left = cacheBarWidth(m, height: out.subHeight) + gap
                }
            }
            width = max(width, (out.subLines == 1 ? left : 0) + subLineWidth(sub) + 2 * m.padding)
            height = max(height, textHeight + out.subHeight + m.gap + (m.gap / 2).rounded(.down)) + lineGap
            if out.subLines == 2, let sub2 = p.subLine2 {
                width = max(width, left + subLineWidth(sub2) + 2 * m.padding)
                height += out.subHeight + lineGap
            }
        }
        if out.subHeight > 0, let header = p.workers.first {
            width = max(width, subLineWidth(header.label + " " + header.rate) + gap + 2 * m.padding)
            let wrapLimit = max(width, WorkerWrap.comfortableWidth)
            let labelHeight = m.textHeight(m.label)
            func rowWidth(_ labelWidth: CGFloat, hasLabel: Bool, rate: String) -> CGFloat {
                (hasLabel ? labelWidth + gap : 0)
                    + (rate.isEmpty ? 0 : subLineWidth(rate) + (hasLabel ? m.compactGap + 2 : 0))
                    + 2 * m.padding
            }
            func measureRows(_ block: ArraySlice<WorkerLine>) -> [WorkerWrap.MeasuredRow] {
                var measured: [WorkerWrap.MeasuredRow] = []
                measured.reserveCapacity(block.count)
                for row in block {
                    let hasLabel = !row.label.isEmpty
                    let singleWidth = rowWidth(hasLabel ? m.width(row.label, m.label) : 0, hasLabel: hasLabel, rate: row.rate)
                    let (measuredRow, needed) = WorkerWrap.layoutRow(
                        row,
                        wrapLimit: wrapLimit,
                        singleWidth: singleWidth,
                        wrappedWidth: { lines in
                            let maxLabel = lines.map { m.width($0, m.label) }.max() ?? 0
                            return rowWidth(maxLabel, hasLabel: !lines.isEmpty, rate: row.rate)
                        },
                        subHeight: out.subHeight,
                        labelHeight: labelHeight,
                        measureLabel: { m.width($0, m.label) }
                    )
                    width = max(width, needed)
                    measured.append(measuredRow)
                }
                return measured
            }
            out.workerRows = measureRows(p.workers.dropFirst())
            out.extraHeight = out.subHeight + out.workerRows.reduce(0) { $0 + lineGap + $1.height }
            height += out.extraHeight + lineGap + dividerSpace(textHeight)
        }
        out.mainHeight = textHeight
        out.lineGap = out.subHeight > 0 ? lineGap : 0
        out.extraGap = out.extraHeight > 0 ? lineGap + dividerSpace(textHeight) : 0
        out.countRight = noteCount == nil ? 0 : lead + out.shift + out.primary
        width = ceil(width)
        height = ceil(height)
        // Option B M6 Local Compute Monitor: fixed +44pt below TPS/workers, 0pt width expansion,
        // auto-omitted on narrow waiting/status capsules (< 240pt).
        let showM6 = p.m6Monitor && (p.statusText == nil || width >= m.m6MinStatusWidth)
        if showM6 {
            height += m.m6StripHeight
        }
        out.capsule = NSRect(x: 0, y: 0, width: width, height: height)
        out.size = NSSize(width: width, height: height)
        out.addRing(p, m: m)
        if showM6 {
            out.m6MonitorRect = NSRect(x: out.capsule.minX,
                                       y: out.capsule.maxY - m.m6StripHeight,
                                       width: out.capsule.width,
                                       height: m.m6StripHeight)
        }
        return out
    }

    /// OverlayLayoutCalculator.WithRing: the ring module stands on the capsule's right end; the panel grows upward.
    /// With the meters (HasTopRow) the row runs the capsule's width, holds the three bars left of the ring's lines and
    /// stands under the two CPU lines; a waiting capsule keeps the meters but has no ring (user, 2026-11-18).
    private mutating func addRing(_ p: CapsuleLines, m: CapsuleMetrics) {
        guard p.statusText == nil ? p.contextFill != nil || p.cpuMeter : p.cpuMeter else { return }
        let disc = m.ringDisc
        let baseGap = max(2, (m.gap / 2).rounded(.down))
        var rise = disc + baseGap
        let ringWidth: CGFloat = p.statusText == nil && p.contextFill != nil ? disc : 0
        var lines = (p.ringNote ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if (p.ringNote ?? "").allSatisfy(\.isWhitespace) || ringWidth == 0 { lines = [] }
        func noteWidth(_ lines: [String]) -> CGFloat {
            lines.isEmpty ? 0 : (lines.map { m.width($0, m.label) }.max() ?? 0) + 4 * m.ringMargin
        }
        let fullLines = lines
        var note = noteWidth(lines)
        if note + ringWidth > capsule.width {
            // The model's name on two lines when that is narrower and still fits the ring's height (RingNoteBroken).
            if let broken = Self.brokenNote(lines, m: m), noteWidth(broken) + ringWidth <= capsule.width {
                lines = broken; note = noteWidth(broken)
            } else { note = 0; lines = [] }
        }
        var line: CGFloat = 0
        if p.cpuMeter {
            let broken = Self.brokenNote(fullLines, m: m)
            let plan = MeterRow.plan(width: capsule.width, disc: disc, margin: m.ringMargin, radius: m.radius,
                                     numberWidth: m.width(MeterRow.numberSample, m.meter), ring: ringWidth, note: note,
                                     full: noteWidth(fullLines), broken: broken.map(noteWidth))
            if plan.width > capsule.width {
                capsule.size.width = plan.width
                size.width = plan.width
            }
            note = plan.note
            lines = note == 0 ? [] : plan.broken ? broken ?? fullLines : fullLines
            if !plan.bars.isEmpty {
                let topRows = min(max(0, p.cpuTopRowCount), CpuTop.rowCount)
                line = MeterRow.topLineHeight(labelLine: m.textHeight(m.label), margin: m.ringMargin, rows: topRows)
                bars = plan.bars.map { $0.offsetBy(dx: capsule.minX, dy: line) }
                topLine = line > 0 ? NSRect(x: capsule.minX, y: 0, width: capsule.width, height: line) : .zero
                topLineRows = topRows
            }
        }
        if bars.isEmpty && ringWidth == 0 { return }
        if fullTopRow {
            let rowHeight = MeterRow.rowHeight(disc: disc, margin: m.ringMargin,
                                               captionHeight: m.textHeight(m.meterCaption), baseGap: baseGap)
            rise = rowHeight + line
            capsule.origin.y = rise
            size.height += rise
            module = NSRect(x: capsule.minX, y: line, width: capsule.width, height: rowHeight)
            let ringY = line + ((rowHeight - disc) / 2).rounded()
            if ringWidth > 0 { ring = NSRect(x: capsule.maxX - disc, y: ringY, width: disc, height: disc) }
            if note > 0 { ringNote = NSRect(x: capsule.maxX - ringWidth - note, y: ringY, width: note, height: disc); ringNoteLines = lines }
        } else {
            rise += line
            capsule.origin.y = rise
            size.height += rise
            module = NSRect(x: capsule.maxX - ringWidth - note, y: line, width: note + ringWidth, height: disc)
            if ringWidth > 0 { ring = NSRect(x: capsule.maxX - disc, y: line, width: disc, height: disc) }
            if note > 0 { ringNote = NSRect(x: capsule.maxX - ringWidth - note, y: line, width: note, height: disc); ringNoteLines = lines }
        }
    }

    static func brokenNote(_ lines: [String], m: CapsuleMetrics) -> [String]? {
        guard let first = lines.first, CGFloat(lines.count + 1) * m.textHeight(m.label) <= m.ringDisc else { return nil }
        var best: [String]?
        var narrowest = CGFloat.greatestFiniteMagnitude
        for index in first.indices where first[index] == " " && index > first.startIndex {
            let broken = [String(first[..<index]), String(first[first.index(after: index)...])] + lines.dropFirst()
            let width = broken.map { m.width($0, m.label) }.max() ?? 0
            if width < narrowest { (best, narrowest) = (broken, width) }
        }
        return best
    }

    static func cacheBarWidth(_ m: CapsuleMetrics, height: CGFloat) -> CGFloat { m.width("캐시 60분 남음", m.label) + height }
    static func dividerSpace(_ textHeight: CGFloat) -> CGFloat { max(3, (textHeight / 4).rounded(.down)) }
}

/// Draws one capsule (TokenStripForm.DrawCapsule). Flipped, so y grows downward like the Windows code.
final class TurnCapsuleView: NSView {
    var lines: CapsuleLines? { didSet { relayout() } }
    var icon: NSImage?
    var theme = CapsuleTheme.dark { didSet { needsDisplay = true } }
    /// The meters' readings and the CPU lines (drawn only while `lines.cpuMeter` gives the row room).
    var meters = MeterState() { didSet { if !meters.visuallyEqual(to: oldValue) && layout.fullTopRow { needsDisplay = true } } }
    /// The Option B M6 Local Compute Monitor state (redrawn in-place with zero re-layout).
    var localCompute: M6MonitorSnapshot = .initial { didSet { if !localCompute.capsuleVisuallyEqual(to: oldValue) && layout.m6MonitorRect != .zero { needsDisplay = true } } }
    private(set) var layout = CapsuleLayout(size: NSSize(width: 120, height: 34), capsule: NSRect(x: 0, y: 0, width: 120, height: 34))
    private let m = CapsuleMetrics()

    override var isFlipped: Bool { true }
    override var fittingSize: NSSize { layout.size }
    /// A click on the capsule while it takes clicks (the Ctrl list is open): pins or closes the list.
    var onClick: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) { onClick?() }

    private func relayout() {
        if let lines { layout = CapsuleLayout.measure(lines, m: m) }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let p = lines else { return }
        let t = theme
        let capsule = layout.capsule
        if layout.fullTopRow {
            // With the meters the row and the capsule are one rounded rectangle.
            t.background.setFill()
            NSBezierPath(roundedRect: layout.capsuleWithRow, xRadius: m.radius, yRadius: m.radius).fill()
        } else {
            if layout.module != .zero {
                t.background.setFill()
                modulePath(layout.module, bottom: capsule.minY + m.radius).fill()
            }
            t.background.setFill()
            NSBezierPath(roundedRect: capsule, xRadius: m.radius, yRadius: m.radius).fill()
        }
        if layout.module != .zero {
            if layout.ring != .zero, let fill = p.contextFill { drawRing(fill, in: layout.ring.insetBy(dx: m.ringMargin, dy: m.ringMargin)) }
            if layout.ringNote != .zero { drawRingNote(p) }
            if layout.fullTopRow {
                let fills = [meters.cpu, meters.ram, meters.gpu?.fill]
                for (index, bar) in layout.bars.enumerated() {
                    drawMeter(bar, fill: fills[index], color: CapsuleTheme.meterColors[index],
                              foot: index == 2 ? GpuReading.label(meters.gpu) : nil)
                    if index < meters.captions.count {
                        drawMeterCaption(meters.captions[index], under: bar)
                    }
                }
                if layout.topLine != .zero { drawTopLines() }
            }
            // The joint where the module meets the capsule.
            t.label.withAlphaComponent(110 / 255).setStroke()
            let joint = NSBezierPath()
            joint.move(to: NSPoint(x: layout.module.minX + m.radius, y: capsule.minY + 0.5))
            joint.line(to: NSPoint(x: layout.module.maxX - m.radius, y: capsule.minY + 0.5))
            joint.lineWidth = 1
            joint.stroke()
        }

        let tpsCapsule = layout.m6MonitorRect == .zero
            ? capsule
            : NSRect(x: capsule.minX, y: capsule.minY, width: capsule.width, height: max(0, capsule.height - layout.m6MonitorRect.height))
        if layout.m6MonitorRect != .zero {
            drawM6Monitor(layout.m6MonitorRect)
        }

        var content = tpsCapsule.insetBy(dx: m.padding, dy: 0)
        if let status = p.statusText, !status.isEmpty {
            if let icon, layout.iconSize > 0 {
                let size = min(layout.iconSize, content.height)
                icon.draw(in: NSRect(x: content.minX, y: content.minY + (content.height - size) / 2, width: size, height: size))
                let used = size + m.itemGap
                content = NSRect(x: content.minX + used, y: content.minY, width: content.width - used, height: content.height)
            }
            text(status, m.label, t.label, in: content, align: .center)
            return
        }

        if layout.subHeight > 0 {
            let claudeLines = CGFloat(layout.subLines) * layout.subHeight + CGFloat(layout.subLines - 1) * layout.lineGap
            let gaps = layout.lineGap + layout.extraGap
            let top = (tpsCapsule.minY + (tpsCapsule.height - layout.mainHeight - claudeLines - layout.extraHeight - gaps) / 2).rounded(.down)
            let subTop = top + layout.mainHeight + layout.lineGap
            var lowTop = subTop
            var lowRight = drawRightLine(p.subLine ?? "", top: subTop, height: layout.subHeight, content: content)
            if layout.subLines == 2 {
                lowTop = subTop + layout.subHeight + layout.lineGap
                lowRight = drawRightLine(p.subLine2 ?? "", top: lowTop, height: layout.subHeight, content: content)
            }
            if layout.extraHeight > 0, let header = p.workers.first {
                let claudeBottom = subTop + claudeLines
                let dividerY = (claudeBottom + layout.extraGap / 2).rounded(.down) + 0.5
                t.divider.setStroke()
                let divider = NSBezierPath()
                divider.move(to: NSPoint(x: content.minX, y: dividerY))
                divider.line(to: NSPoint(x: content.maxX, y: dividerY))
                divider.lineWidth = 1
                divider.stroke()
                let workerTop = claudeBottom + layout.extraGap
                _ = drawRightLine(header.label + " " + header.rate, top: workerTop, height: layout.subHeight, content: content,
                                  labelAtLeft: true, valueColor: p.secondary.accent ? t.accent : t.value)
                let labelHeight = m.textHeight(m.label)
                func rows(_ block: [WorkerWrap.MeasuredRow], headerTop: CGFloat) -> CGFloat {
                    var y = headerTop + layout.subHeight
                    for row in block {
                        y += layout.lineGap
                        if row.lines.count <= 1 {
                            let rowLeft = row.rate.isEmpty ? content.maxX
                                : drawRightLine(row.rate, top: y, height: layout.subHeight, content: content) - m.itemGap
                            if let label = row.lines.first, !label.isEmpty {
                                text(label, m.label, t.label, in: NSRect(x: content.minX, y: y, width: max(0, rowLeft - content.minX),
                                                                         height: layout.subHeight), align: .left, truncate: true)
                            }
                        } else {
                            let rateTop = y + (row.height - layout.subHeight) / 2
                            let rowLeft = row.rate.isEmpty ? content.maxX
                                : drawRightLine(row.rate, top: rateTop, height: layout.subHeight, content: content) - m.itemGap
                            let availWidth = max(0, rowLeft - content.minX)
                            if availWidth > 0 {
                                let textTop = y + (row.height - CGFloat(row.lines.count) * labelHeight) / 2
                                let style = NSMutableParagraphStyle()
                                style.alignment = .left
                                style.lineBreakMode = .byTruncatingTail
                                let attrs: [NSAttributedString.Key: Any] = [.font: m.label, .foregroundColor: t.label, .paragraphStyle: style]
                                for (i, line) in row.lines.enumerated() {
                                    (line as NSString).draw(
                                        with: NSRect(x: content.minX, y: textTop + CGFloat(i) * labelHeight, width: availWidth, height: labelHeight),
                                        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                        attributes: attrs
                                    )
                                }
                            }
                        }
                        y += row.height
                    }
                    return y
                }
                _ = rows(layout.workerRows, headerTop: workerTop)
            }
            if let note = p.subLineLeft, !note.isEmpty {
                let noteColor = p.subLineLeftAlert ? t.accent : t.value
                if layout.countRight > 0, let (noteLabel, count) = SubLineParts.noteCount(note) {
                    let countRight = content.minX + layout.countRight
                    let countWidth = m.width(count, m.value) + 2
                    text(count, m.value, noteColor, in: NSRect(x: countRight - countWidth, y: lowTop, width: countWidth, height: layout.subHeight), align: .right)
                    let labelRight = countRight - countWidth - m.compactGap
                    text(noteLabel, m.label, noteColor, in: NSRect(x: content.minX, y: lowTop, width: max(0, labelRight - content.minX),
                                                                height: layout.subHeight), align: .right)
                } else if p.subLineLeftBar == nil, let (shareLabel, share) = SubLineParts.notePercent(note) {
                    let shareLabelWidth = m.width(shareLabel, m.label)
                    text(shareLabel, m.label, t.label, in: NSRect(x: content.minX, y: lowTop, width: shareLabelWidth + 1, height: layout.subHeight), align: .left)
                    let shareLeft = content.minX + shareLabelWidth + m.compactGap
                    text(share, m.value, noteColor, in: NSRect(x: shareLeft, y: lowTop, width: max(0, lowRight - shareLeft), height: layout.subHeight),
                         align: .left, truncate: true)
                } else if let bar = p.subLineLeftBar {
                    let width = min(CapsuleLayout.cacheBarWidth(m, height: layout.subHeight), max(0, lowRight - content.minX))
                    drawCacheBar(note, bar, in: NSRect(x: content.minX, y: lowTop + 1, width: width, height: max(1, layout.subHeight - 2)))
                } else {
                    text(note, m.label, noteColor, in: NSRect(x: content.minX, y: lowTop, width: max(0, lowRight - content.minX), height: layout.subHeight),
                         align: .left, truncate: true)
                }
            }
            content = NSRect(x: content.minX, y: top, width: content.width, height: layout.mainHeight)
        } else {
            content = NSRect(x: content.minX, y: tpsCapsule.minY + (tpsCapsule.height - layout.mainHeight) / 2, width: content.width, height: layout.mainHeight)
        }

        var x = content.minX
        if layout.iconSize > 0 {
            icon?.draw(in: NSRect(x: x, y: content.minY + (content.height - layout.iconSize) / 2, width: layout.iconSize, height: layout.iconSize))
            x += layout.iconSize + m.itemGap
        }
        x += layout.shift
        if layout.dot > 0 {
            t.accent.setFill()
            NSBezierPath(ovalIn: NSRect(x: x, y: content.minY + (content.height - layout.dot) / 2, width: layout.dot, height: layout.dot)).fill()
            x += layout.dot + m.compactGap
        }
        func drawMetric(_ metric: CapsuleMetric, width: CGFloat) {
            let (prefix, unit) = metric.split
            var left = x, right = x + width
            if !prefix.isEmpty {
                let w = m.width(prefix, m.label)
                text(prefix, m.label, t.label, in: NSRect(x: left, y: content.minY, width: w + 1, height: content.height), align: .left)
                left += w + m.compactGap
            }
            if !unit.isEmpty {
                let w = m.width(unit, m.label)
                text(unit, m.label, t.label, in: NSRect(x: right - w - 1, y: content.minY, width: w + 1, height: content.height), align: .left)
                right -= w + 1 + m.compactGap
            }
            text(metric.value, m.value, metric.accent ? t.accent : t.value,
                 in: NSRect(x: left, y: content.minY, width: right - left, height: content.height), align: .right)
            x += width + m.valueGap
        }
        drawMetric(p.primary, width: layout.primary)
        text(p.middle.value, m.value, t.value, in: NSRect(x: x, y: content.minY, width: layout.middle, height: content.height), align: .center)
        x += layout.middle + m.valueGap
        // The rate ends at the right edge, where the 모델 and 생성 lines end ("무조건 TPS 글자에 3개 나란히 정렬", 2026-11-12).
        x = max(x, content.maxX - layout.secondary)
        drawMetric(p.secondary, width: layout.secondary)
    }

    /// Draws the Option B 2-row fixed-height (44pt) M6 Local Compute Monitor strip at the bottom of the capsule.
    private func drawM6Monitor(_ rect: NSRect) {
        let t = theme
        let s = localCompute
        let content = rect.insetBy(dx: m.padding, dy: 0)
        guard content.width > 0 else { return }

        // 1pt horizontal divider separating TPS/workers from the M6 monitor
        let dividerY = (rect.minY + 2).rounded(.down) + 0.5
        t.divider.setStroke()
        let divider = NSBezierPath()
        divider.move(to: NSPoint(x: content.minX, y: dividerY))
        divider.line(to: NSPoint(x: content.maxX, y: dividerY))
        divider.lineWidth = 1
        divider.stroke()

        func drawLine(_ str: String, font: NSFont, color: NSColor, in box: NSRect, align: NSTextAlignment) {
            guard !str.isEmpty, box.width > 0 else { return }
            let style = NSMutableParagraphStyle()
            style.alignment = align
            style.lineBreakMode = .byTruncatingTail
            let h = m.textHeight(font)
            let y = box.minY + (box.height - h) / 2
            (str as NSString).draw(with: NSRect(x: box.minX, y: y, width: box.width, height: h),
                                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                   attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        }

        let row1Box = NSRect(x: content.minX, y: rect.minY + 5, width: content.width, height: 18)
        let row2Box = NSRect(x: content.minX, y: rect.minY + 23, width: content.width, height: 18)

        // Row 1 Right: Visual 12-core Load Gauge (`L1.8 [▓▓░░░░░░│░░]`), anchored flush-right with 0pt jitter
        let barW: CGFloat = min(56, max(38, content.width * 0.22))
        let barH: CGFloat = 7
        let barGap: CGFloat = 6
        let barRect = NSRect(x: content.maxX - barW,
                             y: (row1Box.midY - barH / 2).rounded(),
                             width: barW,
                             height: barH)
        let cores = s.loadGaugeCores
        let maxScale = s.loadGaugeMaxScale // 12-core 100% mark sits at 80%; right 20% visualizes oversubscription (>12)
        let tickFrac = CGFloat(cores / maxScale)
        let tickX = (barRect.minX + barRect.width * tickFrac).rounded(.down) + 0.5

        let trackPath = NSBezierPath(roundedRect: barRect, xRadius: barH / 2, yRadius: barH / 2)
        t.track.setFill()
        trackPath.fill()

        NSGraphicsContext.saveGraphicsState()
        trackPath.addClip()
        // Subtle oversubscription zone tint to the right of the 12-core (100%) saturation mark
        t.m6Crit.withAlphaComponent(0.16).setFill()
        NSBezierPath.fill(NSRect(x: tickX, y: barRect.minY, width: max(0, barRect.maxX - tickX), height: barRect.height))

        if s.loadGaugeShowsFill, let load1 = s.load1 {
            let fillFrac = CGFloat(min(1.0, max(0.0, load1 / maxScale)))
            let fillW = max(3, barRect.width * fillFrac)
            let fillColor: NSColor
            switch s.loadSeverity {
            case .critical: fillColor = t.m6Crit
            case .warning: fillColor = t.m6Warn
            case .unknown: fillColor = t.m6Muted
            case .normal, .active: fillColor = t.m6Ok
            }
            fillColor.setFill()
            NSBezierPath.fill(NSRect(x: barRect.minX, y: barRect.minY, width: fillW, height: barRect.height))
        }
        NSGraphicsContext.restoreGraphicsState()

        t.divider.withAlphaComponent(0.70).setStroke()
        trackPath.lineWidth = 0.75
        trackPath.stroke()

        // Crisp vertical 12-core (100%) reference tick mark extending 1.5pt past the pill track
        let tickExceeded = s.loadGaugeExceedsCores
        t.value.withAlphaComponent(tickExceeded ? 0.80 : 0.55).setStroke()
        let tick = NSBezierPath()
        tick.move(to: NSPoint(x: tickX, y: barRect.minY - 1.5))
        tick.line(to: NSPoint(x: tickX, y: barRect.maxY + 1.5))
        tick.lineWidth = 1.25
        tick.stroke()

        let r1RightFont = (s.row1RightAlert || s.loadSeverity >= .warning) ? m.m6Row1Bold : m.m6Row1
        // Keep load text calm neutral normally; only tint when load itself is critical (bar fill already encodes warning/critical)
        let r1RightColor: NSColor
        switch s.loadSeverity {
        case .critical: r1RightColor = t.m6Crit
        case .warning: r1RightColor = t.value
        case .unknown: r1RightColor = t.m6Muted
        case .normal, .active: r1RightColor = t.value
        }
        let r1LabelW = min(content.width * 0.28, m.width(s.row1Right, r1RightFont) + 2)
        let r1LabelX = barRect.minX - barGap - r1LabelW
        drawLine(s.row1Right, font: r1RightFont, color: r1RightColor,
                 in: NSRect(x: r1LabelX, y: row1Box.minY, width: r1LabelW, height: row1Box.height),
                 align: .right)
        let r1RightW = barW + barGap + r1LabelW

        // Row 1 Left ([symbol] + worker summary): symbol carries semantic state color; text stays crisp neutral
        let symbolColor: NSColor
        switch s.severity {
        case .normal: symbolColor = t.m6Ok
        case .active: symbolColor = t.accent
        case .unknown: symbolColor = t.m6Muted
        case .warning: symbolColor = t.m6Warn
        case .critical: symbolColor = t.m6Crit
        }
        let r1LeftColor: NSColor = (s.severity == .unknown) ? t.m6Muted : t.value
        let symW = m.width(s.symbol, m.m6Row1Bold) + 1
        let r1LeftMaxX = content.maxX - r1RightW - m.itemGap
        drawLine(s.symbol, font: m.m6Row1Bold, color: symbolColor,
                 in: NSRect(x: content.minX, y: row1Box.minY, width: min(symW, max(0, r1LeftMaxX - content.minX)), height: row1Box.height),
                 align: .left)
        let r1TextX = content.minX + symW + 4
        drawLine(s.row1Left, font: m.m6Row1, color: r1LeftColor,
                 in: NSRect(x: r1TextX, y: row1Box.minY, width: max(0, r1LeftMaxX - r1TextX), height: row1Box.height),
                 align: .left)

        // Row 2 Right (internal SSD headroom + leak delta): only tint when SSD itself has an alert
        let ssdSev = s.ssdSeverity >= .warning ? s.ssdSeverity : (s.row2RightAlert ? s.severity : .normal)
        let r2RightFont = s.row2RightAlert ? m.m6Row2Bold : m.m6Row2
        let r2RightColor: NSColor = s.row2RightAlert ? (ssdSev == .critical ? t.m6Crit : t.m6Warn) : t.m6Muted
        let r2RightW = min(content.width * 0.48, m.width(s.row2Right, r2RightFont) + 2)
        if s.row2RightAlert, let plusIdx = s.row2Right.range(of: " +") {
            // Keep "SSD 63G" calm muted and highlight only the "+82M" leak delta (unless SSD space itself is critical)
            let basePart = String(s.row2Right[..<plusIdx.lowerBound])
            let leakPart = String(s.row2Right[plusIdx.lowerBound...])
            let attr = NSMutableAttributedString(string: basePart, attributes: [
                .font: m.m6Row2,
                .foregroundColor: (ssdSev == .critical ? t.m6Crit : t.m6Muted),
            ])
            attr.append(NSAttributedString(string: leakPart, attributes: [
                .font: m.m6Row2Bold,
                .foregroundColor: (ssdSev == .critical ? t.m6Crit : t.m6Warn),
            ]))
            let style = NSMutableParagraphStyle()
            style.alignment = .right
            style.lineBreakMode = .byTruncatingTail
            attr.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: attr.length))
            let h = m.textHeight(r2RightFont)
            let y = row2Box.minY + (row2Box.height - h) / 2
            attr.draw(with: NSRect(x: content.maxX - r2RightW, y: y, width: r2RightW, height: h),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        } else {
            drawLine(s.row2Right, font: r2RightFont, color: r2RightColor,
                     in: NSRect(x: content.maxX - r2RightW, y: row2Box.minY, width: r2RightW, height: row2Box.height),
                     align: .right)
        }

        // Row 2 Left (highest-priority alert, active profile, or idle summary):
        // Keep text crisp neutral (t.value) and apply semantic alert colour strictly to the leading "⚠" icon
        let r2LeftW = max(0, content.maxX - r2RightW - m.itemGap - content.minX)
        if s.row2LeftAlert, s.row2Left.hasPrefix("⚠") {
            let iconColor = (s.severity == .critical) ? t.m6Crit : t.m6Warn
            let textFont = (s.severity == .critical) ? m.m6Row2Bold : m.m6Row2
            let rest = String(s.row2Left.dropFirst())
            let attr = NSMutableAttributedString(string: "⚠", attributes: [
                .font: m.m6Row2Bold,
                .foregroundColor: iconColor,
            ])
            attr.append(NSAttributedString(string: rest, attributes: [
                .font: textFont,
                .foregroundColor: t.value,
            ]))
            let style = NSMutableParagraphStyle()
            style.alignment = .left
            style.lineBreakMode = .byTruncatingTail
            attr.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: attr.length))
            let h = m.textHeight(textFont)
            let y = row2Box.minY + (row2Box.height - h) / 2
            attr.draw(with: NSRect(x: content.minX, y: y, width: r2LeftW, height: h),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        } else {
            let r2LeftFont = s.row2LeftAlert ? m.m6Row2Bold : m.m6Row2
            let r2LeftColor: NSColor = s.row2LeftAlert ? t.value : t.m6Muted
            drawLine(s.row2Left, font: r2LeftFont, color: r2LeftColor,
                     in: NSRect(x: content.minX, y: row2Box.minY, width: r2LeftW, height: row2Box.height),
                     align: .left)
        }
    }

    /// Label, bold value and unit from the right edge leftward; returns where the text begins.
    private func drawRightLine(_ line: String, top: CGFloat, height: CGFloat, content: NSRect,
                               labelAtLeft: Bool = false, valueColor: NSColor? = nil) -> CGFloat {
        let parts = SubLineParts(line)
        var right = content.maxX
        func part(_ s: String, _ font: NSFont, _ color: NSColor) {
            guard !s.isEmpty else { return }
            let w = m.width(s, font)
            text(s, font, color, in: NSRect(x: right - w - 1, y: top, width: w + 1, height: height), align: .left)
            right -= w + 1 + m.compactGap
        }
        if parts.reservesUnitSlot { right -= m.width("TPS", m.label) + 1 + m.compactGap }
        part(parts.unit, m.label, theme.label)
        part(parts.value, m.value, valueColor ?? theme.value)
        if labelAtLeft {
            text(parts.label, m.label, theme.label, in: NSRect(x: content.minX, y: top, width: max(0, right - content.minX), height: height),
                 align: .left, truncate: true)
        } else {
            part(parts.label, m.label, theme.label)
        }
        return right
    }

    /// Text on the value font's baseline in the line box, so labels and numbers of different sizes share a baseline
    /// (Windows shifts the label down by AutoCapsule.BaselineShift for the same effect).
    private func text(_ s: String, _ font: NSFont, _ color: NSColor, in box: NSRect, align: NSTextAlignment, truncate: Bool = false) {
        guard !s.isEmpty, box.width > 0 else { return }
        let style = NSMutableParagraphStyle()
        style.alignment = align
        style.lineBreakMode = truncate ? .byTruncatingTail : .byClipping
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
        let valueBox = m.textHeight(m.value)
        let baseline = box.minY + (box.height - valueBox) / 2 + m.value.ascender
        let y = font == m.ring ? box.minY + (box.height - m.textHeight(font)) / 2 : baseline - font.ascender
        (s as NSString).draw(with: NSRect(x: box.minX, y: y, width: box.width, height: m.textHeight(font)),
                             options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }

    /// Rounded top corners, straight sides down to `bottom` (RingModulePath).
    private func modulePath(_ r: NSRect, bottom: CGFloat) -> NSBezierPath {
        let radius = max(1, min(m.radius, r.width / 2))
        let path = NSBezierPath()
        path.move(to: NSPoint(x: r.minX, y: bottom))
        path.line(to: NSPoint(x: r.minX, y: r.minY + radius))
        path.appendArc(withCenter: NSPoint(x: r.minX + radius, y: r.minY + radius), radius: radius, startAngle: 180, endAngle: 270)
        path.line(to: NSPoint(x: r.maxX - radius, y: r.minY))
        path.appendArc(withCenter: NSPoint(x: r.maxX - radius, y: r.minY + radius), radius: radius, startAngle: 270, endAngle: 360)
        path.line(to: NSPoint(x: r.maxX, y: bottom))
        path.close()
        return path
    }

    /// DrawContextRing: track, arc clockwise from 12 o'clock coloured by fill, the share in the middle.
    private func drawRing(_ fill: Double, in box: NSRect) {
        let stroke = max(2, box.width / 9)
        let arc = box.insetBy(dx: stroke / 2 + 0.5, dy: stroke / 2 + 0.5)
        let track = NSBezierPath(ovalIn: arc)
        track.lineWidth = stroke
        theme.track.setStroke()
        track.stroke()
        let clamped = min(max(fill, 0), 1)
        if clamped > 0 {
            let used = NSBezierPath()
            // Flipped: increasing angles run clockwise on screen.
            used.appendArc(withCenter: NSPoint(x: arc.midX, y: arc.midY), radius: arc.width / 2,
                           startAngle: -90, endAngle: -90 + 360 * clamped, clockwise: false)
            used.lineWidth = stroke
            CapsuleTheme.level(clamped < 0.5 ? .fresh : clamped < 0.8 ? .middle : .soon).setStroke()
            used.stroke()
        }
        text("\(Int((clamped * 100).rounded()))%", m.ring, theme.value, in: box, align: .center)
    }

    /// DrawRingNote: model name (label colour), limit or status ("압축 좋음" amber / "압축됨" green / value),
    /// and optional trailing reasoning effort in parentheses (label colour).
    private func drawRingNote(_ p: CapsuleLines) {
        let lines = layout.ringNoteLines
        let lineHeight = m.textHeight(m.label)
        let box = layout.ringNote
        let top = box.minY + (box.height - CGFloat(lines.count) * lineHeight) / 2
        let hasEffort = lines.count >= 2 && lines.last.map { $0.hasPrefix("(") && $0.hasSuffix(")") && $0.count >= 3 } == true
        let statusIndex = hasEffort ? lines.count - 2 : lines.count - 1
        for (index, line) in lines.enumerated() {
            let color: NSColor
            if index == statusIndex {
                color = p.ringNoteAlert ? CapsuleTheme.level(.middle)
                    : p.ringNoteDone ? CapsuleTheme.level(.fresh) : theme.value
            } else {
                color = theme.label
            }
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            (line as NSString).draw(with: NSRect(x: box.minX, y: top + CGFloat(index) * lineHeight, width: box.width, height: lineHeight),
                                    options: [.usesLineFragmentOrigin],
                                    attributes: [.font: m.label, .foregroundColor: color, .paragraphStyle: style])
        }
    }

    /// DrawMeter: Task Manager's tray-icon box (a shaded edge, one part of 16 of its height, above and at the left, a
    /// lit one below and at the right, the inside darkened) filled from the bottom in whole percents, the row where the
    /// fill ends partly covered; the number at the foot, white over a dark 1-pt shadow (the user's style 1, 2026-11-07).
    private func drawMeter(_ bar: NSRect, fill: Double?, color: NSColor, foot: String?) {
        guard bar.width >= 4, bar.height >= 4 else { return }
        let context = NSGraphicsContext.current
        let smoothing = context?.shouldAntialias ?? true
        context?.shouldAntialias = false
        let edge = max(1, (bar.height / 16).rounded())
        let inside = bar.insetBy(dx: edge, dy: edge)
        NSColor(white: 0, alpha: 105 / 255).setFill()
        NSRect(x: bar.minX, y: bar.minY, width: bar.width - edge, height: edge).fill(using: .sourceOver)
        NSRect(x: bar.minX, y: bar.minY + edge, width: edge, height: bar.height - edge).fill(using: .sourceOver)
        NSColor(white: 1, alpha: 110 / 255).setFill()
        NSRect(x: bar.maxX - edge, y: bar.minY, width: edge, height: bar.height).fill(using: .sourceOver)
        NSRect(x: bar.minX + edge, y: bar.maxY - edge, width: bar.width - 2 * edge, height: edge).fill(using: .sourceOver)
        NSColor(white: 0, alpha: 70 / 255).setFill()
        inside.fill(using: .sourceOver)
        if let percent = MeterFormat.percent(fill), percent > 0 {
            let height = inside.height * CGFloat(percent) / 100
            let rows = height.rounded(.down)
            color.setFill()
            NSRect(x: inside.minX, y: inside.maxY - rows, width: inside.width, height: rows).fill(using: .sourceOver)
            let part = height - rows
            if part > 0.01 && rows < inside.height {
                color.withAlphaComponent(part).setFill()
                NSRect(x: inside.minX, y: inside.maxY - rows - 1, width: inside.width, height: 1).fill(using: .sourceOver)
            }
        }
        context?.shouldAntialias = smoothing
        let text = foot ?? MeterFormat.percent(fill).map(String.init) ?? "—"
        let box = NSRect(x: bar.minX + edge, y: bar.minY + edge, width: bar.width - 2 * edge,
                         height: bar.height - 2 * edge - max(1, (edge / 2).rounded(.down)))
        let natural = m.width(text, m.meter)
        let font = natural > box.width && box.width > 0
            ? NSFont.monospacedDigitSystemFont(ofSize: m.meter.pointSize * box.width / natural, weight: .semibold) : m.meter
        let lineHeight = m.textHeight(font)
        let shadow = max(1, (bar.height / 40).rounded(.down))
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let dark = NSColor(srgbRed: 20 / 255, green: 20 / 255, blue: 20 / 255, alpha: 1)
        for (offset, colour) in [(shadow, dark), (0, NSColor.white)] {
            (text as NSString).draw(with: NSRect(x: box.minX + offset, y: box.maxY - lineHeight + offset, width: box.width, height: lineHeight),
                                    options: [.usesLineFragmentOrigin], attributes: [.font: font, .foregroundColor: colour, .paragraphStyle: style])
        }
    }

    /// Spec caption centered directly under a meter bar (auto-shrinks down to 8.5pt, tail-truncates as fallback).
    private func drawMeterCaption(_ caption: String, under bar: NSRect) {
        guard !caption.isEmpty, bar.width > 0 else { return }
        let baseFont = m.meterCaption
        let boxWidth = bar.width + 2
        let natural = m.width(caption, baseFont)
        let font: NSFont
        if natural > boxWidth {
            font = NSFont.systemFont(ofSize: max(8.5, baseFont.pointSize * boxWidth / natural), weight: .medium)
        } else {
            font = baseFont
        }
        let lineHeight = m.textHeight(font)
        let y = bar.maxY + MeterRow.captionGap + (ceil(m.textHeight(baseFont)) - lineHeight) / 2
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        (caption as NSString).draw(with: NSRect(x: bar.minX - 1, y: y, width: boxWidth, height: lineHeight),
                                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                   attributes: [.font: font, .foregroundColor: theme.label, .paragraphStyle: style])
    }

    /// DrawTopLine: the visible CPU lines (1..4, or measuring placeholder) in the label font from the meters' left edge,
    /// cut with "…", over a divider.
    private func drawTopLines() {
        guard layout.topLineRows > 0 else { return }
        let area = layout.topLine
        let margin = max(2, m.ringMargin)
        let left = layout.bars.first?.minX ?? area.minX + m.radius
        let inset = (margin * 3 / 2).rounded(.down)
        let text = NSRect(x: left, y: area.minY + inset, width: area.maxX - m.radius - left, height: area.height - 2 * inset)
        let rows = meters.rows ?? [CpuTop.TopRow(CpuTop.measuring)]
        let slots = layout.topLineRows
        let height = (text.height / CGFloat(slots)).rounded(.down)
        for (index, row) in rows.prefix(slots).enumerated() {
            drawTopRow(row, in: NSRect(x: text.minX, y: text.minY + CGFloat(index) * height, width: text.width, height: height), gap: margin)
        }
        theme.label.withAlphaComponent(110 / 255).setStroke()
        let divider = NSBezierPath()
        divider.move(to: NSPoint(x: area.minX + m.radius, y: area.maxY + 0.5))
        divider.line(to: NSPoint(x: area.maxX - m.radius, y: area.maxY + 0.5))
        divider.lineWidth = 1
        divider.stroke()
    }

    /// Keep the share, host, launcher, program and session badge ahead of the truncatable title.
    private func drawTopRow(_ row: CpuTop.TopRow, in box: NSRect, gap: CGFloat) {
        var box = box
        var line = row.text
        let size = m.textHeight(m.label)
        func place(_ image: NSImage) {
            guard box.width >= size else { return }
            image.draw(in: NSRect(x: box.minX, y: box.minY + (box.height - size) / 2, width: size, height: size))
            box = NSRect(x: box.minX + size + gap, y: box.minY, width: max(0, box.width - size - gap), height: box.height)
        }
        func firstWord() -> String? {
            guard !line.isEmpty else { return nil }
            return line.firstIndex(of: " ").map { String(line[..<$0]) } ?? line
        }
        func dropFirstWord() {
            line = line.firstIndex(of: " ").map { String(line[line.index(after: $0)...]) } ?? ""
        }
        func placeWord(_ word: String, font: NSFont? = nil) {
            let font = font ?? m.label
            topText(word, in: box, font: font)
            let used = m.width(word + " ", font)
            box = NSRect(x: box.minX + used, y: box.minY, width: max(0, box.width - used), height: box.height)
        }
        func placeLauncherWord(_ word: String, bundleID: String?) {
            if let icon = bundleID.flatMap(AppIcons.icon(bundleID:)) { place(icon) } else { placeWord(word) }
            dropFirstWord()
        }
        if let word = firstWord(), CpuTop.isShareWord(word) {
            placeWord(word, font: m.labelBold)
            dropFirstWord()
        }
        if row.host != nil, let word = firstWord(), CpuTop.launcherWord(word) != nil {
            placeLauncherWord(word, bundleID: row.host)
        }
        if let word = firstWord(), CpuTop.launcherWord(word) != nil {
            placeLauncherWord(word, bundleID: row.launcher)
        }
        if let icon = row.programIcon {
            place(ProgramIcons.image(for: icon))
            if !row.named { line = "" }
        }
        if row.sessionBadge, box.width >= size + gap + 12,
           let badge = AppIcons.icon(bundleID: CpuTop.launchers[0].bundleID ?? "") {
            place(badge)
        }
        topText(line, in: box)
    }

    private func topText(_ s: String, in box: NSRect, font: NSFont? = nil) {
        guard !s.isEmpty, box.width > 0 else { return }
        let font = font ?? m.label
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let height = m.textHeight(font)
        (s as NSString).draw(with: NSRect(x: box.minX, y: box.minY + (box.height - height) / 2, width: box.width, height: height),
                             options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                             attributes: [.font: font, .foregroundColor: theme.label, .paragraphStyle: style])
    }

    /// DrawCacheBar: rounded track, fill = time left; white text over the fill, value colour over the track.
    private func drawCacheBar(_ note: String, _ bar: CacheBar, in box: NSRect) {
        guard box.width > 0 else { return }
        let shape = NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2)
        theme.track.setFill()
        shape.fill()
        let filled = NSRect(x: box.minX, y: box.minY, width: (box.width * bar.fill).rounded(), height: box.height)
        let empty = NSRect(x: filled.maxX, y: box.minY, width: box.maxX - filled.maxX, height: box.height)
        if filled.width > 0 {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: filled).addClip()
            CapsuleTheme.level(bar.level).setFill()
            shape.fill()
            text(note, m.label, .white, in: box, align: .center)
            NSGraphicsContext.restoreGraphicsState()
        }
        if empty.width > 0 {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: empty).addClip()
            text(note, m.label, theme.value, in: box, align: .center)
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

/// The host app's own icon (Windows AppIconCache takes it from the running executable).
enum AppIcons {
    private static var cache: [HostApp: NSImage] = [:]
    private static var byBundle: [String: NSImage?] = [:]

    /// An installed app's icon by its bundle id (the CPU lines' launchers); nil when the app is not on this Mac.
    static func icon(bundleID: String) -> NSImage? {
        if let known = byBundle[bundleID] { return known }
        let url = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.bundleURL
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        let image = url.map { NSWorkspace.shared.icon(forFile: $0.path) }
        byBundle[bundleID] = image
        return image
    }
    private static var inked: [Bool: NSImage] = [:]

    /// The logo on the limit pills: Codex's mark in one ink for the bar (LogoInk), Silk Compute's vector mark,
    /// and the other apps' icons as they are.
    static func pillLogo(_ service: PillService, dark: Bool) -> NSImage? {
        if service == .silkCompute { return silkComputeLogo }
        guard let app = service.hostApp else { return nil }
        guard LogoInk.applies(to: service) else { return icon(app) }
        if let known = inked[dark] { return known }
        guard let source = icon(app), let image = inked(source, dark: dark) else { return icon(app) }
        inked[dark] = image
        return image
    }

    static func hasPillLogo(_ service: PillService) -> Bool {
        if service == .silkCompute { return true }
        return service.hostApp.flatMap { icon($0) } != nil
    }

    /// Official Silk Compute #E46925 vector mark (viewBox="0 0 1038 1038", translate(0, 178.5), evenOdd fill rule).
    private static let silkComputeLogo: NSImage = {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: 273.63))
        path.addCurve(to: CGPoint(x: 4.69, y: 262.31), control1: CGPoint(x: 0, y: 269.39), control2: CGPoint(x: 1.69, y: 265.31))
        path.addLine(to: CGPoint(x: 35.31, y: 231.69))
        path.addCurve(to: CGPoint(x: 46.63, y: 227), control1: CGPoint(x: 38.31, y: 228.69), control2: CGPoint(x: 42.39, y: 227))
        path.addLine(to: CGPoint(x: 191, y: 227))
        path.addCurve(to: CGPoint(x: 227, y: 191), control1: CGPoint(x: 210.88, y: 227), control2: CGPoint(x: 227, y: 210.88))
        path.addLine(to: CGPoint(x: 227, y: 46.63))
        path.addCurve(to: CGPoint(x: 231.69, y: 35.31), control1: CGPoint(x: 227, y: 42.39), control2: CGPoint(x: 228.69, y: 38.31))
        path.addLine(to: CGPoint(x: 262.31, y: 4.69))
        path.addCurve(to: CGPoint(x: 273.63, y: 0), control1: CGPoint(x: 265.31, y: 1.69), control2: CGPoint(x: 269.39, y: 0))
        path.addLine(to: CGPoint(x: 407.37, y: 0))
        path.addCurve(to: CGPoint(x: 418.69, y: 4.69), control1: CGPoint(x: 411.61, y: 0), control2: CGPoint(x: 415.69, y: 1.69))
        path.addLine(to: CGPoint(x: 449.31, y: 35.31))
        path.addCurve(to: CGPoint(x: 454, y: 46.63), control1: CGPoint(x: 452.31, y: 38.31), control2: CGPoint(x: 454, y: 42.39))
        path.addLine(to: CGPoint(x: 454, y: 191))
        path.addCurve(to: CGPoint(x: 490, y: 227), control1: CGPoint(x: 454, y: 210.88), control2: CGPoint(x: 470.12, y: 227))
        path.addLine(to: CGPoint(x: 634.37, y: 227))
        path.addCurve(to: CGPoint(x: 645.69, y: 231.69), control1: CGPoint(x: 638.61, y: 227), control2: CGPoint(x: 642.69, y: 228.69))
        path.addLine(to: CGPoint(x: 676.31, y: 262.31))
        path.addCurve(to: CGPoint(x: 681, y: 273.63), control1: CGPoint(x: 679.31, y: 265.31), control2: CGPoint(x: 681, y: 269.39))
        path.addLine(to: CGPoint(x: 681, y: 418))
        path.addCurve(to: CGPoint(x: 717, y: 454), control1: CGPoint(x: 681, y: 437.88), control2: CGPoint(x: 697.12, y: 454))
        path.addLine(to: CGPoint(x: 718, y: 454))
        path.addCurve(to: CGPoint(x: 754, y: 418), control1: CGPoint(x: 737.88, y: 454), control2: CGPoint(x: 754, y: 437.88))
        path.addLine(to: CGPoint(x: 754, y: 46.63))
        path.addCurve(to: CGPoint(x: 758.69, y: 35.31), control1: CGPoint(x: 754, y: 42.39), control2: CGPoint(x: 755.69, y: 38.31))
        path.addLine(to: CGPoint(x: 789.31, y: 4.69))
        path.addCurve(to: CGPoint(x: 800.63, y: 0), control1: CGPoint(x: 792.31, y: 1.69), control2: CGPoint(x: 796.39, y: 0))
        path.addLine(to: CGPoint(x: 991.37, y: 0))
        path.addCurve(to: CGPoint(x: 1002.69, y: 4.69), control1: CGPoint(x: 995.61, y: 0), control2: CGPoint(x: 999.69, y: 1.69))
        path.addLine(to: CGPoint(x: 1033.31, y: 35.31))
        path.addCurve(to: CGPoint(x: 1038, y: 46.63), control1: CGPoint(x: 1036.31, y: 38.31), control2: CGPoint(x: 1038, y: 42.39))
        path.addLine(to: CGPoint(x: 1038, y: 107.37))
        path.addCurve(to: CGPoint(x: 1033.31, y: 118.69), control1: CGPoint(x: 1038, y: 111.61), control2: CGPoint(x: 1036.31, y: 115.69))
        path.addLine(to: CGPoint(x: 1002.69, y: 149.31))
        path.addCurve(to: CGPoint(x: 991.37, y: 154), control1: CGPoint(x: 999.69, y: 152.31), control2: CGPoint(x: 995.61, y: 154))
        path.addLine(to: CGPoint(x: 944, y: 154))
        path.addCurve(to: CGPoint(x: 908, y: 190), control1: CGPoint(x: 924.12, y: 154), control2: CGPoint(x: 908, y: 170.12))
        path.addLine(to: CGPoint(x: 908, y: 567.5))
        path.addCurve(to: CGPoint(x: 794.5, y: 681), control1: CGPoint(x: 908, y: 630.19), control2: CGPoint(x: 857.19, y: 681))
        path.addLine(to: CGPoint(x: 46.63, y: 681))
        path.addCurve(to: CGPoint(x: 35.31, y: 676.31), control1: CGPoint(x: 42.39, y: 681), control2: CGPoint(x: 38.31, y: 679.31))
        path.addLine(to: CGPoint(x: 4.69, y: 645.69))
        path.addCurve(to: CGPoint(x: 0, y: 634.37), control1: CGPoint(x: 1.69, y: 642.69), control2: CGPoint(x: 0, y: 638.61))
        path.closeSubpath()

        path.move(to: CGPoint(x: 252, y: 288))
        path.addCurve(to: CGPoint(x: 288, y: 252), control1: CGPoint(x: 252, y: 268.12), control2: CGPoint(x: 268.12, y: 252))
        path.addLine(to: CGPoint(x: 393, y: 252))
        path.addCurve(to: CGPoint(x: 429, y: 288), control1: CGPoint(x: 412.88, y: 252), control2: CGPoint(x: 429, y: 268.12))
        path.addLine(to: CGPoint(x: 429, y: 393))
        path.addCurve(to: CGPoint(x: 393, y: 429), control1: CGPoint(x: 429, y: 412.88), control2: CGPoint(x: 412.88, y: 429))
        path.addLine(to: CGPoint(x: 288, y: 429))
        path.addCurve(to: CGPoint(x: 252, y: 393), control1: CGPoint(x: 268.12, y: 429), control2: CGPoint(x: 252, y: 412.88))
        path.closeSubpath()

        let fillColor = NSColor(srgbRed: 0xE4 / 255.0, green: 0x69 / 255.0, blue: 0x25 / 255.0, alpha: 1).cgColor
        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState()
            ctx.scaleBy(x: rect.width / 1038.0, y: rect.height / 1038.0)
            ctx.translateBy(x: 0, y: 178.5)
            ctx.addPath(path)
            ctx.setFillColor(fillColor)
            ctx.fillPath(using: .evenOdd)
            ctx.restoreGState()
            return true
        }
        image.isTemplate = false
        return image
    }()

    /// The icon drawn at 64 px and run through LogoInk pixel by pixel.
    private static func inked(_ source: NSImage, dark: Bool) -> NSImage? {
        let side = 64
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: side * 4, bitsPerPixel: 32), let data = rep.bitmapData else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        source.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        for i in stride(from: 0, to: side * side * 4, by: 4) {
            let out = LogoInk.pixel((data[i], data[i + 1], data[i + 2], data[i + 3]), dark: dark)
            (data[i], data[i + 1], data[i + 2], data[i + 3]) = out
        }
        let image = NSImage(size: source.size.width > 0 ? NSSize(width: 32, height: 32) : .zero)
        image.addRepresentation(rep)
        return image
    }

    static func icon(_ app: HostApp?) -> NSImage? {
        guard let app else { return nil }
        if let known = cache[app] { return known }
        guard let url = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).first?.bundleURL
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) else { return nil }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache[app] = image
        return image
    }
}
