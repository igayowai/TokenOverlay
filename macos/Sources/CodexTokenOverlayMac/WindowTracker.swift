import AppKit
import CoreGraphics

/// Where an app's front window is, read from the window server's list. Bounds, owner and z-order need no
/// permission (checked 2026-12-05 on macOS 27: Screen Recording off, bounds of ChatGPT and Claude windows read fine).
struct TrackedWindow: Equatable {
    let number: CGWindowID
    /// Top-left origin, global display coordinates (as CGWindowList gives them).
    let bounds: CGRect
    /// Position in the front-to-back list of on-screen windows (0 = frontmost).
    let zIndex: Int
    /// Owner PID of this window (avoids repeated LaunchServices lookups in callers).
    var pid: pid_t = 0
}

enum WindowTracker {
    /// Cached PID → bundle ID for currently visible on-screen processes. Looking up `NSRunningApplication.bundleIdentifier`
    /// across all running applications hits LaunchServices via synchronous XPC on every tick; caching only PIDs seen on
    /// screen eliminates that XPC traffic while automatically dropping exited/hidden PIDs.
    private static let lock = NSLock()
    /// Negative lookups (empty string) expire after 2 s so transient LaunchServices misses retry while alive PIDs
    /// still avoid per-tick XPC traffic.
    private static let missTTL: TimeInterval = 2
    private static var bundleByPID: [pid_t: (bundle: String, at: Date)] = [:]

    /// One snapshot of the on-screen windows: per bundle id, its frontmost normal window; plus the z-index of
    /// each of our own windows.
    static func snapshot(bundleIDs: Set<String>, ownPID: pid_t) -> (targets: [String: TrackedWindow], own: [CGWindowID: Int]) {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return ([:], [:]) }
        let now = Date()
        var targets: [String: TrackedWindow] = [:]
        var own: [CGWindowID: Int] = [:]
        var seenPIDs = Set<pid_t>()
        for (index, info) in list.enumerated() {
            guard let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { continue }
            seenPIDs.insert(pid)
            if pid == ownPID { own[number] = index; continue }
            guard (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo),
                  bounds.width >= 400, bounds.height >= 300 else { continue }
            if let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha < 0.1 { continue }
            guard let bundle = bundleIdentifier(for: pid, now: now), bundleIDs.contains(bundle), targets[bundle] == nil else { continue }
            targets[bundle] = TrackedWindow(number: number, bounds: bounds, zIndex: index, pid: pid)
        }
        lock.withLock {
            for pid in bundleByPID.keys where !seenPIDs.contains(pid) { bundleByPID.removeValue(forKey: pid) }
        }
        return (targets, own)
    }

    private static func bundleIdentifier(for pid: pid_t, now: Date) -> String? {
        if let cached = lock.withLock({ bundleByPID[pid] }) {
            if !cached.bundle.isEmpty { return cached.bundle }
            if now.timeIntervalSince(cached.at) < missTTL { return nil }
        }
        let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
        lock.withLock { bundleByPID[pid] = (id, now) }
        return id.isEmpty ? nil : id
    }

    /// Top-left global rect → AppKit's bottom-left screen coordinates.
    static func appKitRect(_ rect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Screen with the largest intersection area for an AppKit-coordinate rect.
    static func screen(for rect: NSRect) -> NSScreen? {
        var best: NSScreen?
        var bestArea: CGFloat = 0
        for screen in NSScreen.screens {
            let overlap = screen.frame.intersection(rect)
            guard !overlap.isNull, !overlap.isEmpty else { continue }
            let area = overlap.width * overlap.height
            if area > bestArea {
                bestArea = area
                best = screen
            }
        }
        return best ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Usable screen rect for an AppKit-coordinate window: full screen frame only for native full-screen windows
    /// (all four edges within ±2 pt of `screen.frame`) or native Split View full-screen tiles (top and bottom edges
    /// within ±2 pt of `screen.frame` and horizontal bounds within `screen.frame`), otherwise `visibleFrame`.
    static func usableFrame(for window: NSRect, on screen: NSScreen) -> NSRect {
        let f = screen.frame
        let exactFullScreen = abs(window.minX - f.minX) <= 2
            && abs(window.maxX - f.maxX) <= 2
            && abs(window.minY - f.minY) <= 2
            && abs(window.maxY - f.maxY) <= 2
        let splitViewFullScreen = abs(window.minY - f.minY) <= 2
            && abs(window.maxY - f.maxY) <= 2
            && window.minX >= f.minX - 2
            && window.maxX <= f.maxX + 2
        return (exactFullScreen || splitViewFullScreen) ? f : screen.visibleFrame
    }
}
