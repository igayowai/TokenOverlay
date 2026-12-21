import AppKit
import CodexTokenCore

// Edit mode (위치·크기 조절…): Windows OverlayContext.Editing.cs, TokenStripForm's edit gestures and decorations,
// AttachmentTargetHighlightForm. The maths and the edit's state are CodexTokenCore's ManualAttachment; this file is the
// AppKit side: the capsule's edit decorations and drags, the ring around the host window, and the steps between them.
// Coordinates handed to the core are global top-left (y down), as CGWindowList bounds.

/// What the edit mode draws over the capsule (TokenStripForm.RenderDecorations): a border, "끌어서 위치 조절" in place of
/// the numbers, and the resize handle (two diagonal strokes) in the bottom-right corner. It lies over the capsule view
/// in the capsule view's own (unscaled, flipped) coordinates, so the panel's scale applies to it too. It also takes the
/// drags (body = move, handle = resize) and Enter / Esc.
final class CapsuleEditView: NSView {
    static let hint = "끌어서 위치 조절"
    static let saveFailure = "오버레이를 Codex·Claude 창 위로 옮겨주셈."
    /// EditHandleSize (dip before scale).
    static let handleSize: CGFloat = 12

    enum Kind { case move, resize }
    struct Gesture {
        var kind: Kind
        var ended: Bool
        /// The pointer, global top-left coordinates.
        var cursor: CGPoint
        /// The capsule's top-left when the drag began, global top-left coordinates (kept while resizing).
        var fixedTopLeft: CGPoint
        /// The capsule's centre now, global top-left coordinates.
        var capsuleCenter: CGPoint
        var scalePercent: Int
    }

    var capsule = NSRect.zero { didSet { if capsule != oldValue && !isHidden { needsDisplay = true } } }
    var module = NSRect.zero { didSet { if module != oldValue && !isHidden { needsDisplay = true } } }
    var fullTopRow = false { didSet { if oldValue != fullTopRow { needsDisplay = true } } }
    var capsuleWithRow: NSRect = .zero { didSet { if oldValue != capsuleWithRow { needsDisplay = true } } }
    var theme = CapsuleTheme.dark { didSet { if theme.background != oldValue.background && !isHidden { needsDisplay = true } } }
    /// The scale the capsule is drawn at (the drag's start scale).
    var scalePercent = 100
    /// Replaces the hint after a save that could not be done (Windows shows it in a balloon).
    var message: String? { didSet { if message != oldValue && !isHidden { needsDisplay = true } } }
    var onGesture: ((Gesture) -> Void)?
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?

    private let m = CapsuleMetrics()
    private var drag: (kind: Kind, start: NSPoint, origin: NSPoint, size: CGSize, topLeft: CGPoint, scale: Int)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var light: Bool { theme.background == CapsuleTheme.light.background }
    /// WindowsTheme Border: white α36 (dark), black α32 (light).
    var borderColor: NSColor { light ? NSColor(white: 0, alpha: 32 / 255) : NSColor(white: 1, alpha: 36 / 255) }

