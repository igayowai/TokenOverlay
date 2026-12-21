import AppKit
import CodexTokenCore

/// "Claude 캐시 세션" (Windows CachePingForm): the large uncompacted Claude sessions whose cache is still alive, soonest
/// lapse first, each with 압축, the 유지 switch and 핑. Opened from the menu and from the cache lapse notice; while open
/// it asks for a fresh scan every 3 s and shows its rows again (rebuilt only when something shown changed, so a button
/// is not swapped out under the pointer).
final class CacheSessionsWindow: NSWindowController, NSWindowDelegate {
    /// The rows as of the last scan (CacheBridgeLink: ClaudeCachePings.rows of the watch's sessions).
    var rows: () -> [ClaudeCacheSessionRow] = { [] }
    /// A fresh scan off the main thread, then the closure on the main thread; nil for a picture.
    var scan: ((@escaping () -> Void) -> Void)?
    /// A button: the session, which button, and for 유지 whether it is switched on. A file error is thrown.
    var press: (String, SessionButton, Bool) throws -> Void = { _, _, _ in }
    var onClose: (() -> Void)?

    private let list = SessionRowsView()
    private let scroll = NSScrollView()
    private var timer: Timer?
    private var scanning = false
    private var shown: [ClaudeCacheSessionRow]?

    static let title = "Claude 캐시 세션"

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 400),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.title = Self.title
        window.contentMinSize = NSSize(width: 520, height: 220)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self

        let hint = NSTextField(wrappingLabelWithString: ClaudeCachePings.hintText)
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: NSFont.systemFontSize)
        let close = NSButton(title: "닫기", target: self, action: #selector(closeClicked))
        close.bezelStyle = .rounded
        close.keyEquivalent = "\u{1b}"
        list.target = self
        scroll.documentView = list
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        // Fills itself with the window's background, so a picture of it looks like the window.
        let content = FilledView()
        for view in [hint, scroll, close] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            hint.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            hint.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            hint.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            close.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            close.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            close.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
        ])
        window.contentView = content
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Shows the window in front (an open one is brought forward), then follows the scans.
    func reveal() {
        guard let window else { return }
        if !window.isVisible { window.center() }
        fill()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if timer == nil {
            refresh()
            timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.refresh() }
        }
    }

    private func refresh() {
        guard let scan else { fill(); return }
        guard !scanning else { return }
        scanning = true
        scan { [weak self] in
            self?.scanning = false
            self?.fill()
        }
    }

    /// The rows again, rebuilt only when something shown changed.
    func fill(force: Bool = false) {
        let now = rows()
        guard force || now != shown else { return }
        shown = now
        list.rows = now
        layoutRows(autoExpand: true)
    }

    private func layoutRows(autoExpand: Bool = true) {
        guard let window else { return }
        // The window's width: the scroll view may not be laid out yet.
        let width = window.contentLayoutRect.width
        list.frame = NSRect(x: 0, y: 0, width: max(width, list.needed.width), height: max(list.needed.height, scroll.contentSize.height))
        list.needsLayout = true
        guard autoExpand else { return }
        // Wider rows than the window widen it (within the screen), so the buttons never sit on the state text.
        let fit = list.needed.width + (NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay))
        let visible = WindowTracker.screen(for: window.frame)?.visibleFrame
        let screenWidth = visible?.width ?? 1440
        if fit > width {
            var frame = window.frame
            let newWidth = min(frame.width + fit - width, screenWidth * 9 / 10)
            if newWidth > frame.width {
                frame.size.width = newWidth
                if let visible, frame.maxX > visible.maxX {
                    frame.origin.x = max(visible.minX, visible.maxX - newWidth)
                }
                window.setFrame(frame, display: true)
            }
        }
    }

    func windowDidResize(_ notification: Notification) { layoutRows(autoExpand: false) }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        shown = nil
        onClose?()
    }

    @objc private func closeClicked() { window?.performClose(nil) }

    fileprivate func pressed(_ id: String, _ button: SessionButton, keepOn: Bool) {
        do { try press(id, button, keepOn) } catch {
            let what = switch button {
            case .keep: "유지 설정 파일을 쓰지 못했음: "
            case .compact: "압축 요청 파일을 쓰지 못했음: "
            case .ping: "핑 요청 파일을 쓰지 못했음: "
            }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = Self.title
            alert.informativeText = what + error.localizedDescription
            if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
        }
        fill(force: true)
    }

    // MARK: picture

    /// The window's contents drawn to a PNG (2× pixels) in the given appearance, with these rows (draft only).
    static func renderDraft(rows: [ClaudeCacheSessionRow], appearance: NSAppearance.Name, to file: URL) {
        let controller = CacheSessionsWindow()
        controller.rows = { rows }
        guard let window = controller.window, let content = window.contentView else { return }
        window.appearance = NSAppearance(named: appearance)
        controller.fill(force: true)
        content.layoutSubtreeIfNeeded()
        controller.layoutRows()
        content.layoutSubtreeIfNeeded()
        let size = content.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = size
        content.cacheDisplay(in: content.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: file)
    }
}

