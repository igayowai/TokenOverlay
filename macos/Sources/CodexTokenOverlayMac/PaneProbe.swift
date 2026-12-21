import AppKit
import ApplicationServices
import CodexTokenCore

/// Debug: `TokenOverlay --print-claude-panes` walks the Claude window's Accessibility tree once (read only: no
/// attribute is set, nothing is pressed) and prints its shape for the split-view port: web areas, `dframe-pane`
/// groups, rename-session header buttons, plugin panes and the session details rail. Frames, depths, counts and
/// DOM class tokens only; never a chat title, a button's label or page text.
enum PaneProbe {
    static func run() {
        print("accessibility trusted: \(WindowTitles.trusted)")
        let (targets, _, _) = CapsuleFeed.targets()
        guard let t = targets.first(where: { $0.app == .claude }) else { print("no claude window"); return }
        print("claude window \(rect(t.bounds))")
        guard WindowTitles.trusted else { return }
        let app = AXUIElementCreateApplication(t.pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { print("no AX windows"); return }
        print("AX windows \(windows.count)")
        guard let window = windows.first(where: { frame($0).map { near($0, t.bounds) } == true }) ?? windows.first else { return }
        var nodes = 0, webAreas: [(Int, CGRect)] = [], panes: [(Int, CGRect, AXUIElement)] = []
        var plugins: [(String, Int, CGRect)] = [], rails: [(String, Int, CGRect)] = []
        var tokens: [String: Int] = [:], roles: [String: Int] = [:]
        var renameButtons: [CGRect] = []
        var stack: [(AXUIElement, Int)] = [(window, 0)]
        var maxDepth = 0
        let started = Date()
        while let (element, depth) = stack.popLast(), nodes < 40000 {
            nodes += 1
            maxDepth = max(maxDepth, depth)
            let role = string(element, kAXRoleAttribute) ?? "?"
            roles[role, default: 0] += 1
            let classes = classList(element)
            for c in classes where c.contains("pane") || c.contains("rail") || c.contains("dframe") || c.contains("split") {
                tokens[c, default: 0] += 1
            }
            let f = frame(element) ?? .zero
            if role == "AXWebArea" { webAreas.append((depth, f)) }
            if role == "AXGroup", classes.contains("dframe-pane") { panes.append((depth, f, element)) }
            let names = [string(element, kAXTitleAttribute), string(element, kAXDescriptionAttribute)].compactMap { $0 }
            if names.contains(where: { $0 == "플러그인" || $0 == "Plugins" }) { plugins.append((role, depth, f)) }
            if names.contains(where: { $0 == "세션 세부정보" || $0 == "Session details" }) { rails.append((role + " by name", depth, f)) }
            else if classes.contains(where: { $0.contains("--session-rail-w") }) { rails.append((role + " by class", depth, f)) }
            if role == "AXButton", names.contains(where: { $0.hasSuffix(", 세션 이름 바꾸기") || $0.hasSuffix(", Rename session") }) {
                renameButtons.append(f)
            }
            guard depth < 60 else { continue }
            if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
               let list = value as? [AXUIElement] {
                stack.append(contentsOf: list.reversed().map { ($0, depth + 1) })
            }
        }
        print("nodes walked \(nodes) · max depth \(maxDepth) · \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        print("roles " + roles.sorted { $0.value > $1.value }.prefix(14).map { "\($0.key)=\($0.value)" }.joined(separator: " "))
        print("web areas \(webAreas.count): " + webAreas.map { "d\($0.0) \(rect($0.1))" }.joined(separator: " | "))
        print("class tokens (pane/rail/dframe/split): " + tokens.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
        print("dframe-pane groups \(panes.count)")
        for (i, p) in panes.enumerated() {
            var children = 0, tall: [CGRect] = []
            if AXUIElementCopyAttributeValue(p.2, kAXChildrenAttribute as CFString, &value) == .success,
               let list = value as? [AXUIElement] {
                children = list.count
                tall = list.compactMap(frame).filter { $0.height >= p.1.height * 0.6 && $0.width >= p.1.width / 8 }
            }
            let inside = renameButtons.filter { p.1.insetBy(dx: -1, dy: -1).contains($0) }.count
            print("  pane \(i): d\(p.0) \(rect(p.1)) · children \(children) · tall columns \(tall.map(rect)) · rename buttons \(inside)")
        }
        print("rename-session buttons \(renameButtons.count): " + renameButtons.map(rect).joined(separator: " | "))
        print("plugin groups \(plugins.count): " + plugins.map { "\($0.0) d\($0.1) \(rect($0.2))" }.joined(separator: " | "))
        print("session rails \(rails.count): " + rails.map { "\($0.0) d\($0.1) \(rect($0.2))" }.joined(separator: " | "))
        livePath(t)
    }

    /// The path the running app takes (ClaudePaneReader → ClaudePanes), with its cost. Titles are only matched, never printed.
    private static func livePath(_ t: FeedTarget) {
        let started = Date()
        let reading = ClaudePaneReader.walk(pid: t.pid, bounds: t.bounds)
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        print("reader: nodes \(reading.nodes) · \(ms) ms · panes \(reading.panes.map { "\(rect($0.bounds)) labels \($0.labels.count)" })"
              + " · plugins \(reading.plugins.map(rect)) · rails \(reading.rails.map(rect))")
        let facts = ClaudePanes.facts(panes: reading.panes, plugins: reading.plugins, rails: reading.rails)
        let entries = ClaudeSessionIndex().entries()
        let titles = facts.map { fact in fact.labels.lazy.compactMap { ClaudeSessions.matchLabelTitle(entries, label: $0) }.first }
        let names = WindowTitles.documentNames(pid: t.pid, windowNumber: t.windowNumber, bounds: t.bounds)
        let focused = ClaudeSessions.visibleTitle(documentNames: names, windowName: WindowTitles.title(pid: t.pid, bounds: t.bounds)).title
        let panes = ClaudePanes.panes(facts, titles: titles, window: t.bounds, focusedTitle: focused)
        print("facts \(facts.count) (none = one pane left whole) · document title known \(focused != nil)")
        for (i, p) in panes.enumerated() {
            print("  pane \(i): insets L\(Int(p.leftInset)) R\(Int(p.rightInset)) T\(Int(p.topInset)) · title found \(p.title != nil)"
                  + " · focused \(p.focused) · railCorner \(p.railCorner) · host \(rect(p.host(t.bounds)))"
                  + " · top right \(ClaudePanes.movesToTopRight(chosenBottomRight: true, pane: p))")
        }
        print("display capsules for panes \(ClaudePanes.displayPanes(panes) { titles[$0] != nil })")
        // Why a pane's title is not found: its rename label's title part against the index (lengths and booleans only).
        let suffix = ", 세션 이름 바꾸기"
        print("index entries \(entries.count)")
        for (i, fact) in facts.enumerated() {
            let renames = fact.labels.filter { $0.hasSuffix(suffix) }
            for label in renames {
                let head = String(label.dropLast(suffix.count))
                let exact = entries.filter { $0.title == head }.count
                let trimmed = entries.filter { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) == head.trimmingCharacters(in: .whitespacesAndNewlines) }.count
                let prefixOf = entries.filter { !$0.title.isEmpty && head.hasPrefix($0.title) }.count
                let longer = entries.filter { $0.title.hasPrefix(head) && $0.title != head }.count
                print("  pane \(i) rename label: title part \(head.count) chars · exact \(exact) · trimmed \(trimmed) · index title is prefix \(prefixOf) · index title longer \(longer)")
            }
            if renames.isEmpty { print("  pane \(i): no label ends with the rename suffix") }
        }
    }

    private static func classList(_ element: AXUIElement) -> [String] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXDOMClassList" as CFString, &value) == .success else { return [] }
        return value as? [String] ?? []
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return (value as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &s) == .success, let p, let s,
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    private static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 3 && abs(a.minY - b.minY) < 3 && abs(a.width - b.width) < 3 && abs(a.height - b.height) < 3
    }

    private static func rect(_ r: CGRect) -> String { "(\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height)))" }
}
