import Foundation

// Port of TelemetrySetup (ModelRateTelemetry.cs): how Claude Code and Codex are pointed at the local receiver.
// Windows reads and writes the files itself; here every change is a pure function from the old text to the new text,
// so the caller decides when (and whether) to write. Only the keys added here are ever written or removed, and an
// existing exporter is never replaced.

public enum TelemetryLinkState: String, Sendable, CaseIterable {
    case off = "Off", on = "On", conflict = "Conflict", appMissing = "AppMissing"

    /// The word the tray menu uses (OverlayContext.TelemetryMenuText); nil state = "확인 못 함".
    public static func menuWord(_ state: TelemetryLinkState?) -> String {
        switch state {
        case .on?: return "켜짐"
        case .off?: return "꺼짐"
        case .conflict?: return "다른 설정 있음"
        case .appMissing?: return "앱 없음"
        case nil: return "확인 못 함"
        }
    }
}

public enum TelemetrySetup {
    static let tomlBegin = "# >>> TokenOverlay telemetry (managed block; turn off from the overlay tray menu)"
    static let tomlEnd = "# <<< TokenOverlay telemetry"
    static let endpointKey = "OTEL_EXPORTER_OTLP_ENDPOINT"

    /// "모델 요청 속도 계측 · Claude 켜짐 · Codex 앱 없음"
    public static func menuText(claude: TelemetryLinkState?, codex: TelemetryLinkState?) -> String {
        "모델 요청 속도 계측 · Claude \(TelemetryLinkState.menuWord(claude)) · Codex \(TelemetryLinkState.menuWord(codex))"
    }

    // MARK: paths (read only)

