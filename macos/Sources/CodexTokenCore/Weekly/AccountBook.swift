import CryptoKit
import Darwin
import Foundation

/// Which Claude and Codex account this Mac is using, read from the apps' own files (Windows AccountBook), so a second
/// person signing the apps in with their own account keeps their own week: the user's week and what it shares leave out
/// the time another account was in use, and the week shown is the account's in use now, under a name the user gives it.
/// Accounts are kept only as short derived keys ("acct-" and 10 hex digits): no account ID, mail or name is stored.
public final class AccountBook: @unchecked Sendable {
    public static let claude = "claude"
    public static let codex = "codex"
    public static let mineName = "나"
    /// Changes older than this are dropped, the last one before it kept so earlier times still have an account.
    static let kept: Int64 = 30 * 24 * 3600 * 1000

    /// `org`: the derived key of the account's Claude organization, when known (the usage record names readings by it).
    public struct Account: Codable, Equatable, Sendable {
        public var app: String, key: String, name: String, mine: Bool, org: String?
    }
    /// From `fromMs` on the app was on this account, until the next period of the same app.
    public struct Period: Codable, Equatable, Sendable {
        public var app: String, key: String, fromMs: Int64
    }
    private struct StoreFile: Codable { var version: Int; var accounts: [Account]?; var periods: [Period]? }

    private let lock = NSLock()
    private let path: URL?
    private var accounts: [Account] = []
    private var periods: [Period] = []
    /// Claude Code's terminal sign-in as read last (memory only).
    private var code: (key: String?, org: String?) = (nil, nil)

    public init(path: URL?) {
        self.path = path
        load()
    }

    public static func key(_ raw: String) -> String {
        let text = "TokenOverlay|account|" + raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "acct-" + SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined().prefix(10)
    }

    /// The account read just now. A new one is added (the first of an app is the user's own, "나"; later "계정 2", …),
    /// and a change starts a period. Returns the accounts before and after when it changed from a known one.
    @discardableResult
    public func observe(_ app: String, _ key: String, nowMs: Int64, org: String? = nil) -> (from: Account, to: Account)? {
        lock.withLock {
            var changed = know(app, key, org)
            let last = periods.last { $0.app == app }
            var result: (Account, Account)?
            if last?.key != key {
                periods.append(Period(app: app, key: key, fromMs: nowMs))
                changed = true
                if let last, let before = find(app, last.key) { result = (before, find(app, key)!) }
            }
            if prune(nowMs) { changed = true }
            if changed { save() }
            return result
        }
    }

    /// An account seen without being in use (Claude Code's terminal sign-in): known, with its organization.
    public func note(_ app: String, _ key: String, org: String? = nil) {
        lock.withLock { if know(app, key, org) { save() } }
    }

    /// Claude Code's terminal sign-in as read just now. The usage API answers for it, so while it is another person's
    /// its percent and reset are theirs. Returns whether "Claude Code is mine" changed.
    @discardableResult
    public func noteCode(_ key: String?, org: String?) -> Bool {
        lock.withLock {
            let before = codeMineLocked()
            code = (key, org)
            if let key, know(Self.claude, key, org) { save() }
            return codeMineLocked() != before
        }
    }

    public func codeIsMine() -> Bool { lock.withLock { codeMineLocked() } }

    private func codeMineLocked() -> Bool {
        guard let key = code.key else { return true }
        guard let account = find(Self.claude, key), !account.mine else { return true }
        guard let org = code.org else { return false }
        return accounts.first { $0.app == Self.claude && $0.mine }?.org == org
    }

    /// Claude Code's sign-in account while it is not the user's own; else nil.
    public func codeOther() -> Account? {
        lock.withLock { codeMineLocked() ? nil : code.key.flatMap { find(Self.claude, $0) } }
    }

    private func know(_ app: String, _ key: String, _ org: String?) -> Bool {
        guard let index = accounts.firstIndex(where: { $0.app == app && $0.key == key }) else {
            let mine = !accounts.contains { $0.app == app }
            let count = accounts.filter { $0.app == app }.count
            accounts.append(Account(app: app, key: key, name: mine ? Self.mineName : "계정 \(count + 1)", mine: mine, org: org))
            return true
        }
        guard let org, accounts[index].org != org else { return false }
        accounts[index].org = org
        return true
    }

