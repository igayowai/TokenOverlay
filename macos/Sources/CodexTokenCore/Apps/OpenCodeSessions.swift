import Foundation
import zlib

// OpenCode desktop's own numbers (OpenCodeSessions.cs:117-372): the chat in front and its turns, from OpenCode's
// database (~/.local/share/opencode/opencode.db, SQLite in WAL mode), opened read-only. Only ids, times and token
// numbers come out (json_extract), never a message's text; the account and credential tables are never read.
// Rune exposes the displayed session ID via Accessibility. Older versions put the title in the window name.

/// Custom model metadata parsed from OpenCode's global config (`provider.<providerID>.models.<modelID>`).
public struct OpenCodeModelConfig: Equatable, Sendable {
    public var limit: Int64?
    public var name: String?
    public init(limit: Int64?, name: String?) { self.limit = limit; self.name = name }
}

/// Global OpenCode config (`~/.config/opencode/opencode.json`, else `opencode.jsonc`): compaction setting and custom
/// provider model limits/display names, cached by file path and modification stamp.
public enum OpenCodeConfig {
    public struct ModelKey: Hashable, Sendable {
        public let provider: String
        public let model: String
        public init(provider: String, model: String) { self.provider = provider; self.model = model }
    }

    public struct Snapshot: Equatable, Sendable {
        public var compaction: OpenCodeCompaction.Setting
        public var models: [ModelKey: OpenCodeModelConfig]
        public init(compaction: OpenCodeCompaction.Setting = OpenCodeCompaction.default,
                    models: [ModelKey: OpenCodeModelConfig] = [:]) {
            self.compaction = compaction
            self.models = models
        }
    }

    public static let empty = Snapshot()
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: (path: String, modified: Date, size: Int64,
                                                    compaction: OpenCodeCompaction.Setting,
                                                    models: [ModelKey: OpenCodeModelConfig])?

    /// Read again only when the file changes; resets to empty models + default compaction when deleted.
    public static func current(_ directory: String) -> Snapshot {
        for name in ["opencode.json", "opencode.jsonc"] {
            let path = AppPaths.join(directory, name)
            guard let stamp = AppFileStamp.of(path) else { continue }
            lock.lock(); defer { lock.unlock() }
            if let c = cached, c.path == path, c.modified == stamp.modified, c.size == stamp.size {
                return Snapshot(compaction: c.compaction, models: c.models)
            }
            guard let data = FileManager.default.contents(atPath: path) else {
                if let c = cached, c.path == path {
                    return Snapshot(compaction: c.compaction, models: c.models)
                }
                return empty
            }
            let parsed = parse(data)
            cached = (path, stamp.modified, stamp.size, parsed.compaction, parsed.models)
            return parsed
        }
        lock.lock(); defer { lock.unlock() }
        cached = nil
        return empty
    }

    public static func parse(_ json: String) -> Snapshot { parse(Data(json.utf8)) }

    /// Comments and trailing commas are allowed (JSON5), as Windows reads the file.
    public static func parse(_ data: Data) -> Snapshot {
        guard let root = AppJSON.object(data, json5: true) as? [String: Any] else { return empty }
        let compaction = parseCompaction(root)
        let models = parseModels(root)
        return Snapshot(compaction: compaction, models: models)
    }

    fileprivate static func parseCompaction(_ root: [String: Any]) -> OpenCodeCompaction.Setting {
        guard let c = root["compaction"] as? [String: Any] else { return OpenCodeCompaction.default }
        let auto = !((c["auto"] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() && !$0.boolValue } ?? false)
        if let b = c["buffer"] {
            if let text = b as? String {
                let share = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if share.hasSuffix("%"), let percent = Double(share.dropLast().trimmingCharacters(in: .whitespaces)),
                   percent.isFinite, percent >= 1, percent <= 99 {
                    return OpenCodeCompaction.Setting(auto: auto, share: percent / 100, tokens: nil)
                }
            } else if let tokens = AppJSON.int64(b), tokens > 0 {
                return OpenCodeCompaction.Setting(auto: auto, share: nil, tokens: tokens)
            }
        }
        return OpenCodeCompaction.Setting(auto: auto, share: nil, tokens: nil)
    }

    private static func parseModels(_ root: [String: Any]) -> [ModelKey: OpenCodeModelConfig] {
        guard let providers = root["provider"] as? [String: Any] else { return [:] }
        var models: [ModelKey: OpenCodeModelConfig] = [:]
        for (providerID, rawProvider) in providers {
            guard !providerID.isEmpty,
                  let providerObj = rawProvider as? [String: Any],
                  let modelsObj = providerObj["models"] as? [String: Any] else { continue }
            for (modelID, rawModel) in modelsObj {
                guard !modelID.isEmpty, let modelObj = rawModel as? [String: Any] else { continue }
                let contextLimit: Int64?
                if let limitObj = modelObj["limit"] as? [String: Any],
                   let ctx = AppJSON.int64(limitObj["context"]), ctx > 0 {
                    contextLimit = ctx
                } else {
                    contextLimit = nil
                }
                let displayName: String?
                if let rawName = AppJSON.string(modelObj["name"]) {
                    let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                    displayName = trimmed.isEmpty ? nil : trimmed
                } else {
                    displayName = nil
                }
                if contextLimit != nil || displayName != nil {
                    models[ModelKey(provider: providerID, model: modelID)] = OpenCodeModelConfig(limit: contextLimit, name: displayName)
                }
            }
        }
        return models
    }
}

