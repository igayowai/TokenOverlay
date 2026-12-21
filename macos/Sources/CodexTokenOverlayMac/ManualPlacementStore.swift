import Foundation
import CodexTokenCore

/// The manual position and size settings, under the Windows settings field names (OverlaySettings:
/// ManualPlacementEnabled, MainAttachment {ReferencePoint, OffsetXDip, OffsetYDip}, OverlayScalePercent), kept in
/// settings.json through the app's settings (AppDelegate sets `read` and `write` at launch).
enum ManualPlacementStore {
    static var read: () -> OverlaySettings = { OverlaySettings() }
    static var write: (_ change: (inout OverlaySettings) -> Void) -> Void = { _ in }

    /// The saved snapshot, sanitized as Windows loads it.
    static func load() -> ManualPlacementSnapshot {
        let settings = read()
        let stored = settings.mainAttachment
        let attachment = ManualAttachmentRules.attachment(referencePoint: stored.referencePoint, offsetX: stored.offsetXDip,
                                                          offsetY: stored.offsetYDip)
        return ManualPlacementSnapshot(enabled: settings.manualPlacementEnabled,
                                       mainAttachment: ManualAttachmentRules.sanitizeMain(attachment),
                                       scalePercent: ManualAttachmentRules.sanitizeScale(settings.overlayScalePercent))
    }

    static func save(_ snapshot: ManualPlacementSnapshot) {
        let attachment = ManualAttachmentRules.sanitizeMain(snapshot.mainAttachment)
        write {
            $0.manualPlacementEnabled = snapshot.enabled
            $0.mainAttachment = SettingsAttachment(referencePoint: attachment.referencePoint.rawValue,
                                                   offsetXDip: attachment.offsetX, offsetYDip: attachment.offsetY)
            $0.overlayScalePercent = ManualAttachmentRules.sanitizeScale(snapshot.scalePercent)
        }
    }

    /// Choosing an anchor in 배치 turns manual placement off (attachment and scale stay).
    static func turnOff() { write { $0.manualPlacementEnabled = false } }

    /// 기본 위치로 복원: manual placement on, the default attachment, 100 %.
    static func reset() {
        save(ManualPlacementSnapshot(enabled: true, mainAttachment: ManualAttachmentRules.defaultMainAttachment,
                                     scalePercent: ManualAttachmentRules.defaultScalePercent))
    }
}
