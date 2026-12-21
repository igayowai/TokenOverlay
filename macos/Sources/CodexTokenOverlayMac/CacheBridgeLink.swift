import AppKit
import Foundation
import os
import CodexTokenCore

/// The Claude cache group in the app (Windows OverlayContext: _cacheWatch, OnCacheWarned, _cachePings, the plugin switch
/// in OverlayContext.Menu.cs): the lapse watch (first scan after 30 s, then every minute), the turn-end scan (every 5 s),
/// the lapse notice, the plugin switch and the session rows for the Ctrl list.
///
/// What may send a Claude request on the user's behalf, all through the plugin inside Claude Code, so nothing happens
/// unless the user switched the plugin on (off by default, after a confirmation):
/// - 핑 / 유지 / 압축 requests: only from `press`, called on a person's press of a button in the Ctrl list or the
///   "Claude 캐시 세션" window.
/// - turn-end compaction (`turnend-`) and one retry of a failed attempt (`retry-`): written only for a session whose
///   plugin report is fresh, as on Windows.
final class CacheBridgeLink: NSObject {

    let watch = ClaudeCacheWatch()
    let pings = ClaudeCachePings()
    private let queue = DispatchQueue(label: "TokenOverlay.cache", qos: .utility)
    private var timers: [DispatchSourceTimer] = []
    /// Used on `queue` only (titles for the rows and the notice).
    private let index = ClaudeSessionIndex()
    private let logger = Logger(subsystem: "TokenOverlay", category: "cache")
    private var modBusy = false
    private var lastScanAsked = Date.distantPast

    /// "캐시 만료 알림" (Windows CacheWarningEnabled, default on). Off stops notices; the scan still runs while some
    /// session's plugin reports, so a compaction it tried is checked and retried.
    /// Read from and written to settings.json by the app.
    var readWarning: () -> Bool = { true }
    var writeWarning: (Bool) -> Void = { _ in }
    /// Shows a notice (the app's NoticeCenter); the click action is the lapse notice's (opens the sessions window).
    var notice: (_ title: String, _ text: String, _ onClick: (() -> Void)?) -> Void = { _, _, _ in }
    private let lock = NSLock()
    private var warningMirror = true
    private var window: CacheSessionsWindow?
    var warningEnabled: Bool {
        get { readWarning() }
        set {
            writeWarning(newValue)
            lock.withLock { warningMirror = newValue }
        }
    }
    private var warningOn: Bool { lock.withLock { warningMirror } }

    override init() {
        super.init()
        watch.onLog = { [logger] line in logger.info("\(line, privacy: .public)") }
        pings.onLog = watch.onLog
    }

    func start() {
        lock.withLock { warningMirror = readWarning() }
        timers = [
            timer(first: 30, every: 60) { [weak self] in self?.scan(force: false) },
            timer(first: ClaudeCacheWatch.turnEndEvery, every: ClaudeCacheWatch.turnEndEvery) { [weak self] in self?.turnEnds() },
        ]
        // An overlay update reaches new sessions: while the plugin is on, the registered copy follows the app's.
        queue.async { [weak self] in self?.refreshInstalledCopy() }
    }

    func stop() {
        timers.forEach { $0.cancel() }
        timers = []
    }