    /// EditResizeHandleBounds: the capsule's bottom-right square, no larger than the capsule.
    var handle: NSRect {
        let size = min(Self.handleSize, capsule.width, capsule.height)
        return NSRect(x: capsule.maxX - size, y: capsule.maxY - size, width: size, height: size)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard capsule.width > 0 else { return }
        let r = m.radius
        if fullTopRow && capsuleWithRow != .zero {
            // Cover the capsule's numbers while keeping the top meters/CPU lines visible, then outline the whole piece.
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: capsuleWithRow, xRadius: r, yRadius: r).addClip()
            theme.background.setFill()
            capsule.fill()
            NSGraphicsContext.restoreGraphicsState()
            theme.label.withAlphaComponent(110 / 255).setStroke()
            let joint = NSBezierPath()
            joint.move(to: NSPoint(x: capsule.minX + r, y: capsule.minY + 0.5))
            joint.line(to: NSPoint(x: capsule.maxX - r, y: capsule.minY + 0.5))
            joint.lineWidth = 1
            joint.stroke()
            let outline = NSBezierPath(roundedRect: capsuleWithRow.insetBy(dx: 0.5, dy: 0.5), xRadius: r, yRadius: r)
            outline.lineWidth = 1
            borderColor.setStroke()
            outline.stroke()
        } else {
            if module != .zero {
                // The module's outline down to the capsule's top (RingModulePath, open, right side ending a radius lower).
                let block = module.insetBy(dx: 0.5, dy: 0.5)
                let outline = NSBezierPath()
                outline.move(to: NSPoint(x: block.minX, y: capsule.minY))
                outline.line(to: NSPoint(x: block.minX, y: block.minY + r))
                outline.appendArc(withCenter: NSPoint(x: block.minX + r, y: block.minY + r), radius: r, startAngle: 180, endAngle: 270)
                outline.line(to: NSPoint(x: block.maxX - r, y: block.minY))
                outline.appendArc(withCenter: NSPoint(x: block.maxX - r, y: block.minY + r), radius: r, startAngle: 270, endAngle: 360)
                outline.line(to: NSPoint(x: block.maxX, y: capsule.minY + r))
                outline.lineWidth = 1
                borderColor.setStroke()
                outline.stroke()
            }
            // The capsule's face without its numbers, with a border.
            let face = NSBezierPath(roundedRect: capsule, xRadius: r, yRadius: r)
            theme.background.setFill()
            face.fill()
            let border = NSBezierPath(roundedRect: capsule.insetBy(dx: 0.5, dy: 0.5), xRadius: r, yRadius: r)
            border.lineWidth = 1
            borderColor.setStroke()
            border.stroke()
            if module != .zero {
                // Where the module stands the two are one piece: no border across the joint, then the joint line itself.
                theme.background.setFill()
                NSRect(x: module.minX + 1, y: capsule.minY, width: module.width - 2, height: 1.5).fill()
                theme.label.withAlphaComponent(110 / 255).setStroke()
                let joint = NSBezierPath()
                joint.move(to: NSPoint(x: module.minX + r, y: capsule.minY + 0.5))
                joint.line(to: NSPoint(x: module.maxX - r, y: capsule.minY + 0.5))
                joint.lineWidth = 1
                joint.stroke()
            }
        }
        // The hint, centred left of the handle.
        let content = capsule.insetBy(dx: m.padding, dy: 0)
        let hintRight = max(content.minX, content.maxX - Self.handleSize - m.gap)
        let text = message ?? Self.hint
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let height = m.textHeight(m.label)
        (text as NSString).draw(with: NSRect(x: content.minX, y: capsule.midY - height / 2, width: hintRight - content.minX, height: height),
                                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                attributes: [.font: m.label, .foregroundColor: message == nil ? theme.label : theme.accent,
                                             .paragraphStyle: style])
        // DrawEditHandle: two strokes in the divider colour.
        let h = handle
        let inset: CGFloat = 1
        let middle = max(inset, (h.width / 2).rounded(.down)), third = max(inset, (h.width / 3).rounded(.down))
        let strokes = NSBezierPath()
        strokes.move(to: NSPoint(x: h.maxX - middle, y: h.maxY - inset))
        strokes.line(to: NSPoint(x: h.maxX - inset, y: h.maxY - middle))
        strokes.move(to: NSPoint(x: h.maxX - third, y: h.maxY - inset))
        strokes.line(to: NSPoint(x: h.maxX - inset, y: h.maxY - third))
        strokes.lineWidth = 1
        theme.divider.setStroke()
        strokes.stroke()
    }

    // MARK: drags (TokenStripForm.HandleMouseDown / Move / Up)

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let draggable = fullTopRow && capsuleWithRow != .zero
            ? capsuleWithRow.contains(local)
            : (capsule.contains(local) || (module != .zero && module.contains(local)))
        guard let window, draggable else { return }
        message = nil
        let scale = CGFloat(scalePercent) / 100
        let size = CGSize(width: capsule.width * scale, height: capsule.height * scale)
        // The capsule's top-left on screen, top-left coordinates.
        let topLeft = WindowTracker.topLeftPoint(NSPoint(x: window.frame.minX + capsule.minX * scale,
                                                         y: window.frame.maxY - capsule.minY * scale))
        drag = (handle.contains(local) ? .resize : .move, NSEvent.mouseLocation, window.frame.origin, size, topLeft, scalePercent)
    }

    override func mouseDragged(with event: NSEvent) { report(ended: false) }

    override func mouseUp(with event: NSEvent) {
        guard drag != nil else { return }
        report(ended: true)
        drag = nil
    }

    private func report(ended: Bool) {
        guard let drag, let window else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - drag.start.x, dy = now.y - drag.start.y
        var scale = drag.scale
        if drag.kind == .move {
            window.setFrameOrigin(NSPoint(x: drag.origin.x + dx, y: drag.origin.y + dy))
        } else {
            // Down on screen is a taller capsule.
            scale = ManualAttachmentCalculator.calculateScale(startSize: drag.size, startScalePercent: drag.scale, deltaX: dx, deltaY: -dy)
        }
        let s = CGFloat(scalePercent) / 100
        let center = WindowTracker.topLeftPoint(NSPoint(x: window.frame.minX + capsule.midX * s, y: window.frame.maxY - capsule.midY * s))
        onGesture?(Gesture(kind: drag.kind, ended: ended, cursor: WindowTracker.topLeftPoint(now), fixedTopLeft: drag.topLeft,
                           capsuleCenter: center, scalePercent: scale))
    }

    // MARK: keys (ProcessCmdKey: Enter saves, Escape cancels)

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: onSave?()
        case 53: onCancel?()
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

