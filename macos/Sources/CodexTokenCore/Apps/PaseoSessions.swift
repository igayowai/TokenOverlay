import Foundation

// Paseo (desktop app over its own daemon, ~/.paseo; `$PASEO_HOME` or `~/.paseo` on macOS too, checked in its app.asar
// 2026-12-05) spends no tokens itself: each of its agents runs a real Codex, Claude Code, OpenCode or Antigravity
// (agy CLI) session, and ~/.paseo/agents/<folder>/<agent id>.json names that session (PaseoSessions.cs). The capsule
// shows the agent in front with its provider's own reader; when the window names no agent, the top agent that moved
// last. Only ids, providers, models, times and statuses are read.

public struct PaseoAgent: Equatable, Sendable {
    public var id: String
    public var provider: String
    public var model: String?
    public var nativeID: String?
    public var parentID: String?
    public var status: String
    public var activity: Date
    public var title: String
    /// Another agent created it ("paseo.parent-server-id"); with no parent, Paseo has since detached it from its creator
    /// (the creator's id label is dropped, the server's kept), so it shows as a top agent of its own (Windows cd9f1f2).
    public var agentMade: Bool
    public var thinkingOptionId: String? = nil

    public init(id: String, provider: String, model: String?, nativeID: String?, parentID: String?, status: String,
                activity: Date, title: String, agentMade: Bool = false, thinkingOptionId: String? = nil) {
        self.id = id; self.provider = provider; self.model = model; self.nativeID = nativeID; self.parentID = parentID
        self.status = status; self.activity = activity; self.title = title; self.agentMade = agentMade
        self.thinkingOptionId = thinkingOptionId
    }

    public var running: Bool { status == "running" }
    public var detached: Bool { agentMade && parentID == nil }
}

public enum PaseoAgents {
    public static func parse(_ json: String) -> PaseoAgent? { parse(Data(json.utf8)) }

    public static func parse(_ json: Data) -> PaseoAgent? {
        guard let root = AppJSON.object(json) as? [String: Any] else { return nil }
        func text(_ path: String...) -> String? {
            var e: Any? = root
            for name in path { e = (e as? [String: Any])?[name] }
            return e as? String
        }
        guard let id = text("id"), !id.isEmpty, let provider = text("provider"), !provider.isEmpty else { return nil }
        let native = text("persistence", "metadata", "pluginProviderPersistence", "data", "sessionId")
            ?? text("persistence", "sessionId") ?? text("runtimeInfo", "sessionId")
        let model = text("runtimeInfo", "model") ?? text("config", "model")
        let thinking = [text("runtimeInfo", "thinkingOptionId"), text("config", "thinkingOptionId")]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let parent = text("labels", "paseo.parent-agent-id")?.trimmingCharacters(in: .whitespaces)
        let made = !(text("labels", "paseo.parent-server-id") ?? "").isEmpty
        let at = text("lastActivityAt") ?? text("updatedAt") ?? text("createdAt")
        return PaseoAgent(id: id, provider: provider, model: model, nativeID: native,
                          parentID: (parent?.isEmpty ?? true) ? nil : parent, status: text("lastStatus") ?? "",
                          activity: at.flatMap(DeepSeekRateSource.parseDate) ?? .distantPast, title: text("title") ?? "",
                          agentMade: made, thinkingOptionId: thinking)
    }

    /// A window title showing this agent: the title itself, or the title then " - …".
    public static func titleMatches(window: String, title: String) -> Bool {
        !title.isEmpty && (window == title || window.hasPrefix(title + " - "))
    }

    /// The agent the window shows (its title; the newest of several), else the top agent that moved last (a sub-agent
    /// keeps moving while its parent waits for it), else any agent that moved last. `matched`: found by title.
    public static func front(_ agents: [PaseoAgent], window: String?) -> (agent: PaseoAgent?, matched: Bool) {
        let titled = window.map { w in w.allSatisfy(\.isWhitespace) ? [] : agents.filter { titleMatches(window: w, title: $0.title) } } ?? []
        if !titled.isEmpty { return (newest(titled), true) }
        let tops = agents.filter { $0.parentID == nil }
        return (newest(tops.isEmpty ? agents : tops), false)
    }

    /// MaxBy: the first of the latest.
    private static func newest(_ agents: [PaseoAgent]) -> PaseoAgent? {
        agents.reduce(nil) { best, a in best == nil || a.activity > best!.activity ? a : best }
    }

