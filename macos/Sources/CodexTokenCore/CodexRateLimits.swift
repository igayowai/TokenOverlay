import Darwin
import Foundation

/// Codex's own limits, asked from the Codex command-line tool that ships inside the ChatGPT app or a standalone CLI:
/// it is started as "codex app-server", asked once ("account/rateLimits/read") and closed. Codex does its own
/// login; this app never sees a token. Port of CodexUsageApi in the Windows overlay (CodexWeekly.cs).
public enum CodexRateLimits {
    public static let appClosed = "ChatGPT(Codex) 앱이 꺼져 있음 · 켜지면 다시 읽음"

    /// Where the tool sits on a Mac: inside ChatGPT.app / Codex.app, standalone Homebrew/local installs, or `PATH`.
    public static func findCLI(fileManager: FileManager = .default,
                               environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let home = fileManager.homeDirectoryForCurrentUser.path
        var candidates = [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
            "\(home)/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            "\(home)/Applications/Codex.app/Contents/Resources/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "\(home)/.local/bin/codex",
        ]
        if let path = environment["PATH"] {
            for dir in path.split(separator: ":") where !dir.isEmpty {
                candidates.append((String(dir) as NSString).appendingPathComponent("codex"))
            }
        }
        return candidates.first { candidate in
            var isDirectory: ObjCBool = false
            return fileManager.fileExists(atPath: candidate, isDirectory: &isDirectory)
                && !isDirectory.boolValue
                && fileManager.isExecutableFile(atPath: candidate)
        }
    }

    private struct WorkedDirID: Hashable { let dev: dev_t; let ino: ino_t }
    private static let workedCacheLock = NSLock()
    private static var lastHitPathByRoot: [String: String] = [:]
    private static var emptyDirCache: [WorkedDirID: AppDirMetaStamp] = [:]

    static func resetWorkedRecentlyCachesForTesting() {
        workedCacheLock.withLock {
            lastHitPathByRoot.removeAll()
            emptyDirCache.removeAll()
        }
    }

    private static func resolvedRoots(codexHome: String?) -> [String] {
        let home = URL(fileURLWithPath: codexHome ?? SessionPathResolver.resolveCodexHome(), isDirectory: true)
        return [
            home.appendingPathComponent("sessions", isDirectory: true).resolvingSymlinksInPath().path,
            home.appendingPathComponent("archived_sessions", isDirectory: true).resolvingSymlinksInPath().path,
        ]
    }

    /// True when any `.jsonl` rollout log under `sessions` or `archived_sessions` changed within `window` seconds
    /// (blocking future mtimes more than 5 seconds ahead). Walks newest date folders first so active sessions hit fast.
    public static func workedRecently(now: Date = Date(),
                                      codexHome: String? = nil,
                                      window: TimeInterval = 180) -> Bool {
        workedRecentlyMeta(now: now, codexHome: codexHome, window: window).worked
    }

    /// Same as `workedRecently(...)`, also reporting whether any symlink entry exists under the session roots or any
    /// `.jsonl` file has a future mtime (> 5 s ahead of `now`) so FSEvents activity caches can disable 300 s skipping.
    public static func workedRecentlyMeta(now: Date = Date(),
                                          codexHome: String? = nil,
                                          window: TimeInterval = 180) -> (worked: Bool, hasSymlinks: Bool, sawFutureMtime: Bool) {
        let roots = resolvedRoots(codexHome: codexHome)
        let rootKey = roots.joined(separator: "\0")
        if let cachedHit = workedCacheLock.withLock({ lastHitPathByRoot[rootKey] }) {
            if let stamp = AppFileStamp.of(cachedHit) {
                let elapsed = now.timeIntervalSince(stamp.modified)
                if elapsed >= -5 && elapsed < window { return (true, false, false) }
            } else {
                workedCacheLock.withLock {
                    if lastHitPathByRoot[rootKey] == cachedHit { lastHitPathByRoot.removeValue(forKey: rootKey) }
                }
            }
        }
        let canonicalRoots = roots.map { AppDirectoryWatcher.canonicalPath($0) }
        var hitPath: String?
        var hasSymlinks = false
        var sawFutureMtime = false
        walkLogs(roots: roots, onSymlink: { fullPath, linkMatchesSuffix in
            if !hasSymlinks, AppDirectoryWatcher.isUnsafeSymlink(
                fullPath,
                canonicalRoots: canonicalRoots,
                linkMatchesSuffix: linkMatchesSuffix,
                targetMatchesSuffix: { AppDirent.hasJsonlSuffixIgnoreCase(($0 as NSString).lastPathComponent) }
            ) {
                hasSymlinks = true
            }
        }) { path, modified in
            let elapsed = now.timeIntervalSince(modified)
            if elapsed < -5 {
                sawFutureMtime = true
                return false
            }
            if elapsed < window {
                hitPath = path
                return true
            }
            return false
        }
        if let hitPath {
            workedCacheLock.withLock {
                if lastHitPathByRoot[rootKey] == nil, lastHitPathByRoot.count >= 64 {
                    lastHitPathByRoot.removeAll(keepingCapacity: true)
                }
                lastHitPathByRoot[rootKey] = hitPath
            }
            return (true, hasSymlinks, sawFutureMtime)
        }
        return (false, hasSymlinks, sawFutureMtime)
    }

