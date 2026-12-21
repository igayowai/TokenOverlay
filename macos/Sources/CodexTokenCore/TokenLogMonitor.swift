import Foundation
import CoreServices
import Darwin

/// Which Codex rollout log to follow and its latest token count (port of the Windows TokenLogMonitor.cs).
/// - Root desktop sessions only: the first line is `session_meta` whose originator contains "desktop" (any case;
///   "Codex Desktop", "codex_work_desktop") and whose source is "vscode". `anyApp` takes any session_meta (any originator or source).
/// - A preferred thread (the chat on screen) reads the newest file whose name contains its id, so a chat continued
///   in `<id>_<other>.jsonl` is followed; another file of that chat being written makes it choose again.
/// - A log is re-read when its write time or its size changed (Codex keeps the write time while appending).
/// File changes come from FSEvents (Windows: FileSystemWatcher). Not thread-safe: poll from one queue.
public final class TokenLogMonitor {
    private static let tailBytes: UInt64 = 4 * 1024 * 1024
    private static let historicalOverlapBytes: UInt64 = 256 * 1024
    static let fullScanInterval: TimeInterval = 20

    public let sessionRoot: String
    public var preferredThreadID: String?
    public var pinActiveSession = false {
        didSet {
            if !pinActiveSession { pinnedThreadID = nil }
        }
    }
    /// Explicit thread pinned by `pin(threadID:)`; nil when unpinned or using legacy `pinActiveSession = true`.
    public private(set) var pinnedThreadID: String?
    /// Root sessions of any app, not only the Codex desktop app's (for chats another host started, by thread id).
    public var anyApp = false

    public private(set) var activeThreadID: String?
    public private(set) var activeSessionVersion: UInt64 = 0

    private var root: String
    private var activeLogPath: String?
    private var activeModificationDate: Date?
    private var activeLength: UInt64 = 0
    private var lastFullScan = Date.distantPast
    private var lastThreadSearch = Date.distantPast
    private var lastSnapshot: TokenSnapshot?
    private var rootSessionCache: [String: Bool] = [:]
    private var threadFileChanged = false
    private let watcher = LogFolderWatcher()

    public init(sessionRoot: String = SessionPathResolver.resolveSessions()) {
        self.sessionRoot = URL(fileURLWithPath: sessionRoot).standardizedFileURL.path
        root = self.sessionRoot
        startWatching()
    }

    /// The newest token count of a rollout file, read whole; nil when it has none or cannot be read.
    public static func readLatest(path: String) -> TokenSnapshot? {
        guard let date = modificationDate(for: path) else { return nil }
        return readLatestTokenSnapshot(path: path, modificationDate: date)
    }

    // Also called from poll: Codex creates the sessions folder on its first chat, possibly after the overlay started.
    private func startWatching() {
        guard !watcher.isRunning, FileManager.default.fileExists(atPath: sessionRoot) else { return }
        // FSEvents reports real paths (/private/var/… for /var/…); enumerate from the same spelling.
        root = Self.realPath(sessionRoot) ?? sessionRoot
        watcher.start(path: root)
    }

