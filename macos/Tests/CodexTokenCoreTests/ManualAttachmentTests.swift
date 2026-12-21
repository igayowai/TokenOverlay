import CoreGraphics
import Testing
@testable import CodexTokenCore

/// ManualAttachment.cs has no Windows checks of its own, only the JSON probes of ProbeRunner.Attachment.cs; these are
/// those probes' operations (scale, reference point, capture/resolve, target selection, edit state) and the cases the
/// port spec lists from the code (apps.md "Placement" item 5), plus the coordinator's move/resize/save/cancel flow.
@Suite struct ManualAttachmentChecks {
    // A host window, top-left coordinates (y down) like Windows and CGWindowList.
    let host = CGRect(x: 100, y: 200, width: 1000, height: 600)
    let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    var targets: AttachmentTargetBounds { AttachmentTargetBounds(mainHandle: 7, mainBounds: host, workingArea: screen) }

    @Test func sanitizeScale() {
        #expect(ManualAttachmentRules.sanitizeScale(nil) == 100)
        #expect(ManualAttachmentRules.sanitizeScale(59) == 60)
        #expect(ManualAttachmentRules.sanitizeScale(60) == 60)
        #expect(ManualAttachmentRules.sanitizeScale(130) == 130)
        #expect(ManualAttachmentRules.sanitizeScale(131) == 130)
        #expect(ManualAttachmentRules.sanitizeScale(-5) == 60)
    }

