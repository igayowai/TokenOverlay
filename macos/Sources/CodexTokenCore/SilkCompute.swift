import Foundation
import Security

/// The latest Silk Compute prepaid credit balance reading (GET https://api.silkcompute.com/v1/balance).
/// A transient failure keeps the last balance and adds a problem line; an auth failure (401/403) clears it.
public struct SilkComputeReading: Equatable, Sendable {
    public var balance: Double?
    public var currency: String?
    public var planRemaining: Double?
    public var planResetsAt: Date?
    public var problem: String?
    public var readAt: Date?
    public var retryAfter: TimeInterval?

    public init(
        balance: Double? = nil,
        currency: String? = nil,
        planRemaining: Double? = nil,
        planResetsAt: Date? = nil,
        problem: String? = nil,
        readAt: Date? = nil,
        retryAfter: TimeInterval? = nil
    ) {
        self.balance = balance
        self.currency = currency
        self.planRemaining = planRemaining
        self.planResetsAt = planResetsAt
        self.problem = problem
        self.readAt = readAt
        self.retryAfter = retryAfter
    }

    public var isAuthFailure: Bool { problem == "키가 맞지 않음" }

    /// A new balance replaces the old one; a failure without a balance keeps the last balance and readAt.
    public func merged(with next: SilkComputeReading) -> SilkComputeReading {
        guard next.balance == nil else { return next }
        return SilkComputeReading(
            balance: balance,
            currency: currency,
            planRemaining: planRemaining,
            planResetsAt: planResetsAt,
            problem: next.problem,
            readAt: readAt,
            retryAfter: next.retryAfter
        )
    }
}

/// Where a Silk Compute API key was discovered from.
public enum SilkComputeKeySource: Equatable, Sendable {
    case keychain
    case openCodeConfig
    case openCodeAuth

    public var label: String {
        switch self {
        case .keychain: return "직접 저장"
        case .openCodeConfig, .openCodeAuth: return "OpenCode 설정"
        }
    }
}

/// Silk Compute balance API client and formatter:
/// GET https://api.silkcompute.com/v1/balance →
/// {"object":"balance","currency":"usd","balance":9.99109,"plan":{"remaining":7.933496,"resets_at":"2027-01-14T14:57:13.000Z"}}
public enum SilkCompute {
    public static let url = URL(string: "https://api.silkcompute.com/v1/balance")!
    public static let apiHost = "api.silkcompute.com"

    private static let posix = Locale(identifier: "en_US_POSIX")

    /// Formats a USD balance for the menu-bar pill and menu rows (identical half-away-from-zero rounding on macOS & Windows):
    /// nil / non-finite → "—"; rounded value >= $1000 → whole dollars ("$1000", "$1235", "-$1235");
    /// otherwise 2 decimals ("$9.99", "$1.13", "$0.00", "-$0.12").
    public static func formatBalance(_ amount: Double?) -> String {
        guard let amount, amount.isFinite else { return "—" }
        let negative = amount < 0
        let magnitude = abs(amount)
        if magnitude < 1000 {
            let cents = Int64((magnitude * 100).rounded(.toNearestOrAwayFromZero))
            if cents == 0 { return "$0.00" }
            if cents < 100_000 {
                let dollars = cents / 100
                let rem = cents % 100
                return "\(negative ? "-" : "")$\(dollars).\(rem < 10 ? "0" : "")\(rem)"
            }
        }
        let whole = magnitude.rounded(.toNearestOrAwayFromZero)
        let formatted = String(format: "%.0f", locale: posix, whole)
        return "\(negative ? "-" : "")$\(formatted)"
    }