    /// Pins monitoring to a specific `threadID` (setting `pinActiveSession = true`), or unpins when `nil`/blank.
    public func pin(threadID: String?) {
        if let id = threadID?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            pinnedThreadID = id
            pinActiveSession = true
        } else {
            pinnedThreadID = nil
            pinActiveSession = false
        }
    }

    public func poll(forceFullScan: Bool = false) -> TokenSnapshot? {
        guard FileManager.default.fileExists(atPath: sessionRoot) else { return nil }
        startWatching()
        let targetThreadID: String?
        if pinActiveSession {
            targetThreadID = pinnedThreadID
        } else if let preferred = preferredThreadID, !preferred.allSatisfy(\.isWhitespace) {
            targetThreadID = preferred
        } else {
            targetThreadID = nil
        }
        let useTargetThread = targetThreadID != nil
        processChangedPaths(allowAutomaticSwitch: !useTargetThread, targetThreadID: targetThreadID)

        if let targetThreadID {
            selectPreferredRootSession(threadID: targetThreadID)
        } else if forceFullScan || activeLogPath == nil
                    || Date().timeIntervalSince(lastFullScan) > Self.fullScanInterval {
            selectNewestRootSession()
        }

        guard let activeLogPath, FileManager.default.fileExists(atPath: activeLogPath),
              let stamp = Self.stamp(for: activeLogPath) else {
            return lastSnapshot
        }
        let (modificationDate, length) = stamp
        // The size counts too: while Codex keeps a log open, its write time can stay at the first write as it grows.
        if lastSnapshot != nil, modificationDate == activeModificationDate, length == activeLength {
            return lastSnapshot
        }
        if let parsed = Self.readLatestTokenSnapshot(path: activeLogPath, modificationDate: modificationDate) {
            // The file version is committed only after a full parse, so a half-written JSON line is never stuck on.
            activeModificationDate = modificationDate
            activeLength = length
            // A continuation file's name ends in a different id; the snapshot still belongs to the chosen thread.
            if let selected = activeThreadID, !selected.isEmpty, selected != parsed.threadID {
                lastSnapshot = TokenSnapshot(
                    threadID: selected, logPath: parsed.logPath, totalTokens: parsed.totalTokens,
                    inputTokens: parsed.inputTokens, cachedInputTokens: parsed.cachedInputTokens,
                    outputTokens: parsed.outputTokens, reasoningOutputTokens: parsed.reasoningOutputTokens,
                    contextUsedTokens: parsed.contextUsedTokens, contextWindowTokens: parsed.contextWindowTokens,
                    updatedAt: parsed.updatedAt)
            } else {
                lastSnapshot = parsed
            }
        }
        return lastSnapshot
    }

    private func processChangedPaths(allowAutomaticSwitch: Bool, targetThreadID: String?) {
        let changed = watcher.drain()
        if changed.rescan {
            // FSEvents dropped events: look again as the watcher would have told.
            if allowAutomaticSwitch { lastFullScan = .distantPast } else { threadFileChanged = true }
        }
        var newestPath = activeLogPath
        var newestDate = activeLogPath.flatMap(Self.modificationDate(for:)) ?? .distantPast
        var visited = Set<String>()
        for path in changed.paths {
            if !allowAutomaticSwitch {
                // Another file of the chosen thread was written (its continuation): choose again among them.
                if let wanted = targetThreadID, !wanted.isEmpty, !Self.samePath(path, activeLogPath),
                   (path as NSString).lastPathComponent.range(of: wanted, options: .caseInsensitive) != nil {
                    threadFileChanged = true
                }
                continue
            }
            if pinActiveSession, activeLogPath != nil, !Self.samePath(path, activeLogPath) { continue }
            guard visited.insert(path.lowercased()).inserted, FileManager.default.fileExists(atPath: path),
                  isRootDesktopSession(path: path) else { continue }
            let date = Self.modificationDate(for: path) ?? .distantPast
            if date >= newestDate {
                newestPath = path
                newestDate = date
            }
        }
        if let newestPath, !Self.samePath(newestPath, activeLogPath) {
            switchActiveLog(path: newestPath, threadID: nil)
        }
    }

    private func selectPreferredRootSession(threadID: String) {
        // Besides FSEvents, the chat's files are looked up again every 20 s, so a missed event cannot keep an old
        // file of a continued chat on screen.
        if activeThreadID?.caseInsensitiveCompare(threadID) == .orderedSame,
           let activeLogPath, FileManager.default.fileExists(atPath: activeLogPath),
           !threadFileChanged, Date().timeIntervalSince(lastThreadSearch) <= Self.fullScanInterval {
            return
        }
        threadFileChanged = false
        lastThreadSearch = Date()
        // A chat that was continued later is written to a second file named <thread id>_<other id>.jsonl, so every
        // file carrying the thread id is a candidate and the most recently written one is current.
        var bestPath: String?
        var bestDate = Date.distantPast
        for path in logFiles() where (path as NSString).lastPathComponent.range(of: threadID, options: .caseInsensitive) != nil
            && isRootDesktopSession(path: path) {
            let date = Self.modificationDate(for: path) ?? .distantPast
            if bestPath == nil || date > bestDate {
                bestPath = path
                bestDate = date
            }
        }
        switchActiveLog(path: bestPath, threadID: threadID)
    }

    private func selectNewestRootSession() {
        lastFullScan = Date()
        // Every log ever seen is remembered; past a few thousand the memory is dropped and refilled as needed.
        if rootSessionCache.count > 4096 { rootSessionCache.removeAll() }
        if pinActiveSession, let activeLogPath, FileManager.default.fileExists(atPath: activeLogPath) { return }
        let candidates = logFiles().map { ($0, Self.modificationDate(for: $0) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
        for (path, _) in candidates where isRootDesktopSession(path: path) {
            if !Self.samePath(activeLogPath, path) {
                switchActiveLog(path: path, threadID: Self.extractThreadID(path: path))
            }
            return
        }
    }

    /// Every *.jsonl under the sessions folder.
    private func logFiles() -> [String] {
        guard let enumerator = FileManager.default.enumerator(
            at: URL(fileURLWithPath: root).resolvingSymlinksInPath(), includingPropertiesForKeys: [.isRegularFileKey], options: []) else {
            return []
        }
        var files: [String] = []
        for case let url as URL in enumerator where url.pathExtension.caseInsensitiveCompare("jsonl") == .orderedSame {
            files.append(url.path)
        }
        return files
    }

    private func isRootDesktopSession(path: String) -> Bool {
        if let cached = rootSessionCache[path] { return cached }
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        do {
            // Created can fire before Codex has written the first line: a passing failure must not be cached.
            guard let firstLine = try Self.readFirstLineData(from: handle),
                  !String(decoding: firstLine, as: UTF8.self).allSatisfy(\.isWhitespace),
                  let rootObject = try JSONSerialization.jsonObject(with: firstLine) as? [String: Any] else {
                return false
            }
            guard rootObject["type"] as? String == "session_meta",
                  let payload = rootObject["payload"] as? [String: Any] else {
                rootSessionCache[path] = false
                return false
            }
            // A monitor for another host's chats (e.g. Paseo Codex) accepts any valid session_meta payload,
            // including CLI/exec and object-typed subagent sources (Windows TokenLogMonitor.cs parity).
            if anyApp {
                rootSessionCache[path] = true
                return true
            }
            // Desktop builds name themselves differently ("Codex Desktop", "codex_work_desktop"); the CLI and editor
            // plugins never say desktop.
            guard let originator = payload["originator"] as? String,
                  originator.range(of: "desktop", options: .caseInsensitive) != nil else {
                rootSessionCache[path] = false
                return false
            }
            // A desktop root session's first line always has source "vscode"; sub-agents later replay the parent
            // session, so only the first physical line is checked, never the whole file.
            let isRoot = (payload["source"] as? String)?.caseInsensitiveCompare("vscode") == .orderedSame
            rootSessionCache[path] = isRoot
            return isRoot
        } catch {
            // The first line may still be being written; the next change or full scan retries.
            return false
        }
    }

    private static func readFirstLineData(from handle: FileHandle, maximumBytes: Int = 4 * 1024 * 1024) throws -> Data? {
        var firstLine = Data()
        while firstLine.count < maximumBytes {
            let chunk = try handle.read(upToCount: min(64 * 1024, maximumBytes - firstLine.count)) ?? Data()
            if chunk.isEmpty { return firstLine.isEmpty ? nil : firstLine }
            if let newline = chunk.firstIndex(of: 0x0A) {
                firstLine.append(chunk[chunk.startIndex..<newline])
                return firstLine
            }
            firstLine.append(chunk)
        }
        // A huge first line is neither read without limit nor judged from a cut JSON.
        return nil
    }

    private func switchActiveLog(path: String?, threadID: String?) {
        let threadID = threadID ?? path.map(Self.extractThreadID(path:))
        if Self.samePath(activeLogPath, path), Self.sameText(activeThreadID, threadID) { return }
        activeLogPath = path
        activeThreadID = threadID
        activeModificationDate = nil
        activeLength = 0
        lastSnapshot = nil
        activeSessionVersion &+= 1
    }

    // MARK: bug report

    /// For a bug report: whether the chat's log was found and why it was or was not used. The first line's app
    /// name, source and version, sizes and timings only; never the chat's content.
    public func describe(threadID: String?) -> String {
        var text = ""
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"]?.trimmingCharacters(in: .whitespaces) ?? ""
        let found = FileManager.default.fileExists(atPath: sessionRoot)
        text += "codex home \(home.isEmpty ? "default" : "set") · sessions folder \(found ? "found" : "missing")\n"
        guard let threadID, !threadID.allSatisfy(\.isWhitespace), found else {
            return text + "codex last connected chat: none\n"
        }
        let files = logFiles()
            .filter { ($0 as NSString).lastPathComponent.range(of: threadID, options: .caseInsensitive) != nil }
            .map { ($0, Self.modificationDate(for: $0) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }.prefix(5)
        text += "codex last connected chat \(CodexText.shortThreadID(threadID)) · log files \(files.count)\n"
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "MM-dd HH:mm"
        for (file, written) in files {
            var originator: String?, source: String?, version: String?
            var firstLength = 0
            if let handle = FileHandle(forReadingAtPath: file) {
                let line = (try? Self.readFirstLineData(from: handle)) ?? nil
                try? handle.close()
                let lineText = line.map { String(decoding: $0, as: UTF8.self) } ?? ""
                firstLength = lineText.utf16.count
                if let line, let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                    if let payload = object["payload"] as? [String: Any] {
                        originator = payload["originator"] as? String
                        source = payload["source"] as? String
                        version = payload["cli_version"] as? String
                    }
                } else {
                    originator = "(first line not JSON)"
                }
            }
            let started = Date()
            let found = Self.readLatestTokenSnapshot(path: file, modificationDate: written) != nil
            let size = (Self.stamp(for: file)?.1).map { Double($0) / 1_048_576 } ?? 0
            text += "  log \(String(format: "%.1f", size)) MB · written \(stamp.string(from: written))"
                + " · first line \(firstLength) chars · app \(originator ?? "none") · source \(source ?? "none")"
                + " · version \(version ?? "none") · used \(isRootDesktopSession(path: file) ? "yes" : "no")"
                + " · token count \(found ? "found" : "missing") in \(String(format: "%.1f", Date().timeIntervalSince(started))) s\n"
        }
        return text
    }

    // MARK: token count

    private static func readLatestTokenSnapshot(path: String, modificationDate: Date) -> TokenSnapshot? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        do {
            let fileLength = try handle.seekToEnd()
            var blockEnd = fileLength
            while blockEnd > 0 {
                let blockStart = blockEnd > tailBytes ? blockEnd - tailBytes : 0
                try handle.seek(toOffset: blockStart)
                let data = try handle.read(upToCount: Int(blockEnd - blockStart)) ?? Data()
                var text = String(decoding: data, as: UTF8.self)
                if blockStart > 0 {
                    // This chunk may start mid-line; the next chunk's overlap completes that line.
                    if let newline = text.firstIndex(of: "\n") {
                        text = String(text[text.index(after: newline)...])
                    } else {
                        text = ""
                    }
                }
                if let parsed = parseLatestTokenSnapshot(text: text, path: path, modificationDate: modificationDate) {
                    return parsed
                }
                if blockStart == 0 { break }
                blockEnd = min(fileLength, blockStart + historicalOverlapBytes)
            }
        } catch {
            // The log may be half written; the last frame stays and the next update parses again.
        }
        return nil
    }

    static func parseLatestTokenSnapshot(text: String, path: String, modificationDate: Date) -> TokenSnapshot? {
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false).reversed() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, line.contains("\"token_count\"") else { continue }
            // Codex may be appending the last line; a line that does not parse is passed for the one before it.
            guard let root = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  root["type"] as? String == "event_msg",
                  let payload = root["payload"] as? [String: Any],
                  payload["type"] as? String == "token_count",
                  let info = payload["info"] as? [String: Any],
                  let total = info["total_token_usage"] as? [String: Any],
                  let last = info["last_token_usage"] as? [String: Any] else { continue }
            return TokenSnapshot(
                threadID: extractThreadID(path: path),
                logPath: path,
                totalTokens: integer(total["total_tokens"]),
                inputTokens: integer(total["input_tokens"]),
                cachedInputTokens: integer(total["cached_input_tokens"]),
                outputTokens: integer(total["output_tokens"]),
                reasoningOutputTokens: integer(total["reasoning_output_tokens"]),
                contextUsedTokens: integer(last["total_tokens"]),
                contextWindowTokens: integer(info["model_context_window"]),
                updatedAt: modificationDate)
        }
        return nil
    }

    private static func integer(_ value: Any?) -> Int64 {
        guard let value, let number = try? CodexJSON.tryInt64(value) else { return 0 }
        return number
    }

    static func extractThreadID(path: String) -> String {
        let fileName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let units = Array(fileName.utf16)
        return units.count >= 36 ? String(decoding: units.suffix(36), as: UTF16.self) : fileName
    }

    private static func modificationDate(for path: String) -> Date? {
        stamp(for: path)?.0
    }

    private static func stamp(for path: String) -> (Date, UInt64)? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        let seconds = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
        return (Date(timeIntervalSince1970: seconds), UInt64(info.st_size))
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func samePath(_ left: String?, _ right: String?) -> Bool { sameText(left, right) }

    private static func sameText(_ left: String?, _ right: String?) -> Bool {
        switch (left, right) {
        case (nil, nil): return true
        case let (left?, right?): return left.caseInsensitiveCompare(right) == .orderedSame
        default: return false
        }
    }
}