/// Where OpenCode's automatic compaction starts: the ring's 100%. From the global config
/// (~/.config/opencode/opencode.json, else opencode.jsonc), its "compaction" object only (opencode.ai/docs/compaction).
public enum OpenCodeCompaction {
    public struct Setting: Equatable, Sendable {
        public var auto: Bool
        public var share: Double?
        public var tokens: Int64?
        public init(auto: Bool, share: Double?, tokens: Int64?) { self.auto = auto; self.share = share; self.tokens = tokens }
    }

    public static let `default` = Setting(auto: true, share: nil, tokens: nil)

    public static var defaultDirectory: String { AppPaths.join(AppPaths.home, ".config", "opencode") }

    /// Read again only when the file is written.
    public static func current(_ directory: String) -> Setting {
        OpenCodeConfig.current(directory).compaction
    }

    public static func parse(_ json: String) -> Setting { parse(Data(json.utf8)) }

    /// Comments and trailing commas are allowed, as Windows reads the file.
    public static func parse(_ data: Data) -> Setting {
        guard let root = AppJSON.object(data, json5: true) as? [String: Any] else { return `default` }
        return OpenCodeConfig.parseCompaction(root)
    }

    /// Where automatic compaction starts in a window of `limit` tokens; the whole window without it.
    public static func point(_ limit: Int64, _ setting: Setting) -> Int64 {
        if limit <= 0 || !setting.auto { return limit }
        let free: Int64
        if let share = setting.share { free = Int64((Double(limit) * share).rounded(.toNearestOrEven)) }
        else if let tokens = setting.tokens, tokens < limit { free = tokens }
        else { free = max(Int64((Double(limit) * 0.15).rounded(.toNearestOrEven)), 16_000) }
        return free < limit ? limit - free : limit
    }
}

/// Rune's selected tab names the root, while the displayed transcript may belong to a child.
/// A server-qualified tab must never resolve against the local database, even for an identical ID.
public enum OpenCodeScreen: Equatable {
    case session(id: String, root: String?)
    case nonSession
    case waiting
    case remote

    public static func resolve(page: String, selectedTabs: [String], body: String?, header: String?) -> Self {
        switch page {
        case "home-region", "home-page", "settings-page", "settings-window-titlebar",
             "draft", "draft-debug-wrap", "automations-panel": return .nonSession
        case "session", "conversation": break
        default: return .waiting
        }
        guard selectedTabs.count <= 1 else { return .waiting }
        let tab = selectedTabs.first
        if tab?.contains("~") == true { return .remote }
        func sessionID(_ key: String?, prefix: String) -> String? {
            guard let key, key.hasPrefix(prefix) else { return nil }
            let id = key.dropFirst(prefix.count)
            guard id.hasPrefix("ses_"), id.count > 4,
                  id.dropFirst(4).allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
            return String(id)
        }
        guard let id = sessionID(body, prefix: page + "-body-") else { return .waiting }
        if let header, sessionID(header, prefix: "session-header-") != id { return .waiting }
        guard let tab else {
            // A hidden tab strip can still have two independent, matching transcript identifiers.
            return header != nil ? .session(id: id, root: nil) : .waiting
        }
        guard let root = sessionID(tab, prefix: tab.hasPrefix("sec-tab-") ? "sec-tab-" : "t-") else { return .waiting }
        return .session(id: id, root: root == id ? nil : root)
    }
}

/// The OpenCode capsule's reader. The caller resolves Rune windows before reading the backend.
public final class OpenCodeSessionReader {
    public static let titleSuffix = " · OpenCode"
    // Legacy catalogue keys kept for reference; runtime discovery reads all `models-dev:v*:catalog` keys newest first.
    static let catalogs = ["models-dev:v4:catalog", "models-dev:v3:catalog", "models-dev:v2:catalog"]
    static let claudeAgentModelsKey = "plugin:006f00700065006e0063006f00640065002e00700072006f00760069006400650072002e0063006c0061007500640065002d006100670065006e0074:models"
    private static let maxCatalogDecompressedBytes = 64 * 1024 * 1024
    private static let maxPluginCatalogBytes: Int64 = 1_048_576
    private static let fastPathLargeRowBytes: Int64 = 2 * 1024 * 1024
    private static let fastPathRevalidateTTL: TimeInterval = 60
    private static let canonicalFallbackProviders = ["google", "anthropic", "openai", "xai", "deepseek", "opencode", "opencode-go", "google-vertex"]
    private static let localProviderTokens: Set<String> = [
        "ollama", "lmstudio", "llamacpp", "vllm", "sglang", "mlx", "koboldcpp", "local", "localhost", "selfhosted",
    ]

    private struct CatalogStamp: Equatable {
        let key: String
        let updatedAt: Int64?
        let digest: String?
        let length: Int64?

        /// A catalogue row with neither `updatedAt` nor `digest` has no reliable version stamp and is never cached.
        var isCacheable: Bool { updatedAt != nil || digest != nil }
    }

