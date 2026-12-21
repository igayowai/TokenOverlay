import CoreGraphics

// The capsule's manual position and size (Windows ManualAttachment.cs, OverlayEditPolicies.cs and the capsule part of
// OverlayLayout.CalculateManual). Rectangles and points are global top-left coordinates with y growing downward, as
// CGWindowList gives window bounds and as Windows screens are; offsets are points (Windows DIPs: 1 DIP = 1 pt, so a
// Mac caller keeps the default dpi 96). One attachment and one scale are shared by every app, as on Windows: the
// capsule keeps the same spot relative to whichever host window (or Claude split-view pane) it sits on.

/// The eight points of the host window an attachment is measured from (enum order = tie order).
public enum AttachmentReferencePoint: Int, CaseIterable, Sendable {
    case topLeft, topCenter, topRight, leftCenter, rightCenter, bottomLeft, bottomCenter, bottomRight
}

/// The capsule's centre as an offset from one reference point of the host (Windows WindowAttachment).
public struct WindowAttachment: Equatable, Sendable {
    public var referencePoint: AttachmentReferencePoint
    /// OffsetXDip / OffsetYDip: points, y positive downward.
    public var offsetX: Double
    public var offsetY: Double

    public init(_ referencePoint: AttachmentReferencePoint, _ offsetX: Double, _ offsetY: Double) {
        self.referencePoint = referencePoint
        self.offsetX = offsetX
        self.offsetY = offsetY
    }
}

/// The saved settings ManualPlacementEnabled, MainAttachment and OverlayScalePercent.
public struct ManualPlacementSnapshot: Equatable, Sendable {
    public var enabled: Bool
    public var mainAttachment: WindowAttachment
    public var scalePercent: Int

    public init(enabled: Bool, mainAttachment: WindowAttachment, scalePercent: Int) {
        self.enabled = enabled
        self.mainAttachment = mainAttachment
        self.scalePercent = scalePercent
    }

    /// Windows OverlaySettings defaults: anchors in use, default attachment, 100 %.
    public static let defaults = ManualPlacementSnapshot(enabled: false, mainAttachment: ManualAttachmentRules.defaultMainAttachment,
                                                         scalePercent: ManualAttachmentRules.defaultScalePercent)
}

public enum ManualAttachmentRules {
    public static let minimumScalePercent = 60
    public static let maximumScalePercent = 130
    public static let defaultScalePercent = 100
    public static let maximumAbsoluteOffset = 4096.0
    public static let defaultMainAttachment = WindowAttachment(.topRight, -344, 24)

    public static func sanitizeScale(_ value: Int?) -> Int {
        min(max(value ?? defaultScalePercent, minimumScalePercent), maximumScalePercent)
    }

    public static func sanitizeMain(_ value: WindowAttachment?) -> WindowAttachment {
        trySanitize(value) ?? defaultMainAttachment
    }

    /// Nil unless both offsets are finite and within ±4096.
    public static func trySanitize(_ value: WindowAttachment?) -> WindowAttachment? {
        guard let value, value.offsetX.isFinite, value.offsetY.isFinite,
              abs(value.offsetX) <= maximumAbsoluteOffset, abs(value.offsetY) <= maximumAbsoluteOffset else { return nil }
        return value
    }

    /// OverlaySettings.DeserializeAttachment: the stored reference point is an int; an unknown one is no attachment.
    public static func attachment(referencePoint: Int?, offsetX: Double?, offsetY: Double?) -> WindowAttachment? {
        guard let raw = referencePoint, let point = AttachmentReferencePoint(rawValue: raw),
              let offsetX, let offsetY else { return nil }
        return trySanitize(WindowAttachment(point, offsetX, offsetY))
    }

    /// The snapshot with each part sanitized (ManualAttachmentCoordinator.SanitizeSnapshot).
    public static func sanitize(_ snapshot: ManualPlacementSnapshot) -> ManualPlacementSnapshot {
        ManualPlacementSnapshot(enabled: snapshot.enabled, mainAttachment: sanitizeMain(snapshot.mainAttachment),
                                scalePercent: sanitizeScale(snapshot.scalePercent))
    }
}

public enum ManualAttachmentError: Error, Equatable {
    case emptyTarget, zeroDpi, notEditing, alreadyEditing, cannotSave
}

