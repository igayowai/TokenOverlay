import CoreGraphics

/// Where the Ctrl list opens (Windows OverlayLayout: TryGetPanelSize, the normal direction, then AdaptiveList —
/// "안 들어갈 때만 적응형", user 2026-11-15). Rectangles are in AppKit screen points (origin bottom left, y up).
public struct ListFit: Equatable, Sendable {
    /// The list's frame.
    public var frame: CGRect
    /// Rows a little lower than normal (down to 24 of 30) when that is what makes the list fit.
    public var rowHeight: CGFloat
    /// Text and sizes in percent: the set scale, lower only for the list alone on a screen lower than the list.
    public var scale: Int
    /// The list alone: the capsule is hidden under it.
    public var capsuleHidden: Bool
    /// The list opens above the capsule.
    public var up: Bool

    public static let gap: CGFloat = 6
    public static let normalRow: CGFloat = 30
    public static let minimumRow: CGFloat = 24
    /// CompactPanelChromeHeightDip.
    public static let chrome: CGFloat = 54
    /// ManualAttachmentRules.MinimumScalePercent.
    public static let minimumScale = 60

    /// TryGetPanelSize: rows at 30, or squeezed down to 24 to fit `room`; nil when even that does not fit.
    public static func panel(rows: Int, scale: Int, room: CGFloat) -> (height: CGFloat, row: CGFloat)? {
        let s = CGFloat(scale) / 100
        let chrome = (chrome * s).rounded(), normal = (normalRow * s).rounded(), minimum = (minimumRow * s).rounded()
        let full = chrome + CGFloat(rows) * normal
        if full <= room { return (full, normal) }
        guard rows > 0 else { return nil }
        let row = ((room - chrome) / CGFloat(rows)).rounded(.down)
        guard row >= minimum else { return nil }
        let height = chrome + CGFloat(rows) * min(row, normal)
        return height <= room ? (height, min(row, normal)) : nil
    }

    /// - Parameters:
    ///   - capsule: the capsule's frame on screen.
    ///   - screen: the screen's usable area.
    ///   - rows: the list's rows (ListContent.rowCount).
    ///   - up: the side the capsule's placement opens to (bottom-right anchors open up).
    ///   - width: the list's width at a scale (percent).
    ///   - scale: the set size (OverlayScalePercent, 60–130); the list alone steps down from it.
    public static func place(capsule: CGRect, screen: CGRect, rows: Int, up: Bool, scale set: Int = 100,
                             width: (Int) -> CGFloat) -> ListFit? {
        let start = min(max(set, minimumScale), 130)
        func opened(_ above: Bool) -> ListFit? {
            let scale = start
            let w = max(width(scale), capsule.width)
            let left = max(screen.minX, capsule.maxX - w)
            guard left + w <= screen.maxX, left <= capsule.minX else { return nil }
            let room = above ? screen.maxY - capsule.maxY - gap : capsule.minY - gap - screen.minY
            guard let (height, row) = panel(rows: rows, scale: scale, room: room) else { return nil }
            let y = above ? capsule.maxY + gap : capsule.minY - gap - height
            return ListFit(frame: CGRect(x: left, y: y, width: w, height: height), rowHeight: row, scale: scale,
                           capsuleHidden: false, up: above)
        }
        // Where the placement opens it, as before.
        if let normal = opened(up) { return normal }
        // (1) The other side; with the capsule low on the screen, above is tried first.
        let low = screen.maxY - capsule.maxY > capsule.minY - screen.minY
        for above in low ? [true, false] : [false, true] {
            if let other = opened(above) { return other }
        }
        // (2) and (3) The list alone over the capsule's spot (so the pointer stays on it), at this size and then smaller.
        for scale in stride(from: start, through: minimumScale, by: -1) {
            let w = max(width(scale), capsule.width)
            guard w <= screen.width, let (height, row) = panel(rows: rows, scale: scale, room: screen.height) else { continue }
            let x = min(max(capsule.maxX - w, screen.minX), screen.maxX - w)
            let y = min(max(low ? capsule.minY : capsule.maxY - height, screen.minY), screen.maxY - height)
            return ListFit(frame: CGRect(x: x, y: y, width: w, height: height), rowHeight: row, scale: scale,
                           capsuleHidden: true, up: low)
        }
        return nil
    }

    /// True when an expand-list modifier (Control or Command) is held in either AppKit's current event flags
    /// or Quartz's combined session state. Accepting Command alongside Control allows Windows Ctrl keys
    /// forwarded as macOS Command (e.g., over Parsec) to expand the list just like local Control.
    public static func isExpandModifierActive(appKitControl: Bool, appKitCommand: Bool,
                                              sessionFlags: CGEventFlags) -> Bool {
        appKitControl || appKitCommand || !sessionFlags.intersection([.maskControl, .maskCommand]).isEmpty
    }

    /// True while the pointer stays inside the open list's hover zone (`± margin` pt around the active
    /// list+capsule bounds, or the collapsed panel frame that opened the list before meters/rings hid).
    public static func hoverContains(_ point: CGPoint, list: CGRect, capsule: CGRect, alone: Bool,
                                     trigger: CGRect? = nil, margin: CGFloat = gap) -> Bool {
        let base = alone ? list : list.union(capsule)
        if base.insetBy(dx: -margin, dy: -margin).contains(point) { return true }
        if let trigger, trigger.insetBy(dx: -margin, dy: -margin).contains(point) { return true }
        return false
    }
}