    private struct CatalogRowStamp: Equatable {
        let key: String
        let rowID: Int64
        let timeUpdated: Int64
    }

    private struct CatalogEntry {
        let version: Int
        let stamp: CatalogStamp
        let hasBase: Bool
    }

    private enum ClaudeAgentProbe: Equatable {
        case absent
        case present(raw: String?, length: Int64)
    }

    private struct ClaudeAgentEntry {
        let contextWindow: Int64?
        let resolvedModel: String?
    }

    private struct ClaudeAgentCatalog {
        let priceSource: String?
        let models: [String: ClaudeAgentEntry]
    }

    private let database: String
    private let configDirectory: String
    private var rows: [Int64: OpenCodeRow] = [:]
    private var rowsSession: String?
    private var rowsUpdated: Int64 = 0
    private var probe: (count: Int64, updated: Int64, maxSeq: Int64) = (0, 0, 0)
    private var cached: AppRead?
    private var limits: [OpenCodeConfig.ModelKey: (limit: Int64, at: Date, stamps: [CatalogStamp], claudeStamp: ClaudeAgentProbe?)] = [:]
    private var v7CatalogCache: [String: (stamp: CatalogStamp, models: [OpenCodeConfig.ModelKey: Int64])] = [:]
    private var configSnapshot: OpenCodeConfig.Snapshot?
    private var cachedCatalogStamps: [CatalogStamp]?
    private var cachedCatalogRowStamps: [CatalogRowStamp]?
    private var cachedCatalogEntries: [CatalogEntry]?
    private var cachedCatalogFastPathAt: Date?
    private var cachedClaudeAgentProbe: ClaudeAgentProbe?
    public private(set) var visibleTitle: String?

    public init(database: String? = nil, configDirectory: String? = nil) {
        self.database = database ?? Self.defaultDatabase
        self.configDirectory = configDirectory ?? OpenCodeCompaction.defaultDirectory
    }

    public static var defaultDatabase: String { AppPaths.join(AppPaths.home, ".local", "share", "opencode", "opencode.db") }

    /// The window title less " · OpenCode" is the chat's title.
    public static func sessionTitle(_ windowTitle: String?) -> String? {
        guard let windowTitle, windowTitle.utf16.count > titleSuffix.utf16.count, windowTitle.hasSuffix(titleSuffix) else { return nil }
        return String(decoding: Array(windowTitle.utf16.dropLast(titleSuffix.utf16.count)), as: UTF16.self)
    }

    /// nil is reserved for an explicitly untrusted AX client. A missing title on a trusted
    /// connection (including an empty Rune tree at launch) must never select a different chat.
    public func read(windowTitle: String?) -> AppRead {
        visibleTitle = nil
        guard let windowTitle else { return readMostRecent() }
        guard let title = Self.sessionTitle(windowTitle) else { return .failed("현재 화면 채팅 확인 대기") }
        visibleTitle = title
        return read(title: title)
    }

    public func read(screen: OpenCodeScreen) -> AppRead {
        visibleTitle = nil
        switch screen {
        case .nonSession: return .failed("열린 OpenCode 대화 없음")
        case .remote: return .failed("원격 OpenCode 세션")
        case .waiting: return .failed("현재 화면 채팅 확인 대기")
        case let .session(id, root):
            let result = read(id: id, title: nil, root: root)
            visibleTitle = result.capsule?.threadTitle
            return result
        }
    }

    /// The chat with this session title (OpenCodeSource.Read).
    public func read(title: String) -> AppRead {
        guard AppPaths.isFile(database) else { return .failed("OpenCode 기록 파일 없음") }
        guard let db = AppSQLite.openReadOnly(database) else { return .failed("OpenCode 기록 읽기 대기") }
        var ids: [String] = []
        db.query("select id from session_v2 where title = ?1 and parent_id is null and time_archived is null", [.text(title)]) { row in
            if let found = row.text(0), !found.isEmpty { ids.append(found) }
        }
        guard ids.count == 1 else {
            return .failed(ids.isEmpty ? "현재 화면 제목과 일치하는 OpenCode 세션 없음" : "같은 제목의 OpenCode 세션이 여럿임")
        }
        return readSession(db, id: ids[0], title: title)
    }

    /// The visible transcript (or the session Paseo names) must exist in this backend.
    public func read(id: String, title: String?) -> AppRead {
        read(id: id, title: title, root: nil)
    }

    private func read(id: String, title: String?, root: String?) -> AppRead {
        guard AppPaths.isFile(database) else { return .failed("OpenCode 기록 파일 없음") }
        guard let db = AppSQLite.openReadOnly(database) else { return .failed("OpenCode 기록 읽기 대기") }
        var listed: String?
        let done = db.query("select title from session_v2 where id = ?1", [.text(id)]) { listed = $0.text(0) ?? "" }
        guard done else { return .failed("OpenCode 기록 읽기 대기") }
        guard let listed else { return .failed("현재 화면과 일치하는 로컬 OpenCode 세션 없음") }
        if let root, !isDescendant(db, id: id, of: root) { return .failed("OpenCode 탭 전환 대기") }
        return readSession(db, id: id, title: title ?? listed)
    }

