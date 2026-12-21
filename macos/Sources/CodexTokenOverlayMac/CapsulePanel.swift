import AppKit
import CodexTokenCore

/// Where the capsule sits on its app's window (Windows AnchorMode; default InsideBottomRight for every app).
enum AnchorMode: Int, CaseIterable {
    case auto = 0, insideTopRight = 1, insideBottomRight = 2, titleBarTopRight = 3

    /// Menu order and words as on Windows (배치 ▸ <app> 배치).
    static let menuOrder: [AnchorMode] = [.titleBarTopRight, .auto, .insideTopRight, .insideBottomRight]
    var title: String {
        switch self {
        case .titleBarTopRight: return "제목 표시줄 오른쪽"
        case .auto: return "자동 배치"
        case .insideTopRight: return "창 안 오른쪽 위"
        case .insideBottomRight: return "창 안 오른쪽 아래"
        }
    }
}

/// Which way the Ctrl list opens from the capsule.
enum ListDirection { case up, down }

/// The turn capsule floating on another app's window (Windows TokenStripForm: borderless, never activates, drop
/// shadow, opacity 0.97). Clicks pass through it except while its Ctrl list is open or in edit mode; it takes the
/// keyboard only in edit mode (a non-activating panel, so the host app stays the active one).
final class CapsulePanel: NSPanel {
    private let view = TurnCapsuleView()
    /// Cached collapsed rise (capsule.minY at 100%) so `show` avoids re-measuring text on every 200 ms tick.
    private var collapsedRise: (lines: CapsuleLines, minY: CGFloat)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 120, height: 34),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        alphaValue = 0.97
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = .normal
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        contentView = view
        editView.isHidden = true
        view.addSubview(editView)
    }

    /// Edit mode's border, hint, handle and drags (EditMode.swift), over the capsule in its unscaled coordinates.
    let editView = CapsuleEditView()
    /// Edit mode (위치·크기 조절…): the only time the panel takes the keyboard (Enter / Esc) and the drags.
    private(set) var editing = false
    /// OverlayScalePercent as last shown, as a factor.
    private(set) var scale: CGFloat = 1

    override var canBecomeKey: Bool { editing }
    override var canBecomeMain: Bool { false }

    func setEditing(_ on: Bool) {
        guard on != editing else { return }
        editing = on
        editView.isHidden = !on
        editView.message = nil
        ignoresMouseEvents = !on
        view.onClick = nil
        if on {
            editView.needsDisplay = true
            makeKey()
            makeFirstResponder(editView)
        } else if isKeyWindow {
            resignKey()
        }
    }

    /// The capsule's size (without the ring module) at a scale, as shown.
    func capsuleSize(at scalePercent: Int) -> CGSize {
        let s = CGFloat(scalePercent) / 100
        return CGSize(width: view.layout.capsule.width * s, height: view.layout.capsule.height * s)
    }

    /// Which way the list opens from where the capsule was last put.
    private(set) var direction = ListDirection.up

    /// Shows the lines on the target window and keeps the capsule just in front of it (OverlayLayout.CalculateLegacy
    /// with BelowRing). `listOpen`: the ring module is left out while the list is open (Windows adds it only to a
    /// collapsed capsule) and the capsule keeps its place.
    /// `placement`: OverlayScalePercent, and with manual placement the capsule's centre (OverlayLayout.CalculateManual:
    /// centred there, kept inside the screen's usable area, the list opening below).
    func show(_ lines: CapsuleLines, on target: TrackedWindow, anchor: AnchorMode, headerOffset: CGFloat, listOpen: Bool,
              ownZIndex: Int?, placement: CapsulePlacement = CapsulePlacement(center: nil, scalePercent: 100)) {
        var shown = lines
        // The open list drops the ring and the meters (Windows: neither on the open panel).
        if listOpen { shown.contextFill = nil; shown.ringNote = nil; shown.cpuMeter = false }
        if view.lines != shown { view.lines = shown }
        let icon = AppIcons.icon(lines.app)
        if view.icon !== icon { view.icon = icon; view.needsDisplay = true }
        let theme = CapsuleTheme.current
        if theme.background != view.theme.background { view.theme = theme }
        let layout = view.layout
        let sanitizedScale = ManualAttachmentRules.sanitizeScale(placement.scalePercent)
        let s = CGFloat(sanitizedScale) / 100
        scale = s
        if editView.theme.background != theme.background { editView.theme = theme }
        if editView.capsule != layout.capsule { editView.capsule = layout.capsule }
        if editView.module != layout.module { editView.module = layout.module }
        if editView.fullTopRow != layout.fullTopRow { editView.fullTopRow = layout.fullTopRow }
        if editView.capsuleWithRow != layout.capsuleWithRow { editView.capsuleWithRow = layout.capsuleWithRow }
        editView.scalePercent = sanitizedScale
        // The ring's height above the capsule when collapsed, even while the list hides it, so the capsule never moves.
        // Keep the captured rise locked while `listOpen == true` so 2s `cpuTopRowCount` changes never jump the open list.
        let baseRise: CGFloat
        if !listOpen {
            baseRise = layout.capsule.minY
            collapsedRise = (lines, baseRise)
        } else if let cached = collapsedRise {
            baseRise = cached.minY
        } else {
            baseRise = CapsuleLayout.measure(lines).capsule.minY
            collapsedRise = (lines, baseRise)
        }
        let rise = baseRise * s
        let window = WindowTracker.appKitRect(target.bounds)
        let screen = WindowTracker.screen(for: window).map { WindowTracker.usableFrame(for: window, on: $0) } ?? window
        let host = window.intersection(screen).isNull ? window : window.intersection(screen)
        let (w, h) = (layout.capsule.width * s, layout.capsule.height * s)
        let inside: CGFloat = 18, outside: CGFloat = 10, bottomOffset: CGFloat = 70
        var x: CGFloat, y: CGFloat
        var mode = anchor
        var outsideSide = false
        if let center = placement.center {
            // Manual placement: kept inside the usable area, ring included; with no room it is hidden for space.
            guard let rect = ManualLayout.capsuleRect(center: center, size: CGSize(width: w, height: h), rise: rise,
                                                      workingArea: WindowTracker.appKitRect(manualArea(window))) else { hide(); return }
            let onScreen = WindowTracker.appKitRect(rect)
            place(x: onScreen.minX, y: onScreen.minY, layout: layout, target: target, ownZIndex: ownZIndex)
            direction = .down
            return
        }
        if mode == .auto {
            if screen.maxX - host.maxX >= w + outside {
                x = host.maxX + outside; y = max(host.minY + bottomOffset, screen.minY + outside); outsideSide = true
            } else if host.minX - screen.minX >= w + outside {
                x = host.minX - w - outside; y = max(host.minY + bottomOffset, screen.minY + outside); outsideSide = true
            } else { mode = .insideTopRight; x = 0; y = 0 }
        } else { x = 0; y = 0 }
        if !outsideSide {
            switch mode {
            case .insideBottomRight:
                x = host.maxX - w - inside; y = host.minY + inside
            case .titleBarTopRight:
                x = host.maxX - w - 14; y = host.maxY - 7 - rise - h
            default:
                x = host.maxX - w - inside; y = host.maxY - headerOffset - rise - h
            }
        }
        x = min(max(x, screen.minX + outside), screen.maxX - w - outside)
        y = min(max(y, screen.minY + outside), screen.maxY - h - outside - rise)
        if mode == .insideBottomRight { direction = .up }
        else if anchor == .auto { direction = (y - screen.minY) >= (screen.maxY - (y + h + rise)) ? .down : .up }
        else { direction = .down }
        place(x: x, y: y, layout: layout, target: target, ownZIndex: ownZIndex)
    }

    /// Puts the capsule's bottom-left at (x, y): the capsule is the panel's bottom part, the ring module stands above
    /// its right end. The view draws at 100 % in its bounds; the frame carries the scale.
    private func place(x: CGFloat, y: CGFloat, layout: CapsuleLayout, target: TrackedWindow, ownZIndex: Int?) {
        let frame = NSRect(x: (x - layout.capsule.minX * scale).rounded(), y: y.rounded(),
                           width: ceil(layout.size.width * scale), height: ceil(layout.size.height * scale))
        let sizeChanged = frame.size != self.frame.size
        let frameChanged = frame != self.frame
        if frameChanged { setFrame(frame, display: false) }
        let bounds = NSSize(width: frame.width / scale, height: frame.height / scale)
        if view.bounds.size != bounds { view.setBoundsSize(bounds); view.needsDisplay = true }
        if editView.frame != NSRect(origin: .zero, size: bounds) { editView.frame = NSRect(origin: .zero, size: bounds) }
        if sizeChanged { view.needsDisplay = true }
        if frameChanged { displayIfNeeded() }
        // Behind the target (or not shown yet) → put it right in front of the target window, not above everything:
        // a window that covers the app also covers the capsule.
        if !isVisible || ownZIndex.map({ $0 > target.zIndex }) ?? true {
            order(.above, relativeTo: Int(target.number))
        }
    }

    /// Manual placement's area: the usable area plus the host's part of the screen (WorkingArea).
    private func manualArea(_ window: NSRect) -> NSRect {
        guard let display = WindowTracker.screen(for: window) else { return window }
        return WorkingArea.forHost(visible: display.visibleFrame, screen: display.frame, host: window)
    }

    func hide() {
        if isVisible { orderOut(nil) }
    }

    /// The meters' readings and the CPU lines (Windows SetMeters / SetTopLines); redrawn only when visually changed.
    func setMeters(_ state: MeterState) {
        if !view.meters.visuallyEqual(to: state) { view.meters = state }
    }

    /// The Option B M6 Local Compute Monitor snapshot; redrawn in-place only when visually changed.
    func setLocalCompute(_ state: M6MonitorSnapshot) {
        if !view.localCompute.capsuleVisuallyEqual(to: state) { view.localCompute = state }
    }

    /// Clicks reach the capsule only while its Ctrl list is open (they pin or close it); otherwise they pass through.
    func takeClicks(_ on: Bool, onClick: (() -> Void)? = nil) {
        guard !editing else { return }
        ignoresMouseEvents = !on
        view.onClick = on ? onClick : nil
    }

    /// The capsule's own rect on screen (without the ring module), for placing the list under it.
    var capsuleFrame: NSRect {
        let c = view.layout.capsule
        return NSRect(x: frame.minX + c.minX * scale, y: frame.maxY - c.maxY * scale, width: c.width * scale, height: c.height * scale)
    }

    /// True when the screen point is on the capsule's shape (the capsule and its ring module, not the transparent
    /// corner of the panel): Windows' window shape is that union, so only it takes the pointer.
    func shapeContains(_ point: NSPoint) -> Bool {
        guard isVisible, frame.contains(point) else { return false }
        let local = NSPoint(x: (point.x - frame.minX) / scale, y: (frame.maxY - point.y) / scale)
        if view.layout.fullTopRow { return view.layout.capsuleWithRow.contains(local) }
        return view.layout.capsule.contains(local) || view.layout.module.contains(local)
    }
}

