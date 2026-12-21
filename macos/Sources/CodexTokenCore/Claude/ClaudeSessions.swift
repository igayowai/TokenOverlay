import Foundation

// Which Claude Code session a Claude desktop window shows, and its capsule (ClaudeSessionIndex and
// ClaudeDesktopSource in ClaudeDesktop.cs:325-621 on pc/tokenoverlay-main e0e3e10).
// The desktop app keeps one local_*.json per Code-tab session under
// ~/Library/Application Support/Claude/claude-code-sessions/<uuid>/<uuid>/ (Windows: Claude-Data, Packages\Claude_*,
// %APPDATA%\Claude). Only the fields below are kept; nothing is written.

/// One Code-tab session the desktop app lists (archived ones are left out).
public struct ClaudeSessionEntry: Equatable, Sendable {
    public var cliSessionID: String
    public var title: String
    public var model: String?
    public var cwd: String?
    /// When the app last showed this session (`lastFocusedAt`, ms), if the file says.
    public var lastFocusedAt: Date?
    /// The metadata file's write time.
    public var written: Date

    public init(cliSessionID: String, title: String, model: String? = nil, cwd: String? = nil,
                lastFocusedAt: Date? = nil, written: Date = .distantPast) {
        self.cliSessionID = cliSessionID; self.title = title; self.model = model; self.cwd = cwd
        self.lastFocusedAt = lastFocusedAt; self.written = written
    }

    /// Recency for the no-title fallback: when the app last showed it, else when its file was written.
    var recency: Date { lastFocusedAt ?? written }
}

/// Pure title → session rules. All string comparisons are ordinal (UTF-16 code units), as on Windows.
public enum ClaudeSessions {
    /// A Code tab's document is titled "<session title> - Claude Code".
    public static let codeTitleSuffix = " - Claude Code"

    public static let waitingMessage = "현재 화면 채팅 확인 대기"
    public static let notCodeMessage = "Claude Code 탭 세션이 아님 · 로컬 턴 기록 없음"
    public static let noUniqueMessage = "현재 화면 제목과 일치하는 유일한 로컬 Claude 세션을 확인할 수 없음"
    public static let noLogMessage = "세션 로그를 찾을 수 없음"

    /// "작업 - Claude Code" → "작업"; anything else (a regular chat, an empty title) → nil.
    public static func sessionTitle(fromDocument documentTitle: String?) -> String? {
        guard let documentTitle else { return nil }
        let text = Array(documentTitle.utf16), suffix = Array(codeTitleSuffix.utf16)
        guard text.count > suffix.count, text.suffix(suffix.count).elementsEqual(suffix) else { return nil }
        return String(decoding: text.dropLast(suffix.count), as: UTF16.self)
    }

    /// The session title a window shows (ClaudeDesktopSource.Poll): from the on-screen web documents' names, or a
    /// popped-out session window whose own name equals its single document's. Errors as Windows words them.
    public static func visibleTitle(documentNames: [String], windowName: String?) -> (title: String?, error: String?) {
        var names: [String] = []
        for name in documentNames where !name.allSatisfy(\.isWhitespace) && !names.contains(where: { same($0, name) }) {
            names.append(name)
        }
        var titles: [String] = []
        for title in names.compactMap(sessionTitle(fromDocument:)) where !titles.contains(where: { same($0, title) }) {
            titles.append(title)
        }
        if titles.isEmpty, names.count == 1, let windowName, same(windowName, names[0]) { titles = [names[0]] }
        if titles.count == 1 { return (titles[0], nil) }
        return (nil, names.isEmpty ? waitingMessage : notCodeMessage)
    }

    /// The one session id with exactly this title; nil when none or several (fail closed).
    public static func matchUniqueTitle(_ entries: [ClaudeSessionEntry], title: String) -> String? {
        var ids: [String] = []
        for entry in entries where same(entry.title, title) && !ids.contains(where: { same($0, entry.cliSessionID) }) {
            ids.append(entry.cliSessionID)
            if ids.count > 1 { return nil }
        }
        return ids.first
    }

