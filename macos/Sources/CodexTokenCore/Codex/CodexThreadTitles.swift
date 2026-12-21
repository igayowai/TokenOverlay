import Foundation
import SQLite3

/// Codex chat titles from its state database (port of CodexThreadTitles.cs). Codex stopped adding new chats to
/// session_index.jsonl (last write 2026-10-15); their titles live in state_<n>.sqlite, table threads. Only id and
/// the shown title (name when set, else title) are read, through the system SQLite opened read-only
/// (`file:…?mode=ro`, SQLITE_OPEN_READONLY): Codex's files are never written.
public enum CodexStateTitles {
    static let query = "select id, coalesce(nullif(name, ''), title) from threads where archived = 0"

    public static func read(codexHome: String) -> [String: String]? {
        guard let path = latest(codexHome: codexHome) else { return nil }
        let base = URL(fileURLWithPath: path).absoluteString
        if let titles = read(uri: base + "?mode=ro") { return titles }
        // Only when the read-only open itself fails (a WAL database whose -shm file is missing cannot be opened
        // read-only): read it as an unchanging file. Still nothing is written.
        return read(uri: base + "?immutable=1")
    }

    private static func read(uri: String) -> [String: String]? {
        var db: OpaquePointer?
        var statement: OpaquePointer?
        defer {
            if statement != nil { sqlite3_finalize(statement) }
            if db != nil { sqlite3_close_v2(db) }
        }
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 200)
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        var titles: [String: String] = [:]
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            if let idText = sqlite3_column_text(statement, 0), let titleText = sqlite3_column_text(statement, 1) {
                let id = String(cString: idText), title = String(cString: titleText)
                if !id.isEmpty && !title.isEmpty { titles[id] = title }
            }
            step = sqlite3_step(statement)
        }
        return step == SQLITE_DONE ? titles : nil
    }

    /// The highest-numbered state database, as Codex migrates by bumping the number.
    static func latest(codexHome: String) -> String? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: codexHome) else { return nil }
        var best: (number: Int, name: String)?
        for name in names where name.hasPrefix("state_") && name.hasSuffix(".sqlite") {
            let middle = name.dropFirst("state_".count).dropLast(".sqlite".count)
            guard let number = Int(middle.trimmingCharacters(in: .whitespaces)), number >= 0 else { continue }
            if best == nil || number > best!.number { best = (number, name) }
        }
        return best.map { (codexHome as NSString).appendingPathComponent($0.name) }
    }
}

/// Codex chat titles by thread id, and the chat a visible title names (port of ThreadTitleReader,
/// TurnStatistics.cs:619-689). Index file names merged with database titles (the database wins: it holds renames).
/// Not thread-safe: use from the poll queue.
public final class CodexThreadTitles {
    public let codexHome: String
    private var indexWritten: Date?
    private var names: [String: String] = [:]
    private var stateTitles: [String: String] = [:]
    private var stateReadAt: TimeInterval?
    public static let stateRereadSeconds: TimeInterval = 3
    private let clock: () -> TimeInterval

    public init(codexHome: String = SessionPathResolver.resolveCodexHome(),
                clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.codexHome = codexHome
        self.clock = clock
    }

    /// The Windows reader is made from the sessions folder; its parent is CODEX_HOME.
    public convenience init(sessionRoot: String) {
        self.init(codexHome: (sessionRoot as NSString).deletingLastPathComponent)
    }

    /// The one local chat whose title is `title`; nil when none or several match (fail closed).
    public func resolveUniqueTitle(_ title: String?) -> String? {
        guard let title, !title.allSatisfy(\.isWhitespace) else { return nil }
        _ = read("")
        if let id = Self.matchUniqueTitle(merged(), title) { return id }
        // Unknown title: a chat newer than the last database read, or renamed since. Read again, at most every 3 s.
        guard stateDue() else { return nil }
        readState()
        return Self.matchUniqueTitle(merged(), title)
    }