/// AttachmentTargetHighlightForm: a click-through ring (2 pt, TargetHighlight colour) around the host while the
/// capsule is over it.
final class TargetHighlightPanel: NSPanel {
    private final class Ring: NSView {
        var color = NSColor.systemPurple { didSet { needsDisplay = true } }
        override func draw(_ dirtyRect: NSRect) {
            color.setStroke()
            let path = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
            path.lineWidth = 2
            path.stroke()
        }
    }
    private let ring = Ring()

    /// WindowsTheme TargetHighlight: dark 142,126,255; light 111,91,218.
    static func color(light: Bool) -> NSColor {
        light ? NSColor(srgbRed: 111 / 255, green: 91 / 255, blue: 218 / 255, alpha: 1)
              : NSColor(srgbRed: 142 / 255, green: 126 / 255, blue: 255 / 255, alpha: 1)
    }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = .normal
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        contentView = ring
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Rings the host (top-left rect) just in front of its window.
    func show(_ host: CGRect, window: CGWindowID, light: Bool, ownZIndex: Int? = nil, hostZIndex: Int? = nil) {
        let nextColor = Self.color(light: light)
        if ring.color != nextColor { ring.color = nextColor }
        let frame = WindowTracker.appKitRect(host)
        if frame != self.frame {
            setFrame(frame, display: false)
            ring.needsDisplay = true
        }
        let behindHost = (ownZIndex != nil && hostZIndex != nil && ownZIndex! > hostZIndex!)
            || (ownZIndex == nil && hostZIndex != nil)
        if !isVisible || behindHost {
            order(.above, relativeTo: Int(window))
        }
    }

    func hide() { if isVisible { orderOut(nil) } }
}

/// Where a capsule goes: centred on a point (manual placement) or by its anchor, at a scale.
struct CapsulePlacement: Equatable {
    /// The capsule's centre in global top-left coordinates; nil = by the anchor.
    var center: CGPoint?
    var scalePercent: Int
}

/// The edit's steps between the menu, the capsule and the saved settings (OverlayContext.Editing.cs). One capsule (an
/// app's own) is edited at a time; the saved attachment and scale then serve every app's capsule, as on Windows.
final class ManualEditController {
    private let coordinator = ManualAttachmentCoordinator()
    private let highlight = TargetHighlightPanel()
    /// ManualPlacementEnabled, MainAttachment, OverlayScalePercent as saved.
    private(set) var saved = ManualPlacementStore.load()
    /// Reads the saved placement again (the settings file is known only once the app has started).
    func reloadSaved() { saved = ManualPlacementStore.load() }
    private(set) var key: CapsuleKey?
    private var app: HostApp?
    private weak var panel: CapsulePanel?
    private var host: TrackedWindow?
    /// During a drag: the pointer carries the capsule (a move over the host).
    private var followsPointer = false
    /// During a drag: the centre the last preview laid the capsule out at.
    private var previewCenter: CGPoint?
    /// Lays every capsule out again (AppDelegate.updateCapsules).
    var relayout: () -> Void = {}

