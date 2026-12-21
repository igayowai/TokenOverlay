import Foundation

/// Where the three meter bars go in the row over the capsule (Windows AutoCapsule.MeterBars and the meter part of
/// OverlayLayoutCalculator.WithRing), on numbers only so the rules can be checked without fonts. Points, top-left origin
/// of the row. The user's look (2026-11-07): bars 7 wide to 8 tall like Task Manager's tray icon, about a margin
/// apart, never narrower than "100" in the meter font; CPU, memory, GPU from the left.
public enum MeterRow {
    public static let aspect: CGFloat = 7.0 / 8.0
    /// The widest number a bar shows inside it.
    public static let numberSample = "100"
    public static let count = 3
    public static let barTopPadding: CGFloat = 7
    public static let captionGap: CGFloat = 3
    public static let captionBottomPadding: CGFloat = 6

    public static func barGap(margin: CGFloat) -> CGFloat { margin + 1 }

    public static func rowHeight(disc: CGFloat, margin: CGFloat, captionHeight: CGFloat, baseGap: CGFloat) -> CGFloat {
        let content = barTopPadding + (disc - 4 * margin) + captionGap + ceil(captionHeight) + captionBottomPadding
        return max(disc + baseGap, ceil(content))
    }

    private static func rightMargin(margin: CGFloat, note: CGFloat, ring: CGFloat) -> CGFloat {
        ring == 0 && note == 0 ? max(6, 2 * margin) : 2 * margin
    }

    /// The bars from the row's top left: each as tall as the ring less a margin above and below, placed at
    /// `barTopPadding` with `barGap(margin:)` between bars, the first clear of the rounded corner. `room`: the row's
    /// width left of the ring and its lines; where 7:8 would not leave room for all three, the bars narrow to fit,
    /// never below the number.
    public static func bars(disc: CGFloat, margin: CGFloat, radius: CGFloat, numberWidth: CGFloat, room: CGFloat) -> [CGRect] {
        let top = barTopPadding
        let height = disc - 4 * margin
        let gap = barGap(margin: margin)
        let clear = top >= radius ? 0 : (radius - (radius * radius - (radius - top) * (radius - top)).squareRoot()).rounded(.up)
        let left = max(6, max(2 * margin, clear + margin))
        let fits = ((room - left - 2 * margin - 2 * gap) / 3).rounded(.down)
        let width = max(numberWidth + 2 * margin, min(fits, (height * aspect).rounded(.toNearestOrEven)))
        return (0..<count).map { CGRect(x: left + CGFloat($0) * (width + gap), y: top, width: width, height: height) }
    }

    /// How many of the bars fit left of the ring's lines and the ring (the last goes first).
    public static func shown(_ bars: [CGRect], margin: CGFloat, note: CGFloat, ring: CGFloat, width: CGFloat) -> Int {
        let right = rightMargin(margin: margin, note: note, ring: ring)
        var count = bars.count
        while count > 0 && bars[count - 1].maxX + right + note + ring > width + 1e-6 { count -= 1 }
        return count
    }

    public struct Plan: Equatable, Sendable {
        /// The capsule's width: wider than given when the meters needed it (it grows to the left; its right edge stays).
        public var width: CGFloat
        /// The ring's lines' width (0: left out).
        public var note: CGFloat
        /// The model's name is drawn on two lines.
        public var broken: Bool
        /// The bars shown, from the row's top left.
        public var bars: [CGRect]
    }

    /// The meters' row: `note` is the ring's lines as the capsule without meters has them (full, broken or 0), `full`
    /// their natural width, `broken` their width with the model's name on two lines (nil when it cannot break), `ring`
    /// the ring's width (0 without a ring). A name too long for all three bars goes on two lines when they then fit
    /// (2026-11-15, "잘린다 막대그래프가"); still not all three, the capsule widens so all three, the lines and the ring
    /// fit (2026-11-16, "CPU어디감").
    public static func plan(width: CGFloat, disc: CGFloat, margin: CGFloat, radius: CGFloat, numberWidth: CGFloat,
                            ring: CGFloat, note: CGFloat, full: CGFloat, broken: CGFloat?) -> Plan {
        var width = width, note = note
        var isBroken = broken != nil && note == broken && note < full
        func row(_ noteWidth: CGFloat) -> [CGRect] {
            let extraRight = rightMargin(margin: margin, note: noteWidth, ring: ring) - 2 * margin
            return bars(disc: disc, margin: margin, radius: radius, numberWidth: numberWidth, room: width - noteWidth - ring - extraRight)
        }
        var all = row(note)
        var count = shown(all, margin: margin, note: note, ring: ring, width: width)
        let narrow = ring == 0 ? 0 : min(full, broken ?? full)
        if count < MeterRow.count, note > 0, let broken, broken < note {
            let tried = row(broken)
            if shown(tried, margin: margin, note: broken, ring: ring, width: width) == MeterRow.count {
                (note, all, count, isBroken) = (broken, tried, MeterRow.count, true)
            }
        }
        if count < MeterRow.count {
            note = narrow
            isBroken = broken != nil && note == broken && note < full
            let least = bars(disc: disc, margin: margin, radius: radius, numberWidth: numberWidth, room: 0)
            let right = rightMargin(margin: margin, note: note, ring: ring)
            let wider = least[MeterRow.count - 1].maxX + right + note + ring - width
            if wider > 0 { width += wider }
            all = row(note)
            count = shown(all, margin: margin, note: note, ring: ring, width: width)
        }
        return Plan(width: width, note: note, broken: isBroken, bars: Array(all.prefix(count)))
    }

    /// The CPU lines' area over the row: `rows` lines of label text and a margin and a half above and under them
    /// (0 when no lines are shown).
    public static func topLineHeight(labelLine: CGFloat, margin: CGFloat, rows: Int = CpuTop.rowCount) -> CGFloat {
        guard rows > 0 else { return 0 }
        return CGFloat(rows) * labelLine + 3 * max(2, margin)
    }
}