    /// The agents an agent started, and theirs, in any depth.
    public static func descendants(_ agents: [PaseoAgent], of id: String) -> [PaseoAgent] {
        var found: [PaseoAgent] = []
        var seen: Set<String> = [id]
        var queue = [id]
        while !queue.isEmpty {
            let parent = queue.removeFirst()
            for child in agents where child.parentID == parent && seen.insert(child.id).inserted {
                found.append(child)
                queue.append(child.id)
            }
        }
        return found
    }
}

/// What one Paseo poll found (PaseoSource.Poll): the agent in front, whether its title matched,
/// and versions that move when another agent comes to front.
public struct PaseoPoll: Equatable, Sendable {
    public var front: PaseoAgent?
    public var matched: Bool
    public var sessionVersion: Int64
    public var routeVersion: Int64
}

/// Paseo agent titles and providers by agent id, for the CPU lines (off the main thread; not thread-safe).
/// Each agent record lives at `$PASEO_HOME/agents/<folder>/<id>.json` (or `~/.paseo/agents/…`) and is parsed again
/// only when its file stamp changes.
public final class PaseoAgentTitles {
    public static let rescanSeconds: TimeInterval = 3
    private let agentsFolder: String
    private let clock: () -> TimeInterval
    private var records: [String: (stamp: AppFileStamp, agent: PaseoAgent?)] = [:]
    private var byID: [String: String] = [:]
    private var lastScanAt: TimeInterval?

    public init(home: String? = nil, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        agentsFolder = AppPaths.join(home ?? Self.defaultHome, "agents")
        self.clock = clock
    }

    public static var defaultHome: String {
        defaultHome(environment: ProcessInfo.processInfo.environment)
    }

    static func defaultHome(environment: [String: String]) -> String {
        let configured = environment["PASEO_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return configured.flatMap { $0.isEmpty ? nil : $0 } ?? AppPaths.join(AppPaths.home, ".paseo")
    }

    public func read(_ id: String) -> PaseoAgent? {
        guard !id.isEmpty else { return nil }
        if let path = byID[id] {
            if let stamp = AppFileStamp.of(path) {
                if records[path]?.stamp != stamp, let data = FileManager.default.contents(atPath: path) {
                    records[path] = (stamp, PaseoAgents.parse(data))
                }
                if let agent = records[path]?.agent, agent.id == id { return agent }
            } else {
                records.removeValue(forKey: path)
                byID.removeValue(forKey: id)
            }
        }
        guard scanDue() else { return nil }
        scan()
        return byID[id].flatMap { records[$0]?.agent }
    }

    /// Agent title and provider for CPU top lines; when a sub-agent's own title is empty, walks `parentID` up to
    /// 8 hops (cycle-guarded) to fall back to the nearest ancestor with a non-empty title.
    public func readInfo(_ id: String) -> CpuTop.PaseoAgentInfo? {
        guard let agent = read(id) else { return nil }
        var resolvedTitle: String?
        let trimmed = agent.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            resolvedTitle = trimmed
        } else {
            var seen: Set<String> = [agent.id]
            var nextParent = agent.parentID
            for _ in 0..<8 {
                guard let parentID = nextParent, !parentID.isEmpty, seen.insert(parentID).inserted,
                      let parent = read(parentID) else { break }
                let parentTitle = parent.title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !parentTitle.isEmpty {
                    resolvedTitle = parentTitle
                    break
                }
                nextParent = parent.parentID
            }
        }
        return CpuTop.PaseoAgentInfo(title: resolvedTitle, provider: agent.provider)
    }

    private func scanDue() -> Bool {
        guard let at = lastScanAt else { return true }
        return clock() - at >= Self.rescanSeconds
    }

    private func scan() {
        lastScanAt = clock()
        guard AppPaths.isDirectory(agentsFolder) else {
            records = [:]
            byID = [:]
            return
        }
        var seen: Set<String> = []
        var nextByID: [String: String] = [:]
        for (file, stamp) in AppPaths.walkFiles(under: agentsFolder, suffix: ".json") {
            seen.insert(file)
            if records[file]?.stamp != stamp {
                guard let data = FileManager.default.contents(atPath: file) else { continue }
                records[file] = (stamp, PaseoAgents.parse(data))
            }
            if let agent = records[file]?.agent { nextByID[agent.id] = file }
        }
        for gone in records.keys where !seen.contains(gone) { records.removeValue(forKey: gone) }
        byID = nextByID
    }
}

