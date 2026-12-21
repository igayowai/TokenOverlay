import Foundation

// Port of OverlaySettings.cs (pc/tokenoverlay-main): the same settings.json, same field names and the same rules
// for missing, old or broken values, at ~/Library/Application Support/TokenOverlay/settings.json. Keys only the Mac
// uses (CapsuleHidden) sit beside them; Windows ignores them. Keys this build does not know are kept on save.

/// Where a capsule sits on its window (Windows AnchorMode), as stored.
public enum SettingsAnchor: Int, Sendable, CaseIterable {
    case auto = 0, insideTopRight = 1, insideBottomRight = 2, titleBarTopRight = 3

    /// OverlaySettings.SanitizeAnchorMode: missing → InsideBottomRight, unknown → TitleBarTopRight.
    public static func sanitize(_ value: Int?) -> SettingsAnchor {
        guard let value else { return .insideBottomRight }
        return SettingsAnchor(rawValue: value) ?? .titleBarTopRight
    }
}

/// Windows DisplayField bits and DisplayFieldRules.
public enum SettingsField {
    public static let total = 1 << 0, input = 1 << 1, output = 1 << 2, cacheHit = 1 << 3, cacheMiss = 1 << 4
    public static let context = 1 << 5, contextPercent = 1 << 6, reasoning = 1 << 7, thread = 1 << 8
    public static let cacheHitRate = 1 << 9
    public static let supportedMask = (1 << 10) - 1
    /// Total|Input|Output|CacheHit|CacheHitRate|CacheMiss|Context|ContextPercent = 639.
    public static let defaultVisible = total | input | output | cacheHit | cacheHitRate | cacheMiss | context | contextPercent

    public static func isSingleSupported(_ field: Int) -> Bool {
        field > 0 && field & (field - 1) == 0 && field & supportedMask == field
    }

    public static func sanitizeVisible(_ fields: Int) -> Int {
        let sanitized = fields & supportedMask
        return sanitized == 0 ? total : sanitized
    }
}

/// ManualAttachment.cs WindowAttachment (manual placement point and offset in DIP).
public struct SettingsAttachment: Equatable, Sendable {
    public var referencePoint: Int
    public var offsetXDip: Double
    public var offsetYDip: Double
    public init(referencePoint: Int, offsetXDip: Double, offsetYDip: Double) {
        self.referencePoint = referencePoint; self.offsetXDip = offsetXDip; self.offsetYDip = offsetYDip
    }

    /// ManualAttachmentRules.DefaultMainAttachment: TopRight, −344, 24.
    public static let defaultMain = SettingsAttachment(referencePoint: 2, offsetXDip: -344, offsetYDip: 24)
    public static let minimumScale = 60, maximumScale = 130, defaultScale = 100
    static let maximumOffset = 4096.0

    /// ManualAttachmentRules.TrySanitize: a known point (0–7), finite offsets within ±4096.
    public var isValid: Bool {
        (0...7).contains(referencePoint) && offsetXDip.isFinite && offsetYDip.isFinite
            && abs(offsetXDip) <= Self.maximumOffset && abs(offsetYDip) <= Self.maximumOffset
    }

    public static func sanitizeScale(_ value: Int?) -> Int { min(max(value ?? defaultScale, minimumScale), maximumScale) }
}

public enum CollapsedSlot: String, Sendable { case primary = "Primary", secondary = "Secondary" }

public struct OverlaySettings: Equatable {
    public static let currentVersion = 1