    private func timer(first: TimeInterval, every: TimeInterval, _ work: @escaping () -> Void) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + first, repeating: every, leeway: .milliseconds(Int(every * 100)))
        timer.setEventHandler { autoreleasepool { work() } }
        timer.resume()
        return timer
    }

    // MARK: scans (on `queue`)

    private func scan(force: Bool) {
        let now = Date()
        let warn = warningOn
        guard warn || force || ClaudeCacheWatch.partnerRunning(now: now) else { return }
        let due = watch.check(now: now, root: ClaudeSessionIndex.defaultProjectsRoot, titleOf: { [index] in index.title(of: $0) })
        guard warn, !due.isEmpty else { return }
        logger.info("lapse notice for \(due.count) session(s)")
        let notice = ClaudeCacheWatch.notice(due)
        // A click on it opens "Claude 캐시 세션" (Windows BalloonTipClicked → ShowCachePing).
        DispatchQueue.main.async { [weak self] in
            self?.notice(notice.title, notice.text) { [weak self] in self?.showSessions() }
        }
    }

    private func turnEnds() {
        watch.turnEnds(now: Date(), root: ClaudeSessionIndex.defaultProjectsRoot)
    }

    /// A fresh scan off the main thread (Windows ScanNow from the window every 3 s, the Ctrl list at most every 20 s).
    /// `then` runs on the main thread once it is done (at once when none was due).
    func scanNow(atMostEvery: TimeInterval = 20, then: (() -> Void)? = nil) {
        let now = Date()
        guard now.timeIntervalSince(lastScanAsked) >= atMostEvery else {
            if let then { DispatchQueue.main.async(execute: then) }
            return
        }
        lastScanAsked = now
        queue.async { [weak self] in
            autoreleasepool {
                self?.scan(force: true)
            }
            if let then { DispatchQueue.main.async(execute: then) }
        }
    }

    // MARK: Ctrl list rows and the window (F4)

    /// The "Claude 캐시 세션" rows for the Ctrl list while Claude is in front (Windows SessionsFor + RefreshSessionRows):
    /// nil when the plugin runs in no session on this Mac (the list keeps the recent turns); empty means "핑할 세션 없음"
    /// (ClaudeCachePings.noneText). Asks for a fresh scan at most every 20 s. Main thread.
    func sessionRows(now: Date = Date()) -> [ClaudeCacheSessionRow]? {
        scanNow()
        guard ClaudeCacheWatch.partnerRunning(now: now) else { return nil }
        return pings.rows(watch.sessions, now: now)
    }

    /// A row button (Windows HandlePingClicked / HandleKeepClicked / HandleCompactClicked; CachePingForm Ping / Keep /
    /// Compact): writes the request the session's plugin picks up (압축 only on its second press within 5 s).
    /// `keepOn`: 유지 is being switched on. A file error is logged and thrown (the window says it; the Ctrl list only
    /// logs it, as on Windows). Main thread.
    func press(_ id: String, _ button: SessionButton, keepOn: Bool) throws {
        do {
            switch button {
            case .ping: try pings.ask(id, now: Date())
            case .keep: try pings.keep(id, on: keepOn, now: Date())
            case .compact: try pings.compact(id, now: Date())
            }
        } catch {
            logger.info("\(button.title, privacy: .public) request not written: \(String(describing: type(of: error)), privacy: .public)")
            throw error
        }
    }

    /// "Claude 캐시 세션" (Windows ShowCachePing): an open window is brought forward. Main thread.
    @objc func showSessions() {
        if let window { window.reveal(); return }
        let shown = CacheSessionsWindow()
        shown.rows = { [weak self] in
            guard let self else { return [] }
            return pings.rows(watch.sessions, now: Date())
        }
        shown.scan = { [weak self] done in self?.scanNow(atMostEvery: 2.5, then: done) }
        shown.press = { [weak self] id, button, on in try self?.press(id, button, keepOn: on) }
        shown.onClose = { [weak self] in self?.window = nil }
        window = shown
        shown.reveal()
    }

    // MARK: notice

    /// The plugin switch's results: plain notices (no click action, as on Windows).
    private func notify(title: String, text: String) { notice(title, text, nil) }

    // MARK: menu (Windows OverlayContext.Menu.cs: 캐시 만료 알림, Claude Code 확장 (핑·자동 압축))

    func addMenuItems(to menu: NSMenu) {
        let warning = NSMenuItem(title: "캐시 만료 알림", action: #selector(toggleWarning), keyEquivalent: "")
        warning.target = self
        warning.state = warningEnabled ? .on : .off
        warning.toolTip = "압축 안 한 Claude 세션의 컨텍스트가 \(ClaudeCacheWatch.largeContext / 1000)K 이상인데 캐시가 \(Int(ClaudeCacheWatch.warnMinutes))분 안에 만료되면 알림"
        menu.addItem(warning)

        let sessions = NSMenuItem(title: CacheSessionsWindow.title + "…", action: #selector(showSessions), keyEquivalent: "")
        sessions.target = self
        sessions.toolTip = "캐시가 살아 있는 큰 세션 목록 · 골라서 핑"
        menu.addItem(sessions)

        let state = ClaudeModSetup.status(cli: ClaudeModSetup.findCLI())
        let mod = NSMenuItem(title: "Claude Code 확장 (핑·자동 압축)", action: #selector(toggleMod), keyEquivalent: "")
        mod.target = self
        mod.isEnabled = !modBusy && state != .noClaudeCode
        mod.state = state == .on ? .on : .off
        mod.toolTip = switch state {
        case .noClaudeCode: "Claude 앱에 포함된 Claude Code를 찾지 못했음 · Claude 데스크톱 앱의 Code 탭을 한 번 연 뒤 다시"
        case .otherFolder: "다른 폴더의 확장이 켜져 있음 · 누르면 이 오버레이에 든 확장으로 바꿈"
        case .on: "켜져 있음 · 오버레이가 업데이트되면 확장도 같이 바뀜 · 누르면 끔"
        case .off: "핑 버튼과 만료 5분 전 자동 압축은 Claude Code 안의 확장이 함 · 누르면 켬"
        }
        menu.addItem(mod)
    }

    @objc private func toggleWarning() { warningEnabled.toggle() }

    /// Only on this click, after the confirmation when switching on: runs `claude plugin marketplace add <folder>` and
    /// `claude plugin install tokenoverlay-cache@tokenoverlay` (off: `plugin uninstall`, `plugin marketplace remove`).
    @objc private func toggleMod() {
        guard !modBusy, let cli = ClaudeModSetup.findCLI() else { return }
        let enable = ClaudeModSetup.status(cli: cli) != .on
        if enable {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Claude Code에 TokenOverlay 확장을 켤까?"
            alert.informativeText = "· 오버레이에서 누른 세션에 캐시 유지 핑을 보냄 (대화에는 안 남음)\n"
                + "· 압축 안 한 \(ClaudeCacheWatch.largeContext / 1000)K 이상 세션을 캐시 만료 5분 전에 자동으로 압축함\n\n"
                + "확장은 Claude Code 안에서 내 계정 권한으로 돌고, Claude 설정(~/.claude/settings.json)에 등록됨. "
                + "새로 여는 세션부터 적용되고, 이미 열린 세션은 다시 열거나 /reload-plugins 해야 함. 끄면 등록이 지워짐."
            alert.addButton(withTitle: "확인")
            alert.addButton(withTitle: "취소")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        modBusy = true
        queue.async { [weak self] in
            guard let self else { return }
            var failed: String?
            if enable {
                do { try self.stageInstalledCopy() } catch { failed = ClaudeModSetup.missingFiles }
            }
            if failed == nil {
                failed = ClaudeModSetup.set(enabled: enable, cli: cli, log: { [logger] in logger.info("\($0, privacy: .public)") })
            }
            self.logger.info("\(enable ? "switched on" : "switched off", privacy: .public)\(failed == nil ? "" : " · failed", privacy: .public)")
            DispatchQueue.main.async {
                self.modBusy = false
                if let failed {
                    self.notify(title: "TokenOverlay", text: "Claude Code 확장을 바꾸지 못했음: " + failed)
                } else {
                    self.notify(title: "TokenOverlay", text: enable
                        ? "Claude Code 확장 켜짐 · 새로 여는 세션부터 (열린 세션은 /reload-plugins)" : "Claude Code 확장 꺼짐")
                }
            }
        }
    }

    /// Runs plugin removal on the same serial queue as `toggleMod` so an in-flight install/toggle finishes before
    /// uninstalling. Calls `done(failedMessage)` on the main thread.
    func uninstallForRemoval(done: @escaping (String?) -> Void) {
        modBusy = true
        queue.async { [weak self, logger] in
            let failed = ClaudeModSetup.uninstall(log: { logger.info("\($0, privacy: .public)") })
            DispatchQueue.main.async {
                self?.modBusy = false
                done(failed)
            }
        }
    }

    /// Copies the app's plugin to the registered folder and makes sure the bridge folder exists. Throws when the app
    /// carries no plugin (a debug run) or a file cannot be written.
    private func stageInstalledCopy() throws {
        guard let source = ClaudeModSetup.bundledFolder() else { throw CocoaError(.fileNoSuchFile) }
        if try ClaudeModSetup.stage(from: source, to: ClaudeModSetup.installedFolder) { logger.info("claude mod copy updated") }
        try FileManager.default.createDirectory(at: ClaudeCacheBridge.defaultFolder, withIntermediateDirectories: true)
    }

    /// At launch: only while this overlay's registration is on, bring its copy up to the app's build.
    private func refreshInstalledCopy() {
        guard ClaudeModSetup.status(cli: ClaudeModSetup.findCLI()) == .on else { return }
        do { try stageInstalledCopy() } catch { logger.info("claude mod copy not updated") }
    }
}
