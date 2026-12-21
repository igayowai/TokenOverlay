import AppKit
import ServiceManagement
import CodexTokenCore

/// Settings file, first start, login item, notices, diagnostics and the 설정 submenu (Windows OverlaySettings,
/// OverlayContext.Setup.cs, .Menu.cs BuildSettingsMenu, .Diagnostics.cs, StartupRegistration, MenuDisplayRefresh).
/// Kept apart from AppDelegate so the menu and launch code there only call in.
final class AppSetup: NSObject {
    private(set) var settings: OverlaySettings
    let settingsURL = OverlayFolders.settingsFile
    let notices = NoticeCenter()
    private let saveGate = OnceGate()
    private let displays = DisplayWatch()
    private var reportBusy = false
    private var uninstallBusy = false
    /// Serialized Claude Code plugin removal (wired to CacheBridgeLink.uninstallForRemoval by AppDelegate).
    var uninstallClaudeMod: (@escaping (String?) -> Void) -> Void = { done in
        DispatchQueue.global(qos: .userInitiated).async {
            let failed = ClaudeModSetup.uninstall(log: { DiagnosticLog.info("uninstall", $0) })
            DispatchQueue.main.async { done(failed) }
        }
    }
    /// The capsules' state for the bug report (AppDelegate fills it).
    var summaryLines: () -> [String] = { [] }

    override init() {
        let earlier = UserDefaults.standard.dictionaryRepresentation()
        let (settings, note) = OverlaySettings.loadForApp(OverlayFolders.settingsFile, userDefaults: earlier)
        self.settings = settings
        super.init()
        DiagnosticLog.info("start", "TokenOverlay \(UsageStore.version) · macOS \(ProcessInfo.processInfo.operatingSystemVersionString) · \(note)")
    }

    // MARK: settings

    /// Changes the settings and writes the file; a failed write gives one notice per run (NotifySaveFailure).
    func update(_ what: String, _ change: (inout OverlaySettings) -> Void) {
        change(&settings)
        if !settings.trySave(settingsURL) { notifyFailure(Notices.saveFailed(what)) }
    }

    func notifyFailure(_ message: String) {
        DiagnosticLog.error("notice", message)
        if saveGate.take() { notices.show(Notices.appName, message, seconds: 3, warning: true) }
    }

    // MARK: launch

    /// The first start after the .app was put in place (no marker yet) switches on the login item; later starts never
    /// switch it back on. Only the real app does this: a debug binary has no login item to register.
    private var isAppBundle: Bool { Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil }
    private(set) var firstRun = false

    func start() {
        displays.note(Self.screenKey())
        notices.prepare()
        guard isAppBundle else { return }
        let marker = OverlayFolders.firstRunMarker
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        do {
            try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(ISO8601DateFormatter().string(from: Date()).utf8).write(to: marker)
        } catch {
            DiagnosticLog.error("startup", "first-run marker not written: \(error.localizedDescription)")
            return
        }
        firstRun = true
        if FirstRun.shouldRegisterLogin(firstRun: true, state: Self.loginState()) {
            do {
                try SMAppService.mainApp.register()
                DiagnosticLog.info("startup", "first run: login item on")
            } catch {
                DiagnosticLog.error("startup", "first run: login item not registered: \(error.localizedDescription)")
            }
        }
    }

    /// After the start's telemetry check (TelemetryLink.ensure): the first-run or "다시 켰음" notice.
    func telemetryChecked(before: TelemetryLink.Outcome, after: TelemetryLink.Outcome) {
        let turnedOn = FirstRun.telemetryTurnedOn(before: (before.claude, before.codex), after: (after.claude, after.codex))
        DiagnosticLog.info("telemetry", "start: claude \(TelemetryLinkState.menuWord(after.claude)) · codex \(TelemetryLinkState.menuWord(after.codex))"
            + (turnedOn ? " · switched on" : "") + (after.problems.isEmpty ? "" : " · " + after.problems.joined(separator: " · ")))
        if let notice = FirstRun.notice(firstRun: firstRun, telemetryTurnedOn: turnedOn) {
            notices.show(notice.title, notice.text, seconds: 6)
        }
    }