public enum ManualAttachmentCalculator {
    public static func selectReferencePoint(_ target: CGRect, center: CGPoint) throws -> AttachmentReferencePoint {
        try validate(target)
        var best = AttachmentReferencePoint.topLeft
        var bestDistance = CGFloat.greatestFiniteMagnitude
        // Strictly nearer only: a tie keeps the earlier point (enum order).
        for kind in AttachmentReferencePoint.allCases {
            let point = referencePosition(target, kind)
            let distance = (point.x - center.x) * (point.x - center.x) + (point.y - center.y) * (point.y - center.y)
            if distance < bestDistance { (best, bestDistance) = (kind, distance) }
        }
        return best
    }

    public static func capture(_ target: CGRect, center: CGPoint, dpi: Double = 96) throws -> WindowAttachment {
        try validate(target, dpi: dpi)
        let kind = try selectReferencePoint(target, center: center)
        let point = referencePosition(target, kind)
        return WindowAttachment(kind, Double(center.x - point.x) * 96 / dpi, Double(center.y - point.y) * 96 / dpi)
    }

    public static func resolveCenter(_ target: CGRect, attachment: WindowAttachment, dpi: Double = 96) throws -> CGPoint {
        try validate(target, dpi: dpi)
        let point = referencePosition(target, attachment.referencePoint)
        let x = (attachment.offsetX * dpi / 96).rounded(.toNearestOrAwayFromZero)
        let y = (attachment.offsetY * dpi / 96).rounded(.toNearestOrAwayFromZero)
        return CGPoint(x: point.x + x, y: point.y + y)
    }

    /// The host is a valid target when the cursor is inside it and the window under the cursor is the host itself.
    public static func selectTarget(host: CGRect, cursor: CGPoint, hostSurfaceHit: Bool) -> CGRect? {
        hostSurfaceHit && !host.isEmpty && host.contains(cursor) ? host : nil
    }

    /// Dragging the handle: the start scale times the larger of the width and height growth, kept within 60–130 %.
    public static func calculateScale(startSize: CGSize, startScalePercent: Int, deltaX: CGFloat, deltaY: CGFloat) -> Int {
        let start = ManualAttachmentRules.sanitizeScale(startScalePercent)
        guard startSize.width > 0, startSize.height > 0 else { return start }
        let widthRatio = max(0, (startSize.width + deltaX) / startSize.width)
        let heightRatio = max(0, (startSize.height + deltaY) / startSize.height)
        let desired = (Double(start) * Double(max(widthRatio, heightRatio))).rounded(.toNearestOrAwayFromZero)
        return ManualAttachmentRules.sanitizeScale(Int(desired))
    }

    /// The reference point's position (centres use whole-point halves, as Windows' integer division).
    public static func referencePosition(_ target: CGRect, _ kind: AttachmentReferencePoint) -> CGPoint {
        let centerX = target.minX + (target.width / 2).rounded(.down)
        let centerY = target.minY + (target.height / 2).rounded(.down)
        switch kind {
        case .topLeft: return CGPoint(x: target.minX, y: target.minY)
        case .topCenter: return CGPoint(x: centerX, y: target.minY)
        case .topRight: return CGPoint(x: target.maxX, y: target.minY)
        case .leftCenter: return CGPoint(x: target.minX, y: centerY)
        case .rightCenter: return CGPoint(x: target.maxX, y: centerY)
        case .bottomLeft: return CGPoint(x: target.minX, y: target.maxY)
        case .bottomCenter: return CGPoint(x: centerX, y: target.maxY)
        case .bottomRight: return CGPoint(x: target.maxX, y: target.maxY)
        }
    }

    private static func validate(_ target: CGRect, dpi: Double = 96) throws {
        if target.isEmpty || target.isNull { throw ManualAttachmentError.emptyTarget }
        if dpi == 0 { throw ManualAttachmentError.zeroDpi }
    }
}

/// Where the manual capsule goes (OverlayLayout.CalculateManual, collapsed part): centred on the resolved point, kept
/// inside the working area. `rise` is the ring module standing above the capsule, kept on screen too. Nil when the
/// capsule is larger than the working area (hidden for space).
public enum ManualLayout {
    public static func capsuleRect(center: CGPoint, size: CGSize, rise: CGFloat = 0, workingArea: CGRect) -> CGRect? {
        guard size.width <= workingArea.width, size.height + rise <= workingArea.height else { return nil }
        let x = min(max(center.x - size.width / 2, workingArea.minX), workingArea.maxX - size.width)
        let y = min(max(center.y - size.height / 2, workingArea.minY + rise), workingArea.maxY - size.height)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }
}