    /// Only follow the parent chain on a mismatch. UNION also terminates on a corrupt cycle.
    private func isDescendant(_ db: AppSQLite, id: String, of root: String) -> Bool {
        var found = false
        let done = db.query("""
            with recursive family(id, parent_id) as (
              select id, parent_id from session_v2 where id = ?1
              union
              select s.id, s.parent_id from session_v2 s join family f on s.id = f.parent_id
            )
            select 1 from family where id = ?2
            """, [.text(id), .text(root)]) { _ in found = true }
        return done && found
    }

    private func readMostRecent() -> AppRead {
        guard AppPaths.isFile(database) else { return .failed("OpenCode 기록 파일 없음") }
        guard let db = AppSQLite.openReadOnly(database) else { return .failed("OpenCode 기록 읽기 대기") }
        var found: (id: String, title: String)?
        let done = db.query("select id, title from session_v2 where parent_id is null and time_archived is null"
                            + " order by time_updated desc limit 1") { row in
            if let id = row.text(0), !id.isEmpty { found = (id, row.text(1) ?? "") }
        }
        guard done else { return .failed("OpenCode 기록 읽기 대기") }
        guard let found else { return .failed("OpenCode 세션 없음") }
        visibleTitle = found.title
        return readSession(db, id: found.id, title: found.title)
    }

    /// Whether a session's newest model row is a compaction: a compaction is a row of its own ('compaction'), which the
    /// turn reader skips, so the last answer's context still reads as before it (Windows OpenCodeSource.CompactedLast,
    /// seen 2026-12-05 in opencode.db). Nil when unreadable.
    public func compactedLast(id: String) -> Bool? {
        guard AppPaths.isFile(database), let db = AppSQLite.openReadOnly(database) else { return nil }
        var newest: String?
        let done = db.query("select type from session_message where session_id = ?1 and type in ('assistant', 'compaction')"
                            + " order by seq desc limit 1", [.text(id)]) { newest = $0.text(0) }
        return done ? newest == "compaction" : nil
    }

    /// All tokens a session's requests spent (input, output, reasoning, cache read and write); nil when unreadable.
    public func spentTokens(id: String) -> Int64? {
        guard AppPaths.isFile(database), let db = AppSQLite.openReadOnly(database) else { return nil }
        var total: Int64?
        let done = db.query("select coalesce(sum(coalesce(json_extract(data, '$.tokens.input'), 0) + coalesce(json_extract(data, '$.tokens.output'), 0)"
            + " + coalesce(json_extract(data, '$.tokens.reasoning'), 0) + coalesce(json_extract(data, '$.tokens.cache.read'), 0)"
            + " + coalesce(json_extract(data, '$.tokens.cache.write'), 0)), 0) from session_message where session_id = ?1 and type = 'assistant'",
            [.text(id)]) { total = $0.long(0) }
        return done ? total : nil
    }

    private static let rowsSQL = "select seq, type, time_created, time_updated,"
        + " json_extract(data, '$.time.created'), json_extract(data, '$.time.firstToken'), json_extract(data, '$.time.completed'),"
        + " json_extract(data, '$.tokens.input'), json_extract(data, '$.tokens.output'), json_extract(data, '$.tokens.reasoning'),"
        + " json_extract(data, '$.tokens.cache.read'), json_extract(data, '$.tokens.cache.write'),"
        + " json_extract(data, '$.model.providerID'), json_extract(data, '$.model.id'), json_extract(data, '$.outcome'),"
        + " json_extract(data, '$.time.streamed'), json_extract(data, '$.model.variant')"
        + " from session_message where session_id = ?1 and type in ('user', 'synthetic', 'assistant', 'idle') and time_updated >= ?2"

