import Darwin
import Foundation

/// The Claude account's limits straight from Anthropic, with the access token Claude Code keeps after a terminal
/// login. On a Mac Claude Code keeps it in the login keychain (item "Claude Code-credentials"), not in
/// ~/.claude/.credentials.json as on Windows. Read-only: the token is read into memory for the one request, sent only
/// to api.anthropic.com (no redirects), never stored, logged or refreshed here. Port of ClaudeUsageApi (WeeklyUsage.cs).
public enum ClaudeUsage {
    public static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    public static let keychainService = "Claude Code-credentials"
    /// Windows WeeklyUsage.NoLogin, with the Mac's menu (the status item's 설정 ▸ Claude 로그인…).
    public static let noLogin = "로그인 정보 없음 · 메뉴 막대 메뉴 → 설정 → 'Claude 로그인…'으로 한 번 로그인"
    public static let expired = "로그인 토큰 만료 · 터미널에서 claude 를 한 번 실행하면 재개"

    // MARK: token

    public struct Token: Equatable {
        public let value: String?
        public let expiresAtMs: Int64?
        public let problem: String?
    }

    /// {"claudeAiOauth":{"accessToken":"…","expiresAt":<ms>}} → the token while it is still valid (30 s margin).
    public static func readToken(_ json: String, now: Date) -> Token {
        guard let root = JSONValue.object(json), let oauth = root["claudeAiOauth"] as? [String: Any] else {
            return Token(value: nil, expiresAtMs: nil, problem: JSONValue.object(json) == nil ? "로그인 정보 형식 오류" : noLogin)
        }
        let expires = (oauth["expiresAt"] as? NSNumber)?.int64Value
        guard let token = oauth["accessToken"] as? String, !token.trimmingCharacters(in: .whitespaces).isEmpty else {
            return Token(value: nil, expiresAtMs: expires, problem: noLogin)
        }
        if let expires, expires <= Int64(now.timeIntervalSince1970 * 1000) + 30_000 {
            return Token(value: nil, expiresAtMs: expires, problem: expired)
        }
        return Token(value: token, expiresAtMs: expires, problem: nil)
    }

    /// The keychain item's text, read with Apple's own `security` tool (the item was written by Claude Code with it,
    /// so no extra permission is asked for this app). nil when there is no such item or on timeout.
    public static func readCredentials() -> String? {
        readCredentials(timeout: 10)
    }

