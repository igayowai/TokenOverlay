import Darwin
import Foundation

/// Antigravity's own limits (AntigravityQuota.cs), as its local language server or `agy usage --json` reports them:
/// RetrieveUserQuotaSummary → {"response":{"groups":[{"displayName":"Gemini Models","buckets":[
///   {"bucketId":"gemini-weekly","window":"weekly","remainingFraction":0.98,"resetTime":"…Z"},
///   {"bucketId":"gemini-5h","window":"5h","remainingFraction":0.94,"resetTime":"…Z"}]}, …]}}
/// The Gemini group only (user's pick on Windows, 2026-12-04). A bucket with nothing left has no remainingFraction
/// (protobuf JSON leaves zeros out), so a missing share reads as 0. When Antigravity.app's local server is not
/// running (e.g. Paseo using `agy acp` alone), `read` falls back to `agy usage --json`.
public enum AntigravityQuota {
    /// One window: the share still left (0...1) and when it fills up again.
    public struct Window: Equatable, Sendable {
        public var left: Double
        public var resetsAt: Date?
        public init(left: Double, resetsAt: Date?) { self.left = left; self.resetsAt = resetsAt }
    }

    public struct Reading: Equatable, Sendable {
        public var fiveHours: Window?
        public var week: Window?
        public init(fiveHours: Window?, week: Window?) { self.fiveHours = fiveHours; self.week = week }
    }

    static let method = "exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary"
    static let body = #"{"metadata":{"ideName":"antigravity","extensionName":"antigravity","locale":"en"}}"#

    /// The running server's http port and CSRF token, from the newest `daemon/hub_*.json` (AntigravityCompactor.Hub).
    /// The token is only ever put in the request header.
    public static func hub(home: String = AntigravitySessionReader.defaultHome) -> (port: Int, token: String)? {
        let folder = AppPaths.join(home, "daemon")
        let newest = AppPaths.children(folder)
            .filter { $0.hasPrefix("hub_") && $0.hasSuffix(".json") }
            .compactMap { name -> (String, Date)? in
                let path = AppPaths.join(folder, name)
                return AppFileStamp.of(path).map { (path, $0.modified) }
            }
            .max { $0.1 < $1.1 }
        guard let path = newest?.0, let data = FileManager.default.contents(atPath: path),
              let root = AppJSON.object(data) as? [String: Any],
              let port = AppJSON.int64(root["httpPort"]), port > 0, port <= Int64(Int32.max),
              let token = root["csrfToken"] as? String, !token.isEmpty else { return nil }
        return (Int(port), token)
    }