    private func readSession(_ db: AppSQLite, id: String, title: String) -> AppRead {
        var next: (count: Int64, updated: Int64, maxSeq: Int64) = (0, 0, 0)
        let probeDone = db.query(
            "select count(*), coalesce(max(time_updated), 0), coalesce(max(seq), 0) from session_message where session_id = ?1",
            [.text(id)]
        ) { row in
            next = (row.long(0) ?? 0, row.long(1) ?? 0, row.long(2) ?? 0)
        }
        guard probeDone else {
            return rowsSession == id ? (cached ?? .failed("OpenCode 기록 읽기 대기")) : .failed("OpenCode 기록 읽기 대기")
        }
        // A changed compaction/provider config or kv catalogue moves the ring/name without a new row.
        let currentConfig = OpenCodeConfig.current(configDirectory)
        let catalogs = catalogEntries(db)
        let currentStamps = catalogs?.map(\.stamp)
        let claudeProbe = readClaudeAgentProbe(db)
        if rowsSession == id, next == probe, let cached,
           configSnapshot == currentConfig,
           let currentStamps,
           currentStamps.allSatisfy(\.isCacheable),
           cachedCatalogStamps == currentStamps,
           let claudeProbe,
           cachedClaudeAgentProbe == claudeProbe {
            return cached
        }
        configSnapshot = currentConfig
        if rowsSession != id {
            rows.removeAll()
            rowsUpdated = 0
            rowsSession = id
            cached = nil
            probe = (0, 0, 0)
        } else if next != probe, !rows.isEmpty {
            var liveSeqs = Set<Int64>()
            let seqsDone = db.query(
                "select seq from session_message where session_id = ?1 and type in ('user', 'synthetic', 'assistant', 'idle')",
                [.text(id)]
            ) { row in
                if let seq = row.long(0) { liveSeqs.insert(seq) }
            }
            guard seqsDone else {
                return cached ?? .failed("OpenCode 기록 읽기 대기")
            }
            let hadDeletion = rows.keys.contains { !liveSeqs.contains($0) }
            if hadDeletion || next.updated < probe.updated {
                rows.removeAll()
                rowsUpdated = 0
            }
        }
        probe = next

        var newest = rowsUpdated
        let done = db.query(Self.rowsSQL, [.text(id), .int(rowsUpdated)]) { s in
            let row = OpenCodeRow(seq: s.long(0) ?? 0, type: s.text(1) ?? "", at: s.long(2) ?? 0,
                                  created: s.long(4), firstToken: s.long(5), completed: s.long(6),
                                  input: s.long(7) ?? 0, output: s.long(8) ?? 0, reasoning: s.long(9) ?? 0,
                                  cacheRead: s.long(10) ?? 0, cacheWrite: s.long(11) ?? 0,
                                  provider: s.text(12), model: s.text(13), outcome: s.text(14), streamed: s.long(15),
                                  variant: s.text(16))
            rows[row.seq] = row
            newest = max(newest, s.long(3) ?? 0)
        }
        guard done else { probe = (0, 0, 0); return .failed("OpenCode 기록 읽기 대기") }
        rowsUpdated = newest

        let read = OpenCodeTurns.read(rows.values.sorted { $0.seq < $1.seq })
        let limitResult = limit(db, config: currentConfig, catalogs: catalogs, claudeProbe: claudeProbe,
                                provider: read.provider, model: read.model)
        let resolvedLimit = limitResult.limit
        let customName: String?
        if let provider = read.provider, let model = read.model {
            customName = currentConfig.models[OpenCodeConfig.ModelKey(provider: provider, model: model)]?.name
        } else {
            customName = nil
        }
        // The ring and its note count to where automatic compaction starts, as Claude's do.
        let point = OpenCodeCompaction.point(resolvedLimit, currentConfig.compaction)
        let capsule = AppRead.capsule(app: .openCode, id: id, title: title, read: read,
                                      fill: point > 0 && read.context > 0 ? Double(read.context) / Double(point) : nil,
                                      ringNote: point > 0 ? AppText.ringNote(model: read.model, displayName: customName, limit: point, effort: read.effort) : nil)
        let result = AppRead(id: id, capsule: capsule, error: nil, contextUsed: read.context, contextWindow: resolvedLimit)
        cached = result
        // Never freeze a transient catalog-body or plugin lookup failure into the early-return cache.
        cachedCatalogStamps = limitResult.complete ? currentStamps : nil
        cachedClaudeAgentProbe = limitResult.complete ? claudeProbe : nil
        return result
    }

    /// Discovers valid `models-dev:v<N>:catalog` rows newest-first. Uses the `kv` primary-key index via `GLOB` and a
    /// lightweight `(key, rowid, time_updated)` fast path for huge legacy rows (> 2 MiB) while still probing compact
    /// rows (such as `v7` compressed catalogs) directly so even same-`time_updated` in-place updates are seen immediately.
    private func catalogEntries(_ db: AppSQLite) -> [CatalogEntry]? {
        var keyed: [(version: Int, key: String)] = []
        var rowStamps: [CatalogRowStamp] = []
        var allHaveRowStamp = true

        let listedWithMeta = db.query("select key, rowid, time_updated from kv where key glob 'models-dev:v*:catalog'") { row in
            guard let key = row.text(0), let version = Self.catalogVersion(key) else { return }
            keyed.append((version, key))
            if let rowID = row.long(1), let timeUpdated = row.long(2) {
                rowStamps.append(CatalogRowStamp(key: key, rowID: rowID, timeUpdated: timeUpdated))
            } else {
                allHaveRowStamp = false
            }
        }
        if listedWithMeta && allHaveRowStamp {
            keyed.sort { $0.version > $1.version }
            let sortedStamps = keyed.compactMap { item in rowStamps.first { $0.key == item.key } }
            let now = Date()
            if sortedStamps.count == keyed.count,
               let prevStamps = cachedCatalogRowStamps,
               let prevEntries = cachedCatalogEntries,
               let fastAt = cachedCatalogFastPathAt,
               prevStamps == sortedStamps,
               prevEntries.count == keyed.count,
               prevEntries.allSatisfy(\.stamp.isCacheable),
               now.timeIntervalSince(fastAt) < Self.fastPathRevalidateTTL {
                // Revalidate compact rows (<= 2 MiB) directly; skip re-parsing huge (> 2 MiB) legacy rows within TTL.
                var merged: [CatalogEntry] = []
                merged.reserveCapacity(prevEntries.count)
                var allFresh = true
                for prev in prevEntries {
                    if let length = prev.stamp.length, length > Self.fastPathLargeRowBytes {
                        merged.append(prev)
                    } else if let fresh = probeCatalogEntry(db, version: prev.version, key: prev.stamp.key) {
                        merged.append(fresh)
                    } else {
                        allFresh = false
                        break
                    }
                }
                if allFresh {
                    cachedCatalogEntries = merged
                    return merged
                }
                cachedCatalogRowStamps = nil
                cachedCatalogEntries = nil
                cachedCatalogFastPathAt = nil
            }
            let entries = probeCatalogEntries(db, keyed: keyed)
            if entries.count == keyed.count {
                cachedCatalogRowStamps = sortedStamps
                cachedCatalogEntries = entries
                cachedCatalogFastPathAt = now
            } else {
                cachedCatalogRowStamps = nil
                cachedCatalogEntries = nil
                cachedCatalogFastPathAt = nil
            }
            return entries
        }

        cachedCatalogRowStamps = nil
        cachedCatalogEntries = nil
        cachedCatalogFastPathAt = nil
        keyed.removeAll()
        let listed = db.query("select key from kv where key glob 'models-dev:v*:catalog'") { row in
            guard let key = row.text(0), let version = Self.catalogVersion(key) else { return }
            keyed.append((version, key))
        }
        guard listed else { return nil }
        keyed.sort { $0.version > $1.version }
        return probeCatalogEntries(db, keyed: keyed)
    }