    var isEditing: Bool { coordinator.isEditing }
    var canSave: Bool { coordinator.canSave }

    static func targets(_ host: TrackedWindow) -> AttachmentTargetBounds {
        let frame = WindowTracker.appKitRect(host.bounds)
        let display = WindowTracker.screen(for: frame)
        // The usable area plus the host's own part of the screen (a full-screen window covers the Dock's strip).
        let area = display.map { WorkingArea.forHost(visible: $0.visibleFrame, screen: $0.frame, host: frame) } ?? frame
        return AttachmentTargetBounds(mainHandle: host.number, mainBounds: host.bounds, workingArea: WindowTracker.appKitRect(area))
    }

    /// The placement for a capsule on `host`; nil while a drag carries it (leave it where the pointer put it).
    func placement(for key: CapsuleKey, host: TrackedWindow, own: [CGWindowID: Int]? = nil) -> CapsulePlacement? {
        guard isEditing, key == self.key, let draft = coordinator.draft else {
            let center = saved.enabled ? ManualAttachmentCoordinator.resolveCenter(saved, targets: Self.targets(host)) : nil
            return CapsulePlacement(center: center, scalePercent: saved.scalePercent)
        }
        self.host = host
        if followsPointer { return nil }
        if let previewCenter { return CapsulePlacement(center: previewCenter, scalePercent: draft.scalePercent) }
        // ApplyEditDraftLayout: the draft at its place, the host ringed while the draft can be saved.
        if coordinator.shouldShowStaticHighlight, let panel {
            let ownZ = own.flatMap { highlight.windowNumber > 0 ? $0[CGWindowID(highlight.windowNumber)] : nil }
            highlight.show(host.bounds, window: host.number, light: panel.editView.light, ownZIndex: ownZ, hostZIndex: host.zIndex)
        } else { highlight.hide() }
        return CapsulePlacement(center: ManualAttachmentCoordinator.resolveCenter(draft, targets: Self.targets(host)),
                                scalePercent: draft.scalePercent)
    }

    /// BeginManualEditing: from the plain capsule (the caller closed its list); the panel takes keys until the end.
    func begin(key: CapsuleKey, app: HostApp, panel: CapsulePanel, host: TrackedWindow) {
        guard !isEditing, (try? coordinator.beginEdit(original: saved, targets: Self.targets(host))) != nil else { return }
        (self.key, self.app, self.panel, self.host) = (key, app, panel, host)
        followsPointer = false
        previewCenter = nil
        panel.editView.onGesture = { [weak self] in self?.gesture($0) }
        panel.editView.onSave = { [weak self] in self?.save() }
        panel.editView.onCancel = { [weak self] in self?.cancel() }
        panel.setEditing(true)
        relayout()
    }

    /// HandleEditPreviewChanged / HandleEditGestureCompleted.
    private func gesture(_ g: CapsuleEditView.Gesture) {
        guard isEditing, let host, let panel else { return }
        let targets = Self.targets(host)
        if g.ended { try? coordinator.endGesturePreview() } else { try? coordinator.beginGesturePreview() }
        let transition: ManualAttachmentTransition?
        if g.kind == .move {
            let onHost = WindowTracker.frontWindow(at: g.cursor) == host.number
            transition = g.ended
                ? try? coordinator.completeMove(targets: targets, cursor: g.cursor, capsuleCenter: g.capsuleCenter, hostSurfaceHit: onHost)
                : try? coordinator.previewMove(targets: targets, cursor: g.cursor, capsuleCenter: g.capsuleCenter, hostSurfaceHit: onHost)
        } else {
            transition = try? coordinator.previewResize(targets: targets, fixedTopLeft: g.fixedTopLeft, scalePercent: g.scalePercent,
                                                        capsuleSize: { panel.capsuleSize(at: $0) })
        }
        guard let transition else { return }
        if let ring = transition.highlightBounds {
            highlight.show(ring, window: host.number, light: panel.editView.light, ownZIndex: nil, hostZIndex: host.zIndex)
        } else { highlight.hide() }
        if g.ended {
            followsPointer = false
            previewCenter = nil
        } else if ManualAttachmentCoordinator.shouldApplyLayout(move: g.kind == .move, transition) {
            followsPointer = false
            previewCenter = transition.resolvedCenter
        } else {
            followsPointer = true
        }
        relayout()
    }

