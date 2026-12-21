import ApplicationServices
import CodexTokenCore
import Foundation

/// OpenCode Rune 2.6.6. Used only on CapsuleFeed's serial queue. Cache the containers,
/// never the route, tab children, selection, transcript ID or a failed/empty tree.
final class OpenCodeWindowSession {
    private struct Containers {
        let panel: AXUIElement
        let tabs: AXUIElement?
    }

    private struct Cache {
        let pid: pid_t
        let number: CGWindowID
        let bounds: CGRect
        let window: AXUIElement
        let containers: Containers
        let expires: TimeInterval
    }

    private var cache: Cache?

    func read(_ target: FeedTarget, trusted: Bool, reader: OpenCodeSessionReader) -> AppRead {
        guard trusted else {
            cache = nil
            return reader.read(windowTitle: nil)
        }
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let match = WindowTitles.windowWithCacheability(app, bounds: target.bounds, strict: true) else {
            cache = nil
            return reader.read(screen: .waiting)
        }
        let window = match.element
        AXUIElementSetMessagingTimeout(window, 0.15)
        let title = WindowTitles.string(window, kAXTitleAttribute)
        if let title, OpenCodeSessionReader.sessionTitle(title) != nil {
            cache = nil
            return reader.read(windowTitle: title)
        }

        let now = ProcessInfo.processInfo.systemUptime
        if match.cacheable, let cache, cache.pid == target.pid, cache.number == target.windowNumber,
           cache.bounds == target.bounds, CFEqual(cache.window, window), now < cache.expires,
           let screen = Self.screen(cache.containers), screen != .waiting {
            return reader.read(screen: screen)
        }
        cache = nil
        guard let containers = Self.locate(window), let screen = Self.screen(containers) else {
            // Rune may expose just the window chrome on the first AX request. Retry next poll.
            return reader.read(screen: .waiting)
        }
        if match.cacheable, target.windowNumber != 0, containers.tabs != nil, case .session = screen {
            cache = Cache(pid: target.pid, number: target.windowNumber, bounds: target.bounds,
                          window: window, containers: containers, expires: now + 5)
        }
        return reader.read(screen: screen)
    }

    private struct Node {
        let element: AXUIElement
        let role: String
        let key: String
        let children: [AXUIElement]
        let selected: Bool?

        init?(_ element: AXUIElement, tab: Bool = false) {
            let attributes = [kAXRoleAttribute, kAXIdentifierAttribute, tab ? kAXValueAttribute : kAXChildrenAttribute]
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, [], &values) == .success,
                  let fields = values as? [Any], fields.count == 3, let role = fields[0] as? String else { return nil }
            self.element = element
            self.role = role
            key = fields[1] as? String ?? ""
            children = tab ? [] : fields[2] as? [AXUIElement] ?? []
            selected = tab ? (fields[2] as? NSNumber)?.boolValue : nil
        }
    }

    /// Follow only shell chrome. Never enter a transcript, composer, preview or history list.
    private static let shell: Set<String> = [
        "zoom", "zoomed", "window-column", "window-body", "window-main", "window", "main-content",
        "panel-frame", "panel", "titlebar-band", "titlebar", "titlebar-tabs", "tab-strip",
        "tab-strip-scroll-overflow", "tab-strip-scroll", "sidebar", "sidebar-inner", "sidebar-contents",
        "sidebar-list", "sidebar-sections-list", "sidebar-sections-frame"
    ]

    private static func locate(_ window: AXUIElement) -> Containers? {
        var stack = [(window, 0)]
        var panel: AXUIElement?
        var tabs: AXUIElement?
        var visited = 0
        while let (element, depth) = stack.popLast() {
            visited += 1
            guard visited <= 80, depth <= 20, let node = Node(element) else { return nil }
            if node.key == "panel-body" || node.key == "settings-window-titlebar" {
                guard panel == nil else { return nil }
                panel = element
            } else if node.role == "AXTabGroup", ["tab-strip-list", "sidebar-sections"].contains(node.key) {
                guard tabs == nil else { return nil }
                tabs = element
            } else if depth < 2 || shell.contains(node.key) {
                stack.append(contentsOf: node.children.reversed().map { ($0, depth + 1) })
            }
        }
        return panel.map { Containers(panel: $0, tabs: tabs) }
    }

    private static func screen(_ containers: Containers) -> OpenCodeScreen? {
        guard let panel = Node(containers.panel) else { return nil }
        if panel.key == "settings-window-titlebar" { return .nonSession }
        guard panel.key == "panel-body", panel.children.count == 1,
              let page = panel.children.first.flatMap({ Node($0) }) else { return nil }
        guard page.key == "session" || page.key == "conversation" else {
            return OpenCodeScreen.resolve(page: page.key, selectedTabs: [], body: nil, header: nil)
        }

        var selected: [String] = []
        if let group = containers.tabs {
            guard let tabs = Node(group), tabs.role == "AXTabGroup",
                  ["tab-strip-list", "sidebar-sections"].contains(tabs.key),
                  !tabs.children.isEmpty, tabs.children.count <= 200 else { return nil }
            for element in tabs.children {
                guard let tab = Node(element, tab: true) else { return nil }
                guard tab.role == "AXRadioButton" else { continue }
                guard let active = tab.selected else { return nil }
                if active { selected.append(tab.key) }
            }
            guard selected.count == 1 else { return .waiting }
        }

        // During a switch Rune can keep the previous transcript mounted under the new tab.
        // Read the current page and its wrapper keys again even if the AX containers survived.
        var pageKey = page.key
        var pending = page.children
        var body: String?
        var header: String?
        var visited = 0
        while let element = pending.popLast() {
            visited += 1
            guard visited <= 24, let node = Node(element) else { return nil }
            switch node.key {
            case "narrow-view-panel":
                pending.append(contentsOf: node.children)
            case "conversation":
                pageKey = node.key
                pending.append(contentsOf: node.children)
            case "timeline-stack", "timeline-width-frame", "session-header-overlay", "session-header-retained":
                pending.append(contentsOf: node.children)
            case let key where key.hasPrefix(pageKey + "-body-"):
                guard body == nil else { return nil }
                body = key
            case let key where key.hasPrefix("session-header-ses_"):
                guard header == nil else { return nil }
                header = key
            default: break
            }
        }
        return OpenCodeScreen.resolve(page: pageKey, selectedTabs: selected, body: body, header: header)
    }
}
