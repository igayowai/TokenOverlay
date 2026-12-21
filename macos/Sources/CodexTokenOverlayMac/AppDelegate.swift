import AppKit
import CoreGraphics
import Foundation
import ServiceManagement
import CodexTokenCore

/// TokenOverlay for macOS: Windows-style turn capsules on the ChatGPT (Codex), Claude, OpenCode, DeepSeek Harness,
/// Antigravity and Paseo windows, and a menu-bar menu with each account's limits and the settings. Built on the
/// original author's v0.3.0 menu-bar app (soleillevant0125/codex-token-overlay, MIT).
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static let codexApp = HostApp.codex.bundleID          // ChatGPT.app on a Mac holds Codex
    static let claudeApp = HostApp.claude.bundleID
    private static let apps: [(app: HostApp, title: String)] = [
        (.codex, "ChatGPT(Codex) 창"), (.claude, "Claude 창"), (.openCode, "OpenCode 창"),
        (.deepSeekHarness, "DeepSeek Harness 창"), (.antigravity, "Antigravity 창"), (.paseo, "Paseo 창"),
    ]
    /// Screen capture tools whose brief activation should keep the last front host app's capsule visible.
    private static let captureBundleIDs: Set<String> = [
        "com.apple.screencaptureui",
        "com.apple.Screenshot",
        "com.apple.Grab",
        "cc.ffitch.shottr",
        "pl.maketheweb.cleanshotx",
        "com.cleanshot.CleanShot-X",
    ]
    /// Windows CpuMeterEnabled: the CPU, memory and GPU bars and the CPU lines over the capsule; off by default.
    private var metersOn: Bool { setup.settings.cpuMeterEnabled }
    /// Mac M6MonitorEnabled: the 2-row M6 Local Compute Monitor under the capsule; on by default, independent of metersOn.
    private var m6MonitorOn: Bool { setup.settings.m6MonitorEnabled }

    private let feed = CapsuleFeed()
    /// settings.json, first start, login item, notices, diagnostics, 설정 submenu (AppSetup.swift).
    private let setup = AppSetup()
    private let usage = UsageStore()
    private let antigravityCompact = AntigravityAutoCompact()
    private let paseoCompact = PaseoAutoCompact()
    /// Claude cache lapse watch, turn-end compaction, plugin switch (CacheBridgeLink).
    private let cacheLink = CacheBridgeLink()
    /// The week split by device and account for the lists' week section (phase 8).
    private let weekly = WeeklyFeed()

    private var statusItem: NSStatusItem!
    private var feedTimer: Timer?
    private var feedTimerInterval: TimeInterval?
    private var layoutTimer: Timer?
    private var layoutTimerInterval: TimeInterval?
    private var hoverTimer: Timer?
    private var hoverTimerInterval: TimeInterval?
    private var usageTimer: Timer?
    private var metersTimer: Timer?
    private var metersTimerInterval: TimeInterval?
    private var cpuTopTimer: Timer?
    private var cpuTopTimerInterval: TimeInterval?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var screenObserver: NSObjectProtocol?
    private var globalEventMonitor: Any?
    private var lastHoverCheckAt: TimeInterval = 0
    private var lastHoverEventAt: TimeInterval = 0
    private var hoverThrottlePending = false
    /// One capsule per app, plus one per extra Claude split-view pane (Windows _paneForms), allocated lazily on first show.
    private var capsules: [CapsuleKey: CapsulePanel] = [:]
    private var isTaskLocked = false
    private var telemetry = TelemetryLink.Outcome()
    /// Capsules hidden because the pointer moved onto them, keyed with the area (± 6 pt) plus the host window identity
    /// and bounds so moving, switching, or closing the host window invalidates the hidden state immediately.
    private var hoverHidden: [CapsuleKey: (area: NSRect, windowNumber: CGWindowID, hostBounds: CGRect)] = [:]
    /// The Ctrl list: lazily created on first open, which capsule it belongs to, and until when a click pinned it open.
    private var _listPanel: ListPanel?
    /// The list opened alone over the capsule's spot (the capsule hidden under it).
    private var listAlone = false
    private var listKey: CapsuleKey?
    private var listWindowNumber: CGWindowID?
    /// Collapsed panel frame (including CPU meters / context ring) that triggered the open list, and the
    /// capsule's bottom-right anchor point when captured, so downward-opening lists stay open while the
    /// pointer remains on the meter/ring spot after `updateCapsules()` shrinks the capsule.
    private var listTriggerFrame: NSRect?
    private var listTriggerCorner: NSPoint?
    private var pinnedUntil: Date?
    /// LimitPills.key of the picture now in the status item (nil = the gauge icon is shown).
    private var pillsDrawn: String?
    private var appearanceWatch: NSKeyValueObservation?
    private var pillAppearanceQueued = false
    /// The meters (OverlayContext: CPU and memory once a second, the CPU lines every 2 s off the main thread).
    private let cpuLoad = CpuLoad()
    private var meters = MeterState()
    private let cpuTopQueue = DispatchQueue(label: "TokenOverlay.cpuTop", qos: .utility)
    private lazy var cpuTop: CpuTopSampler = {
        let claude = ClaudeSessionIndex()
        let codex = CodexThreadTitles()
        let paseo = PaseoAgentTitles()
        return CpuTopSampler(claudeTitleOf: { claude.title(of: $0) },
                             codexTitleOf: { codex.read($0) },
                             paseoAgentOf: { paseo.readInfo($0) })
    }()
    private var cpuTopBusy = false
    private var cpuTopKept = false
    private var lastCpuTopM6Telemetry: M6ProcessQoSSnapshot?
    /// M6 Local Compute Monitor controller (runs on its own utility queue; pauses while no host window is active).
    private let m6Monitor = M6MonitorController()
    private var m6Snapshot: M6MonitorSnapshot = .initial
    private var m6WasActive = false
    private var m6LastSlowAt: Date = .distantPast
    private var m6SlowTicks = 0
    /// 위치·크기 조절… (EditMode.swift), and the saved manual placement every capsule follows.
    private let editor = ManualEditController()
    /// The window (or split-view pane) each app's capsule was last put on: where an edit starts.
    private var shownHosts: [CapsuleKey: TrackedWindow] = [:]
    /// Last host app that was frontmost (kept while interacting with TokenOverlay's own UI or screen capture tools).
    private var lastFrontHostApp: HostApp?
    /// Cached `NSWorkspace.shared.frontmostApplication?.bundleIdentifier` refreshed via KVO and workspace notifications.
    private var frontmostBundleID: String?
    private var frontmostWatch: NSKeyValueObservation?
    /// Latest window-server z-indices for our own windows, captured in `updateCapsules`.
    private var ownZIndices: [CGWindowID: Int] = [:]
    /// Cached main-thread `CapsuleFeed.targets()` snapshot so layout & feed polls avoid duplicate CGWindowList queries.
    private var cachedTargets: (at: TimeInterval, snapshot: (targets: [FeedTarget], windows: [HostApp: TrackedWindow], own: [CGWindowID: Int]))?
    /// Last seen window number per host app so switching windows triggers an immediate re-poll.
    private var lastWindowNumbers: [HostApp: CGWindowID] = [:]
    /// Adaptive cadence state: tracks recent host window bounds changes, host activation window-wait, and invisible idle transitions.
    private var lastHostBounds: (app: HostApp, windowNumber: CGWindowID, bounds: CGRect)?
    private var lastBoundsChangedAt: TimeInterval = 0
    private var hostActivatedApp: HostApp?
    private var hostActivatedAt: TimeInterval = 0
    private var anyVisibleCapsuleState = false
    private var wasInvisibleIdle = false
    private var invisibleSince: Date?
    private var idleMemoryTrimToken: UInt64 = 0
    private var cpuPrimeToken: UInt64 = 0
    /// Unix domain socket server for `--import-go-key` over SSH.
    private var importSocket: ImportSocket?

    private func panel(for key: CapsuleKey) -> CapsulePanel {
        if let existing = capsules[key] { return existing }
        let created = CapsulePanel()
        capsules[key] = created
        return created
    }

    private func ensureListPanel() -> ListPanel {
        if let existing = _listPanel { return existing }
        let created = ListPanel()
        created.view.onSession = { [weak self] id, button in self?.sessionPressed(id, button) }
        created.view.onLogin = { [weak self] in self?.loginClicked() }
        _listPanel = created
        return created
    }

    private var isInteractiveState: Bool {
        (ProcessInfo.processInfo.systemUptime - lastBoundsChangedAt < 1.5) || editor.isEditing || listKey != nil
    }

    private var currentTargetMaxAge: TimeInterval {
        isInteractiveState ? 0.05 : 0.25
    }

    private var feedTargetMaxAge: TimeInterval {
        isInteractiveState ? 0.05 : 0.38
    }

    /// Each app's placement (Windows <App>AnchorMode, default InsideBottomRight for all six).
    private func anchor(_ app: HostApp) -> AnchorMode {
        AnchorMode(rawValue: setup.settings.anchor(app).rawValue) ?? .insideBottomRight
    }

    /// The anchor in effect: Codex's home screen moves a bottom-right capsule to the top right (OverlayContext).
    /// Windows OverlayContext.CodexAnchor: Codex's bottom right moves to the top right on the home screen and in a
    /// window that is not maximized.
    private func effectiveAnchor(_ app: HostApp, window: TrackedWindow) -> AnchorMode {
        let chosen = anchor(app)
        guard app == .codex else { return chosen }
        let frame = WindowTracker.appKitRect(window.bounds)
        let screen = WindowTracker.screen(for: frame)
        let maximized = screen.map { CodexPlacement.fills(window: frame, visible: $0.visibleFrame) } ?? true
        let home = feed.results[.codex]?.homeScreen == true
        return CodexPlacement.movesToTopRight(chosenBottomRight: chosen == .insideBottomRight, home: home, maximized: maximized)
            ? .insideTopRight : chosen
    }

    /// How far below the window's top a top-right capsule starts: Codex's header row ends about 76 down (Windows 92).
    private static func headerOffset(_ app: HostApp) -> CGFloat { app == .codex ? 92 : 56 }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setup.start()
        // The manual position and size live in settings.json (ManualPlacementEnabled, MainAttachment, OverlayScalePercent).
        ManualPlacementStore.read = { [unowned self] in setup.settings }
        ManualPlacementStore.write = { [unowned self] change in setup.update("위치·크기") { change(&$0) } }
        editor.reloadSaved()
        setup.summaryLines = { [weak self] in
            guard let self else { return [] }
            return Self.apps.map { app in
                "capsule \(app.app.rawValue) " + (self.setup.settings.isHidden(app.app) ? "off" : self.capsules[.app(app.app)]?.isVisible == true ? "shown" : "not shown")
            }
        }
        // Windows MenuDisplayRefresh: a screen change (Parsec's FHD) left the open menu measured at the old scale.
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                                                queue: .main) { [weak self] _ in self?.screensChanged() }
        frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        frontmostWatch = NSWorkspace.shared.observe(\.frontmostApplication, options: [.initial, .new]) { [weak self] workspace, change in
            let bundleID = (change.newValue ?? workspace.frontmostApplication)?.bundleIdentifier
            if Thread.isMainThread {
                self?.frontmostBundleID = bundleID
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.frontmostBundleID = bundleID
                }
            }
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        let wsEvents: [(name: NSNotification.Name, rearmHostWindowWait: Bool)] = [
            (NSWorkspace.didActivateApplicationNotification, true),
            (NSWorkspace.didHideApplicationNotification, false),
            (NSWorkspace.didUnhideApplicationNotification, true),
            (NSWorkspace.activeSpaceDidChangeNotification, true),
        ]
        workspaceObservers = wsEvents.map { event in
            wsCenter.addObserver(forName: event.name, object: nil, queue: .main) { [weak self] _ in
                self?.workspaceChanged(rearmHostWindowWait: event.rearmHostWindowWait)
            }
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            showGauge(button)
            // A dark/light menu bar switch redraws the pills in that theme. Do not clear pillsDrawn here:
            // NSStatusItem._updateReplicants fires effectiveAppearance KVO while snapshotting secondary menu bars,
            // so clearing pillsDrawn would unconditionally reassign button.image and loop at 100% CPU.
            appearanceWatch = button.observe(\.effectiveAppearance) { [weak self] _, _ in
                guard let self, !self.pillAppearanceQueued else { return }
                self.pillAppearanceQueued = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.pillAppearanceQueued = false
                    self.updatePills()
                }
            }
        }
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        editor.relayout = { [weak self] in
            self?.cachedTargets = nil
            self?.updateCapsules()
        }
        // Window titles tell which chat each window shows; macOS asks the user once (user decision 2026-12-05).
        if !WindowTitles.trusted { WindowTitles.askOnce() }
        usage.onChange = { [weak self] in self?.updateCapsules(); self?.updatePills() }
        usage.onClaudeRead = { [weekly] reading, at, accountKey in weekly.noteClaude(reading, at: at, accountKey: accountKey) }
        usage.onCodexRead = { [weekly] reading, credits, at in weekly.noteCodex(reading, credits: credits, at: at) }
        usage.startActivityWatchers()
        weekly.readShare = { [unowned self] in (setup.settings.driveShareEnabled, setup.settings.driveShareFolder) }
        weekly.writeShare = { [unowned self] on, folder in
            setup.update("Drive 공유") { $0.driveShareEnabled = on; $0.driveShareFolder = folder }
        }
        weekly.notice = { [unowned self] title, text in setup.notices.show(title, text, seconds: 6) }
        weekly.onChange = { [weak self] in self?.updatePills() }
        weekly.onAccountChange = { [weak self] in
            self?.usage.resetForAccountChange()
            self?.tickUsage()
            self?.updateCapsules()
            self?.updatePills()
        }
        weekly.start()
        importSocket = ImportSocket.startServer { [weak self] in
            self?.usage.refreshGo()
            self?.tickUsage()
        }

        feed.onChange = { [weak self] in self?.updateCapsules() }
        feed.start()
        m6Monitor.onChange = { [weak self] snapshot in
            DispatchQueue.main.async {
                guard let self else { return }
                self.m6Snapshot = snapshot
                for panel in self.capsules.values { panel.setLocalCompute(snapshot) }
                if let key = self.listKey, let capsule = self.capsules[key], self._listPanel?.isVisible == true,
                   let content = self.listContent(key) {
                    _ = self.openList(content, key: key, on: capsule, allowRelayout: false)
                }
            }
        }
        m6Monitor.pause()
        antigravityCompact.read = { [unowned self] in setup.settings.antigravityCompactEnabled }
        antigravityCompact.write = { [unowned self] on in setup.update(AntigravityAutoCompact.title) { $0.antigravityCompactEnabled = on } }
        antigravityCompact.start()
        paseoCompact.read = { [unowned self] in setup.settings.paseoCompactEnabled }
        paseoCompact.write = { [unowned self] on in setup.update(PaseoAutoCompact.title) { $0.paseoCompactEnabled = on } }
        paseoCompact.start()
        cacheLink.readWarning = { [unowned self] in setup.settings.cacheWarningEnabled }
        cacheLink.writeWarning = { [unowned self] on in setup.update("캐시 만료 알림") { $0.cacheWarningEnabled = on } }
        // The lapse notice (Windows: 10 s, warning icon, a click opens "Claude 캐시 세션") and the plugin switch's results.
        cacheLink.notice = { [unowned self] title, text, onClick in
            setup.notices.show(title, text, seconds: onClick == nil ? 5 : 10, warning: onClick != nil, onClick: onClick)
        }
        setup.uninstallClaudeMod = { [weak self] done in
            guard let self else { done(nil); return }
            self.cacheLink.uninstallForRemoval(done: done)
        }
        cacheLink.start()
        // Windows: the first run connects, every later start reconnects an app that is Off (Conflict left alone).
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let (before, outcome) = TelemetryLink.ensureOnLaunch()
            DispatchQueue.main.async {
                self?.telemetry = outcome
                self?.setup.telemetryChecked(before: before, after: outcome)
            }
        }
        let uTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.tickUsage() }
        uTimer.tolerance = 5 * 0.2
        usageTimer = uTimer
        let didPoll = updateCapsules()
        if !didPoll { pollFeed(force: true) }
        tickUsage()
    }

    func applicationWillTerminate(_ notification: Notification) {
        for timer in [feedTimer, layoutTimer, hoverTimer, usageTimer, metersTimer, cpuTopTimer] {
            timer?.invalidate()
        }
        feedTimer = nil; feedTimerInterval = nil
        layoutTimer = nil; layoutTimerInterval = nil
        hoverTimer = nil; hoverTimerInterval = nil
        usageTimer = nil
        metersTimer = nil; metersTimerInterval = nil
        cpuTopTimer = nil; cpuTopTimerInterval = nil
        frontmostWatch?.invalidate()
        frontmostWatch = nil
        frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let wsCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers { wsCenter.removeObserver(observer) }
        workspaceObservers.removeAll()
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        if let globalEventMonitor {
            NSEvent.removeMonitor(globalEventMonitor)
            self.globalEventMonitor = nil
        }
        idleMemoryTrimToken &+= 1
        importSocket?.stop()
        importSocket = nil
        feed.stop()
        usage.stop()
        antigravityCompact.stop()
        paseoCompact.stop()
        cacheLink.stop()
        weekly.stop()
        m6Monitor.pause()
    }

    // MARK: data

    private func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    private func tickUsage() {
        let now = Date()
        let frontBundle = frontmostBundleID
        let codexFront = frontBundle == Self.codexApp
        let recent = now.timeIntervalSince(feed.codexShownAt) < 180
        let claudeFront = frontBundle == Self.claudeApp
        let antigravityFront = frontBundle == HostApp.antigravity.bundleID
        let paseoFront = frontBundle == HostApp.paseo.bundleID
        let paseoProvider = paseoFront ? feed.results[.paseo]?.paseoProvider : nil
        let activity = usage.activitySnapshot(now: now)
        if claudeFront || (paseoFront && paseoProvider == "claude") {
            weekly.notePresence(now)
        }
        usage.tick(now: now,
                   codexRunning: isRunning(Self.codexApp),
                   codexInUse: codexFront || paseoProvider == "codex" || recent || activity.codex,
                   claudeInUse: claudeFront || paseoProvider == "claude" || activity.claude,
                   antigravityInUse: antigravityFront || paseoProvider == "antigravity" || activity.antigravity,
                   latestCodexLog: feed.lastCodexLog,
                   pills: pillsEnabled,
                   hasAntigravityHub: activity.antigravityHasHub)
        setup.noteState(telemetryError: feed.telemetryError)
        updatePills()
    }

    // MARK: limit pills

    /// Windows DockPillsEnabled (default on).
    private var pillsEnabled: Bool { setup.settings.dockPillsEnabled }

    private func showGauge(_ button: NSStatusBarButton) {
        button.image = NSImage(systemSymbolName: "gauge.with.dots.needle.33percent", accessibilityDescription: "TokenOverlay")
        button.toolTip = "TokenOverlay"
    }

    /// Windows OverlayContext.UpdateDockPills: the pills from the readers' latest weeks, redrawn only when a number, a
    /// colour, the time bar's percent, a logo, the menu bar's theme or its height changes. The pills are the status
    /// item's picture, so a click on them opens the menu.
    private func updatePills() {
        guard let button = statusItem?.button else { return }
        guard pillsEnabled else {
            if pillsDrawn != nil { showGauge(button) }
            pillsDrawn = nil
            return
        }
        let openCode = LimitPills.openCodeMonth(usage.go.map { (number: GoKeys.number($0.name), month: $0.reading.window("월간")) })
        let settings = setup.settings
        let silk = usage.silk
        let pills = LimitPills.shown(LimitPills.build(antigravity: usage.antigravity, codex: LimitPills.codexWindow(week: weekly.codexWeek, asked: usage.codex.window("주간")),
                                                      claude: usage.claude.window("주간"), openCode: openCode,
                                                      silkComputeBalance: silk.balance, includeSilkCompute: usage.silkConfigured, now: Date()),
                                     settings.pillsShown)
        // Every service switched off shows what the master switch off shows.
        guard !pills.isEmpty else {
            if pillsDrawn != nil { showGauge(button) }
            pillsDrawn = nil
            return
        }
        let look = button.effectiveAppearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight])
        let dark = look == .darkAqua || look == .vibrantDark
        let thickness = NSStatusBar.system.thickness
        let key = LimitPills.key(pills, hasLogo: { AppIcons.hasPillLogo($0) }) + "|\(dark)|\(thickness)"
        guard key != pillsDrawn else { return }
        button.image = LimitPillsImage.make(pills, scale: LimitPillsImage.scale(barThickness: thickness), dark: dark)
        button.imagePosition = .imageOnly
        button.toolTip = "TokenOverlay · 쓴 한도: " + LimitPills.summary(pills)
        pillsDrawn = key
    }

    private func windowTargets(maxAge: TimeInterval) -> (targets: [FeedTarget], windows: [HostApp: TrackedWindow], own: [CGWindowID: Int]) {
        let now = ProcessInfo.processInfo.systemUptime
        if maxAge > 0, let cached = cachedTargets, now - cached.at < maxAge {
            return cached.snapshot
        }
        let snapshot = CapsuleFeed.targets()
        cachedTargets = (now, snapshot)
        return snapshot
    }

    private func pollFeed(force: Bool = false) {
        let snapshot = windowTargets(maxAge: force ? 0 : feedTargetMaxAge)
        feed.pruneWindows(snapshot.windows.mapValues(\.number))
        guard let activeApp = activeHostApp(windows: snapshot.windows),
              !setup.settings.isHidden(activeApp),
              let activeTarget = snapshot.targets.first(where: { $0.app == activeApp }) else {
            return
        }
        feed.setCodexPinned(isTaskLocked)
        feed.poll([activeTarget], force: force)
    }

    private func workspaceChanged(rearmHostWindowWait: Bool) {
        cachedTargets = nil
        frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if rearmHostWindowWait {
            hostActivatedAt = ProcessInfo.processInfo.systemUptime
            hostActivatedApp = Self.apps.first(where: { $0.app.bundleID == frontmostBundleID })?.app
        }
        let polled = updateCapsules()
        if !polled,
           let activeApp = activeHostApp(windows: windowTargets(maxAge: 0.1).windows),
           !setup.settings.isHidden(activeApp) {
            pollFeed(force: true)
        }
    }

    private func setAdaptiveTimer(_ timer: inout Timer?, currentInterval: inout TimeInterval?,
                                  targetInterval: TimeInterval?, action: @escaping () -> Void) {
        if currentInterval == targetInterval, (targetInterval == nil) == (timer == nil) {
            return
        }
        timer?.invalidate()
        timer = nil
        currentInterval = targetInterval
        guard let interval = targetInterval else { return }
        let created = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in action() }
        created.tolerance = interval * 0.2
        timer = created
    }

    private func syncGlobalEventMonitor(needed: Bool) {
        if needed {
            guard globalEventMonitor == nil else { return }
            globalEventMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.flagsChanged, .leftMouseDown, .leftMouseUp]
            ) { [weak self] _ in
                self?.handleGlobalHoverEvent()
            }
        } else if let monitor = globalEventMonitor {
            NSEvent.removeMonitor(monitor)
            globalEventMonitor = nil
        }
    }

    private func syncHoverTimer() {
        let needed = !hoverHidden.isEmpty || listKey != nil || anyVisibleCapsuleState
        syncGlobalEventMonitor(needed: needed)
        let target: TimeInterval? = needed ? 0.08 : nil
        setAdaptiveTimer(&hoverTimer, currentInterval: &hoverTimerInterval, targetInterval: target) { [weak self] in
            self?.checkHover()
        }
    }

    private func syncTimers(activeApp: HostApp?, anyVisibleCapsule: Bool, isInteractive: Bool,
                            isInvisibleIdle: Bool, waitingForFirstFeed: Bool, waitingForHostWindow: Bool) {
        anyVisibleCapsuleState = anyVisibleCapsule
        let resumedFromIdle = wasInvisibleIdle && !isInvisibleIdle
        wasInvisibleIdle = isInvisibleIdle

        if isInvisibleIdle {
            if invisibleSince == nil {
                invisibleSince = Date()
                idleMemoryTrimToken &+= 1
                let token = idleMemoryTrimToken
                DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
                    guard let self, self.wasInvisibleIdle, self.idleMemoryTrimToken == token else { return }
                    DispatchQueue.global(qos: .utility).async {
                        AppMemory.releaseUnusedMalloc()
                    }
                }
            }
            cpuPrimeToken &+= 1
            setAdaptiveTimer(&metersTimer, currentInterval: &metersTimerInterval, targetInterval: nil) { [weak self] in
                self?.tickMeters()
            }
            setAdaptiveTimer(&cpuTopTimer, currentInterval: &cpuTopTimerInterval, targetInterval: nil) { [weak self] in
                self?.tickCpuTop()
            }
            setAdaptiveTimer(&feedTimer, currentInterval: &feedTimerInterval,
                             targetInterval: waitingForFirstFeed ? 0.35 : nil) { [weak self] in
                self?.pollFeed()
            }
            setAdaptiveTimer(&layoutTimer, currentInterval: &layoutTimerInterval,
                             targetInterval: waitingForHostWindow ? 0.20 : 1.0) { [weak self] in
                self?.updateCapsules()
            }
            syncHoverTimer()
            return
        }

        let longIdle = resumedFromIdle && (invisibleSince.map { Date().timeIntervalSince($0) > 10 } ?? false)
        invisibleSince = nil
        idleMemoryTrimToken &+= 1

        let hasActiveUnhidden = activeApp.map { !setup.settings.isHidden($0) } ?? false
        let feedTarget: TimeInterval? = hasActiveUnhidden ? (isInteractive ? 0.35 : 0.45) : nil
        let layoutTarget: TimeInterval = isInteractive ? 0.10 : 0.35
        let metersTarget: TimeInterval? = metersOn ? 1.0 : nil
        let cpuTopTarget: TimeInterval? = (metersOn || m6MonitorOn || cpuTopKept) ? CpuTop.every : nil

        setAdaptiveTimer(&feedTimer, currentInterval: &feedTimerInterval, targetInterval: feedTarget) { [weak self] in
            self?.pollFeed()
        }
        setAdaptiveTimer(&layoutTimer, currentInterval: &layoutTimerInterval, targetInterval: layoutTarget) { [weak self] in
            self?.updateCapsules()
        }
        setAdaptiveTimer(&metersTimer, currentInterval: &metersTimerInterval, targetInterval: metersTarget) { [weak self] in
            self?.tickMeters()
        }
        setAdaptiveTimer(&cpuTopTimer, currentInterval: &cpuTopTimerInterval, targetInterval: cpuTopTarget) { [weak self] in
            self?.tickCpuTop()
        }
        syncHoverTimer()

        if resumedFromIdle {
            if longIdle {
                lastCpuTopM6Telemetry = nil
                cpuTopQueue.async { [cpuTop] in cpuTop.forget() }
            }
            if metersOn {
                if longIdle {
                    // Prime cpuLoad baseline without surfacing a stale long-idle delta; refresh CPU% after 0.5 s.
                    _ = cpuLoad.sample()
                    meters.ram = MemoryUse.read()
                    meters.gpu = GpuUse.read()
                    for panel in capsules.values { panel.setMeters(meters) }
                    cpuPrimeToken &+= 1
                    let token = cpuPrimeToken
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                        guard let self, self.cpuPrimeToken == token, self.metersOn, !self.wasInvisibleIdle else { return }
                        self.tickMeters()
                    }
                } else {
                    tickMeters()
                }
                tickCpuTop()
            } else if cpuTopKept {
                cpuTopKept = false
                meters = MeterState()
                cpuTopQueue.async { [cpuTop] in cpuTop.forget() }
            }
        }
    }

    private func handleGlobalHoverEvent() {
        guard anyVisibleCapsuleState || !hoverHidden.isEmpty || listKey != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lastHoverEventAt = now
        let elapsed = now - lastHoverCheckAt
        if elapsed >= 0.04 {
            checkHover()
        } else {
            scheduleThrottledHover(delay: max(0.005, 0.04 - elapsed))
        }
    }

    private func scheduleThrottledHover(delay: TimeInterval) {
        guard !hoverThrottlePending else { return }
        hoverThrottlePending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.hoverThrottlePending = false
            guard self.anyVisibleCapsuleState || !self.hoverHidden.isEmpty || self.listKey != nil else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = now - self.lastHoverCheckAt
            guard elapsed >= 0.04 else {
                if self.lastHoverEventAt > self.lastHoverCheckAt {
                    self.scheduleThrottledHover(delay: max(0.005, 0.04 - elapsed))
                }
                return
            }
            self.checkHover()
        }
    }

    // MARK: meters

    /// OverlayContext.TickMeters: CPU, memory and GPU once a second while the meters are on.
    private func tickMeters() {
        guard metersOn else { return }
        meters.cpu = cpuLoad.sample()
        meters.ram = MemoryUse.read()
        meters.gpu = GpuUse.read()
        for panel in capsules.values { panel.setMeters(meters) }
    }

    /// CpuTop.Tick: the CPU lines every 2 s on their own queue, one reading at a time; switched off, what it kept goes.
    /// Also drives the M6 monitor at the same 2 s cadence while active (reusing `cpuTop.lastM6Telemetry` when meters are on).
    private func tickCpuTop() {
        guard metersOn else {
            if cpuTopKept {
                cpuTopKept = false
                meters = MeterState()
                cpuTopQueue.async { [cpuTop] in cpuTop.forget() }
            }
            tickM6From2sCadence(qosFromCpuTop: nil)
            return
        }
        if cpuTopBusy {
            // B07: decouple M6 2s cadence from slow CpuTop stalls
            tickM6From2sCadence(qosFromCpuTop: lastCpuTopM6Telemetry)
            return
        }
        cpuTopBusy = true
        cpuTopKept = true
        cpuTopQueue.async { [weak self, cpuTop] in
            autoreleasepool {
                let rows = cpuTop.sample()
                let ready = cpuTop.hasReading
                let qosTelemetry = cpuTop.lastM6Telemetry
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.cpuTopBusy = false
                    self.lastCpuTopM6Telemetry = qosTelemetry
                    self.tickM6From2sCadence(qosFromCpuTop: qosTelemetry)
                    guard self.metersOn else { return }
                    let prevRowCount = self.meters.visibleTopRowCount
                    self.meters.rows = ready ? rows : nil
                    for panel in self.capsules.values { panel.setMeters(self.meters) }
                    if self.meters.visibleTopRowCount != prevRowCount {
                        self.updateCapsules()
                    }
                }
            }
        }
    }

    private func syncM6Activity(active: Bool, deferInitialFastTick: Bool = false) {
        let shouldRun = m6MonitorOn && active
        let now = Date()
        if shouldRun {
            if !m6WasActive {
                m6WasActive = true
                m6Monitor.resume(now: now)
                if !deferInitialFastTick {
                    m6Monitor.tickFast(qosFromCpuTop: metersOn ? lastCpuTopM6Telemetry : nil, now: now)
                }
                if now.timeIntervalSince(m6LastSlowAt) >= 45 {
                    m6LastSlowAt = now
                    m6SlowTicks = 0
                    m6Monitor.tickSlow(now: now)
                }
            }
        } else if m6WasActive {
            m6WasActive = false
            m6Monitor.pause(now: now)
        }
    }

    private func tickM6From2sCadence(qosFromCpuTop: M6ProcessQoSSnapshot?) {
        guard m6MonitorOn, m6WasActive else { return }
        let now = Date()
        m6Monitor.tickFast(qosFromCpuTop: qosFromCpuTop, now: now)
        m6SlowTicks += 1
        if m6SlowTicks >= 15 || now.timeIntervalSince(m6LastSlowAt) >= 30 {
            m6SlowTicks = 0
            m6LastSlowAt = now
            m6Monitor.tickSlow(now: now)
        }
    }

    // MARK: capsules

    /// Only the single frontmost host app displays a capsule (Windows parity). Unrelated front apps hide all
    /// capsules; editing, pinned Ctrl lists, TokenOverlay itself, and screen capture tools keep the one active host.
    private func activeHostApp(windows: [HostApp: TrackedWindow]) -> HostApp? {
        if editor.isEditing, let editApp = editor.key?.hostApp {
            if windows[editApp] != nil, !setup.settings.isHidden(editApp) {
                return editApp
            }
            return nil
        }
        let frontBundle = frontmostBundleID
        if let frontHost = Self.apps.first(where: { $0.app.bundleID == frontBundle })?.app {
            lastFrontHostApp = frontHost
            return frontHost
        }
        let listPinned = listKey != nil && (pinnedUntil.map { Date() < $0 } ?? false)
        if listPinned, let pinnedApp = listKey?.hostApp {
            return pinnedApp
        }
        if let frontBundle,
           frontBundle == Bundle.main.bundleIdentifier || Self.captureBundleIDs.contains(frontBundle) {
            return lastFrontHostApp
        }
        lastFrontHostApp = nil
        return nil
    }

    @discardableResult
    private func updateCapsules() -> Bool {
        let (_, windows, own) = windowTargets(maxAge: currentTargetMaxAge)
        feed.pruneWindows(windows.mapValues(\.number))
        ownZIndices = own
        if let key = listKey {
            let listApp = key.hostApp
            let currentTarget = windows[listApp]
            let windowGone = currentTarget == nil || setup.settings.isHidden(listApp)
            let windowChanged = listWindowNumber != nil && currentTarget?.number != listWindowNumber
            let frontBundle = frontmostBundleID
            let frontHost = Self.apps.first(where: { $0.app.bundleID == frontBundle })?.app
            let switchedHost = frontHost != nil && frontHost != listApp
            if windowGone || windowChanged || switchedHost {
                resetListState()
            }
        }
        let activeApp = activeHostApp(windows: windows)
        if let key = listKey, key.hostApp != activeApp {
            resetListState()
        }
        let waitingForHostWindow: Bool
        if let activeApp, !setup.settings.isHidden(activeApp) {
            let nowUptime = ProcessInfo.processInfo.systemUptime
            if hostActivatedApp != activeApp {
                hostActivatedApp = activeApp
                hostActivatedAt = nowUptime
            }
            if let activeTarget = windows[activeApp] {
                waitingForHostWindow = false
                if lastHostBounds?.app != activeApp
                    || lastHostBounds?.windowNumber != activeTarget.number
                    || lastHostBounds?.bounds != activeTarget.bounds {
                    lastHostBounds = (activeApp, activeTarget.number, activeTarget.bounds)
                    lastBoundsChangedAt = nowUptime
                }
            } else {
                lastHostBounds = nil
                waitingForHostWindow = (nowUptime - hostActivatedAt) < 5.0
            }
        } else {
            hostActivatedApp = nil
            lastHostBounds = nil
            waitingForHostWindow = false
        }
        // windowNumber is -1 until a panel is first shown.
        func zIndex(_ panel: CapsulePanel) -> Int? { panel.windowNumber > 0 ? own[CGWindowID(panel.windowNumber)] : nil }
        var paneKeys = Set<CapsuleKey>()
        var needWindowSwitchRepoll = false
        var anyVisibleCapsule = false
        for app in Self.apps {
            let key = CapsuleKey.app(app.app)
            guard app.app == activeApp,
                  !setup.settings.isHidden(app.app),
                  let target = windows[app.app] else {
                if editor.key == key { editor.cancel() }
                shownHosts[key] = nil
                hoverHidden[key] = nil
                capsules[key]?.hide()
                continue
            }
            if lastWindowNumbers[app.app] != target.number {
                lastWindowNumbers[app.app] = target.number
                if feed.results[app.app]?.windowNumber != target.number {
                    needWindowSwitchRepoll = true
                }
            }
            guard let result = feed.results[app.app], result.windowNumber == target.number else {
                if editor.key == key { editor.cancel() }
                shownHosts[key] = nil
                hoverHidden[key] = nil
                capsules[key]?.hide()
                continue
            }
            anyVisibleCapsule = true
            // Claude's split view: the main capsule sits in the focused pane, the other panes get display capsules
            // (OverlayContext.InFocusedPane, UpdatePaneForms, InnerAnchor).
            let focused = app.app == .claude ? result.focusedPane : nil
            let host = focused.map { pane(target, $0) } ?? target
            shownHosts[key] = host
            if let hidden = hoverHidden[key],
               hidden.windowNumber != host.number || hidden.hostBounds != host.bounds {
                hoverHidden[key] = nil
            }
            if hoverHidden[key] == nil, !(listAlone && listKey == key) {
                let panel = panel(for: key)
                var lines = result.lines
                lines.cpuMeter = metersOn
                lines.cpuTopRowCount = metersOn ? meters.visibleTopRowCount : 0
                lines.m6Monitor = m6MonitorOn
                panel.setMeters(meters)
                panel.setLocalCompute(m6Snapshot)
                // Nil while an edit's drag carries the capsule.
                if let placement = editor.placement(for: key, host: host) {
                    panel.show(lines, on: host, anchor: innerAnchor(effectiveAnchor(app.app, window: target), focused),
                               headerOffset: Self.headerOffset(app.app), listOpen: listKey == key, ownZIndex: zIndex(panel),
                               placement: placement)
                }
            } else {
                capsules[key]?.hide()
            }
            guard app.app == .claude else { continue }
            for index in result.displayPanes {
                guard let lines = result.paneLines[index] else { continue }
                let paneKey = CapsuleKey.pane(index)
                paneKeys.insert(paneKey)
                let pane = result.panes[index]
                let paneHost = self.pane(target, pane)
                shownHosts[paneKey] = paneHost
                if let hidden = hoverHidden[paneKey],
                   hidden.windowNumber != paneHost.number || hidden.hostBounds != paneHost.bounds {
                    hoverHidden[paneKey] = nil
                }
                if hoverHidden[paneKey] != nil || (listAlone && listKey == paneKey) {
                    capsules[paneKey]?.hide()
                    continue
                }
                let panePanel = panel(for: paneKey)
                var shown = lines
                shown.cpuMeter = metersOn
                shown.cpuTopRowCount = metersOn ? meters.visibleTopRowCount : 0
                shown.m6Monitor = m6MonitorOn
                panePanel.setMeters(meters)
                panePanel.setLocalCompute(m6Snapshot)
                panePanel.show(shown, on: paneHost, anchor: innerAnchor(anchor(.claude), pane),
                               headerOffset: Self.headerOffset(.claude), listOpen: listKey == paneKey, ownZIndex: zIndex(panePanel),
                               placement: editor.placement(for: paneKey, host: paneHost) ?? CapsulePlacement(center: nil, scalePercent: 100))
            }
        }
        let stalePaneKeys = capsules.keys.filter { $0.isPane && !paneKeys.contains($0) }
        for key in stalePaneKeys {
            if let panel = capsules.removeValue(forKey: key) {
                panel.hide()
                panel.close()
            }
            hoverHidden[key] = nil
            shownHosts[key] = nil
        }
        for key in Array(hoverHidden.keys) {
            if key.isPane {
                if !paneKeys.contains(key) { hoverHidden[key] = nil }
            } else if key.hostApp != activeApp || setup.settings.isHidden(key.hostApp) || windows[key.hostApp] == nil {
                hoverHidden[key] = nil
            }
        }
        if let key = listKey, key.isPane, !paneKeys.contains(key) {
            resetListState()
        }
        if let key = listKey, let capsule = capsules[key], _listPanel?.isVisible == true {
            if shownHosts[key] != nil, let content = listContent(key) {
                if !openList(content, key: key, on: capsule, own: own, allowRelayout: false) {
                    resetListState()
                }
            } else {
                resetListState()
            }
        }
        let isInvisibleIdle = !anyVisibleCapsule && !editor.isEditing && listKey == nil && hoverHidden.isEmpty
        let willResumeFromIdle = wasInvisibleIdle && !isInvisibleIdle
        // B07 + M4: pause M6 unless an active capsule is shown; when resuming with metersOn, tickCpuTop() drives
        // the immediate tickFast with fresh QoS telemetry so we skip duplicate tickFast in syncM6Activity.
        syncM6Activity(active: anyVisibleCapsule, deferInitialFastTick: willResumeFromIdle && metersOn)
        let waitingForFirstFeed: Bool = {
            guard let activeApp, !setup.settings.isHidden(activeApp), let target = windows[activeApp] else { return false }
            return feed.results[activeApp]?.windowNumber != target.number
        }()
        syncTimers(activeApp: activeApp, anyVisibleCapsule: anyVisibleCapsule, isInteractive: isInteractiveState,
                   isInvisibleIdle: isInvisibleIdle, waitingForFirstFeed: waitingForFirstFeed,
                   waitingForHostWindow: waitingForHostWindow)
        if needWindowSwitchRepoll {
            pollFeed(force: true)
            return true
        }
        return false
    }

    /// The window cut down to one split-view pane (ClaudePane.Host).
    private func pane(_ window: TrackedWindow, _ pane: ClaudePane) -> TrackedWindow {
        TrackedWindow(number: window.number, bounds: pane.host(window.bounds), zIndex: window.zIndex, pid: window.pid)
    }

    /// OverlayContext.InnerAnchor: a bottom-right capsule moved inward goes to that area's top right.
    private func innerAnchor(_ chosen: AnchorMode, _ pane: ClaudePane?) -> AnchorMode {
        ClaudePanes.movesToTopRight(chosenBottomRight: chosen == .insideBottomRight, pane: pane) ? .insideTopRight : chosen
    }

    /// Control (local macOS keyboard) or Command (Windows Ctrl forwarded over Parsec/remote desktop),
    /// checked through both AppKit and Quartz's combined session state.
    private static func isListModifierPressed() -> Bool {
        let flags = NSEvent.modifierFlags
        return ListFit.isExpandModifierActive(
            appKitControl: flags.contains(.control),
            appKitCommand: flags.contains(.command),
            sessionFlags: CGEventSource.flagsState(.combinedSessionState))
    }

    /// TokenStripForm.HideForHover: the pointer moving onto a capsule hides it (no Control/Command, no button held),
    /// and it comes back once the pointer leaves the capsule's area plus 6 pt, or Control/Command is pressed.
    private func checkHover() {
        lastHoverCheckAt = ProcessInfo.processInfo.systemUptime
        let point = NSEvent.mouseLocation
        let control = Self.isListModifierPressed()
        let buttons = NSEvent.pressedMouseButtons != 0
        for (key, panel) in capsules where key != listKey && key != editor.key {
            if let hidden = hoverHidden[key] {
                if hidden.area.contains(point) && !control { continue }
                hoverHidden[key] = nil
                updateCapsules()
            } else if !control, !buttons, panel.shapeContains(point), let host = shownHosts[key] {
                hoverHidden[key] = (area: panel.frame.insetBy(dx: -6, dy: -6), windowNumber: host.number, hostBounds: host.bounds)
                panel.hide()
                syncHoverTimer()
            }
        }
        checkList(point: point, control: control, buttons: buttons)
    }

    // MARK: Ctrl list

    /// OverlayContext.History (80 ms): Control/Command held with the pointer on a capsule opens its list; it closes
    /// when released or the pointer leaves the capsule, trigger frame and list (± 6 pt), unless a click pinned it (60 s).
    private func checkList(point: NSPoint, control: Bool, buttons: Bool) {
        if let key = listKey, let capsule = capsules[key] {
            if let until = pinnedUntil, Date() >= until { pinnedUntil = nil; _listPanel?.view.pinned = false }
            let listApp = key.hostApp
            let (_, windows, _) = windowTargets(maxAge: 0.05)
            let currentTarget = windows[listApp]
            let activeApp = activeHostApp(windows: windows)
            let validHost = activeApp == listApp
                && !setup.settings.isHidden(listApp)
                && currentTarget != nil
                && (listWindowNumber == nil || currentTarget?.number == listWindowNumber)
            let trigger = listTriggerFrame.map { frame -> NSRect in
                guard let corner = listTriggerCorner else { return frame }
                let anchorX = editor.saved.enabled ? capsule.capsuleFrame.midX : capsule.capsuleFrame.maxX
                return frame.offsetBy(dx: anchorX - corner.x,
                                      dy: capsule.frame.minY - corner.y)
            }
            // The list alone covers the capsule's spot, and `trigger` preserves the pre-shrink meter/ring spot.
            let listFrame = _listPanel?.frame ?? .zero
            let inside = ListFit.hoverContains(point, list: listFrame, capsule: capsule.frame,
                                               alone: listAlone, trigger: trigger)
            guard validHost,
                  pinnedUntil != nil || (control && inside), capsule.isVisible || listAlone,
                  let content = listContent(key) else { closeList(); return }
            openList(content, key: key, on: capsule)
            return
        }
        guard control, !buttons, !editor.isEditing else { return }
        // Every capsule opens its own chat's list, a split view's pane capsules too (user's choice 2026-11-15).
        for (key, panel) in capsules where panel.isVisible && panel.frame.contains(point) {
            guard let content = listContent(key) else { continue }
            listTriggerFrame = panel.frame
            let anchorX = editor.saved.enabled ? panel.capsuleFrame.midX : panel.capsuleFrame.maxX
            listTriggerCorner = NSPoint(x: anchorX, y: panel.frame.minY)
            listKey = key
            listWindowNumber = shownHosts[key]?.number
            panel.takeClicks(true) { [weak self] in self?.listClicked() }
            let listPanel = ensureListPanel()
            listPanel.view.onClick = { [weak self] in self?.listClicked() }
            listPanel.view.pinned = false
            updateCapsules()  // drops the ring/meter module while the list is open
            guard listKey == key else { return }
            if !openList(content, key: key, on: panel) { closeList() }
            return
        }
    }

    /// Opens or moves the list; with no room anywhere it stays shut. The list alone hides the capsule under it.
    @discardableResult
    private func openList(_ content: ListContent, key: CapsuleKey, on capsule: CapsulePanel,
                          own: [CGWindowID: Int]? = nil, allowRelayout: Bool = true) -> Bool {
        let listPanel = ensureListPanel()
        let ownMap = own ?? ownZIndices
        let ownZIndex = listPanel.windowNumber > 0 ? ownMap[CGWindowID(listPanel.windowNumber)] : nil
        let fit = listPanel.show(content, capsule: capsule.capsuleFrame, direction: capsule.direction,
                                 relativeTo: capsule.windowNumber, scale: editor.saved.scalePercent,
                                 hostWindow: shownHosts[key], ownZIndex: ownZIndex)
        let alone = fit?.capsuleHidden == true
        if alone != listAlone {
            listAlone = alone
            if alone { capsule.hide() } else if allowRelayout { updateCapsules() }
        }
        return fit != nil
    }

    private func listContent(_ key: CapsuleKey) -> ListContent? {
        let lines: CapsuleLines?
        let app: HostApp
        switch key {
        case .app(let a): app = a; lines = feed.results[a]?.lines
        case .pane(let index): app = .claude; lines = feed.results[.claude]?.paneLines[index]
        }
        guard let lines else { return nil }
        return ListContent.make(lines, go: goTables(), week: weekFooter(app),
                                sessions: app == .claude ? sessionRows() : nil,
                                m6Lines: m6MonitorOn ? m6Snapshot.listDetailLines : [])
    }

    /// Claude's cache sessions for its lists (a pane capsule's too), read again at most once a second while a list is
    /// open (Windows RefreshSessionRows); nil while the plugin runs in no session on this Mac (the list keeps the turns).
    private var sessionCache: (at: Date, rows: [ClaudeCacheSessionRow]?) = (.distantPast, nil)
    private func sessionRows(now: Date = Date()) -> [ClaudeCacheSessionRow]? {
        if abs(now.timeIntervalSince(sessionCache.at)) >= 1 { sessionCache = (now, cacheLink.sessionRows(now: now)) }
        return sessionCache.rows
    }

    /// A session's 압축, 유지 or 핑 in the open list (Windows HandleCompactClicked / HandleKeepClicked /
    /// HandlePingClicked): the request is written (a file error is only logged, as there), then the rows are read again.
    private func sessionPressed(_ id: String, _ button: SessionButton) {
        let keepOn = !(sessionCache.rows?.first { $0.id == id }?.keeping ?? false)
        try? cacheLink.press(id, button, keepOn: keepOn)
        sessionCache.at = .distantPast
        if let key = listKey, let capsule = capsules[key], let content = listContent(key) { openList(content, key: key, on: capsule) }
    }

    /// The week's login line (Windows HandleLoginClicked): Claude Code's own sign-in in a Terminal window, at most one
    /// every 10 s; without Claude Code the Windows notice says where to get it.
    private var loginGate = ClaudeLogin.Gate()
    private func loginClicked() {
        guard loginGate.take(now: Date()) else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let opened = ClaudeLogin.open(cli: ClaudeModSetup.findCLI()) { script in
                let open = Process()
                open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                open.arguments = ClaudeLogin.openArguments(script: script)
                try open.run()
                open.waitUntilExit()
                guard open.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
            }
            DiagnosticLog.info("login", opened ? "sign-in window opened" : "sign-in window not opened")
            guard !opened else { return }
            DispatchQueue.main.async { self?.setup.notifyFailure(ClaudeLogin.notFound) }
        }
    }

    /// Claude's and Codex's week under their lists (bar, time line, reset; Claude's stale line), from the usage readings.
    private func weekFooter(_ app: HostApp, now: Date = Date()) -> String? {
        switch app {
        case .claude: return weekly.footer(.claude) ?? WeeklyLines.footer(usage.claude, staleWhenFailing: true, now: now)
        case .codex: return weekly.footer(.codex) ?? WeeklyLines.footer(usage.codex, credits: usage.codexCredits, staleWhenFailing: false, now: now)
        default: return nil
        }
    }

    /// Each Go account's table, the highest number on top (OverlayContext.GoTables: Go 3, Go 2, Go).
    private func goTables() -> [HistoryTable] {
        let now = Date()
        return usage.go.sorted { GoKeys.number($0.name) > GoKeys.number($1.name) }
            .map { GoTable.build(name: $0.name, reading: $0.reading, checkedAt: $0.checkedAt, now: now) }
    }

    /// A click on the capsule or the list: the first pins it for 60 s, the next closes it.
    private func listClicked() {
        if pinnedUntil != nil { closeList(); return }
        pinnedUntil = Date().addingTimeInterval(60)
        _listPanel?.view.pinned = true
    }

    private func resetListState() {
        _listPanel?.hide()
        listAlone = false
        if let key = listKey { capsules[key]?.takeClicks(false) }
        listKey = nil
        listWindowNumber = nil
        listTriggerFrame = nil
        listTriggerCorner = nil
        pinnedUntil = nil
    }

    private func closeList() {
        resetListState()
        updateCapsules()
    }

    // MARK: menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let now = Date()
        let (targets, windows, _) = windowTargets(maxAge: 0.25)
        feed.pruneWindows(windows.mapValues(\.number))
        if let codexWindow = windows[.codex],
           feed.results[.codex]?.windowNumber != codexWindow.number,
           let codexTarget = targets.first(where: { $0.app == .codex }) {
            feed.setCodexPinned(isTaskLocked)
            feed.pollSync(codexTarget)
        }

        header(menu, "Codex")
        lines(menu, usage.codex, now: now)
        if let codex = feed.results[.codex], codex.lines.statusText == nil {
            let p = codex.lines
            info(menu, "현재 채팅 \(OverlayFormat.shortThreadID(codex.chatID ?? "")): \(p.primary.label) \(p.primary.value) · \(p.middle.value) · \(p.secondary.value) TPS")
        } else {
            info(menu, "현재 채팅: " + (feed.results[.codex]?.lines.statusText ?? "Codex 창 없음"))
        }
        menu.addItem(.separator())

        header(menu, "Claude")
        lines(menu, usage.claude, now: now)
        if let note = usage.claudeNote { info(menu, note) }
        if usage.claude.windows.isEmpty && ClaudeUsage.findCLI() == nil {
            info(menu, "Claude Code 명령줄 도구가 없음 · brew install --cask claude-code")
        }
        menu.addItem(.separator())

        if let target = targets.first(where: { $0.app == .openCode }) {
            header(menu, WindowTitles.trusted ? "OpenCode" : "OpenCode · 최근 세션 추정")
            let item = NSMenuItem(title: "현재 채팅 확인 중…", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            // Refresh on every opening, including switches between tabs of the same window.
            feed.openCodeMenuTurns(target) { [weak item] turns in
                guard let item, item.menu != nil else { return }
                Self.populateOpenCodeItem(item, turns: turns)
            }
            menu.addItem(.separator())
        }

        header(menu, "OpenCode Go")
        let entries = usage.go
        let names = usage.goNames
        if entries.isEmpty { info(menu, (usage.goNamesLoaded && names.isEmpty) ? "저장한 키 없음 · 아래 '키 추가…'" : "읽는 중…") }
        for entry in entries {
            info(menu, entry.name + (entry.reading.readAt.map { " · \(UsageFormat.clock($0)) 조회" } ?? ""))
            lines(menu, entry.reading, now: now, indent: "   ")
        }
        action(menu, "OpenCode Go 키 추가…", #selector(addGoKey))
        if !names.isEmpty {
            let remove = NSMenuItem(title: "OpenCode Go 키 지우기", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for name in names {
                let item = NSMenuItem(title: name, action: #selector(removeGoKey(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = name
                sub.addItem(item)
            }
            remove.submenu = sub
            menu.addItem(remove)
        }
        menu.addItem(.separator())

        header(menu, "Silk Compute")
        let silk = usage.silk
        let silkSource = usage.silkSource
        if let balance = silk.balance {
            let clock = silk.readAt.map { " · \(UsageFormat.clock($0)) 조회" } ?? ""
            let sourceText = silkSource.map { " (\($0.label))" } ?? ""
            info(menu, "크레딧 \(SilkCompute.formatBalance(balance))\(clock)\(sourceText)")
            if let remaining = silk.planRemaining {
                let resetText = silk.planResetsAt.map { " · \(SilkCompute.formatResetDate($0)) 초기화" } ?? ""
                info(menu, "   플랜 잔액 \(SilkCompute.formatBalance(remaining))\(resetText)")
            }
            if let problem = silk.problem {
                info(menu, "   " + problem)
            }
        } else if let problem = silk.problem {
            let sourceText = silkSource.map { " (\($0.label))" } ?? ""
            info(menu, problem + sourceText)
        } else if silkSource != nil || usage.silkHasManualKey {
            info(menu, "읽는 중…")
        } else {
            info(menu, "설정된 키 없음 · OpenCode 설정 자동 읽기 또는 아래 '키 저장…'")
        }
        action(menu, usage.silkHasManualKey ? "Silk Compute 키 변경…" : "Silk Compute 키 저장…", #selector(saveSilkKey))
        if usage.silkHasManualKey {
            action(menu, "Silk Compute 저장한 키 지우기", #selector(removeSilkKey))
        }
        menu.addItem(.separator())

        let capsuleItem = NSMenuItem(title: "캡슐", action: nil, keyEquivalent: "")
        let capsuleMenu = NSMenu()
        for app in Self.apps {
            let item = NSMenuItem(title: app.title + "에 띄우기", action: #selector(toggleCapsule(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = app.app.rawValue
            item.state = setup.settings.isHidden(app.app) ? .off : .on
            capsuleMenu.addItem(item)
        }
        capsuleItem.submenu = capsuleMenu
        menu.addItem(capsuleItem)

        // 위치·크기 조절… then, while editing, 조절 완료 / 조절 취소 (Windows OverlayContext.Menu UpdateManualMenuState).
        if editor.isEditing {
            action(menu, "조절 완료", #selector(saveEdit)).isEnabled = editor.canSave
            action(menu, "조절 취소", #selector(cancelEdit))
        } else {
            action(menu, "위치·크기 조절…", #selector(startEdit)).isEnabled = editCandidate() != nil
        }

        // 배치 ▸ <app> 배치 ▸ four places, as on Windows; none checked while the manual placement is in use.
        let placeItem = NSMenuItem(title: "배치", action: nil, keyEquivalent: "")
        placeItem.isEnabled = !editor.isEditing
        let placeMenu = NSMenu()
        for app in Self.apps {
            let appItem = NSMenuItem(title: app.title.replacingOccurrences(of: " 창", with: "") + " 배치", action: nil, keyEquivalent: "")
            let appMenu = NSMenu()
            for mode in AnchorMode.menuOrder {
                let item = NSMenuItem(title: mode.title, action: #selector(chooseAnchor(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = "\(app.app.rawValue)|\(mode.rawValue)"
                item.state = !editor.saved.enabled && anchor(app.app) == mode ? .on : .off
                appMenu.addItem(item)
            }
            appItem.submenu = appMenu
            placeMenu.addItem(appItem)
        }
        placeMenu.addItem(.separator())
        let resetItem = NSMenuItem(title: "기본 위치로 복원", action: #selector(resetPlacement), keyEquivalent: "")
        resetItem.target = self
        resetItem.isEnabled = !editor.isEditing
        placeMenu.addItem(resetItem)
        placeItem.submenu = placeMenu
        menu.addItem(placeItem)
        cacheLink.addMenuItems(to: menu)

        // Windows 설정 ▸ "Antigravity 자동 압축" (default on), just above the pills as there.
        let compactItem = action(menu, AntigravityAutoCompact.title, #selector(toggleAntigravityCompact))
        compactItem.state = antigravityCompact.enabled ? .on : .off
        compactItem.toolTip = AntigravityAutoCompact.toolTip
        // Windows 설정 ▸ "Paseo 자동 압축" (174ed1b, default on), next to it.
        let paseoItem = action(menu, PaseoAutoCompact.title, #selector(togglePaseoCompact))
        paseoItem.state = paseoCompact.enabled ? .on : .off
        paseoItem.toolTip = PaseoAutoCompact.toolTip

        // Windows 설정 ▸ "도크 한도 알약" submenu: the master switch, then one switch per service. Each click saves and
        // redraws at once and leaves the submenu open, so several can be switched in a row.
        let pillsItem = NSMenuItem(title: "메뉴 막대 한도 알약", action: nil, keyEquivalent: "")
        pillsItem.toolTip = "메뉴 막대에 쓴 한도 % 및 잔액: Antigravity(Gemini) 5시간·주간, Codex·Claude 주간, OpenCode 월간, Silk Compute 잔액 · "
            + "쓴 만큼 색이 참 (초록 50% 미만, 노랑 80% 미만, 빨강 80% 이상) · 아래 얇은 막대는 초기화까지 지나간 시간"
        let pillsMenu = NSMenu()
        pillsMenu.addItem(MenuToggleRow.item("알약 보이기", on: pillsEnabled) { [weak self] on in
            self?.setPills("메뉴 막대 한도 알약") { $0.dockPillsEnabled = on }
        })
        pillsMenu.addItem(.separator())
        for service in LimitPills.services {
            pillsMenu.addItem(MenuToggleRow.item(service.label, on: setup.settings.pillsShown(service.service)) { [weak self] on in
                self?.setPills("한도 알약 \(service.label)") { $0.setPillsShown(service.service, on) }
            })
        }
        pillsItem.submenu = pillsMenu
        menu.addItem(pillsItem)

        let metersItem = action(menu, "CPU·램·GPU 표시", #selector(toggleMeters))
        metersItem.state = metersOn ? .on : .off
        metersItem.toolTip = "막대: CPU · 메모리 · GPU 사용률(%) · 위 두 줄: CPU를 가장 많이 쓰는 프로그램"
        let m6Item = action(menu, "M6 로컬 모니터 표시", #selector(toggleM6Monitor))
        m6Item.state = m6MonitorOn ? .on : .off
        m6Item.toolTip = "캡슐 아래 M6 병렬 조율 슬롯·12코어 로드 게이지·내장 SSD 여유·1시간 규칙 회귀 상태를 2줄로 표시 (Ctrl 목록에서 외장 버스·상세 확인)"
        weekly.addMenuItems(to: menu)

        if !WindowTitles.trusted {
            action(menu, "창 제목 읽기 권한 켜기… (손쉬운 사용)", #selector(openAccessibility))
        }
        let telemetryItem = NSMenuItem(title: telemetry.menuText, action: #selector(reconnectTelemetry), keyEquivalent: "")
        telemetryItem.target = self
        telemetryItem.isEnabled = !TelemetryLink.isUninstalling
        telemetryItem.toolTip = TelemetryLink.isUninstalling
            ? "삭제 준비 진행 중…"
            : (feed.telemetryError ?? telemetry.problems.first ?? "항상 켜 둠 · 누르면 다시 연결")
        let lockItem = action(menu, isTaskLocked ? "Codex 채팅 고정됨" : "Codex 채팅 고정", #selector(toggleTaskLock))
        lockItem.state = isTaskLocked ? .on : .off
        lockItem.isEnabled = feed.results[.codex]?.chatID != nil || isTaskLocked
        action(menu, "지금 다시 읽기", #selector(refreshNow))
        // Windows: offered only while no Claude Code login is stored (the usage reading says so; no extra keychain read).
        let noLogin = ClaudeLogin.offered(lastProblem: usage.claude.problem)
        menu.addItem(setup.settingsMenuItem(telemetryItem: telemetryItem, claudeLogin: noLogin ? { [weak self] in self?.loginClicked() } : nil))
        menu.addItem(.separator())
        info(menu, "TokenOverlay \(UsageStore.version)")
        let quit = action(menu, "끝내기", #selector(quit))
        quit.keyEquivalent = "q"
    }

    static func populateOpenCodeItem(_ item: NSMenuItem, turns: [String]) {
        item.title = turns.first ?? TurnPresentation.routeWaitingStatus
        item.submenu = nil
        item.isEnabled = turns.count > 1
        guard turns.count > 1 else { return }
        let recent = NSMenu(title: "최근 턴")
        recent.autoenablesItems = false
        for title in turns {
            let row = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            row.isEnabled = false
            recent.addItem(row)
        }
        item.submenu = recent
    }

    private func header(_ menu: NSMenu, _ title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
        item.isEnabled = false
        menu.addItem(item)
    }

    private func info(_ menu: NSMenu, _ title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
    }

    private func lines(_ menu: NSMenu, _ reading: UsageReading, now: Date, indent: String = "") {
        for window in reading.windows { info(menu, indent + UsageFormat.line(window, now: now)) }
        if let problem = reading.problem { info(menu, indent + problem) }
        if reading.windows.isEmpty && reading.problem == nil { info(menu, indent + "읽는 중…") }
    }

    @discardableResult
    private func action(_ menu: NSMenu, _ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    // MARK: actions

    @objc private func addGoKey() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        let suggestedName = GoKeys.nextName(existing: usage.goNames)
        alert.messageText = "\(suggestedName) 키 저장"
        alert.informativeText = "opencode.ai 콘솔에서 Go API 키를 복사해 붙여 넣으세요. 키는 이 맥의 키체인에만 저장됨."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "Go API 키"
        alert.accessoryView = field
        alert.addButton(withTitle: "저장")
        alert.addButton(withTitle: "취소")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        usage.addGoKey(key: key) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .saved:
                self.tickUsage()
            case .listFailed:
                self.setup.notices.show(Notices.appName, "키체인 목록을 읽지 못해 새 키를 저장할 수 없음", seconds: 5, warning: true)
            case .duplicate(let name):
                self.setup.notices.show(Notices.appName, "\(name) 키가 이미 있어 덮어쓰지 않음 · 다시 시도하세요", seconds: 5, warning: true)
            case .saveFailed(_, let status):
                self.setup.notices.show(Notices.appName, "키체인에 저장하지 못함 (OSStatus \(status))", seconds: 5, warning: true)
            }
        }
    }

    @objc private func removeGoKey(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        usage.removeGoKey(name: name) { [weak self] deleted in
            guard let self else { return }
            if !deleted {
                self.setup.notices.show(Notices.appName, "\(name) 키를 키체인에서 지우지 못함", seconds: 5, warning: true)
            }
            self.tickUsage()
        }
    }

    @objc private func saveSilkKey() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = usage.silkHasManualKey ? "Silk Compute 키 변경" : "Silk Compute 키 저장"
        alert.informativeText = "Silk Compute API 키를 복사해 붙여 넣으세요. 키는 이 맥의 키체인에만 저장됨."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "Silk Compute API 키"
        alert.accessoryView = field
        alert.addButton(withTitle: "저장")
        alert.addButton(withTitle: "취소")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        guard GoKeys.looksLikeKey(key) else {
            setup.notices.show(Notices.appName, "키 모양이 이상해 저장하지 않음", seconds: 5, warning: true)
            return
        }
        usage.saveSilkKey(key: key) { [weak self] status in
            guard let self else { return }
            if status == errSecSuccess {
                self.tickUsage()
            } else {
                self.setup.notices.show(Notices.appName, "키체인에 저장하지 못함 (OSStatus \(status))", seconds: 5, warning: true)
            }
        }
    }

    @objc private func removeSilkKey() {
        usage.removeSilkKey { [weak self] deleted in
            guard let self else { return }
            if !deleted {
                self.setup.notices.show(Notices.appName, "Silk Compute 키를 키체인에서 지우지 못함", seconds: 5, warning: true)
            }
            self.tickUsage()
        }
    }

    @objc private func toggleCapsule(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let app = HostApp(rawValue: raw) else { return }
        editor.cancel()  // hiding cancels an edit (Windows 잠시 숨기기)
        setup.update("캡슐 표시") { $0.setHidden(app, !$0.isHidden(app)) }
        cachedTargets = nil
        let polled = updateCapsules()
        if !polled, !setup.settings.isHidden(app) { pollFeed(force: true) }
    }

    @objc private func chooseAnchor(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, case let parts = raw.split(separator: "|"), parts.count == 2,
              let app = HostApp(rawValue: String(parts[0])), let mode = Int(parts[1]) else { return }
        editor.useAnchors()
        setup.update("배치") { $0.manualPlacementEnabled = false; $0.setAnchor(app, SettingsAnchor.sanitize(mode)) }
        updateCapsules()
    }

    @objc private func toggleMeters() {
        setup.update("CPU·램·GPU 표시") { $0.cpuMeterEnabled.toggle() }
        if metersOn { tickMeters(); tickCpuTop() } else { tickCpuTop() }
        updateCapsules()
    }

    @objc private func toggleM6Monitor() {
        setup.update("M6 로컬 모니터 표시") { $0.m6MonitorEnabled.toggle() }
        if !m6MonitorOn {
            m6WasActive = false
            m6Monitor.pause()
        }
        updateCapsules()
    }

    /// The capsule an edit starts on: the front app's, else the first shown (or hover-hidden) app capsule.
    private func editCandidate() -> (key: CapsuleKey, app: HostApp, host: TrackedWindow)? {
        let front = frontmostBundleID
        let apps = Self.apps.map(\.app)
        for app in apps.filter({ $0.bundleID == front }) + apps.filter({ $0.bundleID != front }) {
            let key = CapsuleKey.app(app)
            if let host = shownHosts[key], capsules[key]?.isVisible == true || hoverHidden[key] != nil { return (key, app, host) }
        }
        return nil
    }

    @objc private func startEdit() {
        guard let (key, app, host) = editCandidate(), let panel = capsules[key] else { return }
        if listKey != nil { closeList() }
        hoverHidden[key] = nil
        editor.begin(key: key, app: app, panel: panel, host: host)
    }

    @objc private func saveEdit() { editor.save() }
    @objc private func cancelEdit() { editor.cancel() }
    @objc private func resetPlacement() { editor.reset() }

    @objc private func toggleTaskLock() {
        isTaskLocked.toggle()
        feed.setCodexPinned(isTaskLocked)
        let snapshot = windowTargets(maxAge: 0)
        feed.pruneWindows(snapshot.windows.mapValues(\.number))
        if let codexTarget = snapshot.targets.first(where: { $0.app == .codex }) {
            feed.poll([codexTarget], force: true)
        } else {
            pollFeed(force: true)
        }
    }

    @objc private func toggleAntigravityCompact() {
        antigravityCompact.enabled.toggle()
    }

    @objc private func togglePaseoCompact() {
        paseoCompact.enabled.toggle()
    }

    /// Saves one pill switch and redraws the pills at once.
    private func setPills(_ what: String, _ change: (inout OverlaySettings) -> Void) {
        setup.update(what, change)
        updatePills()
    }

    @objc private func refreshNow() {
        usage.refreshAll()
        tickUsage()
    }

    /// The screens changed size or scale: close an open menu (it reopens measured anew) and place the capsules again.
    private func screensChanged() {
        guard setup.screensChanged() else { return }
        statusItem.menu?.cancelTracking()
        cachedTargets = nil
        updateCapsules()
        updatePills()
    }

    @objc private func reconnectTelemetry() {
        guard !TelemetryLink.isUninstalling else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = TelemetryLink.ensure(force: true)
            DispatchQueue.main.async {
                guard let self else { return }
                self.telemetry = outcome
                if !outcome.problems.isEmpty {
                    let alert = NSAlert()
                    alert.messageText = "계측 설정을 다 쓰지 못함"
                    alert.informativeText = outcome.problems.joined(separator: "\n")
                    alert.runModal()
                }
            }
        }
    }

    @objc private func openAccessibility() { WindowTitles.openSettings() }

    @objc private func quit() { NSApp.terminate(nil) }
}

/// Which capsule: an app's own, or one of the extra panes of a Claude split view (by index in FeedResult.panes).
enum CapsuleKey: Hashable {
    case app(HostApp)
    case pane(Int)

    var isPane: Bool { if case .pane = self { return true } else { return false } }
    var hostApp: HostApp {
        switch self {
        case .app(let app): return app
        case .pane: return .claude
        }
    }
}
