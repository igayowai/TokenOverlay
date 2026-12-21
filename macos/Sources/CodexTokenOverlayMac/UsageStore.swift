import Darwin
import Foundation
import Security
import CodexTokenCore

/// Reads the three limit sources in the background and keeps the latest numbers.
/// Codex: every 55 s while Codex is in use (front or worked within 3 min), else every 10 min (Windows rule).
/// Coming back into use (either), the next tick asks at once (Windows `resumed`).
/// Claude: every 110 s while Claude is in use, else every 20 min, and 15 min after a refusal (WeeklyUsage.cs: once a
/// minute drew refusals with two devices on one account). Each OpenCode Go key: once a minute (Windows rule).
/// Antigravity's own limits (for the menu-bar pills only): every 60 s while in use or its local server is running,
/// else every 5 min (via `agy usage --json` fallback when the app is closed); a failed read keeps the last one.
final class UsageStore {
    static let version = "0.11.0-mac"
    static let workFolder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("TokenOverlay/work", isDirectory: true)
    }()

    /// `checkedAt`: when it was last asked, failed or not (the Ctrl list table's title time).
    struct GoEntry { let name: String; var reading: UsageReading; var checkedAt = Date() }

    enum GoKeyAddOutcome {
        case saved(name: String)
        case listFailed
        case duplicate(name: String)
        case saveFailed(name: String, status: OSStatus)
    }

    struct ActivitySnapshot {
        var codex = false
        var claude = false
        var antigravity = false
        var antigravityHasHub = false
    }

    private let codexQueue = DispatchQueue(label: "TokenOverlay.usage.codex", qos: .utility)
    private let claudeQueue = DispatchQueue(label: "TokenOverlay.usage.claude", qos: .utility)
    private let goQueue = DispatchQueue(label: "TokenOverlay.usage.go", qos: .utility)
    private let silkQueue = DispatchQueue(label: "TokenOverlay.usage.silk", qos: .utility)
    private let antigravityQueue = DispatchQueue(label: "TokenOverlay.usage.antigravity", qos: .utility)
    private let activityQueue = DispatchQueue(label: "TokenOverlay.usage.activity", qos: .utility)
    private let accountProbe = AccountProbe.standard()
    private let lock = NSLock()
    private var _codex = UsageReading()
    private var _codexFromLog = false
    private var _codexCredits: Int?
    private var _claude = UsageReading()
    private var _claudeNote: String?
    private var _go: [GoEntry] = []
    private var _goNames: [String] = []
    private var _goNamesLoaded = false
    private var goBackoffUntil: [String: Date] = [:]
    private var goGen: UInt64 = 0
    private var _silk = SilkComputeReading()
    private var _silkSource: SilkComputeKeySource?
    private var _silkHasManualKey = false
    private var _silkCheckedAt: Date?
    private var silkBackoffUntil: Date?
    private var silkGen: UInt64 = 0
    private var _antigravity: AntigravityQuota.Reading?
    private var _activity = ActivitySnapshot()
    private var activityBusy = false
    private var lastActivityScanUptime: TimeInterval?
    private var lastActivityWallClock: (wall: Date, uptime: TimeInterval)?
    private var activityInvalidationGen: UInt64 = 0
    private var activityWatchersActive = false
    private var claudeActivityWatcher: AppDirectoryWatcher?
    private var codexActivityWatcher: AppDirectoryWatcher?
    // Activity watcher scan state (accessed exclusively on `activityQueue`).
    private var lastAppliedInvalidationGen: UInt64 = 0
    private var lastActivityQueueClock: (wall: Date, uptime: TimeInterval)?
    private var hasScannedClaudeActivity = false
    private var lastClaudeActivityResult = false
    private var lastClaudeActivityHasSymlinks = false
    private var lastClaudeActivitySawFutureMtime = false
    private var lastClaudeActivityGen: UInt64?
    private var lastClaudeActivityScanUptime: TimeInterval?
    private var hasScannedCodexActivity = false
    private var lastCodexActivityResult = false
    private var lastCodexActivityHasSymlinks = false
    private var lastCodexActivitySawFutureMtime = false
    private var lastCodexActivityGen: UInt64?
    private var lastCodexActivityScanUptime: TimeInterval?
    private static let activityWatcherFallbackSeconds: TimeInterval = 300
    private var busy: Set<String> = []
    private var next: [String: Date] = [:]
    private var antigravityAt: Date?
    private var accountGen: UInt64 = 0
    private var refreshGen: UInt64 = 0
    private var sourceGen: [String: UInt64] = [:]
    private var latestCodexInUse = false
    private var latestClaudeInUse = false
    private var codexResume = ResumeWatch(), claudeResume = ResumeWatch(), antigravityResume = ResumeWatch()
    var onChange: (() -> Void)?
    /// Each Claude usage API answer (with the Claude account key captured just before fetching) and each Codex
    /// app-server answer as read (not the log fallback), on the reading queue, for the week split (WeeklyFeed).
    var onClaudeRead: ((UsageReading, Date, String?) -> Void)?
    var onCodexRead: ((UsageReading, Int?, Date) -> Void)?

    var codex: UsageReading { lock.withLock { _codex } }
    var codexFromLog: Bool { lock.withLock { _codexFromLog } }
    /// Codex's reset credits from the last answer that gave them (CodexWeekly._resetCredits); nil = not known.
    var codexCredits: Int? { lock.withLock { _codexCredits } }
    var claude: UsageReading { lock.withLock { _claude } }
    var claudeNote: String? { lock.withLock { _claudeNote } }
    var go: [GoEntry] { lock.withLock { _go } }
    /// Cached keychain key names for OpenCode Go, loaded and refreshed off the main thread on `goQueue`.
    var goNames: [String] { lock.withLock { _goNames } }
    var goNamesLoaded: Bool { lock.withLock { _goNamesLoaded } }
    var silk: SilkComputeReading { lock.withLock { _silk } }
    var silkSource: SilkComputeKeySource? { lock.withLock { _silkSource } }
    var silkHasManualKey: Bool { lock.withLock { _silkHasManualKey } }
    var silkCheckedAt: Date? { lock.withLock { _silkCheckedAt } }
    var silkConfigured: Bool { lock.withLock { _silkSource != nil || _silkHasManualKey || _silk.balance != nil } }
    var antigravity: AntigravityQuota.Reading? { lock.withLock { _antigravity } }

    init() {
        goQueue.async { [weak self] in
            guard let self else { return }
            if case .success(let names) = GoKeys.namesResult() {
                self.lock.withLock {
                    self._goNames = names
                    self._goNamesLoaded = true
                }
                DispatchQueue.main.async { self.onChange?() }
            }
        }
    }

    deinit {
        stop()
    }

    private static func claudeActivityRoots() -> [String] {
        let env = ProcessInfo.processInfo.environment
        let claudeBase: URL
        if let configured = env["CLAUDE_CONFIG_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines), !configured.isEmpty {
            claudeBase = URL(fileURLWithPath: configured, isDirectory: true)
        } else {
            claudeBase = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
        }
        return [claudeBase.appendingPathComponent("projects", isDirectory: true).path]
    }

    private static func codexActivityRoots() -> [String] {
        let codexHome = URL(fileURLWithPath: SessionPathResolver.resolveCodexHome(), isDirectory: true)
        return [
            codexHome.appendingPathComponent("sessions", isDirectory: true).path,
            codexHome.appendingPathComponent("archived_sessions", isDirectory: true).path,
        ]
    }

    private static func existingCanonicalDirectories(_ roots: [String]) -> [String] {
        var existing: [String] = []
        var seen = Set<String>()
        for root in roots where !root.isEmpty {
            let canonical = AppDirectoryWatcher.canonicalPath(root)
            var st = stat()
            if stat(canonical, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, seen.insert(canonical).inserted {
                existing.append(canonical)
            }
        }
        return existing
    }

    private func reconcileActivityWatcher(
        current: AppDirectoryWatcher?,
        requestedRoots: [String],
        existingCanonical: [String],
        label: String,
        replace: (AppDirectoryWatcher?) -> AppDirectoryWatcher?
    ) -> AppDirectoryWatcher? {
        let needsRecreate: Bool
        if let current {
            needsRecreate = !current.isHealthy || current.watchedRoots != existingCanonical
        } else {
            needsRecreate = !existingCanonical.isEmpty
        }
        guard needsRecreate else { return current }
        let next: AppDirectoryWatcher? = existingCanonical.isEmpty
            ? nil
            : AppDirectoryWatcher(roots: requestedRoots, suffix: ".jsonl", label: label)
        let (installed, old) = lock.withLock { () -> (AppDirectoryWatcher?, AppDirectoryWatcher?) in
            guard activityWatchersActive else { return (nil, nil) }
            return (next, replace(next))
        }
        if installed == nil {
            next?.stop()
        }
        if let old, old !== installed {
            old.stop()
        }
        return installed
    }

    /// Starts FSEvents watchers on `~/.claude/projects` and `~/.codex/{sessions,archived_sessions}`
    /// so idle `activitySnapshot` passes skip redundant directory walks with 0 syscalls.
    func startActivityWatchers() {
        let claudeRoots = Self.claudeActivityRoots()
        let codexRoots = Self.codexActivityRoots()
        let claudeWatcher = AppDirectoryWatcher(roots: claudeRoots, suffix: ".jsonl", label: "TokenOverlay.usage.claudeWatch")
        let codexWatcher = AppDirectoryWatcher(roots: codexRoots, suffix: ".jsonl", label: "TokenOverlay.usage.codexWatch")
        let old: (AppDirectoryWatcher?, AppDirectoryWatcher?) = lock.withLock {
            let prev = (claudeActivityWatcher, codexActivityWatcher)
            activityWatchersActive = true
            activityInvalidationGen &+= 1
            lastActivityScanUptime = nil
            claudeActivityWatcher = claudeWatcher
            codexActivityWatcher = codexWatcher
            return prev
        }
        old.0?.stop()
        old.1?.stop()
    }

    func stop() {
        let current: (AppDirectoryWatcher?, AppDirectoryWatcher?) = lock.withLock {
            activityWatchersActive = false
            activityInvalidationGen &+= 1
            let prev = (claudeActivityWatcher, codexActivityWatcher)
            claudeActivityWatcher = nil
            codexActivityWatcher = nil
            return prev
        }
        current.0?.stop()
        current.1?.stop()
    }

    /// Returns cached recent-activity flags without blocking the main thread, scheduling a background refresh
    /// on `activityQueue` at most once every 25 seconds (monotonic uptime; immediately invalidated on wall-clock jump).
    func activitySnapshot(now: Date = Date()) -> ActivitySnapshot {
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let (snapshot, shouldScan) = lock.withLock { () -> (ActivitySnapshot, Bool) in
            let wallJumped: Bool
            if let prev = lastActivityWallClock {
                let wallDelta = now.timeIntervalSince(prev.wall)
                let uptimeDelta = nowUptime - prev.uptime
                wallJumped = wallDelta < 0 || abs(wallDelta - uptimeDelta) >= 2.0
            } else {
                wallJumped = false
            }
            lastActivityWallClock = (now, nowUptime)
            if wallJumped {
                activityInvalidationGen &+= 1
                lastActivityScanUptime = nil
            }
            let due = !activityBusy && (lastActivityScanUptime == nil || nowUptime - lastActivityScanUptime! >= 25)
            if due {
                activityBusy = true
                lastActivityScanUptime = nowUptime
            }
            return (_activity, due)
        }
        if shouldScan {
            activityQueue.async { [weak self] in
                autoreleasepool {
                    guard let self else { return }
                    let scanNow = Date()
                    let scanUptime = ProcessInfo.processInfo.systemUptime
                    let (watchersActive, initialClaudeWatcher, initialCodexWatcher, invalidationGen) = self.lock.withLock {
                        (self.activityWatchersActive, self.claudeActivityWatcher, self.codexActivityWatcher, self.activityInvalidationGen)
                    }
                    let queueWallJumped: Bool
                    if let prev = self.lastActivityQueueClock {
                        let wallDelta = scanNow.timeIntervalSince(prev.wall)
                        let uptimeDelta = scanUptime - prev.uptime
                        queueWallJumped = wallDelta < 0 || abs(wallDelta - uptimeDelta) >= 2.0
                    } else {
                        queueWallJumped = false
                    }
                    self.lastActivityQueueClock = (scanNow, scanUptime)
                    if queueWallJumped || invalidationGen != self.lastAppliedInvalidationGen {
                        self.lastAppliedInvalidationGen = invalidationGen
                        self.hasScannedCodexActivity = false
                        self.lastCodexActivityGen = nil
                        self.lastCodexActivityScanUptime = nil
                        self.lastCodexActivityHasSymlinks = false
                        self.lastCodexActivitySawFutureMtime = false
                        self.hasScannedClaudeActivity = false
                        self.lastClaudeActivityGen = nil
                        self.lastClaudeActivityScanUptime = nil
                        self.lastClaudeActivityHasSymlinks = false
                        self.lastClaudeActivitySawFutureMtime = false
                    }

                    let codexRoots = Self.codexActivityRoots()
                    let codexExistingCanonical = Self.existingCanonicalDirectories(codexRoots)
                    let codexWorked: Bool
                    let canSkipCodex: Bool = {
                        guard let watcher = initialCodexWatcher,
                              watcher.isHealthy,
                              watcher.allRequestedRootsWatched,
                              watcher.watchedRoots == codexExistingCanonical,
                              self.hasScannedCodexActivity,
                              !self.lastCodexActivityResult,
                              !self.lastCodexActivityHasSymlinks,
                              !self.lastCodexActivitySawFutureMtime,
                              let lastGen = self.lastCodexActivityGen,
                              let lastUptime = self.lastCodexActivityScanUptime,
                              scanUptime - lastUptime < Self.activityWatcherFallbackSeconds else {
                            return false
                        }
                        let peek = watcher.peekGeneration()
                        return peek.generation == lastGen && !peek.mustRescan
                    }()
                    if canSkipCodex {
                        codexWorked = false
                    } else {
                        let activeWatcher: AppDirectoryWatcher?
                        if watchersActive {
                            activeWatcher = self.reconcileActivityWatcher(
                                current: initialCodexWatcher,
                                requestedRoots: codexRoots,
                                existingCanonical: codexExistingCanonical,
                                label: "TokenOverlay.usage.codexWatch",
                                replace: { next in
                                    let prev = self.codexActivityWatcher
                                    self.codexActivityWatcher = next
                                    return prev
                                }
                            )
                        } else {
                            activeWatcher = initialCodexWatcher
                        }
                        let preGen = activeWatcher?.drain().generation
                        let meta = CodexRateLimits.workedRecentlyMeta(now: scanNow)
                        codexWorked = meta.worked
                        self.hasScannedCodexActivity = (activeWatcher?.isHealthy == true) && (activeWatcher?.allRequestedRootsWatched == true)
                        self.lastCodexActivityGen = preGen
                        self.lastCodexActivityScanUptime = scanUptime
                        self.lastCodexActivityHasSymlinks = meta.hasSymlinks
                        self.lastCodexActivitySawFutureMtime = meta.sawFutureMtime
                    }
                    self.lastCodexActivityResult = codexWorked

                    let claudeRoots = Self.claudeActivityRoots()
                    let claudeExistingCanonical = Self.existingCanonicalDirectories(claudeRoots)
                    let claudeWorked: Bool
                    let canSkipClaude: Bool = {
                        guard let watcher = initialClaudeWatcher,
                              watcher.isHealthy,
                              watcher.allRequestedRootsWatched,
                              watcher.watchedRoots == claudeExistingCanonical,
                              self.hasScannedClaudeActivity,
                              !self.lastClaudeActivityResult,
                              !self.lastClaudeActivityHasSymlinks,
                              !self.lastClaudeActivitySawFutureMtime,
                              let lastGen = self.lastClaudeActivityGen,
                              let lastUptime = self.lastClaudeActivityScanUptime,
                              scanUptime - lastUptime < Self.activityWatcherFallbackSeconds else {
                            return false
                        }
                        let peek = watcher.peekGeneration()
                        return peek.generation == lastGen && !peek.mustRescan
                    }()
                    if canSkipClaude {
                        claudeWorked = false
                    } else {
                        let activeWatcher: AppDirectoryWatcher?
                        if watchersActive {
                            activeWatcher = self.reconcileActivityWatcher(
                                current: initialClaudeWatcher,
                                requestedRoots: claudeRoots,
                                existingCanonical: claudeExistingCanonical,
                                label: "TokenOverlay.usage.claudeWatch",
                                replace: { next in
                                    let prev = self.claudeActivityWatcher
                                    self.claudeActivityWatcher = next
                                    return prev
                                }
                            )
                        } else {
                            activeWatcher = initialClaudeWatcher
                        }
                        let preGen = activeWatcher?.drain().generation
                        let meta = ClaudeUsage.workedRecentlyMeta(now: scanNow)
                        claudeWorked = meta.worked
                        self.hasScannedClaudeActivity = (activeWatcher?.isHealthy == true) && (activeWatcher?.allRequestedRootsWatched == true)
                        self.lastClaudeActivityGen = preGen
                        self.lastClaudeActivityScanUptime = scanUptime
                        self.lastClaudeActivityHasSymlinks = meta.hasSymlinks
                        self.lastClaudeActivitySawFutureMtime = meta.sawFutureMtime
                    }
                    self.lastClaudeActivityResult = claudeWorked

                    let updated = ActivitySnapshot(
                        codex: codexWorked,
                        claude: claudeWorked,
                        antigravity: AntigravityQuota.workedRecently(now: scanNow),
                        antigravityHasHub: AntigravityQuota.hub() != nil
                    )
                    self.lock.withLock {
                        self._activity = updated
                        self.activityBusy = false
                    }
                }
            }
        }
        return snapshot
    }

    /// Called every few seconds from the main thread.
    func tick(now: Date = Date(), codexRunning: Bool = true, codexInUse: Bool, claudeInUse: Bool, antigravityInUse: Bool = false, latestCodexLog: String?, pills: Bool = false, hasAntigravityHub: Bool? = nil) {
        _ = codexRunning
        // Back from a pause: ask at once (Windows `resumed`); Claude not while a refusal's wait runs (Windows: only when the
        // last answer was "정상").
        let refused = claude.problem?.contains("거절") == true
        let hasHub = pills && (hasAntigravityHub ?? lock.withLock { _activity.antigravityHasHub })
        lock.withLock {
            latestCodexInUse = codexInUse
            latestClaudeInUse = claudeInUse
        }
        let codexBack = codexResume.resumed(codexInUse), claudeBack = claudeResume.resumed(claudeInUse) && !refused
        let antigravityBack = pills && antigravityResume.resumed(antigravityInUse || hasHub)
        if codexBack || claudeBack || antigravityBack {
            lock.withLock {
                if codexBack && !busy.contains("codex") { next["codex"] = nil; sourceGen["codex", default: 0] &+= 1 }
                if claudeBack && !busy.contains("claude") { next["claude"] = nil; sourceGen["claude", default: 0] &+= 1 }
                if antigravityBack && !busy.contains("antigravity") { antigravityAt = nil; sourceGen["antigravity", default: 0] &+= 1 }
            }
        }
        run("codex", on: codexQueue, now: now) { [weak self] capturedAccountGen in
            guard let self else { return (600, false) }
            self.readCodex(log: latestCodexLog, capturedAccountGen: capturedAccountGen)
            let active = self.lock.withLock { self.latestCodexInUse }
            return (active ? 55 : 600, false)
        }
        run("claude", on: claudeQueue, now: now) { [weak self] capturedAccountGen in
            guard let self else { return (20 * 60, false) }
            let nowRefused = self.readClaude(capturedAccountGen: capturedAccountGen)
            let active = self.lock.withLock { self.latestClaudeInUse }
            return (Self.claudeInterval(inUse: active, refused: nowRefused), nowRefused)
        }
        run("go", on: goQueue, now: now) { [weak self] _ in
            self?.readGo()
            return (60, false)
        }
        run("silk", on: silkQueue, now: now) { [weak self] _ in
            self?.readSilk()
            return (60, false)
        }
        if pills {
            runAntigravity(now: now, every: Self.antigravityInterval(inUse: antigravityInUse, hasHub: hasHub))
        }
    }

    static func claudeInterval(inUse: Bool, refused: Bool) -> TimeInterval {
        refused ? 15 * 60 : inUse ? 110 : 20 * 60
    }

    static func antigravityInterval(inUse: Bool, hasHub: Bool) -> TimeInterval {
        (inUse || hasHub) ? 60 : 300
    }

    /// True when a Claude Code session log under `$CLAUDE_CONFIG_DIR/projects` or `~/.claude/projects` changed within 3 minutes.
    static func claudeWorkedRecently(now: Date = Date()) -> Bool {
        ClaudeUsage.workedRecently(now: now)
    }

    /// Forget the schedule so the next tick reads everything (preserving per-key Go and Silk 429 backoffs).
    func refreshAll() {
        lock.withLock {
            refreshGen &+= 1
            goGen &+= 1
            silkGen &+= 1
            next.removeAll()
            antigravityAt = nil
        }
    }

    /// Reschedules Silk Compute polling immediately, optionally clearing any active 429 backoff.
    func refreshSilk(clearingBackoff: Bool = false) {
        lock.withLock {
            silkGen &+= 1
            sourceGen["silk", default: 0] &+= 1
            if clearingBackoff { silkBackoffUntil = nil }
            next["silk"] = nil
        }
    }

    /// Saves or updates the manual Silk Compute key in Keychain on `silkQueue` and triggers an immediate re-poll.
    func saveSilkKey(key: String, completion: @escaping (OSStatus) -> Void) {
        silkQueue.async { [weak self] in
            guard let self else { return }
            let status = SilkComputeKeys.saveStatus(key)
            if status == errSecSuccess {
                self.lock.withLock {
                    self._silkHasManualKey = true
                    self._silkSource = .keychain
                    self._silk = SilkComputeReading()
                    self._silkCheckedAt = nil
                    self.silkBackoffUntil = nil
                }
                self.refreshSilk(clearingBackoff: true)
                DispatchQueue.main.async {
                    self.onChange?()
                    completion(status)
                }
            } else {
                DispatchQueue.main.async { completion(status) }
            }
        }
    }

    /// Deletes the manual Silk Compute key from Keychain on `silkQueue`, falling back to OpenCode config if present.
    func removeSilkKey(completion: @escaping (Bool) -> Void) {
        silkQueue.async { [weak self] in
            guard let self else { return }
            let deleted = SilkComputeKeys.delete()
            let hasManual = SilkComputeKeys.hasKeychainKey()
            let fallback = SilkComputeKeys.resolveKey(keychainRead: { hasManual ? SilkComputeKeys.readKeychain() : nil })
            self.lock.withLock {
                self._silkHasManualKey = hasManual
                self._silkSource = fallback?.source
                self._silk = SilkComputeReading()
                self._silkCheckedAt = nil
                self.silkBackoffUntil = nil
            }
            self.refreshSilk(clearingBackoff: true)
            DispatchQueue.main.async {
                self.onChange?()
                completion(deleted)
            }
        }
    }

    /// Reschedules OpenCode Go polling immediately, clearing 429 backoff only for `name` (leaving other keys intact).
    func refreshGo(clearingBackoffFor name: String? = nil) {
        lock.withLock {
            goGen &+= 1
            sourceGen["go", default: 0] &+= 1
            if let name { goBackoffUntil.removeValue(forKey: name) }
            next["go"] = nil
        }
    }

    /// Serializes key naming and keychain insertion on `goQueue`. Refuses to save if listing existing keys fails,
    /// and uses add-only (`GoKeys.addStatus`, without `-U`) so an existing key is never overwritten.
    func addGoKey(key: String, completion: @escaping (GoKeyAddOutcome) -> Void) {
        goQueue.async { [weak self] in
            guard let self else { return }
            let existing: [String]
            switch GoKeys.namesResult() {
            case .success(let names):
                existing = names
                self.lock.withLock {
                    self._goNames = names
                    self._goNamesLoaded = true
                }
            case .failure:
                DispatchQueue.main.async { completion(.listFailed) }
                return
            }
            let name = GoKeys.nextName(existing: existing)
            let status = GoKeys.addStatus(name, key: key)
            if status == errSecSuccess {
                let updatedNames: [String]
                if case .success(let refreshed) = GoKeys.namesResult() {
                    updatedNames = refreshed
                } else {
                    updatedNames = (existing + [name]).sorted()
                }
                self.lock.withLock {
                    self._goNames = updatedNames
                    self._goNamesLoaded = true
                }
                self.refreshGo(clearingBackoffFor: name)
                DispatchQueue.main.async {
                    self.onChange?()
                    completion(.saved(name: name))
                }
            } else if status == errSecDuplicateItem {
                DispatchQueue.main.async { completion(.duplicate(name: name)) }
            } else {
                DispatchQueue.main.async { completion(.saveFailed(name: name, status: status)) }
            }
        }
    }

    /// Serializes keychain deletion on `goQueue`, updates `goNames` cache, and clears backoff only for the deleted key.
    func removeGoKey(name: String, completion: @escaping (Bool) -> Void) {
        goQueue.async { [weak self] in
            guard let self else { return }
            let deleted = GoKeys.delete(name)
            if case .success(let refreshed) = GoKeys.namesResult() {
                self.lock.withLock {
                    self._goNames = refreshed
                    self._goNamesLoaded = true
                }
            } else if deleted {
                self.lock.withLock {
                    self._goNames.removeAll { $0 == name }
                }
            }
            self.refreshGo(clearingBackoffFor: name)
            DispatchQueue.main.async {
                self.onChange?()
                completion(deleted)
            }
        }
    }

    /// Account switched: invalidate in-flight reads from the old account and drop cached account state.
    func resetForAccountChange() {
        lock.withLock {
            accountGen &+= 1
            refreshGen &+= 1
            next.removeAll()
            antigravityAt = nil
            sourceGen.removeAll()
            _codex = UsageReading()
            _codexFromLog = false
            _codexCredits = nil
            _claude = UsageReading()
            _claudeNote = nil
        }
    }

    private func runAntigravity(now: Date, every: TimeInterval) {
        let token: (account: UInt64, refresh: UInt64)? = lock.withLock {
            guard !busy.contains("antigravity") else { return nil }
            if let last = antigravityAt, now.timeIntervalSince(last) < every { return nil }
            busy.insert("antigravity")
            return (accountGen, refreshGen)
        }
        guard let token else { return }
        antigravityQueue.async { [weak self] in
            autoreleasepool {
                self?.readAntigravity()
                let finishedAt = Date()
                self?.lock.withLock {
                    guard let self else { return }
                    self.busy.remove("antigravity")
                    if self.accountGen == token.account && self.refreshGen == token.refresh {
                        self.antigravityAt = finishedAt
                    }
                }
                DispatchQueue.main.async { self?.onChange?() }
            }
        }
    }

    private func run(_ name: String, on queue: DispatchQueue, now: Date,
                     _ work: @escaping (UInt64) -> (delay: TimeInterval, refused: Bool)) {
        let token: (account: UInt64, refresh: UInt64, source: UInt64)? = lock.withLock {
            guard !busy.contains(name), now >= (next[name] ?? .distantPast) else { return nil }
            busy.insert(name)
            return (accountGen, refreshGen, sourceGen[name, default: 0])
        }
        guard let token else { return }
        queue.async { [weak self] in
            autoreleasepool {
                let result = work(token.account)
                let finishedAt = Date()
                self?.lock.withLock {
                    guard let self else { return }
                    self.busy.remove(name)
                    if name == "claude" && result.refused {
                        if self.accountGen == token.account {
                            self.next[name] = finishedAt.addingTimeInterval(Self.claudeInterval(inUse: false, refused: true))
                        }
                    } else if self.accountGen == token.account && self.refreshGen == token.refresh
                                && self.sourceGen[name, default: 0] == token.source {
                        self.next[name] = finishedAt.addingTimeInterval(result.delay)
                    }
                }
                DispatchQueue.main.async { self?.onChange?() }
            }
        }
    }

    private func readCodex(log: String?, capturedAccountGen: UInt64) {
        let now = Date()
        var reading: UsageReading
        var fromLog = false
        var credits: Int?
        if let cli = CodexRateLimits.findCLI() {
            if let answer = CodexRateLimits.ask(cli: cli, workFolder: Self.workFolder, version: Self.version) {
                reading = CodexRateLimits.parseAnswer(answer)
                if !reading.windows.isEmpty { reading.readAt = now; credits = CodexRateLimits.parseCredits(answer) }
            } else {
                reading = UsageReading(problem: "Codex 응답 없음")
            }
        } else {
            reading = UsageReading(problem: CodexRateLimits.appClosed)
        }
        guard lock.withLock({ accountGen == capturedAccountGen }) else { return }
        onCodexRead?(reading, credits, now)
        if reading.windows.isEmpty,
           let fallback = CodexRateLimits.latestLogReading(preferredPath: log) {
            reading = UsageReading(windows: fallback.windows,
                                   problem: "Codex 기록의 마지막 값 (\(UsageFormat.clock(fallback.written)))",
                                   readAt: fallback.written)
            fromLog = true
        }
        lock.withLock {
            guard accountGen == capturedAccountGen else { return }
            _codex = fromLog || !reading.windows.isEmpty ? reading : _codex.merged(with: reading)
            _codexFromLog = fromLog
            if !reading.windows.isEmpty && !fromLog { _codexCredits = credits }
        }
    }

    private var renewNext = Date.distantPast

    /// Returns true when the final reading was refused (triggers 15-minute backoff).
    private func readClaude(capturedAccountGen: UInt64) -> Bool {
        let now = Date()
        let cli = ClaudeUsage.findCLI()
        var note: String?
        if let cli {
            // At most every 30 minutes, as on Windows (readClaude runs on claudeQueue alone).
            note = ClaudeUsage.renewGated(now: now, next: &renewNext, readExpiry: {
                ClaudeUsage.readCredentials().flatMap { ClaudeUsage.readToken($0, now: .distantPast).expiresAtMs }
            }, run: { arguments, timeout in
                ClaudeUsage.runCLI(cli, arguments: arguments, timeout: timeout, workFolder: Self.workFolder)
            })
        }
        let capturedClaudeAccount = accountProbe.claudeCode().key ?? accountProbe.claudeInUse().key
        var reading = ClaudeUsage.fetch(now: Date())
        if note == nil, reading.problem?.contains("(HTTP 401)") == true, let cli,
           lock.withLock({ accountGen == capturedAccountGen }) {
            let forced = ClaudeUsage.renewForced(now: Date(), next: &renewNext, readTokenKey: {
                ClaudeUsage.readCredentials().flatMap { json in
                    let token = ClaudeUsage.readToken(json, now: .distantPast)
                    return token.value.map { "\($0)|\(token.expiresAtMs ?? 0)" }
                }
            }, run: { arguments, timeout in
                ClaudeUsage.runCLI(cli, arguments: arguments, timeout: timeout, workFolder: Self.workFolder)
            })
            if forced.attempted {
                note = forced.note
                reading = ClaudeUsage.fetch(now: Date())
            }
        }
        let afterClaudeAccount = accountProbe.claudeCode().key ?? accountProbe.claudeInUse().key
        guard lock.withLock({ accountGen == capturedAccountGen }) else { return false }
        onClaudeRead?(reading, Date(), capturedClaudeAccount)
        if let before = capturedClaudeAccount, let after = afterClaudeAccount, before != after {
            return false
        }
        lock.withLock {
            guard accountGen == capturedAccountGen else { return }
            _claude = _claude.merged(with: reading)
            if let note { _claudeNote = note }
            if reading.problem == nil && !reading.windows.isEmpty && _claudeNote?.contains("실패") == true {
                _claudeNote = nil
            }
        }
        return reading.problem?.contains("거절") == true
    }

    private func readAntigravity() {
        final class Box: @unchecked Sendable { var reading: AntigravityQuota.Reading? }
        let box = Box(), done = DispatchSemaphore(value: 0)
        Task.detached {
            box.reading = await AntigravityQuota.read()
            done.signal()
        }
        done.wait()
        guard let reading = box.reading else { return }
        lock.withLock { _antigravity = reading }
    }

    private func readGo() {
        let startNow = Date()
        let (capturedGoGen, previousEntries, backoffs) = lock.withLock {
            (goGen,
             Dictionary(_go.map { ($0.name, $0) }, uniquingKeysWith: { _, latest in latest }),
             goBackoffUntil)
        }
        let names: [String]
        switch GoKeys.namesResult() {
        case .success(let listed):
            names = listed
            lock.withLock {
                _goNames = listed
                _goNamesLoaded = true
            }
        case .failure:
            lock.withLock {
                goBackoffUntil = goBackoffUntil.filter { $0.value > startNow }
            }
            return
        }
        var results: [(name: String, reading: UsageReading, checkedAt: Date, skippedBackoff: Bool)] = []
        var newBackoffs: [String: Date] = [:]
        var clearedBackoffs = Set<String>()
        for name in names {
            if let until = backoffs[name], startNow < until {
                if let prev = previousEntries[name] {
                    results.append((name: name, reading: prev.reading, checkedAt: prev.checkedAt, skippedBackoff: true))
                } else {
                    results.append((name: name, reading: UsageReading(problem: "요청 제한 (HTTP 429)"), checkedAt: startNow, skippedBackoff: true))
                }
                continue
            }
            guard let key = GoKeys.read(name) else {
                results.append((name: name, reading: UsageReading(problem: "키를 키체인에서 못 읽음"), checkedAt: Date(), skippedBackoff: false))
                continue
            }
            let fetchNow = Date()
            let reading = OpenCodeGo.fetch(key: key, now: fetchNow)
            if let retryAfter = reading.retryAfter, retryAfter > 0 {
                newBackoffs[name] = fetchNow.addingTimeInterval(retryAfter)
            } else {
                clearedBackoffs.insert(name)
            }
            results.append((name: name, reading: reading, checkedAt: fetchNow, skippedBackoff: false))
        }
        let finishNow = Date()
        lock.withLock {
            guard goGen == capturedGoGen else { return }
            let previous = Dictionary(_go.map { ($0.name, $0.reading) }, uniquingKeysWith: { _, latest in latest })
            let activeNames = Set(names)
            var mergedBackoffs = goBackoffUntil.filter { activeNames.contains($0.key) && $0.value > finishNow && !clearedBackoffs.contains($0.key) }
            for (name, until) in newBackoffs where activeNames.contains(name) && until > finishNow {
                mergedBackoffs[name] = until
            }
            goBackoffUntil = mergedBackoffs
            _go = results.map { entry in
                if entry.skippedBackoff {
                    return GoEntry(name: entry.name, reading: entry.reading, checkedAt: entry.checkedAt)
                }
                let authFailed = entry.reading.problem == "키가 맞지 않음" || entry.reading.problem == "구독 확인 안 됨"
                let reading = authFailed ? entry.reading : (previous[entry.name]?.merged(with: entry.reading) ?? entry.reading)
                return GoEntry(name: entry.name, reading: reading, checkedAt: entry.checkedAt)
            }
        }
    }

    private func readSilk() {
        let startNow = Date()
        let (capturedSilkGen, backoffUntil) = lock.withLock { (silkGen, silkBackoffUntil) }
        let hasManual = SilkComputeKeys.hasKeychainKey()
        let resolved = SilkComputeKeys.resolveKey(keychainRead: { hasManual ? SilkComputeKeys.readKeychain() : nil })
        guard let resolved else {
            lock.withLock {
                guard silkGen == capturedSilkGen else { return }
                _silk = SilkComputeReading()
                _silkSource = nil
                _silkHasManualKey = hasManual
                _silkCheckedAt = nil
                silkBackoffUntil = nil
            }
            return
        }
        if let until = backoffUntil, startNow < until {
            lock.withLock {
                guard silkGen == capturedSilkGen else { return }
                _silkSource = resolved.source
                _silkHasManualKey = hasManual
                if _silk.problem == nil && _silk.balance == nil {
                    _silk = SilkComputeReading(problem: "요청 제한 (HTTP 429)")
                }
            }
            return
        }
        let fetchNow = Date()
        let reading = SilkCompute.fetch(key: resolved.key, now: fetchNow)
        lock.withLock {
            guard silkGen == capturedSilkGen else { return }
            _silkSource = resolved.source
            _silkHasManualKey = hasManual
            _silkCheckedAt = fetchNow
            if let retryAfter = reading.retryAfter, retryAfter > 0 {
                silkBackoffUntil = fetchNow.addingTimeInterval(retryAfter)
            } else {
                silkBackoffUntil = nil
            }
            _silk = reading.isAuthFailure ? reading : _silk.merged(with: reading)
        }
    }
}