    /// A split-view pane names its session only inside button labels ("<title>, rename session"): the longest known
    /// title the label starts with, followed by something other than a letter or digit.
    public static func matchLabelTitle(_ entries: [ClaudeSessionEntry], label: String) -> String? {
        let text = Array(label.utf16)
        var best: String?
        var bestLength = 0
        for entry in entries {
            let title = Array(entry.title.utf16)
            guard !title.isEmpty, text.count > title.count, text.starts(with: title),
                  !isLetterOrDigit(text[title.count]), title.count > bestLength else { continue }
            best = entry.title; bestLength = title.count
        }
        return best
    }

    /// The session a window title names. A Code-tab document title ("<title> - Claude Code") or a bare session title
    /// (a popped-out window) must match exactly one listed session. With no title known (nil or blank), the session
    /// the app showed most recently (`lastFocusedAt`, else the newest metadata file).
    public static func find(windowTitle: String?, in entries: [ClaudeSessionEntry]) -> ClaudeSessionEntry? {
        guard let windowTitle, !windowTitle.allSatisfy(\.isWhitespace) else { return mostRecent(entries) }
        let title = sessionTitle(fromDocument: windowTitle) ?? windowTitle
        guard let id = matchUniqueTitle(entries, title: title) else { return nil }
        return entries.first { same($0.cliSessionID, id) }
    }

    /// The session the app showed most recently; nil when it lists none.
    public static func mostRecent(_ entries: [ClaudeSessionEntry]) -> ClaudeSessionEntry? {
        var best: ClaudeSessionEntry?
        for entry in entries where best == nil || entry.recency > best!.recency { best = entry }
        return best
    }

    /// A GUID as .NET Guid.TryParse reads it (formats D, N, B, P); session ids from app metadata are never used as
    /// paths otherwise.
    public static func isSessionID(_ text: String) -> Bool {
        var chars = Array(text.utf8)
        if chars.count == 38, (chars.first == UInt8(ascii: "{") && chars.last == UInt8(ascii: "}"))
            || (chars.first == UInt8(ascii: "(") && chars.last == UInt8(ascii: ")")) {
            chars = Array(chars.dropFirst().dropLast())
        }
        func hex(_ c: UInt8) -> Bool {
            (48...57).contains(c) || (65...70).contains(c) || (97...102).contains(c)
        }
        if chars.count == 32 { return text.utf8.count == 32 && chars.allSatisfy(hex) }
        guard chars.count == 36 else { return false }
        for (i, c) in chars.enumerated() {
            if [8, 13, 18, 23].contains(i) { if c != UInt8(ascii: "-") { return false } } else if !hex(c) { return false }
        }
        return true
    }

    static func same(_ a: String, _ b: String) -> Bool { a.utf16.elementsEqual(b.utf16) }

    /// char.IsLetterOrDigit on one UTF-16 code unit (a lone surrogate is neither).
    private static func isLetterOrDigit(_ unit: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber: return true
        default: return false
        }
    }
}

/// Reads the desktop app's session metadata and finds session logs. Not thread-safe: use it from one queue.
public final class ClaudeSessionIndex {
    public let sessionRoots: [URL]
    public let projectsRoot: URL
    private var files: [String: (written: Date, entry: ClaudeSessionEntry?)] = [:]
    private var logs: [String: String] = [:]