/// The Paseo capsule's reader. Call `read(windowTitle:…)` on every foreground poll of a Paseo window: agent records
/// are parsed again only when their file changes.
public final class PaseoSource {
    public static let routeVersionBase: Int64 = 1 << 45
    public static let sessionVersionBase: Int64 = -(1 << 40)

    let agentsFolder: String
    let database: String
    private let codexSessions: String
    let antigravityHome: String
    private let clock: () -> TimeInterval
    /// Full directory-walk interval in seconds (`0` = walk on every call, preserving legacy behavior for unit tests).
    public var rescanInterval: TimeInterval = 0
    /// Safety fallback interval (seconds) when FSEvents watcher is healthy.
    public var fsEventsFallbackInterval: TimeInterval = 60.0
    private var records: [String: (stamp: AppFileStamp, agent: PaseoAgent?)] = [:]
    private var cachedAgents: [PaseoAgent] = []
    private var idToFile: [String: String] = [:]
    private var hotFiles: Set<String> = []
    private var hotSubdirStamps: [String: AppFileStamp] = [:]
    private var lastFullScanAt: TimeInterval?
    private var lastRootDirStamp: AppFileStamp?
    private var lastWindowTitle: String?
    private var agentsGeneration: UInt64 = 0
    private var cachedFront: (generation: UInt64, windowTitle: String?, front: PaseoAgent?, matched: Bool)?
    private var fsEventsEnabled = false
    private var watcher: AppDirectoryWatcher?
    private var resolvedAgentsFolder = ""
    private var lastWatchedGeneration: UInt64?
    private var hasWatchedFullScan = false
    private var hasSymlinks = false
    private var didInitialMemoryTrim = false
    /// Test hook: number of full directory walks performed.
    var fullScanCount = 0
    /// Test hook: number of times `PaseoAgents.front` was computed.
    var frontComputeCount = 0
    private var codexLogs: [String: String] = [:]
    private var frontID: String?
    private var version: Int64 = 0
    private lazy var antigravity = AntigravitySessionReader(home: antigravityHome)
    private lazy var openCode = OpenCodeSessionReader(database: openCodeDatabase)
    private let openCodeDatabase: String?
    public private(set) var visibleTitle: String?
    public private(set) var lastFrontProvider: String?

    public init(home: String? = nil, codexSessions: String? = nil, antigravityHome: String? = nil,
                claudeProjects: String? = nil, openCodeDatabase: String? = nil,
                clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        let resolvedHome = home ?? PaseoAgentTitles.defaultHome
        agentsFolder = AppPaths.join(resolvedHome, "agents")
        database = AppPaths.join(resolvedHome, "paseo.db")
        self.codexSessions = codexSessions ?? SessionPathResolver.resolveSessions()
        self.antigravityHome = antigravityHome ?? Self.defaultAntigravityHome
        _ = claudeProjects
        self.openCodeDatabase = openCodeDatabase
        self.clock = clock
    }

    convenience init(environment: [String: String], codexSessions: String? = nil, antigravityHome: String? = nil,
                     claudeProjects: String? = nil, openCodeDatabase: String? = nil,
                     clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.init(home: PaseoAgentTitles.defaultHome(environment: environment), codexSessions: codexSessions,
                  antigravityHome: antigravityHome, claudeProjects: claudeProjects, openCodeDatabase: openCodeDatabase,
                  clock: clock)
    }

    /// The agy CLI's own store, where Paseo's Antigravity agents keep their conversations (not the app's).
    public static var defaultAntigravityHome: String { AppPaths.join(AppPaths.home, ".gemini", "antigravity-cli") }

    /// Opt-in FSEvents watcher for `agentsFolder` (disabled by default to keep unit tests deterministic).
    public func enableFSEvents() {
        fsEventsEnabled = true
        hasWatchedFullScan = false
        lastWatchedGeneration = nil
        lastFullScanAt = nil
        let currentCanonical = AppDirectoryWatcher.canonicalPath(agentsFolder)
        let watcherValid = watcher.map {
            $0.isHealthy && $0.allRequestedRootsWatched && $0.watchedRoots == [currentCanonical] && currentCanonical == resolvedAgentsFolder
        } ?? false
        if !watcherValid {
            startWatcher()
        }
    }

    public func stopFSEvents() {
        fsEventsEnabled = false
        watcher?.stop()
        watcher = nil
        resolvedAgentsFolder = ""
        hasWatchedFullScan = false
        lastWatchedGeneration = nil
        lastFullScanAt = nil
    }

