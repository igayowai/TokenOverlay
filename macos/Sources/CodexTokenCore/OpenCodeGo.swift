import Darwin
import Foundation
import Security

extension OSStatus: @retroactive Error {}

/// OpenCode Go's subscription windows for each saved Go API key: GET opencode.ai/zen/go/v1/usage →
/// {"usage":{"rolling"|"weekly"|"monthly":{"status","percent","resetsAt"}}}. Not in OpenCode's docs; OpenCode's own
/// console and tools use it. A shape it does not know reads as a failed read, never as wrong numbers.
/// Port of OpenCodeGoMonitor (OpenCodeGo.cs). Keys live in the macOS keychain (GoKeys), never in files.
public enum OpenCodeGo {
    public static let url = URL(string: "https://opencode.ai/zen/go/v1/usage")!
    static let windows = [("rolling", "5시간"), ("weekly", "주간"), ("monthly", "월간")]

    public static func parse(_ json: String) -> [LimitWindow]? {
        guard let root = JSONValue.object(json), let usage = root["usage"] as? [String: Any] else { return nil }
        let found = windows.compactMap { field, name -> LimitWindow? in
            guard let window = usage[field] as? [String: Any], let percent = JSONValue.double(window["percent"]) else { return nil }
            let reached = (window["status"] as? String).map { $0 != "ok" } ?? false
            return LimitWindow(name: name, percent: JSONValue.percent(percent), resetsAt: JSONValue.isoDate(window["resetsAt"]),
                               reached: reached)
        }
        return found.isEmpty ? nil : found
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }()

    public static let defaultRateLimitBackoff: TimeInterval = 300
    public static let minRateLimitBackoff: TimeInterval = 60
    public static let maxRateLimitBackoff: TimeInterval = 900

    /// Parses an HTTP `Retry-After` header (non-negative integer seconds or RFC 7231 / IMF-fixdate / RFC 850 / asctime
    /// HTTP-date) and clamps it to 60...900 seconds, defaulting to 300 seconds when missing or unparseable.
    public static func rateLimitBackoff(retryAfterHeader: String?, now: Date = Date()) -> TimeInterval {
        guard let raw = retryAfterHeader?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return defaultRateLimitBackoff
        }
        if raw.allSatisfy({ $0.isASCII && $0.isNumber }), let seconds = Double(raw) {
            return min(max(seconds, minRateLimitBackoff), maxRateLimitBackoff)
        }
        let normalized = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy",
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: normalized) {
                return min(max(date.timeIntervalSince(now), minRateLimitBackoff), maxRateLimitBackoff)
            }
        }
        return defaultRateLimitBackoff
    }

    /// One reading for one key. Call off the main thread.
    public static func fetch(key: String, now: Date = Date()) -> UsageReading {
        fetch(key: key, now: now, session: session)
    }

    static func fetch(key: String, now: Date = Date(), session: URLSession) -> UsageReading {
        var request = URLRequest(url: url)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("TokenOverlay", forHTTPHeaderField: "User-Agent")
        let response = send(request, session: session)
        return interpretResponse(data: response.data, status: response.status, retryAfterHeader: response.retryAfter,
                                 failed: response.failed, now: now)
    }

    static func interpretResponse(data: Data, status: Int, retryAfterHeader: String?, failed: Bool, now: Date) -> UsageReading {
        if failed { return UsageReading(problem: "조회 실패 \(UsageFormat.clock(now))") }
        if status == 401 { return UsageReading(problem: "키가 맞지 않음") }
        if status == 403 { return UsageReading(problem: "구독 확인 안 됨") }
        if status == 429 {
            return UsageReading(problem: "요청 제한 (HTTP 429)",
                                retryAfter: rateLimitBackoff(retryAfterHeader: retryAfterHeader, now: now))
        }
        guard (200..<300).contains(status) else { return UsageReading(problem: "조회 실패 (HTTP \(status))") }
        guard let text = String(data: data, encoding: .utf8), let windows = parse(text) else {
            return UsageReading(problem: "응답 형식이 달라짐")
        }
        return UsageReading(windows: windows, readAt: now)
    }

    private static func send(_ request: URLRequest, session: URLSession) -> (data: Data, status: Int, retryAfter: String?, failed: Bool) {
        let done = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var body = Data(), status = 0, retryAfter: String? = nil, failed = false
        let task = session.dataTask(with: request) { data, response, error in
            lock.lock()
            if error != nil { failed = true }
            body = data ?? Data()
            if let http = response as? HTTPURLResponse {
                status = http.statusCode
                retryAfter = http.value(forHTTPHeaderField: "Retry-After")
            }
            lock.unlock()
            done.signal()
        }
        task.resume()
        if done.wait(timeout: .now() + 20) == .timedOut {
            task.cancel()
            return (Data(), 0, nil, true)
        }
        return lock.withLock { (body, status, retryAfter, failed && status == 0) }
    }
}

