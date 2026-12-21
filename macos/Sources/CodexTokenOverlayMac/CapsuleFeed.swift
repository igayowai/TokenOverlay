import AppKit
import CodexTokenCore

/// One app window a capsule may sit on, as the main thread saw it.
struct FeedTarget {
    let app: HostApp
    let pid: pid_t
    let windowNumber: CGWindowID
    let bounds: CGRect
}

/// What the feed found for one app window.
struct FeedResult: Equatable {
    var lines: CapsuleLines
    /// The window number this result was read from (prevents displaying a previous window's result after switching).
    var windowNumber: CGWindowID = 0
    /// The Codex thread or Claude session shown (menu: 채팅 고정).
    var chatID: String?
    /// Codex shows its home screen (document "ChatGPT"/"Codex"): Windows moves a bottom-right capsule to the top right.
    var homeScreen = false
    /// Claude's split view (two or more panes, or one narrowed by a side panel or a plugin's pane); empty otherwise.
    var panes: [ClaudePane] = []
    /// Lines for the unfocused panes whose chat was read, by index in `panes`.
    var paneLines: [Int: CapsuleLines] = [:]
    /// Provider of Paseo's active front agent (e.g. "claude", "codex", "antigravity"), when this result is for `.paseo`.
    var paseoProvider: String? = nil

    /// The pane the main capsule sits in.
    var focusedPane: ClaudePane? { panes.first(where: \.focused) }
    /// The panes that get a display capsule of their own (Windows UpdatePaneForms).
    var displayPanes: [Int] { ClaudePanes.displayPanes(panes) { paneLines[$0] != nil } }
}

/// Reads every host app's turns off the main thread (Windows OverlayContext background poll, every 350 ms, one poll in
/// flight): window → which chat (Accessibility titles) → its log → capsule lines. All sources live on one serial
/// queue; they are not thread-safe.
final class CapsuleFeed {
    private let queue = DispatchQueue(label: "TokenOverlay.feed", qos: .utility)
    private let telemetry = TelemetryStore()
    private let receiverLock = NSLock()
    private var _receiver: TelemetryReceiver?
    private lazy var codex = CodexSource(rate: { [telemetry] id, responses in telemetry.codexTurn(id, responses: responses) })
    private lazy var claude: ClaudeSessionSource = {
        let source = ClaudeSessionSource()
        source.modelRate = { [telemetry] responses in telemetry.claudeTurn(responses) }
        return source
    }()
    private lazy var openCode = OpenCodeSessionReader()
    private let openCodeWindow = OpenCodeWindowSession()
    private lazy var deepSeek = DeepSeekSessionReader()
    private lazy var antigravity = AntigravitySessionReader()
    private var _paseo: PaseoSource?
    private var paseo: PaseoSource {
        if let existing = _paseo { return existing }
        let source = PaseoSource()
        source.rescanInterval = 3.0
        source.enableFSEvents()
        _paseo = source
        return source
    }
    /// Paseo's Codex agents: the Codex capsule (ring, "압축 좋음") from their logs (Windows PaseoCodex).
    private lazy var paseoCodex = PaseoCodexSource(roots: paseo.codexRoots,
                                                   rate: { [telemetry] id, responses in telemetry.codexTurn(id, responses: responses) })
    private let paneReader = ClaudePaneReader()
    private lazy var workers = DeepSeekRateSource.forThisMac()
    private var presentationCache: [HostApp: (data: CapsuleData, lines: CapsuleLines)] = [:]
    private var saveTimer: DispatchSourceTimer?
    private var inFlight = false
    private var pendingRepoll = false
    private var pendingForce = false
    private var pendingTargets: [FeedTarget]?
    private var pollGen: UInt64 = 0
    private var liveWindowNumbers: [HostApp: CGWindowID] = [:]
    private var hasLiveWindowSnapshot = false
    private var stopped = false
    private var queueStopped = false
    private var codexLogSeen: String?
    private var savedAt = Date.distantPast
    /// Results by app, read on the main thread.
    private(set) var results: [HostApp: FeedResult] = [:]
    var onChange: (() -> Void)?

