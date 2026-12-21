import CoreGraphics

/// One split-view pane (Windows ClaudePane): how far its left edge is from the window's, its right edge from the
/// rightmost pane's and its top from the topmost pane's. Rects are top-left global coordinates, as CGWindowList and
/// the Accessibility API give them.
public struct ClaudePane: Equatable, Sendable {
    public var leftInset: CGFloat
    /// Zero or negative.
    public var rightInset: CGFloat
    public var topInset: CGFloat
    /// The pane's session title, read from its header buttons; nil for a lone pane narrowed by a side panel.
    public var title: String?
    public var focused: Bool
    /// The area ends with the session details rail (a plugin's pane at its right), so its bottom right is free.
    public var railCorner: Bool

    public init(leftInset: CGFloat, rightInset: CGFloat, topInset: CGFloat = 0, title: String?, focused: Bool,
                railCorner: Bool = false) {
        self.leftInset = leftInset; self.rightInset = rightInset; self.topInset = topInset
        self.title = title; self.focused = focused; self.railCorner = railCorner
    }

    /// The window rect cut down to this pane, so the window placement rules apply to the pane as they are.
    public func host(_ window: CGRect) -> CGRect {
        CGRect(x: window.minX + leftInset, y: window.minY + topInset,
               width: max(1, window.width - leftInset + rightInset), height: max(1, window.height - topInset))
    }
}

/// A `dframe-pane` group as the Accessibility tree shows it: its frame, its children's frames and its buttons' labels.
public struct ClaudePaneNode: Equatable, Sendable {
    public var bounds: CGRect
    public var children: [CGRect]
    public var labels: [String]

    public init(bounds: CGRect, children: [CGRect] = [], labels: [String] = []) {
        self.bounds = bounds; self.children = children; self.labels = labels
    }
}

/// What ReadPanes keeps per pane: the area a capsule may use, the pane's own right edge, its button labels.
public struct ClaudePaneFact: Equatable, Sendable {
    public var area: CGRect
    public var paneRight: CGFloat
    /// Empty for a lone pane: its chat is the one in front.
    public var labels: [String]
    public var railCorner: Bool

    public init(area: CGRect, paneRight: CGFloat, labels: [String] = [], railCorner: Bool = false) {
        self.area = area; self.paneRight = paneRight; self.labels = labels; self.railCorner = railCorner
    }
}

/// Claude's split view (Windows ClaudeDesktopSource.ReadPanes/Panes and OverlayContext.InnerAnchor/UpdatePaneForms).
/// The window has one web document whose title names only the focused pane's session; each pane is a group with the
/// DOM class `dframe-pane`, and its header button is labelled "<title>, 세션 이름 바꾸기".
public enum ClaudePanes {
    public static func isPaneClass(_ className: String?) -> Bool {
        guard let className else { return false }
        return className.split(whereSeparator: \.isWhitespace).contains("dframe-pane")
    }

    /// AXDOMClassList gives the tokens one by one.
    public static func isPaneClass(_ classes: [String]) -> Bool { classes.contains("dframe-pane") }

    public static func isPluginPanel(_ name: String?) -> Bool { name == "플러그인" || name == "Plugins" }

    public static func isSessionRail(name: String?, className: String?) -> Bool {
        name == "세션 세부정보" || name == "Session details" || (className?.contains("--session-rail-w") ?? false)
    }

    /// A side panel (browser, preview, files…) opens inside a pane as a second full-height column at its right.
    /// Returns the chat column, the pane less any such panel.
    public static func chatColumn(pane: CGRect, children: [CGRect]) -> CGRect {
        let columns = children.filter { $0.height >= tall(pane) && $0.width >= pane.width / 8 }.sorted { $0.minX < $1.minX }
        guard columns.count >= 2, columns[1].minX > pane.minX, columns[1].minX < pane.maxX else { return pane }
        var column = pane
        column.size.width = columns[1].minX - pane.minX
        return column
    }