    /// SaveManualEditing (Enter / 조절 완료): only while the capsule is over its window.
    func save() {
        guard isEditing else { return }
        guard canSave, var draft = coordinator.draft else {
            NSSound.beep()
            panel?.editView.message = CapsuleEditView.saveFailure
            return
        }
        draft.enabled = true
        ManualPlacementStore.save(draft)
        _ = try? coordinator.commit()
        saved = ManualPlacementStore.load()
        finish()
    }

    /// CancelManualEditing (Esc / 조절 취소, hiding a capsule, choosing an anchor): back to the saved placement.
    func cancel() {
        guard isEditing else { return }
        _ = try? coordinator.cancel()
        finish()
    }

    /// 기본 위치로 복원 (not while editing).
    func reset() {
        guard !isEditing else { return }
        ManualPlacementStore.reset()
        saved = ManualPlacementStore.load()
        relayout()
    }

    /// Choosing an anchor in 배치 cancels an edit and turns manual placement off.
    func useAnchors() {
        cancel()
        ManualPlacementStore.turnOff()
        saved = ManualPlacementStore.load()
    }

    /// FinishManualEditing: no ring, the panel stops taking keys, the host app has the keyboard again.
    private func finish() {
        highlight.hide()
        panel?.setEditing(false)
        if let app { NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).first?.activate() }
        (key, app, panel, host) = (nil, nil, nil, nil)
        followsPointer = false
        previewCenter = nil
        // Not inside the caller's own layout pass (a cancel can come from there).
        DispatchQueue.main.async { [weak self] in self?.relayout() }
    }
}

extension WindowTracker {
    /// AppKit's bottom-left screen point → global top-left coordinates.
    static func topLeftPoint(_ point: NSPoint) -> CGPoint {
        CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.height ?? 0) - point.y)
    }

    /// Global top-left point → AppKit's bottom-left screen coordinates.
    static func appKitPoint(_ point: CGPoint) -> NSPoint {
        NSPoint(x: point.x, y: (NSScreen.screens.first?.frame.height ?? 0) - point.y)
    }

    /// CodexWindowLocator.IsPointOnKnownHost: the frontmost normal window (another app's) under a global top-left
    /// point, our own capsule and ring left out.
    static func frontWindow(at point: CGPoint) -> CGWindowID? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        let own = ProcessInfo.processInfo.processIdentifier
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value != own,
                  (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo), bounds.contains(point) else { continue }
            if let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha < 0.1 { continue }
            return (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value
        }
        return nil
    }
}

/// Draft for edit mode: `--render-edit-draft <file prefix>` writes <prefix>dark.png and <prefix>light.png: a window with
/// the capsule in edit mode at 100 % and the ring around the window, and below it the plain capsule beside the edit
/// look at 60, 100 and 130 %. Made-up numbers (CapsuleSamples).
enum EditDraft {
    static func render(prefix: String) {
        let lines = TurnPresentation.create(CapsuleSamples.all[0].data)
        for (name, theme) in [("dark", CapsuleTheme.dark), ("light", CapsuleTheme.light)] {
            render(lines: lines, theme: theme, to: URL(fileURLWithPath: prefix + name + ".png"))
        }
    }

