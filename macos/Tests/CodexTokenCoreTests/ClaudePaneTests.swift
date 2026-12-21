import CoreGraphics
import Testing
@testable import CodexTokenCore

// Ports of the Windows ClaudeChecks.cs split-pane, side-panel and plugin-pane checks (pc/tokenoverlay-main), plus
// the ReadPanes/Panes/UpdatePaneForms behaviour they rely on. Windows IntRect(x, y, w, h) → CGRect, Right → maxX.

private func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }

@Suite struct ClaudePaneChecks {
    @Test func paneClass() {
        #expect(ClaudePanes.isPaneClass("dframe-pane dframe-pane-extra min-w-0") && !ClaudePanes.isPaneClass("dframe-pane-extra")
                && !ClaudePanes.isPaneClass(nil as String?), "split pane: recognised by its own class only")
        // The Mac's AXDOMClassList, as read 2026-12-05: dframe-pane, dframe-pane-host and dframe-pane-primary are separate tokens.
        #expect(ClaudePanes.isPaneClass(["dframe-pane", "min-w-0"]) && !ClaudePanes.isPaneClass(["dframe-pane-host"])
                && !ClaudePanes.isPaneClass(["dframe-pane-primary"]))
    }

    @Test func paneHost() {
        let wide = r(0, 0, 2048, 1104)
        let left = ClaudePane(leftInset: 280, rightInset: -1057, title: "a", focused: false).host(wide)
        let right = ClaudePane(leftInset: 991, rightInset: 0, title: "b", focused: true).host(wide)
        #expect(left == r(280, 0, 711, 1104), "split pane: left pane host ends at that pane's right edge")
        #expect(right.maxX == 2048 && right.minX == 991, "split pane: rightmost pane keeps the window's right edge")
        let lower = ClaudePane(leftInset: 991, rightInset: 0, topInset: 540, title: "c", focused: false).host(wide)
        #expect(lower == r(991, 540, 1057, 564), "split pane: a pane below another starts at its own top")
    }

    @Test func sidePanel() {
        // As measured on Windows: the pane holds the chat column (648..2352) and the panel (2353..3841), plus a title line.
        let pane = r(630, 81, 3211, 1971)
        #expect(ClaudePanes.chatColumn(pane: pane, children: [r(648, 81, 1704, 1953), r(2353, 81, 1488, 1971), r(627, 79, 1977, 43)])
                == r(630, 81, 1723, 1971))
        #expect(ClaudePanes.chatColumn(pane: pane, children: [r(648, 81, 3193, 1953), r(627, 79, 1977, 43)]) == pane)
        #expect(ClaudePanes.chatColumn(pane: pane, children: []) == pane,
                "side panel: the chat column ends where the panel begins; without a panel the pane is kept whole")
    }

    @Test func innerAnchor() {
        func top(_ pane: ClaudePane?, bottomRight: Bool = true) -> Bool {
            ClaudePanes.movesToTopRight(chosenBottomRight: bottomRight, pane: pane)
        }
        #expect(top(ClaudePane(leftInset: 630, rightInset: -1488, title: nil, focused: true)))
        #expect(top(ClaudePane(leftInset: 280, rightInset: -1057, title: "a", focused: false)))
        #expect(!top(ClaudePane(leftInset: 991, rightInset: 0, title: "b", focused: true)))
        #expect(!top(nil))
        #expect(!top(ClaudePane(leftInset: 280, rightInset: -1057, title: "a", focused: false), bottomRight: false),
                "bottom-right capsule moved inward (left pane, chat beside a side panel) goes to the top right; the rightmost pane keeps its corner")
    }

    @Test func pluginPane() {
        // A plugin's pane, as measured on Windows 2026-11-18: main pane 600..3840, session rail 1899..2698, plugin pane 2699..3840.
        let main = r(600, 90, 3240, 1950)
        let plugin = [r(2699, 90, 1141, 1950)], rail = [r(1899, 90, 799, 1950)]
        #expect(ClaudePanes.besidePlugin(pane: main, area: main, plugins: plugin, rails: rail) == (r(600, 90, 2099, 1950), true))
        #expect(ClaudePanes.besidePlugin(pane: main, area: main, plugins: plugin, rails: []) == (r(600, 90, 2099, 1950), false))
        #expect(ClaudePanes.besidePlugin(pane: main, area: main, plugins: [], rails: rail) == (main, false))
        #expect(ClaudePanes.besidePlugin(pane: main, area: main, plugins: [r(2699, 90, 1141, 300)], rails: rail) == (main, false))
        #expect(ClaudePanes.besidePlugin(pane: main, area: r(600, 90, 1700, 1950), plugins: plugin, rails: rail) == (r(600, 90, 1700, 1950), false),
                "plugin pane: the area ends where it begins, flagged when the session rail sits just left of it; short or absent panels change nothing")
    }

    @Test func railCorner() {
        #expect(!ClaudePanes.movesToTopRight(chosenBottomRight: true, pane: ClaudePane(leftInset: 616, rightInset: -1141, title: nil, focused: true, railCorner: true)))
        #expect(ClaudePanes.movesToTopRight(chosenBottomRight: true, pane: ClaudePane(leftInset: 616, rightInset: -1141, title: nil, focused: true)))
        #expect(ClaudePanes.isPluginPanel("플러그인") && !ClaudePanes.isPluginPanel("플러그인 컨트롤"))
        #expect(ClaudePanes.isSessionRail(name: "세션 세부정보", className: nil))
        #expect(ClaudePanes.isSessionRail(name: nil, className: "relative flex w-[var(--session-rail-w,17.5rem)] min-h-0 flex"),
                "capsule left of a plugin's pane keeps the bottom right over the session rail, and goes to the top right over the chat")
    }

    @Test func readPanes() {
        // A lone pane is listed only when something narrows it.
        let lone = ClaudePaneNode(bounds: r(496, 54, 912, 800), children: [r(496, 54, 912, 800)], labels: ["x, 세션 이름 바꾸기"])
        #expect(ClaudePanes.facts(panes: [lone], plugins: [], rails: []).isEmpty)
        #expect(ClaudePanes.facts(panes: [], plugins: [], rails: []).isEmpty)
        let narrowed = ClaudePanes.facts(panes: [lone], plugins: [r(1100, 54, 308, 800)], rails: [r(800, 54, 300, 800)])
        #expect(narrowed == [ClaudePaneFact(area: r(496, 54, 604, 800), paneRight: 1408, railCorner: true)])
        // Two panes: each one listed with its labels.
        let a = ClaudePaneNode(bounds: r(280, 0, 711, 1104), labels: ["a, 세션 이름 바꾸기"])
        let b = ClaudePaneNode(bounds: r(991, 0, 1057, 1104), labels: ["b, 세션 이름 바꾸기"])
        #expect(ClaudePanes.facts(panes: [a, b], plugins: [], rails: []).map(\.labels) == [a.labels, b.labels])
    }

    @Test func panesAndFocus() {
        let window = r(0, 0, 2048, 1104)
        let facts = [ClaudePaneFact(area: r(280, 0, 711, 1104), paneRight: 991), ClaudePaneFact(area: r(991, 0, 1057, 1104), paneRight: 2048)]
        let panes = ClaudePanes.panes(facts, titles: ["a", "b"], window: window, focusedTitle: "b")
        #expect(panes == [ClaudePane(leftInset: 280, rightInset: -1057, title: "a", focused: false),
                          ClaudePane(leftInset: 991, rightInset: 0, title: "b", focused: true)])
        // Stacked panes: the lower one's top inset counts from the topmost pane.
        let stacked = ClaudePanes.panes([ClaudePaneFact(area: r(991, 40, 1057, 500), paneRight: 2048),
                                         ClaudePaneFact(area: r(991, 540, 1057, 564), paneRight: 2048)],
                                        titles: ["a", "b"], window: window, focusedTitle: "a")
        #expect(stacked.map(\.topInset) == [0, 500] && stacked.map(\.focused) == [true, false])
        // A lone pane is the focused one even without a title.
        let lone = ClaudePanes.panes([ClaudePaneFact(area: r(496, 54, 604, 800), paneRight: 1408, railCorner: true)],
                                     titles: [nil], window: r(208, 54, 1200, 800), focusedTitle: nil)
        #expect(lone == [ClaudePane(leftInset: 288, rightInset: -308, title: nil, focused: true, railCorner: true)])
        #expect(ClaudePanes.panes([], titles: [], window: window, focusedTitle: "a").isEmpty)
    }

    @Test func displayPanes() {
        let left = ClaudePane(leftInset: 280, rightInset: -1057, title: "a", focused: false)
        let right = ClaudePane(leftInset: 991, rightInset: 0, title: "b", focused: true)
        #expect(ClaudePanes.displayPanes([left, right]) { _ in true } == [0], "the focused pane has the main capsule")
        #expect(ClaudePanes.displayPanes([left, right]) { _ in false }.isEmpty, "a pane whose chat was not read gets none")
        // No pane matched the focused chat: the main capsule stays on the rightmost top pane, the others get their own.
        var unfocused = right
        unfocused.focused = false
        #expect(ClaudePanes.displayPanes([left, unfocused]) { _ in true } == [0])
    }
}