    deinit {
        watcher?.stop()
    }

    private func startWatcher() {
        watcher?.stop()
        resolvedAgentsFolder = AppDirectoryWatcher.canonicalPath(agentsFolder)
        watcher = AppDirectoryWatcher(roots: [agentsFolder], suffix: ".json", label: "TokenOverlay.paseoWatch")
        hasWatchedFullScan = false
        lastWatchedGeneration = nil
    }

    private func mapChangedPathToRecordKey(_ changedPath: String) -> String? {
        guard !resolvedAgentsFolder.isEmpty else { return nil }
        let resolvedPrefix = resolvedAgentsFolder.hasSuffix("/") ? resolvedAgentsFolder : resolvedAgentsFolder + "/"
        guard changedPath.hasPrefix(resolvedPrefix) else { return nil }
        let relative = changedPath.dropFirst(resolvedPrefix.count)
        guard !relative.isEmpty else { return nil }
        let folderPrefix = agentsFolder.hasSuffix("/") ? agentsFolder : agentsFolder + "/"
        let mapped = folderPrefix + relative
        return mapped.hasSuffix(".json") ? mapped : nil
    }

    private func isWindowTitleAllowed(_ windowTitle: String?) -> Bool {
        if windowTitle == lastWindowTitle {
            return true
        }
        if let w = windowTitle, !w.allSatisfy(\.isWhitespace) {
            return cachedAgents.contains { PaseoAgents.titleMatches(window: w, title: $0.title) }
        }
        return true
    }

    @discardableResult
    private func refreshHotFiles(excluding skipped: Set<String> = []) -> Bool {
        var changed = false
        var removed: [String] = []
        for file in hotFiles where !skipped.contains(file) {
            if let stamp = AppFileStamp.of(file) {
                if records[file]?.stamp != stamp {
                    if let data = FileManager.default.contents(atPath: file) {
                        records[file] = (stamp, PaseoAgents.parse(data))
                        changed = true
                    }
                }
            } else {
                records.removeValue(forKey: file)
                removed.append(file)
                changed = true
            }
        }
        for file in removed { hotFiles.remove(file) }
        return changed
    }

    /// Every agent record, each file parsed again only when it changed.
    public func agents() -> [PaseoAgent] {
        agents(windowTitle: nil)
    }

    private func rebuildCache(now: Date = Date(), refreshSubdirStamps: Bool) {
        let recencyCutoff = now.addingTimeInterval(-15 * 60)
        var list: [PaseoAgent] = []
        list.reserveCapacity(records.count)
        var nextIDToFile: [String: String] = [:]
        nextIDToFile.reserveCapacity(records.count)
        var nextHot: Set<String> = []
        for (file, record) in records {
            guard let agent = record.agent else { continue }
            list.append(agent)
            nextIDToFile[agent.id] = file
            if agent.running || agent.id == frontID || agent.activity >= recencyCutoff {
                nextHot.insert(file)
            }
        }
        cachedAgents = list
        idToFile = nextIDToFile
        hotFiles = nextHot
        var nextSubdirs: [String: AppFileStamp] = [:]
        for file in nextHot {
            let parent = (file as NSString).deletingLastPathComponent
            guard !parent.isEmpty, nextSubdirs[parent] == nil else { continue }
            if !refreshSubdirStamps, let existing = hotSubdirStamps[parent] {
                nextSubdirs[parent] = existing
            } else if let stamp = AppFileStamp.dirStamp(parent) {
                nextSubdirs[parent] = stamp
            }
        }
        hotSubdirStamps = nextSubdirs
        agentsGeneration &+= 1
    }