    /// Exact title first. A long title is cut on screen and ends in "…": then the one chat whose title starts with
    /// the visible part. Two candidates either way: no match, never a guess.
    public static func matchUniqueTitle(_ names: [String: String], _ title: String) -> String? {
        var matches = names.filter { $0.value == title }.map(\.key).prefix(2)
        if matches.isEmpty, title.hasSuffix("…") {
            var shown = String(title.dropLast())
            while let lastCharacter = shown.last, lastCharacter.isWhitespace { shown.removeLast() }
            if !shown.isEmpty { matches = names.filter { $0.value.hasPrefix(shown) }.map(\.key).prefix(2) }
        }
        return matches.count == 1 ? matches.first : nil
    }

    /// The chat's title: the database's, else the index file's, else the short thread id.
    public func read(_ id: String) -> String {
        let index = (codexHome as NSString).appendingPathComponent("session_index.jsonl")
        if let modified = (try? FileManager.default.attributesOfItem(atPath: index))?[.modificationDate] as? Date,
           modified != indexWritten, let data = FileManager.default.contents(atPath: index) {
            for raw in data.split(separator: UInt8(ascii: "\n")) {
                // A line of another shape is skipped; it must not stop the chat on screen from being read.
                guard let row = try? JSONSerialization.jsonObject(with: Data(raw)) as? [String: Any],
                      let threadID = row["id"] as? String, !threadID.isEmpty,
                      let name = row["thread_name"] as? String else { continue }
                names[threadID] = name
            }
            indexWritten = modified
        }
        if !id.isEmpty, stateTitles[id] == nil, stateDue() { readState() }
        return stateTitles[id] ?? names[id] ?? CodexText.shortThreadID(id)
    }

    private func stateDue() -> Bool {
        guard let at = stateReadAt else { return true }
        return clock() - at >= Self.stateRereadSeconds
    }

    private func readState() {
        stateReadAt = clock()
        if let titles = CodexStateTitles.read(codexHome: codexHome) { stateTitles = titles }
    }

    private func merged() -> [String: String] {
        names.merging(stateTitles) { _, state in state }
    }

    /// The Codex home screen's title: no chat is open (Windows moves the capsule's anchor for it).
    public static func isHomeTitle(_ title: String?) -> Bool {
        title == "ChatGPT" || title == "Codex"
    }
}

/// Which Codex chat is on screen, from the visible chat title (port of VisibleThreadRouteMonitor). On Windows the
/// title is the Name of the foreground Codex window's web document (UIA AutomationId RootWebArea); on the Mac the
/// app reads the same title through Accessibility (AXWebArea) and hands it in. There is no Codex IPC socket on this
/// Mac, so this is the only route. Not thread-safe: use from the poll queue.
public final class CodexTitleRoute {
    public let titles: CodexThreadTitles
    public private(set) var visibleTitle: String?
    private var threadID: String?
    private var version: UInt64 = 0

    public static let unmatched = "현재 화면 제목과 일치하는 유일한 로컬 채팅을 확인할 수 없음"
    public static let waiting = "현재 화면 채팅 확인 대기"

    public init(titles: CodexThreadTitles) {
        self.titles = titles
    }

    /// - Parameters:
    ///   - visibleTitle: the chat title of the Codex window in front; nil when no Codex window (or no chat document)
    ///     is in front.
    ///   - readFailed: reading the title through Accessibility failed (Windows: a UIA exception).
    public func poll(visibleTitle: String?, readFailed: Bool = false) -> ActiveThreadRouteStatus {
        var id: String?
        var error: String?
        if readFailed {
            error = Self.waiting
        } else if let visibleTitle {
            id = titles.resolveUniqueTitle(visibleTitle)
            if id == nil { error = Self.unmatched }
        }
        if threadID != id {
            threadID = id
            version &+= 1
        }
        self.visibleTitle = readFailed ? nil : visibleTitle
        let connected = id != nil
        return ActiveThreadRouteStatus(threadID: id, activeWindowCount: connected ? 1 : 0, isConnected: connected,
                                       version: version, socketPath: nil, lastError: error)
    }
}
