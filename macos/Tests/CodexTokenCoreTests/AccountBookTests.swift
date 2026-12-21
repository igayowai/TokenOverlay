import Foundation
import Testing
@testable import CodexTokenCore

/// Ported from AccountChecks.cs (Windows): accounts on one Mac — keys, periods, names, reading the apps' files, and the
/// weeks of Claude and Codex kept apart by account, with what goes to the share.
@Suite struct AccountBookChecks {
    let claude = AccountBook.claude, codex = AccountBook.codex
    func key(_ raw: String) -> String { AccountBook.key(raw) }
    static let H: Int64 = 3_600_000
    static let t0: Int64 = 1_800_000_000_000

    @Test func keysPeriodsAndNames() {
        let k = key("11111111-aaaa")
        #expect(k == key(" 11111111-AAAA ") && k != key("22222222") && k.range(of: "^acct-[0-9a-f]{10}$", options: .regularExpression) != nil)
        #expect(key("abc") == "acct-66913dd255", "the same derived key as Windows")
        let root = WeeklyFixture.folder("accounts")
        let path = root.appendingPathComponent("accounts.json")
        let book = AccountBook(path: path)
        let (me, sibling) = (key("me-uuid"), key("sibling-uuid"))
        let H = Self.H, t0 = Self.t0
        let first = book.observe(claude, me, nowMs: t0)
        let same = book.observe(claude, me, nowMs: t0 + H)
        let switched = book.observe(claude, sibling, nowMs: t0 + 2 * H)
        #expect(first == nil && same == nil && switched?.from.mine == true && switched?.from.name == "나" && switched?.to.mine == false
                && switched?.to.name == "계정 2" && book.current(claude)?.key == sibling && !book.mineNow(claude) && book.mineNow(codex))
        let back = book.observe(claude, me, nowMs: t0 + 3 * H)
        #expect(back?.to.mine == true && back?.to.name == "나" && book.isMine(claude, t0 + H) && !book.isMine(claude, t0 + 2 * H + H / 2)
                && book.isMine(claude, t0 + 4 * H) && book.isMine(claude, t0 - H) && book.isMine(codex, t0 + 2 * H + H / 2))
        book.rename(claude, sibling, "  동생 ")
        let reloaded = AccountBook(path: path)
        #expect(reloaded.accounts(claude).map { "\($0.name)\($0.mine)" } == ["나true", "동생false"] && !reloaded.isMine(claude, t0 + 2 * H + H / 2)
                && reloaded.current(claude)?.key == me, "names and periods survive a restart")
        let stored = WeeklyFixture.read(path)
        #expect(!stored.lowercased().contains("uuid") && stored.contains(me) && stored.contains(sibling), "only derived keys are stored")
        reloaded.setMine(claude, sibling)
        #expect(reloaded.mineOf(claude)?.key == sibling && !reloaded.isMine(claude, t0 + H) && reloaded.isMine(claude, t0 + 2 * H + H / 2))
        let old = AccountBook(path: nil)
        old.observe(codex, me, nowMs: t0)
        old.observe(codex, sibling, nowMs: t0 + H)
        old.observe(codex, me, nowMs: t0 + 40 * 24 * H)
        #expect(!old.isMine(codex, t0 + 39 * 24 * H) && old.isMine(codex, t0 + 41 * 24 * H), "changes past 30 days dropped, the covering one kept")
    }

    @Test func probeReadsTheAppsFiles() throws {
        let root = WeeklyFixture.folder("probe")
        let config = root.appendingPathComponent("config.json")
        WeeklyFixture.write(WeeklyFixture.json(["lastKnownAccountUuid": "app-uuid", "oauth:tokenCache": "not read"]), config)
        let code = root.appendingPathComponent(".claude.json")
        WeeklyFixture.write(WeeklyFixture.json(["oauthAccount": ["accountUuid": "cli-uuid", "organizationUuid": "org-1", "emailAddress": "x@example.com"]]), code)
        let auth = root.appendingPathComponent("auth.json")
        WeeklyFixture.write(WeeklyFixture.json(["auth_mode": "chatgpt", "tokens": ["account_id": "codex-1", "access_token": "not read"]]), auth)
        let probe = AccountProbe(claudeConfigs: { [config] }, claudeCode: code, codexAuth: auth)
        #expect(probe.claudeInUse() == (key("app-uuid"), true) && probe.claudeCode() == (key("cli-uuid"), key("org-1")) && probe.codexInUse() == key("codex-1"))
        #expect(AccountProbe(claudeConfigs: { [root.appendingPathComponent("missing.json")] }, claudeCode: code, codexAuth: auth).claudeInUse() == (key("cli-uuid"), false))
        #expect(AccountProbe(claudeConfigs: { [] }, claudeCode: root.appendingPathComponent("none"), codexAuth: root.appendingPathComponent("none")).codexInUse() == nil)
        WeeklyFixture.write(WeeklyFixture.json(["lastKnownAccountUuid": "app-2"]), config)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: config.path)
        #expect(probe.claudeInUse().key == key("app-2"), "a file that changed is read again")
    }

    @Test func probeFollowsSymlinkUpdatesAndIgnoresBlankClaudeUuid() throws {
        let root = WeeklyFixture.folder("probe-symlink-blank")
        defer { try? FileManager.default.removeItem(at: root) }
        let backing = root.appendingPathComponent("backing", isDirectory: true)
        let links = root.appendingPathComponent("links", isDirectory: true)
        try FileManager.default.createDirectory(at: backing, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: links, withIntermediateDirectories: true)

        let realConfig = backing.appendingPathComponent("config.json")
        let realCode = backing.appendingPathComponent(".claude.json")
        let realAuth = backing.appendingPathComponent("auth.json")
        let linkConfig = links.appendingPathComponent("config.json")
        let linkCode = links.appendingPathComponent(".claude.json")
        let linkAuth = links.appendingPathComponent("auth.json")

        WeeklyFixture.write(WeeklyFixture.json(["lastKnownAccountUuid": "app-1"]), realConfig)
        WeeklyFixture.write(WeeklyFixture.json(["oauthAccount": ["accountUuid": "cli-1", "organizationUuid": "org-1"]]), realCode)
        WeeklyFixture.write(WeeklyFixture.json(["tokens": ["account_id": "codex-1"]]), realAuth)
        try FileManager.default.createSymbolicLink(at: linkConfig, withDestinationURL: realConfig)
        try FileManager.default.createSymbolicLink(at: linkCode, withDestinationURL: realCode)
        try FileManager.default.createSymbolicLink(at: linkAuth, withDestinationURL: realAuth)

        let probe = AccountProbe(claudeConfigs: { [linkConfig] }, claudeCode: linkCode, codexAuth: linkAuth)
        #expect(probe.claudeInUse() == (key("app-1"), true))
        #expect(probe.claudeCode() == (key("cli-1"), key("org-1")))
        #expect(probe.codexInUse() == key("codex-1"))

        // Updating the symlink target files (leaving the symlinks themselves untouched) must be detected via stat().
        WeeklyFixture.write(WeeklyFixture.json(["lastKnownAccountUuid": "app-updated"]), realConfig)
        WeeklyFixture.write(WeeklyFixture.json(["oauthAccount": ["accountUuid": "cli-updated", "organizationUuid": "org-2"]]), realCode)
        WeeklyFixture.write(WeeklyFixture.json(["tokens": ["account_id": "codex-updated"]]), realAuth)
        let bumped = Date().addingTimeInterval(10)
        for target in [realConfig, realCode, realAuth] {
            try FileManager.default.setAttributes([.modificationDate: bumped], ofItemAtPath: target.path)
        }
        #expect(probe.claudeInUse() == (key("app-updated"), true))
        #expect(probe.claudeCode() == (key("cli-updated"), key("org-2")))
        #expect(probe.codexInUse() == key("codex-updated"))

        // Blank or whitespace-only lastKnownAccountUuid must fall back to claudeCode().
        WeeklyFixture.write(WeeklyFixture.json(["lastKnownAccountUuid": ""]), realConfig)
        try FileManager.default.setAttributes([.modificationDate: bumped.addingTimeInterval(5)], ofItemAtPath: realConfig.path)
        #expect(probe.claudeInUse() == (key("cli-updated"), false), "empty UUID falls back to Claude Code")

        WeeklyFixture.write(WeeklyFixture.json(["lastKnownAccountUuid": "   \n\t "]), realConfig)
        try FileManager.default.setAttributes([.modificationDate: bumped.addingTimeInterval(10)], ofItemAtPath: realConfig.path)
        #expect(probe.claudeInUse() == (key("cli-updated"), false), "whitespace-only UUID falls back to Claude Code")
    }

    let now = ISO8601DateFormatter().date(from: "2026-10-05T10:00:00Z")!
    func t(_ hoursAgo: Double) -> Int64 { now.addingTimeInterval(-hoursAgo * 3600).milliseconds }
    func sample(_ hoursAgo: Double, _ org: String, _ sd: Int) -> String { WeeklyFixture.json(["t": t(hoursAgo), "org": org, "u": ["fh": 0, "sd": sd]]) }
    func answer(_ id: String, _ hoursAgo: Double) -> String {
        WeeklyFixture.json(["type": "assistant", "timestamp": WeeklyFixture.iso(now.addingTimeInterval(-hoursAgo * 3600)), "requestId": "r-" + id,
                            "message": ["id": id, "usage": ["input_tokens": 1, "output_tokens": 100]]])
    }

    @Test func claudeWeekByAccount() {
        let root = WeeklyFixture.folder("acct-claude")
        let history = root.appendingPathComponent("plan-usage-history.json")
        WeeklyFixture.write("{\"version\":2,\"samples\":[" + [sample(30, "org-1", 40), sample(20, "org-1", 46), sample(10, "org-1", 3),
                                                            sample(3, "org-2", 20), sample(1, "org-1", 9), sample(0.5, "org-2", 25)].joined(separator: ",") + "]}", history)
        let projects = root.appendingPathComponent("projects")
        WeeklyFixture.write(answer("x1", 2) + "\n" + answer("s1", 0.75) + "\n", projects.appendingPathComponent("p/s.jsonl"))
        let book = AccountBook(path: nil)
        book.note(claude, key("cli-uuid"), org: key("org-1"))
        book.observe(claude, key("cli-uuid"), nowMs: t(48))
        book.observe(claude, key("sibling-uuid"), nowMs: t(1))
        book.rename(claude, key("sibling-uuid"), "동생")
        let shareDir = root.appendingPathComponent("share")
        let weekly = WeeklyUsageMonitor(historyFiles: { [history] }, projects: projects, store: nil, share: { DriveShare(folder: shareDir, device: "PC1") },
                                        accounts: book)
        weekly.update(now)
        let written = WeeklyFixture.read(shareDir.appendingPathComponent("PC1.claude.json"))
        #expect(weekly.lastWindows.last?.account == 9 && weekly.lastWindows.last?.thisPc == 6)
        #expect(weekly.line?.hasPrefix("동생 · 이번주 ") == true && weekly.line?.hasSuffix("· 이 PC 5% · 다른 곳 20% · 계정 25%") == true && weekly.resetLine == nil,
                "while the sibling is in use the week is theirs; the user's week keeps only theirs")
        #expect(written.contains(String(t(2) / 60_000)) && !written.contains(String(t(0.75) / 60_000)) && !written.contains(",25]"),
                "what goes to the share is the user's own account only")
        book.observe(claude, key("cli-uuid"), nowMs: t(0))
        weekly.update(now.addingTimeInterval(1))
        #expect(weekly.line?.hasPrefix("이번주 ") == true && weekly.line?.hasSuffix("· 나 6% · 다른 곳 3% · 계정 9%") == true)
        let unknownBook = AccountBook(path: nil)
        unknownBook.note(claude, key("cli-uuid"), org: key("org-1"))
        unknownBook.observe(claude, key("cli-uuid"), nowMs: t(48))
        unknownBook.observe(claude, key("new-uuid"), nowMs: t(0.1))
        WeeklyFixture.write("{\"version\":2,\"samples\":[" + sample(10, "org-1", 3) + "," + sample(1, "org-1", 9) + "]}", history)
        let fresh = WeeklyUsageMonitor(historyFiles: { [history] }, projects: projects, store: nil, accounts: unknownBook)
        fresh.update(now)
        #expect(fresh.line == WeeklySplit.unknown("계정 2", app: "Claude 앱") && fresh.footer == fresh.line)

        // Claude Code signed in to someone else's account while the app stays the user's (2026-11-07).
        let cliBook = AccountBook(path: nil)
        cliBook.noteCode(key("cli-uuid"), org: key("org-1"))
        cliBook.observe(claude, key("cli-uuid"), nowMs: t(48))
        var calls = 0
        let cli = WeeklyUsageMonitor(historyFiles: { [history] }, projects: projects, store: nil,
                                     api: { _ in calls += 1; return UsageApiResult(18, "정상", resetMs: self.t(-120)) }, accounts: cliBook)
        let codeSwitched = cliBook.noteCode(key("other-uuid"), org: key("org-9"))
        cli.update(now)
        #expect(codeSwitched && cliBook.codeOther()?.name == "계정 2" && cliBook.mineNow(claude) && calls == 0 && cli.apiSamplesNow.isEmpty
                && cli.resetLine == nil && cli.line?.hasSuffix("계정 9%") == true && cli.staleLine == WeeklyUsageMath.codeOtherLine("계정 2")
                && WeeklySplit.isLogin(cli.staleLine ?? "") && !WeeklySplit.isStale(cli.staleLine ?? "") && cli.apiStatus == WeeklyUsageMonitor.codeOtherStatus,
                "Claude Code on another account: the usage API is not asked, a line says whose login it is")
        let codeBack = cliBook.noteCode(key("cli-uuid"), org: key("org-1"))
        cli.update(now.addingTimeInterval(1))
        #expect(codeBack && cliBook.codeOther() == nil && calls == 1 && cli.apiSamplesNow.map(\.percent) == [18] && cli.resetLine != nil && cli.staleLine == nil)
        let orgBook = AccountBook(path: nil)
        orgBook.note(claude, key("app-uuid"), org: key("org-1"))
        orgBook.observe(claude, key("app-uuid"), nowMs: t(48))
        let sameOrg = orgBook.noteCode(key("cli-id-of-the-same-person"), org: key("org-1"))
        #expect(!sameOrg && orgBook.codeIsMine() && orgBook.codeOther() == nil && !orgBook.noteCode(nil, org: nil) && orgBook.codeIsMine())
        // Mac: a reading handed in while Claude Code is someone else's is not counted either.
        let fedBook = AccountBook(path: nil)
        fedBook.noteCode(key("cli-uuid"), org: key("org-1"))
        fedBook.observe(claude, key("cli-uuid"), nowMs: t(48))
        fedBook.noteCode(key("other-uuid"), org: key("org-9"))
        let fed = WeeklyUsageMonitor(historyFiles: { [history] }, projects: projects, store: nil, apiFed: true, accounts: fedBook)
        fed.note(UsageApiResult(18, "정상"), at: now)
        fed.update(now)
        #expect(fed.apiSamplesNow.isEmpty && fed.line?.hasSuffix("계정 9%") == true)
    }

    @Test func codexWeekByAccount() {
        let root = WeeklyFixture.folder("acct-codex")
        let logs = root.appendingPathComponent("sessions")
        let realNow = Date()
        func reading(_ at: Date, _ percent: Int, _ reset: Int64) -> String {
            WeeklyFixture.json(["timestamp": WeeklyFixture.iso(at), "type": "event_msg", "payload": ["type": "token_count", "rate_limits": ["limit_id": "codex",
                "primary": ["used_percent": Double(percent), "window_minutes": 10080, "resets_at": reset]]]])
        }
        let mineReset = realNow.addingTimeInterval(3 * 86400).milliseconds / 1000, theirReset = realNow.addingTimeInterval(5 * 86400).milliseconds / 1000
        WeeklyFixture.write([reading(realNow.addingTimeInterval(-3600), 10, mineReset), reading(realNow.addingTimeInterval(-58 * 60), 11, mineReset),
                             reading(realNow.addingTimeInterval(-20 * 60), 40, theirReset), reading(realNow.addingTimeInterval(-18 * 60), 42, theirReset)]
            .joined(separator: "\n") + "\n", logs.appendingPathComponent("rollout-a.jsonl"))
        let book = AccountBook(path: nil)
        book.observe(codex, key("codex-me"), nowMs: realNow.addingTimeInterval(-2 * 3600).milliseconds)
        book.observe(codex, key("codex-sibling"), nowMs: realNow.addingTimeInterval(-30 * 60).milliseconds)
        book.rename(codex, key("codex-sibling"), "동생")
        let shareDir = root.appendingPathComponent("codex-share")
        let weekly = CodexWeeklyMonitor(roots: [logs], share: { DriveShare(folder: shareDir, device: "PC1") }, accounts: book)
        weekly.update(realNow)
        let written = WeeklyFixture.read(shareDir.appendingPathComponent("PC1.codex.json"))
        let lines = weekly.footer?.components(separatedBy: "\n") ?? []
        #expect(lines.first?.hasPrefix("동생 · 이번주 ") == true && lines.first?.hasSuffix("계정 42%") == true && lines.first?.contains("~ · 이 PC ") == true
                && lines.count == 2 && WeeklySplit.parseReset(lines[1]) != nil, "while the sibling is in use the week and its reset are theirs")
        #expect(written.contains(",11,") && !written.contains(",42,") && !written.contains(",40,"), "what goes to the share is the user's own account only")
        book.observe(codex, key("codex-me"), nowMs: realNow.milliseconds)
        weekly.update(realNow.addingTimeInterval(1))
        #expect(weekly.footer?.hasPrefix("이번주 ") == true && weekly.footer?.components(separatedBy: "\n").first?.hasSuffix("계정 11%") == true)
    }
}

/// The notices' wording (Windows balloons, the menu path the Mac's).
@Suite struct ShareNoticeChecks {
    @Test func wording() {
        let sibling = AccountBook.Account(app: AccountBook.codex, key: "acct-1", name: "동생", mine: false, org: nil)
        let me = AccountBook.Account(app: AccountBook.claude, key: "acct-2", name: "나", mine: true, org: nil)
        #expect(ShareNotice.accounts([("Codex", sibling), ("Claude", me)])
                == "Codex 계정이 '동생'(으)로 바뀜 · 주간 기록은 따로 셈\nClaude 계정이 '나'(으)로 바뀜 · 내 주간 기록으로 돌아옴\n이름은 메뉴 막대 → 계정 이름에서 바꿈")
        #expect(ShareNotice.code(other: "계정 2").contains("'계정 2'(으)로 로그인됨") && ShareNotice.code(other: nil).contains("내 계정으로 돌아옴"))
        #expect(ShareNotice.device("Mac-mini") == "Mac-mini · 내 기기로 묶였음. 다른 사람 기기면 메뉴 막대 → 내 기기 관리에서 주인을 정하면 됨.")
    }
}