    public private(set) var settingsVersion = OverlaySettings.currentVersion
    /// Each app's placement (Claude, Codex, OpenCode, DeepSeek Harness, Antigravity, Paseo).
    public var anchors: [HostApp: SettingsAnchor] = Dictionary(uniqueKeysWithValues: HostApp.allCases.map { ($0, .insideBottomRight) })
    public var contextRingEnabled = true
    public var cpuMeterEnabled = false
    /// Mac only: M6 local compute monitor strip under the capsule (default on).
    public var m6MonitorEnabled = true
    public var cacheHitLineEnabled = true
    public var providerLineEnabled = true
    public var cacheWarningEnabled = true
    public var antigravityCompactEnabled = true
    /// Windows PaseoCompactEnabled (174ed1b): Paseo's agents get /compact by the same rule, through Paseo's CLI.
    public var paseoCompactEnabled = true
    public var dockPillsEnabled = true
    /// Per-service pill switches under DockPillsEnabled (Windows DockPillsAntigravity, …Codex, …Claude, …OpenCode;
    /// plus Mac DockPillsSilkCompute; missing = on). Antigravity covers both its pills (5h and weekly).
    public var dockPillsAntigravity = true
    public var dockPillsCodex = true
    public var dockPillsClaude = true
    public var dockPillsOpenCode = true
    public var dockPillsSilkCompute = true
    /// 0 Auto, 1 Light, 2 Dark (Windows ThemePreference).
    public var theme = 0
    public var visibleFields = SettingsField.defaultVisible
    public private(set) var collapsedPrimaryField = SettingsField.total
    public private(set) var collapsedSecondaryField = SettingsField.contextPercent
    public var manualPlacementEnabled = false
    public var mainAttachment = SettingsAttachment.defaultMain
    public var overlayScalePercent = SettingsAttachment.defaultScale
    public var driveShareEnabled = true
    public var driveShareFolder: String?
    /// Mac only: capsules switched off per app (캡슐 ▸ … 창에 띄우기), by bundle id.
    public var capsuleHidden: [String: Bool] = [:]
    /// Top-level keys this build does not know, written back unchanged.
    var unknown: [String: Any] = [:]

    public init() {}

    /// The pill switch of one service.
    public func pillsShown(_ service: PillService) -> Bool {
        switch service {
        case .antigravity: dockPillsAntigravity
        case .codex: dockPillsCodex
        case .claude: dockPillsClaude
        case .openCode: dockPillsOpenCode
        case .silkCompute: dockPillsSilkCompute
        }
    }

    public mutating func setPillsShown(_ service: PillService, _ on: Bool) {
        switch service {
        case .antigravity: dockPillsAntigravity = on
        case .codex: dockPillsCodex = on
        case .claude: dockPillsClaude = on
        case .openCode: dockPillsOpenCode = on
        case .silkCompute: dockPillsSilkCompute = on
        }
    }

    public static func == (a: OverlaySettings, b: OverlaySettings) -> Bool {
        a.anchors == b.anchors && a.contextRingEnabled == b.contextRingEnabled && a.cpuMeterEnabled == b.cpuMeterEnabled
            && a.m6MonitorEnabled == b.m6MonitorEnabled
            && a.cacheHitLineEnabled == b.cacheHitLineEnabled && a.providerLineEnabled == b.providerLineEnabled
            && a.cacheWarningEnabled == b.cacheWarningEnabled && a.antigravityCompactEnabled == b.antigravityCompactEnabled
            && a.paseoCompactEnabled == b.paseoCompactEnabled
            && a.dockPillsEnabled == b.dockPillsEnabled && a.dockPillsAntigravity == b.dockPillsAntigravity
            && a.dockPillsCodex == b.dockPillsCodex && a.dockPillsClaude == b.dockPillsClaude
            && a.dockPillsOpenCode == b.dockPillsOpenCode && a.dockPillsSilkCompute == b.dockPillsSilkCompute
            && a.theme == b.theme && a.visibleFields == b.visibleFields
            && a.collapsedPrimaryField == b.collapsedPrimaryField && a.collapsedSecondaryField == b.collapsedSecondaryField
            && a.manualPlacementEnabled == b.manualPlacementEnabled && a.mainAttachment == b.mainAttachment
            && a.overlayScalePercent == b.overlayScalePercent && a.driveShareEnabled == b.driveShareEnabled
            && a.driveShareFolder == b.driveShareFolder && a.capsuleHidden == b.capsuleHidden
            && NSDictionary(dictionary: a.unknown).isEqual(to: b.unknown)
    }

    public func anchor(_ app: HostApp) -> SettingsAnchor { anchors[app] ?? .insideBottomRight }
    public mutating func setAnchor(_ app: HostApp, _ mode: SettingsAnchor) { anchors[app] = mode }
    public func isHidden(_ app: HostApp) -> Bool { capsuleHidden[app.bundleID] ?? false }
    public mutating func setHidden(_ app: HostApp, _ hidden: Bool) { capsuleHidden[app.bundleID] = hidden }

    /// The JSON name of each app's placement.
    public static func anchorKey(_ app: HostApp) -> String {
        switch app {
        case .claude: return "ClaudeAnchorMode"
        case .codex: return "CodexAnchorMode"
        case .openCode: return "OpenCodeAnchorMode"
        case .deepSeekHarness: return "DeepSeekAnchorMode"
        case .antigravity: return "AntigravityAnchorMode"
        case .paseo: return "PaseoAnchorMode"
        }
    }

    // MARK: collapsed fields