final class CapsuleView: NSView {
    var text = NSAttributedString() { didSet { invalidateIntrinsicContentSize() } }
    private let padding = NSSize(width: 10, height: 3)

    override var fittingSize: NSSize {
        let size = text.size()
        return NSSize(width: ceil(size.width) + padding.width * 2, height: max(20, ceil(size.height) + padding.height * 2))
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor(calibratedWhite: 0.12, alpha: 0.88).setFill()
        path.fill()
        NSColor(calibratedWhite: 1, alpha: 0.18).setStroke()
        path.lineWidth = 1
        path.stroke()
        let size = text.size()
        text.draw(at: NSPoint(x: padding.width, y: (bounds.height - size.height) / 2))
    }
}

enum CapsuleText {
    static let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)

    /// Green under 70 %, orange under 90 %, red from 90 % or when the limit is reached.
    static func color(_ percent: Int, reached: Bool = false) -> NSColor {
        if reached || percent >= 90 { return NSColor(calibratedRed: 1, green: 0.42, blue: 0.4, alpha: 1) }
        if percent >= 70 { return NSColor(calibratedRed: 1, green: 0.72, blue: 0.3, alpha: 1) }
        return NSColor(calibratedRed: 0.45, green: 0.88, blue: 0.55, alpha: 1)
    }

    /// Builds "label 21% · label 10%" with colored numbers; plain parts are light gray.
    static func make(_ parts: [(String, Int?, Bool)]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let plain: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(calibratedWhite: 0.86, alpha: 1)]
        for (index, part) in parts.enumerated() {
            if index > 0 { result.append(NSAttributedString(string: "  ", attributes: plain)) }
            result.append(NSAttributedString(string: part.0, attributes: plain))
            if let percent = part.1 {
                result.append(NSAttributedString(string: " \(percent)%", attributes: [
                    .font: font, .foregroundColor: color(percent, reached: part.2)]))
            }
        }
        return result
    }
}