/// OpenCode Go keys in the login keychain: one generic-password item per key, service "TokenOverlay.OpenCodeGo",
/// account = the name shown in the menu ("OpenCode Go", "OpenCode Go 2", …).
public enum GoKeys {
    public static let service = "TokenOverlay.OpenCodeGo"

    /// Distinguishes an empty keychain (`errSecItemNotFound` → `.success([])`) from keychain read failures
    /// (locked keychain, denied interaction, etc. → `.failure(status)`).
    public static func namesResult() -> Result<[String], OSStatus> {
        namesResult { query in
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            return (status, result)
        }
    }

    static func namesResult(copyMatching: ([String: Any]) -> (OSStatus, CFTypeRef?)) -> Result<[String], OSStatus> {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
        ]
        let (status, result) = copyMatching(query)
        if status == errSecItemNotFound { return .success([]) }
        guard status == errSecSuccess else { return .failure(status) }
        guard let items = result as? [[String: Any]] else { return .success([]) }
        return .success(deduplicatedNames(items.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()))
    }

    public static func names() -> [String] {
        (try? namesResult().get()) ?? []
    }

    /// Removes duplicate account names while preserving first-seen order (guards against the same name across keychains).
    static func deduplicatedNames(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var unique: [String] = []
        for name in raw where seen.insert(name).inserted {
            unique.append(name)
        }
        return unique
    }

    /// Reads, writes and deletes go through Apple's `security` tool, as Claude Code does for its own login: the items
    /// then trust that tool, which keeps its signature, so rebuilding this ad-hoc signed app never brings up a
    /// keychain prompt. The key reaches the tool on standard input (`security -i`), never on a command line.
    public static func read(_ name: String) -> String? {
        guard safeName(name) else { return nil }
        let result = SecurityTool.run(["-i"], input: "find-generic-password -s \"\(service)\" -a \"\(name)\" -w\n")
        guard result.code == 0 else { return nil }
        let key = result.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    @discardableResult
    public static func save(_ name: String, key: String) -> Bool { saveStatus(name, key: key) == errSecSuccess }

    static func addCommand(_ name: String, key: String) -> String {
        "add-generic-password -s \"\(service)\" -a \"\(name)\" -l \"TokenOverlay · \(name)\" -w \"\(key)\"\n"
    }

    static func saveCommand(_ name: String, key: String) -> String {
        "add-generic-password -U -s \"\(service)\" -a \"\(name)\" -l \"TokenOverlay · \(name)\" -w \"\(key)\"\n"
    }

    /// Adds a brand-new item without `-U` so an existing item with the same name is never overwritten.
    public static func addStatus(_ name: String, key: String) -> OSStatus {
        addStatus(name, key: key, runSecurity: { args, input in SecurityTool.run(args, input: input) }, readBack: { read($0) })
    }

    static func addStatus(
        _ name: String,
        key: String,
        runSecurity: ([String], String?) -> (code: Int32, out: String, err: String),
        readBack: (String) -> String?
    ) -> OSStatus {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard looksLikeKey(key), safeName(name) else { return errSecParam }
        let command = addCommand(name, key: key)
        let result = runSecurity(["-i"], command)
        if result.code == 0, readBack(name) == key { return errSecSuccess }
        let said = (result.out + result.err).lowercased()
        if said.contains("already exists") || said.contains("duplicate") || result.code == 45 {
            return errSecDuplicateItem
        }
        return said.contains("interaction") ? errSecInteractionNotAllowed : errSecIO
    }

    /// Updates the item in place (`-U`, never deleting first so a failed write keeps the previous key) and checks it
    /// reads back; returns errSecSuccess, errSecInteractionNotAllowed when this session may not use the keychain (ssh),
    /// or another status.
    public static func saveStatus(_ name: String, key: String) -> OSStatus {
        saveStatus(name, key: key, runSecurity: { args, input in SecurityTool.run(args, input: input) }, readBack: { read($0) })
    }

    static func saveStatus(
        _ name: String,
        key: String,
        runSecurity: ([String], String?) -> (code: Int32, out: String, err: String),
        readBack: (String) -> String?
    ) -> OSStatus {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard looksLikeKey(key), safeName(name) else { return errSecParam }
        let command = saveCommand(name, key: key)
        let result = runSecurity(["-i"], command)
        if result.code == 0, readBack(name) == key { return errSecSuccess }
        let said = (result.out + result.err).lowercased()
        return said.contains("interaction") ? errSecInteractionNotAllowed : errSecIO
    }

    @discardableResult
    public static func delete(_ name: String) -> Bool {
        guard safeName(name) else { return false }
        return SecurityTool.run(["-i"], input: "delete-generic-password -s \"\(service)\" -a \"\(name)\"\n").code == 0
    }

    /// A plausible API key: 10–500 characters, no spaces or line breaks.
    public static func looksLikeKey(_ key: String) -> Bool {
        key.count >= 10 && key.count <= 500 && !key.contains(where: { $0.isWhitespace || $0.isNewline || $0 == "\"" || $0 == "\\" })
    }

    /// Names go inside quotes for `security -i`: no quotes, backslashes or line breaks.
    static func safeName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains(where: { $0 == "\"" || $0 == "\\" || $0.isNewline })
    }

    /// The account number in a key's name: "OpenCode Go" 1, "OpenCode Go 2" 2 (the Ctrl list puts the highest on top).
    public static func number(_ name: String) -> Int {
        Int(name.split(separator: " ").last.map(String.init) ?? "") ?? 1
    }

    /// The next free name: "OpenCode Go", then "OpenCode Go 2", "OpenCode Go 3", …
    public static func nextName(existing: [String]) -> String {
        if !existing.contains("OpenCode Go") { return "OpenCode Go" }
        var number = 2
        while existing.contains("OpenCode Go \(number)") { number += 1 }
        return "OpenCode Go \(number)"
    }
}

