import AppKit
import CodexTokenCore
import Foundation

/// The week split by device for Claude's and Codex's Ctrl lists (Windows WeeklyUsageMonitor, CodexWeeklyMonitor,
/// DriveShareLink, AccountBook in OverlayContext): reads on a queue of its own, the Claude week every 30 s and the Codex
/// week every minute, the apps' accounts every 5 s; takes the usage readings the UsageStore made (it asks nothing
/// itself); keeps the footers ready for the list so the main thread never waits for a pass.
/// Writes: `<data>/weekly-usage.json`, `codex-weekly.json`, `accounts.json`; with the share on, this Mac's
/// `TokenOverlay/devices/<id>.claude.json` and `<id>.codex.json` in Google Drive (numbers only) and `group.json` when a
/// device joins or is sorted in the device manager.
final class WeeklyFeed: NSObject {
    /// The share switch and the picked folder live in settings.json (Windows DriveShareEnabled, default on, and
    /// DriveShareFolder); the app sets these before `start`.
    var readShare: () -> (enabled: Bool, folder: String?) = { (true, nil) }
    var writeShare: (_ enabled: Bool, _ folder: String?) -> Void = { _, _ in }
    /// Shows a notice (the app's NoticeCenter, Windows balloon).
    var notice: (_ title: String, _ text: String) -> Void = { _, _ in }
    static var dataFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("TokenOverlay", isDirectory: true)
    }

    let accounts: AccountBook
    let probe: AccountProbe
    let link: DriveShareLink
    let claude: WeeklyUsageMonitor
    let codex: CodexWeeklyMonitor
    private let queue = DispatchQueue(label: "TokenOverlay.weekly", qos: .utility)
    private var timer: Timer?
    private var lastClaude = Date.distantPast, lastCodex = Date.distantPast, lastAccounts = Date.distantPast
    private var busy = false
    private var pendingRefresh = false
    private var stopped = false
    private var didInitialMemoryTrim = false
    private var lastMemoryTrimAt = Date.distantPast
    /// Last known "mine" account keys observed on `queue`, used to isolate `apiSamples` when mine changes.
    private var lastClaudeMineKey: String?
    private var lastCodexMineKey: String?
    /// The footers as the list shows them, set on the main thread after each pass.
    private var footers: [HostApp: String] = [:]
    /// The Codex week as the last pass worked it out (logs and asked readings), for the menu-bar pill; main thread.
    private(set) var codexWeek: CodexWeek?
    var onChange: (() -> Void)?
    /// Called on the main thread when Claude or Codex switches accounts so UsageStore can re-read immediately.
    var onAccountChange: (() -> Void)?
    private var manager: DeviceManagerWindow?

    override init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let env = ProcessInfo.processInfo.environment
        let data = Self.dataFolder
        let device = DeviceIdentity.id(dataFolder: data), name = DeviceIdentity.name()
        accounts = AccountBook(path: data.appendingPathComponent("accounts.json"))
        lastClaudeMineKey = accounts.mineOf(AccountBook.claude)?.key
        lastCodexMineKey = accounts.mineOf(AccountBook.codex)?.key
        probe = AccountProbe.standard()
        let cloud = home.appendingPathComponent("Library/CloudStorage", isDirectory: true)
        link = DriveShareLink(detect: { DriveShare.detect(cloudStorage: cloud, device: device, name: name) },
                              enabled: true, folderOverride: nil, device: device, name: name)
        let claudeHome = env["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".claude")
        let codexHome = env["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".codex")
        let history = home.appendingPathComponent("Library/Application Support/Claude/plan-usage-history.json")
        let link = self.link, accounts = self.accounts
        claude = WeeklyUsageMonitor(historyFiles: { [history] }, projects: claudeHome.appendingPathComponent("projects"),
                                    store: data.appendingPathComponent("weekly-usage.json"), apiFed: true, share: { link.share() }, accounts: accounts)
        codex = CodexWeeklyMonitor(roots: [codexHome.appendingPathComponent("sessions"), codexHome.appendingPathComponent("archived_sessions")],
                                   share: { link.share() }, store: data.appendingPathComponent("codex-weekly.json"), accounts: accounts)
        super.init()
        link.deviceAdded = { [weak self] name in self?.notify(ShareNotice.deviceTitle, ShareNotice.device(name)) }
    }

    func start() {
        stopped = false
        let share = readShare()
        link.enabled = share.enabled
        link.folderOverride = share.folder
        claude.enableFSEvents()
        codex.enableFSEvents()
        // The first reading of the accounts tells nothing (it is where the book starts), as on Windows.
        queue.async { [weak self] in self?.observeAccounts(announce: false) }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.tick() }
        timer?.tolerance = 1
        // Delay the initial heavy weekly scan by 3.5 s so it does not overlap startup spikes from
        // CapsuleFeed / PaseoSource / TelemetryStore (menu-bar pills are refreshed immediately by UsageStore).
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            guard let self, !self.stopped else { return }
            self.tick()
        }
    }

    func stop() {
        stopped = true
        timer?.invalidate()
        timer = nil
        queue.sync {
            claude.stopFSEvents()
            codex.stopFSEvents()
            claude.flush()
            codex.flush()
        }
    }

    /// The Claude window is in front (any tab): this Mac is using Claude this minute.
    func notePresence(_ now: Date = Date()) { queue.async { [claude] in claude.notePresence(now) } }

    /// UsageStore asked Claude's usage API: its weekly percent and reset, or the problem.
    /// `accountKey` is the Claude account captured just before the API request; if it disagrees with the user's
    /// current account (e.g. an account switch happened before the 5 s account poll noticed), the sample is discarded
    /// and account detection runs immediately.
    func noteClaude(_ reading: UsageReading, at: Date = Date(), accountKey: String? = nil) {
        let week = reading.window("주간")
        let result = UsageApiResult(week?.percent, week == nil ? reading.problem ?? "주간 한도 없음" : "정상",
                                    retryLater: reading.problem?.contains("거절") == true, resetMs: week?.resetsAt?.milliseconds)
        queue.async { [weak self] in
            guard let self else { return }
            if let captured = accountKey {
                let liveAccount = self.probe.claudeCode().key ?? self.probe.claudeInUse().key
                let mineKey = self.accounts.mineOf(AccountBook.claude)?.key
                let currentKey = self.accounts.current(AccountBook.claude)?.key
                let liveMismatch = liveAccount != nil && liveAccount != captured
                let accountMismatch = (mineKey != nil && captured != mineKey)
                    || (currentKey != nil && captured != currentKey)
                    || !self.accounts.codeIsMine()
                if liveMismatch || accountMismatch {
                    let changed = self.observeAccounts(announce: true)
                    if changed {
                        self.claude.update(Date())
                        self.codex.update(Date())
                        let lines: [HostApp: String] = [.claude: self.claude.footer, .codex: self.codex.footer].compactMapValues { $0 }
                        let week = self.codex.current
                        DispatchQueue.main.async {
                            self.codexWeek = week
                            if lines != self.footers { self.footers = lines; self.onChange?() }
                        }
                    }
                    let updatedMine = self.accounts.mineOf(AccountBook.claude)?.key
                    let updatedCurrent = self.accounts.current(AccountBook.claude)?.key
                    let stillMismatched = liveMismatch || changed || !self.accounts.codeIsMine()
                        || (updatedMine != nil && updatedCurrent != nil && captured != updatedMine && captured != updatedCurrent)
                    if stillMismatched { return }
                }
            }
            self.claude.note(result, at: at)
        }
    }

    /// UsageStore asked Codex (app-server): the weekly percent, reset and reset credits, or the problem.
    func noteCodex(_ reading: UsageReading, credits: Int?, at: Date = Date()) {
        let week = reading.window("주간")
        let result = UsageApiResult(week?.percent, week == nil ? reading.problem ?? "주간 한도 없음" : "정상",
                                    retryLater: week == nil, resetMs: week?.resetsAt?.milliseconds, resetCredits: credits)
        queue.async { [codex] in codex.note(result, at: at) }
    }

    /// The week's footer lines for Claude's or Codex's list; nil before the first pass knows a week.
    func footer(_ app: HostApp) -> String? { footers[app] }

    private func tick() {
        guard !busy else { return }
        busy = true
        let now = Date()
        let (doAccounts, doClaude, doCodex) = (now.timeIntervalSince(lastAccounts) >= 5, now.timeIntervalSince(lastClaude) >= 30,
                                               now.timeIntervalSince(lastCodex) >= 60)
        if doAccounts { lastAccounts = now }
        if doClaude { lastClaude = now }
        if doCodex { lastCodex = now }
        queue.async { [weak self] in
            guard let self else { return }
            var refresh = false
            if doAccounts {
                autoreleasepool { refresh = self.observeAccounts(announce: true) }
            }
            let ranClaude = doClaude || refresh
            let ranCodex = doCodex || refresh
            if ranClaude {
                autoreleasepool { self.claude.update(Date()) }
            }
            if ranCodex {
                autoreleasepool { self.codex.update(Date()) }
            }
            if ranClaude || ranCodex {
                let trimNow = Date()
                if !self.didInitialMemoryTrim || trimNow.timeIntervalSince(self.lastMemoryTrimAt) >= 180 {
                    self.didInitialMemoryTrim = true
                    self.lastMemoryTrimAt = trimNow
                    AppMemory.releaseUnusedMalloc()
                }
            }
            let lines: [HostApp: String] = [.claude: self.claude.footer, .codex: self.codex.footer].compactMapValues { $0 }
            let week = self.codex.current
            DispatchQueue.main.async {
                self.busy = false
                self.codexWeek = week
                if lines != self.footers { self.footers = lines; self.onChange?() }
                if self.pendingRefresh && !self.stopped {
                    self.pendingRefresh = false
                    self.tick()
                }
            }
        }
    }

    /// Which account each app is on (on the queue); a change is told once and the weeks worked out again. Returns
    /// whether something changed.
    @discardableResult
    private func observeAccounts(announce: Bool) -> Bool {
        let nowDate = Date()
        let now = nowDate.milliseconds
        let (code, org) = probe.claudeCode()
        let codeChanged = accounts.noteCode(code, org: org)
        if codeChanged && announce { notify(ShareNotice.codeTitle, ShareNotice.code(other: accounts.codeOther()?.name)) }
        var changes: [(app: String, to: AccountBook.Account)] = []
        if let key = probe.claudeInUse().key, let change = accounts.observe(AccountBook.claude, key, nowMs: now) { changes.append(("Claude", change.to)) }
        if let key = probe.codexInUse(), let change = accounts.observe(AccountBook.codex, key, nowMs: now) { changes.append(("Codex", change.to)) }

        var mineChanged = false
        let claudeMine = accounts.mineOf(AccountBook.claude)?.key
        if let prev = lastClaudeMineKey, prev != claudeMine {
            claude.resetForAccountSwitch(accountKey: claudeMine, now: nowDate)
            mineChanged = true
        }
        lastClaudeMineKey = claudeMine

        let codexMine = accounts.mineOf(AccountBook.codex)?.key
        if let prev = lastCodexMineKey, prev != codexMine {
            codex.resetForAccountSwitch()
            mineChanged = true
        }
        lastCodexMineKey = codexMine

        if announce && !changes.isEmpty { notify(ShareNotice.accountTitle, ShareNotice.accounts(changes)) }
        let changed = codeChanged || !changes.isEmpty || mineChanged
        if announce && changed { DispatchQueue.main.async { [weak self] in self?.onAccountChange?() } }
        return changed
    }

    // MARK: notices

    /// A notice (Windows balloon), on the main thread.
    private func notify(_ title: String, _ body: String) {
        DispatchQueue.main.async { [weak self] in self?.notice(title, body) }
    }

    // MARK: menu

    /// "내 기기 공유 (구글 드라이브)", its status, "내 기기 관리…" and "계정 이름" (Windows 설정 menu items).
    func addMenuItems(to menu: NSMenu) {
        let share = NSMenuItem(title: "내 기기 공유 (구글 드라이브)", action: #selector(toggleShare), keyEquivalent: "")
        share.target = self
        share.state = link.enabled ? .on : .off
        share.toolTip = "내 다른 기기와 사용 시각·% 숫자만 주고받아 '이 PC / 내 다른 기기 / 다른 곳'으로 나눔 (기기 이름은 내 기기 관리에서 바꿈)"
        menu.addItem(share)
        let status = NSMenuItem(title: "   " + link.status, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        let manage = NSMenuItem(title: "내 기기 관리…", action: #selector(openManager), keyEquivalent: "")
        manage.target = self
        menu.addItem(manage)
        menu.addItem(accountsMenu())
    }

    private func accountsMenu() -> NSMenuItem {
        let item = NSMenuItem(title: "계정 이름", action: nil, keyEquivalent: "")
        item.toolTip = "이 Mac에서 쓴 Claude·Codex 계정마다 이름을 붙임. '내 계정'이 아닌 계정을 쓰는 동안 주간 칸에 그 이름과 그 계정의 사용량이 뜨고, 내 주간 기록·기기 공유에는 들어가지 않음"
        let sub = NSMenu()
        sub.autoenablesItems = false
        for (app, label) in [(AccountBook.claude, "Claude"), (AccountBook.codex, "Codex")] {
            let list = accounts.accounts(app)
            if list.isEmpty { continue }
            if !sub.items.isEmpty { sub.addItem(.separator()) }
            let header = NSMenuItem(title: label, action: nil, keyEquivalent: "")
            header.isEnabled = false
            sub.addItem(header)
            let current = accounts.current(app)?.key
            for account in list {
                let row = NSMenuItem(title: account.name + (account.mine ? " (내 계정)" : "") + (account.key == current ? " · 지금 쓰는 중" : ""),
                                     action: nil, keyEquivalent: "")
                let actions = NSMenu()
                let rename = NSMenuItem(title: "이름 바꾸기…", action: #selector(renameAccount(_:)), keyEquivalent: "")
                rename.target = self
                rename.representedObject = [app, account.key, label, account.name]
                let mine = NSMenuItem(title: "내 계정으로 정하기", action: #selector(chooseMine(_:)), keyEquivalent: "")
                mine.target = self
                mine.representedObject = [app, account.key]
                mine.state = account.mine ? .on : .off
                mine.isEnabled = !account.mine
                actions.autoenablesItems = false
                actions.addItem(rename)
                actions.addItem(mine)
                row.submenu = actions
                sub.addItem(row)
            }
        }
        if sub.items.isEmpty {
            let none = NSMenuItem(title: "아직 읽은 계정 없음", action: nil, keyEquivalent: "")
            none.isEnabled = false
            sub.addItem(none)
        }
        item.submenu = sub
        return item
    }

    /// Reads the weeks again at once (a switch flipped, an account renamed).
    func refreshNow() {
        lastClaude = .distantPast; lastCodex = .distantPast
        if busy {
            pendingRefresh = true
        } else {
            tick()
        }
    }

    @objc private func toggleShare() {
        link.enabled.toggle()
        writeShare(link.enabled, link.folderOverride)
        refreshNow()
    }

    @objc private func openManager() {
        let window = manager ?? DeviceManagerWindow(link: link) { [weak self] folder in self?.setFolder(folder) }
        manager = window
        window.reveal()
    }

    /// A folder picked in the device manager (nil: back to Google Drive found on its own).
    func setFolder(_ folder: String?) {
        link.folderOverride = folder
        writeShare(link.enabled, folder)
        refreshNow()
    }

    @objc private func renameAccount(_ sender: NSMenuItem) {
        guard let values = sender.representedObject as? [String], values.count == 4,
              let name = DeviceManagerWindow.prompt("계정 이름", "\(values[2]) 계정을 부를 이름 (예: 나, 동생):", values[3]) else { return }
        accounts.rename(values[0], values[1], name)
        refreshNow()
    }

    @objc private func chooseMine(_ sender: NSMenuItem) {
        guard let values = sender.representedObject as? [String], values.count == 2 else { return }
        let service = values[0], key = values[1]
        accounts.setMine(service, key)
        guard accounts.mineOf(service)?.key == key else { return }
        let now = Date()
        queue.async { [weak self] in
            guard let self else { return }
            if service == AccountBook.claude {
                self.lastClaudeMineKey = key
                self.claude.resetForAccountSwitch(accountKey: key, now: now)
            } else if service == AccountBook.codex {
                self.lastCodexMineKey = key
                self.codex.resetForAccountSwitch()
            }
        }
        onAccountChange?()
        refreshNow()
    }
}