    /// "채팅 고정" for Codex: captures the currently displayed chat ID so an in-flight poll switching to another chat
    /// cannot hijack the pin target.
    var pinCodex: Bool {
        get { _pinCodex }
        set { setCodexPinned(newValue) }
    }
    private var _pinCodex = false
    private var pinnedCodexThreadID: String?
    private var pinGen: UInt64 = 0
    private var appliedPinState: (pinned: Bool, threadID: String?) = (false, nil)

    func setCodexPinned(_ on: Bool) {
        guard on != _pinCodex else { return }
        _pinCodex = on
        pinnedCodexThreadID = on ? results[.codex]?.chatID : nil
        pinGen &+= 1
        if inFlight { pendingRepoll = true }
    }
    /// The last Codex session log read and when its chat last showed numbers (the limits' pacing and log fallback).
    private(set) var lastCodexLog: String?
    private(set) var codexShownAt = Date.distantPast

    /// Starts the model-rate receiver on 127.0.0.1:43189 (Windows ModelRateTelemetry); the apps send to it only once
    /// their telemetry settings point there. Also runs an independent 60s persistence timer on `queue` so telemetry
    /// received while host windows are inactive is still saved.
    func start() {
        queue.async { [self] in
            guard !queueStopped else { return }
            autoreleasepool {
                _ = telemetry.load()
            }
            AppMemory.releaseUnusedMalloc()
            let receiver = TelemetryReceiver(store: telemetry)
            _ = receiver.start()
            receiverLock.withLock { self._receiver = receiver }
            if saveTimer == nil {
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + 60, repeating: 60, leeway: .seconds(6))
                timer.setEventHandler { [weak self] in
                    guard let self, !self.queueStopped else { return }
                    self.saveTelemetryIfDirty(now: Date())
                }
                timer.resume()
                saveTimer = timer
            }
        }
    }

    private func saveTelemetryIfDirty(now: Date) {
        guard telemetry.isDirty else { return }
        do {
            try telemetry.save()
            savedAt = now
        } catch {}
    }

    var telemetryError: String? { receiverLock.withLock { _receiver }?.error }

    func stop() {
        stopped = true
        pendingRepoll = false
        pendingForce = false
        pendingTargets = nil
        queue.sync {
            queueStopped = true
            saveTimer?.cancel()
            saveTimer = nil
            _paseo?.stopFSEvents()
            let current = receiverLock.withLock { () -> TelemetryReceiver? in
                let r = _receiver
                _receiver = nil
                return r
            }
            // Drain all in-flight OTLP HTTP connections before persisting the final TelemetryStore state.
            current?.stop()
            saveTelemetryIfDirty(now: Date())
        }
    }

    /// Updates the set of currently open host window numbers on the main thread and immediately removes cached
    /// results for any host app whose window closed or switched to a different window number.
    func pruneWindows(_ live: [HostApp: CGWindowID]) {
        hasLiveWindowSnapshot = true
        liveWindowNumbers = live
        for (app, result) in Array(results) where live[app] != result.windowNumber {
            results.removeValue(forKey: app)
        }
    }

    private func applyPinStateIfNeeded(pin: Bool, pinnedThreadID: String?) {
        guard appliedPinState.pinned != pin || appliedPinState.threadID != pinnedThreadID else { return }
        if pin {
            if let pinnedThreadID {
                codex.monitor.pin(threadID: pinnedThreadID)
            } else {
                codex.pinActiveSession = true
            }
        } else {
            codex.monitor.pin(threadID: nil)
        }
        appliedPinState = (pin, pinnedThreadID)
    }

    /// Menu clicks can happen with OpenCode in the background and its feed paused. Read on
    /// the same serial queue without blocking AppKit or replacing a foreground poll's result.
    func openCodeMenuTurns(_ target: FeedTarget, retry: Bool = true, completion: @escaping ([String]) -> Void) {
        queue.asyncAfter(deadline: .now() + (retry ? 0 : 0.2)) { [self] in
            guard !queueStopped else { return }
            let read = openCodeWindow.read(target, trusted: WindowTitles.trusted, reader: openCode)
            if retry, read.id == nil {
                // A cold AX tree can expose the window chrome alone before its first real frame.
                openCodeMenuTurns(target, retry: false, completion: completion)
                return
            }
            let turns = read.capsule.map { TurnPresentation.openCodeMenuTurns(present($0, for: .openCode)) }
                ?? [read.error ?? TurnPresentation.routeWaitingStatus]
            DispatchQueue.main.async { [self] in
                guard !stopped, liveWindowNumbers[.openCode] == target.windowNumber else { return }
                completion(turns)
            }
        }
    }

    /// Synchronous single-target supplement poll (e.g. menu open needing `.codex` info while another host app is front).
    func pollSync(_ target: FeedTarget) {
        guard !stopped else { return }
        let pin = _pinCodex
        let pinnedThreadID = pinnedCodexThreadID
        let capturedPinGen = pinGen
        let (result, codexLog): (FeedResult?, String?) = queue.sync {
            guard !queueStopped else { return (nil, nil) }
            applyPinStateIfNeeded(pin: pin, pinnedThreadID: pinnedThreadID)
            return (read(target, now: Date()), codexLogSeen)
        }
        guard !stopped, let result else { return }
        if capturedPinGen == pinGen || target.app != .codex {
            if !hasLiveWindowSnapshot || liveWindowNumbers[target.app] == result.windowNumber {
                results[target.app] = result
            }
            if target.app == .codex {
                if let codexLog { lastCodexLog = codexLog }
                if result.lines.statusText == nil { codexShownAt = Date() }
            }
        }
    }

    /// One poll for the windows on screen; skipped while the last one still runs unless `force` or a pin change
    /// requires an immediate follow-up poll once the in-flight pass completes.
    func poll(_ targets: [FeedTarget], force: Bool = false) {
        guard !stopped else { return }
        pollGen &+= 1
        if inFlight {
            if force || pendingRepoll {
                pendingRepoll = true
                if force { pendingForce = true }
                pendingTargets = targets
            }
            return
        }
        inFlight = true
        pendingRepoll = false
        pendingForce = false
        pendingTargets = nil
        let pin = _pinCodex
        let pinnedThreadID = pinnedCodexThreadID
        let capturedPinGen = pinGen
        queue.async { [self] in
            autoreleasepool {
                guard !queueStopped else {
                    DispatchQueue.main.async { [self] in inFlight = false }
                    return
                }
                applyPinStateIfNeeded(pin: pin, pinnedThreadID: pinnedThreadID)
                let now = Date()
                var found: [HostApp: FeedResult] = [:]
                for target in targets { found[target.app] = read(target, now: now) }
                let codexLog = codexLogSeen
                DispatchQueue.main.async { [self] in
                    inFlight = false
                    guard !stopped else { return }
                    let pinChanged = capturedPinGen != pinGen
                    let repoll = pendingRepoll || pinChanged
                    let nextForce = pendingForce || pinChanged
                    let nextTargets = pendingTargets ?? targets
                    pendingRepoll = false
                    pendingForce = false
                    pendingTargets = nil
                    let previous = results
                    for (app, result) in found {
                        if pinChanged && app == .codex { continue }
                        if hasLiveWindowSnapshot && liveWindowNumbers[app] != result.windowNumber { continue }
                        results[app] = result
                    }
                    if hasLiveWindowSnapshot {
                        for (app, result) in Array(results) where liveWindowNumbers[app] != result.windowNumber {
                            results.removeValue(forKey: app)
                        }
                    }
                    if !pinChanged {
                        if let codexLog { lastCodexLog = codexLog }
                        if let codexResult = found[.codex],
                           (!hasLiveWindowSnapshot || liveWindowNumbers[.codex] == codexResult.windowNumber),
                           codexResult.lines.statusText == nil {
                            codexShownAt = Date()
                        }
                    }
                    let genBeforeOnChange = pollGen
                    if force || results != previous {
                        onChange?()
                    }
                    if repoll && pollGen == genBeforeOnChange {
                        poll(nextTargets, force: nextForce)
                    }
                }
            }
        }
    }

    /// One poll, waited for (checks).
    func pollNow(_ targets: [FeedTarget]) -> [HostApp: FeedResult] {
        queue.sync {
            let now = Date()
            var found: [HostApp: FeedResult] = [:]
            for target in targets { found[target.app] = read(target, now: now) }
            return found
        }
    }

    private static let hostBundleIDs = Set(HostApp.allCases.map(\.bundleID))

    /// The host-app windows on screen now (main thread).
    static func targets() -> (targets: [FeedTarget], windows: [HostApp: TrackedWindow], own: [CGWindowID: Int]) {
        let (found, own) = WindowTracker.snapshot(bundleIDs: hostBundleIDs, ownPID: ProcessInfo.processInfo.processIdentifier)
        var targets: [FeedTarget] = []
        var windows: [HostApp: TrackedWindow] = [:]
        for app in HostApp.allCases {
            guard let window = found[app.bundleID], window.pid > 0 else { continue }
            targets.append(FeedTarget(app: app, pid: window.pid, windowNumber: window.number, bounds: window.bounds))
            windows[app] = window
        }
        return (targets, windows, own)
    }

    private func present(_ data: CapsuleData, for app: HostApp) -> CapsuleLines {
        var key = data
        key.updatedAt = .distantPast
        if let cached = presentationCache[app], cached.data == key {
            return cached.lines
        }
        let lines = TurnPresentation.create(data)
        presentationCache[app] = (key, lines)
        return lines
    }

    private func read(_ target: FeedTarget, now: Date) -> FeedResult {
        let trusted = WindowTitles.trusted
        // The reason goes to the diagnostic log (Windows route.LastError); the capsule says only the short status.
        func waiting(_ reason: String?, id: String? = nil) -> FeedResult {
            if let reason { DiagnosticLog.change("waiting-\(target.app)", reason) }
            var data = CapsuleData(app: target.app, threadID: id ?? "")
            data.status = TurnPresentation.waitingStatus(chatID: id)
            return FeedResult(lines: present(data, for: target.app), windowNumber: target.windowNumber, chatID: id)
        }
        func shown(_ data: CapsuleData, id: String?) -> FeedResult {
            FeedResult(lines: present(data, for: target.app), windowNumber: target.windowNumber, chatID: id)
        }
        switch target.app {
        case .codex:
            // Windows: the RootWebArea's name is the chat title; "ChatGPT"/"Codex" is the home screen.
            let names = WindowTitles.documentNames(pid: target.pid, windowNumber: target.windowNumber, bounds: target.bounds)
            let title = names.first { !$0.allSatisfy(\.isWhitespace) }
            let poll = codex.poll(visibleTitle: title, readFailed: !trusted, now: now)
            if let log = poll.logPath { codexLogSeen = log }
            let home = title == "ChatGPT" || title == "Codex"
            // Windows LogPollState: the route and its reason, the title only as "none"/"home"/its length.
            DiagnosticLog.change("route", DiagnosticLines.route(app: "Codex", route: poll.route, title: title, homeScreen: home))
            guard let details = poll.details else {
                var result = waiting(poll.threadID.map { TurnPresentation.switchingStatus(threadID: $0) }, id: poll.threadID)
                result.homeScreen = home
                return result
            }
            var result = shown(details.capsule, id: poll.threadID)
            result.homeScreen = home
            return result
        case .claude:
            let names = WindowTitles.documentNames(pid: target.pid, windowNumber: target.windowNumber, bounds: target.bounds)
            // With Accessibility, a window whose document is not known waits as on Windows; without it the session
            // shown most recently stands in (the Mac's only way then).
            if trusted && names.allSatisfy({ $0.allSatisfy(\.isWhitespace) }) { return waiting(ClaudeSessions.waitingMessage) }
            let poll = trusted
                ? claude.poll(documentNames: names, windowName: WindowTitles.title(pid: target.pid, windowNumber: target.windowNumber, bounds: target.bounds), now: now)
                : claude.poll(windowTitle: nil, now: now)
            var result = poll.snapshot.map { shown(claudeCapsule($0, now: now), id: poll.sessionID) } ?? waiting(poll.error, id: poll.sessionID)
            if trusted { addPanes(to: &result, target: target, focusedTitle: poll.title, now: now) }
            return result
        case .openCode:
            let read = openCodeWindow.read(target, trusted: trusted, reader: openCode)
            return read.capsule.map { shown($0, id: read.id) } ?? waiting(read.error, id: read.id)
        case .deepSeekHarness, .antigravity, .paseo:
            let title = trusted ? WindowTitles.title(pid: target.pid, windowNumber: target.windowNumber, bounds: target.bounds) : nil
            let read: AppRead
            switch target.app {
            case .deepSeekHarness: read = deepSeek.read(windowTitle: title)
            case .antigravity: read = antigravity.read(windowTitle: title)
            default:
                read = paseo.read(windowTitle: title, claude: { [self] id, title in
                    claude.read(sessionID: id, title: title, now: now).map { claudeCapsule($0, now: now) }
                }, codex: { [self] id in paseoCodex.capsule(threadID: id, now: now) })
            }
            var result = read.capsule.map { shown($0, id: read.id) } ?? waiting(read.error, id: read.id)
            if target.app == .paseo { result.paseoProvider = paseo.lastFrontProvider }
            return result
        }
    }

    /// ClaudeDesktopSource.ReadPanes/Panes: the document names only the focused pane's session, so each pane's comes
    /// from its header button labels; the unfocused panes' chats are read for their own capsules.
    private func addPanes(to result: inout FeedResult, target: FeedTarget, focusedTitle: String?, now: Date) {
        let reading = paneReader.read(pid: target.pid, windowNumber: target.windowNumber, bounds: target.bounds, now: now)
        let facts = ClaudePanes.facts(panes: reading.panes, plugins: reading.plugins, rails: reading.rails)
        guard !facts.isEmpty else { return }
        let entries = claude.index.entries()
        let titles = facts.map { fact in fact.labels.lazy.compactMap { ClaudeSessions.matchLabelTitle(entries, label: $0) }.first }
        result.panes = ClaudePanes.panes(facts, titles: titles, window: target.bounds, focusedTitle: focusedTitle)
        for (i, pane) in result.panes.enumerated() where !pane.focused {
            guard let title = pane.title, let id = ClaudeSessions.matchUniqueTitle(entries, title: title),
                  let snapshot = claude.read(sessionID: id, title: title, now: now) else { continue }
            result.paneLines[i] = TurnPresentation.create(claudeCapsule(snapshot, now: now))
        }
    }

    /// ClaudeDesktop.cs:614-619: cache line, note, bar and alert from the session's cache state; the DeepSeek
    /// worker's rows when the session started it.
    private func claudeCapsule(_ snapshot: ClaudeSessionSnapshot, now: Date) -> CapsuleData {
        var data = snapshot.capsule
        if let cache = snapshot.cache {
            data.historyFooter = CacheStatusText.joinLines(
                CacheStatusText.line(sessionInput: cache.sessionInput, sessionCached: cache.sessionCached,
                                     lastRequest: cache.lastRequest, ttlMinutes: cache.ttlMinutes,
                                     lastContext: cache.lastContext, compacted: cache.compacted, now: now), data.historyFooter)
            data.cacheNote = CacheStatusText.capsuleNote(lastRequest: cache.lastRequest, ttlMinutes: cache.ttlMinutes,
                                                         lastContext: cache.lastContext, compacted: cache.compacted, now: now)
            data.cacheAlert = CacheStatusText.capsuleAlert(lastRequest: cache.lastRequest, ttlMinutes: cache.ttlMinutes, now: now)
            data.cacheBar = CacheStatusText.capsuleBar(lastRequest: cache.lastRequest, ttlMinutes: cache.ttlMinutes, now: now)
        }
        let calls = snapshot.workerCalls + workers.subagentCalls(mainLog: snapshot.logPath, now: now)
        if let worker = workers.latest(now: now, calls: calls) { data.workers = worker.workerLines() }
        return data
    }
}