/// The edit in progress: the saved snapshot and the draft (Windows ManualPlacementEditState).
public struct ManualPlacementEditState: Sendable {
    private var original: ManualPlacementSnapshot?
    private var draftValue: ManualPlacementSnapshot?

    public init() {}

    public var isActive: Bool { draftValue != nil }

    public func draft() throws -> ManualPlacementSnapshot {
        guard let draftValue else { throw ManualAttachmentError.notEditing }
        return draftValue
    }

    public mutating func begin(_ snapshot: ManualPlacementSnapshot) throws {
        if isActive { throw ManualAttachmentError.alreadyEditing }
        original = snapshot
        draftValue = snapshot
    }

    public mutating func applyAttachment(_ attachment: WindowAttachment) throws {
        var next = try draft()
        next.mainAttachment = attachment
        draftValue = next
    }

    public mutating func applyScale(_ scalePercent: Int) throws {
        var next = try draft()
        next.scalePercent = ManualAttachmentRules.sanitizeScale(scalePercent)
        draftValue = next
    }

    public mutating func applyEnabled(_ enabled: Bool) throws {
        var next = try draft()
        next.enabled = enabled
        draftValue = next
    }

    public mutating func commit() throws -> ManualPlacementSnapshot {
        let committed = try draft()
        end()
        return committed
    }

    public mutating func cancel() throws -> ManualPlacementSnapshot {
        _ = try draft()
        guard let original else { throw ManualAttachmentError.notEditing }
        end()
        return original
    }

    private mutating func end() {
        original = nil
        draftValue = nil
    }
}

/// The host the capsule is attached to (Windows AttachmentTargetBounds).
public struct AttachmentTargetBounds: Equatable, Sendable {
    public var mainHandle: UInt32
    public var mainBounds: CGRect
    public var workingArea: CGRect
    public var dpi: Double

    public init(mainHandle: UInt32, mainBounds: CGRect, workingArea: CGRect, dpi: Double = 96) {
        self.mainHandle = mainHandle
        self.mainBounds = mainBounds
        self.workingArea = workingArea
        self.dpi = dpi
    }
}

/// What the overlay does after a step of the edit (Windows ManualAttachmentTransition).
public struct ManualAttachmentTransition: Equatable, Sendable {
    public var draft: ManualPlacementSnapshot
    public var isEditing: Bool
    public var canSave: Bool
    public var requiresPersist: Bool
    /// The host to ring while the capsule is over it.
    public var highlightBounds: CGRect?
    /// Where to centre the capsule; nil = leave it where the pointer put it.
    public var resolvedCenter: CGPoint?
}

/// The edit's steps (Windows ManualAttachmentCoordinator): begin, preview and complete moves and resizes, save, cancel.
public final class ManualAttachmentCoordinator {
    private var editState = ManualPlacementEditState()
    private var canSaveValue = false
    private var gesturePreviewActive = false

    public init() {}

    public var isEditing: Bool { editState.isActive }
    public var draft: ManualPlacementSnapshot? { try? editState.draft() }
    public var canSave: Bool { isEditing && canSaveValue }
    public var shouldApplyStaticDraft: Bool { isEditing && !gesturePreviewActive }
    public var shouldShowStaticHighlight: Bool { shouldApplyStaticDraft && canSave }

    public func beginEdit(original: ManualPlacementSnapshot, targets: AttachmentTargetBounds) throws -> ManualAttachmentTransition {
        gesturePreviewActive = false
        try editState.begin(ManualAttachmentRules.sanitize(original))
        try editState.applyEnabled(true)
        let target = Self.mainTarget(targets)
        canSaveValue = target != nil
        let draft = try editState.draft()
        return transition(draft, requiresPersist: false, highlight: target, center: Self.resolveCenter(draft, targets: targets))
    }

    public func beginGesturePreview() throws {
        _ = try editState.draft()
        gesturePreviewActive = true
    }

    public func endGesturePreview() throws {
        _ = try editState.draft()
        gesturePreviewActive = false
    }