    private func agents(windowTitle: String?) -> [PaseoAgent] {
        guard let rootStamp = AppFileStamp.dirStamp(agentsFolder) else {
            records = [:]
            cachedAgents = []
            idToFile = [:]
            hotFiles = []
            hotSubdirStamps = [:]
            lastFullScanAt = nil
            lastRootDirStamp = nil
            lastWindowTitle = windowTitle
            hasWatchedFullScan = false
            lastWatchedGeneration = nil
            hasSymlinks = false
            watcher?.stop()
            watcher = nil
            resolvedAgentsFolder = ""
            agentsGeneration &+= 1
            return []
        }
        let nowTick = clock()
        let rootUnchanged = lastRootDirStamp != nil && lastRootDirStamp == rootStamp
        let currentCanonical = AppDirectoryWatcher.canonicalPath(agentsFolder)
        let watcherValid = watcher.map {
            $0.isHealthy && $0.allRequestedRootsWatched && $0.watchedRoots == [currentCanonical] && currentCanonical == resolvedAgentsFolder
        } ?? false

        if fsEventsEnabled,
           let activeWatcher = watcher,
           watcherValid,
           hasWatchedFullScan,
           let watchedGen = lastWatchedGeneration,
           !hasSymlinks {
            let snap = activeWatcher.drain()
            let withinFallback = lastFullScanAt.map { nowTick - $0 < fsEventsFallbackInterval } == true
            if withinFallback && !snap.mustRescan && rootUnchanged {
                if snap.generation == watchedGen && snap.changedPaths.isEmpty {
                    if isWindowTitleAllowed(windowTitle) {
                        lastWindowTitle = windowTitle
                        if refreshHotFiles() {
                            rebuildCache(refreshSubdirStamps: false)
                        }
                        return cachedAgents
                    }
                } else if !snap.changedPaths.isEmpty {
                    lastWatchedGeneration = snap.generation
                    var changed = false
                    var touched: Set<String> = []
                    for changedPath in snap.changedPaths {
                        guard let file = mapChangedPathToRecordKey(changedPath) else { continue }
                        touched.insert(file)
                        if let stamp = AppFileStamp.of(file) {
                            if records[file]?.stamp != stamp {
                                if let data = FileManager.default.contents(atPath: file) {
                                    records[file] = (stamp, PaseoAgents.parse(data))
                                    changed = true
                                }
                            }
                        } else if records.removeValue(forKey: file) != nil {
                            hotFiles.remove(file)
                            changed = true
                        }
                    }
                    if refreshHotFiles(excluding: touched) {
                        changed = true
                    }
                    if changed {
                        rebuildCache(refreshSubdirStamps: false)
                    }
                    if isWindowTitleAllowed(windowTitle) {
                        lastWindowTitle = windowTitle
                        return cachedAgents
                    }
                }
            }
        } else if !fsEventsEnabled || (hasSymlinks && hasWatchedFullScan && watcherValid) {
            let withinInterval = rescanInterval > 0 && lastFullScanAt.map { nowTick - $0 < rescanInterval } == true
            let hotSubdirsUnchanged = hotSubdirStamps.allSatisfy { dir, stamp in
                AppFileStamp.dirStamp(dir) == stamp
            }
            if withinInterval && rootUnchanged && hotSubdirsUnchanged && isWindowTitleAllowed(windowTitle) {
                lastWindowTitle = windowTitle
                if refreshHotFiles() {
                    rebuildCache(refreshSubdirStamps: false)
                }
                return cachedAgents
            }
        }

        if fsEventsEnabled && !watcherValid {
            startWatcher()
        }
        let preScanGeneration: UInt64? = fsEventsEnabled ? watcher?.drain().generation : nil

        fullScanCount += 1
        lastFullScanAt = nowTick
        lastRootDirStamp = rootStamp
        lastWindowTitle = windowTitle
        var walkedHasSymlinks = false
        autoreleasepool {
            let walked = AppPaths.walkFilesWithMeta(under: agentsFolder, suffix: ".json")
            walkedHasSymlinks = walked.hasSymlinks
            var seen: Set<String> = []
            for (file, stamp) in walked.files {
                seen.insert(file)
                if records[file]?.stamp != stamp {
                    guard let data = FileManager.default.contents(atPath: file) else { continue }
                    records[file] = (stamp, PaseoAgents.parse(data))
                }
            }
            for gone in Array(records.keys) where !seen.contains(gone) { records.removeValue(forKey: gone) }
            rebuildCache(refreshSubdirStamps: true)
        }
        hasSymlinks = walkedHasSymlinks
        hasWatchedFullScan = fsEventsEnabled && (watcher?.isHealthy == true) && (watcher?.allRequestedRootsWatched == true)
        lastWatchedGeneration = preScanGeneration
        if !didInitialMemoryTrim {
            didInitialMemoryTrim = true
            AppMemory.releaseUnusedMalloc()
        }
        return cachedAgents
    }