    /// Formats a plan reset date as "MM/dd" in Korea time for menu detail lines.
    public static func formatResetDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = posix
        formatter.timeZone = UsageFormat.korea
        formatter.dateFormat = "MM/dd"
        return formatter.string(from: date)
    }

    /// Parses the JSON payload of /v1/balance. Rejects missing/non-numeric/non-finite balance.
    public static func parse(_ json: String, readAt: Date? = nil) -> SilkComputeReading? {
        guard let root = JSONValue.object(json),
              let balance = JSONValue.double(root["balance"]),
              balance.isFinite else {
            return nil
        }
        let rawCurrency = (root["currency"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let currency = (rawCurrency?.isEmpty == false ? rawCurrency : nil) ?? "usd"
        let plan = root["plan"] as? [String: Any]
        let planRemaining = plan.flatMap { JSONValue.double($0["remaining"]) }.flatMap { $0.isFinite ? $0 : nil }
        let planResetsAt = plan.flatMap { JSONValue.isoDate($0["resets_at"]) }
        return SilkComputeReading(
            balance: balance,
            currency: currency,
            planRemaining: planRemaining,
            planResetsAt: planResetsAt,
            readAt: readAt
        )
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

    /// One balance reading for one key. Call off the main thread.
    public static func fetch(key: String, now: Date = Date()) -> SilkComputeReading {
        fetch(key: key, now: now, session: session)
    }

    static func fetch(key: String, now: Date = Date(), session: URLSession) -> SilkComputeReading {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("TokenOverlay", forHTTPHeaderField: "User-Agent")
        let response = send(request, session: session)
        return interpretResponse(
            data: response.data,
            status: response.status,
            retryAfterHeader: response.retryAfter,
            failed: response.failed,
            now: now
        )
    }

    static func interpretResponse(
        data: Data,
        status: Int,
        retryAfterHeader: String?,
        failed: Bool,
        now: Date
    ) -> SilkComputeReading {
        if failed { return SilkComputeReading(problem: "조회 실패 \(UsageFormat.clock(now))") }
        if status == 401 || status == 403 { return SilkComputeReading(problem: "키가 맞지 않음") }
        if status == 429 {
            return SilkComputeReading(
                problem: "요청 제한 (HTTP 429)",
                retryAfter: OpenCodeGo.rateLimitBackoff(retryAfterHeader: retryAfterHeader, now: now)
            )
        }
        guard (200..<300).contains(status) else {
            return SilkComputeReading(problem: "조회 실패 (HTTP \(status))")
        }
        guard let text = String(data: data, encoding: .utf8), let parsed = parse(text, readAt: now) else {
            return SilkComputeReading(problem: "응답 형식이 달라짐")
        }
        return parsed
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

/// Silk Compute API key management and discovery:
/// 1. Manual key in login Keychain (service "TokenOverlay.SilkCompute", account "Silk Compute") via `security -i`.
/// 2. Auto-read from OpenCode global config (`opencode.json`, else `opencode.jsonc`, JSON5-tolerant).
/// 3. Fallback OpenCode auth file (`~/.local/share/opencode/auth.json`).
/// Never logs or prints the raw API key.
public enum SilkComputeKeys {
    public static let service = "TokenOverlay.SilkCompute"
    public static let account = "Silk Compute"
    public static let label = "TokenOverlay · Silk Compute"

    public static var defaultOpenCodeAuthPath: String {
        AppPaths.join(AppPaths.home, ".local", "share", "opencode", "auth.json")
    }

    public struct ResolvedKey: Equatable, Sendable {
        public let key: String
        public let source: SilkComputeKeySource

        public init(key: String, source: SilkComputeKeySource) {
            self.key = key
            self.source = source
        }
    }

    /// Checks whether a manual Silk Compute key exists in the login keychain without reading its secret payload.
    public static func hasKeychainKey() -> Bool {
        hasKeychainKey { query in
            var result: CFTypeRef?
            return SecItemCopyMatching(query as CFDictionary, &result)
        }
    }

    static func hasKeychainKey(copyMatching: ([String: Any]) -> OSStatus) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnAttributes as String: true,
        ]
        return copyMatching(query) == errSecSuccess
    }

    /// Reads the manual key from the login keychain via `security -i` (never on CLI arguments).
    public static func readKeychain() -> String? {
        readKeychain { args, input in SecurityTool.run(args, input: input) }
    }

    static func readKeychain(
        runSecurity: ([String], String?) -> (code: Int32, out: String, err: String)
    ) -> String? {
        let result = runSecurity(["-i"], "find-generic-password -s \"\(service)\" -a \"\(account)\" -w\n")
        guard result.code == 0 else { return nil }
        let key = result.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return GoKeys.looksLikeKey(key) ? key : nil
    }

    static func saveCommand(key: String) -> String {
        "add-generic-password -U -s \"\(service)\" -a \"\(account)\" -l \"\(label)\" -w \"\(key)\"\n"
    }

    static func deleteCommand() -> String {
        "delete-generic-password -s \"\(service)\" -a \"\(account)\"\n"
    }

    @discardableResult
    public static func save(_ key: String) -> Bool {
        saveStatus(key) == errSecSuccess
    }

    /// Saves or updates the manual key in place (`-U`) via `security -i` stdin and verifies it reads back.
    public static func saveStatus(_ key: String) -> OSStatus {
        saveStatus(key, runSecurity: { args, input in SecurityTool.run(args, input: input) }, readBack: { readKeychain() })
    }

    static func saveStatus(
        _ key: String,
        runSecurity: ([String], String?) -> (code: Int32, out: String, err: String),
        readBack: () -> String?
    ) -> OSStatus {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GoKeys.looksLikeKey(trimmed) else { return errSecParam }
        let result = runSecurity(["-i"], saveCommand(key: trimmed))
        if result.code == 0, readBack() == trimmed { return errSecSuccess }
        let said = (result.out + result.err).lowercased()
        return said.contains("interaction") ? errSecInteractionNotAllowed : errSecIO
    }

    @discardableResult
    public static func delete() -> Bool {
        delete { args, input in SecurityTool.run(args, input: input) }
    }

    static func delete(
        runSecurity: ([String], String?) -> (code: Int32, out: String, err: String)
    ) -> Bool {
        runSecurity(["-i"], deleteCommand()).code == 0
    }

    /// Resolves `{env:VAR_NAME}` placeholders against `environment`; returns nil if the env var is missing or empty.
    static func resolveEnvPlaceholder(_ raw: String, environment: [String: String]) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("{env:") && trimmed.hasSuffix("}") {
            let start = trimmed.index(trimmed.startIndex, offsetBy: 5)
            let end = trimmed.index(before: trimmed.endIndex)
            let varName = String(trimmed[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !varName.isEmpty, let value = environment[varName] else { return nil }
            let resolved = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return resolved.isEmpty ? nil : resolved
        }
        return trimmed
    }

    /// Extracts Silk Compute's API key from parsed OpenCode config JSON data (JSON5-tolerant).
    public static func parseOpenCodeConfig(_ data: Data, environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        guard let root = AppJSON.object(data, json5: true) as? [String: Any],
              let providers = root["provider"] as? [String: Any] else {
            return nil
        }

        func extractKey(from providerObj: [String: Any]) -> String? {
            guard let options = providerObj["options"] as? [String: Any] else { return nil }
            let raw = (options["apiKey"] as? String)
                ?? options.first(where: { $0.key.lowercased() == "apikey" }).flatMap { $0.value as? String }
            guard let raw, let resolved = resolveEnvPlaceholder(raw, environment: environment),
                  GoKeys.looksLikeKey(resolved) else {
                return nil
            }
            return resolved
        }

        func matchesSilkHost(_ providerObj: [String: Any]) -> Bool {
            guard let options = providerObj["options"] as? [String: Any] else { return false }
            let baseURL = (options["baseURL"] as? String)
                ?? (options["baseUrl"] as? String)
                ?? options.first(where: { $0.key.lowercased() == "baseurl" }).flatMap { $0.value as? String }
            guard let baseURL,
                  let host = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased() else {
                return false
            }
            return host == SilkCompute.apiHost
        }

        // First prefer an explicit "silkcompute" provider entry (case-insensitive).
        for (providerID, rawProvider) in providers.sorted(by: { $0.key < $1.key }) {
            if providerID.lowercased() == "silkcompute",
               let providerObj = rawProvider as? [String: Any],
               let key = extractKey(from: providerObj) {
                return key
            }
        }

        // Otherwise accept any provider whose options.baseURL/baseUrl targets api.silkcompute.com.
        for (_, rawProvider) in providers.sorted(by: { $0.key < $1.key }) {
            if let providerObj = rawProvider as? [String: Any],
               matchesSilkHost(providerObj),
               let key = extractKey(from: providerObj) {
                return key
            }
        }

        return nil
    }

    /// Reads Silk Compute's API key from OpenCode global config (`opencode.json`, else `opencode.jsonc`).
    /// Continues to `opencode.jsonc` when `opencode.json` exists without a Silk Compute key.
    public static func readOpenCodeConfig(
        directory: String = OpenCodeCompaction.defaultDirectory,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        for name in ["opencode.json", "opencode.jsonc"] {
            let path = AppPaths.join(directory, name)
            guard AppPaths.isFile(path), let data = FileManager.default.contents(atPath: path) else { continue }
            if let key = parseOpenCodeConfig(data, environment: environment) {
                return key
            }
        }
        return nil
    }

    /// Extracts Silk Compute's API key from OpenCode's auth.json data.
    public static func parseOpenCodeAuth(_ data: Data, environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        guard let root = AppJSON.object(data, json5: true) as? [String: Any] else { return nil }
        for (providerID, rawEntry) in root.sorted(by: { $0.key < $1.key }) {
            guard providerID.lowercased() == "silkcompute",
                  let entry = rawEntry as? [String: Any] else { continue }
            for field in ["key", "apiKey", "token"] {
                if let raw = entry[field] as? String,
                   let resolved = resolveEnvPlaceholder(raw, environment: environment),
                   GoKeys.looksLikeKey(resolved) {
                    return resolved
                }
            }
        }
        return nil
    }

    /// Reads Silk Compute's API key from `~/.local/share/opencode/auth.json`.
    public static func readOpenCodeAuth(
        path: String = defaultOpenCodeAuthPath,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        guard AppPaths.isFile(path), let data = FileManager.default.contents(atPath: path) else { return nil }
        return parseOpenCodeAuth(data, environment: environment)
    }

    /// Resolves the active Silk Compute API key in priority order:
    /// 1. Manual login Keychain item
    /// 2. OpenCode global config (`opencode.json` / `opencode.jsonc`)
    /// 3. OpenCode auth file (`auth.json`)
    public static func resolveKey(
        keychainRead: () -> String? = { hasKeychainKey() ? readKeychain() : nil },
        openCodeConfigDirectory: String = OpenCodeCompaction.defaultDirectory,
        openCodeAuthPath: String = defaultOpenCodeAuthPath,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ResolvedKey? {
        if let manual = keychainRead()?.trimmingCharacters(in: .whitespacesAndNewlines),
           GoKeys.looksLikeKey(manual) {
            return ResolvedKey(key: manual, source: .keychain)
        }
        if let fromConfig = readOpenCodeConfig(directory: openCodeConfigDirectory, environment: environment) {
            return ResolvedKey(key: fromConfig, source: .openCodeConfig)
        }
        if let fromAuth = readOpenCodeAuth(path: openCodeAuthPath, environment: environment) {
            return ResolvedKey(key: fromAuth, source: .openCodeAuth)
        }
        return nil
    }
}