    static func readCredentials(timeout: TimeInterval) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", keychainService, "-w"]
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        let terminated = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in terminated.signal() }

        final class Buffer: @unchecked Sendable {
            private let lock = NSLock()
            private var data = Data()
            func append(_ chunk: Data) { lock.withLock { data.append(chunk) } }
            func snapshot() -> Data { lock.withLock { data } }
        }
        let buffer = Buffer()
        let eof = DispatchSemaphore(value: 0)
        let readHandle = output.fileHandleForReading
        readHandle.readabilityHandler = { handle in
            guard let chunk = try? handle.read(upToCount: 65536), !chunk.isEmpty else {
                handle.readabilityHandler = nil
                eof.signal()
                return
            }
            buffer.append(chunk)
        }
        defer {
            readHandle.readabilityHandler = nil
            try? readHandle.close()
        }

        do { try process.run() } catch { return nil }
        try? output.fileHandleForWriting.close()

        if terminated.wait(timeout: .now() + max(timeout, 0)) == .timedOut {
            let pid = process.processIdentifier
            process.terminate()
            if terminated.wait(timeout: .now() + 1) == .timedOut, process.isRunning, pid > 0 {
                kill(pid, SIGKILL)
                _ = terminated.wait(timeout: .now() + 1)
            }
            return nil
        }
        _ = eof.wait(timeout: .now() + 1)
        guard process.terminationStatus == 0 else { return nil }
        let text = String(data: buffer.snapshot(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    // MARK: answer

    /// {"five_hour":{"utilization":10.0,"resets_at":"…"},"seven_day":{"utilization":22.0,"resets_at":"…"}}
    /// or {"limits":[{"kind":"weekly_all","percent":22,"resets_at":"…"}]} → 5시간 and 주간 windows.
    /// Percent rounds half to even, as on Windows, so the two show the same number.
    public static func parseUsage(_ json: String) -> [LimitWindow]? {
        guard let root = JSONValue.object(json) else { return nil }
        var windows: [LimitWindow] = []
        for (field, name, kind) in [("five_hour", "5시간", "five_hour"), ("seven_day", "주간", "weekly_all")] {
            if let window = root[field] as? [String: Any], let used = JSONValue.double(window["utilization"]) {
                windows.append(LimitWindow(name: name, percent: JSONValue.percentEven(used),
                                           resetsAt: JSONValue.isoDate(window["resets_at"]), reached: used >= 100))
            } else if let limits = root["limits"] as? [[String: Any]],
                      let limit = limits.first(where: { $0["kind"] as? String == kind }),
                      let used = JSONValue.double(limit["percent"]) {
                windows.append(LimitWindow(name: name, percent: JSONValue.percentEven(used),
                                           resetsAt: JSONValue.isoDate(limit["resets_at"]), reached: used >= 100))
            }
        }
        return windows.contains { $0.name == "주간" } ? windows : nil
    }

    // MARK: request

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }()

    /// One reading. Call off the main thread.
    public static func fetch(now: Date = Date(), credentials: () -> String? = readCredentials) -> UsageReading {
        guard let json = credentials() else { return UsageReading(problem: noLogin) }
        let token = readToken(json, now: now)
        guard let value = token.value else { return UsageReading(problem: token.problem) }
        var request = URLRequest(url: endpoint)
        request.setValue("Bearer " + value, forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("TokenOverlay", forHTTPHeaderField: "User-Agent")
        let (data, status, failed) = HTTP.send(request, session: session)
        if failed { return UsageReading(problem: "사용량 조회 실패 · 네트워크") }
        guard (200..<300).contains(status) else { return UsageReading(problem: "사용량 조회 거절 (HTTP \(status))") }
        guard let text = String(data: data, encoding: .utf8), let windows = parseUsage(text) else {
            return UsageReading(problem: "사용량 응답 형식이 달라짐")
        }
        return UsageReading(windows: windows, readAt: now)
    }

    // MARK: renewal

    /// The access token lives about eight hours and only Claude Code may renew it (it owns the refresh token).
    /// When it is about to run out, Claude Code is woken hidden to renew it: first with a command that costs nothing,
    /// then, if the token did not change, with one tiny Haiku request. Same steps as ClaudeTokenRenewal on Windows.
    public static let renewMargin: TimeInterval = 10 * 60
    public static let statusCommand = ["auth", "status"]
    public static let tinyRequest = ["-p", "Reply with OK.", "--model", "haiku", "--tools", "",
                                     "--system-prompt", "Reply with OK.", "--strict-mcp-config", "--disable-slash-commands",
                                     "--no-session-persistence", "--output-format", "json"]

    /// After an attempt, the next one waits this long (WeeklyUsageMonitor.RenewRetry): the tiny request costs tokens, so
    /// it is not repeated at every usage read while the token stays near its end.
    public static let renewRetry: TimeInterval = 30 * 60

    /// `renewIfNeeded` at most once per `renewRetry` counted from an attempt (WeeklyUsageMonitor: `now >= _renewNext`,
    /// moved on only when the renewal was attempted). `next` is the caller's stored time.
    public static func renewGated(now: Date, next: inout Date, readExpiry: () -> Int64?,
                                  run: ([String], TimeInterval) -> Void) -> String? {
        guard now >= next else { return nil }
        let note = renewIfNeeded(now: now, readExpiry: readExpiry, run: run)
        if note != nil { next = now.addingTimeInterval(renewRetry) }
        return note
    }

    /// Forces a token renewal attempt without checking the expiry margin (e.g. after HTTP 401), at most once per
    /// `renewRetry`. Compares `readTokenKey` before and after `statusCommand`, then `tinyRequest`.
    public static func renewForced(now: Date, next: inout Date,
                                   readTokenKey: () -> String?,
                                   run: ([String], TimeInterval) -> Void) -> (attempted: Bool, renewed: Bool, note: String?) {
        guard now >= next else { return (false, false, nil) }
        next = now.addingTimeInterval(renewRetry)
        let before = readTokenKey()
        let at = UsageFormat.clock(now)
        run(statusCommand, 20)
        if let after = readTokenKey(), after != before {
            return (true, true, "\(at) 토큰 갱신됨 (auth status)")
        }
        run(tinyRequest, 90)
        if let after = readTokenKey(), after != before {
            return (true, true, "\(at) 토큰 갱신됨 (짧은 요청)")
        }
        return (true, false, "\(at) 토큰 갱신 실패 · 터미널에서 claude 를 한 번 실행하면 재개")
    }

    private static func isExecutableFile(_ path: String, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
            && fileManager.isExecutableFile(atPath: path)
    }

    /// The newest Claude Code binary bundled inside Claude Desktop's Application Support folder.
    static func findDesktopCLI(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                               fileManager: FileManager = .default) -> String? {
        let root = home.appendingPathComponent("Library/Application Support/Claude/claude-code", isDirectory: true)
        var best: (path: String, written: Date)?
        for version in (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? [] {
            let versionFolder = root.appendingPathComponent(version)
            for build in (try? fileManager.contentsOfDirectory(atPath: versionFolder.path)) ?? [] {
                let cli = versionFolder.appendingPathComponent(build).appendingPathComponent("claude.app/Contents/MacOS/claude").path
                guard isExecutableFile(cli, fileManager: fileManager) else { continue }
                let written = (try? fileManager.attributesOfItem(atPath: cli))?[.modificationDate] as? Date ?? .distantPast
                if best == nil || written > best!.written { best = (cli, written) }
            }
        }
        return best?.path
    }

    /// Locates Claude Code CLI: standalone installs, `PATH`, then Claude Desktop's bundled CLI (newest build).
    public static func findCLI(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                               fileManager: FileManager = .default,
                               environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let homePath = home.path
        var candidates = [
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            "\(homePath)/.local/bin/claude",
            "\(homePath)/.claude/local/claude",
        ]
        if let path = environment["PATH"] {
            for dir in path.split(separator: ":") where !dir.isEmpty {
                candidates.append((String(dir) as NSString).appendingPathComponent("claude"))
            }
        }
        if let found = candidates.first(where: { isExecutableFile($0, fileManager: fileManager) }) {
            return found
        }
        return findDesktopCLI(home: home, fileManager: fileManager)
    }

    private struct WorkedDirID: Hashable { let dev: dev_t; let ino: ino_t }
    private static let workedCacheLock = NSLock()
    private static var lastHitPathByRoot: [String: String] = [:]
    /// APFS-safe cache of directories that contained 0 `.jsonl` files, 0 subdirectories, and 0 symlinks on their last
    /// complete scan. Directories with any `.jsonl`, subdirectory, or symlink are NEVER cached because APFS does not
    /// update parent directory mtime when an existing child file is modified.
    private static var emptyDirCache: [WorkedDirID: AppDirMetaStamp] = [:]
    private static var emptyDirCacheHits = 0

    static var emptyDirCacheHitsForTesting: Int {
        workedCacheLock.withLock { emptyDirCacheHits }
    }

    static func resetWorkedRecentlyCachesForTesting() {
        workedCacheLock.withLock {
            lastHitPathByRoot.removeAll()
            emptyDirCache.removeAll()
            emptyDirCacheHits = 0
        }
    }

    /// True when any `.jsonl` log under `<claudeHome ?? CLAUDE_CONFIG_DIR ?? ~/.claude>/projects` changed within
    /// `window` seconds (resolving symlinked `projects` and blocking future mtimes > 5 s ahead).
    public static func workedRecently(now: Date = Date(),
                                      claudeHome: URL? = nil,
                                      environment: [String: String] = ProcessInfo.processInfo.environment,
                                      window: TimeInterval = 180) -> Bool {
        workedRecentlyMeta(now: now, claudeHome: claudeHome, environment: environment, window: window).worked
    }

    /// Same as `workedRecently(...)`, also reporting whether any symlink entry exists under `projects` or any `.jsonl`
    /// file has a future mtime (> 5 s ahead of `now`) so FSEvents activity caches can disable 300 s skipping safely.
    public static func workedRecentlyMeta(now: Date = Date(),
                                          claudeHome: URL? = nil,
                                          environment: [String: String] = ProcessInfo.processInfo.environment,
                                          window: TimeInterval = 180) -> (worked: Bool, hasSymlinks: Bool, sawFutureMtime: Bool) {
        let base: URL
        if let claudeHome {
            base = claudeHome
        } else if let configured = environment["CLAUDE_CONFIG_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !configured.isEmpty {
            base = URL(fileURLWithPath: configured, isDirectory: true)
        } else {
            base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
        }
        let projects = base.appendingPathComponent("projects", isDirectory: true).resolvingSymlinksInPath().path
        if let cachedHit = workedCacheLock.withLock({ lastHitPathByRoot[projects] }) {
            if let stamp = AppFileStamp.of(cachedHit) {
                let elapsed = now.timeIntervalSince(stamp.modified)
                if elapsed >= -5 && elapsed < window { return (true, false, false) }
            } else {
                workedCacheLock.withLock {
                    if lastHitPathByRoot[projects] == cachedHit { lastHitPathByRoot.removeValue(forKey: projects) }
                }
            }
        }
        var rootStat = stat()
        guard stat(projects, &rootStat) == 0, (rootStat.st_mode & S_IFMT) == S_IFDIR else { return (false, false, false) }
        let rootID = WorkedDirID(dev: rootStat.st_dev, ino: rootStat.st_ino)
        let rootMeta = AppDirMetaStamp(rootStat)
        if workedCacheLock.withLock({ emptyDirCache[rootID] == rootMeta }) {
            workedCacheLock.withLock { emptyDirCacheHits += 1 }
            return (false, false, false)
        }
        let canonicalRoot = AppDirectoryWatcher.canonicalPath(projects)
        var visitedDirs: Set<WorkedDirID> = [rootID]
        var stack: [(path: String, id: WorkedDirID, meta: AppDirMetaStamp)] = [(projects, rootID, rootMeta)]
        var hasSymlinks = false
        var sawFutureMtime = false

        func isRecent(_ st: stat) -> Bool {
            let elapsed = now.timeIntervalSince(AppFileStamp.from(st).modified)
            if elapsed < -5 {
                sawFutureMtime = true
                return false
            }
            return elapsed < window
        }

        while let item = stack.popLast() {
            guard let handle = opendir(item.path) else { continue }
            let fd = dirfd(handle)
            let basePath = item.path.hasSuffix("/") ? item.path : item.path + "/"
            var hasRelevantEntry = false
            var readError = false
            var hitPath: String?
            while true {
                errno = 0
                guard let entry = readdir(handle) else {
                    if errno != 0 { readError = true }
                    break
                }
                let kind = Int32(entry.pointee.d_type)
                let len = Int(entry.pointee.d_namlen)
                let stop: Bool = withUnsafePointer(to: entry.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { namePtr in
                        if AppDirent.isDotOrDotDot(namePtr, len: len) { return false }
                        if kind == DT_REG {
                            guard AppDirent.hasJsonlSuffixIgnoreCase(namePtr, len: len) else { return false }
                            hasRelevantEntry = true
                            var st = stat()
                            if fstatat(fd, namePtr, &st, 0) == 0, (st.st_mode & S_IFMT) == S_IFREG, isRecent(st) {
                                hitPath = basePath + String(cString: namePtr)
                                return true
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
                            if workedCacheLock.withLock({ emptyDirCache[childID] == childMeta }) {
                                workedCacheLock.withLock { emptyDirCacheHits += 1 }
                                return false
                            }
                            stack.append((basePath + String(cString: namePtr), childID, childMeta))
                            return false
                        }
                        if kind == DT_LNK {
                            hasRelevantEntry = true
                            let fullPath = basePath + String(cString: namePtr)
                            let matchesSuffix = AppDirent.hasJsonlSuffixIgnoreCase(namePtr, len: len)
                            if !hasSymlinks, AppDirectoryWatcher.isUnsafeSymlink(
                                fullPath,
                                canonicalRoots: [canonicalRoot],
                                linkMatchesSuffix: matchesSuffix,
                                targetMatchesSuffix: { AppDirent.hasJsonlSuffixIgnoreCase(($0 as NSString).lastPathComponent) }
                            ) {
                                hasSymlinks = true
                            }
                            var target = stat()
                            guard fstatat(fd, namePtr, &target, 0) == 0 else { return false }
                            let targetMode = target.st_mode & S_IFMT
                            if targetMode == S_IFDIR {
                                let childID = WorkedDirID(dev: target.st_dev, ino: target.st_ino)
                                guard visitedDirs.insert(childID).inserted else { return false }
                                let childMeta = AppDirMetaStamp(target)
                                if workedCacheLock.withLock({ emptyDirCache[childID] == childMeta }) {
                                    workedCacheLock.withLock { emptyDirCacheHits += 1 }
                                    return false
                                }
                                stack.append((fullPath, childID, childMeta))
                            } else if targetMode == S_IFREG,
                                      matchesSuffix,
                                      isRecent(target) {
                                hitPath = fullPath
                                return true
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
                            if workedCacheLock.withLock({ emptyDirCache[childID] == childMeta }) {
                                workedCacheLock.withLock { emptyDirCacheHits += 1 }
                                return false
                            }
                            stack.append((basePath + String(cString: namePtr), childID, childMeta))
                        } else if mode == S_IFREG {
                            if AppDirent.hasJsonlSuffixIgnoreCase(namePtr, len: len) {
                                hasRelevantEntry = true
                                if isRecent(lst) {
                                    hitPath = basePath + String(cString: namePtr)
                                    return true
                                }
                            }
                        } else if mode == S_IFLNK {
                            hasRelevantEntry = true
                            let fullPath = basePath + String(cString: namePtr)
                            let matchesSuffix = AppDirent.hasJsonlSuffixIgnoreCase(namePtr, len: len)
                            if !hasSymlinks, AppDirectoryWatcher.isUnsafeSymlink(
                                fullPath,
                                canonicalRoots: [canonicalRoot],
                                linkMatchesSuffix: matchesSuffix,
                                targetMatchesSuffix: { AppDirent.hasJsonlSuffixIgnoreCase(($0 as NSString).lastPathComponent) }
                            ) {
                                hasSymlinks = true
                            }
                            var target = stat()
                            guard fstatat(fd, namePtr, &target, 0) == 0 else { return false }
                            let targetMode = target.st_mode & S_IFMT
                            if targetMode == S_IFDIR {
                                let childID = WorkedDirID(dev: target.st_dev, ino: target.st_ino)
                                guard visitedDirs.insert(childID).inserted else { return false }
                                let childMeta = AppDirMetaStamp(target)
                                if workedCacheLock.withLock({ emptyDirCache[childID] == childMeta }) {
                                    workedCacheLock.withLock { emptyDirCacheHits += 1 }
                                    return false
                                }
                                stack.append((fullPath, childID, childMeta))
                            } else if targetMode == S_IFREG,
                                      matchesSuffix,
                                      isRecent(target) {
                                hitPath = fullPath
                                return true
                            }
                        }
                        return false
                    }
                }
                if stop { break }
            }
            var canCacheEmpty = !hasRelevantEntry && !readError && hitPath == nil
            if canCacheEmpty {
                var afterSt = stat()
                canCacheEmpty = fstat(fd, &afterSt) == 0
                    && afterSt.st_dev == item.id.dev
                    && afterSt.st_ino == item.id.ino
                    && AppDirMetaStamp(afterSt) == item.meta
            }
            closedir(handle)
            if let hitPath {
                workedCacheLock.withLock {
                    if lastHitPathByRoot[projects] == nil, lastHitPathByRoot.count >= 64 {
                        lastHitPathByRoot.removeAll(keepingCapacity: true)
                    }
                    lastHitPathByRoot[projects] = hitPath
                }
                return (true, hasSymlinks, sawFutureMtime)
            }
            workedCacheLock.withLock {
                if canCacheEmpty {
                    if emptyDirCache.count >= 16_384 { emptyDirCache.removeAll(keepingCapacity: true) }
                    emptyDirCache[item.id] = item.meta
                } else {
                    emptyDirCache.removeValue(forKey: item.id)
                }
            }
        }
        return (false, hasSymlinks, sawFutureMtime)
    }

    /// Returns a note for the menu when it tried (nil when the token is far from running out).
    public static func renewIfNeeded(now: Date, readExpiry: () -> Int64?, run: ([String], TimeInterval) -> Void) -> String? {
        guard let before = readExpiry() else { return nil }
        if Double(before) - now.timeIntervalSince1970 * 1000 > renewMargin * 1000 { return nil }
        let at = UsageFormat.clock(now)
        run(statusCommand, 20)
        if let after = readExpiry(), after > before { return "\(at) 토큰 갱신됨 (auth status)" }
        run(tinyRequest, 90)
        if let after = readExpiry(), after > before { return "\(at) 토큰 갱신됨 (짧은 요청)" }
        return "\(at) 토큰 갱신 실패 · 터미널에서 claude 를 한 번 실행하면 재개"
    }

    public static func runCLI(_ cli: String, arguments: [String], timeout: TimeInterval, workFolder: URL) {
        try? FileManager.default.createDirectory(at: workFolder, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = arguments
        process.currentDirectoryURL = workFolder
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let terminated = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in terminated.signal() }
        do { try process.run() } catch { return }
        if terminated.wait(timeout: .now() + max(timeout, 0)) == .timedOut {
            let pid = process.processIdentifier
            process.terminate()
            if terminated.wait(timeout: .now() + 2) == .timedOut, process.isRunning, pid > 0 {
                kill(pid, SIGKILL)
                _ = terminated.wait(timeout: .now() + 1)
            }
        }
    }
}

enum HTTP {
    /// A synchronous request: (body, status, failed). Call off the main thread.
    static func send(_ request: URLRequest, session: URLSession) -> (Data, Int, Bool) {
        let done = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var body = Data(), status = 0, failed = false
        let task = session.dataTask(with: request) { data, response, error in
            lock.lock()
            if error != nil { failed = true }
            body = data ?? Data()
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
            lock.unlock()
            done.signal()
        }
        task.resume()
        if done.wait(timeout: .now() + 20) == .timedOut {
            task.cancel()
            return (Data(), 0, true)
        }
        return lock.withLock { (body, status, failed && status == 0) }
    }
}
