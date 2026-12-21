import AppKit
import ApplicationServices
import CodexTokenCore

/// Reads the Claude window's split-view panes through the Accessibility API (Windows ClaudeDesktopSource.ReadPanes).
/// Measured on this Mac 2026-12-05: the Claude app's tree carries the page's DOM classes (AXDOMClassList); the pane is
/// an AXGroup with the token `dframe-pane`, its header holds an AXButton labelled "<title>, 세션 이름 바꾸기", and the
/// session rail's classes name `--session-rail-w`. Read only: no attribute is set, nothing is pressed.
/// Used from the feed's queue only.
final class ClaudePaneReader {
    struct Reading: Equatable {
        var panes: [ClaudePaneNode] = []
        var plugins: [CGRect] = []
        var rails: [CGRect] = []
        var nodes = 0
    }

    private struct Cached {
        let pid: pid_t
        let windowNumber: CGWindowID
        let bounds: CGRect
        let at: Date
        let reading: Reading
    }

    /// The tree walk costs about 0.15 s for a one-pane window (measured), so it runs at most this often per window
    /// identity/frame; switching windows or moving/resizing reads again at once.
    static let interval: TimeInterval = 1
    private var last: Cached?

    func read(pid: pid_t, windowNumber: CGWindowID = 0, bounds: CGRect, now: Date = Date()) -> Reading {
        if let last, last.pid == pid, last.windowNumber == windowNumber, last.bounds == bounds,
           now.timeIntervalSince(last.at) < Self.interval {
            return last.reading
        }
        let reading = Self.walk(pid: pid, bounds: bounds)
        last = Cached(pid: pid, windowNumber: windowNumber, bounds: bounds, at: now, reading: reading)
        return reading
    }

    private static let attributes = [kAXRoleAttribute, "AXDOMClassList", kAXTitleAttribute, kAXDescriptionAttribute,
                                     kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute] as [CFString]
    /// Roles whose subtrees hold no pane, plugin pane or rail.
    private static let leaves: Set<String> = ["AXButton", "AXStaticText", "AXLink", "AXListMarker", "AXTextArea",
                                              "AXTextField", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXImage", "AXMenuButton"]

    static func walk(pid: pid_t, bounds: CGRect, maxNodes: Int = 6000) -> Reading {
        var reading = Reading()
        guard WindowTitles.trusted else { return reading }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let window = WindowTitles.window(app, bounds: bounds) else { return reading }
        // (element, depth, index of the pane it is in)
        var stack: [(AXUIElement, Int, Int?)] = [(window, 0, nil)]
        while let (element, depth, inPane) = stack.popLast(), reading.nodes < maxNodes {
            reading.nodes += 1
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, [], &values) == .success,
                  let list = values as? [Any], list.count == attributes.count else { continue }
            let role = list[0] as? String ?? ""
            let classes = list[1] as? [String] ?? []
            let names = [list[2] as? String, list[3] as? String].compactMap { $0 }.filter { !$0.isEmpty }
            let frame = rect(position: list[4], size: list[5])
            let children = list[6] as? [AXUIElement] ?? []
            var pane = inPane
            // Both the title and the description: the rename button's "<title>, 세션 이름 바꾸기" is in one of them
            // (seen 2026-12-05: keeping only the last name lost it, so the left pane's chat went unread).
            if role == "AXButton", let at = inPane { reading.panes[at].labels.append(contentsOf: names) }
            if role == "AXGroup", let frame, frame.width > 0, frame.height > 0 {
                if ClaudePanes.isPaneClass(classes) {
                    reading.panes.append(ClaudePaneNode(bounds: frame, children: children.compactMap(Self.frame)))
                    pane = reading.panes.count - 1
                }
                if names.contains(where: ClaudePanes.isPluginPanel) { reading.plugins.append(frame) }
                let className = classes.joined(separator: " ")
                if ClaudePanes.isSessionRail(name: nil, className: className)
                    || names.contains(where: { ClaudePanes.isSessionRail(name: $0, className: nil) }) { reading.rails.append(frame) }
            }
            // The sidebar (session list) holds none of them.
            guard depth < 60, !leaves.contains(role), !classes.contains("dframe-sidebar") else { continue }
            stack.append(contentsOf: children.reversed().map { ($0, depth + 1, pane) })
        }
        return reading
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, [kAXPositionAttribute, kAXSizeAttribute] as CFArray, [], &values) == .success,
              let list = values as? [Any], list.count == 2 else { return nil }
        return rect(position: list[0], size: list[1])
    }

    private static func rect(position: Any, size: Any) -> CGRect? {
        let p = position as CFTypeRef, s = size as CFTypeRef
        guard CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(s as! AXValue, .cgSize, &extent)
        return CGRect(origin: point, size: extent)
    }
}