    @Test func calculateScale() {
        let size = CGSize(width: 100, height: 30)
        // (100,30) at 100 + 50 wide → 150 → clamped to 130.
        #expect(ManualAttachmentCalculator.calculateScale(startSize: size, startScalePercent: 100, deltaX: 50, deltaY: 0) == 130)
        // The port spec expects (−90, 0) → 60, but the code takes the larger ratio: the unchanged height keeps 100.
        #expect(ManualAttachmentCalculator.calculateScale(startSize: size, startScalePercent: 100, deltaX: -90, deltaY: 0) == 100)
        #expect(ManualAttachmentCalculator.calculateScale(startSize: size, startScalePercent: 100, deltaX: -90, deltaY: -27) == 60)
        // The larger growth wins: +10 wide (1.1) vs +6 high (1.2) → 120.
        #expect(ManualAttachmentCalculator.calculateScale(startSize: size, startScalePercent: 100, deltaX: 10, deltaY: 6) == 120)
        // Rounds half away from zero: 80 × 1.05 = 84.
        #expect(ManualAttachmentCalculator.calculateScale(startSize: CGSize(width: 200, height: 40), startScalePercent: 80,
                                                          deltaX: 10, deltaY: 0) == 84)
        // An empty start size keeps the (sanitized) start scale.
        #expect(ManualAttachmentCalculator.calculateScale(startSize: .zero, startScalePercent: 200, deltaX: 10, deltaY: 10) == 130)
        // A drag past the opposite edge is a ratio of 0, not negative.
        #expect(ManualAttachmentCalculator.calculateScale(startSize: size, startScalePercent: 100, deltaX: -500, deltaY: -500) == 60)
    }

    @Test func selectReferencePointNearestAndTies() throws {
        #expect(try ManualAttachmentCalculator.selectReferencePoint(host, center: CGPoint(x: 1090, y: 210)) == .topRight)
        #expect(try ManualAttachmentCalculator.selectReferencePoint(host, center: CGPoint(x: 600, y: 790)) == .bottomCenter)
        #expect(try ManualAttachmentCalculator.selectReferencePoint(host, center: CGPoint(x: 110, y: 500)) == .leftCenter)
        // The window's centre is as far from the top and bottom centres (300) → the earlier one, TopCenter.
        #expect(try ManualAttachmentCalculator.selectReferencePoint(host, center: CGPoint(x: 600, y: 500)) == .topCenter)
        // Halfway between TopLeft and TopCenter → TopLeft.
        #expect(try ManualAttachmentCalculator.selectReferencePoint(host, center: CGPoint(x: 350, y: 200)) == .topLeft)
    }

    @Test func rejectsEmptyTargetAndZeroDpi() {
        #expect(throws: ManualAttachmentError.emptyTarget) { try ManualAttachmentCalculator.selectReferencePoint(.zero, center: .zero) }
        #expect(throws: ManualAttachmentError.zeroDpi) { try ManualAttachmentCalculator.capture(host, center: .zero, dpi: 0) }
        #expect(throws: ManualAttachmentError.emptyTarget) {
            try ManualAttachmentCalculator.resolveCenter(.zero, attachment: ManualAttachmentRules.defaultMainAttachment)
        }
    }

    @Test func captureResolveRoundTrip() throws {
        for dpi in [96.0, 144.0] {
            for center in [CGPoint(x: 1050, y: 230), CGPoint(x: 150, y: 780), CGPoint(x: 640, y: 480), CGPoint(x: 1300, y: 150)] {
                let attachment = try ManualAttachmentCalculator.capture(host, center: center, dpi: dpi)
                #expect(try ManualAttachmentCalculator.resolveCenter(host, attachment: attachment, dpi: dpi) == center)
            }
        }
        // At 144 dpi a 30 px offset is 20 dip.
        let a = try ManualAttachmentCalculator.capture(host, center: CGPoint(x: 1070, y: 230), dpi: 144)
        #expect(a == WindowAttachment(.topRight, -20, 20))
        // Resolve rounds the pixel offset half away from zero: −1.5 → −2, 1.5 → 2.
        let half = WindowAttachment(.topLeft, -1, 1)
        #expect(try ManualAttachmentCalculator.resolveCenter(host, attachment: half, dpi: 144) == CGPoint(x: 98, y: 202))
    }

    @Test func attachmentFollowsTheWindow() throws {
        // Saved on one window, the capsule keeps its spot from that corner when the window moves or is resized.
        let attachment = try ManualAttachmentCalculator.capture(host, center: CGPoint(x: 1050, y: 230))
        let moved = CGRect(x: 400, y: 100, width: 800, height: 500)
        #expect(try ManualAttachmentCalculator.resolveCenter(moved, attachment: attachment) == CGPoint(x: 1150, y: 130))
    }

    @Test func defaultAttachment() throws {
        // TopRight (−344, 24): the capsule's centre 344 left of the right edge, 24 below the top.
        #expect(try ManualAttachmentCalculator.resolveCenter(host, attachment: ManualAttachmentRules.defaultMainAttachment)
                == CGPoint(x: 756, y: 224))
    }

    @Test func trySanitize() {
        #expect(ManualAttachmentRules.trySanitize(WindowAttachment(.bottomRight, -4096, 4096)) != nil)
        #expect(ManualAttachmentRules.trySanitize(WindowAttachment(.bottomRight, .nan, 0)) == nil)
        #expect(ManualAttachmentRules.trySanitize(WindowAttachment(.bottomRight, 0, .infinity)) == nil)
        #expect(ManualAttachmentRules.trySanitize(WindowAttachment(.bottomRight, 4096.5, 0)) == nil)
        #expect(ManualAttachmentRules.trySanitize(nil) == nil)
        #expect(ManualAttachmentRules.sanitizeMain(WindowAttachment(.topLeft, 0, -5000)) == ManualAttachmentRules.defaultMainAttachment)
        // A stored reference point outside the enum (OverlaySettings.DeserializeAttachment) is no attachment.
        #expect(ManualAttachmentRules.attachment(referencePoint: 8, offsetX: 0, offsetY: 0) == nil)
        #expect(ManualAttachmentRules.attachment(referencePoint: 7, offsetX: -10, offsetY: -12) == WindowAttachment(.bottomRight, -10, -12))
        #expect(ManualAttachmentRules.attachment(referencePoint: nil, offsetX: 0, offsetY: 0) == nil)
    }

    @Test func selectTarget() {
        let inside = CGPoint(x: 500, y: 500)
        #expect(ManualAttachmentCalculator.selectTarget(host: host, cursor: inside, hostSurfaceHit: true) == host)
        // Another window covers the host there.
        #expect(ManualAttachmentCalculator.selectTarget(host: host, cursor: inside, hostSurfaceHit: false) == nil)
        #expect(ManualAttachmentCalculator.selectTarget(host: host, cursor: CGPoint(x: 50, y: 500), hostSurfaceHit: true) == nil)
        // Right and bottom edges are outside, as Windows' rectangles.
        #expect(ManualAttachmentCalculator.selectTarget(host: host, cursor: CGPoint(x: 1100, y: 500), hostSurfaceHit: true) == nil)
        #expect(ManualAttachmentCalculator.selectTarget(host: .zero, cursor: .zero, hostSurfaceHit: true) == nil)
    }

    @Test func editStateCommitAndCancel() throws {
        var inactive = ManualPlacementEditState()
        #expect(throws: ManualAttachmentError.notEditing) { try inactive.applyAttachment(ManualAttachmentRules.defaultMainAttachment) }
        #expect(throws: ManualAttachmentError.notEditing) { try inactive.applyScale(73) }
        #expect(throws: ManualAttachmentError.notEditing) { _ = try inactive.commit() }
        #expect(throws: ManualAttachmentError.notEditing) { _ = try inactive.cancel() }

        let original = ManualPlacementSnapshot(enabled: false, mainAttachment: WindowAttachment(.topLeft, 10, 20), scalePercent: 90)
        var commit = ManualPlacementEditState()
        try commit.begin(original)
        #expect(throws: ManualAttachmentError.alreadyEditing) { try commit.begin(original) }
        try commit.applyAttachment(WindowAttachment(.bottomRight, -30, -40))
        try commit.applyScale(500)
        let committed = try commit.commit()
        #expect(committed == ManualPlacementSnapshot(enabled: false, mainAttachment: WindowAttachment(.bottomRight, -30, -40), scalePercent: 130))
        #expect(!commit.isActive)

        var cancel = ManualPlacementEditState()
        try cancel.begin(original)
        try cancel.applyAttachment(WindowAttachment(.bottomRight, -30, -40))
        try cancel.applyScale(70)
        #expect(try cancel.cancel() == original)
        #expect(!cancel.isActive)
    }

    @Test func coordinatorMoveSaveFlow() throws {
        let coordinator = ManualAttachmentCoordinator()
        let begin = try coordinator.beginEdit(original: .defaults, targets: targets)
        // Begin turns manual placement on with the saved (default) attachment and centres the capsule there.
        #expect(begin.isEditing && begin.canSave && begin.draft.enabled && begin.highlightBounds == host)
        #expect(begin.resolvedCenter == CGPoint(x: 756, y: 224))
        #expect(coordinator.shouldShowStaticHighlight)

        try coordinator.beginGesturePreview()
        #expect(!coordinator.shouldApplyStaticDraft)
        // Over the host: follows the pointer (no new layout), host ringed.
        let over = try coordinator.previewMove(targets: targets, cursor: CGPoint(x: 900, y: 700), capsuleCenter: CGPoint(x: 905, y: 702),
                                               hostSurfaceHit: true)
        #expect(over.canSave && over.highlightBounds == host && over.resolvedCenter == CGPoint(x: 905, y: 702))
        #expect(!ManualAttachmentCoordinator.shouldApplyLayout(move: true, over))
        // Off the host: cannot save, snaps back to the draft's centre.
        let off = try coordinator.previewMove(targets: targets, cursor: CGPoint(x: 1500, y: 700), capsuleCenter: CGPoint(x: 1505, y: 702),
                                              hostSurfaceHit: true)
        #expect(!off.canSave && off.highlightBounds == nil && off.resolvedCenter == CGPoint(x: 756, y: 224))
        #expect(ManualAttachmentCoordinator.shouldApplyLayout(move: true, off))
        #expect(throws: ManualAttachmentError.cannotSave) { _ = try coordinator.commit() }

        try coordinator.endGesturePreview()
        let done = try coordinator.completeMove(targets: targets, cursor: CGPoint(x: 900, y: 700), capsuleCenter: CGPoint(x: 905, y: 702),
                                                hostSurfaceHit: true)
        #expect(done.canSave && done.draft.mainAttachment == WindowAttachment(.bottomRight, -195, -98))
        #expect(done.resolvedCenter == CGPoint(x: 905, y: 702))

        let saved = try coordinator.commit()
        #expect(saved.requiresPersist && saved.draft.enabled && !saved.isEditing && !coordinator.isEditing)
        #expect(saved.draft.mainAttachment == WindowAttachment(.bottomRight, -195, -98))
    }

    @Test func coordinatorCompleteMoveOffHostKeepsDraft() throws {
        let coordinator = ManualAttachmentCoordinator()
        _ = try coordinator.beginEdit(original: .defaults, targets: targets)
        let off = try coordinator.completeMove(targets: targets, cursor: CGPoint(x: 500, y: 500), capsuleCenter: CGPoint(x: 500, y: 500),
                                               hostSurfaceHit: false)
        #expect(!off.canSave && off.draft.mainAttachment == ManualAttachmentRules.defaultMainAttachment)
        #expect(off.resolvedCenter == CGPoint(x: 756, y: 224))
    }

    @Test func coordinatorResizeKeepsTopLeft() throws {
        let coordinator = ManualAttachmentCoordinator()
        _ = try coordinator.beginEdit(original: .defaults, targets: targets)
        let size: (Int) -> CGSize = { CGSize(width: 300 * CGFloat($0) / 100, height: 40 * CGFloat($0) / 100) }
        let resized = try coordinator.previewResize(targets: targets, fixedTopLeft: CGPoint(x: 800, y: 250), scalePercent: 150, capsuleSize: size)
        // Clamped to 130 %: 390 × 52, so the centre is the top-left plus half of that.
        #expect(resized.draft.scalePercent == 130 && resized.canSave)
        #expect(resized.resolvedCenter == CGPoint(x: 995, y: 276))
        #expect(resized.draft.mainAttachment == WindowAttachment(.topRight, -105, 76))
        #expect(ManualAttachmentCoordinator.shouldApplyLayout(move: false, resized))
    }

    @Test func coordinatorCancelRestoresTheSavedPlacement() throws {
        let coordinator = ManualAttachmentCoordinator()
        let saved = ManualPlacementSnapshot(enabled: false, mainAttachment: WindowAttachment(.bottomLeft, 40, -30), scalePercent: 80)
        _ = try coordinator.beginEdit(original: saved, targets: targets)
        _ = try coordinator.previewResize(targets: targets, fixedTopLeft: CGPoint(x: 200, y: 700), scalePercent: 120,
                                          capsuleSize: { _ in CGSize(width: 100, height: 30) })
        let cancelled = try coordinator.cancel()
        #expect(cancelled.draft == saved && !cancelled.isEditing && !cancelled.requiresPersist)
        #expect(throws: ManualAttachmentError.notEditing) { _ = try coordinator.cancel() }
    }

    @Test func beginWithoutHostCannotSave() throws {
        let coordinator = ManualAttachmentCoordinator()
        let none = AttachmentTargetBounds(mainHandle: 0, mainBounds: .zero, workingArea: screen)
        let begin = try coordinator.beginEdit(original: .defaults, targets: none)
        #expect(!begin.canSave && begin.highlightBounds == nil && begin.resolvedCenter == nil)
    }

    @Test func manualCapsuleRectStaysOnScreen() throws {
        let size = CGSize(width: 300, height: 40)
        // Centred on the point when there is room.
        #expect(ManualLayout.capsuleRect(center: CGPoint(x: 600, y: 400), size: size, workingArea: screen)
                == CGRect(x: 450, y: 380, width: 300, height: 40))
        // Pushed back inside at each edge; the ring's rise stays on screen too.
        #expect(ManualLayout.capsuleRect(center: CGPoint(x: 1900, y: 1070), size: size, workingArea: screen)
                == CGRect(x: 1620, y: 1040, width: 300, height: 40))
        #expect(ManualLayout.capsuleRect(center: CGPoint(x: 10, y: 10), size: size, rise: 50, workingArea: screen)
                == CGRect(x: 0, y: 50, width: 300, height: 40))
        // Larger than the working area: hidden.
        #expect(ManualLayout.capsuleRect(center: .zero, size: CGSize(width: 2000, height: 40), workingArea: screen) == nil)
    }

    @Test func listOpensAtTheSetScale() throws {
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 752)
        let capsule = CGRect(x: 1000, y: 18, width: 150, height: 35)
        let fit = try #require(ListFit.place(capsule: capsule, screen: screen, rows: 4, up: true, scale: 80,
                                             width: { 600 * CGFloat($0) / 100 }))
        #expect(fit.scale == 80 && fit.frame.width == 480 && fit.rowHeight == 24 && !fit.capsuleHidden)
        // Out-of-range settings are clamped like OverlayScalePercent.
        let big = try #require(ListFit.place(capsule: capsule, screen: screen, rows: 4, up: true, scale: 400, width: { CGFloat($0) * 2 }))
        #expect(big.scale == 130)
    }
}
