import CoreGraphics
import Testing
@testable import CodexTokenCore

// Ported from OpenAiFreeChecks.cs (adaptive Ctrl list, 2026-11-15): three OpenCode Go tables plus the week lines,
// on Windows' 1920x1128 px screen at 150 % (1280x752 pt here), the capsule at the window's bottom right (18 in).
@Suite struct ListFitChecks {
    let rows = 16  // three Go tables (14 rows) and two week lines
    func width(_ scale: Int) -> CGFloat { (600 * CGFloat(scale) / 100).rounded() }
    /// A window given top-down like Windows (x, y from the top, width, height) on a screen `screenHeight` tall.
    func capsule(window: CGRect, screenHeight: CGFloat) -> CGRect {
        let bottom = screenHeight - window.maxY
        return CGRect(x: window.maxX - 18 - 150, y: bottom + 18, width: 150, height: 35)
    }
    func place(_ window: CGRect, screen: CGRect) -> ListFit? {
        ListFit.place(capsule: capsule(window: window, screenHeight: screen.height), screen: screen, rows: rows, up: true, width: width)
    }
    func underPointer(_ fit: ListFit, _ capsule: CGRect) -> Bool {
        let area = fit.capsuleHidden ? fit.frame : fit.frame.union(capsule)
        return area.contains(CGPoint(x: capsule.midX, y: capsule.midY))
    }

    @Test func maximizedOpensAboveAsBefore() throws {
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 752)
        let fit = try #require(place(screen, screen: screen))
        let cap = capsule(window: screen, screenHeight: 752)
        #expect(fit.up && !fit.capsuleHidden && fit.scale == 100 && fit.rowHeight == 30 && fit.frame.minY >= cap.maxY)
        #expect(screen.contains(fit.frame) && underPointer(fit, cap))
    }

    @Test func smallWindowAtTheTopOpensBelow() throws {
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 752)
        let window = CGRect(x: 800, y: 0, width: 480, height: 200)
        let fit = try #require(place(window, screen: screen))
        let cap = capsule(window: window, screenHeight: 752)
        #expect(!fit.up && !fit.capsuleHidden && fit.scale == 100 && fit.frame.maxY <= cap.minY)
        #expect(screen.contains(fit.frame) && underPointer(fit, cap))
    }

    @Test func noRoomEitherSideListAlone() throws {
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 752)
        let window = CGRect(x: 640, y: 0, width: 640, height: 376)
        let fit = try #require(place(window, screen: screen))
        #expect(fit.capsuleHidden && fit.scale == 100)
        #expect(screen.contains(fit.frame) && underPointer(fit, capsule(window: window, screenHeight: 752)))
    }

    @Test func lowScreenListAloneSmaller() throws {
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 400)
        let fit = try #require(place(screen, screen: screen))
        #expect(fit.capsuleHidden && fit.scale < 100 && fit.scale >= ListFit.minimumScale)
        #expect(screen.contains(fit.frame) && underPointer(fit, capsule(window: screen, screenHeight: 400)))
    }

    @Test func tooLowEvenForTheSmallestStaysShut() {
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 200)
        #expect(place(screen, screen: screen) == nil)
    }

    /// TryGetPanelSize: rows squeeze from 30 down to 24 before giving up.
    @Test func rowsSqueeze() {
        #expect(ListFit.panel(rows: 10, scale: 100, room: 354)! == (354, 30))
        #expect(ListFit.panel(rows: 10, scale: 100, room: 300)! == (294, 24))
        #expect(ListFit.panel(rows: 10, scale: 100, room: 290) == nil)
    }

    @Test func expandModifierAcceptsControlOrCommandFromAppKitOrSession() {
        let nonCoalesced = CGEventFlags(rawValue: 0x2000_0000)
        #expect(!ListFit.isExpandModifierActive(appKitControl: false, appKitCommand: false, sessionFlags: []))
        #expect(!ListFit.isExpandModifierActive(appKitControl: false, appKitCommand: false,
                                                sessionFlags: [nonCoalesced, .maskShift, .maskAlternate, .maskAlphaShift]))
        #expect(ListFit.isExpandModifierActive(appKitControl: true, appKitCommand: false, sessionFlags: []))
        #expect(ListFit.isExpandModifierActive(appKitControl: false, appKitCommand: true, sessionFlags: []))
        #expect(ListFit.isExpandModifierActive(appKitControl: false, appKitCommand: false, sessionFlags: .maskControl))
        #expect(ListFit.isExpandModifierActive(appKitControl: false, appKitCommand: false, sessionFlags: .maskCommand))
        #expect(ListFit.isExpandModifierActive(appKitControl: false, appKitCommand: false,
                                               sessionFlags: [nonCoalesced, .maskCommand]))
    }

    @Test func downwardListKeepsHoverWhilePointerStaysOnCollapsedMeterArea() {
        // Capsule shrunk after list opens downward; trigger holds the pre-shrink capsule + CPU meter frame.
        let capsule = CGRect(x: 1170, y: 560, width: 250, height: 45)
        let list = CGRect(x: 880, y: 360, width: 540, height: 194)
        let trigger = CGRect(x: 1170, y: 560, width: 250, height: 160)

        // Pointer still sitting where the CPU meter was before shrinking.
        #expect(!ListFit.hoverContains(CGPoint(x: 1250, y: 680), list: list, capsule: capsule, alone: false, trigger: nil))
        #expect(ListFit.hoverContains(CGPoint(x: 1250, y: 680), list: list, capsule: capsule, alone: false, trigger: trigger))
        // Pointer inside the 6 pt margin above the meter stays open; past 6 pt closes.
        #expect(ListFit.hoverContains(CGPoint(x: 1250, y: 725), list: list, capsule: capsule, alone: false, trigger: trigger))
        #expect(!ListFit.hoverContains(CGPoint(x: 1250, y: 727), list: list, capsule: capsule, alone: false, trigger: trigger))
        // Empty corner left of the meter and above the capsule is NOT included (no phantom bounding-box leak).
        #expect(!ListFit.hoverContains(CGPoint(x: 950, y: 680), list: list, capsule: capsule, alone: false, trigger: trigger))
        // Pointer moving down onto the list stays open.
        #expect(ListFit.hoverContains(CGPoint(x: 950, y: 450), list: list, capsule: capsule, alone: false, trigger: trigger))
    }

    @Test func listAloneKeepsHoverOnTriggerAboveCapsule() {
        let capsule = CGRect(x: 1170, y: 560, width: 250, height: 45)
        let list = CGRect(x: 880, y: 205, width: 540, height: 400) // maxY == 605 == capsule.maxY
        let trigger = CGRect(x: 1170, y: 560, width: 250, height: 160)

        #expect(!ListFit.hoverContains(CGPoint(x: 1250, y: 690), list: list, capsule: capsule, alone: true, trigger: nil))
        #expect(ListFit.hoverContains(CGPoint(x: 1250, y: 690), list: list, capsule: capsule, alone: true, trigger: trigger))
        #expect(ListFit.hoverContains(CGPoint(x: 950, y: 400), list: list, capsule: capsule, alone: true, trigger: trigger))
    }
}