    /// `~/Library/Application Support/Claude/claude-code-sessions`.
    public static var defaultSessionRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions", isDirectory: true)
    }

    /// `$CLAUDE_CONFIG_DIR/projects`, else `~/.claude/projects`.
    public static var defaultProjectsRoot: URL {
        let configured = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] ?? ""
        let home = configured.allSatisfy(\.isWhitespace)
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
            : URL(fileURLWithPath: configured, isDirectory: true)
        return home.appendingPathComponent("projects", isDirectory: true)
    }

    public init(sessionRoots: [URL] = [ClaudeSessionIndex.defaultSessionRoot],
                projectsRoot: URL = ClaudeSessionIndex.defaultProjectsRoot) {
        self.sessionRoots = sessionRoots; self.projectsRoot = projectsRoot
    }

    /// Every listed (not archived) session, re-reading only metadata files whose write time changed.
    public func entries() -> [ClaudeSessionEntry] {
        var seen = Set<String>()
        let manager = FileManager.default
        for root in sessionRoots {
            guard let walker = manager.enumerator(at: root.resolvingSymlinksInPath(), includingPropertiesForKeys: [.contentModificationDateKey],
                                                  options: [], errorHandler: { _, _ in true }) else { continue }
            for case let url as URL in walker {
                let name = url.lastPathComponent
                guard name.hasPrefix("local_"), name.hasSuffix(".json") else { continue }
                let written = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                let key = url.path
                seen.insert(key)
                if let known = files[key], known.written == written { continue }
                files[key] = (written, Self.readEntry(url, written: written))
            }
        }
        for gone in files.keys where !seen.contains(gone) { files.removeValue(forKey: gone) }
        return files.keys.sorted().compactMap { files[$0]?.entry }
    }

    /// ClaudeSessions.find over the current metadata.
    public func find(windowTitle: String?) -> ClaudeSessionEntry? {
        ClaudeSessions.find(windowTitle: windowTitle, in: entries())
    }

    /// The one session id with exactly this title (ResolveUniqueTitle).
    public func resolveUniqueTitle(_ title: String) -> String? {
        ClaudeSessions.matchUniqueTitle(entries(), title: title)
    }

    /// The app's title for a session; nil for one the app does not list (a terminal session, an archived one).
    public func title(of cliSessionID: String) -> String? {
        entries().first { ClaudeSessions.same($0.cliSessionID, cliSessionID) }?.title
    }

    /// A split-view pane's session title from one of its button labels.
    public func title(fromLabel label: String) -> String? {
        ClaudeSessions.matchLabelTitle(entries(), label: label)
    }

    /// The newest `<projects>/*/<id>.jsonl`; nil for an id that is not a session id or without a log.
    public func findLog(_ cliSessionID: String) -> String? {
        if let cached = logs[cliSessionID], FileManager.default.fileExists(atPath: cached) { return cached }
        // The id comes from app metadata; never let it act as a path.
        guard ClaudeSessions.isSessionID(cliSessionID) else { return nil }
        let manager = FileManager.default
        // Names, joined to the root as given (contentsOfDirectory(at:) would resolve /var to /private/var).
        guard let names = try? manager.contentsOfDirectory(atPath: projectsRoot.path) else { return nil }
        var found: (path: String, written: Date)?
        for name in names {
            var isDirectory: ObjCBool = false
            let folder = projectsRoot.appendingPathComponent(name, isDirectory: true)
            guard manager.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            let log = folder.appendingPathComponent(cliSessionID + ".jsonl")
            guard let attributes = try? manager.attributesOfItem(atPath: log.path),
                  (attributes[.type] as? FileAttributeType) != .typeDirectory else { continue }
            let written = attributes[.modificationDate] as? Date ?? .distantPast
            if found == nil || written > found!.written { found = (log.path, written) }
        }
        if let found { logs[cliSessionID] = found.path }
        return found?.path
    }

    private static func readEntry(_ url: URL, written: Date) -> ClaudeSessionEntry? {
        guard let data = try? Data(contentsOf: url),
              let r = (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) as? [String: Any],
              !ClaudeLogJSON.isTrue(r["isArchived"]),
              let id = r["cliSessionId"] as? String, let title = r["title"] as? String else { return nil }
        let focused = ClaudeLogJSON.number(r, "lastFocusedAt").map { Date(timeIntervalSince1970: Double($0) / 1000) }
        return ClaudeSessionEntry(cliSessionID: id, title: title, model: r["model"] as? String, cwd: r["cwd"] as? String,
                                  lastFocusedAt: focused, written: written)
    }
}