    /// A plugin's pane (a mod's panel) is a full-height column at the pane's right, nested in the content rather than
    /// a child of the pane. Returns the area left of it, and whether that area ends with the session details rail,
    /// whose bottom right holds no composer (Windows user's choice 2026-11-18: the capsule sits there).
    public static func besidePlugin(pane: CGRect, area: CGRect, plugins: [CGRect], rails: [CGRect]) -> (area: CGRect, railCorner: Bool) {
        let cut = plugins.filter {
            $0.height >= tall(pane) && abs($0.maxX - pane.maxX) <= 4 && $0.minX > pane.minX + pane.width / 8 && $0.minX < area.maxX
        }.map(\.minX).min()
        guard let left = cut else { return (area, false) }
        let rail = rails.contains { $0.height >= tall(pane) && abs($0.maxX - left) <= 4 && $0.minX > area.minX }
        var narrowed = area
        narrowed.size.width = left - area.minX
        return (narrowed, rail)
    }

    /// ReadPanes: every pane in a split view; a lone pane only when a side panel or a plugin's pane narrows it.
    public static func facts(panes: [ClaudePaneNode], plugins: [CGRect], rails: [CGRect]) -> [ClaudePaneFact] {
        func area(_ pane: ClaudePaneNode) -> (area: CGRect, railCorner: Bool) {
            besidePlugin(pane: pane.bounds, area: chatColumn(pane: pane.bounds, children: pane.children), plugins: plugins, rails: rails)
        }
        if panes.count == 1 {
            let (shown, rail) = area(panes[0])
            return shown == panes[0].bounds ? [] : [ClaudePaneFact(area: shown, paneRight: panes[0].bounds.maxX, railCorner: rail)]
        }
        return panes.map { pane in
            let (shown, rail) = area(pane)
            return ClaudePaneFact(area: shown, paneRight: pane.bounds.maxX, labels: pane.labels, railCorner: rail)
        }
    }

    /// Panes: insets against the window and focus. `titles[i]` is the session title found in `facts[i]`'s labels.
    /// A lone pane is the focused one; otherwise the pane whose title is the document's.
    public static func panes(_ facts: [ClaudePaneFact], titles: [String?], window: CGRect, focusedTitle: String?) -> [ClaudePane] {
        guard let right = facts.map(\.paneRight).max(), let top = facts.map(\.area.minY).min() else { return [] }
        return facts.enumerated().map { i, fact in
            let title = i < titles.count ? titles[i] : nil
            let focused = facts.count == 1 || (title != nil && title == focusedTitle)
            return ClaudePane(leftInset: max(0, fact.area.minX - window.minX), rightInset: min(0, fact.area.maxX - right),
                              topInset: fact.area.minY - top, title: title, focused: focused, railCorner: fact.railCorner)
        }
    }

    /// UpdatePaneForms: the panes that get a display capsule of their own (not the focused one; only those whose chat
    /// was read). With no focused pane the main capsule stays at the window corner, over the rightmost top pane, so
    /// that pane gets none.
    public static func displayPanes(_ panes: [ClaudePane], read: (Int) -> Bool) -> [Int] {
        let anyFocused = panes.contains(where: \.focused)
        return panes.indices.filter { i in
            !panes[i].focused && read(i) && (anyFocused || panes[i].rightInset != 0 || panes[i].topInset != 0)
        }
    }

    /// InnerAnchor: a bottom-right capsule moved inward (a pane left of another, a chat column beside a side panel)
    /// sits at that area's top right, where it does not cover the composer next to the boundary; an area that ends
    /// with the session details rail keeps its bottom right.
    public static func movesToTopRight(chosenBottomRight: Bool, pane: ClaudePane?) -> Bool {
        guard chosenBottomRight, let pane else { return false }
        return pane.rightInset != 0 && !pane.railCorner
    }

    /// "Full height" for a column inside a pane (Windows: Height * 3 / 5).
    private static func tall(_ pane: CGRect) -> CGFloat { pane.height * 3 / 5 }
}
