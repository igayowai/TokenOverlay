import Foundation

/// Port of DiagnosticLog.cs: a small daily log for bug reports — what the overlay saw and what went wrong, never
/// conversation text, chat titles, login details or the user's folder name. Lines are
/// `yyyy-MM-dd HH:mm:ss.SSS [LEVEL] area: message` (later lines of a message indented by four spaces) in
/// `overlay-yyyyMMdd.log`; seven days are kept, each day at most 2 MB. Thread-safe.
public final class DiagnosticLog {
    public static let dayLimit: Int64 = 2 * 1024 * 1024
    public static let keptDays = 7

    /// The app's log in ~/Library/Logs/TokenOverlay.
    public static let shared = DiagnosticLog(folder: OverlayFolders.logsFolder)

    public static func info(_ area: String, _ message: String) { shared.info(area, message) }
    public static func error(_ area: String, _ message: String) { shared.error(area, message) }
    public static func change(_ key: String, _ value: String) { shared.change(key, value) }

    public let folder: URL
    private let lock = NSLock()
    private var last: [String: String] = [:]
    private let now: () -> Date
    private let home: String
    private let userNames: [String]

    /// - Parameters:
    ///   - now: the clock (checks move it).
    ///   - home, userName: what Scrub hides; the running user's by default.
    public init(folder: URL, now: @escaping () -> Date = Date.init, home: String = NSHomeDirectory(), userName: String = NSUserName()) {
        self.folder = folder
        self.now = now
        self.home = home
        // The home folder's name can differ from the sign-in name.
        let homeName = (home as NSString).lastPathComponent
        userNames = Array(Set([userName, homeName].filter { $0.count >= 3 }))
    }

    public func info(_ area: String, _ message: String) { write("INFO", area, message) }
    public func error(_ area: String, _ message: String) { write("ERROR", area, message) }

    /// Writes only when the value differs from the last one written under this key: state, not every poll.
    public func change(_ key: String, _ value: String) {
        lock.lock()
        let same = last[key] == value
        if !same { last[key] = value }
        lock.unlock()
        if !same { write("INFO", key, value) }
    }

    /// The value last written under a `change` key (the bug report's route line).
    public func lastValue(_ key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return last[key]
    }

    /// The home folder becomes `~`, the user's name `%USERNAME%` (Windows: %USERPROFILE%, %USERNAME%).
    public func scrub(_ text: String) -> String {
        var text = text
        if home.count > 1 {
            text = text.replacingOccurrences(of: home, with: "~", options: .caseInsensitive)
        }
        for user in userNames {
            text = text.replacingOccurrences(of: user, with: "%USERNAME%", options: .caseInsensitive)
        }
        return text
    }

    static func stamp(_ date: Date, _ format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    /// The line as written (with its newline).
    public func line(_ level: String, _ area: String, _ message: String, at date: Date) -> String {
        let text = "\(Self.stamp(date, "yyyy-MM-dd HH:mm:ss.SSS")) [\(level)] \(area): \(scrub(message))"
        return text.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "\n    ") + "\n"
    }

    public func fileURL(for date: Date) -> URL { folder.appendingPathComponent("overlay-\(Self.stamp(date, "yyyyMMdd")).log") }

    private func write(_ level: String, _ area: String, _ message: String) {
        let date = now()
        let text = line(level, area, message, at: date)
        lock.lock()
        defer { lock.unlock() }
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = fileURL(for: date)
            let length = ((try? manager.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
            if length >= Self.dayLimit { return }
            if length == 0 { prune(before: date) }
            if !manager.fileExists(atPath: url.path) { manager.createFile(atPath: url.path, contents: nil) }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
        } catch {}
    }

    /// Logs last written more than seven days ago go, checked when a day's file is begun.
    private func prune(before date: Date) {
        let manager = FileManager.default
        let limit = date.addingTimeInterval(-Double(Self.keptDays) * 86_400)
        guard let names = try? manager.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where name.hasPrefix("overlay-") && name.hasSuffix(".log") {
            let url = folder.appendingPathComponent(name)
            if let modified = (try? manager.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date, modified < limit {
                try? manager.removeItem(at: url)
            }
        }
    }

    /// The kept logs, oldest first.
    public func logFiles() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix("overlay-") && $0.hasSuffix(".log") }.sorted().map { folder.appendingPathComponent($0) }
    }

    /// "TokenOverlay-log-pc-3f9a1c2b-20261205-1930.zip" in `destination` (the Desktop in the app): summary.txt
    /// (scrubbed) and the kept logs. Zipped with /usr/bin/ditto. Returns the zip's path.
    public func createReport(summary: String, destination: URL, deviceID: String = DeviceIdentity.id) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        let zip = destination.appendingPathComponent("TokenOverlay-log-\(deviceID)-\(Self.stamp(now(), "yyyyMMdd-HHmm")).zip")
        let staging = manager.temporaryDirectory.appendingPathComponent("TokenOverlay-report-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        // With a byte-order mark, as Windows writes it (Notepad and TextEdit both read it).
        try (Data([0xEF, 0xBB, 0xBF]) + Data(scrub(summary).utf8)).write(to: staging.appendingPathComponent("summary.txt"))
        lock.lock()
        let logs = logFiles()
        for log in logs { try? manager.copyItem(at: log, to: staging.appendingPathComponent(log.lastPathComponent)) }
        lock.unlock()
        if manager.fileExists(atPath: zip.path) { try manager.removeItem(at: zip) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        // No resource forks, extended attributes or ACLs: a plain zip with only the files (no __MACOSX/._*).
        process.arguments = ["-c", "-k", "--norsrc", "--noextattr", "--noacl", staging.path, zip.path]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw NSError(domain: "TokenOverlay.report", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "zip 실패: " + text.trimmingCharacters(in: .whitespacesAndNewlines)])
        }
        return zip
    }
}

/// State lines the poll writes (OverlayContext.Diagnostics.cs LogPollState): never the chat title itself, only
/// whether one was seen and its length; the route's reason text is kept (it names no chat).
public enum DiagnosticLines {
    /// "Codex · connected True · windows 1 · chat 019a…5c2d1e · title 23 chars · <reason>"
    public static func route(app: String, route: ActiveThreadRouteStatus, title: String?, homeScreen: Bool) -> String {
        let shownTitle = title == nil ? "none" : homeScreen ? "home" : "\(title!.utf16.count) chars"
        let chat = route.threadID.map { $0.allSatisfy(\.isWhitespace) } ?? true
            ? "none" : OverlayFormat.shortThreadID(route.threadID!)
        let reason = route.lastError.map { $0.isEmpty ? "" : " · " + $0 } ?? ""
        return "\(app) · connected \(route.isConnected ? "True" : "False") · windows \(route.activeWindowCount) · "
            + "chat \(chat) · title \(shownTitle)\(reason)"
    }
}
