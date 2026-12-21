import CoreGraphics

/// Where Codex's capsule goes when the user left it at the default bottom right (Windows OverlayContext.CodexAnchor,
/// user's choice 2026-11-08): the top right, under Codex's header row, on the home screen (its wide composer and model
/// picker fill the bottom right) and in a window that is not maximized, where the capsule would cover the composer.
/// Any other placement the user picked is kept.
public enum CodexPlacement {
    public static func movesToTopRight(chosenBottomRight: Bool, home: Bool, maximized: Bool) -> Bool {
        chosenBottomRight && (home || !maximized)
    }

    /// Windows asks IsZoomed. A Mac window has no such state; it counts as maximized when it fills its screen's
    /// usable area: green-button zoom, Window ▸ Fill, or full screen (which covers the menu bar too). `slack` allows the
    /// gaps macOS tiling can leave at the edges.
    public static func fills(window: CGRect, visible: CGRect, slack: CGFloat = 16) -> Bool {
        window.width >= visible.width - slack && window.height >= visible.height - slack
    }
}