    private func probeCatalogEntries(_ db: AppSQLite, keyed: [(version: Int, key: String)]) -> [CatalogEntry] {
        var entries: [CatalogEntry] = []
        for item in keyed {
            if let entry = probeCatalogEntry(db, version: item.version, key: item.key) {
                entries.append(entry)
            }
        }
        return entries
    }

    private func probeCatalogEntry(_ db: AppSQLite, version: Int, key: String) -> CatalogEntry? {
        var meta: (updatedAt: Int64?, digest: String?, hasBase: Bool, length: Int64?)?
        let ok = db.query(
            "select json_extract(value, '$.updatedAt'), json_extract(value, '$.digest'),"
            + " json_extract(value, '$.base') is not null, length(value) from kv where key = ?1",
            [.text(key)]
        ) { row in
            meta = (row.long(0), row.text(1), (row.long(2) ?? 0) != 0, row.long(3))
        }
        guard ok, let meta else { return nil }
        let stamp = CatalogStamp(key: key, updatedAt: meta.updatedAt, digest: meta.digest, length: meta.length)
        return CatalogEntry(version: version, stamp: stamp, hasBase: meta.hasBase)
    }

    private func readClaudeAgentProbe(_ db: AppSQLite) -> ClaudeAgentProbe? {
        var found: ClaudeAgentProbe = .absent
        let ok = db.query(
            "select case when length(value) <= ?2 then value else null end, length(value) from kv where key = ?1",
            [.text(Self.claudeAgentModelsKey), .int(Self.maxPluginCatalogBytes)]
        ) { row in
            found = .present(raw: row.text(0), length: row.long(1) ?? 0)
        }
        return ok ? found : nil
    }