    /// The agent in front; the session version moves when another agent comes to front.
    public func poll(windowTitle: String?) -> PaseoPoll {
        visibleTitle = windowTitle
        let all = agents(windowTitle: windowTitle)
        let front: PaseoAgent?
        let matched: Bool
        if let cached = cachedFront, cached.generation == agentsGeneration, cached.windowTitle == windowTitle {
            front = cached.front
            matched = cached.matched
        } else {
            frontComputeCount += 1
            (front, matched) = PaseoAgents.front(all, window: windowTitle)
            cachedFront = (agentsGeneration, windowTitle, front, matched)
        }
        lastFrontProvider = front?.provider
        if frontID != front?.id {
            frontID = front?.id
            version += 1
            if let id = frontID, let file = idToFile[id] {
                hotFiles.insert(file)
                let parent = (file as NSString).deletingLastPathComponent
                if !parent.isEmpty, hotSubdirStamps[parent] == nil, let dirStamp = AppFileStamp.dirStamp(parent) {
                    hotSubdirStamps[parent] = dirStamp
                }
            }
        }
        return PaseoPoll(front: front, matched: matched,
                         sessionVersion: Self.sessionVersionBase - version, routeVersion: Self.routeVersionBase + version)
    }

    /// The capsule for the Paseo window in front (OverlayContext.Paseo.cs PollPaseo): the front agent's numbers from
    /// its provider's reader, shown as Paseo's. Claude and Codex agents need the app's own readers:
    /// `claude(sessionId, title)` and `codex(threadId)` give their capsules (nil: not found).
    public func read(windowTitle: String?, claude: ((String, String?) -> CapsuleData?)? = nil,
                     codex: ((String) -> CapsuleData?)? = nil) -> AppRead {
        let poll = poll(windowTitle: windowTitle)
        var shown: AppRead
        if let front = poll.front {
            if let native = front.nativeID, !native.isEmpty {
                let title = front.title.isEmpty ? nil : front.title
                switch front.provider {
                case "antigravity":
                    shown = antigravity.read(id: native, title: title, running: front.running)
                case "opencode":
                    shown = openCode.read(id: native, title: title)
                case "claude":
                    let capsule = claude?(native, title)
                    shown = AppRead(id: native, capsule: capsule, error: capsule == nil ? "Claude 세션 로그를 찾을 수 없음" : nil)
                case "codex":
                    var capsule = codex?(native)
                    if let title { capsule?.threadTitle = title }
                    shown = AppRead(id: native, capsule: capsule, error: capsule == nil ? "Codex 세션 로그를 찾을 수 없음" : nil)
                default:
                    shown = .failed("Paseo의 \(front.provider) 에이전트는 숫자를 읽지 못함")
                }
            } else {
                shown = .failed("Paseo 에이전트의 세션 확인 대기")
            }
        } else {
            shown = .failed("Paseo 에이전트 없음")
        }
        // Paseo's own mark and app; the provider's controls belong to its desktop app's chats.
        if var capsule = shown.capsule {
            capsule.app = .paseo
            if let thinking = poll.front?.thinkingOptionId {
                if poll.front?.provider == "claude", capsule.turn?.reasoningEffort == nil {
                    capsule.ringNote = AppText.replacingEffort(thinking, in: capsule.ringNote)
                } else {
                    capsule.ringNote = AppText.appendingEffort(thinking, to: capsule.ringNote)
                }
            }
            shown.capsule = capsule
            shown.id = poll.front?.id
            shown.error = nil
        } else {
            shown.id = nil
        }
        return shown
    }

    /// The Codex rollouts folders: live sessions, then archived_sessions where Paseo's closed agents' logs move.
    public var codexRoots: [String] {
        [codexSessions, AppPaths.join((codexSessions as NSString).deletingLastPathComponent, "archived_sessions")]
    }

    /// A Codex thread's rollout, live or archived (the newest when both are there); nil when not found.
    public func codexLog(_ threadID: String) -> String? {
        guard UUID(uuidString: threadID) != nil else { return nil }
        if codexLogs[threadID] == nil || !AppPaths.isFile(codexLogs[threadID]!) {
            let needle = threadID.lowercased()
            var best: (path: String, at: Date)?
            for root in codexRoots where AppPaths.isDirectory(root) {
                for (path, stamp) in AppPaths.walkFiles(under: root, suffix: ".jsonl") {
                    let name = (path as NSString).lastPathComponent
                    guard name.lowercased().contains(needle) else { continue }
                    if best == nil || stamp.modified > best!.at { best = (path, stamp.modified) }
                }
            }
            guard let best else { return nil }
            codexLogs[threadID] = best.path
        }
        return codexLogs[threadID]
    }
}