/// What one Claude session's capsule shows, plus the raw facts behind it.
public struct ClaudeSessionSnapshot: Equatable, Sendable {
    /// app `.claude`; turn, history, contextFill, ringNote. cacheNote/cacheBar/historyFooter are left nil for the
    /// cache formatter (fill them from `cache`).
    public var capsule: CapsuleData
    public var logPath: String
    /// Log facts merged with the plugin's bridge report.
    public var cache: ClaudeCacheState?
    /// Responses of the shown turn (telemetry).
    public var displayedResponses: [ClaudeResponse]
    /// The recent finished turns with their responses (before telemetry).
    public var recent: [ClaudeRecentTurn]
    public var context: Int64
    public var lastModel: String?
    /// The plugin's fresh compaction window, when it reported one.
    public var bridgeWindow: Int64?
    public var folder: String?
    public var workerCalls: [Date]
}

/// Result of one poll: which session, why none, and its snapshot.
public struct ClaudePollResult: Equatable, Sendable {
    public var sessionID: String?
    public var title: String?
    /// Waiting state for the capsule when no session is known ("현재 화면 채팅 확인 대기", …).
    public var error: String?
    /// The session was picked as the most recently shown one because no title was known.
    public var byFallback: Bool
    /// Changes whenever the shown session changes.
    public var sessionVersion: Int
    public var snapshot: ClaudeSessionSnapshot?
}

/// Foreground Claude window → session → capsule (ClaudeDesktopSource). Call from one background queue, once per tick
/// (Windows: every 350 ms), off the main thread: it reads files.
public final class ClaudeSessionSource {
    public let index: ClaudeSessionIndex
    public let bridgeFolder: URL
    public let settingsPath: String?
    /// Telemetry for a turn's responses (TelemetryStore.ClaudeTurn), when the receiver runs.
    public var modelRate: (([ClaudeResponse]) -> ModelRate)?

    /// The last few chats shown, most recent first: going back to one reads only what was written since.
    public static let keptReaders = 6
    private var readers: [(id: String, reader: ClaudeTurnReader)] = []
    private var sessionID: String?
    private var version = 0

    public init(index: ClaudeSessionIndex = ClaudeSessionIndex(), bridgeFolder: URL = ClaudeCacheBridge.defaultFolder,
                settingsPath: String? = nil) {
        self.index = index; self.bridgeFolder = bridgeFolder; self.settingsPath = settingsPath
    }

    /// From the window's web document names (AXWebArea titles) and the window's own title, as on Windows.
    /// No names at all (Accessibility not granted, nothing read) falls back to the most recently shown session.
    public func poll(documentNames: [String], windowName: String?, now: Date = Date()) -> ClaudePollResult {
        let visible = ClaudeSessions.visibleTitle(documentNames: documentNames, windowName: windowName)
        if visible.title == nil && documentNames.allSatisfy({ $0.allSatisfy(\.isWhitespace) }) {
            return poll(windowTitle: nil, now: now)
        }
        guard let title = visible.title else { return finish(id: nil, title: nil, error: visible.error, fallback: false, now: now) }
        return finish(id: index.resolveUniqueTitle(title), title: title, error: ClaudeSessions.noUniqueMessage,
                      fallback: false, now: now)
    }