    private func prune(_ nowMs: Int64) -> Bool {
        let cut = nowMs - Self.kept
        var removed = false
        for app in Set(periods.map(\.app)) {
            // The last period that began before the cut still covers it; anything before that goes.
            let older = periods.enumerated().filter { $0.element.app == app && $0.element.fromMs < cut }.map(\.offset)
            for index in older.dropLast().reversed() { periods.remove(at: index); removed = true }
        }
        return removed
    }

    private func find(_ app: String, _ key: String) -> Account? { accounts.first { $0.app == app && $0.key == key } }

    public func accounts(_ app: String) -> [Account] { lock.withLock { accounts.filter { $0.app == app } } }

    /// The account the app is on now (the last one read), or nil before the first reading.
    public func current(_ app: String) -> Account? {
        lock.withLock { periods.last { $0.app == app }.flatMap { find(app, $0.key) } }
    }

    public func mineOf(_ app: String) -> Account? { lock.withLock { accounts.first { $0.app == app && $0.mine } } }

    /// The account the app was on at a moment: the period it falls in, or the earliest for a moment before them all.
    public func at(_ app: String, _ ms: Int64) -> Account? {
        lock.withLock {
            var found: Period?, earliest: Period?
            for period in periods where period.app == app {
                if earliest == nil || period.fromMs < earliest!.fromMs { earliest = period }
                if period.fromMs <= ms && (found == nil || period.fromMs >= found!.fromMs) { found = period }
            }
            return (found ?? earliest).flatMap { find(app, $0.key) }
        }
    }

    /// Whether a moment counts for the user's own week: true when no account is known for it.
    public func isMine(_ app: String, _ ms: Int64) -> Bool { at(app, ms)?.mine ?? true }

    /// The user's account is in use now (or nothing is known yet).
    public func mineNow(_ app: String) -> Bool { current(app)?.mine ?? true }

    public func rename(_ app: String, _ key: String, _ name: String) {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        lock.withLock {
            guard let index = accounts.firstIndex(where: { $0.app == app && $0.key == key }) else { return }
            accounts[index].name = WeeklySplit.lineName(text)
            save()
        }
    }

    /// One account per app is the user's own.
    public func setMine(_ app: String, _ key: String) {
        lock.withLock {
            guard accounts.contains(where: { $0.app == app && $0.key == key }) else { return }
            for i in accounts.indices where accounts[i].app == app { accounts[i].mine = accounts[i].key == key }
            save()
        }
    }

    private func load() {
        guard let path, let data = try? Data(contentsOf: path), let file = try? JSONDecoder().decode(StoreFile.self, from: data) else { return }
        for account in file.accounts ?? [] where [Self.claude, Self.codex].contains(account.app) && !account.key.isEmpty && !account.name.isEmpty
            && find(account.app, account.key) == nil {
            accounts.append(account)
        }
        periods = (file.periods ?? []).filter { [Self.claude, Self.codex].contains($0.app) && !$0.key.isEmpty && find($0.app, $0.key) != nil }
            .sorted { $0.fromMs < $1.fromMs }
    }

    private func save() {
        guard let path else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(StoreFile(version: 1, accounts: accounts, periods: periods)) else { return }
        try? ShareFiles.writeWhole(data, to: path)
    }
}

/// Reads which account each app is signed in with, from the apps' own files (read-only), and gives only derived keys
/// (Windows AccountProbe). A file is parsed again only when it changed. Mac paths: the desktop app's
/// `~/Library/Application Support/Claude/config.json` (`lastKnownAccountUuid`), Claude Code's `~/.claude.json`
/// (`oauthAccount`, or `$CLAUDE_CONFIG_DIR/.claude.json`), Codex's `~/.codex/auth.json` (`tokens.account_id`).
public final class AccountProbe: @unchecked Sendable {
    private struct FileStamp: Equatable {
        var sec: Int
        var nsec: Int
        var size: Int64
        var ino: UInt64
        var date: Date { Date(timeIntervalSince1970: TimeInterval(sec) + TimeInterval(nsec) / 1_000_000_000) }
    }

    private let claudeConfigs: () -> [URL]
    private let claudeCodeFile: URL
    private let codexAuth: URL
    private var cache: [String: (stamp: FileStamp, key: String?, org: String?)] = [:]
    private let lock = NSLock()