    /// SelectCollapsedField: picking the other slot's field swaps the two; an unsupported or unchanged one is refused.
    @discardableResult
    public mutating func selectCollapsedField(_ slot: CollapsedSlot, _ field: Int) -> Bool {
        guard SettingsField.isSingleSupported(field) else { return false }
        switch slot {
        case .primary:
            if collapsedPrimaryField == field { return false }
            if collapsedSecondaryField == field { swap(&collapsedPrimaryField, &collapsedSecondaryField); return true }
            collapsedPrimaryField = field
        case .secondary:
            if collapsedSecondaryField == field { return false }
            if collapsedPrimaryField == field { swap(&collapsedPrimaryField, &collapsedSecondaryField); return true }
            collapsedSecondaryField = field
        }
        return true
    }

    mutating func setCollapsedFields(_ primary: Int, _ secondary: Int) {
        collapsedPrimaryField = SettingsField.isSingleSupported(primary) ? primary : SettingsField.total
        collapsedSecondaryField = SettingsField.isSingleSupported(secondary) ? secondary : SettingsField.contextPercent
        if collapsedPrimaryField == collapsedSecondaryField {
            collapsedSecondaryField = collapsedPrimaryField == SettingsField.contextPercent ? SettingsField.total : SettingsField.contextPercent
        }
    }

    // MARK: reading

    public struct LoadResult {
        public var settings: OverlaySettings
        /// The file was from before SettingsVersion: write it back in the current form.
        public var mustPersist: Bool
    }

    /// LoadFromFile: a missing or unreadable file gives the defaults.
    public static func loadFromFile(_ url: URL) -> LoadResult {
        guard let data = try? Data(contentsOf: url) else { return LoadResult(settings: OverlaySettings(), mustPersist: false) }
        return parse(data)
    }

    /// Load: reads, and writes a migrated file back at once.
    public static func load(_ url: URL) -> OverlaySettings {
        let result = loadFromFile(url)
        if result.mustPersist { result.settings.trySave(url) }
        return result.settings
    }

    private struct Invalid: Error {}

    /// ParseJson: broken JSON, a non-object or a value of the wrong type gives the defaults (Windows JsonException).
    /// Names are matched without regard to case, as Windows reads them.
    public static func parse(_ data: Data) -> LoadResult {
        let defaults = LoadResult(settings: OverlaySettings(), mustPersist: false)
        guard let root = (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) as? [String: Any] else {
            return defaults
        }
        var lower: [String: Any] = [:]
        for (key, value) in root { lower[key.lowercased()] = value }
        do {
            func int(_ key: String) throws -> Int? { try intValue(lower[key.lowercased()]) }
            func bool(_ key: String) throws -> Bool? { try boolValue(lower[key.lowercased()]) }
            let version = try int("SettingsVersion")
            var settings = OverlaySettings()
            settings.capsuleHidden = try hiddenMap(lower["capsulehidden"])
            settings.unknown = root.filter { !knownKeys.contains($0.key.lowercased()) }
            guard version != nil else {
                // Before SettingsVersion: keep the shown fields and manual placement, the rest starts over.
                settings.visibleFields = SettingsField.sanitizeVisible(try int("VisibleFields") ?? SettingsField.defaultVisible)
                settings.manualPlacementEnabled = try bool("ManualPlacementEnabled") ?? false
                return LoadResult(settings: settings, mustPersist: true)
            }
            // Before the per-app choice there was one; apps added later keep Claude's.
            let legacy = try int("AnchorMode")
            let claude = try int("ClaudeAnchorMode") ?? legacy
            for app in HostApp.allCases {
                let own = try int(anchorKey(app))
                let fallback = app == .codex ? legacy : claude
                settings.anchors[app] = SettingsAnchor.sanitize(own ?? fallback)
            }
            settings.contextRingEnabled = try bool("ContextRingEnabled") ?? true
            settings.cpuMeterEnabled = try bool("CpuMeterEnabled") ?? false
            settings.m6MonitorEnabled = try bool("M6MonitorEnabled") ?? true
            settings.cacheHitLineEnabled = try bool("CacheHitLineEnabled") ?? true
            settings.providerLineEnabled = try bool("ProviderLineEnabled") ?? true
            settings.cacheWarningEnabled = try bool("CacheWarningEnabled") ?? true
            settings.antigravityCompactEnabled = try bool("AntigravityCompactEnabled") ?? true
            settings.paseoCompactEnabled = try bool("PaseoCompactEnabled") ?? true
            settings.dockPillsEnabled = try bool("DockPillsEnabled") ?? true
            settings.dockPillsAntigravity = try bool("DockPillsAntigravity") ?? true
            settings.dockPillsCodex = try bool("DockPillsCodex") ?? true
            settings.dockPillsClaude = try bool("DockPillsClaude") ?? true
            settings.dockPillsOpenCode = try bool("DockPillsOpenCode") ?? true
            settings.dockPillsSilkCompute = try bool("DockPillsSilkCompute") ?? true
            let theme = try int("Theme")
            settings.theme = theme.map { (0...2).contains($0) ? $0 : 0 } ?? 0
            settings.visibleFields = SettingsField.sanitizeVisible(try int("VisibleFields") ?? SettingsField.defaultVisible)
            settings.setCollapsedFields(try int("CollapsedPrimaryField") ?? SettingsField.total,
                                        try int("CollapsedSecondaryField") ?? SettingsField.contextPercent)
            settings.manualPlacementEnabled = try bool("ManualPlacementEnabled") ?? false
            settings.mainAttachment = try attachment(lower["mainattachment"]).flatMap { $0.isValid ? $0 : nil } ?? .defaultMain
            settings.overlayScalePercent = SettingsAttachment.sanitizeScale(try int("OverlayScalePercent"))
            settings.driveShareEnabled = try bool("DriveShareEnabled") ?? true
            let folder = try stringValue(lower["drivesharefolder"])
            settings.driveShareFolder = folder.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            return LoadResult(settings: settings, mustPersist: false)
        } catch {
            return defaults
        }
    }

