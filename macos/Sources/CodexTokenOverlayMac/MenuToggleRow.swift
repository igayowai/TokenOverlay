import AppKit

/// A check item that does not close its menu when clicked (Windows: the pills submenu stays open so several services
/// can be switched in a row). A plain NSMenuItem always closes the menu, so this row is a view: it draws the check,
/// the title and the hover highlight itself and flips on mouse-up.
final class MenuToggleRow: NSView {
    private let title: String
    private(set) var isOn: Bool
    private let changed: (Bool) -> Void
    /// The pointer is over the row (set by tracking; drafts set it directly).
    var hovering = false { didSet { needsDisplay = true } }

    static let height: CGFloat = 22
    private static let checkColumn: CGFloat = 26
    private static let inset: CGFloat = 5

    /// A menu item holding the row; `changed` gets the new state after each click.
    static func item(_ title: String, on: Bool, toolTip: String? = nil, changed: @escaping (Bool) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let row = MenuToggleRow(title: title, on: on, changed: changed)
        row.toolTip = toolTip
        item.view = row
        return item
    }

    private init(title: String, on: Bool, changed: @escaping (Bool) -> Void) {
        self.title = title
        self.isOn = on
        self.changed = changed
        let width = Self.checkColumn + (title as NSString).size(withAttributes: [.font: Self.font]).width + 24
        super.init(frame: NSRect(x: 0, y: 0, width: ceil(width), height: Self.height))
        autoresizingMask = [.width]
    }

    required init?(coder: NSCoder) { nil }

    private static var font: NSFont { .menuFont(ofSize: 0) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        isOn.toggle()
        needsDisplay = true
        changed(isOn)
    }

    override func draw(_ dirtyRect: NSRect) {
        let textColor: NSColor
        if hovering {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: Self.inset, dy: 0), xRadius: 4, yRadius: 4).fill()
            textColor = .selectedMenuItemTextColor
        } else {
            textColor = .labelColor
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: textColor]
        let size = (title as NSString).size(withAttributes: attributes)
        let y = (bounds.height - size.height) / 2
        if isOn {
            let check = NSAttributedString(string: "✓", attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: textColor])
            check.draw(at: NSPoint(x: Self.inset + 4, y: y))
        }
        (title as NSString).draw(at: NSPoint(x: Self.checkColumn, y: y), withAttributes: attributes)
    }
}
