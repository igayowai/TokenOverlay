import CoreGraphics

/// Where a manually placed capsule may go (Windows ManualAttachment's working area = the monitor's work area, the
/// screen without the taskbar). A Windows window, maximized or not, never covers the taskbar, so that area always
/// holds its host. A Mac full-screen window does cover the Dock's strip (the Dock is hidden there) and the menu bar's,
/// so the usable area alone would keep the capsule out of the host's own bottom 90 pt. The area is the screen's usable
/// part joined with the part of the host window on that screen.
public enum WorkingArea {
    /// All rectangles in one coordinate space (AppKit or top-left, as long as they agree).
    public static func forHost(visible: CGRect, screen: CGRect, host: CGRect) -> CGRect {
        let onScreen = host.intersection(screen)
        return onScreen.isNull || onScreen.isEmpty ? visible : visible.union(onScreen)
    }
}