    /// The most recently modified `.jsonl` rollout log under `sessions` or `archived_sessions`, or nil.
    /// Ignores files whose modification time is more than 5 seconds in the future.
    public static func latestLogPath(codexHome: String? = nil, now: Date = Date()) -> String? {
        var best: (path: String, modified: Date)?
        walkLogs(codexHome: codexHome) { path, modified in
            guard now.timeIntervalSince(modified) >= -5 else { return false }
            if best == nil || modified > best!.modified {
                best = (path, modified)
            }
            return false
        }
        return best?.path
    }

    /// The newest `.jsonl` rollout log (including `preferredPath` if valid) that contains a rate-limit reading,
    /// checking up to `limit` distinct files in descending mtime order and ignoring future mtimes (> 5 s ahead).
    public static func latestLogReading(preferredPath: String? = nil,
                                        codexHome: String? = nil,
                                        now: Date = Date(),
                                        limit: Int = 8) -> (path: String, windows: [LimitWindow], written: Date)? {
        guard limit > 0 else { return nil }
        var candidates: [(path: String, modified: Date)] = []
        if let preferredPath, !preferredPath.isEmpty, let stamp = AppFileStamp.of(preferredPath),
           now.timeIntervalSince(stamp.modified) >= -5 {
            candidates.append((preferredPath, stamp.modified))
        }
        walkLogs(codexHome: codexHome) { path, modified in
            if now.timeIntervalSince(modified) >= -5 {
                candidates.append((path, modified))
            }
            return false
        }
        candidates.sort { $0.modified > $1.modified }
        var seen = Set<String>()
        var tried = 0
        for candidate in candidates {
            let key = URL(fileURLWithPath: candidate.path).resolvingSymlinksInPath().standardizedFileURL.path
            guard seen.insert(key).inserted else { continue }
            tried += 1
            if let windows = lastLogReading(path: candidate.path) {
                return (candidate.path, windows, candidate.modified)
            }
            if tried >= limit { break }
        }
        return nil
    }

    private static func walkLogs(codexHome: String?, visit: (String, Date) -> Bool) {
        walkLogs(roots: resolvedRoots(codexHome: codexHome), onSymlink: nil, visit: visit)
    }

