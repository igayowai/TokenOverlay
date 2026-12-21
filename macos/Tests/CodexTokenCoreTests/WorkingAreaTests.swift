import CoreGraphics
import Testing
@testable import CodexTokenCore

@Suite("Manual placement's working area")
struct WorkingAreaTests {
    // This Mac 2026-12-05: 1680x945 screen, Dock at the bottom (not hidden), usable 0,90 1680x825 (AppKit).
    let screen = CGRect(x: 0, y: 0, width: 1680, height: 945)
    let visible = CGRect(x: 0, y: 90, width: 1680, height: 825)

    @Test func fullScreenHostTakesTheDockStrip() {
        // Claude full screen: window 0,30 1680x915 top-left = 0,0 1680x915 in AppKit.
        let host = CGRect(x: 0, y: 0, width: 1680, height: 915)
        #expect(WorkingArea.forHost(visible: visible, screen: screen, host: host) == CGRect(x: 0, y: 0, width: 1680, height: 915))
    }

    @Test func ordinaryWindowKeepsTheUsableArea() {
        let host = CGRect(x: 200, y: 150, width: 1000, height: 700)
        #expect(WorkingArea.forHost(visible: visible, screen: screen, host: host) == visible)
    }

    @Test func partOffScreenCountsOnlyTheScreenPart() {
        let host = CGRect(x: 1500, y: -200, width: 600, height: 500)
        let area = WorkingArea.forHost(visible: visible, screen: screen, host: host)
        #expect(area.maxX == 1680 && area.minY == 0, "never past the screen")
        #expect(WorkingArea.forHost(visible: visible, screen: screen, host: CGRect(x: 3000, y: 0, width: 10, height: 10)) == visible)
    }
}