    private static func parseClaudeAgentCatalog(_ raw: String?) -> ClaudeAgentCatalog? {
        guard let raw, let root = AppJSON.object(raw) as? [String: Any] else { return nil }
        let priceSource = AppJSON.string(root["priceSource"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedPriceSource = (priceSource?.isEmpty == false) ? priceSource : nil
        var models: [String: ClaudeAgentEntry] = [:]
        if let list = root["models"] as? [[String: Any]] {
            for item in list {
                guard let id = AppJSON.string(item["id"]), !id.isEmpty else { continue }
                let ctx = AppJSON.int64(item["contextWindow"]).flatMap { $0 > 0 ? $0 : nil }
                let resolved = AppJSON.string(item["resolvedModel"])?.trimmingCharacters(in: .whitespacesAndNewlines)
                models[id] = ClaudeAgentEntry(contextWindow: ctx, resolvedModel: (resolved?.isEmpty == false) ? resolved : nil)
            }
        }
        return ClaudeAgentCatalog(priceSource: normalizedPriceSource, models: models)
    }

    private static func hasOneMillionSuffix(_ model: String) -> Bool {
        model.lowercased().hasSuffix("[1m]")
    }

    private static func normalizeClaudeAgentModel(_ model: String) -> String {
        var value = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasSuffix("[1m]") {
            value = String(value.dropLast(4))
        }
        if value.lowercased().hasPrefix("anthropic.") {
            value = String(value.dropFirst("anthropic.".count))
        }
        return value
    }

    private static func isLocalProvider(_ provider: String) -> Bool {
        let lower = provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return false }
        if lower.contains("llama.cpp") || lower.contains("lm-studio") || lower.contains("lm_studio")
            || lower.contains("self-hosted") || lower.contains("127.0.0.1") || lower.contains("::1") {
            return true
        }
        let tokens = lower.split { ch in
            ch == "-" || ch == "_" || ch == "." || ch == "/" || ch == ":" || ch.isWhitespace
        }
        return tokens.contains { localProviderTokens.contains(String($0)) }
    }

    /// The model's context window: custom config first, then OpenCode's `claude-agent` plugin kv row, then exact and
    /// aliased entries in the newest models.dev catalogue (`google-ai-plan` → `google`, `claude-agent` → `anthropic`),
    /// and finally canonical first-party provider fallback for non-local synthetic providers.
    private func limit(_ db: AppSQLite, config: OpenCodeConfig.Snapshot, catalogs: [CatalogEntry]?,
                       claudeProbe: ClaudeAgentProbe?, provider: String?, model: String?) -> (limit: Int64, complete: Bool) {
        guard let provider, !provider.isEmpty, let model, !model.isEmpty else { return (0, true) }
        let modelKey = OpenCodeConfig.ModelKey(provider: provider, model: model)
        if let configured = config.models[modelKey]?.limit, configured > 0 {
            return (configured, true)
        }

        let isClaudeAgent = provider == "claude-agent"
        var claudeCatalog: ClaudeAgentCatalog?
        var hadFailure = false
        if isClaudeAgent {
            if let claudeProbe {
                if case .present(let raw, _) = claudeProbe {
                    claudeCatalog = Self.parseClaudeAgentCatalog(raw)
                    if let ctx = claudeCatalog?.models[model]?.contextWindow, ctx > 0 {
                        return (ctx, true)
                    }
                }
            } else {
                hadFailure = true
            }
            let resolvedModel = claudeCatalog?.models[model]?.resolvedModel
            if Self.hasOneMillionSuffix(model) || (resolvedModel.map(Self.hasOneMillionSuffix) ?? false) {
                return (1_000_000, !hadFailure)
            }
        }

        guard let entries = catalogs else { return (0, false) }

        let stamps = entries.map(\.stamp)
        let stampsCacheable = stamps.allSatisfy(\.isCacheable)
        let cacheClaudeStamp: ClaudeAgentProbe? = isClaudeAgent ? claudeProbe : nil
        let canUseCache = stampsCacheable && (!isClaudeAgent || claudeProbe != nil)
        let now = Date()
        if canUseCache, let known = limits[modelKey],
           known.stamps == stamps,
           known.claudeStamp == cacheClaudeStamp {
            let ttl: TimeInterval = known.limit > 0 ? 3600 : 60
            if now.timeIntervalSince(known.at) < ttl { return (known.limit, true) }
        }

        // Stage A: exact (provider, model) + explicit OpenCode synthetic provider aliases, newest catalogue first.
        var stageACandidates: [OpenCodeConfig.ModelKey] = [modelKey]
        func appendUnique(_ list: inout [OpenCodeConfig.ModelKey], _ key: OpenCodeConfig.ModelKey) {
            if !key.provider.isEmpty, !key.model.isEmpty, !list.contains(key) {
                list.append(key)
            }
        }
        if provider == "google-ai-plan" {
            appendUnique(&stageACandidates, OpenCodeConfig.ModelKey(provider: "google", model: model))
            appendUnique(&stageACandidates, OpenCodeConfig.ModelKey(provider: "google-vertex", model: model))
        } else if isClaudeAgent {
            let lookupModel = Self.normalizeClaudeAgentModel(claudeCatalog?.models[model]?.resolvedModel ?? model)
            if let source = claudeCatalog?.priceSource, source != "claude-agent" {
                appendUnique(&stageACandidates, OpenCodeConfig.ModelKey(provider: source, model: lookupModel))
            }
            appendUnique(&stageACandidates, OpenCodeConfig.ModelKey(provider: "anthropic", model: lookupModel))
        }

        var resolved: Int64 = 0
        for entry in entries where resolved == 0 {
            resolved = lookupCandidates(db, entry: entry, candidates: stageACandidates, hadFailure: &hadFailure)
        }

        // Stage B: canonical first-party provider fallback for unknown/future non-local synthetic providers.
        if resolved == 0 && !Self.isLocalProvider(provider) {
            var stageBCandidates: [OpenCodeConfig.ModelKey] = []
            for canonical in Self.canonicalFallbackProviders {
                let key = OpenCodeConfig.ModelKey(provider: canonical, model: model)
                if !stageACandidates.contains(key) {
                    appendUnique(&stageBCandidates, key)
                }
            }
            if !stageBCandidates.isEmpty {
                for entry in entries where resolved == 0 {
                    resolved = lookupCandidates(db, entry: entry, candidates: stageBCandidates, hadFailure: &hadFailure)
                }
            }
        }

        let complete = !hadFailure
        if canUseCache && complete {
            limits[modelKey] = (resolved, now, stamps, cacheClaudeStamp)
        }
        return (resolved, complete)
    }

    private func lookupCandidates(_ db: AppSQLite, entry: CatalogEntry, candidates: [OpenCodeConfig.ModelKey],
                                  hadFailure: inout Bool) -> Int64 {
        guard !candidates.isEmpty else { return 0 }
        if entry.hasBase {
            if let models = compressedCatalog(db, stamp: entry.stamp) {
                for candidate in candidates {
                    if let found = models[candidate], found > 0 {
                        return found
                    }
                }
            } else {
                hadFailure = true
            }
            return 0
        }

        let valid = candidates.filter { !$0.provider.contains("\"") && !$0.model.contains("\"") }
        guard !valid.isEmpty else { return 0 }
        let selects = valid.indices.map { "json_extract(b, ?\($0 + 2))" }.joined(separator: ", ")
        let sql = "select \(selects) from (select json_extract(value, '$.body') as b from kv where key = ?1)"
        var params: [AppSQLite.Value] = [.text(entry.stamp.key)]
        for candidate in valid {
            params.append(.text("$.\"\(candidate.provider)\".models.\"\(candidate.model)\".limit.context"))
        }
        var found: Int64 = 0
        // The catalogue's body may be stored as an object or as JSON text; json_extract of it is JSON text either way.
        let ok = db.query(sql, params) { row in
            for i in 0..<valid.count {
                if let value = row.long(Int32(i)), value > 0 {
                    found = value
                    break
                }
            }
        }
        if !ok { hadFailure = true }
        return found
    }

    private func compressedCatalog(_ db: AppSQLite, stamp: CatalogStamp) -> [OpenCodeConfig.ModelKey: Int64]? {
        if stamp.isCacheable, let cached = v7CatalogCache[stamp.key], cached.stamp == stamp {
            return cached.models
        }
        var encoded: String?
        let ok = db.query("select json_extract(value, '$.base') from kv where key = ?1", [.text(stamp.key)]) { row in
            encoded = row.text(0)
        }
        guard ok,
              let encoded,
              let compressed = Data(base64Encoded: encoded.trimmingCharacters(in: .whitespacesAndNewlines)),
              let raw = Self.gunzip(compressed),
              let parsed = Self.parseCatalogJSON(raw) else {
            return nil
        }
        if stamp.isCacheable {
            v7CatalogCache[stamp.key] = (stamp, parsed)
        }
        return parsed
    }

    static func catalogVersion(_ key: String) -> Int? {
        let prefix = "models-dev:v"
        let suffix = ":catalog"
        guard key.hasPrefix(prefix), key.hasSuffix(suffix) else { return nil }
        let start = key.index(key.startIndex, offsetBy: prefix.count)
        let end = key.index(key.endIndex, offsetBy: -suffix.count)
        guard start < end else { return nil }
        let middle = key[start..<end]
        guard middle.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 48 && $0.value <= 57 }) else { return nil }
        return Int(middle)
    }

    static func gunzip(_ data: Data, maxBytes: Int = maxCatalogDecompressedBytes) -> Data? {
        guard !data.isEmpty, maxBytes > 0 else { return nil }
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, 16 + MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunkSize = 64 * 1024
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        return data.withUnsafeBytes { rawBuffer -> Data? in
            guard let baseAddress = rawBuffer.bindMemory(to: Bytef.self).baseAddress else { return nil }
            var offset = 0
            let totalCount = rawBuffer.count
            while true {
                if stream.avail_in == 0 && offset < totalCount {
                    let slice = min(totalCount - offset, Int(uInt.max))
                    stream.next_in = UnsafeMutablePointer(mutating: baseAddress.advanced(by: offset))
                    stream.avail_in = uInt(slice)
                    offset += slice
                }

                let status: Int32 = chunk.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }

                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    if output.count + produced > maxBytes { return nil }
                    output.append(chunk, count: produced)
                }

                if status == Z_STREAM_END {
                    if stream.avail_in == 0 && offset >= totalCount { return output }
                    guard inflateReset2(&stream, 16 + MAX_WBITS) == Z_OK else { return nil }
                    continue
                }
                if status == Z_OK {
                    if produced == 0 && stream.avail_in == 0 && offset >= totalCount { return nil }
                    continue
                }
                return nil
            }
        }
    }

    static func parseCatalogJSON(_ data: Data) -> [OpenCodeConfig.ModelKey: Int64]? {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: []) else { return nil }
        var map: [OpenCodeConfig.ModelKey: Int64] = [:]
        if let entries = root as? [[String: Any]] {
            for entry in entries {
                let infoID = (entry["info"] as? [String: Any]).flatMap { AppJSON.string($0["id"]) }
                guard let models = entry["models"] as? [[String: Any]] else { continue }
                for model in models {
                    let provider = AppJSON.string(model["providerID"]) ?? infoID
                    let modelID = AppJSON.string(model["id"]) ?? AppJSON.string(model["modelID"])
                    guard let provider, !provider.isEmpty, let modelID, !modelID.isEmpty else { continue }
                    if let limitObj = model["limit"] as? [String: Any],
                       let ctx = AppJSON.int64(limitObj["context"]), ctx > 0 {
                        map[OpenCodeConfig.ModelKey(provider: provider, model: modelID)] = ctx
                    }
                }
            }
            return map
        }
        if let dict = root as? [String: Any] {
            for (providerID, rawProvider) in dict {
                guard !providerID.isEmpty,
                      let providerObj = rawProvider as? [String: Any],
                      let modelsObj = providerObj["models"] as? [String: Any] else { continue }
                for (modelID, rawModel) in modelsObj {
                    guard !modelID.isEmpty,
                          let modelObj = rawModel as? [String: Any],
                          let limitObj = modelObj["limit"] as? [String: Any],
                          let ctx = AppJSON.int64(limitObj["context"]), ctx > 0 else { continue }
                    map[OpenCodeConfig.ModelKey(provider: providerID, model: modelID)] = ctx
                }
            }
            return map
        }
        return nil
    }
}