/// Runs /usr/bin/security and collects its output with a timeout and SIGKILL fallback.
enum SecurityTool {
    static func run(_ arguments: [String], input: String? = nil, timeout: TimeInterval = 10) -> (code: Int32, out: String, err: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        let output = Pipe(), errors = Pipe(), feed = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = input == nil ? FileHandle.nullDevice : feed

        let terminated = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in terminated.signal() }

        final class Buffer: @unchecked Sendable {
            private let lock = NSLock()
            private var data = Data()
            func append(_ chunk: Data) { lock.withLock { data.append(chunk) } }
            func snapshot() -> Data { lock.withLock { data } }
        }
        let outBuffer = Buffer(), errBuffer = Buffer()
        let outEOF = DispatchSemaphore(value: 0), errEOF = DispatchSemaphore(value: 0)
        let outRead = output.fileHandleForReading, errRead = errors.fileHandleForReading
        outRead.readabilityHandler = { handle in
            guard let chunk = try? handle.read(upToCount: 65536), !chunk.isEmpty else {
                handle.readabilityHandler = nil
                outEOF.signal()
                return
            }
            outBuffer.append(chunk)
        }
        errRead.readabilityHandler = { handle in
            guard let chunk = try? handle.read(upToCount: 65536), !chunk.isEmpty else {
                handle.readabilityHandler = nil
                errEOF.signal()
                return
            }
            errBuffer.append(chunk)
        }
        defer {
            outRead.readabilityHandler = nil
            errRead.readabilityHandler = nil
            try? outRead.close()
            try? errRead.close()
            if input != nil { try? feed.fileHandleForWriting.close() }
        }

        do { try process.run() } catch { return (-1, "", "") }
        try? output.fileHandleForWriting.close()
        try? errors.fileHandleForWriting.close()
        if let input {
            try? feed.fileHandleForReading.close()
            try? feed.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try? feed.fileHandleForWriting.close()
        }

        if terminated.wait(timeout: .now() + max(timeout, 0)) == .timedOut {
            let pid = process.processIdentifier
            process.terminate()
            if terminated.wait(timeout: .now() + 1) == .timedOut, process.isRunning, pid > 0 {
                kill(pid, SIGKILL)
                _ = terminated.wait(timeout: .now() + 1)
            }
            return (-1, "", "timed out")
        }
        _ = outEOF.wait(timeout: .now() + 1)
        _ = errEOF.wait(timeout: .now() + 1)
        return (process.terminationStatus,
                String(decoding: outBuffer.snapshot(), as: UTF8.self),
                String(decoding: errBuffer.snapshot(), as: UTF8.self))
    }
}