    /// State lines for the log, written only when they change (LogPollState).
    func noteState(telemetryError: String?) {
        DiagnosticLog.change("telemetry", telemetryError ?? "listening")
    }

    // MARK: screens

    static func screenKey() -> String { DisplayWatch.key(NSScreen.screens.map { ($0.frame, $0.backingScaleFactor) }) }

    /// NSApplication.didChangeScreenParametersNotification: true when the screens' sizes or scales changed.
    func screensChanged() -> Bool {
        let key = Self.screenKey()
        guard displays.note(key) else { return false }
        DiagnosticLog.info("menu", "screens changed: \(key)")
        return true
    }

    // MARK: login item

    static func loginState() -> FirstRun.LoginState {
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notFound: return .notFound
        default: return .notRegistered
        }
    }

    // MARK: 설정 submenu

    /// 설정 ▸ in Windows order, for what the Mac has so far. `telemetryItem` is the status line AppDelegate keeps.
    /// `claudeLogin`: given only while no Claude Code login is stored (Windows shows "Claude 로그인…" only then).
    func settingsMenuItem(telemetryItem: NSMenuItem, claudeLogin: (() -> Void)? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: "설정", action: nil, keyEquivalent: "")
        let menu = NSMenu()
        menu.autoenablesItems = false

        let login = add(menu, "로그인 시 자동 실행", #selector(toggleLogin))
        switch Self.loginState() {
        case .enabled: login.state = .on
        case .requiresApproval:
            login.state = .mixed
            login.toolTip = "시스템 설정 → 일반 → 로그인 항목에서 꺼져 있음 · 누르면 그 화면을 엶"
        default: login.state = .off
        }
        menu.addItem(.separator())
        if TelemetryLink.isUninstalling || uninstallBusy {
            telemetryItem.isEnabled = false
        }
        menu.addItem(telemetryItem)
        if let claudeLogin {
            loginAction = claudeLogin
            add(menu, "Claude 로그인… (2분 갱신에 필요)", #selector(claudeLoginClicked))
        }
        menu.addItem(.separator())
        let uninstall = add(menu, "프로그램 삭제 준비 (계측·자동 실행·Claude Code 확장 해제 후 종료)", #selector(prepareUninstall))
        uninstall.isEnabled = !uninstallBusy
        menu.addItem(.separator())
        let report = add(menu, "버그 신고용 로그 만들기", #selector(makeReport))
        report.toolTip = "바탕화면에 zip 파일을 만듦 · 대화 내용·채팅 제목·로그인 정보는 들어가지 않음"
        report.isEnabled = !reportBusy
        item.submenu = menu
        return item
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    private var loginAction: (() -> Void)?
    @objc private func claudeLoginClicked() { loginAction?() }

    @objc private func toggleLogin() {
        let state = Self.loginState()
        if state == .requiresApproval { SMAppService.openSystemSettingsLoginItems(); return }
        do {
            if state == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
            DiagnosticLog.info("startup", state == .enabled ? "login item switched off" : "login item switched on")
        } catch {
            notifyFailure(Notices.startupFailed(error.localizedDescription) + " · 시스템 설정 → 일반 → 로그인 항목에서도 바꿀 수 있음")
        }
    }

    /// Windows "프로그램 삭제 준비": takes back the telemetry keys, the login item and this overlay's Claude Code
    /// plugin registration, then quits. Any failure stops before quitting and reports what remains.
    @objc private func prepareUninstall() {
        guard !uninstallBusy else { return }
        uninstallBusy = true
        TelemetryLink.beginUninstall()
        TelemetryLink.disconnectAsync { [weak self] outcome in
            guard let self else {
                TelemetryLink.endUninstall()
                return
            }
            if !outcome.problems.isEmpty {
                self.uninstallBusy = false
                TelemetryLink.endUninstall()
                DiagnosticLog.error("uninstall", outcome.problems.joined(separator: " · "))
                self.notices.show(Notices.appName, Notices.uninstallFailed(outcome.problems.joined(separator: ", ")), seconds: 6, warning: true)
                return
            }
            do {
                if Self.loginState() == .enabled { try SMAppService.mainApp.unregister() }
            } catch {
                self.uninstallBusy = false
                TelemetryLink.endUninstall()
                DiagnosticLog.error("uninstall", error.localizedDescription)
                self.notices.show(Notices.appName, Notices.uninstallFailed(error.localizedDescription), seconds: 6, warning: true)
                return
            }
            self.uninstallClaudeMod { [weak self] failed in
                guard let self else {
                    TelemetryLink.endUninstall()
                    return
                }
                self.uninstallBusy = false
                TelemetryLink.endUninstall()
                if let failed {
                    DiagnosticLog.error("uninstall", "claude mod not removed: \(failed)")
                    self.notices.show(Notices.appName,
                                      "계측·자동 실행은 해제했으나 Claude Code 확장을 해제하지 못했음: \(failed) · 다시 시도하거나 Claude Code에서 직접 해제하세요",
                                      seconds: 8, warning: true)
                    return
                }
                DiagnosticLog.info("uninstall", "auto-start, telemetry and claude mod links removed")
                NSApp.terminate(nil)
            }
        }
    }

    // MARK: bug report

    @objc private func makeReport() {
        guard !reportBusy else { return }
        reportBusy = true
        DiagnosticLog.info("report", "bug report requested")
        notices.status { [self] notifications in
            let summary = reportSummary(notifications: notifications)
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try DiagnosticLog.shared.createReport(summary: summary, destination: OverlayFolders.desktop) }
                DispatchQueue.main.async { [self] in
                    reportBusy = false
                    switch result {
                    case .success(let url): NSWorkspace.shared.activateFileViewerSelecting([url])
                    case .failure(let error):
                        DiagnosticLog.error("report", error.localizedDescription)
                        notices.show(Notices.appName, Notices.reportFailed(error.localizedDescription), seconds: 3, warning: true)
                    }
                }
            }
        }
    }

    /// Everything a bug report needs besides the logs; no titles, conversation text or login details (ReportSummary).
    private func reportSummary(notifications: String) -> String {
        var lines: [String] = []
        lines.append("TokenOverlay \(UsageStore.version)")
        let created = DateFormatter()
        created.locale = Locale(identifier: "en_US_POSIX")
        created.dateFormat = "yyyy-MM-dd HH:mm:ss ZZZZZ"
        lines.append("device \(DeviceIdentity.id) · created \(created.string(from: Date()))")
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        lines.append("macOS \(ProcessInfo.processInfo.operatingSystemVersionString) · \(arch)")
        for screen in NSScreen.screens {
            let f = screen.frame
            lines.append("screen \(Int(f.width))x\(Int(f.height)) at \(Int(f.minX)),\(Int(f.minY)) @\(screen.backingScaleFactor)x"
                + (screen == NSScreen.screens.first ? " (primary)" : ""))
        }
        let telemetry = TelemetryLink.status()
        lines.append("telemetry claude \(telemetry.claude?.rawValue ?? "unreadable") · codex \(telemetry.codex?.rawValue ?? "unreadable")"
            + " · receiver \(DiagnosticLog.shared.lastValue("telemetry") ?? "unknown")")
        lines.append("route \(DiagnosticLog.shared.lastValue("route") ?? "none")")
        lines.append("login item \(Self.loginState())")
        lines.append("notifications \(notifications)")
        lines.append("accessibility \(WindowTitles.trusted ? "allowed" : "not allowed")")
        lines.append(contentsOf: summaryLines())
        lines.append("settings " + settings.serialize())
        return lines.joined(separator: "\n") + "\n"
    }
}