    private static let knownKeys: Set<String> = Set(([
        "SettingsVersion", "AnchorMode", "ContextRingEnabled", "CpuMeterEnabled", "M6MonitorEnabled", "CacheHitLineEnabled",
        "ProviderLineEnabled", "CacheWarningEnabled", "AntigravityCompactEnabled", "PaseoCompactEnabled", "DockPillsEnabled", "DockPillsAntigravity",
        "DockPillsCodex", "DockPillsClaude", "DockPillsOpenCode", "DockPillsSilkCompute", "Theme",
        "VisibleFields", "CollapsedPrimaryField", "CollapsedSecondaryField", "ManualPlacementEnabled", "MainAttachment",
        "OverlayScalePercent", "DriveShareEnabled", "DriveShareFolder", "CapsuleHidden",
    ] + HostApp.allCases.map(anchorKey)).map { $0.lowercased() })

    private static func isBool(_ number: NSNumber) -> Bool { CFGetTypeID(number) == CFBooleanGetTypeID() }

    private static func intValue(_ value: Any?) throws -> Int? {
        guard let value, !(value is NSNull) else { return nil }
        guard let number = value as? NSNumber, !isBool(number) else { throw Invalid() }
        let double = number.doubleValue
        guard double.rounded() == double, abs(double) <= Double(Int32.max) else { throw Invalid() }
        return number.intValue
    }

    private static func doubleValue(_ value: Any?) throws -> Double? {
        guard let value, !(value is NSNull) else { return nil }
        guard let number = value as? NSNumber, !isBool(number) else { throw Invalid() }
        return number.doubleValue
    }

    private static func boolValue(_ value: Any?) throws -> Bool? {
        guard let value, !(value is NSNull) else { return nil }
        guard let number = value as? NSNumber, isBool(number) else { throw Invalid() }
        return number.boolValue
    }

    private static func stringValue(_ value: Any?) throws -> String? {
        guard let value, !(value is NSNull) else { return nil }
        guard let text = value as? String else { throw Invalid() }
        return text
    }

    private static func attachment(_ value: Any?) throws -> SettingsAttachment? {
        guard let value, !(value is NSNull) else { return nil }
        guard let object = value as? [String: Any] else { throw Invalid() }
        var lower: [String: Any] = [:]
        for (key, item) in object { lower[key.lowercased()] = item }
        guard let point = try intValue(lower["referencepoint"]), let x = try doubleValue(lower["offsetxdip"]),
              let y = try doubleValue(lower["offsetydip"]) else { return nil }
        return SettingsAttachment(referencePoint: point, offsetXDip: x, offsetYDip: y)
    }

    /// A broken CapsuleHidden map only loses itself: it is the Mac's own key, Windows never reads it.
    private static func hiddenMap(_ value: Any?) throws -> [String: Bool] {
        guard let object = value as? [String: Any] else { return [:] }
        var map: [String: Bool] = [:]
        for (key, item) in object {
            if let number = item as? NSNumber, isBool(number) { map[key] = number.boolValue }
        }
        return map
    }

