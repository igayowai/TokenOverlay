import CoreGraphics
import Foundation

/// MenuDisplayRefresh.cs: Parsec switches the PC's screen between 4K 250 % and FHD 150 % while the overlay runs, and
/// a submenu measured before the switch showed its lines cut in half. The Mac menu is rebuilt each time it opens, so
/// what is kept here is the part that tells a screen change: each screen's frame and scale, noted at every change.
public final class DisplayWatch {
    private var seen: String?
    public init() {}

    /// "0,0 1512x982@2;1512,0 2560x1440@1"
    public static func key(_ screens: [(frame: CGRect, scale: CGFloat)]) -> String {
        screens.map { s in
            "\(Int(s.frame.minX)),\(Int(s.frame.minY)) \(Int(s.frame.width))x\(Int(s.frame.height))@\(s.scale == s.scale.rounded() ? String(Int(s.scale)) : String(Double(s.scale)))"
        }.joined(separator: ";")
    }

    /// True when the screens differ from the ones noted last; the first call only notes them.
    @discardableResult
    public func note(_ key: String) -> Bool {
        defer { seen = key }
        return seen != nil && seen != key
    }
}

/// The tray balloons' texts (Windows OverlayContext.Setup.cs, .Menu.cs), shown on the Mac as notifications.
public enum Notices {
    public static let appName = "TokenOverlay"
    public static let firstRunTitle = "TokenOverlay 첫 실행"
    /// First start, when the model-rate telemetry was switched on as well.
    public static let firstRunTelemetry = "자동 실행과 모델 속도 계측을 켰음. Codex와 Claude를 한 번 껐다 켜면 '모델' 줄이 나옴."
    /// A later start that connected an app whose telemetry was off.
    public static let telemetryReconnected = "모델 속도 계측을 다시 켰음. Codex와 Claude를 한 번 껐다 켜면 '모델' 줄이 나옴."
    public static let telemetryConflict = "기존 계측 설정이 있어 해당 앱은 바꾸지 않았음."
    public static func telemetryFailed(_ reason: String) -> String { "계측 설정을 변경하지 못했음: " + reason }
    public static func startupFailed(_ reason: String) -> String { "자동 실행 설정을 변경하지 못했음: " + reason }
    public static func uninstallFailed(_ reason: String) -> String { "해제하지 못했음: " + reason }
    public static func reportFailed(_ reason: String) -> String { "로그 파일을 만들지 못했음: " + reason }

    /// "{setting} 설정을 저장하지 못했음." — one per run (NotifySaveFailure).
    public static func saveFailed(_ what: String) -> String { "\(what) 설정을 저장하지 못했음." }
}

/// NotifySaveFailure: every failure goes to the log, only the first of a run becomes a notice.
public final class OnceGate {
    private var used = false
    private let lock = NSLock()
    public init() {}
    /// True the first time only.
    public func take() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if used { return false }
        used = true
        return true
    }
}

/// ScheduleFirstRunSetup, the decisions only: on the first start (no marker) auto-start is switched on unless it is
/// already on or the user turned it off in System Settings; later starts never switch it back on. The first-run
/// notice is shown only when telemetry was switched on too (Windows shows the balloon in that case).
public enum FirstRun {
    public enum LoginState: Equatable, Sendable { case enabled, notRegistered, requiresApproval, notFound }

    /// A never-registered app can read `.notFound` rather than `.notRegistered` (2026-12-05, ad-hoc signed install on
    /// macOS 27: the first run logged neither "on" nor an error, so the state was not `.notRegistered`; the menu's
    /// switch then registered it fine), so both count as "never registered".
    public static func shouldRegisterLogin(firstRun: Bool, state: LoginState) -> Bool {
        firstRun && (state == .notRegistered || state == .notFound)
    }

    /// The notice for this start, if any.
    public static func notice(firstRun: Bool, telemetryTurnedOn: Bool) -> (title: String, text: String)? {
        guard telemetryTurnedOn else { return nil }
        return firstRun ? (Notices.firstRunTitle, Notices.firstRunTelemetry) : (Notices.appName, Notices.telemetryReconnected)
    }

    /// An app was Off before and is On after (EnsureTelemetry's "다시 켰음").
    public static func telemetryTurnedOn(before: (claude: TelemetryLinkState?, codex: TelemetryLinkState?),
                                         after: (claude: TelemetryLinkState?, codex: TelemetryLinkState?)) -> Bool {
        (before.claude == .off && after.claude == .on) || (before.codex == .off && after.codex == .on)
    }
}