    /// $CLAUDE_CONFIG_DIR/settings.json or ~/.claude/settings.json.
    public static func claudeSettingsURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        home(environment["CLAUDE_CONFIG_DIR"], fallback: ".claude").appendingPathComponent("settings.json")
    }

    /// $CODEX_HOME/config.toml or ~/.codex/config.toml.
    public static func codexConfigURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        home(environment["CODEX_HOME"], fallback: ".codex").appendingPathComponent("config.toml")
    }

    private static func home(_ value: String?, fallback: String) -> URL {
        if let value, !value.trimmingCharacters(in: .whitespaces).isEmpty { return URL(fileURLWithPath: value, isDirectory: true) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(fallback, isDirectory: true)
    }

    /// Which keys this program added to the Claude settings, kept beside them: token-overlay.telemetry.json.
    public static func claudeOwnershipURL(settings: URL) -> URL {
        settings.deletingLastPathComponent().appendingPathComponent("token-overlay.telemetry.json")
    }

    /// Reads both files (never writes) and says how each app is connected. nil = the file could not be read.
    public static func status(endpoint: String = TelemetryReceiver.defaultEndpoint,
                              environment: [String: String] = ProcessInfo.processInfo.environment)
        -> (claude: TelemetryLinkState?, codex: TelemetryLinkState?) {
        let claudeURL = claudeSettingsURL(environment: environment)
        let codexURL = codexConfigURL(environment: environment)
        let claude: TelemetryLinkState? = try? claudeState(settings: try readIfPresent(claudeURL), endpoint: endpoint,
                                                           appInstalled: directoryExists(claudeURL))
        let codex: TelemetryLinkState? = (try? readIfPresent(codexURL)).map {
            codexState(config: $0, endpoint: endpoint, appInstalled: directoryExists(codexURL))
        }
        return (claude, codex)
    }

    private static func readIfPresent(_ url: URL) throws -> String? {
        switch TelemetryUnlink.readOptionalUTF8(url) {
        case .missing: return nil
        case .text(let text): return text
        case .unreadable: throw SettingsError(description: "unreadable file")
        }
    }

    private static func directoryExists(_ file: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    // MARK: Claude (~/.claude/settings.json, object "env")

    /// The twelve keys the Windows overlay puts in Claude's `env`.
    public static func claudeEnvironment(endpoint: String = TelemetryReceiver.defaultEndpoint) -> [(key: String, value: String)] {
        [
            ("CLAUDE_CODE_ENABLE_TELEMETRY", "1"),
            ("CLAUDE_CODE_ENHANCED_TELEMETRY_BETA", "1"),
            ("OTEL_TRACES_EXPORTER", "otlp"),
            ("OTEL_LOGS_EXPORTER", "otlp"),
            ("OTEL_METRICS_EXPORTER", "none"),
            ("OTEL_EXPORTER_OTLP_PROTOCOL", "http/json"),
            (endpointKey, endpoint),
            ("OTEL_TRACES_EXPORT_INTERVAL", "1000"),
            ("OTEL_LOGS_EXPORT_INTERVAL", "1000"),
            ("OTEL_LOG_USER_PROMPTS", "0"),
            ("OTEL_LOG_TOOL_DETAILS", "0"),
            ("OTEL_LOG_TOOL_CONTENT", "0"),
        ]
    }

    public struct SettingsError: Error, CustomStringConvertible {
        public var description: String
    }

    /// What to do with the ownership record beside settings.json.
    public enum OwnershipChange: Equatable, Sendable {
        case keep
        case write(String)
        case delete
    }

    /// Result of connecting or disconnecting Claude. Write `ownership` first, then `settings`: a settings file changed
    /// without a record could not be undone precisely. `settings == nil` means leave the file as it is.
    public struct ClaudeChange: Equatable, Sendable {
        public var settings: String?
        public var ownership: OwnershipChange
        public var state: TelemetryLinkState
    }

    /// State from the settings text. `settings` nil or blank = no file yet; `appInstalled` false = no ~/.claude folder.
    /// Throws when the text is not a JSON object (as Windows does; the menu then says "확인 못 함").
    public static func claudeState(settings: String?, endpoint: String = TelemetryReceiver.defaultEndpoint,
                                   appInstalled: Bool = true) throws -> TelemetryLinkState {
        if !appInstalled { return .appMissing }
        guard let root = try readObject(settings), let env = root["env"]?.objectMembers else { return .off }
        let ours = claudeEnvironment(endpoint: endpoint)
        if ours.allSatisfy({ pair in valueText(env.last(where: { $0.key == pair.key })?.value) == pair.value }) { return .on }
        let foreign = env.contains { member in
            let mine = ours.first(where: { $0.key == member.key })?.value
            guard member.key.hasPrefix("OTEL_") || mine != nil else { return false }
            return mine != nodeText(member.value)
        }
        return foreign ? .conflict : .off
    }

    /// True when all twelve keys are in place with this receiver's endpoint.
    public static func isClaudeTelemetrySet(settings: String?, endpoint: String = TelemetryReceiver.defaultEndpoint) -> Bool {
        (try? claudeState(settings: settings, endpoint: endpoint)) == .on
    }

    /// Settings text with the telemetry keys added (unchanged when already on, or when another exporter is set).
    public static func claudeSettingsWithTelemetry(_ settings: String?, endpoint: String = TelemetryReceiver.defaultEndpoint) throws -> String? {
        try connectClaude(settings: settings, ownership: nil, endpoint: endpoint).settings ?? settings
    }

    /// SetClaude(enabled: true): adds only the keys that are absent and records them in the ownership record.
    public static func connectClaude(settings: String?, ownership: String?, endpoint: String = TelemetryReceiver.defaultEndpoint,
                                     appInstalled: Bool = true) throws -> ClaudeChange {
        let state = try claudeState(settings: settings, endpoint: endpoint, appInstalled: appInstalled)
        if state == .appMissing || state == .conflict || state == .on {
            return ClaudeChange(settings: nil, ownership: .keep, state: state)
        }
        let owned = try readObject(ownership)
        var root = try readObject(settings) ?? .object([])
        var env = root["env"]?.objectMembers
        var added = owned?["added"]?.objectMembers ?? []
        let createdEnv = try owned?["createdEnv"].map(boolValue) ?? (env == nil)
        if env == nil { env = [] }
        for pair in claudeEnvironment(endpoint: endpoint) {
            // A key that was already there (same value, or it would be a conflict) stays the user's.
            if let present = env!.last(where: { $0.key == pair.key }), !present.value.isNull { continue }
            set(&env!, pair.key, .string(pair.value))
            set(&added, pair.key, .string(pair.value))
        }
        root = setting(root, "env", .object(env!))
        let record: TelemetryJSON = .object([
            .init(key: "endpoint", value: .string(endpoint)),
            .init(key: "createdEnv", value: .bool(createdEnv)),
            .init(key: "added", value: .object(added)),
        ])
        let text = root.indentedText() + "\n"
        return ClaudeChange(settings: text, ownership: .write(record.indentedText() + "\n"),
                            state: try claudeState(settings: text, endpoint: endpoint))
    }

    /// SetClaude(enabled: false): removes the recorded keys that still hold the value written here, and `env` if it
    /// was created here and is empty. Without a record only this receiver's endpoint key is removed.
    public static func disconnectClaude(settings: String?, ownership: String?, endpoint: String = TelemetryReceiver.defaultEndpoint,
                                        appInstalled: Bool = true) throws -> ClaudeChange {
        let state = try claudeState(settings: settings, endpoint: endpoint, appInstalled: appInstalled)
        if state == .appMissing { return ClaudeChange(settings: nil, ownership: .keep, state: state) }
        let owned = try readObject(ownership)
        var root = try readObject(settings) ?? .object([])
        guard var env = root["env"]?.objectMembers else {
            return ClaudeChange(settings: nil, ownership: .delete, state: state)
        }
        if let owned, let added = owned["added"]?.objectMembers {
            for pair in added {
                if let current = env.last(where: { $0.key == pair.key })?.value, let text = valueText(current),
                   text == nodeText(pair.value) {
                    env.removeAll { $0.key == pair.key }
                }
            }
            if env.isEmpty, try owned["createdEnv"].map(boolValue) == true {
                root = removing(root, "env")
            } else {
                root = setting(root, "env", .object(env))
            }
        } else {
            // Connected by a build that kept no record: which keys were the user's is unknown, so only the one that
            // can be nobody else's — this receiver's endpoint — is removed.
            guard let current = env.last(where: { $0.key == endpointKey })?.value, valueText(current) == endpoint else {
                return ClaudeChange(settings: nil, ownership: .keep, state: state)
            }
            env.removeAll { $0.key == endpointKey }
            root = setting(root, "env", .object(env))
        }
        let text = root.indentedText() + "\n"
        return ClaudeChange(settings: text, ownership: .delete, state: try claudeState(settings: text, endpoint: endpoint))
    }

    private static func readObject(_ text: String?) throws -> TelemetryJSON? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let node: TelemetryJSON
        do {
            node = try TelemetryJSON.parseLenient(text)
        } catch {
            throw SettingsError(description: String(describing: error))
        }
        guard node.isObject else { throw SettingsError(description: "settings.json 최상위가 객체가 아님") }
        return node
    }

    private static func boolValue(_ node: TelemetryJSON) throws -> Bool {
        guard case .bool(let value) = node else { throw SettingsError(description: "createdEnv is not a boolean") }
        return value
    }

    /// JsonValue.ToString(): a string's own text, a number's text, "true"/"false"; nil for null, objects and arrays.
    private static func valueText(_ node: TelemetryJSON?) -> String? {
        switch node {
        case .string(let text)?: return text
        case .number(let raw)?: return raw
        case .bool(let value)?: return value ? "true" : "false"
        default: return nil
        }
    }

    /// JsonNode?.ToString(): like valueText, and JSON text for objects and arrays; nil for null.
    private static func nodeText(_ node: TelemetryJSON) -> String? {
        switch node {
        case .object, .array: return node.indentedText()
        default: return valueText(node)
        }
    }

    private static func set(_ members: inout [TelemetryJSON.Member], _ key: String, _ value: TelemetryJSON) {
        if let index = members.lastIndex(where: { $0.key == key }) {
            members[index].value = value
        } else {
            members.append(.init(key: key, value: value))
        }
    }

    private static func setting(_ root: TelemetryJSON, _ key: String, _ value: TelemetryJSON) -> TelemetryJSON {
        var members = root.objectMembers ?? []
        set(&members, key, value)
        return .object(members)
    }

    private static func removing(_ root: TelemetryJSON, _ key: String) -> TelemetryJSON {
        .object((root.objectMembers ?? []).filter { $0.key != key })
    }

    // MARK: Codex (~/.codex/config.toml, managed [otel] block)

    /// The managed block, in the file's own newline style.
    public static func codexBlock(endpoint: String = TelemetryReceiver.defaultEndpoint, newline: String = "\n") -> String {
        [
            tomlBegin,
            "[otel]",
            "log_user_prompt = false",
            "exporter = { otlp-http = { endpoint = \"\(endpoint)/v1/logs\", protocol = \"json\" } }",
            "trace_exporter = { otlp-http = { endpoint = \"\(endpoint)/v1/traces\", protocol = \"json\" } }",
            tomlEnd,
        ].joined(separator: newline) + newline
    }

    private static let managedBlock = try! NSRegularExpression(
        pattern: "(\\r?\\n)?" + NSRegularExpression.escapedPattern(for: tomlBegin) + ".*?"
            + NSRegularExpression.escapedPattern(for: tomlEnd) + "[^\\S\\r\\n]*(\\r?\\n)?",
        options: [.dotMatchesLineSeparators])
    // .NET Multiline '^' starts a line only after '\n'; the lookbehind keeps ICU from also starting one after '\r'.
    private static let foreignOtel = try! NSRegularExpression(
        pattern: "(?:\\A|(?<=\\n))[^\\S\\r\\n]*(\\[\\s*otel\\s*[\\].]|otel\\s*[.=])", options: [])

    /// State from the config text. `config` nil = no file yet; `appInstalled` false = no ~/.codex folder.
    public static func codexState(config: String?, endpoint: String = TelemetryReceiver.defaultEndpoint,
                                  appInstalled: Bool = true) -> TelemetryLinkState {
        if !appInstalled { return .appMissing }
        let text = (config ?? "") as NSString
        let whole = NSRange(location: 0, length: text.length)
        let outside = managedBlock.stringByReplacingMatches(in: text as String, range: whole, withTemplate: "\n") as NSString
        if foreignOtel.firstMatch(in: outside as String, range: NSRange(location: 0, length: outside.length)) != nil {
            return .conflict
        }
        guard let block = managedBlock.firstMatch(in: text as String, range: whole) else { return .off }
        return text.substring(with: block.range).contains(endpoint + "/v1/traces") ? .on : .conflict
    }

    /// True when the managed block with this receiver's endpoint is present and no other [otel] is.
    public static func isCodexTelemetrySet(config: String?, endpoint: String = TelemetryReceiver.defaultEndpoint) -> Bool {
        codexState(config: config, endpoint: endpoint) == .on
    }

    /// Config text with the managed block appended (unchanged when already on or when another [otel] exists).
    public static func codexConfigWithTelemetry(_ config: String?, endpoint: String = TelemetryReceiver.defaultEndpoint) -> String {
        connectCodex(config: config, endpoint: endpoint).config ?? (config ?? "")
    }

    /// SetCodex(enabled: true): appends the block after one blank line. `config` nil in the result = leave the file.
    public static func connectCodex(config: String?, endpoint: String = TelemetryReceiver.defaultEndpoint,
                                    appInstalled: Bool = true) -> (config: String?, state: TelemetryLinkState) {
        let state = codexState(config: config, endpoint: endpoint, appInstalled: appInstalled)
        guard state == .off else { return (nil, state) }
        var text = config ?? ""
        let newline = newlineStyle(text)
        if !text.isEmpty && text.utf16.last != 0x0A { text += newline }
        text += (text.isEmpty ? "" : newline) + codexBlock(endpoint: endpoint, newline: newline)
        return (text, codexState(config: text, endpoint: endpoint))
    }

    /// SetCodex(enabled: false): removes the block's own lines and the blank line before it. Whatever Codex wrote
    /// inside the block (it puts a new table ahead of the closing marker) stays.
    public static func disconnectCodex(config: String?, endpoint: String = TelemetryReceiver.defaultEndpoint,
                                       appInstalled: Bool = true) -> (config: String?, state: TelemetryLinkState) {
        let state = codexState(config: config, endpoint: endpoint, appInstalled: appInstalled)
        guard state == .on else { return (nil, state) }
        let source = (config ?? "") as NSString
        let newline = newlineStyle(config ?? "")
        let result = NSMutableString(string: source)
        let matches = managedBlock.matches(in: source as String, range: NSRange(location: 0, length: source.length))
        for match in matches.reversed() {
            let leftover = codexLeftover(source.substring(with: match.range), endpoint: endpoint, newline: newline)
            result.replaceCharacters(in: match.range, with: leftover)
        }
        let text = result as String
        return (text, codexState(config: text, endpoint: endpoint))
    }

    private static func newlineStyle(_ text: String) -> String {
        (text as NSString).range(of: "\r\n").location != NSNotFound ? "\r\n" : "\n"
    }

    private static func codexLeftover(_ block: String, endpoint: String, newline: String) -> String {
        // Split on "\n" by code unit ("\r\n" is one Character in Swift), as String.Split('\n') does.
        let ours = Set(splitLines(codexBlock(endpoint: endpoint, newline: "\n")))
        var kept = splitLines(block).map { line -> String in
            var scalars = line.unicodeScalars
            while scalars.last == "\r" { scalars.removeLast() }
            return String(scalars)
        }.filter { !ours.contains($0) }
        while let first = kept.first, first.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { kept.removeFirst() }
        while let last = kept.last, last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { kept.removeLast() }
        return kept.isEmpty ? "" : newline + kept.joined(separator: newline) + newline
    }

    private static func splitLines(_ text: String) -> [String] {
        text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { String(String.UnicodeScalarView($0)) }
    }
}

extension TelemetryJSON {
    var isNull: Bool {
        if case .null = self { return true }
        return false
    }
}