/// FSEvents on the sessions folder, file-level, collecting the *.jsonl paths written since the last drain.
final class LogFolderWatcher {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var pending: [String] = []
        var mustRescan = false
        var stopped = false

        func add(_ paths: [String], rescan: Bool) {
            lock.lock()
            if !stopped {
                pending.append(contentsOf: paths)
                if rescan { mustRescan = true }
            }
            lock.unlock()
        }
    }

    private let state = State()
    private let streamLock = NSLock()
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "TokenOverlay.TokenLogMonitor.events")

    var isRunning: Bool { streamLock.withLock { stream != nil } }

    func start(path: String) {
        let alreadyRunning = streamLock.withLock { stream != nil }
        guard !alreadyRunning else { return }
        let retainedInfo = Unmanaged.passRetained(state).toOpaque()
        defer { Unmanaged<State>.fromOpaque(retainedInfo).release() }
        var context = FSEventStreamContext(
            version: 0,
            info: retainedInfo,
            retain: { ptr in
                guard let ptr else { return nil }
                _ = Unmanaged<State>.fromOpaque(ptr).retain()
                return ptr
            },
            release: { ptr in
                guard let ptr else { return }
                Unmanaged<State>.fromOpaque(ptr).release()
            },
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let state = Unmanaged<State>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self)
            var found: [String] = []
            var rescan = false
            for index in 0..<count {
                let flag = Int(flags[index])
                if flag & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                           | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged
                           | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount) != 0 { rescan = true }
                if let path = list[index] as? String, path.lowercased().hasSuffix(".jsonl") { found.append(path) }
            }
            state.add(found, rescan: rescan)
        }
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
                           | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)
        guard let created = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, [path] as CFArray,
                                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.05, flags) else {
            return
        }
        FSEventStreamSetDispatchQueue(created, queue)
        if FSEventStreamStart(created) {
            streamLock.withLock { stream = created }
        } else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
        }
    }

    func drain() -> (paths: [String], rescan: Bool) {
        state.lock.lock()
        defer { state.pending.removeAll(); state.mustRescan = false; state.lock.unlock() }
        return (state.pending, state.mustRescan)
    }

    deinit {
        state.lock.withLock { state.stopped = true }
        let active = streamLock.withLock { () -> FSEventStreamRef? in
            let current = stream
            stream = nil
            return current
        }
        guard let active else { return }
        FSEventStreamStop(active)
        FSEventStreamInvalidate(active)
        FSEventStreamRelease(active)
    }
}