private final class FilledView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }
}

/// The rows of the window, laid out as Windows' TableLayoutPanel: name, time left and size (red when soon), the state
/// (grey), an empty column taking what is left, then 압축 (한 번 더 while armed), the 유지 switch (유지 중 while on) and 핑.
private final class SessionRowsView: NSView {
    weak var target: CacheSessionsWindow?
    var rows: [ClaudeCacheSessionRow] = [] { didSet { rebuild() } }
    private var cells: [[NSView]] = []
    private var empty: NSTextField?
    private let margin: CGFloat = 8, gap: CGFloat = 14, buttonGap: CGFloat = 6, rowPad: CGFloat = 4

    override var isFlipped: Bool { true }

    private func rebuild() {
        subviews.forEach { $0.removeFromSuperview() }
        cells = []
        empty = nil
        if rows.isEmpty {
            let label = NSTextField(labelWithString: ClaudeCachePings.emptyText)
            label.textColor = .secondaryLabelColor
            addSubview(label)
            empty = label
        }
        for row in rows {
            func text(_ s: String, _ color: NSColor) -> NSTextField {
                let field = NSTextField(labelWithString: s)
                field.textColor = color
                field.lineBreakMode = .byTruncatingTail
                return field
            }
            let compact = button(row.arming ? "한 번 더" : SessionButton.compact.title, row.id, .compact, enabled: row.canCompact)
            let keep = button(row.keeping ? "유지 중" : SessionButton.keep.title, row.id, .keep, enabled: row.canKeep)
            keep.setButtonType(.pushOnPushOff)
            keep.state = row.keeping ? .on : .off
            let ping = button(SessionButton.ping.title, row.id, .ping, enabled: row.canPing)
            let line = [text(row.name, .labelColor), text(row.left, row.soon ? .systemRed : .labelColor),
                        text(row.state, .secondaryLabelColor), compact, keep, ping]
            line.forEach(addSubview)
            cells.append(line)
        }
        needsLayout = true
    }

    private func button(_ title: String, _ id: String, _ kind: SessionButton, enabled: Bool) -> NSButton {
        let b = NSButton(title: title, target: self, action: #selector(clicked(_:)))
        b.bezelStyle = .rounded
        b.isEnabled = enabled
        b.identifier = NSUserInterfaceItemIdentifier(id)
        b.tag = SessionButton.allCases.firstIndex(of: kind) ?? 0
        return b
    }

    @objc private func clicked(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        let kind = SessionButton.allCases[sender.tag]
        // The switch's state already flipped: on means "switch 유지 on".
        target?.pressed(id, kind, keepOn: kind == .keep && !(rows.first { $0.id == id }?.keeping ?? false))
    }

    private var widths: [CGFloat] {
        (0..<6).map { column in cells.map { $0[column].fittingSize.width }.max() ?? 0 }
    }
    private var rowHeight: CGFloat { (cells.first.map { $0.map(\.fittingSize.height).max() ?? 22 } ?? 22) + 2 * rowPad }

    /// The width the rows need with no empty column, and their height.
    var needed: NSSize {
        if let empty { return NSSize(width: empty.fittingSize.width + 2 * margin, height: empty.fittingSize.height + 2 * margin) }
        let w = widths
        return NSSize(width: 2 * margin + w[0] + w[1] + w[2] + 3 * gap + w[3] + w[4] + w[5] + 2 * buttonGap,
                      height: CGFloat(cells.count) * rowHeight + 2 * margin)
    }

    override func layout() {
        super.layout()
        if let empty {
            let size = empty.fittingSize
            empty.frame = NSRect(x: margin, y: margin, width: min(size.width, bounds.width - 2 * margin), height: size.height)
            return
        }
        let w = widths, h = rowHeight
        for (index, line) in cells.enumerated() {
            let top = margin + CGFloat(index) * h
            func place(_ view: NSView, _ x: CGFloat, _ width: CGFloat) {
                let height = view.fittingSize.height
                view.frame = NSRect(x: x, y: top + ((h - height) / 2).rounded(), width: width, height: height)
            }
            var x = margin
            for column in 0..<3 { place(line[column], x, w[column]); x += w[column] + gap }
            var right = bounds.width - margin
            for column in [5, 4, 3] {
                place(line[column], right - w[column], w[column])
                right -= w[column] + buttonGap
            }
        }
    }
}