    public init(claudeConfigs: @escaping () -> [URL], claudeCode: URL, codexAuth: URL) {
        self.claudeConfigs = claudeConfigs; self.claudeCodeFile = claudeCode; self.codexAuth = codexAuth
    }

    /// This Mac's files.
    public static func standard() -> AccountProbe {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let env = ProcessInfo.processInfo.environment
        let claudeHome = env["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } ?? home
        let codexHome = env["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".codex")
        let appData = home.appendingPathComponent("Library/Application Support/Claude")
        return AccountProbe(claudeConfigs: { [appData.appendingPathComponent("config.json")] },
                            claudeCode: claudeHome.appendingPathComponent(".claude.json"), codexAuth: codexHome.appendingPathComponent("auth.json"))
    }

    /// The desktop app's account (the newest config.json), else Claude Code's; `app` says which.
    public func claudeInUse() -> (key: String?, app: Bool) {
        let fm = FileManager.default
        let config = claudeConfigs().filter { fm.fileExists(atPath: $0.path) }
            .max { (modified($0) ?? .distantPast) < (modified($1) ?? .distantPast) }
        if let config, let key = read(config, { root in (Self.text(root["lastKnownAccountUuid"]), nil) }).key { return (key, true) }
        return (claudeCode().key, false)
    }

    /// Claude Code's terminal sign-in (the usage API's account) and its organization.
    public func claudeCode() -> (key: String?, org: String?) {
        read(claudeCodeFile) { root in
            guard let account = root["oauthAccount"] as? [String: Any] else { return (nil, nil) }
            return (Self.text(account["accountUuid"]), Self.text(account["organizationUuid"]))
        }
    }

    public func codexInUse() -> String? {
        read(codexAuth) { root in ((root["tokens"] as? [String: Any]).flatMap { Self.text($0["account_id"]) }, nil) }.key
    }

    private static func text(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func fileStamp(_ url: URL) -> FileStamp? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return FileStamp(sec: st.st_mtimespec.tv_sec, nsec: st.st_mtimespec.tv_nsec, size: st.st_size, ino: st.st_ino)
    }

    private func modified(_ url: URL) -> Date? {
        fileStamp(url)?.date
    }

    private func read(_ url: URL, _ pick: ([String: Any]) -> (String?, String?)) -> (key: String?, org: String?) {
        lock.withLock {
            guard let current = fileStamp(url) else { return (nil, nil) }
            if let cached = cache[url.path], cached.stamp == current { return (cached.key, cached.org) }
            guard let data = try? Data(contentsOf: url), let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return (nil, nil)
            }
            let (id, org) = pick(root)
            let result = (key: id.map(AccountBook.key), org: org.map(AccountBook.key))
            cache[url.path] = (current, result.key, result.org)
            return result
        }
    }

    /// The derived key of a raw organization ID from the usage record.
    public static func orgKey(_ raw: String) -> String { AccountBook.key(raw) }
}

/// The notices told once when an account changes or a device joins (Windows OverlayContext.Accounts balloons and
/// OverlayContext's new-device balloon), worded for the Mac's menu-bar menu.
public enum ShareNotice {
    public static let codeTitle = "Claude Code 계정 바뀜"
    /// Claude Code's terminal sign-in moved to another account (`other`) or back to the user's (nil).
    public static func code(other: String?) -> String {
        other.map { "터미널 Claude Code가 '\($0)'(으)로 로그인됨 · 그동안 내 주간은 앱의 15분 기록으로만 셈" }
            ?? "터미널 Claude Code가 내 계정으로 돌아옴 · 주간 %를 다시 읽음"
    }

    public static let accountTitle = "계정 바뀜"
    /// One line per app that changed ("Claude", "Codex"), then where the names are changed.
    public static func accounts(_ changes: [(app: String, to: AccountBook.Account)]) -> String {
        changes.map { "\($0.app) 계정이 '\($0.to.name)'(으)로 바뀜" + ($0.to.mine ? " · 내 주간 기록으로 돌아옴" : " · 주간 기록은 따로 셈") }
            .joined(separator: "\n") + "\n이름은 메뉴 막대 → 계정 이름에서 바꿈"
    }

    public static let deviceTitle = "새 기기 연결됨"
    public static func device(_ name: String) -> String {
        "\(name) · 내 기기로 묶였음. 다른 사람 기기면 메뉴 막대 → 내 기기 관리에서 주인을 정하면 됨."
    }
}
