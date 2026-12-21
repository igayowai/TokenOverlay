import Foundation

// Capsule ring for Claude (ContextUsage.cs on pc/tokenoverlay-main e0e3e10): the last request's context against the
// session's auto-compact window. A session settles it when it starts, so the one its plugin reports comes first;
// without the plugin, the window set for that model in Claude Code's settings now
// (modelSettings.<model>.autoCompactWindow, read-only), else the model's whole window.
public enum ClaudeContext {
    /// Claude 5 models' context window, used when no auto-compact window is set.
    public static let defaultClaudeWindow: Int64 = 1_000_000
    public static let middleFrom = 0.5
    public static let soonFrom = 0.8

    /// `$CLAUDE_CONFIG_DIR/settings.json`, else `~/.claude/settings.json` (TelemetrySetup.ClaudeSettingsPath).
    public static var settingsPath: String {
        let configured = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] ?? ""
        let home = configured.allSatisfy(\.isWhitespace)
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude").path : configured
        return (home as NSString).appendingPathComponent("settings.json")
    }

    /// Ring colour band: green below half, amber below 80%, red from there.
    public static func level(_ fill: Double) -> CacheBar.Level {
        fill >= soonFrom ? .soon : fill >= middleFrom ? .middle : .fresh
    }

    /// Share of the limit in use; nil without a context. `window` is the plugin's fresh report, if any.
    public static func claudeFill(context: Int64, model: String?, window: Int64? = nil, settingsPath: String? = nil) -> Double? {
        guard context > 0 else { return nil }
        return Double(context) / Double(window ?? claudeLimit(model: model, settingsPath: settingsPath ?? Self.settingsPath))
    }

    /// The lines under the ring: the model's short name (left out when unknown), the limit the ring is measured
    /// against, in thousands below a million and in millions from there, and an optional reasoning effort line
    /// ("Opus 5.5\n600K\n(high)", "1M"). nil without a limit.
    public static func note(model: String?, limit: Int64, effort: String? = nil) -> String? {
        guard limit > 0 else { return nil }
        return [shortModelName(model), limitText(limit), AppText.effortLine(effort)].compactMap { $0 }.joined(separator: "\n")
    }

    public static func claudeNote(model: String?, window: Int64? = nil, effort: String? = nil, settingsPath: String? = nil) -> String? {
        let path = settingsPath ?? Self.settingsPath
        let resolvedEffort = effort ?? claudeEffort(model: model, settingsPath: path)
        return note(model: model, limit: window ?? claudeLimit(model: model, settingsPath: path), effort: resolvedEffort)
    }

    private static func limitText(_ limit: Int64) -> String {
        // Math.Round (to even), then "{0.#}M" (15 significant digits, half away from zero) or "{0}K".
        let thousands = Int64((Double(limit) / 1000).rounded(.toNearestOrEven))
        guard thousands >= 1000 else { return "\(thousands)K" }
        let tenths = (thousands + 50) / 100
        return tenths % 10 == 0 ? "\(tenths / 10)M" : "\(tenths / 10).\(tenths % 10)M"
    }

    /// The model's auto-compact window from Claude Code's settings, else the default window.
    public static func claudeLimit(model: String?, settingsPath: String) -> Int64 {
        guard let model, !model.isEmpty else { return defaultClaudeWindow }
        let windows = self.settings(settingsPath).windows
        if let exact = windows.first(where: { $0.key == model }) { return exact.value }
        // A model id may carry a suffix such as "[1m]" in the settings key.
        if let suffixed = windows.first(where: { $0.key.utf16.starts(with: (model + "[").utf16) }) { return suffixed.value }
        return defaultClaudeWindow
    }

    /// The model's configured reasoning effort from Claude Code's settings (`modelSettings.<model>.effortLevel`),
    /// else top-level `effortLevel`.
    public static func claudeEffort(model: String?, settingsPath: String) -> String? {
        let parsed = self.settings(settingsPath)
        if let model, !model.isEmpty {
            if let exact = parsed.efforts.first(where: { $0.key == model }) {
                return AppText.normalizedEffort(exact.value)
            }
            // A model id may carry a suffix such as "[1m]" in the settings key.
            if let suffixed = parsed.efforts.first(where: { $0.key.utf16.starts(with: (model + "[").utf16) }) {
                return AppText.normalizedEffort(suffixed.value)
            }
        }
        return AppText.normalizedEffort(parsed.defaultEffort)
    }

    private struct SettingsData {
        var windows: [(key: String, value: Int64)] = []
        var efforts: [(key: String, value: String)] = []
        var defaultEffort: String?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: (path: String, written: Date, data: SettingsData)?

    /// modelSettings.<model>.autoCompactWindow / effortLevel and top-level effortLevel, in the file's key order;
    /// re-read when the file's write time changes.
    private static func settings(_ path: String) -> SettingsData {
        lock.lock(); defer { lock.unlock() }
        let written = ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date) ?? .distantPast
        if let c = cached, c.path == path, c.written == written { return c.data }
        var result = SettingsData()
        if FileManager.default.fileExists(atPath: path) {
            guard let data = FileManager.default.contents(atPath: path),
                  let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
                return cached.flatMap { $0.path == path ? $0.data : nil } ?? SettingsData()
            }
            if let root = parsed as? [String: Any] {
                result.defaultEffort = AppText.normalizedEffort(ClaudeLogJSON.text(root, "effortLevel"))
                if let models = root["modelSettings"] as? [String: Any] {
                    let text = String(decoding: data, as: UTF8.self)
                    for (name, value) in models {
                        guard let settings = value as? [String: Any] else { continue }
                        if let tokens = ClaudeLogJSON.number(settings, "autoCompactWindow"), tokens > 0 {
                            result.windows.append((name, tokens))
                        }
                        if let effort = AppText.normalizedEffort(ClaudeLogJSON.text(settings, "effortLevel")) {
                            result.efforts.append((name, effort))
                        }
                    }
                    // JSONSerialization forgets key order; the Windows reader takes the first match in file order.
                    func position(_ key: String) -> Int {
                        guard let range = text.range(of: "\"" + key + "\"") else { return Int.max }
                        return text.utf8.distance(from: text.startIndex, to: range.lowerBound)
                    }
                    result.windows.sort { position($0.key) < position($1.key) }
                    result.efforts.sort { position($0.key) < position($1.key) }
                }
            }
        }
        cached = (path, written, result)
        return result
    }

    /// ModelNames.Short (TurnStatistics.cs:507): "claude-opus-5-5" → "Opus 5.5", "claude-haiku-4-5-20251001" →
    /// "Haiku 4.5", "gpt-6-astra" → "6 Astra", "claude-fable-5-1[1m]+" → "Fable 5.1+".
    public static func shortModelName(_ id: String?) -> String? {
        guard let id, !id.allSatisfy(\.isWhitespace) else { return nil }
        let several = id.hasSuffix("+")
        var name = Substring(id)
        while name.hasSuffix("+") { name = name.dropLast() }
        if let bracket = name.firstIndex(of: "["), bracket > name.startIndex { name = name[..<bracket] }
        for prefix in ["claude-", "gpt-"] where name.lowercased().hasPrefix(prefix) {
            name = name.dropFirst(prefix.count); break
        }
        func isDigits(_ part: Substring) -> Bool {
            part.unicodeScalars.allSatisfy { $0.properties.numericType == .decimal }
        }
        let parts = name.split(separator: "-", omittingEmptySubsequences: true)
            .filter { !($0.utf16.count == 8 && isDigits($0)) }
        var text = ""
        for (i, part) in parts.enumerated() {
            let number = isDigits(part)
            if i > 0 { text += number && isDigits(parts[i - 1]) ? "." : " " }
            text += number ? String(part) : part.prefix(1).uppercased() + part.dropFirst()
        }
        return text.isEmpty ? nil : text + (several ? "+" : "")
    }
}