    private static func walkLogs(roots: [String], onSymlink: ((String, Bool) -> Void)? = nil, visit: (String, Date) -> Bool) {
        var visitedDirs = Set<WorkedDirID>()
        for root in roots {
            var rootStat = stat()
            guard stat(root, &rootStat) == 0, (rootStat.st_mode & S_IFMT) == S_IFDIR else { continue }
            let rootID = WorkedDirID(dev: rootStat.st_dev, ino: rootStat.st_ino)
            guard visitedDirs.insert(rootID).inserted else { continue }
            let rootMeta = AppDirMetaStamp(rootStat)
            if workedCacheLock.withLock({ emptyDirCache[rootID] == rootMeta }) { continue }
            var stack: [(path: String, id: WorkedDirID, meta: AppDirMetaStamp)] = [(root, rootID, rootMeta)]
            while let item = stack.popLast() {
                guard let handle = opendir(item.path) else { continue }
                let fd = dirfd(handle)
                let base = item.path.hasSuffix("/") ? item.path : item.path + "/"
                var subdirs: [(path: String, id: WorkedDirID, meta: AppDirMetaStamp)] = []
                var hasRelevantEntry = false
                var readError = false
                var stopped = false
                while true {
                    errno = 0
                    guard let entry = readdir(handle) else {
                        if errno != 0 { readError = true }
                        break
                    }
                    let kind = Int32(entry.pointee.d_type)
                    let len = Int(entry.pointee.d_namlen)
                    let stopNow: Bool = withUnsafePointer(to: entry.pointee.d_name) { ptr in
                        ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { namePtr in
                            if AppDirent.isDotOrDotDot(namePtr, len: len) { return false }
                            if kind == DT_REG {
                                guard AppDirent.hasJsonlSuffixIgnoreCase(namePtr, len: len) else { return false }
                                hasRelevantEntry = true
                                var st = stat()
                                if fstatat(fd, namePtr, &st, 0) == 0, (st.st_mode & S_IFMT) == S_IFREG {
                                    return visit(base + String(cString: namePtr), AppFileStamp.from(st).modified)
                                }
                                return false
                            }
                            if kind == DT_DIR {
                                hasRelevantEntry = true
                                var st = stat()
                                guard fstatat(fd, namePtr, &st, 0) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return false }
                                let childID = WorkedDirID(dev: st.st_dev, ino: st.st_ino)
                                guard visitedDirs.insert(childID).inserted else { return false }
                                let childMeta = AppDirMetaStamp(st)
                                if workedCacheLock.withLock({ emptyDirCache[childID] == childMeta }) { return false }
                                subdirs.append((base + String(cString: namePtr), childID, childMeta))
                                return false
                            }
                            if kind == DT_LNK {
                                hasRelevantEntry = true
                                let fullPath = base + String(cString: namePtr)
                                let matchesSuffix = AppDirent.hasJsonlSuffixIgnoreCase(namePtr, len: len)
                                onSymlink?(fullPath, matchesSuffix)
                                var target = stat()
                                guard fstatat(fd, namePtr, &target, 0) == 0 else { return false }
                                let targetMode = target.st_mode & S_IFMT
                                if targetMode == S_IFDIR {
                                    let childID = WorkedDirID(dev: target.st_dev, ino: target.st_ino)
                                    guard visitedDirs.insert(childID).inserted else { return false }
                                    let childMeta = AppDirMetaStamp(target)
                                    if workedCacheLock.withLock({ emptyDirCache[childID] == childMeta }) { return false }
                                    subdirs.append((fullPath, childID, childMeta))
                                } else if targetMode == S_IFREG, matchesSuffix {
                                    return visit(fullPath, AppFileStamp.from(target).modified)
                                }
                                return false
                            }
                            var lst = stat()
                            guard fstatat(fd, namePtr, &lst, AT_SYMLINK_NOFOLLOW) == 0 else {
                                hasRelevantEntry = true
                                return false
                            }
                            let mode = lst.st_mode & S_IFMT
                            if mode == S_IFDIR {
                                hasRelevantEntry = true
                                let childID = WorkedDirID(dev: lst.st_dev, ino: lst.st_ino)
                                guard visitedDirs.insert(childID).inserted else { return false }
                                let childMeta = AppDirMetaStamp(lst)
                                if workedCacheLock.withLock({ emptyDirCache[childID] == childMeta }) { return false }
                                subdirs.append((base + String(cString: namePtr), childID, childMeta))
                            } else if mode == S_IFREG {
                                if AppDirent.hasJsonlSuffixIgnoreCase(namePtr, len: len) {
                                    hasRelevantEntry = true
                                    return visit(base + String(cString: namePtr), AppFileStamp.from(lst).modified)
                                }
                            } else if mode == S_IFLNK {
                                hasRelevantEntry = true
                                let fullPath = base + String(cString: namePtr)
                                let matchesSuffix = AppDirent.hasJsonlSuffixIgnoreCase(namePtr, len: len)
                                onSymlink?(fullPath, matchesSuffix)
                                var target = stat()
                                guard fstatat(fd, namePtr, &target, 0) == 0 else { return false }
                                let targetMode = target.st_mode & S_IFMT
                                if targetMode == S_IFDIR {
                                    let childID = WorkedDirID(dev: target.st_dev, ino: target.st_ino)
                                    guard visitedDirs.insert(childID).inserted else { return false }
                                    let childMeta = AppDirMetaStamp(target)
                                    if workedCacheLock.withLock({ emptyDirCache[childID] == childMeta }) { return false }
                                    subdirs.append((fullPath, childID, childMeta))
                                } else if targetMode == S_IFREG, matchesSuffix {
                                    return visit(fullPath, AppFileStamp.from(target).modified)
                                }
                            }
                            return false
                        }
                    }
                    if stopNow {
                        stopped = true
                        break
                    }
                }
                var canCacheEmpty = !hasRelevantEntry && !readError && !stopped
                if canCacheEmpty {
                    var afterSt = stat()
                    canCacheEmpty = fstat(fd, &afterSt) == 0
                        && afterSt.st_dev == item.id.dev
                        && afterSt.st_ino == item.id.ino
                        && AppDirMetaStamp(afterSt) == item.meta
                }
                closedir(handle)
                if stopped { return }
                workedCacheLock.withLock {
                    if canCacheEmpty {
                        if emptyDirCache.count >= 16_384 { emptyDirCache.removeAll(keepingCapacity: true) }
                        emptyDirCache[item.id] = item.meta
                    } else {
                        emptyDirCache.removeValue(forKey: item.id)
                    }
                }
                if !subdirs.isEmpty {
                    // Ascending sort onto a LIFO stack visits newest YYYY/MM/DD folders first.
                    subdirs.sort { $0.path < $1.path }
                    stack.append(contentsOf: subdirs)
                }
            }
        }
    }

    /// The JSON-RPC lines sent to "codex app-server", newline separated.
    public static func requestLines(version: String) -> [String] {
        [
            #"{"method":"initialize","id":0,"params":{"clientInfo":{"name":"token_overlay","title":"TokenOverlay","version":"\#(version)"}}}"#,
            #"{"method":"initialized"}"#,
            #"{"method":"account/rateLimits/read","id":1}"#,
        ]
    }

    /// True for the answer to request 1 (notifications and the initialize answer are passed over).
    public static func isAnswer(_ line: String) -> Bool {
        guard let root = JSONValue.object(line), let id = root["id"] as? NSNumber else { return false }
        return id.intValue == 1
    }

    /// {"id":1,"result":{"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":21,"windowDurationMins":10080,
    /// "resetsAt":1796887936},"secondary":null}},"rateLimits":{…}}} → the codex windows; an error → its message.
    public static func parseAnswer(_ line: String) -> UsageReading {
        guard let root = JSONValue.object(line) else { return UsageReading(problem: "Codex 응답 형식이 달라짐") }
        if let error = root["error"] as? [String: Any] {
            return UsageReading(problem: "Codex 거절: " + ((error["message"] as? String) ?? "알 수 없음"))
        }
        guard let result = root["result"] as? [String: Any] else { return UsageReading(problem: "Codex 응답 형식이 달라짐") }
        var snapshot: [String: Any]?
        if let buckets = result["rateLimitsByLimitId"] as? [String: Any], let codex = buckets["codex"] as? [String: Any] {
            snapshot = codex
        } else if let single = result["rateLimits"] as? [String: Any],
                  (single["limitId"] as? String).map({ $0 == "codex" }) ?? true {
            snapshot = single
        }
        guard let snapshot else { return UsageReading(problem: "주간 한도 없음") }
        let windows = ["primary", "secondary"].compactMap { key -> LimitWindow? in
            guard let window = snapshot[key] as? [String: Any], let used = JSONValue.double(window["usedPercent"]) else { return nil }
            let minutes = (window["windowDurationMins"] as? NSNumber)?.intValue ?? 0
            let reset = JSONValue.double(window["resetsAt"]).map { Date(timeIntervalSince1970: $0) }
            return LimitWindow(name: UsageFormat.windowName(minutes: minutes), percent: JSONValue.percent(used),
                               resetsAt: reset, reached: used >= 100)
        }
        return windows.isEmpty ? UsageReading(problem: "주간 한도 없음") : UsageReading(windows: windows)
    }

    /// {"result":{"rateLimitResetCredits":{"availableCount":2,…}}} → 2 (banked resets, the week's reset line ends with
    /// them); nil when Codex did not say (CodexUsageApi.ParseCredits).
    public static func parseCredits(_ line: String) -> Int? {
        guard let result = JSONValue.object(line)?["result"] as? [String: Any],
              let credits = result["rateLimitResetCredits"] as? [String: Any],
              let count = JSONValue.double(credits["availableCount"]), count == count.rounded(.down) else { return nil }
        return Int(count)
    }

    /// A session-log line: {"payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":
    /// {"used_percent":9.0,"window_minutes":10080,"resets_at":1796887936},"secondary":null}}} → windows.
    /// Used when the app is closed: the last reading Codex wrote while working.
    public static func parseLogLine(_ line: String) -> [LimitWindow]? {
        guard line.contains("\"rate_limits\""), let root = JSONValue.object(line),
              let payload = root["payload"] as? [String: Any],
              let limits = payload["rate_limits"] as? [String: Any] else { return nil }
        if let id = limits["limit_id"] as? String, id != "codex" { return nil }
        let windows = ["primary", "secondary"].compactMap { key -> LimitWindow? in
            guard let window = limits[key] as? [String: Any], let used = JSONValue.double(window["used_percent"]) else { return nil }
            let minutes = (window["window_minutes"] as? NSNumber)?.intValue ?? 0
            let reset = JSONValue.double(window["resets_at"]).map { Date(timeIntervalSince1970: $0) }
            return LimitWindow(name: UsageFormat.windowName(minutes: minutes), percent: JSONValue.percent(used),
                               resetsAt: reset, reached: used >= 100)
        }
        return windows.isEmpty ? nil : windows
    }

    /// The last limits line in the tail of a session log, or nil.
    public static func lastLogReading(path: String, tailBytes: Int = 512 * 1024) -> [LimitWindow]? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let tail = UInt64(max(tailBytes, 0))
        let start = size > tail ? size - tail : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd() else { return nil }
        let slice: Data.SubSequence
        if start > 0 {
            guard let newline = data.firstIndex(of: 0x0A) else { return nil }
            let after = data.index(after: newline)
            guard after < data.endIndex else { return nil }
            slice = data[after...]
        } else {
            slice = data[...]
        }
        let text = String(decoding: slice, as: UTF8.self)
        for line in text.split(separator: "\n").reversed() {
            if let windows = parseLogLine(String(line)) { return windows }
        }
        return nil
    }

    /// Asks the tool once. Returns the answer line or nil on timeout. Runs in an empty folder of this app's own,
    /// so no project files or project settings get involved.
    public static func ask(cli: String, workFolder: URL, version: String, timeout: TimeInterval = 20) -> String? {
        try? FileManager.default.createDirectory(at: workFolder, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = ["app-server"]
        process.currentDirectoryURL = workFolder
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        let terminated = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in terminated.signal() }

        let lock = NSLock()
        var answer: String?
        var buffer = Data()
        var signaled = false
        let done = DispatchSemaphore(value: 0)
        let readHandle = output.fileHandleForReading
        let writeHandle = input.fileHandleForWriting

        readHandle.readabilityHandler = { handle in
            guard let chunk = try? handle.read(upToCount: 65536), !chunk.isEmpty else {
                handle.readabilityHandler = nil
                lock.lock()
                if !signaled { signaled = true; done.signal() }
                lock.unlock()
                return
            }
            lock.lock(); defer { lock.unlock() }
            guard answer == nil else { return }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                if let line = String(data: lineData, encoding: .utf8), isAnswer(line) {
                    answer = line
                    if !signaled { signaled = true; done.signal() }
                    return
                }
            }
        }
        defer {
            readHandle.readabilityHandler = nil
            try? writeHandle.close()
            try? readHandle.close()
        }

        do { try process.run() } catch { return nil }
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()

        let request = requestLines(version: version).joined(separator: "\n") + "\n"
        try? writeHandle.write(contentsOf: Data(request.utf8))
        let waitResult = done.wait(timeout: .now() + max(timeout, 0))
        readHandle.readabilityHandler = nil
        try? writeHandle.close()

        if process.isRunning {
            let needsKill: Bool
            if waitResult == .timedOut {
                needsKill = true
            } else {
                needsKill = terminated.wait(timeout: .now() + 2) == .timedOut && process.isRunning
            }
            if needsKill {
                let pid = process.processIdentifier
                process.terminate()
                if terminated.wait(timeout: .now() + 2) == .timedOut, process.isRunning, pid > 0 {
                    kill(pid, SIGKILL)
                    _ = terminated.wait(timeout: .now() + 1)
                }
            }
        }
        lock.lock(); defer { lock.unlock() }
        return answer
    }
}