    /// A capsule view at a scale, as CapsulePanel shows it, with the edit layer on top when `editing`.
    static func capsule(_ lines: CapsuleLines, theme: CapsuleTheme, scale: Int, editing: Bool) -> TurnCapsuleView {
        let view = TurnCapsuleView()
        view.theme = theme
        view.icon = AppIcons.icon(lines.app)
        view.lines = lines
        let size = view.layout.size, s = CGFloat(scale) / 100
        view.frame = NSRect(x: 0, y: 0, width: ceil(size.width * s), height: ceil(size.height * s))
        view.setBoundsSize(NSSize(width: view.frame.width / s, height: view.frame.height / s))
        if editing {
            let edit = CapsuleEditView(frame: NSRect(origin: .zero, size: view.bounds.size))
            edit.theme = theme
            edit.capsule = view.layout.capsule
            edit.module = view.layout.module
            edit.fullTopRow = view.layout.fullTopRow
            edit.capsuleWithRow = view.layout.capsuleWithRow
            view.addSubview(edit)
        }
        return view
    }

    static func render(lines: CapsuleLines, theme: CapsuleTheme, to file: URL) {
        let light = theme.background == CapsuleTheme.light.background
        let win = NSSize(width: 1000, height: 560)
        let canvas = NSView(frame: NSRect(x: 0, y: 0, width: win.width + 80, height: win.height + 300))
        canvas.wantsLayer = true
        canvas.layer?.backgroundColor = NSColor(calibratedWhite: 0.5, alpha: 1).cgColor
        func label(_ text: String, at point: NSPoint) {
            let field = NSTextField(labelWithString: text)
            field.font = .systemFont(ofSize: 18, weight: .semibold)
            field.textColor = .white
            field.sizeToFit()
            field.frame.origin = point
            canvas.addSubview(field)
        }
        // The window, ringed, with the capsule being moved over it (344 left of the right edge, as the default spot).
        let windowFrame = NSRect(x: 40, y: 260, width: win.width, height: win.height)
        let window = NSView(frame: windowFrame)
        window.wantsLayer = true
        window.layer?.cornerRadius = 10
        window.layer?.backgroundColor = NSColor(calibratedWhite: light ? 0.98 : 0.11, alpha: 1).cgColor
        let bar = NSView(frame: NSRect(x: 0, y: win.height - 40, width: win.width, height: 40))
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor(calibratedWhite: light ? 0.9 : 0.17, alpha: 1).cgColor
        window.addSubview(bar)
        canvas.addSubview(window)
        let edit = capsule(lines, theme: theme, scale: 100, editing: true)
        let c = edit.layout.capsule
        let center = NSPoint(x: windowFrame.maxX - 344, y: windowFrame.maxY - 200)
        edit.setFrameOrigin(NSPoint(x: center.x - c.midX, y: center.y - (edit.frame.height - c.midY)))
        canvas.addSubview(edit)
        let ring = NSView(frame: windowFrame)
        ring.wantsLayer = true
        ring.layer?.borderWidth = 2
        ring.layer?.borderColor = TargetHighlightPanel.color(light: light).cgColor
        canvas.addSubview(ring)
        label("위치·크기 조절 중 (\(light ? "라이트" : "다크")) · 끌면 이동, 오른쪽 아래 모서리를 끌면 크기 60–130 % · Enter 저장 · Esc 취소",
              at: NSPoint(x: 40, y: windowFrame.maxY + 8))
        // Below: the plain capsule, then the edit look at 60, 100, 130 %.
        var x: CGFloat = 40
        for (title, scale, editing) in [("지금 캡슐", 100, false), ("60 %", 60, true), ("100 %", 100, true), ("130 %", 130, true)] {
            let view = capsule(lines, theme: theme, scale: scale, editing: editing)
            view.setFrameOrigin(NSPoint(x: x, y: 40))
            canvas.addSubview(view)
            label(title, at: NSPoint(x: x, y: 40 + view.frame.height + 8))
            x += view.frame.width + 24
        }
        canvas.frame.size.width = max(canvas.frame.width, x + 16)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvas.bounds.width) * 2,
                                         pixelsHigh: Int(canvas.bounds.height) * 2, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = canvas.bounds.size
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: file)
    }
}