    /// The Gemini group's five-hour and weekly windows, or nil when neither the local server nor `agy usage --json`
    /// answered. First tries one POST to the local server with a 5 s timeout; if unavailable and `allowCLI` is true,
    /// falls back to `agy usage --json` off the cooperative thread pool.
    public static func read(home: String = AntigravitySessionReader.defaultHome,
                            cli: String? = nil,
                            allowCLI: Bool = true) async -> Reading? {
        if let reading = await readHub(home: home) { return reading }
        guard allowCLI else { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: readCLI(cli: cli))
            }
        }
    }

    private static func readHub(home: String) async -> Reading? {
        guard let hub = hub(home: home), let url = URL(string: "http://127.0.0.1:\(hub.port)/\(method)") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(hub.token, forHTTPHeaderField: "x-antigravity-csrf-token")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return parse(String(decoding: data, as: UTF8.self))
    }

    public static func parse(_ json: String) -> Reading? {
        guard let root = AppJSON.object(json) as? [String: Any], let response = root["response"] as? [String: Any],
              let groups = response["groups"] as? [Any] else { return nil }
        for case let group as [String: Any] in groups {
            guard let title = group["displayName"] as? String, title.lowercased().hasPrefix("gemini"),
                  let buckets = group["buckets"] as? [Any] else { continue }
            var five: Window?, week: Window?
            for case let bucket as [String: Any] in buckets {
                let window = bucket["window"] as? String
                let left = AppJSON.double(bucket["remainingFraction"]) ?? 0
                let resets = (bucket["resetTime"] as? String).flatMap(date)
                let read = Window(left: min(max(left, 0), 1), resetsAt: resets)
                if window == "5h" { five = read } else if window == "weekly" { week = read }
            }
            return (five == nil && week == nil) ? nil : Reading(fiveHours: five, week: week)
        }
        return nil
    }

    /// Parses `agy usage --json` output into the Gemini group's five-hour and weekly windows.
    public static func parseCLI(_ json: String) -> Reading? {
        guard let root = parseJSONObject(json) else { return nil }
        if let status = root["status"] as? String, status != "SUCCESS" { return nil }
        guard let command = root["command"] as? [String: Any],
              let data = command["data"] as? [String: Any],
              let groups = data["groups"] as? [Any] else { return nil }
        for case let group as [String: Any] in groups {
            let title = (group["name"] as? String) ?? (group["displayName"] as? String)
            guard let title, title.lowercased().hasPrefix("gemini"),
                  let buckets = group["buckets"] as? [Any] else { continue }
            var five: Window?, week: Window?
            for case let bucket as [String: Any] in buckets {
                let window = bucket["window"] as? String
                let left = AppJSON.double(bucket["remaining_fraction"]) ?? AppJSON.double(bucket["remainingFraction"]) ?? 0
                let resets = ((bucket["reset_time"] as? String) ?? (bucket["resetTime"] as? String)).flatMap(date)
                let read = Window(left: min(max(left, 0), 1), resetsAt: resets)
                if window == "5h" { five = read } else if window == "weekly" { week = read }
            }
            return (five == nil && week == nil) ? nil : Reading(fiveHours: five, week: week)
        }
        return nil
    }

    private static func parseJSONObject(_ text: String) -> [String: Any]? {
        if let root = AppJSON.object(text) as? [String: Any] { return root }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return AppJSON.object(String(text[start...end])) as? [String: Any]
    }

    /// Locates the `agy` CLI executable in standard install paths and `PATH`.
    public static func findCLI(fileManager: FileManager = .default,
                               environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let home = fileManager.homeDirectoryForCurrentUser.path
        var candidates = [
            "\(home)/.local/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            "/Applications/Antigravity.app/Contents/Resources/app/bin/agy",
        ]
        if let path = environment["PATH"] {
            for dir in path.split(separator: ":") where !dir.isEmpty {
                candidates.append(AppPaths.join(String(dir), "agy"))
            }
        }
        return candidates.first { candidate in
            var isDirectory: ObjCBool = false
            return fileManager.fileExists(atPath: candidate, isDirectory: &isDirectory)
                && !isDirectory.boolValue
                && fileManager.isExecutableFile(atPath: candidate)
        }
    }

    /// Runs `agy usage --json` and parses its output, returning nil on error or timeout.
    public static func readCLI(cli: String? = nil,
                               timeout: TimeInterval = 15,
                               workDirectory: URL = FileManager.default.temporaryDirectory) -> Reading? {
        guard let executable = cli ?? findCLI(),
              FileManager.default.isExecutableFile(atPath: executable) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["usage", "--json"]
        process.currentDirectoryURL = workDirectory
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let stdout = Pipe()
        process.standardOutput = stdout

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
        let readHandle = stdout.fileHandleForReading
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
        try? stdout.fileHandleForWriting.close()

        if terminated.wait(timeout: .now() + max(timeout, 0)) == .timedOut {
            let pid = process.processIdentifier
            process.terminate()
            if terminated.wait(timeout: .now() + 2) == .timedOut, process.isRunning, pid > 0 {
                kill(pid, SIGKILL)
                _ = terminated.wait(timeout: .now() + 1)
            }
            return nil
        }

        _ = eof.wait(timeout: .now() + 2)
        guard process.terminationStatus == 0 else { return nil }
        return parseCLI(String(decoding: buffer.snapshot(), as: UTF8.self))
    }

    /// True when any of the 6 Antigravity app/CLI summary files changed within `window` seconds.
    /// Excludes `-shm` files since SQLite readers can update them without new agent activity.
    public static func workedRecently(now: Date = Date(),
                                      appHome: String = AntigravitySessionReader.defaultHome,
                                      cliHome: String = PaseoSource.defaultAntigravityHome,
                                      window: TimeInterval = 180) -> Bool {
        let paths = [
            AppPaths.join(cliHome, "conversation_summaries.db"),
            AppPaths.join(cliHome, "conversation_summaries.db-wal"),
            AppPaths.join(cliHome, "jetbox_summaries_proto.pb"),
            AppPaths.join(appHome, "conversation_summaries.db"),
            AppPaths.join(appHome, "conversation_summaries.db-wal"),
            AppPaths.join(appHome, "agyhub_summaries_proto.pb"),
        ]
        return paths.contains { path in
            guard let modified = AppFileStamp.of(path)?.modified else { return false }
            let elapsed = now.timeIntervalSince(modified)
            return elapsed >= -5 && elapsed < window
        }
    }

    /// RFC 3339 with any number of fraction digits (protobuf JSON writes up to nine).
    static func date(_ text: String) -> Date? {
        if let date = DeepSeekRateSource.parseDate(text) { return date }
        guard let dot = text.firstIndex(of: "."),
              let zone = text[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) else { return nil }
        let digits = text[text.index(after: dot)..<zone].prefix(3)
        return DeepSeekRateSource.parseDate(String(text[..<dot]) + "." + digits.padding(toLength: 3, withPad: "0", startingAt: 0) + text[zone...])
    }
}