    public func previewMove(targets: AttachmentTargetBounds, cursor: CGPoint, capsuleCenter: CGPoint,
                            hostSurfaceHit: Bool) throws -> ManualAttachmentTransition {
        let draft = try editState.draft()
        let hit = ManualAttachmentCalculator.selectTarget(host: targets.mainBounds, cursor: cursor, hostSurfaceHit: hostSurfaceHit)
        canSaveValue = hit != nil
        return transition(draft, requiresPersist: false, highlight: hit,
                          center: hit == nil ? Self.resolveCenter(draft, targets: targets) : capsuleCenter)
    }

    public func completeMove(targets: AttachmentTargetBounds, cursor: CGPoint, capsuleCenter: CGPoint,
                             hostSurfaceHit: Bool) throws -> ManualAttachmentTransition {
        let draft = try editState.draft()
        guard let hit = ManualAttachmentCalculator.selectTarget(host: targets.mainBounds, cursor: cursor, hostSurfaceHit: hostSurfaceHit) else {
            canSaveValue = false
            return transition(draft, requiresPersist: false, highlight: nil, center: Self.resolveCenter(draft, targets: targets))
        }
        try editState.applyAttachment(try ManualAttachmentCalculator.capture(hit, center: capsuleCenter, dpi: targets.dpi))
        try editState.applyEnabled(true)
        canSaveValue = true
        let next = try editState.draft()
        return transition(next, requiresPersist: false, highlight: hit,
                          center: try ManualAttachmentCalculator.resolveCenter(hit, attachment: next.mainAttachment, dpi: targets.dpi))
    }

    /// The handle dragged: the capsule's top-left stays, its size follows the scale. `capsuleSize` gives the capsule's
    /// size at a scale (Windows uses the fixed collapsed size; the Mac capsule is measured to its content).
    public func previewResize(targets: AttachmentTargetBounds, fixedTopLeft: CGPoint, scalePercent: Int,
                              capsuleSize: (Int) -> CGSize) throws -> ManualAttachmentTransition {
        let draft = try editState.draft()
        guard let target = Self.mainTarget(targets), targets.dpi != 0 else {
            canSaveValue = false
            return transition(draft, requiresPersist: false, highlight: nil, center: nil)
        }
        let scale = ManualAttachmentRules.sanitizeScale(scalePercent)
        let size = capsuleSize(scale)
        let center = CGPoint(x: fixedTopLeft.x + size.width / 2, y: fixedTopLeft.y + size.height / 2)
        try editState.applyScale(scale)
        try editState.applyAttachment(try ManualAttachmentCalculator.capture(target, center: center, dpi: targets.dpi))
        try editState.applyEnabled(true)
        canSaveValue = true
        return transition(try editState.draft(), requiresPersist: false, highlight: target, center: center)
    }

    public func commit() throws -> ManualAttachmentTransition {
        guard canSave else { throw ManualAttachmentError.cannotSave }
        var committed = try editState.commit()
        committed.enabled = true
        canSaveValue = false
        gesturePreviewActive = false
        return transition(committed, requiresPersist: true, highlight: nil, center: nil)
    }

    public func cancel() throws -> ManualAttachmentTransition {
        let cancelled = try editState.cancel()
        canSaveValue = false
        gesturePreviewActive = false
        return transition(cancelled, requiresPersist: false, highlight: nil, center: nil)
    }

    public static func resolveCenter(_ snapshot: ManualPlacementSnapshot, targets: AttachmentTargetBounds) -> CGPoint? {
        guard let target = mainTarget(targets), targets.dpi != 0 else { return nil }
        return try? ManualAttachmentCalculator.resolveCenter(target, attachment: snapshot.mainAttachment, dpi: targets.dpi)
    }

    /// OverlayEditPreviewLayoutPolicy: a move over a valid host follows the pointer; anything else is laid out again.
    public static func shouldApplyLayout(move: Bool, _ transition: ManualAttachmentTransition) -> Bool {
        !move || !transition.canSave
    }

    private static func mainTarget(_ targets: AttachmentTargetBounds) -> CGRect? {
        targets.mainBounds.isEmpty || targets.mainBounds.isNull ? nil : targets.mainBounds
    }

    private func transition(_ draft: ManualPlacementSnapshot, requiresPersist: Bool, highlight: CGRect?,
                            center: CGPoint?) -> ManualAttachmentTransition {
        ManualAttachmentTransition(draft: draft, isEditing: isEditing, canSave: canSave, requiresPersist: requiresPersist,
                                   highlightBounds: highlight, resolvedCenter: center)
    }
}
