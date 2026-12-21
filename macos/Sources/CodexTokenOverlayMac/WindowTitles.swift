import AppKit
import ApplicationServices
import Darwin

/// Window titles of other apps, read through the Accessibility API (the window server hides titles without Screen
/// Recording). Needs System Settings → Privacy & Security → Accessibility → TokenOverlay (user decision 2026-12-05).
/// The titles say which chat each window shows (Codex thread, Claude session, OpenCode/DSH/Antigravity chat).
enum WindowTitles {
    static var trusted: Bool { AXIsProcessTrusted() }

    /// Shows macOS's own "allow Accessibility" prompt once (it opens the settings pane from its button).
    static func askOnce() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// The title of the app window whose frame matches `bounds` (top-left global coordinates, as CGWindowList gives
    /// them); else the app's focused window title when unambiguous. nil without permission or when the app gives none.
    static func title(pid: pid_t, windowNumber: CGWindowID = 0, bounds: CGRect) -> String? {
        guard trusted else { return nil }
        let now = Date()
        if windowNumber != 0,
           let known = cacheLock.withLock({
               pruneDeadPIDsLocked()
               return windowCache[pid]
           }),
           known.windowNumber == windowNumber,
           known.bounds == bounds,
           now.timeIntervalSince(known.at) < windowCacheTTL {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(known.window, kAXTitleAttribute as CFString, &value) == .success {
                let text = value as? String
                return text?.isEmpty == false ? text : nil
            }
            cacheLock.withLock {
                _ = windowCache.removeValue(forKey: pid)
            }
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let resolved = windowWithCacheability(app, bounds: bounds) else {
            if windowNumber != 0 {
                cacheLock.withLock {
                    _ = windowCache.removeValue(forKey: pid)
                }
            }
            return nil
        }
        AXUIElementSetMessagingTimeout(resolved.element, 0.25)
        if windowNumber != 0 {
            cacheLock.withLock {
                pruneDeadPIDsLocked()
                if resolved.cacheable {
                    windowCache[pid] = (windowNumber, bounds, resolved.element, Date())
                } else {
                    _ = windowCache.removeValue(forKey: pid)
                }
            }
        }
        return string(resolved.element, kAXTitleAttribute)
    }

    /// Titles of the web documents (AXWebArea) in the app window at `bounds`: the Claude app names its document
    /// "<session> - Claude Code" while its window is just "Claude" (measured 2026-12-05); Windows reads the same
    /// document names through UI Automation (Codex RootWebArea, ClaudeDesktopSource). Empty without permission.
    /// The search stops at each web area (the page's own tree is never walked) and remembers the areas it found.
    static func documentNames(pid: pid_t, windowNumber: CGWindowID = 0, bounds: CGRect) -> [String] {
        guard trusted else { return [] }
        let now = Date()
        if let known = cacheLock.withLock({
            pruneDeadPIDsLocked()
            return webAreas[pid]
        }),
           known.windowNumber == windowNumber,
           known.bounds == bounds,
           now.timeIntervalSince(known.at) < webAreaCacheTTL,
           !known.areas.isEmpty {
            let names = known.areas.compactMap { string($0, kAXTitleAttribute) ?? string($0, kAXDescriptionAttribute) }
            if names.count == known.areas.count { return names }
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let window = window(app, bounds: bounds) else { return [] }
        var areas: [AXUIElement] = []
        var stack: [(AXUIElement, Int)] = [(window, 0)]
        var visited = 0
        while let (element, depth) = stack.popLast(), visited < 3000 {
            visited += 1
            if string(element, kAXRoleAttribute) == "AXWebArea" { areas.append(element); continue }
            guard depth < 16 else { continue }
            var children: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
               let list = children as? [AXUIElement] {
                stack.append(contentsOf: list.reversed().map { ($0, depth + 1) })
            }
        }
        cacheLock.withLock {
            pruneDeadPIDsLocked()
            if areas.isEmpty {
                webAreas.removeValue(forKey: pid)
            } else {
                webAreas[pid] = (windowNumber, bounds, areas, Date())
            }
        }
        return areas.compactMap { string($0, kAXTitleAttribute) ?? string($0, kAXDescriptionAttribute) }
    }

    /// Web areas found per app, keyed by window number and frame so switching between two identically sized windows
    /// (e.g. maximized) invalidates the cache, refreshed periodically to pick up Split View panes, and empty scans are
    /// never cached.
    private static let cacheLock = NSLock()
    private static let webAreaCacheTTL: TimeInterval = 5
    private static let windowCacheTTL: TimeInterval = 5
    private static var webAreas: [pid_t: (windowNumber: CGWindowID, bounds: CGRect, areas: [AXUIElement], at: Date)] = [:]
    private static var windowCache: [pid_t: (windowNumber: CGWindowID, bounds: CGRect, window: AXUIElement, at: Date)] = [:]

    private static func pruneDeadPIDsLocked() {
        var pids = Set(webAreas.keys)
        pids.formUnion(windowCache.keys)
        for cachedPID in pids {
            if kill(cachedPID, 0) != 0 && errno == ESRCH {
                webAreas.removeValue(forKey: cachedPID)
                windowCache.removeValue(forKey: cachedPID)
            }
        }
    }

    static func window(_ app: AXUIElement, bounds: CGRect) -> AXUIElement? {
        windowWithCacheability(app, bounds: bounds)?.element
    }

    /// Strict callers need the target frame or, among coincident frames, its focused window.
    /// Never cache a tie or resolve it using the order returned by AXWindows.
    static func windowWithCacheability(_ app: AXUIElement, bounds: CGRect, strict: Bool = false) -> (element: AXUIElement, cacheable: Bool)? {
        var windowsValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windowsValue) == .success,
           let windows = windowsValue as? [AXUIElement] {
            let matches = windows.filter { frame(of: $0).map { close($0, bounds) } == true }
            if matches.count == 1 {
                return (matches[0], true)
            }
            if matches.count >= 2 {
                var focused: CFTypeRef?
                if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused) == .success,
                   let focused, CFGetTypeID(focused) == AXUIElementGetTypeID(),
                   let focusedMatch = matches.first(where: { CFEqual($0, focused) }) {
                    return (focusedMatch, false)
                }
                if strict { return nil }
                if let mainMatch = matches.first(where: { bool($0, kAXMainAttribute) }) {
                    return (mainMatch, false)
                }
                return (matches[0], false)
            }
            if windows.count >= 2 { return nil }
        }
        if strict { return nil }
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        return ((focused as! AXUIElement), false)
    }

    private static func bool(_ element: AXUIElement, _ attribute: String) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return false }
        return (value as? Bool) == true
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        let text = value as? String
        return text?.isEmpty == false ? text : nil
    }

    private static func frame(of window: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?, sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    private static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 3 && abs(a.minY - b.minY) < 3 && abs(a.width - b.width) < 3 && abs(a.height - b.height) < 3
    }
}
