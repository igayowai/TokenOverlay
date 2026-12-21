import AppKit
import UserNotifications
import CodexTokenCore

/// The Windows tray balloons (NotifyIcon.ShowBalloonTip) as macOS notifications. Permission is asked once, at the
/// first start that can ask; when notifications are off (or the binary runs outside its .app, where the
/// notification centre is not available) the same text shows in a small panel under the menu bar for the balloon's
/// time. A notice may carry a click action (Windows: the cache warning opens the cache sessions).
final class NoticeCenter: NSObject, UNUserNotificationCenterDelegate {
    private static let actionTTL: TimeInterval = 3600
    private static let maxActions = 50
    private var actions: [String: (at: Date, action: () -> Void)] = [:]
    private var panel: NoticePanel?

    /// Only an app bundle has a notification centre; `UNUserNotificationCenter.current()` traps without one.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil
    }

    func prepare() {
        guard let center else { return }
        center.delegate = self
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                DiagnosticLog.info("notice", granted ? "notifications allowed" : "notifications not allowed")
            }
        }
    }

    /// "authorized", "denied", "not asked", "no app bundle" (bug report summary).
    func status(_ done: @escaping (String) -> Void) {
        guard let center else { done("no app bundle"); return }
        center.getNotificationSettings { settings in
            let text: String
            switch settings.authorizationStatus {
            case .authorized, .provisional: text = settings.alertSetting == .enabled ? "authorized" : "authorized, banners off"
            case .denied: text = "denied"
            case .notDetermined: text = "not asked"
            @unknown default: text = "unknown"
            }
            DispatchQueue.main.async { done(text) }
        }
    }

    /// Shows one notice. `seconds` is the balloon's time on Windows (the fallback panel's time here).
    func show(_ title: String, _ text: String, seconds: TimeInterval = 5, warning: Bool = false, onClick: (() -> Void)? = nil) {
        guard let center else { DispatchQueue.main.async { self.showPanel(title, text, seconds: seconds, onClick: onClick) }; return }
        center.getNotificationSettings { [weak self] settings in
            guard let self else { return }
            let allowed = [.authorized, .provisional].contains(settings.authorizationStatus) && settings.alertSetting == .enabled
            guard allowed else {
                DispatchQueue.main.async { self.showPanel(title, text, seconds: seconds, onClick: onClick) }
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = text
            if warning { content.sound = .default }
            let id = UUID().uuidString
            if let onClick {
                DispatchQueue.main.async {
                    let now = Date()
                    self.pruneActions(now: now)
                    self.actions[id] = (at: now, action: onClick)
                    self.pruneActions(now: now)
                }
            }
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { error in
                guard error != nil else { return }
                DispatchQueue.main.async {
                    self.actions.removeValue(forKey: id)
                    self.showPanel(title, text, seconds: seconds, onClick: onClick)
                }
            }
        }
    }

    private func showPanel(_ title: String, _ text: String, seconds: TimeInterval, onClick: (() -> Void)?) {
        panel?.close()
        let shown = NoticePanel(title: title, text: text) { [weak self] in
            onClick?()
            self?.panel?.close()
            self?.panel = nil
        }
        panel = shown
        shown.present(for: seconds)
    }

    // MARK: UNUserNotificationCenterDelegate

    /// The app counts as "in front" while its menu is open: show the banner anyway.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    private func pruneActions(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.actionTTL)
        actions = actions.filter { $0.value.at >= cutoff }
        if actions.count > Self.maxActions {
            let overflow = actions.count - Self.maxActions
            for (key, _) in actions.sorted(by: { $0.value.at < $1.value.at }).prefix(overflow) {
                actions.removeValue(forKey: key)
            }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.identifier
        DispatchQueue.main.async {
            self.actions.removeValue(forKey: id)?.action()
            completionHandler()
        }
    }
}

/// The balloon stand-in: a small rounded panel at the top right of the main screen, under the menu bar. It never
/// takes focus; a click runs the notice's action and closes it.
private final class NoticePanel: NSPanel {
    private let onClick: () -> Void
    private var timer: Timer?

    init(title: String, text: String, onClick: @escaping () -> Void) {
        self.onClick = onClick
        let width: CGFloat = 340
        let titleField = NSTextField(labelWithString: title)
        titleField.font = .boldSystemFont(ofSize: 13)
        let body = NSTextField(wrappingLabelWithString: text)
        body.font = .systemFont(ofSize: 12)
        body.preferredMaxLayoutWidth = width - 28
        let stack = NSStackView(views: [titleField, body])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        let height = stack.fittingSize.height
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        effect.material = .popover
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 10
        effect.layer?.masksToBounds = true
        stack.frame = effect.bounds
        stack.autoresizingMask = [.width, .height]
        effect.addSubview(stack)
        contentView = effect
    }

    func present(for seconds: TimeInterval) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let area = screen.visibleFrame
        setFrameOrigin(NSPoint(x: area.maxX - frame.width - 12, y: area.maxY - frame.height - 8))
        orderFrontRegardless()
        timer = Timer.scheduledTimer(withTimeInterval: max(seconds, 3), repeats: false) { [weak self] _ in self?.close() }
    }

    override func mouseDown(with event: NSEvent) { onClick() }

    override func close() {
        timer?.invalidate()
        timer = nil
        super.close()
    }
}