    /// From one window title ("<title> - Claude Code" or a bare session title); nil = no title known → the session
    /// the app showed most recently.
    public func poll(windowTitle: String?, now: Date = Date()) -> ClaudePollResult {
        let entries = index.entries()
        let fallback = windowTitle.map { $0.allSatisfy(\.isWhitespace) } ?? true
        let entry = ClaudeSessions.find(windowTitle: windowTitle, in: entries)
        let title = entry?.title ?? windowTitle.flatMap { ClaudeSessions.sessionTitle(fromDocument: $0) ?? $0 }
        let error = fallback ? ClaudeSessions.waitingMessage : ClaudeSessions.noUniqueMessage
        return finish(id: entry?.cliSessionID, title: fallback ? entry?.title : title, error: error, fallback: fallback, now: now)
    }

    private func finish(id found: String?, title: String?, error: String?, fallback: Bool, now: Date) -> ClaudePollResult {
        var id = found
        var problem = id == nil ? error : nil
        let log = id.flatMap(index.findLog)
        if id != nil && log == nil { problem = ClaudeSessions.noLogMessage; id = nil }
        if sessionID != id { sessionID = id; version += 1 }
        let snapshot = id.flatMap { id in log.map { snapshot(reader: reader(for: id), id: id, log: $0, title: title, now: now) } }
        return ClaudePollResult(sessionID: id, title: title, error: problem, byFallback: fallback && id != nil,
                                sessionVersion: version, snapshot: snapshot)
    }

    /// A session known by its id (a split-view pane's, Paseo's); nil when its log is not found.
    public func read(sessionID id: String, title: String?, now: Date = Date()) -> ClaudeSessionSnapshot? {
        guard let log = index.findLog(id) else { return nil }
        return snapshot(reader: reader(for: id), id: id, log: log, title: title, now: now)
    }

    private func reader(for id: String) -> ClaudeTurnReader {
        let at = readers.firstIndex { $0.id == id }
        let reader = at.map { readers[$0].reader } ?? ClaudeTurnReader()
        if let at { readers.remove(at: at) }
        readers.insert((id, reader), at: 0)
        if readers.count > Self.keptReaders { readers.removeLast() }
        return reader
    }

    private func snapshot(reader: ClaudeTurnReader, id: String, log: String, title: String?, now: Date) -> ClaudeSessionSnapshot {
        // A long log is read through in one poll rather than one 16 MB piece per poll.
        var turn = reader.read(path: log)
        var pass = 0
        while turn == nil && !reader.caughtUp && pass < 15 { turn = reader.read(path: log); pass += 1 }
        if let shown = turn, shown.seconds != nil, let modelRate { turn = shown.with(modelRate(reader.displayedResponses)) }
        // The window the session's own process settled on (its plugin says), which a later /autocompact elsewhere does not move.
        let sessionFile = ((log as NSString).lastPathComponent as NSString).deletingPathExtension
        let bridge = ClaudeCacheBridge.of(sessionID: sessionFile, folder: bridgeFolder)
        let window = bridge.flatMap { $0.window > 0 && $0.isFresh(now: now) ? $0.window : nil }
        // A ping keeps the cache without a line in the log; the plugin says when it last did.
        let cache = reader.cache?.merged(with: bridge)
        let recent = reader.recent(TurnHistory.size)
        let history = recent.map { r in modelRate.map { r.turn.with($0(r.responses)) } ?? r.turn }
        var capsule = CapsuleData(app: .claude, threadID: id, updatedAt: now)
        capsule.threadTitle = title
        capsule.turn = turn
        capsule.history = TurnHistory(turns: history)
        capsule.contextFill = ClaudeContext.claudeFill(context: reader.context, model: reader.lastModel, window: window,
                                                       settingsPath: settingsPath)
        capsule.ringNote = ClaudeContext.claudeNote(model: reader.lastModel, window: window, effort: reader.lastEffort,
                                                    settingsPath: settingsPath)
        return ClaudeSessionSnapshot(capsule: capsule, logPath: log, cache: cache, displayedResponses: reader.displayedResponses,
                                     recent: recent, context: reader.context, lastModel: reader.lastModel,
                                     bridgeWindow: window, folder: reader.folder, workerCalls: reader.workerCalls)
    }
}