    // MARK: writing

    /// Serialize: every field in its current form, AnchorMode still written (Claude's) for older versions.
    public func serialize() -> String {
        var object = unknown
        object["SettingsVersion"] = Self.currentVersion
        object["AnchorMode"] = anchor(.claude).rawValue
        for app in HostApp.allCases { object[Self.anchorKey(app)] = anchor(app).rawValue }
        object["ContextRingEnabled"] = contextRingEnabled
        object["CpuMeterEnabled"] = cpuMeterEnabled
        object["M6MonitorEnabled"] = m6MonitorEnabled
        object["CacheHitLineEnabled"] = cacheHitLineEnabled
        object["ProviderLineEnabled"] = providerLineEnabled
        object["CacheWarningEnabled"] = cacheWarningEnabled
        object["AntigravityCompactEnabled"] = antigravityCompactEnabled
        object["PaseoCompactEnabled"] = paseoCompactEnabled
        object["DockPillsEnabled"] = dockPillsEnabled
        object["DockPillsAntigravity"] = dockPillsAntigravity
        object["DockPillsCodex"] = dockPillsCodex
        object["DockPillsClaude"] = dockPillsClaude
        object["DockPillsOpenCode"] = dockPillsOpenCode
        object["DockPillsSilkCompute"] = dockPillsSilkCompute
        object["Theme"] = theme
        object["VisibleFields"] = SettingsField.sanitizeVisible(visibleFields)
        object["CollapsedPrimaryField"] = collapsedPrimaryField
        object["CollapsedSecondaryField"] = collapsedSecondaryField
        object["ManualPlacementEnabled"] = manualPlacementEnabled
        let main = mainAttachment.isValid ? mainAttachment : .defaultMain
        object["MainAttachment"] = ["ReferencePoint": main.referencePoint, "OffsetXDip": main.offsetXDip, "OffsetYDip": main.offsetYDip]
        object["OverlayScalePercent"] = SettingsAttachment.sanitizeScale(overlayScalePercent)
        object["DriveShareEnabled"] = driveShareEnabled
        object["DriveShareFolder"] = driveShareFolder ?? NSNull()
        object["CapsuleHidden"] = capsuleHidden
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// TrySave: whole or not at all (settings.json.tmp, then moved over the old file).
    @discardableResult
    public func trySave(_ url: URL) -> Bool {
        let temporary = url.appendingPathExtension("tmp")
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(serialize().utf8).write(to: temporary)
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: url)
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            return false
        }
    }

    // MARK: the Mac app's earlier UserDefaults keys

    /// Settings from the UserDefaults keys the Mac app used before settings.json: `anchor.<app>` (Int) and
    /// `capsuleHidden.<bundle id>` (Bool). Used once to make the file, and whenever the file cannot be read.
    public static func fromUserDefaults(_ values: [String: Any]) -> (settings: OverlaySettings, found: Bool) {
        var settings = OverlaySettings()
        var found = false
        for app in HostApp.allCases {
            if let raw = (values["anchor." + app.rawValue] as? NSNumber)?.intValue {
                settings.anchors[app] = SettingsAnchor.sanitize(raw)
                found = true
            }
            if let hidden = (values["capsuleHidden." + app.bundleID] as? NSNumber)?.boolValue {
                settings.capsuleHidden[app.bundleID] = hidden
                found = true
            }
        }
        return (settings, found)
    }

    /// Start of the app: the file if there is one; otherwise the old UserDefaults keys, written to a new file once.
    /// A file that exists but cannot be read leaves the file alone and falls back to the UserDefaults keys.
    public static func loadForApp(_ url: URL, userDefaults: [String: Any]) -> (settings: OverlaySettings, note: String) {
        let manager = FileManager.default
        if manager.fileExists(atPath: url.path) {
            if manager.isReadableFile(atPath: url.path), (try? Data(contentsOf: url)) != nil {
                let result = loadFromFile(url)
                if result.mustPersist { result.settings.trySave(url) }
                return (result.settings, result.mustPersist ? "settings.json from before SettingsVersion rewritten" : "settings.json read")
            }
            return (fromUserDefaults(userDefaults).settings, "settings.json unreadable · earlier keys used")
        }
        let (settings, found) = fromUserDefaults(userDefaults)
        let saved = settings.trySave(url)
        return (settings, (found ? "settings.json made from the earlier keys" : "settings.json made with defaults")
            + (saved ? "" : " · not written"))
    }
}
